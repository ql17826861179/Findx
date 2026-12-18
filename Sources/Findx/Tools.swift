import AppKit
import SwiftUI
import PDFKit

struct ToolHeader: View {
    var title: String
    @Environment(\.dismiss) var dismiss
    var body: some View { HStack(alignment: .top) { Text(title).font(.system(size: 20, weight: .semibold)); Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }.padding(.bottom, 8) }
}
struct RenameTool: View {
    var shelfInputs: [URL]? = nil
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) var dismiss
    @State var recipe = RenameRecipe()
    @State var urls: [URL] = []
    @State private var plan: Result<[(URL, URL)], Error>?
    @State private var plannedInput: RenameInput?
    private var input: RenameInput { RenameInput(recipe: recipe, urls: urls) }
    private var ready: Bool { plannedInput == input && (try? plan?.get()) != nil }
    private var previewPairs: [(URL, URL)] { (try? plan?.get()) ?? [] }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            ToolHeader(title: "批量重命名")
            if urls.isEmpty { ContentUnavailableView("请先选择文件", systemImage: "character.cursor.ibeam") }
            else {
                HStack(alignment: .top, spacing: 20) {
                    Form {
                        TextField("基础名称", text: $recipe.base, prompt: Text("保留原名称"))
                        Menu("插入媒体信息") {
                            ForEach(RenameField.allCases, id: \.self) { field in
                                Button(field.label) { recipe.mediaFields = (recipe.mediaFields ?? []) + [field] }
                                    .disabled(recipe.mediaFields?.contains(field) == true)
                            }
                            Divider()
                            Menu("插入模板占位符到前缀") {
                                ForEach(RenameField.allCases, id: \.self) { field in
                                    Button("\(field.label) \(field.placeholder)") { recipe.prefix += field.placeholder }
                                }
                            }
                            Button("清除媒体信息") { recipe.mediaFields = nil }
                        }
                        if let fields = recipe.mediaFields, !fields.isEmpty {
                            Text(fields.map(\.label).joined(separator:" - "))
                            Toggle("替代基础名称", isOn: Binding(get:{ recipe.mediaReplacesName ?? false },set:{ recipe.mediaReplacesName = $0 }))
                        }
                        TextField("查找", text: $recipe.find)
                        TextField("替换为", text: $recipe.replace)
                        Toggle("正则表达式", isOn: $recipe.regex)
                        TextField("前缀", text: $recipe.prefix)
                        TextField("后缀", text: $recipe.suffix, prompt: Text("可用 $date"))
                        Picker("大小写", selection: $recipe.letterCase) { Text("保留").tag("keep"); Text("小写").tag("lower"); Text("大写").tag("upper"); Text("首字母大写").tag("title") }
                        Stepper("移除开头 \(recipe.removeFirst) 字符", value: $recipe.removeFirst, in: 0...200)
                        Stepper("移除末尾 \(recipe.removeLast) 字符", value: $recipe.removeLast, in: 0...200)
                        Toggle("添加序号", isOn: $recipe.numbering)
                        if recipe.numbering { TextField("起始", value: $recipe.start, format: .number); Stepper("位数 \(recipe.digits)", value: $recipe.digits, in: 1...10) }
                    }.formStyle(.grouped).frame(width: 325)
                    VStack(alignment: .leading) {
                        Text("实时预览 · \(urls.count) 个项目").font(.headline)
                        ScrollView { LazyVStack(alignment: .leading, spacing: 10) { ForEach(Array(urls.enumerated()), id: \.element) { index, url in VStack(alignment: .leading, spacing: 4) { Text(url.lastPathComponent).foregroundStyle(.secondary); HStack { Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary); Text(plannedInput == input && previewPairs.indices.contains(index) ? previewPairs[index].1.lastPathComponent : "—").foregroundStyle(app.accent) } }.font(.system(size: 12)).padding(9).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8)) } } }
                        if case .failure(let error)? = plan { Text(error.localizedDescription).font(.caption).foregroundStyle(.red) }
                    }.frame(maxWidth: .infinity)
                }
            }
            HStack {
                Menu("预设规则") { ForEach(app.session.renamePresets) { r in Button(r.title) { recipe = r } } }
                Button("保存预设…") { if let n = app.prompt("预设名称", initial: recipe.title) { var r = recipe; r.id = UUID(); r.title = n; app.session.renamePresets.append(r); app.changed() } }
                Spacer()
                Button("应用重命名") { apply() }.buttonStyle(.borderedProminent).disabled(urls.isEmpty || !ready)
            }
        }.padding(24).frame(width: 880, height: 650).onAppear { urls = (shelfInputs ?? app.activePane.selected.map(\.url)).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }; if urls.count == 1 { recipe.base = urls[0].deletingPathExtension().lastPathComponent } }
        .task(id: input) {
            let snapshot = input
            try? await Task.sleep(nanoseconds: 120_000_000); guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { () -> Result<[(URL,URL)],Error> in
                do { return .success(try await FileEngine.mediaRenamePlan(snapshot.urls, recipe:snapshot.recipe)) }
                catch { return .failure(error) }
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, input == snapshot else { return }; plan = result; plannedInput = snapshot
        }
    }
    func apply() {
        guard ready, let pairs = try? plan?.get() else { return }
        app.enqueue("重命名 \(pairs.count) 个项目") { _ in
            try await Task.detached { try FileEngine.rename(pairs) }.value
            app.updateShelfPaths(pairs)
            await Task.detached(priority: .utility) { Persistence.log("重命名明细：" + pairs.map { $0.0.path + " → " + $0.1.path }.joined(separator: " | ")) }.value
            return [.rename(pairs.map { ($0.1, $0.0) })]
        }; dismiss()
    }
}
private struct RenameInput: Equatable { var recipe: RenameRecipe; var urls: [URL] }

struct ArchiveTool: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) var dismiss
    @State var source: URL?
    @State var entries: [ArchiveEntry] = []
    @State var prefix = ""
    @State var password = ""
    @State var format = "zip"
    @State var creationPassword = ""
    @State var volumeMB = 0
    @State var omitJunk = true
    @State var loading = false
    @State var error: String?
    @State var query = ""
    @State var selection: Set<String> = []
    @State private var shown: [ArchiveEntry] = []
    @State private var entriesRevision = 0
    @State private var loadGeneration = UUID()
    private var projectionKey: String { "\(entriesRevision):\(prefix):\(query)" }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            ToolHeader(title: "归档管理")
            if let source {
                HStack { Image(systemName: "archivebox.fill").foregroundStyle(.orange); Text(source.lastPathComponent).font(.headline); Spacer(); if loading { ProgressView().controlSize(.small) }; Button("选择归档…") { chooseArchive() } }
                HStack { Button { var parts = prefix.split(separator: "/"); if !parts.isEmpty { parts.removeLast() }; prefix = parts.isEmpty ? "" : parts.joined(separator: "/") + "/" } label: { Image(systemName: "arrow.up") }.disabled(prefix.isEmpty); Text("/" + prefix).font(.system(.caption, design: .monospaced)); Spacer(); TextField("过滤", text: $query).frame(width: 180) }
                Table(shown, selection: $selection) {
                    TableColumn("名称") { e in Label(e.path.split(separator: "/").last.map(String.init) ?? e.path, systemImage: e.directory ? "folder.fill" : "doc").font(.system(size: 12)) }
                    TableColumn("大小") { e in Text(e.directory ? "—" : ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)).foregroundStyle(.secondary) }.width(100)
                }.contextMenu(forSelectionType: String.self) { ids in Button("打开") { if let path = ids.first, let e = shown.first(where: { $0.id == path }) { open(e) } } } primaryAction: { ids in if let path = ids.first, let e = shown.first(where: { $0.id == path }) { open(e) } }
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                HStack { SecureField("归档密码（如有）", text: $password).frame(width: 220).onSubmit { load() }; Button("重新读取") { load() }; Spacer(); Text("\(entries.count) 个归档项目").foregroundStyle(.secondary).font(.caption); Button("解压到…") { extract() }.buttonStyle(.borderedProminent).disabled(loading) }
            } else {
                ContentUnavailableView("创建或打开归档", systemImage: "archivebox", description: Text("已选 \(app.activePane.selection.count) 个项目"))
                HStack { SecureField("加密密码（可选）", text: $creationPassword).frame(width: 220); TextField("分卷 MB（0 不分卷）", value: $volumeMB, format: .number).frame(width: 180); Toggle("忽略 .DS_Store / __MACOSX", isOn: $omitJunk) }.disabled(format == "tar.gz")
                HStack { Button("打开压缩包…") { chooseArchive() }; Spacer(); Picker("格式", selection: $format) { Text("ZIP").tag("zip"); Text("7z").tag("7z"); Text("tar.gz").tag("tar.gz") }.frame(width: 180); Button("压缩选中项目…") { create() }.buttonStyle(.borderedProminent).disabled(app.activePane.selection.isEmpty) }
            }
        }.padding(24).frame(width: 840, height: 590)
            .onAppear { if let url = app.activePane.selected.first?.url, ArchiveEngine.isArchive(url) { source = url; load() } }
            .task(id: projectionKey) {
                let entries = entries, prefix = prefix, query = query
                try? await Task.sleep(nanoseconds: 40_000_000); guard !Task.isCancelled else { return }
                let next = await Task.detached(priority: .userInitiated) { ArchiveProjection.rows(entries, prefix: prefix, query: query) }.value
                guard !Task.isCancelled else { return }; shown = next
            }
    }
    func chooseArchive() { let panel = NSOpenPanel(); panel.canChooseDirectories = false; if panel.runModal() == .OK, let url = panel.url { source = url; prefix = ""; load() } }
    func load() {
        guard let source else { return }; loading = true; error = nil; let password = password, token = UUID(); loadGeneration = token
        Task { let result = await Task.detached { Result { try ArchiveEngine.entries(source, password: password) } }.value; guard loadGeneration == token else { return }; loading = false; switch result { case .success(let list): entries = list; entriesRevision += 1; case .failure(let e): entries = []; entriesRevision += 1; error = e.localizedDescription } }
    }
    func open(_ entry: ArchiveEntry) {
        if entry.directory { prefix = entry.path + "/"; selection = []; return }
        guard let source else { return }; let password = password
        app.enqueue("归档预览") { _ in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FindxArchivePreview", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let root = try await Task.detached { try ArchiveEngine.extract(source, to: folder, password: password) }.value
            let url = root.appendingPathComponent(entry.path)
            if ArchiveEngine.isArchive(url) { self.source = url; prefix = ""; load() }
            else { PreviewController.shared.show([url]) }; return []
        }
    }
    func extract() {
        guard let source else { return }; let password = password
        app.chooseFolder { folder in app.enqueue("提取 " + source.lastPathComponent) { _ in let result = try await Task.detached { try ArchiveEngine.extract(source, to: folder, password: password) }.value; app.activePane.navigate(result); return [.trash(result)] }; dismiss() }
    }
    func create() {
        let urls = app.activePane.selected.map(\.url), chosenFormat = format, creationPassword = creationPassword, volumeMB = volumeMB, omitJunk = omitJunk
        let panel = NSSavePanel(); panel.nameFieldStringValue = (urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "归档") + "." + format; panel.directoryURL = app.activePane.url
        guard panel.runModal() == .OK, let url = panel.url else { return }
        app.enqueue("创建归档") { _ in let result = try await Task.detached { try ArchiveEngine.createAdvanced(urls, to: url, format: chosenFormat, password: creationPassword, volumeMB: max(0, volumeMB), omitJunk: omitJunk) }.value; return result.map { .trash($0) } }; dismiss()
    }
}
struct SyncTool: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) var dismiss
    @State var left = ""
    @State var right = ""
    @State var direction = "right"
    @State var hidden = false
    @State var exclude = ".git,node_modules,.DS_Store"
    @State var plan: [SyncEntry] = []
    @State var planned = false
    @State var loading = false
    @State var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            ToolHeader(title: "文件夹同步")
            folderRow("左侧", path: $left); folderRow("右侧", path: $right)
            HStack {
                Picker("同步方向", selection: $direction) { Text("左 → 右").tag("right"); Text("左 ← 右").tag("left"); Text("双向更新").tag("both") }.pickerStyle(.segmented).frame(width: 350)
                Toggle("包含隐藏项目", isOn: $hidden)
            }
            TextField("排除模式（逗号分隔）", text: $exclude)
            Table(plan) { TableColumn("相对路径", value: \.relative); TableColumn("原因", value: \.reason).width(120); TableColumn("目标") { e in Text(e.destination.path).lineLimit(1).truncationMode(.middle).font(.caption) } }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if loading { ProgressView().controlSize(.small) }
                if planned { Text("\(plan.count) 个项目").font(.caption).foregroundStyle(.secondary) }
                Spacer(); Button("预览差异") { preview() }.disabled(loading || left.isEmpty || right.isEmpty)
                Button("执行同步") { apply() }.buttonStyle(.borderedProminent).disabled(!planned || plan.isEmpty || loading)
            }
        }.padding(24).frame(width: 880, height: 600)
        .onAppear { left = app.panes.first?.url.path ?? ""; right = app.panes.dropFirst().first?.url.path ?? "" }
        .onChange(of: left) { _, _ in planned = false }.onChange(of: right) { _, _ in planned = false }.onChange(of: direction) { _, _ in planned = false }.onChange(of: hidden) { _, _ in planned = false }.onChange(of: exclude) { _, _ in planned = false }
    }
    func folderRow(_ title: String, path: Binding<String>) -> some View { HStack { Text(title).frame(width: 32); TextField("文件夹路径", text: path); Button("选择…") { app.chooseFolder { path.wrappedValue = $0.path } } } }
    var syncInput: [String] { [left, right, direction, String(hidden), exclude] }
    func preview() {
        let input = syncInput
        loading = true; error = nil; planned = false
        let l = URL(fileURLWithPath: (left as NSString).expandingTildeInPath), r = URL(fileURLWithPath: (right as NSString).expandingTildeInPath), direction = direction, hidden = hidden, exclude = exclude
        Task { let result = await Task.detached { Result { try SyncEngine.plan(left: l, right: r, direction: direction, hidden: hidden, exclude: exclude) } }.value; loading = false; guard input == syncInput else { return }; switch result { case .success(let entries): plan = entries; planned = true; case .failure(let e): error = e.localizedDescription } }
    }
    func apply() {
        let entries = plan
        app.enqueue("文件夹同步", total: entries.count) { job in
            var undo: [UndoStep] = []
            do {
                for entry in entries {
                    if job.cancelRequested { break }; job.detail = entry.relative
                    let result = try await Task.detached { try SyncEngine.apply(entry) }.value
                    undo.append(.restore(result.created, entry.destination, result.backup)); job.completed += 1
                }
            } catch { if !undo.isEmpty { app.undoRecords.append(UndoRecord(title: "部分文件同步", steps: undo)) }; throw error }
            return undo
        }; dismiss()
    }
}
struct TasksTool: View {
    @EnvironmentObject var app: AppModel
    var body: some View { VStack(alignment: .leading, spacing: 14) {
        ToolHeader(title: "文件任务")
        if app.jobs.isEmpty { ContentUnavailableView("没有文件任务", systemImage: "checkmark.circle") }
        ScrollView { LazyVStack(spacing: 10) { ForEach(app.jobs) { job in JobRow(job: job) } } }
        HStack { Button("清除已完成") { app.jobs.removeAll { $0.finished } }; Spacer(); Button("查看操作日志") { app.detailTitle = "操作日志"; app.detailText = (try? String(contentsOf: Persistence.root.appendingPathComponent("activity.log"), encoding: .utf8)) ?? "暂无记录"; app.sheet = nil } }
    }.padding(24).frame(width: 740, height: 530) }
}
struct JobRow: View {
    @ObservedObject var job: FileJob
    var body: some View { VStack(alignment: .leading, spacing: 8) { HStack { Image(systemName: job.error != nil ? "exclamationmark.triangle.fill" : job.finished ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath").foregroundStyle(job.error != nil ? Color.orange : job.finished ? .green : .blue); Text(job.title).font(.headline); Spacer(); if !job.finished { Button("停止") { job.cancelRequested = true }.disabled(job.cancelRequested) } }; Text(job.error ?? job.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled); if !job.finished { ProgressView(value: Double(job.completed), total: Double(job.total)) } }.padding(14).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10)) }
}

enum ArchiveProjection {
    static func rows(_ entries: [ArchiveEntry], prefix: String, query: String) -> [ArchiveEntry] {
        var found: [String: ArchiveEntry] = [:]
        for entry in entries where entry.path.hasPrefix(prefix) {
            let rest = String(entry.path.dropFirst(prefix.count))
            guard let first = rest.split(separator: "/").first else { continue }
            let name = String(first), path = prefix + name
            if !query.isEmpty && !name.localizedCaseInsensitiveContains(query) { continue }
            let directory = rest.contains("/") || entry.directory
            if found[path] == nil { found[path] = ArchiveEntry(path: path, size: directory ? 0 : entry.size, directory: directory) }
        }
        return found.values.sorted { $0.directory != $1.directory ? $0.directory : $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

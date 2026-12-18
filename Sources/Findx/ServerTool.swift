import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ServerTool: View {
    @EnvironmentObject var app: AppModel
    @State private var loadGeneration = UUID()
    @State var remotes: [String] = []
    @State var selected = ""
    @State var path = ""
    @State private var address = ""
    @State private var destination: (remote:String,path:String)?
    @State private var hovering = false
    @State private var copied: RemoteSelection?
    @State var items: [RemoteItem] = []
    @State var selection: Set<String> = []
    @State var busy = false
    @State var error: String?
    @State var adding = false
    @State var type = "sftp"
    @State var name = ""
    @State var host = ""
    @State var user = ""
    @State var password = ""
    @State var port = ""
    @State var key = ""
    @State var native = "smb://"
    var chosen: [RemoteItem] { items.filter { selection.contains($0.id) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            ToolHeader(title: "服务器与云存储")
            HStack {
                Picker("连接", selection: $selected) { Text("选择连接").tag(""); ForEach(remotes, id: \.self) { Text($0).tag($0) } }.frame(width: 230).onChange(of: selected) { _, _ in path = ""; load() }
                Button { adding.toggle() } label: { Label("添加", systemImage: "plus") }
                Button("云服务向导…") { do { try RemoteEngine.configurationWizard() } catch { self.error = error.localizedDescription } }
                Button("刷新连接") { refreshRemotes() }
                if !selected.isEmpty {
                    Button("在主窗格打开") {
                        app.activePane.navigate(RemoteLocation(remote: selected, path: path).url)
                        app.sheet = nil
                    }
                }
                Spacer(); if busy { ProgressView().controlSize(.small) }
            }
            if adding { connectionForm }
            else if selected.isEmpty { emptyState }
            else { remoteBrowser }
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).lineLimit(5) }
        }.padding(24).frame(width: 940, height: 680).onAppear { refreshRemotes() }
    }
    var emptyState: some View { VStack(spacing: 20) {
        ContentUnavailableView("连接你的存储空间", systemImage: "network" )
        HStack { TextField("smb://server/share", text: $native); Button("系统连接") { if let url = URL(string: native), ["smb", "afp", "nfs"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) } else { error = "请输入 smb://、afp:// 或 nfs:// 地址。" } } }
    } }
    var connectionForm: some View { Form {
        Picker("类型", selection: $type) { Text("SFTP").tag("sftp"); Text("FTP").tag("ftp"); Text("WebDAV").tag("webdav"); Text("S3 / 兼容存储").tag("s3") }
        TextField("连接标识（英文）", text: $name)
        TextField(type == "webdav" || type == "s3" ? "服务 URL / Endpoint" : "主机地址", text: $host)
        TextField(type == "s3" ? "Access Key ID" : "用户名", text: $user)
        SecureField(type == "s3" ? "Secret Access Key" : "密码（可留空使用 SSH Agent）", text: $password)
        if type == "sftp" || type == "ftp" { TextField("端口（默认端口可留空）", text: $port) }
        if type == "sftp" { TextField("私钥路径（可选）", text: $key) }
        HStack { Button("取消") { adding = false; password = "" }; Spacer(); Button("保存连接") { saveConnection() }.buttonStyle(.borderedProminent).disabled(name.isEmpty || host.isEmpty || busy) }
    }.formStyle(.grouped) }
    var remoteBrowser: some View { VStack(spacing: 10) {
        HStack {
            Button { var parts = path.split(separator: "/"); if !parts.isEmpty { parts.removeLast() }; path = (path.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/"); load() } label: { Image(systemName: "arrow.up") }
            TextField("远程路径", text: $address).onSubmit { path = address; load() }
            Button { load() } label: { Image(systemName: "arrow.clockwise") }
        }
        if let destination {
            HStack {
                Label("复制到 " + RemoteEngine.endpoint(destination.remote,destination.path),systemImage:"tray.and.arrow.down")
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { self.destination = nil } label: { Image(systemName:"xmark.circle") }.buttonStyle(.plain)
            }.padding(8).background(Color.accentColor.opacity(hovering ? 0.24 : 0.07),in:RoundedRectangle(cornerRadius:7))
                .onDrop(of:[RemoteDrag.type],isTargeted:$hovering) { providers in
                    guard let provider = providers.first else { return false }
                    provider.loadDataRepresentation(forTypeIdentifier:RemoteDrag.type) { data,_ in
                        Task { @MainActor in
                            guard let data, let source = app.hub.remoteDrag.take(data) else { return }
                            pasteRemote(source,to:destination.remote,folder:destination.path)
                        }
                    }
                    return true
                }
        }
        Table(items, selection: $selection) {
            TableColumn("名称") { i in Label(i.Name, systemImage: i.IsDir ? "folder.fill" : "doc").onDrag { dragProvider(i) } }
            TableColumn("大小") { i in Text(i.IsDir ? "—" : ByteCountFormatter.string(fromByteCount: i.Size, countStyle: .file)) }.width(100)
            TableColumn("修改日期") { i in Text(i.ModTime?.prefix(19).replacingOccurrences(of: "T", with: " ") ?? "—").font(.caption).foregroundStyle(.secondary) }.width(160)
        }.contextMenu(forSelectionType: String.self) { ids in
            Button("下载到当前窗格") { download(items.filter { ids.contains($0.id) }, to: app.activePane.url) }
            Button("复制远程项目") { copied = RemoteSelection(remote:selected,path:path,files:items.filter { ids.contains($0.id) }) }.disabled(ids.isEmpty)
            Button("重命名…") { if let id = ids.first, let item = items.first(where: { $0.id == id }) { rename(item) } }
            Button("复制远程路径") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(items.filter { ids.contains($0.id) }.map { RemoteEngine.endpoint(selected, RemoteEngine.child(path, $0.Name)) }.joined(separator: "\n"), forType: .string) }
        } primaryAction: { ids in if let id = ids.first, let item = items.first(where: { $0.id == id }) { if item.IsDir { path = RemoteEngine.child(path, item.Name); load() } else { download([item], to: app.activePane.url) } } }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard !busy, !selected.isEmpty else { return false }
            let remote = selected, folder = path
            receiveFiles(providers) { upload($0, to:remote, folder:folder) }
            return true
        }
        HStack {
            Text("\(items.count) 个项目").font(.caption).foregroundStyle(.secondary)
            Menu("远程复制") {
                Button("将当前目录设为拖放目标") { destination = (selected,path) }
                Button("复制所选项目") { copied = RemoteSelection(remote:selected,path:path,files:chosen) }.disabled(chosen.isEmpty)
                if let copied {
                    Button("粘贴来自 " + copied.remote + " 的 " + String(copied.files.count) + " 个项目") { pasteRemote(copied,to:selected,folder:path) }
                    Button("清除复制记录") { self.copied = nil }
                }
            }.fixedSize()
            Spacer(); Button("新建文件夹") { mkdir() }
            Button("上传…") { let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = true; p.allowsMultipleSelection = true; if p.runModal() == .OK { upload(p.urls) } }
            Button("下载到…") { app.chooseFolder { download(chosen, to: $0) } }.disabled(chosen.isEmpty)
            Button("下载到当前窗格") { download(chosen, to: app.activePane.url) }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
        }.disabled(busy)
    } }
    func refreshRemotes() {
        busy = true; error = nil
        Task { let r = await Task.detached { Result { try RemoteEngine.remotes() } }.value; busy = false; switch r { case .success(let names): remotes = names; for name in names where !app.session.connections.contains(where: { $0.remote == name }) { app.session.connections.append(RemoteConnection(name: name, remote: name)) }; app.changed(); case .failure(let e): error = e.localizedDescription } }
    }
    func load() {
        address = path; items = []; selection = []
        let token = UUID(); loadGeneration = token
        guard !selected.isEmpty else { items = []; busy = false; return }; busy = true; error = nil; selection = []
        let remote = selected, p = path
        Task { let r = await Task.detached { Result { try RemoteEngine.list(remote: remote, path: p) } }.value; guard loadGeneration == token, selected == remote && path == p else { return }; busy = false; switch r { case .success(let entries): items = entries; case .failure(let e): items = []; error = e.localizedDescription } }
    }
    func saveConnection() {
        let name = name, type = type, password = password
        var options: [String: String] = [:]
        if type == "webdav" { options = ["url": host, "user": user, "vendor": "other"] }
        else if type == "s3" { options = ["provider": "Other", "endpoint": host, "access_key_id": user] }
        else { options = ["host": host, "user": user, "port": port]; if type == "sftp" { options["key_file"] = (key as NSString).expandingTildeInPath } }
        busy = true; error = nil
        Task { let r = await Task.detached { Result { try RemoteEngine.configure(name: name, type: type, options: options, password: password) } }.value; busy = false; switch r { case .success: adding = false; self.password = ""; remotes.append(name); selected = name; case .failure(let e): error = e.localizedDescription } }
    }
    func pasteRemote(_ source: RemoteSelection, to target:String, folder:String) {
        guard !target.isEmpty, !source.files.isEmpty else { return }
        app.enqueue("远程复制到 " + target, total:source.files.count) { job in
            defer { if selected == target && path == folder { load() } }
            for file in source.files {
                if job.cancelRequested { break }
                job.detail = file.Name
                let existing = try await Task.detached {
                    Set(try RemoteEngine.list(remote:target,path:folder).map(\.Name))
                }.value
                if job.cancelRequested { break }
                let args = try source.copyArguments(file,to:target,folder:folder,existing:existing)
                _ = try await Task.detached { try RemoteEngine.run(args) }.value
                job.completed += 1
            }
            return []
        }
    }
    func upload(_ urls: [URL]) { upload(urls, to:selected, folder:path) }
    func upload(_ urls: [URL], to remote: String, folder path: String) {
        guard !remote.isEmpty else { return }
        app.enqueue("上传远程文件", total: urls.count) { job in for url in urls { if job.cancelRequested { break }; job.detail = url.lastPathComponent; try await Task.detached { try RemoteEngine.upload(url, remote: remote, path: path) }.value; job.completed += 1 }; if selected == remote && self.path == path { load() }; return [] }
    }
    func download(_ entries: [RemoteItem], to folder: URL) {
        let remote = selected, path = path
        app.enqueue("下载远程文件", total: entries.count) { job in
            var undo: [UndoStep] = []
            do { for item in entries { if job.cancelRequested { break }; job.detail = item.Name; let url = try await Task.detached { try RemoteEngine.download(item, remote: remote, path: path, to: folder) }.value; undo.append(.trash(url)); job.completed += 1 } }
            catch { if !undo.isEmpty { app.undoRecords.append(UndoRecord(title: "部分远程下载", steps: undo)) }; throw error }; return undo
        }
    }
    func rename(_ item: RemoteItem) {
        guard let name = app.prompt("远程重命名", initial: item.Name) else { return }
        do { try FileEngine.validName(name); guard !items.contains(where: { $0.Name == name }) else { throw FindxError.message("远程名称已存在。") } } catch { self.error = error.localizedDescription; return }
        let remote = selected, p = path
        app.enqueue("远程重命名") { _ in _ = try await Task.detached { try RemoteEngine.run(["moveto", RemoteEngine.endpoint(remote, RemoteEngine.child(p, item.Name)), RemoteEngine.endpoint(remote, RemoteEngine.child(p, name)), "--immutable"]) }.value; load(); return [] }
    }
    func mkdir() {
        guard let name = app.prompt("远程新建文件夹") else { return }
        do { try FileEngine.validName(name) } catch { self.error = error.localizedDescription; return }
        let remote = selected, p = path
        app.enqueue("远程新建文件夹") { _ in _ = try await Task.detached { try RemoteEngine.run(["mkdir", RemoteEngine.endpoint(remote, RemoteEngine.child(p, name))]) }.value; load(); return [] }
    }
    func dragProvider(_ item: RemoteItem) -> NSItemProvider {
        let provider = NSItemProvider(); provider.suggestedName = item.Name
        let remote = selected, p = path
        let files = selection.contains(item.id) ? chosen : [item]
        app.hub.remoteDrag.register(RemoteSelection(remote:remote,path:p,files:files),on:provider)
        provider.registerFileRepresentation(forTypeIdentifier: UTType.item.identifier, fileOptions: [], visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            DispatchQueue.global(qos: .userInitiated).async {
                do { let root = FileManager.default.temporaryDirectory.appendingPathComponent("FindxRemoteDrag"); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); let url = try RemoteEngine.download(item, remote: remote, path: p, to: root); progress.completedUnitCount = 1; completion(url, false, nil) }
                catch { completion(nil, false, error) }
            }; return progress
        }; return provider
    }
}

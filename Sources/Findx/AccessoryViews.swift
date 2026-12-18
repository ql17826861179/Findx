import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ColumnsView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: PaneModel
    @Environment(\.controlActiveState) private var controlActiveState
    var topClearance: CGFloat = 0
    @State var extra: [[FileItem]] = []
    @State var extraGroups: [[FileGroup]] = []
    @State var extraURLs: [URL] = []
    @State var metadataKey = ""
    @State var choices: [URL] = []
    @State var loading: Int?
    @State var generation = UUID()
    var columns: [[FileGroup]] { [pane.displayedGroups] + extraGroups }
    var customRulesKey: String { app.activeCustomSortRules.map { "\($0.field.rawValue):\($0.ascending ? 1 : 0)" }.joined(separator: ",") }
    var displayKey: String { "\(pane.tab.sort):\(pane.tab.ascending):\(pane.tab.grouping ?? .none):\(app.preferences.groupingDescending ?? false):\(pane.tab.showHidden):\(app.preferences.foldersFirst):\(customRulesKey):\(pane.kindRules)" }
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(columns.enumerated()), id: \.offset) { index, groups in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(groups) { group in
                                if group.id != "all" { FileGroupHeader(group: group, pane: pane).padding(.horizontal, 8) }
                                if pane.tab.collapsedGroups?.contains(group.id) != true {
                                ForEach(group.items) { item in
                                HStack(spacing: 6) {
                                    FileIcon(url: item.url, size: FinderMetrics.columnIcon, isFolder: item.isFolder, revision: pane.presentationRevision)
                                    if pane.renameURL == item.url {
                                        InlineRename(pane: pane, item: item, size: FinderMetrics.columnText).frame(maxWidth: .infinity).frame(height: 18)
                                    } else {
                                        Text(item.name).font(.system(size: FinderMetrics.columnText, weight: .regular)).lineLimit(1).fileTint(app.colors(for:item))
                                    }
                                    Spacer(minLength: 3)
                                    if item.isFolder { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary) }
                                }.padding(.horizontal, 15).frame(height: FinderMetrics.fileRowHeight).background(choices.contains(item.url) || pane.renderedSelection.contains(item.url) ? (controlActiveState != .inactive ? app.accent.opacity(0.15) : FindxAppearance.inactiveSelection) : .clear).contentShape(Rectangle())
                                .fileClick(item.url, select: { choose(item, column: index) }, open: { app.open(item, pane: pane) })
                                .contextMenu { FileContextMenu(pane: pane, urls: [item.url], columnItem: item) }
                                .onDrag {
                                    app.windowCoordinator?.floatingShelf.beginDrag(from: app)
                                    if item.isRemote, let loc = item.url.remoteLocation {
                                        let provider = NSItemProvider(); provider.suggestedName = item.name
                                        app.hub.remoteDrag.register(RemoteSelection(remote: loc.remote, path: loc.parent.path, files: [item.remoteItem]), on: provider)
                                        return provider
                                    }
                                    return NSItemProvider(object: item.url as NSURL)
                                }
                                }
                                }
                            }
                        }.padding(.top, FinderMetrics.fileTopInset + topClearance).padding(.bottom, 5)
                    }.frame(width: FinderMetrics.columnWidth)
                    .contentShape(Rectangle())
                    .contextMenu {
                        FolderMenuContents(pane: pane, folder: index > 0 && index <= extraURLs.count ? extraURLs[index-1] : pane.url)
                    }
                    Divider()
                }
            }
        }
        .contentShape(Rectangle())
        .contextMenu { FolderMenuContents(pane: pane, folder: extraURLs.last ?? pane.url) }
        .onChange(of: pane.renderedTab.path) { _, _ in extra = []; extraGroups = []; extraURLs = []; choices = []; loading = nil; generation = UUID() }
        .task(id: displayKey + "-\(pane.presentationRevision)") {
            let needsTags = pane.needsTags
            let key = "\(pane.tab.showHidden):\(needsTags):\(pane.presentationRevision)"
            if metadataKey != key {
                let urls = extraURLs, hidden = pane.tab.showHidden, tags = needsTags, token = generation
                let items = await Task.detached(priority: .userInitiated) {
                    urls.map { url in
                        if let remote = url.remoteLocation {
                            return ((try? RemoteEngine.list(location: remote)) ?? []).filter { hidden || !$0.isHidden }
                        }
                        return (try? FileEngine.list(url, hidden: hidden, readTags: tags)) ?? []
                    }
                }.value
                guard !Task.isCancelled, generation == token, urls == extraURLs else { return }; extra = items; metadataKey = key
            }
            await regroup()
        }
    }
    func choose(_ item: FileItem, column: Int) {
        app.focus(pane)
        pane.selectColumnItem(item)
        if item.isFolder, choices.last == item.url, choices.count == column + 1,
           loading == column || extraURLs.last == item.url { return }
        choices = Array(choices.prefix(column)) + [item.url]
        let token = UUID(); generation = token
        guard item.isFolder else {
            extra = Array(extra.prefix(column))
            extraGroups = Array(extraGroups.prefix(column))
            extraURLs = Array(extraURLs.prefix(column))
            loading = nil; return
        }
        loading = column
        Task {
            let hidden = pane.tab.showHidden, tags = pane.needsTags
            let result = await Task.detached { Result {
                if let remote = item.url.remoteLocation {
                    return try RemoteEngine.list(location: remote).filter { hidden || !$0.isHidden }
                }
                return try FileEngine.list(item.url, hidden: hidden, readTags: tags)
            } }.value
            guard generation == token else { return }
            if case .success(let items) = result {
                extra = Array(extra.prefix(column)) + [items]
                extraURLs = Array(extraURLs.prefix(column)) + [item.url]
                await regroup()
            }
            else if case .failure(let error) = result { app.notice = error.localizedDescription }
            if generation == token { loading = nil }
        }
    }
    func regroup() async {
        let snapshot = extra, sort = pane.tab.sort, ascending = pane.tab.ascending, folders = app.preferences.foldersFirst, customRules = app.activeCustomSortRules, mode = pane.tab.grouping ?? .none, groupDesc = app.preferences.groupingDescending ?? false, rules = pane.kindRules, token = generation, key = displayKey
        let groups = await Task.detached(priority: .userInitiated) {
            snapshot.map { items in
                let sorted = customRules.isEmpty
                    ? FileItem.sorted(items, by: sort, ascending: ascending, foldersFirst: folders)
                    : FileItem.sorted(items, rules: customRules, foldersFirst: folders)
                return FileGrouping.sections(sorted, mode: mode, rules: rules, descending: groupDesc)
            }
        }.value
        guard !Task.isCancelled, generation == token, snapshot == extra, key == displayKey else { return }; extraGroups = groups
    }
}
struct InspectorView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: PaneModel
    @Environment(\.controlActiveState) private var controlActiveState
    @State var metadata: FileItem?
    @State private var permissions: String?
    var item: FileItem? { metadata?.url == pane.selected.first?.url && metadata?.modified == pane.selected.first?.modified ? metadata : pane.selected.first }
    @ViewBuilder var body: some View {
        if let document = app.inlineEditor, app.inlineSource == item?.url {
            TextEditorPane(document: document, documents: app.hub.editors, compact: true) { app.inlineEditor = nil; app.inlineSource = nil }
        } else { metadataView }
    }
    var metadataView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("预览与信息").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button { app.preferences.showInspector = false } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if let item {
                if item.isRemote {
                    FileIcon(url: item.url, size: 90, isFolder: item.isFolder, revision: pane.presentationRevision).frame(maxWidth: .infinity).padding(.vertical, 32)
                    Text(item.name).font(.system(size: 15, weight: .semibold)).textSelection(.enabled)
                    Text(item.kind).font(.system(size: 11)).foregroundStyle(.secondary)
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                        info("大小", item.sizeText)
                        if item.modified != .distantPast { info("修改", item.modified.formatted(date: .numeric, time: .shortened)) }
                    }
                    Text(item.url.remoteLocation?.displayPath ?? item.url.absoluteString).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let loc = item.url.remoteLocation {
                        let selection = RemoteSelection(remote: loc.remote, path: loc.parent.path, files: [item.remoteItem])
                        HStack {
                            Button("打开") { app.open(item, pane: pane) }
                            Button("下载到…") { app.chooseFolder { app.downloadRemote(selection, to: $0) } }
                        }.controlSize(.small)
                    }
                    if pane.selection.count > 1 { Text("共选择 \(pane.selection.count) 个项目").font(.caption).foregroundStyle(.secondary) }
                } else {
                    if !item.isDirectory { QuickLookView(url: item.url, revision: item.modified).frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)).id(item.url) }
                    else { FileIcon(url: item.url, size: 90, isFolder: item.isFolder, revision: pane.presentationRevision).frame(maxWidth: .infinity).padding(.vertical, 32) }
                    Text(item.name).font(.system(size: 15, weight: .semibold)).textSelection(.enabled)
                    Text(item.kind).font(.system(size: 11)).foregroundStyle(.secondary)
                    Menu("文件图标") { Button("设置文件图标…") { app.chooseFileIcon(pane.selected.map(\.url)) }; Button("还原默认图标") { app.changeFileIcon(pane.selected.map(\.url), source: nil) } }.controlSize(.small)
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                        info("大小", item.sizeText)
                        info("创建", item.created.formatted(date: .numeric, time: .shortened))
                        info("修改", item.modified.formatted(date: .numeric, time: .shortened))
                        if let permissions { info("权限", permissions) }
                        info("标签", item.tags.joined(separator: ", "))
                        if let cloud = item.cloudStatus { info("iCloud", cloud) }
                    }
                    Text(item.url.path).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("打开") { app.open(item, pane: pane) }
                        ShareLink(item: item.url) { Image(systemName: "square.and.arrow.up") }
                        Button { app.stash([item.url]) } label: { Image(systemName: "tray.and.arrow.down") }
                    }.controlSize(.small)
                    if !item.isDirectory, TextFileEngine.canEdit(item.url) { Button("编辑文本／Markdown") { app.editText(item.url, inline: true) }.controlSize(.small) }
                    if !item.isDirectory, MediaEngine.isImage(item.url) || MediaEngine.isPDF(item.url) { Menu("图像与 PDF") { MediaMenu(urls: pane.selected.map(\.url)) }.controlSize(.small) }
                    if pane.selection.count > 1 { Text("共选择 \(pane.selection.count) 个项目").font(.caption).foregroundStyle(.secondary) }
                }
            } else {
                Spacer()
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 38, weight: .ultraLight)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }.padding(14).background(.background.opacity(0.7), ignoresSafeAreaEdges: [])
        .foregroundStyle(controlActiveState == .inactive ? FindxAppearance.textInactive : Color.primary)
        .saturation(controlActiveState == .inactive ? 0.35 : 1)
        .task(id: pane.selected.first) {
            metadata = nil; permissions = nil
            guard let first = pane.selected.first, !first.isRemote else { return }
            let url = first.url
            let result = await Task.detached(priority: .userInitiated) {
                let file = FileItem(url, rich: true)
                let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).map { String(format: "%o", $0.intValue) }
                return (file, mode)
            }.value
            guard !Task.isCancelled, pane.selected.first?.url == url else { return }; metadata = result.0; permissions = result.1
        }
    }
    func info(_ title: String, _ value: String) -> some View { GridRow { Text(title).foregroundStyle(.secondary); Text(value.isEmpty ? "—" : value).textSelection(.enabled).lineLimit(2) }.font(.system(size: 10)) }
}
struct ShelfView: View {
    var floating = false
    @EnvironmentObject var app: AppModel
    @Environment(\.controlActiveState) private var controlActiveState
    @State var targeted = false
    @State var selection: Set<String> = []
    @State var linkSelection: Set<UUID> = []
    var links: [StashedLink] { app.session.stashLinks ?? [] }
    var selected: [URL] {
        (selection.isEmpty ? app.session.stash : app.session.stash.filter { selection.contains($0) })
            .map { URL(fileURLWithPath:$0, isDirectory:false) }
    }
    var selectedLinks: [StashedLink] {
        linkSelection.isEmpty ? links : links.filter { linkSelection.contains($0.id) }
    }
    var totalCount: Int { app.session.stash.count + links.count }
    var body: some View {
        let windowActive = controlActiveState != .inactive
        Group {
            HStack(spacing: 12) {
                HStack(spacing: 7) { Label("暂存架", systemImage: "tray").font(.system(size: 11, weight: .medium)); Text("\(totalCount)").font(.system(size: 10)).foregroundStyle(windowActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(FindxAppearance.iconInactive)) }.foregroundStyle(windowActive ? Color.primary : FindxAppearance.textInactive).frame(width: 82, alignment: .leading)
                if totalCount == 0 { Spacer(minLength: 0) }
                else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 7) {
                            ForEach(app.session.stash, id: \.self) { path in
                                let url = URL(fileURLWithPath: path, isDirectory: false)
                                let isSelected = selection.contains(path)
                                HStack(spacing: 5) {
                                    FileIcon(url: url, size: 22)
                                    Text(url.lastPathComponent).font(.system(size: 11)).foregroundStyle(windowActive ? Color.primary : FindxAppearance.textInactive).lineLimit(1).frame(maxWidth: 120)
                                    Button { app.session.stash.removeAll { $0 == path }; selection.remove(path); app.changed() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(.tertiary) }.buttonStyle(.plain)
                                }.padding(7).background(isSelected ? (windowActive ? app.accent.opacity(0.15) : FindxAppearance.inactiveSelection) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                                .fileClick(url, select: {
                                    if !selection.insert(path).inserted { selection.remove(path) }
                                }, open: { PreviewController.shared.show([url]) })
                                .onDrag { NSItemProvider(object: url as NSURL) }
                            }
                            ForEach(links) { link in
                                let parsed = URL(string: link.url)
                                let isSelected = linkSelection.contains(link.id)
                                HStack(spacing: 5) {
                                    Image(systemName: "link.circle.fill").font(.system(size: 16)).foregroundStyle(windowActive ? app.accent : FindxAppearance.iconInactive)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(link.title).font(.system(size: 11)).foregroundStyle(windowActive ? Color.primary : FindxAppearance.textInactive).lineLimit(1)
                                        if let host = parsed?.host { Text(host).font(.system(size: 9)).foregroundStyle(windowActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(FindxAppearance.iconInactive)).lineLimit(1) }
                                    }.frame(maxWidth: 130, alignment: .leading)
                                    Button { app.removeStashedLink(link.id); linkSelection.remove(link.id) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(.tertiary) }.buttonStyle(.plain)
                                }.padding(7).background(isSelected ? (windowActive ? app.accent.opacity(0.15) : FindxAppearance.inactiveSelection) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                                .onTapGesture {
                                    if !linkSelection.insert(link.id).inserted { linkSelection.remove(link.id) }
                                }
                                .contextMenu {
                                    Button("下载到当前窗格") { app.downloadStashedLinks([link], to: app.activePane.url) }
                                    Button("下载到…") { app.chooseFolder { app.downloadStashedLinks([link], to: $0) } }
                                    if let parsed { Button("在浏览器中打开") { NSWorkspace.shared.open(parsed) } }
                                    Button("复制链接") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link.url, forType: .string) }
                                    Button("移除") { app.removeStashedLink(link.id) }
                                }
                                .onDrag { parsed.map { NSItemProvider(object: $0 as NSURL) } ?? NSItemProvider(object: link.url as NSString) }
                            }
                        }
                    }
                }
                Menu {
                    let selected = self.selected
                    let links = self.selectedLinks
                    Button(floating ? "收起浮动暂存架" : "浮动暂存架") { app.windowCoordinator?.floatingShelf.toggle(app) }
                    Button("添加选中的文件") { app.stash(app.activePane.selected.map(\.url)) }
                    Button("从剪贴板收集") { collectClipboard() }
                    Divider()
                    Button("复制到当前窗格") { app.transfer(selected, to: app.activePane.url, move: false) }.disabled(selected.isEmpty)
                    Button("移动到当前窗格") { app.transfer(selected, to: app.activePane.url, move: true) }.disabled(selected.isEmpty)
                    Button("复制到其他位置…") { app.chooseFolder { app.transfer(selected, to: $0, move: false) } }.disabled(selected.isEmpty)
                    Button("移动到其他位置…") { app.chooseFolder { app.transfer(selected, to:$0, move:true) } }.disabled(selected.isEmpty)
                    if !links.isEmpty {
                        Divider()
                        Button("下载链接到当前窗格") { app.downloadStashedLinks(links, to: app.activePane.url) }
                        Button("下载链接到…") { app.chooseFolder { app.downloadStashedLinks(links, to: $0) } }
                    }
                    Divider()
                    Button("批量重命名…") { app.shelfRenameInputs = selected; app.sheet = .shelfRename }.disabled(selected.isEmpty || app.sheet != nil)
                    Button("计算与比较哈希值…") { app.hashes(selected) }.disabled(selected.isEmpty || app.sheet != nil)
                    ShareLink(items: selected) { Text("分享") }.disabled(selected.isEmpty)
                    Button("清空暂存架") { app.session.stash = []; app.session.stashLinks = nil; selection = []; linkSelection = []; app.changed() }.disabled(totalCount == 0)
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)).foregroundStyle(windowActive ? FindxAppearance.icon : FindxAppearance.iconInactive) }.menuStyle(.borderlessButton).fixedSize()
            }.padding(.horizontal, 12).frame(height: 42)
                .background(FindxAppearance.sidebar)
                .overlay(alignment: .top) { Rectangle().fill(FindxAppearance.divider).frame(height: FindxAppearance.dividerWidth) }
                .onChange(of: app.session.stash) { _, paths in selection.formIntersection(paths) }
                .onChange(of: links) { _, next in linkSelection.formIntersection(next.map(\.id)) }
                .overlay { if targeted { Rectangle().strokeBorder(app.accent, lineWidth: 2) } }
                .onDrop(of: [.fileURL, .url, .utf8PlainText, .png, .tiff], isTargeted: $targeted) { providers in
                    receiveFiles(providers) { app.stash($0) }
                    for provider in providers where !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                                if let url = object as? URL, ShelfStorage.isRemoteWebURL(url) {
                                    Task { @MainActor in app.stash([url]) }
                                }
                            }
                        } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                                if let text = object as? String {
                                    let found = ShelfStorage.extractRemoteLinks(from: text)
                                    if !found.isEmpty { Task { @MainActor in app.stash(found) } }
                                }
                            }
                        } else if provider.canLoadObject(ofClass: NSImage.self) {
                            _ = provider.loadObject(ofClass: NSImage.self) { object, _ in if let image = object as? NSImage { Task { @MainActor in storeImage(image) } } }
                        }
                    }
                    return true
                }
        }
    }
    func collectClipboard() {
        if let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { app.stash(urls) }
        else if let webURLs = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: nil) as? [URL])?.filter({ ShelfStorage.isRemoteWebURL($0) }), !webURLs.isEmpty { app.stash(webURLs) }
        else if let text = NSPasteboard.general.string(forType: .string), !ShelfStorage.extractRemoteLinks(from: text).isEmpty { app.stash(ShelfStorage.extractRemoteLinks(from: text)) }
        else if let image = NSImage(pasteboard: .general) { storeImage(image) }
        else { app.notice = "剪贴板中没有文件、链接或图片。" }
    }
    func storeImage(_ image: NSImage) {
        guard let pixels = image.cgImage(forProposedRect:nil, context:nil, hints:nil) else {
            app.notice = "图片无法读取。"; return
        }
        Task {
            do {
                let file = try await Task.detached(priority:.userInitiated) {
                    try ShelfStorage.image(pixels, in:Persistence.root.appendingPathComponent("Shelf",isDirectory:true))
                }.value
                app.stash([file])
            } catch { app.notice = error.localizedDescription }
        }
    }
}

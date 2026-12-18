import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum SearchRevealDestination: String, CaseIterable, Identifiable {
    case current, tab, window
    var id: String { rawValue }
    var title: String { switch self { case .current: "当前窗格"; case .tab: "新标签页"; case .window: "新窗口" } }
}
enum SearchPin: String, CaseIterable {
    case automatic, keepOpen, onTop
    var title: String { switch self { case .automatic: "自动隐藏"; case .keepOpen: "保持打开"; case .onTop: "保持置顶" } }
    var next: Self { switch self { case .automatic: .keepOpen; case .keepOpen: .onTop; case .onTop: .automatic } }
}
@MainActor final class SpotlightSearchModel: ObservableObject {
    @Published var request: SearchSpecification
    @Published var selectedSaved: UUID?
    @Published var error: String?
    @Published var loading = false
    @Published var observing = false
    @Published var truncated = false
    @Published var preview = true
    @Published var iconSize: CGFloat = 24
    @Published var pin = SearchPin.automatic
    @Published var destination = SearchRevealDestination.current
    @Published var focusRequest = 0
    @Published var syntaxOverride: SearchSyntax?
    @Published var deleted: [SavedSearch] = []
    let pane = PaneModel(PaneState(path:"/"))
    private weak var hub: SessionHub?
    private var subscriptions: Set<AnyCancellable> = []
    private var queryTask: Task<Void,Never>?
    private var debounceTask: Task<Void,Never>?
    private var generation = UUID()
    private var lastSignature: Signature?
    private(set) var lastRoots: [String] = []
    private struct Signature: Equatable { var request: SearchSpecification; var roots: [String]; var syntax: SearchSyntax }
    var syntax: SearchSyntax { syntaxOverride ?? hub?.state.searchLibrary?.syntax ?? SearchSyntax() }
    init(hub: SessionHub) {
        self.hub = hub; request = hub.state.searchLibrary?.lastRequest ?? SearchSpecification(); syntaxOverride = hub.state.searchLibrary?.lastSyntax
        pane.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in:&subscriptions)
    }
    deinit { queryTask?.cancel();debounceTask?.cancel() }
    func roots(_ app: AppModel) throws -> [String] { try request.roots(folder:app.activePane.url.path,workspace:app.panes.flatMap { $0.state.tabs.map(\.path) }) }
    func schedule(_ app: AppModel) {
        debounceTask?.cancel()
        guard request.hasCondition else { cancel(); pane.items = []; pane.selection = []; error = nil; return }
        if let roots = try? roots(app), lastSignature == Signature(request:request,roots:roots,syntax:syntax), error == nil { return }
        debounceTask = Task { [weak self,weak app] in
            try? await Task.sleep(nanoseconds:250_000_000)
            guard !Task.isCancelled,let self,let app else { return }; run(app)
        }
    }
    func run(_ app: AppModel) {
        debounceTask?.cancel(); debounceTask = nil; queryTask?.cancel(); let token = UUID(); generation = token
        do {
            let expression = try request.expression(syntax:syntax), roots = try roots(app), hidden = request.showHidden
            lastRoots = roots; lastSignature = Signature(request:request,roots:roots,syntax:syntax)
            var library = app.searchLibrary; library.lastRequest = request; library.lastSyntax = syntax
            for path in roots.reversed() { library.recentLocations.removeAll { $0 == path }; library.recentLocations.insert(path,at:0) }; library.recentLocations = Array(library.recentLocations.prefix(30)); app.searchLibrary = library
            loading = true; observing = true; error = nil; truncated = false
            queryTask = Task { [weak self] in
                do {
                    for try await result in SpotlightEngine.updates(expression:expression,roots:roots,includeHidden:hidden) {
                        guard !Task.isCancelled,let self,generation == token else { return }
                        let next = await Task.detached(priority: .userInitiated) { DirectorySnapshot(result.files) }.value
                        guard !Task.isCancelled, generation == token else { return }
                        pane.install(next); truncated = result.truncated; loading = false
                    }
                } catch {
                    guard !Task.isCancelled,let self,generation == token else { return }; loading = false; observing = false; self.error = error.localizedDescription
                }
            }
        } catch { loading = false; observing = false; self.error = error.localizedDescription }
    }
    func cancel() { generation = UUID(); debounceTask?.cancel(); debounceTask = nil; queryTask?.cancel(); queryTask = nil; loading = false; observing = false }
    func load(_ record: SavedSearch, app: AppModel) { request = record.specification; syntaxOverride = record.syntax; selectedSaved = record.id; run(app) }
    func save(_ app: AppModel, copy: Bool = false) {
        do {
            _ = try request.expression(syntax:syntax); let roots = try roots(app)
            let old = app.searchLibrary.saved.first { $0.id == selectedSaved }
            guard let name = app.searchModal({ app.prompt("保存搜索",initial:old?.name ?? (request.name.isEmpty ? request.kind.title : request.name)) })?.trimmingCharacters(in:.whitespacesAndNewlines),!name.isEmpty else { return }
            guard name.count <= 120 else { throw FindxError.message("搜索名称不能超过 120 个字符。") }
            var record = SavedSearch(name:name,specification:request,roots:roots,syntax:syntax), library = app.searchLibrary
            if !copy,let old,let index = library.saved.firstIndex(where:{$0.id == old.id}) { record.id = old.id; library.saved[index] = record }
            else { guard library.saved.count < 256 else { throw FindxError.message("最多可保存 256 个搜索。") }; library.saved.append(record) }
            try library.validate(); app.searchLibrary = library; selectedSaved = record.id
        } catch { self.error = error.localizedDescription }
    }
    func delete(_ id: UUID, app: AppModel) {
        var library = app.searchLibrary; guard let record = library.saved.first(where:{$0.id == id}) else { return }
        deleted.append(record); deleted = Array(deleted.suffix(10)); library.saved.removeAll {$0.id == id}; app.searchLibrary = library; if selectedSaved == id { selectedSaved = nil }
    }
    func undoDelete(_ app: AppModel) {
        guard let record = deleted.last else { return }; var library = app.searchLibrary
        guard library.saved.count < 256,!library.saved.contains(where:{$0.id == record.id}) else { return }; library.saved.append(record); app.searchLibrary = library; deleted.removeLast()
    }
    func chooseFolders(_ app: AppModel) {
        let chooser = NSOpenPanel(); chooser.canChooseFiles = false; chooser.canChooseDirectories = true; chooser.allowsMultipleSelection = true
        chooser.directoryURL = app.activePane.url
        if app.searchModal({chooser.runModal()}) == .OK { request.paths = chooser.urls.map(\.path); request.scope = .custom }
    }
    func reveal(_ file: FileItem, app: AppModel, destination: SearchRevealDestination? = nil) {
        if let windows = app.windowCoordinator { windows.revealSearchResult(file,destination:destination ?? self.destination,from:app) }
        else { let folder = file.isFolder ? file.url : file.url.deletingLastPathComponent(); if (destination ?? self.destination) == .tab { app.activePane.newTab(folder) } else { app.activePane.navigate(folder) }; if !file.isFolder { app.activePane.selection = [file.url] } }
        app.hub.searchPanel?.completeAction()
    }
    func open(_ file: FileItem, app: AppModel) { if file.isFolder { reveal(file,app:app) } else { app.open(file); app.hub.searchPanel?.completeAction() } }
    func copy(_ app: AppModel, move: Bool = false) { app.copyURLs(pane.selected.map(\.url),move:move) }
    func context(_ files: [FileItem], menu: NSMenu, app: AppModel) {
        guard !files.isEmpty else { return }
        let urls = files.map(\.url)
        func add(_ title: String,_ callback:@escaping ()->Void) { menu.addItem(FileMenuItem(title:title,callback:callback)) }
        add("打开") { files.forEach { self.open($0,app:app) } }
        if let first = files.first { add("显示所在位置") { self.reveal(first,app:app) }; add("在新标签页中显示") { self.reveal(first,app:app,destination:.tab) }; add("在新窗口中显示") { self.reveal(first,app:app,destination:.window) } }
        add("快速查看") { app.searchModal { PreviewController.shared.show(urls) } }; menu.addItem(.separator())
        add("复制") { self.copy(app) }; add("剪切") { self.copy(app,move:true) }
        add("复制到…") { app.searchModal { app.chooseFolder { app.transfer(urls,to:$0,move:false) } } }; add("移动到…") { app.searchModal { app.chooseFolder { app.transfer(urls,to:$0,move:true) } } }
        add("复制路径") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(urls.map(\.path).joined(separator:"\n"),forType:.string) }
        add("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        add("添加到暂存架") { app.stash(urls) }
    }
}
@MainActor final class SpotlightPanel: NSObject,NSWindowDelegate {
    let model: SpotlightSearchModel
    let window: NSPanel
    private weak var hub: SessionHub?
    private weak var source: AppModel?
    var sourceApp: AppModel? { source }
    private var observations: Set<AnyCancellable> = []
    private var modalDepth = 0
    func modal<T>(_ action:()->T) -> T { modalDepth += 1;defer {modalDepth -= 1};return action() }
    init(hub: SessionHub) {
        self.hub = hub; model = SpotlightSearchModel(hub:hub)
        window = NSPanel(contentRect:NSRect(x:0,y:0,width:1080,height:700),styleMask:[.titled,.closable,.resizable,.utilityWindow],backing:.buffered,defer:false)
        super.init(); window.title = "Findx 搜索"; window.identifier = NSUserInterfaceItemIdentifier("Findx-Spotlight"); window.isReleasedWhenClosed = false; window.delegate = self
        window.minSize = NSSize(width:850,height:550); window.setFrameAutosaveName("Findx.Spotlight"); window.center()
        model.$pin.sink { [weak self] pin in self?.window.hidesOnDeactivate = pin == .automatic; self?.window.level = pin == .onTop ? .floating : .normal }.store(in:&observations)
        model.pane.onSelectionChange = { [weak self] pane in
            guard let self else { return }
            self.source?.updatePreviewIfVisible(pane.selected, window: self.window)
        }
    }
    func show(from app: AppModel, saved: SavedSearch? = nil) {
        source = app
        window.contentView = NSHostingView(rootView: SpotlightTool(search:model).environmentObject(app))
        if let saved { model.load(saved,app:app) } else if model.request.hasCondition { model.run(app) }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); model.focusRequest += 1
    }
    func completeAction() { if model.pin == .automatic { window.orderOut(nil); model.cancel();hub?.searchIsKey = false } }
    func windowDidBecomeKey(_ notification: Notification) { hub?.searchIsKey = true }
    func windowDidResignKey(_ notification: Notification) { hub?.searchIsKey = false;if model.pin == .automatic,modalDepth == 0,NSApp.modalWindow == nil,window.attachedSheet == nil { window.orderOut(nil);model.cancel() } }
    func windowWillClose(_ notification: Notification) { model.cancel(); hub?.searchIsKey = false }
    func close() { model.cancel(); window.close() }
    func refreshAfterFileOperation() { if window.isVisible,model.request.hasCondition,let source { model.run(source) } }
}

struct SpotlightTool: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var search: SpotlightSearchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tag = ""
    @State private var more = false
    @State private var syntaxEditor = false
    @State private var syntax = SearchSyntax()
    @FocusState private var nameFocused: Bool
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                Text("聚焦搜索").font(.headline)
                Spacer()
                Menu {
                    ForEach(app.searchLibrary.saved) { record in Button(record.name) { search.load(record,app:app) } }
                    Divider(); Button("保存当前搜索…") { search.save(app) }; Button("另存为…") { search.save(app,copy:true) }
                    if let id = search.selectedSaved { Button("删除当前已保存搜索") { search.delete(id,app:app) } }
                    Button("撤销删除") { search.undoDelete(app) }.disabled(search.deleted.isEmpty)
                } label: { Label("已保存搜索",systemImage:"bookmark") }.menuStyle(.borderlessButton).fixedSize()
                Button { search.preview.toggle() } label: { Image(systemName:"sidebar.right") }.help("预览")
                Button { search.pin = search.pin.next } label: { Image(systemName:"pin\(search.pin == .automatic ? "" : ".fill")").foregroundStyle(search.pin == .onTop ? Color.orange : search.pin == .keepOpen ? app.accent : .secondary) }.help(search.pin.title)
                Button { app.hub.searchPanel?.close() } label: { Image(systemName:"xmark") }.help("关闭搜索")
            }.buttonStyle(.borderless).padding(.horizontal,14).frame(height:38)
            VStack(spacing:8) {
                HStack { Text("名称").frame(width:36,alignment:.leading); TextField("文件名",text:$search.request.name).focused($nameFocused).onSubmit { search.run(app) }; Picker("匹配",selection:$search.request.nameMode) { ForEach(SearchNameMode.allCases) { Text($0.title).tag($0) } }.labelsHidden().frame(width:110); Button(search.observing ? "停止" : "搜索") { if search.observing { search.cancel() } else { search.run(app) } }.keyboardShortcut(.defaultAction).disabled(!search.request.hasCondition) }
                HStack { Text("内容").frame(width:36,alignment:.leading); TextField("文件内容",text:$search.request.content).onSubmit { search.run(app) }; Text("注释"); TextField("Finder 注释",text:$search.request.comment).onSubmit { search.run(app) } }
                HStack {
                    Picker("范围",selection:$search.request.scope) { ForEach(SearchScope.allCases) { Text($0.title).tag($0) } }.frame(width:205)
                    if search.request.scope == .custom {
                        Button("选择…") { search.chooseFolders(app) }
                        Menu { ForEach(app.searchLibrary.recentLocations,id:\.self) { path in Button(path) { search.request.paths = [path] } } } label: { Text(search.request.paths.isEmpty ? "选择文件夹" : search.request.paths.joined(separator:"、")).lineLimit(1).truncationMode(.middle) }.menuStyle(.borderlessButton)
                    }
                    Spacer(); Picker("种类",selection:$search.request.kind) { ForEach(SearchKind.allCases) { Text($0.title).tag($0) } }.frame(width:175)
                    Toggle("隐藏项目",isOn:$search.request.showHidden).toggleStyle(.checkbox)
                }
                if search.request.kind == .custom { HStack { TextField("扩展名，以逗号分隔",text:$search.request.extensions); TextField("统一类型标识符",text:$search.request.types) } }
                HStack {
                    Text("标签").frame(width:36,alignment:.leading)
                    ScrollView(.horizontal,showsIndicators:false) { HStack(spacing:5) { ForEach(search.request.tags,id:\.self) { value in HStack(spacing:4) { Text(value).lineLimit(1); Button { search.request.tags.removeAll {$0 == value} } label: { Image(systemName:"xmark.circle.fill") } }.padding(.horizontal,6).padding(.vertical,3).background(.quaternary,in:Capsule()) } } }
                    TextField("添加标签",text:$tag).frame(width:130).onSubmit { addTag() }; Button { addTag() } label: { Image(systemName:"plus") }.disabled(tag.trimmingCharacters(in:.whitespaces).isEmpty)
                    Picker("匹配标签",selection:$search.request.allTags) { Text("全部").tag(true); Text("任一").tag(false) }.labelsHidden().frame(width:80)
                }
                DisclosureGroup("更多条件",isExpanded:$more) {
                    VStack(spacing:8) {
                        HStack { Text("大小").frame(width:36,alignment:.leading); TextField("最小",text:$search.request.minimumSize); Text("至"); TextField("最大",text:$search.request.maximumSize); Picker("单位",selection:$search.request.sizeUnit) { ForEach(SearchSizeUnit.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(width:75) }
                        dateRow("创建",rule:$search.request.created); dateRow("修改",rule:$search.request.modified)
                        HStack { Button("关键字分隔符…") { syntax = search.syntax; syntaxEditor.toggle() }; Spacer(); Button("清除条件") { let scope = search.request.scope, paths = search.request.paths; search.request = SearchSpecification(); search.request.scope = scope; search.request.paths = paths; search.selectedSaved = nil } }
                        if syntaxEditor { HStack { TextField("或者",text:$syntax.or); TextField("并且",text:$syntax.and); TextField("排除前缀",text:$syntax.exclude); Button("应用") { applySyntax() } } }
                    }.padding(.top,5)
                }
            }.textFieldStyle(.roundedBorder).font(.system(size:12)).padding(.horizontal,14).padding(.bottom,10)
            if let error = search.error { Text(error).font(.system(size:11)).foregroundStyle(.red).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14).padding(.bottom,7) }
            HStack(spacing:0) {
                NativeFileList(pane:search.pane,overrides:FileListOverrides(open:{search.open($0,app:app)},menu:{search.context($0,menu:$1,app:app)}),iconSize:search.iconSize)
                if search.preview {
                    VStack(spacing:8) {
                        if let file = search.pane.selected.first {
                            QuickLookView(url:file.url,revision:file.modified).id(file.url)
                            Text(file.name).font(.system(size:12,weight:.medium)).lineLimit(2)
                            Text(file.url.deletingLastPathComponent().path).font(.system(size:10)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                            Button("显示所在位置") { search.reveal(file,app:app) }
                        } else { Spacer(); Image(systemName:"doc.text.magnifyingglass").font(.system(size:30,weight:.ultraLight)).foregroundStyle(.secondary); Spacer() }
                    }.padding(10).frame(width:245).transition(.move(edge:.trailing).combined(with:.opacity))
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            HStack(spacing:10) {
                if search.loading || search.pane.presenting { ProgressView().controlSize(.small) }
                Text("\(search.pane.items.count)\(search.truncated ? "+" : "") 个结果").font(.system(size:11)).foregroundStyle(.secondary)
                if search.truncated { Text("请缩小搜索范围").font(.system(size:11)).foregroundStyle(.secondary) }
                Spacer(); Image(systemName:"photo"); Slider(value:$search.iconSize,in:16...64,step:8).frame(width:90).help("图标尺寸")
                Picker("显示项目",selection:$search.destination) { ForEach(SearchRevealDestination.allCases) { Text($0.title).tag($0) } }.frame(width:180)
            }.padding(.horizontal,14).frame(height:34)
        }.frame(minWidth:850,minHeight:550).background(VisualEffect(material:.underWindowBackground)).tint(app.accent)
        .animation(reduceMotion ? nil : .easeInOut(duration:0.16), value:search.preview)
        .onChange(of:search.request) { _,_ in search.schedule(app) }
        .onChange(of:search.focusRequest) { _,_ in nameFocused = true }
        .onAppear { nameFocused = true }
        .onExitCommand { app.hub.searchPanel?.close() }
    }
    @ViewBuilder private func dateRow(_ title:String,rule:Binding<SearchDateRule>) -> some View {
        HStack { Text(title).frame(width:36,alignment:.leading); Picker(title,selection:rule.mode) { ForEach(SearchDateMode.allCases) { Text($0.title).tag($0) } }.labelsHidden().frame(width:135); if rule.wrappedValue.mode == .range { DatePicker("从",selection:rule.from,displayedComponents:.date); DatePicker("至",selection:rule.through,displayedComponents:.date) }; Spacer(minLength:0) }
    }
    private func addTag() { let value = tag.trimmingCharacters(in:.whitespacesAndNewlines); if !value.isEmpty,!search.request.tags.contains(value),search.request.tags.count < 32 { search.request.tags.append(value); tag = "" } }
    private func applySyntax() { do { try syntax.validate(); var library = app.searchLibrary; library.syntax = syntax; try library.validate(); app.searchLibrary = library; search.syntaxOverride = nil; search.run(app); syntaxEditor = false } catch { search.error = error.localizedDescription } }
}

struct SpotlightCommands: Commands {
    @ObservedObject var search: SpotlightSearchModel
    let app: AppModel
    func textAction(_ selector:Selector,otherwise:()->Void) { if NSApp.keyWindow?.firstResponder is NSTextView { NSApp.sendAction(selector,to:nil,from:nil) } else { otherwise() } }
    var body: some Commands {
        CommandGroup(replacing:.newItem) { Button("保存搜索…") { search.save(app) }.keyboardShortcut("s"); Button("关闭搜索") { app.hub.searchPanel?.close() }.keyboardShortcut("w") }
        CommandGroup(replacing:.pasteboard) {
            Button("复制") { textAction(#selector(NSText.copy(_:))) { search.copy(app) } }.keyboardShortcut("c")
            Button("剪切") { textAction(#selector(NSText.cut(_:))) { search.copy(app,move:true) } }.keyboardShortcut("x")
            Button("粘贴") { if NSApp.keyWindow?.firstResponder is NSTextView { NSApp.sendAction(#selector(NSText.paste(_:)),to:nil,from:nil) } }.keyboardShortcut("v")
            Button("全选") { textAction(#selector(NSText.selectAll(_:))) { search.pane.selection = Set(search.pane.displayedItems.map(\.url)) } }.keyboardShortcut("a")
        }
        CommandMenu("搜索") {
            Button("搜索") { search.run(app) }; Button("停止") { search.cancel() }.disabled(!search.observing)
            Button("聚焦名称") { search.focusRequest += 1 }.keyboardShortcut("f")
            Button("显示／隐藏预览") { search.preview.toggle() }.keyboardShortcut("p",modifiers:[.command,.option])
            Button("快速查看") { app.searchModal { PreviewController.shared.show(search.pane.selected.map(\.url)) } }
            Button("打开") { search.pane.selected.forEach { search.open($0,app:app) } }.keyboardShortcut(.downArrow,modifiers:.command)
            Button("显示所在位置") { if let file = search.pane.selected.first { search.reveal(file,app:app) } }
        }
    }
}
extension AppModel {
    var searchLibrary: SearchLibrary { get { session.searchLibrary ?? SearchLibrary() } set { session.searchLibrary = newValue; changed() } }
    func openSpotlight(_ saved: SavedSearch? = nil) { if hub.searchPanel == nil { hub.searchPanel = SpotlightPanel(hub:hub) }; hub.searchPanel?.show(from:self,saved:saved) }
    func searchModal<T>(_ action:()->T) -> T { if let panel = hub.searchPanel { return panel.modal(action) };return action() }
}

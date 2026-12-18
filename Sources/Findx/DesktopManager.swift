import AppKit
import Combine
import SwiftUI

enum FinderDesktopControl {
    static func isHidden() -> Bool {
        if let value = CFPreferencesCopyAppValue("CreateDesktop" as CFString, "com.apple.finder" as CFString) as? Bool {
            return !value
        }
        return false
    }

    static func setHidden(_ hidden: Bool) throws {
        let write = Process()
        write.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        write.arguments = ["write", "com.apple.finder", "CreateDesktop", "-bool", hidden ? "false" : "true"]
        try write.run()
        write.waitUntilExit()
        guard write.terminationStatus == 0 else {
            throw FindxError.message("无法更新访达桌面设置。")
        }
        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        restart.arguments = ["Finder"]
        try? restart.run()
        restart.waitUntilExit()
    }
}

@MainActor
final class DesktopModel: ObservableObject {
    let desktopURL: URL
    weak var coordinator: WorkspaceWindows?
    @Published var items: [FileItem] = []
    @Published var selection: Set<URL> = [] {
        didSet {
            if !selection.isEmpty {
                coordinator?.activeModel.updatePreviewIfVisible(items.filter { selection.contains($0.url) })
            }
        }
    }
    @Published var sort: SortMode = .name { didSet { resort() } }
    @Published var ascending = true { didSet { resort() } }
    @Published var foldersFirst = true { didSet { resort() } }
    let iconSize = FinderMetrics.desktopIcon
    @Published var showIcons = true

    private var rawItems: [FileItem] = []
    private var watcher: DispatchSourceFileSystemObject?
    private var refreshWork: DispatchWorkItem?
    private var generation = UUID()

    init(desktopURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true), coordinator: WorkspaceWindows? = nil) {
        self.desktopURL = desktopURL
        self.coordinator = coordinator
    }

    deinit {
        watcher?.cancel()
        refreshWork?.cancel()
    }

    func apply(preferences: Preferences) {
        sort = preferences.desktopSort ?? .name
        ascending = preferences.desktopAscending ?? true
        foldersFirst = preferences.desktopFoldersFirst ?? true
        showIcons = preferences.desktopShowIcons ?? true
    }

    func reload() {
        let token = UUID()
        generation = token
        let folder = desktopURL
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                (try? FileEngine.list(folder, hidden: false)) ?? []
            }.value
            guard generation == token else { return }
            rawItems = loaded
            resort()
            await watch(folder, token: token)
        }
    }

    func resort() {
        items = FileItem.sorted(rawItems, by: sort, ascending: ascending, foldersFirst: foldersFirst)
        let valid = Set(items.map(\.url))
        selection.formIntersection(valid)
    }

    private func watch(_ folder: URL, token: UUID) async {
        watcher?.cancel()
        watcher = nil
        let fd = await Task.detached(priority: .utility) { Darwin.open(folder.path, O_EVTONLY) }.value
        guard fd >= 0 else { return }
        guard generation == token else { close(fd); return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .attrib], queue: .main)
        source.setEventHandler { [weak self] in
            self?.refreshWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reload() }
            self?.refreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    func stop() {
        generation = UUID()
        watcher?.cancel()
        watcher = nil
        refreshWork?.cancel()
    }

    func open(_ item: FileItem) {
        if item.isFolder, let coordinator {
            coordinator.reopen()
            coordinator.activeModel.activePane.navigate(item.url)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        NSWorkspace.shared.open(item.url)
    }

    func openDesktopInFindx() {
        guard let coordinator else { return }
        coordinator.reopen()
        coordinator.activeModel.activePane.navigate(desktopURL)
        NSApp.activate(ignoringOtherApps: true)
    }

    func create(directory: Bool, template: FileTemplate? = nil) {
        guard let model = coordinator?.activeModel else { return }
        let initial = directory ? "新建文件夹" : (template?.resolvedFilename() ?? "未命名.txt")
        guard let name = model.prompt(directory ? "桌面新建文件夹" : "桌面新建文件", initial: initial) else { return }
        let folder = desktopURL
        let contents = template?.content
        model.enqueue("桌面新建 \(name)") { [weak self] _ in
            let url = try await Task.detached { try FileEngine.create(in: folder, name: name, contents: contents, directory: directory) }.value
            self?.reload()
            return [.trash(url)]
        }
    }

    func rename(_ item: FileItem) {
        guard let model = coordinator?.activeModel else { return }
        guard let nextName = model.prompt("重命名", initial: item.name), nextName != item.name else { return }
        let destination = item.url.deletingLastPathComponent().appendingPathComponent(nextName)
        model.enqueue("桌面重命名 \(item.name)") { [weak self] _ in
            try await Task.detached { try FileEngine.rename([(item.url, destination)]) }.value
            self?.reload()
            return [.rename([(destination, item.url)])]
        }
    }

    func trash(_ urls: [URL]? = nil) {
        let targets = urls ?? Array(selection)
        guard !targets.isEmpty, let model = coordinator?.activeModel else { return }
        model.trash(targets)
    }
}

@MainActor
final class DesktopOverlayController {
    private var window: NSWindow?
    private var screenObserver: NSObjectProtocol?
    let model = DesktopModel()

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func configure(coordinator: WorkspaceWindows, preferences: Preferences) {
        model.coordinator = coordinator
        model.apply(preferences: preferences)
        let enabled = preferences.desktopEnabled == true
        if enabled {
            show(coordinator: coordinator)
        } else {
            hide()
        }
    }

    private func show(coordinator: WorkspaceWindows) {
        let frame = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        if window == nil {
            let win = DesktopOverlayWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)))
            win.backgroundColor = .clear
            win.isOpaque = false
            win.hasShadow = false
            win.ignoresMouseEvents = false
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.contentView = NSHostingView(rootView: FindxDesktopView(desktop: model, hub: coordinator.hub))
            window = win
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.updateFrame() }
            }
            model.reload()
        }
        window?.setFrame(frame, display: true)
        window?.orderBack(nil)
        window?.orderFront(nil)
    }

    private func updateFrame() {
        guard let window, let frame = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame else { return }
        window.setFrame(frame, display: true)
    }

    func hide() {
        model.stop()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }
}

private final class DesktopOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct FindxDesktopView: View {
    @ObservedObject var desktop: DesktopModel
    @ObservedObject var hub: SessionHub
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false

    private var activeModel: AppModel? { desktop.coordinator?.activeModel }
    private var enabledRules: [ColorRule] {
        (hub.state.preferences.colorRules) ? hub.state.colorRules : []
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { desktop.selection = [] }
                .contextMenu { desktopMenu }

            if desktop.showIcons {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: desktop.iconSize + 44), spacing: 14)],
                        alignment: .trailing,
                        spacing: 16
                    ) {
                        ForEach(desktop.items) { item in
                            desktopCell(item)
                        }
                    }
                    .padding(24)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: desktop.showIcons)
        .overlay { if targeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).padding(4) } }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            receiveFiles(providers) { urls in
                activeModel?.transfer(urls, to: desktop.desktopURL, move: NSEvent.modifierFlags.contains(.command))
            }
            return true
        }
        .onKeyPress(.return, phases: .down) { _ in
            guard desktop.selection.count == 1, let item = desktop.items.first(where: { desktop.selection.contains($0.url) }) else { return .ignored }
            desktop.rename(item)
            return .handled
        }
        .onKeyPress(.space, phases: .down) { _ in
            activeModel?.previewSelection(desktop.items.filter { desktop.selection.contains($0.url) })
            return .handled
        }
    }

    private func desktopCell(_ item: FileItem) -> some View {
        let selected = desktop.selection.contains(item.url)
        let tint = FileColors(item: item, rules: enabledRules)
        return VStack(spacing: 6) {
            if item.isFolder { FileIcon(url: item.url, size: desktop.iconSize, isFolder: true) }
            else { FileThumbnail(url: item.url, size: desktop.iconSize, revision: item.modified) }
            Text(item.name)
                .font(.system(size: FinderMetrics.desktopText, weight: .regular))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(tint.name().map(Palette.color) ?? .white)
                .shadow(color: .black.opacity(0.65), radius: 2, x: 0, y: 1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(selected ? Color.accentColor.opacity(0.85) : Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 5))
        }
        .padding(8)
        .frame(width: desktop.iconSize + 40)
        .background(selected ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .fileClick(item.url, select: {
            if NSEvent.modifierFlags.contains(.command) {
                if !desktop.selection.insert(item.url).inserted { desktop.selection.remove(item.url) }
            } else {
                desktop.selection = [item.url]
            }
        }, open: {
            desktop.open(item)
        })
        .onDrag {
            if !desktop.selection.contains(item.url) { desktop.selection = [item.url] }
            if let model = activeModel { desktop.coordinator?.floatingShelf.beginDrag(from: model) }
            return NSItemProvider(object: item.url as NSURL)
        }
        .contextMenu {
            Button("打开") { desktop.open(item) }
            Button("快速查看") { PreviewController.shared.show([item.url]) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Divider()
            Button("重命名…") { desktop.rename(item) }
            Button("添加到暂存架") { activeModel?.stash(desktop.selection.contains(item.url) ? Array(desktop.selection) : [item.url]) }
            Divider()
            Button("移到废纸篓", role: .destructive) {
                desktop.trash(desktop.selection.contains(item.url) ? Array(desktop.selection) : [item.url])
            }
        }
    }

    @ViewBuilder
    private var desktopMenu: some View {
        Button("在 Findx 中打开桌面") { desktop.openDesktopInFindx() }
        Divider()
        Button("新建文件夹…") { desktop.create(directory: true) }
        Menu("新建文件") {
            ForEach(FileTemplate.visible(hub.state.templates)) { template in
                Button(template.name) { desktop.create(directory: false, template: template) }
            }
        }
        Divider()
        Menu("排序方式") {
            ForEach(SortMode.allCases) { mode in
                Button(mode.title + (desktop.sort == mode ? " ✓" : "")) {
                    var prefs = hub.state.preferences
                    prefs.desktopSort = mode
                    hub.state.preferences = prefs
                }
            }
            Divider()
            Button("升序" + (desktop.ascending ? " ✓" : "")) {
                hub.state.preferences.desktopAscending = !(hub.state.preferences.desktopAscending ?? true)
            }
            Button("文件夹优先" + (desktop.foldersFirst ? " ✓" : "")) {
                hub.state.preferences.desktopFoldersFirst = !(hub.state.preferences.desktopFoldersFirst ?? true)
            }
        }
        Button(desktop.showIcons ? "隐藏桌面图标" : "显示桌面图标") {
            hub.state.preferences.desktopShowIcons = !(hub.state.preferences.desktopShowIcons ?? true)
        }
        Button("刷新桌面") { desktop.reload() }
        Divider()
        Button("桌面管理设置…") {
            desktop.coordinator?.reopen()
            activeModel?.sheet = .settings
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

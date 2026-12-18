import AppKit
import Combine
import SwiftUI

// Sidebar and toolbar need just the location and selection availability.
@MainActor final class PaneControls: ObservableObject {
    @Published var path: String
    @Published var hasSelection = false
    @Published var view: ViewMode
    @Published var locked: Bool
    init(path: String, view: ViewMode = .list, locked: Bool = false) {
        self.path = path
        self.view = view
        self.locked = locked
    }
}

@MainActor final class PaneModel: ObservableObject, Identifiable {
    let controls: PaneControls
    @Published var state: PaneState {
        didSet {
            if held == nil, let old = oldValue.tabs.first(where: { $0.id == oldValue.activeTab }),
               old.id != tab.id || old.path != tab.path {
                held = (old, selection, query, searchVisible, error)
            }
            if controls.path != tab.path { controls.path = tab.path }
            if controls.view != tab.view { controls.view = tab.view }
            if controls.locked != tab.locked { controls.locked = tab.locked }
            let previous = oldValue.tabs.first { $0.id == oldValue.activeTab }
            if columnItem != nil, previous?.id != tab.id || previous?.path != tab.path {
                // restoreLocation owns the incoming tab's selection. Publishing an
                // empty one here would overwrite its saved query and history.
                columnItem = nil
            } else if columnItem != nil, tab.view != .columns {
                columnItem = nil
                selection = []
            }
            if previous?.sort != tab.sort || previous?.ascending != tab.ascending || previous?.grouping != tab.grouping { updatePresentation() }
            onChange?()
        }
    }
    private var snapshot = DirectorySnapshot()
    private var cachedSelection: [FileItem]?
    private var columnItem: FileItem?
    func selectColumnItem(_ item: FileItem) {
        let nested = tab.view == .columns && snapshot.positions[item.url] == nil ? item : nil
        guard columnItem != nested || selection != [item.url] else { return }
        columnItem = nested
        selection = [item.url]
    }
    func visiblePosition(_ url: URL) -> Int? {
        // Group headers and repeated tags shift table row numbers.
        if displayedGroups.count == 1, displayedGroups[0].id == "all",
           let row = tableSnapshot.firstRow[url], displayedItems.indices.contains(row),
           displayedItems[row].url == url { return row }
        return displayedItems.firstIndex { $0.url == url }
    }
    var firstVisibleSelection: Int? {
        if selection.count == 1, let url = selection.first { return visiblePosition(url) }
        return selection.isEmpty ? nil : displayedItems.firstIndex { selection.contains($0.url) }
    }
    private(set) var tableSnapshot = FileTableSnapshot()
    var items: [FileItem] {
        get { snapshot.files }
        set { install(DirectorySnapshot(newValue), reconcile: false) }
    }
    func install(_ next: DirectorySnapshot, reconcile: Bool = true) {
        awaitingScan = false
        snapshot = next
        cachedSelection = nil
        if reconcile, !selection.isEmpty {
            let retained = selection.filter { next.positions[$0] != nil }
            if retained.count != selection.count { selection = retained }
        }
        itemRevision += 1
        updatePresentation()
    }
    @Published var displayedItems: [FileItem] = []
    @Published var displayedGroups: [FileGroup] = []
    var kindRules: [FileKindRule] = [] { didSet { if kindRules != oldValue { updatePresentation() } } }
    private(set) var presentationRevision = 0
    // History changes immediately. Keep the last rendered directory until its
    // replacement has been scanned, filtered, sorted and grouped.
    @Published private var held: (tab: TabState, selection: Set<URL>, query: String, search: Bool, error: String?)?
    private var awaitingScan = false
    var transitioning: Bool { held != nil }
    var renderedTab: TabState { held?.tab ?? tab }
    var renderedSelection: Set<URL> { held?.selection ?? selection }
    var renderedQuery: String { held?.query ?? query }
    var renderedSearch: Bool { held?.search ?? searchVisible }
    var renderedError: String? { if let held { return held.error }; return error }
    @Published var presenting = false
    @Published var renameURL: URL?
    @Published var selection: Set<URL> = [] {
        didSet {
            if let renameURL, selection != [renameURL] { self.renameURL = nil }
            cachedSelection = nil
            if let columnItem, selection.count != 1 || !selection.contains(columnItem.url) { self.columnItem = nil }
            if controls.hasSelection != !selection.isEmpty { controls.hasSelection = !selection.isEmpty }
            rememberLocation()
            if !restoring {
                scheduleOccupiedSizeUpdate(debounce: true)
                onSelectionChange?(self)
            }
        }
    }
    @Published var query = "" { didSet { rememberLocation(); updatePresentation(debounce: true) } }
    @Published var searchMode: SearchMode = .words { didSet { rememberLocation(); updatePresentation() } }
    @Published var recursive = false { didSet { rememberLocation() } }
    @Published var loading = false
    @Published var freeSpace: String?
    @Published var occupiedBytes: Int64 = 0
    @Published var calculatingOccupied = false
    @Published private(set) var occupiedDeferred = false
    @Published var error: String?
    @Published var editingAddress = false { didSet { if editingAddress { completeAddress() } } }
    @Published var address = "" { didSet { if editingAddress { completeAddress() } } }
    @Published var completions: [URL] = []
    @Published var searchVisible = false
    var back: [BrowseState] { tab.navigation?.back ?? [] }
    var forward: [BrowseState] { tab.navigation?.forward ?? [] }
    var onChange: (() -> Void)?
    var onNavigate: ((String) -> Void)?
    var onFolderDisplay: ((PaneModel) -> Void)?
    var onSelectionChange: ((PaneModel) -> Void)?
    private var generation = UUID()
    private var watcher: DispatchSourceFileSystemObject?
    private var refreshWork: DispatchWorkItem?
    private var scan: ScanCancellation?
    private var loadingKey: String?
    private var pendingReload = false
    private var completionTask: Task<Void, Never>?
    private var restoring = false
    private var presentationTask: Task<Void, Never>?
    private var sortedTask: Task<[FileItem], Never>?
    private var occupiedTask: Task<Void, Never>?
    private var occupiedWork: DispatchWorkItem?
    private var occupiedGeneration = UUID()
    private var sortKey = ""
    private var itemRevision = 0
    private var loadedTags = false
    var foldersFirst = true { didSet { if oldValue != foldersFirst { updatePresentation() } } }
    var customSortRules: [SortRule] = [] {
        didSet {
            guard oldValue != customSortRules else { return }
            let nowNeedsTags = customSortRules.contains { $0.enabled && $0.field == .tag }
            if nowNeedsTags && !loadedTags && !items.isEmpty {
                reload()
            } else {
                updatePresentation()
            }
        }
    }
    var groupingDescending = false { didSet { if oldValue != groupingDescending { updatePresentation() } } }
    var needsTags: Bool {
        tab.grouping == .tag || customSortRules.contains { $0.enabled && $0.field == .tag }
    }
    nonisolated let id: UUID
    var tab: TabState {
        get { state.tabs.first { $0.id == state.activeTab } ?? state.tabs[0] }
        set { if let i = state.tabs.firstIndex(where: { $0.id == state.activeTab }) { state.tabs[i] = newValue } }
    }
    var remoteLocation: RemoteLocation? { RemoteLocation.parse(tab.path) }
    var isRemote: Bool { remoteLocation != nil }
    var url: URL { remoteLocation?.url ?? URL(fileURLWithPath: tab.path, isDirectory: true) }
    var tabTitle: String { tab.title ?? remoteLocation?.title ?? URL(fileURLWithPath: tab.path, isDirectory: true).lastPathComponent }
    var breadcrumbs: [URL] {
        if let remote = RemoteLocation.parse(renderedTab.path) { return remote.breadcrumbs.map(\.url) }
        var parts: [URL] = []; var cursor = URL(fileURLWithPath: renderedTab.path, isDirectory: true)
        while cursor.path != "/" { parts.insert(cursor, at: 0); cursor.deleteLastPathComponent() }
        parts.insert(URL(fileURLWithPath: "/"), at: 0)
        return parts
    }
    var selected: [FileItem] {
        if let cachedSelection { return cachedSelection }
        if let columnItem { return [columnItem] }
        let result = snapshot.selection(selection)
        cachedSelection = result
        return result
    }
    init(_ state: PaneState) {
        self.id = state.id; self.state = state
        let active = state.tabs.first { $0.id == state.activeTab } ?? state.tabs[0]
        controls = PaneControls(path: active.path, view: active.view, locked: active.locked)
        for i in self.state.tabs.indices where self.state.tabs[i].startPath == nil { self.state.tabs[i].startPath = self.state.tabs[i].path }
        restoreLocation(tab.navigation?.current ?? BrowseState(path: tab.path))
    }
    deinit { watcher?.cancel(); refreshWork?.cancel(); scan?.cancel(); completionTask?.cancel(); presentationTask?.cancel(); sortedTask?.cancel(); occupiedWork?.cancel(); occupiedTask?.cancel() }
    func stopObserving() {
        generation = UUID(); occupiedGeneration = UUID(); watcher?.cancel(); watcher = nil; refreshWork?.cancel(); scan?.cancel(); completionTask?.cancel(); presentationTask?.cancel(); sortedTask?.cancel(); occupiedWork?.cancel(); occupiedTask?.cancel()
    }
    func updatePresentation(debounce: Bool = false) {
        guard !restoring, !awaitingScan else { return }
        presentationTask?.cancel()
        let activeRules = customSortRules.filter(\.enabled)
        let rulesKey = activeRules.map { "\($0.field.rawValue):\($0.ascending ? 1 : 0)" }.joined(separator: ",")
        let nextKey = "\(itemRevision):\(tab.sort.rawValue):\(tab.ascending):\(foldersFirst):\(rulesKey)"
        if nextKey != sortKey {
            sortedTask?.cancel(); sortKey = nextKey
            let snapshot = items, sort = tab.sort, ascending = tab.ascending, foldersFirst = foldersFirst
            sortedTask = Task.detached(priority: .userInitiated) {
                if !activeRules.isEmpty {
                    return FileItem.sorted(snapshot, rules: activeRules, foldersFirst: foldersFirst, cancelled: { Task.isCancelled })
                }
                return FileItem.sorted(snapshot, by: sort, ascending: ascending, foldersFirst: foldersFirst, cancelled: { Task.isCancelled })
            }
        }
        let query = query, mode = searchMode, sorting = sortedTask, grouping = tab.grouping ?? .none, rules = kindRules, groupDescending = groupingDescending
        let previous = displayedGroups, collapsed = tab.collapsedGroups ?? []
        presenting = true
        presentationTask = Task {
            if debounce { try? await Task.sleep(nanoseconds: 40_000_000) }
            guard !Task.isCancelled else { return }
            let sorted = await sorting?.value ?? []
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { () -> ([FileGroup], [FileItem], FileTableSnapshot)? in
                let filter = NameFilter(mode: mode, query: query)
                let filtered = query.isEmpty ? sorted : sorted.filter { !Task.isCancelled && filter.matches($0.name) }
                guard !Task.isCancelled else { return nil }
                let groups = FileGrouping.sections(filtered, mode: grouping, rules: rules, descending: groupDescending)
                guard !Task.isCancelled, previous != groups else { return nil }
                let displayed = grouping == .none ? filtered : grouping == .tag ? FileGrouping.uniqueItems(groups) : groups.flatMap(\.items)
                return (groups, displayed, FileTableSnapshot(groups, collapsed: collapsed))
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            if let (groups, displayed, table) = result {
                presentationRevision += 1
                tableSnapshot = table
                displayedGroups = groups
                displayedItems = displayed
            }
            if held != nil { held = nil }
            presenting = false
            scheduleOccupiedSizeUpdate(debounce: false)
        }
    }
    func scheduleOccupiedSizeUpdate(debounce: Bool = false) {
        occupiedWork?.cancel()
        occupiedTask?.cancel()
        if debounce {
            let work = DispatchWorkItem { [weak self] in
                self?.recomputeOccupiedSize()
            }
            occupiedWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
        } else {
            recomputeOccupiedSize()
        }
    }
    func calculateOccupiedNow() {
        occupiedWork?.cancel()
        occupiedTask?.cancel()
        recomputeOccupiedSize(explicit: true)
    }

    // Scanning home (or an ancestor) would enter several protected locations
    // just to populate the status bar, once per restored pane.
    static func defersFolderScan(in directory: URL) -> Bool {
        guard directory.isFileURL else { return false }
        let path = directory.standardizedFileURL.pathComponents
        return FileManager.default.homeDirectoryForCurrentUser.pathComponents.starts(with: path)
            || path == ["/", "Volumes"] || path == ["/", "Users"]
    }

    private func recomputeOccupiedSize(explicit: Bool = false) {
        let targets = selection.isEmpty ? displayedItems : selected
        occupiedDeferred = false
        if targets.isEmpty {
            occupiedGeneration = UUID()
            occupiedBytes = 0
            calculatingOccupied = false
            return
        }
        if targets.allSatisfy({ !$0.isFolder || $0.isRemote }) {
            occupiedGeneration = UUID()
            occupiedBytes = targets.reduce(Int64(0)) { $0 + max(0, $1.size) }
            calculatingOccupied = false
            return
        }
        if !explicit && Self.defersFolderScan(in: url) {
            occupiedGeneration = UUID()
            occupiedBytes = 0
            calculatingOccupied = false
            occupiedDeferred = true
            return
        }
        let gen = UUID()
        occupiedGeneration = gen
        let immediate = targets.reduce(Int64(0)) { total, item in
            (!item.isFolder || item.isRemote) ? total + max(0, item.size) : total
        }
        occupiedBytes = immediate
        calculatingOccupied = true
        let snapshot = targets.map { ($0.url, $0.isFolder, $0.isRemote, max(0, $0.size)) }
        occupiedTask = Task { [weak self] in
            let scan = Task.detached(priority: .utility) { () -> Int64? in
                Self.computeOccupiedBytes(snapshot: snapshot, cancelled: { Task.isCancelled })
            }
            let computed = await withTaskCancellationHandler {
                await scan.value
            } onCancel: { scan.cancel() }
            guard let self, let computed, !Task.isCancelled, self.occupiedGeneration == gen else { return }
            self.occupiedBytes = computed
            self.calculatingOccupied = false
        }
    }
    nonisolated private static func computeOccupiedBytes(
        snapshot: [(url: URL, isFolder: Bool, isRemote: Bool, size: Int64)],
        cancelled: () -> Bool
    ) -> Int64? {
        var total: Int64 = 0
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        for (url, isFolder, isRemote, size) in snapshot {
            if cancelled() { return nil }
            if isRemote || !isFolder {
                total += size
                continue
            }
            guard let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: []
            ) else { continue }
            for case let fileURL as URL in enumerator {
                if cancelled() { return nil }
                guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true,
                      values.isSymbolicLink != true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
    @discardableResult
    func stepSelection(_ delta: Int) -> Bool {
        let list = displayedItems
        guard !transitioning, !list.isEmpty else { return false }
        let nextIndex: Int
        if let current = firstVisibleSelection {
            nextIndex = min(max(current + delta, 0), list.count - 1)
        } else {
            nextIndex = delta >= 0 ? 0 : list.count - 1
        }
        let target = list[nextIndex].url
        guard selection != [target] else { return false }
        selection = [target]
        return true
    }
    func replaceState(_ next: PaneState) {
        let oldTab = tab
        guard state != next else { return }
        state = next
        if oldTab.id != tab.id || oldTab.path != tab.path { restoreLocation(tab.navigation?.current ?? BrowseState(path: tab.path)); reload() }
        else { rememberLocation(); updatePresentation() }
    }
    var currentLocation: BrowseState { BrowseState(path: tab.path, query: query, mode: searchMode, recursive: recursive, selectedPaths: selection.map { $0.isRemoteFindx ? $0.absoluteString : $0.path }.sorted(), anchor: tab.scrollAnchor) }
    func rememberLocation() {
        guard !restoring else { return }
        var nav = tab.navigation ?? TabNavigation(); let current = currentLocation
        guard nav.current != current else { return }; nav.current = current; tab.navigation = nav
    }
    private func restoreLocation(_ location: BrowseState) {
        renameURL = nil
        restoring = true
        tab.path = location.path; query = location.query; searchMode = location.mode; recursive = location.recursive
        tab.scrollAnchor = location.anchor; selection = Set(location.selectedPaths.map { RemoteLocation.parse($0)?.url ?? URL(fileURLWithPath: $0) })
        address = RemoteLocation.parse(location.path)?.displayPath ?? location.path; searchVisible = !query.isEmpty
        presentationTask?.cancel()
        snapshot = DirectorySnapshot()
        cachedSelection = nil
        awaitingScan = held != nil
        presenting = false
        restoring = false; rememberLocation()
    }
    func navigate(_ url: URL, history: Bool = true) {
        let nextPath: String
        if let remote = RemoteLocation.parse(url) { nextPath = remote.url.absoluteString }
        else if url.isFileURL { nextPath = url.standardizedFileURL.path }
        else { return }
        if tab.locked { newTab(url); return }
        if history && tab.path != nextPath {
            var nav = tab.navigation ?? TabNavigation(); nav.back.append(currentLocation); nav.back = Array(nav.back.suffix(100)); nav.forward = []; tab.navigation = nav
        }
        restoreLocation(BrowseState(path: nextPath)); onFolderDisplay?(self)
        onNavigate?(tab.path); reload()
    }
    func goUp() {
        if let remote = remoteLocation { navigate(remote.parent.url) }
        else { navigate(url.deletingLastPathComponent()) }
    }
    func goBack() {
        guard !tab.locked, var nav = tab.navigation, let previous = nav.back.popLast() else { return }
        nav.forward.append(currentLocation); tab.navigation = nav; restoreLocation(previous); onFolderDisplay?(self); onNavigate?(tab.path); reload()
    }
    func goForward() {
        guard !tab.locked, var nav = tab.navigation, let next = nav.forward.popLast() else { return }
        nav.back.append(currentLocation); tab.navigation = nav; restoreLocation(next); onFolderDisplay?(self); onNavigate?(tab.path); reload()
    }
    func handleHorizontalArrowKey(forward: Bool) {
        if !forward {
            goBack()
            return
        }
        if selected.count == 1, let item = selected.first, item.isFolder {
            let targetPath = RemoteLocation.parse(item.url)?.url.absoluteString ?? item.url.standardizedFileURL.path
            if tab.navigation?.forward.last?.path == targetPath {
                goForward()
            } else {
                navigate(item.url)
            }
            return
        }
        goForward()
    }
    static var defaultNewTabURL: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    func newTab(_ url: URL? = nil) {
        let destination = url ?? Self.defaultNewTabURL
        let targetPath: String
        if let remote = RemoteLocation.parse(destination) { targetPath = remote.url.absoluteString }
        else { targetPath = destination.path }
        var t = DisplayOptions(tab, iconSize: 64).applying(to: TabState(path: targetPath))
        t.startPath = t.path; state.tabs.append(t); activate(t.id); onFolderDisplay?(self)
    }
    func activate(_ id: UUID) {
        guard state.activeTab != id, state.tabs.contains(where: { $0.id == id }) else { return }
        rememberLocation(); state.activeTab = id; restoreLocation(tab.navigation?.current ?? BrowseState(path: tab.path)); reload()
    }
    func closeTab(_ id: UUID) {
        guard state.tabs.count > 1, state.tabs.first(where: { $0.id == id })?.pinned != true else { return }
        rememberLocation()
        guard let index = state.tabs.firstIndex(where: { $0.id == id }) else { return }
        var closed = state.closedTabs ?? []; closed.append(ClosedTab(tab: state.tabs[index], index: index)); state.closedTabs = Array(closed.suffix(50))
        state.tabs.remove(at: index)
        if state.activeTab == id { state.activeTab = state.tabs[min(index, state.tabs.count - 1)].id; restoreLocation(tab.navigation?.current ?? BrowseState(path: tab.path)); reload() }
    }
    func reopenTab() {
        guard var closed = state.closedTabs, let record = closed.popLast() else { return }
        state.closedTabs = closed; var restored = record.tab
        if state.tabs.contains(where: { $0.id == restored.id }) { restored.id = UUID() }
        state.tabs.insert(restored, at: min(record.index, state.tabs.count)); activate(restored.id)
    }
    func duplicateTab(_ id: UUID) {
        rememberLocation(); guard var copy = state.tabs.first(where: { $0.id == id }) else { return }
        copy.id = UUID(); copy.pinned = false; state.tabs.append(copy); activate(copy.id)
    }
    func nextTab(reverse: Bool = false) {
        let index = state.tabs.firstIndex(where: { $0.id == state.activeTab }) ?? 0
        activate(state.tabs[(index + (reverse ? state.tabs.count - 1 : 1)) % state.tabs.count].id)
    }
    func goToStart() {
        let path = tab.startPath ?? tab.path
        navigate(RemoteLocation.parse(path)?.url ?? URL(fileURLWithPath: path))
    }
    func setView(_ view: ViewMode) { tab.view = view }
    func setGrouping(_ mode: GroupMode) {
        let shouldReloadTags = mode == .tag && !loadedTags
        tab.grouping = mode; tab.collapsedGroups = []
        if shouldReloadTags { reload() }
    }
    func toggleGroup(_ id: String) {
        var collapsed = tab.collapsedGroups ?? []
        if !collapsed.insert(id).inserted { collapsed.remove(id) }
        tab.collapsedGroups = collapsed
    }
    func applyDisplay(_ options: DisplayOptions, reloadDirectory: Bool = true) {
        let previous = tab
        tab = options.applying(to: tab)
        if reloadDirectory && (previous.showHidden != tab.showHidden || previous.grouping != .tag && tab.grouping == .tag) { reload() }
    }
    func reload() {
        if let remote = remoteLocation {
            let key = "remote:\(remote.url.absoluteString):\(tab.showHidden)"
            if loading && loadingKey == key { pendingReload = true; return }
            loadingKey = key; pendingReload = false
            let token = UUID(); generation = token
            scan?.cancel(); scan = nil
            watcher?.cancel(); watcher = nil
            let hidden = tab.showHidden
            loading = true; error = nil
            Task {
                let result = await Task.detached(priority: .userInitiated) { Result {
                    let files = try RemoteEngine.list(location: remote).filter { hidden || !$0.isHidden }
                    return DirectorySnapshot(files)
                } }.value
                guard generation == token else { return }
                switch result {
                case .success(let files): install(files)
                case .failure(let failure): items = []; error = failure.localizedDescription
                }
                loading = false; loadingKey = nil
                freeSpace = "远程 · \(remote.remote)"
                if pendingReload { pendingReload = false; reload() }
            }
            return
        }
        let tags = needsTags
        let key = "\(tab.path):\(tab.showHidden):\(recursive):\(tags)"
        if loading && loadingKey == key { pendingReload = true; return }
        loadingKey = key; pendingReload = false
        let token = UUID(); generation = token
        scan?.cancel(); let scan = ScanCancellation(); self.scan = scan
        let folder = url, hidden = tab.showHidden, recursive = recursive
        loading = true; error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result {
                let files = try FileEngine.list(folder, hidden: hidden, recursive: recursive, readTags: tags, cancelled: { scan.cancelled })
                guard !scan.cancelled else { throw CancellationError() }
                return DirectorySnapshot(files)
            } }.value
            guard generation == token else { return }
            switch result { case .success(let files): loadedTags = tags; install(files)
            case .failure(let failure): items = []; error = failure.localizedDescription }
            loading = false; loadingKey = nil
            if pendingReload { pendingReload = false; reload(); return }
            await watch(folder, token: token)
            let capacity = await Task.detached(priority: .utility) { (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } }.value
            if generation == token { freeSpace = capacity }
        }
    }
    private func watch(_ folder: URL, token: UUID) async {
        watcher?.cancel(); watcher = nil
        let fd = await Task.detached(priority: .utility) { open(folder.path, O_EVTONLY) }.value
        guard fd >= 0 else { return }
        guard generation == token else { close(fd); return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .attrib, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            self?.refreshWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reload() }
            self?.refreshWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
        source.setCancelHandler { close(fd) }; source.resume(); watcher = source
    }
    func resolvedAddress(knownRemotes: [String] = []) -> URL {
        if let remote = RemoteLocation.parseAddress(address, knownRemotes: knownRemotes) { return remote.url }
        let path = (address as NSString).expandingTildeInPath
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if let current = remoteLocation {
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return current.child(clean).url
        }
        return url.appendingPathComponent(path)
    }
    func completeAddress() {
        completionTask?.cancel()
        if isRemote || RemoteLocation.parse(address) != nil || address.contains(":") { completions = []; return }
        let candidate = resolvedAddress()
        let trailing = address.hasSuffix("/")
        let parent = trailing ? candidate : candidate.deletingLastPathComponent()
        let prefix = trailing ? "" : candidate.lastPathComponent
        completionTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000); guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { Array(DirectoryNames.folders(in: parent, prefix: prefix, cancelled: { Task.isCancelled }).prefix(7)) }
            let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }; completions = matches
        }
    }
}
@MainActor final class FileJob: ObservableObject, Identifiable {
    let id = UUID()
    let title: String
    @Published var detail = "等待中"
    @Published var completed = 0
    @Published var total = 1
    @Published var finished = false
    @Published var error: String?
    @Published var cancelRequested = false
    init(_ title: String) { self.title = title }
}
enum UndoStep { case trash(URL), move(URL, URL), restore(URL, URL, URL?), rename([(URL, URL)]), restoreMedia(URL, URL, MediaRevision), fileIcon(FileIconSnapshot, FileIconRevision) }
struct UndoRecord { var title: String; var steps: [UndoStep] }
@MainActor final class SidebarState: ObservableObject {
    @Published var visible = true
}
@MainActor final class AppModel: ObservableObject {
    let hub: SessionHub
    var mediaURLs: [URL] = []
    var mediaAction: MediaAction = .convert
    @Published var workspaceID: UUID
    var session: SessionState { get { hub.state } set { hub.state = newValue } }
    @Published var panes: [PaneModel] = []
    let sidebar = SidebarState()
    var showSidebar: Bool {
        get { sidebar.visible }
        set { sidebar.visible = newValue }
    }
    @Published var focusedPane: UUID?
    @Published var maximized: UUID?
    @Published var sheet: ToolSheet?
    @Published var editorDocument: TextEditorDocument?
    @Published var inlineEditor: TextEditorDocument?
    @Published var inlineSource: URL?
    @Published var notice: String?
    var jobs: [FileJob] { get { hub.jobs } set { hub.jobs = newValue } }
    var undoRecords: [UndoRecord] { get { hub.undoRecords } set { hub.undoRecords = newValue } }
    @Published var detailText: String?
    @Published var detailTitle = "结果"
    var clipboardMove: Bool { get { hub.clipboardMove } set { hub.clipboardMove = newValue } }
    var clipboardChange: Int { get { hub.clipboardChange } set { hub.clipboardChange = newValue } }
    private var queueTail: Task<Void, Never>? { get { hub.queueTail } set { hub.queueTail = newValue } }
    private var hubSubscriptions: Set<AnyCancellable> = []
    @Published private(set) var layoutRevision = 0
    private let loadDirectories: Bool
    weak var windowCoordinator: WorkspaceWindows?
    var workspace: Workspace {
        get { session.workspaces.first { $0.id == workspaceID } ?? session.workspaces[0] }
        set {
            if workspace.tree != newValue.tree || workspace.splitWeights != newValue.splitWeights { layoutRevision += 1 }
            if let i = session.workspaces.firstIndex(where: { $0.id == newValue.id }) { session.workspaces[i] = newValue }
        }
    }
    var activePane: PaneModel { panes.first { $0.id == focusedPane } ?? panes[0] }
    var visiblePanes: [PaneModel] { panes.filter { $0.state.minimized != true } }
    var library: NavigationLibrary {
        get { session.navigationLibrary ?? NavigationLibrary() }
        set { session.navigationLibrary = newValue; for pane in panes { pane.kindRules = newValue.fileKinds ?? [] }; changed() }
    }
    var accent: Color { Palette.color(workspace.color) }
    var activeCustomSortRules: [SortRule] {
        guard preferences.customSortEnabled == true else { return [] }
        return (preferences.customSortRules ?? []).filter(\.enabled)
    }
    func syncSortPreferences(to pane: PaneModel, from prefs: Preferences) {
        pane.foldersFirst = prefs.foldersFirst
        pane.customSortRules = prefs.customSortEnabled == true ? (prefs.customSortRules ?? []) : []
        pane.groupingDescending = prefs.groupingDescending ?? false
    }
    func applyDefaultGrouping(_ mode: GroupMode) {
        preferences.defaultGrouping = mode
        for pane in panes { pane.setGrouping(mode) }
    }
    var preferences: Preferences {
        get { session.preferences }
        set { session.preferences = newValue; for pane in panes { syncSortPreferences(to: pane, from: newValue) }; changed() }
    }
    init(state: SessionState? = nil, loadDirectories: Bool = true, persistSession: Bool = true, hub: SessionHub? = nil, workspaceID: UUID? = nil) {
        self.loadDirectories = loadDirectories
        let shared = hub ?? SessionHub(state: state, persist: persistSession)
        self.hub = shared; self.workspaceID = workspaceID ?? shared.state.currentWorkspace
        notice = shared.loadError
        buildPanes()
        shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &hubSubscriptions)
        shared.configurationChanged.sink { [weak self] state in
            guard let self else { return }
            for pane in panes { syncSortPreferences(to: pane, from: state.preferences); pane.kindRules = state.navigationLibrary?.fileKinds ?? [] }
        }.store(in: &hubSubscriptions)
        if hub == nil { shared.onSaveError = { [weak self] error in self?.notice = error } }
    }
    func buildPanes() {
        layoutRevision += 1
        let old = Dictionary(uniqueKeysWithValues: panes.map { ($0.id, $0) })
        panes = workspace.panes.map { state in
            if let existing = old[state.id] { existing.onChange = nil; existing.replaceState(state); return existing }
            return PaneModel(state)
        }
        focusedPane = workspace.activePane
        for pane in panes {
            syncSortPreferences(to: pane, from: preferences)
            pane.kindRules = library.fileKinds ?? []
            if old[pane.id] == nil, pane.tab.grouping == nil, let defaultGrouping = preferences.defaultGrouping, defaultGrouping != .none {
                pane.tab.grouping = defaultGrouping
            }
            pane.onChange = { [weak self] in self?.capture() }
            pane.onNavigate = { [weak self] path in self?.recent(path) }
            pane.onFolderDisplay = { [weak self] pane in self?.applyFolderDisplay(pane) }
            pane.onSelectionChange = { [weak self] pane in self?.selectionChanged(in: pane) }
            if loadDirectories && old[pane.id] == nil { pane.reload() }
        }
    }
    func capture() {
        var w = workspace; w.panes = panes.map(\.state); w.activePane = focusedPane ?? panes[0].id
        hub.captureWorkspace(w)
    }
    func suspendWindow() { for pane in panes { pane.onChange = nil; pane.onNavigate = nil; pane.onFolderDisplay = nil; pane.onSelectionChange = nil; pane.stopObserving() } }
    func changed() {
        hub.scheduleSave()
    }
    func save() {
        windowCoordinator?.captureWindows()
        Task { do { try await hub.save() } catch { notice = "保存工作区失败：" + error.localizedDescription } }
    }
    func switchWorkspace(_ id: UUID) {
        if let windowCoordinator { windowCoordinator.switchWorkspace(id, from: self); return }
        switchWorkspaceLocally(id)
    }
    func switchWorkspaceLocally(_ id: UUID) {
        guard session.workspaces.contains(where: { $0.id == id }) else { return }
        capture(); workspaceID = id; session.currentWorkspace = id; maximized = nil; buildPanes(); changed()
    }
    func addWorkspace() {
        guard let name = prompt("新建工作区", initial: "新的工作区") else { return }
        capture()
        let w = Workspace(name: name, paths: [FileManager.default.homeDirectoryForCurrentUser.path])
        session.workspaces.append(w); switchWorkspace(w.id)
    }
    func focus(_ pane: PaneModel) {
        guard pane.id != focusedPane else { return }
        focusedPane = pane.id
        capture()
        if !pane.selected.isEmpty { updatePreviewIfVisible(pane.selected) }
    }
    func selectionChanged(in pane: PaneModel) {
        guard pane.id == focusedPane else { return }
        updatePreviewIfVisible(pane.selected)
    }
    func recent(_ path: String) {
        guard session.recent.first != path else { return }
        var next = session; next.recent.removeAll { $0 == path }; next.recent.insert(path, at: 0); next.recent = Array(next.recent.prefix(20)); session = next
    }
    func refresh() { for pane in panes { pane.reload() } }
    func editWorkspace(_ edit: (inout Workspace) throws -> Void) {
        capture(); var candidate = workspace
        do {
            try edit(&candidate)
            var validation = session
            validation.workspaces[validation.workspaces.firstIndex(where: { $0.id == candidate.id })!] = candidate
            try validation.validate(); workspace = candidate
            if let maximized, !candidate.panes.contains(where: { $0.id == maximized && $0.minimized != true }) { self.maximized = nil }
            buildPanes()
        } catch { notice = error.localizedDescription }
    }
    func resetPanesToDesktop() {
        editWorkspace { w in
            let desktop = PaneState(path: defaultNewTabURL.path)
            w.closedPanes = Array(((w.closedPanes ?? []) + w.panes).suffix(20))
            w.panes = [desktop]
            w.tree = .pane(desktop.id)
            w.activePane = desktop.id
            w.splitWeights = [:]
        }
    }
    var defaultNewTabURL: URL {
        if preferences.newTabUsesCurrentPath == true { return activePane.url }
        if let custom = preferences.defaultNewTabPath, !custom.isEmpty {
            return RemoteLocation.parse(custom)?.url ?? URL(fileURLWithPath: custom, isDirectory: true)
        }
        return PaneModel.defaultNewTabURL
    }
    func openNewTab(in pane: PaneModel? = nil) {
        let target = pane ?? activePane
        let url: URL
        if preferences.newTabUsesCurrentPath == true {
            url = target.url
        } else if let custom = preferences.defaultNewTabPath, !custom.isEmpty {
            url = RemoteLocation.parse(custom)?.url ?? URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            url = PaneModel.defaultNewTabURL
        }
        // Only the default-tab command suppresses repeats. Explicit destinations remain unrestricted.
        if preferences.newTabUsesCurrentPath != true {
            if url.isFileURL, target.url.isFileURL,
               url.standardizedFileURL.path == target.url.standardizedFileURL.path { return }
            if let remote = RemoteLocation.parse(url), remote == target.remoteLocation { return }
        }
        target.newTab(url)
    }
    func addPane() {
        let previous = panes.count
        editWorkspace { try WorkspaceGraph.addPane(&$0, maximized: maximized) }
        if panes.count > previous { maximized = nil }
    }
    func split(vertical: Bool) { let target = activePane.id; editWorkspace { _ = try WorkspaceGraph.split(&$0, at: target, edge: vertical ? .bottom : .right) } }
    func closePane(_ id: UUID) {
        guard panes.count > 1 else { return }; editWorkspace { try WorkspaceGraph.close(&$0, pane: id) }
    }
    func preset(_ index: Int) {
        guard PanePreset.all.indices.contains(index) else { return }
        let shape = PanePreset.all[index].rowsPerColumn
        editWorkspace { w in
            let count = shape.reduce(0,+), path = w.panes.first(where: { $0.id == w.activePane })!.tabs.first(where: { $0.id == self.activePane.state.activeTab })?.path ?? self.activePane.url.path
            while w.panes.count < count { w.panes.append(PaneState(path: path)) }
            if w.panes.count > count { for p in w.panes.dropFirst(count) { w.panes[0].tabs += p.tabs }; w.panes = Array(w.panes.prefix(count)) }
            for i in w.panes.indices { w.panes[i].minimized = false }
            var cursor = 0
            let children: [SplitTree] = shape.map { n in
                let parts = (0..<n).map { _ -> SplitTree in defer { cursor += 1 }; return .pane(w.panes[cursor].id) }
                return n == 1 ? parts[0] : .split(vertical: true, children: parts)
            }
            w.tree = children.count == 1 ? children[0] : .split(vertical: false, children: children); w.activePane = w.panes[0].id; w.splitWeights = [:]
        }
        maximized = nil
    }
    func cyclePane(reverse: Bool = false) {
        let visible = visiblePanes; guard !visible.isEmpty else { return }
        let i = visible.firstIndex { $0.id == focusedPane } ?? 0
        focus(visible[(i + (reverse ? visible.count - 1 : 1)) % visible.count])
    }
    func minimize(_ id: UUID, _ value: Bool = true) { editWorkspace { try WorkspaceGraph.setMinimized(&$0, pane: id, minimized: value) } }
    func movePane(_ id: UUID, direction: PaneEdge) {
        editWorkspace { w in if let other = WorkspaceGraph.neighbor(w, pane: id, direction: direction) { w.tree = w.tree.exchanging(id, other); WorkspaceGraph.sortPanes(&w) } }
    }
    func mergePanes() { editWorkspace { WorkspaceGraph.merge(&$0) }; maximized = nil }
    // NSSplitView has already resized its children. Persist the drag without rendering those hosts again.
    func rememberDivider(_ weights: [Double], key: String, revision: Int) {
        guard layoutRevision == revision else { return }
        var next = workspace
        var saved = next.splitWeights ?? [:]
        if saved[key] == weights { return }
        saved[key] = weights
        next.splitWeights = saved
        hub.captureWorkspace(next)
    }
    func balancePanes() { workspace.splitWeights = [:] }
    func transferTab(_ tab: UUID, to pane: UUID, edge: PaneEdge? = nil, before: UUID? = nil, copy: Bool = false) { editWorkspace { try WorkspaceGraph.transferTab(&$0, tab: tab, to: pane, edge: edge, beforeTab: before, copy: copy) } }
    func closeCurrentTab() {
        if let preview = PreviewController.shared.panel, NSApp.keyWindow === preview { preview.performClose(nil); return }
        if let editorDocument { TextEditorActions.close(editorDocument) { self.editorDocument = nil }; return }
        let p = activePane
        guard !p.tab.pinned || confirm("关闭固定标签？", message: "可以通过“重新打开关闭的标签”恢复。", action: "关闭") else { return }
        if p.tab.pinned { p.tab.pinned = false }
        if p.state.tabs.count > 1 { p.closeTab(p.state.activeTab) }
        else if panes.count > 1 { closePane(p.id) }
        else { NSApp.keyWindow?.performClose(nil) }
    }
    func reopenClosed() {
        if !(activePane.state.closedTabs ?? []).isEmpty { activePane.reopenTab(); return }
        guard !(workspace.closedPanes ?? []).isEmpty, panes.count < 12 else { return }
        editWorkspace { w in
            var closed = w.closedPanes ?? []; guard var pane = closed.popLast() else { return }; w.closedPanes = closed
            pane.minimized = false
            w.tree = .split(vertical: false, children: [w.tree, .pane(pane.id)]); w.panes.append(pane); w.activePane = pane.id
        }
    }
    func saveTabGroup(_ pane: PaneModel) {
        guard let name = prompt("保存标签组", initial: "新的标签组"), !name.isEmpty else { return }
        pane.rememberLocation(); library.groups.append(TabGroup(name: name, tabs: pane.state.tabs, activeIndex: pane.state.tabs.firstIndex(where: { $0.id == pane.state.activeTab }) ?? 0))
    }
    func restoreTabGroup(_ group: TabGroup, in pane: PaneModel, replacing: Bool = false) {
        let tabs = group.tabs.map { value in var tab = value; tab.id = UUID(); return tab }
        guard !tabs.isEmpty else { return }
        if replacing {
            let pinned = pane.state.tabs.filter(\.pinned)
            let closed = pane.state.tabs.enumerated().filter { !$0.element.pinned }.map { ClosedTab(tab: $0.element, index: $0.offset) }
            pane.state.closedTabs = Array(((pane.state.closedTabs ?? []) + closed).suffix(50)); pane.state.tabs = pinned + tabs
        } else { pane.state.tabs += tabs }
        pane.activate(tabs[min(max(group.activeIndex, 0), tabs.count - 1)].id)
    }
    func cloneWorkspace() {
        capture(); let copy = WorkspaceGraph.clone(workspace, name: workspace.name + " 副本")
        session.workspaces.append(copy); switchWorkspace(copy.id)
    }
    func removeWorkspace(_ id: UUID) {
        if let windowCoordinator { windowCoordinator.removeWorkspace(id, from: self); return }
        guard session.workspaces.count > 1 else { return }
        if workspaceID == id, let next = session.workspaces.first(where: { $0.id != id }) { switchWorkspaceLocally(next.id) }
        session.workspaces.removeAll { $0.id == id }; session.openWindows?.removeAll { $0.workspace == id }; changed()
    }
    func importSession(_ state: SessionState) throws {
        if let windowCoordinator { try windowCoordinator.importSession(state, from: self) }
        else { try state.validate(); session = state; workspaceID = state.currentWorkspace; buildPanes(); changed() }
    }
    func applyFolderDisplay(_ pane: PaneModel) {
        if let options = library.display(for: pane.tab.path) { pane.applyDisplay(options, reloadDirectory: false) }
    }
    func saveFolderDisplay(_ pane: PaneModel, includeChildren: Bool = false) {
        let path = pane.remoteLocation?.url.absoluteString ?? pane.url.standardizedFileURL.path
        var updated = library; updated.folders[path] = DisplayOptions(pane.tab, iconSize: preferences.iconSize)
        var subtrees = updated.folderSubtrees ?? []; if includeChildren { subtrees.insert(path) } else { subtrees.remove(path) }; updated.folderSubtrees = subtrees; library = updated
    }
    func removeFolderDisplay(_ path: String) { var updated = library; updated.folders.removeValue(forKey: path); updated.folderSubtrees?.remove(path); library = updated }
    func saveViewProfile(_ pane: PaneModel) {
        guard let input = prompt("保存视图样式", initial: "新的样式") else { return }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines); guard !name.isEmpty else { return }
        library.profiles.append(ViewProfile(name: name, options: DisplayOptions(pane.tab, iconSize: preferences.iconSize)))
    }
    func openPaths(_ urls: [URL], in target: PaneModel) {
        let tab = target.tab.id, path = target.tab.path
        let cached = Dictionary(uniqueKeysWithValues: target.items.map { ($0.url, $0) })
        Task {
            let files = await Task.detached(priority: .userInitiated) { urls.map { url in cached[url] ?? FileItem(url) } }.value
            guard panes.contains(where: { $0 === target }), target.tab.id == tab, target.tab.path == path else { return }
            for file in files { open(file, pane: target) }
        }
    }
    func open(_ item: FileItem, pane: PaneModel? = nil) {
        let target = pane ?? activePane
        if item.isFolder { target.navigate(item.url); return }
        if item.isRemote, let loc = item.url.remoteLocation {
            let remote = loc.remote
            let parentPath = loc.parent.path
            let remoteItem = item.remoteItem
            enqueue("打开远程文件 " + item.name) { _ in
                let local = try await Task.detached { try RemoteEngine.downloadToTemp(remoteItem, remote: remote, path: parentPath) }.value
                NSWorkspace.shared.open(local)
                return []
            }
            return
        }
        let tab = target.tab.id, path = target.tab.path
        Task {
            let result = await Task.detached { Result { try FinderAliasEngine.resolve(item.url).map { FileItem($0) } } }.value
            guard panes.contains(where: { $0 === target }), target.tab.id == tab, target.tab.path == path else { return }
            switch result {
            case .failure(let error): notice = error.localizedDescription
            case .success(let resolved):
                let file = resolved ?? item
                if file.isFolder { target.navigate(file.url) }
                else if ArchiveEngine.isArchive(file.url) { focus(target); target.selection = [file.url]; sheet = .archive }
                else { NSWorkspace.shared.open(file.url); recent(file.url.path) }
            }
        }
    }
    func editText(_ url: URL, inline: Bool = false) {
        Task {
            let document = await hub.editors.document(at: url)
            if inline { inlineSource = url; inlineEditor = document; preferences.showInspector = true }
            else { editorDocument = document }
        }
    }
    func saveDocumentOrWorkspace() {
        let document = editorDocument ?? (inlineSource == activePane.selected.first?.url ? inlineEditor : nil)
        if let document { Task { await document.save() } }
        else { capture(); save() }
    }
    func chooseFolder(_ completion: ((URL) -> Void)? = nil) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { if let completion { completion(url) } else { activePane.navigate(url) } }
    }
    func prompt(_ title: String, initial: String = "", message: String = "") -> String? {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message
        let input = NSTextField(string: initial); input.frame = NSRect(x: 0, y: 0, width: 320, height: 24); alert.accessoryView = input
        alert.addButton(withTitle: "确定"); alert.addButton(withTitle: "取消"); alert.window.initialFirstResponder = input
        return alert.runModal() == .alertFirstButtonReturn ? input.stringValue : nil
    }
    func confirm(_ title: String, message: String, action: String) -> Bool {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message; alert.addButton(withTitle: action); alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }
    func remoteSelection(in pane: PaneModel, urls: [URL]? = nil) -> RemoteSelection? {
        guard let loc = pane.remoteLocation else { return nil }
        let items = urls.map { selected in pane.items.filter { selected.contains($0.url) } } ?? pane.selected
        guard !items.isEmpty else { return nil }
        return RemoteSelection(remote: loc.remote, path: loc.path, files: items.map(\.remoteItem))
    }
    func copy(move: Bool = false) {
        if let selection = remoteSelection(in: activePane) {
            hub.remoteClipboard = (selection, move)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(selection.files.map { RemoteEngine.endpoint(selection.remote, RemoteEngine.child(selection.path, $0.Name)) }.joined(separator: "\n"), forType: .string)
            clipboardMove = false
            return
        }
        hub.remoteClipboard = nil
        copyURLs(activePane.selected.map(\.url), move: move)
    }
    func copyURLs(_ urls: [URL], move: Bool = false) {
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects(urls as [NSURL]); clipboardMove = move; clipboardChange = NSPasteboard.general.changeCount
    }
    func paste(into destination: URL? = nil) {
        let folder = destination ?? activePane.url
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            let move = clipboardMove && clipboardChange == NSPasteboard.general.changeCount
            transfer(urls, to: folder, move: move)
            clipboardMove = false
            return
        }
        if let remote = hub.remoteClipboard {
            let move = remote.move || (clipboardMove && clipboardChange == NSPasteboard.general.changeCount)
            if let dest = folder.remoteLocation {
                transferRemote(remote.selection, to: dest, move: move)
            } else {
                downloadRemote(remote.selection, to: folder, move: move)
            }
            if move { hub.remoteClipboard = nil }
            clipboardMove = false
        }
    }
    func enqueue(_ title: String, total: Int = 1, body: @escaping (FileJob) async throws -> [UndoStep]) {
        let job = FileJob(title); job.total = max(1, total); jobs.insert(job, at: 0)
        let previous = queueTail
        queueTail = Task { [self] in
            await previous?.value
            if job.cancelRequested { job.finished = true; job.detail = "已取消"; return }
            job.detail = "正在处理"
            do {
                let undo = try await body(job)
                if !undo.isEmpty { self.undoRecords.append(UndoRecord(title: title, steps: undo)) }
                job.detail = job.cancelRequested ? "已停止，已完成的项目保留" : "已完成"; if self.hub.persist { let message = title + "：" + job.detail; await Task.detached(priority: .utility) { Persistence.log(message) }.value }
            } catch { job.error = error.localizedDescription; job.detail = "失败"; self.notice = error.localizedDescription; if self.hub.persist { let message = title + "：失败 " + error.localizedDescription; await Task.detached(priority: .utility) { Persistence.log(message) }.value } }
            job.finished = true; if let refresh = self.hub.refreshWindows { refresh() } else { self.refresh() }
        }
    }
    func dropFiles(_ urls: [URL], to folder: URL, modifiers: NSEvent.ModifierFlags) {
        guard !urls.isEmpty else { return }
        if folder.remoteLocation != nil { transfer(urls, to: folder, move: modifiers.contains(.command) && !modifiers.contains(.option)); return }
        Task {
            let plan = await Task.detached(priority: .userInitiated) { FileDropIntent.plan(urls, destination: folder, modifiers: modifiers) }.value
            if !plan.moves.isEmpty { transfer(plan.moves, to: folder, move: true) }
            if !plan.copies.isEmpty { transfer(plan.copies, to: folder, move: false) }
        }
    }
    func transfer(_ urls: [URL], to folder: URL, move: Bool) {
        guard !urls.isEmpty else { return }
        if let remoteDest = folder.remoteLocation {
            let localURLs = urls.filter(\.isFileURL)
            if !localURLs.isEmpty {
                uploadToRemote(localURLs, to: remoteDest, move: move)
            }
            return
        }
        let localURLs = urls.filter(\.isFileURL)
        guard !localURLs.isEmpty else { return }
        enqueue(move ? "移动 \(localURLs.count) 个项目" : "复制 \(localURLs.count) 个项目", total: localURLs.count) { [weak self] job in
            var undo: [UndoStep] = []
            defer {
                if move { self?.updateShelfPaths(undo.compactMap { if case .move(let destination, let source) = $0 { return (source,destination) }; return nil }) }
            }
            for source in localURLs {
                if job.cancelRequested { break }
                job.detail = source.lastPathComponent
                do {
                    let destination = try await Task.detached { try FileEngine.transfer(source, to: folder, move: move) }.value
                    if destination != source { undo.append(move ? .move(destination, source) : .trash(destination)) }
                    job.completed += 1
                } catch {
                    if !undo.isEmpty { self?.undoRecords.append(UndoRecord(title: "部分文件操作", steps: undo)) }
                    throw error
                }
            }
            return undo
        }
    }
    func dropRemote(_ source: RemoteSelection, to destination: RemoteLocation, move: Bool = false) {
        let origin = RemoteLocation(remote: source.remote, path: source.path)
        guard origin != destination else { return }
        transferRemote(source, to: destination, move: move)
    }
    func transferRemote(_ source: RemoteSelection, to destination: RemoteLocation, move: Bool = false) {
        guard !source.files.isEmpty else { return }
        let title = (move ? "远程移动到 " : "远程复制到 ") + destination.remote
        enqueue(title, total: source.files.count) { job in
            for file in source.files {
                if job.cancelRequested { break }
                job.detail = file.Name
                let existing = try await Task.detached {
                    Set(try RemoteEngine.list(remote: destination.remote, path: destination.path).map(\.Name))
                }.value
                if job.cancelRequested { break }
                let args = try source.transferArguments(file, to: destination.remote, folder: destination.path, existing: existing, move: move)
                _ = try await Task.detached { try RemoteEngine.run(args) }.value
                job.completed += 1
            }
            return []
        }
    }
    func uploadToRemote(_ urls: [URL], to destination: RemoteLocation, move: Bool = false) {
        guard !urls.isEmpty else { return }
        enqueue(move ? "移动上传到 \(destination.remote)" : "上传到 \(destination.remote)", total: urls.count) { job in
            var undo: [UndoStep] = []
            for url in urls {
                if job.cancelRequested { break }
                job.detail = url.lastPathComponent
                try await Task.detached { try RemoteEngine.upload(url, remote: destination.remote, path: destination.path) }.value
                if move {
                    let trashed: URL? = try await Task.detached {
                        var resulting: NSURL?
                        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                        return resulting as URL?
                    }.value
                    if let trashed { undo.append(.move(trashed, url)) }
                }
                job.completed += 1
            }
            return undo
        }
    }
    func downloadRemote(_ source: RemoteSelection, to folder: URL, move: Bool = false) {
        guard folder.isFileURL, !source.files.isEmpty else { return }
        enqueue(move ? "移动下载远程项目" : "下载远程项目", total: source.files.count) { [weak self] job in
            var undo: [UndoStep] = []
            do {
                for item in source.files {
                    if job.cancelRequested { break }
                    job.detail = item.Name
                    let url = try await Task.detached { try RemoteEngine.download(item, remote: source.remote, path: source.path, to: folder) }.value
                    undo.append(.trash(url))
                    if move {
                        try await Task.detached { try RemoteEngine.delete(item, remote: source.remote, path: source.path) }.value
                    }
                    job.completed += 1
                }
            } catch {
                if !undo.isEmpty { self?.undoRecords.append(UndoRecord(title: "部分远程下载", steps: undo)) }
                throw error
            }
            return undo
        }
    }
    func opposite(move: Bool) {
        guard let other = panes.first(where: { $0.id != activePane.id }) else { notice = "请先添加另一个窗格。"; return }
        if let remoteSource = remoteSelection(in: activePane) {
            if let remoteDest = other.remoteLocation {
                transferRemote(remoteSource, to: remoteDest, move: move)
            } else {
                downloadRemote(remoteSource, to: other.url, move: move)
            }
            return
        }
        transfer(activePane.selected.map(\.url), to: other.url, move: move)
    }
    func create(directory: Bool, template: FileTemplate? = nil, in destination: URL? = nil) {
        let folder = destination ?? activePane.url
        if let remote = folder.remoteLocation {
            guard directory else { notice = "远程位置当前仅支持新建文件夹。"; return }
            guard let name = prompt("远程新建文件夹", initial: "新建文件夹") else { return }
            enqueue("远程新建文件夹 \(name)") { _ in
                try await Task.detached { try RemoteEngine.mkdir(remote: remote.remote, path: remote.path, name: name) }.value
                return []
            }
            return
        }
        let initial = directory ? "新建文件夹" : template?.resolvedFilename() ?? "未命名.txt"
        guard let name = prompt(directory ? "新建文件夹" : "新建文件", initial: initial) else { return }
        let contents = template?.content
        enqueue("新建 \(name)") { _ in let url = try await Task.detached { try FileEngine.create(in: folder, name: name, contents: contents, directory: directory) }.value; return [.trash(url)] }
    }
    func renameRemoteSelection(_ pane: PaneModel? = nil) {
        let target = pane ?? activePane
        guard let loc = target.remoteLocation, let item = target.selected.first else { return }
        guard let newName = prompt("远程重命名", initial: item.name) else { return }
        let remoteItem = item.remoteItem
        enqueue("远程重命名 \(item.name)") { _ in
            try await Task.detached { try RemoteEngine.rename(remoteItem, remote: loc.remote, path: loc.path, to: newName) }.value
            return []
        }
    }
    func trash(_ urls: [URL]? = nil) {
        let urls = urls ?? activePane.selected.map(\.url)
        let remoteURLs = urls.filter(\.isRemoteFindx)
        if !remoteURLs.isEmpty {
            let items = activePane.items.filter { remoteURLs.contains($0.url) }
            guard !items.isEmpty, confirm("删除远程项目？", message: "将从远程服务器永久删除选中的 \(items.count) 个项目，此操作无法撤销。", action: "删除") else { return }
            enqueue("删除远程项目", total: items.count) { job in
                for item in items {
                    if job.cancelRequested { break }
                    guard let loc = item.url.remoteLocation else { continue }
                    job.detail = item.name
                    let remoteItem = item.remoteItem
                    let parentPath = loc.parent.path
                    try await Task.detached { try RemoteEngine.delete(remoteItem, remote: loc.remote, path: parentPath) }.value
                    job.completed += 1
                }
                return []
            }
            return
        }
        guard !urls.isEmpty, confirm("移到废纸篓？", message: "选中的 \(urls.count) 个项目可在废纸篓恢复。", action: "移到废纸篓") else { return }
        enqueue("移到废纸篓", total: urls.count) { [weak self] job in
            var undo: [UndoStep] = []
            do {
                for url in urls {
                    if job.cancelRequested { break }
                    let trashURL: URL = try await Task.detached {
                        var resulting: NSURL?; try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                        guard let result = resulting as URL? else { throw FindxError.message("系统未返回废纸篓路径。") }; return result
                    }.value
                    undo.append(.move(trashURL, url)); job.completed += 1
                }
            } catch { if !undo.isEmpty { self?.undoRecords.append(UndoRecord(title: "部分移到废纸篓", steps: undo)) }; throw error }
            return undo
        }
    }
    func undo() {
        guard let record = undoRecords.popLast() else { return }
        enqueue("撤销：" + record.title, total: record.steps.count) { [weak self] job in
            var remaining = record.steps
            while let step = remaining.last {
                do {
                    try await Task.detached {
                        let fm = FileManager.default
                        switch step {
                        case .rename(let pairs): try FileEngine.rename(pairs)
                        case .restoreMedia(let original, let backup, let revision): try MediaEngine.restore(original, backup: backup, expected: revision)
                        case .fileIcon(let snapshot, let revision): try FileIconEngine.restore(snapshot, expected: revision)
                        case .trash(let url): if fm.fileExists(atPath: url.path) { try fm.trashItem(at: url, resultingItemURL: nil) }
                        case .move(let from, let to):
                            guard !fm.fileExists(atPath: to.path) else { throw FindxError.message("撤销目标已存在，未覆盖：\(to.path)") }; try fm.moveItem(at: from, to: to)
                        case .restore(let created, let original, let backup):
                            if fm.fileExists(atPath: created.path) { try fm.trashItem(at: created, resultingItemURL: nil) }
                            if let backup { try fm.moveItem(at: backup, to: original) }
                        }
                    }.value
                    if case .rename(let pairs) = step { self?.updateShelfPaths(pairs) }
                    if case .move(let from, let to) = step { self?.updateShelfPaths([(from,to)]) }
                    if case .fileIcon(let snapshot, _) = step { IconChanges.shared.invalidate([snapshot.url]) }
                    remaining.removeLast(); job.completed += 1
                } catch { self?.undoRecords.append(UndoRecord(title: record.title, steps: remaining)); throw error }
            }
            return []
        }
    }
    var shelfRenameInputs: [URL] = []
    func stash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var next = session
        var known = Set(next.stash)
        for url in urls where url.isFileURL && known.insert(url.path).inserted { next.stash.append(url.path) }
        let remoteURLs = urls.filter { ShelfStorage.isRemoteWebURL($0) }
        if !remoteURLs.isEmpty {
            var links = next.stashLinks ?? []
            var knownLinks = Set(links.map(\.url))
            for url in remoteURLs where knownLinks.insert(url.absoluteString).inserted {
                let title = url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? (url.host ?? url.absoluteString) : url.lastPathComponent
                links.append(StashedLink(url: url.absoluteString, title: title))
            }
            next.stashLinks = links
        }
        if windowCoordinator?.floatingShelf.visible != true { next.preferences.showShelf = true }
        if session.stash != next.stash || session.stashLinks != next.stashLinks || session.preferences.showShelf != next.preferences.showShelf { session = next }
    }
    func removeStashedLink(_ id: UUID) {
        var links = session.stashLinks ?? []
        links.removeAll { $0.id == id }
        session.stashLinks = links.isEmpty ? nil : links
        changed()
    }
    func downloadStashedLinks(_ links: [StashedLink], to folder: URL) {
        guard !links.isEmpty else { return }
        guard folder.isFileURL else { notice = "请选择本地目标文件夹。"; return }
        enqueue("下载暂存链接", total: links.count) { [weak self] job in
            var undo: [UndoStep] = []
            do {
                for link in links {
                    if job.cancelRequested { break }
                    guard let url = URL(string: link.url) else { continue }
                    job.detail = link.title
                    let saved = try await ShelfStorage.downloadLink(url, to: folder)
                    undo.append(.trash(saved))
                    job.completed += 1
                }
            } catch {
                if !undo.isEmpty { self?.undoRecords.append(UndoRecord(title: "部分链接下载", steps: undo)) }
                throw error
            }
            return undo
        }
    }
    func updateShelfPaths(_ pairs: [(URL,URL)]) {
        let updated = ShelfStorage.remap(session.stash,pairs:pairs)
        if updated != session.stash { session.stash = updated }
    }
    func addBookmark(_ url: URL? = nil) {
        let url = url ?? activePane.url
        guard !session.bookmarks.contains(where: { $0.path == url.path }) else { return }
        session.bookmarks.append(Bookmark(name: url.lastPathComponent, path: url.path)); changed()
    }
    var hashInputs: [URL] = []
    func hashes(_ files: [URL]? = nil) {
        hashInputs = files ?? activePane.selected.filter { !$0.isDirectory }.map(\.url)
        sheet = .hashes
    }
    func launch(terminal: Bool) {
        let url = activePane.url
        let app = URL(fileURLWithPath: terminal ? preferences.terminal : preferences.editor)
        let urls = terminal ? [url] : (activePane.selected.isEmpty ? [url] : activePane.selected.map(\.url))
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in if let error { Task { @MainActor in self?.notice = error.localizedDescription } } }
    }
    func run(_ action: QuickAction) {
        let folder = activePane.url, selected = activePane.selected.map(\.url), stash = session.stash
        var args: [String] = []
        for line in action.arguments.components(separatedBy: .newlines) where !line.isEmpty {
            if line == "$items" { args += selected.map(\.path) }
            else if line == "$stash_items" { args += stash }
            else { args.append(line.replacingOccurrences(of: "$folder", with: folder.path).replacingOccurrences(of: "$file", with: selected.first?.path ?? "")) }
        }
        enqueue(action.name) { [weak self] _ in
            let result = try await Task.detached { try ProcessRunner.checked(action.executable, args, directory: folder) }.value
            self?.detailTitle = action.name; self?.detailText = result.isEmpty ? "执行完成。" : result; return []
        }
    }
    func setTag(_ tag: String?) {
        let urls = activePane.selected.map(\.url)
        enqueue("设置访达标签", total: urls.count) { job in
            for file in urls {
                if job.cancelRequested { break }
                try await Task.detached {
                    try FinderTag.set(tag, on: file)
                }.value
                job.completed += 1
            }
            return []
        }
    }
    func link() {
        let urls = activePane.selected.map(\.url); let folder = activePane.url
        enqueue("创建符号链接", total: urls.count) { job in
            var undo: [UndoStep] = []
            do {
                for url in urls {
                    if job.cancelRequested { break }
                    let target = try await Task.detached {
                        let target = FileEngine.uniqueURL(folder.appendingPathComponent(url.lastPathComponent + " 链接"))
                        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: url)
                        return target
                    }.value
                    undo.append(.trash(target))
                    job.completed += 1
                }
            } catch {
                if !undo.isEmpty { self.undoRecords.append(UndoRecord(title: "部分符号链接", steps: undo)) }
                throw error
            }
            return undo
        }
    }
    var enabledColors: [ColorRule] { preferences.colorRules ? session.colorRules : [] }
    func colors(for item: FileItem) -> FileColors { FileColors(item:item,rules:enabledColors) }
}
enum ToolSheet: String, Identifiable { case rename, archive, sync, servers, settings, toolbar, sortSettings, tasks, display, media, hashes, shelfRename; var id: String { rawValue } }

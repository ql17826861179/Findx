import Foundation
import Combine

// Every window edits the same session and uses the same file-operation queue.
@MainActor final class SessionHub: ObservableObject {
    private var storedState: SessionState
    // Session snapshots are durable state, not a broadcast channel for every click.
    var state: SessionState {
        get { storedState }
        set {
            objectWillChange.send()
            storedState = newValue
            configurationChanged.send(newValue)
            scheduleSave()
        }
    }
    let configurationChanged = PassthroughSubject<SessionState, Never>()
    @Published var jobs: [FileJob] = []
    @Published var undoRecords: [UndoRecord] = []
    var queueTail: Task<Void, Never>?
    var clipboardMove = false
    var clipboardChange = -1
    var refreshWindows: (() -> Void)?
    var onSaveError: ((String) -> Void)?
    let persist: Bool
    let editors: TextDocuments
    let remoteDrag = RemoteDrag()
    var remoteClipboard: (selection: RemoteSelection, move: Bool)?
    var searchPanel: SpotlightPanel?
    @Published var searchIsKey = false
    let mediaUndoRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-media-undo-" + UUID().uuidString, isDirectory: true)
    var loadError: String?
    private var saveWork: DispatchWorkItem?
    private let writer: SessionWriter
    private var saveRevision: UInt64 = 0
    init(state: SessionState? = nil, persist: Bool = true, writer: SessionWriter = SessionWriter()) {
        self.persist = persist
        self.writer = writer
        editors = TextDocuments(draftRoot: persist ? Persistence.root.appendingPathComponent("Drafts") : nil)
        do { let value = try state ?? Persistence.load(); try value.validate(); self.storedState = value }
        catch { self.storedState = .initial(); loadError = "上次会话读取失败，原文件已保留。\n" + error.localizedDescription }
    }
    func captureWorkspace(_ workspace: Workspace) {
        guard let index = storedState.workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
        storedState.workspaces[index] = workspace
        scheduleSave()
    }
    func scheduleSave() {
        saveWork?.cancel()
        guard persist, state.preferences.autoSave else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task { do { try await self.save() } catch { self.onSaveError?("保存工作区失败：" + error.localizedDescription) } }
        }
        saveWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
    func save() async throws {
        guard persist else { return }
        saveWork?.cancel(); saveRevision += 1
        try await writer.write(state, revision: saveRevision)
    }
}

// Serial off-main writes; an older queued snapshot can never overwrite a newer one.
actor SessionWriter {
    private var latestRevision: UInt64 = 0
    private let persist: (SessionState) throws -> Void
    init(persist: @escaping (SessionState) throws -> Void = { try Persistence.save($0) }) { self.persist = persist }
    func write(_ state: SessionState, revision: UInt64) throws {
        guard revision > latestRevision else { return }
        try persist(state)
        latestRevision = revision
    }
}

import AppKit
import Combine
import CryptoKit

struct TextDraft: Codable {
    var base: TextFileSnapshot
    var text: String
    var encoding: TextEncoding
    var bom: Bool
    var newline: TextNewline
}
actor TextDraftStore {
    let root: URL?
    private var versions: [String: UInt64] = [:]
    init(root: URL?) { self.root = root }
    private func file(_ url: URL) -> URL? {
        let key = SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return root?.appendingPathComponent(key + ".json")
    }
    func load() -> [TextDraft] {
        guard let root, let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return urls.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < TextFileEngine.maximumBytes * 3, let data = try? Data(contentsOf: url) else { return nil }
            guard let draft = try? JSONDecoder().decode(TextDraft.self, from: data), draft.base.url.isFileURL, draft.text.utf8.count <= TextFileEngine.maximumBytes else { return nil }; return draft
        }
    }
    func store(_ draft: TextDraft, version: UInt64 = 0) throws {
        guard version >= versions[draft.base.url.path, default: 0] else { return }; versions[draft.base.url.path] = version
        guard let root, let file = file(draft.base.url) else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(draft).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func remove(_ url: URL, version: UInt64 = 0) throws {
        guard version >= versions[url.path, default: 0] else { return }; versions[url.path] = version
        guard let file = file(url), FileManager.default.fileExists(atPath: file.path) else { return }; try FileManager.default.removeItem(at: file)
    }
}

@MainActor final class TextEditorDocument: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    @Published var text = "" { didSet { if text != oldValue { contentRevision += 1 }; edited() } }
    private(set) var contentRevision = 0
    @Published var encoding = TextEncoding.utf8 { didSet { if encoding.bom.isEmpty && bom { bom = false }; edited() } }
    @Published var bom = false { didSet { edited() } }
    @Published var newline = TextNewline.lf { didSet { edited() } }
    @Published private(set) var base: TextFileSnapshot?
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var preview = false
    let undoManager = UndoManager()
    var changed: ((TextEditorDocument) -> Void)?
    private var restoring = false
    var modified: Bool { guard let base else { return false }; return text != base.text || encoding != base.encoding || bom != base.bom || newline != base.newline }
    var isMarkdown: Bool { ["md", "markdown"].contains(url.pathExtension.lowercased()) }
    init(url: URL, draft: TextDraft? = nil) {
        self.url = url
        if let draft {
            restoring = true; base = draft.base; text = draft.text; encoding = draft.encoding; bom = draft.bom; newline = draft.newline; restoring = false
        }
    }
    private func edited() { if !restoring { changed?(self) } }
    func registerEdit(range: NSRange, replacement: String) {
        let value = text as NSString
        guard range.location <= value.length, range.length <= value.length - range.location else { return }
        let previous = value.substring(with: range)
        let inverse = NSRange(location: range.location, length: replacement.utf16.count)
        undoManager.registerUndo(withTarget: self) { target in target.applyEdit(range: inverse, replacement: previous) }
        undoManager.setActionName("编辑文本")
    }
    func applyEdit(range: NSRange, replacement: String) {
        let value = text as NSString
        guard range.location <= value.length, range.length <= value.length - range.location else { return }
        registerEdit(range: range, replacement: replacement); text = value.replacingCharacters(in: range, with: replacement)
    }
    func load(encoding: TextEncoding? = nil) async {
        guard !busy else { return }; busy = true; error = nil
        do { let url = url; let snapshot = try await Task.detached { try TextFileEngine.read(url, encoding: encoding) }.value; accept(snapshot) }
        catch { self.error = error.localizedDescription }; busy = false
    }
    private func accept(_ snapshot: TextFileSnapshot) {
        restoring = true; base = snapshot; text = snapshot.text; encoding = snapshot.encoding; bom = snapshot.bom; newline = snapshot.newline
        undoManager.removeAllActions(); restoring = false; edited()
    }
    @discardableResult func save() async -> Bool {
        guard !busy, let base else { return false }; busy = true; error = nil
        let text = text, encoding = encoding, bom = bom, newline = newline
        do {
            let result = try await Task.detached { try TextFileEngine.save(base, text: text, encoding: encoding, bom: bom, newline: newline) }.value
            self.base = result
            if self.text == text, self.encoding == encoding, self.newline == newline {
                restoring = true; self.text = result.text; self.bom = result.bom; restoring = false
            }
            edited(); busy = false; return true
        } catch { self.error = error.localizedDescription; busy = false; return false }
    }
    func saveCopy(to url: URL) async -> TextFileSnapshot? {
        guard !busy else { return nil }; busy = true; error = nil
        let text = text, encoding = encoding, bom = bom, newline = newline
        do { let result = try await Task.detached { try TextFileEngine.saveCopy(url, text: text, encoding: encoding, bom: bom, newline: newline) }.value; busy = false; return result }
        catch { self.error = error.localizedDescription; busy = false; return nil }
    }
    func discard() { if let base { accept(base); error = nil } }
    var draft: TextDraft? { base.map { TextDraft(base: $0, text: text, encoding: encoding, bom: bom, newline: newline) } }
}

@MainActor final class TextDocuments: ObservableObject {
    @Published private(set) var documents: [String: TextEditorDocument] = [:]
    @Published var focused: UUID?
    @Published var lockingForQuit = false
    @Published private(set) var draftError: String?
    @Published private(set) var recoveryFinished = false
    let drafts: TextDraftStore
    private var draftTasks: [String: Task<Void, Never>] = [:]
    private var revision: UInt64 = 0
    private(set) var recoveryTask: Task<Void, Never>?
    var modified: [TextEditorDocument] { documents.values.filter(\.modified).sorted { $0.url.path < $1.url.path } }
    var busy: Bool { documents.values.contains { $0.busy } }
    var focusedDocument: TextEditorDocument? { documents.values.first { $0.id == focused } }
    init(draftRoot: URL?) {
        drafts = TextDraftStore(root: draftRoot)
        recoveryTask = Task { [weak self, drafts] in
            let recovered = await drafts.load()
            guard let self else { return }
            defer { recoveryFinished = true }
            for draft in recovered where documents[draft.base.url.path] == nil {
                let disk = await Task.detached { try? TextFileEngine.read(draft.base.url, encoding: draft.encoding) }.value
                if let disk, disk.text == draft.text, disk.encoding == draft.encoding, disk.bom == draft.bom, disk.newline == draft.newline { try? await drafts.remove(draft.base.url); continue }
                let document = TextEditorDocument(url: draft.base.url, draft: draft); register(document)
            }
        }
    }
    func document(at requested: URL) async -> TextEditorDocument {
        await recoveryTask?.value
        let url = await Task.detached { requested.resolvingSymlinksInPath().standardizedFileURL }.value
        if let existing = documents[url.path] { if !existing.modified, !existing.busy { Task { if !existing.modified { await existing.load() } } }; return existing }
        let document = TextEditorDocument(url: url); register(document)
        Task { await document.load() }; return document
    }
    private func register(_ document: TextEditorDocument) {
        documents[document.url.path] = document
        document.changed = { [weak self] document in self?.changed(document) }
    }
    private func changed(_ document: TextEditorDocument) {
        objectWillChange.send()
        let path = document.url.path
        draftTasks[path]?.cancel()
        let draft = document.modified ? document.draft : nil, url = document.url, store = drafts
        revision += 1; let version = revision
        draftTasks[path] = Task { [weak self] in
            if draft != nil { try? await Task.sleep(nanoseconds: 350_000_000); guard !Task.isCancelled else { return } }
            do { if let draft { try await store.store(draft, version: version) } else { try await store.remove(url, version: version) } }
            catch { self?.draftError = "草稿保存失败：" + error.localizedDescription }
        }
    }
    func flushDrafts() async {
        for task in draftTasks.values { task.cancel() }
        for document in documents.values {
            revision += 1; let version = revision
            do { if document.modified, let draft = document.draft { try await drafts.store(draft, version: version) } else { try await drafts.remove(document.url, version: version) } }
            catch { draftError = "草稿保存失败：" + error.localizedDescription }
        }
    }
    func saveAll() async -> Bool {
        for document in modified where !(await document.save()) { return false }; await flushDrafts(); return true
    }
    func discardAll() async { for document in modified { document.discard() }; await flushDrafts() }
}

import XCTest
import AppKit
@testable import Findx

final class TextEditorTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-text-" + UUID().uuidString); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func file(_ name: String = "notes.txt", data: Data = Data("original\n".utf8)) throws -> URL { let url = root.appendingPathComponent(name); try data.write(to: url); return url }
    func testUTF8BOMCRLFPreservesUnicodeEncodingAndPermissions() throws {
        var url = try file(data: Data([0xef,0xbb,0xbf]) + Data("中文 café 😊\r\nline\r\n".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o751], ofItemAtPath: url.path)
        let oldDate = Date(timeIntervalSince1970: 1_000_000); try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: url.path)
        var values = URLResourceValues(); values.tagNames = ["工作"]; try url.setResourceValues(values)
        let original = try TextFileEngine.read(URL(fileURLWithPath: url.path)); XCTAssertTrue(original.bom); XCTAssertEqual(original.newline, .crlf); XCTAssertFalse(original.text.contains("\r"))
        _ = try TextFileEngine.save(original, text: original.text + "完成\n", encoding: original.encoding, bom: original.bom, newline: original.newline)
        let bytes = try Data(contentsOf: url); XCTAssertTrue(bytes.starts(with: [0xef,0xbb,0xbf])); XCTAssertTrue(String(decoding: bytes.dropFirst(3), as: UTF8.self).hasSuffix("完成\r\n"))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber; XCTAssertEqual(permissions?.intValue, 0o751)
        XCTAssertEqual(try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames, ["工作"])
        let newDate = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date; XCTAssertGreaterThan(newDate ?? oldDate, oldDate)
    }
    func testUTF16AndUTF32ByteOrderRoundTripWithoutExtraBOM() throws {
        for encoding in [TextEncoding.utf16LE,.utf16BE,.utf32LE,.utf32BE] {
            let data = try TextFileEngine.data("甲乙\n🙂", encoding: encoding, bom: true, newline: .lf)
            let url = try file(encoding.rawValue + ".txt", data: data), snapshot = try TextFileEngine.read(url)
            XCTAssertEqual(snapshot.encoding, encoding); XCTAssertEqual(snapshot.text, "甲乙\n🙂")
            _ = try TextFileEngine.save(snapshot, text: snapshot.text, encoding: encoding, bom: true, newline: .lf)
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
    }
    func testLegacyEncodingsRequireExplicitChoiceAndRefuseLossySave() throws {
        let data = try TextFileEngine.data("café £", encoding: .windows1252, bom: false, newline: .lf)
        let url = try file(data: data); XCTAssertThrowsError(try TextFileEngine.read(url))
        let snapshot = try TextFileEngine.read(url, encoding: .windows1252); XCTAssertEqual(snapshot.text, "café £")
        XCTAssertThrowsError(try TextFileEngine.save(snapshot, text: "你好", encoding: .windows1252, bom: false, newline: .lf)); XCTAssertEqual(try Data(contentsOf: url), data)
        let gb = try TextFileEngine.data("中文人民币", encoding: .gb18030, bom: false, newline: .lf)
        XCTAssertEqual(try TextFileEngine.read(file("gb.txt", data: gb), encoding: .gb18030).text, "中文人民币")
    }
    func testExternalSameLengthModificationIsDetectedWithoutOverwriting() throws {
        let url = try file(data: Data("one".utf8)), snapshot = try TextFileEngine.read(url)
        try Data("two".utf8).write(to: url)
        XCTAssertThrowsError(try TextFileEngine.save(snapshot, text: "mine", encoding: .utf8, bom: false, newline: .lf))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "two")
    }
    func testReplacementWithIdenticalContentsStillRejectsStaleIdentity() throws {
        let url = try file(), snapshot = try TextFileEngine.read(url)
        try Data("original\n".utf8).write(to: url, options: .atomic)
        XCTAssertThrowsError(try TextFileEngine.save(snapshot, text: "mine", encoding: .utf8, bom: false, newline: .lf))
    }
    func testEditingSymlinkWritesTargetAndPreservesLink() throws {
        let target = try file(), link = root.appendingPathComponent("alias.txt"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let snapshot = try TextFileEngine.read(link); XCTAssertEqual(snapshot.url, target.standardizedFileURL)
        _ = try TextFileEngine.save(snapshot, text: "saved", encoding: .utf8, bom: false, newline: .lf)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path); XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "saved")
    }
    func testSaveCopyNeverOverwritesAndCleansPrivateStaging() throws {
        let existing = try file()
        XCTAssertThrowsError(try TextFileEngine.saveCopy(existing, text: "mine", encoding: .utf8, bom: false, newline: .lf))
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "original\n")
        let copy = root.appendingPathComponent("copy.txt"); _ = try TextFileEngine.saveCopy(copy, text: "copy\n", encoding: .utf8, bom: false, newline: .cr)
        XCTAssertEqual(try Data(contentsOf: copy), Data("copy\r".utf8)); XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".findx-text-") })
    }
    func testBinaryOversizedAndNonFileURLsAreRejected() throws {
        XCTAssertThrowsError(try TextFileEngine.read(file(data: Data([0,1,2,3]))))
        let huge = try file("huge.txt", data: Data()); let handle = try FileHandle(forWritingTo: huge); try handle.truncate(atOffset: UInt64(TextFileEngine.maximumBytes + 1)); try handle.close()
        XCTAssertThrowsError(try TextFileEngine.read(huge)); XCTAssertThrowsError(try TextFileEngine.read(URL(string: "https://example.invalid/private")!))
    }
    func testMarkdownASTHandlesTablesCodeListsAndRawHTMLAsLiteral() {
        let parsed = MarkdownPreviewParser.parse("# Title\n\n| A | B |\n|---|---|\n|one|two|\n\n3. third\n4. fourth\n\n- [x] done\n\n```swift\nlet x = 1\n```\n\n<script>alert(1)</script>\n")
        XCTAssertTrue(parsed.contains { $0.kind == .heading(1) }); XCTAssertTrue(parsed.contains { $0.kind == .table && $0.rows.count == 2 })
        XCTAssertTrue(parsed.contains { $0.kind == .code && $0.text.contains("let x = 1") }); XCTAssertTrue(parsed.contains { $0.kind == .literal && $0.text.contains("<script>") })
        XCTAssertTrue(parsed.flatMap(\.children).contains { $0.kind == .item("3.") }); XCTAssertTrue(parsed.flatMap(\.children).contains { $0.kind == .item("☑") })
    }
    func testDraftVersionPreventsLateWritesFromResurrectingRemovedDrafts() async throws {
        let snapshot = try TextFileEngine.read(file()), store = TextDraftStore(root: root.appendingPathComponent("drafts"))
        let draft = TextDraft(base: snapshot, text: "edit", encoding: .utf8, bom: false, newline: .lf)
        try await store.store(draft, version: 1); try await store.remove(snapshot.url, version: 2); try await store.store(draft, version: 1)
        let loaded = await store.load(); XCTAssertTrue(loaded.isEmpty)
    }
    @MainActor func testDraftRecoveryRetainsUnsavedTextAndClearsAfterSuccessfulSave() async throws {
        let url = try file(), storeURL = root.appendingPathComponent("drafts"), store = TextDraftStore(root: storeURL)
        let snapshot = try TextFileEngine.read(url); try await store.store(TextDraft(base: snapshot, text: "unsaved\n", encoding: .utf8, bom: false, newline: .lf))
        let registry = TextDocuments(draftRoot: storeURL); await registry.recoveryTask?.value
        let document = await registry.document(at: url); XCTAssertTrue(document.modified); XCTAssertEqual(document.text, "unsaved\n")
        let saved = await document.save(); XCTAssertTrue(saved); await registry.flushDrafts(); XCTAssertFalse(document.modified)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "unsaved\n"); let drafts = await store.load(); XCTAssertTrue(drafts.isEmpty)
    }
    @MainActor func testRecoveredDraftConflictsKeepBothExternalFileAndDraft() async throws {
        let url = try file(), storeURL = root.appendingPathComponent("drafts"), store = TextDraftStore(root: storeURL), snapshot = try TextFileEngine.read(url)
        try await store.store(TextDraft(base: snapshot, text: "my changes", encoding: .utf8, bom: false, newline: .lf)); try Data("external".utf8).write(to: url)
        let registry = TextDocuments(draftRoot: storeURL); await registry.recoveryTask?.value; let doc = await registry.document(at: url)
        let saved = await doc.save(); XCTAssertFalse(saved); XCTAssertTrue(doc.modified); XCTAssertEqual(doc.text, "my changes"); XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "external")
        await registry.flushDrafts(); let recovered = await store.load(); XCTAssertEqual(recovered.first?.text, "my changes")
    }
    @MainActor func testAliasesShareOneBufferAndSaveNormalizesNewlines() async throws {
        let url = try file(), link = root.appendingPathComponent("link.txt"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let registry = TextDocuments(draftRoot: nil), doc = await registry.document(at: url), alias = await registry.document(at: link)
        for _ in 0..<100 where doc.base == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(doc === alias); doc.text = "one\r\ntwo"; let saved = await doc.save(); XCTAssertTrue(saved); XCTAssertFalse(doc.modified); XCTAssertEqual(doc.text, "one\ntwo")
    }
    @MainActor func testRangeUndoAndRedoRetainSharedDocumentText() async throws {
        let doc = TextEditorDocument(url: try file(data: Data("A🙂B".utf8))); await doc.load()
        doc.undoManager.beginUndoGrouping(); doc.applyEdit(range: NSRange(location: 1, length: 2), replacement: "中文"); doc.undoManager.endUndoGrouping()
        XCTAssertEqual(doc.text, "A中文B"); doc.undoManager.undo(); XCTAssertEqual(doc.text, "A🙂B"); XCTAssertFalse(doc.modified)
        doc.undoManager.redo(); XCTAssertEqual(doc.text, "A中文B"); XCTAssertTrue(doc.modified)
    }
    @MainActor func testSaveAllStopsOnConflictAndKeepsRemainingDraft() async throws {
        let a = try file("a.txt"), b = try file("b.txt"), registry = TextDocuments(draftRoot: root.appendingPathComponent("drafts"))
        let first = await registry.document(at: a), second = await registry.document(at: b)
        for _ in 0..<100 where first.base == nil || second.base == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        first.text = "saved A"; second.text = "my B"; try Data("external B".utf8).write(to: b)
        let result = await registry.saveAll(); XCTAssertFalse(result); XCTAssertFalse(first.modified); XCTAssertTrue(second.modified)
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "saved A"); XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "external B")
        await registry.flushDrafts(); let drafts = await registry.drafts.load(); XCTAssertEqual(drafts.map(\.text), ["my B"])
    }
    @MainActor func testNativeTypingRegistersOnlyDocumentUndoAndPreservesSurroundingNewlines() async throws {
        let doc = TextEditorDocument(url: try file(data: Data("Original text.\n\n| A | B |\n".utf8))); await doc.load()
        let registry = TextDocuments(draftRoot: nil), coordinator = NativeTextEditor.Coordinator(document: doc, documents: registry)
        let view = SourceTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300)); view.document = doc; view.allowsUndo = false; view.isRichText = false; view.delegate = coordinator; view.string = doc.text
        view.setSelectedRange(NSRange(location: "Original text.".utf16.count, length: 0))
        doc.undoManager.beginUndoGrouping()
        for character in " Added in Findx." { view.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        doc.undoManager.endUndoGrouping()
        XCTAssertEqual(doc.text, "Original text. Added in Findx.\n\n| A | B |\n")
        doc.undoManager.undo(); XCTAssertEqual(doc.text, "Original text.\n\n| A | B |\n")
        doc.undoManager.redo(); XCTAssertEqual(doc.text, "Original text. Added in Findx.\n\n| A | B |\n")
    }
}

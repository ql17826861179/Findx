import XCTest
import CArchive
@testable import Findx

final class FileEngineTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.appendingPathComponent("FindxTests-" + UUID().uuidString); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { if let root { try? FileManager.default.removeItem(at: root) } }
    func folder(_ name: String) throws -> URL { let url = root.appendingPathComponent(name); try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url }
    @discardableResult func file(_ name: String, _ text: String = "hello", in directory: URL? = nil) throws -> URL { let url = (directory ?? root).appendingPathComponent(name); try Data(text.utf8).write(to: url); return url }
    func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
    func testCopyKeepsBothAndPreservesOriginal() throws {
        let a = try folder("a"), b = try folder("b"), source = try file("report.txt", "new", in: a), old = try file("report.txt", "old", in: b)
        let copy = try FileEngine.transfer(source, to: b, move: false)
        XCTAssertNotEqual(copy, old); XCTAssertEqual(try text(old), "old"); XCTAssertEqual(try text(copy), "new"); XCTAssertEqual(try text(source), "new")
    }
    func testMoveToSameParentIsNoOp() throws {
        let source = try file("source.txt")
        XCTAssertEqual(try FileEngine.transfer(source, to: root, move: true), source)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }
    func testRefusesRecursiveCopyIncludingSymlinkDestination() throws {
        let source = try folder("parent"), child = try folder("parent/child"), alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: child)
        XCTAssertThrowsError(try FileEngine.transfer(source, to: child, move: false))
        XCTAssertThrowsError(try FileEngine.transfer(source, to: alias, move: false))
    }
    func testFailedCopyCleansStagingAndDoesNotCreateFinal() throws {
        let destination = try folder("out")
        XCTAssertThrowsError(try FileEngine.transfer(root.appendingPathComponent("missing"), to: destination, move: false))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    }
    func testCreateRejectsPathTraversalAndPreservesExistingFile() throws {
        for name in ["", ".", "..", "../escape", "a/b", "bad\0name"] { XCTAssertThrowsError(try FileEngine.create(in: root, name: name, contents: nil, directory: false)) }
        let old = try file("a.txt", "original")
        let new = try FileEngine.create(in: root, name: "a.txt", contents: "new", directory: false)
        XCTAssertNotEqual(new, old); XCTAssertEqual(try text(old), "original")
    }
    func testBatchRenameSupportsSwapsAndCanUndo() throws {
        let a = try file("a.txt", "A"), b = try file("b.txt", "B")
        try FileEngine.rename([(a,b), (b,a)])
        XCTAssertEqual(try text(a), "B"); XCTAssertEqual(try text(b), "A")
        try FileEngine.rename([(b,a), (a,b)])
        XCTAssertEqual(try text(a), "A"); XCTAssertEqual(try text(b), "B")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".findx") })
    }
    func testBatchRenamePreflightsExternalCollision() throws {
        let a = try file("a.txt", "A"), b = try file("b.txt", "B"), c = root.appendingPathComponent("c.txt")
        XCTAssertThrowsError(try FileEngine.rename([(a,c), (b,a), (c,b)]))
        XCTAssertEqual(try text(a), "A"); XCTAssertEqual(try text(b), "B"); XCTAssertFalse(FileManager.default.fileExists(atPath: c.path))
        let occupied = try file("occupied.txt")
        XCTAssertThrowsError(try FileEngine.rename([(a, occupied)])); XCTAssertEqual(try text(a), "A")
    }
    func testCaseOnlyRenameAndUnicodeRecipe() throws {
        let a = try file("report.txt")
        let b = root.appendingPathComponent("REPORT.txt")
        try FileEngine.rename([(a,b)]); XCTAssertEqual(try text(b), "hello")
        let chinese = try file("财务2026-11.xlsx")
        var recipe = RenameRecipe(); recipe.find = #"(\d{4})-(\d{2})"#; recipe.replace = "$1年$2月"; recipe.regex = true; recipe.prefix = "已核对-"
        XCTAssertEqual(try recipe.name(for: chinese, index: 0), "已核对-财务2026年11月.xlsx")
        recipe.find = "["; XCTAssertThrowsError(try recipe.name(for: chinese, index: 0))
    }
    func testDuplicateRenameTargetsAreRejectedBeforeMutation() throws {
        let a = try file("a.txt"), b = try file("b.txt"); var r = RenameRecipe(); r.base = "same"
        XCTAssertThrowsError(try FileEngine.renamePlan([a,b], recipe: r)); XCTAssertTrue(FileManager.default.fileExists(atPath: a.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }
    func testFilteringAndStableDescendingOrder() throws {
        XCTAssertTrue(SearchMode.words.matches("2026 财务 报告.xlsx", query: "报告 2026"))
        XCTAssertTrue(SearchMode.wildcard.matches("Report.xlsx", query: "*.XLSX"))
        XCTAssertFalse(SearchMode.regex.matches("test", query: "["))
        let a = try folder("a"), b = try folder("b")
        let first = FileItem(try file("same.txt", in: a)), second = FileItem(try file("same.txt", in: b))
        let sorted = FileItem.sorted([first,second], by: .name, ascending: false, foldersFirst: false)
        XCTAssertEqual(sorted.map(\.url.path), [first.url.path,second.url.path].sorted(by: >))
    }
    func testStreamingHashesKnownVector() throws {
        let url = try file("abc.txt", "abc"), result = try FileEngine.hashes(url)
        XCTAssertTrue(result.contains("900150983cd24fb0d6963f7d28e17f72")); XCTAssertTrue(result.contains("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")); XCTAssertTrue(result.contains("352441c2"))
    }
    func testArchiveRoundTripsAndLiteralShellCharacters() throws {
        let source = try folder("source"), out = try folder("out")
        let url = try file("-literal $(touch SHOULD_NOT_EXIST).txt", "payload", in: source)
        for format in ["zip","7z","tar.gz"] {
            let archive = try ArchiveEngine.create([url], to: out.appendingPathComponent("roundtrip." + format), format: format)
            let entries = try ArchiveEngine.entries(archive); XCTAssertTrue(entries.contains { $0.path == url.lastPathComponent })
            let extracted = try ArchiveEngine.extract(archive, to: out)
            XCTAssertEqual(try text(extracted.appendingPathComponent(url.lastPathComponent)), "payload")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("SHOULD_NOT_EXIST").path))
    }
    func testEncryptedZipAnd7zCreation() throws {
        let source = try file("private.txt", "secret-test-payload"), out = try folder("out")
        for format in ["zip", "7z"] {
            let files = try ArchiveEngine.createAdvanced([source], to: out.appendingPathComponent("encrypted." + format), format: format, password: "test-only-password", volumeMB: 0, omitJunk: true)
            XCTAssertEqual(files.count, 1)
            let helper = try XCTUnwrap(ProcessRunner.helper("7zz"))
            let r = try ProcessRunner.run(helper, ["t", "-ptest-only-password", files[0].path])
            XCTAssertEqual(r.status, 0)
            if format == "zip" { let extracted = try ArchiveEngine.extract(files[0], to: out, password: "test-only-password"); XCTAssertEqual(try text(extracted.appendingPathComponent("private.txt")), "secret-test-payload") }
        }
    }
    func testArchiveRejectsTraversalAndLinksWithoutWritingOutside() throws {
        let out = try folder("out")
        for (path, link) in [("../escaped.txt", false), ("/tmp/findx-absolute-test", false), ("link", true)] {
            let archive = root.appendingPathComponent(UUID().uuidString + ".tar")
            try maliciousArchive(archive, path: path, link: link)
            XCTAssertThrowsError(try ArchiveEngine.extract(archive, to: out))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escaped.txt").path))
    }
    func testSyncPreviewUpdatesNewerAndKeepsBackup() throws {
        let left = try folder("left"), right = try folder("right")
        let old = try file("data.txt", "old", in: right), new = try file("data.txt", "new", in: left)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 200)], ofItemAtPath: new.path)
        let entries = try SyncEngine.plan(left: left, right: right, direction: "right", hidden: false, exclude: "")
        XCTAssertEqual(entries.count, 1); XCTAssertEqual(try text(old), "old")
        let result = try SyncEngine.apply(entries[0]); XCTAssertEqual(try text(old), "new"); XCTAssertEqual(try text(XCTUnwrap(result.backup)), "old")
    }
    func testSyncRefusesStalePreviewAndEqualTimeConflict() throws {
        let left = try folder("left"), right = try folder("right")
        let new = try file("data.txt", "newer", in: left), old = try file("data.txt", "old", in: right)
        let same = Date(timeIntervalSince1970: 100)
        try FileManager.default.setAttributes([.modificationDate: same], ofItemAtPath: new.path); try FileManager.default.setAttributes([.modificationDate: same], ofItemAtPath: old.path)
        XCTAssertThrowsError(try SyncEngine.plan(left: left, right: right, direction: "both", hidden: false, exclude: ""))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 200)], ofItemAtPath: new.path)
        let entries = try SyncEngine.plan(left: left, right: right, direction: "right", hidden: false, exclude: "")
        try Data("user edited".utf8).write(to: old)
        XCTAssertThrowsError(try SyncEngine.apply(entries[0])); XCTAssertEqual(try text(old), "user edited")
    }
    func testSyncExclusionNestedPackagesAndSymlinkProtection() throws {
        let left = try folder("left"), right = try folder("right"), package = try folder("left/Sample.app/Contents"), excluded = try folder("left/.git")
        try file("data.bin", in: package); try file("ignored", in: excluded)
        let entries = try SyncEngine.plan(left: left, right: right, direction: "right", hidden: true, exclude: ".git")
        XCTAssertEqual(entries.map(\.relative), ["Sample.app/Contents/data.bin"])
        let outside = try folder("outside"), alias = right.appendingPathComponent("Sample.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        XCTAssertThrowsError(try SyncEngine.apply(entries[0])); XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }
    func testWorkspaceTreeAndSessionRoundTrip() throws {
        let state = SessionState.initial(), data = try JSONEncoder().encode(state), decoded = try JSONDecoder().decode(SessionState.self, from: data)
        XCTAssertEqual(state.workspaces[0].tree, decoded.workspaces[0].tree)
        let tree = state.workspaces[0].tree, id = tree.ids[0], fresh = UUID()
        let split = tree.replacing(id, with: .split(vertical: true, children: [.pane(id), .pane(fresh)]))
        XCTAssertTrue(split.ids.contains(fresh)); XCTAssertEqual(split.removing(fresh), tree)
    }
    func testRcloneLocalBackendWithUnicodeFiles() throws {
        let source = try folder("source"), destination = try folder("remote"), download = try folder("download")
        let file = try file("测试 空格.txt", "remote-payload", in: source)
        let config = try self.file("test.conf", "[fixture]\ntype = alias\nremote = \(destination.path)\n")
        let helper = try XCTUnwrap(ProcessRunner.helper("rclone"))
        let common = ["--config", config.path]
        XCTAssertEqual(try ProcessRunner.run(helper, ["copyto", file.path, "fixture:测试 空格.txt"] + common).status, 0)
        let json = try ProcessRunner.checked(helper, ["lsjson", "fixture:"] + common)
        let items = try JSONDecoder().decode([RemoteItem].self, from: Data(json.utf8)); XCTAssertEqual(items.first?.Name, file.lastPathComponent)
        XCTAssertEqual(try ProcessRunner.run(helper, ["copy", "fixture:", download.path] + common).status, 0)
        XCTAssertEqual(try text(download.appendingPathComponent(file.lastPathComponent)), "remote-payload")
    }
    private func maliciousArchive(_ url: URL, path: String, link: Bool) throws {
        let writer = try XCTUnwrap(archive_write_new()); defer { archive_write_free(writer) }
        archive_write_set_format_pax_restricted(writer); XCTAssertEqual(url.path.withCString { archive_write_open_filename(writer, $0) }, ARCHIVE_OK)
        let entry = try XCTUnwrap(archive_entry_new()); defer { archive_entry_free(entry) }
        path.withCString { archive_entry_set_pathname(entry, $0) }; archive_entry_set_perm(entry, 0o644)
        if link { archive_entry_set_filetype(entry, 0o120000); "/tmp".withCString { archive_entry_set_symlink(entry, $0) } }
        else { archive_entry_set_filetype(entry, 0o100000); archive_entry_set_size(entry, 4) }
        XCTAssertEqual(archive_write_header(writer, entry), ARCHIVE_OK)
        if !link { let bytes: [UInt8] = [116,101,115,116]; _ = bytes.withUnsafeBytes { archive_write_data(writer, $0.baseAddress, $0.count) } }
        archive_write_close(writer)
    }
}

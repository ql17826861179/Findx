import XCTest
import AppKit
import ImageIO
@testable import Findx

final class FileSystemIntegrationTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-system-test-" + UUID().uuidString); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func file(_ name: String = "文件 with spaces.txt") throws -> URL { let url = root.appendingPathComponent(name); try Data("business content".utf8).write(to: url); return url }
    func icon(_ color: CGColor = CGColor(red: 1, green: 0, blue: 0, alpha: 1)) throws -> Data {
        let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color); context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        return try FileIconEngine.png(FileIconEngine.square(context.makeImage()!))
    }
    func testCreatesNativeFinderAliasWithoutChangingSourceOrOverwriting() throws {
        let source = try file(), original = try Data(contentsOf: source)
        let first = try FinderAliasEngine.create(source, in: root), second = try FinderAliasEngine.create(source, in: root)
        XCTAssertNotEqual(first,second); XCTAssertEqual(try Data(contentsOf: source), original)
        let properties = try first.resourceValues(forKeys: [.isAliasFileKey,.isSymbolicLinkKey])
        XCTAssertEqual(properties.isAliasFile,true); XCTAssertNotEqual(properties.isSymbolicLink,true)
        XCTAssertEqual(try FinderAliasEngine.resolve(first)?.standardizedFileURL, source.standardizedFileURL)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".findx-alias-") })
    }
    func testFolderAliasTracksTargetRename() throws {
        let original = root.appendingPathComponent("folder"); try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let alias = try FinderAliasEngine.create(original, in: root), moved = root.appendingPathComponent("renamed folder")
        try FileManager.default.moveItem(at: original, to: moved)
        XCTAssertEqual(try FinderAliasEngine.resolve(alias)?.standardizedFileURL, moved.standardizedFileURL)
    }
    func testOrdinaryFilesAndSymlinksAreNotMisreadAsFinderAlias() throws {
        let original = try file(), link = root.appendingPathComponent("symbolic-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        XCTAssertNil(try FinderAliasEngine.resolve(original)); XCTAssertNil(try FinderAliasEngine.resolve(link))
        XCTAssertThrowsError(try FinderAliasEngine.create(root.appendingPathComponent("missing"), in: root))
        XCTAssertThrowsError(try FinderAliasEngine.create(original, in: URL(string: "https://example.com")!))
    }
    func testIconSourceRetainsAspectRatioInTransparent1024Canvas() throws {
        let source = root.appendingPathComponent("wide.png"); try icon().write(to: source)
        let encoded = try FileIconEngine.imageData(from: source), image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(encoded as CFData,nil)!,0,nil)!
        XCTAssertEqual(image.width,1024); XCTAssertEqual(image.height,1024)
        let context = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:4096,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image,in:CGRect(x:0,y:0,width:1024,height:1024)); let data = context.data!.assumingMemoryBound(to:UInt8.self)
        XCTAssertEqual(data[3],0); XCTAssertGreaterThan(data[(512 * 1024 + 512) * 4],240); XCTAssertGreaterThan(data[(512 * 1024 + 512) * 4 + 3],240)
    }
    func testFileIconSetResetAndUndoPreserveContentsTagsAndPermissions() throws {
        var source = try file(); let original = try Data(contentsOf: source)
        var tags = URLResourceValues(); tags.tagNames = ["工作"]; try source.setResourceValues(tags)
        try FileManager.default.setAttributes([.posixPermissions:0o640],ofItemAtPath:source.path)
        let before = try FileIconEngine.revision(source)
        let setting = try XCTUnwrap(FileIconEngine.set(source,image:icon()))
        XCTAssertTrue(try FileIconEngine.revision(source).custom)
        let clearing = try XCTUnwrap(FileIconEngine.set(source,image:nil))
        XCTAssertFalse(try FileIconEngine.revision(source).custom)
        try FileIconEngine.restore(clearing.previous,expected:clearing.current)
        XCTAssertEqual(try FileIconEngine.revision(source),setting.current)
        try FileIconEngine.restore(setting.previous,expected:setting.current)
        XCTAssertEqual(try FileIconEngine.revision(source),before)
        XCTAssertEqual(try Data(contentsOf:source),original)
        XCTAssertEqual(try URL(fileURLWithPath:source.path).resourceValues(forKeys:[.tagNamesKey]).tagNames,["工作"])
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:source.path)[.posixPermissions] as? NSNumber)?.intValue,0o640)
    }
    func testFolderIconUndoRestoresExactResourcesAcrossMultipleChanges() throws {
        let folder = root.appendingPathComponent("folder"); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        let content = folder.appendingPathComponent("report.txt");try Data("keep".utf8).write(to:content)
        let original = try FileIconEngine.revision(folder)
        let first = try XCTUnwrap(FileIconEngine.set(folder,image:icon()))
        let second = try XCTUnwrap(FileIconEngine.set(folder,image:icon(CGColor(red:0,green:0,blue:1,alpha:1))))
        try FileIconEngine.restore(second.previous,expected:second.current)
        XCTAssertEqual(try FileIconEngine.revision(folder),first.current)
        try FileIconEngine.restore(first.previous,expected:first.current)
        XCTAssertEqual(try FileIconEngine.revision(folder),original)
        XCTAssertEqual(try Data(contentsOf:content),Data("keep".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:folder.path),["report.txt"])
    }
    func testIconUndoRefusesExternalIconChangesAndReplacedFileIdentity() throws {
        let source = try file(), first = try XCTUnwrap(FileIconEngine.set(source,image:icon()))
        _ = try FileIconEngine.set(source,image:icon(CGColor(red:0,green:1,blue:0,alpha:1)))
        let external = try FileIconEngine.revision(source)
        XCTAssertThrowsError(try FileIconEngine.restore(first.previous,expected:first.current))
        XCTAssertEqual(try FileIconEngine.revision(source),external)
        let replacement = try file("replacement.txt"); try FileManager.default.removeItem(at:source);try FileManager.default.moveItem(at:replacement,to:source)
        XCTAssertThrowsError(try FileIconEngine.restore(first.previous,expected:external))
        XCTAssertFalse(try FileIconEngine.revision(source).custom)
    }
    func testIconDoesNotOverwriteAnUnrelatedReservedFilename() throws {
        let folder = root.appendingPathComponent("folder"); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        let reserved = folder.appendingPathComponent("Icon\r"); try Data("unrelated business data".utf8).write(to:reserved)
        XCTAssertThrowsError(try FileIconEngine.set(folder,image:icon()))
        XCTAssertEqual(try Data(contentsOf:reserved),Data("unrelated business data".utf8))
    }
    func testIconUndoLeavesSubsequentFileContentEditsUntouched() throws {
        let source = try file(), change = try XCTUnwrap(FileIconEngine.set(source,image:icon()))
        try Data("later content".utf8).write(to:source)
        try FileIconEngine.restore(change.previous,expected:change.current)
        XCTAssertEqual(try Data(contentsOf:source),Data("later content".utf8));XCTAssertFalse(try FileIconEngine.revision(source).custom)
    }
    func testDropOperationHonorsExplicitModifiersAndSourceCapabilities() {
        XCTAssertEqual(FileDropIntent.operation(modifiers:[],allowed:[.copy,.move]),.copy)
        XCTAssertEqual(FileDropIntent.operation(modifiers:.command,allowed:[.copy,.move]),.move)
        XCTAssertEqual(FileDropIntent.operation(modifiers:[.option,.command],allowed:[.copy,.move]),.copy)
        XCTAssertTrue(FileDropIntent.operation(modifiers:.option,allowed:.move).isEmpty)
        XCTAssertTrue(FileDropIntent.operation(modifiers:.command,allowed:.copy).isEmpty)
        XCTAssertEqual(FileDropIntent.operation(modifiers:[],allowed:.move),.move)
    }
    func testAddressBlankDropNavigatesOnlyOneFolderIncludingNativeAlias() throws {
        let folder = root.appendingPathComponent("folder"); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        let alias = try FinderAliasEngine.create(folder,in:root), ordinary = try file()
        XCTAssertEqual(try AddressFolderDrop.resolve([folder]),folder)
        XCTAssertEqual(try AddressFolderDrop.resolve([alias]).standardizedFileURL,folder.standardizedFileURL)
        XCTAssertThrowsError(try AddressFolderDrop.resolve([ordinary]));XCTAssertThrowsError(try AddressFolderDrop.resolve([folder,folder]));XCTAssertThrowsError(try AddressFolderDrop.resolve([]))
        XCTAssertEqual(try Data(contentsOf:ordinary),Data("business content".utf8))
    }
    func testDropPasteboardOnlyReadsUniqueLocalFileURLs() throws {
        let a = try file(), b = try file("other.txt"), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([a as NSURL,a as NSURL,b as NSURL,URL(string:"https://example.com")! as NSURL])
        XCTAssertEqual(Set(FileDropIntent.urls(board)),[a,b]);XCTAssertEqual(FileDropIntent.urls(board).count,2)
    }
}

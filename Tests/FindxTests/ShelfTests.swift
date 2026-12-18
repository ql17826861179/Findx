import Combine
import XCTest
import ImageIO
@testable import Findx

final class ShelfTests: XCTestCase {
    func testShakeRequiresQuickHorizontalDirectionChanges() {
        var detector = ShelfShake()
        XCTAssertFalse(detector.sample(.zero, at:0))
        XCTAssertFalse(detector.sample(CGPoint(x:100,y:0), at:0.1))
        XCTAssertFalse(detector.sample(CGPoint(x:200,y:0), at:0.2))
        XCTAssertFalse(detector.sample(CGPoint(x:100,y:0), at:0.3))
        XCTAssertFalse(detector.sample(CGPoint(x:200,y:0), at:1.3))
        XCTAssertFalse(detector.sample(CGPoint(x:150,y:100), at:1.4))
        XCTAssertFalse(detector.sample(CGPoint(x:50,y:100), at:1.5))
        XCTAssertFalse(detector.sample(CGPoint(x:150,y:100), at:1.6))
        XCTAssertTrue(detector.sample(CGPoint(x:50,y:100), at:1.7))
    }
    @MainActor func testBatchStashOnlyPublishesOnceAndPreservesOrder() {
        let app = AppModel(state:.initial(),loadDirectories:false,persistSession:false)
        let files = (0..<2000).map { URL(fileURLWithPath:"/tmp/findx-\($0)",isDirectory:false) }
        var events = 0
        let observation = app.hub.objectWillChange.sink { events += 1 }
        app.stash(files + files)
        app.stash(files)
        XCTAssertEqual(events,1)
        XCTAssertEqual(app.session.stash,files.map(\.path))
        withExtendedLifetime(observation) {}
    }
    func testNestedPathsAndSwapsDoNotCascadeIntoOneAnother() {
        let a = URL(fileURLWithPath:"/tmp/A"), b = URL(fileURLWithPath:"/tmp/B")
        let original = [a.path,b.path,"/tmp/A/nested/doc","/tmp/A-other"]
        let swapped = ShelfStorage.remap(original,pairs:[(a,b),(b,a)])
        XCTAssertEqual(swapped,[b.path,a.path,"/tmp/B/nested/doc","/tmp/A-other"])
        XCTAssertEqual(ShelfStorage.remap(swapped,pairs:[(b,a),(a,b)]),original)
    }
    @MainActor func testMoveAndUndoUpdateShelfToActualDestination() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let dest = root.appendingPathComponent("destination",isDirectory:true)
        try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let original = root.appendingPathComponent("one.txt")
        try Data("test".utf8).write(to:original)
        let occupied = dest.appendingPathComponent("one.txt")
        try Data("existing".utf8).write(to:occupied)
        let workspace = Workspace(name:"tests",paths:[root.path])
        let app = AppModel(state:SessionState(workspaces:[workspace],currentWorkspace:workspace.id),loadDirectories:false,persistSession:false)
        app.hub.refreshWindows = {}
        app.stash([original]); app.transfer([original],to:dest,move:true)
        await app.hub.queueTail?.value
        let saved = try XCTUnwrap(app.session.stash.first)
        XCTAssertNotEqual(saved,occupied.path)
        XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:saved)),Data("test".utf8))
        app.undo(); await app.hub.queueTail?.value
        XCTAssertEqual(app.session.stash,[original.path])
        XCTAssertEqual(try Data(contentsOf:original),Data("test".utf8))
        XCTAssertEqual(try Data(contentsOf:occupied),Data("existing".utf8))
    }
    func testShelfImageKeepsItsDimensionsAndGetsSeparateFileEachTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let context = try XCTUnwrap(CGContext(data:nil,width:27,height:15,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let first = try ShelfStorage.image(image,in:root), second = try ShelfStorage.image(image,in:root)
        XCTAssertNotEqual(first,second)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(first as CFURL,nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(decoded.width,27); XCTAssertEqual(decoded.height,15)
    }
}

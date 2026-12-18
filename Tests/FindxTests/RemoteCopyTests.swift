import AppKit
import XCTest
@testable import Findx

extension FileEngineTests {
    @MainActor func testPrivateDragTicketPreservesSourceAndCannotReplay() async throws {
        let item = RemoteItem(Path:"one",Name:"one",Size:1,IsDir:false)
        let source = RemoteSelection(remote:"src",path:"a",files:[item])
        let drag = RemoteDrag()
        func ticket() async throws -> Data {
            let provider = NSItemProvider()
            drag.register(source,on:provider)
            return try await withCheckedThrowingContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier:RemoteDrag.type) { data,error in
                    if let data { continuation.resume(returning:data) }
                    else { continuation.resume(throwing:error ?? CocoaError(.fileReadUnknown)) }
                }
            }
        }
        let old = try await ticket()
        let fresh = try await ticket()
        XCTAssertNil(drag.take(old))
        XCTAssertNil(drag.take(Data()))
        let result = try XCTUnwrap(drag.take(fresh))
        XCTAssertEqual(result.files,[item])
        XCTAssertEqual(result.path,"a")
        XCTAssertEqual(result.remote,"src")
        XCTAssertNil(drag.take(fresh))
    }
    func testRemoteCopyGuard() throws {
        let folder = RemoteItem(Path:"dir",Name:"dir",Size:0,IsDir:true)
        let selection = RemoteSelection(remote:"source",path:"photos",files:[folder])
        for path in ["photos/dir","/photos/dir/sub","photos/./dir","photos/../else"] {
            XCTAssertThrowsError(try selection.copyArguments(folder,to:"source",folder:path,existing:[]))
        }
        XCTAssertNoThrow(try selection.copyArguments(folder,to:"source",folder:"photos/dir2",existing:[]))
    }
    func testRemoteCopyAliases() throws {
        let from = try folder("from"), to = try folder("to")
        let original = try file("example.txt","source",in:from)
        let existing = try file("example.txt","existing",in:to)
        let dir = from.appendingPathComponent("tree")
        try FileManager.default.createDirectory(at:dir.appendingPathComponent("empty"),withIntermediateDirectories:true)
        _ = try file("child","nested",in:dir)
        let config = try file("alias.conf","[source]\ntype = alias\nremote = \(from.path)\n[target]\ntype = alias\nremote = \(to.path)\n")
        let entries = [RemoteItem(Path:"example.txt",Name:"example.txt",Size:6,IsDir:false),RemoteItem(Path:"tree",Name:"tree",Size:0,IsDir:true)]
        let selection = RemoteSelection(remote:"source",path:"",files:entries)
        for item in entries {
            let args = try selection.copyArguments(item,to:"target",folder:"",existing:["example.txt"])
            _ = try ProcessRunner.checked("/opt/homebrew/bin/rclone",args + ["--config",config.path])
        }
        XCTAssertEqual(try text(original),"source")
        XCTAssertEqual(try text(existing),"existing")
        XCTAssertEqual(try text(to.appendingPathComponent("example 2.txt")),"source")
        XCTAssertEqual(try text(to.appendingPathComponent("tree/child")),"nested")
        XCTAssertTrue(FileManager.default.fileExists(atPath:to.appendingPathComponent("tree/empty").path))
    }
}

import AppKit
import XCTest
@testable import Findx

final class ServicesTests: XCTestCase {
    @MainActor func testServiceRoutesAndBusyState() async throws {
        XCTAssertTrue(FindxDelegate().responds(to:NSSelectorFromString("findxFiles:userData:error:")))
        let app = AppModel(state:.initial(),loadDirectories:false,persistSession:false)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertThrowsError(try FindxDelegate.performService(board,action:"stash",app:app))
        let a = URL(fileURLWithPath:"/tmp/a.txt"), b = URL(fileURLWithPath:"/tmp/b.txt")
        XCTAssertTrue(board.writeObjects([a as NSURL,b as NSURL]))
        try FindxDelegate.performService(board,action:"stash",app:app)
        XCTAssertEqual(app.session.stash,[a.path,b.path])
        try FindxDelegate.performService(board,action:"hash",app:app)
        XCTAssertEqual(app.hashInputs,[a,b])
        XCTAssertThrowsError(try FindxDelegate.performService(board,action:"hash",app:app))
        XCTAssertThrowsError(try FindxDelegate.performService(board,action:"unknown",app:app))
    }
}

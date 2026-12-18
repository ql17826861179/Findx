import AppKit
import XCTest
@testable import Findx

final class DropBehaviorTests: XCTestCase {
    func testSameFolderIsNoOpAndOtherFoldersHonorModifiers() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = base.appendingPathComponent("first"), second = base.appendingPathComponent("second")
        try FileManager.default.createDirectory(at:first,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:second,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:base) }
        let file = first.appendingPathComponent("test.txt")
        try Data("original".utf8).write(to:file)
        for modifiers: NSEvent.ModifierFlags in [[], .option, .command] {
            let result = FileDropIntent.plan([file],destination:first,modifiers:modifiers)
            XCTAssertTrue(result.moves.isEmpty && result.copies.isEmpty)
        }
        let normal = FileDropIntent.plan([file],destination:second,modifiers:[])
        XCTAssertEqual(normal.moves,[file])
        XCTAssertTrue(normal.copies.isEmpty)
        XCTAssertEqual(FileDropIntent.plan([file],destination:second,modifiers:.option).copies,[file])
        XCTAssertEqual(FileDropIntent.plan([file],destination:second,modifiers:.command).moves,[file])
        let alias = base.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:first)
        XCTAssertTrue(FileDropIntent.plan([file],destination:alias,modifiers:[]).moves.isEmpty)
    }
}

import XCTest
import AppKit
import QuickLookUI
@testable import Findx

final class SpacePreviewTests: XCTestCase {
    @MainActor func testNativePanelReceivesSelectionAndDismisses() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("Preview".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { _ = SpacePreview.shared.dismissIfVisible(); window.close() }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(150))
        let panel = try XCTUnwrap(QLPreviewPanel.shared())
        SpacePreview.shared.present([file], in: window)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.dataSource === SpacePreview.shared)
        XCTAssertEqual(panel.currentPreviewItem?.previewItemURL, file)
        XCTAssertTrue(SpacePreview.shared.dismissIfVisible())
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(panel.isVisible)
    }
}

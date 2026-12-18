import AppKit
import SwiftUI

// A single recognizer lets the first click select immediately. A second nearby
// click on the same item opens it, without toggling its selection a second time.
struct FileClickSequence {
    private var previous: (url: URL, time: TimeInterval, position: CGPoint)?
    mutating func shouldOpen(_ url: URL, at position: CGPoint, time: TimeInterval,
                             interval: TimeInterval, modified: Bool) -> Bool {
        if modified { previous = nil; return false }
        if let last = previous, last.url == url,
           time >= last.time, time - last.time <= interval,
           hypot(last.position.x - position.x, last.position.y - position.y) <= 4 {
            previous = nil
            return true
        }
        previous = (url, time, position)
        return false
    }
}

private struct FileClick: ViewModifier {
    let url: URL
    let select: () -> Void
    let open: () -> Void
    @State private var clicks = FileClickSequence()

    func body(content: Content) -> some View {
        content.onTapGesture(coordinateSpace: .global) { point in
            let modified = !NSEvent.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
            if clicks.shouldOpen(url, at: point, time: ProcessInfo.processInfo.systemUptime,
                                 interval: NSEvent.doubleClickInterval, modified: modified) {
                open()
            } else {
                select()
            }
        }.accessibilityAction(.default) { open() }
    }
}

extension View {
    func fileClick(_ url: URL, select: @escaping () -> Void, open: @escaping () -> Void) -> some View {
        modifier(FileClick(url: url, select: select, open: open))
    }
}

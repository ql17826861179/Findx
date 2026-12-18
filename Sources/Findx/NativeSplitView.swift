import AppKit
import SwiftUI

private final class FindxSplitView: NSSplitView {
    override var dividerColor: NSColor { FindxAppearance.dividerNSColor }
    override var dividerThickness: CGFloat { FindxAppearance.dividerWidth }
}

struct NativeSplitView: NSViewRepresentable {
    var stacked: Bool
    var contentRevision: Int
    var children: [(String, AnyView)]
    var weights: [Double]?
    var onWeights: ([Double]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSSplitView {
        let view = FindxSplitView(); view.isVertical = !stacked; view.dividerStyle = .thin
        view.delegate = context.coordinator; context.coordinator.view = view
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: NSSplitView, context: Context) {
        context.coordinator.update(stacked: stacked, children: children, weights: weights, contentRevision: contentRevision, onWeights: onWeights)
    }
    @MainActor final class Coordinator: NSObject, NSSplitViewDelegate {
        weak var view: NSSplitView?
        var hosts: [NSHostingView<AnyView>] = []
        var ids: [String] = []
        var contentRevision = -1
        private(set) var hostingUpdates = 0
        var weights: [Double] = []
        var suppress = false
        var onWeights: (([Double]) -> Void)?
        func update(stacked: Bool, children: [(String, AnyView)], weights requested: [Double]?, contentRevision revision: Int, onWeights: @escaping ([Double]) -> Void) {
            guard let view else { return }
            self.onWeights = onWeights; suppress = true
            defer { suppress = false }
            let nextIDs = children.map(\.0), nextWeights = LayoutWeights.normalized(requested, count: children.count)
            let changed = ids != nextIDs, needsLayout = changed || view.isVertical == stacked || weights != nextWeights
            if changed {
                for child in view.arrangedSubviews { view.removeArrangedSubview(child); child.removeFromSuperview() }
                hosts = children.map { _, root in let host = NSHostingView(rootView: root); host.sizingOptions = []; return host }
                for host in hosts { host.autoresizingMask = [.width, .height]; view.addArrangedSubview(host) }
                ids = nextIDs; hostingUpdates += hosts.count
            } else if contentRevision != revision {
                for (index, child) in children.enumerated() { hosts[index].rootView = child.1; hostingUpdates += 1 }
            }
            contentRevision = revision
            if view.isVertical == stacked { view.isVertical = !stacked }
            weights = nextWeights
            if needsLayout { apply() }
        }
        func apply() {
            guard let view, view.arrangedSubviews.count > 1 else { return }
            let length = (view.isVertical ? view.bounds.width : view.bounds.height) - view.dividerThickness * Double(view.arrangedSubviews.count - 1)
            guard length > 0 else { return }
            var position = 0.0
            for index in 0..<(view.arrangedSubviews.count - 1) {
                position += weights[index] * length
                let current = view.isVertical ? view.arrangedSubviews[index].frame.maxX : view.arrangedSubviews[index].frame.maxY
                let desired = position + Double(index) * view.dividerThickness
                if abs(current - desired) > 0.7 { view.setPosition(desired, ofDividerAt: index) }
            }
        }
        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            let previous = suppress; suppress = true
            guard splitView.arrangedSubviews.count == weights.count else { splitView.adjustSubviews(); suppress = previous; return }
            let length = (splitView.isVertical ? splitView.bounds.width : splitView.bounds.height) - splitView.dividerThickness * Double(weights.count - 1)
            // Round shared edges, not individual widths, so the last pane absorbs no drift.
            let scale = splitView.window?.backingScaleFactor ?? 1
            var boundary = 0.0
            var offset = 0.0
            for (index, child) in splitView.arrangedSubviews.enumerated() {
                boundary += length * weights[index]
                let edge = index == weights.count - 1 ? length : (boundary * scale).rounded() / scale
                let extent = max(0, edge + Double(index) * splitView.dividerThickness - offset)
                child.frame = splitView.isVertical ? CGRect(x: offset, y: 0, width: extent, height: splitView.bounds.height) : CGRect(x: 0, y: offset, width: splitView.bounds.width, height: extent)
                offset += extent + splitView.dividerThickness
            }
            suppress = previous
        }
        func splitViewDidResizeSubviews(_ notification: Notification) {
            guard !suppress, let view, view.arrangedSubviews.count == weights.count else { return }
            let sizes = view.arrangedSubviews.map { Double(view.isVertical ? $0.frame.width : $0.frame.height) }
            guard sizes.allSatisfy({ $0 > 1 }) else { return }
            let next = LayoutWeights.normalized(sizes, count: sizes.count)
            guard zip(next, weights).contains(where: { abs($0.0 - $0.1) > 0.002 }) else { return }
            weights = next; let callback = onWeights
            DispatchQueue.main.async { callback?(next) }
        }
        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { proposedMinimumPosition + 90 }
        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { proposedMaximumPosition - 90 }
    }
}

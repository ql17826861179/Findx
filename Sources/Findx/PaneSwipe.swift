import AppKit
import SwiftUI

enum SwipeAxis: Equatable {
    case pending, vertical, horizontal

    // Preserve the native scroll phase, precision and momentum, but never send
    // a diagonal delta into nested scroll views.
    func filtered(_ event: NSEvent) -> NSEvent? {
        let removeX = self != .horizontal && event.scrollingDeltaX != 0
        let removeY = self != .vertical && event.scrollingDeltaY != 0
        guard removeX || removeY else { return event }
        guard let copy = event.cgEvent?.copy() else { return nil }
        if removeX {
            copy.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 0)
            copy.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
            copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
        }
        if removeY {
            copy.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
            copy.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
            copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        }
        return NSEvent(cgEvent: copy)
    }
}

struct ScrollAxisState {
    private var axis: SwipeAxis = .pending
    private var momentumAxis: SwipeAxis?
    private var deltaX: CGFloat = 0
    private var deltaY: CGFloat = 0
    private(set) var tracking = false
    var ownsMomentum: Bool { momentumAxis != nil }

    mutating func reset() { self = Self() }

    mutating func process(
        deltaX dx: CGFloat,
        deltaY dy: CGFloat,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        hasPreciseDeltas: Bool
    ) -> SwipeAxis? {
        guard hasPreciseDeltas else { return nil }
        if !momentumPhase.isEmpty {
            let output = momentumAxis
            if momentumPhase == .ended || momentumPhase == .cancelled { reset() }
            return output
        }
        if phase == .mayBegin { reset(); return nil }
        if phase == .began { reset(); tracking = true }
        guard tracking else { return nil }
        if phase == .cancelled {
            let output = axis
            reset()
            return output
        }

        deltaX += dx
        deltaY += dy
        if axis == .pending && max(abs(deltaX), abs(deltaY)) >= 3 {
            axis = abs(deltaY) >= abs(deltaX) ? .vertical : .horizontal
        }
        if phase == .ended {
            tracking = false
            momentumAxis = axis
        }
        return axis
    }
}

struct PaneScrollMonitor: NSViewRepresentable {
    let app: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(app: app) }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        context.coordinator.app = app
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    @MainActor
    final class Coordinator {
        var app: AppModel
        private weak var view: ProbeView?
        private var monitor: Any?
        private var state = ScrollAxisState()
        private static weak var gestureOwner: Coordinator?

        init(app: AppModel) {
            self.app = app
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        func attach(to view: ProbeView) {
            self.view = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if Self.gestureOwner === self { Self.gestureOwner = nil }
            state.reset()
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.hasPreciseScrollingDeltas,
                  !event.phase.isEmpty || !event.momentumPhase.isEmpty,
                  let view, let window = view.window, event.window === window else { return event }
            guard NSApp.modalWindow == nil, app.sheet == nil, app.editorDocument == nil else {
                state.reset()
                return event
            }
            // A gesture belongs to its starting pane until the fingers lift.
            if event.phase == .began || event.phase == .mayBegin {
                state.reset()
                guard view.convert(view.bounds, to: nil).contains(event.locationInWindow) else { return event }
                Self.gestureOwner = self
            } else {
                guard Self.gestureOwner === self,
                      event.momentumPhase.isEmpty ? state.tracking : state.ownsMomentum else { return event }
            }
            guard let axis = state.process(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas
            ) else { return event }
            return axis.filtered(event)
        }
    }
}

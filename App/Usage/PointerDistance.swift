import AppKit
import Observation

/// An optional pointer-only accumulator. Only distances leave the event callback.
@MainActor @Observable final class PointerDistance {
    @ObservationIgnored private var local: Any?
    @ObservationIgnored private var global: Any?
    @ObservationIgnored private var movement = 0.0
    @ObservationIgnored private var scroll = 0.0
    private(set) var available = false

    func start() {
        guard !available else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
        ]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.accumulate(event)
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.accumulate(event)
            return event
        }
        available = global != nil && local != nil
        if !available { stop() }
    }

    private func accumulate(_ event: NSEvent) {
        guard available else { return }
        if event.type == .scrollWheel {
            if event.hasPreciseScrollingDeltas {
                scroll += Self.length(event.scrollingDeltaX, event.scrollingDeltaY)
            } else if let wheel = event.cgEvent {
                let x = wheel.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
                let y = wheel.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
                scroll += Self.length(x, y)
            }
        } else {
            movement += Self.length(event.deltaX, event.deltaY)
        }
    }

    nonisolated static func length(_ x: Double, _ y: Double) -> Double {
        let distance = hypot(x, y)
        return distance.isFinite ? distance : 0
    }
    func take() -> (movement: Double, scroll: Double) {
        defer { discard() }
        return (movement, scroll)
    }
    func discard() {
        movement = 0
        scroll = 0
    }
    func stop() {
        available = false
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        local = nil
        global = nil
        discard()
    }
}

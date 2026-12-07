import AppKit
import SwiftUI

/// Trackpad swipes start on the preview. Leave vertical scrolling and momentum with the scroll view.
struct RoomSortScrollGesture: NSViewRepresentable {
    let update: (CGFloat) -> Void
    let finish: (CGFloat) -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }

    func updateNSView(_ view: Monitor, context: Context) {
        view.update = update
        view.finish = finish
    }

    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }

    final class Monitor: NSView {
        var update: ((CGFloat) -> Void)?
        var finish: ((CGFloat) -> Void)?
        private var monitor: Any?
        private var distance: CGFloat?
        private var waitingForDirection = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return event }
                return self.handle(event)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            if event.phase == .began {
                distance = nil
                waitingForDirection = visibleRect.contains(convert(event.locationInWindow, from: nil))
            }
            if waitingForDirection, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
                waitingForDirection = false
                if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { distance = 0 }
            }
            guard let distance else { return event }
            let next = distance + event.scrollingDeltaX
            switch event.phase {
            case .cancelled:
                self.distance = nil
                finish?(0)
            case .ended:
                self.distance = nil
                finish?(next)
            default:
                self.distance = next
                update?(next)
            }
            return nil
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            distance = nil
            waitingForDirection = false
        }
    }
}

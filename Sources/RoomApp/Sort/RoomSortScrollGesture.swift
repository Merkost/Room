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
        private var gesture: (update: (CGFloat) -> Void, finish: (CGFloat) -> Void)?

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
                gesture = nil
                if visibleRect.contains(convert(event.locationInWindow, from: nil)), let update, let finish {
                    gesture = (update, finish)
                }
            }
            guard let gesture else { return event }
            if distance == nil {
                if event.phase == .cancelled || event.phase == .ended {
                    self.gesture = nil
                    return event
                }
                guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return event }
                guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else {
                    self.gesture = nil
                    return event
                }
                distance = 0
            }
            let next = (distance ?? 0) + event.scrollingDeltaX
            switch event.phase {
            case .cancelled:
                self.distance = nil
                self.gesture = nil
                gesture.finish(0)
            case .ended:
                self.distance = nil
                self.gesture = nil
                gesture.finish(next)
            default:
                self.distance = next
                gesture.update(next)
            }
            return nil
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            distance = nil
            gesture = nil
        }
    }
}

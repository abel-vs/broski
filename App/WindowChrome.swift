#if os(macOS)
import AppKit
import SwiftUI

extension View {
    /// Fades the window's title bar (traffic lights and toolbar) out when the pointer leaves the
    /// window or rests, and back in when it moves over the window again. Works in full screen too,
    /// where the title bar lives in a separate toolbar window over the top of the screen.
    func autoHidingTitleBar(idle: TimeInterval = 2.5) -> some View {
        background(TitleBarAutoHide(idle: idle))
    }
}

private struct TitleBarAutoHide: NSViewRepresentable {
    let idle: TimeInterval

    func makeNSView(context: Context) -> Probe { Probe(idle: idle) }
    func updateNSView(_ view: Probe, context: Context) {}

    /// An empty view that finds its window and watches the pointer over the whole frame,
    /// title bar included.
    final class Probe: NSView {
        private let idle: TimeInterval
        private var tracking: (area: NSTrackingArea, view: NSView)?
        private var monitor: Any?
        private var hideTimer: Timer?
        private var shown = true
        private var observers: [NSObjectProtocol] = []

        init(idle: TimeInterval) {
            self.idle = idle
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            teardown()
            guard let window else { return }
            window.acceptsMouseMovedEvents = true
            // The theme frame spans the title bar; the content view alone does not.
            if let frame = window.contentView?.superview {
                let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                          owner: self, userInfo: nil)
                frame.addTrackingArea(area)
                tracking = (area, frame)
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged]) { [weak self] event in
                guard let self, let window = event.window else { return event }
                // In full screen the title bar is its own window; moving over it counts too.
                if window === self.window || window === self.titleBar?.window { self.activity() }
                return event
            }
            // Entering or leaving full screen moves the title bar between windows: show it through
            // the transition, then start the idle countdown again.
            let center = NotificationCenter.default
            observers = [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification].map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.hideTimer?.invalidate(); self?.setShown(true, animated: false) }
                }
            } + [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.activity() }
                }
            }
            setShown(isPointerInside, animated: false)
            if shown { scheduleHide() }
        }

        override func mouseEntered(with event: NSEvent) { activity() }

        override func mouseExited(with event: NSEvent) {
            hideTimer?.invalidate()
            setShown(false, animated: true)
        }

        private var isPointerInside: Bool {
            guard let window else { return false }
            return window.frame.contains(NSEvent.mouseLocation)
        }

        /// The pointer is over the title bar, where it is about to use the controls.
        private var isPointerOnTitleBar: Bool {
            guard let bar = titleBar, let window = bar.window else { return false }
            let point = bar.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            return bar.bounds.contains(point)
        }

        private var titleBar: NSView? {
            window?.standardWindowButton(.closeButton)?.superview?.superview
        }

        private func activity() {
            setShown(true, animated: true)
            scheduleHide()
        }

        private func scheduleHide() {
            hideTimer?.invalidate()
            hideTimer = Timer.scheduledTimer(withTimeInterval: idle, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isPointerOnTitleBar { self.scheduleHide() } else { self.setShown(false, animated: true) }
                }
            }
        }

        private func setShown(_ visible: Bool, animated: Bool) {
            guard let bar = titleBar else { return }
            guard visible != shown || !animated else { return }
            shown = visible
            let alpha: CGFloat = visible ? 1 : 0
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = visible ? 0.18 : 0.35
                    bar.animator().alphaValue = alpha
                }
            } else {
                bar.alphaValue = alpha
            }
        }

        private func teardown() {
            hideTimer?.invalidate()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let tracking { tracking.view.removeTrackingArea(tracking.area) }
            tracking = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }
    }
}
#endif

import CoreGraphics
import Foundation

/// Only runs on A while the paired pointer is local. No global event
/// listener is installed here. The serial queue owns its own edge state.
final class DesktopEdgeWatcher {
    typealias Sample = (point: CGPoint, buttons: Int)
    private let timer: DispatchSourceTimer
    private var edge: DesktopEdge
    private var history = M240Travel()  // timer queue
    private(set) var crossing = M240Travel()  // main queue

    private static func cursor() -> Sample? {
        guard let p = CGEvent(source: nil)?.unflippedLocation else { return nil }
        let pressed = CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
            || CGEventSource.buttonState(.combinedSessionState, button: .center)
        return (p, pressed ? 1 : 0)
    }

    init(side: DesktopSide, screens: [CaptureScreen], returnedAt: TimeInterval? = nil,
         verifiedReentry: Bool = false, sample: @escaping () -> Sample? = DesktopEdgeWatcher.cursor,
         reached: @escaping (DesktopEdgeWatcher, CaptureScreen) -> Void) {
        edge = DesktopEdge(side: side, returnedAt: returnedAt, verifiedReentry: verifiedReentry)
        let queue = DispatchQueue(label: "local.twindesk.edge", qos: .userInteractive, autoreleaseFrequency: .workItem)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: DesktopEdge.tickInterval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let time = ProcessInfo.processInfo.systemUptime
            guard let current = sample() else { self.history = M240Travel(); return }
            if verifiedReentry {
                self.history.observe(current.point, side: side, screens: screens, buttons: current.buttons, time: time)
            }
            guard let screen = self.edge.reached(current.point, in: screens, buttons: current.buttons,
                                                 now: time) else { return }
            let snapshot = self.history
            // Only a possible crossing needs the app's main queue. Never
            // replay a backlog of pointer positions after an app switch.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.timer.isCancelled else { return }
                self.crossing = snapshot
                reached(self, screen)
            }
        }
        timer.resume()
    }

    func stop() { timer.cancel() }
    deinit { stop() }
}

import AppKit
import Carbon.HIToolbox

/// Receiver only. Never move or disconnect the local pointer and never
/// consume an event. A local gesture cancels hiding until the next handoff.
final class DesktopReceiverCursor {
    struct Sample {
        let point: CGPoint
        let activity: UInt32
    }

    #if !LAB_TESTING
    // Only one receiver session is allowed. Keep an outstanding show debt
    // alive across a disconnect, even if the next connection comes quickly.
    static let system = DesktopReceiverCursor(sample: {
        // kCGAnyInputEventType in CGEventTypes.h. No key data is requested.
        // DesktopOutput posts from a private source, separate from physical HID.
        guard let any = CGEventType(rawValue: UInt32.max), !IsSecureEventInputEnabled(),
              !CGEventSource.buttonState(.hidSystemState, button: .left),
              !CGEventSource.buttonState(.hidSystemState, button: .right),
              !CGEventSource.buttonState(.hidSystemState, button: .center),
              let point = CGEvent(source: nil)?.location else { return nil }
        return Sample(point: point, activity: CGEventSource.counterForEventType(.hidSystemState, eventType: any))
    }, quartz: { hidden in
        (hidden ? CGDisplayHideCursor(CGMainDisplayID()) : CGDisplayShowCursor(CGMainDisplayID())) == .success
    }, untilMoved: { NSCursor.setHiddenUntilMouseMoves($0) })
    #endif

    private enum Method { case quartz, untilMoved }
    private let sample: () -> Sample?
    private let quartz: (Bool) -> Bool
    private let untilMoved: (Bool) -> Void
    private var method: Method?
    private var target: Sample?
    private var ticks = 0
    private var timer: Timer?
    private var retry: DispatchWorkItem?
    private var delay = 0.1

    init(sample: @escaping () -> Sample?, quartz: @escaping (Bool) -> Bool,
         untilMoved: @escaping (Bool) -> Void) {
        self.sample = sample
        self.quartz = quartz
        self.untilMoved = untilMoved
    }

    // Give the approval click and automatic window dismissal time to finish.
    // A receiver that is already being used locally must keep its cursor.
    func connected() {
        guard restore(), let initial = sample() else { return }
        target = initial
        waitForIdle(ticks: 15)
    }

    // Always show before posting, even when the first new frame is a key.
    func beforeRemote(_ input: DesktopInput) -> Bool {
        if timer != nil || method != nil {
            guard restore() else { return false }
        }
        if case .move(let x, let y) = input, let activity = target?.activity ?? sample()?.activity {
            target = Sample(point: CGPoint(x: Int(x), y: Int(y)), activity: activity)
        }
        return true
    }

    // Only after DesktopOutput.releaseAll(). The very last posted move can
    // still be queued in WindowServer when .leave arrives on the same read.
    func left() {
        guard target != nil, timer == nil, method == nil else { return }
        waitForIdle(ticks: 1)
        tick()
    }

    private func waitForIdle(ticks: Int) {
        self.ticks = ticks
        let poll = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self, self.timer === timer else { timer.invalidate(); return }
            self.tick()
        }
        timer = poll
        #if !LAB_TESTING
        RunLoop.main.add(poll, forMode: .common)
        #endif
    }

    func tick() {
        guard timer != nil else { return }
        guard let target, let current = sample(), current.activity == target.activity else {
            restore()
            return
        }
        let arrived = abs(current.point.x - target.point.x) < 1 && abs(current.point.y - target.point.y) < 1
        if method != nil {
            if !arrived { restore() }
            return
        }
        if !arrived {
            // Local motion during the initial grace period, or the remote
            // destination was never reached. Do not hide at the wrong place.
            if ticks > 1 || ticks <= -6 { restore() }
            else { ticks -= 1 }
            return
        }
        ticks -= 1
        guard ticks <= 0 else { return }
        // Both APIs are best effort for a background app. Do not activate a
        // window, stack hide requests, or keep re-hiding after local input.
        if quartz(true) { method = .quartz }
        else { untilMoved(true); method = .untilMoved }
    }

    @discardableResult
    func restore() -> Bool {
        timer?.invalidate()
        timer = nil
        target = nil
        switch method {
        case .quartz:
            guard quartz(false) else {
                // Keep exactly one outstanding request. Returning control
                // must not create another hide while a previous show failed.
                if retry == nil {
                    let item = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.retry = nil
                        self.restore()
                    }
                    retry = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
                    delay = min(delay * 2, 2)
                }
                return false
            }
        case .untilMoved: untilMoved(false)
        case nil: break
        }
        retry?.cancel()
        retry = nil
        delay = 0.1
        method = nil
        return true
    }
}

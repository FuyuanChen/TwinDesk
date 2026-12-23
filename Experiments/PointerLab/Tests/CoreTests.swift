import Foundation

// This executable links only the in-memory model. No AppKit, device opens,
// cursor calls, keyboard monitoring or actual input events are involved.
@main struct CoreTests {
    static let origin = CGPoint(x: -1024, y: 305.5)
    static func sample(_ point: CGPoint? = origin, app: Int32? = 91,
                       active: Bool = false, interrupted: Bool = false) -> Sample {
        Sample(point: point, front: app, activated: active, interrupted: interrupted)
    }

    static func eligibility() {
        func mouse(_ bus: String = "USB") -> Candidate {
            Candidate(id: 7, bus: bus, builtIn: false, isVirtual: false, primaryMouse: true, pairs: [(1, 2), (1, 1)])
        }
        for bus in ["USB", "Bluetooth", "BluetoothLowEnergy"] {
            precondition(mouse(bus).rejection == nil)
        }
        for bus in ["", "SPI", "I2C", "Virtual", "USB?"] { precondition(mouse(bus).rejection != nil) }
        var device = mouse()
        device.builtIn = true
        precondition(device.rejection != nil)
        device = mouse()
        device.isVirtual = true
        precondition(device.rejection != nil)
        device = mouse()
        device.id = 0
        precondition(device.rejection != nil)
        device = mouse()
        device.primaryMouse = false
        precondition(device.rejection != nil)
        for pairs in [[], [(1, 1)], [(1, 6)], [(1, 2), (1, 6)], [(1, 2), (13, 5)], [(1, 2), (65280, 1)]] {
            device = mouse()
            device.pairs = pairs
            precondition(device.rejection != nil)
        }

        func element(_ page: Int, _ usage: Int, relative: Bool = true, input: Bool = true) -> MouseElement {
            MouseElement(page: page, usage: usage, relative: relative, input: input)
        }
        let x = element(1, 0x30), y = element(1, 0x31)
        precondition(x.axis == .x && y.axis == .y)
        precondition(MouseElement.eligible([x, y, element(9, 1), element(1, 0x38), element(12, 0x238)]))
        for elements in [[], [x], [y, y], [x, element(1, 0x31, relative: false)],
                         [element(1, 0x30, input: false), y], [x, y, element(7, 4)],
                         [x, y, element(13, 0x42)], [x, y, element(65280, 1)]] {
            precondition(!MouseElement.eligible(elements))
        }
        print("PASS: dedicated pointer classification, mixed, internal, virtual, non-relative and unknown inputs rejected")
    }

    static func m240Identity() {
        let identity = M240Identity(
            manufacturer: "Logitech", product: "LOGI M240 B", vendor: 0x046d, model: 0xb03b,
            vendorSource: 2, virtualFlag: false, privileged: true, requiresTCC: true,
            descriptorSHA256: "790abdbb649ef582e4e77f5a5c4e70aaae1c5f2333645bb8567697c2317d01b7")
        let device = Candidate(id: 7, bus: "Bluetooth Low Energy", builtIn: false, isVirtual: false,
                               primaryMouse: true, pairs: [(0xff43, 0x0202), (1, 1), (1, 2)],
                               userDevice: true, identity: identity)
        precondition(identity.matches && device.isM240 && device.rejection == nil)

        func reject(_ change: (inout Candidate) -> Void) {
            var other = device
            change(&other)
            precondition(!other.isM240 && other.rejection != nil)
        }
        func rejectIdentity(_ change: (inout M240Identity) -> Void) {
            var other = identity
            change(&other)
            precondition(!other.matches)
            reject { $0.identity = other }
        }
        rejectIdentity { $0.manufacturer = "Other" }
        rejectIdentity { $0.product = "LOGI M240" }
        rejectIdentity { $0.vendor += 1 }
        rejectIdentity { $0.model += 1 }
        rejectIdentity { $0.vendorSource = 1 }
        rejectIdentity { $0.virtualFlag = true }
        rejectIdentity { $0.virtualFlag = nil }
        rejectIdentity { $0.privileged = false }
        rejectIdentity { $0.requiresTCC = false }
        rejectIdentity { $0.descriptorSHA256 = String($0.descriptorSHA256.dropLast()) + "6" }
        reject { $0.identity = nil }
        reject { $0.userDevice = false }
        reject { $0.isVirtual = true }
        reject { $0.builtIn = true }
        reject { $0.id = 0 }
        reject { $0.primaryMouse = false }
        for bus in ["BluetoothLowEnergy", "Bluetooth", "USB"] { reject { $0.bus = bus } }
        reject { $0.pairs = [(1, 2), (1, 1)] }
        reject { $0.pairs[0] = (0xff43, 0x0203) }
        reject { $0.pairs[1] = (1, 2) }
        reject { $0.pairs[2] = (1, 6) }
        reject { $0.pairs.append((1, 6)) }
        print("PASS: M240 BLE identity, descriptor, virtual flags and exact usage collections")
    }

    static func m240Reports() {
        func element(_ page: Int, _ usage: Int, _ bits: Int, report: Int = 2,
                     relative: Bool = true, input: Bool = true) -> MouseElement {
            MouseElement(page: page, usage: usage, relative: relative, input: input, reportID: report, bits: bits)
        }
        let x = element(1, 0x30, 12), y = element(1, 0x31, 12)
        let buttons = (1...3).map { element(9, $0, 1, relative: false) }
        let wheel = element(1, 0x38, 8)
        precondition(x.m240Axis == .x && y.m240Axis == .y)
        for usage in [2, 0xffff, Int(UInt32.max), -1] {
            let vendor = element(0xff43, usage, 8, report: 17, relative: false)
            let ignored = buttons + [wheel, vendor]
            precondition(ignored.allSatisfy { $0.m240Axis == nil })
            precondition(MouseElement.m240Eligible([x, y] + ignored))
        }
        for badX in [element(1, 0x30, 12, report: 17), element(1, 0x30, 16),
                     element(1, 0x32, 12), element(7, 0x30, 12),
                     element(1, 0x30, 12, relative: false), element(1, 0x30, 12, input: false)] {
            precondition(badX.m240Axis == nil && !MouseElement.m240Eligible([badX, y]))
        }
        for axes in [[x], [y], [x, x, y], [x, y, y]] { precondition(!MouseElement.m240Eligible(axes)) }
        for extra in [element(7, 4, 1, relative: false), element(9, 4, 1, relative: false),
                      element(9, 1, 2, relative: false), element(9, 1, 1),
                      element(9, 1, 1, report: 17, relative: false),
                      element(1, 0x38, 12), element(1, 0x38, 8, relative: false),
                      element(1, 0x38, 8, report: 17), element(12, 0x238, 8),
                      element(0xff43, 2, 8, relative: false), element(0xff43, 2, 8, report: 17),
                      element(0xff43, 3, 8, report: 17, relative: false)] {
            precondition(extra.m240Axis == nil && !MouseElement.m240Eligible([x, y, extra]))
        }
        print("PASS: M240 report 2 axes, buttons, wheel and non-motion vendor report 17")
    }

    static func trial(_ edge: StartEdge = .now) -> Trial {
        Trial(edge: edge, initial: sample(), now: 0, seconds: 4)!
    }

    // Observe the deinit fallback across a call boundary. Do not assume a
    // specific ARC release point inside the optimized caller's scope.
    @inline(never)
    static func abandon(_ release: @escaping () -> Bool) {
        let forgotten = trial()
        forgotten.acquire(open: { true }, release: release)
        precondition(!forgotten.released)
    }

    static func lifecycle() {
        for invalid in [sample(nil), sample(CGPoint(x: CGFloat.nan, y: 3)), sample(app: nil), sample(app: 0),
                        sample(active: true), sample(interrupted: true)] {
            precondition(Trial(edge: .now, initial: invalid, now: 0, seconds: 4) == nil)
        }
        for badSeconds: Double in [-1, 0, 10.01, .nan, .infinity] {
            precondition(Trial(edge: .now, initial: sample(), now: 0, seconds: badSeconds) == nil)
        }
        precondition(Trial(edge: .now, initial: sample(), now: .infinity, seconds: 1) == nil)
        let denied = trial()
        denied.receive(.x, by: 9, now: 0)
        denied.acquire(open: { false }, release: { fatalError("closed an unclaimed device") })
        denied.acquire(open: { fatalError("retried an unsuccessful acquisition") }, release: { false })
        denied.finish()
        precondition(denied.reason == .openDenied && !denied.isolationObserved && denied.receiver.samples == 0)

        var closes = 0
        abandon { closes += 1; return true }
        precondition(closes == 1)
        for reason: Ending in [.expired, .noMotion, .unplugged, .focusChanged, .interrupted, .lostObservation,
                               .drift, .cancelled, .inputError, .releaseFailure] {
            let t = trial()
            var releases = 0
            t.acquire(open: { true }, release: { releases += 1; return reason != .releaseFailure })
            t.acquire(open: { fatalError("duplicate open") }, release: { false })
            for i in 0..<5 {
                t.receive(.y, by: reason == .noMotion ? 0 : (i < 3 ? 5 : -5), now: Double(i) / 10)
                t.observe(sample(), now: Double(i) / 10)
            }
            switch reason {
            case .focusChanged: t.observe(sample(app: 92), now: 1)
            case .interrupted: t.observe(sample(interrupted: true), now: 1)
            case .lostObservation: t.observe(sample(nil), now: 1)
            case .drift: t.observe(sample(CGPoint(x: origin.x + 1, y: origin.y)), now: 1)
            case .expired, .noMotion, .releaseFailure: t.observe(sample(), now: 4)
            case .cancelled: break // finish() handles missing stop()
            default: t.stop(reason)
            }
            let before = t.receiver.x
            t.finish()
            t.stop(.inputError)
            t.finish()
            t.receive(.x, by: 10, now: 5)
            precondition(t.reason == reason && t.receiver.x == before && releases == 1)
            precondition(t.released == (reason != .releaseFailure))
            precondition(t.isolationObserved == (reason == .expired))
            if reason == .focusChanged { precondition(t.focusChanged) }
            if reason == .drift { precondition(t.maxDrift == 1) }
        }
        let activated = trial()
        activated.acquire(open: { true }, release: { true })
        activated.observe(sample(active: true), now: 0.1)
        activated.finish()
        precondition(activated.reason == .focusChanged && activated.focusChanged)
        let timed = trial()
        timed.acquire(open: { true }, release: { true })
        timed.receive(.x, by: 4, now: 0)
        timed.receive(.x, by: 20, now: 4)
        timed.finish()
        precondition(timed.reason == .expired && timed.receiver.samples == 1 && !timed.isolationObserved)
        let tooLate = trial()
        tooLate.acquire(open: { true }, release: { true })
        tooLate.receive(.y, by: 40, now: 4)
        tooLate.finish()
        precondition(tooLate.reason == .noMotion && tooLate.receiver.samples == 0)
        for error: Ending in [.inputError, .unplugged, .drift] {
            let t = trial()
            t.acquire(open: { true }, release: { true })
            for i in 0..<5 {
                t.receive(.y, by: i < 3 ? 5 : -5, now: 1)
                t.observe(sample(), now: 1)
            }
            t.observe(sample(), now: 4)
            if error == .drift {
                t.observe(sample(CGPoint(x: origin.x + 0.5, y: origin.y)), now: 4.01)
                precondition(t.maxDrift == 0.5)
            } else {
                t.stop(error)
            }
            t.finish()
            precondition(t.reason == .expired && !t.isolationObserved)
        }
        print("PASS: late disconnect, callback failure and half-point drift invalidate the result")
        // A failure between the cutoff and actual release must invalidate
        // the observation even if the first exit reason remains unchanged.
        for failure in [sample(nil), sample(app: nil), sample(interrupted: true), sample(active: true)] {
            let late = trial()
            late.acquire(open: { true }, release: { true })
            for i in 0..<5 {
                late.receive(.y, by: i < 3 ? 5 : -5, now: 1)
                late.observe(sample(), now: 1)
            }
            late.observe(sample(), now: 4)
            precondition(late.reason == .expired)
            late.observe(failure, now: 4.01)
            late.finish()
            precondition(late.released && !late.isolationObserved)
        }
        print("PASS: refused opens, focus, interruptions, cancellation, removal, lost observation, timeout, single close and errors")
    }

    static func motion() {
        for axis: Axis in [.x, .y] {
            let clamped = trial(.left)
            clamped.acquire(open: { true }, release: { true })
            for i in 1...100 {
                clamped.receive(axis, by: -8, now: Double(i) / 100)
                clamped.observe(sample(), now: Double(i) / 100)
            }
            clamped.observe(sample(), now: 4)
            clamped.finish()
            precondition(clamped.maxDrift == 0 && clamped.released && !clamped.isolationObserved)
        }
        print("PASS: edge-clamped and one-way motion cannot certify isolation")
        var now = VirtualReceiver(edge: .now)
        precondition(!now.move(.x, by: -2000) && now.x == 0)
        precondition(!now.move(.y, by: 2000) && now.y == VirtualReceiver.height - 1)
        for edge: StartEdge in [.left, .right] {
            let sign = edge == .left ? 1 : -1
            for rate in [125, 1000] {
                let t = trial(edge)
                t.acquire(open: { true }, release: { true })
                precondition(t.receiver.x == (edge == .left ? VirtualReceiver.width - 21 : 20))
                t.receive(.x, by: -10 * sign, now: 0)
                for i in 1...200 {
                    let time = Double(i) / Double(rate)
                    t.receive(.y, by: i <= 100 ? 2 : -2, now: time)
                    if i == 100 { precondition(t.receiver.y == VirtualReceiver.height / 2 + 200) }
                    t.observe(sample(), now: time)
                }
                precondition(t.receiver.y == VirtualReceiver.height / 2 && t.reason == nil)
                t.receive(.x, by: 28 * sign, now: 2)
                precondition(t.receiver.x == (edge == .left ? VirtualReceiver.width - 3 : 2))
                t.receive(.x, by: 10 * sign, now: 2.01)
                precondition(t.reason == .returned && t.receiver.overshoot == 8)
                precondition(!t.isolationObserved)
                t.finish()
                precondition(t.isolationObserved && t.receiver.samples == 203 && t.maxDrift == 0)
            }
            // All 512 ways to split the final ten counts. Once the trial
            // ends, remaining hardware samples would belong to A.
            for mask in 0..<512 {
                var b = VirtualReceiver(edge: edge)
                precondition(!b.move(.x, by: -10 * sign) && !b.move(.x, by: 28 * sign))
                var last = 0
                for i in 1...10 where i == 10 || mask & (1 << (i - 1)) != 0 {
                    if b.move(.x, by: (i - last) * sign) {
                        precondition(b.overshoot + Double(10 - i) == 8)
                        break
                    }
                    last = i
                }
                precondition(b.overshoot > 0)
            }
        }
        print("PASS: 125/1000 Hz, both edges, 200-count vertical motion, 1024 split returns with 2+8 accounting")
    }

    static func visualCounterexample() {
        // Two hypothetical display pipelines return identical API samples.
        // One hides A, the other continues painting a second moving arrow.
        // There is no optical measurement in either model.
        let t = trial()
        t.acquire(open: { true }, release: { true })
        t.recordVisualRequest("quartz")
        var visibleArrowY = origin.y
        var divergentFrames = 0
        for i in 1...200 {
            let dy = i <= 100 ? 2 : -2
            t.receive(.y, by: dy, now: Double(i) / 125)
            visibleArrowY += Double(dy)
            t.observe(sample(), now: Double(i) / 125)
            if visibleArrowY != origin.y { divergentFrames += 1 }
        }
        t.observe(sample(), now: 4)
        t.finish()
        precondition(t.isolationObserved && t.maxDrift == 0 && t.visual == "quartz")
        precondition(divergentFrames == 199)
        print("PASS: counterexample, fixed coordinates can coexist with a moving simulated arrow. VISUAL UNVERIFIED")
    }

    static func main() {
        eligibility()
        m240Identity()
        m240Reports()
        lifecycle()
        motion()
        visualCounterexample()
    }
}

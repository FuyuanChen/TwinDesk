import CoreGraphics
import Foundation

// The Bluetooth stack on this Mac exposes the physical M240 as a user-space
// HID service. That fact alone does not identify a physical device. Fail closed
// unless the OS metadata *and* the exact report layout agree. Never persist a
// Bluetooth address, serial number or per-connection registry ID.
struct M240Identity {
    var manufacturer: String
    var product: String
    var vendor: Int
    var model: Int
    var vendorSource: Int
    var virtualFlag: Bool?
    var privileged: Bool
    var requiresTCC: Bool
    var descriptorSHA256: String

    var matches: Bool {
        manufacturer == "Logitech" && product == "LOGI M240 B" &&
        vendor == 0x046d && model == 0xb03b && vendorSource == 2 &&
        virtualFlag == false && privileged && requiresTCC &&
        descriptorSHA256 == "790abdbb649ef582e4e77f5a5c4e70aaae1c5f2333645bb8567697c2317d01b7"
    }
}

// Registry metadata is checked before creating an IOHIDDevice. A second
// check examines its actual elements before any exclusive request.
struct Candidate {
    var id: UInt64
    var bus: String
    var builtIn: Bool
    var isVirtual: Bool
    var primaryMouse: Bool
    var pairs: [(Int, Int)]
    var userDevice = false
    var identity: M240Identity? = nil

    var isM240: Bool {
        guard id != 0, !builtIn, !isVirtual, userDevice, primaryMouse,
              bus == "Bluetooth Low Energy", identity?.matches == true else { return false }
        let required = [(1, 2), (1, 1), (0xff43, 0x0202)]
        return pairs.count == required.count && required.allSatisfy { expected in
            pairs.contains { $0 == expected }
        }
    }

    var rejection: String? {
        if builtIn { return "built-in" }
        if isVirtual { return "virtual" }
        if isM240 { return nil }
        if userDevice { return "unverified-user-device" }
        guard ["USB", "Bluetooth", "BluetoothLowEnergy"].contains(bus) else { return "transport" }
        guard id != 0, primaryMouse, pairs.contains(where: { $0 == (1, 2) }) else { return "unclassified" }
        // A dedicated pointer interface only. Do not open a receiver with
        // additional application collections, even if its first one is a mouse.
        guard pairs.allSatisfy({ $0 == (1, 2) || $0 == (1, 1) }) else { return "mixed-usage" }
        return nil
    }
}

enum Axis { case x, y }
struct MouseElement {
    let page: Int
    let usage: Int
    let relative: Bool
    let input: Bool
    var reportID = 0
    var bits = 0
    var axis: Axis? {
        guard input, relative, page == 1 else { return nil }
        switch usage {
        case 0x30: return .x
        case 0x31: return .y
        default: return nil
        }
    }
    static func eligible(_ elements: [MouseElement]) -> Bool {
        var x = false, y = false
        for e in elements where e.input {
            if let axis = e.axis {
                if axis == .x { x = true } else { y = true }
            } else if e.page == 9 || (e.page == 1 && e.usage == 0x38) || (e.page == 12 && e.usage == 0x238) {
                continue  // Mouse buttons, wheel and horizontal pan are ignored.
            } else {
                return false
            }
        }
        return x && y
    }

    var m240Axis: Axis? {
        guard reportID == 2, bits == 12 else { return nil }
        return axis
    }

    // This check is only called after the exact descriptor and usage-pair
    // check. Never register an input filter for report 17 (vendor data).
    static func m240Eligible(_ elements: [MouseElement]) -> Bool {
        var x = 0, y = 0
        for e in elements where e.input {
            if let axis = e.m240Axis {
                if axis == .x { x += 1 } else { y += 1 }
            } else if e.reportID == 2, e.page == 9, (1...3).contains(e.usage), e.bits == 1, !e.relative {
                continue
            } else if e.reportID == 2, e.page == 1, e.usage == 0x38, e.relative, e.bits == 8 {
                continue
            } else if e.reportID == 17, e.page == 0xff43, !e.relative,
                      [2, 0xffff, Int(UInt32.max), -1].contains(e.usage) {
                continue
            } else {
                return false
            }
        }
        return x == 1 && y == 1
    }
}

struct Sample {
    let point: CGPoint?
    let front: Int32?
    let activated: Bool
    let interrupted: Bool
}

enum Ending: String {
    case expired, returned, cancelled, focusChanged, drift, lostObservation, unplugged
    case interrupted, inputError, openDenied, releaseFailure, noMotion
}

enum StartEdge: String { case left, right, now }

struct EntryGate {
    let edge: StartEdge
    let screens: [CGRect]
    private var armed = false

    init(edge: StartEdge, screens: [CGRect]) {
        self.edge = edge
        self.screens = screens
    }

    // Use AppKit points in the row containing the pointer. An edge between
    // two displays on A must not start an exclusive session.
    mutating func hit(point: CGPoint, buttons: Int, elapsed: Double) -> Bool {
        guard buttons == 0, elapsed >= 0, elapsed < 15 else { armed = false; return false }
        if edge == .now { return elapsed >= 1 }
        let row = screens.filter { $0.minY < point.y && point.y <= $0.maxY }
        guard row.contains(where: { $0.minX <= point.x && point.x < $0.maxX }),
              let lo = row.map(\.minX).min(), let hi = row.map(\.maxX).max() else {
            armed = false
            return false
        }
        let distance = edge == .left ? point.x - lo : hi - 1 - point.x
        if distance > 12 { armed = true }
        return armed && abs(distance) <= 0.5
    }
}

struct VirtualReceiver {
    static let width = 1440.0
    static let height = 900.0
    let edge: StartEdge
    private(set) var x: Double
    private(set) var y = height / 2
    private(set) var samples = 0
    private(set) var travel = 0.0
    private(set) var overshoot = 0.0
    private var entered = false

    init(edge: StartEdge) {
        self.edge = edge
        switch edge {
        case .now: x = Self.width / 2
        case .left: x = Self.width - 1 - 20
        case .right: x = 20
        }
    }

    // Raw counts are deliberately mapped 1:1 for isolation testing. This
    // prototype does not claim to reproduce system acceleration or DPI.
    mutating func move(_ axis: Axis, by n: Int) -> Bool {
        guard n != 0 else { return false }
        samples += 1
        let d = Double(n)
        travel += abs(d)
        if axis == .y {
            y = min(Self.height - 1, max(0, y + d))
            return false
        }
        let next = x + d
        x = min(Self.width - 1, max(0, next))
        guard edge != .now else { return false }
        let distance = edge == .left ? Self.width - 1 - next : next
        if distance >= 28 { entered = true }
        if entered && distance < 0 {
            overshoot = -distance
            return true
        }
        return false
    }
}

// The session never injects, suppresses or warps Quartz pointer events.
// A coordinate check can falsify isolation, but cannot establish invisibility.
final class Trial {
    let origin: CGPoint
    let front: Int32
    let deadline: Double
    private(set) var receiver: VirtualReceiver
    private(set) var reason: Ending?
    private(set) var maxDrift = 0.0
    private(set) var focusChanged = false
    private(set) var checks = 0
    private var lowestY = VirtualReceiver.height / 2
    private var highestY = VirtualReceiver.height / 2
    private(set) var sawUp = false
    private(set) var sawDown = false
    private(set) var released = false
    private(set) var visual = "notRequested"
    private var invalidObservation = false
    private var claimed = false
    private var cleanup: (() -> Bool)?

    init?(edge: StartEdge, initial: Sample, now: Double, seconds: Double) {
        guard let point = initial.point, point.x.isFinite, point.y.isFinite, let app = initial.front, app > 0,
              !initial.activated, !initial.interrupted, now.isFinite, seconds > 0, seconds <= 10 else { return nil }
        origin = point
        front = app
        deadline = now + seconds
        receiver = VirtualReceiver(edge: edge)
    }

    func acquire(open: () -> Bool, release: @escaping () -> Bool) {
        guard reason == nil, !claimed else { return }
        guard open() else { stop(.openDenied); return }
        claimed = true
        cleanup = release
    }

    func recordVisualRequest(_ method: String) {
        if claimed && reason == nil { visual = method }
    }

    func receive(_ axis: Axis, by n: Int, now: Double) {
        guard claimed, reason == nil else { return }
        if now >= deadline { stop(receiver.samples == 0 ? .noMotion : .expired); return }
        if receiver.move(axis, by: n) { stop(.returned) }
    }

    func observe(_ sample: Sample, now: Double) {
        guard claimed, !released else { return }
        guard let pos = sample.point, pos.x.isFinite, pos.y.isFinite, let app = sample.front else {
            invalidObservation = true
            stop(.lostObservation); return
        }
        checks += 1
        // One-way pushes against a clamped screen edge can make an
        // unseized mouse look stationary. Demand a sampled vertical reversal.
        let y = receiver.y
        sawUp = sawUp || highestY - y >= 10
        sawDown = sawDown || y - lowestY >= 10
        lowestY = min(lowestY, y)
        highestY = max(highestY, y)
        maxDrift = max(maxDrift, hypot(pos.x - origin.x, pos.y - origin.y))
        focusChanged = focusChanged || app != front || sample.activated
        if sample.interrupted { invalidObservation = true; stop(.interrupted) }
        else if focusChanged { stop(.focusChanged) }
        else if maxDrift > 0 { stop(.drift) }
        else if now >= deadline { stop(receiver.samples == 0 ? .noMotion : .expired) }
    }

    func stop(_ result: Ending) {
        // A detach or I/O failure can follow a timeout in the same run-loop turn.
        if !released && result != .expired && result != .returned { invalidObservation = true }
        if reason == nil { reason = result }
    }

    // Called outside the input callback so unscheduling can never race
    // callback-owned data. Multiple stop causes share one cleanup.
    func finish() {
        if reason == nil { stop(.cancelled) }
        guard let close = cleanup else { return }
        cleanup = nil
        released = close()
        if !released { reason = .releaseFailure }
    }

    var isolationObserved: Bool {
        claimed && released && (reason == .expired || reason == .returned) &&
        !focusChanged && !invalidObservation && maxDrift == 0 && receiver.samples >= 5 &&
        sawUp && sawDown && checks > 1
    }

    deinit { finish() }
}

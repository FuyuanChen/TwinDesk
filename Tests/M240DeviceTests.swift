import Foundation
import IOKit.hid

// No hardware enumeration, HID opens, permission requests or synthetic input.
// These are synthetic descriptor layouts, not a dump from a user's mouse.
@main
struct M240DeviceTests {
    static let pointer: [UInt8] = [5, 1, 9, 2, 0xa1, 1, 0x85, 2, 9, 1, 0xa1, 0]
    static let buttons: [UInt8] = [5, 9, 0x19, 1, 0x29, 3, 0x75, 1, 0x95, 3, 0x81, 2,
                                   0x75, 5, 0x95, 1, 0x81, 1]
    static let axes: [UInt8] = [5, 1, 9, 0x30, 9, 0x31, 0x75, 12, 0x95, 2, 0x81, 6]
    static let wheel: [UInt8] = [5, 1, 9, 0x38, 0x75, 8, 0x95, 1, 0x81, 6]
    static let vendor: [UInt8] = [0xc0, 0xc0, 0x06, 0x43, 0xff, 0x0a, 2, 2, 0xa1, 1,
                                  0x85, 17, 9, 2, 0x75, 8, 0x95, 19, 0x81, 2, 0xc0]
    static let descriptor = Data(pointer + buttons + axes + wheel + vendor)

    static func identity() {
        func usage(_ page: Int, _ code: Int) -> [String: Int] {
            [kIOHIDDeviceUsagePageKey: page, kIOHIDDeviceUsageKey: code]
        }
        let pairs = [usage(1, 2), usage(1, 1), usage(0xff43, 0x0202)]
        let real: [String: Any] = [
            kIOHIDPrimaryUsagePageKey: 1, kIOHIDPrimaryUsageKey: 2,
            kIOHIDTransportKey: "Bluetooth Low Energy", kIOHIDDeviceUsagePairsKey: pairs,
            kIOHIDVendorIDKey: 0x046d, kIOHIDProductIDKey: 0xb03b, "VendorIDSource": 2,
            kIOHIDManufacturerKey: "Logitech", kIOHIDProductKey: "LOGI M240 B",
            "HIDVirtualDevice": false, "Privileged": true, "RequiresTCCAuthorization": true
        ]
        precondition(M240Hardware.matches { real[$0] })
        for key in real.keys {
            var missing = real
            missing.removeValue(forKey: key)
            precondition(!M240Hardware.matches { missing[$0] }, "required key: \(key)")
        }
        func reject(_ key: String, _ value: Any) {
            var candidate = real
            candidate[key] = value
            precondition(!M240Hardware.matches { candidate[$0] })
        }
        for key in [kIOHIDBuiltInKey, "HIDVirtualDevice", "VirtualHIDDevice", "VirtualDevice"] { reject(key, true) }
        reject("Privileged", false)
        reject("RequiresTCCAuthorization", false)
        reject(kIOHIDTransportKey, "USB")
        reject(kIOHIDProductIDKey, 0xb03c)
        reject(kIOHIDDeviceUsagePairsKey, pairs + [usage(1, 6)])
        reject(kIOHIDDeviceUsagePairsKey, [usage(1, 2), usage(1, 1), usage(1, 7)])
        reject(kIOHIDDeviceUsagePairsKey, [usage(1, 2), usage(1, 1), usage(1, 2)])
        reject(kIOHIDPrimaryUsageKey, 6)
        // A syntactically valid layout with matching length still fails the digest check.
        let impostor = descriptor + Data(repeating: 0, count: 110 - descriptor.count)
        precondition(M240Layout(impostor) != nil && M240Hardware.verifiedLayout(impostor) == nil)
        precondition(M240Hardware.verifiedLayout(descriptor) == nil)
        precondition(M240Field(usage: 0x70004, width: 1, relative: false) == nil)
        precondition(M240Field(usage: 0x10030, width: 12, relative: false) == nil)
        precondition(M240Field(usage: 0x10031, width: 16, relative: true) == nil)
        precondition(M240Field(usage: 0x90004, width: 1, relative: false) == nil)
        print("PASS M240 metadata, mixed keyboard, virtual, descriptor and element exclusions")
    }

    static func malformed() {
        for invalid in [pointer + axes + wheel, pointer + buttons + wheel, pointer + buttons + axes,
                        pointer + buttons + axes + wheel + wheel, pointer + buttons + axes + wheel + [0xfe],
                        pointer + buttons + axes + wheel + [0x77, 0xff, 0xff, 0xff, 0xff, 0x81, 6],
                        pointer + buttons + axes + wheel + [5, 7, 9, 4, 0x81, 2]] {
            precondition(M240Layout(Data(invalid)) == nil)
        }
        for (offset, change) in [(3, 0x31), (5, 0x30), (7, 16), (9, 1), (11, 2)] {
            var bad = axes
            bad[offset] = UInt8(change)
            precondition(M240Layout(Data(pointer + buttons + bad + wheel)) == nil)
        }
        for length in 0..<descriptor.count { _ = M240Layout(descriptor.prefix(length)) }
        let layout = M240Layout(descriptor)!
        for length in 0...M240Callbacks.capacity where length != layout.length {
            let bytes = [UInt8](repeating: 2, count: length)
            precondition(bytes.withUnsafeBufferPointer(layout.decode) == nil)
        }
        for id: UInt8 in [0, 1, 17, 255] {
            precondition([id, 0, 0, 0, 0, 0].withUnsafeBufferPointer(layout.decode) == nil)
        }
        print("PASS M240 rejects missing or duplicate fields, keyboard, invalid IDs and truncated frames")
    }

    static func decode() {
        let layout = M240Layout(descriptor)!
        precondition(layout.length == 6)
        // All signed 12-bit values in both positions, including their shared byte.
        for x in -2048...2047 {
            let y = -1 - x, wheel = Int(Int8(truncatingIfNeeded: x)), buttons = UInt8(x & 7)
            let b: [UInt8] = [2, buttons | 0xf8, UInt8(truncatingIfNeeded: x),
                              UInt8(truncatingIfNeeded: (y << 4) | ((x >> 8) & 15)),
                              UInt8(truncatingIfNeeded: y >> 4), UInt8(truncatingIfNeeded: wheel)]
            let expected = M240Report(dx: x, dy: y, buttons: buttons, wheel: wheel)
            precondition(b.withUnsafeBufferPointer(layout.decode) == expected)
        }
        var yFirst = axes
        yFirst.swapAt(3, 5)
        let reordered = M240Layout(Data(pointer + buttons + wheel + yFirst + vendor))!
        let sample: [UInt8] = [2, 0b101, 0xff, 0xfe, 0x3f, 0]
        precondition(sample.withUnsafeBufferPointer(reordered.decode) ==
                     M240Report(dx: 3, dy: -2, buttons: 5, wheel: -1))
        print("PASS M240 atomic reports, 4096 signed pairs, all wheel values and buttons, reversed field order")
    }

    static func drain() {
        var finished = false
        DispatchQueue.main.async { finished = true }
        let end = Date(timeIntervalSinceNow: 1)
        while !finished && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002)) }
        precondition(finished)
    }

    static func callbacks() {
        var frames = [M240Report](), losses = 0
        func channel() -> M240Callbacks {
            M240Callbacks(layout: M240Layout(descriptor)!, report: {
                precondition(Thread.isMainThread)
                frames.append($0)
            }, lost: { losses += 1 })
        }
        func send(_ target: M240Callbacks, _ id: UInt32, _ payload: [UInt8]) {
            payload.withUnsafeBufferPointer { target.receive(id: id, bytes: $0) }
        }
        let active = channel()
        send(active, 17, [17, 1, 2])
        send(active, 2, [2, 1, 0, 0, 0, 0])
        send(active, 2, [2, 1, 8, 0xf0, 0xff, 0x80])
        send(active, 2, [2, 0, 0, 0, 0, 0])
        precondition(frames.isEmpty)
        drain()
        precondition(losses == 0 && frames == [
            M240Report(dx: 0, dy: 0, buttons: 1, wheel: 0),
            M240Report(dx: 8, dy: -1, buttons: 1, wheel: -128),
            M240Report(dx: 0, dy: 0, buttons: 0, wheel: 0)])
        send(active, 2, [2, 1, 0])
        active.fail()
        send(active, 2, [2, 0, 1, 0, 0, 0])
        drain()
        precondition(active.failed && frames.count == 3 && losses == 1)
        let handover = channel()
        send(handover, 2, [2, 1, 1, 0, 0, 1])
        send(handover, 2, [2, 0, 2, 0, 0, 0])
        handover.drain()
        precondition(Array(frames.suffix(2)) == [
            M240Report(dx: 1, dy: 0, buttons: 1, wheel: 1),
            M240Report(dx: 2, dy: 0, buttons: 0, wheel: 0)])
        handover.stop()
        drain()
        precondition(frames.count == 5)
        frames.removeLast(2)
        print("PASS: decoded reports drained before cancellation exactly once, including down, wheel and up")
        var stamps = [TimeInterval]()
        let timed = M240Callbacks(layout: M240Layout(descriptor)!, timed: { _, stamp in
            stamps.append(stamp)
        }, lost: { preconditionFailure("valid reports unexpectedly failed") })
        let payload: [UInt8] = [2, 0, 1, 0, 0, 0]
        payload.withUnsafeBufferPointer { bytes in
            timed.receive(id: 2, bytes: bytes, ticks: 0)
            timed.receive(id: 2, bytes: bytes, ticks: .max)
            for stamp in [1.0, 1.008, 1.016, 1.016, 1.024] {
                timed.receive(id: 2, bytes: bytes, stamp: stamp)
            }
        }
        precondition(stamps.isEmpty)
        timed.drain()
        drain()
        precondition(stamps == [0, 0, 1.0, 1.008, 1.016, 1.016, 1.024])
        print("PASS: invalid shared ticks stay unknown and exclusive callback stamps survive batched drain")
        let cancelled = channel(), removed = channel()
        send(cancelled, 2, [2, 0, 1, 0, 0, 0])
        cancelled.stop()
        cancelled.stop()
        cancelled.fail()
        send(removed, 3, [2, 0, 1, 0, 0, 0])
        precondition(removed.failed)
        removed.stop()
        drain()
        precondition(frames.count == 3 && losses == 1)
        print("PASS M240 press, drag, release, vendor ignore, one-shot loss and stale callback cancellation")
    }

    static func claims() {
        func check(_ buttons: [Bool], exclusive: Bool = true, result: IOReturn = kIOReturnSuccess,
                   close: IOReturn = kIOReturnSuccess, expected: M240Claim, calls: String) {
            var states = buttons.makeIterator()
            var log = ""
            let claim = M240Claim.begin(exclusive: exclusive, buttonsUp: {
                log += "B"
                return states.next()!
            }, open: {
                log += "O"
                return result
            }, close: {
                log += "C"
                return close
            })
            precondition(claim == expected && log == calls)
        }
        check([], exclusive: false, expected: .opened, calls: "O")
        check([false], expected: .refused, calls: "B")
        check([true, true], expected: .opened, calls: "BOB")
        check([true, false], expected: .refused, calls: "BOBC")
        check([true, false], close: kIOReturnError, expected: .releaseFailed, calls: "BOBC")
        check([true], result: kIOReturnNotPermitted, expected: .refused, calls: "BO")
        check([true], result: kIOReturnExclusiveAccess, expected: .refused, calls: "BOC")
        check([], exclusive: false, result: kIOReturnExclusiveAccess, close: kIOReturnError,
              expected: .releaseFailed, calls: "OC")
        print("PASS M240 shared open, local drag, press during open, permission and exclusive conflict rollback")
    }

    static func main() {
        identity()
        malformed()
        decode()
        callbacks()
        claims()
    }
}

import Foundation

/// Standalone model checks. No sockets, HID, window events, or actual clipboard.
@main
struct ModelTests {
    static func main() {
        invitations()
        frames()
        stages()
        symbolsAndPad()
        surfaces()
        print("PASS: offline model regression")
    }

    static func invitations() {
        for endpoint in ["169.254.1.0", "169.254.42.17", "169.254.254.255"] {
            guard let original = Invitation(address: endpoint),
                  let decoded = Invitation(raw: original.raw) else { fatalError("Invitation round-trip") }
            precondition(decoded.address == endpoint && decoded.raw.count == 30)
            precondition(decoded.key == original.key && decoded.key.count == 32)
            precondition(Invitation(raw: Array(original.raw.dropLast())) == nil)
            precondition(Invitation(raw: original.raw + [65]) == nil)
            var damaged = original.raw
            damaged[9] = 0
            precondition(Invitation(raw: damaged) == nil)
            // Change only the first checksum bit, leaving the endpoint and token alone.
            let first = Invitation.alphabet.firstIndex(of: original.raw[0])!
            damaged = original.raw
            damaged[0] = Invitation.alphabet[first ^ 16]
            precondition(Invitation(raw: damaged) == nil)
        }
        for address in ["", "localhost", "::1", "10.0.0.1", "169.253.1.1", "169.254.0.1",
                        "169.254.255.1", "169.254.1.256", "169.254.1.-1", "169.254.01.2",
                        "169.254.1.2 ", "169.254..1", "169.254.2.1.1"] {
            precondition(Invitation(address: address) == nil)
        }
        precondition(Invitation(raw: Array(repeating: 65, count: 30)) == nil)
        print("PASS: invitations, canonical addressing and invalid codes")
    }

    static func frames() {
        let control: [Frame] = [.request, .allow, .heartbeat, .leave, .tap]
        for (offset, frame) in control.enumerated() {
            precondition(frame.data == Data([0xd1, UInt8(offset + 1), 0, 0, 0, 0]))
            precondition(Frame(frame.data) == frame)
            for slot in 2..<6 {
                var invalid = frame.data
                invalid[slot] = 1
                precondition(Frame(invalid) == nil)
            }
        }
        for x: UInt16 in [0, 1, 255, 256, 999, 1000] {
            for y: UInt16 in [0, 500, 1000] {
                let frame = Frame.point(x, y)
                precondition(Frame(frame.data) == frame)
            }
        }
        precondition(Frame.point(257, 1000).data == Data([0xd1, 6, 1, 1, 3, 232]))
        for byte in UInt8.min...UInt8.max {
            let frame = Frame.symbol(byte)
            let expected: Frame? = byte <= 64 ? frame : nil
            precondition(Frame(frame.data) == expected)
            if !(1...14).contains(byte) { precondition(Frame(Data([0xd1, byte, 0, 0, 0, 0])) == nil) }
        }
        let bad: [Data] = [
            Data(), Data(repeating: 0, count: Frame.size), Data([0xd2, 1, 0, 0, 0, 0]),
            Frame.point(1001, 0).data, Frame.point(0, 1001).data, Frame.point(.max, .max).data,
            Data([0xd1, 7, 1, 0, 0, 0]), Data([0xd1, 7, 0, 0, 0, 1]),
            Data(Frame.tap.data.dropLast()), Frame.tap.data + Data([0]), Frame.tap.data + Frame.tap.data,
            Data("PASTE!".utf8)
        ]
        for payload in bad { precondition(Frame(payload) == nil) }
        print("PASS: six-byte frames, all tags, coordinate and symbol bounds")
    }

    static func stages() {
        let point = Frame.point(700, 1000)
        let symbol = Frame.symbol(3)
        let interactions: [Frame] = [point, symbol, .tap, .leave, .heartbeat]
        for role: Role in [.sender, .receiver] {
            var gate = Gate(role: role)
            // Invalid records must not advance the handshake or capture focus.
            func rejected(_ frames: [Frame], from source: Role) {
                let stage = gate.stage, over = gate.overB
                for frame in frames {
                    precondition(!gate.accept(frame, from: source))
                    precondition(gate.stage == stage && gate.overB == over)
                }
            }
            rejected(interactions + [.allow], from: .sender)
            rejected(interactions + [.allow, .request], from: .receiver)
            precondition(gate.accept(.request, from: .sender) && gate.stage == .waiting)
            rejected(interactions + [.request, .allow], from: .sender)
            rejected(interactions + [.request], from: .receiver)
            precondition(gate.accept(.allow, from: .receiver) && gate.stage == .live)
            for side: Role in [.sender, .receiver] {
                precondition(gate.accept(.heartbeat, from: side))
                rejected([.request, .allow, .leave, .tap, symbol], from: side)
            }
            rejected([point], from: .receiver)
            for _ in 0..<2 {
                rejected([.point(1001, 0), .point(0, 1001)], from: .sender)
                precondition(gate.accept(point, from: .sender) && gate.overB)
                rejected([point, symbol, .tap, .leave], from: .receiver)
                rejected([.symbol(65), .symbol(255), .point(.max, .max)], from: .sender)
                for frame in [point, .heartbeat, symbol, .tap] {
                    precondition(gate.accept(frame, from: .sender) && gate.overB)
                }
                precondition(gate.accept(.leave, from: .sender) && !gate.overB)
                rejected([.leave, .tap, symbol], from: .sender)
            }
        }
        print("PASS: handshake, role direction, early records, leave and re-entry")
    }

    static func symbolsAndPad() {
        // A bare 'v' is text. Modifier and paste events belong to the window layer.
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ".utf8)
        for byte in UInt8.min...UInt8.max {
            let expected: UInt8?
            switch byte {
            case 8, 127: expected = 63
            case 10, 13: expected = 64
            default: expected = chars.firstIndex(of: byte).map(UInt8.init)
            }
            precondition(Sample.symbol(for: byte) == expected)
        }
        var pad = Pad()
        pad.press(Sample.erase)
        precondition(pad.lines == [""] && pad.last == "⌫")
        for _ in 0..<19 { pad.press(0) }
        precondition(pad.lines == [String(repeating: "a", count: 19)])
        pad.press(62)
        precondition(pad.lines.count == 2 && pad.lines.last == " " && pad.last == "␣")
        pad.press(Sample.erase)
        pad.press(Sample.erase)
        precondition(pad.lines.count == 1)
        for symbol: UInt8 in [1, 2, 3, 4] {
            pad.press(Sample.newline)
            precondition(pad.last == "↵")
            pad.press(symbol)
        }
        pad.press(65)
        pad.press(255)
        precondition(pad.lines == ["b", "c", "d", "e"] && pad.last == "e")
        for _ in 0..<10001 { pad.tap() }
        precondition(pad.taps == 1)
        print("PASS: exact byte whitelist, no paste frame, bounded pad and backspace")
    }

    static func surfaces() {
        var a = Surface(), b = Surface()
        let key = Frame.symbol(0)
        precondition(a.local(key) == nil && a.zone == nil)
        b.receive(.tap)
        b.receive(key)
        precondition(b.pad.taps == 0 && b.pad.lines == [""])
        precondition(a.move(0, 0) == nil && a.zone == .a)
        precondition(a.local(key) == nil && a.local(.tap) == nil)
        precondition(a.pad.lines == ["a"] && a.pad.taps == 1)
        precondition(a.move(0.5.nextDown, 0.25) == nil && a.zone == .a)
        guard let first = a.move(0.5, 0.25) else { fatalError("Missing boundary point") }
        precondition(first == .point(0, 250) && a.switches == 1)
        b.receive(first)
        precondition(b.zone == .b && b.x == 0 && b.y == 250)
        for invalid: Frame in [.request, .allow, .heartbeat, .leave, .point(20, 50), .symbol(65), .symbol(255)] {
            precondition(a.local(invalid) == nil)
        }
        for event in [Frame.symbol(1), .tap] {
            guard let outbound = a.local(event) else { fatalError("Missing in-view event") }
            b.receive(outbound)
        }
        precondition(b.pad.lines == ["b"] && b.pad.taps == 1 && a.pad.lines == ["a"])
        precondition(a.move(1.0.nextDown, 1.0.nextDown) == .point(1000, 1000))
        precondition(a.move(0.4, 0.4) == .leave && a.zone == .a && a.switches == 2)
        b.receive(.leave)
        b.receive(key)
        b.receive(.tap)
        precondition(b.zone == nil && b.pad.lines == ["b"] && b.pad.taps == 1)
        for (u, v): (Double, Double) in [(1, 0), (-0.001, 0.5), (0.75, 1), (0.75, -1),
                                          (.nan, 0), (0.9, .infinity)] {
            precondition(a.move(0.75, 0.25) == .point(500, 250))
            precondition(a.move(u, v) == .leave && a.zone == nil)
            precondition(a.local(key) == nil && a.local(.tap) == nil && a.move(u, v) == nil)
        }
        precondition(a.switches == 3)
        b.receive(.point(1000, 1000))
        b.receive(key)
        precondition(b.pad.lines == ["ba"] && a.pad.lines == ["a"])
        print("PASS: two simulated surfaces, edges, exits, late events and independent pads")
    }
}

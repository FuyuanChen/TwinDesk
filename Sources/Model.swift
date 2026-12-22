import Foundation
import CryptoKit

// An invitation is entered by hand. Four symbols identify a 169.254/16
// endpoint and carry a typo check. The other 26 are a random, single-use PSK.
struct Invitation {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789".utf8)
    static func linkBytes(_ address: String) -> (Int,Int)? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "169", parts[1] == "254",
              let x = UInt8(parts[2]), let y = UInt8(parts[3]), x > 0, x < 255,
              address == "169.254.\(x).\(y)" else { return nil }
        return (Int(x),Int(y))
    }
    let address: String
    let raw: [UInt8]
    var key: Data { Data(SHA256.hash(data: Data("TwinDesk Lab v1/".utf8) + Data(raw))) }
    static func checksum(_ octets: Int, _ token: [UInt8]) -> Int {
        let bytes = [UInt8(octets >> 8),UInt8(octets & 255)] + token
        return Int(Array(SHA256.hash(data: Data(bytes)))[0] & 15)
    }
    init?(address: String) {
        guard let (x,y) = Self.linkBytes(address) else { return nil }
        let token = (0..<26).map { _ in Self.alphabet.randomElement()! }
        let n = (x << 8) | y
        let bits = n | (Self.checksum(n,token) << 16)
        self.address = address
        self.raw = [15,10,5,0].map { Self.alphabet[(bits >> $0) & 31] } + token
    }
    init?(raw: [UInt8]) {
        guard raw.count == 30, raw.allSatisfy(Self.alphabet.contains) else { return nil }
        let bits = raw.prefix(4).reduce(0) { ($0 << 5) | Self.alphabet.firstIndex(of:$1)! }
        let n = bits & 65535
        let address = "169.254.\(n >> 8).\(n & 255)"
        guard Self.linkBytes(address) != nil, bits >> 16 == Self.checksum(n,Array(raw.dropFirst(4))) else { return nil }
        self.address = address
        self.raw = raw
    }
}

// Window test mode only.
enum Sample {
    static let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ".utf8)
    static let erase: UInt8 = 63
    static let newline: UInt8 = 64
    static func symbol(for byte: UInt8) -> UInt8? {
        if byte == 127 || byte == 8 { return erase }
        if byte == 13 || byte == 10 { return newline }
        return letters.firstIndex(of:byte).map(UInt8.init)
    }
    static func label(_ symbol: UInt8) -> String {
        if symbol == erase { return "⌫" }
        if symbol == newline { return "↵" }
        guard symbol < letters.count else { return "" }
        let byte = letters[Int(symbol)]
        return byte == 32 ? "␣" : String(UnicodeScalar(byte))
    }
}
struct Pad {
    private(set) var lines = [""]
    private(set) var last = ""
    private(set) var taps = 0
    mutating func tap() { taps = (taps + 1) % 10000 }
    mutating func press(_ symbol: UInt8) {
        guard symbol <= Sample.newline else { return }
        last = Sample.label(symbol)
        if symbol == Sample.erase {
            if lines.last!.isEmpty {
                if lines.count > 1 { lines.removeLast() }
            } else { lines[lines.count - 1].removeLast() }
        } else if symbol == Sample.newline {
            lines.append("")
        } else {
            if lines.last!.count == 19 { lines.append("") }
            lines[lines.count - 1].append(Character(UnicodeScalar(Sample.letters[Int(symbol)])))
        }
        if lines.count > 4 { lines.removeFirst() }
    }
}

enum Mode { case window, desktop }

// Coordinates use the receiver's main display in logical points, top left origin.
// Modifier bits (low to high): shift, control, option, command, caps lock, fn.
enum DesktopInput: Equatable {
    case move(UInt16, UInt16)
    case button(UInt8, Bool, UInt8)  // left/right/middle, down, click count
    case scroll(Int16, Int16)        // vertical, horizontal pixels
    case key(UInt16, Bool, Bool, UInt8)  // virtual key, down, repeat, modifiers
    case modifiers(UInt8)
}

enum Frame: Equatable {
    case request, allow, heartbeat, leave, tap
    case point(UInt16,UInt16), symbol(UInt8)
    case requestDesktop, allowDesktop(UInt16, UInt16), desktop(DesktopInput)
    static let size = 6
    var data: Data {
        var tag: UInt8 = 0, x: UInt16 = 0, y: UInt16 = 0
        switch self {
        case .request: tag = 1
        case .allow: tag = 2
        case .heartbeat: tag = 3
        case .leave: tag = 4
        case .tap: tag = 5
        case .point(let a,let b): tag = 6; x = a; y = b
        case .symbol(let s): tag = 7; x = UInt16(s)
        case .requestDesktop: tag = 8
        case .allowDesktop(let w, let h): tag = 9; x = w; y = h
        case .desktop(.move(let a, let b)): tag = 10; x = a; y = b
        case .desktop(.button(let id, let down, let clicks)):
            tag = 11; x = UInt16(id) | (down ? 256 : 0); y = UInt16(clicks)
        case .desktop(.scroll(let v, let h)):
            tag = 12; x = UInt16(bitPattern: v); y = UInt16(bitPattern: h)
        case .desktop(.key(let code, let down, let repeated, let flags)):
            tag = 13; x = code; y = UInt16(flags) | (down ? 256 : 0) | (repeated ? 512 : 0)
        case .desktop(.modifiers(let flags)): tag = 14; x = UInt16(flags)
        }
        return Data([0xD1,tag,UInt8(x >> 8),UInt8(x & 255),UInt8(y >> 8),UInt8(y & 255)])
    }
    init?(_ data: Data) {
        guard data.count == Self.size else { return nil }
        let a = Array(data)
        guard a[0] == 0xD1 else { return nil }
        let x = UInt16(a[2]) << 8 | UInt16(a[3])
        let y = UInt16(a[4]) << 8 | UInt16(a[5])
        switch a[1] {
        case 1 where x == 0 && y == 0: self = .request
        case 2 where x == 0 && y == 0: self = .allow
        case 3 where x == 0 && y == 0: self = .heartbeat
        case 4 where x == 0 && y == 0: self = .leave
        case 5 where x == 0 && y == 0: self = .tap
        case 6 where x <= 1000 && y <= 1000: self = .point(x,y)
        case 7 where x <= UInt16(Sample.newline) && y == 0: self = .symbol(UInt8(x))
        case 8 where x == 0 && y == 0: self = .requestDesktop
        case 9 where x > 1 && y > 1: self = .allowDesktop(x, y)
        case 10: self = .desktop(.move(x, y))
        case 11 where x < 512 && (x & 255) < 3 && (1...3).contains(y):
            self = .desktop(.button(UInt8(x & 255), x >= 256, UInt8(y)))
        case 12: self = .desktop(.scroll(Int16(bitPattern: x), Int16(bitPattern: y)))
        case 13 where x < 127 && !(54...63).contains(x) && (y & 0xfcc0) == 0 && y >> 8 != 2:
            self = .desktop(.key(x, y & 256 != 0, y & 512 != 0, UInt8(y & 63)))
        case 14 where x < 64 && y == 0: self = .desktop(.modifiers(UInt8(x)))
        default: return nil
        }
    }
}

enum Role { case sender, receiver }
enum Stage { case connecting, waiting, live }
struct Gate {
    let role: Role
    let mode: Mode
    private(set) var stage: Stage = .connecting
    private(set) var overB = false
    private(set) var width: UInt16 = 0
    private(set) var height: UInt16 = 0
    init(role: Role, mode: Mode = .window) {
        self.role = role
        self.mode = mode
    }
    // Both outgoing and incoming records must satisfy the same state machine.
    mutating func accept(_ f: Frame, from source: Role) -> Bool {
        guard Frame(f.data) == f else { return false }
        switch (stage,source,f) {
        case (.connecting,.sender,.request) where mode == .window,
             (.connecting,.sender,.requestDesktop) where mode == .desktop: stage = .waiting
        case (.waiting,.receiver,.allow) where mode == .window: stage = .live
        case (.waiting,.receiver,.allowDesktop(let w, let h)) where mode == .desktop:
            width = w; height = h
            stage = .live
        case (.live,_,.heartbeat): break
        case (.live,.sender,.point) where mode == .window: overB = true
        case (.live,.sender,.leave) where overB: overB = false
        case (.live,.sender,.symbol) where mode == .window && overB,
             (.live,.sender,.tap) where mode == .window && overB: break
        case (.live,.sender,.desktop(.move(let x, let y))) where mode == .desktop:
            guard x < width, y < height else { return false }
            overB = true
        case (.live,.sender,.desktop) where mode == .desktop && overB: break
        default: return false
        }
        return true
    }
}

struct Surface {
    enum Zone { case a, b }
    var zone: Zone?
    var x: UInt16 = 0, y: UInt16 = 0
    var pad = Pad()
    var switches = 0
    mutating func focus(_ next: Zone?) {
        if let a = zone, let b = next, a != b { switches += 1 }
        zone = next
    }
    // All coordinates are local to the two halves of one foreground view.
    mutating func move(_ u: Double, _ v: Double) -> Frame? {
        let old = zone
        guard (0..<1).contains(u), (0..<1).contains(v) else {
            focus(nil)
            return old == .b ? .leave : nil
        }
        let second = u >= 0.5
        focus(second ? .b : .a)
        x = UInt16(((u * 2 - (second ? 1 : 0)) * 1000).rounded())
        y = UInt16((v * 1000).rounded())
        if second { return .point(x,y) }
        return old == .b ? .leave : nil
    }
    mutating func local(_ f: Frame) -> Frame? {
        guard let zone else { return nil }
        switch f {
        case .symbol(let s) where s <= Sample.newline: break
        case .tap: break
        default: return nil
        }
        if zone == .b { return f }
        if case .symbol(let s) = f { pad.press(s) }
        if f == .tap { pad.tap() }
        return nil
    }
    mutating func receive(_ f: Frame) {
        switch f {
        case .point(let u,let v): focus(.b); x = u; y = v
        case .leave: focus(nil)
        case .symbol(let s) where zone == .b: pad.press(s)
        case .tap where zone == .b: pad.tap()
        default: break
        }
    }
}

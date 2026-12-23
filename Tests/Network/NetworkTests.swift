// Only deterministic fixtures, in-memory trust, and optionally two lo0 ports.
// This target deliberately links neither the desktop controller nor AppKit.
#if LAB_TESTING
import Foundation
import Darwin

private func fixture(_ value: UInt8, _ role: Role) -> RememberedPeer {
    RememberedPeer(role: role, secret: Data(repeating: value, count: 32))!
}

@main
struct NetworkTests {
    static func main() throws {
        testWireBoundaries()
        #if LEGACY_NETWORK
        print("SKIP: tested version predates multi-peer discovery")
        #else
        try testStore()
        testDiscovery()
        let cycles = Int(CommandLine.arguments.dropFirst().first ?? "6")!
        guard cycles > 0 else { return }
        let fleet = Fleet(cycles: cycles)
        DispatchQueue.main.async { fleet.start() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            print("FAIL: multi-peer loopback timed out")
            exit(1)
        }
        dispatchMain()
        #endif
    }

    // These checks run unchanged against the original single-peer release.
    static func testWireBoundaries() {
        for size in 0...512 where size != Frame.size {
            precondition(Frame(Data(repeating: 0, count: size)) == nil)
        }
        for byte in UInt8.min...UInt8.max {
            let key = Frame.desktop(.key(UInt16(byte), true, false, 0))
            let modifier = Frame.desktop(.modifiers(byte))
            precondition((Frame(key.data) != nil) == (byte < 127 && !(54...63).contains(byte)))
            precondition((Frame(modifier.data) != nil) == (byte < 64))
            let clicks = Frame.desktop(.button(0, true, byte))
            precondition((Frame(clicks.data) != nil) == (1...3).contains(byte))
            let button = Frame.desktop(.button(byte, false, 1))
            precondition((Frame(button.data) != nil) == (byte < 3))
        }
        for role in [Role.sender, .receiver] {
            var gate = Gate(role: role, mode: .desktop)
            precondition(gate.accept(.requestDesktop, from: .sender))
            precondition(!gate.accept(.allowDesktop(1, 20), from: .receiver) && gate.stage == .waiting)
            precondition(gate.accept(.allowDesktop(100, 200), from: .receiver))
            let key = Frame.desktop(.key(0, true, false, 8))
            for _ in 0..<64 {
                for bad in [key, .leave, .desktop(.move(100, 0)), .desktop(.move(9, 200))] {
                    precondition(!gate.accept(bad, from: .sender) && !gate.overB)
                }
                precondition(gate.accept(.desktop(.move(99, 199)), from: .sender))
                precondition(!gate.accept(key, from: .receiver))
                precondition(!gate.accept(.desktop(.key(3, false, true, 0)), from: .sender))
                precondition(gate.accept(.heartbeat, from: .receiver) && gate.overB)
                precondition(gate.accept(.leave, from: .sender))
            }
        }
        print("PASS: record lengths, keyboard/button bounds, direction, focus and desktop dimensions")
    }

    #if !LEGACY_NETWORK
    static func testStore() throws {
        let store = PeerStore()
        let first = fixture(1, .sender)
        let original = Data([1, 0]) + first.secret
        store.testValue = original
        let migrated = try store.loadAll()
        precondition(migrated == [first] && store.testValue == original)
        let second = fixture(2, .receiver)
        try store.save(second)
        try store.save(first)
        let peers = try store.loadAll()
        precondition(peers == [first, second] && first.id != second.id)
        try store.forget(id: second.id)
        precondition(store.testValue == original)
        try store.forget(id: second.id)
        precondition(store.testValue == original)
        for value in 2...RememberedPeer.limit { try store.save(fixture(UInt8(value), .sender)) }
        let full = store.testValue!
        do {
            try store.save(fixture(255, .sender))
            preconditionFailure("evicted a trusted device")
        } catch PeerStoreError.full {}
        precondition(store.testValue == full)
        for malformed in [Data(), Data(full.dropLast()), full + Data([0]), Data([2, 2]) + original + original,
                          Data([3, 0]) + first.secret, Data([1, 9]) + first.secret] {
            store.testValue = malformed
            do {
                try store.save(first)
                preconditionFailure("overwrote corrupt trust")
            } catch PeerStoreError.invalidRecord {}
            precondition(store.testValue == malformed)
        }
        store.testValue = original
        try store.forget(id: first.id)
        precondition(store.testValue == nil)
        print("PASS: single-device migration, multi-peer edits, individual removal and lossless failure")
    }

    static func testDiscovery() {
        let a = Data(repeating: 55, count: 32), b = Data(repeating: 56, count: 32)
        let peers = (1...RememberedPeer.limit).map { fixture(UInt8($0), .sender) }
        let single = ReconnectDiscovery.offer(key: a, peers: [peers[0]])
        let full = ReconnectDiscovery.offer(key: a, peers: peers)
        precondition(single.count == full.count && full.count < 1400)
        for peer in peers {
            let receiver = RememberedPeer(role: .receiver, secret: peer.secret)!
            precondition(ReconnectDiscovery.match(full, peers: [receiver]) == receiver)
            precondition(full.range(of: peer.secret) == nil && full.range(of: Data(peer.id.utf8)) == nil)
            let response = ReconnectDiscovery.response(sender: a, receiver: b, peer: receiver)
            precondition(ReconnectDiscovery.verify(response, sender: a, peers: peers) == peer)
            precondition(ReconnectDiscovery.verify(response, sender: b, peers: peers) == nil)
            var damaged = response
            damaged[damaged.count - 1] ^= 1
            precondition(ReconnectDiscovery.verify(damaged, sender: a, peers: peers) == nil)
        }
        let unknown = fixture(99, .receiver)
        precondition(ReconnectDiscovery.match(full, peers: [unknown]) == nil)
        var stale = full
        stale[ReconnectDiscovery.request.count] ^= 1
        for bad in [Data(full.dropLast()), full + Data([0]), stale] {
            precondition(ReconnectDiscovery.match(bad, peers: [fixture(1, .receiver)]) == nil)
        }
        print("PASS: all pairing slots, fixed packet length, unrelated peers and stale replies")
    }
    #endif
}

#if !LEGACY_NETWORK
private final class Fleet {
    let cycles: Int
    let ports = [UInt16.random(in: 31000...33999), UInt16.random(in: 34000...36999)]
    var senders = [Int: Session]()
    var receivers = [Int: Session]()
    var received = [0, 0]
    var replacing: Int?
    var round = 0
    var finished = false
    var released = 0

    init(cycles: Int) { self.cycles = cycles }

    func start() {
        connect(0)
        connect(1)
    }

    func connect(_ slot: Int) {
        let route = CableRoute.loopback(ports[slot])
        let a = Session(route: route, role: .sender, mode: .desktop)
        let b = Session(route: route, role: .receiver, mode: .desktop)
        senders[slot] = a
        receivers[slot] = b
        let expected = fixture(UInt8(slot + 1), .sender)
        let other = fixture(UInt8(slot + 1), .receiver)
        let candidates = [fixture(9, .receiver), fixture(2, .sender), fixture(1, .sender)]
        a.update = { [weak a] event in
            if self.finished { return }
            switch event {
            case .pairing: precondition(a?.authenticatedPeer == expected)
            case .active:
                precondition(a?.authenticatedPeer == expected && a?.rememberedPeer == nil)
                self.send(slot)
            case .closed(let reason):
                precondition(self.replacing == slot && a?.authenticatedPeer == nil)
                if self.round == 1 {
                    precondition(reason.contains("无响应"))
                    print("PASS: heartbeat timeout is confined to one route")
                } else if self.round == 3 || self.round == 4 {
                    precondition(reason.contains("状态异常"))
                }
                a?.stop() // Closing again from a callback must not deliver a second close.
            default: preconditionFailure("unexpected sender event")
            }
        }
        b.update = { [weak b] event in
            if self.finished { return }
            switch event {
            case .listening:
                precondition(b?.authenticatedPeer == nil)
                if self.round == 2 && slot == 1 { a.reconnect(expected) }
                else { a.reconnect(candidates) }
                a.reconnect(fixture(8, .sender)) // a second start must not supersede the first
            case .prompt:
                precondition(b?.authenticatedPeer == other && a.authenticatedPeer == expected)
                b?.approveDesktop(width: 1200, height: 800)
            case .active: precondition(b?.authenticatedPeer == other)
            case .display(let frame):
                precondition(b?.authenticatedPeer == other)
                self.decoded(frame, slot)
            case .closed:
                precondition(self.replacing == slot && b?.authenticatedPeer == nil)
                // Send on the surviving route before even starting its sibling.
                self.send(1 - slot)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak oldA = a, weak oldB = b] in
                    self.senders[slot] = nil
                    self.receivers[slot] = nil
                    precondition(oldA == nil && oldB == nil, "closed session retained after disconnect")
                    self.released += 2
                    self.replacing = nil
                    self.connect(slot)
                }
            default: preconditionFailure("unexpected receiver event")
            }
        }
        if slot == 0 || round == 0 { b.reconnect(other) }
        else { b.reconnect([fixture(8, .receiver), other, fixture(7, .receiver)]) }
    }

    func frames(_ slot: Int) -> [Frame] {
        [.desktop(.move(UInt16(100 + slot), UInt16(round))), .desktop(.scroll(0, Int16(slot + 1))), .leave]
    }

    func send(_ slot: Int) {
        for frame in frames(slot) { senders[slot]!.send(frame) }
    }

    func decoded(_ frame: Frame, _ slot: Int) {
        precondition(frames(slot)[received[slot]] == frame)
        received[slot] += 1
        guard received == [3, 3] else { return }
        if round == cycles {
            precondition(released == 2 * cycles)
            finished = true
            for session in senders.values { session.stop() }
            for session in receivers.values { session.stop() }
            print("PASS: two concurrent encrypted routes, independent disconnects, peer identity and re-entry")
            print("PASS: detached sessions release both endpoints without retaining connection callbacks")
            if cycles >= 4 { print("PASS: invalid dimensions and input after leave close only the offending route") }
            print("METRIC independent_reconnects \(round) cycles")
            print("METRIC released_endpoints \(released) sessions")
            exit(0)
        }
        let old = round % 2
        round += 1
        received = [0, 0]
        replacing = old
        if round == 1 { receivers[old]!.testWithholdHeartbeat = true }
        else if round == 3 { senders[old]!.send(.desktop(.move(1200, 0))) }
        else if round == 4 { senders[old]!.send(.desktop(.key(0, true, false, 8))) }
        else { senders[old]!.disconnect() }
    }
}
#endif
#endif

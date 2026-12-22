// Only lo0 and in-memory credentials. Decoded frames never reach the desktop.
import Foundation
import Darwin

@main
struct ReconnectTests {
    typealias Pair = (sender: RememberedPeer, receiver: RememberedPeer)

    static func fail(_ message: String) -> Never {
        print("FAIL: reconnect: " + message)
        exit(1)
    }

    static func main() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { fail("timeout") }
        DispatchQueue.main.async {
            connect(nil) { pair in
                print("PASS: first approval yields matching role-bound credentials")
                connect(pair) { saved in
                    print("PASS: fresh sessions reconnect without a code and wait for local approval")
                    rejectInvalidRoles(saved)
                    rejectWrongCredential(saved)
                }
            }
        }
        dispatchMain()
    }

    static func connect(_ saved: Pair?, then next: @escaping (Pair) -> Void) {
        let route = CableRoute.loopback(UInt16.random(in: 42000...43999))
        let a = Session(route: route, role: .sender, mode: .desktop)
        let b = Session(route: route, role: .receiver, mode: .desktop)
        let invite: Invitation? = saved == nil ? Invitation() : nil
        let frames: [Frame] = [.desktop(.move(40, 60)), .leave]
        var approved = false
        var pair: Pair?
        var received = 0, closed = 0

        func didClose(_ reason: String) {
            guard let pair, received == frames.count else { fail(reason) }
            closed += 1
            if closed == 2 {
                guard a.rememberedPeer == nil, b.rememberedPeer == nil else {
                    fail("stopped session still offers enrollment")
                }
                DispatchQueue.main.async { next(pair) }
            }
        }

        a.update = { event in
            switch event {
            case .pairing: break
            case .active:
                guard approved, a.desktopSize.width == 1200, a.desktopSize.height == 800 else {
                    fail("sender activated before approval or got the wrong size")
                }
                if let saved {
                    guard a.rememberedPeer == nil, b.rememberedPeer == nil else {
                        fail("reconnect unexpectedly enrolled a new credential")
                    }
                    pair = saved
                } else {
                    guard let first = a.rememberedPeer, let second = b.rememberedPeer,
                          first.role == .sender, second.role == .receiver,
                          first.secret.count == 32, first.secret == second.secret else {
                        fail("missing or mismatched first-pair credentials")
                    }
                    pair = (first, second)
                }
                for frame in frames { a.send(frame) }
            case .closed(let reason): didClose(reason)
            default: fail("unexpected sender update")
            }
        }
        b.update = { event in
            switch event {
            case .listening:
                if let saved { a.reconnect(saved.sender) }
                else if let invite { a.start(invite) }
            case .prompt:
                guard a.rememberedPeer == nil, b.rememberedPeer == nil else {
                    fail("credentials exposed before approval")
                }
                a.send(.desktop(.move(1, 2)))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard received == 0, a.desktopSize.width == 0, a.desktopSize.height == 0 else {
                        fail("early control")
                    }
                    approved = true
                    b.approveDesktop(width: 1200, height: 800)
                }
            case .active:
                guard approved else { fail("receiver activated before local approval") }
            case .display(let frame):
                guard approved, received < frames.count, frame == frames[received] else {
                    fail("unexpected desktop frame")
                }
                received += 1
                if received == frames.count { a.stop() }
            case .closed(let reason): didClose(reason)
            default: fail("unexpected receiver update")
            }
        }
        if let saved { b.reconnect(saved.receiver) }
        else if let invite { b.start(invite) }
    }

    static func rejectInvalidRoles(_ saved: Pair) {
        let route = CableRoute.loopback(44000)
        for (role, mode, peer) in [(Role.sender, Mode.desktop, saved.receiver),
                                   (.receiver, .desktop, saved.sender),
                                   (.receiver, .window, saved.receiver)] {
            let session = Session(route: route, role: role, mode: mode)
            var rejected = false
            session.update = { event in
                guard case .closed = event else { fail("invalid role or mode entered discovery") }
                rejected = true
            }
            session.reconnect(peer)
            guard rejected, session.rememberedPeer == nil else { fail("invalid role or mode accepted") }
        }
        print("PASS: wrong roles and window mode rejected before discovery")
    }

    static func rejectWrongCredential(_ saved: Pair) {
        let route = CableRoute.loopback(UInt16.random(in: 44001...45999))
        let a = Session(route: route, role: .sender, mode: .desktop)
        let b = Session(route: route, role: .receiver, mode: .desktop)
        var other = saved.sender.secret
        other[other.startIndex] ^= 1
        let wrong = RememberedPeer(role: .sender, secret: other)!
        a.update = { event in
            guard case .closed = event else { fail("invalid sender authenticated") }
        }
        b.update = { event in
            switch event {
            case .listening: a.reconnect(wrong)
            case .closed(let reason):
                // B must reject the handshake itself. A may not receive a
                // separate TLS error before its own connection deadline.
                guard reason.contains("验证失败"), b.rememberedPeer == nil, a.rememberedPeer == nil,
                      b.desktopSize.width == 0, a.desktopSize.width == 0 else {
                    fail("missing receiver authentication failure: " + reason)
                }
                a.stop()
                print("PASS: B rejected wrong reconnect credential before approval or control")
                exit(0)
            default: fail("wrong credential reached receiver approval")
            }
        }
        b.reconnect(saved.receiver)
    }
}

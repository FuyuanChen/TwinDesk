// Only compiled by test.sh. Both TCP endpoints are bound to lo0 / 127.0.0.1.
import Foundation
import Darwin

@main
struct LinkTests {
    static var a: Session!
    static var b: Session!
    static let invite = Invitation(raw: Array("000042".utf8))!
    static var got = [Frame]()
    static var aLive = false
    static var allowed = false
    static var ending = false
    static let samples: [Frame] = [.point(0,995),.point(500,360),.tap,.symbol(3),.leave]
    static func fail(_ text: String) -> Never { print("FAIL: " + text); exit(1) }
    static func main() {
        DispatchQueue.main.asyncAfter(deadline:.now()+18) { fail("timeout") }
        DispatchQueue.main.async { start(negative:false) }
        dispatchMain()
    }
    static func start(negative: Bool) {
        let route = CableRoute.loopback(UInt16.random(in: 27000...29999))
        a = Session(route:route,role:.sender)
        b = Session(route:route,role:.receiver)
        b.update = { u in
            switch u {
            case .listening:
                print("PASS: loopback listener")
                a.start(negative ? Invitation(raw: Array("000043".utf8))! : invite)
            case .prompt:
                if negative { fail("wrong invitation reached prompt") }
                a.send(.point(500,500))
                DispatchQueue.main.asyncAfter(deadline:.now()+0.22) {
                    guard got.isEmpty, !aLive else { fail("data before approval") }
                    print("PASS: manual approval required")
                    allowed = true
                    b.approve()
                }
            case .active:
                if !allowed || negative { fail("unexpected connection") }
            case .display(let f):
                if !allowed || negative { fail("unexpected display") }
                got.append(f)
                if got.count == samples.count {
                    guard got == samples else { fail("wrong message order") }
                    print("PASS: encrypted TCP, focus, click, sample key and return")
                    DispatchQueue.main.asyncAfter(deadline:.now()+4.6) {
                        ending = true
                        a.stop()
                    }
                }
            case .closed(let s):
                if negative {
                    if s.contains("验证") { print("PASS: wrong pairing code rejected by B"); exit(0) }
                    if s.contains("占用") { fail(s) }
                    return
                }
                guard ending else { fail("receiver: " + s) }
                print("PASS: heartbeat and shutdown")
                DispatchQueue.main.async { start(negative:true) }
            default: break
            }
        }
        a.update = { u in
            switch u {
            case .active:
                guard allowed, !negative else { fail("sender early activation") }
                aLive = true
                for f in samples { a.send(f) }
            case .closed(let s):
                if negative {
                    if s.contains("验证") { print("PASS: wrong pairing code rejected by A"); exit(0) }
                    return
                }
                if !ending { fail("sender: " + s) }
            default: break
            }
        }
        b.start(invite)
    }
}

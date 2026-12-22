// Offscreen: no windows, system input injection, pasteboard, USB peers or real keystrokes.
import AppKit

final class TestDesk: Desk {
    var cursor = NSPoint(x:200,y:250)
    var active = true
    var granted = false
    override var hasPermission: Bool { granted }
    override var foreground: Bool { active }
    override func pointerInView() -> NSPoint? { cursor }
    func type(_ ch:String, flags:NSEvent.ModifierFlags = [], repeatKey:Bool = false, key:UInt16 = 0) {
        let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,
             windowNumber:0,context:nil,characters:ch,charactersIgnoringModifiers:ch,isARepeat:repeatKey,keyCode:key)!
        keyDown(with:e)
    }
}

@main
struct DeskTests {
    static let a = TestDesk(frame:NSRect(origin:.zero,size:Desk.size))
    static let b = TestDesk(frame:NSRect(origin:.zero,size:Desk.size))
    static let route = CableRoute.loopback(UInt16.random(in:30000...33000))
    static let invitation = Invitation(address:"169.254.55.4")!
    static func fail(_ s:String) -> Never { print("FAIL:",s,a.issue,b.issue); exit(1) }
    static func until(_ check:@escaping ()->Bool, then action:@escaping ()->Void) {
        if check() { action(); return }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.02) { until(check,then:action) }
    }
    static func main() {
        DispatchQueue.main.asyncAfter(deadline:.now()+12) { fail("timeout") }
        DispatchQueue.main.async {
            precondition(a.mode == .desktop && b.mode == .desktop)
            let usb = CableRoute.loopback(UInt16.random(in:39000...40999))
            b.pair(.receiver,route:usb,invite:invitation)
            until({ b.scene == .showing }) {
                precondition(b.code == invitation.raw && b.needsPermission)
                b.active = false
                b.lostFocus()
                precondition(b.scene == .showing && b.code == invitation.raw)
                b.active = true
                b.regainedFocus()
                a.pair(.sender,route:usb,invite:invitation)
                until({ b.scene == .consent && a.scene == .waiting }) {
                    precondition(!b.buttons.contains { $0.action == .allow })
                    b.act(.allow)
                    precondition(b.scene == .consent && b.desktop == nil)
                    b.active = false
                    b.lostFocus()
                    b.granted = true
                    b.act(.allow)
                    precondition(b.desktop == nil && b.scene == .consent)
                    b.active = true
                    b.regainedFocus()
                    precondition(b.buttons.contains { $0.action == .allow } && b.desktop == nil)
                    b.end()
                    until({ a.scene == .home }) {
                        print("PASS: B shows code without event access, stays paired in Settings and requires foreground approval")
                        windowTest()
                    }
                }
            }
        }
        RunLoop.main.run()
    }
    static func windowTest() {
        a.act(.toggleMode)
        b.act(.toggleMode)
        precondition(a.mode == .window && b.mode == .window)
        a.act(.join)
        a.type("v",flags:.command)
        a.type("PASTE")
        precondition(a.code.isEmpty)
        for byte in invitation.raw { a.type(String(UnicodeScalar(byte)).lowercased()) }
        precondition(a.code == invitation.raw)
        a.act(.clear)
        precondition(a.code.isEmpty)
        print("PASS: manual code and shortcut rejection")
        b.pair(.receiver,route:route,invite:invitation)
        until({b.scene == .showing}) {
            a.pair(.sender,route:route,invite:invitation)
            until({ a.scene == .waiting && b.scene == .consent }) {
                a.type("z")
                precondition(a.surface.pad.lines == [""] && b.surface.pad.lines == [""])
                b.act(.allow)
                until({ a.scene == .live && b.scene == .live }) { exercise() }
            }
        }
    }
    static func exercise() {
        a.type("A",flags:.shift)
        a.type("v",flags:.command)
        a.type("v",flags:.control)
        a.type("x",flags:.option)
        a.type("q",repeatKey:true)
        a.type("复制")
        precondition(a.surface.pad.lines == ["A"])
        a.cursor.x = 631
        a.type("B",flags:.shift)
        a.type("v",flags:.command)
        a.type("Pasted content")
        b.type("X")
        until({ b.surface.pad.lines == ["B"] }) {
            precondition(a.surface.pad.lines == ["A"] && b.surface.zone == .b)
            a.cursor.x = 203
            a.type("2")
            a.cursor.x = 12
            a.type("3")
            until({ b.surface.zone == nil }) {
                precondition(a.surface.pad.lines == ["A2"] && b.surface.pad.lines == ["B"])
                print("PASS: two offscreen AppKit views, A to B to A, no clicks, no duplicate or pasted text")
                a.lostFocus()
                precondition(a.scene == .home && a.surface.pad.lines == [""])
                until({ b.scene == .home }) {
                    precondition(b.surface.pad.lines == [""])
                    print("PASS: focus loss disconnects peer and clears both pads")
                    a.scene = .enter
                    a.type("a")
                    a.type("",key:53)
                    precondition(a.scene == .home && a.code.isEmpty)
                    print("PASS: escape clears state")
                    exit(0)
                }
            }
        }
    }
}

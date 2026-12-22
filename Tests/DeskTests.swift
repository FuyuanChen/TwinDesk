// Offscreen: no windows, system input injection, pasteboard, USB peers or real keystrokes.
import AppKit

final class TestDesk: Desk {
    var cursor = NSPoint(x:200,y:250)
    var active = true
    var granted = false
    var trusted = false
    var prompt: ((Bool) -> Void)?
    var settingsOpened = false
    override var backgroundPermission: Bool { trusted }
    override func confirmBackground(trusted: Bool, reply: @escaping (Bool) -> Void) {
        precondition(self.trusted == trusted)
        prompt = reply
    }
    override func openBackgroundSettings() -> Bool { settingsOpened = true; return true }
    func answer(_ accepted: Bool) {
        let reply = prompt!
        prompt = nil
        reply(accepted)
    }
    var simulatedDisplay = ReceiverDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), rotation: 0)
    override var mainDisplay: ReceiverDisplay { simulatedDisplay }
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
    static let invitation = Invitation()
    static func fail(_ s:String) -> Never { print("FAIL:",s,a.issue,b.issue); exit(1) }
    static func until(_ check:@escaping ()->Bool, then action:@escaping ()->Void) {
        if check() { action(); return }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.02) { until(check,then:action) }
    }
    static func main() {
        DispatchQueue.main.asyncAfter(deadline:.now()+16) { fail("timeout") }
        DispatchQueue.main.async {
            precondition(a.mode == .desktop && b.mode == .desktop)
            sideTest()
            backgroundTest()
            displayTest()
            let usb = CableRoute.loopback(UInt16.random(in:39000...40999))
            b.pair(.receiver,route:usb,invite:invitation)
            until({ b.scene == .showing }) {
                precondition(b.code.count == 6 && b.code == invitation.raw && b.needsPermission)
                b.active = false
                b.lostFocus()
                precondition(b.scene == .showing && b.code == invitation.raw)
                b.active = true
                b.regainedFocus()
                a.pair(.sender,route:usb,invite:invitation)
                until({ b.scene == .consent && a.scene == .waiting }, then: permissionTest)
            }
        }
        RunLoop.main.run()
    }
    static func sideTest() {
        let suite = "local.twindesk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func makeDesk() -> TestDesk {
            TestDesk(frame: NSRect(origin: .zero, size: Desk.size), defaults: defaults)
        }
        let desk = makeDesk()
        func choices() -> [Button] {
            desk.buttons.filter { $0.action == .place(.left) || $0.action == .place(.right) }
        }
        precondition(desk.desktopSide == .right && choices().isEmpty)
        desk.role = .receiver // Previously used as B on this Mac.
        desk.act(.join)
        precondition(desk.role == .sender && choices().count == 2)
        precondition(choices().filter { $0.primary }.map { $0.action } == [.place(.right)])
        desk.type("0")
        desk.act(.place(.left))
        desk.type("2")
        precondition(desk.scene == .enter && desk.code == Array("02".utf8) && desk.desktop == nil)
        precondition(choices().filter { $0.primary }.map { $0.action } == [.place(.left)])
        precondition(makeDesk().desktopSide == .left)
        desk.scene = .waiting
        desk.act(.place(.right))
        precondition(choices().isEmpty && desk.desktopSide == .left)
        desk.scene = .live
        desk.active = false
        desk.act(.place(.right))
        precondition(desk.desktopSide == .left)
        desk.active = true
        desk.act(.place(.right))
        precondition(desk.scene == .live && choices().count == 2 && makeDesk().desktopSide == .right)
        desk.role = .receiver
        desk.act(.place(.left))
        precondition(choices().isEmpty && desk.desktopSide == .right)
        desk.scene = .consent
        desk.act(.place(.left))
        precondition(choices().isEmpty && desk.scene == .consent && desk.desktop == nil)
        desk.end()
        desk.act(.toggleMode)
        desk.act(.join)
        desk.act(.place(.left))
        precondition(choices().isEmpty && desk.mode == .window && makeDesk().desktopSide == .right)
        print("PASS: only desktop A can place B before or after pairing, preserving digits and side")
    }
    static func backgroundTest() {
        let suite = "local.twindesk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func sender(trusted: Bool) -> TestDesk {
            let desk = TestDesk(frame: NSRect(origin: .zero, size: Desk.size), defaults: defaults)
            desk.trusted = trusted
            desk.act(.join)
            return desk
        }
        let desk = sender(trusted: false)
        precondition(!desk.backgroundEnabled && desk.buttons.contains { $0.action == .background })
        desk.type("1")
        desk.act(.background)
        desk.answer(false)
        precondition(desk.code == Array("1".utf8) && !desk.backgroundEnabled)
        desk.act(.background)
        desk.answer(true)
        precondition(desk.settingsOpened && !desk.backgroundEnabled)
        desk.regainedFocus() // The sheet can close before Settings becomes active.
        desk.type("2")
        desk.active = false
        desk.lostFocus()
        precondition(desk.code == Array("1".utf8) && desk.scene == .enter)
        desk.trusted = true
        desk.active = true
        desk.regainedFocus()
        precondition(!desk.backgroundEnabled)
        desk.act(.background)
        desk.answer(false)
        precondition(!desk.backgroundEnabled)
        desk.act(.background)
        desk.trusted = false
        desk.answer(true)
        precondition(!desk.backgroundEnabled)
        desk.trusted = true
        desk.act(.background)
        desk.answer(true)
        precondition(desk.backgroundEnabled && sender(trusted: true).backgroundEnabled)
        desk.scene = .live
        desk.act(.background)
        precondition(!desk.backgroundEnabled && !sender(trusted: true).backgroundEnabled)
        desk.act(.background)
        desk.end() // Dismiss any stale prompt on session loss.
        desk.answer(true)
        precondition(!sender(trusted: true).backgroundEnabled)
        desk.role = .receiver
        desk.scene = .live
        desk.act(.background)
        precondition(desk.prompt == nil && !desk.buttons.contains { $0.action == .background })
        desk.end()
        desk.act(.toggleMode)
        desk.act(.join)
        desk.act(.background)
        precondition(desk.prompt == nil && !desk.buttons.contains { $0.action == .background })
        print("PASS: optional background control requires both a trusted A and explicit confirmation")
    }
    static func displayTest() {
        let desk = TestDesk(frame: NSRect(origin: .zero, size: Desk.size))
        desk.scene = .live
        desk.displaysChanged()
        precondition(desk.scene == .live)
        desk.suspend()
        precondition(desk.scene == .home)
        desk.mode = .window
        desk.scene = .live
        desk.displaysChanged()
        precondition(desk.scene == .home)
        let original = desk.mainDisplay
        let resized = CGRect(x: 0, y: 0, width: 1280, height: 800)
        precondition(original != ReceiverDisplay(id: original.id, bounds: resized, rotation: 0))
        precondition(original != ReceiverDisplay(id: original.id, bounds: original.bounds, rotation: 180))
        print("PASS: A keeps desktop mode on display changes, suspension and window-mode changes still stop")
    }
    static func permissionTest() {
        a.displaysChanged()
        b.displaysChanged()
        precondition(a.scene == .waiting && b.scene == .consent)
        precondition(b.code.isEmpty && !b.buttons.contains { $0.action == .allow })
        b.act(.allow)
        precondition(b.scene == .consent && b.desktop == nil)
        b.active = false
        b.lostFocus()
        b.granted = true
        until({ !b.needsPermission }) {
            precondition(b.buttons.contains { $0.action == .allow })
            b.act(.allow)
            precondition(b.desktop == nil && b.scene == .consent)
            b.active = true
            b.regainedFocus()
            precondition(b.buttons.contains { $0.action == .allow } && b.desktop == nil)
            // Catch revocation between the last timer tick and approval.
            b.granted = false
            b.act(.allow)
            precondition(b.needsPermission && b.desktop == nil && b.scene == .consent)
            b.granted = true
            until({ !b.needsPermission }) {
                precondition(b.scene == .consent && b.desktop == nil && a.scene == .waiting)
                // A different monitor can have exactly the same logical resolution.
                b.simulatedDisplay = ReceiverDisplay(id: 2, bounds: b.mainDisplay.bounds, rotation: 0)
                b.displaysChanged()
                precondition(b.scene == .home && b.desktop == nil)
                until({ a.scene == .home }) {
                    print("PASS: B updates permissions in background and foreground, still requiring manual approval")
                    print("PASS: unchanged B main display preserves pairing, replacing it disconnects both peers")
                    windowTest()
                }
            }
        }
    }
    static func windowTest() {
        a.act(.toggleMode)
        b.act(.toggleMode)
        precondition(a.mode == .window && b.mode == .window)
        a.act(.join)
        a.type("1",flags:.command)
        a.type("2",repeatKey:true)
        a.type("123456")
        a.type("５")
        a.type("-")
        a.type("a")
        precondition(a.code.isEmpty)
        a.type("0")
        a.type("\r")
        precondition(a.scene == .enter && !a.issue.isEmpty)
        for digit in "12345" { a.type(String(digit)) }
        a.type("6")
        precondition(a.code == Array("012345".utf8) && !a.issue.isEmpty)
        a.type("\u{7f}")
        precondition(a.code == Array("01234".utf8))
        a.act(.clear)
        for byte in invitation.raw { a.type(String(UnicodeScalar(byte))) }
        precondition(a.code == invitation.raw)
        a.act(.clear)
        precondition(a.code.isEmpty)
        print("PASS: six ASCII digits, leading zero, length, backspace, invalid characters and shortcuts")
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
                    a.type("0")
                    a.type("",key:53)
                    precondition(a.scene == .home && a.code.isEmpty)
                    print("PASS: escape clears state")
                    exit(0)
                }
            }
        }
    }
}

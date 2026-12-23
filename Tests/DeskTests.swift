// Offscreen: no windows, system input injection, pasteboard, USB peers or real keystrokes.
import AppKit
import Carbon.HIToolbox

final class MemoryStore: PeerStore {
    var record: RememberedPeer?
    var loads = 0
    override func loadAll() throws -> [RememberedPeer] { loads += 1; return record.map { [$0] } ?? [] }
    override func forget(id: String) throws { if record?.id == id { record = nil } }
    override func save(_ peer: RememberedPeer) throws { record = peer }
    override func forget() throws { record = nil }
}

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
        desktopEscape()
        desktopEmergency()
        DispatchQueue.main.asyncAfter(deadline:.now()+30) { fail("timeout") }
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
    // The loopback sender replaces hardware capture with testEngaged. The
    // desks, approval, wire protocol, receiver and release events are real.
    static func desktopEscape() {
        func wait(_ ok: @autoclosure () -> Bool, line: UInt = #line) {
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !ok() {
                if ProcessInfo.processInfo.systemUptime >= deadline { fail("desktop Esc line \(line)") }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.003))
            }
        }
        let suite = "local.twindesk.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "senderBackgroundEnabled")
        let frame = NSRect(origin: .zero, size: Desk.size)
        let sender = TestDesk(frame: frame, defaults: defaults, peerStore: MemoryStore())
        let receiver = TestDesk(frame: frame, defaults: defaults, peerStore: MemoryStore())
        sender.trusted = true
        receiver.granted = true
        let route = CableRoute.loopback(UInt16.random(in: 46800...48999))
        receiver.pair(.receiver, route: route, invite: invitation)
        wait(receiver.scene == .showing)
        sender.pair(.sender, route: route, invite: invitation, remember: true)
        wait(sender.scene == .waiting && receiver.scene == .consent)
        receiver.act(.allowRemember)
        wait(sender.scene == .live && receiver.scene == .live)
        let link = sender.links[0], sink = receiver.desktop!
        precondition(sender.backgroundEnabled && sender.savedRole == .sender)
        for attempt in 0..<4 {
            sender.active = attempt == 0 || attempt == 2
            if sender.active { sender.regainedFocus() } else { sender.lostFocus() }
            precondition(link.control.canEnter() && !link.control.engaged)
            link.control.testEngaged = true
            let n = sink.testReceived.count
            link.session.send(.desktop(.move(72, 85)))
            link.session.send(.desktop(.button(0, true, 1)))
            link.session.send(.desktop(.modifiers(1)))
            link.session.send(.desktop(.key(0, true, false, 1)))
            wait(sink.remote && sink.testReceived.count == n + 4)
            switch attempt {
            case 0, 1: sender.type("", key: 53)  // App-directed Esc, foreground or hidden
            case 2: sender.cancelOperation(nil)  // AppKit command dispatch
            default:
                // A global Esc with a different app in front takes the tap path.
                precondition(DesktopHandoff.route(.keyDown, code: 53, flags: .maskShift,
                                                   secure: false) == .returnLocal)
                link.control.returnLocal()
            }
            precondition(sender.scene == .live && !sender.paused && !link.control.engaged)
            // Duplicate delivery and keyboard repeat after release must be inert.
            sender.active = true
            sender.type("", key: 53)
            sender.type("", repeatKey: true, key: 53)
            precondition(sender.scene == .live && !sender.paused && sender.links.first === link)
            wait(!sink.remote && sink.testReceived.count == n + 7)
            precondition(!link.control.engaged && link.control.canEnter())
            precondition(receiver.desktop === sink && !receiver.paused)
            precondition(sink.testReceived.suffix(3).map(\.type) == [.keyUp, .leftMouseUp, .flagsChanged])
            precondition(sink.testReceived.last?.flags == [])
        }
        sender.act(.stop)
        wait(receiver.scene == .home)
        precondition(sender.paused && sender.links.isEmpty)
        print("PASS: desktop Esc preserves the paired session, releases held input and allows re-entry")
    }

    // Real loopback sessions and AppKit entry points. No global registration
    // or OS event posting. The two dispatches are distinct from a Carbon hit.
    static func desktopEmergency() {
        func wait(_ ok: @autoclosure () -> Bool, line: UInt = #line) {
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !ok() {
                if ProcessInfo.processInfo.systemUptime >= deadline { fail("desktop emergency line \(line)") }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.003))
            }
        }
        let flags: NSEvent.ModifierFlags = [.command, .control, .option]
        let period = UInt16(kVK_ANSI_Period)
        let suite = "local.twindesk.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "senderBackgroundEnabled")
        let frame = NSRect(origin: .zero, size: Desk.size)
        // Avoid choosing a client's ephemeral TCP port as the next listener.
        // Each receiver needs the same unused local port for discovery and TLS.
        var used = Set<UInt16>()
        func newCable() -> CableRoute {
            func available(_ port: UInt16, type: Int32) -> Bool {
                let fd = socket(AF_INET, type, 0)
                precondition(fd >= 0)
                defer { close(fd) }
                var endpoint = sockaddr_in()
                endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                endpoint.sin_family = sa_family_t(AF_INET)
                endpoint.sin_addr.s_addr = inet_addr("127.0.0.1")
                endpoint.sin_port = port.bigEndian
                return withUnsafePointer(to: &endpoint) { address in
                    address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                    }
                }
            }
            for _ in 0..<32 {
                let port = UInt16.random(in: 22400...26499)
                if used.insert(port).inserted && available(port, type: SOCK_STREAM) && available(port, type: SOCK_DGRAM) {
                    return CableRoute.loopback(port)
                }
            }
            fail("no available local test port")
        }
        let deliveries: [(M240Metrics.EmergencySource, Bool)] =
            [(.directed, false), (.directed, true), (.carbon, false), (.carbon, true), (.capture, true)]
        for (source, engaged) in deliveries {
            let metrics = M240Metrics()
            M240Controller.shared.metrics = metrics
            defer { M240Controller.shared.metrics = nil }
            let sender = TestDesk(frame: frame, defaults: defaults, peerStore: PeerStore())
            let tray = DeskMenu(desk: sender)
            sender.trusted = true
            let peers = [TestDesk(frame: frame, defaults: defaults, peerStore: PeerStore()),
                         TestDesk(frame: frame, defaults: defaults, peerStore: PeerStore())]
            for (i, peer) in peers.enumerated() {
                if i > 0 { sender.act(.add) }
                peer.granted = true
                let route = newCable(), invite = Invitation()
                peer.pair(.receiver, route: route, invite: invite)
                wait(peer.scene == .showing)
                sender.pair(.sender, route: route, invite: invite, remember: true)
                wait(sender.scene == .waiting && peer.scene == .consent)
                peer.act(.allowRemember)
                wait(sender.links.count == i + 1 && peer.scene == .live)
            }
            let target = sender.links[1], sink = peers[1].desktop!
            if engaged {
                target.control.testEngaged = true
                target.session.send(.desktop(.move(20, 30)))
                target.session.send(.desktop(.button(0, true, 1)))
                target.session.send(.desktop(.modifiers(1)))
                wait(sink.remote && sink.testReceived.count == 3)
            }
            sender.active = false
            sender.type(".", flags: flags, key: period)
            sender.active = true
            sender.type(".", flags: [.command, .option], key: period)
            sender.type(".", flags: flags.union(.shift), key: period)
            sender.type(".", flags: flags, key: UInt16(kVK_ANSI_Comma))
            sender.type(".", flags: flags, repeatKey: true, key: period)
            precondition(sender.links.count == 2 && !sender.paused && target.control.engaged == engaged)
            // Simulate the Carbon callback's decoded identifier, never
            // register a real shortcut or post an event to another app.
            let id = EventHotKeyID(signature: 0x5457444b, id: 2)
            precondition(!tray.hasShortcut)
            precondition(tray.handleShortcut(EventHotKeyID(signature: 0, id: 2)) == OSStatus(eventNotHandledErr))
            precondition(tray.handleShortcut(EventHotKeyID(signature: id.signature, id: 1)) == OSStatus(eventNotHandledErr))
            switch source {
            case .directed where engaged:
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union(.capsLock),
                    timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: ".",
                    isARepeat: false, keyCode: period)!
                precondition(sender.performKeyEquivalent(with: event))
            case .directed:
                sender.type(".", flags: flags, key: period)
            case .carbon:
                sender.active = false
                precondition(tray.handleShortcut(id) == noErr)
                if engaged {
                    sender.end(pauseReconnect: false) // Link lost before the queued Carbon action.
                    precondition(!sender.paused)
                }
                wait(sender.paused)
            case .capture:
                sender.active = false
                target.control.disconnectAll?()
            }
            if !sender.paused || !sender.links.isEmpty { fail("emergency did not stop both links") }
            precondition(tray.handleShortcut(id) == noErr) // Duplicate delivery after shutdown.
            wait(peers.allSatisfy { $0.scene == .home })
            sender.active = true
            precondition(metrics.emergencies == [source: 1])
            precondition(!target.control.engaged && sender.scene == .home && sender.devices.count == 2)
            if engaged {
                precondition(sink.testReceived.suffix(2).map(\.type) == [.leftMouseUp, .flagsChanged])
                precondition(sink.testReceived.last?.flags == [])
            }
            sender.type(".", flags: flags, key: period)
            precondition(sender.paused)
            sender.act(.resume)
            sender.type(".", flags: flags, key: period)
            precondition(!sender.paused)
        }
        print("PASS: directed keyDown, key equivalent, simulated Carbon ID and capture each stop both links once")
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
        desk.answer(false)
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
        precondition(desk.backgroundTitle == "后台与快捷键 · 待授权")
        precondition(desk.prompt != nil && !desk.settingsOpened)
        desk.answer(false)
        precondition(sender(trusted: true).prompt == nil) // Respect the foreground-only choice.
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
        precondition(desk.prompt != nil && !desk.backgroundEnabled)
        desk.answer(false)
        precondition(!desk.backgroundEnabled)
        precondition(desk.backgroundTitle == "后台与快捷键 · 待确认")
        // If AppKit's key-window callback precedes activation, a direct
        // retry must still work. A delayed grant must not enable input.
        desk.trusted = false
        desk.act(.background)
        desk.answer(true)
        desk.active = false
        desk.lostFocus()
        desk.regainedFocus()
        desk.active = true
        desk.act(.background)
        precondition(desk.prompt != nil && !desk.backgroundEnabled)
        desk.answer(true)
        desk.lostFocus()
        desk.regainedFocus()
        precondition(desk.backgroundTitle == "后台与快捷键 · 待授权" && !desk.issue.isEmpty)
        desk.trusted = true
        desk.refreshControls(permissionOnly: true)
        precondition(desk.backgroundTitle == "后台与快捷键 · 待确认" && desk.issue.isEmpty)
        precondition(!desk.backgroundEnabled && desk.prompt == nil && desk.code == Array("1".utf8))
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
                    watcherTest()
                }
            }
        }
    }
    static func watcherTest() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let screen = CaptureScreen(id: 1, frame: bounds, bounds: bounds)
        var samples = 0
        var watcher: DesktopEdgeWatcher?
        let ran = DispatchSemaphore(value: 0)
        watcher = DesktopEdgeWatcher(side: .right, screens: [screen], sample: {
            precondition(!Thread.isMainThread)
            samples += 1
            if samples == 6 { ran.signal() }
            return (CGPoint(x: samples == 1 ? 1200 : 1439, y: 455), 0)
        }, reached: { current, result in
            precondition(Thread.isMainThread && watcher === current && result == screen)
            current.stop()
            watcher = nil
            print("PASS: background edge queue keeps sampling while main thread is busy")
            backgroundPair()
        })
        precondition(ran.wait(timeout: .now() + 2) == .success)
    }
    static func backgroundPair() {
        let suite = "local.twindesk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let storeA = MemoryStore(), storeB = MemoryStore()
        let frame = NSRect(origin:.zero, size:Desk.size)
        let sender = TestDesk(frame: frame, defaults:defaults, peerStore:storeA)
        let receiver = TestDesk(frame: frame, defaults:defaults, peerStore:storeB)
        let usb = CableRoute.loopback(UInt16.random(in:41000...41799))
        sender.trusted = true
        sender.act(.join)
        sender.answer(true)
        receiver.granted = true
        receiver.pair(.receiver, route:usb, invite:invitation)
        until({ receiver.scene == .showing }) {
            sender.pair(.sender, route:usb, invite:invitation, remember:true)
            sender.active = false
            sender.lostFocus()
            precondition(sender.scene == .dialing && sender.backgroundEnabled)
            until({ sender.scene == .waiting && receiver.scene == .consent }) {
                sender.lostFocus()
                precondition(sender.scene == .waiting && sender.desktop == nil)
                precondition(storeA.record == nil && storeB.record == nil)
                receiver.act(.allowRemember)
                until({ sender.desktop != nil && receiver.desktop != nil }) {
                    precondition(storeA.record?.role == .sender && storeB.record?.role == .receiver)
                    precondition(storeA.record?.secret == storeB.record?.secret)
                    precondition(sender.shouldHideAfterPairing && receiver.shouldHideAfterPairing)
                    for _ in 0..<100 {
                        for desk in [sender, receiver] {
                            desk.active = false
                            desk.desktop?.resignFocus()
                            desk.lostFocus()
                            desk.active = true
                            desk.regainedFocus()
                            precondition(desk.desktop != nil && desk.scene == .live)
                        }
                    }
                    sender.act(.background)
                    precondition(!sender.shouldHideAfterPairing && receiver.shouldHideAfterPairing)
                    sender.end()
                    until({ receiver.scene == .home }) {
                        print("PASS: opted-in A can go to background while waiting for B, both sessions survive 100 focus changes")
                        precondition(sender.paused && !receiver.paused)
                        sender.tryReconnect(usb)
                        precondition(sender.paused && sender.scene == .home)
                        sender.detachedUSB()
                        precondition(!sender.paused)
                        let previousLoads = (storeA.loads, storeB.loads)
                        let restoredA = TestDesk(frame:frame, defaults:defaults, peerStore:storeA)
                        let restoredB = TestDesk(frame:frame, defaults:defaults, peerStore:storeB)
                        restoredA.trusted = true
                        restoredA.restorePairing()
                        restoredB.restorePairing()
                        let fresh = CableRoute.loopback(UInt16.random(in:44000...45999))
                        restoredA.active = false
                        restoredB.active = false
                        restoredB.suspend()
                        restoredB.tryReconnect(fresh)
                        restoredB.resumeAfterWake()
                        restoredB.tryReconnect(fresh)
                        precondition(restoredB.issue.contains("辅助功能"))
                        restoredB.granted = true
                        restoredB.tryReconnect(fresh)
                        restoredA.tryReconnect(fresh)
                        until({ restoredA.desktop != nil && restoredB.desktop != nil }) {
                            precondition(storeA.loads == previousLoads.0 + 1 && storeB.loads == previousLoads.1 + 1)
                            restoredB.end()
                            precondition(restoredB.paused)
                            restoredB.active = true
                            restoredB.act(.forget)
                            precondition(storeB.record == nil && restoredB.savedRole == nil && !restoredB.canForget)
                            until({ restoredA.scene == .home }) {
                                defaults.removePersistentDomain(forName:suite)
                                print("PASS: saved desktop reconnects in background after restart with permission, pause and forget")
                                windowTest()
                            }
                        }
                    }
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

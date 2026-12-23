// Three actual app controllers and two independent local connections.
// No activation, posting, event taps, real USB or login Keychain access.
#if !LAB_TESTING
#error("This suite requires the isolated LAB_TESTING backend.")
#endif
import AppKit

final class SimulatedDesk: Desk {
    var active = true
    var permission = true
    var secure = false
    var prompt: ((Bool) -> Void)?
    override var secureInput: Bool { secure }
    override func confirmBackground(trusted: Bool, reply: @escaping (Bool) -> Void) { prompt = reply }
    override var foreground: Bool { active }
    override var backgroundPermission: Bool { permission }
    override var hasPermission: Bool { permission }
    override var mainDisplay: ReceiverDisplay {
        ReceiverDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), rotation: 0)
    }
}

final class Machine {
    let suite = "local.twindesk.tests." + UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: suite)!
    let store = PeerStore()
    func launch() -> SimulatedDesk {
        defaults.set(true, forKey: "senderBackgroundEnabled")
        let view = SimulatedDesk(frame: NSRect(origin: .zero, size: Desk.size), defaults: defaults, peerStore: store)
        view.restorePairing()
        return view
    }
    deinit { defaults.removePersistentDomain(forName: suite) }
}

@main
struct Fleet {
    static func verify(_ ok: @autoclosure () -> Bool, line: UInt = #line) {
        guard ok() else { print("FAIL: fleet invariant line \(line)"); exit(1) }
    }
    static func wait(_ ok: @autoclosure () -> Bool, line: UInt = #line) {
        let limit = ProcessInfo.processInfo.systemUptime + 10
        while !ok() {
            verify(ProcessInfo.processInfo.systemUptime < limit, line: line)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.003))
        }
    }
    static func layout(_ v: SimulatedDesk, _ name: String) throws {
        let buttons = v.buttons
        for (index, b) in buttons.enumerated() {
            verify(v.bounds.contains(b.rect))
            verify(!buttons.prefix(index).contains { $0.rect.intersects(b.rect) })
        }
        // Optional rendered acceptance examples never include the pairing code.
        guard let path = ProcessInfo.processInfo.environment["LAB_FLEET_PREVIEWS"],
              v.code.isEmpty, !name.isEmpty else { return }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 570, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
        context.cgContext.translateBy(x: 0, y: 570)
        context.cgContext.scaleBy(x: 1, y: -1)
        v.draw(v.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let url = URL(fileURLWithPath: path).appendingPathComponent(name + ".png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
    static func pair(_ a: SimulatedDesk, _ b: SimulatedDesk, _ route: CableRoute) {
        let invite = Invitation()
        let expected = a.links.count + 1
        b.pair(.receiver, route: route, invite: invite)
        wait(b.scene == .showing)
        a.pair(.sender, route: route, invite: invite, remember: true)
        wait(b.scene == .consent && a.scene == .waiting)
        if expected == 1 { try! layout(b, "remember") }
        b.act(.allowRemember)
        wait(b.links.count == 1 && a.links.count == expected && a.scene == .live)
        verify(a.backgroundEnabled && a.devices.count == expected && b.devices.count == 1)
    }

    static func records() throws {
        let m = Machine()
        m.defaults.set(true, forKey: "usbRememberedPeer")
        m.defaults.set("left", forKey: "desktopSide")
        let peers = (0..<32).map { i in
            RememberedPeer(role: i == 31 ? .receiver : .sender, secret: Data(repeating: UInt8(i), count: 32))!
        }
        try m.store.save(peers[0])
        let book = DeviceBook(store: m.store, defaults: m.defaults)
        try book.restore()
        verify(book.cards.first?.side == .left)
        verify(book.rename(peers[0].id, to: "办公室"))
        for peer in peers.dropFirst() { try book.save(peer, side: .right) }
        verify(book.cards.count == 32 && Set(book.cards.map(\.name)).count == 32)
        for bad in [" ", "办公室", "a\nb", String(repeating: "名", count: 21)] {
            verify(!book.rename(peers[1].id, to: bad))
        }
        verify(book.rename(peers[1].id, to: "Family Mac"))
        verify(!book.rename(peers[2].id, to: "family mac"))
        let view = m.launch()
        verify(view.savedRole == .receiver)
        view.act(.manage)
        view.act(.switchRole)
        verify(view.savedRole == .sender)
        for page in 0..<8 {
            verify(view.devicePage == page && view.pageCards.count == 4)
            try layout(view, page == 0 ? "records" : "")
            view.act(.page(1))
        }
        verify(view.devicePage == 7)
        let original = m.store.testValue
        m.store.testValue = Data([0])
        view.forgetDevice(peers[0].id)
        verify(view.devices.count == 32 && !view.issue.isEmpty && m.store.testValue == Data([0]))
        m.store.testValue = original
        for peer in peers.prefix(4) { view.forgetDevice(peer.id) }
        verify(view.devices.count == 28 && view.devicePage == 6)
        verify(m.launch().devices.count == 28)
        print("PASS: legacy placement, names, roles, 32 records, pagination and failed Keychain edit")
    }

    static func recovery() {
        var retry = ReconnectSchedule()
        var now = 0.0
        for delay in [2.0, 4, 8, 16, 30, 30] {
            retry.failed("a", now: now)
            verify(retry.ready("b", now: now))
            verify(!retry.ready("a", now: now + delay - 0.1))
            now += delay
            verify(retry.ready("a", now: now))
        }
        retry.failed("a", now: now)
        retry.failed("b", now: now, wasLive: true)
        retry.retain(["b"])
        verify(retry.ready("a", now: now) && !retry.ready("b", now: now))
        verify(retry.ready("b", now: now + 1))

        let ma = Machine(), mb = Machine()
        let a = ma.launch(), b = mb.launch()
        let route = CableRoute.loopback(UInt16.random(in: 33700...38000))
        a.act(.join)
        pair(a, b, route)
        a.act(.background)
        a.act(.background)
        verify(a.prompt != nil && a.links[0].control.configuring)
        b.end()
        wait(a.scene == .home)
        a.prompt?(true)
        a.act(.join)
        verify(a.scene == .enter && !a.backgroundEnabled)
        a.end()
        verify(b.paused)
        b.pair(.receiver, route: .loopback(UInt16.random(in: 29500...31300)), invite: Invitation())
        wait(b.scene == .showing)
        b.suspend()
        b.resumeAfterWake()
        verify(b.scene == .home && b.paused)
        print("PASS: a cancelled manual pairing and sleep cannot silently resume paused USB control")
        b.resumeAutomatic()
        b.secure = true
        let fresh = CableRoute.loopback(UInt16.random(in: 38001...39999))
        b.tryReconnect(fresh)
        a.tryReconnect(fresh)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        verify(a.links.isEmpty && b.links.isEmpty)
        b.secure = false
        b.tryReconnect(fresh)
        wait(a.links.count == 1 && b.links.count == 1)
        a.end()
        wait(b.scene == .home)
        print("PASS: bounded per-cable retries, disconnect during authorization sheet, secure-input reconnect guard")
    }

    static func main() throws {
        try records()
        recovery()
        let machines = [Machine(), Machine(), Machine()]
        var a = machines[0].launch(), b = machines[1].launch(), c = machines[2].launch()
        let port = UInt16.random(in: 40100...46300)
        func cable(_ n: UInt16) -> CableRoute { .loopback(port + n) }
        try layout(a, "home")
        a.act(.join)
        try layout(a, "pairing")
        pair(a, b, cable(0))
        try layout(a, "single")
        try layout(b, "receiver")
        let bID = a.links[0].id!
        a.act(.add)
        verify(a.links[0].control.configuring && !a.links[0].control.canEnter())
        a.act(.place(.right))
        verify(a.desktopSide == .left && !a.issue.isEmpty)
        a.act(.stop)
        verify(a.scene == .live && a.links.count == 1 && a.links[0].control.canEnter())
        a.act(.add)
        try layout(a, "add")
        pair(a, c, cable(1))
        let cID = a.links[1].id!
        verify(a.links.map(\.side) == [.right, .left] && !a.confirmPlacement && bID != cID)
        a.act(.swap)
        verify(a.links.map(\.side) == [.left, .right])
        try layout(a, "triple")
        a.act(.manage)
        try layout(a, "devices")
        a.menuTracking = true
        a.act(.manage)
        verify(a.links.allSatisfy { $0.control.configuring && !$0.control.canEnter() })
        a.menuTracking = false
        verify(a.links.allSatisfy { !$0.control.configuring && $0.control.canEnter() })
        print("PASS: enroll second receiver, cancel without losing first, exchange sides and suspend in menus")

        let count = ["quick": 20, "standard": 200, "endurance": 1000][CommandLine.arguments.last!] ?? 20
        let sinks = [b.desktop!, c.desktop!]
        #if !LEGACY_FLEET
        // Exercise cursor ownership through both real loopback sessions.
        // Only the system hide/show calls and the screen samples are fakes.
        var visible = [true, true, true]  // A, B, C
        let lock = DesktopPointerLock(setHidden: { visible[0] = !$0; return true },
            associate: { _ in true }, warp: { _ in true },
            schedule: { _, _ in fatalError("unexpected sender restore retry") })
        for (index, receiver) in sinks.enumerated() {
            let cursor = DesktopReceiverCursor(sample: { [weak receiver] in
                let point = receiver?.testReceived.last(where: { $0.type == .mouseMoved })?.location ?? .zero
                return .init(point: point, activity: 0)
            }, quartz: { visible[index + 1] = !$0; return true },
               untilMoved: { _ in fatalError("unexpected fallback") })
            receiver.testReceiverCursor = cursor
            for _ in 0..<20 { cursor.tick() }
        }
        verify(visible == [true, false, false])
        #endif
        for i in 0..<count {
            let index = i % 2
            let selected = a.links[index], other = a.links[1 - index]
            let current = sinks[index], idle = sinks[1 - index]
            let previous = current.testReceived.count, idleCount = idle.testReceived.count
            selected.control.testEngaged = true
            verify(!other.control.canEnter() && selected.control.canEnter())
            let frames: [Frame] = [.desktop(.move(UInt16(i % 900), 30)), .desktop(.modifiers(8)),
                                    .desktop(.key(8, true, false, 8)), .desktop(.key(8, false, false, 8)),
                                    .desktop(.modifiers(0)), .leave]
            #if LEGACY_FLEET
            for frame in frames { selected.session.send(frame) }
            #else
            verify(lock.acquireForTransfer(foreground: true))
            selected.session.send(frames[0])
            wait(current.remote)
            verify(visible == [false, index == 0, index == 1])
            for frame in frames.dropFirst() { selected.session.send(frame) }
            verify(lock.release(to: .zero))
            #endif
            wait(current.testReceived.count >= previous + 5 && !current.remote)
            #if !LEGACY_FLEET
            current.testReceiverCursor?.tick()
            verify(visible == [true, false, false])
            #endif
            verify(current.testReceived.count == previous + 5)
            verify(current.testReceived[previous].location.x == CGFloat(i % 900))
            verify(current.testReceived[previous + 2].flags.contains(.maskCommand))
            verify(idle.testReceived.count == idleCount && !idle.remote)
            selected.control.testEngaged = false
            verify(other.control.canEnter())
        }
        print("PASS: exclusive pointer entry and alternating shortcuts through two TLS links to memory sinks")
        print("METRIC fleet_switches \(count) switches")
        a.end()
        wait(b.scene == .home && c.scene == .home)
        #if !LEGACY_FLEET
        verify(visible == [true, true, true])
        print("PASS: only the destination has a visible pointer after each A/B/C handoff, disconnect shows all three")
        #endif
        verify(a.paused)
        a = machines[0].launch()
        b = machines[1].launch()
        c = machines[2].launch()
        b.tryReconnect(cable(3))
        c.tryReconnect(cable(2))
        a.tryReconnect(cable(2))
        a.tryReconnect(cable(3))
        wait(a.links.count == 2 && b.desktop != nil && c.desktop != nil)
        verify(a.links.first { $0.id == bID }?.side == .left)
        verify(a.links.first { $0.id == cID }?.side == .right)
        verify(!a.confirmPlacement)
        let held = b.desktop!
        let target = a.links.first { $0.id == bID }!
        target.session.send(.desktop(.move(31, 46)))
        target.session.send(.desktop(.button(0, true, 1)))
        target.session.send(.desktop(.modifiers(8)))
        target.session.send(.desktop(.key(8, true, false, 8)))
        wait(held.testReceived.count == 4)
        b.end()
        wait(a.links.count == 1)
        verify(a.links[0].id == cID && a.links[0].control.canEnter())
        verify(held.testReceived.suffix(3).map(\.type) == [.keyUp, .leftMouseUp, .flagsChanged])
        verify(held.testReceived.last?.flags == [])
        a.links[0].session.send(.desktop(.move(12, 34)))
        wait(c.desktop?.testReceived.count == 1)
        a.links[0].session.send(.leave)
        wait(c.desktop?.remote == false)
        print("PASS: reordered cables, single drop with held inputs and uninterrupted remaining session")
        a.end()
        wait(c.scene == .home)
        a.act(.manage)
        a.act(.moveDevice(cID))
        a.act(.manage)
        a.resumeAutomatic()
        b.resumeAutomatic()
        c.resumeAutomatic()
        b.tryReconnect(cable(4))
        c.tryReconnect(cable(5))
        a.tryReconnect(cable(4))
        a.tryReconnect(cable(5))
        wait(a.links.count == 2 && b.links.count == 1 && c.links.count == 1)
        verify(a.confirmPlacement && a.links.allSatisfy { !$0.control.canEnter() })
        try layout(a, "conflict")
        let first = a.links[0].id == bID ? b : c
        first.end()
        wait(a.links.count == 1)
        verify(!a.confirmPlacement && a.links[0].side == .left && a.links[0].control.canEnter())
        first.resumeAutomatic()
        first.tryReconnect(cable(6))
        a.tryReconnect(cable(6))
        wait(a.links.count == 2)
        verify(a.confirmPlacement && a.links.allSatisfy { !$0.control.canEnter() })
        print("PASS: dropping the first peer before layout approval restores the surviving saved side")
        a.act(.confirmPlacement)
        verify(!a.confirmPlacement && a.links.allSatisfy { $0.control.canEnter() })
        verify(Set(a.devices.map(\.side)).count == 2)
        let before = c.desktop!
        let controlled = a.links.first { $0.id == cID }!
        controlled.session.send(.desktop(.move(5, 19)))
        controlled.session.send(.desktop(.button(0, true, 1)))
        wait(before.testReceived.count == 2)
        c.act(.manage)
        wait(c.managing && c.links.isEmpty && a.links.count == 1)
        verify(before.testReceived.map(\.type) == [.mouseMoved, .leftMouseDown, .leftMouseUp])
        verify(a.links[0].id == bID && a.links[0].control.canEnter())
        c.act(.manage)
        c.tryReconnect(cable(7))
        a.tryReconnect(cable(7))
        wait(a.links.count == 2 && c.links.count == 1)
        let idle = c.desktop!
        c.act(.manage)
        a.links.first { $0.id == cID }!.session.send(.desktop(.move(3, 5)))
        wait(c.links.isEmpty && a.links.count == 1)
        verify(idle.testReceived.isEmpty)
        c.act(.manage)
        c.tryReconnect(cable(8))
        a.tryReconnect(cable(8))
        wait(a.links.count == 2 && c.links.count == 1)
        print("PASS: remote input cannot operate receiver settings, releases held buttons, keeps other link")
        a.act(.manage)
        a.forgetDevice(cID)
        wait(c.scene == .home)
        verify(a.links.count == 1 && a.devices.count == 1 && a.links[0].id == bID)
        a.act(.manage)
        a.links[0].control.disconnectAll?()
        wait(b.scene == .home)
        verify(a.links.isEmpty && a.paused)
        verify(machines[0].launch().devices.map(\.id) == [bID])
        print("PASS: conflicting saved sides require approval, forget one record, emergency disconnect")
    }
}

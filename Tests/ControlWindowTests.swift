import AppKit

private final class PairingDesk: Desk {
    override var foreground: Bool { true }
    override var backgroundPermission: Bool { true }
    override func confirmBackground(trusted: Bool, reply: @escaping (Bool) -> Void) {
        precondition(trusted)
        promptCount += 1
        reply(promptCount > 1)
    }
    var promptCount = 0
    var shown = 0
    override var hasPermission: Bool { true }
    override func showWindow() { shown += 1 }
}

// Opt-in WindowServer integration test. Never activate the app, detach,
// hide or move the real cursor, install monitors, or synthesize events.
@main
struct ControlWindowTests {
    static func main() {
        testReceiverCursor()
        if CommandLine.arguments.contains("--receiver-cursor-only") { return }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        testPlacementButtons()
        testMenu()
        if CommandLine.arguments.contains("--controls-only") { return }
        // A locked session cannot target our transparent foreground window.
        // In strict mode report the unmet precondition, never claim a hit.
        let info = CGSessionCopyCurrentDictionary() as? [String: Any]
        if info?["CGSSessionScreenIsLocked"] as? Bool == true {
            let strict = !CommandLine.arguments.contains("--allow-locked-skip")
            print((strict ? "FAIL: " : "SKIP: ") + "WindowServer hit test requires an unlocked screen")
            if strict { exit(1) }
            return
        }
        guard let screen = NSScreen.screens.first else { fatalError("No display") }
        let frame = screen.frame
        let display = CaptureScreen(id: CGMainDisplayID(), frame: frame, bounds: CGDisplayBounds(CGMainDisplayID()))
        for x in [frame.minX, frame.maxX - 1, frame.midX] {
            let point = NSPoint(x: x, y: frame.midY)
            let control = ControlWindow(screen: display, at: point)
            precondition(control.backgroundColor.alphaComponent == 0 && !control.hasShadow)
            precondition(control.contentView?.subviews.isEmpty == true && control.frame.width <= 16 && control.frame.height <= 16)
            precondition(control.canBecomeKey && !control.ignoresMouseEvents)
            control.orderFrontRegardless()
            control.display()
            // WindowServer updates its hit regions asynchronously. Use the
            // same polling interval and deadline as foreground activation.
            func expectHit(_ expected: Bool) {
                let deadline = ProcessInfo.processInfo.systemUptime + 1.5
                repeat {
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
                    if control.receivesMouse(at: point) == expected { return }
                } while ProcessInfo.processInfo.systemUptime < deadline
                preconditionFailure("Expected hit \(expected) at \(point) for \(control.frame)")
            }
            expectHit(true)
            control.ignoresMouseEvents = true
            expectHit(false)
            control.orderOut(nil)
        }
        print("PASS: transparent pointer window receives hits at left, right and manual entry, no shade or badge")
        testBackgroundPanel(display, visible: screen.visibleFrame)
    }

    // In-memory receiver only, including the event sink and hardware counter.
    // Drive the timer manually so delayed posts and cancellation are deterministic.
    private static func testReceiverCursor() {
        func receiver() -> DesktopControl {
            let session = Session(route: .loopback(47113), role: .receiver, mode: .desktop)
            return DesktopControl(session: session, side: .left, backgroundEnabled: false)
        }
        let b = receiver()
        let c = receiver()
        var point = CGPoint(x: 10, y: 15)
        var activity: UInt32 = 0
        var calls = [String]()
        var canHide = true
        let cursor = DesktopReceiverCursor(sample: {
            .init(point: point, activity: activity)
        }, quartz: { [weak b] hidden in
            calls.append((hidden ? "hide" : "show") + String(b?.testReceived.count ?? 0))
            return !hidden || canHide
        }, untilMoved: { calls.append($0 ? "auto" : "cancel") })
        var cHidden = false
        let other = DesktopReceiverCursor(sample: {
            .init(point: .zero, activity: 0)
        }, quartz: { cHidden = $0; return true }, untilMoved: { _ in preconditionFailure() })
        b.testReceiverCursor = cursor
        b.start()
        c.start()
        c.testReceiverCursor = other
        for _ in 0..<20 { cursor.tick(); other.tick() }
        precondition(calls == ["hide0"] && cHidden)
        b.receive(.desktop(.move(40, 30)))
        precondition(calls == ["hide0", "show0"] && cHidden && b.remote)
        b.receive(.desktop(.button(0, true, 1)))
        b.receive(.leave)
        precondition(!b.remote && b.testReceived.last?.type == .leftMouseUp)
        cursor.tick() // The last remote position is still in flight.
        precondition(calls.count == 2)
        point = CGPoint(x: 40, y: 30)
        cursor.tick()
        precondition(calls.last == "hide3")
        activity += 1 // Physical motion can end up at the very same pixel.
        for _ in 0..<30 { cursor.tick() }
        precondition(calls == ["hide0", "show0", "hide3", "show3"] && cHidden)

        b.receive(.desktop(.move(41, 30)))
        b.receive(.leave)
        activity += 1
        point.x = 41
        cursor.tick()
        precondition(calls.count == 4) // The local user took over before the hide.
        b.receive(.desktop(.move(73, 30)))
        b.receive(.leave)
        for _ in 0..<12 { cursor.tick() }
        point.x = 73
        cursor.tick()
        precondition(calls.count == 4) // Never hide late at a stale destination.

        b.receive(.desktop(.move(75, 30)))
        b.receive(.leave)
        b.receive(.desktop(.move(73, 30)))
        cursor.tick()
        precondition(calls.count == 4 && b.remote)
        b.receive(.leave)
        precondition(calls.last == "hide7")
        cursor.tick()
        b.configuring = true
        precondition(calls.suffix(2) == ["hide7", "show7"] && !b.remote)
        b.configuring = false
        canHide = false
        b.receive(.desktop(.move(73, 30)))
        b.receive(.leave)
        cursor.tick()
        b.stop()
        b.stop()
        cursor.tick()
        precondition(calls.suffix(3) == ["hide8", "auto", "cancel"])
        c.stop()
        precondition(!cHidden)
        let before = calls
        cursor.connected()
        activity += 1
        for _ in 0..<20 { cursor.tick() }
        precondition(calls == before)
        let lost = receiver()
        var showAllowed = false
        var changes = [Bool]()
        let guarded = DesktopReceiverCursor(sample: { .init(point: .zero, activity: 0) },
            quartz: { changes.append($0); return $0 || showAllowed },
            untilMoved: { _ in preconditionFailure() })
        lost.testReceiverCursor = guarded
        lost.start()
        for _ in 0..<15 { guarded.tick() }
        lost.receive(.desktop(.move(2, 3)))
        precondition(!lost.remote && lost.testReceived.isEmpty && changes.first == true)
        showAllowed = true
        precondition(guarded.restore() && changes.last == false)
        let restored = changes
        lost.stop()
        guarded.tick()
        precondition(changes == restored)
        print("PASS: idle B and C, delayed final move, local takeover, rapid re-entry, menu, fallback and disconnect")
    }

    // Use real WindowServer hit-testing, but substitute the cursor image
    // and position. The test process must never affect the physical mouse.
    static func testBackgroundPanel(_ screen: CaptureScreen, visible: CGRect) {
        // Even a momentary activation would dim the selection in the front app.
        let center = NotificationCenter.default
        let observers = [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didBecomeMainNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                preconditionFailure("Unexpected focus change during background handoff")
            }
        }
        defer { observers.forEach { center.removeObserver($0) } }
        let image = NSBitmapImageRep(data: DesktopCursorPanel.blank.image.tiffRepresentation!)!
        precondition(image.hasAlpha && image.pixelsWide > 0 && image.pixelsHigh > 0)
        for x in 0..<image.pixelsWide {
            for y in 0..<image.pixelsHigh { precondition(image.colorAt(x: x, y: y)?.alphaComponent == 0) }
        }
        let frame = screen.frame
        for hidden in [false, true] {
            if hidden { NSApp.hide(nil) }
            for x in [frame.minX, frame.maxX - 1] {
                let entry = CGPoint(x: x, y: frame.midY)
                var position = CGPoint(x: x, y: screen.bounds.midY)
                var selected: NSCursor?
                let panel = DesktopCursorPanel(on: screen, visibleFrame: visible, at: entry,
                                               selectCursor: { selected = $0 })!
                let anchor = DesktopCursorAnchor(on: screen, read: { position }, warp: { target in
                    precondition(selected === DesktopCursorPanel.blank && target == panel.target)
                    position = target
                    return true
                })!
                let transfer = DesktopHandoff(cursor: anchor)
                precondition(!panel.canBecomeKey && !panel.canBecomeMain && !panel.canHide)
                precondition(!panel.isOpaque && !panel.hasShadow && panel.backgroundColor.alphaComponent == 0)
                precondition(visible.contains(panel.frame) && !panel.frame.contains(entry))
                precondition(panel.frame.width <= 256 && panel.frame.height <= 256)
                precondition(panel.styleMask.contains(.nonactivatingPanel) && panel.acceptsMouseMovedEvents)
                precondition(panel.frame.midX == floor(visible.midX) && panel.frame.midY == floor(visible.midY))
                precondition(panel.contentView?.trackingAreas.contains(where: {
                    $0.options.contains([.activeAlways, .mouseEnteredAndExited, .mouseMoved])
                }) == true)
                let wasHidden = NSApp.isHidden
                panel.present()
                let deadline = DesktopPendingMotion(now: ProcessInfo.processInfo.systemUptime).deadline
                while !panel.parked {
                    let now = ProcessInfo.processInfo.systemUptime
                    precondition(now < deadline)
                    let outcome = panel.update(now: now, park: transfer.parkCursor)
                    if outcome == .ready { precondition(panel.parked); break }
                    precondition(outcome == .waiting && position != panel.target && selected == nil)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
                }
                precondition(!NSApp.isActive && NSApp.isHidden == wasHidden && !panel.isKeyWindow && !panel.isMainWindow)
                precondition(position == panel.target && transfer.checkCursor())
                precondition(panel.update(now: ProcessInfo.processInfo.systemUptime + 0.25) { _ in fatalError("duplicate parking") } == .ready)
                var hides = [Bool]()
                panel.hideUntilMoved { hides.append($0) }
                selected = .arrow // another app reasserted its cursor without changing location
                panel.refreshCursor()
                precondition(selected === DesktopCursorPanel.blank && hides == [true, true])
                // Remove our own hit region to model a Space change. No
                // other app, actual input or desktop settings are touched.
                panel.ignoresMouseEvents = true
                let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
                while NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == panel.windowNumber {
                    precondition(ProcessInfo.processInfo.systemUptime < deadline)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
                }
                let lost = ProcessInfo.processInfo.systemUptime + 1
                precondition(panel.update(now: lost, park: transfer.parkCursor) == .unavailable)
                transfer.stop()
                panel.dismiss()
                panel.dismiss()
                precondition(!NSApp.isActive && NSApp.isHidden == wasHidden && NSApp.keyWindow == nil)
                panel.refreshCursor()
                precondition(hides.last == false && hides.filter { !$0 }.count == 1)
                precondition(!panel.isVisible && selected === NSCursor.arrow)
                precondition(!transfer.parkCursor(at: panel.target) && panel.update(now: ProcessInfo.processInfo.systemUptime, park: transfer.parkCursor) == .unavailable)
            }
        }
        print("PASS: transparent cursor, both edges, no activation, key or main window changes, restore on teardown")

        let origin = CGPoint(x: frame.minX, y: frame.midY)
        let initial = CGPoint(x: screen.bounds.minX, y: screen.bounds.midY)
        var pointer = initial
        var cursor: NSCursor?
        let anchor = DesktopCursorAnchor(on: screen, read: { pointer }, warp: { pointer = $0; return true })!
        let transfer = DesktopHandoff(cursor: anchor)
        let covered = DesktopCursorPanel(on: screen, visibleFrame: visible, at: origin, selectCursor: { cursor = $0 })!
        covered.ignoresMouseEvents = true
        covered.present()
        precondition(covered.update(now: 0, park: transfer.parkCursor) == .waiting)
        precondition(covered.update(now: 0.1, park: transfer.parkCursor) == .waiting)
        covered.dismiss()
        precondition(!covered.parked && cursor == nil && pointer == initial)
        pointer.x += 10
        precondition(transfer.checkCursor() && pointer == initial)
        transfer.stop()

        let refused = DesktopCursorPanel(on: screen, visibleFrame: visible, at: origin, selectCursor: { cursor = $0 })!
        refused.present()
        let until = ProcessInfo.processInfo.systemUptime + 1.5
        var outcome = DesktopCursorPanel.Update.waiting
        while outcome == .waiting {
            precondition(ProcessInfo.processInfo.systemUptime < until)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
            outcome = refused.update(now: ProcessInfo.processInfo.systemUptime, park: { _ in false })
        }
        precondition(outcome == .failed && cursor === NSCursor.arrow && !refused.parked)
        refused.dismiss()
        print("PASS: no parking under a covered panel, no forwarding on lost hits or failed parking")

        let external = CaptureScreen(id: 42, frame: CGRect(x: -1600, y: 500, width: 1600, height: 900),
                                    bounds: CGRect(x: -1600, y: -400, width: 1600, height: 900))
        let visibleArea = CGRect(x: -1510, y: 500, width: 1510, height: 860)
        let panel = DesktopCursorPanel(on: external, visibleFrame: visibleArea,
                                       at: CGPoint(x: -1600, y: 1400), selectCursor: { _ in })!
        precondition(visibleArea.contains(panel.frame) && panel.target == CGPoint(x: -755, y: 70))
        precondition(DesktopCursorPanel(on: external, visibleFrame: .zero, at: .zero) == nil)
        print("PASS: park inside the external display's usable area, away from Dock and hot corners")
    }

    static func testMenu() {
        let suite = "local.twindesk.tray.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "senderBackgroundEnabled")
        let rect = NSRect(origin: .zero, size: Desk.size)
        let a = PairingDesk(frame: rect, defaults: defaults)
        let b = PairingDesk(frame: rect, defaults: defaults)
        let tray = DeskMenu(desk: a)
        let menu = tray.menu
        tray.menuNeedsUpdate(menu)
        precondition(menu.indexOfItem(withTitle: "尚未连接") != -1 && !tray.available)
        func wait(_ check: @autoclosure () -> Bool) {
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while !check() {
                precondition(ProcessInfo.processInfo.systemUptime < deadline)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
        }
        let route = CableRoute.loopback(UInt16.random(in: 44000...48999))
        let invitation = Invitation()
        a.act(.join)
        b.pair(.receiver, route: route, invite: invitation)
        wait(b.scene == .showing)
        a.pair(.sender, route: route, invite: invitation, remember: true)
        wait(b.scene == .consent)
        b.act(.allowRemember)
        wait(a.links.count == 1 && b.links.count == 1)
        tray.menuNeedsUpdate(menu)
        tray.menuWillOpen(menu)
        precondition(!a.links[0].control.canEnter() && !tray.hasShortcut)
        a.readingHelp = true
        tray.menuDidClose(menu)
        precondition(a.links[0].control.configuring)
        a.readingHelp = false
        precondition(a.links[0].control.canEnter())
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "显示 TwinDesk"))
        precondition(a.shown == 1 && a.links.count == 1)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "管理已记住的设备…"))
        precondition(a.shown == 2 && a.managing && !a.links[0].control.canEnter())
        a.act(.manage)
        a.act(.background)
        precondition(!a.backgroundEnabled)
        tray.menuNeedsUpdate(menu)
        let enable = menu.indexOfItem(withTitle: "开启后台与快捷键…")
        precondition(enable >= 0 && menu.item(at: enable)?.isEnabled == true)
        menu.performActionForItem(at: enable)
        precondition(!a.backgroundEnabled && a.promptCount == 1 && a.shown == 3)
        menu.performActionForItem(at: enable)
        precondition(a.backgroundEnabled && a.promptCount == 2)
        menu.performActionForItem(at: enable) // A stale menu cannot turn it off.
        precondition(a.backgroundEnabled && a.promptCount == 2)
        tray.menuNeedsUpdate(menu)
        precondition(menu.indexOfItem(withTitle: "后台与快捷键已开启") != -1)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "断开所有连接"))
        wait(b.scene == .home)
        precondition(a.paused && a.links.isEmpty)
        tray.menuNeedsUpdate(menu)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "恢复自动连接"))
        precondition(!a.paused)
        print("PASS: actual DeskMenu opens window, pauses for settings, disconnects and resumes without global hotkeys")
    }

    // Use the native buttons in an unordered window, without USB or any peers.
    private static func testPlacementButtons() {
        let suite = "local.twindesk.placement.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let frame = NSRect(origin: .zero, size: Desk.size)
        let panel = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        let desk = PairingDesk(frame: frame, defaults: defaults)
        panel.contentView = desk
        func button(_ title: String) -> NSButton {
            desk.subviews.compactMap { $0 as? NSButton }.first { $0.title == title }!
        }
        button("在 A 端输入配对码").performClick(nil)
        precondition(desk.scene == .enter && button("B 在右侧").state == .on)
        button("B 在左侧").performClick(nil)
        precondition(desk.desktopSide == .left && button("B 在左侧").state == .on)
        precondition(button("B 在右侧").state == .off)
        precondition(desk.promptCount == 1 && !desk.backgroundEnabled)
        button("后台与快捷键 · 待确认").performClick(nil)
        precondition(desk.backgroundEnabled && desk.desktopSide == .left)
        desk.scene = .live
        button("后台与快捷键 · 已开启").performClick(nil)
        precondition(!desk.backgroundEnabled && button("B 在左侧").state == .on)
        button("B 在右侧").performClick(nil)
        precondition(desk.desktopSide == .right && button("B 在右侧").state == .on)
        precondition(button("B 在左侧").state == .off)
        print("PASS: native A placement and background buttons before and after pairing")
    }
}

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
        let bounds = screen.bounds
        let y = bounds.minY + (frame.maxY - visible.midY) * bounds.height / frame.height
        for hidden in [false, true] {
            if hidden { NSApp.hide(nil) }
            for x in [bounds.minX, bounds.maxX - 1] {
                let entry = CGPoint(x: x, y: y)
                let anchor = DesktopCursorAnchor(on: screen, read: { entry }, warp: { _ in
                    preconditionFailure("Window visibility must not reposition the cursor")
                })!
                let transfer = DesktopHandoff(cursor: anchor)
                var selected: NSCursor?
                let panel = DesktopCursorPanel(on: screen, at: anchor.point, selectCursor: { selected = $0 })!
                precondition(!panel.canBecomeKey && !panel.canBecomeMain && !panel.canHide)
                precondition(!panel.isOpaque && !panel.hasShadow && panel.backgroundColor.alphaComponent == 0)
                precondition(panel.styleMask.contains(.nonactivatingPanel) && panel.acceptsMouseMovedEvents)
                precondition(panel.contentView?.trackingAreas.contains(where: {
                    $0.options.contains([.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved])
                }) == true)
                let edgeX = x == bounds.minX ? frame.minX : frame.maxX - frame.width / bounds.width
                precondition(abs(panel.hitPoint.x - edgeX) < 0.001 && abs(panel.hitPoint.y - visible.midY) < 0.001)
                precondition(frame.contains(panel.frame) && panel.frame.contains(panel.hitPoint))
                precondition(panel.frame.width <= 128 && panel.frame.height <= 128)
                let wasHidden = NSApp.isHidden
                func expectOwnership(_ expected: Bool) {
                    let deadline = ProcessInfo.processInfo.systemUptime + 1.5
                    repeat {
                        RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
                        panel.update(now: ProcessInfo.processInfo.systemUptime)
                        precondition(!NSApp.isActive && NSApp.isHidden == wasHidden)
                        precondition(!panel.isKeyWindow && !panel.isMainWindow)
                        precondition(transfer.checkCursor() && anchor.point == entry)
                        let hit = NSWindow.windowNumber(at: panel.hitPoint, belowWindowWithWindowNumber: 0)
                        if (hit == panel.windowNumber) == expected && panel.ownsPoint == expected { return }
                    } while ProcessInfo.processInfo.systemUptime < deadline
                    preconditionFailure("Expected ownership \(expected) at original entry \(panel.hitPoint)")
                }

                // Initially covered, then visible, then covered again. Only
                // our test window's hit region changes, never the mouse.
                panel.ignoresMouseEvents = true
                panel.present()
                expectOwnership(false)
                precondition(selected == nil)
                panel.ignoresMouseEvents = false
                expectOwnership(true)
                precondition(selected === DesktopCursorPanel.blank)
                var hides = [Bool]()
                panel.hideUntilMoved { hides.append($0) }
                panel.hideUntilMoved { _ in preconditionFailure("Duplicate fallback") }
                selected = .arrow
                panel.refreshCursor()
                precondition(selected === DesktopCursorPanel.blank && hides == [true, true])

                panel.ignoresMouseEvents = true
                expectOwnership(false)
                selected = nil
                let before = hides.count
                panel.refreshCursor()
                precondition(selected == nil && hides.count == before + 1 && hides.last == true)
                panel.ignoresMouseEvents = false
                expectOwnership(true)
                precondition(selected === DesktopCursorPanel.blank && transfer.checkCursor())

                transfer.stop()
                panel.dismiss()
                precondition(selected === NSCursor.arrow && !panel.ownsPoint && !panel.isVisible)
                precondition(hides.last == false && hides.filter { !$0 }.count == 1)
                let restored = hides
                selected = nil
                panel.dismiss()
                panel.refreshCursor()
                panel.update(now: ProcessInfo.processInfo.systemUptime + 1)
                panel.hideUntilMoved { _ in preconditionFailure("Fallback after dismissal") }
                precondition(!NSApp.isActive && NSApp.isHidden == wasHidden && NSApp.keyWindow == nil)
                precondition(!transfer.checkCursor() && !panel.ownsPoint && selected == nil && hides == restored)
            }
        }
        print("PASS: both edge hits resume without activation or relocation, blank image and fallback restore once")

        // Global AppKit and Quartz origins differ. These synthetic displays
        // are never ordered on screen, including the one at double scale.
        let external = CaptureScreen(id: 42, frame: CGRect(x: -1600, y: 500, width: 1600, height: 900),
                                    bounds: CGRect(x: -1600, y: -400, width: 1600, height: 900))
        let scaled = CaptureScreen(id: 43, frame: CGRect(x: 1440, y: -500, width: 1280, height: 720),
                                  bounds: CGRect(x: 2880, y: 1360, width: 2560, height: 1440))
        for (display, entry, expected) in [
            (external, CGPoint(x: -1600, y: -399), CGPoint(x: -1600, y: 1399)),
            (external, CGPoint(x: -1, y: 499), CGPoint(x: -1, y: 501)),
            (scaled, CGPoint(x: 2880, y: 1361), CGPoint(x: 1440, y: 219.5)),
            (scaled, CGPoint(x: 5439, y: 2799), CGPoint(x: 2719.5, y: -499.5))
        ] {
            let panel = DesktopCursorPanel(on: display, at: entry, selectCursor: { _ in
                preconditionFailure("Offscreen cursor selection")
            })!
            precondition(panel.hitPoint == expected && panel.frame.contains(expected))
            precondition(display.frame.contains(panel.frame))
        }
        precondition(DesktopCursorPanel(on: external, at: .zero) == nil)
        print("PASS: exact original hit coordinates on negative-origin and differently scaled displays")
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

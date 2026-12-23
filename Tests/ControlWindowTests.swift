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

    // Use real WindowServer hit-testing, but substitute the cursor image
    // and position. The test process must never affect the physical mouse.
    static func testBackgroundPanel(_ screen: CaptureScreen, visible: CGRect) {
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
                precondition(panel.frame.width <= 48 && panel.frame.height <= 48)
                let wasHidden = NSApp.isHidden
                panel.present()
                let deadline = ProcessInfo.processInfo.systemUptime + 1.5
                while !panel.parked {
                    precondition(ProcessInfo.processInfo.systemUptime < deadline)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
                    precondition(panel.update(now: ProcessInfo.processInfo.systemUptime, park: transfer.parkCursor) == .ready)
                }
                precondition(!NSApp.isActive && NSApp.isHidden == wasHidden && !panel.isKeyWindow)
                precondition(position == panel.target && transfer.checkCursor())
                precondition(panel.update(now: ProcessInfo.processInfo.systemUptime + 0.25) { _ in fatalError("duplicate parking") } == .ready)
                selected = .arrow // another app reasserted its cursor without changing location
                panel.refreshCursor()
                precondition(selected === DesktopCursorPanel.blank)
                // Remove our own hit region to model a Space change. No
                // other app, actual input or desktop settings are touched.
                panel.ignoresMouseEvents = true
                let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
                while NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == panel.windowNumber {
                    precondition(ProcessInfo.processInfo.systemUptime < deadline)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
                }
                let lost = ProcessInfo.processInfo.systemUptime + 1
                precondition(panel.update(now: lost, park: transfer.parkCursor) == .ready)
                precondition(panel.update(now: lost + 2, park: transfer.parkCursor) == .unavailable)
                transfer.panelLost()
                panel.dismiss()
                precondition(transfer.checkCursor())
                transfer.stop()
                panel.refreshCursor()
                precondition(!panel.isVisible && selected === NSCursor.arrow)
                precondition(!transfer.parkCursor(at: panel.target) && panel.update(now: ProcessInfo.processInfo.systemUptime, park: transfer.parkCursor) == .unavailable)
            }
        }
        print("PASS: nonactivating cursor panel owns both park points before parking, restores on teardown")

        let origin = CGPoint(x: frame.minX, y: frame.midY)
        let initial = CGPoint(x: screen.bounds.minX, y: screen.bounds.midY)
        var pointer = initial
        var cursor: NSCursor?
        let anchor = DesktopCursorAnchor(on: screen, read: { pointer }, warp: { pointer = $0; return true })!
        let transfer = DesktopHandoff(cursor: anchor)
        let covered = DesktopCursorPanel(on: screen, visibleFrame: visible, at: origin, selectCursor: { cursor = $0 })!
        covered.ignoresMouseEvents = true
        covered.present()
        precondition(covered.update(now: 0, park: transfer.parkCursor) == .ready)
        precondition(covered.update(now: 2, park: transfer.parkCursor) == .unavailable)
        covered.dismiss()
        precondition(!covered.parked && cursor == nil && pointer == initial)
        pointer.x += 10
        precondition(transfer.checkCursor() && pointer == initial)
        transfer.stop()

        let refused = DesktopCursorPanel(on: screen, visibleFrame: visible, at: origin, selectCursor: { cursor = $0 })!
        refused.present()
        let until = ProcessInfo.processInfo.systemUptime + 1.5
        var outcome = DesktopCursorPanel.Update.ready
        while outcome == .ready {
            precondition(ProcessInfo.processInfo.systemUptime < until)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: DesktopEdge.tickInterval))
            outcome = refused.update(now: ProcessInfo.processInfo.systemUptime, park: { _ in false })
        }
        precondition(outcome == .failed && cursor === NSCursor.arrow && !refused.parked)
        refused.dismiss()
        print("PASS: a covered panel leaves the position lock intact, an actual parking failure stops control")

        let external = CaptureScreen(id: 42, frame: CGRect(x: -1600, y: 500, width: 1600, height: 900),
                                    bounds: CGRect(x: -1600, y: -400, width: 1600, height: 900))
        let visibleArea = CGRect(x: -1510, y: 500, width: 1510, height: 860)
        let panel = DesktopCursorPanel(on: external, visibleFrame: visibleArea,
                                       at: CGPoint(x: -1600, y: 1400), selectCursor: { _ in })!
        precondition(visibleArea.contains(panel.frame) && panel.target == CGPoint(x: -1462, y: -312))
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

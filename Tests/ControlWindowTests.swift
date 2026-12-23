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
        button("后台与快捷键 · 未开启").performClick(nil)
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

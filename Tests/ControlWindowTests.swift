import AppKit

private final class PairingDesk: Desk {
    override var foreground: Bool { true }
    override var backgroundPermission: Bool { true }
    override func confirmBackground(trusted: Bool, reply: @escaping (Bool) -> Void) {
        precondition(trusted)
        reply(true)
    }
}

// Opt-in WindowServer integration test. Never activate the app, detach,
// hide or move the real cursor, install monitors, or synthesize events.
@main
struct ControlWindowTests {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        testPlacementButtons()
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
        button("开启后台与快捷键").performClick(nil)
        precondition(desk.backgroundEnabled && desk.desktopSide == .left)
        desk.scene = .live
        button("关闭后台与快捷键").performClick(nil)
        precondition(!desk.backgroundEnabled && button("B 在左侧").state == .on)
        button("B 在右侧").performClick(nil)
        precondition(desk.desktopSide == .right && button("B 在右侧").state == .on)
        precondition(button("B 在左侧").state == .off)
        print("PASS: native A placement and background buttons before and after pairing")
    }
}

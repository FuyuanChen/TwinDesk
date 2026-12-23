import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var tray: DeskMenu?
    private let view = Desk(frame:NSRect(origin:.zero,size:Desk.size))
    private let wakeEvents: [Notification.Name: Notification.Name] = [
        NSWorkspace.didWakeNotification: NSWorkspace.willSleepNotification,
        NSWorkspace.screensDidWakeNotification: NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidBecomeActiveNotification: NSWorkspace.sessionDidResignActiveNotification,
        Notification.Name("com.apple.screenIsUnlocked"): Notification.Name("com.apple.screenIsLocked")
    ]
    private var suspendedBy = Set<Notification.Name>()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let menu = NSMenu()
        let item = NSMenuItem()
        let main = NSMenu()
        main.addItem(withTitle:"退出 TwinDesk Lab", action:#selector(NSApplication.terminate(_:)), keyEquivalent:"q")
        item.submenu = main
        menu.addItem(item)
        NSApp.mainMenu = menu
        window = NSWindow(contentRect:view.bounds,styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title = "TwinDesk Lab"
        window.appearance = NSAppearance(named:.darkAqua)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        window.contentView = view
        tray = DeskMenu(desk: view)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps:true)
        let center = NSWorkspace.shared.notificationCenter
        for n in Array(wakeEvents.keys) + Array(wakeEvents.values) {
            if n.rawValue.hasPrefix("com.apple.screenIs") {
                DistributedNotificationCenter.default().addObserver(self, selector:#selector(suspend),
                    name:n, object:nil, suspensionBehavior:.deliverImmediately)
            } else {
                center.addObserver(self,selector:#selector(suspend),name:n,object:nil)
            }
        }
        NotificationCenter.default.addObserver(self, selector:#selector(displaysChanged),
                                               name:NSApplication.didChangeScreenParametersNotification, object:nil)
        view.restorePairing()
    }
    @objc func suspend(_ note: Notification) {
        if let previous = wakeEvents[note.name] {
            suspendedBy.remove(previous)
            if suspendedBy.isEmpty {
                DesktopPointerLock.shared.recover()
                view.resumeAfterWake()
            }
        } else {
            suspendedBy.insert(note.name)
            view.suspend()
        }
    }
    @objc func displaysChanged(_ note: Notification) { view.displaysChanged() }
    func windowDidBecomeKey(_ notification: Notification) {
        window.makeFirstResponder(view)
        view.regainedFocus()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        DesktopPointerLock.shared.recover()
        view.regainedFocus()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A small capture window may be the only visible window.
        guard let window, !window.isVisible || window.isMiniaturized || sender.isHidden else { return true }
        view.showWindow()
        return false
    }
    func windowDidResignKey(_ notification: Notification) { view.lostFocus() }
    func windowWillMiniaturize(_ notification: Notification) { view.lostFocus() }
    func applicationWillResignActive(_ notification: Notification) {
        view.links.forEach { $0.control.resignFocus() }
        view.lostFocus()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing always ends control. A menu item remains for pairing a new device.
        view.end()
        guard tray?.available == true else { return true }
        sender.orderOut(nil)
        return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        view.end()
        DesktopPointerLock.shared.recover()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool {
        tray?.available != true
    }
}
@main
struct TwinDeskLab {
    static func main() {
        // The supervised HID worker must never launch another Desk, open a
        // window, pair, register a hot key or take app focus.
        if CommandLine.arguments.dropFirst().first == M240Worker.flag {
            M240Worker.run()
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

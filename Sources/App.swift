import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private let view = Desk(frame:NSRect(origin:.zero,size:Desk.size))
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
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps:true)
        let center = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self,selector:#selector(suspend),name:n,object:nil)
        }
        NotificationCenter.default.addObserver(self, selector:#selector(displaysChanged),
                                               name:NSApplication.didChangeScreenParametersNotification, object:nil)
        DistributedNotificationCenter.default().addObserver(self, selector:#selector(suspend),
            name:Notification.Name("com.apple.screenIsLocked"), object:nil, suspensionBehavior:.deliverImmediately)
    }
    @objc func suspend(_ note: Notification) { view.suspend() }
    @objc func displaysChanged(_ note: Notification) { view.displaysChanged() }
    func windowDidBecomeKey(_ notification: Notification) {
        window.makeFirstResponder(view)
        view.regainedFocus()
    }
    func applicationDidBecomeActive(_ notification: Notification) { view.regainedFocus() }
    func windowDidResignKey(_ notification: Notification) { view.lostFocus() }
    func windowWillMiniaturize(_ notification: Notification) { view.lostFocus() }
    func applicationWillResignActive(_ notification: Notification) {
        view.desktop?.resignFocus()
        view.lostFocus()
    }
    func windowWillClose(_ notification: Notification) { view.end() }
    func applicationWillTerminate(_ notification: Notification) { view.end() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
@main
struct TwinDeskLab {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

import AppKit
import Carbon.HIToolbox

/// Lives only between explicit approval and disconnect. The receiving Mac
/// always retains a local disconnect action, even when another app has focus.
final class DesktopControl: NSObject, NSMenuDelegate {
    private let session: Session
    private var capture: DesktopCapture?
    private var output: DesktopOutput?
    private var check: Timer?
    private var item: NSStatusItem?
    private weak var modeItem: NSMenuItem?
    private var backgroundEnabled: Bool
    private var menuOpen = false
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var activity: NSObjectProtocol?
    private(set) var remote = false
    private(set) var hint = ""
    var canStopWithShortcut: Bool { hotKey != nil }
    var hasStatusItem: Bool { item?.isVisible == true && item?.button != nil && item?.menu != nil }
    var showWindow: () -> Void = {}
    var changed: () -> Void = {}

    // Either a settings sheet or a menu can be open when the other closes.
    var configuring = false {
        didSet { updateCapturePause() }
    }
    private func updateCapturePause() {
        let paused = configuring || menuOpen
        if let capture, capture.configuring != paused { capture.configuring = paused }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        updateCapturePause()
    }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        updateCapturePause()
    }

    init(session: Session, side: DesktopSide, backgroundEnabled: Bool) {
        self.session = session
        self.backgroundEnabled = backgroundEnabled
        if session.role == .sender {
            capture = DesktopCapture(session: session, side: side, backgroundEnabled: backgroundEnabled)
        }
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        menu.addItem(withTitle: "显示 TwinDesk", action: #selector(reveal), keyEquivalent: "").target = self
        let mode = menu.addItem(withTitle: "TwinDesk", action: nil, keyEquivalent: "")
        mode.isEnabled = false
        modeItem = mode
        menu.addItem(.separator())
        menu.addItem(withTitle: "断开连接", action: #selector(end), keyEquivalent: "").target = self
        return menu
    }

    func start() {
        #if LAB_TESTING
        // Offscreen pairing tests must not take over real input or install a hot key.
        if session.route.link.name == "lo0" { return }
        #endif
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                        reason: "TwinDesk USB desktop session")
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.menu = makeMenu()
        item = status
        installShortcut()
        updateStatus(false)
        if let source = capture {
            source.changed = { [weak self] active in self?.updateStatus(active) }
            source.activationFailed = { [weak self] failure in
                self?.hint = failure.message
                self?.item?.button?.title = "◼ A · " + failure.label
                self?.item?.button?.toolTip = failure.message
                self?.modeItem?.title = "Mac A · " + failure.label
                self?.changed()
            }
            source.start()
        } else {
            output = DesktopOutput()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                if !CGPreflightPostEventAccess() { self?.session.stop("辅助功能权限已关闭，已结束控制") }
            }
            check = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func updateStatus(_ active: Bool) {
        hint = ""
        remote = active
        let sender = session.role == .sender
        let label = sender ? (active ? "B" : "A") : (active ? "A 控制中" : "B 已连接")
        item?.button?.title = "◼ " + label
        item?.button?.toolTip = "TwinDesk · 显示窗口或断开连接"
        modeItem?.title = sender
            ? (backgroundEnabled ? "Mac A · 后台与快捷键已开启" : "Mac A · 仅前台使用")
            : (active ? "Mac B · A 正在控制" : "Mac B · 已连接")
        changed()
    }

    func enter() { capture?.enter() }
    func setBackgroundEnabled(_ enabled: Bool) {
        guard backgroundEnabled != enabled else { return }
        backgroundEnabled = enabled
        capture?.setBackgroundEnabled(enabled)
        updateStatus(false)
    }
    func setSide(_ side: DesktopSide) { capture?.setSide(side) }
    func resignFocus() { capture?.resignFocus() }
    func displaysChanged() { capture?.displaysChanged() }

    func receive(_ frame: Frame) {
        guard let output else { return }
        switch frame {
        case .desktop(let input):
            guard output.apply(input) else { return session.stop("无法应用键鼠事件，已结束控制") }
            if !remote { updateStatus(true) }
        case .leave:
            output.releaseAll()
            updateStatus(false)
        default: session.stop("意外的桌面控制消息")
        }
    }

    @objc private func reveal() { showWindow() }
    @objc private func end() { session.disconnect() }

    // Keep the emergency shortcut available even when the pointer is local.
    private func installShortcut() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x5457444b, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            let control = Unmanaged<DesktopControl>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { [weak control] in control?.end() }
            return noErr
        }
        guard InstallEventHandler(GetApplicationEventTarget(), callback, 1, &type,
                                  Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { return }
        let id = EventHotKeyID(signature: 0x5457444b, id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_Period), UInt32(controlKey | optionKey | cmdKey),
                            id, GetApplicationEventTarget(), 0, &hotKey)
    }

    func stop() {
        capture?.stop()
        capture = nil
        check?.invalidate()
        check = nil
        output?.releaseAll()
        output = nil
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        if let item {
            item.menu?.delegate = nil
            if menuOpen { item.menu?.cancelTracking() }
            item.menu = nil
            NSStatusBar.system.removeStatusItem(item)
        }
        menuOpen = false
        modeItem = nil
        item = nil
        showWindow = {}
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    deinit { stop() }
}

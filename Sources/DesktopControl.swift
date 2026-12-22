import AppKit
import Carbon.HIToolbox

/// Lives only between explicit approval and disconnect. The receiving Mac
/// always retains a local stop button, even when another app has focus.
final class DesktopControl: NSObject {
    private let session: Session
    private var capture: DesktopCapture?
    private var output: DesktopOutput?
    private var check: Timer?
    private var item: NSStatusItem?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var activity: NSObjectProtocol?
    private(set) var remote = false
    private(set) var hint = ""
    var canStopWithShortcut: Bool { hotKey != nil }
    var changed: () -> Void = {}

    var configuring: Bool {
        get { capture?.configuring ?? false }
        set { capture?.configuring = newValue }
    }

    init(session: Session, side: DesktopSide, backgroundEnabled: Bool) {
        self.session = session
        if session.role == .sender {
            capture = DesktopCapture(session: session, side: side, backgroundEnabled: backgroundEnabled)
        }
    }

    func start() {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                        reason: "TwinDesk USB desktop session")
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(end)
        status.button?.toolTip = "TwinDesk · 点击结束本次桌面控制"
        item = status
        installShortcut()
        updateStatus(false)
        if let source = capture {
            source.changed = { [weak self] active in self?.updateStatus(active) }
            source.activationFailed = { [weak self] message in
                self?.hint = message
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
        changed()
    }

    func enter() { capture?.enter() }
    func setBackgroundEnabled(_ enabled: Bool) { capture?.setBackgroundEnabled(enabled) }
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

    @objc private func end() { session.stop("已结束桌面控制") }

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
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    deinit { stop() }
}

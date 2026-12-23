import AppKit
import ServiceManagement
import Carbon.HIToolbox

/// A single visible way out, shared by both sender sessions and available while disconnected.
final class DeskMenu: NSObject, NSMenuDelegate {
    private weak var desk: Desk?
    private let mouseMenu = DeskM240Menu()
    #if LAB_TESTING
    private let item: NSStatusItem? = nil
    #else
    private let item: NSStatusItem? = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    #endif
    let menu = NSMenu()
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var nextShortcutRetry: TimeInterval = 0
    var available: Bool { item?.isVisible == true && item?.button != nil && item?.menu != nil }
    var hasShortcut: Bool { hotKey != nil }

    init(desk: Desk) {
        self.desk = desk
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item?.menu = menu
        desk.tray = self
        update()
    }

    func update() {
        guard let desk else { return }
        let target = desk.links.first { $0.control.remote }
        let active = !desk.links.isEmpty
        let badge: String
        if let target {
            badge = desk.role == .receiver ? "A 控制中" : (target.side == .left ? "←" : "→")
        } else if active {
            badge = desk.role == .receiver ? "B" : "A"
        } else {
            badge = desk.paused ? "Ⅱ" : ""
        }
        let hint = desk.links.first { !$0.control.hint.isEmpty }?.control.hint
        item?.button?.title = "◼" + (badge.isEmpty ? "" : " " + badge) + (hint == nil ? "" : " !")
        let status = target.map { "键鼠已切换 · " + $0.name } ?? (active ? "已连接 \(desk.links.count) 台" : "显示窗口")
        item?.button?.toolTip = "TwinDesk · " + (hint ?? status)
        if item != nil && active && handler == nil && ProcessInfo.processInfo.systemUptime >= nextShortcutRetry {
            registerShortcut()
        }
        if !active { unregisterShortcut() }
    }

    private func append(_ title: String, _ selector: Selector? = nil) {
        let entry = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
        entry.target = self
        entry.isEnabled = selector != nil
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let desk else { return }
        if desk.senderOptions { desk.refreshControls(permissionOnly: true) }
        menu.removeAllItems()
        append("显示 TwinDesk", #selector(show))
        if desk.links.isEmpty {
            append(desk.paused ? "自动连接已暂停" : (desk.savedRole == nil ? "尚未连接" : "等待 USB 连接"))
            if desk.paused { append("恢复自动连接", #selector(resume)) }
            if desk.scene == .home && !desk.issue.isEmpty { append(desk.issue) }
        } else {
            for link in desk.links.sorted(by: { $0.side == .left && $1.side == .right }) {
                let whereAt = desk.role == .sender ? link.side.title : "控制端"
                append("\(whereAt) · \(link.name)  /  \(link.session.route.link.name)")
            }
            if desk.role == .sender {
                if desk.backgroundEnabled { append("后台与快捷键已开启") }
                else if desk.senderOptions && !desk.managing && !desk.readingHelp {
                    append("开启后台与快捷键…", #selector(enableBackground))
                }
            }
            if let warning = desk.links.first(where: { !$0.control.hint.isEmpty })?.control.hint { append(warning) }
            append(hasShortcut ? "断开所有连接     ⌃⌥⌘." : "断开所有连接", #selector(stop))
        }
        menu.addItem(.separator())
        mouseMenu.append(to: menu, desk: desk)
        if desk.canForget && (desk.scene == .home || desk.scene == .live) && desk.mode == .desktop {
            append("管理已记住的设备…", #selector(manageDevices))
        }
        #if !LAB_TESTING
        let state = SMAppService.mainApp.status
        if state == .requiresApproval {
            append("在系统设置中确认登录项…", #selector(openLogin))
        }
        append(state == .requiresApproval ? "取消登录启动申请" : "登录时启动 TwinDesk", #selector(login))
        menu.items.last?.state = state == .enabled ? .on : .off
        #endif
        append("使用帮助与隐私…", #selector(helpAndPrivacy))
        append("关于 TwinDesk", #selector(about))
        append("退出 TwinDesk", #selector(quit))
    }
    func menuWillOpen(_ menu: NSMenu) { desk?.menuTracking = true }
    func menuDidClose(_ menu: NSMenu) { desk?.menuTracking = false }
    @objc private func manageDevices() {
        desk?.showWindow()
        if desk?.managing == false { desk?.manage() }
    }
    @objc private func helpAndPrivacy() {
        guard let desk, let window = desk.window, window.attachedSheet == nil else { return }
        desk.showWindow()
        let alert = NSAlert()
        alert.messageText = "在 Mac 之间切换键鼠"
        alert.informativeText = """
        用 USB 数据线直连两台 Mac。在接收端生成配对码，在 A 输入。需要第三台时，先连好第一台，再点「添加另一台 Mac」。

        A 从选定一侧移出，按 Esc 回到 A。切到其他应用后仍要跨屏，请在 A 开启「后台与快捷键」。可从菜单栏随时断开。

        仅向已确认的 Mac 发送键鼠事件。不记录按键内容，不共享屏幕、剪贴板或文件。目标应用可以保留你输入的内容。

        双方记住配对后可自动连接并控制。凭据存于本机钥匙串，别名和位置存于本机偏好设置。可在「设备管理」删除本机的配对记录。
        """
        alert.addButton(withTitle: "知道了")
        desk.readingHelp = true
        alert.beginSheetModal(for: window) { [weak desk] _ in desk?.readingHelp = false }
    }
    @objc private func about() {
        desk?.showWindow()
        NSApp.orderFrontStandardAboutPanel(nil)
    }
    #if !LAB_TESTING
    @objc private func openLogin() { SMAppService.openSystemSettingsLoginItems() }
    // Registration is an explicit local menu action. Never change it on launch or on upgrade.
    @objc private func login() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled, .requiresApproval: try service.unregister()
            default:
                try service.register()
                if service.status == .requiresApproval { openLogin() }
            }
        } catch {
            guard let desk else { return }
            desk.issue = "登录项更新失败。请将应用放在「应用程序」中，并检查系统设置的「登录项」。"
            desk.showWindow()
            desk.needsDisplay = true
        }
    }
    #endif
    @objc private func show() { desk?.showWindow() }
    @objc private func enableBackground() { desk?.requestBackgroundFromMenu() }
    @objc private func stop() { desk?.stopAll() }
    @objc private func resume() { desk?.resumeAutomatic() }
    @objc private func quit() { NSApp.terminate(nil) }

    private static let disconnectKey = EventHotKeyID(signature: 0x5457444b, id: 2)

    func handleShortcut(_ id: EventHotKeyID) -> OSStatus {
        guard id.signature == Self.disconnectKey.signature, id.id == Self.disconnectKey.id else {
            return OSStatus(eventNotHandledErr)
        }
        // Return to Carbon before stopAll unregisters the running handler.
        guard let desk, !desk.links.isEmpty else { return noErr }
        let targets = desk.links
        DispatchQueue.main.async { [weak desk] in
            guard let desk else { return }
            if desk.links.isEmpty {
                // The last link may have dropped since the key was pressed.
                // Preserve the stop request without cancelling a new pairing.
                guard desk.scene == .home, !desk.paused else { return }
                M240Controller.shared.metrics?.emergency(.carbon)
                desk.stopAll()
            } else if desk.links.contains(where: { link in targets.contains { $0 === link } }) {
                desk.emergencyStop(.carbon)
            }
        }
        return noErr
    }

    private func registerShortcut() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            let tray = Unmanaged<DeskMenu>.fromOpaque(context).takeUnretainedValue()
            return tray.handleShortcut(id)
        }
        guard InstallEventHandler(GetApplicationEventTarget(), callback, 1, &kind,
            Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { return }
        if RegisterEventHotKey(UInt32(kVK_ANSI_Period), UInt32(controlKey | optionKey | cmdKey),
                               Self.disconnectKey, GetApplicationEventTarget(), 0, &hotKey) != noErr {
            unregisterShortcut()
            nextShortcutRetry = ProcessInfo.processInfo.systemUptime + 5
        }
    }
    private func unregisterShortcut() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
    deinit {
        unregisterShortcut()
        if let item {
            item.menu = nil
            NSStatusBar.system.removeStatusItem(item)
        }
    }
}

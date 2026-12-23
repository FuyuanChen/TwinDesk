import AppKit
import IOKit.hidsystem

/// The setup process only checks registry metadata and consent. It never starts a trial.
@MainActor
final class Setup: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private let device = NSTextField(labelWithString: "")
    private let access = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let request = NSButton()
    private let settings = NSButton()
    private var asked = false

    nonisolated static func run() -> Int32 {
        precondition(Thread.isMainThread)
        return MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = Setup()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
            return Int32(0)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu = NSMenu()
        let item = NSMenuItem()
        let actions = NSMenu()
        actions.addItem(withTitle: "退出 Pointer Lab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = actions
        menu.addItem(item)
        app.mainMenu = menu

        let rect = NSRect(x: 0, y: 0, width: 526, height: 363)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Pointer Lab"
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        let content = NSView(frame: rect)
        window.contentView = content

        func text(_ field: NSTextField, _ frame: NSRect, _ size: CGFloat,
                  _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor) {
            field.frame = frame
            field.font = .systemFont(ofSize: size, weight: weight)
            field.textColor = color
            content.addSubview(field)
        }
        let icon = NSImageView(frame: NSRect(x: 27, y: 306, width: 30, height: 30))
        icon.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: nil)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = .controlAccentColor
        content.addSubview(icon)
        text(NSTextField(labelWithString: "鼠标实验授权"), NSRect(x: 66, y: 305, width: 420, height: 32),
             22, .semibold)
        let scope = NSTextField(wrappingLabelWithString:
            "输入监控是 macOS 对整个应用的授权，范围不限于一只鼠标。Pointer Lab 仅在另行启动的实验中处理 M240 B 的相对位移，不采集键盘输入。")
        text(scope, NSRect(x: 27, y: 235, width: 472, height: 62), 14, .regular, .secondaryLabelColor)

        let group = NSBox(frame: NSRect(x: 27, y: 159, width: 472, height: 78))
        group.boxType = .custom
        group.cornerRadius = 10
        group.fillColor = .controlBackgroundColor
        group.borderColor = .separatorColor
        group.borderWidth = 1
        content.addSubview(group)
        for (title, field, y) in [("LOGI M240 B", device, 201), ("输入监控", access, 170)] {
            text(NSTextField(labelWithString: title), NSRect(x: 42, y: y, width: 160, height: 22), 14, .medium)
            field.alignment = .right
            text(field, NSRect(x: 205, y: y, width: 278, height: 22), 14, .semibold)
        }
        text(hint, NSRect(x: 27, y: 73, width: 472, height: 69), 13, .regular, .secondaryLabelColor)
        func button(_ b: NSButton, _ label: String, _ action: Selector, _ x: CGFloat, _ width: CGFloat) {
            b.title = label
            b.bezelStyle = .push
            b.target = self
            b.action = action
            b.frame = NSRect(x: x, y: 24, width: width, height: 34)
            content.addSubview(b)
        }
        button(NSButton(), "刷新状态", #selector(refresh), 20, 100)
        button(settings, "打开系统设置", #selector(openSettings), 211, 135)
        button(request, "申请输入监控", #selector(ask), 353, 151)
        request.bezelColor = .controlAccentColor
        refresh()
        window.center()
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) { app.activate() }
        else { app.activate(ignoringOtherApps: true) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if window != nil { refresh() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc private func refresh() {
        let state = Registry.listenAccess
        let granted = state == "granted"
        let unknown = state == "unknown"
        access.stringValue = granted ? "已授权" : (unknown ? "尚未确认" : "未获授权")
        access.textColor = granted ? .systemGreen : .secondaryLabelColor
        settings.isHidden = granted || (unknown && !asked)
        request.isHidden = granted
        request.isEnabled = false
        settings.isEnabled = false
        device.textColor = .secondaryLabelColor
        do {
            let matches = try Registry.devices().filter { $0.isM240 }
            guard matches.count == 1 else {
                device.stringValue = matches.isEmpty ? "未检测到" : "检测到多个匹配接口"
                hint.stringValue = "请确认只连接了一只符合条件的 LOGI M240 B，然后刷新状态。未确认设备时无法申请授权。"
                return
            }
        } catch {
            device.stringValue = "无法检查"
            hint.stringValue = "暂时无法读取设备信息。请稍后刷新状态。"
            return
        }
        device.stringValue = "已识别"
        device.textColor = .systemGreen
        request.isEnabled = unknown && !asked
        settings.isEnabled = !settings.isHidden
        if granted {
            hint.stringValue = "权限检查完成。可以关闭此窗口。授权不会启动实验，也不会占用鼠标。"
        } else if request.isEnabled {
            hint.stringValue = "点击「申请输入监控」后，由你在 macOS 中决定是否允许。请核对应用名称为 Pointer Lab。授权后不会自动开始实验。"
        } else {
            hint.stringValue = "可在「系统设置 → 隐私与安全性 → 输入监控」中查看 Pointer Lab。若系统要求重新打开应用，请重开后复查权限。"
        }
    }

    @objc private func ask() {
        guard NSApp.isActive, window.isKeyWindow else { return }
        refresh()
        guard request.isEnabled else { return }
        asked = true
        request.isEnabled = false
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        refresh()
    }

    @objc private func openSettings() {
        guard NSApp.isActive, window.isKeyWindow else { return }
        refresh()
        guard settings.isEnabled,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        else { return }
        if !NSWorkspace.shared.open(url) {
            hint.stringValue = "请手动打开「系统设置 → 隐私与安全性 → 输入监控」，核对 Pointer Lab。"
        }
    }
}

import AppKit

/// Sender preferences. Only the submenu queries HID, never the status-bar
/// refresh path. Opening either menu must not request access or seize a device.
final class DeskM240Menu: NSObject, NSMenuDelegate {
    private weak var desk: Desk?
    private let controller: M240Controller
    private var cachedTargets: (time: TimeInterval, count: Int)?

    init(controller: M240Controller = .shared) {
        self.controller = controller
        super.init()
    }

    #if LAB_TESTING
    var testAccess = "unknown"
    var testTargets = { 0 }
    var testConfirm = { false }
    private(set) var testRequests = 0
    private(set) var testSettings = 0
    #endif

    func append(to menu: NSMenu, desk: Desk) {
        guard desk.mode == .desktop, desk.role == .sender,
              desk.senderOptions || (desk.scene == .home && desk.savedRole != .receiver) else { return }
        self.desk = desk
        let item = menu.addItem(withTitle: "M240 B 实验模式", action: nil, keyEquivalent: "")
        item.state = controller.enabled ? .on : .off
        let submenu = NSMenu(title: item.title)
        submenu.autoenablesItems = false
        submenu.delegate = self
        item.submenu = submenu
    }

    private var access: String {
        #if LAB_TESTING
        return testAccess
        #else
        return M240Hardware.access
        #endif
    }

    private func targetCount() -> Int {
        let now = ProcessInfo.processInfo.systemUptime
        if let cachedTargets, now - cachedTargets.time < 1 { return cachedTargets.count }
        #if LAB_TESTING
        let count = testTargets()
        #else
        let count = M240Hardware.targets().count
        #endif
        cachedTargets = (now, count)
        return count
    }

    private func canConfigure(_ desk: Desk) -> Bool {
        desk.senderOptions && desk.scene == .live && !desk.managing && !desk.readingHelp &&
            !desk.confirmPlacement && desk.window?.attachedSheet == nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let desk else { return }
        func add(_ title: String, _ action: Selector? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = action != nil
        }
        let enabled = controller.enabled
        if enabled { add("关闭实验模式", #selector(disable)) }
        if let stats = controller.metrics { appendMetrics(to: menu, desk: desk, stats: stats) }
        guard desk.senderOptions && desk.scene == .live else {
            add("以 A 端身份连接后可设置")
            return
        }
        guard canConfigure(desk) else {
            add("请先完成当前设置")
            return
        }
        guard desk.backgroundEnabled && desk.backgroundPermission else {
            add("普通模式 · 需开启辅助功能和「后台与快捷键」")
            add("开启后台与快捷键…", #selector(enableBackground))
            return
        }
        guard enabled else {
            add("普通模式 · 实验功能未开启")
            add("开启实验模式…", #selector(enable))
            return
        }
        let authorization = access
        if authorization != "granted" {
            add(controller.waitingLocally ? "保留在 A · 输入监控未授权" : "普通模式 · 输入监控未授权")
            if authorization == "unknown" { add("申请输入监控…", #selector(authorize)) }
            add("打开输入监控设置…", #selector(openSettings))
            add("授权后请退出并重新打开 TwinDesk Lab")
        } else {
            switch targetCount() {
            case 0: add(controller.waitingLocally ? "保留在 A · 未找到兼容的 M240 B" : "普通模式 · 未找到兼容的 M240 B")
            case 1: add(controller.status)
            default: add(controller.waitingLocally ? "保留在 A · 请只连接一只 M240 B" : "普通模式 · 请只连接一只 M240 B")
            }
        }
        if let landing = controller.landingStatus { add(landing) }
        if let lastAttempt = controller.lastAttempt { add(lastAttempt) }
        menu.addItem(.separator())
        add("自适应鼠标速度", #selector(toggleMotion))
        menu.items.last?.state = controller.adaptiveMotion ? .on : .off
        add("自适应滚轮速度", #selector(toggleAdaptiveWheel))
        menu.items.last?.state = controller.adaptiveWheel ? .on : .off
        appendWheelSpeed(to: menu)
        add("M240 B 自然滚动", #selector(toggleWheel))
        menu.items.last?.state = controller.reverseWheel ? .on : .off
        if controller.metrics == nil {
            add("开启本次测试汇总（仅本机内存）", #selector(enableMetrics))
        }
    }

    private func appendWheelSpeed(to menu: NSMenu) {
        let parent = menu.addItem(withTitle: "滚轮速度", action: nil, keyEquivalent: "")
        let speeds = NSMenu(title: parent.title)
        speeds.autoenablesItems = false
        parent.submenu = speeds
        let enabled = controller.adaptiveWheel
        let current = controller.wheelSpeed
        parent.isEnabled = enabled
        func add(_ title: String, _ speed: M240WheelSpeed, reset: Bool = false) {
            let item = speeds.addItem(withTitle: title, action: #selector(selectWheelSpeed(_:)), keyEquivalent: "")
            item.representedObject = speed.rawValue
            item.target = self
            item.isEnabled = enabled
            item.state = !reset && speed == current ? .on : .off
        }
        add("较慢", .slow)
        add("适中", .normal)
        add("较快", .fast)
        speeds.addItem(.separator())
        add("恢复默认", .normal, reset: true)
    }

    @objc private func enableMetrics() {
        guard let desk, canConfigure(desk), controller.enabled, controller.metrics == nil else { return }
        controller.metrics = M240Metrics()
    }

    @objc private func clearMetrics() { controller.metrics = nil }

    private func appendMetrics(to menu: NSMenu, desk: Desk, stats m: M240Metrics) {
        let parent = menu.addItem(withTitle: "本次测试汇总", action: nil, keyEquivalent: "")
        let summary = NSMenu(title: parent.title)
        summary.autoenablesItems = false
        parent.submenu = summary
        func line(_ text: String) {
            summary.addItem(withTitle: text, action: nil, keyEquivalent: "").isEnabled = false
        }
        func count(_ e: M240Metrics.Estimate) -> Int { m.estimates[e] ?? 0 }
        func exits(_ r: M240Metrics.Return) -> Int { m.returns[r] ?? 0 }
        func groups(_ values: [Int]) -> String { values.map(String.init).joined(separator: " / ") }
        line("仅统计 A 本次运行，无法确认 B 已收到")
        line("独占许可 \(m.grants)（手动 \(m.manualGrants)） · 开始转发 \(m.starts)（手动 \(m.manualStarts)）")
        line("收到独占首包 \(m.firstReports) · 忽略交接按键或滚轮 \(m.suppressed) 份")
        let measured = m.overflow.reduce(0, +)
        line("触边余量可估 \(measured) · 从接缝进入 \(m.starts - m.manualStarts - measured)")
        line("移动报告 · 自适应 \(m.adaptiveReports) · 固定 \(m.fixedReports)")
        line("速度校准 · 本次采纳 \(m.speedSamples) 份 · 最近可用 \(m.learnedBands) 档")
        line("A 回调至处理 <4 / 4–12 / ≥12 ms　\(groups(m.motionTimes))")
        line("倍率拟合 \(count(.calibrated)) · 默认倍率 \(count(.unit)) · 贴边重入 \(count(.reentry))")
        line("时序不确定 · 保留后续位移 \(count(.uncertain)) · 退到接缝 \(count(.uncertainBoundary))")
        line("无有效时间样本 \(count(.noSamples)) · 样本无效 \(count(.invalid)) · 缺少屏内点 \(count(.noAnchor))")
        line("反向或无外推 \(count(.reversed)) · 位移不足 \(count(.short))")
        line("倍率 <1 / =1 / >1　\(groups(m.gains))")
        line("余量 0 / 0–8 / >8 点　\(groups(m.overflow))")
        summary.addItem(.separator())
        line("归还 · 跨屏 \(exits(.edge)) · Esc \(exits(.escape)) · 本机指针 \(exits(.pointer)) · 坐标变化 \(exits(.drift))")
        line("首包超时 \(exits(.timeout)) · 工作进程中断 \(exits(.worker)) · 系统保护 \(exits(.system))")
        line("设置或布局 \(exits(.configuration)) · 会话停止 \(exits(.session)) · 启动取消 \(exits(.aborted))")
        line("请求至许可 <10 / 10–25 / ≥25 ms　\(groups(m.grantTimes))")
        line("许可至首包 <25 / 25–5000 / ≥5000 ms　\(groups(m.firstTimes))")
        line("释放至就绪 <10 / 10–35 / ≥35 ms　\(groups(m.readyTimes))")
        let state = desk.links.isEmpty ? "无连接" : desk.tray?.hasShortcut == true ? "已注册" : "未注册"
        line("紧急键 · 当前全局热键\(state)")
        line("命中 · 全局 \(m.emergencies[.carbon] ?? 0) · 接管 \(m.emergencies[.capture] ?? 0) · 窗口 \(m.emergencies[.directed] ?? 0)")
        summary.addItem(.separator())
        let clear = summary.addItem(withTitle: "停止并清空汇总", action: #selector(clearMetrics), keyEquivalent: "")
        clear.target = self
    }

    @objc private func enableBackground() {
        guard let desk, canConfigure(desk), !desk.backgroundEnabled else { return }
        desk.requestBackgroundFromMenu()
    }

    @objc private func disable() {
        controller.enabled = false
        cachedTargets = nil
    }

    @objc private func toggleMotion() {
        guard let desk, canConfigure(desk), controller.enabled else { return }
        controller.adaptiveMotion.toggle()
    }

    @objc private func toggleAdaptiveWheel() {
        guard let desk, canConfigure(desk), controller.enabled,
              desk.backgroundEnabled, desk.backgroundPermission else { return }
        controller.adaptiveWheel.toggle()
    }

    @objc private func selectWheelSpeed(_ item: NSMenuItem) {
        guard let desk, canConfigure(desk), controller.enabled, controller.adaptiveWheel,
              desk.backgroundEnabled, desk.backgroundPermission,
              let value = item.representedObject as? String, let speed = M240WheelSpeed(rawValue: value) else { return }
        controller.wheelSpeed = speed
    }

    @objc private func toggleWheel() {
        guard let desk, canConfigure(desk), controller.enabled else { return }
        controller.reverseWheel.toggle()
    }

    @objc private func enable() {
        guard let desk, canConfigure(desk), !controller.enabled,
              desk.backgroundEnabled, desk.backgroundPermission else { return }
        let authorization = access
        desk.readingHelp = true
        confirm(desk, authorization: authorization) { [weak self, weak desk] accepted in
            guard let desk else { return }
            defer { desk.readingHelp = false }
            guard let self, accepted, desk.senderOptions, desk.scene == .live,
                  desk.backgroundEnabled, desk.backgroundPermission else { return }
            self.controller.enabled = true
            self.cachedTargets = nil
            if authorization != "granted" { self.openPermission(for: desk) }
        }
    }

    private func confirm(_ desk: Desk, authorization: String, reply: @escaping (Bool) -> Void) {
        #if LAB_TESTING
        reply(testConfirm())
        #else
        guard let window = desk.window else { return reply(false) }
        let alert = NSAlert()
        alert.messageText = "在 A 端开启 M240 B 实验模式？"
        alert.informativeText = """
        跨到接收端时，TwinDesk Lab 会临时独占外接的 M240 B 鼠标。内置触控板保持可用。滑动触控板或按 Esc 可返回 A 并释放鼠标。

        需要为本应用开启「辅助功能」和「输入监控」，并启用「后台与快捷键」。未找到匹配鼠标或权限不足时使用普通模式。若接管失败或设备断开，恢复期间鼠标留在 A。关闭实验模式可恢复普通模式。A 会记住此选择。
        """
        alert.addButton(withTitle: "取消")
        if authorization == "granted" {
            alert.addButton(withTitle: "确认开启")
        } else {
            alert.informativeText += "\n\n请在「系统设置 → 隐私与安全性 → 输入监控」中允许 TwinDesk Lab，然后退出并重新打开本应用。"
            alert.addButton(withTitle: authorization == "denied" ? "开启并打开输入监控设置" : "开启并申请输入监控")
        }
        // A user-requested sheet may become key. No activation is triggered
        // by an edge crossing, permission change, or hardware notification.
        desk.showWindow()
        alert.beginSheetModal(for: window) { reply($0 == .alertSecondButtonReturn) }
        #endif
    }

    @objc private func authorize() {
        guard let desk, canConfigure(desk), controller.enabled else { return }
        openPermission(for: desk)
    }

    @objc private func openSettings() {
        guard let desk, canConfigure(desk), controller.enabled else { return }
        showInputSettings(for: desk)
    }

    private func openPermission(for desk: Desk) {
        switch access {
        case "granted": return
        case "denied": showInputSettings(for: desk)
        default:
            #if LAB_TESTING
            testRequests += 1
            #else
            M240Hardware.requestAccess()
            #endif
        }
    }

    private func showInputSettings(for desk: Desk) {
        #if LAB_TESTING
        testSettings += 1
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"),
           NSWorkspace.shared.open(url) { return }
        desk.issue = "请打开「系统设置 → 隐私与安全性 → 输入监控」并允许 TwinDesk Lab，然后重新打开本应用。"
        desk.showWindow()
        desk.needsDisplay = true
        #endif
    }
}

import AppKit

#if !LAB_TESTING
#error("M240MenuTests requires simulated HID and permission prompts")
#endif

private final class MenuDesk: Desk {
    var trusted = true
    override var backgroundPermission: Bool { trusted }
    override var hasPermission: Bool { true }
    override func showWindow() { preconditionFailure("Unexpected activation") }
    override func confirmBackground(trusted: Bool, reply: @escaping (Bool) -> Void) {
        preconditionFailure("Unexpected permission prompt")
    }
}

/// Exercise AppKit menu items in memory without displaying a menu or window.
@main
struct M240MenuTests {
    static func main() {
        let suite = "local.twindesk.m240-menu.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "com.apple.swipescrolldirection")
        let desk = MenuDesk(frame: NSRect(origin: .zero, size: Desk.size), defaults: defaults)
        let controller = M240Controller(defaults: defaults)
        let branch = DeskM240Menu(controller: controller)
        let root = NSMenu()
        desk.role = .receiver
        branch.append(to: root, desk: desk)
        precondition(root.items.isEmpty)
        desk.role = .sender
        branch.append(to: root, desk: desk)
        let item = root.item(withTitle: "M240 B 实验模式")!
        let menu = item.submenu!
        precondition(item.isEnabled && item.state == .off && !controller.enabled && !controller.reverseWheel)

        func update() { branch.menuNeedsUpdate(menu) }
        func has(_ text: String) -> Bool { menu.items.contains { $0.title.contains(text) } }
        func click(_ title: String) {
            let entry = menu.item(withTitle: title)!
            precondition(entry.isEnabled && entry.target === branch)
            _ = branch.perform(entry.action!)
        }
        var count = 0, scans = 0
        branch.testTargets = { scans += 1; return count }
        update()
        precondition(has("连接后可设置") && !has("开启实验模式"))
        desk.scene = .live
        update()
        precondition(has("开启后台与快捷键") && !has("开启实验模式"))
        defaults.set(true, forKey: "senderBackgroundEnabled")
        desk.refreshControls()
        update()
        precondition(has("开启实验模式") && scans == 0 && branch.testRequests == 0)
        click("开启实验模式…") // Default reply is Cancel.
        precondition(!controller.enabled && !desk.readingHelp && branch.testRequests == 0)
        branch.testConfirm = { desk.scene = .home; return true }
        click("开启实验模式…") // Pair dropped during the alert.
        precondition(!controller.enabled && !desk.readingHelp && branch.testRequests == 0)
        desk.scene = .live
        branch.testConfirm = { precondition(desk.readingHelp); return true }
        click("开启实验模式…")
        click("开启实验模式…") // A stale action must not request access twice.
        update()
        precondition(controller.enabled && !controller.active && !controller.isReady)
        precondition(has("输入监控未授权") && branch.testRequests == 1 && branch.testSettings == 0)
        click("申请输入监控…")
        branch.testAccess = "denied"
        update()
        precondition(branch.testRequests == 2 && !has("申请输入监控") && scans == 0)
        click("打开输入监控设置…")
        precondition(branch.testSettings == 1)

        branch.testAccess = "granted"
        update()
        precondition(has("未找到兼容") && scans == 1)
        update()
        precondition(scans == 1)
        for n in [2, 1] {
            click("关闭实验模式")
            count = n
            update()
            click("开启实验模式…")
            update()
            precondition(has(n == 2 ? "只连接一只" : controller.status))
        }
        precondition(branch.testRequests == 2 && branch.testSettings == 1)
        precondition(controller.adaptiveMotion && menu.item(withTitle: "自适应鼠标速度")?.state == .on)
        click("自适应鼠标速度")
        update()
        precondition(menu.item(withTitle: "自适应鼠标速度")?.state == .off)
        click("M240 B 自然滚动")
        let reopened = M240Controller(defaults: defaults)
        precondition(!reopened.adaptiveMotion)
        func speedMenu() -> NSMenu { menu.item(withTitle: "滚轮速度")!.submenu! }
        func selectSpeed(_ title: String) {
            let entry = speedMenu().item(withTitle: title)!
            precondition(entry.isEnabled && entry.target === branch)
            _ = branch.perform(entry.action!, with: entry)
            update()
        }
        func checkSpeed(_ title: String, _ value: M240WheelSpeed, _ factor: CGFloat) {
            let selected = speedMenu().items.filter { $0.state == .on }
            precondition(selected.map(\.title) == [title])
            precondition(reopened.wheelSpeed == value && reopened.wheelSpeed.factor == factor)
            precondition(!reopened.adaptiveMotion && reopened.reverseWheel)
        }
        precondition(reopened.adaptiveWheel && menu.item(withTitle: "自适应滚轮速度")?.state == .on)
        checkSpeed("适中", .normal, 1)
        selectSpeed("较慢")
        checkSpeed("较慢", .slow, 0.75)
        selectSpeed("较快")
        checkSpeed("较快", .fast, 1.25)
        let stale = speedMenu().item(withTitle: "较慢")!
        click("自适应滚轮速度")
        update()
        precondition(!reopened.adaptiveWheel && menu.item(withTitle: "自适应滚轮速度")?.state == .off)
        precondition(menu.item(withTitle: "滚轮速度")?.isEnabled == false)
        precondition(speedMenu().items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled })
        _ = branch.perform(stale.action!, with: stale)
        checkSpeed("较快", .fast, 1.25)
        click("自适应滚轮速度")
        update()
        precondition(reopened.adaptiveWheel && menu.item(withTitle: "滚轮速度")?.isEnabled == true)
        checkSpeed("较快", .fast, 1.25)
        desk.scene = .home
        _ = branch.perform(stale.action!, with: stale)
        click("自适应滚轮速度")
        desk.scene = .live
        precondition(reopened.adaptiveWheel && reopened.wheelSpeed == .fast)
        selectSpeed("恢复默认")
        checkSpeed("适中", .normal, 1)
        selectSpeed("较慢")
        selectSpeed("适中")
        checkSpeed("适中", .normal, 1)
        defaults.set("unknown", forKey: "m240WheelSpeed")
        precondition(reopened.wheelSpeed == .normal)
        precondition(branch.testRequests == 2 && branch.testSettings == 1 && !controller.active && !controller.isReady)
        print("PASS: separate adaptive wheel preferences, three speeds, stale selections, legacy toggle and reset")
        click("自适应鼠标速度")
        precondition(reopened.adaptiveMotion)
        precondition(reopened.enabled && reopened.reverseWheel && !reopened.active && !reopened.isReady)
        update()
        precondition(controller.metrics == nil && has("开启本次测试汇总"))
        click("开启本次测试汇总（仅本机内存）")
        let stats = controller.metrics!
        precondition(reopened.metrics == nil && !controller.active)
        stats.granted(manual: false, requested: 0, now: 0.01)
        stats.started(.uncertain, gain: 1, extra: 8)
        stats.receivedFirst(now: 5.01)
        stats.receivedFirst(now: 6)
        stats.returned(.edge)
        stats.released(now: 6, ignored: 2)
        stats.ready(now: 6.040)
        stats.ready(now: 6.050)
        stats.emergency(.directed)
        stats.speedSamples = 2
        for delay in [0.001, 0.004, 0.012] { stats.motion(delay: delay, adaptive: delay < 0.012) }
        precondition(stats.motionTimes == [1, 1, 1] && stats.adaptiveReports == 2 && stats.fixedReports == 1)
        precondition(stats.grantTimes == [0, 1, 0] && stats.firstTimes == [0, 0, 1])
        precondition(stats.readyTimes == [0, 0, 1] && stats.suppressed == 2)
        desk.scene = .home
        update()
        let summary = menu.item(withTitle: "本次测试汇总")!.submenu!
        precondition(summary.items.contains { $0.title.contains("保留后续位移 1") })
        precondition(summary.items.contains { $0.title.contains("窗口 1") })
        precondition(summary.items.contains { $0.title.contains("自适应 2 · 固定 1") })
        precondition(summary.items.contains { $0.title.contains("本次采纳 2 份 · 最近可用 0 档") })
        let clear = summary.item(withTitle: "停止并清空汇总")!
        precondition(clear.isEnabled && clear.target === branch)
        _ = branch.perform(clear.action!)
        update()
        precondition(controller.metrics == nil && !has("本次测试汇总"))
        desk.scene = .live
        update()
        click("开启本次测试汇总（仅本机内存）")
        precondition(controller.metrics?.grants == 0)
        desk.trusted = false
        desk.refreshControls()
        update()
        precondition(has("普通模式") && has("开启后台与快捷键"))
        desk.scene = .home
        update()
        click("关闭实验模式")
        precondition(!controller.enabled && !desk.readingHelp)
        precondition(controller.metrics == nil)
        print("PASS: M240 local summary opt-in, bucket boundaries, clear, disconnect visibility and no persistence")
        print("PASS: M240 menu opt-in, authorization, fallback, wheel and reconnect preferences")
    }
}

import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum Scene { case home, enter, opening, showing, dialing, waiting, consent, live }
enum Action: Equatable {
    case manage, page(Int), rename(String), remove(String), moveDevice(String), switchRole
    case add, swap, aim(DesktopSide), confirmPlacement
    case host, join, connect, allow, clear, stop, toggleMode, control, permissions, reveal
    case place(DesktopSide), background, connectRemember, allowRemember, forget, resume
}
struct ReceiverDisplay: Equatable {
    let id: CGDirectDisplayID
    let bounds: CGRect
    let rotation: Double
}
struct Button {
    let rect: NSRect
    let name: String
    let action: Action
    let primary: Bool
}

// Let AppKit track the press and release, including normal trackpad jitter.
private final class DeskButton: NSButton {
    let spec: Button
    init(_ spec: Button) {
        self.spec = spec
        super.init(frame: spec.rect)
        title = spec.name
        if case .place = spec.action {
            // Expose the selection as a radio state to VoiceOver, too.
            setButtonType(.radio)
            state = spec.primary ? .on : .off
        } else {
            setButtonType(.momentaryPushIn)
        }
        isBordered = false
        setAccessibilityLabel(spec.name)
        if spec.action == .background {
            toolTip = spec.primary ? "点击关闭后台与快捷键" : "点击开启后台与快捷键"
            setAccessibilityHelp(toolTip)
        }
    }
    required init?(coder: NSCoder) { fatalError("Programmatic buttons only") }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        switch spec.action {
        case .allow, .control, .place, .background, .connectRemember, .allowRemember, .resume, .forget, .remove, .aim, .confirmPlacement, .switchRole: return false
        default: return true
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        Paint.button(spec, in: bounds, highlighted: isHighlighted)
    }
}

class Desk: NSView {
    static let size = NSSize(width: 900, height: 570)
    static let canvas = NSRect(x:36,y:159,width:828,height:306)
    private static let sideKey = "desktopSide"
    private static let backgroundKey = "senderBackgroundEnabled"
    private let defaults: UserDefaults
    private let book: DeviceBook
    weak var tray: DeskMenu?
    private(set) var links = [DeskLink]()
    private var probes = [String: Session]()
    private(set) var confirmPlacement = false
    var desktop: DesktopControl? { links.first?.control }
    private var rememberOnApproval = false
    private var reconnectTimer: Timer?
    private var retries = ReconnectSchedule()
    private(set) var paused = false
    private var suspended = false
    var savedRole: Role? { book.role }
    var canForget: Bool { book.enabled }
    private(set) var desktopSide: DesktopSide
    private(set) var backgroundEnabled = false
    private enum Setup { case confirming, openingSettings, inSettings }
    private var setup: Setup? {
        didSet { syncCapture() }
    }
    private var backgroundAlert: NSAlert?
    var backgroundPermission: Bool { AXIsProcessTrusted() }
    private var backgroundAuthorized = false
    private static let permissionHint = "若开关已开，请退出后从访达双击 TwinDesk Lab.app，再点「后台与快捷键」。"
    var backgroundTitle: String {
        if backgroundEnabled { return "后台与快捷键 · 已开启" }
        return backgroundAuthorized ? "后台与快捷键 · 待确认" : "后台与快捷键 · 待授权"
    }
    var senderOptions: Bool {
        mode == .desktop && role == .sender && (scene == .enter || scene == .live)
    }
    private var awaitingApproval: Bool {
        mode == .desktop && role == .sender && session != nil && (scene == .dialing || scene == .waiting)
    }
    var shouldHideAfterPairing: Bool {
        scene == .live && mode == .desktop && (role == .receiver || backgroundEnabled)
    }
    var scene = Scene.home { didSet { syncCapture(); refreshControls() } }
    var mode = Mode.desktop { didSet { refreshControls() } }
    var role = Role.sender
    var code = [UInt8]()
    var surface = Surface()
    var issue = ""
    var interfaceName = ""
    private var session: Session?
    private var receiverDisplay: ReceiverDisplay?
    var mainDisplay: ReceiverDisplay {
        let id = CGMainDisplayID()
        return ReceiverDisplay(id: id, bounds: CGDisplayBounds(id), rotation: CGDisplayRotation(id))
    }
    private var tracking: NSTrackingArea?
    private var permissionTimer: Timer?
    var hasPermission: Bool { CGPreflightPostEventAccess() }
    var secureInput: Bool {
        #if LAB_TESTING
        return false
        #else
        return IsSecureEventInputEnabled()
        #endif
    }
    private(set) var needsPermission = false
    private var receiverSetup: Bool {
        role == .receiver && mode == .desktop && [.opening, .showing, .consent].contains(scene)
    }
    private var tapStart: Surface.Zone?
    private var dropping = false
    private var pendingPoint: Frame?
    private var scheduled = false
    private var lastPointSent: TimeInterval = 0

    init(frame: NSRect, defaults: UserDefaults = .standard, peerStore: PeerStore = PeerStore()) {
        self.defaults = defaults
        book = DeviceBook(store: peerStore, defaults: defaults)
        desktopSide = defaults.string(forKey: Desk.sideKey).flatMap(DesktopSide.init(rawValue:)) ?? .right
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic views only") }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    var foreground: Bool {
        guard let w = window else { return false }
        return w.isKeyWindow && NSApp.isActive && !w.isMiniaturized && w.isVisible
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect:.zero, options:[.mouseEnteredAndExited,.mouseMoved,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }
    override func draw(_ dirtyRect: NSRect) { Paint.draw(self) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshControls()
    }
    deinit { permissionTimer?.invalidate(); reconnectTimer?.invalidate() }

    func restorePairing() {
        guard canForget else { return }
        do {
            try book.restore()
            if savedRole == nil { issue = "未找到已记住的设备，请重新配对。" }
            else { monitorUSB() }
        } catch {
            issue = "无法读取本机钥匙串，已暂停自动连接。请检查钥匙串后重新打开。"
        }
        refreshControls()
    }

    private func monitorUSB() {
        guard reconnectTimer == nil else { return }
        #if LAB_TESTING
        return // Tests drive the state machine with isolated loopback routes.
        #else
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self, !self.suspended, self.savedRole != nil, self.mode == .desktop else { return }
            let available = USBLink.available()
            if available.isEmpty { self.detachedUSB(); return }
            let slots = Set(available.map { String($0.index) })
            self.retries.retain(slots)
            for slot in Array(self.probes.keys) where !slots.contains(slot) { self.cancelProbe(slot) }
            guard self.readyForUSB else { return }
            if self.savedRole == .receiver && available.count != 1 {
                self.cancelProbes()
                return
            }
            guard self.links.count < (self.savedRole == .sender ? 2 : 1) else { return }
            for link in available where !self.links.contains(where: { $0.session.route.link == link }) {
                if let route = CableRoute(link) { self.tryReconnect(route) }
            }
        }
        timer.tolerance = 0.2
        reconnectTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        #endif
    }

    private var readyForUSB: Bool {
        !suspended && !paused && !managing && !menuTracking && !readingHelp && setup == nil && session == nil &&
        (scene == .home || scene == .live) && mode == .desktop &&
        (links.isEmpty || role == .sender && savedRole == .sender)
    }

    func detachedUSB() {
        retries.retain([])
        cancelProbes()
        if paused { resumeAutomatic() }
    }
    func resumeAutomatic() {
        paused = false
        retries.retain([])
        issue = ""
        refreshControls()
    }

    func tryReconnect(_ route: CableRoute) {
        let slot = route.slot
        guard readyForUSB, let target = savedRole, probes[slot] == nil,
              links.count + probes.count < (target == .sender ? 2 : 1),
              !links.contains(where: { $0.session.route.slot == slot }),
              retries.ready(slot, now: ProcessInfo.processInfo.systemUptime), route.current else { return }
        let options = book.candidates(target, excluding: Set(links.compactMap(\.id)))
        guard !options.isEmpty else { return }
        guard target != .receiver || hasPermission else {
            issue = "自动连接需要 B 的辅助功能权限。请在系统设置中允许 TwinDesk Lab。"
            needsDisplay = true
            return
        }
        guard target != .receiver || !secureInput else { return }
        let s = Session(route: route, role: target, mode: .desktop)
        let display = target == .receiver ? mainDisplay : nil
        probes[slot] = s
        s.update = { [weak self, weak s] update in
            guard let self, let s, self.probes[slot] === s else { return }
            guard self.readyForUSB && self.savedRole == target else { return self.cancelProbe(slot) }
            switch update {
            case .listening, .pairing: break
            case .prompt:
                guard target == .receiver, let display, display == self.mainDisplay, self.hasPermission, !self.secureInput,
                      s.route.current, let peer = s.authenticatedPeer, self.book.contains(peer),
                      let w = UInt16(exactly: display.bounds.width), w > 1,
                      let h = UInt16(exactly: display.bounds.height), h > 1 else { return self.cancelProbe(slot) }
                s.approveDesktop(width: w, height: h)
            case .active:
                guard let peer = s.authenticatedPeer, self.book.contains(peer), s.route.current,
                      !self.links.contains(where: { $0.id == peer.id }),
                      let card = self.book.cards.first(where: { $0.id == peer.id }),
                      target == .sender || (self.hasPermission && !self.secureInput && display == self.mainDisplay)
                else { return self.cancelProbe(slot) }
                self.probes[slot] = nil
                self.retries.clear(slot)
                self.receiverDisplay = display
                self.attach(s, card: card, side: card.side)
            case .closed(let reason):
                self.cancelProbe(slot)
                self.retries.failed(slot, now: ProcessInfo.processInfo.systemUptime)
                if reason.contains("验证失败") {
                    self.issue = "设备验证失败。请升级两端并检查配对记录，必要时重新配对。"
                    self.needsDisplay = true
                }
            case .display: self.cancelProbe(slot)
            }
        }
        s.reconnect(options)
    }

    private func cancelProbe(_ slot: String) {
        guard let s = probes.removeValue(forKey: slot) else { return }
        s.update = { _ in }
        s.stop()
    }

    private func cancelProbes() {
        for slot in Array(probes.keys) { cancelProbe(slot) }
    }

    private func attach(_ s: Session, card: DeviceCard?, side preferred: DesktopSide, warning: String = "") {
        guard links.isEmpty || (s.role == .sender && role == .sender && links.count == 1),
              !links.contains(where: { $0.session.route.slot == s.route.slot }) else {
            s.update = { _ in }
            s.stop()
            return
        }
        let conflict = links.first?.side == preferred
        let side = conflict ? preferred.opposite : preferred
        let temporary = s.role == .receiver ? "Mac A" : (links.isEmpty ? "Mac B" : "Mac C")
        role = s.role
        let current = DeskLink(session: s, card: card, side: side, background: backgroundEnabled,
                               temporaryName: temporary)
        let control = current.control
        control.canEnter = { [weak self, weak current] in
            guard let self, let current else { return false }
            return self.permitsEntry(current)
        }
        control.disconnectAll = { [weak self] in self?.emergencyStop(.capture) }
        control.changed = { [weak self, weak current] in
            guard let self, let current, self.links.contains(where: { $0 === current }) else { return }
            if !current.control.hint.isEmpty || self.issue.isEmpty {
                self.issue = current.control.hint
            } else if current.control.remote {
                self.issue = ""
            }
            self.tray?.update()
            self.needsDisplay = true
        }
        s.update = { [weak self, weak current] update in
            guard let self, let current, self.links.contains(where: { $0 === current }) else { return }
            switch update {
            case .display(let frame): current.control.receive(frame)
            case .closed(let reason): self.drop(current, reason: reason)
            default: current.session.stop("会话状态异常，请重新连接。")
            }
        }
        confirmPlacement = conflict
        links.append(current)
        desktopSide = links[0].side
        interfaceName = links[0].session.route.link.name
        paused = false
        scene = .live
        issue = ""
        control.start()
        if !warning.isEmpty { issue = warning }
        syncCapture()
        if conflict {
            issue = "已记住的摆放位置冲突，请确认左右顺序。确认之前暂停跨屏。"
            showWindow()
        } else if warning.isEmpty { hideAfterPairing(control) }
    }

    func permitsEntry(_ current: DeskLink) -> Bool {
        scene == .live && role == .sender && !capturePaused &&
        links.contains(where: { $0 === current }) &&
        !links.contains { $0 !== current && ($0.control.engaged || $0.control.remote) }
    }

    private var capturePaused: Bool {
        confirmPlacement || setup != nil || menuTracking || managing || readingHelp || suspended || scene != .live
    }

    private func syncCapture() {
        for link in links where link.control.configuring != capturePaused {
            link.control.configuring = capturePaused
        }
    }

    private func drop(_ link: DeskLink, reason: String) {
        links.removeAll { $0 === link }
        link.stop()
        // A provisional side is never an approved preference. Put the remaining
        // peer back on its saved edge before enabling capture after a conflict.
        if confirmPlacement, let remaining = links.first, let id = remaining.id,
           let saved = devices.first(where: { $0.id == id }), remaining.side != saved.side {
            remaining.move(to: saved.side)
        }
        confirmPlacement = false
        syncCapture()
        retries.failed(link.session.route.slot, now: ProcessInfo.processInfo.systemUptime, wasLive: true)
        if let other = links.first {
            desktopSide = other.side
            interfaceName = other.session.route.link.name
            issue = "\(link.name) 已断开，\(other.name) 仍可使用。"
        } else if session == nil && scene == .live {
            receiverDisplay = nil
            interfaceName = ""
            setup = nil
            if let backgroundAlert { window?.endSheet(backgroundAlert.window, returnCode: .abort) }
            if link.session.userStopped { paused = canForget }
            scene = .home
            issue = reason
        }
        refreshControls()
    }

    private func position(_ link: DeskLink, at side: DesktopSide) {
        link.move(to: side)
        if let id = link.id { book.place(id, at: side) }
    }

    private func swapSides() {
        guard links.count == 2, role == .sender else { return }
        links.forEach { $0.control.configuring = true }
        for link in links { position(link, at: link.side.opposite) }
        desktopSide = links[0].side
        confirmPlacement = false
        for link in links { link.control.configuring = capturePaused }
        syncCapture()
        refreshControls()
    }

    // Device management deliberately keeps capture suspended, even when an alert takes focus.
    var devices: [DeviceCard] { book.cards }
    private(set) var devicePage = 0
    var pageCards: [DeviceCard] { Array(devices.dropFirst(devicePage * 4).prefix(4)) }
    var managing = false {
        didSet { syncCapture(); refreshControls() }
    }
    var readingHelp = false {
        didSet { syncCapture() }
    }
    var menuTracking = false {
        didSet { syncCapture() }
    }
    var pairingExtra: Bool { !links.isEmpty && scene != .live }
    var activeShortcut: Bool { tray?.hasShortcut == true }

    func manage() {
        guard setup == nil, !readingHelp, mode == .desktop, scene == .home || scene == .live else { return }
        cancelProbes()
        devicePage = 0
        managing.toggle()
    }

    private func editDevice(_ id: String, forgetting: Bool) {
        guard let card = devices.first(where: { $0.id == id }), let window else { return }
        let alert = NSAlert()
        alert.messageText = forgetting ? "忘记「\(card.name)」？" : "为这台 Mac 命名"
        alert.informativeText = forgetting
            ? "此配对记录对应的连接会断开。若同一台 Mac 曾多次配对，请一并移除它的其他记录。"
            : "名称仅保存在本机，便于识别不同的桌面。最多 20 个字符。"
        let field = NSTextField(string: card.name)
        if !forgetting {
            field.frame.size = NSSize(width: 280, height: 25)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }
        alert.addButton(withTitle: forgetting ? "忘记设备" : "保存")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, self.managing, result == .alertFirstButtonReturn else { return }
            if forgetting { return self.forgetDevice(id) }
            guard self.book.rename(id, to: field.stringValue) else {
                self.issue = "请使用不同的名称，长度为 1 至 20 个字符。"
                self.needsDisplay = true
                return
            }
            let updated = self.devices.first { $0.id == id }
            if let updated { self.links.first { $0.id == id }?.name = updated.name }
            self.issue = ""
            self.refreshControls()
        }
    }

    func forgetDevice(_ id: String) {
        guard devices.contains(where: { $0.id == id }) else { return }
        cancelProbes()
        do {
            try book.forget(id)
            if let link = links.first(where: { $0.id == id }) { drop(link, reason: "") }
            devicePage = min(devicePage, max(0, (devices.count - 1) / 4))
            if devices.isEmpty { paused = false; managing = false }
            issue = "已忘记设备。"
        } catch {
            issue = "未能从钥匙串移除设备，请检查钥匙串后重试。"
        }
        refreshControls()
    }

    private func removeAllPairings() {
        do {
            try book.forgetAll()
            paused = false
            end("已忘记所有设备，自动连接已关闭。")
        } catch {
            issue = "未能从钥匙串删除配对记录。"
            needsDisplay = true
        }
    }

    private func manageButtons() -> [Button] {
        func action(_ x: Int, _ y: Int, _ w: Int, _ text: String, _ cmd: Action, _ primary: Bool = false) -> Button {
            Button(rect: NSRect(x: x, y: y, width: w, height: 34), name: text, action: cmd, primary: primary)
        }
        var buttons = [action(744, 26, 120, "完成", .manage, true)]
        for (idx, card) in pageCards.enumerated() {
            let y = 182 + idx * 66
            if card.role == .sender {
                let side = links.first { $0.id == card.id }?.side ?? card.side
                buttons.append(action(456,y,140,"移至" + side.opposite.title,.moveDevice(card.id)))
            }
            buttons.append(action(606,y,113,"重命名",.rename(card.id)))
            buttons.append(action(729,y,119,"忘记设备",.remove(card.id)))
        }
        if canForget { buttons.append(action(36,449,130,"忘记全部",.forget)) }
        if devices.count > 4 {
            if devicePage > 0 { buttons.append(action(648,449,98,"上一页",.page(-1))) }
            if (devicePage+1)*4 < devices.count { buttons.append(action(756,449,107,"下一页",.page(1))) }
        }
        if links.isEmpty, devices.contains(where: { $0.role != savedRole }) {
            buttons.append(action(608,110,256,"切换为 " + (savedRole == .sender ? "B" : "A") + " 自动连接",.switchRole))
        }
        return buttons
    }

    private func manageAction(_ action: Action) {
        switch action {
        case .manage: manage()
        case .forget:
            guard let window, canForget else { return }
            let alert = NSAlert()
            alert.messageText = "断开连接并忘记全部配对？"
            alert.informativeText = "此操作会删除本机保存的所有配对。下次使用需要重新输入配对码。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "断开并忘记全部")
            alert.beginSheetModal(for: window) { [weak self] result in
                guard let self, result == .alertSecondButtonReturn, self.managing else { return }
                self.removeAllPairings()
            }
        case .page(let delta):
            devicePage = max(0, min(max(0,(devices.count-1)/4), devicePage + delta))
        case .rename(let id): editDevice(id, forgetting: false)
        case .remove(let id): editDevice(id, forgetting: true)
        case .moveDevice(let id):
            guard let card = devices.first(where: { $0.id == id && $0.role == .sender }) else { return }
            if let current = links.first(where: { $0.id == id }) {
                if links.count == 2 { swapSides() }
                else {
                    position(current, at: current.side.opposite)
                    desktopSide = current.side
                }
            } else { book.place(id, at: card.side.opposite) }
        case .switchRole:
            guard links.isEmpty, let other = devices.first(where: { $0.role != savedRole }) else { return }
            book.select(other.role)
            paused = false
        default: break
        }
        refreshControls()
    }

    func refreshControls(permissionOnly: Bool = false) {
        let senderVisible = senderOptions && (foreground || setup == .inSettings || setup == .openingSettings)
        if !receiverSetup && !senderVisible {
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else if permissionTimer == nil {
            // Use the default run loop mode so a permission update can't
            // replace native buttons while AppKit is tracking a press.
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self else { return }
                if self.setup == .inSettings && self.foreground { self.regainedFocus() }
                else { self.refreshControls(permissionOnly: true) }
            }
        }
        let missing = receiverSetup && !hasPermission
        let requested = (senderOptions || awaitingApproval) && defaults.bool(forKey: Desk.backgroundKey)
        let authorized = (senderOptions || requested) && backgroundPermission
        let enabled = requested && authorized
        guard !permissionOnly || missing != needsPermission || enabled != backgroundEnabled ||
            authorized != backgroundAuthorized else { return }
        backgroundAuthorized = authorized
        if authorized && issue == Desk.permissionHint { issue = "" }
        needsPermission = missing
        if enabled != backgroundEnabled {
            backgroundEnabled = enabled
            links.forEach { $0.control.setBackgroundEnabled(enabled) }
        }
        if requested && !enabled {
            defaults.set(false, forKey: Desk.backgroundKey)
            issue = "辅助功能权限不可用，后台与快捷键已关闭。重新授权后请手动开启。"
        }
        needsDisplay = true
        tray?.update()
        guard let window else { return }
        for control in subviews.compactMap({ $0 as? DeskButton }) { control.removeFromSuperview() }
        for b in buttons {
            let control = DeskButton(b)
            control.target = self
            control.action = #selector(pressed(_:))
            addSubview(control)
        }
        switch scene {
        case .showing: window.title = needsPermission ? "TwinDesk Lab · 配对码已生成 · 待授权" : "TwinDesk Lab · 配对码已生成"
        case .consent: window.title = "TwinDesk Lab · 等待本机确认"
        case .opening: window.title = "TwinDesk Lab · 正在准备 USB 连接"
        case .enter: window.title = "TwinDesk Lab · 输入配对码"
        default: window.title = "TwinDesk Lab"
        }
    }
    @objc private func pressed(_ button: DeskButton) {
        guard button.superview === self else { return }
        window?.makeFirstResponder(self)
        act(button.spec.action)
    }
    func regainedFocus() {
        guard receiverSetup || senderOptions else { return }
        if setup == .inSettings && foreground {
            setup = nil
            if backgroundPermission && !backgroundEnabled {
                // Permission alone never opts A in. Show the final choice
                // without requiring the user to find the button again.
                issue = ""
                toggleBackground()
                return
            }
            issue = Desk.permissionHint
        }
        refreshControls(permissionOnly: true)
        needsDisplay = true // Reveal the code again after returning from Settings.
    }
    func confirmBackground(trusted: Bool, reply: @escaping (Bool) -> Void) {
        guard let window else { return reply(false) }
        let alert = NSAlert()
        alert.messageText = "在 A 使用其他应用时也能跨屏？"
        alert.informativeText = "开启「后台与快捷键」后，连接成功会自动收起窗口，可从菜单栏 ◼ 重新打开。双方确认连接且指针进入 B 时，A 才会把键鼠输入和快捷键发给 B。按 Esc 返回 A 即停止转发。A 会记住此选择。"
            + (trusted ? "\n\n辅助功能已授权，请确认开启。"
               : "\n\n请在「辅助功能」中允许当前这份 TwinDesk Lab，然后回来确认开启。若开关已开，请退出后从访达双击应用，避免直接运行内部启动文件。\n\n\(Bundle.main.bundleURL.path)")
        alert.addButton(withTitle: "仅前台使用")
        alert.addButton(withTitle: trusted ? "确认开启" : "打开辅助功能设置")
        if !trusted { alert.addButton(withTitle: "在访达中显示当前应用") }
        backgroundAlert = alert
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, self.backgroundAlert === alert else { return }
            self.backgroundAlert = nil
            if result == .alertThirdButtonReturn && !trusted && self.setup == .confirming {
                // Visiting Finder must not discard the entered digits or
                // restart capture while the user is reviewing the app.
                self.setup = .openingSettings
                self.refreshControls(permissionOnly: true)
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                return
            }
            reply(result == .alertSecondButtonReturn)
        }
    }
    func openBackgroundSettings() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return false }
        return NSWorkspace.shared.open(url)
    }
    func requestBackgroundFromMenu() {
        showWindow()
        guard senderOptions, !managing, !readingHelp, setup != .confirming,
              window?.attachedSheet == nil, !backgroundEnabled else { return }
        setup = nil
        issue = ""
        toggleBackground()
    }
    private func toggleBackground() {
        guard senderOptions, setup == nil else { return }
        if backgroundEnabled {
            defaults.set(false, forKey: Desk.backgroundKey)
            return refreshControls()
        }
        let trusted = backgroundPermission
        setup = .confirming
        confirmBackground(trusted: trusted) { [weak self] accepted in
            guard let self, self.setup == .confirming, self.senderOptions else { return }
            // Remember the choice even if the user prefers foreground only.
            self.defaults.set(false, forKey: Desk.backgroundKey)
            if accepted && !trusted {
                // The sheet itself can also trigger a focus change. Resume
                // switching only after a separate trip to Settings and back.
                self.setup = .openingSettings
                if self.openBackgroundSettings() {
                    self.refreshControls(permissionOnly: true)
                    return
                }
                self.issue = "请手动打开「系统设置 → 隐私与安全性 → 辅助功能」。"
            } else if accepted {
                if self.backgroundPermission { self.defaults.set(true, forKey: Desk.backgroundKey) }
                else { self.issue = "辅助功能权限已关闭，请重新授权后再开启。" }
            }
            self.refreshControls()
            self.setup = nil
            if self.backgroundEnabled, let control = self.desktop { self.hideAfterPairing(control) }
        }
    }
    // Only hide on a new approval or explicit opt-in. Input and focus
    // changes must never hide a window the user reopened from the menu.
    private func hideAfterPairing(_ control: DesktopControl) {
        DispatchQueue.main.async { [weak self, weak control] in
            guard let self, let control, self.links.contains(where: { $0.control === control }), self.shouldHideAfterPairing,
                  self.tray?.available == true, self.window != nil, self.setup == nil, !self.confirmPlacement, !self.managing, !self.readingHelp else { return }
            // Keep the sender setup window out of the way until the user
            // explicitly reopens it from the menu or Dock.
            if self.role == .sender { self.window?.orderOut(nil) }
            NSApp.hide(nil)
        }
    }
    func showWindow() {
        guard let window else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
    }
    var buttons: [Button] {
        if managing { return manageButtons() }
        func b(_ x: Int,_ y: Int,_ w: Int,_ txt: String,_ action: Action,_ primary: Bool = false) -> Button {
            Button(rect:NSRect(x:x,y:y,width:w,height:42),name:txt,action:action,primary:primary)
        }
        func placement(at y: Int) -> [Button] {
            guard senderOptions else { return [] }
            let target = pairingExtra ? "C" : (links.first?.name == "Mac C" ? "C" : "B")
            return [Button(rect: NSRect(x:196,y:y,width:114,height:32), name:target + " 在左侧",
                           action:.place(.left), primary:desktopSide == .left),
                    Button(rect: NSRect(x:322,y:y,width:114,height:32), name:target + " 在右侧",
                           action:.place(.right), primary:desktopSide == .right),
                    Button(rect: NSRect(x:460,y:y,width:244,height:32),
                           name:backgroundTitle,
                           action:.background, primary:backgroundEnabled)]
        }
        switch scene {
        case .home:
            var home = [b(59,375,354,"在 B 端生成配对码",.host,true),b(487,375,354,"在 A 端输入配对码",.join),
                        b(680,117,184,mode == .desktop ? "切换到窗口测试" : "切换到桌面控制",.toggleMode)]
            if mode == .desktop && canForget {
                home.append(b(705,446,159,"设备管理 · \(devices.count)",.manage))
                if paused { home.append(b(545,446,146,"恢复自动连接",.resume,true)) }
            }
            return home
        case .enter:
            if mode == .desktop {
                return placement(at:339) + [b(95,398,100,"返回",.stop), b(207,398,100,"清空",.clear),
                    b(319,398,210,"仅连接本次",.connect), b(541,398,264,pairingExtra ? "连接并记住 C" : "连接并记住 B",.connectRemember,true)]
            }
            return [b(176,375,130,"返回",.stop), b(320,375,130,"清空",.clear),
                    b(464,375,260,"确认并请求连接",.connect,true)]
        case .showing where needsPermission, .consent where needsPermission:
            return [b(117,375,140,scene == .showing ? "取消配对" : "拒绝",.stop),
                    b(271,375,212,"在访达中显示当前应用",.reveal),
                    b(497,375,286,"打开辅助功能设置",.permissions,true)]
        case .consent:
            if mode == .desktop {
                return [b(95,375,148,"拒绝",.stop), b(257,375,220,"仅允许本次",.allow),
                        b(491,375,314,"允许并记住 A",.allowRemember,true)]
            }
            return [b(195,375,180,"拒绝",.stop), b(391,375,314,mode == .desktop ? "允许 A 控制本机桌面" : "允许窗口内测试",.allow,true)]
        case .live:
            if mode == .window { return [b(718,22,146,"结束测试   esc",.stop)] }
            var actions = [b(718,22,146,links.count == 2 ? "全部断开" : "断开连接",.stop)]
            if canForget { actions.append(b(36,403,147,"设备管理",.manage)) }
            if role == .sender {
                if links.count == 2 {
                    actions.append(b(336,346,228,backgroundTitle,.background,backgroundEnabled))
                    actions.append(b(596,346,137,confirmPlacement ? "交换并确认" : "交换左右",.swap))
                    if confirmPlacement {
                        actions.append(b(336,403,228,"确认当前位置",.confirmPlacement,true))
                    } else {
                        actions.append(b(206,403,229,"←  控制左侧 Mac",.aim(.left),true))
                        actions.append(b(465,403,229,"控制右侧 Mac  →",.aim(.right),true))
                    }
                } else {
                    actions += placement(at: 352)
                    let label = desktopSide == .left ? "←  立即控制左侧 Mac" : "立即控制右侧 Mac  →"
                    actions.append(b(330,403,240,label,.control,true))
                    actions.append(b(670,403,194,"＋  添加另一台 Mac",.add))
                }
            }
            return actions
        default: return [b(347,375,206,"取消配对",.stop)]
        }
    }
    func emergencyStop(_ source: M240Metrics.EmergencySource) {
        // Only the first delivery can stop an active session. A late duplicate
        // must not re-pause automatic connection or cancel a fresh pairing.
        guard !links.isEmpty else { return }
        M240Controller.shared.metrics?.emergency(source)
        stopAll()
    }

    func stopAll() {
        // The socket can close between showing a menu and clicking Stop.
        // Keep the explicit pause effective even in that case.
        end("已断开所有连接")
        if canForget {
            paused = true
            issue = ""
            refreshControls()
        }
    }

    func end(_ message: String = "", pauseReconnect: Bool = true) {
        let s = session
        if canForget, !links.isEmpty {
            paused = pauseReconnect && links.contains { $0.session.route.current }
        }
        cancelProbes()
        let closing = links
        links.removeAll()
        closing.forEach { $0.stop() }
        confirmPlacement = false
        managing = false
        rememberOnApproval = false
        session = nil
        receiverDisplay = nil
        s?.update = { _ in }
        setup = nil
        if let backgroundAlert { window?.endSheet(backgroundAlert.window, returnCode: .abort) }
        s?.stop()
        scene = .home
        surface = Surface()
        issue = message
        code.removeAll()
        pendingPoint = nil
        dropping = false
        interfaceName = ""
        tapStart = nil
        needsDisplay = true
    }
    private func cancelPairing(_ message: String = "") {
        guard pairingExtra, let link = links.first else { return end(message, pauseReconnect: false) }
        session?.update = { _ in }
        session?.stop()
        session = nil
        rememberOnApproval = false
        setup = nil
        code.removeAll()
        interfaceName = link.session.route.link.name
        desktopSide = link.side
        scene = .live
        issue = message
        needsDisplay = true
    }

    func lostFocus() {
        if setup != nil {
            if setup == .openingSettings { setup = .inSettings }
            if scene == .enter { needsDisplay = true }
            return
        }
        if managing { return }
        if pairingExtra && !awaitingApproval { return cancelPairing() }
        if (desktop != nil && !pairingExtra) || (awaitingApproval && backgroundEnabled && backgroundPermission) { return }
        if receiverSetup { needsDisplay = true; return }
        if scene != .home { cancelPairing("窗口已离开前台，配对或测试已停止") }
    }
    func suspend() {
        suspended = true
        cancelProbes()
        if scene != .home {
            let wasPaused = paused
            end("系统会话或显示器状态已变化，控制已停止", pauseReconnect: false)
            paused = wasPaused
            refreshControls()
        }
    }
    func resumeAfterWake() { suspended = false }
    func displaysChanged() {
        guard scene != .home else { return }
        guard mode == .desktop else { return end("屏幕布局已改变，窗口测试已停止") }
        // A can rebuild its local layout. B's coordinates are tied to the
        // original main display, even if its replacement has the same size.
        if role == .sender {
            links.forEach { $0.control.displaysChanged() }
        } else if let receiverDisplay, receiverDisplay != mainDisplay {
            end("B 端主显示器已变化，请重新配对")
        }
    }
    private func open(_ role: Role, remember: Bool = false) {
        guard let invite = role == .receiver ? Invitation() : Invitation(raw:code) else {
            issue = "请完整输入 B 端显示的 \(Invitation.length) 位数字"
            return
        }
        let found = USBLink.available().filter { candidate in
            !links.contains { $0.session.route.link.index == candidate.index }
        }
        guard found.count == 1, let link = found.first, let route = CableRoute(link) else {
            if found.count > 1 { issue = "只保留本次要配对的 USB 线，连上后再添加另一台 Mac。" }
            else { issue = links.isEmpty ? USBLink.connectionHint() : "请把另一台 Mac 用第二根 USB 数据线直连到本机。" }
            needsDisplay = true
            return
        }
        pair(role,route:route,invite:invite,remember:remember)
    }
    func pair(_ role:Role, route:CableRoute, invite:Invitation, remember: Bool = false) {
        guard session == nil, foreground || (role == .receiver && mode == .desktop) else { return }
        guard !suspended, links.isEmpty || (links.count == 1 && role == .sender &&
              self.role == .sender && mode == .desktop && links[0].session.route.slot != route.slot) else { return }
        cancelProbes()
        interfaceName = route.link.name
        self.role = role
        rememberOnApproval = remember && role == .sender && mode == .desktop
        receiverDisplay = role == .receiver && mode == .desktop ? mainDisplay : nil
        let s = Session(route:route,role:role,mode:mode)
        session = s
        // The scene observer reads the current session to retain A's
        // background choice as soon as the connection request is sent.
        if role == .receiver { scene = .opening; code = invite.raw }
        else { scene = .dialing; code.removeAll() }
        s.update = { [weak self, weak s] u in
            guard let self, let s, self.session === s else { return }
            self.handle(u)
        }
        s.start(invite)
    }
    private func handle(_ u: SessionUpdate) {
        guard foreground || receiverSetup ||
              (awaitingApproval && backgroundEnabled && backgroundPermission)
        else { return cancelPairing("配对窗口已离开前台，请重新开始") }
        switch u {
        case .listening: scene = .showing
        case .pairing: scene = .waiting
        case .prompt: code.removeAll(); scene = .consent
        case .active:
            code.removeAll()
            if mode == .desktop, let s = session {
                guard role == .sender || (hasPermission && receiverDisplay == mainDisplay) else {
                    return cancelPairing("接收端权限或显示器已变化，请重新配对。")
                }
                self.session = nil
                var card: DeviceCard?
                var warning = ""
                if rememberOnApproval {
                    rememberOnApproval = false
                    do {
                        guard let credential = s.rememberedPeer else { throw CocoaError(.fileReadCorruptFile) }
                        try book.save(credential, side: desktopSide)
                        card = devices.first { $0.id == credential.id }
                        monitorUSB()
                    } catch PeerStoreError.full {
                        warning = "本次已连接。设备记录已满，请先移除不用的记录。"
                    } catch {
                        warning = "本次已连接，但钥匙串未保存设备。请在下次配对时重新记住。"
                    }
                }
                attach(s, card: card, side: desktopSide, warning: warning)
            } else {
                scene = .live
                surface = Surface()
                if let p = pointerInView(), NSEvent.pressedMouseButtons == 0 { move(p) }
            }
        case .display(let f):
            if scene == .live, role == .receiver { surface.receive(f) }
        case .closed(let msg): return cancelPairing(msg)
        }
        needsDisplay = true
    }
    func act(_ a: Action) {
        // Opening Settings may succeed without it ever becoming the key app.
        // A fresh click back in our own window must still work in that case.
        if (setup == .openingSettings || setup == .inSettings) && foreground { setup = nil }
        guard setup == nil || a == .stop else { return }
        guard foreground || (scene == .home && mode == .desktop && a == .host) ||
              a == .toggleMode || a == .stop else {
            issue = "请先激活 TwinDesk 窗口，再点击操作"
            needsDisplay = true
            return
        }
        issue = ""
        if managing { return manageAction(a) }
        if a == .manage { return manage() }
        if scene == .home && !probes.isEmpty { cancelProbes() }
        switch (scene,a) {
        case (.home,.resume) where savedRole != nil: resumeAutomatic()
        case (.home,.forget) where canForget:
            removeAllPairings()
        case (.live,.add) where links.count == 1 && role == .sender:
            cancelProbes()
            desktopSide = links[0].side.opposite
            code.removeAll()
            scene = .enter
        case (.live,.swap): swapSides()
        case (.live,.confirmPlacement):
            for link in links { position(link, at: link.side) }
            confirmPlacement = false
            syncCapture()
            refreshControls()
        case (.live,.aim(let side)):
            links.first { $0.side == side }?.control.enter()
        case (.home,.toggleMode): mode = mode == .desktop ? .window : .desktop
        case (.home,.host): open(.receiver)
        case (.home,.join):
            role = .sender
            scene = .enter
            code.removeAll()
            if senderOptions && defaults.object(forKey: Desk.backgroundKey) == nil {
                toggleBackground()
            }
        case (.enter,.background), (.live,.background): toggleBackground()
        case (.enter,.place(let side)), (.live,.place(let side)):
            guard mode == .desktop, role == .sender, desktopSide != side else { return }
            if pairingExtra && links.first?.side == side {
                issue = "这一侧已有设备，请选择另一侧。连接后可交换左右位置。"
                return
            }
            desktopSide = side
            if !pairingExtra { defaults.set(side.rawValue, forKey: Desk.sideKey) }
            if scene == .live, links.count == 1 { position(links[0], at: side) }
            refreshControls()
        case (.enter,.clear): code.removeAll()
        case (.enter,.connect): open(.sender)
        case (.enter,.connectRemember) where mode == .desktop: open(.sender, remember:true)
        case (_,.reveal) where needsPermission:
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        case (_,.permissions) where needsPermission:
            if !hasPermission && !CGRequestPostEventAccess(),
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            refreshControls(permissionOnly: true)
        case (.consent,.allowRemember) where mode == .desktop, (.consent,.allow) where mode == .desktop:
            guard hasPermission else { return refreshControls(permissionOnly: true) }
            rememberOnApproval = a == .allowRemember
            approveDesktop()
        case (.consent,.allow): session?.approve()
        case (.live,.control): desktop?.enter()
        case (_,.stop) where pairingExtra: cancelPairing()
        case (_,.stop): end()
        default: break
        }
        needsDisplay = true
    }

    private func approveDesktop() {
        guard !secureInput else {
            issue = "正在使用安全输入，请离开密码输入框再确认。"
            needsDisplay = true
            return
        }
        guard let display = receiverDisplay, display == mainDisplay,
              let width = UInt16(exactly: display.bounds.width), width > 1,
              let height = UInt16(exactly: display.bounds.height), height > 1 else {
            return end("请检查主显示器后重新配对")
        }
        session?.approveDesktop(width: width, height: height)
    }

    // One in-flight cursor sample per display tick. Never delay a key,
    // click or exit behind an unsent movement.
    private func flush() {
        guard let frame = pendingPoint else { return }
        pendingPoint = nil
        guard foreground, scene == .live, role == .sender else { return }
        lastPointSent = ProcessInfo.processInfo.systemUptime
        session?.send(frame)
    }
    private func move(_ point: NSPoint) {
        guard mode == .window, foreground, scene == .live, role == .sender else { return }
        let rect = Self.canvas
        let old = surface.zone
        let f = surface.move((point.x-rect.minX)/rect.width,(point.y-rect.minY)/rect.height)
        if let f {
            if f == .leave { pendingPoint = nil; session?.send(f) }
            else {
                pendingPoint = f
                if old != .b || ProcessInfo.processInfo.systemUptime - lastPointSent >= 1.0/55 { flush() }
                else if !scheduled {
                    scheduled = true
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.018) { [weak self] in
                        self?.scheduled = false
                        self?.flush()
                    }
                }
            }
        }
        needsDisplay = true
    }
    private func input(_ frame: Frame) {
        guard scene == .live, role == .sender, foreground, !dropping else { return }
        flush()
        if let f = surface.local(frame) { session?.send(f) }
        needsDisplay = true
    }
    private func position(_ e: NSEvent) -> NSPoint { convert(e.locationInWindow,from:nil) }
    func pointerInView() -> NSPoint? {
        guard let window else { return nil }
        return convert(window.mouseLocationOutsideOfEventStream,from:nil)
    }
    override func mouseMoved(with e: NSEvent) {
        let p = position(e)
        if NSEvent.pressedMouseButtons == 0 {
            dropping = false
            move(p)
        } else { move(.zero) }
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with:e) }
    override func mouseExited(with e: NSEvent) { move(.zero); needsDisplay = true }
    override func mouseDown(with e: NSEvent) {
        guard window?.makeFirstResponder(self) == true, foreground else { return }
        let p = position(e)
        dropping = false
        move(p)
        tapStart = surface.zone
    }
    override func mouseDragged(with e: NSEvent) { dropping = true; move(.zero) }
    override func mouseUp(with e: NSEvent) {
        defer { dropping = false; tapStart = nil }
        let p = position(e)
        if scene == .live && mode == .window {
            move(p)
            if let tapStart, !dropping, tapStart == surface.zone { input(.tap) }
        }
    }
    // An app-directed Esc can bypass the global event tap, or arrive
    // after that tap already returned control. Consume both cases without
    // closing the paired session. Only an engaged sender has work to undo.
    private func consumeDesktopEscape() -> Bool {
        guard mode == .desktop, role == .sender, scene == .live, !managing else { return false }
        links.first(where: { $0.control.engaged })?.control.returnLocal()
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if !consumeDesktopEscape() { super.cancelOperation(sender) }
    }

    // A key directed to the main window can bypass both Carbon and the
    // session tap. AppKit normally offers Command chords as key equivalents.
    private func consumeEmergency(_ e: NSEvent) -> Bool {
        guard e.type == .keyDown, !e.isARepeat,
              DesktopHandoff.emergencyKey(code: Int64(e.keyCode),
                  flags: CGEventFlags(rawValue: UInt64(e.modifierFlags.rawValue))),
              foreground, mode == .desktop, role == .sender, scene == .live, !links.isEmpty else { return false }
        emergencyStop(.directed)
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        consumeEmergency(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with e: NSEvent) {
        if consumeEmergency(e) { return }
        if e.keyCode == kVK_Escape, consumeDesktopEscape() { return }
        guard foreground, setup == nil else { return }
        if e.keyCode == kVK_Escape {
            if managing { manage() } else if pairingExtra { cancelPairing() } else { end() }
            return
        }
        guard !managing else { return }
        guard !e.isARepeat, e.modifierFlags.intersection([.command,.control,.option,.function]).isEmpty else { return }
        guard let chars = e.characters, chars.utf8.count == 1, let byte = chars.utf8.first else {
            if scene == .enter { issue = "配对码只能输入数字 0 到 9"; needsDisplay = true }
            return
        }
        if scene == .enter {
            issue = ""
            switch byte {
            case 127,8: if !code.isEmpty { code.removeLast() }
            case 13,10,3: act(.connect)
            case 48...57:
                if code.count < Invitation.length { code.append(byte) }
                else { issue = "配对码已填满，按退格键可修改" }
            default: issue = "配对码只能输入数字 0 到 9"
            }
            needsDisplay = true
        } else if mode == .window, scene == .live, role == .sender, let s = Sample.symbol(for:byte) {
            // Recheck the local cursor location in this window to reject keys
            // after a mouse exit even if its tracking event was delayed.
            guard let p = pointerInView(), NSEvent.pressedMouseButtons == 0 else { return }
            guard Self.canvas.contains(p) else { move(.zero); return }
            move(p)
            input(.symbol(s))
        }
    }
}

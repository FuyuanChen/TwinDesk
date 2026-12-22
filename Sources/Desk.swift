import AppKit
import ApplicationServices

enum Scene { case home, enter, opening, showing, dialing, waiting, consent, live }
enum Action: Equatable {
    case host, join, connect, allow, clear, stop, toggleMode, control, permissions, reveal
    case place(DesktopSide), background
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
    }
    required init?(coder: NSCoder) { fatalError("Programmatic buttons only") }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        switch spec.action {
        case .allow, .control, .place, .background: return false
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
    private(set) var desktopSide: DesktopSide
    private(set) var backgroundEnabled = false
    private enum Setup { case confirming, openingSettings, inSettings }
    private var setup: Setup? {
        didSet { desktop?.configuring = setup != nil }
    }
    private var backgroundAlert: NSAlert?
    var backgroundPermission: Bool { AXIsProcessTrusted() }
    var senderOptions: Bool {
        mode == .desktop && role == .sender && (scene == .enter || scene == .live)
    }
    var scene = Scene.home { didSet { refreshControls() } }
    var mode = Mode.desktop { didSet { refreshControls() } }
    private(set) var desktop: DesktopControl?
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
    private(set) var needsPermission = false
    private var receiverSetup: Bool {
        role == .receiver && mode == .desktop && [.opening, .showing, .consent].contains(scene)
    }
    private var tapStart: Surface.Zone?
    private var dropping = false
    private var pendingPoint: Frame?
    private var scheduled = false
    private var lastPointSent: TimeInterval = 0

    init(frame: NSRect, defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
    deinit { permissionTimer?.invalidate() }

    func refreshControls(permissionOnly: Bool = false) {
        if !receiverSetup {
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else if permissionTimer == nil {
            // Use the default run loop mode so a permission update can't
            // replace native buttons while AppKit is tracking a press.
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.refreshControls(permissionOnly: true)
            }
        }
        let missing = receiverSetup && !hasPermission
        let requested = senderOptions && defaults.bool(forKey: Desk.backgroundKey)
        let enabled = requested && backgroundPermission
        if requested && !enabled {
            defaults.set(false, forKey: Desk.backgroundKey)
            issue = "辅助功能权限不可用，后台与快捷键已关闭。重新授权后请手动开启。"
        }
        guard !permissionOnly || missing != needsPermission || enabled != backgroundEnabled else { return }
        needsPermission = missing
        if enabled != backgroundEnabled {
            backgroundEnabled = enabled
            desktop?.setBackgroundEnabled(enabled)
        }
        needsDisplay = true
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
            issue = backgroundPermission ? "辅助功能已授权。请再点击「开启后台与快捷键」确认。"
                                         : "尚未获得辅助功能权限。你仍可使用前台控制。"
        }
        refreshControls(permissionOnly: true)
        needsDisplay = true // Reveal the code again after returning from Settings.
    }
    func confirmBackground(trusted: Bool, reply: @escaping (Bool) -> Void) {
        guard let window else { return reply(false) }
        let alert = NSAlert()
        alert.messageText = trusted ? "开启后台与快捷键？" : "需要在 A 端授予辅助功能权限"
        alert.informativeText = "双方确认连接后，仅当指针移到 B 时，TwinDesk 才会从 A 的其他应用接管键鼠，将输入和快捷键发给 B。按 Esc 返回 A 即停止转发。A 会记住此选择。"
            + (trusted ? "" : "\n\n请在辅助功能列表中开启 TwinDesk Lab。若列表里没有，请点「＋」添加「应用程序」中的 TwinDesk Lab。返回后再点「开启后台与快捷键」确认。")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: trusted ? "确认开启" : "打开辅助功能设置")
        backgroundAlert = alert
        alert.beginSheetModal(for: window) { [weak self] result in
            self?.backgroundAlert = nil
            reply(result == .alertSecondButtonReturn)
        }
    }
    func openBackgroundSettings() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return false }
        return NSWorkspace.shared.open(url)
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
            if accepted && !trusted {
                // The sheet itself can also trigger a focus change. Resume
                // switching only after a separate trip to Settings and back.
                self.setup = .openingSettings
                if self.openBackgroundSettings() { return }
                self.issue = "请手动打开「系统设置 → 隐私与安全性 → 辅助功能」。"
            } else if accepted {
                if self.backgroundPermission { self.defaults.set(true, forKey: Desk.backgroundKey) }
                else { self.issue = "辅助功能权限已关闭，请重新授权后再开启。" }
            }
            self.refreshControls()
            self.setup = nil
        }
    }
    var buttons: [Button] {
        func b(_ x: Int,_ y: Int,_ w: Int,_ txt: String,_ action: Action,_ primary: Bool = false) -> Button {
            Button(rect:NSRect(x:x,y:y,width:w,height:42),name:txt,action:action,primary:primary)
        }
        func placement(at y: Int) -> [Button] {
            guard senderOptions else { return [] }
            return [Button(rect: NSRect(x:216,y:y,width:114,height:32), name:"B 在左侧",
                           action:.place(.left), primary:desktopSide == .left),
                    Button(rect: NSRect(x:342,y:y,width:114,height:32), name:"B 在右侧",
                           action:.place(.right), primary:desktopSide == .right),
                    Button(rect: NSRect(x:480,y:y,width:204,height:32),
                           name:backgroundEnabled ? "关闭后台与快捷键" : "开启后台与快捷键",
                           action:.background, primary:backgroundEnabled)]
        }
        switch scene {
        case .home:
            return [b(59,375,354,"在 B 端生成配对码",.host,true),b(487,375,354,"在 A 端输入配对码",.join),
                    b(680,117,184,mode == .desktop ? "切换到窗口测试" : "切换到桌面控制",.toggleMode)]
        case .enter:
            let y = mode == .desktop ? 398 : 375
            return placement(at: 339) + [b(176,y,130,"返回",.stop), b(320,y,130,"清空",.clear),
                                         b(464,y,260,"确认并请求连接",.connect,true)]
        case .showing where needsPermission, .consent where needsPermission:
            return [b(117,375,140,scene == .showing ? "取消配对" : "拒绝",.stop),
                    b(271,375,212,"在访达中显示当前应用",.reveal),
                    b(497,375,286,"打开辅助功能设置",.permissions,true)]
        case .consent:
            return [b(195,375,180,"拒绝",.stop), b(391,375,314,mode == .desktop ? "允许 A 控制本机桌面" : "允许窗口内测试",.allow,true)]
        case .live:
            if mode == .window { return [b(718,22,146,"结束测试   esc",.stop)] }
            var actions = [b(718,22,146,"断开连接",.stop)]
            if role == .sender {
                actions += placement(at: 356)
                let label = desktopSide == .left ? "←  立即控制 Mac B" : "立即控制 Mac B  →"
                actions.append(b(330,408,240,label,.control,true))
            }
            return actions
        default: return [b(347,375,206,"取消配对",.stop)]
        }
    }
    func end(_ message: String = "") {
        let s = session
        session = nil
        receiverDisplay = nil
        s?.update = { _ in }
        desktop?.stop()
        desktop = nil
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
    func lostFocus() {
        if setup != nil {
            if setup == .openingSettings { setup = .inSettings }
            if scene == .enter { needsDisplay = true }
            return
        }
        if desktop != nil { return }
        if receiverSetup { needsDisplay = true; return }
        if scene != .home { end("窗口已离开前台，测试已停止") }
    }
    func suspend() {
        if scene != .home { end("系统会话或显示器状态已变化，请重新配对") }
    }
    func displaysChanged() {
        guard scene != .home else { return }
        guard mode == .desktop else { return suspend() }
        // A can rebuild its local layout. B's coordinates are tied to the
        // original main display, even if its replacement has the same size.
        if role == .sender {
            desktop?.displaysChanged()
        } else if let receiverDisplay, receiverDisplay != mainDisplay {
            end("B 端主显示器已变化，请重新配对")
        }
    }
    private func open(_ role: Role) {
        guard let invite = role == .receiver ? Invitation() : Invitation(raw:code) else {
            issue = "请完整输入 B 端显示的 \(Invitation.length) 位数字"
            return
        }
        let found = USBLink.available()
        guard found.count == 1, let link = found.first, let route = CableRoute(link) else {
            issue = USBLink.connectionHint()
            return
        }
        pair(role,route:route,invite:invite)
    }
    func pair(_ role:Role, route:CableRoute, invite:Invitation) {
        guard session == nil, foreground || (role == .receiver && mode == .desktop) else { return }
        interfaceName = route.link.name
        self.role = role
        receiverDisplay = role == .receiver && mode == .desktop ? mainDisplay : nil
        if role == .receiver { scene = .opening; code = invite.raw }
        else { scene = .dialing; code.removeAll() }
        let s = Session(route:route,role:role,mode:mode)
        session = s
        s.update = { [weak self, weak s] u in
            guard let self, let s, self.session === s else { return }
            self.handle(u)
        }
        s.start(invite)
    }
    private func handle(_ u: SessionUpdate) {
        guard foreground || receiverSetup || desktop != nil else { return end("配对窗口已离开前台，请重新开始") }
        switch u {
        case .listening: scene = .showing
        case .pairing: scene = .waiting
        case .prompt: code.removeAll(); scene = .consent
        case .active:
            code.removeAll()
            scene = .live
            if mode == .desktop, let session {
                let control = DesktopControl(session: session, side: desktopSide, backgroundEnabled: backgroundEnabled)
                control.changed = { [weak self, weak control] in
                    self?.issue = control?.hint ?? ""
                    self?.needsDisplay = true
                }
                desktop = control
                control.start()
            } else {
                surface = Surface()
                if let p = pointerInView(), NSEvent.pressedMouseButtons == 0 { move(p) }
            }
        case .display(let f):
            if let desktop { return desktop.receive(f) }
            if scene == .live, role == .receiver { surface.receive(f) }
        case .closed(let msg): return end(msg)
        }
        needsDisplay = true
    }
    func act(_ a: Action) {
        guard setup == nil || a == .stop else { return }
        guard foreground || (scene == .home && mode == .desktop && a == .host) ||
              a == .toggleMode || a == .stop else {
            issue = "请先激活 TwinDesk 窗口，再点击操作"
            needsDisplay = true
            return
        }
        issue = ""
        switch (scene,a) {
        case (.home,.toggleMode): mode = mode == .desktop ? .window : .desktop
        case (.home,.host): open(.receiver)
        case (.home,.join): role = .sender; scene = .enter; code.removeAll()
        case (.enter,.background), (.live,.background): toggleBackground()
        case (.enter,.place(let side)), (.live,.place(let side)):
            guard mode == .desktop, role == .sender, desktopSide != side else { return }
            desktopSide = side
            defaults.set(side.rawValue, forKey: Desk.sideKey)
            desktop?.setSide(side)
            refreshControls()
        case (.enter,.clear): code.removeAll()
        case (.enter,.connect): open(.sender)
        case (_,.reveal) where needsPermission:
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        case (_,.permissions) where needsPermission:
            if !hasPermission && !CGRequestPostEventAccess(),
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            refreshControls(permissionOnly: true)
        case (.consent,.allow) where mode == .desktop:
            guard hasPermission else { return refreshControls(permissionOnly: true) }
            guard let display = receiverDisplay, display == mainDisplay,
                  let width = UInt16(exactly: display.bounds.width), width > 1,
                  let height = UInt16(exactly: display.bounds.height), height > 1 else {
                return end("请检查主显示器后重新配对")
            }
            session?.approveDesktop(width: width, height: height)
        case (.consent,.allow): session?.approve()
        case (.live,.control): desktop?.enter()
        case (_,.stop): end()
        default: break
        }
        needsDisplay = true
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
    override func keyDown(with e: NSEvent) {
        guard foreground, setup == nil else { return }
        if e.keyCode == 53 { end(); return }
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

import AppKit

enum Scene { case home, enter, opening, showing, dialing, waiting, consent, live }
enum Action { case host, join, connect, allow, clear, stop }
struct Button {
    let rect: NSRect
    let name: String
    let action: Action
    let primary: Bool
}

// No event monitors. A normal first responder in a single, foreground window
// handles AppKit events. A virtual pointer never leaves our own drawing.
class Desk: NSView {
    static let size = NSSize(width: 900, height: 570)
    static let canvas = NSRect(x:36,y:159,width:828,height:306)
    var scene = Scene.home
    var role = Role.sender
    var code = [UInt8]()
    var surface = Surface()
    var issue = ""
    var interfaceName = ""
    private var session: Session?
    private var tracking: NSTrackingArea?
    private var hover: Action?
    private var hold: Action?
    private var tapStart: Surface.Zone?
    private var dropping = false
    private var pendingPoint: Frame?
    private var scheduled = false
    private var lastPointSent: TimeInterval = 0

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    var foreground: Bool {
        guard let w = window else { return false }
        return w.isKeyWindow && NSApp.isActive && !w.isMiniaturized && w.isVisible && w.firstResponder === self
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect:.zero, options:[.mouseEnteredAndExited,.mouseMoved,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }
    override func draw(_ dirtyRect: NSRect) { Paint.draw(self, hovered:hover) }
    var buttons: [Button] {
        func b(_ x: Int,_ y: Int,_ w: Int,_ txt: String,_ action: Action,_ primary: Bool = false) -> Button {
            Button(rect:NSRect(x:x,y:y,width:w,height:42),name:txt,action:action,primary:primary)
        }
        switch scene {
        case .home:
            return [b(59,375,354,"在 B 端生成配对码",.host,true),b(487,375,354,"在 A 端输入配对码",.join)]
        case .enter:
            return [b(176,375,130,"返回",.stop), b(320,375,130,"清空",.clear), b(464,375,260,"确认并请求连接",.connect,true)]
        case .consent:
            return [b(195,375,180,"拒绝",.stop), b(391,375,314,"允许窗口内测试",.allow,true)]
        case .live: return [b(718,22,146,"结束测试   esc",.stop)]
        default: return [b(347,375,206,"取消配对",.stop)]
        }
    }
    func end(_ message: String = "") {
        let s = session
        session = nil
        s?.update = { _ in }
        s?.stop()
        scene = .home
        surface = Surface()
        issue = message
        code.removeAll()
        pendingPoint = nil
        dropping = false
        interfaceName = ""
        hover = nil
        hold = nil
        tapStart = nil
        needsDisplay = true
    }
    func lostFocus() {
        if scene != .home { end("窗口已离开前台，测试已停止") }
    }
    private func open(_ role: Role) {
        let found = USBLink.available()
        guard found.count == 1, let link = found.first, let route = CableRoute(link) else {
            issue = found.count > 1 ? "检测到多条 USB 网络链路，请只保留一条测试连接" : "未找到可用的 Apple USB 网络接口，请检查数据线和两端的网络状态"
            return
        }
        guard let invite = role == .receiver ? Invitation(address:link.address) : Invitation(raw:code) else {
            issue = "配对码不完整或有误，请对照 B 端窗口检查"
            return
        }
        pair(role,route:route,invite:invite)
    }
    func pair(_ role:Role, route:CableRoute, invite:Invitation) {
        guard foreground, session == nil else { return }
        interfaceName = route.link.name
        self.role = role
        if role == .receiver { scene = .opening; code = invite.raw }
        else { scene = .dialing; code.removeAll() }
        let s = Session(route:route,role:role)
        session = s
        s.update = { [weak self, weak s] u in
            guard let self, let s, self.session === s else { return }
            self.handle(u)
        }
        s.start(invite)
    }
    private func handle(_ u: SessionUpdate) {
        guard foreground else { return end("窗口已离开前台，测试已停止") }
        switch u {
        case .listening: scene = .showing
        case .pairing: scene = .waiting
        case .prompt: code.removeAll(); scene = .consent
        case .active:
            code.removeAll()
            scene = .live
            surface = Surface()
            if let p = pointerInView(), NSEvent.pressedMouseButtons == 0 { move(p) }
        case .display(let f):
            if scene == .live, role == .receiver { surface.receive(f) }
        case .closed(let msg): return end(msg)
        }
        needsDisplay = true
    }
    func act(_ a: Action) {
        guard foreground else { return }
        issue = ""
        switch (scene,a) {
        case (.home,.host): open(.receiver)
        case (.home,.join): scene = .enter; code.removeAll()
        case (.enter,.clear): code.removeAll()
        case (.enter,.connect): open(.sender)
        case (.consent,.allow): session?.approve()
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
        guard foreground, scene == .live, role == .sender else { return }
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
    private func button(_ p: NSPoint) -> Action? { buttons.first { $0.rect.contains(p) }?.action }
    override func mouseMoved(with e: NSEvent) {
        let p = position(e)
        let newHover = button(p)
        if newHover != hover { hover = newHover; needsDisplay = true }
        if NSEvent.pressedMouseButtons == 0 {
            dropping = false
            move(p)
        } else { move(.zero) }
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with:e) }
    override func mouseExited(with e: NSEvent) { hover = nil; move(.zero); needsDisplay = true }
    override func mouseDown(with e: NSEvent) {
        guard window?.makeFirstResponder(self) == true, foreground else { return }
        let p = position(e)
        hold = button(p)
        dropping = false
        move(p)
        tapStart = surface.zone
    }
    override func mouseDragged(with e: NSEvent) { dropping = true; hold = nil; move(.zero) }
    override func mouseUp(with e: NSEvent) {
        defer { hold = nil; dropping = false; tapStart = nil }
        let p = position(e)
        if let a = hold, a == button(p), !dropping { act(a); return }
        if scene == .live {
            move(p)
            if let tapStart, !dropping, tapStart == surface.zone { input(.tap) }
        }
    }
    override func keyDown(with e: NSEvent) {
        guard foreground else { return }
        if e.keyCode == 53 { end(); return }
        guard !e.isARepeat, e.modifierFlags.intersection([.command,.control,.option,.function]).isEmpty,
              let chars = e.characters, chars.utf8.count == 1, let byte = chars.utf8.first else { return }
        if scene == .enter {
            issue = ""
            switch byte {
            case 127,8: if !code.isEmpty { code.removeLast() }
            case 13,10: act(.connect)
            case 32,45: break
            default:
                let ascii = (97...122).contains(byte) ? byte-32 : byte
                if code.count < 30, Invitation.alphabet.contains(ascii) { code.append(ascii) }
                else { issue = "请按顺序输入 30 位配对码，不含 I、O、0、1" }
            }
            needsDisplay = true
        } else if scene == .live, role == .sender, let s = Sample.symbol(for:byte) {
            // Recheck the local cursor location in this window to reject keys
            // after a mouse exit even if its tracking event was delayed.
            guard let p = pointerInView(), NSEvent.pressedMouseButtons == 0 else { return }
            guard Self.canvas.contains(p) else { move(.zero); return }
            move(p)
            input(.symbol(s))
        }
    }
}

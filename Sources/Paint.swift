import AppKit
private typealias C = NSColor
private typealias R = NSRect
private extension NSColor {
    convenience init(_ hex: Int) {
        self.init(srgbRed:CGFloat((hex >> 16) & 255)/255, green:CGFloat((hex >> 8) & 255)/255, blue:CGFloat(hex & 255)/255, alpha:1)
    }
}
enum Paint {
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"
    private static let bg = C(0x10141b), panel = C(0x191f29), edge = C(0x303846), ink = C(0xf2f5fa)
    private static let dim = C(0xaebace), mint = C(0x7df1d1), ice = C(0xb0bfff)
    private static func rect(_ box: R,_ r: CGFloat,_ c: C,stroke: C? = nil,thickness: CGFloat = 1) {
        let p = NSBezierPath(roundedRect:box,xRadius:r,yRadius:r)
        c.setFill(); p.fill()
        if let stroke { stroke.setStroke(); p.lineWidth = thickness; p.stroke() }
    }
    private static func label(_ s: String,_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ size: CGFloat,_ color: C,_ weight: NSFont.Weight = .regular,_ align: NSTextAlignment = .left,_ mono: Bool = false) {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byTruncatingTail
        let font: NSFont = mono ? .monospacedSystemFont(ofSize:size,weight:weight) : .systemFont(ofSize:size,weight:weight)
        let attrs: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:color,.paragraphStyle:p]
        (s as NSString).draw(in:R(x:x,y:y,width:w,height:ceil(size * 1.6)),withAttributes:attrs)
    }
    private static func center(_ s: String,_ y: CGFloat,_ size: CGFloat,_ c:C,_ w:NSFont.Weight = .regular) {
        label(s,30,y,840,size,c,w,.center)
    }
    private static func dot(_ x: CGFloat,_ y: CGFloat,_ s:CGFloat,_ c:C) {
        c.setFill(); NSBezierPath(ovalIn:R(x:x-s/2,y:y-s/2,width:s,height:s)).fill()
    }
    private static func pointer(_ x:CGFloat,_ y:CGFloat,_ scale:CGFloat,_ tint:C) {
        let p = NSBezierPath()
        p.move(to:.init(x:x,y:y))
        let pts: [(CGFloat,CGFloat)] = [(1,26),(8,20),(13,31),(19,28),(13,18),(23,17)]
        for (u,v) in pts { p.line(to:.init(x:x+u*scale,y:y+v*scale)) }
        p.close(); p.lineJoinStyle = .round; p.lineWidth = max(1.7,2.7*scale)
        bg.setStroke(); p.stroke(); tint.setFill(); p.fill()
    }
    private static func logo(_ x:CGFloat,_ y:CGFloat) {
        rect(R(x:x,y:y,width:18,height:24),4,mint)
        rect(R(x:x+21,y:y,width:18,height:24),4,ice)
        pointer(x+14,y+9,0.7,ink)
    }
    private static func laptop(_ x:CGFloat,_ y:CGFloat,_ color:C,_ live:Bool) {
        rect(R(x:x,y:y,width:96,height:62),7,bg,stroke:color,thickness:1.7)
        let r = R(x:x+4,y:y+4,width:88,height:54)
        NSGradient(starting:color.withAlphaComponent(0.48), ending:color.withAlphaComponent(0.07))?.draw(in:r,angle:55)
        for i in 0..<3 {
            let layer = NSBezierPath()
            layer.move(to:.init(x:r.minX,y:r.maxY))
            for k in 0...44 {
                let t = CGFloat(k)/44
                let h = 24 - CGFloat(i*7) + 6*sin(t*5+CGFloat(i)*1.67)
                layer.line(to:.init(x:r.minX+88*t,y:r.maxY-h))
            }
            layer.line(to:.init(x:r.maxX,y:r.maxY)); layer.close()
            color.withAlphaComponent(0.24).setFill(); layer.fill()
        }
        rect(R(x:x-8,y:y+64,width:112,height:4),2,color)
        if live { pointer(x+41,y+18,0.8,ink) }
        else { dot(x+48,y+31,20,bg); dot(x+48,y+31,8,color) }
    }
    static func button(_ b: Button, in box: NSRect, highlighted: Bool) {
        let option: String?
        switch b.action {
        case .place(let side): option = side == .left ? "←  " + b.name : b.name + "  →"
        case .background:
            let tint = b.primary ? mint : C(0xffc594)
            let fill = b.primary ? C(0x193833) : C(0x302720)
            rect(box.insetBy(dx:0.5,dy:0.5),8,highlighted ? C(0x364150) : fill,stroke:tint.withAlphaComponent(0.7))
            label(b.name,box.minX+6,box.midY-10,box.width-58,14,tint,.semibold,.center)
            let track = R(x:box.maxX-51,y:box.midY-9,width:34,height:18)
            rect(track,9,b.primary ? mint : C(0x756457))
            dot(b.primary ? track.maxX-9 : track.minX+9,track.midY,14,b.primary ? bg : ink)
            return
        default: option = nil
        }
        if let option {
            let foreground = b.primary ? mint : dim
            let fill = b.primary ? C(0x193833) : (highlighted ? C(0x303b4b) : panel)
            rect(box.insetBy(dx:0.5,dy:0.5),8,fill,stroke:b.primary ? mint : edge)
            label(option,box.minX,box.midY-10,box.width,14,foreground,.semibold,.center)
            return
        }
        let c = b.primary ? (highlighted ? C(0xa9fbe4) : mint) : (highlighted ? C(0x374457) : C(0x293343))
        rect(box.insetBy(dx:0.5,dy:0.5),10,c,stroke:b.primary ? nil : edge)
        label(b.name,box.minX,box.midY-11,box.width,15,b.primary ? bg : ink,.semibold,.center)
    }
    static func draw(_ v:Desk) {
        let desktop = v.mode == .desktop
        let mode = desktop ? "桌面控制" : "窗口测试"
        rect(v.bounds,0,bg)
        logo(36,30)
        label("TwinDesk",89,25,138,24,ink,.bold)
        label(version,218,34,60,13,mint,.bold,.left,true)
        if !v.managing && v.scene != .live {
            dot(686,43,7,v.scene == .home || v.scene == .enter ? dim : mint)
            label("USB-C   /   " + mode,695,32,169,14,dim,.medium,.center)
        }
        rect(R(x:36,y:85,width:828,height:1),0,edge)
        if v.managing {
            management(v)
        } else {
            switch v.scene {
            case .home: home(desktop: desktop)
            case .live: desktop ? control(v) : live(v)
            default: pairing(v)
            }
        }
        // Offscreen previews have no window or native controls.
        if v.window == nil { for b in v.buttons { button(b, in:b.rect, highlighted:false) } }
        if v.managing { /* status is drawn beside the page controls */ }
        else if desktop && v.scene == .home && v.canForget {
            let role = v.savedRole == .receiver ? "B" : "A"
            let hint = v.paused ? "自动连接已暂停。拔下全部直连线再接回，或点「恢复自动连接」。" : "本机为 Mac " + role + "   ·   等待已记住的 Mac 通过 USB 连接"
            label(v.issue.isEmpty ? hint : v.issue,36,455,v.paused ? 498 : 657,14,v.issue.isEmpty ? mint : C(0xffb791),.medium)
        }
        else if !v.issue.isEmpty { center(v.issue,459,14,C(0xffb791),.medium) }
        else if v.needsPermission && v.scene != .opening {
            center("若开关已打开，请按 ⌘Q 退出并重新打开 TwinDesk。仍未生效时，再移除旧授权并添加当前应用。",459,14,C(0xffb791),.medium)
        }
        else if desktop && v.scene == .consent {
            center("记住 A 后，再次通过 USB 直连时，A 可自动连接并控制本机，无需再次确认。",446,15,C(0xffc594),.medium)
        }
        else if desktop && v.scene == .enter {
            center("两端都选择记住对方后，插回 USB 即可自动连接。按回车只连接本次。",459,14,dim)
        }
        else if v.links.count == 2 {
            center("更换摆放位置后，可点「交换左右」。移入另一台 Mac 时，键盘会跟随指针。",459,14,dim)
        }
        else if v.senderOptions {
            center(v.backgroundEnabled ? "后台与快捷键已开启。仅在跨屏时转发键鼠，按 Esc 返回 A。"
                                       : "切到其他应用后想继续跨屏？点击上方「后台与快捷键」开关。",459,14,dim)
        }
        else if v.scene == .home {
            center(desktop ? "B 端需要「辅助功能」权限。仅与身边可信的 Mac 配对。" : "两端都需要确认。只在测试窗口里输入，请使用示例文字。",459,14,dim)
        }
        rect(R(x:36,y:500,width:828,height:1),0,edge)
        let footer = desktop ? "仅共享键鼠     ·     不共享剪贴板、文件或屏幕画面" : "窗口失焦即断开     ·     不共享剪贴板或文件"
        label(footer,36,524,550,13,dim)
        let shortcut = v.activeShortcut ? "⌃ ⌥ ⌘ .    紧急断开" : "菜单栏 ◼  →  断开连接"
        label(v.scene == .live ? (desktop ? shortcut : "ESC   结束并清空") : "USB NCM    /    " + version,570,524,294,13,dim,.medium,.right)
    }

    private static func home(desktop: Bool) {
        label("这台 Mac 扮演哪个角色？",36,108,700,27,ink,.bold)
        label("用 USB-C 数据线直连两台 Mac，两端选择相同模式，在 B 端先开始。",37,150,620,15,dim)
        for i in 0...1 {
            let x = CGFloat(36+i*428)
            let accent = i == 0 ? ice : mint
            rect(R(x:x,y:196,width:400,height:244),16,panel,stroke:edge)
            label(i == 0 ? "01   /   MAC B" : "02   /   MAC A",x+23,222,220,13,accent,.semibold,.left,true)
            label(i == 0 ? (desktop ? "接受键鼠控制" : "显示测试结果") : "使用这套键鼠",x+23,250,220,22,ink,.semibold)
            laptop(x+274,221,accent,i == 1)
            if desktop {
                label(i == 0 ? "确认配对后，A 可以使用键盘和鼠标" : "选择 Mac B 在左侧还是右侧，",x+23,306,367,15,dim)
                label(i == 0 ? "操作这台 Mac 的桌面和应用。" : "再从对应的屏幕边缘移入 B。",x+23,331,367,15,dim)
            } else {
                label(i == 0 ? "确认后，窗口会显示 A 端移来的指针，" : "在测试区从左向右移动鼠标，",x+23,306,367,15,dim)
                label(i == 0 ? "以及在这里输入的测试字符。" : "键盘输入就会跟到 B 端。",x+23,331,367,15,dim)
            }
        }
    }

    private static func pairing(_ v:Desk) {
        let title: String, hint: String
        switch v.scene {
        case .enter: title = v.pairingExtra ? "添加另一台 Mac" : "在 A 端输入配对码"; hint = v.pairingExtra ? "将 C 直连 A，在新设备上选择 B 端，输入它显示的 6 位配对码。" : "按顺序键入 B 端显示的 \(Invitation.length) 位数字，包括开头的 0。"
        case .opening: title = "正在准备 USB 连接"; hint = "仅在选定的 USB 接口等待。"
        case .showing where v.needsPermission:
            title = "配对码已生成，请先授权控制这台 Mac"
            hint = "请在辅助功能设置中允许 TwinDesk Lab。配对码 3 分钟内有效，重启后请重新生成。"
        case .showing: title = "在 A 端输入下方配对码"; hint = "配对码仅本次有效，3 分钟后失效。请让本窗口保持在前台。"
        case .dialing: title = "正在连接 B 端"; hint = "检查两端的 USB 连接和本地网络权限。"
        case .waiting: title = "请在 B 端确认"; hint = "已完成加密验证。对方确认前不会发送键鼠输入。"
        case .consent where v.needsPermission:
            title = "收到 A 的请求，请先授予辅助功能权限"
            hint = "请在 45 秒内完成授权并返回本窗口确认，超时后需重新配对。"
        case .consent where v.mode == .desktop:
            title = "允许 A 操作这台 Mac 的桌面和应用吗？"
            hint = "只允许身边可信的 Mac。连接后窗口会收起，A 可操作桌面。点菜单栏 ◼ 可断开。"
        case .consent: title = "允许 A 端在这里测试吗？"; hint = "另一端已通过配对验证。请确认请求来自你面前的 Mac。"
        default: return
        }
        let placing = v.mode == .desktop && v.scene == .enter
        center(title,placing ? 109 : 133,28,ink,.bold)
        center(hint,placing ? 157 : 183,16,dim)
        if v.scene == .showing || v.scene == .enter {
            if !v.foreground && (v.scene == .showing || !v.code.isEmpty) {
                center("返回本窗口查看配对码",263,19,mint,.medium)
                return
            }
            let start = v.bounds.midX - (CGFloat(Invitation.length) * 80 - 12) / 2
            let codeY: CGFloat = placing ? 200 : 239
            for i in 0..<Invitation.length {
                let x = start + CGFloat(i) * 80
                let active = v.scene == .enter && v.code.count == i
                rect(R(x:x,y:codeY,width:68,height:76),10,panel,stroke:active ? mint : edge,thickness:active ? 1.8 : 1)
                let filled = i < v.code.count
                let digit = filled ? String(UnicodeScalar(v.code[i])) : (active ? "_" : "·")
                label(digit,x,codeY + 16,68,34,filled ? ink : (active ? mint : dim),.medium,.center,true)
            }
            let progress = v.code.count == Invitation.length ? "按回车键请求连接" : "已输入  \(v.code.count) / \(Invitation.length)"
            center(v.scene == .enter ? progress : "收到连接请求后，请在这里确认",placing ? 289 : 333,14,dim)
        } else {
            laptop(277,245,mint,true)
            for i in 0...7 { dot(397+CGFloat(i)*15,278,5,i<4 ? mint : ice) }
            laptop(527,245,ice,false)
        }
    }
    private static func management(_ v: Desk) {
        label("已记住的设备",36,100,550,26,ink,.bold)
        let status = v.savedRole == .receiver ? "本机作为 B 接受控制" : "本机作为 A 控制其他设备"
        label(status + "   ·   设备管理期间暂停跨屏",37,137,565,14,dim,.medium)
        for (idx, card) in v.pageCards.enumerated() {
            let y = CGFloat(168 + idx * 66)
            let connected = v.links.first { $0.id == card.id }
            let side = (connected?.side ?? card.side).title
            rect(R(x:36,y:y,width:828,height:61),12,panel,stroke:edge)
            dot(60,y+30,8,connected == nil ? dim : mint)
            label(card.name,78,y+10,354,16,ink,.semibold)
            let place = card.role == .sender ? "接收端  /  " + side : "控制端  /  可控制本机"
            let state = connected.map { "已连接  ·  " + $0.session.route.link.name } ?? "未连接"
            label(place + "   ·   " + state,78,y+33,350,13,dim,.medium)
        }
        let detail = "共 \(v.devices.count) 条配对记录   ·   名称和位置仅本机可见"
        label(v.issue.isEmpty ? detail : v.issue,184,456,454,14,v.issue.isEmpty ? dim : C(0xffb791),.medium)
    }

    private static func triple(_ v: Desk) {
        dot(487,42,8,mint)
        label("USB-C  /  已连接 2 台",502,31,194,14,mint,.medium)
        center(v.confirmPlacement ? "确认两台 Mac 的位置" : "三台 Mac 已连接",110,27,ink,.bold)
        center(v.confirmPlacement ? "请核对下方顺序。需要调整时点「交换并确认」，顺序正确时点「确认当前位置」。" : "从本机左右两侧移出即可切换，移回或按 Esc 回到本机。",151,16,dim)
        rect(R(x:86,y:190,width:728,height:134),16,panel,stroke:edge)
        let local = !v.links.contains { $0.control.remote }
        laptop(402,210,mint,local)
        label("A  ·  本机",366,287,168,14,local ? mint : dim,.medium,.center)
        for link in v.links {
            let left = link.side == .left
            let x: CGFloat = left ? 150 : 654
            let active = link.control.remote
            laptop(x,210,ice,active)
            label(link.name,x-52,287,200,14,active ? ice : ink,.medium,.center)
            label(left ? "←" : "→",left ? 276 : 536,225,90,31,active ? mint : dim,.medium,.center)
        }
    }

    private static func control(_ v: Desk) {
        if v.links.count == 2 { return triple(v) }
        let sender = v.role == .sender
        let remote = v.desktop?.remote == true
        dot(480,42,8,mint)
        label("USB-C   " + v.interfaceName + "   /   已连接",496,31,213,14,mint,.medium)
        let left = sender && v.desktopSide == .left
        let title = sender ? "两台 Mac 已连接" : (remote ? "Mac A 正在控制这台 Mac" : "等待 Mac A 移入指针")
        let hint = left ? "从本机最左侧移入另一台 Mac，从它的右边缘移回，或按 Esc 返回。"
                        : "从本机最右侧移入另一台 Mac，从它的左边缘移回，或按 Esc 返回。"
        center(title,115,27,ink,.bold)
        center(sender ? hint : "可以切换到其他应用。菜单栏 ◼ 和窗口右上角都可以选择「断开连接」。",163,16,dim)
        rect(R(x:156,y:202,width:588,height:133),16,panel,stroke:edge)
        let a: CGFloat = left ? 568 : 236
        let b: CGFloat = left ? 236 : 568
        laptop(a,224,mint,!remote)
        laptop(b,224,ice,remote)
        label(sender ? "A  ·  本机" : "Mac A",a-35,300,166,14,remote ? dim : mint,.medium,.center)
        label(sender ? (v.links.first?.name ?? "Mac B") : "B  ·  本机",b-35,300,166,14,remote ? ice : dim,.medium,.center)
        if sender {
            let toLeft = remote != left
            center(toLeft ? "←" : "→",223,36,remote ? mint : ice)
            center((toLeft ? "向左" : "向右") + (remote ? "返回" : "切换"),277,14,dim)
        } else {
            for i in 0...5 { dot(415 + CGFloat(i)*14,254,5,i<3 ? mint : ice) }
            center("按本机键盘布局和输入法处理。",413,15,dim)
        }
    }
    private static func live(_ v:Desk) {
        let a = v.role == .sender
        let s = v.surface
        let summary = a ? (s.zone == .b ? "键盘 → Mac B" : (s.zone == .a ? "键盘 → Mac A" : "移动到测试区开始")) : (s.zone == .b ? "正在接收输入" : "等待指针移入")
        dot(356,42,8,mint)
        label("USB-C   "+v.interfaceName,370,33,155,14,mint,.medium,.left,true)
        label(summary,485,29,205,18,ink,.semibold,.right)
        label(a ? "Mac A    /    从左侧测试区越过中线，键盘随指针切换" : "Mac B    /    指针和输入只在这个窗口中显示",36,109,730,18,ink,.semibold)
        let r = Desk.canvas
        for i in 0..<(a ? 2 : 1) {
            let remote = !a || i == 1
            let active = remote ? s.zone == .b : s.zone == .a
            let tint = remote ? ice : mint
            let x = r.minX + (i == 1 ? r.width/2 : 0)
            let w = a ? r.width/2 : r.width
            let box = R(x:x,y:r.minY,width:w,height:r.height)
            rect(box.insetBy(dx:1,dy:0),14,active ? (remote ? C(0x202940) : C(0x142e30)) : panel, stroke:active ? tint : edge, thickness:active ? 2 : 1)
            label(remote ? (a ? "B   /   对端指针区" : "B   /   本机测试区") : "A   /   本机测试区",x+23,180,w-105,15,tint,.semibold)
            dot(x+w-30,190,8,active ? tint : edge)
            if i == 1 {
                for row in 0...7 {
                    for col in 0...19 { dot(x+35+CGFloat(col)*18,222+CGFloat(row)*18,2,C(0x48516a)) }
                }
                rect(R(x:x+55,y:255,width:w-110,height:63),12,bg.withAlphaComponent(0.86))
                label(active ? "请看 Mac B 的测试区" : "向右移到这里  →",x,272,w,19,ink,.medium,.center)
                label("移回左侧，键盘就会回到 A 端",x,407,w,14,dim,.medium,.center)
            } else {
                let pad = s.pad
                if pad.lines == [""] {
                    label(active ? "请输入测试字符…" : "等待输入",x+23,239,w-45,19,dim,.medium)
                }
                for (j,line) in pad.lines.enumerated() {
                    let caret = j == pad.lines.count-1 && active && pad.lines != [""] ? "▏" : ""
                    label(line+caret,x+23,233+CGFloat(j)*34,w-48,23,ink,.medium,.left,true)
                }
                rect(R(x:x+23,y:389,width:w-46,height:1),0,edge)
                label("最近按键    "+(pad.last.isEmpty ? "—" : pad.last),x+23,413,215,15,dim,.medium)
                label("点击   \(pad.taps)",x+w-165,413,140,15,dim,.medium,.right)
            }
            if active && !a {
                let px = min(box.maxX-25,box.minX + CGFloat(s.x)*box.width/1000)
                let py = min(box.maxY-32,box.minY + CGFloat(s.y)*box.height/1000)
                pointer(px,py,1,ink)
            }
        }
        label("仅限英文、数字、空格、回车和退格。移出测试区即暂停。",36,475,740,13,dim)
        if a { label("切换  \(s.switches)",680,475,183,13,dim,.medium,.right) }
    }
}

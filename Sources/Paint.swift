import AppKit
private typealias C = NSColor
private typealias R = NSRect
private extension NSColor {
    convenience init(_ hex: Int) {
        self.init(srgbRed:CGFloat((hex >> 16) & 255)/255, green:CGFloat((hex >> 8) & 255)/255, blue:CGFloat(hex & 255)/255, alpha:1)
    }
}
enum Paint {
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
    static func draw(_ v:Desk, hovered:Action?) {
        rect(v.bounds,0,bg)
        logo(36,30)
        label("TwinDesk",89,25,138,24,ink,.bold)
        label("LAB",215,34,60,13,mint,.bold,.left,true)
        if v.scene != .live {
            dot(686,43,7,v.scene == .home || v.scene == .enter ? dim : mint)
            label(v.interfaceName.isEmpty ? "仅 USB-C   /   窗口测试" : "USB-C   /   "+v.interfaceName+"   /   配对",695,32,169,14,dim,.medium,.center)
        }
        rect(R(x:36,y:85,width:828,height:1),0,edge)
        switch v.scene {
        case .home: home()
        case .live: live(v)
        default: pairing(v)
        }
        for b in v.buttons {
            let hover = b.action == hovered
            let c = b.primary ? (hover ? C(0xa9fbe4) : mint) : (hover ? C(0x374457) : C(0x293343))
            rect(b.rect,10,c,stroke:b.primary ? nil : edge)
            label(b.name,b.rect.minX,b.rect.midY-11,b.rect.width,15,b.primary ? bg : ink,.semibold,.center)
        }
        if !v.issue.isEmpty { center(v.issue,459,14,C(0xffb791),.medium) }
        else if v.scene == .home { center("两端都需要确认。只在测试窗口里输入，请使用示例文字。",459,14,dim) }
        rect(R(x:36,y:500,width:828,height:1),0,edge)
        label("窗口失焦即断开     ·     不共享剪贴板或文件",36,524,550,13,dim)
        label(v.scene == .live ? "ESC   结束并清空" : "USB NCM    /    01",590,524,274,13,dim,.medium,.right,true)
    }

    private static func home() {
        label("这台 Mac 扮演哪个角色？",36,108,700,27,ink,.bold)
        label("用 USB-C 数据线连接两台 Mac，在 B 端先开始。",37,150,800,15,dim)
        for i in 0...1 {
            let x = CGFloat(36+i*428)
            let accent = i == 0 ? ice : mint
            rect(R(x:x,y:196,width:400,height:244),16,panel,stroke:edge)
            label(i == 0 ? "01   /   MAC B" : "02   /   MAC A",x+23,222,220,13,accent,.semibold,.left,true)
            label(i == 0 ? "显示测试结果" : "使用这套键鼠",x+23,250,220,22,ink,.semibold)
            laptop(x+274,221,accent,i == 1)
            label(i == 0 ? "确认后，窗口会显示 A 端移来的指针，" : "在测试区从左向右移动鼠标，",x+23,306,367,15,dim)
            label(i == 0 ? "以及在这里输入的测试字符。" : "键盘输入就会跟到 B 端。",x+23,331,367,15,dim)
        }
    }

    private static func pairing(_ v:Desk) {
        let title: String, hint: String
        switch v.scene {
        case .enter: title = "在 A 端输入配对码"; hint = "按 B 端显示的顺序键入 30 位字符，可忽略空格和大小写。"
        case .opening: title = "正在准备 USB 连接"; hint = "仅在选定的 USB 接口等待。"
        case .showing: title = "在 A 端输入下方配对码"; hint = "配对码仅本次有效，3 分钟后失效。请让本窗口保持在前台。"
        case .dialing: title = "正在连接 B 端"; hint = "检查两端的 USB 连接和本地网络权限。"
        case .waiting: title = "请在 B 端确认"; hint = "已完成加密验证。对方确认前不会发送测试输入。"
        case .consent: title = "允许 A 端在这里测试吗？"; hint = "另一端已通过配对验证。请确认请求来自你面前的 Mac。"
        default: return
        }
        center(title,133,28,ink,.bold)
        center(hint,183,16,dim)
        if v.scene == .showing || v.scene == .enter {
            for i in 0..<6 {
                let x = 60 + 132*CGFloat(i)
                let active = v.scene == .enter && v.code.count/5 == i
                rect(R(x:x,y:247,width:120,height:68),10,panel,stroke:active ? mint : edge,thickness:active ? 1.8 : 1)
                for j in 0..<5 {
                    let k = i*5+j
                    let filled = k < v.code.count
                    let character = filled ? String(UnicodeScalar(v.code[k])) : (k == v.code.count ? "_" : "·")
                    label(character,x+10+20*CGFloat(j),265,20,24,filled ? ink : (active ? mint : dim),.medium,.center,true)
                }
            }
            center(v.scene == .enter ? "已输入  \(v.code.count) / 30" : "配对完成后请在此确认请求",333,14,dim)
        } else {
            laptop(277,245,mint,true)
            for i in 0...7 { dot(397+CGFloat(i)*15,278,5,i<4 ? mint : ice) }
            laptop(527,245,ice,false)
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

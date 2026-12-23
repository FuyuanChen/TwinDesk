import AppKit

// Render the preview into memory only. No present(), pointer or event calls.
@main struct PanelTests {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Pass one output PNG path") }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let panel = ReceiverPanel()
        precondition(!panel.canBecomeKey && !panel.canBecomeMain && panel.ignoresMouseEvents)
        precondition(panel.styleMask.contains(.nonactivatingPanel))
        let view = panel.contentView!
        func render(_ x: Double, _ y: Double, _ warning: Bool = false) -> NSBitmapImageRep {
            panel.update(x: x, y: y, drift: warning ? 3.5 : .nan, focusChanged: warning)
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            precondition(!panel.isVisible && !panel.isKeyWindow && !NSApp.isActive)
            return bitmap
        }
        func png(_ image: NSBitmapImageRep) -> Data {
            image.representation(using: .png, properties: [:])!
        }
        // Inspect only our own offscreen pixels. This verifies the drawing
        // for simulated B. It says nothing about A's physical cursor.
        func pixel(_ image: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> NSColor {
            let px = Int(x * CGFloat(image.pixelsWide) / view.bounds.width)
            let py = Int(y * CGFloat(image.pixelsHigh) / view.bounds.height)
            return image.colorAt(x: px, y: py)!.usingColorSpace(.sRGB)!
        }
        let topLeft = render(0, 0)
        let bottomRight = render(1, 1)
        precondition(pixel(topLeft, 26, 62).brightnessComponent > 0.95)
        precondition(pixel(bottomRight, 26, 62).brightnessComponent < 0.6)
        precondition(pixel(topLeft, 323, 184).brightnessComponent < 0.6)
        precondition(pixel(bottomRight, 323, 184).brightnessComponent > 0.95)
        let first = png(topLeft)
        let last = png(bottomRight)
        precondition(first != last)
        precondition(first == png(render(-1, -0.1)) && last == png(render(4, 8)))
        let normal = render(0.6, 0.4)
        let warning = render(0.6, 0.4, true)
        let sample = png(normal)
        precondition(pixel(normal, 258, 232).greenComponent > 0.8)
        precondition(pixel(warning, 258, 232).redComponent > 0.9)
        precondition(png(render(.nan, .infinity)) == png(render(0.5, 0.5)))
        try sample.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        panel.dismiss()
        precondition(!panel.isVisible)
        print("PASS: offscreen arrow movement, clamping, warnings, no mouse handling or focus")
    }
}

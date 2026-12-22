// Run from the TwinDesk-Lab directory with swift Tools/MakeIcon.swift.
// An optional first argument overrides the output path, the second the work directory.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private let space = CGColorSpace(name: CGColorSpace.sRGB)!
private let files = FileManager.default

private func rgb(_ hex: Int, _ opacity: CGFloat = 1) -> CGColor {
    let r = CGFloat((hex >> 16) & 255) / 255
    let g = CGFloat((hex >> 8) & 255) / 255
    let b = CGFloat(hex & 255) / 255
    return CGColor(colorSpace: space, components: [r, g, b, opacity])!
}

private func roundRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                       _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private func render(_ pixels: Int) -> CGImage {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                      bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    let small = pixels <= 32
    c.translateBy(x: 0, y: CGFloat(pixels))
    c.scaleBy(x: scale, y: -scale)
    c.setLineJoin(.round)
    c.setShouldAntialias(true)

    func fill(_ path: CGPath, _ color: CGColor) {
        c.addPath(path)
        c.setFillColor(color)
        c.fillPath()
    }

    func outline(_ path: CGPath, _ color: CGColor, width: CGFloat) {
        c.addPath(path)
        c.setStrokeColor(color)
        c.setLineWidth(width)
        c.strokePath()
    }

    func shade(_ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
        let ramp = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawLinearGradient(ramp, start: from, end: to,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    func shadow(_ path: CGPath, color: CGColor, dy: CGFloat, blur: CGFloat) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -dy * scale),
                    blur: blur * scale, color: color)
        fill(path, rgb(0x0D1835))
        c.restoreGState()
    }

    // The tile and its shadow both stay inside the transparent macOS icon margin.
    let tile = roundRect(100, 100, 824, 824, 185)
    shadow(tile, color: rgb(0x030D2D, 0.30), dy: 13, blur: 23)
    shade(tile, [rgb(0x243D69), rgb(0x122449), rgb(0x091127)],
          from: CGPoint(x: 350, y: 100), to: CGPoint(x: 645, y: 924))
    if !small {
        outline(roundRect(102, 102, 820, 820, 183), rgb(0xA5CBFF, 0.17), width: 4)
    }

    func monitor(_ center: CGFloat, _ colors: [CGColor]) {
        let halfWidth: CGFloat = small ? 152 : 156
        let x = center - halfWidth
        let frame = roundRect(x, 298, 2 * halfWidth, 284, small ? 32 : 38)
        let foot = roundRect(center - 82, 635, 164, small ? 38 : 25, 12)
        let stem = roundRect(center - 32, 556, 64, 88, 8)
        shade(stem, [colors[2], colors[1]], from: CGPoint(x: center, y: 577),
              to: CGPoint(x: center, y: 635))
        shade(foot, [colors[1], colors[0]], from: CGPoint(x: center - 82, y: 632),
              to: CGPoint(x: center + 82, y: 660))
        if !small {
            shadow(frame, color: rgb(0x060F28, 0.34), dy: 9, blur: 18)
        }
        shade(frame, colors, from: CGPoint(x: x, y: 298),
              to: CGPoint(x: x + 200, y: 617))
        if !small {
            outline(roundRect(x + 2, 300, 2 * halfWidth - 4, 280, 36),
                    rgb(0xFFFFFF, 0.31), width: 4)
        }
    }
    monitor(342, [rgb(0xACFEE9), rgb(0x61ECCF), rgb(0x2EC5C3)])
    monitor(682, [rgb(0xCDDFFF), rgb(0xA2BFFF), rgb(0x8E8DF7)])

    // A dark keyline keeps the cursor distinct on both screens at menu-bar sizes.
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 423, y: 391))
    p.addLine(to: CGPoint(x: 669, y: 549))
    p.addLine(to: CGPoint(x: 568, y: 572))
    p.addLine(to: CGPoint(x: 638, y: 710))
    p.addLine(to: CGPoint(x: 575, y: 742))
    p.addLine(to: CGPoint(x: 505, y: 603))
    p.addLine(to: CGPoint(x: 431, y: 678))
    p.closeSubpath()
    let line = p.copy(strokingWithWidth: small ? 49 : 30, lineCap: .round,
                      lineJoin: .round, miterLimit: 2)
    if !small {
        shadow(line, color: rgb(0x030C27, 0.36), dy: 9, blur: 16)
    }
    fill(line, rgb(0x0E1C39))
    shade(p, [rgb(0xFFFFFF), rgb(0xFFFFFF), rgb(0xE1EBFF)],
          from: CGPoint(x: 530, y: 416), to: CGPoint(x: 530, y: 745))
    return c.makeImage()!
}

private func build() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let target = URL(fileURLWithPath: args.first ?? "Resources/AppIcon.icns").standardizedFileURL
    let base = args.count > 1 ? URL(fileURLWithPath: args[1]) : files.temporaryDirectory
    let scratch = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let iconset = scratch.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try files.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: scratch) }
    try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for factor in [1, 2] {
            let suffix = factor == 1 ? "" : "@2x"
            let url = iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
            guard let png = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil
            ) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(png, render(points * factor), nil)
            guard CGImageDestinationFinalize(png) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
    let packed = scratch.appendingPathComponent("AppIcon.icns")
    let packer = Process()
    packer.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    packer.arguments = ["-c", "icns", "-o", packed.path, iconset.path]
    try packer.run()
    packer.waitUntilExit()
    guard packer.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    try Data(contentsOf: packed).write(to: target, options: .atomic)
    print("Created \(target.path)")
}

try build()

// 生成 Twig 应用图标：绿色圆角方块 + 白色分支（主干、分叉、节点）+ 一片嫩叶。
// 用法：swift scripts/make-icon.swift Resources/AppIcon.icns
import AppKit

func render(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * s, y: y * s) }

    // 背景
    let tile = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.set()
    NSColor.black.setFill()
    tile.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    NSGradient(colors: [NSColor(calibratedRed: 0.15, green: 0.55, blue: 0.36, alpha: 1),
                        NSColor(calibratedRed: 0.20, green: 0.74, blue: 0.47, alpha: 1)])!.draw(in: tile, angle: 90)
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.07), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 512 * s, width: 824 * s, height: 412 * s), xRadius: 185 * s, yRadius: 185 * s), angle: 90)

    let white = NSColor.white
    // 主干
    let trunk = NSBezierPath()
    trunk.move(to: p(400, 250)); trunk.line(to: p(400, 760))
    trunk.lineWidth = 56 * s; trunk.lineCapStyle = .round
    white.setStroke(); trunk.stroke()
    // 分叉
    let branch = NSBezierPath()
    branch.move(to: p(400, 360))
    branch.curve(to: p(640, 590), controlPoint1: p(400, 500), controlPoint2: p(640, 450))
    branch.lineWidth = 56 * s; branch.lineCapStyle = .round
    branch.stroke()
    // 嫩叶
    let leaf = NSBezierPath()
    leaf.move(to: p(668, 640))
    leaf.curve(to: p(800, 790), controlPoint1: p(660, 740), controlPoint2: p(720, 790))
    leaf.curve(to: p(668, 640), controlPoint1: p(810, 700), controlPoint2: p(760, 640))
    NSColor(calibratedRed: 0.78, green: 0.96, blue: 0.55, alpha: 1).setFill()
    leaf.fill()
    // 节点
    let green = NSColor(calibratedRed: 0.17, green: 0.62, blue: 0.40, alpha: 1)
    for (x, y) in [(400.0, 250.0), (400.0, 760.0), (640.0, 590.0)] {
        let outer = NSBezierPath(ovalIn: NSRect(x: (x - 70) * s, y: (y - 70) * s, width: 140 * s, height: 140 * s))
        white.setFill(); outer.fill()
        let inner = NSBezierPath(ovalIn: NSRect(x: (x - 34) * s, y: (y - 34) * s, width: 68 * s, height: 68 * s))
        green.setFill(); inner.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Twig-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try render(CGFloat(base * scale)).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try render(1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output).deletingPathExtension().appendingPathExtension("png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output]
try task.run(); task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
exit(task.terminationStatus)

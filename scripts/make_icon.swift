// 把 Brand/FuYao-AppIcon.svg 画成 apps/macos/AppIcon.icns。用法：swift scripts/make_icon.swift（在仓库根目录）
// ICNS 就是「头 + 若干张 PNG」，直接写出来，不依赖 iconutil。
import AppKit

let art = NSImage(contentsOfFile: "Brand/FuYao-AppIcon.svg")!

func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(srgbRed: 0.10, green: 0.16, blue: 0.36, alpha: 0.24)
    shadow.shadowBlurRadius = CGFloat(px) * 0.022
    shadow.shadowOffset = NSSize(width: 0, height: -CGFloat(px) * 0.010)
    shadow.set()
    art.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    return rep.representation(using: .png, properties: [:])!
}

func big(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }

let entries: [(String, Int)] = [
    ("icp4", 16), ("icp5", 32), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
    ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512),
]
var body = Data()
for (tag, px) in entries {
    let image = png(px)
    body += Data(tag.utf8) + big(image.count + 8) + image
}
try (Data("icns".utf8) + big(body.count + 8) + body).write(to: URL(filePath: "apps/macos/AppIcon.icns"))
try png(512).write(to: URL(filePath: "build/icon-preview.png"))

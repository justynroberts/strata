// MIT License - Copyright (c) fintonlabs.com
// Draws the app icon: a folder whose contents show as layers. Usage: swift scripts/icon.swift out.iconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func rgb(_ h: UInt32) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }

func draw(_ px: Int) -> Data {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(px) / 1024; c.scaleBy(x: k, y: k)
    func round(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }
    let tile = round(CGRect(x: 100, y: 100, width: 824, height: 824), 185)
    c.addPath(tile); c.setFillColor(rgb(0x121212)); c.fillPath()
    c.addPath(round(CGRect(x: 104, y: 104, width: 816, height: 816), 181)); c.setStrokeColor(rgb(0x34313D)); c.setLineWidth(8); c.strokePath()
    // Back and tab.
    c.setFillColor(rgb(0x4A4260))
    c.addPath(round(CGRect(x: 232, y: 560, width: 250, height: 200), 44)); c.fillPath()
    c.addPath(round(CGRect(x: 232, y: 420, width: 560, height: 280), 44)); c.fillPath()
    // Front, cut into layers.
    c.saveGState(); c.addPath(round(CGRect(x: 232, y: 264, width: 560, height: 376), 44)); c.clip()
    var y: CGFloat = 264
    for (color, h) in [(0xE07B45, 84), (0xC9495F, 56), (0x1FA38C, 44), (0xBB86FC, 192)] as [(UInt32, CGFloat)] {
        c.setFillColor(rgb(color)); c.fill(CGRect(x: 232, y: y, width: 560, height: h)); y += h
        c.setFillColor(rgb(0x121212)); if h < 192 { c.fill(CGRect(x: 232, y: y - 5, width: 560, height: 10)) }
    }
    c.restoreGState()
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}
// No 16 or 32 point files: macOS 26 does not recognise the tile at that size and puts a grey one behind it.
// Left out, it scales the larger drawing down instead.
for s in [128, 256, 512] {
    try draw(s).write(to: out.appendingPathComponent("icon_\(s)x\(s).png"))
    try draw(s * 2).write(to: out.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}

// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 画软件图标：swift draw_icon.swift，生成 icon.icns
import AppKit
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("knokey-\(getpid()).iconset")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.16, green: 0.42, blue: 0.40, alpha: 1), ending: NSColor(red: 0.06, green: 0.19, blue: 0.22, alpha: 1))!.draw(in: tile, angle: -90)
    // 钥匙：圆环、杆、两个齿，整体斜放
    let turn = NSAffineTransform(); turn.translateX(by: 512, yBy: 512); turn.rotate(byDegrees: -45); turn.concat()
    NSColor(red: 0.98, green: 0.83, blue: 0.45, alpha: 1).set()
    let ring = NSBezierPath(ovalIn: NSRect(x: -285, y: -125, width: 250, height: 250)); ring.lineWidth = 74; ring.stroke()
    let bar = NSBezierPath(); bar.lineWidth = 74; bar.lineCapStyle = .round; bar.lineJoinStyle = .round
    bar.move(to: NSPoint(x: -30, y: 0)); bar.line(to: NSPoint(x: 300, y: 0)); bar.line(to: NSPoint(x: 300, y: -115))
    bar.move(to: NSPoint(x: 165, y: 0)); bar.line(to: NSPoint(x: 165, y: -90)); bar.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return r.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] { for k in [1, 2] { try! draw(s * k).write(to: dir.appendingPathComponent("icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png")) } }
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", dir.path, "-o", "icon.icns"]
try! p.run(); p.waitUntilExit(); try? FileManager.default.removeItem(at: dir); exit(p.terminationStatus)

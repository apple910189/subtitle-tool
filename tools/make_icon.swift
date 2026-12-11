#!/usr/bin/env swift
// 產生 LiveCaption 的 app 圖示（明亮粉紫漸層底，一行行往上捲的白色字幕線條）：Resources/AppIcon.icns。
//
// 為什麼用 CoreGraphics 腳本畫、而不是放一張設計稿：這台機器沒有 SVG 轉檔工具，
// 用程式畫可以不裝任何東西就重現，要調色或改圖形改數字重跑就好。
// 執行：swift tools/make_icon.swift
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func draw(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // 以 1024 為設計座標，各尺寸等比例縮放。
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // macOS 圖示格線：824 見方的圓角方形置中，四周留白給系統陰影。
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    // 背景光源放在最新一行字幕附近，光從正在出字的地方亮起來。
    let orb = CGPoint(x: 512, y: 420)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x3B2A8C, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0x9F8CF5))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    // 背景：明亮的粉紫／長春花藍（參考夢幻光感的配色），左上偏淡紫、右下偏藍紫，
    // 再從最新一行字幕附近打一團白光。原本的深紫夜空在 Dock 上顯得太暗。
    let bg = CGGradient(colorsSpace: nil,
                        colors: [color(0xD4C6FF), color(0x9F86F4), color(0x7480EC)] as CFArray,
                        locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 150, y: 924), end: CGPoint(x: 880, y: 100), options: [])
    let glow = CGGradient(colorsSpace: nil,
                          colors: [color(0xFFFFFF, 0.55), color(0xF3EEFF, 0.2), color(0xFFFFFF, 0)] as CFArray,
                          locations: [0, 0.4, 1])!
    ctx.drawRadialGradient(glow, startCenter: orb, startRadius: 0, endCenter: orb, endRadius: 380, options: [])

    // 主角：一行行字幕。每行一條實線，越上面越淡，像舊字幕往上捲走；
    // 最下面一行最亮、還沒打完，尾端一顆發光的游標，表示字幕正在即時出現。
    let left: CGFloat = 230
    let lineH: CGFloat = 56
    let gap: CGFloat = 28          // 同一行字詞之間的空隙
    // 三行實線（不分字詞段落）：形狀單純，縮到 Dock 的小尺寸也看得清楚。
    let lines: [(y: CGFloat, words: [CGFloat], alpha: CGFloat, hex: UInt32)] = [
        (645, [564], 0.6, 0xFFFFFF),
        (520, [564], 0.82, 0xFFFFFF),
        (395, [400], 1.00, 0xFFFFFF),
    ]
    var cursorX: CGFloat = left
    for (i, line) in lines.enumerated() {
        var x = left
        for w in line.words {
            let r = CGRect(x: x, y: line.y - lineH / 2, width: w, height: lineH)
            ctx.saveGState()
            // 底色變亮後白線容易糊掉，每行墊一層淡紫陰影當輪廓；
            // 最新一行陰影再重一點，視線會先落在這裡。
            let last = i == lines.count - 1
            ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: last ? 28 : 18,
                          color: color(0x5B3FD1, last ? 0.45 : 0.25))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
            ctx.setFillColor(color(line.hex, line.alpha))
            ctx.fillPath()
            ctx.restoreGState()
            x += w + gap
        }
        cursorX = x
    }
    // 游標：細長的直條加光暈。
    let cursor = CGRect(x: cursorX - 4, y: lines.last!.y - 46, width: 22, height: 92)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 28, color: color(0x5B3FD1, 0.5))
    ctx.addPath(CGPath(roundedRect: cursor, cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.restoreGState()
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

// iconutil 需要的固定檔名：每個尺寸各一張 1x 與 2x。
for base in [16, 32, 128, 256, 512] {
    writePNG(draw(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(draw(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
// 另存一張 1024 的預覽，方便直接看圖。
writePNG(draw(size: 1024), to: root.appendingPathComponent("Resources/AppIcon-preview.png"))

let out = root.appendingPathComponent("Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "完成：\(out.path)" : "iconutil 失敗")

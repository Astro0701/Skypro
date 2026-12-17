#!/usr/bin/env swift
// generate_icons.swift — Deep-navy minimalist line-art "Pilot Flying a Plane" icon generator for SkyDriver
import AppKit
import CoreGraphics

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func drawPilotPlaneGlyph(ctx: CGContext, rect: CGRect, color: CGColor, strokeScale: CGFloat = 1.0) {
    let w = rect.width
    let h = rect.height
    let ox = rect.origin.x
    let oy = rect.origin.y
    func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
        // 水平镜像：让飞机朝左飞行（机头/螺旋桨在左，飞行员面向左，围巾与尾翼向右飘展）
        CGPoint(x: ox + (1.0 - nx) * w, y: oy + ny * h)
    }

    ctx.saveGState()
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setStrokeColor(color)
    ctx.setFillColor(color)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let lw = w * 0.048 * strokeScale
    let thinLW = lw * 0.82

    // 1. 机身轮廓（朝右的极简小飞机，顶部留出敞篷驾驶舱开口，线条干净利落无粘连）
    ctx.setLineWidth(lw)
    ctx.beginPath()
    // 驾驶舱前缘 -> 圆润机头 -> 机腹 -> 机尾 -> 上翘尾翼 -> 驾驶舱后缘
    ctx.move(to: pt(0.60, 0.50))
    ctx.addLine(to: pt(0.74, 0.49))
    ctx.addCurve(to: pt(0.75, 0.30),
                 control1: pt(0.845, 0.475),
                 control2: pt(0.845, 0.315))
    // 机腹平滑收向机尾
    ctx.addCurve(to: pt(0.16, 0.37),
                 control1: pt(0.55, 0.285),
                 control2: pt(0.32, 0.31))
    // 简洁上翘尾翼
    ctx.addLine(to: pt(0.10, 0.55))
    ctx.addQuadCurve(to: pt(0.20, 0.56), control: pt(0.125, 0.615))
    ctx.addLine(to: pt(0.27, 0.46))
    // 机背连至驾驶舱后缘
    ctx.addLine(to: pt(0.37, 0.47))
    ctx.strokePath()

    // 2. 简洁小机翼（从机腹清晰探出，留出干净呼吸空间）
    ctx.setLineWidth(lw)
    ctx.beginPath()
    ctx.move(to: pt(0.56, 0.30))
    ctx.addLine(to: pt(0.41, 0.16))
    ctx.addQuadCurve(to: pt(0.35, 0.21), control: pt(0.34, 0.16))
    ctx.addLine(to: pt(0.42, 0.31))
    ctx.strokePath()

    // 3. 机头螺旋桨（小短轴 + 纤细旋转桨叶）
    ctx.setLineWidth(thinLW)
    ctx.beginPath()
    ctx.move(to: pt(0.83, 0.395))
    ctx.addLine(to: pt(0.885, 0.395))
    ctx.move(to: pt(0.895, 0.235))
    ctx.addLine(to: pt(0.895, 0.555))
    ctx.strokePath()

    // 4. 驾驶舱小飞行员（圆润空心/实心简笔小头 + 护目镜感 + 躯干 + 扶着前舱壁的手 + 迎风飘动小围巾）
    // 小圆头
    let headCenter = pt(0.49, 0.675)
    let headR = w * 0.072
    ctx.setLineWidth(lw * 0.92)
    ctx.beginPath()
    ctx.addArc(center: headCenter, radius: headR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    // 飞行员上身与前伸握操纵杆的手臂
    ctx.beginPath()
    ctx.move(to: pt(0.485, 0.595))
    ctx.addLine(to: pt(0.475, 0.465))
    ctx.move(to: pt(0.485, 0.56))
    ctx.addLine(to: pt(0.575, 0.525))
    ctx.strokePath()

    // 迎风飘动的小围巾（清晰独立于尾翼之上，灵动可爱）
    ctx.setLineWidth(thinLW * 0.90)
    ctx.beginPath()
    ctx.move(to: pt(0.44, 0.595))
    ctx.addCurve(to: pt(0.255, 0.655),
                 control1: pt(0.375, 0.63),
                 control2: pt(0.32, 0.61))
    ctx.strokePath()

    // 机翼上方两小条微风速线（可选极细点缀：放在尾后极简一笔，增强“飞行中”动感）
    ctx.setLineWidth(thinLW * 0.72)
    ctx.beginPath()
    ctx.move(to: pt(0.12, 0.26))
    ctx.addLine(to: pt(0.24, 0.26))
    ctx.strokePath()

    ctx.restoreGState()
}

func renderAppIcon(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext

    let s = CGFloat(size)
    let pad = s * 0.085
    let cardRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerR = cardRect.width * 0.225

    let bgPath = CGPath(roundedRect: cardRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.035,
                  color: CGColor(red: 0.01, green: 0.04, blue: 0.12, alpha: 0.38))
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 0.055, green: 0.125, blue: 0.275, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // 深蓝色渐变底色（沉稳航空深蓝 -> 午夜深蓝）
    let cs = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(colorSpace: cs, components: [0.10, 0.23, 0.48, 1.0])!,
        CGColor(colorSpace: cs, components: [0.035, 0.09, 0.22, 1.0])!
    ] as CFArray
    let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(grad,
                           start: CGPoint(x: s * 0.5, y: cardRect.maxY),
                           end: CGPoint(x: s * 0.5, y: cardRect.minY),
                           options: [])

    // 极细柔和内边框
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    let glyphInset = cardRect.width * 0.10
    let glyphRect = cardRect.insetBy(dx: glyphInset, dy: glyphInset)
    drawPilotPlaneGlyph(ctx: ctx, rect: glyphRect, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.98))

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func renderMenuBarPreview(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    let r = CGRect(x: CGFloat(size) * 0.06, y: CGFloat(size) * 0.06,
                   width: CGFloat(size) * 0.88, height: CGFloat(size) * 0.88)
    drawPilotPlaneGlyph(ctx: ctx, rect: r, color: CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1.0), strokeScale: 1.25)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconsetPath = (outDir as NSString).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(atPath: iconsetPath)
try! FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    let rep = renderAppIcon(size: px)
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: (iconsetPath as NSString).appendingPathComponent(name)))
}

let p1 = renderAppIcon(size: 512).representation(using: .png, properties: [:])!
try! p1.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent("preview_appicon.png")))
let p2 = renderMenuBarPreview(size: 128).representation(using: .png, properties: [:])!
try! p2.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent("preview_menubar.png")))
print("Generated refined pilot-plane AppIcon.iconset in \(outDir)")

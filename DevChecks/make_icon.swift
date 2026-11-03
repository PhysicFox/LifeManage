// App 图标生成脚本(纯 CoreGraphics,不需要 Xcode)
// 用法: swift DevChecks/make_icon.swift <输出路径.png>
// 设计:深蓝渐变底 + 三色活动圆环(呼应健身/健康/饮食主题)
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let size = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(
    data: nil, width: size, height: size,
    bitsPerComponent: 8, bytesPerRow: 0, space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!

// 背景对角渐变
let bg = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(red: 0.165, green: 0.196, blue: 0.353, alpha: 1),
        CGColor(red: 0.063, green: 0.075, blue: 0.165, alpha: 1),
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

// 中上部柔光增加层次
let glow = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(red: 0.45, green: 0.52, blue: 0.95, alpha: 0.32),
        CGColor(red: 0.45, green: 0.52, blue: 0.95, alpha: 0),
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(
    glow,
    startCenter: CGPoint(x: 512, y: 640), startRadius: 0,
    endCenter: CGPoint(x: 512, y: 640), endRadius: 580,
    options: []
)

let center = CGPoint(x: 512, y: 512)

func ring(radius: CGFloat, width: CGFloat, color: CGColor, progress: CGFloat) {
    // 底轨
    ctx.setStrokeColor(color.copy(alpha: 0.16)!)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
    ctx.strokePath()
    // 进度弧:自顶部顺时针
    if progress > 0.01 {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * progress, clockwise: true)
        ctx.strokePath()
    }
}

// 外→内:活动能量(红) / 锻炼(绿) / 站立(青)
ring(radius: 362, width: 68, color: CGColor(red: 0.980, green: 0.180, blue: 0.337, alpha: 1), progress: 0.82)
ring(radius: 286, width: 68, color: CGColor(red: 0.573, green: 0.910, blue: 0.165, alpha: 1), progress: 0.66)
ring(radius: 210, width: 68, color: CGColor(red: 0.122, green: 0.878, blue: 0.827, alpha: 1), progress: 0.50)

let img = ctx.makeImage()!
let url = URL(fileURLWithPath: out)
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
guard CGImageDestinationFinalize(dest) else {
    fatalError("PNG 写出失败")
}
print("已生成: \(out)")

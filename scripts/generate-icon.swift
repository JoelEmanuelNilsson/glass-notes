import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-icon.swift <output-png-path>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let size: CGFloat = 1024

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: Int(size),
    height: Int(size),
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create graphics context\n", stderr)
    exit(1)
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// Standard macOS Big Sur+ icon inset (~100px padding on 1024px canvas)
let inset: CGFloat = 100
let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let cornerRadius: CGFloat = 185

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

// Soft ambient drop shadow
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -20),
    blur: 44,
    color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
)
ctx.addPath(roundedRectPath(cardRect, radius: cornerRadius))
ctx.setFillColor(CGColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1.0))
ctx.fillPath()
ctx.restoreGState()

// Clip to macOS squircle card
ctx.saveGState()
ctx.addPath(roundedRectPath(cardRect, radius: cornerRadius))
ctx.clip()

// Deep smoked Liquid Glass base gradient
let bgColors = [
    CGColor(red: 0.24, green: 0.26, blue: 0.30, alpha: 1.0),
    CGColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1.0),
    CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0),
] as CFArray
if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
        options: []
    )
}

// Subtle top-left Liquid Glass light bloom
let glowColors = [
    CGColor(red: 0.72, green: 0.84, blue: 1.0, alpha: 0.26),
    CGColor(red: 0.72, green: 0.84, blue: 1.0, alpha: 0.0),
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: cardRect.minX + 180, y: cardRect.maxY - 120),
        startRadius: 0,
        endCenter: CGPoint(x: cardRect.minX + 240, y: cardRect.maxY - 220),
        endRadius: 560,
        options: []
    )
}

// Subtle bottom-right warm glass refraction
let warmGlowColors = [
    CGColor(red: 1.0, green: 0.94, blue: 0.82, alpha: 0.12),
    CGColor(red: 1.0, green: 0.94, blue: 0.82, alpha: 0.0),
] as CFArray
if let warmGlow = CGGradient(colorsSpace: colorSpace, colors: warmGlowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        warmGlow,
        startCenter: CGPoint(x: cardRect.maxX - 160, y: cardRect.minY + 140),
        startRadius: 0,
        endCenter: CGPoint(x: cardRect.maxX - 200, y: cardRect.minY + 200),
        endRadius: 460,
        options: []
    )
}

// Top specular glass highlight band
let sheenColors = [
    CGColor(red: 1, green: 1, blue: 1, alpha: 0.24),
    CGColor(red: 1, green: 1, blue: 1, alpha: 0.04),
    CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
] as CFArray
if let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 0.35, 1.0]) {
    ctx.drawLinearGradient(
        sheen,
        start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.midX, y: cardRect.maxY - 240),
        options: []
    )
}

// Minimal frosted note lines inside the glass card
func drawRoundedBar(_ rect: CGRect, radius: CGFloat, color: CGColor) {
    ctx.addPath(roundedRectPath(rect, radius: radius))
    ctx.setFillColor(color)
    ctx.fillPath()
}

let contentX = cardRect.minX + 120
// Heading bar
drawRoundedBar(
    CGRect(x: contentX, y: cardRect.maxY - 230, width: 320, height: 42),
    radius: 21,
    color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.88)
)

// Row 1: unchecked blue square + crisp line
let row1Y = cardRect.maxY - 375
let boxSize: CGFloat = 58
ctx.addPath(roundedRectPath(CGRect(x: contentX, y: row1Y, width: boxSize, height: boxSize), radius: 16))
ctx.setStrokeColor(CGColor(red: 0.32, green: 0.65, blue: 1.0, alpha: 0.95))
ctx.setLineWidth(10)
ctx.strokePath()
drawRoundedBar(
    CGRect(x: contentX + 94, y: row1Y + 13, width: 410, height: 32),
    radius: 16,
    color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.78)
)

// Row 2: checked green square + checkmark + muted line
let row2Y = cardRect.maxY - 505
let checkBoxRect = CGRect(x: contentX, y: row2Y, width: boxSize, height: boxSize)
drawRoundedBar(
    checkBoxRect,
    radius: 16,
    color: CGColor(red: 0.25, green: 0.82, blue: 0.45, alpha: 0.92)
)
ctx.saveGState()
ctx.setStrokeColor(CGColor(red: 0.08, green: 0.14, blue: 0.10, alpha: 1.0))
ctx.setLineWidth(11)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.beginPath()
ctx.move(to: CGPoint(x: checkBoxRect.minX + 14, y: checkBoxRect.midY - 2))
ctx.addLine(to: CGPoint(x: checkBoxRect.midX - 3, y: checkBoxRect.minY + 16))
ctx.addLine(to: CGPoint(x: checkBoxRect.maxX - 13, y: checkBoxRect.maxY - 15))
ctx.strokePath()
ctx.restoreGState()

drawRoundedBar(
    CGRect(x: contentX + 94, y: row2Y + 13, width: 340, height: 32),
    radius: 16,
    color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.34)
)

// Row 3: bullet dot + line
let row3Y = cardRect.maxY - 630
drawRoundedBar(
    CGRect(x: contentX + 16, y: row3Y + 14, width: 26, height: 26),
    radius: 13,
    color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.50)
)
drawRoundedBar(
    CGRect(x: contentX + 94, y: row3Y + 11, width: 270, height: 32),
    radius: 16,
    color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.56)
)

ctx.restoreGState()

// Crisp Liquid Glass inner rim stroke
ctx.saveGState()
let rimRect = cardRect.insetBy(dx: 5, dy: 5)
ctx.addPath(roundedRectPath(rimRect, radius: cornerRadius - 5))
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.32))
ctx.setLineWidth(8)
ctx.strokePath()
ctx.restoreGState()

guard let image = ctx.makeImage() else {
    fputs("Failed to render icon image\n", stderr)
    exit(1)
}
let rep = NSBitmapImageRep(cgImage: image)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outputPath))

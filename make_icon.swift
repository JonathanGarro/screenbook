// draws the app icon: a cream movie ticket stub rising from the bottom edge of a purple gradient, with a
// notch at the top, a perforated tear line, and a purple play symbol printed on it.
// build_app.sh uses both forms:
//   swift make_icon.swift build/AppIcon.iconset          rounded icon for older macos, turned into AppIcon.icns
//   swift make_icon.swift --full-bleed build/icon.png    edge to edge art that macos 26 masks to its own shape
// the iphone icon's dark and tinted home screen looks, written into its asset catalog by hand:
//   swift make_icon.swift --full-bleed --dark iOS/Assets.xcassets/AppIcon.appiconset/icon-dark.png
//   swift make_icon.swift --full-bleed --tinted iOS/Assets.xcassets/AppIcon.appiconset/icon-tinted.png

import AppKit
import CoreGraphics

// config

let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
let fullBleed = CommandLine.arguments.contains("--full-bleed")
// dark: no background, ios puts its own dark one behind. tinted: grayscale on black, ios colors it by brightness
let dark = CommandLine.arguments.contains("--dark")
let tinted = CommandLine.arguments.contains("--tinted")
let outDir = args.first ?? (fullBleed ? "build/icon.png" : "build/AppIcon.iconset")
let canvas: CGFloat = 1024
// a purple gradient, close to obsidian's, behind a cream ticket
let top = (r: 124, g: 110, b: 242)
let bottom = (r: 46, g: 36, b: 122)
let paper = tinted ? CGColor(gray: 0.72, alpha: 1)
    : dark ? CGColor(srgbRed: 222 / 255, green: 216 / 255, blue: 236 / 255, alpha: 1)
    : CGColor(srgbRed: 250 / 255, green: 246 / 255, blue: 238 / 255, alpha: 1)
// the tear line and play symbol printed on the ticket
let ink = tinted ? CGColor(gray: 0, alpha: 1) : rgb(bottom)

func rgb(_ c: (r: Int, g: Int, b: Int)) -> CGColor {
    CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
}

// drawing (coordinates are top down: y grows toward the bottom of the icon)

func drawBackground(_ ctx: CGContext, in rect: CGRect) {
    // a top to bottom gradient behind the ticket
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let gradient = CGGradient(colorsSpace: space, colors: [rgb(top), rgb(bottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

// the ticket rises from the bottom edge and runs off it, so its bottom corners are never seen
func drawStub(_ ctx: CGContext) {
    let left: CGFloat = 176
    let right: CGFloat = 848
    let topY: CGFloat = 196
    let notchR: CGFloat = 60
    let ticket = CGPath(roundedRect: CGRect(x: left, y: topY, width: right - left, height: 1100),
                        cornerWidth: 72, cornerHeight: 72, transform: nil)

    // the ticket with its notch punched out, over a soft shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 40, color: CGColor(gray: 0, alpha: 0.30))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addPath(ticket)
    ctx.setFillColor(paper)
    ctx.fillPath()
    ctx.setBlendMode(.clear)
    ctx.fillEllipse(in: CGRect(x: 512 - notchR, y: topY - notchR, width: notchR * 2, height: notchR * 2))
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // perforated tear line below the notch
    ctx.saveGState()
    let tearY: CGFloat = 350
    ctx.setStrokeColor(ink.copy(alpha: 0.35)!)
    ctx.setLineWidth(14)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [0.1, 36])
    ctx.move(to: CGPoint(x: left + 44, y: tearY))
    ctx.addLine(to: CGPoint(x: right - 44, y: tearY))
    ctx.strokePath()
    ctx.restoreGState()

    // play symbol printed on the ticket, in the gradient's darkest purple
    ctx.saveGState()
    ctx.setLineJoin(.round)
    let cx: CGFloat = 526
    let cy: CGFloat = 640
    let h: CGFloat = 270
    let w: CGFloat = 234
    let play = CGMutablePath()
    play.move(to: CGPoint(x: cx - w / 2, y: cy - h / 2))
    play.addLine(to: CGPoint(x: cx - w / 2, y: cy + h / 2))
    play.addLine(to: CGPoint(x: cx + w / 2, y: cy))
    play.closeSubpath()
    ctx.addPath(play)
    ctx.setFillColor(ink)
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(48)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()
}

func drawIcon(_ ctx: CGContext) {
    // flip to top-down coordinates
    ctx.translateBy(x: 0, y: canvas)
    ctx.scaleBy(x: 1, y: -1)

    if fullBleed {
        // edge to edge; macos 26 masks it to its own shape and adds its own shadow
        let full = CGRect(x: 0, y: 0, width: canvas, height: canvas)
        if tinted {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(full)
        } else if !dark {
            drawBackground(ctx, in: full)
        }
        drawStub(ctx)
        return
    }

    // older macos: the 824 pt rounded body on the 1024 grid, with a soft shadow
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(bodyPath)
    ctx.setFillColor(rgb(bottom))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    drawBackground(ctx, in: body)
    // the drawing shrinks with the body
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 824 / canvas, y: 824 / canvas)
    ctx.translateBy(x: -512, y: -512)
    drawStub(ctx)
    ctx.restoreGState()
}

// rendering

func render(size: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let scale = CGFloat(size) / canvas
    ctx.scaleBy(x: scale, y: scale)
    drawIcon(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

// main

if fullBleed {
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: outDir).deletingLastPathComponent(), withIntermediateDirectories: true)
    try render(size: 1024).write(to: URL(fileURLWithPath: outDir))
    print("Wrote \(outDir)")
    exit(0)
}
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: URL(fileURLWithPath: "\(outDir)/icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: URL(fileURLWithPath: "\(outDir)/icon_\(base)x\(base)@2x.png"))
}
print("Wrote \(outDir)")

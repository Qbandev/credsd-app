import AppKit
import CoreGraphics

// Renders the credsd-app app icon with CoreGraphics (no SF Symbol): a dark-slate rounded-square
// plate with a white key whose two teeth are tier-coloured — green (Agent) on the left, purple
// (Personal) on the right — mirroring the two tiers the app switches between. macOS only (AppKit +
// CoreGraphics); run via scripts/make-icon.sh, which then calls `iconutil`.
//
// Two modes:
//   MakeIcon <output.iconset-dir>   render the full 10-PNG iconset
//   MakeIcon --coverage <file.png>  print the fraction of pixels with alpha > 0.5 (CI uses this to
//                                   reject a sparse symbol icon, which would never cover the plate)
//
// Docs (official):
//   Apple HIG — App icons: https://developer.apple.com/design/human-interface-guidelines/app-icons
//   Apple — Core Graphics:  https://developer.apple.com/documentation/coregraphics

// Tier colours and plate, kept here so the icon and the UI dots stay the same palette.
private let plateColor  = CGColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1) // dark slate
private let keyColor    = CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1) // near-white
private let agentColor  = CGColor(red: 0.26, green: 0.78, blue: 0.46, alpha: 1) // Agent / green
private let personColor = CGColor(red: 0.60, green: 0.45, blue: 0.86, alpha: 1) // Personal / purple

/// Draws the whole icon at `pixels`×`pixels` into `ctx` (origin bottom-left, y up).
private func drawIcon(in ctx: CGContext, pixels: Int) {
    let side = CGFloat(pixels)

    // macOS app-icon convention: a rounded square inset within the canvas, continuous-ish corners.
    let inset = side * 0.08
    let body = CGRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset)
    let radius = body.width * 0.225
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(plateColor)
    ctx.fillPath()

    // Key geometry in plate units.
    let b = body.width
    let midY = body.midY
    let bowCenter = CGPoint(x: body.minX + b * 0.31, y: midY)
    let bowOuter = b * 0.17
    let bowInner = b * 0.082
    let shaftHeight = b * 0.11
    let shaftRight = body.maxX - b * 0.13

    ctx.setFillColor(keyColor)
    // Shaft: a rounded bar from the bow to the toothed tip.
    let shaft = CGRect(x: bowCenter.x, y: midY - shaftHeight / 2,
                       width: shaftRight - bowCenter.x, height: shaftHeight)
    ctx.addPath(CGPath(roundedRect: shaft, cornerWidth: shaftHeight / 2, cornerHeight: shaftHeight / 2, transform: nil))
    ctx.fillPath()
    // Bow: a ring (outer disc minus inner hole) drawn even-odd so the plate shows through the hole.
    let ring = CGMutablePath()
    ring.addEllipse(in: CGRect(x: bowCenter.x - bowOuter, y: midY - bowOuter, width: bowOuter * 2, height: bowOuter * 2))
    ring.addEllipse(in: CGRect(x: bowCenter.x - bowInner, y: midY - bowInner, width: bowInner * 2, height: bowInner * 2))
    ctx.addPath(ring)
    ctx.fillPath(using: .evenOdd)

    // Two teeth hanging below the blade near the tip: left green (Agent), right purple (Personal).
    let toothWidth = b * 0.058
    let toothDrop = b * 0.11
    let toothTop = midY - shaftHeight / 2
    let rightTooth = CGRect(x: shaftRight - toothWidth, y: toothTop - toothDrop, width: toothWidth, height: toothDrop)
    let leftTooth = CGRect(x: shaftRight - toothWidth * 2 - b * 0.045, y: toothTop - toothDrop, width: toothWidth, height: toothDrop)
    ctx.setFillColor(agentColor)
    ctx.fill(leftTooth)
    ctx.setFillColor(personColor)
    ctx.fill(rightTooth)
}

private func renderPNG(pixels: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    guard let ns = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    drawIcon(in: ns.cgContext, pixels: pixels)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

/// Fraction of pixels in `url` whose alpha is above half. A full plate icon is near 1.0; a bare SF
/// Symbol is a few percent, so CI can reject one by threshold.
private func opaqueCoverage(of url: URL) -> Double? {
    guard let data = try? Data(contentsOf: url),
          let rep = NSBitmapImageRep(data: data) else { return nil }
    let width = rep.pixelsWide, height = rep.pixelsHigh
    guard width > 0, height > 0 else { return nil }
    var opaque = 0
    for y in 0..<height {
        for x in 0..<width {
            if let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.5 { opaque += 1 }
        }
    }
    return Double(opaque) / Double(width * height)
}

// (pixel size, iconset file name) per Apple's iconset layout.
private let variants: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--coverage" {
    guard let coverage = opaqueCoverage(of: URL(fileURLWithPath: arguments[2])) else {
        FileHandle.standardError.write(Data("could not read \(arguments[2])\n".utf8))
        exit(1)
    }
    print(String(format: "%.4f", coverage))
    exit(0)
}

guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: MakeIcon <output.iconset-dir> | MakeIcon --coverage <file.png>\n".utf8))
    exit(2)
}
let outputDirectory = URL(fileURLWithPath: arguments[1])
try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
for (pixels, name) in variants {
    guard let png = renderPNG(pixels: pixels) else {
        FileHandle.standardError.write(Data("Failed to render \(name)\n".utf8))
        exit(1)
    }
    try png.write(to: outputDirectory.appendingPathComponent(name))
}

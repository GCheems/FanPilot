import AppKit
import Foundation

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func image(size: Int) -> Data? {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)

    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Anodized Graphite / Obsidian Glass vertical gradient (zero neon)
    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let bgColors = [
        CGColor(colorSpace: colorSpace, components: [0.08, 0.085, 0.095, 1])!,
        CGColor(colorSpace: colorSpace, components: [0.15, 0.16, 0.175, 1])!,
        CGColor(colorSpace: colorSpace, components: [0.22, 0.23, 0.25, 1])!
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 512, y: 100),
            end: CGPoint(x: 512, y: 924),
            options: []
        )
    }

    // Subtle neutral glass top-lit specular sheen
    let sheenColors = [
        CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.22])!,
        CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.03])!,
        CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.0])!
    ] as CFArray
    if let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 0.42, 1.0]) {
        context.drawRadialGradient(
            sheen,
            startCenter: CGPoint(x: 360, y: 880), startRadius: 16,
            endCenter: CGPoint(x: 512, y: 740), endRadius: 560,
            options: []
        )
    }
    context.restoreGState()

    // Crisp aluminum inner bevel rim
    context.saveGState()
    context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.24)
    context.setLineWidth(5)
    context.addPath(CGPath(
        roundedRect: tileRect.insetBy(dx: 2.5, dy: 2.5),
        cornerWidth: 183.5, cornerHeight: 183.5, transform: nil
    ))
    context.strokePath()
    context.restoreGState()

    // Machined silver shroud ring
    context.saveGState()
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.06)
    context.fillEllipse(in: CGRect(x: 244, y: 244, width: 536, height: 536))
    context.setStrokeColor(red: 0.88, green: 0.90, blue: 0.93, alpha: 0.45)
    context.setLineWidth(18)
    context.strokeEllipse(in: CGRect(x: 254, y: 254, width: 516, height: 516))
    context.restoreGState()

    // Brushed aluminum fan blades
    context.saveGState()
    context.translateBy(x: 512, y: 512)
    context.scaleBy(x: 0.94, y: 0.94)
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 22,
                      color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.42]))
    context.setFillColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 0.96)
    for _ in 0..<3 {
        context.move(to: CGPoint(x: 22, y: 49))
        context.addCurve(to: CGPoint(x: 180, y: 130), control1: CGPoint(x: 31, y: 112),
                         control2: CGPoint(x: 116, y: 224))
        context.addCurve(to: CGPoint(x: 49, y: -10), control1: CGPoint(x: 221, y: 73),
                         control2: CGPoint(x: 86, y: 48))
        context.closePath()
        context.fillPath()
        context.rotate(by: .pi * 2 / 3)
    }
    context.fillEllipse(in: CGRect(x: -40, y: -40, width: 80, height: 80))
    context.setShadow(offset: .zero, blur: 0, color: nil)
    context.setFillColor(red: 0.16, green: 0.17, blue: 0.19, alpha: 1)
    context.fillEllipse(in: CGRect(x: -16, y: -16, width: 32, height: 32))
    context.restoreGState()

    guard let output = context.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
}

for nominal in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let file = folder.appending(path: "icon_\(nominal)x\(nominal)\(suffix).png")
        guard let png = image(size: nominal * scale) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: file)
    }
}

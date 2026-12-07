import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)

func renderIconPNGData(pixelSize: Int) throws -> Data {
    let size = CGFloat(pixelSize)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let cg = CGContext(
              data: nil,
              width: pixelSize,
              height: pixelSize,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
        throw NSError(domain: "IconGen", code: 1)
    }

    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.clear(CGRect(x: 0, y: 0, width: size, height: size))

    func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: colorSpace, components: [r, g, b, a])!
    }

    let inset = size * 0.095
    let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Drop shadow
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -size * 0.02), blur: size * 0.04, color: rgba(0, 0, 0, 0.28))
    cg.addPath(cardPath)
    cg.setFillColor(rgba(0.14, 0.32, 0.88))
    cg.fillPath()
    cg.restoreGState()

    // Gradient background clipped to squircle
    cg.saveGState()
    cg.addPath(cardPath)
    cg.clip()

    let bgColors = [
        rgba(0.12, 0.54, 0.98),
        rgba(0.24, 0.30, 0.88),
        rgba(0.36, 0.20, 0.78)
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
            options: []
        )
    }

    // Subtle top glow
    let glowColors = [rgba(1, 1, 1, 0.28), rgba(1, 1, 1, 0.0)] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        cg.drawRadialGradient(
            radial,
            startCenter: CGPoint(x: cardRect.midX, y: cardRect.maxY * 0.92),
            startRadius: 0,
            endCenter: CGPoint(x: cardRect.midX, y: cardRect.maxY * 0.92),
            endRadius: cardRect.width * 0.65,
            options: []
        )
    }

    // Stacked workspace cards
    func drawLayerCard(yOffset: CGFloat, widthRatio: CGFloat, heightRatio: CGFloat, alpha: CGFloat, drawDots: Bool) {
        let w = cardRect.width * widthRatio
        let h = cardRect.height * heightRatio
        let x = cardRect.midX - w / 2
        let y = cardRect.midY - h / 2 + yOffset
        let r = CGRect(x: x, y: y, width: w, height: h)
        let cr = w * 0.11
        let path = CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.025, color: rgba(0, 0, 0, 0.20))
        cg.addPath(path)
        cg.setFillColor(rgba(1, 1, 1, alpha))
        cg.fillPath()
        cg.restoreGState()

        if drawDots {
            let dotR = max(0.8, w * 0.028)
            let dotY = r.maxY - h * 0.18
            let startX = r.minX + w * 0.10
            let dotColors = [
                rgba(0.98, 0.37, 0.34, 0.95),
                rgba(0.99, 0.74, 0.24, 0.95),
                rgba(0.22, 0.80, 0.38, 0.95)
            ]
            for (i, c) in dotColors.enumerated() {
                let cx = startX + CGFloat(i) * (dotR * 3.1)
                cg.setFillColor(c)
                cg.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
            }

            let padX = w * 0.09
            let contentTop = r.maxY - h * 0.34
            let contentH = h * 0.50
            let leftW = (w - padX * 2) * 0.34
            let rightW = (w - padX * 2) * 0.60
            let gap = (w - padX * 2) * 0.06

            let leftTile = CGRect(x: r.minX + padX, y: contentTop - contentH, width: leftW, height: contentH)
            let rightTile = CGRect(x: leftTile.maxX + gap, y: contentTop - contentH, width: rightW, height: contentH)

            cg.setFillColor(rgba(0.16, 0.49, 0.96, 0.24))
            cg.addPath(CGPath(roundedRect: leftTile, cornerWidth: w * 0.04, cornerHeight: w * 0.04, transform: nil))
            cg.fillPath()

            cg.setFillColor(rgba(0.35, 0.34, 0.84, 0.18))
            cg.addPath(CGPath(roundedRect: rightTile, cornerWidth: w * 0.04, cornerHeight: w * 0.04, transform: nil))
            cg.fillPath()
        }
    }

    drawLayerCard(yOffset: cardRect.height * 0.14, widthRatio: 0.50, heightRatio: 0.34, alpha: 0.32, drawDots: false)
    drawLayerCard(yOffset: cardRect.height * 0.05, widthRatio: 0.60, heightRatio: 0.39, alpha: 0.56, drawDots: false)
    drawLayerCard(yOffset: -cardRect.height * 0.07, widthRatio: 0.70, heightRatio: 0.46, alpha: 0.95, drawDots: true)

    cg.restoreGState()

    // Crisp rim highlight
    cg.addPath(cardPath)
    cg.setStrokeColor(rgba(1, 1, 1, 0.24))
    cg.setLineWidth(max(1.0, size * 0.008))
    cg.strokePath()

    guard let image = cg.makeImage() else {
        throw NSError(domain: "IconGen", code: 2)
    }
    let mutableData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 3)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "IconGen", code: 4)
    }
    return mutableData as Data
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Standard macOS ICNS PNG chunk types
let iconEntries: [(fourCC: String, px: Int)] = [
    ("icp4", 16),
    ("ic11", 32),
    ("icp5", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

var renderedCache: [Int: Data] = [:]
var body = Data()
for entry in iconEntries {
    let png: Data
    if let cached = renderedCache[entry.px] {
        png = cached
    } else {
        png = try renderIconPNGData(pixelSize: entry.px)
        renderedCache[entry.px] = png
    }
    body.append(entry.fourCC.data(using: .ascii)!)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icns = Data()
icns.append("icns".data(using: .ascii)!)
appendUInt32BE(UInt32(8 + body.count), to: &icns)
icns.append(body)

try icns.write(to: outputICNS, options: .atomic)
print("Generated AppIcon.icns (\(icns.count) bytes) at \(outputICNS.path)")

// Draws the Barista panel icon into an .iconset folder:
//   swift Tools/MakeIcon.swift /path/to/Barista.iconset
//   iconutil -c icns /path/to/Barista.iconset -o Barista.icns
// A purple rounded square (the bar's 0xC021162F family) with a gold bar
// strip and a coffee cup. Drawn with Core Graphics; no downloaded assets.
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
          blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let gold = color(0xF5C26B)
let cream = color(0xFFF1D6)
let lavender = color(0xCBA6F7)

/// Draws on a 1024-point canvas, scaled to `pixels`.
func render(pixels: Int) -> Data {
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let s = CGFloat(pixels) / 1024
  ctx.scaleBy(x: s, y: s)
  ctx.setShouldAntialias(true)

  // macOS icon grid: an 824-point squircle inset 100 points, with a soft shadow.
  let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
  let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
  ctx.saveGState()
  ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
  ctx.addPath(tilePath)
  ctx.setFillColor(color(0x21162F))
  ctx.fillPath()
  ctx.restoreGState()

  ctx.saveGState()
  ctx.addPath(tilePath)
  ctx.clip()
  let gradient = CGGradient(colorsSpace: space, colors: [color(0x4A2C6B), color(0x2A1B3F), color(0x170F22)] as CFArray,
                            locations: [0, 0.55, 1])!
  ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
  // Lavender glow behind the cup.
  let glow = CGGradient(colorsSpace: space, colors: [color(0xCBA6F7, 0.32), color(0xCBA6F7, 0)] as CFArray,
                        locations: [0, 1])!
  ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 430), startRadius: 0,
                         endCenter: CGPoint(x: 512, y: 430), endRadius: 380, options: [])

  // The bar: a strip across the top with an apple-dot, space pills, and a clock.
  let bar = CGRect(x: 160, y: 760, width: 704, height: 74)
  ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 37, cornerHeight: 37, transform: nil))
  ctx.setFillColor(color(0x0E0916, 0.85))
  ctx.fillPath()
  ctx.setFillColor(gold)
  ctx.fillEllipse(in: CGRect(x: 192, y: 779, width: 36, height: 36))
  for (index, x) in [256.0, 316.0, 376.0].enumerated() {
    let pill = CGRect(x: x, y: 783, width: 44, height: 28)
    ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.setFillColor(index == 1 ? lavender : color(0xFFFFFF, 0.22))
    ctx.fillPath()
  }
  let clock = CGRect(x: 700, y: 783, width: 130, height: 28)
  ctx.addPath(CGPath(roundedRect: clock, cornerWidth: 14, cornerHeight: 14, transform: nil))
  ctx.setFillColor(color(0xFFFFFF, 0.3))
  ctx.fillPath()

  // Cup body: a rounded trapezoid.
  let cup = CGMutablePath()
  cup.move(to: CGPoint(x: 330, y: 560))
  cup.addLine(to: CGPoint(x: 694, y: 560))
  cup.addCurve(to: CGPoint(x: 600, y: 300), control1: CGPoint(x: 690, y: 430), control2: CGPoint(x: 660, y: 330))
  cup.addLine(to: CGPoint(x: 424, y: 300))
  cup.addCurve(to: CGPoint(x: 330, y: 560), control1: CGPoint(x: 364, y: 330), control2: CGPoint(x: 334, y: 430))
  cup.closeSubpath()
  let cupGradient = CGGradient(colorsSpace: space, colors: [color(0xFFD98A), color(0xE2A548)] as CFArray,
                               locations: [0, 1])!
  ctx.saveGState()
  ctx.addPath(cup)
  ctx.clip()
  ctx.drawLinearGradient(cupGradient, start: CGPoint(x: 330, y: 560), end: CGPoint(x: 694, y: 300), options: [])
  ctx.restoreGState()

  // Handle.
  ctx.setStrokeColor(gold)
  ctx.setLineWidth(34)
  ctx.addArc(center: CGPoint(x: 690, y: 462), radius: 62, startAngle: .pi * 0.62, endAngle: -.pi * 0.55, clockwise: true)
  ctx.strokePath()

  // Coffee surface.
  ctx.setFillColor(color(0x5B3A1E))
  ctx.fillEllipse(in: CGRect(x: 348, y: 536, width: 328, height: 44))
  ctx.setFillColor(color(0x8A5A2E))
  ctx.fillEllipse(in: CGRect(x: 380, y: 546, width: 150, height: 18))

  // Saucer.
  ctx.addPath(CGPath(roundedRect: CGRect(x: 280, y: 262, width: 464, height: 42), cornerWidth: 21, cornerHeight: 21,
                     transform: nil))
  ctx.setFillColor(cream)
  ctx.fillPath()

  // Steam.
  ctx.setStrokeColor(color(0xFFF1D6, 0.75))
  ctx.setLineWidth(18)
  ctx.setLineCap(.round)
  for x in [452.0, 532.0] {
    let steam = CGMutablePath()
    steam.move(to: CGPoint(x: x, y: 610))
    steam.addCurve(to: CGPoint(x: x + 8, y: 700), control1: CGPoint(x: x - 34, y: 640), control2: CGPoint(x: x + 40, y: 668))
    ctx.addPath(steam)
    ctx.strokePath()
  }
  ctx.restoreGState()

  let image = ctx.makeImage()!
  let rep = NSBitmapImageRep(cgImage: image)
  return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
guard args.count > 1 else {
  FileHandle.standardError.write(Data("usage: MakeIcon.swift <output.iconset>\n".utf8))
  exit(2)
}
let output = URL(fileURLWithPath: args[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
  try render(pixels: points).write(to: output.appendingPathComponent("icon_\(points)x\(points).png"))
  try render(pixels: points * 2).write(to: output.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
print("wrote \(output.path)")

// Draws Barista View's app icon as a 1024-pixel PNG: Barista Suite's plum
// squircle, a radiant cinema/aperture lens in amber-gold & cyan, and a mint
// AI neural sparkle, clearly distinct from Barista Files and macOS Preview.
// Usage: swift scripts/barista_view_icon.swift OUT.png
import AppKit

let side: CGFloat = 1024
guard CommandLine.arguments.count == 2 else {
  FileHandle.standardError.write(Data("usage: barista_view_icon.swift OUT.png\n".utf8))
  exit(2)
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
          blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
  // 1. Barista Suite macOS squircle background (shared suite identity).
  let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
  let squircle = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = color(0x000000, 0.38)
  shadow.shadowBlurRadius = 28
  shadow.shadowOffset = NSSize(width: 0, height: -12)
  shadow.set()
  color(0x1E142B).setFill()
  squircle.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGradient(colors: [color(0x3B2357), color(0x160F24)])!.draw(in: squircle, angle: -90)
  color(0xFFFFFF, 0.09).setStroke()
  squircle.lineWidth = 4
  squircle.stroke()

  // 2. Cinema frame / gallery canvas card inside the squircle.
  let frameRect = NSRect(x: 204, y: 248, width: 616, height: 472)
  let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 56, yRadius: 56)
  NSGraphicsContext.saveGraphicsState()
  let cardShadow = NSShadow()
  cardShadow.shadowColor = color(0x000000, 0.35)
  cardShadow.shadowBlurRadius = 22
  cardShadow.shadowOffset = NSSize(width: 0, height: -8)
  cardShadow.set()
  color(0x120D1D).setFill()
  framePath.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGradient(colors: [color(0x281B3E), color(0x130D21)])!.draw(in: framePath, angle: -65)
  color(0xF6C27A, 0.45).setStroke()
  framePath.lineWidth = 6
  framePath.stroke()

  // 3. Radiant optical lens ring (amber-gold to cyan prism gradient).
  let lensCenter = NSPoint(x: 512, y: 484)
  let outerRadius: CGFloat = 178
  let outerCircle = NSBezierPath(ovalIn: NSRect(x: lensCenter.x - outerRadius, y: lensCenter.y - outerRadius,
                                                width: outerRadius * 2, height: outerRadius * 2))
  NSGradient(colors: [color(0xF6C27A), color(0xE08E37), color(0x52D1DC)])!.draw(in: outerCircle, angle: -45)

  let innerRadius: CGFloat = 136
  let innerCircle = NSBezierPath(ovalIn: NSRect(x: lensCenter.x - innerRadius, y: lensCenter.y - innerRadius,
                                                width: innerRadius * 2, height: innerRadius * 2))
  NSGradient(colors: [color(0x1F1633), color(0x0F0A1B)])!.draw(in: innerCircle, angle: -90)

  // 4. Crisp cinema play prism + lens highlight inside the aperture.
  let play = NSBezierPath()
  play.move(to: NSPoint(x: lensCenter.x - 42, y: lensCenter.y + 62))
  play.line(to: NSPoint(x: lensCenter.x + 70, y: lensCenter.y))
  play.line(to: NSPoint(x: lensCenter.x - 42, y: lensCenter.y - 62))
  play.close()
  NSGraphicsContext.saveGraphicsState()
  let playGlow = NSShadow()
  playGlow.shadowColor = color(0xF6C27A, 0.45)
  playGlow.shadowBlurRadius = 18
  playGlow.set()
  NSGradient(colors: [color(0xFCE3BC), color(0xE9A04B)])!.draw(in: play, angle: -90)
  NSGraphicsContext.restoreGraphicsState()

  // Specular glass crescent on top-left of lens.
  let glint = NSBezierPath(ovalIn: NSRect(x: lensCenter.x - 94, y: lensCenter.y + 52, width: 52, height: 28))
  color(0xFFFFFF, 0.28).setFill()
  glint.fill()

  // 5. AI Neural Enhancement Sparkle (Barista mint star + companion micro-star).
  func drawStar(at center: NSPoint, outer: CGFloat, inner: CGFloat, tint: UInt32) {
    let star = NSBezierPath()
    for index in 0..<8 {
      let angle = CGFloat(index) * .pi / 4 + .pi / 2
      let radius: CGFloat = index.isMultiple(of: 2) ? outer : inner
      let point = NSPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
      if index == 0 { star.move(to: point) } else { star.line(to: point) }
    }
    star.close()
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = color(tint, 0.65)
    glow.shadowBlurRadius = 26
    glow.set()
    color(tint).setFill()
    star.fill()
    NSGraphicsContext.restoreGraphicsState()
  }

  drawStar(at: NSPoint(x: 750, y: 766), outer: 92, inner: 22, tint: 0x8EF0D0)
  drawStar(at: NSPoint(x: 668, y: 816), outer: 34, inner: 9, tint: 0x7FE3FF)

  return true
}

guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

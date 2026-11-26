// Draws Barista Files' app icon as a 1024-pixel PNG: Barista's plum, an
// amber folder, and a mint spark for the agent hub, so it never reads as
// Finder's blue face. Usage: swift scripts/barista_files_icon.swift OUT.png
import AppKit

let side: CGFloat = 1024
guard CommandLine.arguments.count == 2 else {
  FileHandle.standardError.write(Data("usage: barista_files_icon.swift OUT.png\n".utf8))
  exit(2)
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
          blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
  // The macOS icon grid: an 824-point squircle centered on the canvas.
  let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
  let squircle = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = color(0x000000, 0.35)
  shadow.shadowBlurRadius = 28
  shadow.shadowOffset = NSSize(width: 0, height: -12)
  shadow.set()
  color(0x24172F).setFill()
  squircle.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGradient(colors: [color(0x3A2550), color(0x1B1124)])!.draw(in: squircle, angle: -90)
  color(0xFFFFFF, 0.08).setStroke()
  squircle.lineWidth = 4
  squircle.stroke()

  // The folder: a back sheet with its tab, and a front flap a shade lighter.
  let back = NSBezierPath()
  back.move(to: NSPoint(x: 236, y: 300))
  back.line(to: NSPoint(x: 236, y: 668))
  back.appendArc(from: NSPoint(x: 236, y: 700), to: NSPoint(x: 268, y: 700), radius: 32)
  back.line(to: NSPoint(x: 430, y: 700))
  back.line(to: NSPoint(x: 476, y: 650))
  back.line(to: NSPoint(x: 756, y: 650))
  back.appendArc(from: NSPoint(x: 788, y: 650), to: NSPoint(x: 788, y: 618), radius: 32)
  back.line(to: NSPoint(x: 788, y: 300))
  back.close()
  NSGradient(colors: [color(0xC9782B), color(0xA85B1D)])!.draw(in: back, angle: -90)

  let front = NSBezierPath(roundedRect: NSRect(x: 220, y: 268, width: 584, height: 352), xRadius: 40, yRadius: 40)
  NSGraphicsContext.saveGraphicsState()
  let lift = NSShadow()
  lift.shadowColor = color(0x000000, 0.28)
  lift.shadowBlurRadius = 18
  lift.shadowOffset = NSSize(width: 0, height: -6)
  lift.set()
  color(0xE9A04B).setFill()
  front.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGradient(colors: [color(0xF6C27A), color(0xE08E37)])!.draw(in: front, angle: -90)
  color(0xFFFFFF, 0.35).setStroke()
  let rim = NSBezierPath()
  rim.move(to: NSPoint(x: 262, y: 598))
  rim.line(to: NSPoint(x: 762, y: 598))
  rim.lineWidth = 6
  rim.lineCapStyle = .round
  rim.stroke()

  // Three linked dots on the flap: places and agents, joined in one hub.
  let dots = [NSPoint(x: 400, y: 404), NSPoint(x: 512, y: 470), NSPoint(x: 624, y: 404)]
  color(0x3A2550, 0.85).setStroke()
  let links = NSBezierPath()
  links.move(to: dots[0])
  links.line(to: dots[1])
  links.line(to: dots[2])
  links.lineWidth = 16
  links.lineCapStyle = .round
  links.lineJoinStyle = .round
  links.stroke()
  for dot in dots {
    color(0x3A2550).setFill()
    NSBezierPath(ovalIn: NSRect(x: dot.x - 34, y: dot.y - 34, width: 68, height: 68)).fill()
    color(0xFCE3BC).setFill()
    NSBezierPath(ovalIn: NSRect(x: dot.x - 18, y: dot.y - 18, width: 36, height: 36)).fill()
  }

  // The spark, top right: a four-pointed star in mint.
  let center = NSPoint(x: 744, y: 772)
  let star = NSBezierPath()
  for index in 0..<8 {
    let angle = CGFloat(index) * .pi / 4 + .pi / 2
    let radius: CGFloat = index.isMultiple(of: 2) ? 92 : 22
    let point = NSPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
    if index == 0 { star.move(to: point) } else { star.line(to: point) }
  }
  star.close()
  NSGraphicsContext.saveGraphicsState()
  let glow = NSShadow()
  glow.shadowColor = color(0x7FE3C4, 0.6)
  glow.shadowBlurRadius = 30
  glow.set()
  color(0x8EF0D0).setFill()
  star.fill()
  NSGraphicsContext.restoreGraphicsState()
  return true
}

guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

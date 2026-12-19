import AppKit

/// What a tile draws; `TileIcon` renders each case. Bitmaps compare by
/// identity: the store hands out the same one until the picture changes.
enum TileImage: Equatable {
  case image(NSImage)
  case symbol(String)
  /// A group's first few member icons, drawn as a small grid.
  case group([TileImage])
  /// An icon with a symbol in its corner, such as a folder shown with the
  /// icon of the app it belongs to.
  case badged(NSImage, symbol: String)

  /// A tile's `icon`: `sf:<symbol>`, an image file, or any path whose
  /// Finder icon to borrow (an app, a folder). Nil when it names nothing.
  static func custom(_ spec: String?) -> TileImage? {
    guard let spec, !spec.isEmpty else { return nil }
    if spec.hasPrefix("sf:") {
      let name = String(spec.dropFirst(3))
      return NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? nil : .symbol(name)
    }
    let path = (spec as NSString).expandingTildeInPath
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    if !path.hasSuffix(".app"), let image = NSImage(contentsOfFile: path) { return .image(image) }
    return .image(NSWorkspace.shared.icon(forFile: path))
  }

  /// A single bitmap `pixels` wide, so magnification never redraws a
  /// workspace icon's many representations. Symbols and grids pass through.
  ///
  /// Draws in pixels: the context's coordinates follow the rep's size when it
  /// is created, so the rep only gets its 2x point size afterwards.
  func rasterized(pixels: Int) -> TileImage {
    guard case .image(let source) = self,
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep)
    else { return self }
    let side = CGFloat(pixels)
    let fit = side / max(source.size.width, source.size.height, 1)
    let drawn = NSSize(width: source.size.width * fit, height: source.size.height * fit)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    source.draw(in: NSRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                           width: drawn.width, height: drawn.height),
                from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    rep.size = NSSize(width: side / 2, height: side / 2)
    let bitmap = NSImage(size: rep.size)
    bitmap.addRepresentation(rep)
    return .image(bitmap)
  }

  /// Renders up to three top folder items as a layered macOS Dock stack tile.
  static func stack(icons: [NSImage], pixels: Int) -> TileImage? {
    let items = Array(icons.prefix(3))
    guard !items.isEmpty,
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep)
    else { return nil }
    let side = CGFloat(pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    // Draw back-to-front so the top (newest/first) file sits cleanly in front.
    let layers = Array(items.enumerated()).reversed()
    for (depth, icon) in layers {
      let scale: CGFloat = 1.0 - CGFloat(depth) * 0.08
      let drawSide = side * 0.78 * scale
      let liftY = CGFloat(depth) * side * 0.085
      let shiftX = CGFloat(depth == 0 ? 0 : (depth == 1 ? -1 : 1)) * side * 0.035
      let angle: CGFloat = depth == 0 ? 0 : (depth == 1 ? 6 : -7)
      let cx = side * 0.5 + shiftX
      let cy = side * 0.44 + liftY
      let cg = context.cgContext
      cg.saveGState()
      cg.translateBy(x: cx, y: cy)
      cg.rotate(by: angle * .pi / 180)
      cg.setShadow(offset: CGSize(width: 0, height: -side * 0.025), blur: side * 0.05,
                   color: NSColor.black.withAlphaComponent(0.32).cgColor)
      let rect = NSRect(x: -drawSide / 2, y: -drawSide / 2, width: drawSide, height: drawSide)
      icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0 - CGFloat(depth) * 0.06)
      cg.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    rep.size = NSSize(width: side / 2, height: side / 2)
    let bitmap = NSImage(size: rep.size)
    bitmap.addRepresentation(rep)
    return .image(bitmap)
  }

  /// Renders a macOS-style minimized window card with the owning app icon badged in the bottom-right corner.
  static func minimizedWindow(appIcon: NSImage, pixels: Int) -> TileImage {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep)
    else { return .badged(appIcon, symbol: "minus") }
    let side = CGFloat(pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let cg = context.cgContext

    // Window card body
    let cardW = side * 0.84
    let cardH = side * 0.66
    let cardRect = CGRect(x: (side - cardW) / 2, y: side * 0.20, width: cardW, height: cardH)
    let radius = side * 0.08
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -side * 0.03), blur: side * 0.06,
                 color: NSColor.black.withAlphaComponent(0.36).cgColor)
    cg.addPath(cardPath)
    cg.setFillColor(NSColor(calibratedWhite: 0.16, alpha: 0.96).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // Titlebar band + traffic-light dots
    cg.saveGState()
    cg.addPath(cardPath)
    cg.clip()
    let barH = cardH * 0.24
    let barRect = CGRect(x: cardRect.minX, y: cardRect.maxY - barH, width: cardRect.width, height: barH)
    cg.setFillColor(NSColor(calibratedWhite: 0.25, alpha: 0.98).cgColor)
    cg.fill(barRect)

    let dotR = max(2, side * 0.026)
    let dotY = barRect.midY
    let dots: [(CGFloat, NSColor)] = [
      (0, NSColor(calibratedRed: 1.0, green: 0.37, blue: 0.34, alpha: 1)),
      (1, NSColor(calibratedRed: 1.0, green: 0.74, blue: 0.18, alpha: 1)),
      (2, NSColor(calibratedRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)),
    ]
    for (idx, color) in dots {
      let cx = cardRect.minX + side * 0.085 + idx * (dotR * 2.8)
      cg.setFillColor(color.cgColor)
      cg.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
    }

    // Subtle document/content lines inside the card
    cg.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    let lineH = max(2, side * 0.032)
    let lineX = cardRect.minX + side * 0.08
    for (row, widthFactor) in [0.58, 0.72, 0.44].enumerated() {
      let lineY = barRect.minY - side * 0.095 - CGFloat(row) * (lineH * 2.5)
      let lineRect = CGRect(x: lineX, y: lineY, width: cardW * CGFloat(widthFactor), height: lineH)
      let linePath = CGPath(roundedRect: lineRect, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil)
      cg.addPath(linePath)
      cg.fillPath()
    }
    cg.restoreGState()

    // Crisp outer rim
    cg.addPath(cardPath)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.26).cgColor)
    cg.setLineWidth(max(1, side * 0.015))
    cg.strokePath()

    // App icon badge in bottom-right corner
    let badgeSide = side * 0.46
    let badgeRect = NSRect(x: side - badgeSide - side * 0.03, y: side * 0.06, width: badgeSide, height: badgeSide)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -side * 0.02), blur: side * 0.04,
                 color: NSColor.black.withAlphaComponent(0.40).cgColor)
    appIcon.draw(in: badgeRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    rep.size = NSSize(width: side / 2, height: side / 2)
    let bitmap = NSImage(size: rep.size)
    bitmap.addRepresentation(rep)
    return .image(bitmap)
  }
}

extension DockItem {
  /// A folder or file whose `icon` is an app's would look like that app, so
  /// it carries a folder or document mark.
  var borrowedIconBadge: String? {
    guard let spec = icon, spec.hasSuffix(".app") else { return nil }
    switch kind {
    case .folder: return "folder.fill"
    case .file: return "doc.fill"
    default: return nil
    }
  }
}

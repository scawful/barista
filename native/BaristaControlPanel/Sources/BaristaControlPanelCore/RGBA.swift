import AppKit
import SwiftUI

/// A SketchyBar color: `0xAARRGGBB`, as a string or (from older writers) a number.
public struct RGBA: Hashable, CustomStringConvertible {
  public var alpha: UInt8
  public var red: UInt8
  public var green: UInt8
  public var blue: UInt8

  public static let clear = RGBA(alpha: 0, red: 0, green: 0, blue: 0)

  public init(alpha: UInt8, red: UInt8, green: UInt8, blue: UInt8) {
    self.alpha = alpha
    self.red = red
    self.green = green
    self.blue = blue
  }

  public init(argb: UInt32) {
    alpha = UInt8((argb >> 24) & 0xFF)
    red = UInt8((argb >> 16) & 0xFF)
    green = UInt8((argb >> 8) & 0xFF)
    blue = UInt8(argb & 0xFF)
  }

  /// Accepts `0xAARRGGBB`, `#AARRGGBB`, `AARRGGBB`, and six-digit RGB (opaque).
  public init?(hex: String) {
    var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("\""), text.hasSuffix("\""), text.count > 2 { text = String(text.dropFirst().dropLast()) }
    if text.lowercased().hasPrefix("0x") { text.removeFirst(2) } else if text.hasPrefix("#") { text.removeFirst() }
    if text.count == 6 { text = "FF" + text }
    guard text.count == 8, let value = UInt32(text, radix: 16) else { return nil }
    self.init(argb: value)
  }

  public init?(json: JSONValue?) {
    switch json {
    case let .string(string)?: self.init(hex: string)
    case let .number(number)?:
      guard let value = UInt32(exactly: number.doubleValue.rounded()) else { return nil }
      self.init(argb: value)
    default: return nil
    }
  }

  /// Uppercase, as the Objective-C panel wrote colors.
  public var hex: String {
    String(format: "0x%02X%02X%02X%02X", alpha, red, green, blue)
  }

  public var description: String { hex }

  public var opacity: Double { Double(alpha) / 255 }

  public func withOpacity(_ opacity: Double) -> RGBA {
    var copy = self
    copy.alpha = UInt8(max(0, min(255, (opacity * 255).rounded())))
    return copy
  }

  public var opaque: RGBA { withOpacity(1) }

  public func withAlpha(_ alpha: UInt8) -> RGBA {
    var copy = self
    copy.alpha = alpha
    return copy
  }

  /// Same alpha, another color's red, green, and blue.
  public func withRGB(of other: RGBA) -> RGBA {
    RGBA(alpha: alpha, red: other.red, green: other.green, blue: other.blue)
  }

  public var color: Color {
    Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: opacity)
  }

  public var nsColor: NSColor {
    NSColor(srgbRed: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, alpha: opacity)
  }

  public init(nsColor: NSColor) {
    let srgb = nsColor.usingColorSpace(.sRGB) ?? nsColor
    func byte(_ component: CGFloat) -> UInt8 { UInt8(max(0, min(255, (component * 255).rounded()))) }
    self.init(alpha: byte(srgb.alphaComponent), red: byte(srgb.redComponent),
              green: byte(srgb.greenComponent), blue: byte(srgb.blueComponent))
  }

  public init(color: Color) {
    self.init(nsColor: NSColor(color))
  }

  /// Relative luminance, for picking readable text over a swatch.
  public var isLight: Bool {
    (0.299 * Double(red) + 0.587 * Double(green) + 0.114 * Double(blue)) / 255 > 0.6
  }
}

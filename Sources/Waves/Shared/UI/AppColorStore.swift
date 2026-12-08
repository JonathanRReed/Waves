import AppKit
import Observation

/// The colour each app's slider, dot and wave line carries, taken from the
/// app bundle's own artwork. `NSWorkspace.icon(forFile:)` is deliberately not
/// used: it returns the user's clear or tinted icon style, which has no colour.
@MainActor
@Observable
final class AppColorStore {
  static let shared = AppColorStore()

  /// For colourless and bundle-less apps. A plain neutral, so it can never read
  /// as the cyan summed wave, and bright enough not to read as a muted slider.
  static let fallback = adaptiveColor(hue: 0, saturation: 0)

  private var colors: [String: NSColor] = [:]
  @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private let bundleURL: @Sendable (String) -> URL?

  init(
    bundleURL: @escaping @Sendable (String) -> URL? = {
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
    }
  ) {
    self.bundleURL = bundleURL
  }

  /// Returns at once: the fallback until the artwork has been read, then the
  /// app's colour, which re-renders any view that asked.
  func color(for bundleID: String?) -> NSColor {
    guard let bundleID else { return Self.fallback }
    if let color = colors[bundleID] { return color }
    load(bundleID)
    return Self.fallback
  }

  /// Waits for the artwork of one bundle to be read. For tests and renders.
  func loadedColor(for bundleID: String) async -> NSColor {
    load(bundleID)
    await loading[bundleID]?.value
    return color(for: bundleID)
  }

  private func load(_ bundleID: String) {
    guard colors[bundleID] == nil, loading[bundleID] == nil else { return }
    let bundleURL = bundleURL
    loading[bundleID] = Task {
      let hue = await Task.detached(priority: .utility) {
        bundleURL(bundleID).flatMap(Self.dominantHue(inBundleAt:))
      }.value
      colors[bundleID] =
        hue.map { Self.adaptiveColor(hue: $0.hue, saturation: $0.saturation) } ?? Self.fallback
    }
  }

  // MARK: Artwork

  private struct Hue: Sendable {
    let hue: Double
    let saturation: Double
  }

  /// The asset catalog first, then the `.icns`: either can be the only one a
  /// bundle ships, and either can be the grey one.
  private nonisolated static func dominantHue(inBundleAt url: URL) -> Hue? {
    guard let bundle = Bundle(url: url) else { return nil }
    if let name = bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String,
      let image = bundle.image(forResource: name),
      let hue = dominantHue(in: image)
    {
      return hue
    }
    guard let file = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
      let resources = bundle.resourceURL
    else { return nil }
    var iconURL = resources.appendingPathComponent(file)
    if iconURL.pathExtension.isEmpty { iconURL.appendPathExtension("icns") }
    return NSImage(contentsOf: iconURL).flatMap(dominantHue(in:))
  }

  private nonisolated static func dominantHue(in image: NSImage) -> Hue? {
    let side = 48
    guard
      let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    guard let pixels = context.data?.bindMemory(to: UInt8.self, capacity: side * side * 4) else {
      return nil
    }

    var bins = [(weight: Double, hue: Double, saturation: Double)](
      repeating: (0, 0, 0), count: 24)
    for offset in stride(from: 0, to: side * side * 4, by: 4) {
      let alpha = Double(pixels[offset + 3]) / 255
      guard alpha > 0.8 else { continue }
      let red = Double(pixels[offset]) / 255 / alpha
      let green = Double(pixels[offset + 1]) / 255 / alpha
      let blue = Double(pixels[offset + 2]) / 255 / alpha
      let high = max(red, green, blue)
      let chroma = high - min(red, green, blue)
      guard high > 0.35, chroma / high > 0.35 else { continue }
      var sextant =
        high == red
        ? (green - blue) / chroma
        : high == green ? (blue - red) / chroma + 2 : (red - green) / chroma + 4
      if sextant < 0 { sextant += 6 }
      let hue = min(sextant / 6, 0.999)
      // Saturation times brightness, which is the chroma.
      let bin = Int(hue * Double(bins.count))
      bins[bin].weight += chroma
      bins[bin].hue += hue * chroma
      bins[bin].saturation += chroma / high * chroma
    }
    // Half a percent of the artwork, so a stray anti-aliased edge in grey art
    // does not become the app's colour.
    guard let best = bins.max(by: { $0.weight < $1.weight }), best.weight > 12 else { return nil }
    return Hue(hue: best.hue / best.weight, saturation: best.saturation / best.weight)
  }

  // MARK: Contrast

  /// Resolves per appearance to at least 3:1 against the app's surfaces, 4.5:1
  /// under Increase Contrast. The limits are measured from the least favourable
  /// surfaces: a hovered row in dark, the window's darkest stop in light.
  private nonisolated static func adaptiveColor(hue: Double, saturation: Double) -> NSColor {
    NSColor(name: nil) { appearance in
      let match = appearance.bestMatch(from: [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
      ])
      let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
      let isHighContrast =
        match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
      var s = saturation == 0 ? 0 : min(max(saturation, 0.45), isDark ? 0.60 : 0.85)
      var b = saturation == 0 ? (isDark ? 0.68 : 0.45) : (isDark ? 0.92 : 0.78)
      if isDark {
        // Darker hues (blue, violet) can only gain luminance by losing saturation.
        let floor = isHighContrast ? 0.33 : 0.21
        while luminance(hue: hue, saturation: s, brightness: b) < floor, s > 0 {
          s = max(0, s - 0.02)
        }
      } else {
        let ceiling = isHighContrast ? 0.11 : 0.19
        while luminance(hue: hue, saturation: s, brightness: b) > ceiling, b > 0 {
          b -= 0.02
        }
      }
      return NSColor(colorSpace: .sRGB, hue: hue, saturation: s, brightness: b, alpha: 1)
    }
  }

  private nonisolated static func luminance(
    hue: Double, saturation: Double, brightness: Double
  ) -> Double {
    let color = NSColor(
      colorSpace: .sRGB, hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
    func linear(_ value: CGFloat) -> Double {
      let v = Double(value)
      return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
      + 0.0722 * linear(color.blueComponent)
  }
}

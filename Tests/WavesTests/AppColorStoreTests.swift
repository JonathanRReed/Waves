import AppKit
import SwiftUI
import Testing

@testable import Waves

@MainActor
@Test(arguments: [NSColor.red, .blue, .yellow, .green, .purple])
func anAppColourKeepsItsHueAndReadsOnEveryWindow(artwork: NSColor) async throws {
  let bundle = try makeAppBundle(artwork: artwork)
  defer { try? FileManager.default.removeItem(at: bundle) }
  let store = AppColorStore(bundleURL: { _ in bundle })

  let color = await store.loadedColor(for: "test.app")

  let expectedHue = try #require(artwork.usingColorSpace(.sRGB)).hueComponent
  for (name, scheme) in [(NSAppearance.Name.aqua, ColorScheme.light), (.darkAqua, .dark)] {
    let resolved = resolve(color, in: name)
    let distance = abs(resolved.hueComponent - expectedHue)
    #expect(min(distance, 1 - distance) < 0.05)
    #expect(resolved.saturationComponent > 0.2)
    for palette in WavesPalette.allCases {
      let theme = WavesTheme(palette: palette, colorScheme: scheme)
      let surface = resolve(NSColor(theme.opaqueBackground), in: name)
      #expect(contrast(resolved, surface) >= 3, "\(palette) \(scheme)")
    }
  }
}

@MainActor
@Test func appsWithoutColourGetANeutralThatIsNotTheAccent() async throws {
  let grey = try makeAppBundle(artwork: .gray)
  defer { try? FileManager.default.removeItem(at: grey) }
  let store = AppColorStore(bundleURL: { $0 == "test.grey" ? grey : nil })

  for color in [
    await store.loadedColor(for: "test.grey"),
    await store.loadedColor(for: "test.missing"),
    store.color(for: nil),
  ] {
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      #expect(resolve(color, in: name).saturationComponent < 0.01)
    }
  }
}

@MainActor
@Test func theSummedWaveReadsOnEveryWindow() {
  for palette in WavesPalette.allCases {
    for (name, scheme) in [(NSAppearance.Name.aqua, ColorScheme.light), (.darkAqua, .dark)] {
      let theme = WavesTheme(palette: palette, colorScheme: scheme)
      let ratio = contrast(
        resolve(NSColor(theme.accent), in: name),
        resolve(NSColor(theme.opaqueBackground), in: name))
      #expect(ratio >= 3, "\(palette) \(scheme)")
    }
  }
}

private func makeAppBundle(artwork: NSColor) throws -> URL {
  let bundle = FileManager.default.temporaryDirectory
    .appendingPathComponent("waves-colour-\(UUID().uuidString).app", isDirectory: true)
  let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
  try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
  let plist = try PropertyListSerialization.data(
    fromPropertyList: ["CFBundleIconFile": "icon.png"], format: .xml, options: 0)
  try plist.write(to: bundle.appendingPathComponent("Contents/Info.plist"))

  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
  let components = try #require(artwork.usingColorSpace(.sRGB))
  for x in 0..<64 {
    for y in 0..<64 {
      bitmap.setColor(
        NSColor(
          deviceRed: components.redComponent, green: components.greenComponent,
          blue: components.blueComponent, alpha: 1), atX: x, y: y)
    }
  }
  let png = try #require(bitmap.representation(using: .png, properties: [:]))
  try png.write(to: resources.appendingPathComponent("icon.png"))
  return bundle
}

@MainActor
private func resolve(_ color: NSColor, in name: NSAppearance.Name) -> NSColor {
  var resolved = NSColor.black
  NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
    resolved = color.usingColorSpace(.sRGB) ?? .black
  }
  return resolved
}

private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
  func luminance(_ color: NSColor) -> Double {
    func linear(_ value: CGFloat) -> Double {
      let v = Double(value)
      return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
      + 0.0722 * linear(color.blueComponent)
  }
  let (la, lb) = (luminance(a), luminance(b))
  return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

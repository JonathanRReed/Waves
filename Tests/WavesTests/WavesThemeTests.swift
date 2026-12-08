import SwiftUI
import Testing

@testable import Waves

@Test func wavesAppearanceResolvesSystemAndOverridesIndependently() {
  #expect(WavesAppearance.system.resolve(systemColorScheme: .light) == .light)
  #expect(WavesAppearance.system.resolve(systemColorScheme: .dark) == .dark)
  #expect(WavesAppearance.light.resolve(systemColorScheme: .dark) == .light)
  #expect(WavesAppearance.dark.resolve(systemColorScheme: .light) == .dark)
}

@Test func increasedContrastUsesAThemeSpecificStrongerHairline() {
  for palette in WavesPalette.allCases {
    for colorScheme in [ColorScheme.light, .dark] {
      let theme = WavesTheme(palette: palette, colorScheme: colorScheme)
      #expect(theme.hairline(increasedContrast: false) == theme.stroke)
      #expect(theme.hairline(increasedContrast: true) == theme.strongStroke)
      #expect(theme.stroke != theme.strongStroke)
    }
  }
}

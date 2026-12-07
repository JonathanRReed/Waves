import Foundation
import Testing

@testable import Waves

@Test @MainActor func systemSettingsServiceValidatesURLSchemes() throws {
  for destination in SystemSettingsDestination.allCases {
    let url = try #require(destination.url)
    #expect(SystemSettingsService.isAllowedSettingsURL(url))
  }
  #expect(
    !SystemSettingsService.isAllowedSettingsURL(try #require(URL(string: "https://example.com")))
  )
  #expect(
    !SystemSettingsService.isAllowedSettingsURL(try #require(URL(string: "file:///tmp/settings")))
  )
}

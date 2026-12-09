import Foundation
import Testing

@testable import WavesAudioCore

@Test func profileDecodingRejectsOversizedStructure() throws {
  let longName = String(repeating: "n", count: Profile.maxNameLength + 1)
  let longNameData = try JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString,
    "name": longName,
    "entries": [],
    "createdAt": 0,
    "updatedAt": 0,
  ])
  #expect(throws: DecodingError.self) {
    try JSONDecoder().decode(Profile.self, from: longNameData)
  }

  let entries = (0...Profile.maxEntries).map { ["appID": "app.\($0)"] }
  let tooManyEntriesData = try JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString,
    "name": "Too many entries",
    "entries": entries,
    "createdAt": 0,
    "updatedAt": 0,
  ])
  #expect(throws: DecodingError.self) {
    try JSONDecoder().decode(Profile.self, from: tooManyEntriesData)
  }
}

@Test func backendStatusDecodeUsesTheBoundedInitializer() throws {
  let data = try JSONSerialization.data(withJSONObject: [
    "isAudioComponentInstalled": true,
    "hasRequiredPermissions": true,
    "isRouteRecoveryHealthy": true,
    "lastError": String(repeating: "x", count: BackendStatus.maxErrorLength + 500),
  ])

  let decoded = try JSONDecoder().decode(BackendStatus.self, from: data)

  #expect(decoded.lastError?.count == BackendStatus.maxErrorLength)
}

@Test func appDiscoveryMatchesPrefixHelperFamilies() {
  #expect(
    AppDiscoveryPolicy.bundleFamilyMatches(
      appBundleID: "net.imput.helium",
      candidateBundleID: "net.imput.helium.helper.renderer"
    )
  )
}

@Test func appDiscoveryMatchesZenSiblingPluginContainer() {
  #expect(
    AppDiscoveryPolicy.bundleFamilyMatches(
      appBundleID: "app.zen-browser.zen",
      candidateBundleID: "app.zen-browser.plugincontainer"
    )
  )
}

@Test func appDiscoveryDoesNotCollapseUnrelatedAppleApps() {
  #expect(
    !AppDiscoveryPolicy.bundleFamilyMatches(
      appBundleID: "com.apple.Music",
      candidateBundleID: "com.apple.Safari"
    )
  )
}

@Test func appDiscoveryFiltersHelperRowsFromVisibleMixer() {
  #expect(
    !AppDiscoveryPolicy.isManageableApp(
      named: "Zen Plugin Container",
      bundleID: "app.zen-browser.plugincontainer"
    )
  )
  #expect(
    AppDiscoveryPolicy.isManageableApp(
      named: "Zen",
      bundleID: "app.zen-browser.zen"
    )
  )
}

@Test func applyProfilePartialEntryOnlyChangesSetFields() async throws {
  let app = AudioApp(
    id: "test.app", logicalID: "test.app", displayName: "Test App",
    category: .media, desiredVolume: 0.4, isMuted: false, volumeBoost: 2.0
  )
  let backend = PreviewAudioControlBackend(
    snapshot: AudioSessionSnapshot(
      apps: [app], currentDevice: nil, recentDeviceIDs: [],
      supportMatrix: SupportMatrix(entries: []),
      backendStatus: BackendStatus(isAudioComponentInstalled: true, hasRequiredPermissions: true, isRouteRecoveryHealthy: true)
    )
  )

  // A mute-only entry must mute without disturbing volume or boost.
  let muteOnly = Profile(name: "Mute", entries: [ProfileEntry(appID: "test.app", isMuted: true)])
  _ = try await backend.applyProfile(muteOnly)
  let after = await backend.currentSnapshot().apps[0]
  #expect(after.isMuted == true)
  #expect(after.desiredVolume == 0.4)
  #expect(after.volumeBoost == 2.0)
}

@Test func profileSavesAndAppliesVolumeBoost() async throws {
  let app = AudioApp(
    id: "test.app",
    logicalID: "test.app",
    displayName: "Test App",
    category: .media,
    desiredVolume: 0.4,
    isMuted: false,
    volumeBoost: 3.0
  )

  let backend = PreviewAudioControlBackend(
    snapshot: AudioSessionSnapshot(
      apps: [app],
      currentDevice: nil,
      recentDeviceIDs: [],
      supportMatrix: SupportMatrix(entries: []),
      backendStatus: BackendStatus(
        isAudioComponentInstalled: true,
        hasRequiredPermissions: true,
        isRouteRecoveryHealthy: true
      ),
      updatedAt: .now
    )
  )

  let saved = try await backend.saveCurrentProfile(named: "Boosted")
  #expect(saved.entries[0].volumeBoost == 3.0)

  try await backend.setVolumeBoost(1.0, forAppID: "test.app")
  _ = try await backend.applyProfile(saved)

  let restoredApp = await backend.currentSnapshot().apps[0]
  #expect(restoredApp.volumeBoost == 3.0)
}

@Test func audioAppOmitsRuntimeIconWhenEncodingButReadsLegacyIconData() throws {
  let iconData = Data([1, 2, 3, 4])
  let app = AudioApp(
    id: "icon.app",
    displayName: "Icon App",
    iconTIFFData: iconData,
    category: .media
  )

  let encoded = try JSONEncoder().encode(app)
  let encodedObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
  #expect(encodedObject["iconTIFFData"] == nil)

  var legacyObject = encodedObject
  legacyObject["iconTIFFData"] = iconData.base64EncodedString()
  let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
  let decoded = try JSONDecoder().decode(AudioApp.self, from: legacyData)
  #expect(decoded.iconTIFFData == iconData)
}

@Test func audioAppDoesNotSaveOrRestoreMeterSamples() throws {
  let app = AudioApp(id: "preview.app", displayName: "Preview", category: .media, peakLevel: 0.8, rmsLevel: 0.6)
  let data = try JSONEncoder().encode(app)
  var stored = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(stored["peakLevel"] == nil)
  #expect(stored["rmsLevel"] == nil)

  stored["peakLevel"] = 0.8
  stored["rmsLevel"] = 0.6
  let legacy = try JSONSerialization.data(withJSONObject: stored)
  let restored = try JSONDecoder().decode(AudioApp.self, from: legacy)
  #expect(restored.peakLevel == 0)
  #expect(restored.rmsLevel == 0)
}

@Test func audioAppDerivesNonpersistedFoldedDisplayNameSortKey() throws {
  let apps = [
    AudioApp(id: "zoom", displayName: "Zoom", category: .media),
    AudioApp(id: "atna", displayName: "ÄTNA", category: .media),
    AudioApp(id: "beta", displayName: "beta", category: .media),
  ]

  #expect(apps[1].displayNameSortKey == "atna")
  #expect(apps.sorted { $0.displayNameSortKey < $1.displayNameSortKey }.map(\.id) == ["atna", "beta", "zoom"])

  let encoded = try JSONEncoder().encode(apps[1])
  let encodedObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
  #expect(encodedObject["displayNameSortKey"] == nil)
  let decoded = try JSONDecoder().decode(AudioApp.self, from: encoded)
  #expect(decoded.displayNameSortKey == "atna")
}

@Test func profileEncodesAndDecodesCorrectly() throws {
  let profile = Profile(
    id: UUID(),
    name: "Test Profile",
    entries: [
      ProfileEntry(appID: "app1", desiredVolume: 0.5, isMuted: false),
      ProfileEntry(appID: "app2", desiredVolume: 0.75, isMuted: true, volumeBoost: 2.0),
    ],
    createdAt: .now,
    updatedAt: .now
  )

  let encoder = JSONEncoder()
  let data = try encoder.encode(profile)
  let decoder = JSONDecoder()
  let decoded = try decoder.decode(Profile.self, from: data)

  #expect(decoded.name == "Test Profile")
  #expect(decoded.entries.count == 2)
  #expect(decoded.entries[0].desiredVolume == 0.5)
  #expect(decoded.entries[1].isMuted == true)
  #expect(decoded.entries[1].volumeBoost == 2.0)
}

@Test func profileEntryDecodesLegacyEntryAndClampsImportedValues() throws {
  // A legacy preset entry carried concrete levels: it must decode into a
  // level-bearing profile entry (clamped), not a membership-only one.
  let legacyJSON = #"{"appID":"legacy.app","desiredVolume":1.5,"isMuted":false}"#.data(using: .utf8)!
  let legacyEntry = try JSONDecoder().decode(ProfileEntry.self, from: legacyJSON)

  #expect(legacyEntry.appID == "legacy.app")
  #expect(legacyEntry.hasLevels)
  #expect(legacyEntry.desiredVolume == 1.0)
  #expect(legacyEntry.isMuted == false)
  // Boost was absent in the legacy entry, so it stays unset (membership for boost).
  #expect(legacyEntry.volumeBoost == nil)

  let boostedJSON = #"{"appID":"boosted.app","desiredVolume":0.5,"isMuted":true,"volumeBoost":12}"#.data(using: .utf8)!
  let boostedEntry = try JSONDecoder().decode(ProfileEntry.self, from: boostedJSON)
  #expect(boostedEntry.volumeBoost == 4.0)
}

@Test func profileEntryMembershipOnlyHasNoLevels() throws {
  let entry = ProfileEntry(appID: "group.member")
  #expect(!entry.hasLevels)

  // Round-trips without fabricating level keys.
  let data = try JSONEncoder().encode(entry)
  let json = String(decoding: data, as: UTF8.self)
  #expect(!json.contains("desiredVolume"))
  let decoded = try JSONDecoder().decode(ProfileEntry.self, from: data)
  #expect(!decoded.hasLevels)
}

@Test func profileEntrySanitizesNonFiniteFloatingPointValues() {
  let nanEntry = ProfileEntry(appID: "nan.app", desiredVolume: .nan, volumeBoost: .nan)
  #expect(nanEntry.desiredVolume == nil)
  #expect(nanEntry.volumeBoost == nil)

  let infEntry = ProfileEntry(appID: "inf.app", desiredVolume: .infinity, volumeBoost: -.infinity)
  #expect(infEntry.desiredVolume == nil)
  #expect(infEntry.volumeBoost == nil)
}

@Test func profileSanitizesNonFiniteDates() {
  let nanDate = Date(timeIntervalSinceReferenceDate: .nan)
  let infDate = Date(timeIntervalSinceReferenceDate: .infinity)
  let profile = Profile(
    name: "NonFiniteDates",
    entries: [],
    createdAt: nanDate,
    updatedAt: infDate
  )

  #expect(profile.createdAt == .distantPast)
  #expect(profile.updatedAt == .distantPast)
}

@Test func profileEntryDecodeSanitizesNonFiniteFloatStrings() throws {
  let decoder = JSONDecoder()
  decoder.nonConformingFloatDecodingStrategy = .convertFromString(
    positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")

  let json = #"{"appID":"nan.app","desiredVolume":"NaN","volumeBoost":"Infinity"}"#.data(using: .utf8)!
  let entry = try decoder.decode(ProfileEntry.self, from: json)
  #expect(entry.desiredVolume == nil)
  #expect(entry.volumeBoost == nil)
}

@Test func audioAppSanitizesNonFiniteFloatingPointValues() {
  let nanApp = AudioApp(
    id: "nan.app",
    displayName: "NaN App",
    category: .media,
    peakLevel: .nan,
    rmsLevel: .nan,
    desiredVolume: .nan,
    appliedVolume: .nan,
    volumeBoost: .nan
  )
  #expect(nanApp.desiredVolume == 1.0)
  #expect(nanApp.appliedVolume == nil)
  #expect(nanApp.volumeBoost == 1.0)
  #expect(nanApp.peakLevel == 0.0)
  #expect(nanApp.rmsLevel == 0.0)

  let infApp = AudioApp(
    id: "inf.app",
    displayName: "Infinity App",
    category: .media,
    peakLevel: .infinity,
    rmsLevel: -.infinity,
    desiredVolume: .infinity,
    appliedVolume: -.infinity,
    volumeBoost: .infinity
  )
  #expect(infApp.desiredVolume == 1.0)
  #expect(infApp.appliedVolume == nil)
  #expect(infApp.volumeBoost == 1.0)
  #expect(infApp.peakLevel == 0.0)
  #expect(infApp.rmsLevel == 0.0)
}

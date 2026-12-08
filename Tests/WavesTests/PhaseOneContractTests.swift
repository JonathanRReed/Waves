import Foundation
import Testing
import WavesAudioCore

@testable import Waves

@Test func persistedAppAudioIntentSanitizesAndRoundTrips() throws {
  let longID = String(repeating: "a", count: 300)
  let intent = PersistedAppAudioIntent(
    appID: longID,
    desiredVolume: .infinity,
    isMuted: true,
    volumeBoost: .nan,
    equalizerSettings: EqualizerSettings(isEnabled: true),
    targetDeviceUID: String(repeating: "d", count: 300)
  )

  #expect(intent.appID.count == 256)
  #expect(intent.desiredVolume == 1)
  #expect(intent.volumeBoost == 1)
  #expect(intent.targetDeviceUID?.count == 256)

  let data = try JSONEncoder().encode(intent)
  let decoded = try JSONDecoder().decode(PersistedAppAudioIntent.self, from: data)
  #expect(decoded == intent)

  let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(json["generation"] == nil)
  #expect(json["appliedVolume"] == nil)
  #expect(json["routingState"] == nil)
  #expect(json["muteSource"] == nil)
}

@Test func audioFormatPlanRejectsUnknownAndInvalidGeometry() {
  #expect(
    AudioFormatPlan(
      sampleFormat: .float32,
      sampleRate: 48_000,
      channelCount: 2,
      isInterleaved: true,
      bytesPerSample: 4,
      bytesPerFrame: 8
    ) != nil)
  #expect(
    AudioFormatPlan(
      sampleFormat: .unknown,
      sampleRate: 48_000,
      channelCount: 2,
      isInterleaved: true,
      bytesPerSample: 4,
      bytesPerFrame: 8
    ) == nil)
  #expect(
    AudioFormatPlan(
      sampleFormat: .int16,
      sampleRate: 48_000,
      channelCount: 2,
      isInterleaved: true,
      bytesPerSample: 2,
      bytesPerFrame: 2
    ) == nil)
  #expect(
    AudioFormatPlan(
      sampleFormat: .float32,
      sampleRate: 48_000,
      channelCount: 2,
      isInterleaved: true,
      bytesPerSample: 2,
      bytesPerFrame: 4
    ) == nil)
  #expect(
    AudioFormatPlan(
      sampleFormat: .float32,
      sampleRate: 48_000,
      channelCount: .max,
      isInterleaved: true,
      bytesPerSample: 4,
      bytesPerFrame: .max
    ) == nil)
}

@Test func workspaceBackendExposesItsAuthorizationState() async {
  let backend = WorkspaceAudioControlBackend()

  #expect(await backend.captureAuthorizationResult() == .undetermined)
  #expect(await backend.audioCapabilityMode() == .limited)
}

@MainActor
@Test func diagnosticsMetadataUsesInjectedValuesAndAppStoreAcceptsInjectedDependencies() async {
  let metadata = DiagnosticsMetadata(
    bundleInfo: [
      "CFBundleShortVersionString": " 1.1.0 \n",
      "CFBundleVersion": " 42 ",
    ],
    operatingSystemVersion: " macOS Test 99.1 \n"
  )
  #expect(metadata.shortVersion == "1.1.0")
  #expect(metadata.buildVersion == "42")
  #expect(metadata.operatingSystemVersion == "macOS Test 99.1")

  let developmentMetadata = DiagnosticsMetadata(
    bundleInfo: [:],
    operatingSystemVersion: ""
  )
  #expect(developmentMetadata.shortVersion == "development")
  #expect(developmentMetadata.buildVersion == "development")
  #expect(developmentMetadata.operatingSystemVersion == "unknown")

  let previousBootstrapStore = AppDelegate.bootstrapStore
  defer { AppDelegate.bootstrapStore = previousBootstrapStore }

  let preferences = MemoryPreferencesStore()
  let profiles = MemoryProfilesStore()
  let sessions = MemorySessionStore()
  let presets = MemoryDevicePresetsStore()
  let login = MemoryLoginItemService()
  var createdStore: AppStore?
  let composition = WavesComposition {
    let store = AppStore(
      backend: PreviewAudioControlBackend(),
      preferencesStore: preferences,
      profileStore: profiles,
      sessionStore: sessions,
      loginItemService: login,
      deviceVolumePresetsStore: presets
    )
    createdStore = store
    return store
  }

  _ = WavesApp(composition: composition)
  await createdStore?.drainPersistenceTasks()

  #expect(createdStore?.preferences.showRecentApps == true)
  #expect(preferences.saveCount == 1)
  #expect(AppDelegate.bootstrapStore === createdStore)
}

@MainActor
@Test func appStoreMigratesLegacyAudioIntentsOnlyAtVersionZero() async {
  var session = AudioSessionSnapshot.empty
  session.apps = [
    AudioApp(
      id: "com.example.session",
      displayName: "Session App",
      category: .media,
      desiredVolume: 0.4
    )
  ]
  let legacyEqualizer = EqualizerSettings(isEnabled: true)

  let preferences = MemoryPreferencesStore()
  preferences.value.urlSchemeAutomationAcknowledged = true
  preferences.value.appAudioIntentMigrationVersion = 0
  preferences.value.appEqualizerSettings["com.example.eq"] = legacyEqualizer
  let sessions = MemorySessionStore()
  sessions.value = session

  let firstStore = AppStore(
    backend: PreviewAudioControlBackend(),
    preferencesStore: preferences,
    profileStore: MemoryProfilesStore(),
    sessionStore: sessions,
    loginItemService: MemoryLoginItemService(),
    deviceVolumePresetsStore: MemoryDevicePresetsStore()
  )
  await firstStore.drainPersistenceTasks()

  #expect(preferences.value.appAudioIntentMigrationVersion == 1)
  #expect(preferences.value.appAudioIntents["com.example.session"]?.desiredVolume == 0.4)
  #expect(preferences.value.appAudioIntents["com.example.eq"]?.equalizerSettings == legacyEqualizer)
  #expect(preferences.saveCount == 1)

  var alreadyMigrated = preferences.value
  alreadyMigrated.appAudioIntents = [:]
  let secondPreferences = MemoryPreferencesStore()
  secondPreferences.value = alreadyMigrated
  let secondSessions = MemorySessionStore()
  secondSessions.value = session

  let secondStore = AppStore(
    backend: PreviewAudioControlBackend(),
    preferencesStore: secondPreferences,
    profileStore: MemoryProfilesStore(),
    sessionStore: secondSessions,
    loginItemService: MemoryLoginItemService(),
    deviceVolumePresetsStore: MemoryDevicePresetsStore()
  )
  await secondStore.drainPersistenceTasks()

  #expect(secondPreferences.value.appAudioIntentMigrationVersion == 1)
  #expect(secondPreferences.value.appAudioIntents.isEmpty)
  #expect(secondPreferences.saveCount == 0)
}

@MainActor
@Test func appStoreTracksPersistenceFailureAndShowsDebouncedWarning() async {
  let preferences = MemoryPreferencesStore()
  preferences.saveError = AppStorePersistenceTestError.writeFailed
  let store = AppStore(
    backend: PreviewAudioControlBackend(),
    preferencesStore: preferences,
    profileStore: MemoryProfilesStore(),
    sessionStore: MemorySessionStore(),
    loginItemService: MemoryLoginItemService(),
    deviceVolumePresetsStore: MemoryDevicePresetsStore()
  )

  await store.drainPersistenceTasks()

  #expect(store.persistenceFailureCount == 1)
  #expect(store.lastPersistenceError?.contains("settings") == true)
  #expect(store.trackedPersistenceTaskCount == 0)
  #expect(
    store.toasts.contains {
      $0.title == "Changes may not be saved"
        && $0.detail == "Waves couldn't save settings. Injected write failure"
    })
}

private enum AppStorePersistenceTestError: LocalizedError {
  case writeFailed

  var errorDescription: String? { "Injected write failure" }
}

private final class MemoryPreferencesStore: PreferencesPersisting, @unchecked Sendable {
  var value = UserPreferences()
  var saveCount = 0
  var saveError: Error?
  func load() -> UserPreferences { value }
  func save(_ preferences: UserPreferences) async throws {
    if let saveError { throw saveError }
    value = preferences
    saveCount += 1
  }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

private final class MemoryProfilesStore: ProfilesPersisting, @unchecked Sendable {
  var value = Profile.defaults
  func load(defaults: [Profile]) -> [Profile] { value }
  func save(_ profiles: [Profile]) async throws { value = profiles }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

private final class MemorySessionStore: SessionPersisting, @unchecked Sendable {
  var value: AudioSessionSnapshot?
  func load() -> AudioSessionSnapshot? { value }
  func save(_ snapshot: AudioSessionSnapshot) async throws { value = snapshot }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

private final class MemoryDevicePresetsStore: DeviceVolumePresetsPersisting, @unchecked Sendable {
  var value = DeviceVolumePresets()
  func load() -> DeviceVolumePresets { value }
  func save(_ presets: DeviceVolumePresets) async throws { value = presets }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

@MainActor
private final class MemoryLoginItemService: LoginItemServicing {
  var status = LoginItemStatus(
    isEnabled: false,
    isUserIntentEnabled: false,
    statusDescription: "Disabled"
  )
  func setEnabled(_ enabled: Bool) throws {
    status.isEnabled = enabled
    status.isUserIntentEnabled = enabled
  }
  func openSystemSettingsLoginItems() {}
}

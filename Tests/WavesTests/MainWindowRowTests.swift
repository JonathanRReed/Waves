import Foundation
import Testing
import WavesAudioCore

@testable import Waves

@Suite("Main window rows")
struct MainWindowRowTests {
  @Test("A row that cannot be adjusted always says why")
  func everyBlockedRouteHasASentence() {
    for context in [
      RouteHealthContext.verifiedRouterOwnership, .unattributableRouterFallback,
      .routerMixedOutput, .geometryRecoveryInProgress, .geometryRecoveryExhausted,
    ] {
      let app = rowApp(context: context)
      #expect(!MixerRouteControlPolicy(app: app).allowsAudioControl)
      let block = MixerRowBlock(app: app, isExcluded: false, outputIDs: ["speakers"])
      #expect(block?.sentence(for: app).isEmpty == false, "\(context)")
    }
  }

  @Test("An app Waves can adjust keeps its slider")
  func controllableRoutesKeepTheirControls() {
    for app in [
      rowApp(), rowApp(state: .monitorOnly), rowApp(state: .error),
      rowApp(context: .waveLinkBridge),
    ] {
      #expect(MixerRowBlock(app: app, isExcluded: false, outputIDs: ["speakers"]) == nil)
    }
  }

  @Test("A vanished output says Waves stopped controlling the app, until it returns")
  func missingChosenOutput() {
    let released = rowApp(state: .error, target: "headphones")

    let block = MixerRowBlock(app: released, isExcluded: false, outputIDs: ["speakers"])
    #expect(block == .outputMissing)
    #expect(block?.sentence(for: released).contains("isn't controlling") == true)

    #expect(
      MixerRowBlock(app: released, isExcluded: false, outputIDs: ["speakers", "headphones"]) == nil)
    // Before the first device scan nothing is known to be missing.
    #expect(MixerRowBlock(app: released, isExcluded: false, outputIDs: []) == nil)
  }

  @MainActor
  @Test("Forgetting a saved level removes only this app on this output")
  func forgettingOneSavedLevel() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("waves-saved-level-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = rowApp(target: "headphones")
    let speakers = AudioDevice(id: "speakers", name: "Speakers", kind: .builtInOutput)
    var preferences = UserPreferences()
    preferences.hasCompletedPrivacySetup = true
    preferences.enablePerDeviceVolumePresets = true
    var presets = DeviceVolumePresets()
    let saved = AppVolumeSettings(desiredVolume: 0.3)
    presets.deviceVolumes = [
      "speakers": [app.logicalID: saved, "com.example.other": saved],
      "headphones": [app.logicalID: saved],
    ]
    let preferencesStore = PreferencesStore(directory: directory)
    let sessionStore = SessionStore(directory: directory)
    let presetsStore = DeviceVolumePresetsStore(directory: directory)
    let snapshot = AudioSessionSnapshot(
      apps: [app], currentDevice: speakers, recentDeviceIDs: [speakers.id],
      supportMatrix: SupportMatrix(entries: []),
      backendStatus: BackendStatus(
        isAudioComponentInstalled: true, hasRequiredPermissions: true,
        isRouteRecoveryHealthy: true))
    try await preferencesStore.save(preferences)
    try await preferencesStore.flush()
    try await sessionStore.save(snapshot)
    try await sessionStore.flush()
    try await presetsStore.save(presets)
    try await presetsStore.flush()
    let store = AppStore(
      backend: PreviewAudioControlBackend(snapshot: snapshot),
      preferencesStore: preferencesStore,
      profileStore: ProfileStore(directory: directory),
      sessionStore: sessionStore,
      loginItemService: LoginItemService(),
      deviceVolumePresetsStore: presetsStore,
      initialStartupState: .running)
    await store.drainPersistenceTasks()
    #expect(store.hasSavedLevelForCurrentOutput(app))

    store.forgetSavedLevelForCurrentOutput(app)
    await store.drainPersistenceTasks()

    #expect(!store.hasSavedLevelForCurrentOutput(app))
    let onDisk = presetsStore.load().deviceVolumes
    #expect(onDisk["speakers"]?[app.logicalID] == nil)
    #expect(onDisk["speakers"]?["com.example.other"] != nil)
    #expect(onDisk["headphones"]?[app.logicalID] != nil)
  }
}

private func rowApp(
  state: RoutingState = .managed, target: String? = nil, context: RouteHealthContext? = nil
) -> AudioApp {
  AudioApp(
    id: "row.runtime", logicalID: "com.example.row", displayName: "Player", category: .media,
    desiredVolume: 0.6, appliedVolume: state == .managed ? 0.6 : nil, routingState: state,
    compatibility: .supported, targetDeviceUID: target, routeHealthContext: context)
}

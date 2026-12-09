import Foundation
import SwiftUI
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
  @Test("Equalizer and boost can be reached before the pointer is over the row")
  func hiddenRowToolsStayAccessible() {
    let app = transactionTestApp()
    let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())
    HostedView.setAssistiveClient(true)
    defer { HostedView.setAssistiveClient(false) }
    let row = HostedView(MixerRowView(app: app).environment(fixture.store), width: 700, height: 100)
    defer { row.close() }
    row.settle()

    #expect(row.controlNames().contains("Open equalizer for Test App"))
    #expect(row.controlNames().contains("Boost for Test App"))
  }

  @MainActor
  @Test("Adaptive Mix priorities can be set before it is turned on")
  func prioritiesAreOfferedWhileAdaptiveMixIsOff() {
    let fixture = makeTransactionFixture(apps: [transactionTestApp()], device: transactionTestDevice())
    #expect(fixture.store.preferences.adaptiveMixMode == .off)
    HostedView.setAssistiveClient(true)
    defer { HostedView.setAssistiveClient(false) }
    let sound = HostedView(
      SoundWorkspaceView().environment(fixture.store), width: 800, height: 1200)
    defer { sound.close() }
    sound.settle()

    #expect(sound.controlNames().contains("Priority for Test App"))
  }

  @MainActor
  @Test("An assistive adjustment moves an equalizer band by a small step")
  func equalizerBandStepsByHalfADecibel() throws {
    var gains: [Float] = []
    HostedView.setAssistiveClient(true)
    defer { HostedView.setAssistiveClient(false) }
    let row = HostedView(
      EqualizerBandRow(band: EqualizerBandCatalog.simple[0], gainDB: 1, tint: .blue) {
        gains.append($0)
      },
      width: 500, height: 60)
    defer { row.close() }
    row.settle()

    try row.perform("accessibilityPerformIncrement", on: "Low gain")
    try row.perform("accessibilityPerformDecrement", on: "Low gain")

    // The custom action steps 0.5 dB; older macOS applies the slider's own
    // step, about 1 dB. Either is a small, audible step the right way.
    #expect(gains.count == 2)
    #expect(gains[0] > 1 && gains[0] <= 2)
    #expect(gains[1] >= 0 && gains[1] < 1)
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

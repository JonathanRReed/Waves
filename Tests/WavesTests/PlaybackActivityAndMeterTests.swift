import AudioToolbox
import Foundation
import Testing
import WavesAudioCore

@testable import Waves

// MARK: - Playback noticed as it starts and stops

@Test func startingAndStoppingOutputMovesRowsWithoutARefresh() async {
  let audible = LockedAudibleIndex()
  let player = activityApp("com.example.player", pid: 42, bundle: "/Applications/Player.app")
  let browser = activityApp("com.example.browser", pid: 50, bundle: "/Applications/Browser.app")
  var failed = activityApp("com.example.failed", pid: 60, bundle: "/Applications/Failed.app")
  failed.routingState = .error
  failed.notes = "The route could not be rebuilt."
  let backend = WorkspaceAudioControlBackend(
    testingSnapshot: activitySnapshot([player, browser, failed]),
    applicationCaptureProvider: { AppRuntimeDiscovery.Capture(applications: []) },
    audibleProcessIndexProvider: { audible.value }
  )
  var events = backend.outputActivityEvents.makeAsyncIterator()

  audible.value = .init(pids: [42, 60])
  await backend.outputActivityDidChange()
  #expect(await events.next() != nil)
  var apps = await backend.currentSnapshot().apps
  #expect(apps.state("com.example.player") == .live)
  #expect(apps.first { $0.logicalID == "com.example.player" }?.isProducingOutput == true)
  #expect(apps.state("com.example.browser") == .monitorOnly)
  // A row discovery explains keeps its explanation; only its output flag moves.
  #expect(apps.state("com.example.failed") == .error)
  #expect(apps.first { $0.logicalID == "com.example.failed" }?.isProducingOutput == true)

  // A browser plays through a helper that NSWorkspace never lists.
  audible.value = .init(pids: [99], parentBundlePaths: ["/Applications/Browser.app"])
  await backend.outputActivityDidChange()
  #expect(await events.next() != nil)
  apps = await backend.currentSnapshot().apps
  #expect(apps.state("com.example.player") == .monitorOnly)
  #expect(apps.first { $0.logicalID == "com.example.player" }?.isProducingOutput == false)
  #expect(apps.state("com.example.browser") == .live)
}

@MainActor
@Test func theMixerShowsAnAppPlayingAsSoonAsItsOutputStarts() async throws {
  let audible = LockedAudibleIndex()
  let player = activityApp("com.example.player", pid: 42, bundle: "/Applications/Player.app")
  let snapshot = activitySnapshot([player])
  let backend = WorkspaceAudioControlBackend(
    testingSnapshot: snapshot,
    applicationCaptureProvider: { AppRuntimeDiscovery.Capture(applications: []) },
    audibleProcessIndexProvider: { audible.value }
  )
  var preferences = UserPreferences()
  preferences.hasCompletedPrivacySetup = true
  preferences.urlSchemeAutomationAcknowledged = true
  preferences.appAudioIntentMigrationVersion = 1
  let store = AppStore(
    backend: backend,
    preferencesStore: MemoryPreferencesStore(value: preferences),
    profileStore: MemoryProfilesStore(),
    sessionStore: MemorySessionStore(value: snapshot),
    loginItemService: StubLoginItemService(),
    deviceVolumePresetsStore: MemoryDevicePresetsStore()
  )
  store.start()
  await store.waitForAudioStartup()
  #expect(store.startupState == .running)
  let row = { store.session.apps.first { $0.logicalID == "com.example.player" } }
  #expect(row().map(store.isLive) == false)

  audible.value = .init(pids: [42])
  await backend.outputActivityDidChange()
  try await waitUntil { row().map(store.isLive) == true }

  audible.value = .init()
  await backend.outputActivityDidChange()
  try await waitUntil { row().map(store.isLive) == false }

  _ = await store.shutdown()
}

@Test func aManagedAppsNewAudioProcessJoinsItsRouteAsSoonAsItStartsPlaying() async throws {
  let audible = LockedAudibleIndex()
  let processObjects = LockedProcessObjects([11])
  let built = LockedControllers()
  var player = activityApp("com.example.player", pid: 42, bundle: "/Applications/Player.app")
  player.routingState = .live
  let backend = WorkspaceAudioControlBackend(
    testingSnapshot: activitySnapshot([player]),
    captureAuthorization: .authorized,
    controllerFactory: { app, processObjectIDs, _, _, _ in
      // A loaded test runner can take longer than 20 ms to serve a queue,
      // which would abandon the handoff this test is about.
      let controller = try PerAppTapController.testingController(
        appID: app.id, logicalID: app.logicalID, targetProcessObjectIDs: processObjectIDs,
        callbackQueueWaitLimit: .seconds(5))
      built.append(controller)
      return controller
    },
    processTargetResolver: { _ in .testing(processObjectIDs: processObjects.value) },
    outputDeviceUIDProvider: { _ in "device.current" },
    deviceFormatObservationProvider: { _ in .alive(DeviceFormatSignature(sampleRate: 48_000, outputChannelCount: 2)) },
    audibleProcessIndexProvider: { audible.value }
  )
  #expect(await backend.applyAppIntent(dragIntent(0.3, generation: 1, reason: .userEdit)).outcome == .applied)

  // Playback that the route already covers rebuilds nothing.
  audible.value = .init(pids: [42])
  await backend.outputActivityDidChange()
  #expect(built.all.count == 1)

  // The app's audio helper restarts as a new process, which the tap does not
  // cover: it would play at full level.
  processObjects.value = [11, 12]
  audible.value = .init(pids: [42, 77], parentBundlePaths: ["/Applications/Player.app"])
  await backend.outputActivityDidChange()

  let route = try #require(built.all.last)
  #expect(built.all.count == 2)
  #expect(route.targetProcessObjectIDs == [11, 12])
  #expect(route.settledGainsForTesting().volume == 0.3)
}

// MARK: - Meters

@Test func aPeakBetweenTwoReadsReachesTheMeterOnce() throws {
  let controller = try PerAppTapController.testingController(appID: "test.meter")
  _ = meterRender(controller, value: 0.9)
  for _ in 0..<20 { _ = meterRender(controller, value: 0.1) }

  let first = controller.takeLevels()
  #expect(abs(first.peak - 0.9) < 1e-5)
  #expect(abs(first.sourcePeak - 0.9) < 1e-5)

  _ = meterRender(controller, value: 0.1)
  let second = controller.takeLevels()
  #expect(abs(second.peak - 0.1) < 1e-5)
}

@Test func theMixerReadsAManagedAppsLevelStraightFromItsRoute() async throws {
  let controller = try PerAppTapController.testingController(
    appID: "com.example.player", volume: 0.5)
  var player = activityApp("com.example.player", pid: 42, bundle: "/Applications/Player.app")
  player.routingState = .managed
  player.desiredVolume = 0.5
  player.appliedVolume = 0.5
  let backend = WorkspaceAudioControlBackend(
    testingSnapshot: activitySnapshot([player]),
    testingControllers: [controller]
  )
  _ = meterRender(controller, value: 0.8)

  let levels = try #require(await backend.audioLevels()["com.example.player"])
  #expect(abs(levels.peak - 0.4) < 1e-5)
  #expect(abs(levels.sourcePeak - 0.8) < 1e-5)
}

// MARK: - Volume drag

@Test func aDragMovesTheRouteWithoutResolvingTheAppAndItsCommitChecksAgain() async throws {
  let resolves = LockedCount()
  let conflictChecks = LockedCount()
  let built = LockedControllers()
  var player = activityApp("com.example.player", pid: 42, bundle: "/Applications/Player.app")
  player.routingState = .live
  let backend = WorkspaceAudioControlBackend(
    testingSnapshot: activitySnapshot([player]),
    captureAuthorization: .authorized,
    verifiedRouterConflictProvider: { _ in
      conflictChecks.increment()
      return nil
    },
    controllerFactory: { app, processObjectIDs, _, _, _ in
      let controller = try PerAppTapController.testingController(
        appID: app.id, logicalID: app.logicalID, targetProcessObjectIDs: processObjectIDs)
      built.append(controller)
      return controller
    },
    processTargetResolver: { _ in
      resolves.increment()
      return .testing(processObjectIDs: [7])
    }
  )

  #expect(await backend.applyAppIntent(dragIntent(0.6, generation: 1, reason: .userEdit)).outcome == .applied)
  let controller = try #require(built.all.first)
  let resolvesAfterBuild = resolves.value
  let checksAfterBuild = conflictChecks.value

  for (step, volume) in [Float(0.5), 0.4, 0.3].enumerated() {
    let result = await backend.applyAppIntent(dragIntent(volume, generation: UInt64(2 + step), reason: .volumeDrag))
    #expect(result.outcome == .applied)
    #expect(controller.settledGainsForTesting().volume == volume)
  }
  #expect(resolves.value == resolvesAfterBuild)
  #expect(conflictChecks.value == checksAfterBuild)
  #expect(built.all.count == 1)

  // Committing the value the drag ended on is still a full apply.
  let commit = await backend.applyAppIntent(dragIntent(0.3, generation: 5, reason: .userEdit))
  #expect(commit.outcome == .applied)
  #expect(resolves.value > resolvesAfterBuild)
  #expect(conflictChecks.value > checksAfterBuild)
  #expect(controller.settledGainsForTesting().volume == 0.3)

  // With nothing moved since, the next identical commit is a no-op again.
  #expect(await backend.applyAppIntent(dragIntent(0.3, generation: 6, reason: .userEdit)).outcome == .noChange)
}

@Test func aDragStepOlderThanTheCommitIsIgnored() async throws {
  let built = LockedControllers()
  var player = activityApp("com.example.player", pid: 42, bundle: "/Applications/Player.app")
  player.routingState = .live
  let backend = WorkspaceAudioControlBackend(
    testingSnapshot: activitySnapshot([player]),
    captureAuthorization: .authorized,
    controllerFactory: { app, processObjectIDs, _, _, _ in
      let controller = try PerAppTapController.testingController(
        appID: app.id, logicalID: app.logicalID, targetProcessObjectIDs: processObjectIDs)
      built.append(controller)
      return controller
    },
    processTargetResolver: { _ in .testing(processObjectIDs: [7]) }
  )
  _ = await backend.applyAppIntent(dragIntent(0.6, generation: 2, reason: .userEdit))

  let late = await backend.applyAppIntent(dragIntent(0.2, generation: 1, reason: .volumeDrag))

  #expect(late.outcome == .superseded)
  #expect(try #require(built.all.first).settledGainsForTesting().volume == 0.6)
}

// MARK: - Helpers

private func activityApp(_ logicalID: String, pid: pid_t, bundle: String) -> AudioApp {
  AudioApp(
    id: logicalID,
    logicalID: logicalID,
    pid: pid,
    bundleID: logicalID,
    displayName: logicalID,
    category: .media,
    isActive: false,
    routingState: .monitorOnly,
    compatibility: .supported,
    runtimeIdentity: AppRuntimeIdentity(
      lifetime: AppProcessLifetimeIdentity(pid: pid, startTimeSeconds: 1, startTimeMicroseconds: 0),
      executablePath: bundle + "/Contents/MacOS/App",
      outerBundlePath: bundle,
      signingIdentity: AppCodeSigningIdentity(
        identifier: logicalID,
        teamIdentifier: "TEAM123",
        designatedRequirement: "identifier \"\(logicalID)\"",
        codeDirectoryHash: Data([1, 2, 3])
      )
    )
  )
}

private func activitySnapshot(_ apps: [AudioApp]) -> AudioSessionSnapshot {
  let device = AudioDevice(
    id: "device.current", name: "Current", kind: .builtInOutput, isCurrent: true,
    isManagedRouteAvailable: true)
  return AudioSessionSnapshot(
    apps: apps,
    currentDevice: device,
    recentDeviceIDs: [device.id],
    supportMatrix: SupportMatrix(entries: []),
    backendStatus: BackendStatus(
      isAudioComponentInstalled: true,
      hasRequiredPermissions: true,
      isRouteRecoveryHealthy: true
    )
  )
}

private func dragIntent(_ volume: Float, generation: UInt64, reason: AppRouteIntentReason) -> AppRouteIntent {
  AppRouteIntent(
    appID: "com.example.player",
    desiredVolume: volume,
    isMuted: false,
    volumeBoost: 1,
    equalizerSettings: EqualizerSettings(),
    targetDeviceUID: nil,
    generation: generation,
    reason: reason
  )
}

private func meterRender(_ controller: PerAppTapController, value: Float) -> [Float] {
  var input = [Float](repeating: value, count: 128)
  var output = [Float](repeating: .nan, count: 128)
  input.withUnsafeMutableBytes { inputBytes in
    output.withUnsafeMutableBytes { outputBytes in
      var inputList = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
          mNumberChannels: 2, mDataByteSize: UInt32(inputBytes.count), mData: inputBytes.baseAddress))
      var outputList = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
          mNumberChannels: 2, mDataByteSize: UInt32(outputBytes.count), mData: outputBytes.baseAddress))
      controller.renderForTesting(input: &inputList, output: &outputList)
    }
  }
  return output
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while !condition() {
    guard ContinuousClock.now < deadline else {
      Issue.record("Condition not met within 10 s")
      return
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

extension [AudioApp] {
  fileprivate func state(_ logicalID: String) -> RoutingState? {
    first { $0.logicalID == logicalID }?.routingState
  }
}

private final class LockedAudibleIndex: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = WorkspaceAudioControlBackend.AudibleProcessIndex()
  var value: WorkspaceAudioControlBackend.AudibleProcessIndex {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

private final class LockedProcessObjects: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [AudioObjectID]
  init(_ initial: [AudioObjectID]) { stored = initial }
  var value: [AudioObjectID] {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

private final class LockedCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}

private final class LockedControllers: @unchecked Sendable {
  private let lock = NSLock()
  private var controllers: [PerAppTapController] = []
  var all: [PerAppTapController] { lock.withLock { controllers } }
  func append(_ controller: PerAppTapController) { lock.withLock { controllers.append(controller) } }
}

private final class MemoryPreferencesStore: PreferencesPersisting, @unchecked Sendable {
  var value: UserPreferences
  init(value: UserPreferences) { self.value = value }
  func load() -> UserPreferences { value }
  func save(_ preferences: UserPreferences) async throws { value = preferences }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

private final class MemoryProfilesStore: ProfilesPersisting, @unchecked Sendable {
  func load(defaults: [Profile]) -> [Profile] { defaults }
  func save(_ profiles: [Profile]) async throws {}
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

private final class MemorySessionStore: SessionPersisting, @unchecked Sendable {
  var value: AudioSessionSnapshot?
  init(value: AudioSessionSnapshot?) { self.value = value }
  func load() -> AudioSessionSnapshot? { value }
  func save(_ snapshot: AudioSessionSnapshot) async throws { value = snapshot }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

private final class MemoryDevicePresetsStore: DeviceVolumePresetsPersisting, @unchecked Sendable {
  func load() -> DeviceVolumePresets { DeviceVolumePresets() }
  func save(_ presets: DeviceVolumePresets) async throws {}
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

@MainActor
private final class StubLoginItemService: LoginItemServicing {
  var status = LoginItemStatus(isEnabled: false, isUserIntentEnabled: false, statusDescription: "Disabled")
  func setEnabled(_ enabled: Bool) throws {}
  func openSystemSettingsLoginItems() {}
}

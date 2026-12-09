import Foundation
import Testing
import WavesAudioCore

@testable import Waves

// Each test here reproduces a way Waves lost or silently changed a setting the
// user made, and would fail again if that came back.

@MainActor
private func settle(_ store: AppStore) async {
  for _ in 0..<200 {
    await store.drainOwnedOperations()
    await store.drainAppIntentTransactions()
    await store.drainPersistenceTasks()
    guard store.lifecycleSnapshot.ownedOperationCount > 0 else { return }
  }
}

@MainActor
private func waitFor(_ predicate: @escaping @MainActor () async -> Bool) async {
  for _ in 0..<10_000 {
    if await predicate() { return }
    await Task.yield()
  }
  Issue.record("Timed out waiting for asynchronous test condition")
}

// MARK: - Relaunch

@MainActor
@Test func anAppThatRelaunchesBeforeARefreshGetsItsSavedSettingsBack() async throws {
  let before = transactionRuntimeIdentity(pid: 42, startTimeSeconds: 100)
  let after = transactionRuntimeIdentity(pid: 43, startTimeSeconds: 200)
  let quit = transactionTestApp(pid: 42, desiredVolume: 0.3, isMuted: true, runtimeIdentity: before)
  // The new process starts at its own level, unmuted, with no route.
  var relaunched = transactionTestApp(pid: 43, desiredVolume: 1, isMuted: false, runtimeIdentity: after)
  relaunched.routingState = .live
  let saved = PersistedAppAudioIntent(appID: quit.logicalID, desiredVolume: 0.3, isMuted: true, volumeBoost: 2)
  let fixture = makeTransactionFixture(
    apps: [quit], device: transactionTestDevice(), intent: saved, refreshApps: [relaunched])

  fixture.store.refresh(announce: false)
  await settle(fixture.store)

  let restored = try #require(await fixture.backend.recordedIntents().last)
  #expect(restored.isMuted)
  #expect(restored.desiredVolume == 0.3)
  #expect(fixture.store.session.apps.first?.isMuted == true)
}

@MainActor
@Test func aRefreshOfAnAppThatKeptRunningRestoresNothing() async {
  let identity = transactionRuntimeIdentity(pid: 42, startTimeSeconds: 100)
  let app = transactionTestApp(desiredVolume: 0.3, runtimeIdentity: identity)
  let fixture = makeTransactionFixture(
    apps: [app], device: transactionTestDevice(),
    intent: PersistedAppAudioIntent(appID: app.logicalID, desiredVolume: 0.3),
    refreshApps: [app])

  fixture.store.refresh(announce: false)
  await settle(fixture.store)

  #expect(await fixture.backend.recordedIntents().isEmpty)
}

// MARK: - Output switch

@MainActor
@Test func anOutputSwitchSeenFirstByAPlaybackUpdateStillRestoresThatOutputsLevels() async throws {
  let app = transactionTestApp(desiredVolume: 0.8, targetDeviceUID: nil)
  let original = transactionTestDevice()
  let headphones = AudioDevice(id: "device.headphones", name: "Headphones", kind: .bluetooth)
  let fixture = makeTransactionFixture(
    apps: [app], device: original,
    intent: PersistedAppAudioIntent(appID: app.logicalID, desiredVolume: 0.8),
    extraOutputDevices: [headphones])
  fixture.store.deviceVolumePresets.saveVolumeSettings(
    for: app.logicalID, deviceID: headphones.id,
    settings: AppVolumeSettings(desiredVolume: 0.25, isMuted: false, volumeBoost: 1))

  await fixture.backend.replaceCurrentDevice(headphones)
  // Playback news arrives before the device-change event and already carries
  // the new output.
  await fixture.store.applyOutputActivity()
  #expect(fixture.store.currentDeviceID == headphones.id)
  fixture.store.handleDeviceChange()
  await settle(fixture.store)

  let restored = try #require(await fixture.backend.recordedIntents().last)
  #expect(restored.reason == .devicePresetRestore)
  #expect(restored.desiredVolume == 0.25)
  #expect(fixture.store.session.apps.first?.desiredVolume == 0.25)
}

// MARK: - Ordered saves

@MainActor
@Test func aVolumeSaveWaitingBehindAnotherWriteNeverPutsAnOlderSettingBack() async throws {
  let app = transactionTestApp(desiredVolume: 0.8)
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())
  let store = fixture.store
  fixture.preferencesStore.configureFailingSaves(count: 0, suspendFirst: true)

  // A settings write is still in flight when the slider is released.
  store.preferences.showRecentApps = false
  store.persistPreferences()
  await fixture.preferencesStore.waitUntilFirstSaveIsSuspended()
  store.commitDesiredVolume(0.3, for: app)
  await waitFor { store.preferences.appAudioIntents[app.logicalID]?.desiredVolume == 0.3 }
  // The user flips a setting while the volume save waits.
  let flipped = !store.preferences.showSystemProcesses
  store.preferences.showSystemProcesses = flipped
  store.persistPreferences()

  fixture.preferencesStore.resumeFirstSave()
  await settle(store)

  let onDisk = fixture.preferencesStore.value
  #expect(onDisk.showSystemProcesses == flipped)
  #expect(onDisk.showRecentApps == false)
  #expect(onDisk.appAudioIntents[app.logicalID]?.desiredVolume == 0.3)
}

@MainActor
@Test func clearingSavedLevelsWhileAPresetSaveIsInFlightStaysCleared() async {
  let presets = GatedDevicePresetsStore()
  let coordinator = AppStorePersistenceCoordinator(
    preferencesStore: TransactionPreferencesStore(),
    profileStore: TransactionProfilesStore(),
    sessionStore: TransactionSessionStore(),
    devicePresetsStore: presets,
    initialPreferences: UserPreferences(),
    initialDevicePresets: DeviceVolumePresets()
  )
  var withLevel = DeviceVolumePresets()
  withLevel.saveVolumeSettings(
    for: "app", deviceID: "device",
    settings: AppVolumeSettings(desiredVolume: 0.4, isMuted: false, volumeBoost: 1))

  coordinator.enqueueDevicePresets(withLevel)
  await presets.waitUntilFirstSaveIsSuspended()
  var durableSaveStarted = false
  let durableSave = Task { @MainActor in
    durableSaveStarted = true
    try? await coordinator.saveDevicePresetsDurably(withLevel)
  }
  await waitFor { durableSaveStarted }
  // Clear All Saved Levels.
  coordinator.enqueueDevicePresets(DeviceVolumePresets())
  presets.resumeFirstSave()
  await durableSave.value
  await coordinator.drain()

  #expect(presets.saved.last?.deviceVolumes.isEmpty == true)
  #expect(coordinator.durablySavedDevicePresets.deviceVolumes.isEmpty)
}

@MainActor
@Test func aDurableSaveReportsTheOutcomeOfTheWriteThatCoveredIt() async {
  let preferences = TransactionPreferencesStore()
  let coordinator = AppStorePersistenceCoordinator(
    preferencesStore: preferences,
    profileStore: TransactionProfilesStore(),
    sessionStore: TransactionSessionStore(),
    devicePresetsStore: TransactionDevicePresetsStore(),
    initialPreferences: UserPreferences(),
    initialDevicePresets: DeviceVolumePresets()
  )
  preferences.configureFailingSaves(count: 0, suspendFirst: true)
  coordinator.enqueuePreferences(UserPreferences())
  await preferences.waitUntilFirstSaveIsSuspended()

  var first = UserPreferences()
  first.showRecentApps = false
  var outcome: Result<Void, Error>?
  let save = Task { @MainActor in
    do {
      try await coordinator.savePreferencesDurably(first)
      outcome = .success(())
    } catch {
      outcome = .failure(error)
    }
  }
  await waitFor { coordinator.pendingSnapshotCount == 1 }
  // A newer snapshot replaces it before it is written, and that write fails.
  preferences.saveError = TransactionTestFailure()
  var newer = first
  newer.showSystemProcesses = true
  coordinator.enqueuePreferences(newer)
  preferences.resumeFirstSave()
  await save.value

  guard case .failure = outcome else {
    Issue.record("A caller whose snapshot never reached disk was told it was saved")
    return
  }
}

private struct TransactionTestFailure: Error {}

/// Device presets store whose first save waits until the test releases it.
private final class GatedDevicePresetsStore: DeviceVolumePresetsPersisting, @unchecked Sendable {
  private let lock = NSLock()
  private var gate: CheckedContinuation<Void, Never>?
  private var isSuspended = false
  private var attempts = 0
  private var savedValues: [DeviceVolumePresets] = []

  var saved: [DeviceVolumePresets] { lock.withLock { savedValues } }

  func load() -> DeviceVolumePresets { DeviceVolumePresets() }

  func save(_ presets: DeviceVolumePresets) async throws {
    let isFirst = lock.withLock {
      attempts += 1
      return attempts == 1
    }
    if isFirst {
      await withCheckedContinuation { continuation in
        lock.withLock {
          gate = continuation
          isSuspended = true
        }
      }
    }
    lock.withLock { savedValues.append(presets) }
  }

  func waitUntilFirstSaveIsSuspended() async {
    while !lock.withLock({ isSuspended }) { await Task.yield() }
  }

  func resumeFirstSave() {
    let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
      defer { gate = nil }
      return gate
    }
    continuation?.resume()
  }

  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

@MainActor
@Test func forgettingASavedLevelIsNotUndoneByAnEarlierEditStillSaving() async throws {
  let app = transactionTestApp(desiredVolume: 0.8)
  let device = transactionTestDevice()
  let fixture = makeTransactionFixture(
    apps: [app], device: device, preset: AppVolumeSettings(desiredVolume: 0.8, isMuted: false, volumeBoost: 2))
  let store = fixture.store
  fixture.preferencesStore.configureFailingSaves(count: 0, suspendFirst: true)

  store.commitDesiredVolume(0.3, for: app)
  await fixture.preferencesStore.waitUntilFirstSaveIsSuspended()
  store.forgetSavedLevelForCurrentOutput(try #require(store.session.apps.first))
  fixture.preferencesStore.resumeFirstSave()
  await settle(store)

  #expect(!store.hasSavedLevelForCurrentOutput(try #require(store.session.apps.first)))
  #expect(fixture.presetsStore.value.getVolumeSettings(for: app.logicalID, deviceID: device.id) == nil)
}

@MainActor
@Test func aDurableSaveReturnsOnceItsOwnWriteLandsNotAfterLaterOnes() async {
  let presets = SteppedDevicePresetsStore()
  let coordinator = AppStorePersistenceCoordinator(
    preferencesStore: TransactionPreferencesStore(),
    profileStore: TransactionProfilesStore(),
    sessionStore: TransactionSessionStore(),
    devicePresetsStore: presets,
    initialPreferences: UserPreferences(),
    initialDevicePresets: DeviceVolumePresets()
  )
  var finished = false
  let durableSave = Task { @MainActor in
    try? await coordinator.saveDevicePresetsDurably(DeviceVolumePresets())
    finished = true
  }
  await waitFor { presets.gates.suspendedCount == 1 }
  // A background write queues behind it and is slow to land.
  coordinator.enqueueDevicePresets(DeviceVolumePresets())
  presets.gates.resumeNext()
  await waitFor { presets.gates.suspendedCount == 1 && presets.gates.savedCount == 1 }
  await waitFor { finished }
  #expect(finished, "the caller waited on a write it does not need")

  presets.gates.resumeNext()
  await durableSave.value
  await coordinator.drain()
}

@MainActor
@Test func aProfileSaveReturnsOnceItsOwnWriteLandsNotAfterLaterOnes() async {
  let profiles = SteppedProfilesStore()
  let coordinator = AppStorePersistenceCoordinator(
    preferencesStore: TransactionPreferencesStore(),
    profileStore: profiles,
    sessionStore: TransactionSessionStore(),
    devicePresetsStore: TransactionDevicePresetsStore(),
    initialPreferences: UserPreferences(),
    initialDevicePresets: DeviceVolumePresets()
  )
  var finished = false
  let durableSave = Task { @MainActor in
    _ = try? await coordinator.saveProfilesDurably([Profile(name: "First", entries: [])])
    finished = true
  }
  await waitFor { profiles.gates.suspendedCount == 1 }
  // A later profile edit queues behind it and is slow to land.
  coordinator.enqueueProfiles([Profile(name: "Second", entries: [])])
  profiles.gates.resumeNext()
  await waitFor { profiles.gates.suspendedCount == 1 && profiles.gates.savedCount == 1 }
  await waitFor { finished }
  #expect(finished, "the caller waited on a write it does not need")

  profiles.gates.resumeNext()
  await durableSave.value
  await coordinator.drain()
}

private final class SteppedProfilesStore: ProfilesPersisting, @unchecked Sendable {
  let gates = SaveGates()

  func load(defaults: [Profile]) -> [Profile] { defaults }
  func save(_ profiles: [Profile]) async throws { await gates.pass() }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

/// Holds every save until the test lets it through, one at a time.
private final class SaveGates: @unchecked Sendable {
  private let lock = NSLock()
  private var gates: [CheckedContinuation<Void, Never>] = []
  private var saves = 0

  var suspendedCount: Int { lock.withLock { gates.count } }
  var savedCount: Int { lock.withLock { saves } }

  func pass() async {
    await withCheckedContinuation { continuation in
      lock.withLock { gates.append(continuation) }
    }
    lock.withLock { saves += 1 }
  }

  func resumeNext() {
    let gate = lock.withLock { gates.isEmpty ? nil : gates.removeFirst() }
    gate?.resume()
  }
}

private final class SteppedDevicePresetsStore: DeviceVolumePresetsPersisting, @unchecked Sendable {
  let gates = SaveGates()

  func load() -> DeviceVolumePresets { DeviceVolumePresets() }
  func save(_ presets: DeviceVolumePresets) async throws { await gates.pass() }
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? { nil }
}

// MARK: - Profiles

@MainActor
@Test func resetMixUndoesAMuteAProfileMadeToAnAppWavesHadNotTouched() async throws {
  var untouched = transactionTestApp(id: "untouched.app", desiredVolume: 1, volumeBoost: 1, targetDeviceUID: nil)
  untouched.routingState = .live
  let fixture = makeTransactionFixture(apps: [untouched], device: transactionTestDevice())
  let store = fixture.store

  store.applyProfile(Profile(name: "Meeting", entries: [ProfileEntry(appID: untouched.logicalID, isMuted: true)]))
  await settle(store)
  #expect(store.session.apps.first?.isMuted == true)

  store.resetMix()
  await settle(store)

  let restored = try #require(store.session.apps.first)
  #expect(!restored.isMuted)
  #expect(restored.desiredVolume == 1)
  #expect(store.mixRestorePoint == nil)
}

@MainActor
@Test func aProfileRemembersItsLevelsForTheOutputInUseWhenItStarted() async {
  let app = transactionTestApp(desiredVolume: 0.8, targetDeviceUID: nil)
  let original = transactionTestDevice()
  let headphones = AudioDevice(id: "device.headphones", name: "Headphones", kind: .bluetooth)
  let fixture = makeTransactionFixture(
    apps: [app], device: original,
    intent: PersistedAppAudioIntent(appID: app.logicalID, desiredVolume: 0.8),
    suspendFirstProfile: true,
    extraOutputDevices: [headphones])
  let store = fixture.store

  store.applyProfile(Profile(name: "Meeting", entries: [ProfileEntry(appID: app.logicalID, desiredVolume: 0.15)]))
  await fixture.backend.waitUntilFirstProfileIsSuspended()
  // The output changes while the profile is still being applied.
  await fixture.backend.replaceCurrentDevice(headphones)
  await store.applyOutputActivity()
  #expect(store.currentDeviceID == headphones.id)
  await fixture.backend.resumeFirstProfile()
  await settle(store)

  #expect(store.deviceVolumePresets.getVolumeSettings(for: app.logicalID, deviceID: original.id)?.desiredVolume == 0.15)
  #expect(store.deviceVolumePresets.getVolumeSettings(for: app.logicalID, deviceID: headphones.id) == nil)
}

@MainActor
@Test func anOlderProfileStopsChangingAppsOnceANewerProfileIsChosen() async {
  let first = transactionTestApp(id: "first.app", pid: 1)
  let second = transactionTestApp(id: "second.app", pid: 2)
  let other = transactionTestApp(id: "other.app", pid: 3)
  let fixture = makeTransactionFixture(
    apps: [first, second, other], device: transactionTestDevice(), suspendFirstIntent: true)
  let store = fixture.store

  // An EQ row sends Meeting through one intent per app.
  store.applyProfile(
    Profile(
      name: "Meeting",
      entries: [
        ProfileEntry(appID: first.logicalID, desiredVolume: 0.2, equalizer: EqualizerSettings(isEnabled: true)),
        ProfileEntry(appID: second.logicalID, isMuted: true),
      ]))
  await fixture.backend.waitUntilFirstIntentIsSuspended()
  store.applyProfile(Profile(name: "Focus", entries: [ProfileEntry(appID: other.logicalID, desiredVolume: 0.5)]))
  await waitFor { await fixture.backend.recordedProfileCalls().count == 1 }
  await fixture.backend.resumeFirstIntent()
  await settle(store)

  #expect(!(await fixture.backend.recordedIntents()).contains { $0.appID == second.logicalID })
  #expect(store.session.apps.first { $0.logicalID == second.logicalID }?.isMuted == false)
}

@MainActor
@Test func anAutomatedProfileStopsAnOlderProfileStillBeingApplied() async {
  let first = transactionTestApp(id: "first.app", pid: 1, desiredVolume: 0.8)
  let other = transactionTestApp(id: "other.app", pid: 3, desiredVolume: 0.8)
  let fixture = makeTransactionFixture(
    apps: [first, other], device: transactionTestDevice(), suspendFirstProfile: true)
  let store = fixture.store

  // A level-only profile goes to the backend as one batch.
  store.applyProfile(Profile(name: "Meeting", entries: [ProfileEntry(appID: first.logicalID, desiredVolume: 0.2)]))
  await fixture.backend.waitUntilFirstProfileIsSuspended()
  store.applyProfile(
    Profile(name: "Focus", entries: [ProfileEntry(appID: other.logicalID, desiredVolume: 0.5)]),
    purpose: .automation)
  await waitFor { await fixture.backend.recordedIntents().contains { $0.appID == other.logicalID } }
  await fixture.backend.resumeFirstProfile()
  await settle(store)

  #expect(await fixture.backend.currentSnapshot().apps.first { $0.logicalID == first.logicalID }?.desiredVolume == 0.8)
  #expect(store.session.apps.first { $0.logicalID == other.logicalID }?.desiredVolume == 0.5)
}

@MainActor
@Test func importingMoreProfilesThanWavesCanReopenIsRefusedWhole() {
  let library = (0..<400).map { Profile(name: "Library \($0)", entries: []) }
  let backup = (0..<200).map { Profile(name: "Backup \($0)", entries: []) }

  guard case .rejected = AppStore.libraryImporting(backup, into: library) else {
    Issue.record("A library of 600 profiles was accepted; Waves would show the defaults at next launch")
    return
  }
  guard case let .imported(imported, names) = AppStore.libraryImporting(Array(backup.prefix(2)), into: library)
  else {
    Issue.record("A small import was refused")
    return
  }
  #expect(imported.count == 402)
  #expect(names == ["Backup 0", "Backup 1"])
}

@MainActor
@Test func creatingAProfileBeyondTheLimitIsRefused() {
  let app = transactionTestApp()
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())
  fixture.store.profiles = (0..<ProfilePayloadDecoder.maxProfiles).map { Profile(name: "P\($0)", entries: []) }

  let result = fixture.store.saveProfile(named: "One more", appIDs: [app.logicalID], captureLevels: false)

  #expect(result == .tooManyProfiles(maximum: ProfilePayloadDecoder.maxProfiles))
  #expect(fixture.store.profiles.count == ProfilePayloadDecoder.maxProfiles)
}

@Test func theProfileFileIsNeverWrittenLargerThanItCanBeRead() async throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("waves-profile-limit-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = ProfileStore(directory: directory)
  let saved = [Profile(name: "Kept", entries: [])]
  try await store.save(saved)
  try await store.flush()

  let tooMany = (0...ProfilePayloadDecoder.maxProfiles).map { Profile(name: "P\($0)", entries: []) }
  await #expect(throws: ProfileStoreError.tooManyProfiles(maximum: ProfilePayloadDecoder.maxProfiles)) {
    try await store.save(tooMany)
  }
  try await store.flush()

  #expect(ProfileStore(directory: directory).load(defaults: []).map(\.name) == ["Kept"])
}

// MARK: - Corrupt files

@Test func aSecondUnreadableFileNeverReplacesTheFirstBackup() throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("waves-corrupt-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let url = directory.appendingPathComponent("deviceVolumePresets.json")
  let firstDamage = Data("{\"schemaVersion\":1,\"payload\":".utf8)
  let secondDamage = Data("not json".utf8)

  try firstDamage.write(to: url)
  let firstStore = DeviceVolumePresetsStore(directory: directory)
  _ = firstStore.load()
  let first = try #require(firstStore.consumeCorruptFileRecovery()?.backupURL)

  try secondDamage.write(to: url)
  let secondStore = DeviceVolumePresetsStore(directory: directory)
  _ = secondStore.load()
  let second = try #require(secondStore.consumeCorruptFileRecovery()?.backupURL)

  #expect(first != second)
  #expect(try Data(contentsOf: first) == firstDamage)
  #expect(try Data(contentsOf: second) == secondDamage)
}

@MainActor
@Test func theRecoveryNoticeSaysWhenAnOriginalCouldNotBeKept() {
  let presets = RecoveringDevicePresetsStore(recovery: CorruptFileRecovery(backupURL: nil))
  let store = AppStore(
    backend: TransactionBackend(
      snapshot: transactionSnapshot(apps: [], device: transactionTestDevice()),
      refreshSnapshot: nil, outcomes: [], profileOutcomes: [],
      suspendFirstIntent: false, suspendFirstProfile: false, resultGenerationOffset: 0),
    preferencesStore: TransactionPreferencesStore(),
    profileStore: TransactionProfilesStore(),
    sessionStore: TransactionSessionStore(),
    loginItemService: TransactionLoginItemService(),
    deviceVolumePresetsStore: presets
  )

  #expect(store.recoveredStoreFiles == [RecoveredStoreFile(store: .deviceVolumePresets, backupURL: nil)])
  #expect(store.diagnosticsExportText.contains("Recovered unreadable file: deviceVolumePresets, original could not be kept"))
}

private final class RecoveringDevicePresetsStore: DeviceVolumePresetsPersisting, @unchecked Sendable {
  private let lock = NSLock()
  private var recovery: CorruptFileRecovery?

  init(recovery: CorruptFileRecovery) { self.recovery = recovery }

  func load() -> DeviceVolumePresets { DeviceVolumePresets() }
  func save(_ presets: DeviceVolumePresets) async throws {}
  func flush() async throws {}
  func consumeCorruptFileRecovery() -> CorruptFileRecovery? {
    lock.withLock {
      defer { recovery = nil }
      return recovery
    }
  }
}

// MARK: - Shortcuts and links

@MainActor
@Test func theFrontmostAppShortcutNeverChangesAnotherApp() async {
  let app = transactionTestApp(id: "com.example.music")
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())
  let store = fixture.store
  store.preferences.enableKeyboardShortcuts = true
  store.currentFrontmostApplication = {
    FrontmostApplication(bundleID: "com.example.notes", pid: 9_999, name: "Notes")
  }

  store.toggleMuteForFrontmostApp()
  store.increaseVolumeForFrontmostApp()
  await settle(store)

  #expect(await fixture.backend.recordedIntents().isEmpty)
  #expect(store.toasts.contains { $0.title == "Shortcut not applied" })

  store.currentFrontmostApplication = {
    FrontmostApplication(bundleID: "com.example.music", pid: 9_999, name: "Music")
  }
  store.toggleMuteForFrontmostApp()
  await settle(store)
  #expect(store.session.apps.first?.isMuted == true)
}

@MainActor
@Test func twoQuickURLMuteTogglesLeaveTheAppAsItStarted() async throws {
  let app = transactionTestApp(id: "com.example.music", isMuted: false)
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice(), suspendFirstIntent: true)
  let store = fixture.store
  store.preferences.enableURLScheme = true
  let toggle = try #require(URL(string: "waves://toggle-mute?app=com.example.music"))

  store.handleURLScheme(toggle)
  await fixture.backend.waitUntilFirstIntentIsSuspended()
  store.handleURLScheme(toggle)
  await fixture.backend.resumeFirstIntent()
  await settle(store)

  #expect(await fixture.backend.recordedIntents().map(\.isMuted) == [true, false])
  #expect(store.session.apps.first?.isMuted == false)
  #expect(store.preferences.appAudioIntents[app.logicalID]?.isMuted == false)
}

// MARK: - Guided tour

@MainActor
@Test func theTourStartsOnAPlayingAppWavesDoesNotManageYet() async {
  var playing = transactionTestApp(id: "com.example.music", desiredVolume: 1, targetDeviceUID: nil)
  playing.routingState = .live
  let fixture = makeTransactionFixture(apps: [playing], device: transactionTestDevice())
  let store = fixture.store

  store.startGuidedMixerTour()
  #expect(store.guidedMixerTourCoordinator.state == .active(moment: .chooseSound, appID: playing.logicalID))
  #expect(!store.toasts.contains { $0.title == "Tour ready when an app is playing" })

  store.advanceGuidedMixerTour()
  store.setDesiredVolume(0.5, for: playing)
  store.commitDesiredVolume(for: playing)
  await settle(store)
  #expect(store.guidedMixerTourCoordinator.state == .active(moment: .muteAndRestore, appID: playing.logicalID))

  store.setMuted(true, for: store.session.apps[0])
  await settle(store)
  store.setMuted(false, for: store.session.apps[0])
  await settle(store)
  #expect(store.guidedMixerTourCoordinator.state == .active(moment: .goFurther, appID: playing.logicalID))
}

@MainActor
@Test func theTourWaitsWhenNothingIsPlaying() {
  var quiet = transactionTestApp(id: "com.example.music")
  quiet.routingState = .monitorOnly
  let fixture = makeTransactionFixture(apps: [quiet], device: transactionTestDevice())

  fixture.store.startGuidedMixerTour()

  #expect(fixture.store.guidedMixerTourCoordinator.state == .inactive)
  #expect(fixture.store.toasts.contains { $0.title == "Tour ready when an app is playing" })
}

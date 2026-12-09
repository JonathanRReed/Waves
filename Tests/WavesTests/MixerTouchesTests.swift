import Foundation
import Testing
import WavesAudioCore

@testable import Waves

// MARK: - Back to …

@MainActor
@Test func aDragOffersOneStepBackToWhereItStarted() async throws {
  let app = transactionTestApp(desiredVolume: 0.8)
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())

  fixture.store.setDesiredVolume(0.6, for: app)
  fixture.store.setDesiredVolume(0.5, for: app)
  fixture.store.commitDesiredVolume(for: app)
  await fixture.store.drainAppIntentTransactions()
  #expect(fixture.store.volumeUndoTarget(for: try #require(fixture.store.session.apps.first)) == 0.8)

  fixture.store.undoVolumeChange(for: try #require(fixture.store.session.apps.first))
  await fixture.store.drainAppIntentTransactions()

  let restored = try #require(fixture.store.session.apps.first)
  #expect(restored.desiredVolume == 0.8)
  #expect(fixture.preferencesStore.value.appAudioIntents[app.logicalID]?.desiredVolume == 0.8)
  #expect(fixture.store.volumeUndoTarget(for: restored) == nil, "undo is one step, not a toggle")
}

@MainActor
@Test func backToIsForgottenWhenTheOutputChanges() async throws {
  let app = transactionTestApp(desiredVolume: 0.8, targetDeviceUID: nil)
  let original = transactionTestDevice()
  let headphones = AudioDevice(id: "device.headphones", name: "Headphones", kind: .bluetooth)
  let fixture = makeTransactionFixture(apps: [app], device: original, extraOutputDevices: [headphones])

  fixture.store.setDesiredVolume(0.5, for: app)
  fixture.store.commitDesiredVolume(for: app)
  await fixture.store.drainAppIntentTransactions()
  #expect(fixture.store.volumeUndoTarget(for: try #require(fixture.store.session.apps.first)) == 0.8)

  await fixture.backend.replaceCurrentDevice(headphones)
  fixture.store.handleDeviceChange()
  await settle(fixture.store) { $0.currentDeviceID == headphones.id }
  #expect(fixture.store.volumeUndoTarget(for: try #require(fixture.store.session.apps.first)) == nil)

  // Coming back to the first output does not bring it back.
  await fixture.backend.replaceCurrentDevice(original)
  fixture.store.handleDeviceChange()
  await settle(fixture.store) { $0.currentDeviceID == original.id }
  #expect(fixture.store.volumeUndoTarget(for: try #require(fixture.store.session.apps.first)) == nil)
}

@MainActor
@Test func aDragThatEndsOnAnotherOutputOffersNoBackToFromTheFirst() async throws {
  let app = transactionTestApp(desiredVolume: 0.8, targetDeviceUID: nil)
  let original = transactionTestDevice()
  let headphones = AudioDevice(id: "device.headphones", name: "Headphones", kind: .bluetooth)
  let fixture = makeTransactionFixture(apps: [app], device: original, extraOutputDevices: [headphones])

  fixture.store.setDesiredVolume(0.5, for: app)
  await fixture.backend.replaceCurrentDevice(headphones)
  fixture.store.handleDeviceChange()
  await settle(fixture.store) { $0.currentDeviceID == headphones.id }
  fixture.store.commitDesiredVolume(for: try #require(fixture.store.session.apps.first))
  await fixture.store.drainAppIntentTransactions()

  #expect(fixture.store.volumeUndoTarget(for: try #require(fixture.store.session.apps.first)) == nil)
}

@MainActor
@Test func backToIsForgottenWhenAProfileSetsTheLevel() async throws {
  let app = transactionTestApp(desiredVolume: 0.8)
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())

  fixture.store.setDesiredVolume(0.5, for: app)
  fixture.store.commitDesiredVolume(for: app)
  await fixture.store.drainAppIntentTransactions()

  fixture.store.applyProfile(
    Profile(name: "Focus", entries: [ProfileEntry(appID: app.logicalID, desiredVolume: 0.3)]))
  await settle(fixture.store) { $0.appIntentCoordinator.currentProfileTask == nil }

  #expect(fixture.store.volumeUndoTarget(for: try #require(fixture.store.session.apps.first)) == nil)
}

// MARK: - Dragging

@MainActor
@Test func aDragOnAManagedAppSendsLightStepsThenOneFullChange() async {
  let app = transactionTestApp(desiredVolume: 0.8)
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())

  fixture.store.setDesiredVolume(0.6, for: app)
  await fixture.store.drainAppIntentTransactions()
  fixture.store.commitDesiredVolume(for: app)
  await fixture.store.drainAppIntentTransactions()

  #expect(await fixture.backend.recordedIntents().map(\.reason) == [.volumeDrag, .userEdit])
}

// MARK: - A chosen output that was missing

@MainActor
@Test func aChangeAfterAFailedRestoreKeepsTheSavedOutputAndSettings() async throws {
  // What a restore leaves behind when the chosen output was missing: an
  // unmanaged row at the app's own settings, with the choice only on disk.
  var app = transactionTestApp(desiredVolume: 1, volumeBoost: 1, targetDeviceUID: nil)
  app.routingState = .recent
  let fixture = makeTransactionFixture(
    apps: [app],
    device: transactionTestDevice(),
    intent: PersistedAppAudioIntent(
      appID: app.logicalID, desiredVolume: 0.3, volumeBoost: 2, targetDeviceUID: "device.headphones")
  )

  fixture.store.setMuted(true, for: app)
  await fixture.store.drainAppIntentTransactions()

  let sent = try #require(await fixture.backend.recordedIntents().last)
  #expect(sent.targetDeviceUID == "device.headphones")
  #expect(sent.desiredVolume == 0.3)
  let saved = try #require(fixture.preferencesStore.value.appAudioIntents[app.logicalID])
  #expect(saved.targetDeviceUID == "device.headphones")
  #expect(saved.desiredVolume == 0.3)
  #expect(saved.volumeBoost == 2)
  #expect(saved.isMuted)
}

// MARK: - Played 8s ago

@MainActor
@Test func anAppThatStopsSaysWhenItLastPlayedWhileItsRowLingers() throws {
  let app = transactionTestApp()
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())
  let store = fixture.store

  store.liveLevels = [app.logicalID: AudioLevels(peak: 0.4, rms: 0.2)]
  store.refreshLiveLinger()
  #expect(store.lastAudibleDate(for: try #require(store.session.apps.first)) == nil, "it is playing now")

  let beforeStop = Date()
  store.liveLevels = [app.logicalID: AudioLevels(peak: 0, rms: 0)]
  store.refreshLiveLinger()
  let afterStop = Date()

  let row = try #require(store.session.apps.first)
  let played = try #require(store.lastAudibleDate(for: row))
  #expect(played >= beforeStop && played <= afterStop)
  // Present tense follows the real signal; the Live list still lingers.
  #expect(!store.isLive(row))
  #expect(store.liveApps.map(\.logicalID) == [app.logicalID])

  // A steady silence does not restamp it.
  store.refreshLiveLinger()
  #expect(store.lastAudibleDate(for: row) == played)
}

// MARK: - Solo

@MainActor
@Test func soloMutesOnlyWhatPlaysAndRestoresOnlyWhatItMuted() async throws {
  let target = soloApp("target")
  let playing = soloApp("playing")
  let userMuted = soloApp("user-muted", isMuted: true)
  let excluded = soloApp("excluded")
  var idle = soloApp("idle")
  idle.routingState = .recent
  let fixture = makeTransactionFixture(
    apps: [target, playing, userMuted, excluded, idle],
    device: transactionTestDevice(),
    extraIntents: [userMuted.logicalID: PersistedAppAudioIntent(appID: userMuted.logicalID, isMuted: true)],
    excludedAppIDs: [excluded.logicalID]
  )
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  #expect(store.soloAppID == target.logicalID)
  #expect(muted(store) == ["playing", "user-muted"])
  let touched = Set(await fixture.backend.recordedIntents().map(\.appID))
  #expect(!touched.contains(idle.logicalID), "an idle unmanaged app must not get a route")
  #expect(!touched.contains(excluded.logicalID))

  store.toggleSolo(for: try #require(store.session.apps.first { $0.logicalID == target.logicalID }))
  await settleSolo(store)
  #expect(store.soloAppID == nil)
  #expect(muted(store) == ["user-muted"])
  #expect(fixture.preferencesStore.value.appAudioIntents[playing.logicalID] == nil)
}

@MainActor
@Test func optionClickingAnotherAppMovesSoloToIt() async throws {
  let first = soloApp("first")
  let second = soloApp("second")
  let third = soloApp("third")
  let fixture = makeTransactionFixture(apps: [first, second, third], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: first)
  await settleSolo(store)
  store.toggleSolo(for: try #require(store.session.apps.first { $0.logicalID == second.logicalID }))
  await settleSolo(store)
  #expect(store.soloAppID == second.logicalID)
  #expect(muted(store) == ["first", "third"])

  store.endSolo()
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func soloRespectsWhatTheUserChangesDuringIt() async throws {
  let target = soloApp("target")
  let other = soloApp("other")
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  store.setMuted(false, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
  await settleSolo(store)
  store.liveLevels = [other.logicalID: AudioLevels(peak: 0.4, rms: 0.2)]
  store.refreshLiveLinger()
  await settleSolo(store)
  #expect(muted(store).isEmpty, "solo must not mute again what the user just unmuted")

  store.setMuted(true, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
  await settleSolo(store)
  store.endSolo()
  await settleSolo(store)
  #expect(muted(store) == ["other"], "ending solo must not undo a mute the user made")
}

@MainActor
@Test func anAppThatStartsPlayingDuringSoloIsMutedAndLaterRestored() async throws {
  let target = soloApp("target")
  var newcomer = soloApp("newcomer")
  newcomer.routingState = .recent
  let fixture = makeTransactionFixture(apps: [target, newcomer], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  #expect(muted(store).isEmpty)

  let index = try #require(store.session.apps.firstIndex { $0.logicalID == newcomer.logicalID })
  store.session.apps[index].routingState = .live
  store.refreshLiveLinger()
  await settleSolo(store)
  #expect(muted(store) == ["newcomer"])

  store.endSolo()
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func soloMutesAreNeverSavedAsTheUsersChoice() async throws {
  let target = soloApp("target")
  let other = soloApp("other", volume: 0.5)
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  // A volume change on a solo-muted app saves the volume, not solo's mute.
  let soloMuted = try #require(store.session.apps.first { $0.logicalID == other.logicalID })
  store.setDesiredVolume(0.3, for: soloMuted)
  store.commitDesiredVolume(for: soloMuted)
  await settleSolo(store)
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.desiredVolume == 0.3)
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.isMuted == false)
  #expect(store.userMute(for: try #require(store.session.apps.first { $0.logicalID == other.logicalID })) == false)

  // Quitting with solo on saves the user's mix, not the solo.
  _ = await store.shutdown()
  #expect(fixture.sessionStore.value?.apps.first { $0.logicalID == other.logicalID }?.isMuted == false)
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.isMuted == false)
}

@MainActor
@Test func endingSoloDuringACallLeavesMediaMutedUntilTheCallEnds() async throws {
  let target = soloApp("target", category: .conferencing)
  let media = soloApp("media")
  let fixture = makeTransactionFixture(apps: [target, media], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  await store.applyAutomaticConferencingTransition(isConferencingActive: true)

  store.endSolo()
  await settleSolo(store)
  #expect(muted(store) == ["media"], "media must stay quiet while the call is on")

  await store.applyAutomaticConferencingTransition(isConferencingActive: false)
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func aCallEndingDuringSoloHandsItsMuteToSolo() async throws {
  let target = soloApp("target", category: .conferencing)
  let media = soloApp("media")
  let fixture = makeTransactionFixture(apps: [target, media], device: transactionTestDevice())
  let store = fixture.store

  await store.applyAutomaticConferencingTransition(isConferencingActive: true)
  store.toggleSolo(for: try #require(store.session.apps.first { $0.logicalID == target.logicalID }))
  await settleSolo(store)
  #expect(muted(store) == ["media"])

  await store.applyAutomaticConferencingTransition(isConferencingActive: false)
  await settleSolo(store)
  #expect(muted(store) == ["media"], "solo is still on, so the app must not be heard when the call ends")
  #expect(store.isSoloMuted(try #require(store.session.apps.first { $0.logicalID == media.logicalID })))

  store.endSolo()
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func soloHoldsThroughAnOutputChangeThatRestoresSavedLevels() async throws {
  let target = soloApp("target")
  let other = soloApp("other")
  let headphones = AudioDevice(id: "device.headphones", name: "Headphones", kind: .bluetooth)
  let fixture = makeTransactionFixture(
    apps: [target, other],
    device: transactionTestDevice(),
    extraIntents: [other.logicalID: PersistedAppAudioIntent(appID: other.logicalID, desiredVolume: 0.8)],
    extraOutputDevices: [headphones]
  )
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  await fixture.backend.replaceCurrentDevice(headphones)
  store.handleDeviceChange()
  await settle(store) { $0.currentDeviceID == headphones.id }
  #expect(muted(store) == ["other"])

  store.endSolo()
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func soloEndsWhenTheAppBeingHeardQuits() async throws {
  let identity = transactionRuntimeIdentity(pid: 7, startTimeSeconds: 100)
  let target = soloApp("target", pid: 7, runtimeIdentity: identity)
  let other = soloApp("other")
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  store.handleAppTermination(pid: 7)
  await settleSolo(store)

  #expect(store.soloAppID == nil)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func aVolumeEditWhileASoloMuteIsOnItsWayDoesNotSaveTheMute() async throws {
  let target = soloApp("target")
  let other = soloApp("other", volume: 0.5)
  let fixture = makeTransactionFixture(
    apps: [target, other], device: transactionTestDevice(), suspendFirstIntent: true)
  let store = fixture.store

  store.toggleSolo(for: target)
  await fixture.backend.waitUntilFirstIntentIsSuspended()
  // Solo's mute of "other" has not landed when the user moves its slider.
  let pending = try #require(store.session.apps.first { $0.logicalID == other.logicalID })
  store.commitDesiredVolume(0.3, for: pending)
  await fixture.backend.resumeFirstIntent()
  await settleSolo(store)

  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.desiredVolume == 0.3)
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.isMuted == false)
  store.endSolo()
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test(arguments: [false, true])
func aMuteTheUserMakesDuringSoloOrACallSurvivesAVolumeEditThatOvertakesIt(duringCall: Bool) async throws {
  let target = soloApp("target", category: .conferencing)
  let other = soloApp("other", volume: 0.5)
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  if duringCall {
    await store.applyAutomaticConferencingTransition(isConferencingActive: true, sparing: [target.logicalID])
  } else {
    store.toggleSolo(for: target)
  }
  await settleSolo(store)
  #expect(muted(store) == ["other"])

  await fixture.backend.suspendIntent(callNumber: await fixture.backend.recordedIntents().count + 1)
  store.setMuted(true, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
  await fixture.backend.waitUntilFirstIntentIsSuspended()
  // The user's mute has not landed when they move the slider.
  store.commitDesiredVolume(0.3, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
  await fixture.backend.resumeFirstIntent()
  await settleSolo(store)
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.isMuted == true)

  if duringCall {
    await store.applyAutomaticConferencingTransition(isConferencingActive: false)
  } else {
    store.endSolo()
  }
  await settleSolo(store)
  #expect(muted(store) == ["other"], "the user's own mute must outlast the solo or call")
}

@MainActor
@Test(arguments: [true, false])
func aUserMuteMadeAroundTheEndOfSoloIsNotUndoneByASoloMuteStillInFlight(muteFirst: Bool) async throws {
  let target = soloApp("target")
  let other = soloApp("other", volume: 0.5)
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  await fixture.backend.suspendIntent(callNumber: await fixture.backend.recordedIntents().count + 1)
  store.toggleSolo(for: target)
  await fixture.backend.waitUntilFirstIntentIsSuspended()
  // The user mutes the app before solo's own mute has come back, just before
  // or just after solo ends.
  if muteFirst {
    store.setMuted(true, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
    store.endSolo()
  } else {
    store.endSolo()
    store.setMuted(true, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
  }
  await fixture.backend.resumeFirstIntent()
  await settleSolo(store)

  #expect(muted(store) == ["other"], "the user's newer mute must stand")
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.isMuted == true)
}

@MainActor
@Test func aSoloUnmuteThatFailsStaysSolosSoALaterEditDoesNotSaveIt() async throws {
  let target = soloApp("target")
  let other = soloApp("other", volume: 0.5)
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  await fixture.backend.failNextIntents(1)
  store.endSolo()
  await settleSolo(store)
  #expect(muted(store) == ["other"], "the unmute did not land")

  store.commitDesiredVolume(0.3, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
  await settleSolo(store)
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.isMuted == false)
  #expect(fixture.presetsStore.value.getVolumeSettings(for: other.logicalID, deviceID: transactionTestDevice().id)?.isMuted == false)
}

@MainActor
@Test func aSoloUnmuteThatFailsKeepsItsLabelAndIsTriedAgain() async throws {
  let target = soloApp("target")
  let other = soloApp("other")
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  await fixture.backend.failNextIntents(1)
  store.endSolo()
  await settleSolo(store)
  #expect(muted(store) == ["other"], "the unmute did not land")
  #expect(store.isSoloMuted(try #require(store.session.apps.first { $0.logicalID == other.logicalID })))

  await store.performSilentSessionRefresh()
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func aRetryWhileAnEndedSolosUnmuteIsInFlightStillRetriesIfItFails() async throws {
  let target = soloApp("target")
  let other = soloApp("other")
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  await fixture.backend.failNextIntents(1)
  store.endSolo()
  // A maintenance pass lands while the unmute is on its way.
  store.retryEndedSoloUnmutes()
  await settleSolo(store)
  #expect(muted(store) == ["other"], "the unmute did not land")

  await store.performSilentSessionRefresh()
  await settleSolo(store)
  #expect(muted(store).isEmpty, "the failed unmute must still be retried")
}

@MainActor
@Test func aNewSoloKeepsTheMutesAnEndedSoloCouldNotLift() async throws {
  let first = soloApp("first")
  let stuck = soloApp("stuck")
  // Idle, so the first solo mutes only `stuck`: one unmute to fail, no ordering.
  var second = soloApp("second")
  second.routingState = .recent
  let fixture = makeTransactionFixture(apps: [first, stuck, second], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: first)
  await settleSolo(store)
  await fixture.backend.failNextIntents(1)
  store.endSolo()
  await settleSolo(store)
  #expect(muted(store) == ["stuck"], "the unmute did not land")

  store.toggleSolo(for: try #require(store.session.apps.first { $0.logicalID == second.logicalID }))
  await settleSolo(store)
  await store.performSilentSessionRefresh()
  await settleSolo(store)
  #expect(muted(store) == ["first", "stuck"], "the retry of the ended solo must not unmute during the new one")

  store.endSolo()
  await settleSolo(store)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func aVolumeEditDuringSoloKeepsTheOutputsSavedMute() async throws {
  let target = soloApp("target")
  // Muted the last time it was saved on another output, unmuted on this one.
  let other = soloApp("other", volume: 0.5)
  let fixture = makeTransactionFixture(
    apps: [target, other],
    device: transactionTestDevice(),
    extraIntents: [other.logicalID: PersistedAppAudioIntent(appID: other.logicalID, desiredVolume: 0.5, isMuted: true)],
    extraPresets: [other.logicalID: AppVolumeSettings(desiredVolume: 0.5, isMuted: false, volumeBoost: 1)]
  )
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  store.commitDesiredVolume(0.3, for: try #require(store.session.apps.first { $0.logicalID == other.logicalID }))
  await settleSolo(store)
  #expect(fixture.presetsStore.value.getVolumeSettings(for: other.logicalID, deviceID: transactionTestDevice().id)?.isMuted == false)

  store.endSolo()
  await settleSolo(store)
  #expect(muted(store).isEmpty, "ending solo must not leave the app silent")
}

@MainActor
@Test func aMixSavedDuringSoloRecordsTheMutedAppAsUnmuted() async throws {
  let target = soloApp("target")
  // Muted the last time it was saved on another output, playing on this one.
  let other = soloApp("other", volume: 0.5)
  let fixture = makeTransactionFixture(
    apps: [target, other],
    device: transactionTestDevice(),
    extraIntents: [other.logicalID: PersistedAppAudioIntent(appID: other.logicalID, desiredVolume: 0.5, isMuted: true)],
    extraPresets: [other.logicalID: AppVolumeSettings(desiredVolume: 0.5, isMuted: false, volumeBoost: 1)]
  )
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  #expect(muted(store) == ["other"])
  _ = store.saveProfile(named: "Mix", appIDs: [target.logicalID, other.logicalID], captureLevels: true)

  let saved = try #require(store.profiles.first { $0.name == "Mix" })
  #expect(saved.entries.first { $0.appID == other.logicalID }?.isMuted == false)

  // A profile that sets only the volume saves the user's mute as off too.
  store.applyProfile(Profile(name: "Quiet", entries: [ProfileEntry(appID: other.logicalID, desiredVolume: 0.3)]))
  await settle(store) { $0.appIntentCoordinator.currentProfileTask == nil }
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.desiredVolume == 0.3)
  #expect(fixture.preferencesStore.value.appAudioIntents[other.logicalID]?.isMuted == false)
  #expect(store.mixRestorePoint?.entries.first { $0.appID == other.logicalID }?.isMuted == false)
}

@MainActor
@Test func soloEndsWhenARefreshFindsTheAppBeingHeardHasGone() async throws {
  let target = soloApp("target")
  let other = soloApp("other")
  let fixture = makeTransactionFixture(apps: [target, other], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: target)
  await settleSolo(store)
  var withoutTarget = await fixture.backend.currentSnapshot()
  withoutTarget.apps.removeAll { $0.logicalID == target.logicalID }
  await fixture.backend.setRefreshSnapshot(withoutTarget)
  await store.performSilentSessionRefresh()
  await settleSolo(store)

  #expect(store.soloAppID == nil)
  #expect(muted(store).isEmpty)
}

@MainActor
@Test func movingSoloToAMediaAppDuringACallLetsThatAppBeHeard() async throws {
  let call = soloApp("call", category: .conferencing)
  let media = soloApp("media")
  let fixture = makeTransactionFixture(apps: [call, media], device: transactionTestDevice())
  let store = fixture.store

  store.toggleSolo(for: call)
  await settleSolo(store)
  await store.applyAutomaticConferencingTransition(isConferencingActive: true, sparing: [call.logicalID])
  #expect(muted(store) == ["media"])

  store.toggleSolo(for: try #require(store.session.apps.first { $0.logicalID == media.logicalID }))
  await settleSolo(store)
  #expect(store.soloAppID == media.logicalID)
  #expect(!muted(store).contains("media"), "the app the user chose to hear must play")
}

@MainActor
@Test func soloLeavesAppsWaveLinkMixesAlone() async throws {
  let target = transactionTestApp(id: "solo.target", desiredVolume: 0.8)
  let shared = transactionTestApp(id: "solo.wavelink", desiredVolume: 0.7)
  let snapshot = transactionSnapshot(apps: [target, shared], device: transactionTestDevice())
  let waveLink = RecordingWaveLinkPeer()
  let backend = WorkspaceAudioControlBackend(
    testingSnapshot: snapshot,
    verifiedRouterConflictProvider: { app in
      guard app.logicalID == shared.logicalID else { return nil }
      return VerifiedRouterConflict(
        routerName: "Elgato Wave Link",
        kind: .unattributableTapFallback,
        detail: "Wave Link owns active Core Audio output.",
        supportsBridgeControl: true
      )
    },
    waveLinkController: waveLink
  )
  let preferencesStore = TransactionPreferencesStore()
  preferencesStore.value.hasCompletedPrivacySetup = true
  preferencesStore.value.appAudioIntentMigrationVersion = 1
  let sessionStore = TransactionSessionStore()
  sessionStore.value = snapshot
  let store = AppStore(
    backend: backend,
    preferencesStore: preferencesStore,
    profileStore: TransactionProfilesStore(),
    sessionStore: sessionStore,
    loginItemService: TransactionLoginItemService(),
    deviceVolumePresetsStore: TransactionDevicePresetsStore(),
    initialStartupState: .running
  )

  store.toggleSolo(for: target)
  await settleSolo(store)
  _ = await store.shutdown()

  #expect(await waveLink.requests.isEmpty, "Waves cannot undo a Wave Link change if it quits mid-solo")
}

// MARK: - Connecting

@MainActor
@Test func theFirstAdjustmentOfAnUnmanagedAppIsConnectingUntilItLands() async throws {
  var app = transactionTestApp()
  app.routingState = .live
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice(), suspendFirstIntent: true)
  let store = fixture.store

  store.setMuted(true, for: app)
  await fixture.backend.waitUntilFirstIntentIsSuspended()
  #expect(store.isConnecting(app))

  await fixture.backend.resumeFirstIntent()
  await store.drainAppIntentTransactions()
  let managed = try #require(store.session.apps.first)
  #expect(!store.isConnecting(managed))

  // Once managed, adjustments are not "connecting".
  store.setMuted(false, for: managed)
  #expect(!store.isConnecting(managed))
  await store.drainAppIntentTransactions()
}

@MainActor
@Test func connectingClearsWhenTheRouteFails() async {
  var app = transactionTestApp()
  app.routingState = .live
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice(), outcomes: [.failed])

  fixture.store.setMuted(true, for: app)
  #expect(fixture.store.isConnecting(app))
  await fixture.store.drainAppIntentTransactions()
  #expect(!fixture.store.isConnecting(app))
}

@MainActor
@Test func connectingClearsWhenTheAdjustmentIsSuperseded() async {
  var app = transactionTestApp()
  app.routingState = .live
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice(), suspendFirstIntent: true)

  fixture.store.setMuted(true, for: app)
  await fixture.backend.waitUntilFirstIntentIsSuspended()
  fixture.store.setExcluded(true, for: app)
  #expect(!fixture.store.isConnecting(app))

  await fixture.backend.resumeFirstIntent()
  await fixture.store.drainAppIntentTransactions()
}

// MARK: - Menu bar roster

@MainActor
@Test func menuBarRowsHoldStillWhileAVolumeIsBeingDragged() async throws {
  let playing = soloApp("playing")
  let dragged = soloApp("dragged")
  let fixture = makeTransactionFixture(apps: [playing, dragged], device: transactionTestDevice())
  let store = fixture.store
  store.liveLevels = [playing.logicalID: AudioLevels(peak: 0.4, rms: 0.2)]
  store.refreshLiveLinger()
  let before = store.menuBarAppList.items.map(\.id)

  store.setDesiredVolume(0.3, for: dragged)
  // "playing" goes quiet and its linger ends mid-drag.
  store.liveLevels = [playing.logicalID: AudioLevels(peak: 0, rms: 0)]
  store.recentlyLiveIDs = []
  #expect(store.menuBarAppList.items.map(\.id) == before)
  #expect(store.menuBarAppList.items.first { $0.id == dragged.logicalID }?.app.desiredVolume == 0.3)

  store.commitDesiredVolume(for: dragged)
  #expect(store.menuBarAppList.items.first { $0.id == playing.logicalID }?.group == .recent)
  await store.drainAppIntentTransactions()
}

// MARK: - Helpers

private actor RecordingWaveLinkPeer: WaveLinkControlling {
  private(set) var requests: [(bundleIdentifier: String, isMuted: Bool, allowsChannelRelocation: Bool)] = []

  func apply(bundleIdentifier: String, volume: Float, isMuted: Bool) throws -> WaveLinkControlConfirmation {
    try apply(bundleIdentifier: bundleIdentifier, volume: volume, isMuted: isMuted, allowsChannelRelocation: true)
  }

  func apply(
    bundleIdentifier: String,
    volume: Float,
    isMuted: Bool,
    allowsChannelRelocation: Bool
  ) throws -> WaveLinkControlConfirmation {
    requests.append((bundleIdentifier, isMuted, allowsChannelRelocation))
    return WaveLinkControlConfirmation(
      channelID: "dedicated",
      channelName: "Dedicated",
      appliedVolume: volume,
      isMuted: isMuted,
      relocated: allowsChannelRelocation
    )
  }
}

private func soloApp(
  _ id: String,
  pid: Int32 = 42,
  category: AppCategory = .media,
  volume: Float = 0.8,
  isMuted: Bool = false,
  runtimeIdentity: AppRuntimeIdentity? = nil
) -> AudioApp {
  AudioApp(
    id: "\(id).runtime",
    logicalID: id,
    pid: pid,
    bundleID: id,
    displayName: id,
    category: category,
    isActive: true,
    desiredVolume: volume,
    appliedVolume: isMuted ? 0 : volume,
    isMuted: isMuted,
    routingState: .managed,
    compatibility: .supported,
    runtimeIdentity: runtimeIdentity
  )
}

@MainActor
private func muted(_ store: AppStore) -> [String] {
  store.session.apps.filter(\.isMuted).map(\.logicalID).sorted()
}

@MainActor
private func settleSolo(_ store: AppStore) async {
  await settle(store) { _ in true }
}

/// Waits for owned operations and app transactions to finish, then for `condition`.
@MainActor
private func settle(_ store: AppStore, until condition: @escaping @MainActor (AppStore) -> Bool) async {
  for _ in 0..<10_000 {
    await store.drainAppIntentTransactions()
    if store.lifecycleSnapshot.ownedOperationCount == 0, store.trackedAppIntentTaskCount == 0, condition(store) {
      return
    }
    await Task.yield()
  }
  Issue.record("Timed out waiting for the store to settle")
}

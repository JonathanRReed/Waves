import AppKit
import SwiftUI
import Testing
import WavesAudioCore

@testable import Waves

@MainActor
@Test func aMutedRowSaysWhoMutedIt() async throws {
  let music = popoverApp("music")
  let call = popoverApp("call")
  let fixture = makeTransactionFixture(apps: [music, call], device: transactionTestDevice())
  let store = fixture.store
  func status(_ app: AudioApp) -> MenuBarRowStatus? {
    store.session.apps.first { $0.logicalID == app.logicalID }
      .flatMap { MenuBarRowStatus(app: $0, store: store) }
  }

  store.setMuted(true, for: music)
  await settlePopover(store)
  #expect(status(music) == .muted(reason: "Muted"))
  store.setMuted(false, for: music)
  await settlePopover(store)

  store.toggleSolo(for: call)
  await settlePopover(store)
  #expect(status(music) == .muted(reason: "Muted by solo"))
  #expect(status(call) == .solo)
  store.endSolo()
  await settlePopover(store)
  #expect(status(music) == nil)

  let index = try #require(store.session.apps.firstIndex { $0.logicalID == music.logicalID })
  store.session.apps[index].isMuted = true
  store.session.apps[index].muteSource = .autoConferencing
  #expect(status(music) == .muted(reason: "Muted for call"))
}

@Test func playedAgoCountsSecondsThenMinutesThenStopsMentioningIt() {
  #expect(MenuBarRowStatus.playedText(secondsAgo: 8.4) == "Played 8s ago")
  #expect(MenuBarRowStatus.playedText(secondsAgo: 185) == "Played 3m ago")
  #expect(MenuBarRowStatus.playedText(secondsAgo: 3600) == nil)
}

@Test func thePlayedAgoClockStopsAndNeverShowsAStaleTime() {
  let since = Date(timeIntervalSinceReferenceDate: 800_000_000.3)
  let ticks = MenuBarRowStatus.playedTicks(since: since)
  func shown(at seconds: Double) -> String? {
    let tick = ticks.last { $0.timeIntervalSince(since) <= seconds + 0.1 }
    return tick.flatMap { MenuBarRowStatus.playedText(secondsAgo: $0.timeIntervalSince(since)) }
  }

  for second in 0..<700 {
    #expect(shown(at: Double(second)) == MenuBarRowStatus.playedText(secondsAgo: Double(second)))
  }
  #expect(ticks.count < 100)
}

@MainActor
@Test func aRowWhoseOutputIsGoneOffersThePickerAndKeepsTheSavedLevel() async throws {
  var app = transactionTestApp(desiredVolume: 1, volumeBoost: 1, targetDeviceUID: nil)
  app.routingState = .monitorOnly
  let fixture = makeTransactionFixture(
    apps: [app], device: transactionTestDevice(),
    intent: PersistedAppAudioIntent(
      appID: app.logicalID, desiredVolume: 0.3, targetDeviceUID: "device.gone"),
    outcomes: [.failed])
  let store = fixture.store
  store.refreshOutputDevices()
  await store.reapplyRestoredAudioState()
  await settlePopover(store)
  HostedView.setAssistiveClient(true)
  defer { HostedView.setAssistiveClient(false) }
  let popover = hostedPopover(store)
  defer { popover.close() }
  popover.settle()

  #expect(popover.controlNames().contains("Choose output for Test App"))
  #expect(!popover.controlNames().contains("Volume for Test App"))
  #expect(!popover.controlNames().contains("Try Test App again"))

  let row = try #require(store.session.apps.first)
  store.setOutputDevice(nil, for: row)
  await settlePopover(store)

  let chosen = try #require(await fixture.backend.recordedIntents().last)
  #expect(chosen.desiredVolume == 0.3)
  #expect(chosen.targetDeviceUID == nil)
  #expect(store.rowBlock(for: try #require(store.session.apps.first)) == nil)
}

@MainActor
@Test(arguments: [Float(0.3), nil])
func aFailedRouteCanBeTriedAgain(savedVolume: Float?) async throws {
  var app = transactionTestApp(desiredVolume: 1, volumeBoost: 1, targetDeviceUID: nil)
  app.routingState = savedVolume == nil ? .error : .monitorOnly
  app.notes = "Couldn't take over."
  let fixture = makeTransactionFixture(
    apps: [app], device: transactionTestDevice(),
    intent: savedVolume.map { PersistedAppAudioIntent(appID: app.logicalID, desiredVolume: $0) },
    outcomes: savedVolume == nil ? [] : [.failed])
  let store = fixture.store
  await store.reapplyRestoredAudioState()
  await settlePopover(store)
  HostedView.setAssistiveClient(true)
  defer { HostedView.setAssistiveClient(false) }
  let popover = hostedPopover(store)
  defer { popover.close() }
  popover.settle()

  try popover.perform("accessibilityPerformPress", on: "Try Test App again")
  await settlePopover(store)

  let row = try #require(store.session.apps.first)
  #expect(row.routingState == .managed)
  #expect(row.desiredVolume == savedVolume ?? 1)
}

@MainActor
@Test func mutedBySoloEndsSoloFromTheMutedRow() async throws {
  let music = popoverApp("music")
  let call = popoverApp("call")
  let fixture = makeTransactionFixture(apps: [music, call], device: transactionTestDevice())
  let store = fixture.store
  store.toggleSolo(for: call)
  await settlePopover(store)
  HostedView.setAssistiveClient(true)
  defer { HostedView.setAssistiveClient(false) }
  let popover = hostedPopover(store)
  defer { popover.close() }
  popover.settle()

  try popover.perform("accessibilityPerformPress", on: "Muted by solo. End solo")
  await settlePopover(store)

  #expect(store.soloAppID == nil)
  #expect(store.session.apps.allSatisfy { !$0.isMuted })
}

@MainActor
@Test func thePopoverKeepsItsHeightWhenSoundStartsStopsOrIsMuted() async throws {
  let app = popoverApp("player")
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())
  let store = fixture.store
  let popover = hostedPopover(store)
  defer { popover.close() }

  let quiet = popover.height()
  store.liveLevels = [app.logicalID: AudioLevels(peak: 0.4, rms: 0.2)]
  store.refreshLiveLinger()
  #expect(popover.height() == quiet)
  store.liveLevels = [app.logicalID: AudioLevels(peak: 0, rms: 0)]
  store.refreshLiveLinger()
  #expect(popover.height() == quiet)
  store.setMuted(true, for: app)
  #expect(popover.height() == quiet)
  await settlePopover(store)
}

@MainActor
@Test func theChosenAppearanceReachesThePopoverWindow() async throws {
  let fixture = makeTransactionFixture(apps: [popoverApp("player")], device: transactionTestDevice())
  let store = fixture.store
  let popover = hostedPopover(store)
  defer { popover.close() }

  for (choice, expected) in [
    (WavesAppearance.light, NSAppearance.Name.aqua), (.dark, .darkAqua), (.system, nil),
  ] as [(WavesAppearance, NSAppearance.Name?)] {
    store.preferences.appearance = choice
    _ = popover.height()
    #expect(popover.window.appearance?.name == expected, "\(choice)")
  }
  await settlePopover(store)
}

@MainActor
@Test func everyPopoverControlSaysWhatItDoes() async throws {
  let fixture = makeTransactionFixture(apps: [popoverApp("player")], device: transactionTestDevice())
  HostedView.setAssistiveClient(true)
  defer { HostedView.setAssistiveClient(false) }
  let popover = hostedPopover(fixture.store)
  defer { popover.close() }
  _ = popover.height()

  #expect(
    popover.controlNames().sorted() == [
      "More actions for player", "Mute player", "Open Settings", "Open Waves", "Output device",
      "Profile", "Volume for player",
    ])
  await settlePopover(fixture.store)
}

/// The popover as the menu bar extra hosts it.
@MainActor
private func hostedPopover(_ store: AppStore) -> HostedView {
  HostedView(MenuBarMixerView().environment(store), width: MenuBarLayout.panelWidth)
}

private func popoverApp(_ id: String) -> AudioApp {
  AudioApp(
    id: "\(id).runtime",
    logicalID: id,
    pid: 42,
    bundleID: id,
    displayName: id,
    category: .media,
    isActive: true,
    desiredVolume: 0.8,
    appliedVolume: 0.8,
    routingState: .managed,
    compatibility: .supported
  )
}

@MainActor
private func settlePopover(_ store: AppStore) async {
  for _ in 0..<1_000 {
    await store.drainAppIntentTransactions()
    if store.lifecycleSnapshot.ownedOperationCount == 0, store.trackedAppIntentTaskCount == 0 {
      return
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
}

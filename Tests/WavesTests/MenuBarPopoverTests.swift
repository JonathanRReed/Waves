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

@MainActor
@Test func thePopoverKeepsItsHeightWhenSoundStartsStopsOrIsMuted() async throws {
  let app = popoverApp("player")
  let fixture = makeTransactionFixture(apps: [app], device: transactionTestDevice())
  let store = fixture.store
  let popover = HostedPopover(store)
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
  let popover = HostedPopover(store)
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
  // SwiftUI builds the accessibility tree only for an assistive client.
  setAssistiveClient(true)
  defer { setAssistiveClient(false) }
  let popover = HostedPopover(fixture.store)
  defer { popover.close() }
  _ = popover.height()

  #expect(
    popover.controlNames().sorted() == [
      "More actions for player", "Mute player", "Open Settings", "Open Waves", "Output device",
      "Profile", "Volume for player",
    ])
  await settlePopover(fixture.store)
}

@MainActor
private func setAssistiveClient(_ isActive: Bool) {
  NSApplication.shared.perform(
    Selector(("accessibilitySetValue:forAttribute:")), with: isActive as NSNumber,
    with: "AXEnhancedUserInterface" as NSString)
}

/// The popover in an offscreen window, as the menu bar extra hosts it.
@MainActor
private struct HostedPopover {
  let window: NSWindow
  private let host: NSHostingView<AnyView>

  init(_ store: AppStore) {
    _ = NSApplication.shared
    host = NSHostingView(
      rootView: AnyView(
        MenuBarMixerView().environment(store).frame(width: MenuBarLayout.panelWidth)))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: MenuBarLayout.panelWidth, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
  }

  /// Lets SwiftUI apply pending changes, then measures.
  func height() -> CGFloat {
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
  }

  /// What an assistive client reads as the name of each button, menu and slider.
  func controlNames() -> [String] {
    var names: [String] = []
    func read(_ element: NSObject, _ name: String) -> Any? {
      let selector = Selector((name))
      return element.responds(to: selector)
        ? element.perform(selector)?.takeUnretainedValue() : nil
    }
    func visit(_ element: Any) {
      guard let element = element as? NSObject else { return }
      let role = read(element, "accessibilityRole") as? String
      if ["AXButton", "AXMenuButton", "AXSlider"].contains(role) {
        let title = read(element, "accessibilityTitle")
        let text = (title as? NSAttributedString)?.string ?? title as? String
        let label = read(element, "accessibilityLabel") as? String
        names.append([label, text].compactMap(\.self).first { !$0.isEmpty } ?? "")
      }
      // A scroll bar's parts are the system's.
      if role == "AXScrollBar" { return }
      (read(element, "accessibilityChildren") as? [Any])?.forEach(visit)
    }
    visit(host)
    return names
  }

  func close() {
    window.contentView = nil
    window.close()
  }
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

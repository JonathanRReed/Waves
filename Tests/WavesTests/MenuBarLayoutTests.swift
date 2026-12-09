import Testing
import WavesAudioCore

@testable import Waves

@Test func menuBarListPutsPinnedThenPlayingThenTheRestAndCapsTheRows() {
  let apps =
    [
      menuBarApp("live-a", state: .live),
      menuBarApp("pinned-a", pinned: true),
      menuBarApp("excluded", state: .live),
      menuBarApp("pinned-b", pinned: true),
    ] + (1...8).map { menuBarApp("recent-\($0)", state: .recent) }

  let snapshot = menuBarList(apps)

  #expect(
    snapshot.items.map(\.id) == [
      "pinned-a", "pinned-b", "live-a", "recent-1", "recent-2", "recent-3", "recent-4",
    ])
  #expect(snapshot.hiddenCount == 4)
  #expect(snapshot.overflowFocus == .recent)
}

@Test func menuBarListOmitsRecentWhenDisabled() {
  let snapshot = menuBarList(
    [menuBarApp("live", state: .live), menuBarApp("recent", state: .recent)],
    includesRecent: false
  )

  #expect(snapshot.items.map(\.id) == ["live"])
  #expect(snapshot.hiddenCount == 0)
  #expect(snapshot.overflowFocus == nil)
}

@Test func aMutedAppStaysInTheMenuBarWhenRecentsAreOffOrTheRowsAreFull() {
  let pinned = (1...7).map { menuBarApp("p\($0)", pinned: true) }
  let apps = pinned + [menuBarApp("quiet"), menuBarApp("muted", muted: true)]

  for includesRecent in [false, true] {
    let snapshot = menuBarList(apps, includesRecent: includesRecent)
    #expect(snapshot.items.map(\.id) == pinned.map(\.logicalID) + ["muted"])
    #expect(snapshot.hiddenCount == (includesRecent ? 1 : 0))
  }
}

@Test func aPlayingAppKeepsARowWhenPinsFillTheBudget() {
  let pinned = (1...7).map { menuBarApp("p\($0)", pinned: true) }
  let live = [menuBarApp("live-a", state: .live), menuBarApp("live-b", state: .live)]

  let snapshot = menuBarList(pinned + live)

  #expect(snapshot.items.map(\.id) == ["p1", "p2", "p3", "p4", "p5", "p6", "live-a"])
  #expect(snapshot.hiddenCount == 2)
  #expect(snapshot.overflowFocus == .running)
}

@Test func aPlayingPinnedAppBeyondTheBudgetKeepsARow() {
  let pinned = (1...7).map { menuBarApp("p\($0)", pinned: true) }
  let playing = menuBarApp("p8", pinned: true, state: .live)

  let snapshot = menuBarList(pinned + [playing, menuBarApp("recent", state: .recent)])

  #expect(snapshot.items.map(\.id) == ["p1", "p2", "p3", "p4", "p5", "p6", "p8"])
  #expect(snapshot.hiddenCount == 2)
}

@Test func overflowFocusUsesTheHiddenGroup() {
  let snapshot = menuBarList((1...8).map { menuBarApp("p\($0)", pinned: true) })

  #expect(snapshot.hiddenCount == 1)
  #expect(snapshot.overflowFocus == .pinned)
}

@Test func aDuplicatedAppIsListedOnceAsPinned() {
  let ordinary = menuBarApp("shared", state: .live)
  let pinned = menuBarApp("shared", runtimeID: "new", pinned: true, state: .live)

  let snapshot = menuBarList([ordinary, pinned])

  #expect(snapshot.items.map(\.app.id) == ["new"])
  #expect(snapshot.items.first?.group == .pinned)
}

private func menuBarList(
  _ apps: [AudioApp],
  includesRecent: Bool = true
) -> MenuBarAppListSnapshot {
  MenuBarLayout.makeAppList(
    visibleApps: apps,
    includesRecent: includesRecent,
    isRecentlyLive: { $0.routingState == .live },
    isExcluded: { $0.logicalID == "excluded" }
  )
}

private func menuBarApp(
  _ id: String,
  runtimeID: String? = nil,
  pinned: Bool = false,
  state: RoutingState = .managed,
  muted: Bool = false
) -> AudioApp {
  AudioApp(
    id: runtimeID ?? id,
    logicalID: id,
    pid: 42,
    bundleID: "test.\(id)",
    displayName: id,
    category: .media,
    desiredVolume: 0.5,
    appliedVolume: 0.5,
    isMuted: muted,
    isPinned: pinned,
    routingState: state,
    compatibility: .supported
  )
}

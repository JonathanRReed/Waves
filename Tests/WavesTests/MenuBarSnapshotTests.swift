import Testing
import WavesAudioCore

@testable import Waves

@Test func singleRosterMenuPreservesSectionPriorityLingerAndExclusions() {
  let apps = (0..<20).map { index in
    AudioApp(
      id: "runtime.\(index)",
      logicalID: "app.\(index)",
      displayName: "App \(index)",
      category: .media,
      isPinned: index.isMultiple(of: 4),
      routingState: index.isMultiple(of: 3) ? .live : .recent,
      compatibility: .supported
    )
  }
  // An already-quiet source remains in Live during its linger window.
  let isRecentlyLive: (AudioApp) -> Bool = { $0.routingState == .live || $0.logicalID == "app.5" }
  let isExcluded: (AudioApp) -> Bool = { $0.logicalID == "app.4" || $0.logicalID == "app.3" }
  for showsRecent in [false, true] {
    let pinned = apps.filter(\.isPinned)
    let live = apps.filter(isRecentlyLive)
    let liveIDs = Set(live.map(\.logicalID))
    let recent = apps.filter { !$0.isPinned && !liveIDs.contains($0.logicalID) }
    let previous = MenuBarLayout.makeAppList(
      pinned: pinned, live: live, recent: recent,
      includesRecent: showsRecent, isExcluded: isExcluded
    )
    let current = MenuBarLayout.makeAppList(
      visibleApps: apps, includesRecent: showsRecent,
      isRecentlyLive: isRecentlyLive, isExcluded: isExcluded
    )
    #expect(current == previous)
  }
}

@Test func singleRosterMenuKeepsPinnedPriorityForDuplicateLogicalIdentities() {
  let ordinary = AudioApp(
    id: "old", logicalID: "shared", displayName: "App", category: .media,
    routingState: .live, compatibility: .supported
  )
  let pinned = AudioApp(
    id: "new", logicalID: "shared", displayName: "App", category: .media,
    isPinned: true, routingState: .live, compatibility: .supported
  )
  let snapshot = MenuBarLayout.makeAppList(
    visibleApps: [ordinary, pinned], isRecentlyLive: { $0.routingState == .live },
    isExcluded: { _ in false }
  )
  #expect(snapshot.items.count == 1)
  #expect(snapshot.items.first?.app.id == "new")
  #expect(snapshot.items.first?.group == .pinned)
}

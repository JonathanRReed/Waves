import CoreGraphics
import WavesAudioCore

enum MenuBarAppGroup: String, Hashable, Sendable {
  case pinned
  case live
  case recent

  var sourceFilter: SourceFilter {
    switch self {
    case .pinned: .pinned
    case .live: .frontmost
    case .recent: .recent
    }
  }
}

struct MenuBarAppItem: Identifiable, Hashable, Sendable {
  let app: AudioApp
  let group: MenuBarAppGroup

  var id: String { app.logicalID }
}

struct MenuBarAppListSnapshot: Equatable, Sendable {
  let items: [MenuBarAppItem]
  let hiddenCount: Int
  let overflowFocus: SourceFilter?

  /// The same rows in the same order with current app values. A row whose app
  /// is gone is dropped; no row is added.
  func refreshed(from apps: [AudioApp]) -> MenuBarAppListSnapshot {
    let current = Dictionary(apps.map { ($0.logicalID, $0) }, uniquingKeysWith: { first, _ in first })
    return MenuBarAppListSnapshot(
      items: items.compactMap { item in
        current[item.id].map { MenuBarAppItem(app: $0, group: item.group) }
      },
      hiddenCount: hiddenCount,
      overflowFocus: overflowFocus
    )
  }
}

enum MenuBarLayout {
  static let panelWidth: CGFloat = 320
  static let maximumVisibleApps = 7
  static let maximumListHeight: CGFloat = 400
  static let waveformHeight: CGFloat = 30
  static let horizontalPadding: CGFloat = 14
  static let iconSize: CGFloat = 26
  static let columnSpacing: CGFloat = 10
  static let muteWidth: CGFloat = 22
  /// Where a row's name and slider start.
  static let textInset = iconSize + columnSpacing

  /// Pinned apps, then playing ones, then the rest, in the order given.
  static func makeAppList(
    visibleApps: [AudioApp],
    includesRecent: Bool = true,
    isRecentlyLive: (AudioApp) -> Bool,
    isExcluded: (AudioApp) -> Bool
  ) -> MenuBarAppListSnapshot {
    var pinned: [MenuBarAppItem] = []
    var live: [MenuBarAppItem] = []
    var recent: [MenuBarAppItem] = []
    for app in visibleApps where !isExcluded(app) {
      if app.isPinned {
        pinned.append(MenuBarAppItem(app: app, group: .pinned))
      } else if isRecentlyLive(app) {
        live.append(MenuBarAppItem(app: app, group: .live))
      } else if includesRecent || isMutedByWaves(app) {
        recent.append(MenuBarAppItem(app: app, group: .recent))
      }
    }
    var seen = Set<String>()
    let all = (pinned + live + recent).filter { seen.insert($0.id).inserted }

    let budget = all.prefix(maximumVisibleApps)
    var shown = Set(budget.map(\.id))
    // A playing app always gets a row, even when pins fill the budget.
    if !budget.contains(where: { isRecentlyLive($0.app) }),
      let playing = all.first(where: { isRecentlyLive($0.app) }),
      let last = budget.last
    {
      shown.remove(last.id)
      shown.insert(playing.id)
    }
    // Its row is the way to unmute it from the menu bar, so it is never cut.
    shown.formUnion(all.filter { isMutedByWaves($0.app) }.map(\.id))

    let hidden = all.filter { !shown.contains($0.id) }
    let hiddenGroups = Set(hidden.map(\.group))
    return MenuBarAppListSnapshot(
      items: all.filter { shown.contains($0.id) },
      hiddenCount: hidden.count,
      overflowFocus: hiddenGroups.count > 1 ? .running : hiddenGroups.first?.sourceFilter
    )
  }

  private static func isMutedByWaves(_ app: AudioApp) -> Bool {
    app.isMuted && (app.routingState == .managed || app.routeHealthContext == .waveLinkBridge)
  }
}

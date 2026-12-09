import AppKit
import SwiftUI
import WavesAudioCore

/// The one thing a row says beside the app's name.
enum MenuBarRowStatus: Equatable {
  case connecting
  case muted(reason: String)
  case solo
  case backTo(Float)
  case played(Date)

  @MainActor
  init?(app: AudioApp, store: AppStore) {
    if store.isConnecting(app) {
      self = .connecting
    } else if store.isSoloMuted(app) {
      self = .muted(reason: "Muted by solo")
    } else if app.isMuted {
      self = .muted(reason: app.muteSource == .autoConferencing ? "Muted for call" : "Muted")
    } else if store.soloAppID == app.logicalID {
      self = .solo
    } else if let volume = store.volumeUndoTarget(for: app) {
      self = .backTo(volume)
    } else if let date = store.lastAudibleDate(for: app) {
      self = .played(date)
    } else {
      return nil
    }
  }

  /// "Played 8s ago", for an app that stopped recently enough to matter.
  static func playedText(secondsAgo: TimeInterval) -> String? {
    let seconds = max(0, Int(secondsAgo))
    if seconds < 60 { return "Played \(seconds)s ago" }
    if seconds < 600 { return "Played \(seconds / 60)m ago" }
    return nil
  }

  /// The moments that text changes, ending when it goes, so the clock stops.
  static func playedTicks(since: Date) -> [Date] {
    // Just past each boundary, so a rounding error cannot read the second before.
    (Array(0..<60) + Array(stride(from: 60, through: 600, by: 60)))
      .map { since.addingTimeInterval(Double($0) + 0.05) }
  }
}

struct MenuBarAppRow: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let app: AudioApp
  @State private var isHovering = false
  @FocusState private var isMoreFocused: Bool

  var body: some View {
    let block = store.rowBlock(for: app)
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: MenuBarLayout.columnSpacing) {
        AppIconView(app: app, size: MenuBarLayout.iconSize)

        VStack(alignment: .leading, spacing: 4) {
          nameLine(block: block)
          if let block {
            sentence(block.sentence(for: app))
              .help(MixerRouteControlPolicy(app: app).controlHint)
            Group {
              if MixerRouteControlPolicy(app: app).offersRecovery {
                RouteRecoveryButton(app: app)
              }
              RowBlockRemedy(app: app, block: block)
                .controlSize(.small)
                .fixedSize()
            }
            .font(.system(size: 11))
          } else {
            AppVolumeSlider(app: app, semantics: semantics(for: .volume))
          }
        }

        if block == nil {
          muteButton
        } else {
          Color.clear.frame(width: MenuBarLayout.muteWidth, height: 1)
        }
      }

      // Under the row, so the icon and mute stay level with the slider.
      if block == nil, app.routingState == .error, let notes = app.notes {
        routeError(reason: notes)
          .padding(.leading, MenuBarLayout.iconSize + MenuBarLayout.columnSpacing)
      }
    }
    .padding(.vertical, 7)
    .contentShape(Rectangle())
    .onHover { isHovering = $0 }
    .contextMenu {
      MixerRowContextMenuItems(app: app, opensMainWindow: true)
    }
    // Keeps the slider's sort priority inside this row.
    .accessibilityElement(children: .contain)
    .accessibilityLabel(app.displayName)
    .accessibilityActions {
      ForEach(accessibilityActions) { action in
        Button(action.name) { action.perform() }
      }
    }
  }

  private func routeError(reason: String) -> some View {
    let summary = RouteErrorSummary(app: app)
    return HStack(alignment: .firstTextBaseline, spacing: 8) {
      sentence(summary.sentence)
        .help(reason)
      if summary.offersRetry {
        Spacer(minLength: 0)
        Button("Try Again") { store.retryRoute(for: app) }
          .controlSize(.small)
          .fixedSize()
          .accessibilityLabel("Try \(app.displayName) again")
      }
    }
  }

  private func nameLine(block: MixerRowBlock?) -> some View {
    let isPlaying = store.isLive(app)
    return HStack(spacing: 5) {
      Text(app.displayName)
        .lineLimit(1)
        .foregroundStyle(isPlaying || contrast == .increased ? .primary : .secondary)
        .help(app.displayName)
        .layoutPriority(1)

      if app.isPinned {
        PinnedMark()
      }

      if isPlaying {
        Circle()
          .fill(Color(nsColor: AppColorStore.shared.color(for: app.bundleID)))
          .frame(width: 6, height: 6)
          .accessibilityElement()
          .accessibilityLabel("Playing")
      }

      // A row can have more to say than the panel is wide. Tags give way and
      // the status shortens, so the name stays and the panel keeps its width.
      HStack(spacing: 0) {
        ViewThatFits(in: .horizontal) {
          tags(showsGain: true, showsSound: true)
          tags(showsGain: false, showsSound: true)
          tags(showsGain: false, showsSound: false)
          Color.clear.frame(width: 0, height: 0)
        }
        status
          .layoutPriority(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 0) {
        moreMenu
        if block == nil {
          Text("\(percent(app.desiredVolume))%")
            .monospacedDigit()
            .foregroundStyle(isPlaying || contrast == .increased ? .primary : .secondary)
            .opacity(0.8)
            .frame(width: 34, alignment: .trailing)
            .accessibilityHidden(true)
        }
      }
    }
    .font(.system(size: 12))
    .frame(height: 16)
    // Name first, then the slider and mute.
    .accessibilityElement(children: .contain)
    .accessibilitySortPriority(100)
  }

  /// Only what differs from normal.
  private func tags(showsGain: Bool, showsSound: Bool) -> some View {
    HStack(spacing: 0) {
      // Spacing as padding, so no tags take no room before the status.
      Group {
        if showsSound, app.volumeBoost > 1 {
          tag(Text("\(Int(app.volumeBoost))x"), help: "Boost is \(Int(app.volumeBoost))x")
        }
        if showsSound, store.equalizerSettings(for: app).isEnabled {
          tag(Text("EQ"), help: "Equalizer is on")
        }
        if showsSound, app.routeHealthContext == .waveLinkBridge {
          tag(
            Text("Wave Link"),
            help: "Volume and mute go through Wave Link. Boost, EQ and output stay there.")
        }
        if app.targetDeviceUID != nil {
          let device = store.targetDevice(for: app)
          tag(
            Text(Image(systemName: device?.outputSymbolName ?? "hifispeaker")),
            help: "Plays on \(device?.name ?? "another output")")
        }
        if showsGain {
          AdaptiveGainTag(appID: app.logicalID, appName: app.displayName)
        }
      }
      .padding(.trailing, 5)
    }
  }

  private func tag(_ text: Text, help: String) -> some View {
    text
      .font(.system(size: 10, weight: .medium))
      .foregroundStyle(theme.accent)
      .padding(.horizontal, 4)
      .frame(height: 14)
      .background(theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
      .fixedSize()
      .help(help)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(help)
  }

  @ViewBuilder
  private var status: some View {
    Group {
      switch MenuBarRowStatus(app: app, store: store) {
      case .connecting:
        HStack(spacing: 3) {
          ProgressView().controlSize(.mini)
          Text("Connecting").foregroundStyle(.secondary)
        }
        .fixedSize()
      case .muted(let reason):
        if store.isSoloMuted(app) {
          SoloMutedButton(color: mutedTextColor)
        } else {
          ViewThatFits(in: .horizontal) {
            Text(reason)
            Text("Muted").fixedSize().help(reason).accessibilityLabel(reason)
          }
          .foregroundStyle(mutedTextColor)
        }
      case .solo:
        statusButton("End solo", help: "Unmute the apps solo muted") { store.endSolo() }
          .fixedSize()
      case .backTo(let volume):
        ViewThatFits(in: .horizontal) {
          undoButton("Back to \(percent(volume))%", volume: volume)
          undoButton("\(percent(volume))%", volume: volume).fixedSize()
        }
      case .played(let date):
        PlayedAgoText(since: date)
      case nil:
        EmptyView()
      }
    }
    .font(.system(size: 11))
    .lineLimit(1)
  }

  private func undoButton(_ title: String, volume: Float) -> some View {
    statusButton(
      title, systemImage: "arrow.uturn.backward",
      spokenTitle: "Back to \(percent(volume))%",
      help: "Undo the last volume change"
    ) {
      store.undoVolumeChange(for: app)
    }
  }

  private func statusButton(
    _ title: String, systemImage: String? = nil, spokenTitle: String? = nil, help: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 3) {
        if let systemImage {
          Image(systemName: systemImage)
            .font(.system(size: 9, weight: .semibold))
            .accessibilityHidden(true)
        }
        Text(title).monospacedDigit()
      }
      .foregroundStyle(theme.accent)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(spokenTitle ?? title) for \(app.displayName)")
    .help(help)
  }

  /// Shown on hover or keyboard focus, in a slot that is always there.
  private var moreMenu: some View {
    Menu {
      MixerRowContextMenuItems(app: app, opensMainWindow: true)
    } label: {
      Label(MixerRowAccessibility.moreActionsLabel(for: app), systemImage: "ellipsis")
        .labelStyle(.iconOnly)
        .frame(width: 16, height: 16)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .focused($isMoreFocused)
    .foregroundStyle(.secondary)
    // Not zero: SwiftUI drops a fully transparent control from the accessibility tree.
    .opacity(isHovering || isMoreFocused ? 1 : 0.011)
    .help(MixerRowAccessibility.moreActionsHelp)
  }

  private func sentence(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 11))
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var muteButton: some View {
    let semantics = semantics(for: .mute)
    let isSoloApp = store.soloAppID == app.logicalID
    return Button {
      if NSEvent.modifierFlags.contains(.option) {
        store.toggleSolo(for: app)
      } else {
        store.setMuted(!app.isMuted, for: app)
      }
    } label: {
      Image(systemName: app.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        .font(.system(size: 13))
        // Concrete colours: `.secondary` here would resolve against the button's tint.
        .foregroundStyle(speakerColor)
        .frame(width: MenuBarLayout.muteWidth, height: 22)
        .contentShape(Rectangle())
    }
    .buttonStyle(.wavesIcon)
    .help(
      "\(semantics.help)\nOption-click to \(isSoloApp ? "end solo" : "hear only \(app.displayName)")"
    )
    .accessibilityLabel(semantics.label)
    .accessibilityValue(semantics.value ?? "")
    .accessibilityHint(semantics.hint)
    .sensoryFeedback(.selection, trigger: app.isMuted)
    .disabled(!semantics.isEnabled)
  }

  /// System orange is too faint for small text on a light popover.
  private var mutedTextColor: Color {
    theme.colorScheme == .light ? Color(red: 0.66, green: 0.34, blue: 0) : theme.warning
  }

  private var speakerColor: Color {
    if app.isMuted { return theme.warning }
    return store.isLive(app) || contrast == .increased ? Color.primary.opacity(0.75) : Color.secondary
  }

  private var accessibilityActions: [MixerRowAccessibilityAction] {
    var actions = MixerRowAccessibility.actions(
      app: app,
      isExcluded: false,
      onPin: { store.togglePinned(app) },
      onExclusionChange: { store.setExcluded($0, for: app) }
    )
    if store.rowBlock(for: app) == nil {
      actions.append(
        MixerRowAccessibilityAction(
          name: store.soloAppID == app.logicalID ? "End solo" : "Hear only \(app.displayName)",
          perform: { store.toggleSolo(for: app) }
        ))
    }
    return actions
  }

  private func semantics(
    for control: MixerRowAccessibilityControl
  ) -> MixerControlAccessibilitySemantics {
    MixerRowAccessibility.semantics(
      for: control,
      app: app,
      isExcluded: false,
      isRecovering: store.isRecovering
    )
  }

  private func percent(_ volume: Float) -> Int {
    Int((volume * 100).rounded())
  }
}

/// Ticks on its own, so only this text redraws each second.
private struct PlayedAgoText: View {
  let since: Date

  var body: some View {
    TimelineView(.explicit(MenuBarRowStatus.playedTicks(since: since))) { context in
      if let text = MenuBarRowStatus.playedText(secondsAgo: context.date.timeIntervalSince(since)) {
        ViewThatFits(in: .horizontal) {
          Text(text)
          Text(text.replacingOccurrences(of: "Played ", with: ""))
            .fixedSize()
            .accessibilityLabel(text)
        }
        .foregroundStyle(.secondary)
      }
    }
  }
}

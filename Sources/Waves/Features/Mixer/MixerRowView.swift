import AppKit
import SwiftUI
import WavesAudioCore

enum MixerRowAccessibility {
  static let outputDeviceMenuLabel = "Output Device"
  static let recoveryVisibleLabel = "Recover All Routes"
  static let recoveryHelp = "Rebuild all managed Waves routes"
  static let recoveryHint = "Reattaches every active per-app audio route managed by Waves."

  static func volumeLabel(for app: AudioApp) -> String {
    "Volume for \(app.displayName)"
  }

  static func equalizerLabel(for app: AudioApp) -> String {
    "Open equalizer for \(app.displayName)"
  }

  static func muteLabel(for app: AudioApp) -> String {
    app.isMuted ? "Unmute \(app.displayName)" : "Mute \(app.displayName)"
  }

  static let moreActionsHelp = "More controls"

  static func moreActionsLabel(for app: AudioApp) -> String {
    "More actions for \(app.displayName)"
  }

  static func recoveryLabel(for _: AudioApp) -> String {
    "Recover all managed Waves routes"
  }

  static func semantics(
    for control: MixerRowAccessibilityControl,
    app: AudioApp,
    isExcluded: Bool,
    isRecovering: Bool,
    equalizerIsEnabled: Bool = false
  ) -> MixerControlAccessibilitySemantics {
    let policy = MixerRouteControlPolicy(app: app)
    let isAudioControlEnabled = !isExcluded && policy.allowsAudioControl
    let isDSPControlEnabled = !isExcluded && policy.allowsDSPControl
    let order = focusOrder(compact: false, offersRecovery: policy.offersRecovery)
    let priority = order.firstIndex(of: control).map { Double(order.count - $0) } ?? 0

    switch control {
    case .volume:
      return MixerControlAccessibilitySemantics(
        label: volumeLabel(for: app),
        value: "\(Int((app.desiredVolume * 100).rounded()))%",
        help: policy.sliderHelp,
        hint: policy.controlHint,
        isEnabled: isAudioControlEnabled,
        sortPriority: priority
      )
    case .boost:
      return MixerControlAccessibilitySemantics(
        label: "Boost for \(app.displayName)",
        value: "\(Int(app.volumeBoost))x",
        help: policy.allowsDSPControl ? "Set boost for \(app.displayName)" : policy.controlHint,
        hint: policy.controlHint,
        isEnabled: isDSPControlEnabled,
        sortPriority: priority
      )
    case .equalizer:
      return MixerControlAccessibilitySemantics(
        label: equalizerLabel(for: app),
        value: equalizerIsEnabled ? "On" : "Off",
        help: policy.allowsDSPControl ? "Equalizer for \(app.displayName)" : policy.controlHint,
        hint: policy.controlHint,
        isEnabled: isDSPControlEnabled,
        sortPriority: priority
      )
    case .mute:
      return MixerControlAccessibilitySemantics(
        label: muteLabel(for: app),
        value: app.isMuted ? "Muted" : "Unmuted",
        help: policy.muteHelp,
        hint: policy.controlHint,
        isEnabled: isAudioControlEnabled,
        sortPriority: priority
      )
    case .recovery:
      return MixerControlAccessibilitySemantics(
        label: recoveryLabel(for: app),
        value: nil,
        help: recoveryHelp,
        hint: recoveryHint,
        isEnabled: policy.offersRecovery && !isRecovering,
        sortPriority: priority
      )
    }
  }

  @MainActor
  static func actions(
    app: AudioApp,
    isExcluded: Bool,
    onPin: @escaping @MainActor () -> Void,
    onExclusionChange: @escaping @MainActor (Bool) -> Void
  ) -> [MixerRowAccessibilityAction] {
    [
      MixerRowAccessibilityAction(name: app.isPinned ? "Unpin" : "Pin", perform: onPin),
      MixerRowAccessibilityAction(
        name: isExcluded ? "Manage with Waves" : "Exclude from Waves",
        perform: { onExclusionChange(!isExcluded) }
      ),
    ]
  }

  static func focusOrder(
    compact _: Bool,
    offersRecovery: Bool
  ) -> [MixerRowAccessibilityControl] {
    var order: [MixerRowAccessibilityControl] = []
    if offersRecovery { order.append(.recovery) }
    order.append(contentsOf: [.volume, .boost, .equalizer, .mute])
    return order
  }
}

enum MixerRowAccessibilityControl: Equatable, Sendable {
  case recovery
  case volume
  case boost
  case equalizer
  case mute
}

struct MixerControlAccessibilitySemantics: Equatable, Sendable {
  let label: String
  let value: String?
  let help: String
  let hint: String
  let isEnabled: Bool
  let sortPriority: Double
}

struct MixerRowAccessibilityAction: Identifiable {
  let name: String
  let perform: @MainActor () -> Void

  var id: String { name }
}

struct MixerRotorCatalog {
  let playing: [AudioApp]
  let needsAttention: [AudioApp]

  init(apps: [AudioApp], liveAppIDs: Set<String>) {
    playing = apps.filter { liveAppIDs.contains($0.logicalID) }
    needsAttention = apps.filter { $0.routingState == .error }
  }
}

struct MixerRouteControlPolicy: Equatable, Sendable {
  let allowsAudioControl: Bool
  let allowsDSPControl: Bool
  let offersRecovery: Bool
  let sliderHelp: String
  let muteHelp: String
  let controlHint: String

  init(app: AudioApp) {
    switch app.routeHealthContext {
    case .verifiedRouterOwnership:
      self.init(
        allowsAudioControl: false,
        offersRecovery: false,
        reason: "Wave Link controls this route. Adjust the app in Wave Link."
      )
    case .unattributableRouterFallback:
      self.init(
        allowsAudioControl: false,
        offersRecovery: false,
        reason: "Wave Link is mixing this app, so Waves is monitoring only. Adjust the app in Wave Link."
      )
    case .routerMixedOutput:
      self.init(
        allowsAudioControl: false,
        offersRecovery: false,
        reason: "Waves leaves Wave Link mixed output untouched. Adjust upstream apps in Wave Link."
      )
    case .waveLinkBridge:
      self.init(
        allowsAudioControl: true,
        allowsDSPControl: false,
        offersRecovery: false,
        sliderHelp: "Adjust \(app.displayName) through its own Wave Link channel.",
        muteHelp: app.isMuted ? "Unmute through Wave Link" : "Mute through Wave Link",
        controlHint: "Waves sends volume and mute to Wave Link instead of adding a second audio route."
      )
    case .geometryRecoveryInProgress:
      self.init(
        allowsAudioControl: false,
        offersRecovery: false,
        reason: "Waves is rebuilding this route. Controls return when recovery finishes."
      )
    case .geometryRecoveryExhausted:
      self.init(
        allowsAudioControl: false,
        offersRecovery: true,
        reason: "Route recovery stopped. Use Recover Routes before changing this app."
      )
    case nil:
      let isManaged = app.routingState == .managed
      self.init(
        allowsAudioControl: true,
        allowsDSPControl: true,
        offersRecovery: false,
        sliderHelp: isManaged
          ? "Adjust \(app.displayName) volume"
          : "Move the slider and Waves starts managing \(app.displayName).",
        muteHelp: isManaged
          ? (app.isMuted ? "Unmute" : "Mute")
          : "Mute it and Waves starts managing \(app.displayName).",
        controlHint: "Adjusts this app through Waves."
      )
    }
  }

  private init(allowsAudioControl: Bool, offersRecovery: Bool, reason: String) {
    self.init(
      allowsAudioControl: allowsAudioControl,
      allowsDSPControl: allowsAudioControl,
      offersRecovery: offersRecovery,
      sliderHelp: reason,
      muteHelp: reason,
      controlHint: reason
    )
  }

  private init(
    allowsAudioControl: Bool,
    allowsDSPControl: Bool,
    offersRecovery: Bool,
    sliderHelp: String,
    muteHelp: String,
    controlHint: String
  ) {
    self.allowsAudioControl = allowsAudioControl
    self.allowsDSPControl = allowsDSPControl
    self.offersRecovery = offersRecovery
    self.sliderHelp = sliderHelp
    self.muteHelp = muteHelp
    self.controlHint = controlHint
  }
}

struct MixerRowView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  let app: AudioApp
  var isSelected = false
  var showsSeparator = true
  @State private var isHovering = false
  @FocusState private var focusedTool: Tool?

  private enum Tool: Hashable { case equalizer, boost }

  private static let iconSize: CGFloat = 30
  private static let spacing: CGFloat = 12
  /// Fixed, so every slider starts at the same place.
  private static let identityWidth: CGFloat = 168
  private static let textIndent = iconSize + spacing

  var body: some View {
    let block = MixerRowBlock(
      app: app, isExcluded: isExcluded, outputIDs: Set(store.availableDevices.map(\.id)))

    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Self.spacing) {
        AppIconView(app: app, size: Self.iconSize)
        identity(block: block)
          .frame(width: Self.identityWidth, alignment: .leading)
        if let block {
          BlockedRowContent(app: app, block: block)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          volumeControls
        }
        moreMenu
      }
      .frame(minHeight: 52)

      // A failed route keeps its controls, since using one tries again, and
      // says what went wrong underneath.
      if block == nil, app.routingState == .error, let notes = app.notes {
        Text(notes)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.leading, Self.textIndent)
          .padding(.bottom, 8)
      }
    }
    .padding(.horizontal, 8)
    .contentShape(Rectangle())
    // The row draws its own selection, so its text must not turn white.
    .environment(\.backgroundProminence, .standard)
    .background(TableSelectionRemover().accessibilityHidden(true))
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color.primary.opacity(isSelected ? 0.08 : isHovering ? 0.045 : 0))
        .strokeBorder(
          Color.primary.opacity(isSelected && contrast == .increased ? 0.6 : 0), lineWidth: 1)
    )
    .overlay(alignment: .bottom) {
      if showsSeparator, !isSelected, !isHovering {
        Rectangle()
          .fill(theme.hairline(increasedContrast: contrast == .increased))
          .frame(height: 1)
          .padding(.leading, 8 + Self.textIndent)
          .padding(.trailing, 8)
      }
    }
    .onHover { isHovering = $0 }
    .contextMenu {
      MixerRowContextMenuItems(app: app, opensMainWindow: false)
    }
    .accessibilityActions {
      ForEach(accessibilityActions) { action in
        Button(action.name) { action.perform() }
      }
    }
    .overlay {
      if store.guidedMixerTourTargetApp?.logicalID == app.logicalID {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(theme.accent, lineWidth: 2)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .anchorPreference(
      key: GuidedTourTargetBoundsPreferenceKey.self,
      value: .bounds
    ) { anchor in
      store.guidedMixerTourTargetApp?.logicalID == app.logicalID ? anchor : nil
    }
  }

  // MARK: Name and what is unusual about it

  private func identity(block: MixerRowBlock?) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Text(app.displayName)
          .font(.body)
          .foregroundStyle(isProminent ? Color.primary : Color.primary.opacity(0.8))
          .lineLimit(1)
          .help(app.displayName)
          .accessibilityLabel(app.isPinned ? "\(app.displayName), pinned" : app.displayName)
        if block == nil {
          RowActivityDot(app: app)
        }
      }
      if block == nil {
        RowDetailLine(app: app)
      }
    }
  }

  /// Playing apps read brighter than quiet ones. Increase Contrast keeps every
  /// row at full strength.
  private var isProminent: Bool { contrast == .increased || store.isLive(app) }

  // MARK: Controls

  @ViewBuilder
  private var volumeControls: some View {
    AppVolumeSlider(app: app, semantics: semantics(for: .volume))
      .frame(minWidth: 140, maxWidth: .infinity)

    Text("\(Int((app.desiredVolume * 100).rounded()))%")
      .font(.callout.monospacedDigit())
      .foregroundStyle(isProminent ? Color.primary.opacity(0.85) : Color.secondary)
      .lineLimit(1)
      .frame(width: 38, alignment: .trailing)
      .accessibilityHidden(true)

    muteButton

    // Always laid out and only faded in, so the slider never changes length
    // under the pointer and VoiceOver and keyboard can always reach them.
    HStack(spacing: 4) {
      equalizerButton
      boostMenu
    }
    .opacity(isHovering || isSelected || focusedTool != nil ? 1 : 0)
  }

  private var muteButton: some View {
    let semantics = semantics(for: .mute)
    return Button {
      if NSEvent.modifierFlags.contains(.option) {
        store.toggleSolo(for: app)
      } else {
        store.setMuted(!app.isMuted, for: app)
      }
    } label: {
      Label(
        semantics.label,
        systemImage: app.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
      )
      .labelStyle(.iconOnly)
      .foregroundStyle(
        app.isMuted ? Color.orange : isProminent ? Color.primary.opacity(0.85) : Color.secondary
      )
      .frame(width: 22, height: 22)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .wavesHoverHighlight()
    .help(muteHelp(semantics.help))
    .accessibilityLabel(semantics.label)
    .accessibilityValue(semantics.value ?? "")
    .accessibilityHint(semantics.hint)
    .accessibilitySortPriority(semantics.sortPriority)
    .sensoryFeedback(.selection, trigger: app.isMuted)
    .disabled(!semantics.isEnabled)
  }

  private func muteHelp(_ base: String) -> String {
    guard MixerRouteControlPolicy(app: app).allowsAudioControl else { return base }
    let sentence = base.hasSuffix(".") ? base : base + "."
    return store.soloAppID == app.logicalID
      ? "\(sentence) ⌥-click to bring the other apps back."
      : "\(sentence) ⌥-click to hear only \(app.displayName)."
  }

  private var equalizerButton: some View {
    let semantics = semantics(for: .equalizer)
    return Button {
      store.focusEqualizer(for: app)
    } label: {
      ToolSlot {
        Label(semantics.label, systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
      }
    }
    .buttonStyle(.plain)
    .focused($focusedTool, equals: .equalizer)
    .help(semantics.help)
    .accessibilityLabel(semantics.label)
    .accessibilityValue(semantics.value ?? "")
    .accessibilityHint(semantics.hint)
    .accessibilitySortPriority(semantics.sortPriority)
    .disabled(!semantics.isEnabled)
  }

  private var boostMenu: some View {
    let semantics = semantics(for: .boost)
    return Menu {
      BoostMenuItems(app: app)
    } label: {
      ToolSlot { Text("\(Int(app.volumeBoost))×").monospacedDigit() }
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .focused($focusedTool, equals: .boost)
    .help(semantics.help)
    .accessibilityLabel(semantics.label)
    .accessibilityValue(semantics.value ?? "")
    .accessibilityHint(semantics.hint)
    .accessibilitySortPriority(semantics.sortPriority)
    .disabled(!semantics.isEnabled)
  }

  // The same items as the row's context menu, for anyone who does not think to
  // right-click.
  private var moreMenu: some View {
    Menu {
      MixerRowContextMenuItems(app: app, opensMainWindow: false)
    } label: {
      Label(MixerRowAccessibility.moreActionsLabel(for: app), systemImage: "ellipsis")
        .labelStyle(.iconOnly)
        .foregroundStyle(.secondary)
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .wavesHoverHighlight()
    .help(MixerRowAccessibility.moreActionsHelp)
    .accessibilityLabel(MixerRowAccessibility.moreActionsLabel(for: app))
  }

  private var isExcluded: Bool { store.isExcluded(app) }

  private var accessibilityActions: [MixerRowAccessibilityAction] {
    var actions = MixerRowAccessibility.actions(
      app: app,
      isExcluded: isExcluded,
      onPin: { store.togglePinned(app) },
      onExclusionChange: { store.setExcluded($0, for: app) }
    )
    if !isExcluded, MixerRouteControlPolicy(app: app).allowsAudioControl {
      actions.append(
        MixerRowAccessibilityAction(
          name: store.soloAppID == app.logicalID ? "End solo" : "Hear only this app",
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
      isExcluded: isExcluded,
      isRecovering: store.isRecovering,
      equalizerIsEnabled: control == .equalizer && store.equalizerSettings(for: app).isEnabled
    )
  }
}

/// SwiftUI's List cannot turn off its selection drawing. The table keeps
/// selection and arrow keys; only the full-width band goes.
private struct TableSelectionRemover: NSViewRepresentable {
  final class Probe: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      removeSelectionDrawing()
    }

    func removeSelectionDrawing() {
      let table = sequence(first: superview, next: { $0?.superview })
        .lazy.compactMap { $0 as? NSTableView }.first
      if let table, table.selectionHighlightStyle != .none {
        table.selectionHighlightStyle = .none
      }
    }
  }

  func makeNSView(context _: Context) -> Probe { Probe() }

  func updateNSView(_ view: Probe, context _: Context) {
    view.removeSelectionDrawing()
  }
}

/// The fill behind the equalizer and boost controls.
private struct ToolSlot<Label: View>: View {
  @Environment(\.isEnabled) private var isEnabled
  @ViewBuilder let label: Label

  var body: some View {
    label
      .font(.callout.weight(.medium))
      .foregroundStyle(Color.primary.opacity(isEnabled ? 0.85 : 0.35))
      .frame(width: 28, height: 22)
      .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
      .contentShape(Rectangle())
  }
}

/// A dot while the app is playing, then a ring for the minute after it stops.
private struct RowActivityDot: View {
  @Environment(AppStore.self) private var store
  let app: AudioApp

  var body: some View {
    let color = Color(nsColor: AppColorStore.shared.color(for: app.bundleID))
    if store.isLive(app), !app.isMuted {
      Circle()
        .fill(color)
        .frame(width: 6, height: 6)
        .accessibilityLabel("Playing")
    } else if let stopped = store.lastAudibleDate(for: app) {
      TimelineView(.explicit([stopped, stopped.addingTimeInterval(RowDetailLine.recentWindow)])) {
        context in
        if context.date.timeIntervalSince(stopped) < RowDetailLine.recentWindow {
          Circle()
            .strokeBorder(color, lineWidth: 1.2)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
        }
      }
    }
  }
}

/// The one line under the name. Empty for an app that is simply running.
private struct RowDetailLine: View {
  /// How long "Played 8s ago" stays.
  static let recentWindow: TimeInterval = 60

  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  let app: AudioApp

  private enum OutputStyle { case name, symbol, hidden }

  var body: some View {
    HStack(spacing: 0) {
      // The column is fixed and a row can have more to say than fits in it:
      // the output's name shrinks to its symbol first, then tags give way.
      ViewThatFits(in: .horizontal) {
        line(output: .name, showsSound: true)
        line(output: .symbol, showsSound: true)
        line(output: .symbol, showsSound: false)
        line(output: .hidden, showsSound: false)
      }
      AdaptiveGainTag(appID: app.logicalID, appName: app.displayName)
    }
    .font(.subheadline)
    .lineLimit(1)
  }

  private func line(output: OutputStyle, showsSound: Bool) -> some View {
    HStack(spacing: 0) {
      // Spacing as padding, so an empty line takes no room before the gain tag.
      Group {
        status
        if app.targetDeviceUID != nil, output != .hidden {
          outputTag(style: output)
        }
        if app.routeHealthContext == .waveLinkBridge, output != .hidden {
          RowTag("Wave Link")
            .help(RouteHealthPresentation(app: app).help)
        }
        if showsSound, store.equalizerSettings(for: app).isEnabled {
          RowTag("EQ").fixedSize()
        }
        if showsSound, app.volumeBoost > 1 {
          RowTag("\(Int(app.volumeBoost))×").fixedSize()
        }
      }
      .padding(.trailing, 5)
    }
  }

  private func outputTag(style: OutputStyle) -> some View {
    let device = store.targetDevice(for: app)
    let name = device?.name ?? "Custom output"
    let tag =
      style == .name
      ? RowTag(name) : RowTag(symbol: device?.menuBarSymbolName ?? "hifispeaker")
    return
      tag
      .help("Plays to \(name)")
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Plays to \(name)")
  }

  @ViewBuilder
  private var status: some View {
    if store.isConnecting(app) {
      HStack(spacing: 4) {
        Image(systemName: "arrow.triangle.2.circlepath")
          .imageScale(.small)
          .foregroundStyle(theme.accent)
          .accessibilityHidden(true)
        Text("Connecting").foregroundStyle(.secondary)
      }
    } else if app.isMuted {
      Text(mutedReason)
        .foregroundStyle(warningText)
        .fixedSize()
    } else if store.soloAppID == app.logicalID {
      linkButton("End solo", systemImage: "ear") { store.endSolo() }
        .help("Bring back the apps solo muted")
    } else if app.routingState == .error {
      Text("Couldn't connect")
        .foregroundStyle(warningText)
    } else if store.microphoneCall.isActive, store.microphoneCall.appIDs.contains(app.logicalID) {
      Text("In a call").foregroundStyle(.secondary)
    } else if let previous = store.volumeUndoTarget(for: app) {
      linkButton(
        "Back to \(Int((previous * 100).rounded()))%", systemImage: "arrow.uturn.backward"
      ) { store.undoVolumeChange(for: app) }
    } else if let stopped = store.lastAudibleDate(for: app) {
      TimelineView(
        .explicit((1...Int(Self.recentWindow)).map { stopped.addingTimeInterval(Double($0)) })
      ) { context in
        let seconds = max(1, Int(context.date.timeIntervalSince(stopped)))
        if TimeInterval(seconds) < Self.recentWindow {
          Text("Played \(seconds)s ago")
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  /// Orange that stays readable as small text on a light window.
  private var warningText: Color {
    theme.colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.31, blue: 0)
  }

  private var mutedReason: String {
    if app.muteSource == .autoConferencing { return "Muted for call" }
    if store.isSoloMuted(app) { return "Muted by solo" }
    return "Muted"
  }

  private func linkButton(
    _ title: String, systemImage: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 3) {
        Image(systemName: systemImage).imageScale(.small)
        Text(title).monospacedDigit()
      }
      .foregroundStyle(theme.accent)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize()
  }
}

/// Something about this app that differs from normal.
private struct RowTag: View {
  @Environment(\.wavesTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  let text: Text

  init(_ text: String) { self.text = Text(text) }

  init(symbol: String) { text = Text(Image(systemName: symbol)) }

  var body: some View {
    text
      .font(.caption2.weight(.medium))
      .foregroundStyle(theme.accent)
      .lineLimit(1)
      .padding(.horizontal, 5)
      .padding(.vertical, 1)
      .background(theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
      .overlay {
        if contrast == .increased {
          RoundedRectangle(cornerRadius: 4).strokeBorder(theme.accent, lineWidth: 1)
        }
      }
  }
}

/// A sentence where the slider would be, with the one thing that fixes it.
private struct BlockedRowContent: View {
  @Environment(AppStore.self) private var store
  let app: AudioApp
  let block: MixerRowBlock

  var body: some View {
    HStack(spacing: 10) {
      if block == .reconnecting {
        Image(systemName: "arrow.triangle.2.circlepath")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      Text(block.sentence(for: app))
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .help(MixerRouteControlPolicy(app: app).controlHint)
      Spacer(minLength: 0)
      remedy
        .controlSize(.small)
        .fixedSize()
    }
  }

  @ViewBuilder
  private var remedy: some View {
    switch block {
    case .excluded:
      Button("Manage with Waves") { store.setExcluded(false, for: app) }
    case .outputMissing:
      Menu("Choose Output") {
        OutputDeviceMenuItems(app: app)
      }
      .accessibilityLabel("Choose output for \(app.displayName)")
    case .recoveryStopped:
      RouteRecoveryButton(app: app, compact: false)
    case .noAudio:
      Button("Exclude") { store.setExcluded(true, for: app) }
        .accessibilityLabel("Exclude \(app.displayName) from Waves")
    case .heldSilent, .routedByWaveLink, .waveLinkMix, .reconnecting:
      EmptyView()
    }
  }
}

private struct BoostMenuItems: View {
  @Environment(AppStore.self) private var store
  let app: AudioApp

  var body: some View {
    ForEach([1, 2, 3, 4] as [Float], id: \.self) { boost in
      Button {
        store.setVolumeBoost(boost, for: app)
      } label: {
        if boost == app.volumeBoost {
          Label("\(Int(boost))x", systemImage: "checkmark")
        } else {
          Text("\(Int(boost))x")
        }
      }
    }
  }
}

private struct OutputDeviceMenuItems: View {
  @Environment(AppStore.self) private var store
  let app: AudioApp

  var body: some View {
    Button {
      store.setOutputDevice(nil, for: app)
    } label: {
      if app.targetDeviceUID == nil {
        Label("System Default", systemImage: "checkmark")
      } else {
        Text("System Default")
      }
    }

    Divider()
    if store.availableDevices.isEmpty {
      Text("No output devices found")
    } else {
      ForEach(store.availableDevices) { device in
        Button {
          store.setOutputDevice(device, for: app)
        } label: {
          if app.targetDeviceUID == device.id {
            Label(device.name, systemImage: "checkmark")
          } else {
            Text(device.name)
          }
        }
      }
    }
  }
}

/// The volume slider shared by the main-window and menu-bar rows. The thumb
/// follows `VolumeTaper`; everything it reports and stores stays linear.
struct TaperedVolumeSlider: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  let app: AudioApp
  let semantics: MixerControlAccessibilitySemantics

  var body: some View {
    Slider(
      value: Self.thumbPosition(for: app, in: store),
      in: 0...1,
      onEditingChanged: { isEditing in
        if !isEditing {
          store.commitDesiredVolume(for: app)
        }
      }
    )
    .controlSize(.small)
    .tint(theme.accent)
    .help(semantics.help)
    .accessibilityLabel(semantics.label)
    .accessibilityValue(semantics.value ?? "")
    .accessibilityHint(semantics.hint)
    .accessibilitySortPriority(semantics.sortPriority)
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: adjust(increasing: true)
      case .decrement: adjust(increasing: false)
      @unknown default: break
      }
    }
    .disabled(!semantics.isEnabled)
  }

  /// The slider's value is the thumb position; writes store the tapered volume.
  static func thumbPosition(for app: AudioApp, in store: AppStore) -> Binding<Double> {
    Binding(
      get: { VolumeTaper.position(forVolume: app.desiredVolume) },
      set: { position in
        guard let volume = VolumeTaper.volume(forPosition: position) else { return }
        store.setDesiredVolume(volume, for: app)
      }
    )
  }

  private func adjust(increasing: Bool) {
    guard MixerRouteControlPolicy(app: app).allowsAudioControl else { return }
    store.setDesiredVolume(VolumeTaper.steppedVolume(from: app.desiredVolume, increasing: increasing), for: app)
    store.commitDesiredVolume(for: app)
  }
}

/// The Equalizer / Pin / Output Device / Exclude actions shared by both row densities, so
/// the menu-bar's compact row never silently falls behind the main window's
/// full row in capability — a menu-bar-first user can route an app to a
/// different output device or exclude it without opening the main window.
struct MixerRowContextMenuItems: View {
  @Environment(AppStore.self) private var store
  @Environment(\.openWindow) private var openWindow
  let app: AudioApp
  let opensMainWindow: Bool

  private var isExcluded: Bool { store.isExcluded(app) }
  private var routePolicy: MixerRouteControlPolicy { MixerRouteControlPolicy(app: app) }

  /// Shows the current chord when there is one, so the menu doubles as the
  /// answer to "did I already give this app a shortcut?".
  private var muteShortcutTitle: String {
    guard let binding = store.preferences.hotkeys.binding(for: .muteApp(app.logicalID)) else {
      return opensMainWindow ? "Set Mute Shortcut in Waves…" : "Assign Mute Shortcut…"
    }
    return opensMainWindow
      ? "Mute Shortcut in Waves: \(binding.displayString)…"
      : "Mute Shortcut: \(binding.displayString)…"
  }

  var body: some View {
    Button(app.isPinned ? "Unpin" : "Pin") {
      store.togglePinned(app)
    }

    if !isExcluded, routePolicy.allowsAudioControl {
      Button(store.soloAppID == app.logicalID ? "End Solo" : "Hear Only This App") {
        store.toggleSolo(for: app)
      }
    }

    if !isExcluded, routePolicy.allowsDSPControl {
      Menu("Boost") {
        BoostMenuItems(app: app)
      }

      Button(opensMainWindow ? "Open Equalizer in Waves…" : "Equalizer") {
        store.focusEqualizer(for: app, source: opensMainWindow ? .running : nil)
        if opensMainWindow {
          openWindow(id: AppSceneID.mainWindow)
          NSApp.activate(ignoringOtherApps: true)
        }
      }

      Menu(MixerRowAccessibility.outputDeviceMenuLabel) {
        OutputDeviceMenuItems(app: app)
      }
      .onAppear {
        store.refreshOutputDevices()
      }
    }

    if !isExcluded, store.hasSavedLevelForCurrentOutput(app) {
      Button("Forget Saved Level for This Output") {
        store.forgetSavedLevelForCurrentOutput(app)
      }
    }

    if !isExcluded, routePolicy.allowsAudioControl {
      Button(muteShortcutTitle) {
        store.requestMuteShortcutAssignment(for: app)
        if opensMainWindow {
          openWindow(id: AppSceneID.mainWindow)
          NSApp.activate(ignoringOtherApps: true)
        }
      }
    }

    if routePolicy.offersRecovery {
      Divider()
      Button {
        store.recoverRoutes()
      } label: {
        Label(MixerRowAccessibility.recoveryVisibleLabel, systemImage: "arrow.clockwise")
      }
      .disabled(store.isRecovering)
      .help(MixerRowAccessibility.recoveryHelp)
    }

    Divider()

    Button(isExcluded ? "Manage with Waves" : "Exclude from Waves") {
      store.setExcluded(!isExcluded, for: app)
    }
  }
}

private struct RecoveryButtonStyle: ViewModifier {
  let compact: Bool

  func body(content: Content) -> some View {
    if compact {
      content.buttonStyle(.borderless)
    } else {
      content.buttonStyle(.bordered)
    }
  }
}

struct RouteRecoveryButton: View {
  @Environment(AppStore.self) private var store
  let app: AudioApp
  let compact: Bool

  var body: some View {
    let semantics = MixerRowAccessibility.semantics(
      for: .recovery,
      app: app,
      isExcluded: false,
      isRecovering: store.isRecovering
    )
    Button {
      triggerRecovery()
    } label: {
      if compact {
        Image(systemName: "arrow.clockwise")
          .frame(width: 18, height: 18)
      } else {
        Text(MixerRowAccessibility.recoveryVisibleLabel)
      }
    }
    .modifier(RecoveryButtonStyle(compact: compact))
    .controlSize(.small)
    .disabled(!semantics.isEnabled)
    .help(semantics.help)
    .accessibilityLabel(semantics.label)
    .accessibilityHint(semantics.hint)
    .accessibilitySortPriority(semantics.sortPriority)
    .focusable()
    .onKeyPress(.space) { handleKeyboardRecovery() }
    .onKeyPress(.return) { handleKeyboardRecovery() }
  }

  private func triggerRecovery() {
    guard
      MixerRowAccessibility.semantics(
        for: .recovery,
        app: app,
        isExcluded: false,
        isRecovering: store.isRecovering
      ).isEnabled
    else { return }
    store.recoverRoutes()
  }

  private func handleKeyboardRecovery() -> KeyPress.Result {
    guard
      MixerRowAccessibility.semantics(
        for: .recovery,
        app: app,
        isExcluded: false,
        isRecovering: store.isRecovering
      ).isEnabled
    else { return .ignored }
    store.recoverRoutes()
    return .handled
  }
}

private extension RouteHealthPresentation.Tone {
  func indicatorColor(accent: Color) -> Color {
    switch self {
    case .active: accent
    case .success: WavesDesign.success
    case .neutral: .secondary
    case .warning: WavesDesign.warning
    case .error: WavesDesign.error
    }
  }
}

struct RoutingStateDot: View {
  @Environment(\.wavesTheme) private var theme
  let app: AudioApp

  var body: some View {
    Image(systemName: presentation.symbolName)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(color)
      .frame(width: 12, height: 12)
      .help(Text(presentation.help))
      .accessibilityLabel(Text(presentation.accessibilityLabel))
      .accessibilityValue(Text(presentation.accessibilityValue))
      .accessibilityHint(Text(presentation.help))
  }

  private var presentation: RouteHealthPresentation { RouteHealthPresentation(app: app) }
  private var color: Color { presentation.tone.indicatorColor(accent: theme.accent) }
}

struct AppIconView: View {
  let app: AudioApp
  var size: CGFloat = 28

  var body: some View {
    Group {
      if let icon = AppIconCache.icon(for: app) {
        Image(nsImage: icon)
          .resizable()
          .scaledToFit()
          .frame(width: size, height: size)
          .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
      } else {
        Image(systemName: app.iconName ?? "app")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(width: size, height: size)
          .background(.tertiary.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      }
    }
    // The app name is already shown as text beside the icon, so the icon is
    // decorative for VoiceOver.
    .accessibilityHidden(true)
  }
}

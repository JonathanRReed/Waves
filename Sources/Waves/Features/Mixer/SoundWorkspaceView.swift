import SwiftUI
import WavesAudioCore

/// Which stream the equalizer is editing: the shared managed-audio curve, or
/// one app's own curve.
private enum EqualizerScope: Hashable {
  case managedAudio
  case app(String)
}

struct SoundWorkspaceView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  @State private var pendingStrategy: AdaptiveStrategy?
  @State private var eqScope: EqualizerScope = .managedAudio

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 36) {
        equalizerSection
        adaptiveMixSection
      }
      .frame(maxWidth: 720, alignment: .leading)
      .padding(24)
      .frame(maxWidth: .infinity, alignment: .top)
    }
    .background(Color(nsColor: .textBackgroundColor))
    .onAppear { consumeEqualizerFocusRequestIfAny() }
    .onChange(of: store.equalizerFocusToken) { _, _ in
      consumeEqualizerFocusRequestIfAny()
    }
    .onChange(of: store.visibleApps.map(\.logicalID)) { _, _ in
      dropScopeIfSelectedAppIsGone()
    }
    .onChange(of: store.preferences.excludedAppIDs) { _, _ in
      // Excluding the selected app does not change which apps are visible, so
      // the observer above never fires for it.
      dropScopeIfSelectedAppIsGone()
    }
    .confirmationDialog(
      "Apply \(pendingStrategy?.displayName ?? "this strategy")?",
      isPresented: Binding(
        get: { pendingStrategy != nil },
        set: { if !$0 { pendingStrategy = nil } }
      ),
      titleVisibility: .visible,
      presenting: pendingStrategy
    ) { strategy in
      Button("Apply \(strategy.displayName)") {
        store.applyAdaptiveStrategy(strategy)
        pendingStrategy = nil
      }
      Button("Cancel", role: .cancel) { pendingStrategy = nil }
    } message: { _ in
      Text("This replaces the priority of every app in the mixer. Content types, volumes and equalizers stay.")
    }
  }

  /// An EQ button anywhere in the app lands here with the app preselected.
  private func consumeEqualizerFocusRequestIfAny() {
    guard let request = store.consumeEqualizerFocusRequest() else { return }
    eqScope = .app(request.appID)
  }

  // MARK: - Equalizer

  private var equalizerSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      sectionSwitch(
        "Equalizer",
        isOn: Binding(get: { scopeSettings.isEnabled }, set: { setScopeEnabled($0) })
      )
      .accessibilityLabel("Equalizer for \(scopeApp?.displayName ?? "all managed audio")")

      scopePicker
        // Puts the first chip's icon on the section's leading edge.
        .padding(.leading, -EqualizerScopeChip.inset)

      if let app = scopeApp, scopeSettings.isEnabled, app.routingState != .managed {
        SettingsNote("Saved. It applies when Waves takes control of \(app.displayName)’s audio.")
      }

      Divider()

      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) {
          bandsPicker
          presetPicker
          Spacer(minLength: 0)
          resetButton
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 16) {
            bandsPicker
            presetPicker
          }
          resetButton
        }
      }

      VStack(spacing: 0) {
        ForEach(Array(scopeBands.enumerated()), id: \.element.id) { index, band in
          Divider()
          EqualizerBandRow(
            band: band,
            gainDB: scopeGain(at: index),
            tint: scopeTint,
            onChange: { setScopeGain($0, at: index) }
          )
        }
        Divider()
      }

      // Always laid out, so dragging a band never moves what is below it.
      SettingsNote(equalizerFootnote.isEmpty ? " " : equalizerFootnote)
        .accessibilityHidden(equalizerFootnote.isEmpty)
    }
    .disabled(!store.isAudioRunning || scopeIsUnavailable)
  }

  private var bandsPicker: some View {
    Picker(
      "Bands",
      selection: Binding(get: { scopeSettings.mode }, set: { setScopeMode($0) })
    ) {
      ForEach(EqualizerMode.allCases, id: \.self) { mode in
        Text(mode.displayName).tag(mode)
      }
    }
    .pickerStyle(.segmented)
    .fixedSize()
  }

  private var presetPicker: some View {
    Picker(
      "Preset",
      selection: Binding(
        get: { scopeSettings.selectedPreset },
        set: { preset in
          guard preset != .custom else { return }
          applyScopePreset(preset)
        }
      )
    ) {
      ForEach(EqualizerPreset.selectablePresets, id: \.self) { preset in
        Text(preset.displayName).tag(preset)
      }
      if scopeSettings.selectedPreset == .custom {
        Text(EqualizerPreset.custom.displayName).tag(EqualizerPreset.custom)
      }
    }
    .fixedSize()
  }

  private var resetButton: some View {
    Button("Reset to Flat") { resetScope() }
      .disabled(scopeSettings.selectedPreset == .flat)
  }

  /// One chip per stream: the shared curve first, then every app that can carry
  /// its own. They wrap, so no stream is hidden off the edge.
  private var scopePicker: some View {
    WrappingLayout(spacing: 4) {
      EqualizerScopeChip(
        title: "All Managed Audio",
        isSelected: eqScope == .managedAudio,
        isOn: store.preferences.managedAudioEqualizer.isEnabled
      ) {
        eqScope = .managedAudio
      }

      ForEach(equalizerApps) { app in
        EqualizerScopeChip(
          title: app.displayName,
          app: app,
          isSelected: eqScope == .app(app.logicalID),
          isOn: store.equalizerSettings(for: app).isEnabled
        ) {
          eqScope = .app(app.logicalID)
        }
      }
    }
  }

  // MARK: Scope

  private var scopeApp: AudioApp? {
    guard case .app(let id) = eqScope else { return nil }
    return resolvedApp(for: id)
  }

  private var scopeTint: Color {
    guard let app = scopeApp else { return theme.accent }
    return Color(nsColor: AppColorStore.shared.color(for: app.bundleID))
  }

  private func dropScopeIfSelectedAppIsGone() {
    if case .app(let id) = eqScope, resolvedApp(for: id) == nil {
      eqScope = .managedAudio
    }
  }

  /// Excluded apps are not editable: Waves would never apply the curve.
  private func resolvedApp(for id: String) -> AudioApp? {
    equalizerApps.first { $0.logicalID == id }
  }

  private var equalizerApps: [AudioApp] {
    store.visibleApps.filter { !store.isExcluded($0) }
  }

  private var scopeSettings: EqualizerSettings {
    if let app = scopeApp {
      return store.equalizerSettings(for: app)
    }
    return store.preferences.managedAudioEqualizer.equalizerSettings
  }

  private var scopeIsUnavailable: Bool {
    if case .app(let id) = eqScope { return resolvedApp(for: id) == nil }
    return false
  }

  private var scopeBands: [EqualizerBandDefinition] {
    EqualizerBandCatalog.bands(for: scopeSettings.mode)
  }

  private func scopeGain(at index: Int) -> Float {
    let gains = scopeSettings.activeGainsDB
    return gains.indices.contains(index) ? gains[index] : 0
  }

  private var equalizerFootnote: String {
    let shared = store.preferences.managedAudioEqualizer
    var sentences: [String] = []
    if scopeApp != nil, shared.isEnabled {
      sentences.append("The All Managed Audio curve also applies.")
    }
    let headroomDB =
      scopeApp == nil
      ? shared.headroomCompensationDB
      : GlobalEqualizerSettings.combinedHeadroomCompensationDB(
        perApp: scopeSettings, managedAudio: shared)
    if headroomDB < 0 {
      sentences.append(
        "Level lowered \(String(format: "%.1f", -headroomDB)) dB to leave room for the boost.")
    }
    return sentences.joined(separator: " ")
  }

  private func setScopeEnabled(_ enabled: Bool) {
    if let app = scopeApp {
      store.setEqualizerEnabled(enabled, for: app)
    } else {
      store.setManagedAudioEqualizerEnabled(enabled)
    }
  }

  private func setScopeMode(_ mode: EqualizerMode) {
    if let app = scopeApp {
      store.setEqualizerMode(mode, for: app)
    } else {
      store.setManagedAudioEqualizerMode(mode)
    }
  }

  private func applyScopePreset(_ preset: EqualizerPreset) {
    if let app = scopeApp {
      store.applyEqualizerPreset(preset, for: app)
    } else {
      store.applyManagedAudioEqualizerPreset(preset)
    }
  }

  private func setScopeGain(_ gainDB: Float, at index: Int) {
    if let app = scopeApp {
      store.setEqualizerGain(gainDB, at: index, for: app)
    } else {
      store.setManagedAudioEqualizerGain(gainDB, at: index)
    }
  }

  private func resetScope() {
    if let app = scopeApp {
      store.resetEqualizer(for: app)
    } else {
      store.resetManagedAudioEqualizer()
    }
  }

  // MARK: - Adaptive Mix

  private var adaptiveMixSection: some View {
    let mode = store.preferences.adaptiveMixMode
    return VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        sectionSwitch(
          "Adaptive Mix",
          isOn: Binding(get: { mode != .off }, set: { store.setAdaptiveMixEnabled($0) })
        )
        SettingsNote("Changes app levels for you while they play. Your sliders stay where you set them.")
        if mode == .off, store.preferences.autoPauseMusicForConferencing,
          store.lastActiveAdaptiveMixMode.usesSpeechFocus
        {
          SettingsNote("Turning it on also turns off Mute media during calls.")
        }
      }

      if mode != .off {
        adaptiveControls(mode: mode)
      }
      appPriorities(mode: mode)
    }
    .disabled(!store.isAudioRunning)
  }

  private func adaptiveControls(mode: AdaptiveMixMode) -> some View {
    VStack(spacing: 0) {
      SettingsRow(title: "Mode", note: modeDetail(mode)) {
        Picker(
          "Mode",
          selection: Binding(get: { mode }, set: { store.setAdaptiveMixMode($0) })
        ) {
          ForEach(AdaptiveMixMode.allCases.filter { $0 != .off }, id: \.self) { mode in
            Text(mode.displayName).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
      }

      // Priorities only turn apps down under Speech Focus.
      if mode.usesSpeechFocus {
        SettingsRow(title: "Strategy", note: strategyDetail) {
          Picker(
            "Strategy",
            selection: Binding(
              get: { store.preferences.adaptiveStrategy },
              set: { strategy in
                if strategy == .custom || store.preferences.adaptiveAppPolicies.isEmpty {
                  store.applyAdaptiveStrategy(strategy)
                } else {
                  pendingStrategy = strategy
                }
              }
            )
          ) {
            ForEach(AdaptiveStrategy.allCases, id: \.self) { strategy in
              Text(strategy.displayName).tag(strategy)
            }
          }
          .labelsHidden()
          .fixedSize()
        }

        SettingsRow(title: "Sidechain Focus", note: focusModeDetail) {
          Picker(
            "Sidechain Focus",
            selection: Binding(
              get: { store.preferences.adaptiveFocusMode },
              set: { store.setAdaptiveFocusMode($0) }
            )
          ) {
            ForEach(AdaptiveFocusMode.allCases, id: \.self) { mode in
              Text(mode.displayName).tag(mode)
            }
          }
          .labelsHidden()
          .fixedSize()
        }
      }
    }
  }

  private func appPriorities(mode: AdaptiveMixMode) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if policyApps.isEmpty {
        Divider()
        SettingsNote("No apps are playing. They appear here when they do.")
          .padding(.vertical, 9)
      } else {
        HStack(spacing: 12) {
          Text("App")
            .frame(maxWidth: .infinity, alignment: .leading)
          Text("Content")
            .frame(width: AppPolicyRow.contentWidth, alignment: .leading)
          Text("Priority")
            .frame(width: AppPolicyRow.priorityWidth, alignment: .leading)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.top, 8)
        .padding(.bottom, 6)

        ForEach(policyApps) { app in
          Divider()
          AppPolicyRow(app: app)
        }
        Divider()

        if mode.usesSpeechFocus {
          SettingsNote("Lecture and meeting apps count only while someone is speaking.")
            .padding(.top, 8)
        }
      }
    }
  }

  private var policyApps: [AudioApp] {
    store.visibleApps.filter { app in
      app.routingState == .managed || app.routingState == .live || app.isActive
    }
  }

  private func modeDetail(_ mode: AdaptiveMixMode) -> String {
    switch mode {
    case .off: ""
    case .speechFocus: "Turns apps down while a higher priority app plays."
    case .loudnessBalance: "Evens out loud and quiet apps."
    case .both: "Turns lower priorities down and evens out loudness."
    }
  }

  private var strategyDetail: String {
    switch store.preferences.adaptiveStrategy {
    case .lectureFocus: "Lectures and meetings in front, music behind."
    case .mediaFirst: "Music and video in front, meetings behind."
    case .balanced: "Every app at Normal priority."
    case .custom: "You set each priority below."
    }
  }

  private var focusModeDetail: String {
    switch store.preferences.adaptiveFocusMode {
    case .assignedPriorities: "Only the priorities below count."
    case .followFrontApp: "The app you’re using counts as Foreground."
    case .smartHybrid: "The app you’re using moves up one priority."
    }
  }

  // MARK: - Pieces

  /// The section title is the switch's own label, beside it, so it is plain
  /// what the switch turns on.
  private func sectionSwitch(_ title: String, isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      Text(title).font(.title3.weight(.semibold))
    }
    .toggleStyle(.switch)
    .controlSize(.small)
  }
}

private struct EqualizerScopeChip: View {
  @Environment(\.wavesTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  static let inset: CGFloat = 10
  let title: String
  var app: AudioApp? = nil
  let isSelected: Bool
  /// Marks streams whose equalizer is on, without having to visit each one.
  let isOn: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let app {
          AppIconView(app: app, size: 16)
        } else {
          Image(systemName: "waveform")
            .foregroundStyle(theme.accent)
            .frame(width: 16, height: 16)
        }
        Text(title)
          .lineLimit(1)
        if isOn {
          Circle()
            .fill(theme.accent)
            .frame(width: 6, height: 6)
        }
      }
      .padding(.horizontal, Self.inset)
      .padding(.vertical, 5)
      .background(isSelected ? Color.primary.opacity(0.1) : Color.clear, in: Capsule(style: .circular))
      .overlay {
        if isSelected, contrast == .increased {
          Capsule(style: .circular).strokeBorder(theme.strongStroke)
        }
      }
      .contentShape(Capsule())
    }
    .buttonStyle(.wavesChip)
    .help(isOn ? "Equalizer on" : "Equalizer off")
    .accessibilityLabel("\(title) equalizer")
    .accessibilityValue(isOn ? "On" : "Off")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

/// Lays children left to right and starts a new line when the next one would
/// not fit.
private struct WrappingLayout: Layout {
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(in: proposal.width ?? .infinity, subviews: subviews)
    return CGSize(
      width: proposal.width ?? frames.map(\.maxX).max() ?? 0,
      height: frames.map(\.maxY).max() ?? 0
    )
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (subview, frame) in zip(subviews, frames(in: bounds.width, subviews: subviews)) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size)
      )
    }
  }

  private func frames(in width: CGFloat, subviews: Subviews) -> [CGRect] {
    var frames: [CGRect] = []
    var origin = CGPoint.zero
    var lineHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if origin.x > 0, origin.x + size.width > width {
        origin = CGPoint(x: 0, y: origin.y + lineHeight + spacing)
        lineHeight = 0
      }
      frames.append(CGRect(origin: origin, size: size))
      origin.x += size.width + spacing
      lineHeight = max(lineHeight, size.height)
    }
    return frames
  }
}

private struct AppPolicyRow: View {
  static let contentWidth: CGFloat = 150
  static let priorityWidth: CGFloat = 130

  @Environment(AppStore.self) private var store
  let app: AudioApp

  var body: some View {
    HStack(spacing: 12) {
      HStack(spacing: 10) {
        AppIconView(app: app, size: 22)
        VStack(alignment: .leading, spacing: 1) {
          Text(app.displayName)
            .lineLimit(1)
          if let reason {
            Text(reason)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Picker(
        "Content type for \(app.displayName)",
        selection: Binding(
          get: { policy.contentType },
          set: { store.setAdaptiveContentType($0, for: app) }
        )
      ) {
        ForEach(AdaptiveContentType.allCases, id: \.self) { type in
          Text(type.displayName).tag(type)
        }
      }
      .labelsHidden()
      .frame(width: Self.contentWidth, alignment: .leading)

      Picker(
        "Priority for \(app.displayName)",
        selection: Binding(
          get: { policy.priority },
          set: { store.setAdaptivePriority($0, for: app) }
        )
      ) {
        ForEach(AdaptivePriority.allCases, id: \.self) { priority in
          Text(priority.displayName).tag(priority)
        }
      }
      .labelsHidden()
      .frame(width: Self.priorityWidth, alignment: .leading)
    }
    .padding(.vertical, 8)
    .disabled(store.isExcluded(app))
  }

  private var policy: AdaptiveAppPolicy {
    store.adaptivePolicy(for: app)
  }

  /// Why Adaptive Mix is not adjusting this app. It only changes apps whose
  /// audio runs through Waves.
  private var reason: String? {
    if store.isExcluded(app) { return "Excluded from Waves" }
    return app.routingState == .managed ? nil : "Not controlled by Waves"
  }
}

struct EqualizerBandRow: View {
  let band: EqualizerBandDefinition
  let gainDB: Float
  let tint: Color
  let onChange: (Float) -> Void

  var body: some View {
    HStack(spacing: 12) {
      Text(band.label)
        .frame(width: 56, alignment: .leading)

      slider
        .tint(tint)
        .accessibilityLabel("\(band.label) gain")
        .accessibilityValue(formattedGain)
        // Without `step:` an adjustment would jump 2.5 dB.
        .accessibilityAdjustableAction { direction in
          let step: Float = direction == .increment ? 0.5 : -0.5
          onChange(
            min(max(gainDB + step, EqualizerSettings.minimumGainDB), EqualizerSettings.maximumGainDB))
        }

      Text(formattedGain)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(width: 64, alignment: .trailing)
    }
    .padding(.vertical, 7)
  }

  /// A band cuts or boosts, so where macOS can, the fill starts at 0 dB rather
  /// than reading as a level.
  @ViewBuilder
  private var slider: some View {
    // No `step:`, which makes macOS draw a tick for every half decibel.
    let gain = Binding(
      get: { Double(gainDB) },
      set: { onChange(Float(($0 * 2).rounded() / 2)) }
    )
    let range = Double(EqualizerSettings.minimumGainDB)...Double(EqualizerSettings.maximumGainDB)
    if #available(macOS 26.0, *) {
      // No label of its own, which would be read before the one set above.
      Slider(value: gain, in: range, neutralValue: 0) {
        EmptyView()
      }
    } else {
      Slider(value: gain, in: range)
    }
  }

  private var formattedGain: String {
    let prefix = gainDB > 0 ? "+" : ""
    return "\(prefix)\(String(format: "%.1f", gainDB)) dB"
  }
}

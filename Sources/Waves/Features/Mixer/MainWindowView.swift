import AppKit
import SwiftUI
import WavesAudioCore

struct MainWindowView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.openSettings) private var openSettings
  @Environment(\.wavesTheme) private var theme
  @State private var searchText = ""
  // Restored across launches so the user returns to the scope they left.
  @SceneStorage("waves.selectedScope") private var selection: MixerScope = .source(.running)
  @State private var editorContext: ProfileEditorContext?
  @State private var isSavingCurrentMix = false
  @State private var muteShortcutContext: MuteShortcutContext?

  var body: some View {
    ZStack(alignment: .top) {
      primarySurface

      AppToastStack()
        .padding(.top, 12)
        .frame(maxWidth: .infinity, alignment: .topTrailing)

      // `isLoading` is false on the warm-start path (beginAudioStartupIfNeeded
      // only sets it when the restored session was empty), so without the
      // warming-up term the early mixer would give no sign it is still coming up.
      if store.isWarmingUp
        || (store.isLoading && store.privacySetupPresentationState == .hidden)
      {
        Text(store.isWarmingUp ? "Starting audio" : "Refreshing")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityLabel(
            store.isWarmingUp ? "Starting audio, in progress" : "Refreshing, in progress"
          )
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.ultraThinMaterial, in: Capsule())
          .overlay(Capsule().strokeBorder(theme.accent.opacity(0.22)))
          .padding(.top, 12)
          .padding(.leading, 14)
          .frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }
    .pausesAnimationWhileWindowHidden()
    .background(WavesBackground())
    .overlayPreferenceValue(GuidedTourTargetBoundsPreferenceKey.self) { targetBounds in
      GeometryReader { proxy in
        onboardingEducationOverlay(
          targetFrame: targetBounds.map { proxy[$0] },
          containerSize: proxy.size
        )
      }
    }
    .sheet(item: $editorContext) { context in
      ProfileEditorSheet(context: context)
        .environment(store)
    }
    .sheet(isPresented: $isSavingCurrentMix) {
      SaveCurrentMixSheet()
        .environment(store)
    }
    .sheet(item: $muteShortcutContext) { context in
      MuteShortcutSheet(appID: context.id)
        .environment(store)
    }
    .onOpenURL { url in
      store.handleURLScheme(url)
    }
    .task {
      store.start()
    }
    .onAppear {
      // SwiftUI appearance is not proof that AppKit displayed a frame. The
      // signpost is named MainWindowViewAppeared; synchronized video remains
      // the authority for the qualifying first-frame measurement.
      LaunchPerformanceRecorder.active?.mark(.firstFrame)
      store.beginLiveLevels()
      validateSelection()
      // Covers the case where the menu bar's "N more in Waves" link had to
      // create this window from scratch (it was closed): the request was
      // already made before openWindow, so this fresh view's onChange below
      // never sees it change. If the window was already open and alive, this
      // is a no-op (onChange already consumed it).
      if let filter = store.consumeSourceFocusRequest() {
        selection = .source(filter)
      }
      handleEqualizerFocusRequest()
      // Same window-was-closed case as the source focus request above: the menu
      // bar raised this before `openWindow`, so this fresh view never sees the
      // token change.
      handleMuteShortcutRequest()
      handleSaveCurrentMixRequest()
    }
    .onChange(of: store.preferences.showRecentApps) { _, _ in
      validateSelection()
    }
    .onChange(of: store.profiles.map(\.id)) { _, _ in
      // The profile currently shown in the detail pane may have just been
      // deleted or renamed; fall back to Running if the selection no longer
      // resolves rather than stranding an empty, mislabeled pane.
      validateSelection()
    }
    .onChange(of: store.profileFocusToken) { _, _ in
      // Applying or selecting a profile (including re-applying the already-active
      // one from the menu bar) brings that group into focus in the main window.
      if let id = store.activeProfileID, store.profiles.contains(where: { $0.id == id }) {
        selection = .profile(id)
      }
    }
    .onChange(of: store.sourceFocusToken) { _, _ in
      // The menu bar's "N more in Waves" overflow link asked to show a specific
      // scope (Pinned/Live/Recent) right before opening this window — honor it,
      // so the window shows the apps the link promised instead of whatever
      // scope it happened to already be on. This fires when the window was
      // already open (see onAppear above for the window-was-closed case).
      if let filter = store.consumeSourceFocusRequest() {
        selection = .source(filter)
      }
    }
    .onChange(of: store.equalizerFocusToken) { _, _ in
      handleEqualizerFocusRequest()
    }
    .onChange(of: store.muteShortcutToken) { _, _ in
      handleMuteShortcutRequest()
    }
    .onChange(of: store.saveCurrentMixToken) { _, _ in
      handleSaveCurrentMixRequest()
    }
    .onDisappear { store.endLiveLevels() }
  }

  @ViewBuilder
  private var primarySurface: some View {
    switch store.onboardingLaunchDecision {
    case let .installationAdvisory(classification):
      InstallLocationAdvisoryView(
        classification: classification,
        openInFinder: {
          NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        },
        continueForNow: store.continueFromInstallationAdvisory
      )
    case let .requiredSetup(initialPhase):
      OnboardingView(
        initialPhase: initialPhase,
        onStartTour: store.startGuidedMixerTour,
        onCancel: requiredSetupCancelAction
      )
    case .mixer:
      mixerNavigation
    }
  }

  private var requiredSetupCancelAction: (() -> Void)? {
    guard store.requestedSetupReplay else { return nil }
    return { store.cancelRequiredSetupReplay() }
  }

  @ViewBuilder
  private func onboardingEducationOverlay(
    targetFrame: CGRect?,
    containerSize: CGSize
  ) -> some View {
    if case .mixer = store.onboardingLaunchDecision {
      if let presentation = store.guidedMixerTourPresentation {
        MixerTourOverlay(
          moment: presentation.moment,
          appName: presentation.appName,
          isTargetAvailable: presentation.isTargetAvailable,
          onBack: store.backGuidedMixerTour,
          onNext: store.advanceGuidedMixerTour,
          onOpenSettings: {
            store.requestSettingsPane(.mixer)
            openSettings()
          },
          onEnd: store.endGuidedMixerTour
        )
        .padding(24)
        .frame(
          maxWidth: .infinity,
          maxHeight: .infinity,
          alignment: GuidedTourOverlayPlacement.resolve(
            targetFrame: targetFrame,
            containerHeight: containerSize.height
          ).alignment
        )
      } else if case let .mixer(showWhatsNew, showTourTip) =
        store.onboardingLaunchDecision
      {
        if store.shouldShowWhatsNew || showWhatsNew {
          WhatsNewCard(
            onTakeTour: store.startGuidedMixerTour,
            onDismiss: store.dismissWhatsNew
          )
          .padding(24)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        } else if showTourTip {
          DeferredTourTip(
            onStart: store.startGuidedMixerTour,
            onDismiss: store.dismissGuidedTourTip
          )
          .padding(24)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
      }
    }
  }

  private var mixerNavigation: some View {
    NavigationSplitView {
      SidebarView(
        selection: $selection,
        onNewProfile: presentNewProfile,
        onSaveCurrentMix: { isSavingCurrentMix = true },
        onEditProfile: presentEditProfile
      )
      .navigationSplitViewColumnWidth(min: 190, ideal: 208, max: 280)
    } detail: {
      if selection == .sound {
        SoundWorkspaceView()
      } else {
        SourceListView(
          scope: selection,
          apps: filteredApps,
          searchText: searchText,
          onEditProfile: presentEditProfile,
          onClearSearch: { searchText = "" }
        )
      }
    }
    .navigationSplitViewStyle(.balanced)
    .searchable(text: $searchText, placement: .sidebar, prompt: "Filter apps")
    .toolbar { mixerToolbar }
    // During warm start the rows are real but the backend cannot act on them
    // yet. Dimming says so honestly; leaving them live would answer a reasonable
    // click with a "Finish setup" toast, which is both wrong and alarming.
    .disabled(store.isWarmingUp)
  }

  /// Carries its own name: the toolbar otherwise announces the symbol,
  /// "Waveform with a plus badge", whatever label the menu is given.
  private static let adaptiveMixIcon =
    NSImage(systemSymbolName: "waveform.badge.plus", accessibilityDescription: "Adaptive Mix")
    ?? NSImage()

  @ToolbarContentBuilder
  private var mixerToolbar: some ToolbarContent {
    // The output reads as the window's title, so it gets no button backing.
    if #available(macOS 26.0, *) {
      ToolbarItem(placement: .navigation) {
        OutputDeviceMenu()
      }
      .sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .navigation) {
        OutputDeviceMenu()
      }
    }

    // With the title hidden, only a spacer keeps the actions at the far end.
    ToolbarItem {
      Spacer()
    }

    ToolbarItemGroup(placement: .primaryAction) {
      // Appears only while there's a mix to go back to: after a profile with
      // saved levels is applied, one click returns every app to its
      // pre-profile volume, mute, and boost.
      if store.mixRestorePoint != nil {
        Button {
          store.resetMix()
        } label: {
          Label("Reset Mix", systemImage: "arrow.uturn.backward.circle")
        }
        .help(resetMixHelp)
        .accessibilityLabel("Reset mix")
        .accessibilityHint("Returns every app to the levels it had before the last profile.")
      }

      Menu {
        ForEach(AdaptiveMixMode.allCases, id: \.self) { mode in
          Button {
            store.setAdaptiveMixMode(mode)
          } label: {
            if store.preferences.adaptiveMixMode == mode {
              Label(mode.displayName, systemImage: "checkmark")
            } else {
              Text(mode.displayName)
            }
          }
        }
      } label: {
        Label {
          Text("Adaptive Mix")
        } icon: {
          Image(nsImage: Self.adaptiveMixIcon)
        }
        .labelStyle(.iconOnly)
        .foregroundStyle(theme.accentOrSecondary(store.preferences.adaptiveMixMode != .off))
      }
      .help("Adaptive Mix: \(store.preferences.adaptiveMixMode.displayName)")
      .accessibilityLabel("Adaptive Mix")
      .accessibilityValue(store.preferences.adaptiveMixMode.displayName)
    }
  }

  private var resetMixHelp: String {
    guard let restorePoint = store.mixRestorePoint else { return "Reset mix" }
    return "Put every app's levels back to how they were before \(restorePoint.profileName)."
  }

  /// Per-app EQ lives in the Sound workspace now (one EQ surface, no side
  /// panel), so an equalizer request just switches this window there — the
  /// workspace itself consumes the request to select the right app.
  private func handleEqualizerFocusRequest() {
    guard store.equalizerFocusRequest != nil else { return }
    selection = .sound
  }

  private func handleMuteShortcutRequest() {
    guard let appID = store.consumeMuteShortcutRequest() else { return }
    muteShortcutContext = MuteShortcutContext(id: appID)
  }

  private func handleSaveCurrentMixRequest() {
    guard store.consumeSaveCurrentMixRequest() else { return }
    isSavingCurrentMix = true
  }

  /// A persisted scope can become invalid: a `.recent` source after the user
  /// turned recent apps off, or a profile that was since deleted. Fall back to
  /// Running whenever the restored/current scope no longer resolves.
  private func validateSelection() {
    switch selection {
    case .source(.recent) where !store.preferences.showRecentApps:
      selection = .source(.running)
    case .profile(let id) where !store.profiles.contains(where: { $0.id == id }):
      selection = .source(.running)
    default:
      break
    }
  }

  private func presentNewProfile() {
    // Seed a new profile with whatever is currently playing — the most common
    // starting set — and default to capturing the current mix.
    editorContext = ProfileEditorContext(
      profile: nil,
      preselectedAppIDs: store.liveApps.map(\.logicalID)
    )
  }

  private func presentEditProfile(_ profile: Profile) {
    editorContext = ProfileEditorContext(profile: profile, preselectedAppIDs: profile.appIDs)
  }

  private var scopedApps: [AudioApp] {
    switch selection {
    case .sound:
      return []
    case .source(.running):
      return store.visibleApps
    case .source(.pinned):
      return store.pinnedApps
    case .source(.frontmost):
      return store.liveApps
    case .source(.recent):
      return store.recentApps
    case .profile(let id):
      guard let profile = store.profiles.first(where: { $0.id == id }) else { return [] }
      return store.apps(in: profile)
    }
  }

  private var filteredApps: [AudioApp] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return scopedApps }

    // Limit search query length to prevent performance issues
    let maxSearchLength = 100
    let boundedQuery = String(query.prefix(maxSearchLength))

    // When searching, look across ALL visible apps rather than just the selected
    // scope, so a query never silently hides a matching app that happens to live
    // in another section.
    return store.visibleApps.filter { app in
      app.displayName.localizedCaseInsensitiveContains(boundedQuery)
        || app.category.displayName.localizedCaseInsensitiveContains(boundedQuery)
    }
  }
}

// MARK: - Scope

/// What the main window is currently showing: one of the built-in sources, or a
/// user profile (an app group). Persisted via `@SceneStorage` as a string.
enum MixerScope: Hashable, RawRepresentable {
  case sound
  case source(SourceFilter)
  case profile(UUID)

  var rawValue: String {
    switch self {
    case .sound:
      return "sound"
    case .source(let filter):
      return "source:\(filter.rawValue)"
    case .profile(let id):
      return "profile:\(id.uuidString)"
    }
  }

  init?(rawValue: String) {
    if rawValue == "sound" {
      self = .sound
    } else if rawValue.hasPrefix("source:"),
      let filter = SourceFilter(rawValue: String(rawValue.dropFirst("source:".count)))
    {
      self = .source(filter)
    } else if rawValue.hasPrefix("profile:"),
      let id = UUID(uuidString: String(rawValue.dropFirst("profile:".count)))
    {
      self = .profile(id)
    } else {
      return nil
    }
  }
}

enum SourceFilter: String, CaseIterable, Identifiable {
  case running
  case pinned
  case frontmost
  case recent

  var id: Self { self }

  var title: String {
    switch self {
    case .running: "Running"
    case .pinned: "Pinned"
    case .frontmost: "Playing"
    case .recent: "Recent"
    }
  }

  /// Reads from one precomputed snapshot rather than re-deriving (and
  /// re-sorting) the app list per row. See `AppStore.SourceCounts`.
  func count(in counts: AppStore.SourceCounts) -> Int {
    switch self {
    case .running: counts.running
    case .pinned: counts.pinned
    case .frontmost: counts.live
    case .recent: counts.recent
    }
  }

  var systemImage: String {
    switch self {
    case .running: "square.stack"
    case .pinned: "pin"
    case .frontmost: "waveform"
    case .recent: "clock"
    }
  }

  var emptyTitle: String {
    switch self {
    case .running: "No Running Apps"
    case .pinned: "No Pinned Apps"
    case .frontmost: "Nothing Playing"
    case .recent: "No Recent Apps"
    }
  }

  /// Takes the caller's already-trimmed `isSearching` rather than raw text, so
  /// the title, this message, and the Clear Search button cannot disagree about
  /// whether a whitespace-only query counts as a search.
  func emptyMessage(isSearching: Bool) -> String {
    if isSearching {
      return "Try a different search term."
    }
    switch self {
    case .running:
      return "Waves hasn't found any running apps yet."
    case .pinned:
      return "Pin apps from the list to keep them here and at the top of the menu bar."
    case .frontmost:
      return "Start playback in an app and it shows up here."
    case .recent:
      return "Apps appear here when they're not actively playing audio."
    }
  }
}

private struct SidebarView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  @Binding var selection: MixerScope
  let onNewProfile: () -> Void
  let onSaveCurrentMix: () -> Void
  let onEditProfile: (Profile) -> Void
  // Deleting a profile discards a hand-tuned captured mix with no undo, so the
  // context menu's Delete asks first instead of firing on a single misclick.
  @State private var profilePendingDeletion: Profile?

  var body: some View {
    List(selection: $selection) {
      // One evaluation feeds every row's count instead of each row re-deriving
      // the sorted app list for itself.
      let counts = store.sourceCounts
      ForEach(availableFilters) { filter in
        SidebarLabel(title: filter.title, systemImage: filter.systemImage)
          .badge(filter.count(in: counts))
          .tag(MixerScope.source(filter))
      }
      SidebarLabel(title: "Sound", systemImage: "slider.vertical.3")
        .help("Equalizer and Adaptive Mix")
        .tag(MixerScope.sound)

      Section {
        if store.profiles.isEmpty {
          Button(action: onSaveCurrentMix) {
            Label(SaveCurrentMixSheet.title + "…", systemImage: "square.and.arrow.down.on.square")
              .font(.caption)
          }
          .buttonStyle(.plain)
          .foregroundStyle(theme.accent)
          .help("Save the apps you've adjusted as a new profile (⇧⌘S)")
          .accessibilityHint("Saves the apps you've adjusted as a new profile.")
        }
        ForEach(store.profiles) { profile in
          ProfileSidebarRow(profile: profile)
            .tag(MixerScope.profile(profile.id))
            .contextMenu {
              if profile.carriesLevels {
                Button("Apply Levels") { store.applyProfile(profile) }
                if store.preferences.defaultProfileID == profile.id {
                  Button("Don't Apply at Startup") { store.setDefaultProfile(nil) }
                } else {
                  Button("Apply at Startup") { store.setDefaultProfile(profile) }
                }
              }
              Button("Edit Profile…") { onEditProfile(profile) }
              Button("Export…") { store.exportProfile(profile) }
              Divider()
              Button("Delete Profile…", role: .destructive) {
                profilePendingDeletion = profile
              }
            }
        }
      } header: {
        HStack {
          Text("Profiles")
          Spacer()
          Button(action: onNewProfile) {
            Label("New profile", systemImage: "plus")
              .labelStyle(.iconOnly)
              .font(.caption.weight(.semibold))
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .help("New Profile (⌘N)")
          .accessibilityLabel("New profile")
          .keyboardShortcut("n", modifiers: [.command])

          Button(action: onSaveCurrentMix) {
            Label("Save current mix", systemImage: "square.and.arrow.down.on.square")
              .labelStyle(.iconOnly)
              .font(.caption.weight(.semibold))
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .help("Save Current Mix (⇧⌘S)")
          .accessibilityLabel("Save current mix")
          .accessibilityHint("Saves the apps you've adjusted as a new profile.")
          .keyboardShortcut("s", modifiers: [.command, .shift])
        }
        .padding(.trailing, 6)
      }
    }
    .listStyle(.sidebar)
    .navigationTitle("Waves")
    .confirmationDialog(
      "Delete “\(profilePendingDeletion?.name ?? "")”?",
      isPresented: Binding(
        get: { profilePendingDeletion != nil },
        set: { if !$0 { profilePendingDeletion = nil } }
      ),
      titleVisibility: .visible,
      presenting: profilePendingDeletion
    ) { profile in
      Button("Delete Profile", role: .destructive) {
        if let index = store.profiles.firstIndex(where: { $0.id == profile.id }) {
          store.deleteProfiles(at: IndexSet(integer: index))
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { profile in
      Text("This removes \(profile.name)\(profile.carriesLevels ? " and its saved levels" : "") from your profiles. This can't be undone.")
    }
  }

  /// Mirrors the menu bar: the Recent scope is only offered when the user has
  /// opted into recent apps, so the sidebar never shows a permanently-empty,
  /// non-selectable Recent row.
  private var availableFilters: [SourceFilter] {
    SourceFilter.allCases.filter { filter in
      filter != .recent || store.preferences.showRecentApps
    }
  }
}

private struct SidebarLabel: View {
  let title: String
  let systemImage: String

  var body: some View {
    Label {
      Text(title).lineLimit(1)
    } icon: {
      SidebarIcon(systemImage: systemImage)
    }
  }
}

private struct ProfileSidebarRow: View {
  @Environment(AppStore.self) private var store
  let profile: Profile

  var body: some View {
    SidebarLabel(
      title: profile.name,
      systemImage: profile.carriesLevels
        ? "slider.horizontal.3" : "square.grid.2x2"
    )
    .help("\(profile.name): \(detail)")
    .accessibilityValue(detail)
  }

  private var detail: String {
    let count = profile.entries.count
    var parts = ["\(count) \(count == 1 ? "app" : "apps")"]
    if let saved = profile.savedContentsPhrase { parts.append("saved \(saved)") }
    if store.preferences.defaultProfileID == profile.id { parts.append("applied at startup") }
    return parts.joined(separator: ", ")
  }
}

private struct SourceListView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.openSettings) private var openSettings
  @Environment(\.wavesTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var selectedAppID: AudioApp.ID?
  let scope: MixerScope
  let apps: [AudioApp]
  let searchText: String
  let onEditProfile: (Profile) -> Void
  let onClearSearch: () -> Void

  private var profile: Profile? {
    guard case .profile(let id) = scope else { return nil }
    return store.profiles.first { $0.id == id }
  }

  /// The "Playing apps" rotor's contents, with `liveApps` read exactly once.
  ///
  /// `store.liveApps` walks `visibleApps`, which reconciles pin state and sorts
  /// the whole roster. Reading it from inside a `filter` closure ran all of that
  /// once per app, on every level-poll tick, whether or not VoiceOver was on.
  private var rotorCatalog: MixerRotorCatalog {
    let liveIDs = Set(store.liveApps.map(\.logicalID))
    return MixerRotorCatalog(apps: apps, liveAppIDs: liveIDs)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let profile {
        ProfileHeaderView(profile: profile, visibleCount: apps.count, isSearching: isSearching, onEdit: { onEditProfile(profile) })
      }

      // The live "mixed waves" band: every playing app as a thin component
      // wave summing into the bright mixed wave.
      HeaderWaveform(height: 62)
        .padding(.vertical, 6)
        .background(Color.black.opacity(theme.colorScheme == .dark ? 0.22 : 0.025))
        .overlay(alignment: .top) { hairline }
        .overlay(alignment: .bottom) { hairline }

      // A warm start shows the last session's health, which is not news yet.
      if !store.isWarmingUp {
        RouteHealthNotice(listedApps: apps)
      }

      // One such app says so on its own row; several get one action for all.
      if unroutableApps.count > 1 {
        UnroutableAppsBanner(apps: unroutableApps) {
          store.excludeUnroutableApps(unroutableApps)
        }
        .overlay(alignment: .bottom) { hairline }
      }

      // Suppress the empty state during the first scan so the window never
      // tells the user it is "Refreshing" (the pill in MainWindowView) and that
      // nothing was found at the same time. Mirrors the menu bar's gating.
      if apps.isEmpty && !store.isLoading {
        VStack(spacing: 14) {
          ContentUnavailableView(
            emptyTitle,
            systemImage: profile == nil ? "speaker.slash" : "square.grid.2x2",
            description: Text(emptyMessage)
          )

          // Each empty scope gets the one action that actually resolves it —
          // a generic Refresh/Settings pair here used to show for every scope
          // even when neither button did anything for that scope (e.g. Settings
          // has no toggle relevant to "no pinned apps").
          if systemProcessesHidden {
            // Apps are hidden by the system-processes filter, so a Refresh is a
            // no-op — the remedy is the Settings toggle.
            Button {
              openSettings()
            } label: {
              Label("Open Settings", systemImage: "gearshape")
            }
            .wavesGlassProminentButton()
          } else if isSearching {
            // The list is empty because of the query, so Refresh would not help;
            // clearing it is the only thing that brings the rows back.
            Button {
              onClearSearch()
            } label: {
              Label("Clear Search", systemImage: "xmark.circle")
            }
            .wavesGlassProminentButton()
          } else if case .source(.pinned) = scope {
            // Pinning only happens from the Running list, never from here.
            Button {
              store.focusSource(.running)
            } label: {
              Label("Go to Running Apps", systemImage: "square.stack.3d.up.fill")
            }
            .wavesGlassProminentButton()
          } else {
            Button {
              store.refresh()
            } label: {
              Label("Refresh", systemImage: "arrow.clockwise")
            }
            .wavesGlassProminentButton()
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(selection: $selectedAppID) {
          ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
            MixerRowView(
              app: app,
              isSelected: selectedAppID == app.id,
              // No hairline against a highlighted neighbour.
              showsSeparator: index + 1 >= apps.count || apps[index + 1].id != selectedAppID
            )
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .tag(app.id)
            // Drag-and-drop reordering (.onMove below) has no VoiceOver
            // equivalent on its own — these actions are the accessible path
            // to the same store.reorderApps the drag handle uses. Only
            // offered when the list is actually reorderable (Running scope,
            // no active search) and there's somewhere to move to, mirroring
            // .moveDisabled's gating below.
            .accessibilityActions {
              if isReorderable {
                if index > 0 {
                  Button("Move Up") {
                    store.reorderApps(from: IndexSet(integer: index), to: index - 1)
                  }
                }
                if index < apps.count - 1 {
                  Button("Move Down") {
                    store.reorderApps(from: IndexSet(integer: index), to: index + 2)
                  }
                }
              }
            }
          }
          .onMove { source, destination in
            // Only reorder against the full unfiltered list; a search shows a
            // subset whose indices would not map back correctly. Shares the same
            // trimmed condition as `isReorderable` so the guard and the affordance
            // gating never disagree.
            if isReorderable {
              store.reorderApps(from: source, to: destination)
            }
          }
          .moveDisabled(!isReorderable)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .wavesSoftScrollEdge()
        // So a selected first row does not butt against the band above it.
        // A plain macOS list ignores content margins.
        .padding(.top, 4)
        // Keyboard operation: arrow keys move the selection (List), and these
        // keys act on the selected row so the mixer is fully drivable without a
        // mouse — including muting, which the borderless button can't reach.
        .modifier(
          MixerKeyboardCommandsModifier(
            selectedAppID: $selectedAppID,
            apps: apps
          )
        )
        // Surface the otherwise-undocumented in-row keys: without this hint a
        // user can only discover them by reading source. Mirrors the toolbar
        // controls, which advertise their shortcuts via help/accessibility text.
        .accessibilityHint(
          MixerKeyboardCommandsModifier.accessibilityHint
        )
        .help(MixerKeyboardCommandsModifier.help)
        // Jump straight to playing apps or apps needing attention.
        .accessibilityRotor("Playing apps") {
          ForEach(rotorCatalog.playing) { app in
            AccessibilityRotorEntry(app.displayName, id: app.id)
          }
        }
        .accessibilityRotor("Needs attention") {
          // Stay within the rendered rows (current scope + active search), like
          // the sibling "Playing apps" rotor. Enumerating cross-scope apps would
          // yield entries whose ids have no rendered row, so selecting them would
          // move VoiceOver focus to a nonexistent element (a silent no-op).
          ForEach(rotorCatalog.needsAttention) { app in
            AccessibilityRotorEntry(app.displayName, id: app.id)
          }
        }
      }

    }
    .background(Color(nsColor: .textBackgroundColor))
  }

  private var hairline: some View {
    Rectangle()
      .fill(theme.hairline(increasedContrast: contrast == .increased))
      .frame(height: 1)
  }

  /// Apps in the current scope that do not expose a manageable audio stream (see
  /// `AudioApp.hasNoAudioCapability`) — summarized once in `UnroutableAppsBanner`
  /// instead of repeating the same explanation on every such row.
  private var unroutableApps: [AudioApp] {
    apps.filter { $0.routingState == .error && $0.hasNoAudioCapability }
  }

  /// True when the user has an active (non-whitespace) search query. Search
  /// looks across ALL visible apps regardless of the selected scope, so any
  /// scope-specific noun ("pinned apps", "running apps") would mislabel the
  /// cross-scope result set. Mirrors `filteredApps`' trimmed-query check.
  private var isSearching: Bool {
    !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// True when the Running scope is empty only because system processes are
  /// being filtered out (apps were detected, just hidden by the preference).
  private var systemProcessesHidden: Bool {
    scope == .source(.running)
      && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !store.preferences.showSystemProcesses
      && store.session.apps.contains { $0.category == .system }
  }

  private var emptyTitle: String {
    if systemProcessesHidden { return "System Processes Hidden" }
    // While searching, "No <profile> Apps Running" would be a false claim — the
    // emptiness is just a non-matching query.
    if let profile { return isSearching ? "No Results" : "No \(profile.name) Apps Running" }
    // Same reasoning for the source scopes: "No Running Apps" while a query is
    // active contradicts the list the user is looking at, which may have been
    // full a keystroke ago.
    if case .source(let filter) = scope { return isSearching ? "No Results" : filter.emptyTitle }
    return "Nothing Here"
  }

  private var emptyMessage: String {
    if systemProcessesHidden {
      return "System processes are hidden. Turn on Show system processes in Settings > Mixer to see them."
    }
    if let profile {
      // A search spans all visible apps, so an empty result here just means the
      // query matched nothing — not that the profile's apps aren't running.
      if isSearching { return "Try a different search term." }
      return "None of \(profile.name)'s \(profile.entries.count) \(profile.entries.count == 1 ? "app" : "apps") are running right now. Launch one to control it here."
    }
    if case .source(let filter) = scope {
      return filter.emptyMessage(isSearching: isSearching)
    }
    return ""
  }

  /// True whenever a drag would map back to the full list correctly, so the OS
  /// never presents a drag handle that would silently snap back elsewhere.
  /// Only the Running scope (no active search) is reorderable; profile and other
  /// scopes show a subset whose indices would not map back to the stored order.
  private var isReorderable: Bool {
    scope == .source(.running)
      && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

}

struct MixerKeyboardCommandsModifier: ViewModifier {
  @Environment(AppStore.self) private var store
  @Binding var selectedAppID: AudioApp.ID?
  let apps: [AudioApp]

  static let accessibilityHint =
    "Use arrow keys to select an app. On the selected app, press Space or M to mute, "
    + "equals or minus to adjust volume, S to hear only that app, B to cycle boost, "
    + "P to pin, E for equalizer, "
    + "O to change output, or R to recover all managed routes when recovery has stopped."

  static let help =
    "Select an app with the arrow keys, then: Space or M mute, = / - volume, "
    + "S solo, B boost, P pin, E equalizer, O output, R recover all managed routes."

  func body(content: Content) -> some View {
    content
      .onKeyPress(phases: .down) { keyPress in
        guard keyPress.modifiers.isEmpty else { return .ignored }
        return switch keyPress.key {
        case .space, "m": handleKey(.toggleMute)
        case "=", "+": handleKey(.increaseVolume)
        case "-": handleKey(.decreaseVolume)
        case "b": handleKey(.cycleBoost)
        case "p": handleKey(.togglePin)
        case "s": toggleSolo()
        case "e": openEqualizer()
        case "o": cycleOutputDevice()
        case "r": recoverRoutes()
        default: .ignored
        }
      }
  }

  /// These are focused-window keys, intentionally independent of the global
  /// hotkey preference. Disabling user-assigned system-wide shortcuts must not
  /// remove keyboard control from the focused mixer list.
  private func handleKey(_ command: MixerKeyboardCommand) -> KeyPress.Result {
    guard let app = selectedApp else { return .ignored }
    let policy = MixerRouteControlPolicy(app: app)
    if command != .togglePin, !policy.allowsAudioControl {
      return .ignored
    }
    if command == .cycleBoost, !policy.allowsDSPControl { return .ignored }
    switch command {
    case .toggleMute:
      store.setMuted(command.updatedMute(for: app) ?? app.isMuted, for: app)
    case .increaseVolume, .decreaseVolume:
      guard let volume = command.updatedVolume(for: app) else { return .ignored }
      store.setDesiredVolume(volume, for: app)
      store.commitDesiredVolume(for: app)
    case .cycleBoost:
      store.setVolumeBoost(command.updatedBoost(for: app) ?? app.volumeBoost, for: app)
    case .togglePin:
      store.togglePinned(app)
    }
    return .handled
  }

  private func toggleSolo() -> KeyPress.Result {
    guard let app = selectedApp, !store.isExcluded(app),
      MixerRouteControlPolicy(app: app).allowsAudioControl
    else { return .ignored }
    store.toggleSolo(for: app)
    return .handled
  }

  private func openEqualizer() -> KeyPress.Result {
    guard let app = selectedApp, MixerRouteControlPolicy(app: app).allowsDSPControl else {
      return .ignored
    }
    store.focusEqualizer(for: app)
    return .handled
  }

  private func cycleOutputDevice() -> KeyPress.Result {
    guard let app = selectedApp, MixerRouteControlPolicy(app: app).allowsDSPControl else {
      return .ignored
    }
    let devices =
      store.availableDevices.isEmpty
      ? store.session.currentDevice.map { [$0] } ?? []
      : store.availableDevices
    guard !devices.isEmpty else { return .ignored }

    let nextDevice: AudioDevice?
    if let currentID = app.targetDeviceUID,
      let currentIndex = devices.firstIndex(where: { $0.id == currentID })
    {
      let nextIndex = devices.index(after: currentIndex)
      nextDevice = nextIndex == devices.endIndex ? nil : devices[nextIndex]
    } else {
      nextDevice = devices.first
    }
    store.setOutputDevice(nextDevice, for: app)
    return .handled
  }

  private func recoverRoutes() -> KeyPress.Result {
    guard let app = selectedApp, MixerRouteControlPolicy(app: app).offersRecovery else {
      return .ignored
    }
    store.recoverRoutes()
    return .handled
  }

  private var selectedApp: AudioApp? {
    guard let selectedAppID else { return nil }
    return apps.first { $0.id == selectedAppID }
  }
}

enum MixerKeyboardCommand: Equatable, Sendable {
  case toggleMute
  case increaseVolume
  case decreaseVolume
  case cycleBoost
  case togglePin

  func updatedMute(for app: AudioApp) -> Bool? {
    self == .toggleMute ? !app.isMuted : nil
  }

  func updatedVolume(for app: AudioApp) -> Float? {
    switch self {
    // The same tapered step as the slider's VoiceOver adjustment, so = and -
    // move the thumb an even distance and the sound by an audible amount.
    case .increaseVolume: VolumeTaper.steppedVolume(from: app.desiredVolume, increasing: true)
    case .decreaseVolume: VolumeTaper.steppedVolume(from: app.desiredVolume, increasing: false)
    case .toggleMute, .cycleBoost, .togglePin: nil
    }
  }

  func updatedBoost(for app: AudioApp) -> Float? {
    guard self == .cycleBoost else { return nil }
    return app.volumeBoost >= 4 ? 1 : (app.volumeBoost + 1).rounded()
  }

  func updatedPin(for app: AudioApp) -> Bool? {
    self == .togglePin ? !app.isPinned : nil
  }
}

/// Excludes every app without a manageable audio stream (see
/// `AudioApp.hasNoAudioCapability`) at once. Neutral in tone: these apps
/// (menu-bar utilities, command-line tools) are not broken.
private struct UnroutableAppsBanner: View {
  let apps: [AudioApp]
  let onExcludeAll: () -> Void
  @State private var isConfirmingExcludeAll = false

  var body: some View {
    HStack(spacing: 10) {
      Text("\(apps.count) apps have no audio stream that Waves can control.")
        .font(.callout)
        .foregroundStyle(.secondary)
      Spacer(minLength: 10)
      Button("Exclude All\u{2026}") { isConfirmingExcludeAll = true }
        .controlSize(.small)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 8)
    .confirmationDialog(
      "Exclude \(apps.count) apps from Waves?",
      isPresented: $isConfirmingExcludeAll,
      titleVisibility: .visible
    ) {
      Button("Exclude \(apps.count) Apps") { onExcludeAll() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("To undo, choose Manage with Waves from an app's row.")
    }
  }
}

private struct ProfileHeaderView: View {
  @Environment(AppStore.self) private var store
  let profile: Profile
  let visibleCount: Int
  // Search spans all visible apps regardless of scope, so "N of M running"
  // would count other apps against this profile's membership.
  let isSearching: Bool
  let onEdit: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 1) {
        Text(profile.name)
          .font(.headline)
          .lineLimit(1)
        Text(subtitle)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      // The title wins truncation before the trailing buttons compress.
      .layoutPriority(1)

      Spacer(minLength: 12)

      if profile.carriesLevels {
        Button("Apply Levels") { store.applyProfile(profile) }
          .wavesGlassProminentButton()
          .help("Set every app in this profile to its saved \(profile.savedContentsPhrase ?? "levels").")
      }
      Button("Edit", action: onEdit)
    }
    .controlSize(.small)
    .padding(.horizontal, 20)
    .padding(.vertical, 8)
  }

  private var subtitle: String {
    if isSearching {
      return "\(visibleCount) \(visibleCount == 1 ? "result" : "results")"
    }
    let running = "\(visibleCount) of \(profile.entries.count) running"
    return profile.savedContentsPhrase.map { "\(running), saved \($0)" } ?? running
  }
}

/// The window's title: which output everything plays to, and a way to change it.
private struct OutputDeviceMenu: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    Menu {
      Picker("Output device", selection: selection) {
        ForEach(devices) { device in
          Label(device.name, systemImage: symbol(for: device.kind)).tag(device.id)
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      HStack(spacing: 7) {
        if let current = store.session.currentDevice {
          Image(systemName: symbol(for: current.kind))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        Text(store.currentDeviceName)
          .font(.headline)
          .lineLimit(1)
        Image(systemName: "chevron.up.chevron.down")
          .imageScale(.small)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 6)
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Choose the output device")
    .accessibilityLabel("Output device")
    .accessibilityValue(store.currentDeviceName)
  }

  /// The current device is listed even before the device scan has returned it.
  private var devices: [AudioDevice] {
    guard let current = store.session.currentDevice,
      !store.availableDevices.contains(where: { $0.id == current.id })
    else { return store.availableDevices }
    return [current] + store.availableDevices
  }

  private var selection: Binding<String> {
    Binding(
      get: { store.currentDeviceID ?? "" },
      set: { id in
        if let device = devices.first(where: { $0.id == id }) {
          store.selectOutputDevice(device)
        }
      }
    )
  }

  private func symbol(for kind: DeviceKind) -> String {
    switch kind {
    case .builtInOutput: "laptopcomputer"
    case .bluetooth: "headphones"
    case .display: "display"
    case .virtual, .aggregate, .unknown: "hifispeaker"
    }
  }
}

/// Nothing while routes are healthy. Otherwise what is wrong, the diagnostic
/// checks behind it, and recovery.
private struct RouteHealthNotice: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  @State private var isShowingDetails = false
  /// The rows below. A failed one already says what went wrong.
  let listedApps: [AudioApp]

  var body: some View {
    let status = store.session.backendStatus
    let isSaidOnARow = listedApps.contains {
      $0.routingState == .error && $0.notes == status.lastError
    }
    let exhausted = store.session.apps.contains {
      $0.routeHealthContext == .geometryRecoveryExhausted
    }
    if !status.isRouteRecoveryHealthy || exhausted {
      HStack(spacing: 10) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(theme.warning)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text("Some audio needs attention")
            .font(.callout.weight(.semibold))
          if !isSaidOnARow, let detail = status.lastError {
            Text(detail)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .help(detail)
          }
        }
        Spacer(minLength: 10)
        Button("Details") { isShowingDetails.toggle() }
          .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
            DiagnosticsDetails()
          }
        Button(MixerRowAccessibility.recoveryVisibleLabel) { store.recoverRoutes() }
          .disabled(store.isRecovering)
          .help(MixerRowAccessibility.recoveryHelp)
          .accessibilityLabel("Recover all managed Waves routes")
          .accessibilityHint(MixerRowAccessibility.recoveryHint)
      }
      .controlSize(.small)
      .padding(.horizontal, 20)
      .padding(.vertical, 8)
      .background(theme.warning.opacity(0.08))
    }
  }
}

private struct DiagnosticsDetails: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        if let diagnostics = store.diagnostics {
          Text(diagnostics.summary)
            .font(.callout)
            .foregroundStyle(.secondary)
          ForEach(diagnostics.checks) { check in
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 8) {
                // A different shape per status, so it does not rely on hue.
                Image(systemName: check.status.symbolName)
                  .foregroundStyle(check.status.color)
                  .accessibilityHidden(true)
                Text(check.title)
              }
              .accessibilityElement(children: .combine)
              .accessibilityLabel("\(check.status.statusWord): \(check.title)")
              Text(check.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.leading, 22)
            }
          }
        } else {
          Text("Diagnostics not available yet.")
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14)
    }
    .frame(width: 340, height: 260)
  }
}

/// The app-wide render cadence stays on while any Waves window is visible, such
/// as the menu bar panel over a closed mixer. This also stops this window's
/// own animation clocks while this window is closed, minimized or covered.
private struct OwnWindowCadence: ViewModifier {
  @Environment(\.renderCadence) private var cadence
  // Visible until AppKit says otherwise.
  @State private var isWindowVisible = true

  func body(content: Content) -> some View {
    content
      .environment(\.renderCadence, isWindowVisible ? cadence : .paused)
      .background(WindowVisibilityReader { isWindowVisible = $0 })
  }
}

private struct WindowVisibilityReader: NSViewRepresentable {
  let onChange: (Bool) -> Void

  func makeNSView(context _: Context) -> Reader { Reader() }

  func updateNSView(_ reader: Reader, context _: Context) { reader.onChange = onChange }

  final class Reader: NSView {
    var onChange: (Bool) -> Void = { _ in }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      guard let window else { return }
      center.addObserver(
        self, selector: #selector(occlusionChanged),
        name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    @objc private func occlusionChanged() {
      guard let window else { return }
      onChange(window.occlusionState.contains(.visible))
    }
  }
}

extension View {
  fileprivate func pausesAnimationWhileWindowHidden() -> some View {
    modifier(OwnWindowCadence())
  }
}

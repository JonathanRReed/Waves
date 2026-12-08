import SwiftUI
import WavesAudioCore

/// One case per settings pane. Order here drives the sidebar's top-to-bottom
/// order, so reordering panes is a one-line change.
/// Internal (not private) so another scene can ask Settings to open on a
/// specific pane — the Help menu item in particular, which used to open this
/// window on General and leave the user to find Help themselves.
enum SettingsPane: String, CaseIterable, Identifiable {
  case general, mixer, profiles, control, setup, diagnostics, help

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general: "General"
    case .mixer: "Mixer"
    case .profiles: "Profiles"
    case .control: "Shortcuts & Automation"
    case .setup: "Setup"
    case .diagnostics: "Diagnostics"
    case .help: "Help"
    }
  }

  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .mixer: "slider.horizontal.3"
    case .profiles: "rectangle.stack"
    case .control: "keyboard"
    case .setup: "checklist"
    case .diagnostics: "waveform.path.ecg"
    case .help: "questionmark.circle"
    }
  }
}

/// A sidebar and the selected pane. A `TabView` with icon tabs draws its
/// selection in the system accent and ignores `.tint`, so the navigation is a
/// list of our own.
struct SettingsView: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  @State private var workspace = SettingsWorkspace()

  init(initialPane: SettingsPane = .general) {
    _workspace = State(initialValue: SettingsWorkspace(selection: initialPane))
  }

  init(workspace: SettingsWorkspace) {
    _workspace = State(initialValue: workspace)
  }

  var body: some View {
    @Bindable var workspace = workspace
    HStack(spacing: 0) {
      SettingsSidebar(selection: $workspace.selection)
        .frame(width: 220)

      Divider()

      paneContent
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .tint(theme.accent)
    .background(WavesBackground())
    // Covers the case where this window had to be created by the request (it
    // was closed), so the `onChange` below never sees the token move.
    .onAppear { applyRequestedPaneIfAny() }
    .onChange(of: store.settingsPaneToken) { _, _ in
      applyRequestedPaneIfAny()
    }
    .onChange(of: workspace.selection) { oldPane, newPane in
      if oldPane == .control, newPane != .control {
        workspace.controlDraft.beginPaneReplacement()
      }
    }
    .onDisappear {
      if workspace.controlDraft.cancelRecording() {
        store.setHotkeysSuspended(false)
      }
      store.persistPreferences()
    }
  }

  private func applyRequestedPaneIfAny() {
    if let pane = store.consumeSettingsPaneRequest() {
      workspace.selection = pane
    }
  }

  @ViewBuilder
  private var paneContent: some View {
    switch workspace.selection {
    case .general: GeneralSettingsView()
    case .mixer: MixerSettingsView()
    case .profiles: ProfileSettingsView()
    case .control: ControlSettingsView(draft: workspace.controlDraft)
    case .setup: SetupRepairView()
    case .diagnostics: DiagnosticsSettingsView()
    case .help: HelpView()
    }
  }
}

/// A native `List(selection:)`, so arrow keys, VoiceOver and focus work as they
/// do anywhere else.
struct SettingsSidebar: View {
  @Environment(\.wavesTheme) private var theme
  @Binding var selection: SettingsPane

  var body: some View {
    List(selection: $selection) {
      ForEach(SettingsPane.allCases) { pane in
        Label {
          Text(pane.title)
        } icon: {
          Image(systemName: pane.symbol)
            .foregroundStyle(theme.accent)
        }
        .tag(pane)
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
    .focusable()
    .onKeyPress(.downArrow) { moveSelection(by: 1) }
    .onKeyPress(.upArrow) { moveSelection(by: -1) }
  }

  private func moveSelection(by offset: Int) -> KeyPress.Result {
    guard let index = SettingsPane.allCases.firstIndex(of: selection) else { return .ignored }
    let nextIndex = min(max(index + offset, SettingsPane.allCases.startIndex), SettingsPane.allCases.index(before: SettingsPane.allCases.endIndex))
    guard nextIndex != index else { return .ignored }
    selection = SettingsPane.allCases[nextIndex]
    return .handled
  }
}

/// The scrolling column every pane shares.
struct SettingsForm<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) { content }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
  }
}

/// A titled run of rows with a hairline above each and below the last. Every
/// child must be a `SettingsRow` or carry `settingsRow()`.
struct SettingsSection<Content: View>: View {
  let title: String
  var note: String? = nil
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .padding(.bottom, 8)
      content
      Divider()
      if let note {
        SettingsNote(note)
          .padding(.top, 8)
      }
    }
  }
}

/// A label on the leading edge, its control on the trailing edge.
struct SettingsRow<Control: View>: View {
  let title: String
  var note: String? = nil
  @ViewBuilder var control: Control

  var body: some View {
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        if let note { SettingsNote(note) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      control
    }
    .settingsRow()
  }
}

/// A `SettingsRow` with a switch.
struct SettingsToggle: View {
  let title: String
  var note: String? = nil
  @Binding var isOn: Bool

  var body: some View {
    SettingsRow(title: title, note: note) {
      Toggle(title, isOn: $isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityHint(note ?? "")
    }
  }
}

struct SettingsNote: View {
  private let text: String

  init(_ text: String) {
    self.text = text
  }

  var body: some View {
    Text(text)
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

extension View {
  /// The hairline and spacing of one row in a `SettingsSection`.
  func settingsRow() -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Divider()
      self
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .padding(.vertical, 9)
    }
  }
}

import AppKit
import SwiftUI
import WavesAudioCore

struct MixerSettingsView: View {
  @Environment(AppStore.self) private var store
  @State private var confirmingClearPresets = false

  var body: some View {
    SettingsForm {
      appList
      calls
      volumeMemory
      waveLink
    }
  }

  private var appList: some View {
    SettingsSection(title: "App list") {
      SettingsToggle(
        title: "Show recent apps",
        isOn: PreferenceBinding.durable(store: store, \.showRecentApps)
      )
      SettingsRow(
        title: "Keep quiet apps listed",
        note: "How long an app still counts as playing after its sound stops."
      ) {
        Picker(
          "Keep quiet apps listed",
          selection: Binding(
            get: { store.preferences.liveListLinger },
            set: { store.setLiveListLinger($0) }
          )
        ) {
          ForEach(LiveListLinger.allCases) { option in
            Text(option.displayName).tag(option)
          }
        }
        .labelsHidden()
        .fixedSize()
      }
      SettingsToggle(
        title: "Show system processes",
        isOn: PreferenceBinding.durable(store: store, \.showSystemProcesses)
      )
      SettingsRow(title: "Sort apps by") {
        Picker("Sort apps by", selection: PreferenceBinding.durable(store: store, \.sortMode)) {
          ForEach(SortMode.allCases) { mode in
            Text(mode.displayName).tag(mode)
          }
        }
        .labelsHidden()
        .fixedSize()
      }
    }
  }

  private var calls: some View {
    let isOn = store.preferences.autoPauseMusicForConferencing
    let canChooseDetection = store.isAudioRunning && isOn

    return SettingsSection(
      title: "Calls",
      note: "Waves never listens to the microphone. It only asks macOS which apps are using it."
    ) {
      SettingsToggle(
        title: "Mute media during calls",
        note: callMuteNote,
        isOn: Binding(
          get: { isOn },
          set: { store.setAutoPauseMusicEnabled($0) }
        )
      )
      .disabled(!store.isAudioRunning)

      // What each mode does sits under its own button: the default one follows
      // the app in front, which is not what "during calls" suggests.
      Picker(
        "Detect a call",
        selection: Binding(
          get: { store.preferences.callDetectionMode },
          set: { store.setCallDetectionMode($0) }
        )
      ) {
        ForEach(CallDetectionMode.allCases) { mode in
          VStack(alignment: .leading, spacing: 2) {
            Text(mode.displayName)
            // The radio button dims its title when disabled, but not this.
            SettingsNote(callModeNote(mode))
              .opacity(canChooseDetection ? 1 : 0.65)
          }
          .padding(.bottom, 6)
          .tag(mode)
        }
      }
      .pickerStyle(.radioGroup)
      .labelsHidden()
      .disabled(!canChooseDetection)
      .settingsRow()

      if isOn, store.preferences.callDetectionMode == .microphoneInUse {
        CallAppsList()
      }
    }
  }

  private var callMuteNote: String {
    var note = "Mutes music and video apps for the call. Browser audio keeps playing."
    if !store.preferences.autoPauseMusicForConferencing,
      store.preferences.adaptiveMixMode.usesSpeechFocus
    {
      note += " Turning it on also turns off Speech Focus in Adaptive Mix."
    }
    return note
  }

  private func callModeNote(_ mode: CallDetectionMode) -> String {
    switch mode {
    case .frontmostCallApp:
      "Follows the window in front. Media comes back when you switch away from Zoom, Teams, Webex or FaceTime. Browser calls are missed."
    case .microphoneInUse:
      "Stays muted whichever window is in front. Any microphone use by an app you choose counts as a call."
    }
  }

  private var volumeMemory: some View {
    SettingsSection(title: "Volume memory") {
      SettingsToggle(
        title: "Remember levels per output device",
        note: "A separate volume, mute and boost for each app on each device.",
        isOn: PreferenceBinding.durable(store: store, \.enablePerDeviceVolumePresets)
      )
      .disabled(!store.isAudioRunning)
      SettingsToggle(
        title: "Restore levels when devices switch",
        isOn: Binding(
          get: { store.preferences.autoRestoreDevice },
          set: { store.setAutoRestoreDeviceEnabled($0) }
        )
      )
      .disabled(!store.isAudioRunning || !store.preferences.enablePerDeviceVolumePresets)

      SettingsRow(title: "Saved levels", note: savedLevelsSummary) {
        Button("Clear All…", role: .destructive) {
          confirmingClearPresets = true
        }
        .disabled(devicesWithPresetsCount == 0)
        .accessibilityLabel("Clear all saved levels")
        .confirmationDialog(
          "Clear all saved per-device levels?",
          isPresented: $confirmingClearPresets,
          titleVisibility: .visible
        ) {
          Button("Clear Saved Levels", role: .destructive) {
            store.clearDeviceVolumePresets()
          }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text(
            "Removes the remembered volume, mute, and boost per app for every output device. This can't be undone."
          )
        }
      }
    }
  }

  private var savedLevelsSummary: String {
    guard devicesWithPresetsCount > 0 else { return "Nothing saved yet." }
    let apps = currentDevicePresetCount
    let devices = devicesWithPresetsCount
    return
      "\(apps) \(apps == 1 ? "app" : "apps") on this output. \(devices) \(devices == 1 ? "device" : "devices") in total."
  }

  private var currentDevicePresetCount: Int {
    guard let id = store.currentDeviceID else { return 0 }
    return store.deviceVolumePresets.deviceVolumes[id]?.count ?? 0
  }

  private var devicesWithPresetsCount: Int {
    store.deviceVolumePresets.deviceVolumes.filter { !$0.value.isEmpty }.count
  }

  private var waveLink: some View {
    let isCompatible = store.preferences.waveLinkCompatibilityEnabled
    return SettingsSection(title: "Elgato Wave Link") {
      SettingsToggle(
        title: "Wave Link compatibility",
        note: isCompatible
          ? nil
          : "Leave this off only if your Wave Link routing already prevents a second copy of the same audio.",
        isOn: Binding(
          get: { isCompatible },
          set: { store.setWaveLinkCompatibilityEnabled($0) }
        )
      )
      if isCompatible {
        SettingsRow(title: "Per-app controller", note: controllerNote) {
          Picker(
            "Per-app controller",
            selection: Binding(
              get: { store.preferences.perAppAudioController },
              set: { store.setPerAppAudioController($0) }
            )
          ) {
            ForEach(PerAppAudioController.allCases) { controller in
              Text(controller.displayName).tag(controller)
            }
          }
          .labelsHidden()
          .fixedSize()
        }
        if store.preferences.perAppAudioController == .waves {
          WaveLinkBridgeStatusRow()
            .settingsRow()
        }
      }
    }
  }

  private var controllerNote: String {
    switch store.preferences.perAppAudioController {
    case .waves:
      "While Wave Link is mixing, Waves sends volume and mute to each app’s own Wave Link channel. Boost, EQ and output stay in Wave Link."
    case .waveLink:
      "Wave Link controls app levels while it is active. Waves watches those apps without adding a second route."
    }
  }
}

/// The apps whose microphone use counts as a call, with Remove buttons and an
/// Add menu offering any app Waves has seen, or any installed app.
private struct CallAppsList: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    let chosen = store.callDetectionAppIDs
    if chosen.isEmpty {
      SettingsNote("No apps chosen. Add the app you take calls in.")
        .settingsRow()
    }
    ForEach(chosen, id: \.self) { appID in
      let name = appName(appID)
      HStack {
        Text(name)
        Spacer()
        Button("Remove") { store.setCallDetectionApp(appID, isChosen: false) }
          .buttonStyle(.borderless)
          .accessibilityLabel("Remove \(name) from call apps")
      }
      .padding(.leading, 20)
      .settingsRow()
    }
    Menu {
      ForEach(addableApps) { app in
        Button(app.displayName) { store.setCallDetectionApp(app.logicalID, isChosen: true) }
      }
      if addableApps.isEmpty {
        Text("Every app Waves has seen is already chosen")
      }
      Divider()
      Button("Choose App…") { chooseApp() }
    } label: {
      Label("Add App", systemImage: "plus")
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .accessibilityLabel("Add a call app")
    .disabled(!store.isAudioRunning)
    .padding(.leading, 20)
    .settingsRow()
  }

  private var addableApps: [AudioApp] {
    let chosen = Set(store.callDetectionAppIDs)
    return store.visibleApps
      .filter { !chosen.contains($0.logicalID) }
      .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
  }

  private func appName(_ appID: String) -> String {
    FriendlyAppName.resolve(appID, in: store.session.apps)
  }

  /// For a call app that hasn't run since Waves started, such as a browser.
  private func chooseApp() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = "Choose"
    panel.message = "Pick the app you take calls in."
    guard panel.runModal() == .OK,
      let url = panel.url,
      let bundleID = Bundle(url: url)?.bundleIdentifier
    else { return }
    store.setCallDetectionApp(bundleID, isChosen: true)
  }
}

/// Shows what the Wave Link control bridge last saw and offers a read-only
/// connection test, so a user can tell "Wave Link is not running" from "the
/// channel layout leaves no room" without reading logs.
private struct WaveLinkBridgeStatusRow: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: symbolName)
          .foregroundStyle(symbolColor)
          .accessibilityHidden(true)
          .frame(width: 18)
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
          Text(detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        Button {
          store.testWaveLinkConnection()
        } label: {
          if store.isTestingWaveLinkConnection {
            ProgressView()
              .controlSize(.small)
              .frame(minWidth: 108)
          } else {
            Text("Test Connection")
              .frame(minWidth: 108)
          }
        }
        .buttonStyle(.bordered)
        .disabled(!store.isAudioRunning || store.isTestingWaveLinkConnection)
        .help("Connects to Wave Link and lists its channels without changing anything.")
      }
      if let status = store.waveLinkBridgeStatus, status.phase == .connected, !status.channels.isEmpty {
        Text(channelLayout(status))
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      DisclosureGroup("Setup and troubleshooting") {
        VStack(alignment: .leading, spacing: 6) {
          SettingsNote("In Wave Link 3, give each app its own software channel and add it to the mix you listen to.")
          SettingsNote("Then choose Test Connection, play sound in the app and change its volume in Waves.")
          SettingsNote("If the test fails, restart Wave Link and Waves. If an app is silent, check its channel and mix mutes in Wave Link.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .accessibilityElement(children: .contain)
  }

  private var status: WaveLinkBridgeStatus? { store.waveLinkBridgeStatus }

  private var title: String {
    switch status?.phase {
    case .connected: "Wave Link connected"
    case .failed: "Wave Link needs attention"
    case .idle, nil: "Wave Link connection"
    }
  }

  private var detail: String {
    guard let status else { return "Not checked yet. Test the connection to see Wave Link's channels." }
    switch status.phase {
    case .idle:
      return "Not checked yet. Test the connection to see Wave Link's channels."
    case .connected, .failed:
      return status.summaryLine
    }
  }

  /// Connected, but a software channel did not report a valid level and
  /// mute, so changes to it cannot be confirmed.
  private var isConnectedWithInvalidChannels: Bool {
    status?.phase == .connected && (status?.softwareChannelsWithoutValidStateCount ?? 0) > 0
  }

  private var symbolName: String {
    if isConnectedWithInvalidChannels { return "exclamationmark.triangle.fill" }
    return switch status?.phase {
    case .connected: "checkmark.circle.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .idle, nil: "link.circle"
    }
  }

  private var symbolColor: Color {
    if isConnectedWithInvalidChannels { return .orange }
    return switch status?.phase {
    case .connected: .green
    case .failed: .orange
    case .idle, nil: .secondary
    }
  }

  private func channelLayout(_ status: WaveLinkBridgeStatus) -> String {
    let software = status.channels.filter(\.isSoftware)
    guard !software.isEmpty else { return "No software channels reported." }
    let described = software.map { channel -> String in
      let apps = channel.appIdentifiers.isEmpty ? "free" : "\(channel.appIdentifiers.count) app\(channel.appIdentifiers.count == 1 ? "" : "s")"
      let mix = channel.mixCount == 0 ? ", not added to a mix" : ""
      let state = channel.reportsValidState == false ? ", no valid level reported" : ""
      return "\(channel.name) (\(apps)\(mix)\(state))"
    }
    return "Channels: " + described.joined(separator: ", ")
  }
}

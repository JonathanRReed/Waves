import SwiftUI
import WavesAudioCore

/// The output device, which doubles as the popover's title.
struct MenuBarHeader: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    HStack(spacing: 8) {
      outputPicker
      Spacer(minLength: 0)
      if store.isLoading || store.isRefreshing {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("Refreshing the app list")
      }
    }
    .frame(height: 28)
    .background {
      Button("Refresh app list") { store.refresh() }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(store.isRefreshing)
        .opacity(0)
        .accessibilityHidden(true)
    }
  }

  private var outputPicker: some View {
    Menu {
      ForEach(store.availableDevices) { device in
        Button {
          store.selectOutputDevice(device)
        } label: {
          if device.id == store.currentDeviceID {
            Label(device.name, systemImage: "checkmark")
          } else {
            Text(device.name)
          }
        }
      }
      if store.availableDevices.isEmpty {
        Text("No output devices found")
      }
      Divider()
      Button("Refresh App List") { store.refresh() }
        .disabled(store.isRefreshing)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: store.session.currentDevice?.outputSymbolName ?? "speaker.slash")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Text(store.currentDeviceName)
          .fontWeight(.semibold)
          .lineLimit(1)
          .truncationMode(.middle)
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      .font(.system(size: 13))
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .accessibilityLabel("Output device")
    .accessibilityValue(store.currentDeviceName)
    .help("Switch the system output device")
    .onAppear { store.refreshOutputDevices() }
  }
}

extension AudioDevice {
  var outputSymbolName: String {
    switch kind {
    case .builtInOutput: name.contains("MacBook") ? "laptopcomputer" : "hifispeaker"
    case .bluetooth: "headphones"
    case .display: "display"
    case .virtual, .aggregate, .unknown: "hifispeaker"
    }
  }
}

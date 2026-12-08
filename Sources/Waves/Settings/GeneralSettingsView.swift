import SwiftUI

struct GeneralSettingsView: View {
  @Environment(AppStore.self) private var store
  @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true

  var body: some View {
    SettingsForm {
      SettingsSection(title: "Appearance") {
        SettingsRow(title: "Theme") {
          Picker("Theme", selection: PreferenceBinding.durable(store: store, \.appearance)) {
            ForEach(WavesAppearance.allCases) { appearance in
              Text(appearance.displayName).tag(appearance)
            }
          }
          .labelsHidden()
          .fixedSize()
        }
        SettingsRow(title: "Palette") {
          Picker("Palette", selection: PreferenceBinding.durable(store: store, \.palette)) {
            ForEach(WavesPalette.allCases) { palette in
              Text(palette.displayName).tag(palette)
            }
          }
          .labelsHidden()
          .fixedSize()
        }
      }

      SettingsSection(title: "Menu bar and login") {
        SettingsToggle(
          title: "Show Waves in the menu bar",
          note: "When this is off, open Waves from the Dock.",
          isOn: $showMenuBarExtra
        )
        SettingsToggle(
          title: "Launch at login",
          isOn: Binding(
            get: { store.launchAtLoginEnabled },
            set: { store.launchAtLoginEnabled = $0 }
          )
        )
        if store.launchAtLoginRequiresApproval {
          HStack(spacing: 8) {
            Label(
              "Approve Waves in System Settings, under General, then Login Items.",
              systemImage: "exclamationmark.triangle.fill"
            )
            .font(.callout)
            .foregroundStyle(WavesDesign.warning)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open Login Items") {
              store.openLoginItemsSettings()
            }
          }
          .settingsRow()
        }
      }

      UpdatesSection()
    }
  }
}

private struct UpdatesSection: View {
  @Environment(UpdaterService.self) private var updaterService

  var body: some View {
    SettingsSection(title: "Updates", note: "Waves goes online only for updates.") {
      SettingsRow(title: "Version \(AppVersion.display)") {
        Button("Check for Updates…") {
          updaterService.checkForUpdates()
        }
        .disabled(!updaterService.canCheckForUpdates)
      }
      SettingsToggle(
        title: "Check for updates automatically",
        isOn: Binding(
          get: { updaterService.automaticallyChecksForUpdates },
          set: { updaterService.automaticallyChecksForUpdates = $0 }
        )
      )
    }
  }
}

/// Reads the app's version once. "1.3.0 (6)" in a packaged build,
/// "Development" from `swift run`.
enum AppVersion {
  static var short: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? "Development"
  }

  static var build: String? {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
  }

  static var display: String {
    if let build { return "\(short) (\(build))" }
    return short
  }
}

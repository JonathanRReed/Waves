import AppKit
import SwiftUI

struct MenuBarFooter: View {
  @Environment(AppStore.self) private var store
  @Environment(\.wavesTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    HStack(spacing: 12) {
      if store.privacySetupPresentationState == .hidden {
        profilePicker
        if let restorePoint = store.mixRestorePoint {
          Button {
            store.resetMix()
          } label: {
            HStack(spacing: 3) {
              Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
              Text("Undo")
            }
            .foregroundStyle(theme.accent)
            .contentShape(Rectangle())
          }
          .fixedSize()
          .accessibilityLabel("Undo the \(restorePoint.profileName) profile")
          .help("Put every app's levels back to how they were before \(restorePoint.profileName).")
        }
      }

      Spacer(minLength: 0)

      Button("Open Waves") {
        openWindow(id: AppSceneID.mainWindow)
        NSApp.activate(ignoringOtherApps: true)
      }
      .fixedSize()

      Button {
        openSettings()
        NSApp.activate(ignoringOtherApps: true)
      } label: {
        Label("Open Settings", systemImage: "gearshape")
          .labelStyle(.iconOnly)
          .frame(width: 22, height: 22)
          .contentShape(Rectangle())
      }
      .help("Settings")
    }
    .buttonStyle(.plain)
    .font(.system(size: 12))
    .foregroundStyle(contrast == .increased ? .primary : .secondary)
    .frame(height: 32)
  }

  private var profilePicker: some View {
    Menu {
      ForEach(store.profiles) { profile in
        Button {
          store.applyProfile(profile)
        } label: {
          if profile.id == store.activeProfileID {
            Label(profile.name, systemImage: "checkmark")
          } else {
            Text(profile.name)
          }
        }
      }
      if !store.profiles.isEmpty {
        Divider()
      }
      // The sheet lives in the main window, which may be closed; the request
      // survives until the window appears and consumes it.
      Button(SaveCurrentMixSheet.title + "…") {
        store.requestSaveCurrentMix()
        openWindow(id: AppSceneID.mainWindow)
        NSApp.activate(ignoringOtherApps: true)
      }
    } label: {
      HStack(spacing: 5) {
        Image(systemName: "rectangle.stack")
          .accessibilityHidden(true)
        Text(activeProfileName ?? "Profiles")
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .accessibilityLabel("Profile")
    .accessibilityValue(activeProfileName ?? "None")
    .help("Switch profile")
  }

  private var activeProfileName: String? {
    store.profiles.first { $0.id == store.activeProfileID }?.name
  }
}

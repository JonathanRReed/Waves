import SwiftUI
import WavesAudioCore

struct ProfileSettingsView: View {
  @Environment(AppStore.self) private var store
  @State private var editorContext: ProfileEditorContext?

  var body: some View {
    let canApplyAtStartup = store.profiles.contains(where: \.carriesLevels)
    SettingsForm {
      SettingsSection(title: "Startup") {
        SettingsRow(
          title: "Apply at startup",
          note: canApplyAtStartup ? nil : "Save a profile with levels to pick one here."
        ) {
          Picker(
            "Apply at startup",
            selection: Binding(
              get: { store.preferences.defaultProfileID },
              set: { id in
                store.setDefaultProfile(id.flatMap { id in store.profiles.first { $0.id == id } })
              }
            )
          ) {
            Text("None").tag(UUID?.none)
            ForEach(store.profiles.filter(\.carriesLevels)) { profile in
              Text(profile.name).tag(UUID?.some(profile.id))
            }
          }
          .labelsHidden()
          .fixedSize()
          .disabled(!canApplyAtStartup)
        }
      }

      SettingsSection(
        title: "Profiles",
        note: "Reset Mix in the main window puts levels back after you apply a profile."
      ) {
        if store.profiles.isEmpty {
          SettingsNote("No profiles yet.")
            .settingsRow()
        }
        ForEach(store.profiles) { profile in
          ProfileRow(profile: profile, onEdit: { presentEditProfile(profile) })
        }
        HStack(spacing: 8) {
          Button("New Profile…") { presentNewProfile() }
          Button("Import…") { store.importProfiles() }
        }
        .settingsRow()
      }
    }
    .sheet(item: $editorContext) { context in
      ProfileEditorSheet(context: context)
        .environment(store)
    }
  }

  private func presentNewProfile() {
    editorContext = ProfileEditorContext(
      profile: nil, preselectedAppIDs: store.liveApps.map(\.logicalID))
  }

  private func presentEditProfile(_ profile: Profile) {
    editorContext = ProfileEditorContext(profile: profile, preselectedAppIDs: profile.appIDs)
  }
}

private struct ProfileRow: View {
  @Environment(AppStore.self) private var store
  let profile: Profile
  let onEdit: () -> Void
  // Deleting discards a hand-tuned mix with no undo, so it asks first.
  @State private var confirmingDelete = false

  var body: some View {
    SettingsRow(title: profile.name, note: detail) {
      Button("Edit…") { onEdit() }
        .buttonStyle(.borderless)
        .accessibilityLabel("Edit profile \(profile.name)")

      Button("Export…") { store.exportProfile(profile) }
        .buttonStyle(.borderless)
        .accessibilityLabel("Export profile \(profile.name)")

      Button("Delete…", role: .destructive) {
        confirmingDelete = true
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("Delete profile \(profile.name)")
      .confirmationDialog(
        "Delete “\(profile.name)”?",
        isPresented: $confirmingDelete,
        titleVisibility: .visible
      ) {
        Button("Delete Profile", role: .destructive) {
          if let index = store.profiles.firstIndex(where: { $0.id == profile.id }) {
            store.deleteProfiles(at: IndexSet(integer: index))
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          "This removes \(profile.name)\(profile.carriesLevels ? " and its saved levels" : "") from your profiles. This can't be undone."
        )
      }
    }
  }

  private var detail: String {
    let count = profile.entries.count
    let noun = count == 1 ? "app" : "apps"
    var text = "\(count) \(noun), " + (profile.savedContentsPhrase.map { "saved \($0)" } ?? "group only")
    if store.preferences.defaultProfileID == profile.id {
      text += ", applied at startup"
    }
    return text
  }
}

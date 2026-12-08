import SwiftUI
import WavesAudioCore

/// One app's volume slider, wired to the store. The main window and the menu bar
/// both use it, so a drag, its undo mark and its level behave the same.
///
/// Keep the `liveLevels` read in this leaf view: a row that reads it re-runs its
/// whole body on every level poll.
struct AppVolumeSlider: View {
  @Environment(AppStore.self) private var store
  let app: AudioApp
  let semantics: MixerControlAccessibilitySemantics

  var body: some View {
    LevelSlider(
      volume: app.desiredVolume,
      level: store.liveLevels[app.logicalID]?.sourcePeak,
      color: AppColorStore.shared.color(for: app.bundleID),
      isMuted: app.isMuted,
      previousVolume: store.volumeUndoTarget(for: app),
      label: semantics.label,
      valueDescription: semantics.value,
      help: semantics.help,
      onChange: { store.setDesiredVolume($0, for: app) },
      onEditingChanged: { isEditing in
        if !isEditing { store.commitDesiredVolume(for: app) }
      }
    )
    .accessibilitySortPriority(semantics.sortPriority)
    .disabled(!semantics.isEnabled)
  }
}

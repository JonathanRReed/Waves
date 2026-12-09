import SwiftUI
import WavesAudioCore

struct HelpView: View {
  @Environment(AppStore.self) private var store

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        header
        section("Basics") {
          bullet("Drag an app's slider to set its volume. Double-click the knob to set it to 100%.")
          bullet("After a drag, click Back to the previous percentage to undo that change.")
          bullet("Click the speaker to mute an app. Option-click to hear only that app. Option-click again to end solo.")
          bullet("Open Playing in the sidebar to find apps that are making sound or just stopped.")
          bullet(
            "Right-click an app, or use its More button, to pin it, pick its output, give it a shortcut or exclude it from Waves"
          )
          bullet("Waves also runs in the menu bar, so you can mix without opening the window")
          bullet(SystemSettingsDestination.audioCaptureInstructions)
        }
        profiles
        sound
        calls
        shortcuts
        automation
        waveLink
        troubleshooting
      }
      .padding(24)
      .frame(maxWidth: 720, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .topLeading)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Waves Help")
        .font(.title2.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
      HStack(spacing: 10) {
        Button("What’s New") {
          store.showWhatsNew()
        }
        Button("Take the Mixer Tour") {
          store.startGuidedMixerTour()
        }
      }
    }
  }

  private var profiles: some View {
    section("Profiles") {
      bullet("A profile is a group of apps, with or without saved levels")
      bullet(
        "Make one with the + beside Profiles in the sidebar. Save Current Mix, there or in the menu bar, saves what you hear now"
      )
      bullet(
        "A profile with saved levels has an Apply Levels button. Reset Mix then puts every app’s level back. It does not undo EQ or outputs"
      )
      bullet("Saved EQ and outputs are optional. An output that isn’t connected is skipped")
      bullet("Right-click a profile to apply it at startup or export it. Import in Settings > Profiles")
    }
  }

  private var sound: some View {
    section("Sound") {
      bullet(
        "Open Sound in the sidebar to edit the All Managed Audio curve or an app's curve. Hover over or select a mixer row to open Equalizer or Boost. In the menu bar, use the row's More menu."
      )
      bullet(
        "Adaptive Mix changes levels for you while several apps play. It never pauses or mutes, and your own levels stay as you set them"
      )
      bullet(
        "In Sound, give each app a content type and a priority: Foreground, Normal, Background or Never Adjust"
      )
      bullet(
        "Sidechain Focus decides which app is in front: your priorities, the app you’re using, or both"
      )
      bullet("Lecture and meeting apps need actual speech before other apps are turned down")
    }
  }

  private var calls: some View {
    section("Muting media during calls") {
      bullet(
        "Turn on Mute media during calls in Settings > Mixer. Music and video apps unmute when the call ends"
      )
      bullet(
        "When a call app is in front: works with Zoom, Teams, Webex and FaceTime. Switching to another app unmutes media, and browser calls aren’t detected"
      )
      bullet(
        "When a chosen app is using the microphone: pick the apps you take calls in. Media stays muted whichever app is in front"
      )
      bullet(
        "Waves never listens to the microphone. It only asks macOS which apps are using it"
      )
    }
  }

  private var shortcuts: some View {
    section("Keyboard shortcuts") {
      Text(
        "Anywhere, once turned on in Settings > Shortcuts & Automation. You can record your own there, including shortcuts for one app."
      )
      .foregroundStyle(.secondary)
      globalShortcutRow("Increase the front app’s volume", .frontmostVolumeUp)
      globalShortcutRow("Decrease the front app’s volume", .frontmostVolumeDown)
      globalShortcutRow("Mute the front app", .frontmostMute)
      globalShortcutRow("Show Waves", .showMixer)

      Text("In the mixer window, on the selected app.")
        .foregroundStyle(.secondary)
        .padding(.top, 6)
      shortcutRow("Select an app", "↑ ↓")
      shortcutRow("Mute", "Space or M")
      shortcutRow("Volume", "= and -")
      shortcutRow("Hear only this app", "S or ⌥-click Mute")
      shortcutRow("Boost, pin", "B, P")
      shortcutRow("Equalizer, output", "E, O")
      shortcutRow("Recover routes after recovery has stopped", "R")
      shortcutRow("Refresh app list", "⌘R")
      shortcutRow("New profile", "⌘N")
      shortcutRow("Save current mix", "⇧⌘S")
      shortcutRow("Settings", "⌘,")
    }
  }

  private var automation: some View {
    section("Automation") {
      Text(
        "Both are off until you turn them on in Settings > Shortcuts & Automation. APP_ID is the app’s bundle identifier, such as com.spotify.client."
      )
      .foregroundStyle(.secondary)

      VStack(alignment: .leading, spacing: 4) {
        Text("waves://set-volume?app=APP_ID&volume=0.5")
        Text("waves://mute?app=APP_ID&muted=true")
        Text("waves://toggle-mute?app=APP_ID")
        Text("waves://set-boost?app=APP_ID&boost=2")
        Text("waves://apply-profile?name=Focus")
        Text("waves://refresh")
      }
      .font(.system(.callout, design: .monospaced))
      .textSelection(.enabled)

      bullet("A profile applied by a link never moves an app to another output")
      bullet(
        "External control lets local tools, including wavesctl in Waves.app/Contents/Helpers, read and change your mix. It never opens a network port"
      )
      bullet("The Stream Deck companion is a separate download")

      Link(
        "Recipes for the Shortcuts app",
        destination: URL(string: "https://github.com/JonathanRReed/Waves/blob/main/docs/SHORTCUTS.md")!
      )
    }
  }

  private var waveLink: some View {
    section("Elgato Wave Link") {
      bullet(
        "While Wave Link is mixing, Waves sends volume and mute to each app’s own Wave Link channel. Boost, EQ and output stay in Wave Link"
      )
      bullet(
        "Give each app its own software channel in Wave Link and add it to the mix you listen to. Setup steps and Test Connection are in Settings > Mixer"
      )
      bullet(
        "An app on a shared channel can move to a free one when you change its level, if both channels have the same mix settings"
      )
      bullet("If you choose Elgato Wave Link as the per-app controller, adjust apps in Wave Link")
    }
  }

  private var troubleshooting: some View {
    section("Troubleshooting") {
      problem(
        "No apps are listed",
        "Play something, press ⌘R, or turn on Show system processes in Settings > Mixer."
      )
      problem(
        "A slider does nothing, or the app goes silent",
        "Check the audio permission described under Basics, then quit and reopen Waves."
      )
      problem(
        "An app’s audio stopped being controlled",
        "Choose Recover All Routes in the mixer banner or Recover Routes in Settings > Diagnostics."
      )
      problem(
        "An app that never plays sound shows an error",
        "Choose Exclude from Waves in its More menu."
      )
      problem(
        "One app changes another’s volume with Wave Link",
        "They share a channel. Create a separate channel for one of them in Wave Link and add it to your listening mix."
      )
      problem(
        "A keyboard shortcut does nothing",
        "Check that shortcuts are on. A combination another app owns is shown in orange. An app shortcut needs that app to be running."
      )
      Button("Report a Problem…") {
        store.reportProblem()
      }
      Text(ProblemReport.explanation)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
        .padding(.bottom, 4)
      Text(title)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
      content()
    }
  }

  /// Names the chord actually bound to an action, or says plainly that there
  /// isn't one — a blank would read as a rendering bug.
  private func globalShortcutRow(_ title: String, _ action: HotkeyAction) -> some View {
    let binding = store.preferences.hotkeys.bindings.first { $0.action == action }
    return shortcutRow(title, binding?.displayString ?? "Not set")
  }

  private func shortcutRow(_ action: String, _ keys: String) -> some View {
    HStack {
      Text(action)
      Spacer()
      Text(keys)
        .font(.system(.body, design: .monospaced))
    }
    .accessibilityElement(children: .combine)
  }

  /// A hang-indented bullet so wrapped lines align under the text, not the dot,
  /// and VoiceOver reads the sentence rather than a literal "bullet" prefix.
  private func bullet(_ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text("•")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(text)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func problem(_ title: String, _ fix: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.subheadline.weight(.semibold))
      Text(fix)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}

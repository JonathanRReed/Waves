---
name: Waves
description: Native macOS per-app volume mixer.
colors:
  night-ink: "#08101c"
  deep-graphite: "#050913"
  shadow-blue: "#03050a"
  glass-highlight: "#ffffff1f"
  glass-lowlight: "#ffffff08"
  hairline: "#ffffff17"
  signal-cyan: "#00ffff"
  warning-amber: "#ff9500"
  error-red: "#ff3b30"
typography:
  body:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, system-ui, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.35
  title:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, system-ui, sans-serif"
    fontSize: "15px"
    fontWeight: 600
    lineHeight: 1.25
  label:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, system-ui, sans-serif"
    fontSize: "11px"
    fontWeight: 600
    lineHeight: 1.2
rounded:
  compact: "14px"
  card: "22px"
spacing:
  xs: "6px"
  sm: "10px"
  md: "14px"
  lg: "24px"
components:
  button-icon:
    backgroundColor: "{colors.glass-lowlight}"
    textColor: "{colors.signal-cyan}"
    rounded: "{rounded.compact}"
    padding: "6px"
  panel:
    backgroundColor: "{colors.glass-lowlight}"
    textColor: "{colors.glass-highlight}"
    rounded: "{rounded.card}"
    padding: "{spacing.md}"
---

# Waves design

Waves uses native macOS controls and flat lists in the mixer, the menu bar and Settings. The window, sidebar and toolbar use system materials. Hairlines separate rows. Keep content clear of glows, layered blur and individual row cards.

## Color and motion

- Each app has its own slider color, derived from its bundle artwork. The track is soft when quiet and brightens where it shows signal. Leave the app icon as macOS returns it, including monochrome icons.
- Use the Waves theme accent for the mixed waveform, sidebar icons, tags, undo and selected controls. The Waves palette uses cyan as its signal color. Each app's contribution to the waveform uses that app's color.
- Muted sliders are gray and the speaker is orange. Warnings and errors also use a symbol or a sentence so color alone never carries meaning.
- Respect the chosen light, dark or system appearance. Increase Contrast strengthens edges. Reduce Motion keeps levels and route states visible without continuous animation.

## Mixer window

A row starts with the app icon and name. The slider holds the meter for a managed app. A playing app without a managed route gets an activity dot. Detect its activity without creating a tap to meter it.

Show the output, EQ and boost tags when they differ from the defaults. Reveal EQ and Boost in a fixed slot on hover or selection so the slider keeps its width. Show Connecting while Waves sets up the first route. When Waves cannot control an app, use a short sentence in the slider's place. Show the route recovery action in the mixer banner when recovery stops.

The sidebar uses one line per source or profile with a trailing count. The header output picker changes the system device. The Playing list can keep an app for a short time after it stops. Settings > Mixer controls how long it stays.

Option-click the speaker to hear only that app. Option-click again to end solo and restore the mutes Waves applied for it. A drag offers one Back to action and a tick at the previous level. Double-click the knob for 100%. A horizontal swipe that starts on the slider or an Option-scroll can adjust it while ordinary vertical scrolling moves the list.

## Menu bar

The system menu bar popover supplies the outer material. The output picker sits above the waveform. Rows are grouped with pins first, then playing and recent apps. The list reserves room for playing audio when pins take up the regular slots, and keeps apps muted by Waves available to unmute. More contains EQ, boost and other app actions. Open Waves, profiles and Settings are available at the bottom.

## Route health and accessibility

- State why an app is unavailable and offer the action that addresses it. If an output disconnects, say that Waves is no longer setting that app's volume or mute. A Wave Link conflict names Wave Link. Recovery tells the user that it rebuilds all managed routes.
- Give icon buttons names and native help. Keep keyboard focus visible. VoiceOver reads the app, the control's current value and any unavailable state.
- Arrow keys select a row in the mixer. Space and M toggle mute, = and - change volume, S toggles solo, B cycles boost, P toggles pin, E opens EQ, O cycles output, and R recovers all managed routes when the selected route has exhausted recovery. Command-R refreshes the app list.
- Draw the signal inside the slider and the component lines in the header without changing layout on each frame. The mixed line sums the component waves and soft-limits its peaks. The waveform is decorative and rests as a hairline when quiet.

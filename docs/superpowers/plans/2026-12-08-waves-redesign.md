# Waves redesign build plan, 2026-12-08

The owner settled the design on 2026-12-08. Reference renders, kept outside git:

- `/Users/jonathanreed/Downloads/Waves/dist/design-concept-2026-12-08/window.png`
- `/Users/jonathanreed/Downloads/Waves/dist/design-concept-2026-12-08/popover.png`
- `/Users/jonathanreed/Downloads/Waves/dist/design-concept-2026-12-08/prototype.swift` (throwaway renderer, do not copy its structure)

## Design rules

- Native, quiet Mac utility. Flat surfaces, hairline row separators, no row cards, no glow, no blur on content.
- Every app's slider carries that app's own colour: soft when quiet, bright where signal moves inside the track. Colour comes from the bundle artwork. The icon drawn in the row stays whatever macOS returns, including monochrome styles.
- Waves cyan (the theme accent) marks Waves' own things: the mixed wave, sidebar icons, tags, undo. This replaces the single-cyan rule in `docs/DESIGN.md`.
- Muted is grey with an orange speaker.
- No status chips on normal rows. A row Waves cannot control says why in one plain sentence. Recovery stays visible when a route is unhealthy.
- Removed from rows: the "1x" menu, the separate EQ button, the category subtitle. EQ and boost appear on hover or selection in a fixed slot, so nothing changes width.
- Removed from the window: the "Ready" badge and the Diagnostics footer when healthy.
- Sidebar rows are one line with a trailing count. The output device in the header is a picker.
- Light and dark, Increase Contrast, Reduce Motion, VoiceOver and keyboard operation all keep working.

## Small touches

- "Back to 80%": one-step volume undo per app, with a tick on the track.
- "Played 8s ago" on an app that just stopped.
- Option-click mute: hear only that app. Option-click again restores only what solo muted.
- Tags (output device, EQ, boost) only when they differ from normal.
- "Connecting" while the first adjustment of an unmanaged app takes hold.
- Double-click the knob for 100%. Scroll to adjust only with a horizontal-dominant swipe that starts on the slider, or Option plus wheel, so scrolling the list never changes a volume.
- A playing app always gets a menu bar slot, even when pins fill the budget.
- Use native `.help` tooltips.

## Engine rules

- Live level exists only for apps Waves manages. Do not tap unmanaged apps to meter them. Unmanaged playing apps get a dot and no level.
- Never weaken the make-before-break route handoff or the confirmed-silence rule.
- No allocation, locks or Swift runtime calls added to the realtime callback.
- No per-frame layout work. The July CPU incident came from that.

## Rules for every worker

- Delete before you add. Remove the code and tests your change makes dead, in the same commit. No compatibility shims.
- Smallest change that does the job. No speculative abstractions or options.
- A test must fail when user-visible behaviour breaks and survive an internal rewrite. Delete tests in your area that do neither. Do not write tests that read source text or assert layout constants.
- Comments only for constraints the code cannot show. Delete comments that restate code.
- UI strings are short, plain and sentence case where macOS convention allows.
- Stay inside the files you own. If you need a change elsewhere, say so in your report.
- Never launch Waves, never run the packaged app, never push, never open a pull request.
- Build and test with `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk`. Before you commit code: build, run the tests, run `swift format lint --recursive --strict Sources Tests`, and reread your diff to simplify it.
- Commit on your worktree branch. Report the branch, the head SHA, what you changed, what you deleted, what you could not verify.

## Order and file ownership

Round 1, in parallel:

| Worker | Model | Owns | Delivers |
| --- | --- | --- | --- |
| Engine | Opus | `Sources/WavesAudioCore`, `Sources/WavesRealtimeSupport`, `Sources/Waves/Services`, `Stores/AppStore+ExternalControl.swift` | Playback of unmanaged apps noticed as it starts (Core Audio output-activity listener, not the 8 s refresh). Meter envelope that keeps peaks between reads and a pre-fader level for managed apps. No full process lookup on in-drag volume nudges. |
| Store | Opus | the rest of `Sources/Waves/Stores`, `Features/Mixer/MenuBar/MenuBarLayout.swift` | Observable state and intents for undo, last-played time, solo, connecting, route build starting at drag start, and the reserved menu bar slot. A short API summary for the UI workers. |
| Components | Sonnet | new files in `Sources/Waves/Shared/UI`, `MixedWaveformView.swift`, `WavesTheme.swift` | Slider built on `NSSlider` with the level inside its track. App colour store from bundle artwork, readable in light and dark. Waveform lines in app colours, flat, no blur. |

Round 2, after round 1 is merged:

| Worker | Model | Owns |
| --- | --- | --- |
| Main window | Sonnet | `MainWindowView.swift`, `MixerRowView.swift`, `RouteHealthPresentation.swift` |
| Menu bar | Sonnet | `MenuBarMixerView.swift`, `Features/Mixer/MenuBar/*` |
| Sound and Settings | Sonnet | `SoundWorkspaceView.swift`, `Sources/Waves/Settings`. Labelled switches, icon chips that fit, Settings sidebar that does not truncate, same flat language. |

Round 3: a cleanup pass (dead code, weak or stale tests, restating comments, `docs/DESIGN.md`, `CHANGELOG.md`), a tracked screenshot script for the real windows, then an independent review of the whole diff.

## Not in this work

Version bump, release, CI changes, App Intents, metering unmanaged apps.

## Quality program, added the same day

The owner widened the goal: make the whole product measurably better with no regressions, and hunt anything that could give a user an unpleasant experience.

### What counts as better

Compare against 1.8.0 (`65d4d67`) on the same Mac, back to back, when nothing else is building. Record method, sample count and spread, not one number. Report metrics that got worse or did not move next to those that improved.

| Area | Measure |
| --- | --- |
| Responsiveness | Seconds from an app starting sound to its row showing it. Delay from a sound to the meter moving. Delay from a drag to the audio changing. Time to take control of an app on first adjustment. Launch to first usable window. |
| Cost | CPU with the window visible, hidden and idle, with one and several playing apps. Memory after a fixed run. Wakeups. |
| Correctness | Confirmed bugs fixed, each with a test or a recorded reproduction. |
| Access | Controls with a name and value in the accessibility tree. Tasks possible by keyboard alone. |
| Weight | Source lines, test lines, app size. |

### Bug rules

- Reproduce first (failing test, or exact steps and observed result), then fix the root cause.
- No speculative guards. A suspicion you cannot reproduce goes in the report, not the code.
- A change that could regress audio handoff, muting or persisted data needs a test that would catch it.

### Gates before this work is called done

All tests, strict format lint, `scripts/audit-realtime-callback.sh`, the Thread Sanitizer harness, `./script/build_and_run.sh --release-check`, real windows checked on screen in light and dark, and a real-audio route test on this Mac.

While several workers build at once, pass `-j 5` to `swift build` and `swift test`.

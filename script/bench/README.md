# Waves benchmark and capture harness

Compares two Waves bundles from outside the app, for the quality program in
`docs/superpowers/plans/2026-12-08-waves-redesign.md`.

```bash
# 1. Build both sides the same way (release binaries, ad hoc signed).
script/bench/build.sh 65d4d67 dist/bench-bundles/baseline HEAD dist/bench-bundles/candidate

# 2. Measure. About an hour with the defaults.
script/bench/bench.py --baseline dist/bench-bundles/baseline/Waves.app \
  --candidate dist/bench-bundles/candidate/Waves.app --loopback <UID>

# 3. Capture main window, Sound, every Settings pane and the popover, light and dark.
script/bench/shots.py --baseline dist/bench-bundles/baseline/Waves.app \
  --candidate dist/bench-bundles/candidate/Waves.app --loopback <UID>
```

`bench.py` writes `results.json` and `summary.md`; `shots.py` writes
`shots.json`, the PNGs and an `access.json` per appearance. Both default to a
new folder under `dist/`, which git ignores.
Light and dark are set through Waves's own Appearance setting; the system
appearance is left alone. The PNGs show this Mac's app list, so look before
sharing them.

## What you need

- A virtual loopback output device (one with both inputs and outputs) that is
  **not** the current default output. Pass any wrong value to `--loopback` and
  the error lists the usable UIDs.
- Accessibility, Screen Recording, Microphone and audio capture granted to
  whatever runs the script. They are checked without raising a prompt, and
  nothing is launched if one is missing.
- No Waves running. The harness refuses to start a second one.
- A Mac nobody is using. A "window visible" sample is thrown away if Waves
  stops being frontmost, and other load makes every timing meaningless.

## What it does to the Mac

- Runs a copy of each bundle, with `.bench` added to its identifier, in a
  throwaway home. The real preferences are not read or written. (`HOME` alone
  does not isolate `UserDefaults`.)
- Tells that copy to exclude every other running app.
- Plays its own test apps at -34 dBFS into the loopback only. It never changes
  the default output or any volume. A first adjustment is always a mute, so
  nothing reaches the speakers.
- Brings Waves to the front repeatedly, and puts the previous app back at the end.
- Clicks once per popover capture, because a window-style menu bar extra
  ignores accessibility presses. It waits for 2 s without input, checks that
  the point belongs to the test copy, and puts the pointer back. It may open the
  menu bar overflow to reach the item.

## Reading the results

Rounds alternate which side goes first. Events inside one launch share its
conditions, so a verdict compares one median per launch: better or worse needs
at least four launches a side and a two-sided rank-sum p below 0.05, otherwise
it says "no measurable difference". Weight and accessibility counts are exact.
With about 30 metrics, expect one verdict by chance now and then; rerun before
believing a surprising one.

Every method is written into `results.json`. Limits worth knowing:

- Sound start to row: Waves 1.8.0 notices playback on an 8 s refresh, so expect
  a wide spread from it. The start phase is randomised on purpose.
- Launch and Live-row times are found by polling the accessibility tree, so
  they can read late by one walk (0.25 to 0.45 s on a busy M4 Pro). The summary
  states the median.
- Row reaction times the first changed frame in the app's row, whether the
  meter or something else drew it.
- Slider step is an accessibility increment, not a mouse drag.
- CPU, wakeups and memory are the Waves process only.
- The accessibility count leaves out the Running list, which holds whatever
  else is open on this Mac.
- The accessibility count only knows that a name exists. Read `names` for ones
  that say nothing, such as an icon's description or a bare "More".

Not measured: delay from a real mouse drag, tasks possible by keyboard alone,
bugs fixed, and CPU spent for Waves inside `coreaudiod` or `WindowServer`.

## Files

| File | Job |
| --- | --- |
| `build.sh` | comparable bundles from two git refs |
| `bench.py` | metrics, statistics, tables |
| `shots.py` | captures and the accessibility audit |
| `lib.py` | one isolated Waves at a time, test apps, screen walk |
| `probe.swift` | accessibility, windows, loopback recorder, frame watcher |
| `tone.swift` | the quiet test app |

The screens are found by their accessibility names: sidebar rows "Running",
"Pinned", "Live" and "Sound", sliders named "Volume for <app>" and buttons
named "Mute <app>". If the redesign renames one, the run says what it could
not find; update `lib.py` and `bench.py` together.

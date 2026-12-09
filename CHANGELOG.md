# Changelog

All notable changes to Waves are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and Waves aims to use
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.9.0] - 2026-12-09

### Added
- App sliders take their color from the app's icon and show the audio level inside the track, so you can see which app is making the sound. The Playing list shows when an app went quiet.
- Option-click an app's speaker to hear only that app. Option-click again to restore the mutes Waves applied for solo.
- Click Back to the previous percentage to undo a volume drag. Double-click the slider knob to set it to 100%.
- Forget one app's saved level for the current system output without clearing Volume Memory for other apps.
- Settings > Diagnostics lists unreadable settings files and says whether Waves kept the originals.
- A row whose chosen output is disconnected says so and offers Choose Output. Choosing one keeps the app's saved level.
- When `waves://` links are off, Waves says so when one arrives and offers a Turn On button.

### Changed
- The mixer window, menu bar and Settings use flat lists. Hover over or select an app in the mixer window to show its EQ and boost controls. The Live list is now called Playing.
- With the window closed and apps playing, Waves used about 15% of a core in our 1.8.0 measurements and about 2% now. Memory with apps playing went from about 240 MB to about 80 MB. These were measured on one Mac that was busy with other work, so treat them as a rough guide.
- On macOS 27, a new app appears in Playing about a tenth of a second after it starts making sound. 1.8.0 took a few seconds.
- `wavesctl --confirm` waits for a volume or mute result. Volume and mute commands without the flag acknowledge the request as soon as Waves accepts it.

### Fixed
- Apps play correctly on outputs that are not plain stereo, such as multichannel interfaces.
- A managed app that starts a new audio process joins its existing route at once.
- Background helper processes that are not apps no longer show up as rows.
- Setup says when audio capture is denied and points to Screen & System Audio Recording > System Audio Recording Only. Waves no longer reports capture as allowed when macOS says it is not.
- Waves restores saved audio settings after an app relaunches, the output changes, or a profile is applied, and writes them in order so an older change cannot overwrite a newer one. Every unreadable settings file is kept.
- Changing an app whose saved output is disconnected no longer replaces its saved output, volume and boost with the defaults. If the route cannot be built because that output is missing, Waves says so instead of blaming permissions.
- A mute you set during a call or solo is kept when the call or solo ends.
- Keyboard shortcuts, `waves://` links, external control and the tour act on the app you meant.
- Waves reconnects to Wave Link after Wave Link restarts, and external control reports what Wave Link actually did.
- The equalizer and voice analysis no longer do work on the audio thread that could make it stall under load.
- Scripts using `wavesctl raw` can read the daemon's JSON error response with exit-on-error enabled.
- A fast burst of volume requests on one socket can proceed while an earlier route change is still running.

## [1.8.0] - 2026-11-16

### Added
- Profiles can save each app's EQ and output device as well as its levels. You
  choose both when saving. Applying a profile skips a saved output that is not
  connected and tells you which.
- Save Current Mix, in the menu bar's profile menu and the sidebar
  (Shift-Command-S), saves what is playing now as a profile in one step.
- "Mute media during calls" can detect a call when an app you choose is using
  the microphone, whichever app is in front, so calls in apps such as Discord,
  Slack or Chrome can count. It is off until you pick it in Settings > Mixer. Waves only asks macOS which
  apps are using the microphone; it never listens to, records or stores
  microphone audio and needs no new permission.
- Mixer rows show when Adaptive Mix is turning an app up or down, and by how
  much.
- Mixer rows have a visible More button for pin, output, mute shortcut and
  exclude. Menu-bar rows show when boost or the equalizer is on.
- Control socket: `apply-profile`, `refresh` and `set-boost` commands, and
  `hello` now lists the commands this version supports. See
  `docs/CONTROL_PROTOCOL.md`.
- `waves://toggle-mute` and `waves://set-boost` links.
- The `wavesctl` command-line tool ships inside Waves.app. The README shows how
  to put it on your PATH.
- `docs/SHORTCUTS.md`: Shortcuts recipes using `waves://` links and `wavesctl`,
  including applying a profile when a Focus turns on.
- Report a Problem, in the Help menu and Diagnostics, copies your diagnostics
  and opens a new GitHub issue pre-filled with only the Waves and macOS
  versions. Nothing is sent unless you submit it.
- Copy Diagnostics includes automation, shortcut, Open at Login and Adaptive
  Mix settings, whether a call is detected (only in microphone mode), and any
  Wave Link channel that did not report a valid level or mute.

### Changed
- Volume sliders follow how loud things sound: half-way is about half as loud.
  Percentages, profiles and automation values are unchanged. Keyboard,
  global-shortcut and VoiceOver volume steps follow the same curve, so each
  step is audible across the whole range.
- Adaptive Mix does only what the selected mode says. Loudness Balance no
  longer lowers other apps when one is in front.
- Loudness Balance and Speech Focus measure an app before your volume slider,
  so the slider stays where you put it and a quiet call still triggers Speech
  Focus. Loudness Balance never adds gain on top of your own boost.
- Lecture Focus keeps meeting apps in front, as its description says.
- Volume, boost and Adaptive Mix changes glide instead of jumping, and mute
  fades over about 5 ms instead of cutting.
- The call setting is now "Mute media during calls". Its notices say "Muted for
  your call" and "Unmuted after your call", and turning it off unmutes at once.
- A profile applied by a `waves://` link sets levels and EQ but never moves an
  app to another output. `wavesctl profile` and the app itself do.
- Boost set by automation follows the mixer's rules: 1x, 2x, 3x or 4x only, and
  never for excluded apps or apps whose audio Wave Link controls.
- Settings > Mixer flags a Wave Link channel that did not report a valid level
  or mute.
- The Homebrew cask declares that Waves updates itself, so `brew upgrade` leaves
  it to the in-app updater.
- Waves rebuilds an app's route when its output device changes sample rate or
  format, drops out and returns, or the Mac wakes, and only the routes that
  need it. If such a rebuild fails, a muted app stays muted.
- Automatic route rebuilds share one budget with a growing pause between
  attempts, so a misbehaving device cannot make Waves rebuild in a loop.
  Diagnostics shows the counts.
- Quitting Waves hands every app back to its own level first, then shuts down.
- Excluding several apps at once asks first.
- The menu-bar icon keeps one width, and the menu bar's "more in Waves" link no
  longer scrolls out of sight. Icon buttons and equalizer chips highlight on
  hover and press.
- The What's New card describes this release and appears once after updating.
- Release process: the long soak runs and the 30-run launch protocol are
  retired, a publication check verifies all four release channels from public
  URLs, and CI also runs the tests on macOS 15.

### Fixed
- Switching the default output no longer plays apps at their own full volume
  for a moment. Waves builds the new route silent before it retires the old
  one. Measured on a Mac through a loopback device across output switches,
  pinned outputs, quitting and sample-rate changes. Unplugging a device,
  Bluetooth changes and sleep and wake were tested only with simulated
  failures.
- A background route repair can no longer undo a newer change to an app's
  level, output or exclusion.
- A volume change made while an output move was failing no longer leaves the
  app on the old output.
- Unplugging a device that is both the default output and an app's chosen
  output moves that app in the same pass.
- A route that runs out of recovery attempts releases the app, so it plays at
  its own level instead of staying silent, and Recover Routes starts it afresh.
- Excluding an app while Waves is still building its route keeps it excluded.
- Start the control socket on macOS 15. It has been unable to start there since
  1.5.0, which stopped the Stream Deck plugin and `wavesctl` from connecting.
  The same fix applies to macOS 14, which was not run.
- A voice call is no longer turned down because a game or browser is in front,
  unless you gave the call app Background priority yourself.
- Boost together with an Adaptive Mix reduction no longer distorts: the signal
  is limited to full scale once, after every gain has been applied.
- Wave Link: wait up to 0.6 seconds for Wave Link to confirm a level change
  instead of reading it back once, the likely reason large changes snapped
  back. This has not yet been run against Wave Link itself.
- Wave Link: when a change is not confirmed, show the level and mute Wave Link
  actually has, never louder or unmuted beyond what you chose.
- Wave Link: set and confirm the destination channel's level and mute before
  moving an app onto it, refuse the move if that cannot be confirmed, and move
  the app back if the change fails afterwards.
- Wave Link: an equalizer-only change for an app Wave Link controls says EQ
  stays in Wave Link instead of reporting success.
- A profile change that a router refuses for a running app is reported as not
  supported instead of "saved for later".
- A level change made while a profile is still applying no longer sends an
  earlier app's old EQ or output back.
- One out-of-range number in the preferences file no longer resets all
  preferences.
- An automatic call mute is no longer saved as yours when you change an app's
  boost or volume during a call, and a call mute that a router applied without
  confirming is still released when the call ends.
- A media app that starts during a microphone-detected call is muted too.
- The control socket's `apply-profile` reply is no longer `ok` when a saved EQ
  or output was skipped or a newer change replaced an app's levels; it reports
  those apps as `partial` or `failed`.
- Save Current Mix waits for a profile that is still being applied.
- Changing the system clock no longer resets or refills the limits on
  automation commands.
- Lists no longer refresh on every level update while audio plays.

## [1.7.4] - 2026-11-14

### Fixed
- Keep an app-specific mute shortcut after recording it in Settings. Recording
  one removed it immediately, along with that app's volume shortcuts.
- Keep an automatic call mute out of saved profiles and the Reset Mix restore
  point, so capturing levels during a call no longer saves the mute as yours.
- Report route recovery as not ready after a refresh while Waves cannot attach
  its router listener, matching what Diagnostics shows.
- Treat a non-finite boost as no boost. It was applied as a 4x boost.
- Report silence for a level-meter buffer that contains a non-finite sample
  instead of keeping a peak from the samples before it.
- Reject URL automation profile names longer than a profile name can be.
- Guard control, automation, metering, diagnostics, and profile handling
  against non-finite volume, boost, timestamp, and duration values.
- Do not confirm a Wave Link level or mute change when Wave Link's reply leaves
  out the channel's level or mute state, or reports a level outside its range.
- Recover the URL automation quotas after the system clock moves backward.
- Release tooling: recover from a busy disk-image detach and confirm the image
  is detached before cleaning up.

### Changed
- Update Sparkle to 2.10.1.
- Describe Adaptive Mix accurately in the Sound pane and Help: Loudness Balance
  can raise a quiet app by a few decibels.
- Title the What's New card and its Help button without a version number.

## [1.7.3] - 2026-10-03

### Fixed
- Verify the connected Wave Link process before sending control commands and
  recheck its identity when a connection is reused.
- Pin the release-tag authority independently of candidate metadata.
- Keep raw CLI responses valid JSON while escaping terminal control characters.
- Keep Reset Mix available until restoring the mix and saving intent both succeed.
- Retain failed profile changes for retry and show a persistent Retry action.
- Preserve existing profiles when importing a matching name, including Unicode
  case and accent equivalents.
- Show route recovery in the final setup step without blocking optional routing.
- Open the correct app scope from menu overflow links.
- Capture fresh app icons after a process relaunch and isolate decoded cache entries.
- Bound profiler cleanup and support the compatible SDK on newer macOS toolchains.

### Changed
- Update Sparkle to 2.10.0 for current macOS updater fixes.
- Share the sorted app roster across menu sections and waveform calculations.
- Index discovery candidates before applying the existing process identity checks.
- Render the DMG background at Retina resolution and preserve its Finder layout.
- Allow local build-only verification without closing or launching the installed app.

### Known limitation
- If Chrome updates while running, quit and reopen Chrome before changing its
  audio controls. macOS may keep the old main process in a separate code clone.

## [1.7.2] - 2026-09-08

### Fixed
- Keep playing Wave Link-controlled apps in Live by tracking Core Audio playback
  separately from route ownership.
- Remove terminated Wave Link-controlled apps from Live immediately.
- Omit parameters on parameterless Wave Link requests so Wave Link 3 accepts
  the connection handshake and channel listing instead of returning Invalid params.
- Preserve mix assignments, per-mix levels, and mute settings when moving apps
  to independent channels. Leave apps in place when a safe match cannot be verified.
- Match Wave Link's whole-percent volume steps so dragging a slider does not
  report a false read-back failure.
- Explain when an app's dedicated channel has not been added to a mix.
- Add setup and troubleshooting guidance in Mixer settings and Help, including
  shared channels, silent output, connection failures, and diagnostics.
- Stop flagging a full set of dedicated channels as a setup problem.
- Exercise the real server's rejection of null parameters in the loopback tests.

Independent app volume still requires a dedicated Wave Link software channel.
Apps sharing a channel, such as Zoom and Slack, must be separated in Wave Link.

## [1.7.1] - 2026-09-05

Waves 1.7.1 build 19 is a maintenance release: security repairs from the
September 5 source scan, Wave Link bridge hardening, Sparkle 2.9.6, and
release-tooling fixes. The release owner deferred exhaustive performance
benchmarks and the physical Elgato hardware pass for this release; the
Wave Link control path remains fail-closed and covered by loopback tests.

### Changed
- Updated Sparkle to 2.9.6, which contains upstream security fixes. Testing did
  not reproduce exploitability in Waves.
- Added privacy-safe launch milestones and a repeatable comparison harness for
  measuring startup. No startup improvement is claimed before the measurements
  are complete.
- Bound the release evidence, signed tag, external Elgato receipt, and published
  files more tightly to their source revision and release authority.

### Fixed
- Preserve URL automation route provenance and reject changes that Wave Link
  owns instead of reporting them as Waves changes.
- Refuse control authority when different runtime identities claim the same
  logical app, and keep the incumbent route's controller and settings instead
  of letting a spoofed bundle identifier displace them.
- Keep automation authority on URL volume, mute and unmute commands so they
  cannot relocate channels that Wave Link owns.
- Bound Wave Link metadata reads and JSON-RPC responses: regular files up to
  64 KiB only, one deadline per request, 64 messages and 4 MiB per response,
  and socket closure on timeout or cancellation.
- Coalesce Core Audio device-change notifications into a bounded mailbox so a
  burst cannot queue unbounded tasks or UI refreshes.
- Record the confirmation event when a first control request finds the route
  already in the requested state.
- Strip terminal control characters and escape sequences from app-supplied
  text before `wavesctl` prints it.
- Release tooling: disable Git replacement objects in the release launcher, and
  make the phase runner finish TERM-resistant descendants and report cleanup it
  cannot confirm instead of claiming success.
- Bound the local control listener's self-check and backlog handling so a stalled
  or saturated check cannot hold shutdown work indefinitely.
- Stage DMG and publication work in private directories, retain failed DMG
  workspaces when detach fails, and publish completed files transactionally.

## [1.7.0] - 2026-09-01

Waves 1.7.0 build 16 is about running well next to Elgato Wave Link and being
a lighter process: it fixes the Wave Link control path that could not find
Wave Link 3's control port, stops two sources of Core Audio churn that could
destabilize other audio apps, and cuts idle and per-gesture CPU work across
the app.

### Added
- **Test Connection** in Settings › Mixer: a read-only check that discovers
  Wave Link 3's control port, performs the handshake, and lists its channels
  with how many software channels are free, so "Wave Link is not running" and
  "every channel already holds an app" are distinguishable without logs.
- A **Wave Link bridge** check in Diagnostics and a matching section in the
  diagnostics export (endpoint, Wave Link version, channel layout, last
  error).

### Fixed
- Find Wave Link 3's control port on real installs. Wave Link 3 chooses an
  ephemeral port at every launch and the macOS location of its port file is
  undocumented, so the previous file-then-scan discovery could fail outright
  and leave every app uncontrollable while Wave Link ran. Waves now asks the
  kernel which ports the code-signature-verified Wave Link process is
  listening on and accepts only a port that answers the Wave Link 3
  handshake. No `lsof` process is spawned any more.
- Stop conferencing auto-pause from silently moving apps between Wave Link
  channels. Automation may mute an app that already has its own channel and
  is refused honestly otherwise; only your own level change relocates an app.
- Keep the Wave Link control socket open briefly after a change so a slider
  drag reuses one connection, and skip the notifications Wave Link pushes on
  the same socket instead of treating them as replies.
- Explain Wave Link states in plain language in mixer rows, the route badge,
  Settings, and Help, and name the app rather than its bundle identifier when
  no free Wave Link channel is available.
- Feed the per-app IO proc only the tap's input stream. An aggregate device
  carries every stream of its output device, so a device that also records
  (USB headsets, microphones with a headphone jack, audio interfaces,
  virtual devices) put its input stream ahead of the tap's; every IO cycle
  was then a geometry mismatch, the app was silenced, and Waves held the
  device's input open. The device's own input streams now stay disabled for
  the IO proc and the callback addresses the tap's buffers by offset.
- Bound geometry-mismatch recovery. A rebuild now has to render clean for a
  full second before it counts as recovered; a mismatch that returns sooner
  backs off and gives up after three attempts, releasing the tap so the app
  is audible again. Previously a persistent mismatch destroyed and recreated
  the tap and aggregate device four times a second for as long as the app
  ran, with every other audio client on the Mac watching the device list
  change twice per cycle.
- Stop re-probing audio-capture authorization on the 8-second session
  refresh and on every device-change event. The probe is a system-wide tap
  that every audio client observes being created and destroyed; it now runs
  at startup, on an explicit diagnostics refresh, and on Recover Routes.
- Coalesce overlapping device-change passes and ignore the inventory events
  Waves's own private aggregates raise, so a default-output change no longer
  rebuilds every route twice, and a route pinned to a device that did not
  change keeps its live tap instead of dropping out.
- Remove the verified-router hot path from the level tick. The router check
  ran a full code-signature validation on every audio-playing process, twice,
  four times a second (roughly ten milliseconds per process per check). It now
  reads each process's published bundle identifier from Core Audio, validates
  only a process that claims to be Wave Link, caches the verdict for that
  process lifetime, and runs only on ticks that re-observe conflicts.

### Changed
- A slider nudge mid-drag, an automation step, or a startup restore row no
  longer rewrites the session file, rebuilds the diagnostics checklist, or
  re-reads the login item over XPC; the committing change does that once.
- Icons are captured only for apps that can become mixer rows, not for every
  helper and agent process on each 8-second pass.
- Adaptive Mix drops to its idle cadence after two seconds of silence across
  managed apps and returns to the fast cadence on the first audible pass.
- The header waveform and row meters cap at 60 frames a second in the
  frontmost window instead of following a 120 Hz display.
- Level ticks invalidate only each row's meter, not the whole row.
- The control-socket state broadcast is built only while a client is
  connected.

## [1.6.1] - 2026-08-26

Waves 1.6.1 build 15 is a maintenance release: it makes Waves coexist
correctly with Elgato Wave Link regardless of which Wave Link generation is
installed, and cleans up internal structure without changing behavior.

### Added
- Choose Waves or Elgato Wave Link as the ordinary per-app audio controller
  while both apps remain open. Changes persist and rebuild routes immediately.
- Disable Wave Link compatibility when using a custom routing workaround. This
  bypasses all Wave Link-specific ownership and mixed-output safeguards.

### Fixed
- Treat verified active Wave Link output as a global single-owner boundary,
  including idle apps and browser or Electron helper processes, so Waves never
  leaves a second renderer attached and doubles audio.
- Let Waves send per-app volume and mute changes through a dedicated Wave Link
  software channel, with read-back confirmation and no fallback renderer when
  Wave Link cannot guarantee independent control.
- Verify that Wave Link's signed Elgato process owns the loopback control port
  before sending any app or channel command.
- Discover Wave Link 3's per-launch control port from its published
  `ws-info.json`, falling back to the documented scan range, and accept the
  interface revision current Wave Link 3 releases actually report.
- Recognize legacy Wave Link 1.x and 2.x installs, which use a different
  bundle identifier, so they receive the same monitoring-only protection
  against duplicate audio. The control bridge stays Wave Link 3-only and
  fails closed for older generations.
- Serialize Wave Link bridge writes and close the control socket after each
  sequence, so rapid volume drags cannot interleave replies or leave Wave
  Link out of sync with what Waves reports.
- Yield a stale bridge result when Wave Link quits while a change is in
  flight and Waves reclaims the route, so a live Waves route is never
  mislabeled as Wave Link-managed.
- Keep Wave Link settings changes from claiming untouched or excluded apps
  when the conflict later clears.
- Refuse boost, equalizer, and output-routing changes for Wave Link-managed
  apps instead of reporting them applied.
- Stop reporting apps such as Zoom as managed when Wave Link can send a parallel
  copy around the Waves route. Compatibility mode now yields the route, while
  the explicit compatibility opt-out remains available for custom routing.
- Request Wave Link's cryptographic signing metadata when verifying its live
  process, allowing compatibility mode to recognize the signed router reliably.
- Keep onboarding primary button labels legible by removing a second
  onboarding-wide accent tint from the already themed setup flow.
- Keep local builds working on machines with either supported macOS 26 SDK
  layout.

### Changed
- Split the two largest source files (the app store and the audio backend)
  into focused per-responsibility files with no behavior change.
- Documented the Wave Link loopback control connection, its code-signature
  verification, and the opt-in control socket in the privacy and security
  policies.

## [1.6.0] - 2026-08-16

Waves 1.6.0 build 14 turns the menu-bar panel into a compact Quick Mixer and
includes updater maintenance for the public release.

### Changed
- Rebuilt the menu-bar panel as a 372-point quick mixer with one seven-app
  budget across pinned, playing, and recent apps. Excluded apps stay in the
  main window instead of occupying disabled menu rows.
- Moved boost, equalizer, per-app output, shortcut, pin, exclusion, and route
  recovery actions into each row's More menu, leaving volume and mute directly
  accessible in a two-line row.
- Put output and profile selection on one compact line, show the mixed waveform
  only while audio is active or settling, and keep Launch at Login in General
  Settings instead of the quick mixer footer.
- Let the system menu-bar window own its outer material instead of layering a
  second custom blur and dark rectangle inside it.

### Fixed
- Cap the entire quick mixer rather than each section independently, preventing
  long app histories from pushing the footer beyond a compact display.

### Security
- Updated Sparkle to 2.9.5, including additional updater patch-path hardening.

## [1.5.0] - 2026-08-10

Waves 1.5.0 build 13 is a reliability release for audio routing, automation,
state recovery, onboarding, accessibility, and the release pipeline.

### Added
- A guided first-run setup with clear local-processing context, focused
  readiness steps, an optional mixer tour, and an immediate End Tour action.
- Verified Wave Link coexistence using trusted code identity and observable
  Core Audio activity, with monitor-only explanations for routes Waves yields.
- A separate protocol version 1 Stream Deck companion compatibility path.
- Route-health diagnostics, geometry-recovery status, and focused Settings
  panes for general, mixer, profiles, shortcuts and automation, and diagnostics.
- Canonical release metadata plus shared quality, evidence, and release gates.

### Changed
- Route teardown, process matching, router observation, persistence, shutdown,
  and AppStore coordination now use bounded, explicitly owned lifecycles.
- Control socket writes retain partial output under backpressure and apply
  handshake, idle, queue, and connection limits without breaking protocol 1.
- Swift sources use the checked-in two-space formatting contract, and shipped
  implementation plans are retained as archived historical evidence.

### Fixed
- Device-change conflicts no longer appear as false route failures, renderer
  teardown cannot silently restore duplicate audio, and callback geometry
  changes rebuild asynchronously instead of doing control work in realtime.
- Disabled URL automation is inert before activation, hotkey recording is safe,
  socket replies are complete, and wavesctl reports bounded transport failures.
- Schema-1 state survives additive upgrades, empty migrations use explicit
  markers, automatic conferencing mute stays session-only, and shutdown reports
  use canonical identifiers with a bounded completion window.

## [1.4.4] - 2026-08-03

A fail-open audio-routing patch for reliable coexistence with Elgato Wave Link.

### Fixed
- Never wrap Wave Link's mixed output in a Waves renderer. One incompatible
  nested route could otherwise mute every application carried by the personal
  mix at once.
- For ordinary apps, treat Wave Link as a competing router only while it has a
  live audio stream. Merely opening or focusing Wave Link no longer tears down
  unrelated Waves routes.
- Release a process tap's hardware mute before stopping its renderer. If Core
  Audio refuses to stop, keep the renderer and callback state alive so the app
  remains audible while teardown is retried.
- Stop teardown at the first failed native dependency instead of destroying an
  aggregate device or process tap beneath a possibly live callback. Failed
  callback owners remain retained through shutdown to prevent late access to
  released state.

### Performance
- Start managed-route IO immediately instead of asking Core Audio to wait for
  the tapped application to emit its first audio buffer.
- Skip the four-times-per-second competing-router scan when Waves has no managed
  renderers to suspend.

## [1.4.3] - 2026-08-03

A compatibility patch for Macs that use Elgato Wave Link 3.

### Fixed
- Detect when Wave Link is actively routing app audio and leave those upstream
  sources untouched instead of creating a second process-tap renderer. Existing
  Waves routes are released, and new route attempts explain that Wave Link must
  be closed first, preventing every source from playing twice with a delay.

## [1.4.2] - 2026-08-03

A reliability and security patch for real app audio routes and local control.

### Fixed
- Stop nested audio helpers such as Zoom's `caphost.app` from appearing as a
  second mixer source while their audio is already attributed to the parent
  app. This removes the delayed duplicate copy heard when Waves managed both
  `caphost` and `zoom.us` at once.
- Stop a delayed volume-drag update from rebuilding a route after that app is no
  longer managed.
- Show warm-start progress while the restored mixer is becoming ready.
- Make the external-control listener nonblocking so a client connection cannot
  freeze the main actor while the accept backlog is drained.

### Security
- Attribute audible helper processes by their actual enclosing app bundle path,
  not a self-declared bundle identifier.
- Rate-limit control requests before full JSON decoding while preserving a
  request ID through a bounded top-level prefix scan.
- Validate Core Audio string property sizes before writing into fixed-size
  destinations.
- Pass manually dispatched release tags through the workflow environment before
  shell validation, avoiding direct expression interpolation in the script.

## [1.4.1] - 2026-07-29

Keyboard shortcuts you choose yourself, and one less permission to think about.

### Added
- Set your own keyboard shortcuts in Settings ▸ Shortcuts. Click a shortcut to
  record a new one; press Delete while recording to remove it. The three that
  used to be fixed — ⌘⌥↑, ⌘⌥↓, ⌘⌥M — are still there, and are now yours to
  change.
- Control one specific app from anywhere, whatever app is in front: mute, volume
  up, volume down. The app you most want a shortcut for is rarely the one you
  are looking at. Add them in Settings ▸ Shortcuts, or right-click an app in the
  mixer and choose Assign Mute Shortcut. Nothing is assigned by default, so
  nothing collides with your launcher or key remapper, and hyper (⌃⌥⇧⌘)
  combinations record correctly.
- Bind an app that isn't running. **Choose App…** in Settings ▸ Shortcuts picks
  any installed app, so "mute Spotify" no longer means launching Spotify first.
- Add a Show Waves shortcut. In a full-screen game, call, or editor the menu bar
  is hidden, which left a menu-bar app with no way in at all.
- Say so when a combination is already taken, while you are still recording it —
  naming the Waves shortcut that holds it, or reporting that macOS or another
  app got there first. A shortcut the system refuses now shows in orange in
  Settings instead of sitting there looking like it works.

### Changed
- Global shortcuts no longer need Accessibility permission, and Waves no longer
  asks for it or checks whether you granted it. It registers only the exact
  combinations you assign, through the system, and never observes any other
  keystroke. The Accessibility rows in first-run setup, Setup Repair, and
  Diagnostics are gone — they were asking for something Waves does not use.
- Global shortcuts now consume the keystroke. ⌘⌥M used to mute the app in front
  **and** pass the same keys through to it, firing whatever that app had bound.

### Fixed
- Hold a volume shortcut to ramp, instead of pressing it eight times to get from
  100% to 20%.
- Sort the app list without re-folding every name on every comparison. Three of
  the four sort modes did, several times a second, and the VoiceOver rotor
  rebuilt the entire sorted roster once per app on every level tick.
- Answer a rate-limited or oversized control-socket request with the id it came
  in on, so a client can tell which request was refused instead of waiting out
  its timeout.

## [1.4.0] - 2026-07-28

Everything in 1.3.1 below, plus the start of external control. 1.3.1 was never
published, so this release carries both.

### Added
- Allow external control (Settings ▸ Shortcuts ▸ Automation, off by default).
  Waves can accept commands from other software on your Mac — reading which apps
  it manages, and changing their volume and mute. It listens on a private socket
  that only your user account can reach; it is never on the network, and no
  other Mac can see it. This is the foundation the Stream Deck plugin will use.
- Add `wavesctl`, a small command-line tool for the same thing. `wavesctl apps`
  lists what Waves manages; `wavesctl toggle <app>` mutes one.

## [1.3.1] - 2026-07-28

A refinement release. No new features — Waves does the same things, using a
small fraction of the energy, and tells you more when something goes wrong.

### Fixed
- Stop Reset Mix from taking over every running app. Applying a profile
  snapshotted the levels of *every* app on screen, so pressing Reset Mix sent a
  volume change to all of them — building an audio tap and a private device for
  apps you had never touched, and remembering that choice on every later launch.
  It now snapshots only the apps Waves actually manages.
- Stop rebuilding a working audio route every six seconds. Waves decided a route
  had died when it stopped hearing sound through it — but an app can hold its
  audio open and send silence indefinitely: a call with nobody talking, a stream
  between cues, a paused game. Each false alarm tore down and rebuilt that app's
  audio tap, with a small dropout every time, and then did it again six seconds
  later, forever. Waves now checks whether the route is still running rather than
  whether it is loud.
- Stop Waves from burning CPU in the background. Left running with one app
  routed, Waves kept redrawing its waveform and level meters at full display
  rate for as long as audio was playing — even with its window behind another
  app, minimized, on another Space, or closed entirely. Over a long session that
  was roughly two saturated processor cores, a warm machine, and a loud fan.
  Waves now stops drawing the moment nothing of it is on screen, and eases off
  to half rate when its window is visible but not the app you are using.
- Redraw the level meters without re-laying out the window. Each meter used to
  animate by resizing itself, which forced macOS to re-measure the entire window
  on every frame, for every playing app at once. The meters now paint directly,
  so the cost stays proportional to what is actually visible.
- Stop polling audio levels for windows nobody can see. The three-times-a-second
  level poll kept running while Waves was hidden, because the signal it used to
  detect "hidden" never fired for a window that was merely covered.
- Let Adaptive Mix rest. It woke ten times a second whenever it was switched on,
  even with nothing routed through Waves and therefore nothing to balance or
  duck. It now idles until there is real work, and stops rewriting gain values
  that have not changed.
- Stop logging normal app churn as a warning. Quitting an app while Waves was
  looking at it produced a Core Audio "bad object" warning, dozens per session,
  which buried the failures that actually matter. Those are now recognized as
  ordinary lifecycle events; genuine device, permission, and property failures
  are still reported.
- Stop re-checking audio permission the hard way. Waves confirmed its recording
  permission by creating and destroying a system-wide audio tap — twice every
  eight seconds, for as long as it was open, even while a working route was
  already proving the permission was granted. A tap that failed to clean up was
  also abandoned; those are now retried.
- Stop re-encoding every app's icon every eight seconds. The result was thrown
  away each time.
- Keep the menu-bar icon honest. It reported "muted" whenever any app was muted,
  even with something else audibly playing — directly above a panel that read
  "1 app playing" — and its VoiceOver label said the same. Playing now wins;
  "muted" appears only when nothing is audible. The icon, its spoken label, and
  the panel header now come from one shared answer.
- Stop losing a profile member you can't get back. Unticking an app that wasn't
  running made its row disappear from the profile editor entirely, with no way to
  re-tick it, and Save then wrote the profile without it.
- Keep the equalizer card pointed at something real. Excluding the app it was
  editing left the card attached to a stream Waves no longer touches.
- Stop resetting an Adaptive Mix choice. Turning Adaptive Mix off and back on
  rewrote a deliberate Speech Focus or Loudness Balance selection to Both. Waves
  now restores the mode you picked, including across a restart.
- Adaptive Mix no longer takes its cue from the app list's display settings —
  hiding system processes could change which streams got turned down.
- Say "No Results" when a search matches nothing, instead of "No Running Apps",
  and offer to clear the search.
- Help ▸ Waves Help now opens Settings on the Help page rather than General.
- Flush each saved file independently when quitting. One failure used to abandon
  the other three, so a single bad write could discard your session, profiles,
  and device presets — and the error named none of them.
- Keep trying to release audio resources a first teardown could not. A tap left
  behind keeps its app silent, and nothing used to retry it.
- Don't start the update checker inside the test suite, where its scheduled check
  could raise a dialog no one can answer and hang the run.
- Keep a profile member visible if its app quits while the profile editor is
  open. Its row used to disappear, and Save then wrote the profile without it.
- Don't report the last clean quit as though it described a crash. The shutdown
  record is written only on a normal quit, so after a force quit or a system kill
  the previous quit's "clean" result was shown as if it were the crash's. Waves
  now consumes the record at launch, and honestly reports nothing when there is
  nothing to report.
- Sort app names the way a person would read them. The faster sort added in this
  release compared raw character values, which pushed accented names ("Ätna")
  after every unaccented one. Names now fold accents as well as case, all four
  sort orders agree, and apps sharing a name no longer swap places between
  refreshes.
- Stop clearing "pause music for conferencing" behind your back. Turning that on
  downgrades Adaptive Mix from Both to Loudness Balance; switching Adaptive Mix
  off and on then restored Both, which silently turned the setting back off.
- Reset the adaptive engine when nothing is routed, so a returning route starts
  clean instead of resuming from stale ducking.
- Show the previous shutdown's persistence errors and the running build's source
  revision in the diagnostics report. Both were recorded but never printed.
- Say "Try a different search term" only when the query is a real search — a
  whitespace-only query made the empty state's heading and message disagree.

### Added
- Record what happened during shutdown. If cleanup finishes in a degraded state,
  Waves now writes exactly which stage failed and with what status to
  `~/Library/Application Support/Waves/Diagnostics/last-shutdown.json`, before it
  exits. The next launch reads it back into the diagnostics report. Previously a
  degraded shutdown said only that it was degraded, and the detail was gone with
  the process.
- Include the source revision in the diagnostics report, so a bug report names
  the exact build it came from.

## [1.3.0] - 2026-07-20

### Added
- Add Reset Mix. Applying a profile with saved levels now remembers how every
  app was set first, and one click in the toolbar or menu bar puts everything
  back. Apply Meeting for the call, reset when it ends.
- Add a default profile. Right-click a profile and choose Apply at Startup (or
  pick one in Settings > Profiles) and Waves applies its levels every time it
  starts.
- Add an About window with the version number, an update check, and links to
  the website, source, and privacy policy.
- Show live processing in the wave visualizer: streams shaped by an equalizer
  gain visible texture, streams held back by Sidechain Focus ride lower at
  their real reduced level, and small EQ and Focus chips name what's active.

### Changed
- Merge the two equalizers into one Equalizer card in Sound. It edits the
  shared All Managed Audio curve or any single app, switched with one chip
  row that also marks which streams have EQ on. The per-app side panel is
  gone, along with its overlap problems in small windows.
- Reorganize Settings into General, Mixer, Profiles, Shortcuts, Setup,
  Advanced, and Help. Each sidebar row says what it contains, related
  settings live together, and the update check appears in Settings, the app
  menu, and the About window.
- Rewrite descriptions across the app in plain language with concrete
  examples.

### Fixed
- Reserve headroom for the real combined EQ curve instead of only the
  largest single band. Stacked boosts on neighboring bands could previously
  exceed the reserve and clip loud audio.
- Keep clipping protection in place until an EQ change has fully faded in,
  instead of releasing it about 20 ms early.

## [1.2.1] - 2026-07-20

### Fixed
- Load the in-app logo from the packaged application resources without relying
  on SwiftPM's build-directory fallback. Fresh downloads now launch correctly
  on Macs that do not have the Waves source checkout.
- Run packaged-app smoke tests with access to local Swift build artifacts
  denied, preventing clean-machine resource failures from passing release QA.

## [1.2.0] - 2026-07-20

### Added
- Add a dedicated Sound workspace with Managed Audio EQ for every stream routed
  through Waves, including Simple and Advanced bands, presets, and combined
  clipping protection when per-app and managed equalizers are stacked.
- Add content-aware app policies for Lecture or Voice, Meeting, Music, Video or
  Media, Game, and Other, with Foreground, Normal, Background, and Never Adjust
  priorities.
- Add Sidechain Focus with Assigned Priorities, Follow Front App, and Smart
  Hybrid modes. Smart Hybrid promotes an audible frontmost app by one priority
  tier while preserving explicit priorities as guardrails.
- Add Lecture Focus, Media First, Balanced, and Custom adaptive strategies for
  common mixes such as a clear lecture over background music or media over a
  low-priority meeting.
- Add independent Waves and Graphite palettes, each available in System, Light,
  and Dark appearance modes.
- Add a four-stage guided setup for privacy, audio readiness, common preferences,
  and a final configuration summary.
- Add Setup & Repair with live checks, direct links to the matching macOS privacy,
  Accessibility, Login Items, and Sound panes, route recovery, and a non-destructive
  Redo Guided Setup flow.

### Changed
- Replace the app icon with the new cyan wave identity across the app bundle,
  Finder, Dock, and distribution image.
- Redesign the mixer, inspector, settings, menu bar, and shared surfaces around a
  quieter native visual system with consistent themed fills, strokes, selection,
  and status colors.
- Replace the single legacy adaptive role with independent content type and
  priority policies while migrating existing Auto, Voice, Media, and Ignore
  choices.
- Process adaptive focus from transient local activity and speech measurements.
  Waves never records or exports audio samples and never pauses or mutes apps for
  Sidechain Focus.
- Treat persisted backend capability status as unprobed until the live backend
  refreshes it, preventing stale permission and route-health claims at launch.

### Fixed
- Reserve combined EQ headroom before processing so stacked boosts do not clip
  full-scale managed audio.
- Require audible activity before front-app focus can trigger, require detected
  speech for lecture and meeting sources, and keep Never Adjust immune to
  adaptive gain.
- Keep a Background meeting from leapfrogging explicitly Foreground media in
  Smart Hybrid mode.
- Keep first-run setup non-mutating until the user explicitly chooses Continue,
  including Settings navigation and application shutdown.
- Reject oversized URL-scheme payloads before Foundation URL parsing.
- Bound decoded profile counts, entry counts, and names for both persisted
  libraries and imported backups.

## [1.1.0] - 2026-07-18

### Added
- **Per-app equalizer and Adaptive Mix** with simple or advanced curves, presets,
  app roles, and locally persisted settings.
- **Live mixed-waveform visualizer** — a flowing header ribbon that visualizes the
  combined audio energy of everything currently playing (root-sum-of-squares mix,
  eased between samples for smooth 60fps motion). Calm when silent, alive when
  sound flows; freezes to a static level bar under Reduce Motion and pauses its
  render loop when idle.
- **Genuine Liquid Glass** — adopts Apple's `glassEffect` / `.glassProminent` on
  the floating layer (sheets, primary actions) on macOS 26 (Tahoe), with native
  `.borderedProminent` controls and a real `NSVisualEffectView` window backdrop on
  macOS 14.2–15. Content cards stay tonal (not glass) — glass belongs to the
  floating layer only, per Apple's guidance. Honors Reduce Transparency (opaque)
  and Increase Contrast (stronger borders).
- **Profiles** — group the apps you use together (e.g. Work, Gaming) and switch
  between them from the sidebar or menu bar. A profile can be a pure grouping or
  optionally capture each app's volume, mute, and boost. Reframes the old
  "presets"; an existing `presets.json` is migrated to `profiles.json` on first
  launch.
- **Browser & Electron audio attribution** — Chromium-based browsers (Chrome,
  Helium, Brave, Edge, Arc) and Electron apps emit audio from a sandboxed
  helper/"Audio Service" subprocess that isn't a normal running application;
  Waves now walks the helper's executable path back to the enclosing `.app` so
  these apps show as **Live** and are fully controllable — including
  picture-in-picture / popout video.
- **Quick Pin in the menu bar** — one-click pin/unpin on every menu-bar row;
  pinned apps lock to the top and survive the app (and Waves) quitting and
  relaunching (pin state is stored in preferences, not just the live session).
- A refined visual identity: an in-app wave mark that gently animates while audio
  is live, gradient per-row level meters, and consistent card/section styling.
- **Per-app output-device routing** — send each app to a chosen output device.
- **Per-app exclude/ignore** escape hatch for apps that dislike being tapped.
- **Live per-app level meters** (visibility-gated; near-zero idle cost).
- Real audio-capture (TCC) permission detection, surfaced in onboarding and
  diagnostics, replacing an OS-version proxy.
- Global output-device switching from the menu-bar panel.
- Full keyboard operation of the mixer and VoiceOver rotors; Reduce Motion,
  Increase Contrast, and Dynamic Type support.
- Mute provenance (auto-pause never overrides a user mute, and resumes
  correctly after relaunch).
- "Copy Diagnostics" route-health export.
- Versioned persistence envelope; testable realtime DSP (`TapDSP`).
- Privacy manifest, `PRIVACY.md`, `SECURITY.md`, `CONTRIBUTING.md`,
  `CHANGELOG.md`, a Homebrew cask, and tag-driven notarized release CI.
- MIT license.

### Changed
- First-run privacy setup now records explicit local consent before the audio
  backend starts or attempts any Core Audio capture.
- Per-app changes now use generation-safe complete intents, so superseded async
  work cannot overwrite a newer volume, mute, EQ, boost, exclusion, or route.
- Per-app intent state remains durable while apps are offline, and profile applies
  retain one truthful ordered result for every source row.
- Preferences, profiles, sessions, and device presets now use bounded coalesced
  persistence with surfaced write failures and explicit flush boundaries.
- Release packaging and CI now gate both arm64 and x86_64 slices, matching dSYM
  UUIDs, the macOS 14.2 floor, bundle metadata, privacy assets, and package layout.
- Copied diagnostics now report truthful version/OS, structured authorization,
  device/readiness, route/backend, persistence, and checked-cleanup state in a
  bounded privacy-labelled format with no audio samples.
- App pinned to a dark appearance (matches the design charter; fixes light-mode
  readability).
- Menu-bar icon reflects live state instead of average volume.
- Search spans all visible apps instead of only the selected scope.
- "Presets" are now "Profiles" throughout the UI; the `waves://apply-preset` URL
  command still works as a deprecated alias for `waves://apply-profile`.
- New-profile shortcut is ⌘N (replacing the old ⌘S save-preset shortcut).

### Fixed
- Unsupported or inconsistent native audio formats and missing current-output
  device queries now fail closed instead of fabricating a usable route.
- App termination now performs bounded, checked shutdown: pending mutations and
  persistence settle before native route cleanup, with degraded/timed-out results
  reported rather than silently assumed clean.
- Equalizer access is now visible on every menu-bar app row instead of being
  discoverable only through the row's context menu.
- Local release builds now carry version 1.1.0 and build 2 so macOS can clearly
  distinguish them from the earlier 1.0.0 build during an upgrade.
- Local packaging falls back to the compatible macOS 26 SDK when Command Line
  Tools provides SwiftUI macro declarations without the required plugin.
- Universal packaging keeps arm64 and x86_64 products in separate SwiftPM
  scratch directories so one architecture cannot overwrite the other.
- A managed app no longer drops out of the **Live** list the moment you adjust
  its volume — Live membership now follows the live-level meter, not a stale
  snapshot, so a playing app stays Live while it's still producing sound.
- Numerous pre-publish audit fixes: data-loss-on-decode, prefs wipe on upgrade,
  reorder off-by-one, tap/aggregate-device leaks and actor reentrancy,
  realtime-thread blocking, boost clipping, zombie taps after an app quits,
  dead device-change handling, and copy/accessibility gaps.

### Removed
- Decorative volume-control-mode picker (it was a no-op).

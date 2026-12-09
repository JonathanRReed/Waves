import AudioToolbox
import Foundation
import WavesAudioCore
import WavesRealtimeSupport

extension AudioObjectID {
  static let unknown = AudioObjectID(kAudioObjectUnknown)
}

struct PerAppTapControllerTeardownNativeCalls: Sendable {
  let makeOriginalAudioAudible: @Sendable () -> OSStatus
  let stopIOProc: @Sendable () -> OSStatus
  let destroyIOProc: @Sendable (AudioObjectID, AudioDeviceIOProcID) -> OSStatus
  let destroyAggregateDevice: @Sendable (AudioObjectID) -> OSStatus
  let destroyProcessTap: @Sendable (AudioObjectID) -> OSStatus

  init(
    makeOriginalAudioAudible: @escaping @Sendable () -> OSStatus,
    stopIOProc: @escaping @Sendable () -> OSStatus,
    destroyIOProc: @escaping @Sendable (AudioObjectID, AudioDeviceIOProcID) -> OSStatus = { _, _ in noErr },
    destroyAggregateDevice: @escaping @Sendable (AudioObjectID) -> OSStatus = { _ in noErr },
    destroyProcessTap: @escaping @Sendable (AudioObjectID) -> OSStatus = { _ in noErr }
  ) {
    self.makeOriginalAudioAudible = makeOriginalAudioAudible
    self.stopIOProc = stopIOProc
    self.destroyIOProc = destroyIOProc
    self.destroyAggregateDevice = destroyAggregateDevice
    self.destroyProcessTap = destroyProcessTap
  }
}

final class PerAppTapController: @unchecked Sendable {
  let appID: String
  let appName: String
  let targetProcessFamily: TargetProcessFamily
  var targetProcessObjectIDs: [AudioObjectID] {
    targetProcessFamily.processObjectIDs.sorted()
  }
  /// Cleared once its destroy succeeds. Core Audio reuses object IDs, so an ID
  /// that has already been released must never be destroyed a second time — it
  /// may by then belong to something else entirely. Only matters because a
  /// failed teardown is now retried (`retryDispose`).
  private(set) var tapID: AudioObjectID
  private(set) var aggregateDeviceID: AudioObjectID

  private let tapDescription: CATapDescription
  private let stateBox: TapRenderStateBox
  private let audioFormatPlan: AudioFormatPlan
  private let equalizerDSP: EqualizerDSP
  private let managedAudioEqualizerDSP: EqualizerDSP
  private let voiceBandAnalyzer: VoiceBandEnergyAnalyzer
  private let callbackQueue: DispatchQueue
  private let callbackQueueKey = DispatchSpecificKey<UUID>()
  private let callbackQueueToken = UUID()
  private var ioProcID: AudioDeviceIOProcID?
  private var didStartIOProc = false
  /// Input streams the output device itself contributes to the aggregate. An
  /// aggregate carries every stream of its sub-device in both directions, so a
  /// device that also records (USB headsets, microphones with a headphone
  /// jack, audio interfaces, virtual devices) puts its input streams into the
  /// aggregate ahead of the tap's. Only the tap's streams may feed the IOProc:
  /// see `TapInputStreamLayout`.
  private let subDeviceInputStreamCount: Int
  /// Index of the first tap stream inside the aggregate's input buffer list.
  /// Written once in `start()` before the IO proc exists, read by the callback.
  private var tapInputStreamOffset = 0
  /// The output device's channels that play the tap's left and right
  /// (`kAudioDevicePropertyPreferredChannelsForStereo`, 1-based). Empty means
  /// the first two.
  private let outputStereoChannels: [UInt32]
  /// Set when the output device's streams are not laid out like the tap's;
  /// see `WavesOutputChannelMap`. Written in `start()` before the IO proc
  /// starts, read by the callback, freed in `deinit`, which cannot run while
  /// the IO proc still holds this controller.
  private var outputChannelMap: OpaquePointer?
  private let testingIsActive: Bool
  private let disposeOnce = IdempotentCleanupResult()
  /// Whether this controller's tap is known to keep the app's own output
  /// muted: true from creation until a mute release succeeds or the tap is
  /// destroyed.
  private(set) var tapMutesApp = true
  private var retainedCleanupDegradations: [CleanupDegradation] = []
  private var equalizerSettings: EqualizerSettings
  private var managedAudioEqualizerSettings: GlobalEqualizerSettings
  private var equalizerHeadroomGain: Float
  /// Invalidates a scheduled headroom release when a newer EQ change lands
  /// first. Accessed only on `callbackQueue`, like the gain itself.
  private var equalizerHeadroomReleaseGeneration: UInt64 = 0
  private var adaptiveGain: Float
  /// The gains the previous render callback ended on. Each callback ramps from
  /// these to the current targets so no change lands as a step. Touched only
  /// by the render callback, which runs on `callbackQueue`.
  private var renderedEqualizerHeadroomGain: Float
  /// Volume x boost x adaptive gain.
  private var renderedLevelGain: Float
  /// 1 while audible, 0 once a mute has faded out. Also read, and cut to 0, on
  /// `callbackQueue` by `isRenderSilent` and `cutToSilence`.
  private var renderedMuteGain: Float
  /// Set once by `cutToSilence`, on `callbackQueue`. From then on no control
  /// write can un-mute this renderer: a retired, released or parked
  /// controller never plays again, whoever still holds a reference to it.
  private var isCutForGood = false
  /// The caller's view of `isCutForGood`, set when the cut is requested. The
  /// backend calls every control method from its actor, so this needs no
  /// queue hop; the render path never reads it.
  private var wasCutForGood = false
  /// Whether a cut is known to have landed: a block queued after it ran, so
  /// every callback queued or running before it has finished. Until then a
  /// callback ahead of the cut may still play, so the app's own output is
  /// not un-muted beside it. Caller side, like `wasCutForGood`.
  private var isCutConfirmed = false
  /// The mute state a managed release found before silencing the renderer,
  /// so a release that fails can put it back. Touched only on `callbackQueue`.
  private var mutedBeforeManagedRelease = false
  /// The process lifetime of the app row this controller was built for.
  /// Set by the backend when it creates the controller, and compared with
  /// the row's current identity, so state about this controller (a hold it
  /// keeps on the app's sound) is never attributed to a relaunched process
  /// that reuses the app's IDs.
  var ownerProcessLifetime: AppProcessLifetimeIdentity?
  /// Set at the start of `deinit`; see `onCallbackQueue(until:_:)`.
  private var isDeinitializing = false
  /// Frames a mute or unmute fades over (about 5 ms).
  private let muteRampFrameCount: Float
  /// Testing reaches the controller's real disposal sequence while replacing
  /// only the Core Audio calls that require a live tap and renderer.
  private let teardownNativeCalls: PerAppTapControllerTeardownNativeCalls?

  init(
    appID: String,
    appName: String,
    logicalID: String,
    targetProcessObjectIDs: [AudioObjectID],
    targetProcessLifetimeIdentities: [AppProcessLifetimeIdentity] = [],
    tapDescription: CATapDescription,
    tapID: AudioObjectID,
    aggregateDeviceID: AudioObjectID,
    volume: Float,
    volumeBoost: Float,
    muted: Bool,
    equalizerSettings: EqualizerSettings,
    managedAudioEqualizerSettings: GlobalEqualizerSettings,
    adaptiveGainDB: Float,
    audioFormatPlan: AudioFormatPlan,
    subDeviceInputStreamCount: Int = 0,
    outputStereoChannels: [UInt32] = [],
    callbackQueueWaitLimit: DispatchTimeInterval = .milliseconds(20),
    teardownNativeCalls: PerAppTapControllerTeardownNativeCalls? = nil,
    testingIsActive: Bool = false
  ) throws {
    self.callbackQueueWaitLimit = callbackQueueWaitLimit
    self.appID = appID
    self.appName = appName
    self.subDeviceInputStreamCount = max(0, subDeviceInputStreamCount)
    self.outputStereoChannels = outputStereoChannels
    self.targetProcessFamily = TargetProcessFamily(
      logicalID: logicalID,
      processObjectIDs: targetProcessObjectIDs,
      processLifetimeIdentities: targetProcessLifetimeIdentities
    )
    self.tapDescription = tapDescription
    self.tapID = tapID
    self.aggregateDeviceID = aggregateDeviceID
    self.audioFormatPlan = audioFormatPlan
    self.teardownNativeCalls = teardownNativeCalls
    self.testingIsActive = testingIsActive
    self.equalizerDSP = EqualizerDSP(
      sampleRate: audioFormatPlan.sampleRate,
      channelCount: audioFormatPlan.channelCount,
      settings: equalizerSettings
    )
    self.managedAudioEqualizerDSP = EqualizerDSP(
      sampleRate: audioFormatPlan.sampleRate,
      channelCount: audioFormatPlan.channelCount,
      settings: managedAudioEqualizerSettings.equalizerSettings
    )
    self.voiceBandAnalyzer = VoiceBandEnergyAnalyzer(
      sampleRate: audioFormatPlan.sampleRate,
      channelCount: audioFormatPlan.channelCount
    )
    self.equalizerSettings = equalizerSettings
    self.managedAudioEqualizerSettings = managedAudioEqualizerSettings
    self.equalizerHeadroomGain = GlobalEqualizerSettings.combinedHeadroomGain(
      perApp: equalizerSettings,
      managedAudio: managedAudioEqualizerSettings
    )
    let safeAdaptiveGainDB = adaptiveGainDB.isFinite ? min(3, max(-18, adaptiveGainDB)) : 0
    self.adaptiveGain = Float(pow(10, Double(safeAdaptiveGainDB) / 20))
    self.renderedEqualizerHeadroomGain = equalizerHeadroomGain
    self.renderedLevelGain = Self.sanitizedVolume(volume) * Self.sanitizedBoost(volumeBoost) * adaptiveGain
    self.renderedMuteGain = muted ? 0 : 1
    self.muteRampFrameCount = Float(max(1, audioFormatPlan.sampleRate * 0.005))
    self.callbackQueue = DispatchQueue(label: "com.waves.backend.tap.\(appID)", qos: .userInitiated)
    let initialState = TapRenderState(
      volume: Self.sanitizedVolume(volume),
      volumeBoost: Self.sanitizedBoost(volumeBoost),
      isMuted: muted ? 1 : 0,
      isActive: 1
    )
    self.stateBox = TapRenderStateBox(initialState: initialState)
    self.callbackQueue.setSpecific(key: callbackQueueKey, value: callbackQueueToken)
  }

  static func testingController(
    appID: String,
    logicalID: String? = nil,
    targetProcessObjectIDs: [AudioObjectID] = [],
    volume: Float = 1,
    muted: Bool = false,
    outputChannelsPerStream: [UInt32] = [2],
    outputStereoChannels: [UInt32] = [],
    callbackQueueWaitLimit: DispatchTimeInterval = .milliseconds(20),
    teardownNativeCalls: PerAppTapControllerTeardownNativeCalls? = nil
  ) throws -> PerAppTapController {
    let description = CATapDescription(stereoMixdownOfProcesses: [])
    description.name = "Waves-Testing"
    description.uuid = UUID()
    description.muteBehavior = .mutedWhenTapped
    description.isPrivate = true
    guard
      let format = AudioFormatPlan(
        sampleFormat: .float32,
        sampleRate: 48_000,
        channelCount: 2,
        isInterleaved: true,
        bytesPerSample: 4,
        bytesPerFrame: 8
      )
    else {
      throw BackendError.managedRouteUnavailable("Could not make a test audio format.")
    }
    let controller = try PerAppTapController(
      appID: appID,
      appName: "Testing",
      logicalID: logicalID ?? appID,
      targetProcessObjectIDs: targetProcessObjectIDs,
      tapDescription: description,
      tapID: 10_001,
      aggregateDeviceID: 10_002,
      volume: volume,
      volumeBoost: 1,
      muted: muted,
      equalizerSettings: EqualizerSettings(),
      managedAudioEqualizerSettings: GlobalEqualizerSettings(),
      adaptiveGainDB: 0,
      audioFormatPlan: format,
      outputStereoChannels: outputStereoChannels,
      callbackQueueWaitLimit: callbackQueueWaitLimit,
      teardownNativeCalls: teardownNativeCalls,
      testingIsActive: true
    )
    controller.mapOutput(channelsPerStream: outputChannelsPerStream, frameCapacity: 4_096)
    return controller
  }

  func flagGeometryMismatchForTesting() {
    stateBox.flagGeometryMismatch()
  }

  /// Models a renderer whose IO proc is no longer running.
  func markRendererInactiveForTesting() {
    stateBox.setInactive()
  }

  /// Holds the callback queue, as a blocked IO callback would, until `gate`
  /// is signalled, then runs `then` there: a render callback queued ahead of
  /// whatever the backend queues meanwhile.
  func occupyCallbackQueueForTesting(until gate: DispatchSemaphore, then: (@Sendable () -> Void)? = nil) {
    callbackQueue.async {
      gate.wait()
      then?()
    }
  }

  /// The volume and boost the render path will use once every queued control
  /// write has landed. Control writes are asynchronous, so a test that read the
  /// state straight after a write would see the value from before it.
  func settledGainsForTesting() -> (volume: Float, volumeBoost: Float) {
    callbackQueue.sync {}
    let state = stateBox.read()
    return (state.volume, state.volumeBoost)
  }

  /// Runs one render callback the way Core Audio would, after every queued
  /// control write has landed. Like the IO proc, it first marks the render
  /// tick, which is what route maintenance reads as "still rendering".
  func renderForTesting(
    input: UnsafePointer<AudioBufferList>,
    output: UnsafeMutablePointer<AudioBufferList>
  ) {
    if DispatchQueue.getSpecific(key: callbackQueueKey) == callbackQueueToken {
      render(input, to: output)
    } else {
      callbackQueue.sync { self.render(input, to: output) }
    }
  }

  var isActive: Bool {
    stateBox.read().isActive != 0
      && (testingIsActive || (ioProcID != nil && aggregateDeviceID != .unknown))
  }

  func matches(_ target: TargetProcessFamily) -> Bool {
    targetProcessFamily.matches(target)
  }

  /// Whether this controller's existing tap already captures every process in
  /// `target`. Used so a parameter-only change (volume/mute/boost) on a
  /// browser/Electron app — whose audible helper PIDs churn between calls — reuses
  /// the live tap instead of tearing it down, while still rebuilding when a *new*
  /// audio-producing process appears that the current tap doesn't cover.
  func covers(_ target: TargetProcessFamily) -> Bool {
    targetProcessFamily.covers(target)
  }

  /// Volume and boost in the range the render path accepts. A non-finite value
  /// falls back to unity, because clamping alone does not reject it:
  /// `min(4, .nan)` is 4, so a NaN boost would become a 4x boost.
  private static func sanitizedVolume(_ volume: Float) -> Float {
    volume.isFinite ? max(0, min(1, volume)) : 1
  }

  private static func sanitizedBoost(_ boost: Float) -> Float {
    boost.isFinite ? max(1, min(4, boost)) : 1
  }

  func apply(volume: Float, volumeBoost: Float, muted: Bool) {
    let clampedVolume = Self.sanitizedVolume(volume)
    let clampedBoost = Self.sanitizedBoost(volumeBoost)
    // Use async to avoid blocking the caller, especially important for real-time audio
    callbackQueue.async { [weak self] in
      guard let self, !self.isCutForGood else { return }
      self.stateBox.writeVolumeAndMute(volume: clampedVolume, volumeBoost: clampedBoost, muted: muted)
    }
  }

  enum HandoffSilence: Equatable, Sendable {
    /// The mute fade finished in the render path.
    case faded
    /// The fade did not finish in time, so the renderer was cut to silence.
    case cut
    /// The callback queue did not answer in time, so a callback ahead of the
    /// mute may still play. The renderer was put back as it was; it is still
    /// the app's route and the replacement must not be un-muted.
    case unconfirmed
  }

  /// Mutes this renderer, waits for the render path to fade it out, and then
  /// cuts it to silence for good (`cutToSilence`), so a replacement can start
  /// playing without the two overlapping.
  ///
  /// Each `pause` gives the IO thread time to render; a fade normally ends
  /// within one or two callbacks. A renderer that has not finished after
  /// `maxPolls` pauses is either not rendering at all (its device is gone or
  /// stopped) or running an unusually long buffer. Either way the cut ends
  /// it without a fade. The cut may click; it is never louder.
  ///
  /// Every read of the render state waits at most `callbackQueueWaitLimit`.
  /// A read that times out means the callback queue is blocked, and a
  /// callback ahead of the mute may still play: the handoff is abandoned
  /// (`.unconfirmed`) rather than letting a replacement play beside it.
  func silenceForHandoff(maxPolls: Int, pause: () -> Void) -> HandoffSilence {
    callbackQueue.async { [self] in
      guard !isCutForGood else { return }
      let state = stateBox.read()
      mutedBeforeManagedRelease = state.isMuted != 0
      stateBox.writeVolumeAndMute(volume: state.volume, volumeBoost: state.volumeBoost, muted: true)
    }
    var faded = false
    for poll in 0...max(0, maxPolls) {
      if poll > 0 { pause() }
      guard let silent = readRenderSilence() else { return abandonHandoff() }
      faded = silent
      if faded { break }
    }
    // Never faded: silence it at once, and go on only once that has landed.
    if !faded, !silence(until: .now() + callbackQueueWaitLimit, recordingMuteState: false) {
      return abandonHandoff()
    }
    // Silence is confirmed, and this cut is queued behind it before anything
    // could un-mute the renderer.
    cutToSilence()
    return faded ? .faded : .cut
  }

  private func abandonHandoff() -> HandoffSilence {
    restoreAfterFailedManagedRelease()
    return .unconfirmed
  }

  /// How long a control path waits for one block on `callbackQueue`. The IO
  /// proc is dispatched onto that queue by Core Audio, so Waves does not
  /// control when it is free. A block normally runs within microseconds; a
  /// queue still busy after this long is treated as blocked, and the work
  /// that waited goes ahead without the answer (see each caller).
  private let callbackQueueWaitLimit: DispatchTimeInterval

  /// The one definition of a silent renderer: the gain the render path will
  /// start its next buffer from is zero, and its target is muted, so that
  /// buffer and every later one is zeros. Read on `callbackQueue` after every
  /// queued control write, so a mute that was only requested, or a fade still
  /// part way down, is not silent. False if the queue did not answer in time.
  var isRenderSilent: Bool {
    readRenderSilence() ?? false
  }

  /// `isRenderSilent`, or nil if the callback queue did not answer within
  /// `callbackQueueWaitLimit`.
  private func readRenderSilence() -> Bool? {
    let answer = LockedValue<Bool?>(nil)
    let answered = onCallbackQueue(until: .now() + callbackQueueWaitLimit) { [self] in
      answer.set(renderedMuteGain == 0 && stateBox.read().isMuted != 0)
    }
    return answered ? answer.get() : nil
  }

  /// Cuts the renderer to silence at once and for good. On `callbackQueue`,
  /// so it lands between two render callbacks: every buffer rendered after it
  /// lands is zeros, and no later control write can un-mute it. Idempotent.
  ///
  /// Waits for the cut to land until `deadline` (by default
  /// `callbackQueueWaitLimit` from now) and returns whether it did
  /// (`isCutConfirmed`). A cut that has not landed is queued ahead of every
  /// callback queued after it, but one already queued or running ahead of
  /// it can still play, so callers must not treat it as silence.
  @discardableResult
  func cutToSilence(until deadline: DispatchTime? = nil) -> Bool {
    wasCutForGood = true
    guard !isCutConfirmed else { return true }
    isCutConfirmed = onCallbackQueue(until: deadline ?? .now() + callbackQueueWaitLimit) { [self] in
      isCutForGood = true
      let state = stateBox.read()
      stateBox.writeVolumeAndMute(volume: state.volume, volumeBoost: state.volumeBoost, muted: true)
      renderedMuteGain = 0
    }
    return isCutConfirmed
  }

  /// Silences the renderer at once without latching it, for a release or
  /// handoff that may have to put it back. Returns whether it landed in
  /// time: only then is every earlier callback finished.
  private func silence(until deadline: DispatchTime, recordingMuteState: Bool = true) -> Bool {
    onCallbackQueue(until: deadline) { [self] in
      guard !isCutForGood else { return }
      let state = stateBox.read()
      if recordingMuteState { mutedBeforeManagedRelease = state.isMuted != 0 }
      stateBox.writeVolumeAndMute(volume: state.volume, volumeBoost: state.volumeBoost, muted: true)
      renderedMuteGain = 0
    }
  }

  /// Puts the renderer back to the level and mute it had before
  /// `silence`. It fades back in over the usual mute ramp.
  /// Queued, not waited for: nothing is released after it.
  private func restoreAfterFailedManagedRelease() {
    callbackQueue.async { [self] in
      guard !isCutForGood else { return }
      let state = stateBox.read()
      stateBox.writeVolumeAndMute(
        volume: state.volume,
        volumeBoost: state.volumeBoost,
        muted: mutedBeforeManagedRelease
      )
    }
  }

  /// Runs `body` on `callbackQueue` and waits for it until `deadline`, or
  /// runs it directly if already on that queue (a controller released from
  /// inside one of its own queued blocks deinits there, and waiting on the
  /// current queue would deadlock). Returns whether it ran in time. A block
  /// that has not run by the deadline still runs later, in queue order.
  ///
  /// During `deinit` it waits without a deadline instead: a block that
  /// outlived the wait would run on a freed controller. That wait is short
  /// in practice, because the IO proc holds the controller strongly, so a
  /// controller being freed has no IO proc left to occupy the queue.
  @discardableResult
  private func onCallbackQueue(until deadline: DispatchTime, _ body: @escaping @Sendable () -> Void) -> Bool {
    if DispatchQueue.getSpecific(key: callbackQueueKey) == callbackQueueToken {
      body()
      return true
    }
    if isDeinitializing {
      callbackQueue.sync(execute: body)
      return true
    }
    let done = DispatchSemaphore(value: 0)
    callbackQueue.async {
      body()
      done.signal()
    }
    return done.wait(timeout: deadline) == .success
  }

  func setVolumeBoost(_ boost: Float) {
    let clampedBoost = Self.sanitizedBoost(boost)
    let currentState = stateBox.read()
    callbackQueue.async { [weak self] in
      guard let self, !self.isCutForGood else { return }
      self.stateBox.writeVolumeAndMute(
        volume: currentState.volume,
        volumeBoost: clampedBoost,
        muted: currentState.isMuted != 0
      )
    }
  }

  func setEqualizer(_ settings: EqualizerSettings) {
    callbackQueue.async { [weak self] in
      guard let self else { return }
      self.equalizerSettings = settings
      self.equalizerDSP.update(settings: settings)
      self.updateEqualizerHeadroomGain()
    }
  }

  func setManagedAudioEqualizer(_ settings: GlobalEqualizerSettings) {
    callbackQueue.async { [weak self] in
      guard let self else { return }
      self.managedAudioEqualizerSettings = settings
      self.managedAudioEqualizerDSP.update(settings: settings.equalizerSettings)
      self.updateEqualizerHeadroomGain()
    }
  }

  /// Runs on `callbackQueue`. Extra attenuation lands immediately; *reduced*
  /// attenuation is held for three smoothing windows first, because the EQ
  /// coefficients themselves ramp to their new curve over ~20 ms — releasing
  /// protection while the old boost is still partially in the filters would
  /// clip exactly the transient the headroom exists to absorb.
  private func updateEqualizerHeadroomGain() {
    let target = GlobalEqualizerSettings.combinedHeadroomGain(
      perApp: equalizerSettings,
      managedAudio: managedAudioEqualizerSettings
    )
    equalizerHeadroomReleaseGeneration &+= 1
    if target <= equalizerHeadroomGain {
      equalizerHeadroomGain = target
      return
    }
    let generation = equalizerHeadroomReleaseGeneration
    callbackQueue.asyncAfter(deadline: .now() + .milliseconds(60)) { [weak self] in
      guard let self, self.equalizerHeadroomReleaseGeneration == generation else { return }
      self.equalizerHeadroomGain = target
    }
  }

  func setAdaptiveGainDB(_ gainDB: Float) {
    let safeGainDB = gainDB.isFinite ? min(3, max(-18, gainDB)) : 0
    callbackQueue.async { [weak self] in
      self?.adaptiveGain = Float(pow(10, Double(safeGainDB) / 20))
    }
  }

  /// The loudest levels since the previous call. The backend's level read is
  /// the only caller.
  func takeLevels() -> AudioLevels {
    stateBox.takeLevels()
  }

  /// Monotonic count of IO render callbacks. A value that has not moved since
  /// the previous poll means the route really has stopped rendering.
  func currentRenderTick() -> UInt64 {
    stateBox.readRenderTick()
  }

  func getAdaptiveAnalysis() -> AdaptiveAnalysisLevels {
    stateBox.readAdaptiveAnalysis()
  }

  /// Claims the callback's coalesced geometry-mismatch signal from outside the
  /// realtime thread. Recovery work is deliberately owned by the backend actor.
  func consumeGeometryMismatch() -> Bool {
    stateBox.consumeGeometryMismatch()
  }

  func start() throws {
    var procID: AudioDeviceIOProcID?

    let status = AudioDeviceCreateIOProcIDWithBlock(
      &procID,
      aggregateDeviceID,
      callbackQueue
    ) { _, inputData, _, outOutputData, _ in
      self.render(inputData, to: outOutputData)
    }

    if status != noErr {
      if let procID {
        retainedCleanupDegradations.append(
          contentsOf: checkedCleanupDegradations(from: [
            CleanupStatusObservation(
              appID: appID,
              stage: .ioProcDestroy,
              nativeStatus: AudioDeviceDestroyIOProcID(aggregateDeviceID, procID),
              detail: "Destroy IO proc returned by a failed create call"
            )
          ]))
      }
      throw BackendError.managedRouteUnavailable(
        "Failed to create IO proc for \(appName) (OSStatus: \(status))."
      )
    }

    guard let procID else {
      throw BackendError.managedRouteUnavailable(
        "Failed to create IO proc for \(appName)."
      )
    }

    ioProcID = procID
    let inputStreamCount = try channelsPerStream(scope: kAudioObjectPropertyScopeInput).count
    let layout = TapInputStreamLayout(
      aggregateInputStreamCount: inputStreamCount,
      subDeviceInputStreamCount: subDeviceInputStreamCount,
      tapStreamCount: audioFormatPlan.isInterleaved ? 1 : audioFormatPlan.channelCount
    )
    tapInputStreamOffset = layout.tapStreamOffset
    try configureStreamUsage(
      for: procID,
      scope: kAudioObjectPropertyScopeInput,
      enabledStreamRange: layout.enabledStreamRange
    )
    try configureStreamUsage(for: procID, scope: kAudioObjectPropertyScopeOutput)
    mapOutput(
      channelsPerStream: try channelsPerStream(scope: kAudioObjectPropertyScopeOutput),
      frameCapacity: maximumFramesPerCallback()
    )

    let startStatus = AudioDeviceStart(aggregateDeviceID, procID)
    if startStatus != noErr {
      stateBox.setInactive()
      retainedCleanupDegradations.append(
        contentsOf: checkedCleanupDegradations(from: [
          CleanupStatusObservation(
            appID: appID,
            stage: .ioProcDestroy,
            nativeStatus: AudioDeviceDestroyIOProcID(aggregateDeviceID, procID),
            detail: "Destroy IO proc after aggregate-device start failure"
          )
        ]))
      ioProcID = nil
      throw BackendError.managedRouteUnavailable(
        "Failed to start aggregate device for \(appName) (OSStatus: \(startStatus))."
      )
    }
    didStartIOProc = true
  }

  /// Enables `enabledStreamRange` for the IO proc (every stream when nil).
  /// A disabled stream keeps its slot in the callback's buffer list with a
  /// NULL data pointer, which is how the callback can address the tap's
  /// buffers by index without ever touching the device's own input.
  private func configureStreamUsage(
    for procID: AudioDeviceIOProcID,
    scope: AudioObjectPropertyScope,
    enabledStreamRange: Range<Int>? = nil
  ) throws {
    let streamCount = UInt32(try channelsPerStream(scope: scope).count)
    guard streamCount > 0 else { return }

    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyIOProcStreamUsage,
      mScope: scope,
      mElement: kAudioObjectPropertyElementMain
    )

    guard
      let usageSize = NativeAudioStreamConfigurationPlan.usageAllocationSize(
        streamCount: streamCount
      )
    else {
      throw BackendError.managedRouteUnavailable(
        "Aggregate stream usage for \(appName) reported an unsupported stream count."
      )
    }
    let usagePointer = UnsafeMutableRawPointer.allocate(
      byteCount: usageSize,
      alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
    )
    defer { usagePointer.deallocate() }

    usagePointer.initializeMemory(as: UInt8.self, repeating: 0, count: usageSize)
    let typedUsage = usagePointer.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
    typedUsage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
    typedUsage.pointee.mNumberStreams = streamCount

    let streamsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) ?? 0
    let streams =
      usagePointer
      .advanced(by: streamsOffset)
      .assumingMemoryBound(to: UInt32.self)
    for index in 0..<Int(streamCount) {
      streams[index] = enabledStreamRange.map { $0.contains(index) ? 1 : 0 } ?? 1
    }

    let status = AudioObjectSetPropertyData(
      aggregateDeviceID,
      &address,
      0,
      nil,
      UInt32(usageSize),
      usagePointer
    )

    if status != noErr {
      throw BackendError.managedRouteUnavailable(
        "Failed to enable aggregate stream usage for \(appName) (OSStatus: \(status))."
      )
    }
  }

  /// Lets the callback play the tap on an output device whose streams are
  /// laid out differently, through its preferred stereo channels (both, for
  /// a mono device). Leaves the map unset when the layouts already match, and
  /// when the tap is not interleaved Float32 or `frameCapacity` is unknown:
  /// the callback then reports any mismatch as before.
  func mapOutput(channelsPerStream: [UInt32], frameCapacity: UInt32?) {
    let tapChannels = UInt32(audioFormatPlan.channelCount)
    let tapLayout = audioFormatPlan.isInterleaved ? [tapChannels] : Array(repeating: 1, count: Int(tapChannels))
    guard channelsPerStream != tapLayout, audioFormatPlan.isInterleaved,
      audioFormatPlan.sampleFormat == .float32, let frameCapacity, !channelsPerStream.isEmpty
    else { return }
    let destinations = Self.outputDestinations(
      tapChannelCount: Int(tapChannels),
      outputChannelCount: Int(channelsPerStream.reduce(0, +)),
      preferredStereo: outputStereoChannels
    )
    outputChannelMap = channelsPerStream.withUnsafeBufferPointer { streams in
      destinations.withUnsafeBufferPointer { destinations in
        WavesOutputChannelMapCreate(
          tapChannels, streams.baseAddress, UInt32(streams.count), destinations.baseAddress, frameCapacity)
      }
    }
  }

  /// For each tap channel, the 0-based output channel that plays it.
  private static func outputDestinations(tapChannelCount: Int, outputChannelCount: Int, preferredStereo: [UInt32]) -> [UInt32] {
    guard outputChannelCount > 1 else { return Array(repeating: 0, count: tapChannelCount) }
    if tapChannelCount == 2, preferredStereo.count == 2,
      preferredStereo.allSatisfy({ (1...UInt32(outputChannelCount)).contains($0) }),
      preferredStereo[0] != preferredStereo[1]
    {
      return preferredStereo.map { $0 - 1 }
    }
    return (0..<tapChannelCount).map { UInt32(min($0, outputChannelCount - 1)) }
  }

  /// The largest buffer the aggregate can hand one callback, or nil if it
  /// cannot be read.
  private func maximumFramesPerCallback() -> UInt32? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyBufferFrameSizeRange,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var range = AudioValueRange()
    var size = UInt32(MemoryLayout<AudioValueRange>.size)
    guard AudioObjectGetPropertyData(aggregateDeviceID, &address, 0, nil, &size, &range) == noErr,
      size == UInt32(MemoryLayout<AudioValueRange>.size),
      range.mMaximum.isFinite, range.mMaximum >= 1, range.mMaximum <= 1_048_576
    else { return nil }
    return UInt32(range.mMaximum)
  }

  private func channelsPerStream(scope: AudioObjectPropertyScope) throws -> [UInt32] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamConfiguration,
      mScope: scope,
      mElement: kAudioObjectPropertyElementMain
    )

    var dataSize: UInt32 = 0
    var status = AudioObjectGetPropertyDataSize(aggregateDeviceID, &address, 0, nil, &dataSize)
    if status != noErr {
      throw BackendError.managedRouteUnavailable(
        "Failed to read stream configuration size for \(appName) (OSStatus: \(status))."
      )
    }

    guard dataSize >= UInt32(MemoryLayout<AudioBufferList>.size),
      dataSize <= UInt32(NativeAudioStreamConfigurationPlan.maximumPropertyByteCount)
    else {
      throw BackendError.managedRouteUnavailable(
        "Stream configuration for \(appName) returned an invalid property size."
      )
    }

    let allocatedSize = Int(dataSize)
    let bufferListPointer = UnsafeMutableRawPointer.allocate(
      byteCount: allocatedSize,
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { bufferListPointer.deallocate() }
    bufferListPointer.initializeMemory(as: UInt8.self, repeating: 0, count: allocatedSize)

    status = AudioObjectGetPropertyData(
      aggregateDeviceID,
      &address,
      0,
      nil,
      &dataSize,
      bufferListPointer
    )
    if status != noErr {
      throw BackendError.managedRouteUnavailable(
        "Failed to read stream configuration for \(appName) (OSStatus: \(status))."
      )
    }
    guard dataSize <= UInt32(allocatedSize) else {
      throw BackendError.managedRouteUnavailable(
        "Stream configuration for \(appName) exceeded its reported capacity."
      )
    }

    let bytes = UnsafeRawBufferPointer(start: bufferListPointer, count: Int(dataSize))
    guard NativeAudioStreamConfigurationPlan.streamCount(in: bytes) != nil else {
      throw BackendError.managedRouteUnavailable(
        "Stream configuration for \(appName) returned inconsistent native data."
      )
    }
    return UnsafeMutableAudioBufferListPointer(bufferListPointer.assumingMemoryBound(to: AudioBufferList.self))
      .map(\.mNumberChannels)
  }

  /// Retries a parked controller's teardown. Its renderer was cut for good
  /// when it was first disposed. `releasingTapMute` also retries releasing
  /// its tap's mute, for an app that no longer has a live route.
  @discardableResult
  func retryDispose(releasingTapMute: Bool = true) -> [CleanupDegradation] {
    disposeOnce.reset()
    let released = releasingTapMute ? releaseTapMuteIfHeld() : []
    return released + finishTeardown()
  }

  @available(macOS 14.2, *)
  private func makeOriginalAudioAudible() -> OSStatus {
    guard tapID != .unknown else { return noErr }

    tapDescription.muteBehavior = .unmuted
    var descriptionReference: CFTypeRef = tapDescription
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioTapPropertyDescription,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    return withUnsafePointer(to: &descriptionReference) { pointer in
      AudioObjectSetPropertyData(
        tapID,
        &address,
        0,
        nil,
        UInt32(MemoryLayout<CFTypeRef>.size),
        pointer
      )
    }
  }

  /// Whether every native resource is gone: nothing left to retry, and no
  /// callback can run again. A parked controller is forgotten once this holds.
  var isTornDown: Bool {
    ioProcID == nil && aggregateDeviceID == .unknown && tapID == .unknown
  }

  /// How a controller is taken down. Each kind is a different promise about
  /// what the user hears afterwards.
  enum DisposalKind: Equatable, Sendable {
    /// A live successor has taken over and its tap mutes the app's own
    /// output. The renderer is cut for good and this tap stays muted: the
    /// app is heard through the successor alone.
    case retirement
    /// Waves must not render the app at all any more: it was excluded, it
    /// was yielded to another router, or its process is gone. The renderer
    /// is cut for good first, then the tap's mute is released and the
    /// controller stopped and destroyed. If the mute will not release and
    /// the teardown cannot finish, the app stays silent and the backend
    /// says so; Waves never renders it again to cover for that.
    case forcedRelease
    /// Every other release. The app must end up audible one way or the
    /// other: through its own output if the tap's mute releases, otherwise
    /// through this controller at the level the user set (see `dispose`).
    case managedRelease
  }

  enum DisposalOutcome: Equatable, Sendable {
    /// The renderer is cut for good. Its native teardown may not have
    /// finished (`isTornDown`); the backend parks it until it has.
    case released
    /// A managed release could not release the tap's mute. The renderer is
    /// back at its committed level and the controller is still the app's
    /// route: it follows later level and mute changes and can be released
    /// again later. Never returned for any other kind.
    case stillRouting
  }

  struct DisposalResult: Sendable {
    let outcome: DisposalOutcome
    let degradations: [CleanupDegradation]
  }

  /// Takes the controller down as `kind` describes: `releaseHold`, then,
  /// unless the controller is still routing, `finishTeardown`.
  func dispose(_ kind: DisposalKind) -> DisposalResult {
    let hold = releaseHold(kind)
    guard hold.outcome == .released else { return hold }
    return DisposalResult(outcome: .released, degradations: hold.degradations + finishTeardown())
  }

  /// The part of a release that stands between the user and audible sound:
  /// silencing the renderer and handing the app back to its own output. One
  /// bounded wait on `callbackQueue` (until `deadline`, by default
  /// `callbackQueueWaitLimit` from now) and one Core Audio property write.
  ///
  /// - Retirement cuts the renderer and leaves the tap muted.
  /// - A forced release cuts the renderer, then releases the tap's mute.
  ///   A mute that will not release is ended by destroying the tap in
  ///   `finishTeardown`, once the renderer has stopped.
  /// - A managed release silences the renderer without latching it, then
  ///   releases the tap's mute. Silence comes first, so the app's own
  ///   output and the Waves copy never play together. If the release
  ///   succeeds the renderer is cut for good. If it fails, or the silence
  ///   is not confirmed in time, the renderer is put back to its committed
  ///   level and the outcome is `.stillRouting`: the app keeps playing
  ///   through Waves instead of going silent. A renderer that is not
  ///   running (`isActive` false), or one already cut, cannot carry the
  ///   app, so it is released as a forced release would be.
  ///
  /// The tap's mute is released only once silence is confirmed
  /// (`isCutConfirmed`); a forced release whose cut is not confirmed keeps
  /// the app muted and leaves the rest to `finishTeardown`, which stops the
  /// IO proc without the callback queue and destroys the tap once the
  /// queue has drained.
  func releaseHold(_ kind: DisposalKind, until deadline: DispatchTime? = nil) -> DisposalResult {
    let deadline = deadline ?? .now() + callbackQueueWaitLimit
    switch kind {
    case .retirement:
      cutToSilence(until: deadline)
      return DisposalResult(outcome: .released, degradations: [])
    case .managedRelease where !wasCutForGood && isActive && tapMutesApp && tapID != .unknown:
      guard silence(until: deadline) else {
        restoreAfterFailedManagedRelease()
        return DisposalResult(outcome: .stillRouting, degradations: [])
      }
      let status = writeTapMuteRelease()
      let degradations = checkedCleanupDegradations(from: [tapMuteReleaseObservation(status)])
      guard status == noErr else {
        restoreAfterFailedManagedRelease()
        return DisposalResult(outcome: .stillRouting, degradations: degradations)
      }
      tapMutesApp = false
      cutToSilence(until: deadline)
      return DisposalResult(outcome: .released, degradations: degradations)
    case .forcedRelease, .managedRelease:
      guard cutToSilence(until: deadline) else { return DisposalResult(outcome: .released, degradations: []) }
      return DisposalResult(outcome: .released, degradations: releaseTapMuteIfHeld())
    }
  }

  /// Releases the tap's mute if it is still held, so the app plays at its
  /// own level. For a renderer already cut for good: a parked controller, or
  /// one being force-released. Only once that cut is confirmed (waiting
  /// until `deadline` for it); until then the tap keeps the app muted.
  func releaseTapMuteIfHeld(until deadline: DispatchTime? = nil) -> [CleanupDegradation] {
    guard tapMutesApp, tapID != .unknown, cutToSilence(until: deadline) else { return [] }
    let status = writeTapMuteRelease()
    if status == noErr { tapMutesApp = false }
    return checkedCleanupDegradations(from: [tapMuteReleaseObservation(status)])
  }

  private func writeTapMuteRelease() -> OSStatus {
    if let teardownNativeCalls {
      return teardownNativeCalls.makeOriginalAudioAudible()
    } else if #available(macOS 14.2, *) {
      return makeOriginalAudioAudible()
    }
    return noErr
  }

  private func tapMuteReleaseObservation(_ status: OSStatus) -> CleanupStatusObservation {
    CleanupStatusObservation(
      appID: appID,
      stage: .processTapReleaseMute,
      nativeStatus: status,
      detail: "Release process tap mute before teardown"
    )
  }

  /// Stops and destroys what `releaseHold` left: the slow part of a
  /// release, which never decides whether the app is heard. The renderer is
  /// cut for good first (a no-op after `releaseHold`). Idempotent; a
  /// teardown that failed is retried with `retryDispose`.
  ///
  /// 1. The IO proc is stopped. Until that succeeds a late callback may
  ///    still run, so nothing it uses may be freed; the controller is kept
  ///    (the backend parks it) and the teardown retried. Its callbacks
  ///    render zeros.
  /// 2. A callback already running is waited out, at most
  ///    `callbackQueueWaitLimit`. If the queue is still busy the destroys
  ///    are left for the next retry.
  /// 3. The IO proc, aggregate device and tap are destroyed. Destroying the
  ///    tap also ends its mute, so a forced release whose mute would not
  ///    release is undone here once the renderer has stopped.
  func finishTeardown() -> [CleanupDegradation] {
    disposeOnce.run { [self] in
      var observations: [CleanupStatusObservation] = []

      func finish() -> [CleanupDegradation] {
        let result =
          retainedCleanupDegradations
          + checkedCleanupDegradations(from: observations)
        retainedCleanupDegradations.removeAll()
        return result
      }

      // Requested by every release before this; never waited for here.
      if !isCutConfirmed { cutToSilence(until: .now()) }

      if teardownNativeCalls != nil || (didStartIOProc && ioProcID != nil && aggregateDeviceID != .unknown) {
        let stopStatus: OSStatus
        if let teardownNativeCalls {
          stopStatus = teardownNativeCalls.stopIOProc()
        } else if let procID = ioProcID {
          stopStatus = AudioDeviceStop(aggregateDeviceID, procID)
        } else {
          stopStatus = noErr
        }
        observations.append(
          CleanupStatusObservation(
            appID: appID,
            stage: .ioProcStop,
            nativeStatus: stopStatus,
            detail: "Stop controller IO proc"
          )
        )
        guard stopStatus == noErr else { return finish() }
      }
      stateBox.setInactive()
      didStartIOProc = false
      // Wait out a callback already running, so nothing below frees state it uses.
      guard onCallbackQueue(until: .now() + callbackQueueWaitLimit, {}) else { return finish() }
      // The cut was queued ahead of that block, so it has landed too.
      isCutConfirmed = true

      // Each handle is forgotten only once its own destroy has SUCCEEDED, so a
      // retry re-attempts exactly the stages that failed and never re-destroys
      // one that already went away. Without this, a retry after (say) a failed
      // tap destroy would also destroy the aggregate device a second time — and
      // Core Audio reuses object IDs, so the second destroy could hit an
      // unrelated device.
      if let procID = ioProcID, aggregateDeviceID != .unknown {
        let destroyStatus =
          teardownNativeCalls?.destroyIOProc(aggregateDeviceID, procID)
          ?? AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
        observations.append(
          CleanupStatusObservation(
            appID: appID,
            stage: .ioProcDestroy,
            nativeStatus: destroyStatus,
            detail: "Destroy controller IO proc"
          )
        )
        guard destroyStatus == noErr else { return finish() }
        ioProcID = nil
      } else {
        ioProcID = nil
      }

      if aggregateDeviceID != .unknown {
        let destroyStatus =
          teardownNativeCalls?.destroyAggregateDevice(aggregateDeviceID)
          ?? AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        observations.append(
          CleanupStatusObservation(
            appID: appID,
            stage: .aggregateDeviceDestroy,
            nativeStatus: destroyStatus,
            detail: "Destroy controller aggregate device"
          )
        )
        guard destroyStatus == noErr else { return finish() }
        aggregateDeviceID = .unknown
      }

      if #available(macOS 14.2, *), tapID != .unknown {
        let destroyStatus =
          teardownNativeCalls?.destroyProcessTap(tapID)
          ?? AudioHardwareDestroyProcessTap(tapID)
        observations.append(
          CleanupStatusObservation(
            appID: appID,
            stage: .processTapDestroy,
            nativeStatus: destroyStatus,
            detail: "Destroy controller process tap"
          )
        )
        if destroyStatus == noErr {
          tapID = .unknown
          tapMutesApp = false
        }
      }

      return finish()
    }
  }

  /// A controller nobody disposed is force-released: nothing is left to
  /// carry the app, so its tap must not keep muting it.
  deinit {
    isDeinitializing = true
    _ = dispose(.forcedRelease)
    WavesOutputChannelMapDestroy(outputChannelMap)
  }

  // REALTIME_CALLBACK_AUDIT_BEGIN callback
  private func render(
    _ inputData: UnsafePointer<AudioBufferList>?,
    to outOutputData: UnsafeMutablePointer<AudioBufferList>
  ) {
    // First, unconditionally: this is what proves the route is still alive.
    // Every path below can legitimately produce silence.
    stateBox.markRenderTick()

    // An output laid out unlike the tap is rendered in the tap's layout first.
    let tapLayoutOutput: UnsafeMutablePointer<AudioBufferList>?
    if let outputChannelMap {
      tapLayoutOutput = WavesOutputChannelMapPrepare(outputChannelMap, outOutputData)
    } else {
      tapLayoutOutput = outOutputData
    }
    guard let tapLayoutOutput, validatesCallbackGeometry(inputData, outputData: tapLayoutOutput) else {
      stateBox.flagGeometryMismatch()
      zeroOutput(outOutputData)
      return
    }

    renderTappedAudio(inputData, to: tapLayoutOutput)
    if let outputChannelMap {
      WavesOutputChannelMapWrite(outputChannelMap, outOutputData)
    }
  }
  // REALTIME_CALLBACK_AUDIT_END callback

  // REALTIME_CALLBACK_AUDIT_BEGIN validatesCallbackGeometry
  private func validatesCallbackGeometry(
    _ inputData: UnsafePointer<AudioBufferList>?,
    outputData: UnsafeMutablePointer<AudioBufferList>
  ) -> Bool {
    guard let inputData else { return false }
    let inputBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
    let outputBuffers = UnsafeMutableAudioBufferListPointer(outputData)
    let expectedBufferCount = audioFormatPlan.isInterleaved ? 1 : audioFormatPlan.channelCount
    // The tap's buffers are the last `expectedBufferCount` entries of the
    // input list; anything before them belongs to the output device's own
    // inputs and was left disabled. Requiring the exact total keeps a
    // misidentified layout a mismatch rather than a silent render of the
    // wrong stream (the device's microphone, say) to the speakers.
    let inputOffset = tapInputStreamOffset
    guard inputBuffers.count == inputOffset + expectedBufferCount,
      outputBuffers.count == expectedBufferCount
    else {
      return false
    }

    var expectedByteCount: Int?
    for index in 0..<expectedBufferCount {
      let inputBuffer = inputBuffers[inputOffset + index]
      let outputBuffer = outputBuffers[index]
      let expectedChannels =
        audioFormatPlan.isInterleaved
        ? audioFormatPlan.channelCount
        : 1
      let inputByteCount = Int(inputBuffer.mDataByteSize)
      let outputByteCount = Int(outputBuffer.mDataByteSize)
      guard Int(inputBuffer.mNumberChannels) == expectedChannels,
        Int(outputBuffer.mNumberChannels) == expectedChannels,
        inputByteCount == outputByteCount,
        inputByteCount.isMultiple(of: audioFormatPlan.bytesPerFrame),
        inputByteCount == 0 || (inputBuffer.mData != nil && outputBuffer.mData != nil)
      else {
        return false
      }

      if let expectedByteCount {
        guard inputByteCount == expectedByteCount else { return false }
      } else {
        expectedByteCount = inputByteCount
      }
    }
    return true
  }
  // REALTIME_CALLBACK_AUDIT_END validatesCallbackGeometry

  // REALTIME_CALLBACK_AUDIT_BEGIN renderTappedAudio
  /// The chain, in order: EQ headroom, the per-app and managed-audio EQs, the
  /// adaptive analysis, then volume x boost x adaptive gain as one ramped gain
  /// with the only float clamp. Analysis and the source meter read the signal
  /// before the user's fader; the level meter reads the final output, which is
  /// what they hear.
  private func renderTappedAudio(
    _ inputData: UnsafePointer<AudioBufferList>?,
    to outputData: UnsafeMutablePointer<AudioBufferList>
  ) {
    let state = stateBox.read()
    guard state.isActive != 0, let inputData else {
      stateBox.clearLevels()
      zeroOutput(outputData)
      return
    }

    let inputBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
    let outputBuffers = UnsafeMutableAudioBufferListPointer(outputData)
    let frameCount =
      outputBuffers.count > 0
      ? Int(outputBuffers[0].mDataByteSize) / audioFormatPlan.bytesPerFrame
      : 0

    // Mute fades over `muteRampFrameCount` frames, across as many callbacks as
    // that takes; every other gain change ramps within this one buffer.
    let isMuted = state.isMuted != 0
    let muteStep = Float(frameCount) / muteRampFrameCount
    let muteStart = renderedMuteGain
    let muteEnd = isMuted ? max(0, muteStart - muteStep) : min(1, muteStart + muteStep)
    let levelStart = renderedLevelGain
    let requestedLevel = state.volume * state.volumeBoost * adaptiveGain
    // Volume and boost are sanitized on write; this keeps a bad value from
    // ever reaching the samples as a NaN or a jump. While a mute is still
    // fading, the level may fall but not rise, so the fade only goes down.
    let safeLevel = requestedLevel.isFinite ? requestedLevel : levelStart
    let levelEnd = isMuted && muteStart > 0 ? min(safeLevel, levelStart) : safeLevel
    // More headroom attenuation lands at once, as it always has: the EQ's own
    // coefficients reach a new boost within about 20 ms, so attenuation that
    // ramped across a longer buffer would arrive after the boost it protects
    // against. Only the release ramps.
    let headroomEnd =
      equalizerHeadroomGain.isFinite ? equalizerHeadroomGain : renderedEqualizerHeadroomGain
    let headroomStart = min(renderedEqualizerHeadroomGain, headroomEnd)
    renderedMuteGain = muteEnd
    renderedLevelGain = levelEnd
    renderedEqualizerHeadroomGain = headroomEnd

    let outputGainStart = levelStart * muteStart
    let outputGainEnd = levelEnd * muteEnd
    // A mute fade finishes on its own frame, not at the end of the buffer, so a
    // large buffer cannot stretch it.
    let outputRampFrameCount =
      muteEnd != muteStart
      ? Int((abs(muteEnd - muteStart) * muteRampFrameCount).rounded(.up))
      : frameCount
    guard outputGainStart != 0 || outputGainEnd != 0 else {
      stateBox.clearLevels()
      zeroOutput(outputData)
      return
    }
    // A muted or zero-volume app is silent to the user, so it must not count as
    // active for Adaptive Mix while it fades.
    let analyzes = !isMuted && state.volume != 0
    // At exact unity with no EQ, finite samples pass through untouched.
    let clampsOutput =
      outputGainStart != 1 || outputGainEnd != 1
      || headroomStart != 1 || headroomEnd != 1
      || !equalizerDSP.isBypassed || !managedAudioEqualizerDSP.isBypassed

    var sourcePeak: Float = 0
    var analysisSum: Float = 0
    var analysisSampleCount: UInt32 = 0
    var voiceEnergySum: Float = 0
    var voiceSampleCount: UInt32 = 0
    var finalPeak: Float = 0
    var finalSum: Float = 0
    var finalSampleCount: UInt32 = 0
    var channelOffset = 0
    let inputOffset = tapInputStreamOffset
    let sampleFormat = audioFormatPlan.sampleFormat

    for index in 0..<outputBuffers.count {
      let outputBuffer = outputBuffers[index]
      let bufferChannelCount = max(1, Int(outputBuffer.mNumberChannels))
      let currentChannelOffset = channelOffset
      channelOffset += bufferChannelCount
      guard let outputPointer = outputBuffer.mData else { continue }
      guard inputOffset + index < inputBuffers.count else {
        memset(outputPointer, 0, Int(outputBuffer.mDataByteSize))
        continue
      }

      let inputBuffer = inputBuffers[inputOffset + index]
      guard let inputPointer = inputBuffer.mData else {
        memset(outputPointer, 0, Int(outputBuffer.mDataByteSize))
        continue
      }

      let outputByteCount = Int(outputBuffer.mDataByteSize)
      let copyByteCount = min(Int(inputBuffer.mDataByteSize), outputByteCount)
      guard copyByteCount > 0 else { continue }

      memcpy(outputPointer, inputPointer, copyByteCount)
      if outputByteCount > copyByteCount {
        memset(outputPointer.advanced(by: copyByteCount), 0, outputByteCount - copyByteCount)
      }

      // Headroom comes before either filter so stacked boosts have room.
      TapDSP.applyGain(
        outputPointer,
        byteCount: copyByteCount,
        format: sampleFormat,
        channelsPerFrame: bufferChannelCount,
        from: headroomStart,
        to: headroomEnd,
        clampsFloat: false
      )
      equalizerDSP.process(
        outputPointer,
        byteCount: copyByteCount,
        format: sampleFormat,
        bufferChannelCount: bufferChannelCount,
        channelOffset: currentChannelOffset
      )
      managedAudioEqualizerDSP.process(
        outputPointer,
        byteCount: copyByteCount,
        format: sampleFormat,
        bufferChannelCount: bufferChannelCount,
        channelOffset: currentChannelOffset
      )

      let (preFaderPeak, preFaderSum, preFaderSamples) = TapDSP.levels(
        from: outputPointer,
        byteCount: copyByteCount,
        format: sampleFormat
      )
      sourcePeak = max(sourcePeak, preFaderPeak)
      // Adaptive analysis observes the user's EQ but neither their fader nor
      // its own correction, so it can neither undo the fader nor chase itself.
      if analyzes {
        analysisSum += preFaderSum
        analysisSampleCount += preFaderSamples
        let voice = voiceBandAnalyzer.analyze(
          UnsafeRawPointer(outputPointer),
          byteCount: copyByteCount,
          format: sampleFormat,
          bufferChannelCount: bufferChannelCount,
          channelOffset: currentChannelOffset
        )
        voiceEnergySum += voice.energySum
        voiceSampleCount += voice.sampleCount
      }

      TapDSP.applyGain(
        outputPointer,
        byteCount: copyByteCount,
        format: sampleFormat,
        channelsPerFrame: bufferChannelCount,
        from: outputGainStart,
        to: outputGainEnd,
        rampFrameCount: outputRampFrameCount,
        clampsFloat: clampsOutput
      )

      let (bufferPeak, bufferSum, bufferSamples) = TapDSP.levels(
        from: outputPointer,
        byteCount: copyByteCount,
        format: sampleFormat
      )
      finalPeak = max(finalPeak, bufferPeak)
      finalSum += bufferSum
      finalSampleCount += bufferSamples
    }

    let voiceBandEnergy =
      voiceSampleCount > 0
      ? voiceEnergySum / Float(voiceSampleCount)
      : 0
    stateBox.holdLevels(
      peak: finalPeak,
      rms: TapDSP.rms(sum: finalSum, sampleCount: finalSampleCount),
      sourcePeak: sourcePeak,
      analysisRMS: TapDSP.rms(sum: analysisSum, sampleCount: analysisSampleCount),
      voiceBandEnergy: voiceBandEnergy.isFinite ? voiceBandEnergy : 0
    )
  }
  // REALTIME_CALLBACK_AUDIT_END renderTappedAudio

  // REALTIME_CALLBACK_AUDIT_BEGIN zeroOutput
  private func zeroOutput(_ outOutputData: UnsafeMutablePointer<AudioBufferList>) {
    let buffers = UnsafeMutableAudioBufferListPointer(outOutputData)
    for index in 0..<buffers.count {
      let buffer = buffers[index]
      guard let data = buffer.mData else { continue }
      memset(data, 0, Int(buffer.mDataByteSize))
    }
  }
  // REALTIME_CALLBACK_AUDIT_END zeroOutput
}

/// A value written by one thread and read by another, for a bounded wait
/// whose block may still run after the waiter has given up.
private final class LockedValue<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value
  init(_ value: Value) { self.value = value }
  func set(_ newValue: Value) { lock.withLock { value = newValue } }
  func get() -> Value { lock.withLock { value } }
}

/// Which of an aggregate device's input streams carry the tap.
///
/// Core Audio lists a sub-device's streams first and appends the tap's after
/// them (verified on macOS 27 with a virtual device that has one input
/// stream: the aggregate reported the device's `micr` stream at index 0 and
/// the tap's stream, terminal type unknown, at index 1). When the counts add
/// up, only the trailing tap streams are enabled and the callback addresses
/// them by offset. When they do not, every stream stays enabled and the
/// callback's exact-count check reports the mismatch, which the bounded
/// geometry recovery then handles.
struct TapInputStreamLayout: Equatable, Sendable {
  let tapStreamOffset: Int
  let enabledStreamRange: Range<Int>?

  init(aggregateInputStreamCount: Int, subDeviceInputStreamCount: Int, tapStreamCount: Int) {
    let tapStreamCount = max(1, tapStreamCount)
    let subDeviceInputStreamCount = max(0, subDeviceInputStreamCount)
    if subDeviceInputStreamCount > 0,
      aggregateInputStreamCount == subDeviceInputStreamCount + tapStreamCount
    {
      tapStreamOffset = subDeviceInputStreamCount
      enabledStreamRange = subDeviceInputStreamCount..<aggregateInputStreamCount
    } else {
      tapStreamOffset = 0
      enabledStreamRange = nil
    }
  }
}

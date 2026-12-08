import Foundation

public protocol AudioControlBackend: AnyObject, Sendable {
  func start() async throws
  func stop() async
  func currentSnapshot() async -> AudioSessionSnapshot
  func refresh() async throws -> AudioSessionSnapshot
  func setDesiredVolume(_ volume: Float, forAppID appID: String) async throws
  func setMuted(_ isMuted: Bool, forAppID appID: String) async throws
  func setVolumeBoost(_ boost: Float, forAppID appID: String) async throws
  func setEqualizer(_ settings: EqualizerSettings, forAppID appID: String) async throws
  func setManagedAudioEqualizer(_ settings: GlobalEqualizerSettings) async
  func setPerAppAudioController(_ controller: PerAppAudioController) async
  func setWaveLinkCompatibilityEnabled(_ isEnabled: Bool) async
  func adaptiveAnalysis() async -> [String: AdaptiveAnalysisLevels]
  func setAdaptiveGains(_ gainsDB: [String: Float]) async
  func setVolumeControlMode(_ mode: VolumeControlMode, forDeviceID deviceID: String) async throws
  func pinApp(_ isPinned: Bool, appID: String) async throws
  func applyProfile(_ profile: Profile) async throws -> AudioSessionSnapshot
  func saveCurrentProfile(named name: String) async throws -> Profile
  func recoverRoutes() async throws -> AudioSessionSnapshot
  func autoRestoreDevice() async throws -> AudioSessionSnapshot
  func diagnosticsReport() async -> DiagnosticsReport
  func diagnosticsReport(reprobeCaptureAuthorization: Bool) async -> DiagnosticsReport

  func availableOutputDevices() async -> [AudioDevice]

  func setDefaultOutputDevice(uid: String) async throws

  /// Routes a specific app to a chosen output device (by UID), or nil to follow
  /// the system default. Rebuilds the app's managed route if it has one.
  func setOutputDevice(uid: String?, forAppID appID: String) async throws

  /// Emits once after the default output device changes and the backend has
  /// re-established managed routes, so observers can refresh state and restore
  /// per-device volume presets.
  nonisolated var deviceChangeEvents: AsyncStream<Void> { get }

  /// Emits when an app starts or stops playing and the backend has already
  /// updated its snapshot, so observers can read `currentSnapshot()` instead
  /// of waiting for the next full refresh.
  nonisolated var outputActivityEvents: AsyncStream<Void> { get }

  /// Tears down managed routes for one exact live process lifetime. Mutable
  /// bundle identifiers and reusable PIDs are not teardown authority.
  /// `clearMuteState` must be true only for an explicit exclusion; app
  /// termination passes false to preserve the user's saved mute.
  func releaseControllers(
    forRuntimeIdentity runtimeIdentity: AppRuntimeIdentity,
    clearMuteState: Bool
  ) async

  /// Current per-app output levels keyed by logical ID, for live meters. Cheap
  /// to call; intended to be polled only while a UI surface is visible.
  func audioLevels() async -> [String: AudioLevels]

  /// Applies one complete app intent. The default adapter preserves legacy
  /// conformers until they implement backend-owned generation checks.
  func applyAppIntent(_ intent: AppRouteIntent) async -> AppIntentApplyResult

  /// Applies a profile and reports one ordered result per source entry.
  func applyProfileWithResults(_ profile: Profile, generation: UInt64) async -> ProfileApplyResult

  /// Coarse operating capability used while legacy backends expose only boolean
  /// component/permission status.
  func audioCapabilityMode() async -> AudioCapabilityMode

  /// Structured capture-authorization result. Legacy backends map an ambiguous
  /// false permission boolean to `.undetermined`, never a guessed denial.
  func captureAuthorizationResult() async -> CaptureAuthorizationResult

  /// Stops the backend and reports cleanup confidence.
  func shutdownWithResult() async -> BackendShutdownResult

  /// The first, urgent part of quitting: stop accepting route work and hand
  /// every app back to its own output now, before slower shutdown work.
  /// The snapshot stays readable until `shutdownWithResult`.
  func handBackAppsForShutdown() async

  /// The Wave Link control bridge's last recorded state, or nil when this
  /// backend has no bridge. Cheap: reads a cached value, never talks to
  /// Wave Link.
  func waveLinkBridgeStatus() async -> WaveLinkBridgeStatus?

  /// Runs a read-only connection test against Wave Link (handshake plus a
  /// channel listing) and returns the resulting status, or nil when this
  /// backend has no bridge.
  func probeWaveLinkBridge() async -> WaveLinkBridgeStatus?
}

public extension AudioControlBackend {
  nonisolated var outputActivityEvents: AsyncStream<Void> { AsyncStream { $0.finish() } }

  func waveLinkBridgeStatus() async -> WaveLinkBridgeStatus? { nil }

  func probeWaveLinkBridge() async -> WaveLinkBridgeStatus? { nil }

  func diagnosticsReport(reprobeCaptureAuthorization: Bool) async -> DiagnosticsReport {
    await diagnosticsReport()
  }

  func setManagedAudioEqualizer(_ settings: GlobalEqualizerSettings) async {
    // Legacy and test backends remain source-compatible. Backends that own
    // managed routes override this to propagate the shared EQ to live streams.
  }

  func setPerAppAudioController(_ controller: PerAppAudioController) async {
    // Legacy and test backends remain source-compatible. Backends that arbitrate
    // ownership with another mixer override this to update their route policy.
  }

  func setWaveLinkCompatibilityEnabled(_ isEnabled: Bool) async {
    // Legacy and test backends remain source-compatible.
  }

  func applyAppIntent(_ intent: AppRouteIntent) async -> AppIntentApplyResult {
    let snapshot = await currentSnapshot()
    return AppIntentApplyResult(
      appID: intent.appID,
      generation: intent.generation,
      outcome: .unsupported,
      resultingApp: snapshot.apps.app(matchingAppKey: intent.appID),
      backendStatus: snapshot.backendStatus,
      detail: "This backend does not implement generation-aware complete-intent application."
    )
  }

  func applyProfileWithResults(_ profile: Profile, generation: UInt64) async -> ProfileApplyResult {
    let snapshot = await currentSnapshot()
    let rows = profile.entries.enumerated().map { entryIndex, entry in
      ProfileRowApplyResult(
        entryIndex: entryIndex,
        appID: entry.appID,
        generation: generation,
        outcome: entry.hasLevels ? .unsupported : .membershipOnly,
        resultingApp: nil,
        detail: entry.hasLevels
          ? "This backend does not implement generation-aware profile application."
          : nil
      )
    }
    return ProfileApplyResult(rows: rows, backendStatus: snapshot.backendStatus)
  }

  func audioCapabilityMode() async -> AudioCapabilityMode {
    let status = await currentSnapshot().backendStatus
    return status.isAudioComponentInstalled && status.hasRequiredPermissions ? .full : .limited
  }

  func captureAuthorizationResult() async -> CaptureAuthorizationResult {
    let status = await currentSnapshot().backendStatus
    guard status.isAudioComponentInstalled else { return .unsupported }
    return status.hasRequiredPermissions ? .authorized : .undetermined
  }

  func shutdownWithResult() async -> BackendShutdownResult {
    await stop()
    return BackendShutdownResult(completion: .unverified)
  }

  func handBackAppsForShutdown() async {}

}

private extension Array where Element == AudioApp {
  func app(matchingAppKey appKey: String) -> AudioApp? {
    first { $0.logicalID == appKey } ?? first { $0.id == appKey }
  }
}

/// Linear amplitudes (0...1). A managed app's values are the loudest since the
/// previous poll, so a short peak between polls is not lost.
public struct AudioLevels: Hashable, Sendable {
  /// What the user hears from the app: after its EQ, volume, boost and
  /// Adaptive Mix.
  public var peak: Float
  public var rms: Float
  /// What the app sends before the volume slider (after its EQ). A meter drawn
  /// inside the slider's track fills `sliderPosition * normalize(sourcePeak)`,
  /// so it never runs past the knob and does not count the slider twice.
  public var sourcePeak: Float

  public init(peak: Float, rms: Float, sourcePeak: Float = 0) {
    self.peak = peak
    self.rms = rms
    self.sourcePeak = sourcePeak
  }
}

/// Analysis values used by Adaptive Mix. These values are transient, contain
/// no retained audio samples, and are separate from the final-output UI meters.
public struct AdaptiveAnalysisLevels: Hashable, Sendable {
  public var rms: Float
  public var voiceBandEnergy: Float

  public init(rms: Float, voiceBandEnergy: Float) {
    self.rms = rms.isFinite ? max(0, rms) : 0
    self.voiceBandEnergy = voiceBandEnergy.isFinite ? max(0, voiceBandEnergy) : 0
  }
}

public struct DiagnosticsReport: Codable, Hashable, Sendable {
  public var generatedAt: Date
  public var summary: String
  public var checks: [DiagnosticsCheck]

  public init(generatedAt: Date = .now, summary: String, checks: [DiagnosticsCheck]) {
    self.generatedAt = generatedAt
    self.summary = summary
    self.checks = checks
  }
}

public struct DiagnosticsCheck: Identifiable, Codable, Hashable, Sendable {
  public let id: UUID
  public var title: String
  public var status: DiagnosticsStatus
  public var detail: String

  public init(
    id: UUID = UUID(),
    title: String,
    status: DiagnosticsStatus,
    detail: String
  ) {
    self.id = id
    self.title = title
    self.status = status
    self.detail = detail
  }
}

public enum DiagnosticsStatus: String, Codable, Hashable, Sendable {
  case passed
  case warning
  case failed
  case informational
}

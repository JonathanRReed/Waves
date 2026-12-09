import AppKit
import Foundation
import WavesAudioCore

// MARK: - AppStore value models
//
// Presentation and lifecycle value types the store publishes or returns.
// Runtime-only state stays on AppStore itself.

struct AppToast: Identifiable, Equatable {
  enum Action {
    case retryProfiles
    case turnOnURLLinks

    var title: String {
      switch self {
      case .retryProfiles: "Retry"
      case .turnOnURLLinks: "Turn On"
      }
    }

    var accessibilityLabel: String {
      switch self {
      case .retryProfiles: "Retry saving profiles"
      case .turnOnURLLinks: "Turn on Waves links"
      }
    }
  }
  enum Kind {
    case success
    case warning
    case error
    case info
  }

  let id = UUID()
  let title: String
  let detail: String?
  let kind: Kind
  let duration: Duration
  var action: Action? = nil

  /// The spoken form of the toast, shared by the banner's accessibility label
  /// and the one-shot VoiceOver announcement posted when the toast is added.
  var accessibilityMessage: String {
    let prefix: String
    switch kind {
    case .error:
      prefix = "Error. "
    case .warning:
      prefix = "Warning. "
    case .success, .info:
      prefix = ""
    }
    if let detail, !detail.isEmpty {
      return "\(prefix)\(title). \(detail)"
    }
    return "\(prefix)\(title)"
  }
}

struct EqualizerFocusRequest: Equatable {
  let appID: String
  let source: SourceFilter?
}

/// The mix as it stood the moment before a profile was applied: each visible
/// app's volume/mute/boost, captured so the user can put everything back with
/// one click when they're done (meeting over, game closed). Kept in memory
/// only — a restore point describes a moment, not a preference.
/// A profile row whose output was left alone: its saved device was not
/// connected when the profile was applied, or the profile came from a
/// `waves://` link, which may not move an app to another output.
struct SkippedProfileOutput: Equatable, Sendable {
  let appID: String
  let deviceName: String?
  var withheldFromLink = false
}

/// What a profile apply could not do with EQ and output, in plain sentences.
struct ProfileSoundNotes: Equatable, Sendable {
  var sentences: [String] = []
  /// True when another router kept an app's EQ or output, which deserves a
  /// warning; a device that simply isn't connected does not.
  var routerHeldSound = false
  /// Apps whose saved EQ or output did not apply.
  var affectedAppIDs: Set<String> = []

  var isEmpty: Bool { sentences.isEmpty }
}

/// The volume an app had before the user's last volume change, kept for one
/// step of undo. It belongs to the output the change was heard on: on another
/// output that level means something else.
struct VolumeUndo: Equatable {
  let volume: Float
  let outputUID: String?
}

/// "Hear only this app": the other apps Waves muted for it.
///
/// Solo mutes are session-only. Their ownership is the same automatic-mute
/// ownership a call mute uses, so a user mute, a profile row that sets mute,
/// exclusion or quitting takes the app back from solo.
struct SoloSession: Equatable {
  var appID: String
  /// Every app solo muted, whether or not it still owns that mute.
  var mutedAppIDs: Set<String> = []
  /// Apps the user muted or unmuted during solo. Solo leaves them alone.
  var userChangedAppIDs: Set<String> = []
}

struct MixRestorePoint: Equatable {
  /// Name of the profile whose application created this restore point.
  let profileName: String
  /// Level-bearing entries for every app that was visible when captured.
  let entries: [ProfileEntry]
  let capturedAt: Date
}

/// Explicit fields layered onto the store's latest confirmed complete app state.
/// `replacesTargetDevice` distinguishes "leave the route alone" from an explicit
/// nil target (follow the system default).
struct AppIntentOverrides: Sendable {
  var desiredVolume: Float?
  var isMuted: Bool?
  var volumeBoost: Float?
  var equalizerSettings: EqualizerSettings?
  var targetDeviceUID: String?
  var replacesTargetDevice: Bool
  var isExcluded: Bool?
  var muteSource: MuteSource?

  init(
    desiredVolume: Float? = nil,
    isMuted: Bool? = nil,
    volumeBoost: Float? = nil,
    equalizerSettings: EqualizerSettings? = nil,
    targetDeviceUID: String? = nil,
    replacesTargetDevice: Bool = false,
    isExcluded: Bool? = nil,
    muteSource: MuteSource? = nil
  ) {
    self.desiredVolume = desiredVolume
    self.isMuted = isMuted
    self.volumeBoost = volumeBoost
    self.equalizerSettings = equalizerSettings
    self.targetDeviceUID = targetDeviceUID
    self.replacesTargetDevice = replacesTargetDevice
    self.isExcluded = isExcluded
    self.muteSource = muteSource
  }
}

enum AppIntentPersistencePolicy: Sendable {
  case none
  case acceptedUserIntent(updateDevicePreset: Bool)
}

enum AppIntentFeedbackPolicy: Sendable {
  case none
  case directControl(
    successTitle: String,
    successDetail: String?,
    failureTitle: String
  )
  case exclusion(appName: String, announce: Bool)
  case reinclusion(appName: String, announce: Bool)
}

struct AppIntentProjection: Sendable {
  let generation: UInt64
  let intent: AppRouteIntent
  let muteSource: MuteSource?
}

enum AcceptedIntentPersistenceResult {
  case notRequested
  case saved
  case settingsFailed(String)
  case devicePresetFailed(String)
}

struct ProfilePersistenceResult {
  var settingsError: String?
  var devicePresetError: String?

  var isFullySaved: Bool {
    settingsError == nil && devicePresetError == nil
  }
}

enum AppStartupState: Equatable {
  case idle
  case awaitingPrivacy
  case savingPrivacyConsent
  case startingAudio
  case running
  case failed(String)
  case shuttingDown
}

enum ProfileSaveResult: Equatable, Sendable {
  case saved(UUID)
  case unavailableDuringShutdown
  case blankName
  case nameTooLong(maximum: Int)
  case duplicateName(String)
  case noEligibleApps
  case noMixToSave
  case profileStillApplying
  case tooManyProfiles(maximum: Int)

  var savedProfileID: UUID? {
    guard case .saved(let id) = self else { return nil }
    return id
  }

  var message: String? {
    switch self {
    case .saved:
      nil
    case .unavailableDuringShutdown:
      "Waves is closing. Reopen it before saving this profile."
    case .blankName:
      "Enter a profile name."
    case .nameTooLong(let maximum):
      "Keep the profile name to \(maximum) characters or fewer."
    case .duplicateName(let name):
      "A profile named “\(name)” already exists."
    case .noEligibleApps:
      "Select at least one app that is not excluded from Waves."
    case .noMixToSave:
      "Waves isn't managing any app's sound yet. Change an app's volume, then save."
    case .profileStillApplying:
      "A profile is still being applied. Try again in a moment."
    case .tooManyProfiles(let maximum):
      "Waves keeps up to \(maximum) profiles. Delete one to save another."
    }
  }
}

enum AppShutdownCompletion: Hashable, Sendable {
  case clean
  case degraded
}

struct FrontmostApplication: Equatable, Sendable {
  let bundleID: String?
  let pid: Int32
  let name: String?
}

/// A store file Waves found unreadable at launch and reset to defaults.
struct RecoveredStoreFile: Equatable, Sendable {
  let store: PersistenceStoreIdentifier
  /// Where the unreadable original was kept; nil when it could not be kept.
  let backupURL: URL?
}

enum PersistenceStoreIdentifier: String, Hashable, Sendable {
  case preferences
  case profiles
  case session
  case deviceVolumePresets
  case privacySetup

  var displayName: String {
    switch self {
    case .preferences: "settings"
    case .profiles: "profiles"
    case .session: "session"
    case .deviceVolumePresets: "device presets"
    case .privacySetup: "privacy setup"
    }
  }
}

struct AppShutdownResult: Hashable, Sendable {
  let completion: AppShutdownCompletion
  let persistenceDegradations: [String]
  let backendResult: BackendShutdownResult?

  init(
    persistenceDegradations: [String] = [],
    backendResult: BackendShutdownResult? = nil
  ) {
    var seen = Set<String>()
    self.persistenceDegradations = persistenceDegradations.filter {
      seen.insert($0).inserted
    }
    self.backendResult = backendResult
    let backendIsClean = backendResult.map { $0.completion == .clean } ?? true
    self.completion =
      self.persistenceDegradations.isEmpty && backendIsClean
      ? .clean
      : .degraded
  }
}

struct AppStoreLifecycleSnapshot: Equatable, Sendable {
  let intent: AppIntentCoordinatorLifecycleSnapshot
  let persistence: AppStorePersistenceLifecycleSnapshot
  let adaptive: AdaptiveMixCoordinatorLifecycleSnapshot
  let deviceSuppression: DeviceChangeSuppressionLifecycleSnapshot
  let startupTaskCount: Int
  let ownedOperationCount: Int
  let hasLevelPoll: Bool
  let hasSessionMaintenance: Bool
  let toastDismissalCount: Int
  let lingerTaskCount: Int
  let observerCount: Int
  let backendStarted: Bool

  var isIdle: Bool {
    intent == .idle
      && persistence == .idle
      && adaptive == .idle
      && deviceSuppression == .idle
      && startupTaskCount == 0
      && ownedOperationCount == 0
      && !hasLevelPoll
      && !hasSessionMaintenance
      && toastDismissalCount == 0
      && lingerTaskCount == 0
      && observerCount == 0
      && !backendStarted
  }
}

struct GuidedMixerTourPresentation: Equatable, Sendable {
  let moment: GuidedMixerTourMoment
  let appName: String
  let isTargetAvailable: Bool
}

enum PrivacySetupPresentationState: Equatable {
  case hidden
  case awaitingPrivacy
  case savingConsent
  case startingAudio
  case startupFailed(String)
}

struct OnboardingState: Equatable {
  var hasCompletedPrivacySetup = false
  var captureAuthorization: CaptureAuthorizationResult?
  var audioComponentInstalled = false
  var permissionsGranted = false
  // Default false (matching the other flags' needs-action default) so the step
  // starts in needs-action until syncOnboarding confirms a live output device,
  // rather than optimistically asserting a device before the first sync.
  var outputDeviceVisible = false
  var routeHealthReady = false
  var launchAtLoginEnabled = false
  var launchAtLoginRequiresApproval = false
}

extension Notification.Name {
  /// Posted when the user toggles keyboard shortcuts so the app delegate can
  /// install or remove the system-wide key monitor.
  static let wavesKeyboardShortcutsPreferenceChanged = Notification.Name("WavesKeyboardShortcutsPreferenceChanged")
}

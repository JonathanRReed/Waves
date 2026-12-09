enum OnboardingExperience {
  static let currentVersion = 1
  /// The What's New card's content version. Raise it when the card changes so
  /// people who dismissed an earlier card see the new one once after updating.
  /// It is separate from `currentVersion`, which would also re-run setup.
  static let whatsNewVersion = 3
}

enum GuidedSetupPhase: Equatable, Sendable {
  case welcome
  case waitingForMacOS
  case readiness
  case ready
}

enum InstallLocationClassification: Equatable, Sendable {
  case applications
  case mountedDiskImage
  case readOnlyExternal
  case ordinaryWritable

  var needsAdvisory: Bool {
    switch self {
    case .mountedDiskImage, .readOnlyExternal:
      true
    case .applications, .ordinaryWritable:
      false
    }
  }
}

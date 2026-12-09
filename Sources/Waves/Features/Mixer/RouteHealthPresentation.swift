import WavesAudioCore

/// Why a row has a sentence instead of a slider. Nil means Waves can control
/// the app.
enum MixerRowBlock: Equatable, Sendable {
  case heldSilent
  case excluded
  case routedByWaveLink
  case waveLinkMix
  case reconnecting
  case recoveryStopped
  case outputMissing
  case noAudio

  init?(app: AudioApp, isExcluded: Bool, outputIDs: Set<String>) {
    if app.isHeldSilentByWaves {
      self = .heldSilent
      return
    }
    if isExcluded {
      self = .excluded
      return
    }
    switch app.routeHealthContext {
    case .verifiedRouterOwnership, .unattributableRouterFallback: self = .routedByWaveLink
    case .routerMixedOutput: self = .waveLinkMix
    case .geometryRecoveryInProgress: self = .reconnecting
    case .geometryRecoveryExhausted: self = .recoveryStopped
    case .waveLinkBridge: return nil
    case nil:
      // Waves hands an app back when its chosen output goes away, so the
      // level and mute on this row would be claims it no longer enforces.
      if let uid = app.targetDeviceUID, !outputIDs.isEmpty, !outputIDs.contains(uid),
        app.routingState != .managed
      {
        self = .outputMissing
      } else if app.routingState == .error, app.hasNoAudioCapability {
        self = .noAudio
      } else {
        return nil
      }
    }
  }

  func sentence(for app: AudioApp) -> String {
    switch self {
    case .heldSilent: "Silent because Waves couldn't let go of it. Quit Waves to hear it."
    case .excluded: "Excluded. Waves leaves its sound alone."
    case .routedByWaveLink: "Wave Link is active. Adjust \(app.displayName) there."
    case .waveLinkMix: "This is Wave Link's mix. Adjust each app in Wave Link."
    case .reconnecting: "Reconnecting audio. Controls come back in a moment."
    case .recoveryStopped: "Waves couldn't reconnect this app's audio."
    case .outputMissing: "Output disconnected. Waves isn't controlling its volume or mute."
    case .noAudio: "No audio stream that Waves can control."
    }
  }
}

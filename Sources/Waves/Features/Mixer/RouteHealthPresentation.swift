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

  init?(
    app: AudioApp, isExcluded: Bool, outputIDs: Set<String>, savedOutputUID: String? = nil
  ) {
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
      if let uid = app.targetDeviceUID ?? savedOutputUID, !outputIDs.isEmpty,
        !outputIDs.contains(uid), app.routingState != .managed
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

/// A failed route in one line, for the menu bar. The main window has the full
/// reason.
struct RouteErrorSummary: Equatable {
  let sentence: String
  let offersRetry: Bool

  init(app: AudioApp) {
    if app.hasAmbiguousIdentity {
      sentence = "Close its duplicate to control it."
      offersRetry = false
    } else if app.routeHealthContext == .waveLinkBridge {
      sentence = "Wave Link didn't take that change."
      offersRetry = false
    } else {
      sentence = "Couldn't take over its audio."
      offersRetry = true
    }
  }
}

extension AppStore {
  /// The output picked for this app. A restore to a missing device fails and
  /// leaves the row on the default, so the saved choice counts too.
  func chosenOutputUID(for app: AudioApp) -> String? {
    app.targetDeviceUID ?? preferences.appAudioIntents[app.logicalID]?.targetDeviceUID
  }

  func rowBlock(for app: AudioApp) -> MixerRowBlock? {
    MixerRowBlock(
      app: app, isExcluded: isExcluded(app), outputIDs: Set(availableDevices.map(\.id)),
      savedOutputUID: chosenOutputUID(for: app))
  }

  /// Tries one failed route again, at the saved settings when there are any.
  func retryRoute(for app: AudioApp) {
    guard preferences.appAudioIntents[app.logicalID] != nil else {
      startAppIntentTransaction(
        forAppID: app.logicalID, overrides: AppIntentOverrides(), reason: .userEdit,
        persistencePolicy: .none, feedbackPolicy: .none, optimistic: false)
      return
    }
    startOwnedOperation { store in
      _ = await store.restoreConfiguredApp(
        appID: app.logicalID,
        defaultReason: .userEdit,
        deviceID: store.currentDeviceID,
        includeDevicePreset: store.preferences.enablePerDeviceVolumePresets
      )
    }
  }
}

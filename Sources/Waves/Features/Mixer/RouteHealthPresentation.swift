import WavesAudioCore

struct RouteHealthPresentation: Equatable, Sendable {
  enum Tone: Equatable, Sendable {
    case active
    case success
    case neutral
    case warning
    case error
  }

  let title: String
  let value: String
  let help: String
  let symbolName: String
  let tone: Tone

  var accessibilityLabel: String { "Route status: \(title)" }
  var accessibilityValue: String { value }

  init(app: AudioApp) {
    switch app.routeHealthContext {
    case .verifiedRouterOwnership:
      self.init(
        title: "Wave Link route",
        value: "Claimed by verified Wave Link",
        help: "Wave Link is routing this app. Waves is monitoring only; adjust the app in Wave Link.",
        symbolName: "arrow.triangle.branch",
        tone: .warning
      )
    case .unattributableRouterFallback:
      self.init(
        title: "Conservative handoff",
        value: "Wave Link is mixing this app",
        help: "Wave Link is mixing, and macOS cannot tell Waves which apps it captures. Waves is monitoring only so this app is never heard twice. Adjust it in Wave Link.",
        symbolName: "questionmark.diamond",
        tone: .warning
      )
    case .routerMixedOutput:
      self.init(
        title: "Wave Link mixed output",
        value: "Upstream mix left untouched",
        help: "Waves never wraps Wave Link's mixed output. Control upstream apps in Wave Link.",
        symbolName: "waveform.path.badge.minus",
        tone: .warning
      )
    case .waveLinkBridge:
      self.init(
        title: "Managed through Wave Link",
        value: "Volume and mute via Wave Link",
        help: app.notes ?? "Waves sends volume and mute to this app's Wave Link channel instead of adding a second audio route.",
        symbolName: "link.circle.fill",
        tone: .success
      )
    case .geometryRecoveryInProgress:
      self.init(
        title: "Recovering route",
        value: "Audio geometry changed",
        help: "Waves is rebuilding this route outside the realtime audio callback.",
        symbolName: "arrow.triangle.2.circlepath",
        tone: .warning
      )
    case .geometryRecoveryExhausted:
      self.init(
        title: "Recovery failed",
        value: "Geometry retry limit reached",
        help: app.notes ?? "Route recovery reached its retry limit. Use Recover Routes or restart Waves.",
        symbolName: "exclamationmark.octagon.fill",
        tone: .error
      )
    case nil:
      switch app.routingState {
      case .managed:
        self.init(
          title: "Managed",
          value: "Waves route active",
          help: "Waves is managing this app's audio route.",
          symbolName: "checkmark.circle.fill",
          tone: .success
        )
      case .live:
        self.init(
          title: "Live",
          value: "Audio detected",
          help: "Audio is playing and ready for per-app control.",
          symbolName: "waveform",
          tone: .active
        )
      case .monitorOnly:
        self.init(
          title: "Monitoring only",
          value: "Ready when you adjust a control",
          help: "Waves can see this app. Move its slider or mute it to start per-app control.",
          symbolName: "eye.circle",
          tone: .neutral
        )
      case .recent:
        self.init(
          title: "Recent",
          value: "Audio is currently quiet",
          help: "This app played audio recently.",
          symbolName: "clock.fill",
          tone: .neutral
        )
      case .error:
        self.init(
          title: "Route error",
          value: app.notes ?? "Route setup failed",
          help: app.notes ?? "Waves could not establish this app's route.",
          symbolName: "exclamationmark.triangle.fill",
          tone: .error
        )
      }
    }
  }

  private init(
    title: String,
    value: String,
    help: String,
    symbolName: String,
    tone: Tone
  ) {
    self.title = title
    self.value = value
    self.help = help
    self.symbolName = symbolName
    self.tone = tone
  }
}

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

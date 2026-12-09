import AppKit
import Foundation
import WavesAudioCore

@MainActor
struct ControlCommandHandler {
  let store: AppStore
  var testingPreflightFailure: ((ControlRequest) -> ControlError?)? = nil

  struct HandlingResult {
    let response: ControlResponse
    let session: Session
  }

  /// One connection's session state. Held by the connection, passed in, so the
  /// handler itself stays stateless and testable.
  struct Session {
    var didHandshake = false
    var isSubscribed = false
  }

  enum PreparedRequest {
    case immediate(HandlingResult)
    case deferred(@MainActor () async -> HandlingResult)

    @MainActor func result() async -> HandlingResult {
      switch self {
      case let .immediate(result): result
      case let .deferred(resolve): await resolve()
      }
    }
  }

  func handle(_ request: ControlRequest, session: Session) async -> HandlingResult {
    await prepare(request, session: session).result()
  }

  func prepare(_ request: ControlRequest, session: Session) -> PreparedRequest {
    if let error = testingPreflightFailure?(request) {
      return .immediate(result(.failure(id: request.id, error), session: session))
    }
    guard store.preferences.enableExternalControl else {
      return .immediate(result(.failure(id: request.id, .notPermitted), session: session))
    }
    guard request.cmd == .hello || session.didHandshake else {
      return .immediate(result(.failure(id: request.id, .malformedRequest), session: session))
    }

    var updatedSession = session
    let response: ControlResponse
    switch request.cmd {
    case .hello:
      response = handleHello(request, session: &updatedSession)
    case .subscribe:
      updatedSession.isSubscribed = true
      response = .success(id: request.id)
    case .unsubscribe:
      updatedSession.isSubscribed = false
      response = .success(id: request.id)
    case .listApps:
      response = handleListApps(request)
    case .setVolume, .adjustVolume, .setMute, .toggleMute:
      let (accepted, transaction) = beginMutation(request)
      if request.confirm == true, let transaction {
        return .deferred { await result(confirmMutation(accepted, transaction: transaction), session: session) }
      }
      response = accepted
    case .listProfiles:
      var profiles = ControlResponse.success(id: request.id)
      profiles.profiles = store.profiles.map(\.name)
      response = profiles
    case .getIcon:
      return .deferred { await result(handleGetIcon(request), session: session) }
    case .setBoost:
      return .deferred { await result(handleSetBoost(request), session: session) }
    case .applyProfile:
      return .deferred { await result(handleApplyProfile(request), session: session) }
    case .refresh:
      return .deferred { await result(handleRefresh(request), session: session) }
    }
    return .immediate(result(response, session: updatedSession))
  }

  private func result(_ response: ControlResponse, session: Session) -> HandlingResult {
    var response = response
    if response.error == .audioNotRunning, let detail = store.audioUnavailableDetail {
      response.message = detail
    }
    return HandlingResult(response: response, session: session)
  }

  private func handleHello(_ request: ControlRequest, session: inout Session) -> ControlResponse {
    // A client that does not name a version is assumed to speak the current one;
    // one that names a different version is refused rather than half-served.
    let requested = request.protocolVersion ?? ControlProtocol.version
    guard requested == ControlProtocol.version else {
      return .failure(id: request.id, .unsupportedProtocol)
    }
    session.didHandshake = true

    var response = ControlResponse.success(id: request.id)
    response.protocolVersion = ControlProtocol.version
    response.appVersion = AppVersion.short
    response.build = AppVersion.build
    response.commands = ControlCommand.allCases.map(\.rawValue)
    response.confirmVolumeAndMute = true
    return response
  }

  private func handleListApps(_ request: ControlRequest) -> ControlResponse {
    var response = ControlResponse.success(id: request.id)
    response.apps = store.controlApps()
    return response
  }

  private func handleGetIcon(_ request: ControlRequest) async -> ControlResponse {
    guard let appID = request.app else {
      return .failure(id: request.id, .missingParameter)
    }
    // Never shorten an identifier into the key of a different app.
    guard appID.count <= ControlRequest.maximumAppIDLength else {
      return .failure(id: request.id, .unknownApp)
    }
    guard let app = store.controlApp(forID: appID) else {
      return .failure(id: request.id, .unknownApp)
    }
    var response = ControlResponse.success(id: request.id)
    response.app = appID
    if let iconData = app.iconTIFFData {
      response.icon = await Task.detached(priority: .utility) {
        ControlIconEncoder.base64PNG(iconData)
      }.value
    }
    return response
  }

  private enum MutationTarget {
    case success(AudioApp)
    case failure(ControlError)
  }

  private func mutationTarget(_ request: ControlRequest) -> MutationTarget {
    guard let appID = request.app else { return .failure(.missingParameter) }
    // Never shorten an identifier into the key of a different app.
    guard appID.count <= ControlRequest.maximumAppIDLength else { return .failure(.unknownApp) }
    guard store.isAudioRunning else { return .failure(.audioNotRunning) }
    guard let app = store.controlApp(forID: appID) else { return .failure(.unknownApp) }
    guard !store.isExcluded(app) else { return .failure(.appExcluded) }
    return .success(app)
  }

  private func beginMutation(_ request: ControlRequest) -> (ControlResponse, Task<AppIntentApplyResult, Never>?) {
    let app: AudioApp
    switch mutationTarget(request) {
    case let .success(target): app = target
    case let .failure(error): return (.failure(id: request.id, error), nil)
    }
    var response = ControlResponse.success(id: request.id)
    response.app = app.logicalID
    let transaction: Task<AppIntentApplyResult, Never>?

    switch request.cmd {
    case .setVolume, .adjustVolume:
      let target: Float?
      if request.cmd == .adjustVolume, let delta = request.delta, delta.isFinite {
        target = LevelRange.volume.clamped(Double(app.desiredVolume) + Double(delta))
      } else {
        target = request.cmd == .setVolume ? LevelRange.volume.clamped(request.volume) : nil
      }
      guard let target else { return (.failure(id: request.id, .missingParameter), nil) }
      transaction = store.commitDesiredVolume(target, for: app)
      response.volume = target
    case .setMute, .toggleMute:
      let target = request.cmd == .toggleMute ? !app.isMuted : request.muted
      guard let target else { return (.failure(id: request.id, .missingParameter), nil) }
      transaction = store.setMuted(target, for: app)
      response.muted = target
    default:
      return (.failure(id: request.id, .malformedRequest), nil)
    }

    guard let transaction else { return (.failure(id: request.id, .notApplied), nil) }
    return (response, transaction)
  }

  private func confirmMutation(
    _ accepted: ControlResponse,
    transaction: Task<AppIntentApplyResult, Never>
  ) async -> ControlResponse {
    let result = await store.externalControlResult(transaction)
    switch result.outcome {
    case .applied, .noChange:
      var response = accepted
      if accepted.volume != nil {
        response.volume = result.app?.desiredVolume
      } else {
        response.muted = result.app?.isMuted
      }
      return response
    case .excluded:
      return .failure(id: accepted.id, .appExcluded)
    case .unavailable, .unsupported:
      return .failure(id: accepted.id, .routeUnavailable)
    case .superseded, .failed:
      return .failure(id: accepted.id, .notApplied)
    }
  }

  /// Boost is the one control that makes an app louder than its own level,
  /// so it follows the mixer exactly: refused (never clamped) outside the
  /// Boost menu's 1...4, refused for excluded apps and for routes the mixer
  /// disables Boost on, and answered only once the route has taken it.
  private func handleSetBoost(_ request: ControlRequest) async -> ControlResponse {
    let app: AudioApp
    switch mutationTarget(request) {
    case let .success(target): app = target
    case let .failure(error): return .failure(id: request.id, error)
    }
    guard request.boost != nil else {
      return .failure(id: request.id, .missingParameter)
    }
    guard let boost = LevelRange.validatedBoostChoice(request.boost) else {
      return .failure(id: request.id, .invalidParameter)
    }
    guard MixerRouteControlPolicy(app: app).allowsDSPControl else {
      return .failure(id: request.id, .routeUnavailable)
    }

    switch await store.applyExternalBoost(boost, to: app) {
    case .applied, .noChange:
      var response = ControlResponse.success(id: request.id)
      response.app = app.logicalID
      response.boost = boost
      return response
    case .excluded:
      return .failure(id: request.id, .appExcluded)
    case .unavailable, .unsupported:
      return .failure(id: request.id, .routeUnavailable)
    case .superseded, .failed:
      return .failure(id: request.id, .notApplied)
    }
  }

  private func handleApplyProfile(_ request: ControlRequest) async -> ControlResponse {
    guard let name = request.profile else {
      return .failure(id: request.id, .missingParameter)
    }
    guard AutomationCommandParser.isAcceptableProfileName(name) else {
      return .failure(id: request.id, .invalidParameter)
    }
    guard store.isAudioRunning else {
      return .failure(id: request.id, .audioNotRunning)
    }
    guard let profile = store.automationProfile(named: name) else {
      return .failure(id: request.id, .unknownProfile)
    }
    guard
      let (result, settingsSaved, soundSkippedAppIDs) =
        await store.applyProfileForExternalControl(profile)
    else {
      return .failure(id: request.id, .notApplied)
    }

    var counts = ControlProfileResult(name: profile.name, applied: 0, savedForLater: 0, skipped: 0, failed: 0)
    for (entry, row) in zip(profile.entries, result.rows) where entry.hasLevels {
      switch row.outcome {
      case .applied, .noChange:
        if soundSkippedAppIDs.contains(entry.appID) {
          counts.partial += 1
        } else {
          counts.applied += 1
        }
      // Levels for an app that is not running exist only in saved settings.
      case .unavailable where settingsSaved: counts.savedForLater += 1
      case .unavailable: counts.failed += 1
      case .excluded: counts.skipped += 1
      // Stripping an unconnected output can leave a row with nothing to apply.
      case .membershipOnly:
        if soundSkippedAppIDs.contains(entry.appID) { counts.partial += 1 }
      case .failed, .unsupported, .superseded: counts.failed += 1
      }
    }
    var response =
      counts.failed == 0 && counts.partial == 0
      ? ControlResponse.success(id: request.id)
      : ControlResponse.failure(id: request.id, .notApplied)
    response.profile = counts
    return response
  }

  private func handleRefresh(_ request: ControlRequest) async -> ControlResponse {
    guard store.isAudioRunning,
      let refresh = store.startRefresh(announce: true, reevaluateAutomation: true)
    else {
      return .failure(id: request.id, .audioNotRunning)
    }
    guard await refresh.value else {
      return .failure(id: request.id, .notApplied)
    }
    var response = ControlResponse.success(id: request.id)
    response.apps = store.controlApps()
    return response
  }

}

/// Re-encodes captured icon data off the main actor. The source `Data` is
/// Sendable and has already been detached from NSWorkspace/AppKit state.
enum ControlIconEncoder {
  static let maximumEncodedBytes = 512 * 1024

  nonisolated static func boundedBase64PNG(_ encoded: String?) -> String? {
    guard let encoded, encoded.utf8.count <= maximumEncodedBytes else { return nil }
    return encoded
  }

  nonisolated static func base64PNG(_ tiffData: Data, side: CGFloat = 144) -> String? {
    // Validate side dimension to prevent non-finite numbers, zero/negative, or oversized dimensions from causing memory issues or crashes.
    guard side.isFinite, side > 0, side <= 2048 else { return nil }
    guard let image = NSImage(data: tiffData) else { return nil }
    let target = NSSize(width: side, height: side)
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(side),
        pixelsHigh: Int(side),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      )
    else { return nil }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = context
    image.draw(in: NSRect(origin: .zero, size: target))
    context.flushGraphics()

    return boundedBase64PNG(rep.representation(using: .png, properties: [:])?.base64EncodedString())
  }
}

import Foundation
import Observation
import WavesAudioCore

struct GuidedSetupFacts: Equatable, Sendable {
  var hasAcceptedPrivacy: Bool
  var captureAuthorization: CaptureAuthorizationResult?
  var audioComponentInstalled: Bool
  var outputDeviceVisible: Bool
  var routeHealthReady: Bool
  var isAudioRunning: Bool
  /// Why the last audio start failed. Nil while it is starting or running.
  var startupFailure: String? = nil

  static let empty = GuidedSetupFacts(
    hasAcceptedPrivacy: false,
    captureAuthorization: nil,
    audioComponentInstalled: false,
    outputDeviceVisible: false,
    routeHealthReady: false,
    isAudioRunning: false
  )

  var isReadyForCoreMixing: Bool {
    hasAcceptedPrivacy
      && captureAuthorization == .authorized
      && audioComponentInstalled
      && outputDeviceVisible
      && isAudioRunning
  }
}

enum RequiredReadinessIssueID: Equatable, Sendable {
  case audioStartup
  case audioCapture
  case outputDevice
  case managedRoutes
}

enum RequiredReadinessSeverity: Equatable, Sendable {
  case blocking
  case warning
}

enum GuidedSetupRepairAction: Equatable, Sendable {
  case recheck
  case openCaptureSettings
  case openSoundSettings
  case recoverRoutes
}

struct RequiredReadinessIssue: Equatable, Identifiable, Sendable {
  let id: RequiredReadinessIssueID
  let title: String
  let detail: String
  let severity: RequiredReadinessSeverity
  let repairAction: GuidedSetupRepairAction
}

struct GuidedSetupActions {
  let acceptPrivacyAndStart: @MainActor () async -> Void
  let currentFacts: @MainActor () -> GuidedSetupFacts
  let refreshDiagnostics: @MainActor () async -> Void
}

@Observable
@MainActor
final class GuidedSetupCoordinator {
  typealias Sleep = @Sendable (Duration) async throws -> Void

  private(set) var phase: GuidedSetupPhase
  private(set) var facts = GuidedSetupFacts.empty
  private let readinessStabilityInterval: Duration
  private let sleep: Sleep
  private var activeStabilityToken: UUID?
  private var tasks: [UUID: Task<Void, Never>] = [:]

  init(
    initialPhase: GuidedSetupPhase = .welcome,
    readinessStabilityInterval: Duration = .milliseconds(350),
    sleep: @escaping Sleep = { duration in try await Task.sleep(for: duration) }
  ) {
    phase = initialPhase
    self.readinessStabilityInterval = readinessStabilityInterval
    self.sleep = sleep
  }

  var trackedTaskCount: Int { tasks.count }

  var issues: [RequiredReadinessIssue] {
    Self.readinessIssues(for: facts)
  }

  var warnings: [RequiredReadinessIssue] {
    issues.filter { $0.severity == .warning }
  }

  func update(facts: GuidedSetupFacts) {
    self.facts = facts

    if phase == .ready, !facts.isReadyForCoreMixing {
      phase = .readiness
    }

    if phase == .waitingForMacOS, facts.hasAcceptedPrivacy {
      phase = .readiness
    }

    reconcileStableReadiness()
  }

  func performPrimaryAction(using actions: GuidedSetupActions) async {
    switch phase {
    case .welcome:
      guard !facts.hasAcceptedPrivacy else {
        phase = .readiness
        reconcileStableReadiness()
        return
      }
      phase = .waitingForMacOS
      await actions.acceptPrivacyAndStart()
      update(facts: actions.currentFacts())
      if !facts.hasAcceptedPrivacy {
        phase = .welcome
      }
    case .waitingForMacOS:
      update(facts: actions.currentFacts())
    case .readiness:
      reconcileStableReadiness()
    case .ready:
      break
    }
  }

  func performRepair(
    _ action: GuidedSetupRepairAction,
    using actions: GuidedSetupActions
  ) async {
    guard action == .recheck else { return }
    await actions.acceptPrivacyAndStart()
    await actions.refreshDiagnostics()
    update(facts: actions.currentFacts())
  }

  func cancel() {
    cancelStableAdvance()
  }

  func drain() async {
    while !tasks.isEmpty {
      let pending = Array(tasks.values)
      for task in pending { await task.value }
    }
  }

  private func reconcileStableReadiness() {
    guard phase == .readiness, facts.isReadyForCoreMixing else {
      cancelStableAdvance()
      return
    }
    scheduleStableAdvanceIfNeeded()
  }

  private func scheduleStableAdvanceIfNeeded() {
    guard activeStabilityToken == nil else { return }
    let token = UUID()
    activeStabilityToken = token
    let sleep = sleep
    let interval = readinessStabilityInterval
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await sleep(interval)
      } catch {
        finishTask(token: token)
        return
      }
      guard !Task.isCancelled,
        activeStabilityToken == token,
        phase == .readiness,
        facts.isReadyForCoreMixing
      else {
        finishTask(token: token)
        return
      }
      activeStabilityToken = nil
      phase = .ready
      finishTask(token: token)
    }
    tasks[token] = task
  }

  private func cancelStableAdvance() {
    guard let activeStabilityToken else { return }
    tasks[activeStabilityToken]?.cancel()
    self.activeStabilityToken = nil
  }

  private func finishTask(token: UUID) {
    tasks.removeValue(forKey: token)
    if activeStabilityToken == token {
      activeStabilityToken = nil
    }
  }

  private static func readinessIssues(for facts: GuidedSetupFacts) -> [RequiredReadinessIssue] {
    // Until audio runs, every other fact is still unread. Reporting them would
    // show a list of problems that do not exist while Waves is starting.
    guard facts.isAudioRunning else {
      guard let failure = facts.startupFailure else { return [] }
      return [
        RequiredReadinessIssue(
          id: .audioStartup,
          title: "Waves couldn’t start audio",
          detail: failure,
          severity: .blocking,
          repairAction: .recheck
        )
      ]
    }

    var result: [RequiredReadinessIssue] = []

    if facts.captureAuthorization != .authorized {
      var title = "Allow Waves to capture app audio"
      var detail = SystemSettingsDestination.audioCaptureInstructions
      // A failed check is not a refusal, and its status is what a report needs.
      if case .probeFailed(let status) = facts.captureAuthorization {
        title = "Waves couldn’t check audio access"
        detail = "The check failed with status \(status). \(detail)"
      }
      result.append(
        RequiredReadinessIssue(
          id: .audioCapture,
          title: title,
          detail: detail,
          severity: .blocking,
          repairAction: .openCaptureSettings
        )
      )
    }

    if !facts.outputDeviceVisible {
      result.append(
        RequiredReadinessIssue(
          id: .outputDevice,
          title: "Choose an audio output",
          detail: "Connect or select speakers or headphones in Sound settings.",
          severity: .blocking,
          repairAction: .openSoundSettings
        )
      )
    }

    // Routes cannot be healthy while permission or an output is missing, so
    // they are only a problem of their own once both are there.
    if result.isEmpty, !facts.routeHealthReady {
      result.append(
        RequiredReadinessIssue(
          id: .managedRoutes,
          title: "Some app audio needs repair",
          detail: "You can start now, or rebuild the routes first.",
          severity: .warning,
          repairAction: .recoverRoutes
        )
      )
    }

    return result
  }
}

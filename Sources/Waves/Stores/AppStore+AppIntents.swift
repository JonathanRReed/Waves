import AppKit
import Foundation
import WavesAudioCore

// MARK: - Complete app-intent transactions
//
// Every user-facing audio change flows through here as a generation-stamped
// transaction: construct the complete intent, project it optimistically, hand
// it to the coordinator, then reconcile the backend's result.

extension AppStore {
  func applyProfileEntries(
    _ profile: Profile,
    generation: UInt64,
    reason: AppRouteIntentReason
  ) async -> ProfileApplyResult {
    var rows: [ProfileRowApplyResult] = []
    rows.reserveCapacity(profile.entries.count)
    var backendStatus = session.backendStatus

    for (entryIndex, entry) in profile.entries.enumerated() {
      guard entry.hasLevels else {
        rows.append(
          ProfileRowApplyResult(
            entryIndex: entryIndex,
            appID: entry.appID,
            generation: generation,
            outcome: .membershipOnly,
            resultingApp: nil
          )
        )
        continue
      }
      guard session.apps.contains(where: { $0.logicalID == entry.appID || $0.id == entry.appID }) else {
        rows.append(
          ProfileRowApplyResult(
            entryIndex: entryIndex,
            appID: entry.appID,
            generation: generation,
            outcome: .unavailable,
            resultingApp: nil,
            detail: "The app is not available in the current audio session."
          )
        )
        continue
      }

      // A newer profile or a direct edit owns what happens next; nothing more
      // from this batch reaches the backend.
      guard appIntentCoordinator.isCurrentProfile(generation),
        !appIntentCoordinator.hasNewerGeneration(than: generation, for: entry.appID)
      else {
        rows.append(
          ProfileRowApplyResult(
            entryIndex: entryIndex,
            appID: entry.appID,
            generation: generation,
            outcome: .superseded,
            resultingApp: nil,
            detail: "A newer change superseded this profile row."
          )
        )
        continue
      }
      let intent = completeAppRouteIntent(
        forAppID: entry.appID,
        overrides: AppIntentOverrides(
          desiredVolume: entry.desiredVolume,
          isMuted: entry.isMuted,
          volumeBoost: entry.volumeBoost,
          equalizerSettings: entry.equalizer,
          targetDeviceUID: entry.output?.deviceUID,
          replacesTargetDevice: entry.output != nil
        ),
        generation: generation,
        reason: reason
      )
      let result = await backend.applyAppIntent(intent)
      backendStatus = result.backendStatus
      let row = ProfileRowApplyResult(
        entryIndex: entryIndex,
        appID: entry.appID,
        generation: generation,
        outcome: ProfileRowApplyOutcome(appIntentOutcome: result.outcome),
        resultingApp: result.resultingApp,
        detail: result.detail
      )
      // Later rows suspend. An edit to this app in the meantime builds its
      // intent from the confirmed app and EQ, so what this row restored is
      // recorded now rather than when the whole profile is reconciled.
      if appIntentCoordinator.isCurrentProfile(generation),
        !appIntentCoordinator.hasNewerGeneration(than: generation, for: entry.appID)
      {
        if row.outcome == .applied || row.outcome == .noChange, let app = row.resultingApp {
          appIntentCoordinator.recordConfirmedApp(app)
        }
        if let equalizer = entry.equalizer, Self.profileRowRestoredSound(entry, row: row) {
          appIntentCoordinator.recordConfirmedEqualizer(equalizer, for: entry.appID)
        }
      }
      rows.append(row)
    }

    return ProfileApplyResult(rows: rows, backendStatus: backendStatus)
  }

  private func allocateAppIntentGeneration() -> UInt64 {
    appIntentCoordinator.allocateGeneration()
  }

  /// Reusable transaction boundary for direct controls today and profile /
  /// automation orchestration in the follow-up pass. Every request is complete,
  /// generated from confirmed runtime state plus explicit overrides.
  @discardableResult
  func applyAppIntent(
    forAppID appID: String,
    overrides: AppIntentOverrides = AppIntentOverrides(),
    reason: AppRouteIntentReason,
    persistencePolicy: AppIntentPersistencePolicy = .none,
    feedbackPolicy: AppIntentFeedbackPolicy = .none,
    optimistic: Bool = false
  ) async -> AppIntentApplyResult {
    guard requireAudioRunning() else {
      return AppIntentApplyResult(
        appID: appID,
        generation: 0,
        outcome: .failed,
        resultingApp: session.apps.first(matchingAppKey: appID),
        backendStatus: session.backendStatus,
        detail: "Finish setup before changing app audio."
      )
    }
    return await startAppIntentTransaction(
      forAppID: appID,
      overrides: overrides,
      reason: reason,
      persistencePolicy: persistencePolicy,
      feedbackPolicy: feedbackPolicy,
      optimistic: optimistic
    ).value
  }

  /// A restore that failed on a missing output leaves the row at the app's own
  /// settings, with the user's choice only on disk. A change made from that row
  /// starts from the saved settings, or accepting it would save the defaults
  /// over them.
  private func startingFromSavedSettings(
    _ overrides: AppIntentOverrides, appID: String, reason: AppRouteIntentReason
  ) -> AppIntentOverrides {
    guard reason == .userEdit, overrides.isExcluded != true,
      let row = session.apps.first(matchingAppKey: appID),
      row.targetDeviceUID == nil, row.routingState != .managed,
      let saved = preferences.appAudioIntents[appID], let output = saved.targetDeviceUID
    else { return overrides }
    var result = overrides
    result.desiredVolume = result.desiredVolume ?? saved.desiredVolume
    result.isMuted = result.isMuted ?? saved.isMuted
    result.volumeBoost = result.volumeBoost ?? saved.volumeBoost
    if !result.replacesTargetDevice {
      result.targetDeviceUID = output
      result.replacesTargetDevice = true
    }
    return result
  }

  @discardableResult
  func startAppIntentTransaction(
    forAppID appID: String,
    overrides: AppIntentOverrides,
    reason: AppRouteIntentReason,
    persistencePolicy: AppIntentPersistencePolicy,
    feedbackPolicy: AppIntentFeedbackPolicy,
    optimistic: Bool,
    releasesAutomaticMuteOnAcceptance: Bool = false,
    performanceRecorder: LaunchPerformanceRecorder? = LaunchPerformanceRecorder.active
  ) -> Task<AppIntentApplyResult, Never> {
    guard startupState != .shuttingDown else {
      let result = AppIntentApplyResult(
        appID: appID,
        generation: 0,
        outcome: .failed,
        resultingApp: session.apps.first(matchingAppKey: appID),
        backendStatus: session.backendStatus,
        detail: "Waves is shutting down."
      )
      return Task { result }
    }
    let start = appIntentCoordinator.beginTransaction(
      appID: appID,
      sessionApp: session.apps.first(matchingAppKey: appID),
      persistedEqualizer: preferences.appAudioIntents[appID]?.equalizerSettings,
      legacyEqualizer: preferences.appEqualizerSettings[appID],
      isExcluded: preferences.excludedAppIDs.contains(appID),
      overrides: startingFromSavedSettings(overrides, appID: appID, reason: reason),
      reason: reason,
      optimistic: optimistic
    )
    let isEligibleLaunchControl =
      reason == .userEdit
      && (overrides.desiredVolume != nil || overrides.isMuted != nil)
    if isEligibleLaunchControl {
      performanceRecorder?.controlSubmitted(
        appID: start.intent.appID,
        generation: start.intent.generation
      )
    }
    if releasesAutomaticMuteOnAcceptance {
      appIntentCoordinator.beginMuteTakeover(for: appID, generation: start.intent.generation)
    }
    if let projection = start.projection {
      applyOptimisticProjection(projection, toAppID: appID)
    }
    if reason == .userEdit, overrides.isExcluded != true,
      let app = session.apps.first(matchingAppKey: appID),
      app.routingState != .managed, app.routeHealthContext == nil
    {
      connectingGenerations[appID] = start.intent.generation
    }

    let backend = backend
    let deviceIDAtSubmission = currentDeviceID
    let task = Task { @MainActor [weak self] in
      let backendResult = await backend.applyAppIntent(start.intent)
      guard let self else { return backendResult }
      defer {
        self.appIntentCoordinator.settleAppTask(token: start.token)
        if self.connectingGenerations[appID] == start.intent.generation {
          self.connectingGenerations.removeValue(forKey: appID)
        }
      }
      return await self.finishAppIntentTransaction(
        start: start,
        backendResult: backendResult,
        persistencePolicy: persistencePolicy,
        deviceIDAtSubmission: deviceIDAtSubmission,
        feedbackPolicy: feedbackPolicy,
        performanceRecorder: performanceRecorder
      )
    }
    appIntentCoordinator.registerAppTask(task, for: start)
    return task
  }

  func completeAppRouteIntent(
    forAppID appID: String,
    overrides: AppIntentOverrides,
    generation: UInt64,
    reason: AppRouteIntentReason
  ) -> AppRouteIntent {
    appIntentCoordinator.completeIntent(
      appID: appID,
      sessionApp: session.apps.first(matchingAppKey: appID),
      persistedEqualizer: preferences.appAudioIntents[appID]?.equalizerSettings,
      legacyEqualizer: preferences.appEqualizerSettings[appID],
      isExcluded: preferences.excludedAppIDs.contains(appID),
      overrides: overrides,
      generation: generation,
      reason: reason
    )
  }

  private func finishAppIntentTransaction(
    start: AppIntentTransactionStart,
    backendResult: AppIntentApplyResult,
    persistencePolicy: AppIntentPersistencePolicy,
    deviceIDAtSubmission: String?,
    feedbackPolicy: AppIntentFeedbackPolicy,
    performanceRecorder: LaunchPerformanceRecorder?
  ) async -> AppIntentApplyResult {
    let intent = start.intent
    let appID = intent.appID
    switch appIntentCoordinator.completionDisposition(
      for: start,
      backendGeneration: backendResult.generation
    ) {
    case .stale:
      performanceRecorder?.controlFinished(
        appID: appID,
        generation: intent.generation,
        confirmed: false
      )
      return AppIntentApplyResult(
        appID: appID,
        generation: intent.generation,
        outcome: .superseded,
        resultingApp: session.apps.first(matchingAppKey: appID),
        backendStatus: backendResult.backendStatus,
        detail: "A newer AppStore transaction superseded this result."
      )
    case .backendGenerationMismatch:
      _ = appIntentCoordinator.settleMuteTakeover(for: appID, generation: intent.generation)
      performanceRecorder?.controlFinished(
        appID: appID,
        generation: intent.generation,
        confirmed: false
      )
      let confirmedSnapshot = await backend.currentSnapshot()
      if appIntentCoordinator.isCurrent(intent.generation, for: appID) {
        session = mergedSession(with: confirmedSnapshot, cached: session)
        syncOnboarding(using: session)
        persistSessionSnapshot()
      }
      return AppIntentApplyResult(
        appID: appID,
        generation: intent.generation,
        outcome: .superseded,
        resultingApp: session.apps.first(matchingAppKey: appID),
        backendStatus: confirmedSnapshot.backendStatus,
        detail: "The backend returned a result for a different generation."
      )
    case .current:
      break
    }

    let confirmedControl =
      (backendResult.outcome == .applied || backendResult.outcome == .noChange)
      && backendResult.resultingApp.map { resultingApp in
        (intent.desiredVolume == resultingApp.desiredVolume)
          && (intent.isMuted == resultingApp.isMuted)
      } == true
    performanceRecorder?.controlFinished(
      appID: appID,
      generation: intent.generation,
      confirmed: confirmedControl
    )

    // A transaction that persists nothing — a slider nudge mid-drag, an
    // automation step, a startup restore row — is transient: the committing
    // transaction (or the caller's own pass) writes the session, refreshes
    // diagnostics, and re-syncs onboarding exactly once afterwards. Doing all
    // of that here too meant every 80 ms drag step rewrote session.json,
    // rebuilt the diagnostics checklist, and re-read the login item over XPC.
    let isTransient: Bool
    if case .none = persistencePolicy { isTransient = true } else { isTransient = false }

    reconcileAppIntentResult(
      backendResult,
      intent: intent,
      projectedMuteSource: start.projectedMuteSource,
      priorMuteSource: start.priorMuteSource,
      isTransient: isTransient
    )

    // A superseded user mute change rides on this later result.
    let takesOverAutomaticMute = appIntentCoordinator.settleMuteTakeover(
      for: appID, generation: intent.generation)
    let persistenceResult: AcceptedIntentPersistenceResult
    if backendResult.outcome == .applied || backendResult.outcome == .noChange {
      // A call or solo mute ends when the user's own mute takes over, or once
      // the app is confirmed audible again.
      if takesOverAutomaticMute || backendResult.resultingApp?.isMuted == false {
        appIntentCoordinator.releaseAutomaticMute(for: appID)
      }
      appIntentCoordinator.recordConfirmedEqualizer(intent.equalizerSettings, for: appID)
      persistenceResult = await persistAcceptedAppIntent(
        intent,
        result: backendResult,
        policy: persistencePolicy,
        deviceIDAtSubmission: deviceIDAtSubmission
      )
    } else {
      persistenceResult = .notRequested
    }

    // Explicit diagnostics refreshes own the fresh capture probe; a control
    // change must never create a system-wide probe tap as a side effect.
    let refreshedDiagnostics =
      isTransient ? nil : await backend.diagnosticsReport(reprobeCaptureAuthorization: false)
    let captureAuthorization = isTransient ? nil : await backend.captureAuthorizationResult()
    if appIntentCoordinator.isCurrent(intent.generation, for: appID) {
      if let refreshedDiagnostics, !Self.diagnosticsContentMatches(refreshedDiagnostics, diagnostics) {
        diagnostics = refreshedDiagnostics
      }
      if let captureAuthorization, onboarding.captureAuthorization != captureAuthorization {
        onboarding.captureAuthorization = captureAuthorization
      }
      if !isTransient {
        syncOnboarding(using: session)
      }
      presentAppIntentFeedback(
        backendResult,
        persistenceResult: persistenceResult,
        policy: feedbackPolicy
      )
      if backendResult.outcome == .applied || backendResult.outcome == .noChange,
        let acceptedApp = backendResult.resultingApp
          ?? session.apps.first(matchingAppKey: appID)
      {
        guidedMixerTourCoordinator.observe(
          .acceptedIntent(
            appID: appID,
            desiredVolume: acceptedApp.desiredVolume,
            isMuted: acceptedApp.isMuted
          )
        )
      }
    }
    return backendResult
  }

  private func reconcileAppIntentResult(
    _ result: AppIntentApplyResult,
    intent: AppRouteIntent,
    projectedMuteSource: MuteSource?,
    priorMuteSource: MuteSource?,
    isTransient: Bool = false
  ) {
    let mutation = appIntentCoordinator.reconcileRuntime(
      result,
      intent: intent,
      projectedMuteSource: projectedMuteSource,
      priorMuteSource: priorMuteSource,
      pinnedAppIDs: Set(preferences.pinnedAppIDs),
      excludedAppIDs: Set(preferences.excludedAppIDs)
    )
    session.backendStatus = mutation.backendStatus
    if var resultingApp = mutation.resultingApp {
      if mutation.shouldPresentAsExcluded {
        makeExcludedPresentation(&resultingApp)
      }
      if let index = session.apps.firstIndex(matchingAppKey: intent.appID) {
        session.apps[index] = resultingApp
      } else {
        session.apps.append(resultingApp)
      }
    } else if let removedAppID = mutation.removedAppID {
      session.apps.removeAll { $0.logicalID == removedAppID || $0.id == removedAppID }
    }
    applyPendingVolumeProjection(forAppID: intent.appID)
    guard !isTransient else { return }
    syncOnboarding(using: session)
    persistSessionSnapshot()
  }

  private func applyOptimisticProjection(
    _ projection: AppIntentProjection,
    toAppID appID: String
  ) {
    guard let index = session.apps.firstIndex(matchingAppKey: appID) else { return }
    if projection.intent.isExcluded {
      makeExcludedPresentation(&session.apps[index])
    } else {
      session.apps[index].desiredVolume = projection.intent.desiredVolume
      session.apps[index].isMuted = projection.intent.isMuted
      session.apps[index].volumeBoost = projection.intent.volumeBoost
      session.apps[index].targetDeviceUID = projection.intent.targetDeviceUID
      session.apps[index].muteSource = projection.muteSource ?? session.apps[index].muteSource
      if session.apps[index].routingState == .managed {
        session.apps[index].appliedVolume =
          projection.intent.isMuted
          ? 0
          : projection.intent.desiredVolume
      }
    }
  }

  private func applyPendingVolumeProjection(forAppID appID: String) {
    guard let target = appIntentCoordinator.pendingVolume(for: appID),
      let index = session.apps.firstIndex(matchingAppKey: appID),
      !preferences.excludedAppIDs.contains(appID)
    else { return }
    session.apps[index].desiredVolume = target
    if session.apps[index].routingState == .managed {
      session.apps[index].appliedVolume = session.apps[index].isMuted ? 0 : target
    }
  }

  /// An excluded row is monitor-only at the app's own level, unless Waves
  /// could not let go of it: a row the backend reports held silent keeps
  /// that error and its explanation, because the app is not playing at all.
  func makeExcludedPresentation(_ app: inout AudioApp) {
    let isHeldSilent = app.isHeldSilentByWaves
    let heldNote = app.notes
    app.desiredVolume = 1
    app.appliedVolume = nil
    app.isMuted = false
    app.volumeBoost = 1
    app.muteSource = .user
    app.targetDeviceUID = nil
    app.routingState = .monitorOnly
    app.peakLevel = 0
    app.rmsLevel = 0
    app.notes = nil
    if isHeldSilent {
      app.routingState = .error
      app.hasNoAudioCapability = false
      app.notes = heldNote
    }
  }

  private func persistAcceptedAppIntent(
    _ intent: AppRouteIntent,
    result: AppIntentApplyResult,
    policy: AppIntentPersistencePolicy,
    deviceIDAtSubmission: String?
  ) async -> AcceptedIntentPersistenceResult {
    guard case let .acceptedUserIntent(updateDevicePreset) = policy else {
      return .notRequested
    }

    let appID = intent.appID
    let acceptedApp = result.resultingApp
    // A call or solo mute is session-only, and Waves makes one only on an app
    // that was not muted, so while it holds the user's own mute is off. An
    // explicit mute change has already released it.
    let durableMute =
      !appIntentCoordinator.ownsAutomaticMute(for: appID)
      && (acceptedApp?.isMuted ?? intent.isMuted)
    let durableIntent = PersistedAppAudioIntent(
      appID: appID,
      desiredVolume: acceptedApp?.desiredVolume ?? intent.desiredVolume,
      isMuted: durableMute,
      volumeBoost: acceptedApp?.volumeBoost ?? intent.volumeBoost,
      equalizerSettings: intent.equalizerSettings,
      targetDeviceUID: acceptedApp?.targetDeviceUID ?? intent.targetDeviceUID
    )
    appIntentCoordinator.claimDurableMutation(for: appID, generation: intent.generation)
    // Claimed now, before the settings write, so a "Forget Saved Level" made
    // while this edit waits wins over it.
    let presetKey = deviceIDAtSubmission.map { Self.devicePresetMutationKey(deviceID: $0, appID: appID) }
    if updateDevicePreset, let presetKey {
      appIntentCoordinator.claimDevicePresetMutation(key: presetKey, generation: intent.generation)
    }
    defer {
      if let presetKey {
        appIntentCoordinator.releaseDevicePresetMutation(key: presetKey, generation: intent.generation)
      }
    }
    preferences.appAudioIntents[appID] = durableIntent
    preferences.appEqualizerSettings[appID] = durableIntent.equalizerSettings
    do {
      try await savePreferencesDurably()
    } catch {
      if appIntentCoordinator.ownsDurableMutation(for: appID, generation: intent.generation) {
        if let savedIntent = durablySavedPreferences.appAudioIntents[appID] {
          preferences.appAudioIntents[appID] = savedIntent
        } else {
          preferences.appAudioIntents.removeValue(forKey: appID)
        }
        if let savedEqualizer = durablySavedPreferences.appEqualizerSettings[appID] {
          preferences.appEqualizerSettings[appID] = savedEqualizer
        } else {
          preferences.appEqualizerSettings.removeValue(forKey: appID)
        }
        appIntentCoordinator.releaseDurableMutation(for: appID, generation: intent.generation)
      }
      reportPersistenceFailure(store: .preferences, error: error, showWarning: false)
      return .settingsFailed(error.localizedDescription)
    }
    guard appIntentCoordinator.ownsDurableMutation(for: appID, generation: intent.generation) else {
      // A newer accepted transaction now owns durable and preset persistence.
      return .saved
    }
    appIntentCoordinator.releaseDurableMutation(for: appID, generation: intent.generation)

    guard updateDevicePreset,
      preferences.enablePerDeviceVolumePresets,
      let deviceID = deviceIDAtSubmission,
      let mutationKey = presetKey,
      appIntentCoordinator.ownsDevicePresetMutation(key: mutationKey, generation: intent.generation)
    else {
      return .saved
    }

    deviceVolumePresets.saveVolumeSettings(
      for: appID,
      deviceID: deviceID,
      settings: AppVolumeSettings(
        desiredVolume: durableIntent.desiredVolume,
        isMuted: durableIntent.isMuted,
        volumeBoost: durableIntent.volumeBoost
      )
    )
    do {
      try await saveDeviceVolumePresetsDurably()
    } catch {
      if appIntentCoordinator.ownsDevicePresetMutation(
        key: mutationKey,
        generation: intent.generation
      ) {
        if let savedPreset =
          durablySavedDeviceVolumePresets
          .getVolumeSettings(for: appID, deviceID: deviceID)
        {
          deviceVolumePresets.saveVolumeSettings(
            for: appID,
            deviceID: deviceID,
            settings: savedPreset
          )
        } else {
          deviceVolumePresets.deviceVolumes[deviceID]?.removeValue(forKey: appID)
          if deviceVolumePresets.deviceVolumes[deviceID]?.isEmpty == true {
            deviceVolumePresets.deviceVolumes.removeValue(forKey: deviceID)
          }
        }
      }
      reportPersistenceFailure(store: .deviceVolumePresets, error: error, showWarning: false)
      return .devicePresetFailed(error.localizedDescription)
    }
    return .saved
  }

  static func devicePresetMutationKey(deviceID: String, appID: String) -> String {
    "\(deviceID)\u{0}\(appID)"
  }

  private func presentAppIntentFeedback(
    _ result: AppIntentApplyResult,
    persistenceResult: AcceptedIntentPersistenceResult,
    policy: AppIntentFeedbackPolicy
  ) {
    switch persistenceResult {
    case let .settingsFailed(detail):
      showToast(
        title: "Applied, but could not save",
        detail: detail,
        kind: .warning
      )
      return
    case let .devicePresetFailed(detail):
      showToast(
        title: "Applied, but device preset was not saved",
        detail: detail,
        kind: .warning
      )
      return
    case .notRequested, .saved:
      break
    }

    switch policy {
    case .none:
      return
    case let .directControl(successTitle, successDetail, failureTitle):
      switch result.outcome {
      case .applied, .noChange:
        guard result.resultingApp?.routingState == .managed else { return }
        if !successTitle.isEmpty {
          showToast(
            title: successTitle,
            detail: successDetail,
            kind: .success,
            duration: .seconds(1.2)
          )
        }
      case .superseded:
        return
      case .excluded:
        showToast(title: failureTitle, detail: "This app is excluded from Waves.", kind: .warning)
      case .unavailable:
        showToast(title: failureTitle, detail: result.detail ?? "The app is no longer available.", kind: .warning)
      case .unsupported:
        showToast(title: failureTitle, detail: result.detail, kind: .warning)
      case .failed:
        showToast(title: failureTitle, detail: result.detail, kind: .error)
      }
    case let .exclusion(appName, announce):
      guard announce else { return }
      if result.outcome == .excluded {
        showToast(
          title: "Excluded from Waves",
          detail: appName,
          kind: .info,
          duration: .seconds(1.4)
        )
      } else if result.outcome != .superseded {
        showToast(title: "Couldn’t exclude \(appName)", detail: result.detail, kind: .error)
      }
    case let .reinclusion(appName, announce):
      guard announce else { return }
      if (result.outcome == .applied || result.outcome == .noChange),
        result.resultingApp?.routingState == .managed
      {
        showToast(
          title: "Managed by Waves",
          detail: appName,
          kind: .success,
          duration: .seconds(1.4)
        )
      } else if result.outcome != .superseded {
        showToast(
          title: "Couldn’t manage \(appName)",
          detail: result.detail ?? "A managed audio route is not available.",
          kind: result.outcome == .failed ? .error : .warning
        )
      }
    }
  }

  func supersedeAppIntentWork(forAppID appID: String) {
    appIntentCoordinator.supersedeApp(appID)
    connectingGenerations.removeValue(forKey: appID)
  }

  func setDesiredVolume(_ value: Float, for app: AudioApp) {
    guard requireAudioRunning() else { return }
    guard !isExcluded(app) else { return }
    let appID = app.logicalID
    guard session.apps.firstIndex(matchingAppKey: appID) != nil else {
      showToast(
        title: "Volume change blocked",
        detail: BackendError.appNotFound(app.id).localizedDescription,
        kind: .warning
      )
      return
    }

    let finiteValue = value.isFinite ? value : 1.0
    let clamped = max(0, min(1, finiteValue))
    let startsGesture = appIntentCoordinator.pendingVolume(for: appID) == nil
    if startsGesture {
      volumeGestureOrigins[appID] = session.apps.first(matchingAppKey: appID).map {
        VolumeUndo(volume: $0.desiredVolume, outputUID: $0.targetDeviceUID ?? currentDeviceID)
      }
      heldMenuBarAppList = menuBarAppList
    }
    appIntentCoordinator.setPendingVolume(clamped, for: appID)
    applyPendingVolumeProjection(forAppID: appID)
    scheduleVolumeTransaction(clamped, forAppID: appID)
    if startsGesture {
      startRouteForVolumeGesture(clamped, forAppID: appID)
    }
  }

  /// Builds an unmanaged app's route at the first slider event, so the sound
  /// follows the handle instead of jumping at mouse-up. Only a value change
  /// reaches this: a grab that never moves builds nothing and leaves the app
  /// unmanaged, rather than leaving a route behind that nobody asked for.
  private func startRouteForVolumeGesture(_ value: Float, forAppID appID: String) {
    guard let app = session.apps.first(matchingAppKey: appID),
      app.routingState != .managed, app.routeHealthContext == nil
    else { return }
    let build = startAppIntentTransaction(
      forAppID: appID,
      overrides: AppIntentOverrides(desiredVolume: value),
      reason: .userEdit,
      persistencePolicy: .none,
      feedbackPolicy: .none,
      optimistic: false
    )
    startOwnedOperation { store in
      _ = await build.value
      // Values from while the route was being built were not sent.
      guard let latest = store.appIntentCoordinator.pendingVolume(for: appID) else { return }
      store.scheduleVolumeTransaction(latest, forAppID: appID)
    }
  }

  /// Pushes an in-flight slider value to the audio engine while the drag is
  /// still happening.
  ///
  /// Without this, `setDesiredVolume` only moved the on-screen projection and
  /// nothing reached the backend until `commitDesiredVolume` fired on mouse-up —
  /// so the *sound* did not follow the handle, it jumped once the user let go.
  /// The equalizer already had this shape; volume, the far more frequently
  /// dragged control, did not.
  ///
  /// Three deliberate differences from `commitDesiredVolume`, which remains the
  /// only committing boundary:
  ///
  /// - Persists nothing. A drag is not a decision; the value the user settles on
  ///   is what gets written.
  /// - Shows no toast. One "Managed route active" per drag, not per frame.
  /// - Does not clear `pendingVolumeTargets`. That entry is what marks the app as
  ///   "being dragged right now" for the silent session refresh and for the
  ///   projection, and clearing it mid-drag would let a background refresh
  ///   overwrite the handle position.
  private func scheduleVolumeTransaction(_ value: Float, forAppID appID: String) {
    // Always retire the previous nudge, even when the route has stopped being
    // managed since the last slider event.
    appIntentCoordinator.cancelVolumeDebounce(for: appID)

    // Only nudge a route that already exists. Applying to an unmanaged app can
    // fall into the branch that builds a tap and an aggregate device — and if a
    // helper process appears mid-drag the same branch *rebuilds* them, which is
    // an audible dropout in the middle of the gesture. The gesture's first
    // event builds the route once; nudges never do.
    guard session.apps.first(matchingAppKey: appID)?.routingState == .managed else { return }

    let token = appIntentCoordinator.beginVolumeDebounce(for: appID)
    let coordinator = appIntentCoordinator
    let task = Task { @MainActor [weak self] in
      defer { coordinator.settleVolumeDebounce(token) }
      do {
        try await Task.sleep(for: Self.volumeDragInterval)
      } catch {
        return
      }
      guard let self, !Task.isCancelled else { return }
      let routeIsManaged =
        self.session.apps
        .first(matchingAppKey: appID)?.routingState == .managed
      guard coordinator.isCurrentVolumeDebounce(token, for: appID),
        coordinator.pendingVolume(for: appID) == value,
        routeIsManaged
      else {
        return
      }
      self.startAppIntentTransaction(
        forAppID: appID,
        overrides: AppIntentOverrides(desiredVolume: value),
        reason: .volumeDrag,
        persistencePolicy: .none,
        feedbackPolicy: .none,
        optimistic: false
      )
    }
    appIntentCoordinator.registerVolumeDebounce(task, token: token, appID: appID)
  }

  @discardableResult
  func commitDesiredVolume(
    _ immediateValue: Float? = nil,
    for app: AudioApp,
    reason: AppRouteIntentReason = .userEdit
  ) -> Task<AppIntentApplyResult, Never>? {
    guard requireAudioRunning() else { return nil }
    guard !isExcluded(app) else { return nil }
    let appID = app.logicalID
    // The drag is over; no in-flight nudge should land after the commit and
    // reinstate an intermediate value.
    appIntentCoordinator.cancelVolumeDebounce(for: appID)
    let pendingValue = appIntentCoordinator.takePendingVolume(for: appID)
    let origin = volumeGestureOrigins.removeValue(forKey: appID)
    heldMenuBarAppList = nil
    // A mouse-up after a grab that never moved has nothing to commit, and must
    // not start managing an app nobody adjusted.
    guard immediateValue != nil || pendingValue != nil else { return nil }
    let current = session.apps.first(matchingAppKey: appID) ?? app
    let rawTarget =
      immediateValue.flatMap { $0.isFinite ? $0 : nil }
      ?? pendingValue.flatMap { $0.isFinite ? $0 : nil }
      ?? current.desiredVolume
    let finiteTarget = rawTarget.isFinite ? rawTarget : 1.0
    let target = max(0, min(1, finiteTarget))
    let output = current.targetDeviceUID ?? currentDeviceID
    let before = origin ?? VolumeUndo(volume: current.desiredVolume, outputUID: output)
    // A gesture that began on another output has nothing to undo on this one.
    if reason == .userEdit, before.outputUID == output,
      abs(before.volume - target) >= Self.volumeUndoTolerance
    {
      volumeUndo[appID] = before
    }
    return startAppIntentTransaction(
      forAppID: appID,
      overrides: AppIntentOverrides(desiredVolume: target),
      reason: reason,
      persistencePolicy: .acceptedUserIntent(updateDevicePreset: true),
      feedbackPolicy: .directControl(
        successTitle: "Managed route active",
        successDetail: "\(app.displayName) set to \(Int(target * 100))%",
        failureTitle: "Volume change failed"
      ),
      optimistic: true
    )
  }

  func cleanupStaleEntries() {
    let currentAppIDs = Set(session.apps.map(\.logicalID))
    appIntentCoordinator.retainAppState(in: currentAppIDs)
    if let soloAppID = solo?.appID, !currentAppIDs.contains(soloAppID) {
      endSolo()
    }
  }

  @discardableResult
  func setMuted(
    _ isMuted: Bool,
    for app: AudioApp,
    reason: AppRouteIntentReason = .userEdit
  ) -> Task<AppIntentApplyResult, Never>? {
    guard requireAudioRunning() else { return nil }
    guard !isExcluded(app) else { return nil }
    if reason != .automation {
      solo?.userChangedAppIDs.insert(app.logicalID)
    }
    // A call or solo mute stays Waves' to undo until this change is accepted.
    return startAppIntentTransaction(
      forAppID: app.logicalID,
      overrides: AppIntentOverrides(isMuted: isMuted, muteSource: .user),
      reason: reason,
      persistencePolicy: .acceptedUserIntent(updateDevicePreset: true),
      feedbackPolicy: .directControl(
        successTitle: isMuted ? "App muted" : "App unmuted",
        successDetail: app.displayName,
        failureTitle: "Mute toggle failed"
      ),
      optimistic: true,
      releasesAutomaticMuteOnAcceptance: true
    )
  }

  @discardableResult
  func setVolumeBoost(
    _ boost: Float,
    for app: AudioApp,
    reason: AppRouteIntentReason = .userEdit
  ) -> Task<AppIntentApplyResult, Never>? {
    guard requireAudioRunning() else { return nil }
    guard !isExcluded(app) else { return nil }
    let clampedBoost = LevelRange.boost.sanitized(boost)
    return startAppIntentTransaction(
      forAppID: app.logicalID,
      overrides: AppIntentOverrides(volumeBoost: clampedBoost),
      reason: reason,
      persistencePolicy: .acceptedUserIntent(updateDevicePreset: true),
      feedbackPolicy: .directControl(
        successTitle: "Boost updated",
        successDetail: "\(app.displayName): \(String(format: "%g", clampedBoost))x",
        failureTitle: "Boost update failed"
      ),
      optimistic: true
    )
  }
}

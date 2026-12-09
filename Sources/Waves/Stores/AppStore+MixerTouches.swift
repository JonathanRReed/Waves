import Foundation
import WavesAudioCore

// MARK: - Row state for the mixer's small touches: undo, last played, solo,
// connecting, and the menu bar roster.

extension AppStore {
  /// Differences smaller than this read as the same percentage.
  static let volumeUndoTolerance: Float = 0.005

  // MARK: Volume undo

  /// The level "Back to …" offers for `app`, or nil when there is nothing to
  /// undo on the output the app plays to now.
  func volumeUndoTarget(for app: AudioApp) -> Float? {
    guard let undo = volumeUndo[app.logicalID],
      undo.outputUID == (app.targetDeviceUID ?? currentDeviceID),
      abs(undo.volume - app.desiredVolume) >= Self.volumeUndoTolerance
    else { return nil }
    return undo.volume
  }

  func undoVolumeChange(for app: AudioApp) {
    guard let volume = volumeUndoTarget(for: app) else { return }
    commitDesiredVolume(volume, for: app)
    // One step: undoing does not offer to undo the undo.
    volumeUndo.removeValue(forKey: app.logicalID)
  }

  /// Drops undo levels recorded on an output their app no longer plays to.
  func discardVolumeUndoForChangedOutputs() {
    let kept = volumeUndo.filter { appID, undo in
      guard let app = session.apps.first(matchingAppKey: appID) else { return false }
      return undo.outputUID == (app.targetDeviceUID ?? currentDeviceID)
    }
    if kept.count != volumeUndo.count { volumeUndo = kept }
  }

  // MARK: Last played

  /// When `app` stopped being audible, for "Played 8s ago". Nil while it is
  /// audible, when it is muted (the row already says why it is quiet), and when
  /// it has not played since Waves started.
  func lastAudibleDate(for app: AudioApp) -> Date? {
    guard !app.isMuted, !isLive(app) else { return nil }
    return lastAudibleAt[app.logicalID]
  }

  // MARK: Connecting

  /// True while the first adjustment of an unmanaged app is building its route.
  func isConnecting(_ app: AudioApp) -> Bool {
    connectingGenerations[app.logicalID] != nil
  }

  // MARK: Menu bar roster

  /// The menu bar's rows. While a volume gesture is in progress the rows keep
  /// the order they had when it began, so nothing moves under the pointer.
  var menuBarAppList: MenuBarAppListSnapshot {
    let apps = visibleApps
    if let heldMenuBarAppList, appIntentCoordinator.hasPendingVolumeTargets() {
      return heldMenuBarAppList.refreshed(from: apps)
    }
    return MenuBarLayout.makeAppList(
      visibleApps: apps,
      includesRecent: preferences.showRecentApps,
      isRecentlyLive: isRecentlyLive,
      isExcluded: isExcluded
    )
  }

  // MARK: Solo

  var soloAppID: String? { solo?.appID }

  /// Option-click mute: hear only `app`. Again on the same app ends solo and
  /// unmutes only what solo muted; on another app moves solo there.
  ///
  /// Solo mutes every other app that is playing or already routed through
  /// Waves. It leaves alone apps that are already muted (by the user or a
  /// call), excluded apps, and apps Waves cannot control. An app that starts
  /// playing while solo is on is muted too, unless the user changed its mute
  /// during solo.
  func toggleSolo(for app: AudioApp) {
    guard requireAudioRunning() else { return }
    if solo?.appID == app.logicalID {
      endSolo()
      return
    }
    guard !isExcluded(app), MixerRouteControlPolicy(app: app).allowsAudioControl else { return }

    var next = solo ?? SoloSession(appID: app.logicalID)
    next.appID = app.logicalID
    next.userChangedAppIDs = []
    next.mutedAppIDs.remove(app.logicalID)
    // Mutes an ended solo could not lift belong to this one now. Left with the
    // ended solo, its retry would unmute them while this solo is on.
    let carried = endedSoloMutedAppIDs.filter { appID in
      appID != app.logicalID && session.apps.first(matchingAppKey: appID).map(isSoloMuted) == true
    }
    next.mutedAppIDs.formUnion(carried)
    endedSoloMutedAppIDs.subtract(carried)
    solo = next
    // The app the user chose to hear plays, whoever muted it, even a call.
    if app.isMuted {
      setMuted(false, for: app)
    }
    soloMute(visibleAppsUnordered.filter { soloShouldMute($0) }.map(\.logicalID))
  }

  func endSolo() {
    guard let ended = solo else { return }
    solo = nil
    endedSoloMutedAppIDs.formUnion(ended.mutedAppIDs)
    restoreSoloMutes(ended.mutedAppIDs)
  }

  /// Whether solo holds this app's mute right now, including an ended solo
  /// whose unmute has not landed.
  func isSoloMuted(_ app: AudioApp) -> Bool {
    app.isMuted
      && app.muteSource != .autoConferencing
      && (solo?.mutedAppIDs.contains(app.logicalID) == true
        || endedSoloMutedAppIDs.contains(app.logicalID))
      && appIntentCoordinator.ownsAutomaticMute(for: app.logicalID)
  }

  /// Sends again the unmutes of an ended solo that did not land.
  func retryEndedSoloUnmutes() {
    guard !endedSoloMutedAppIDs.isEmpty else { return }
    // An unmute in flight has already cleared the projected mute. Keep the app
    // until it is confirmed, or a failed unmute would never be tried again.
    endedSoloMutedAppIDs = endedSoloMutedAppIDs.filter { appID in
      appIntentCoordinator.hasTransactionInFlight(for: appID)
        || session.apps.first(matchingAppKey: appID).map(isSoloMuted) == true
    }
    restoreSoloMutes(
      endedSoloMutedAppIDs.filter { !appIntentCoordinator.hasTransactionInFlight(for: $0) })
  }

  /// A mute Waves made on its own — a call or solo — that must never be saved
  /// as the user's choice.
  func isAutomaticMute(_ app: AudioApp) -> Bool {
    app.isMuted
      && (app.muteSource == .autoConferencing
        || appIntentCoordinator.ownsAutomaticMute(for: app.logicalID))
  }

  /// Mutes apps that started playing while solo is on.
  func soloMuteNewlyAudibleApps(_ appIDs: Set<String>) {
    guard !appIDs.isEmpty, solo != nil else { return }
    soloMute(
      visibleAppsUnordered.filter { appIDs.contains($0.logicalID) && soloShouldMute($0) }
        .map(\.logicalID))
  }

  private func soloShouldMute(_ app: AudioApp) -> Bool {
    !app.isMuted && soloMayHold(app)
  }

  /// Whether solo keeps this app quiet: not the app being heard, not one the
  /// user changed during solo, and one Waves can control.
  private func soloMayHold(_ app: AudioApp) -> Bool {
    guard let solo, app.logicalID != solo.appID,
      !solo.userChangedAppIDs.contains(app.logicalID),
      !isExcluded(app),
      MixerRouteControlPolicy(app: app).allowsAudioControl
    else { return false }
    // An idle app Waves does not route is silent already; muting it would
    // build a route for nothing.
    return app.routingState == .managed || isLive(app)
  }

  /// When a call ends while solo is on, the call's mute on a media app passes
  /// to solo instead of lifting, so the app is never heard in between. True
  /// when solo took it.
  func handCallMuteToSolo(_ app: AudioApp) -> Bool {
    guard soloMayHold(app), let index = session.apps.firstIndex(matchingAppKey: app.logicalID)
    else { return false }
    session.apps[index].muteSource = .user
    solo?.mutedAppIDs.insert(app.logicalID)
    return true
  }

  private func soloMute(_ appIDs: [String]) {
    guard !appIDs.isEmpty else { return }
    solo?.mutedAppIDs.formUnion(appIDs)
    let mutes = appIDs.compactMap { appID -> (String, Task<AppIntentApplyResult, Never>)? in
      guard appIntentCoordinator.claimAutomaticMute(for: appID) else { return nil }
      return (
        appID,
        startAppIntentTransaction(
          forAppID: appID,
          overrides: AppIntentOverrides(isMuted: true, muteSource: .user),
          reason: .solo,
          persistencePolicy: .none,
          feedbackPolicy: .none,
          optimistic: true
        )
      )
    }
    startOwnedOperation { store in
      for (appID, mute) in mutes {
        let result = await mute.value
        let isMuted = store.session.apps.first(matchingAppKey: appID)?.isMuted == true
        if !isMuted, store.appIntentCoordinator.isCurrent(result.generation, for: appID) {
          // Refused or failed: solo holds nothing for this app.
          store.appIntentCoordinator.releaseAutomaticMute(for: appID)
          store.solo?.mutedAppIDs.remove(appID)
          continue
        }
        if isMuted, store.solo?.mutedAppIDs.contains(appID) != true {
          // Solo ended, or moved to this app, while the mute was in flight.
          store.restoreSoloMutes([appID])
        }
      }
    }
  }

  /// Puts back what solo muted, unless something else has since taken the mute.
  ///
  /// An app returns to the mute its saved intent asks for, not blindly to
  /// unmuted. While a call has media muted, a media app is handed to the call
  /// instead, so it stays quiet and comes back when the call ends.
  private func restoreSoloMutes(_ appIDs: Set<String>) {
    for appID in appIDs {
      guard let index = session.apps.firstIndex(matchingAppKey: appID),
        session.apps[index].isMuted,
        appIntentCoordinator.ownsAutomaticMute(for: appID),
        // The user's own mute is on its way; it takes the mute over from solo.
        !appIntentCoordinator.hasPendingMuteTakeover(for: appID)
      else { continue }
      let app = session.apps[index]
      if let spared = callMuteSparedAppIDs, app.category == .media, !spared.contains(appID) {
        session.apps[index].muteSource = .autoConferencing
        continue
      }
      let savedMute =
        effectiveRestorationOverrides(
          forAppID: appID,
          deviceID: currentDeviceID,
          includeDevicePreset: preferences.enablePerDeviceVolumePresets
        )?.isMuted ?? false
      guard !savedMute else {
        appIntentCoordinator.releaseAutomaticMute(for: appID)
        continue
      }
      // Solo keeps the mute until the unmute lands, so one that fails is
      // still never saved as the user's.
      startAppIntentTransaction(
        forAppID: appID,
        overrides: AppIntentOverrides(isMuted: false, muteSource: .user),
        reason: .solo,
        persistencePolicy: .none,
        feedbackPolicy: .none,
        optimistic: true
      )
    }
  }
}

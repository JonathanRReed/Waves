import Foundation
import WavesAudioCore

// MARK: - The level remembered for one app on one output

extension AppStore {
  /// Whether Volume Memory would restore a level for `app` on the current
  /// output, the same key a direct edit saves under.
  func hasSavedLevelForCurrentOutput(_ app: AudioApp) -> Bool {
    guard preferences.enablePerDeviceVolumePresets, let deviceID = currentDeviceID else {
      return false
    }
    return deviceVolumePresets.getVolumeSettings(for: app.logicalID, deviceID: deviceID) != nil
  }

  /// Forgets that one entry. The app's current level and every other saved
  /// level stay as they are.
  func forgetSavedLevelForCurrentOutput(_ app: AudioApp) {
    guard hasSavedLevelForCurrentOutput(app), let deviceID = currentDeviceID else { return }
    appIntentCoordinator.supersedeDevicePresetMutation(
      key: Self.devicePresetMutationKey(deviceID: deviceID, appID: app.logicalID))
    deviceVolumePresets.deviceVolumes[deviceID]?.removeValue(forKey: app.logicalID)
    if deviceVolumePresets.deviceVolumes[deviceID]?.isEmpty == true {
      deviceVolumePresets.deviceVolumes.removeValue(forKey: deviceID)
    }
    persistDeviceVolumePresets()
    showToast(
      title: "Saved level forgotten",
      detail: "\(app.displayName) on \(currentDeviceName)",
      kind: .success,
      duration: .seconds(1.4)
    )
  }
}

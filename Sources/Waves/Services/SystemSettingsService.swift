import AppKit
import Foundation

enum SystemSettingsDestination: Sendable {
  case audioCapture
  case soundOutput

  /// Where the audio permission lives, in the words System Settings uses. The
  /// process-tap grant is not under Microphone.
  static let audioCaptureInstructions =
    "In System Settings, open Privacy & Security, then Screen & System Audio Recording, and turn on Waves under System Audio Recording Only. If macOS asks, quit and reopen Waves."

  var url: URL {
    switch self {
    case .audioCapture:
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
    case .soundOutput:
      URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?output")!
    }
  }
}

@MainActor
struct SystemSettingsService {
  func open(_ destination: SystemSettingsDestination) {
    NSWorkspace.shared.open(destination.url)
  }
}

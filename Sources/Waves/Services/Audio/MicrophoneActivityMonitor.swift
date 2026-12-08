import AudioToolbox
import Foundation
import OSLog
import WavesAudioCore

/// One process that Core Audio reports as running audio input right now.
///
/// This is metadata only: which process has an input stream running. Waves
/// never opens, reads, or records the input itself.
struct MicrophoneCaptureProcess: Hashable, Sendable {
  let pid: pid_t
  /// Bundle ID Core Audio reports for the process. For a helper this is the
  /// helper's own ID, such as `com.google.Chrome.helper`.
  var reportedBundleID: String?
  /// Canonical path of the outermost `.app` that contains the executable, so a
  /// browser or Electron helper maps to the app the user knows. Nil for a
  /// process that does not live inside an app bundle.
  var owningAppBundlePath: String?
  var owningAppBundleID: String?
}

/// Reports which processes are running audio input, for opt-in call detection.
@MainActor
protocol MicrophoneActivityMonitoring: AnyObject {
  var isRunning: Bool { get }
  /// Begins observing. `onChange` runs on the main actor whenever the set of
  /// processes running input may have changed; callers then read
  /// `capturingProcesses()`. Calling `start` while running does nothing.
  func start(onChange: @escaping @MainActor () -> Void)
  /// Stops observing and removes every listener. Safe to call when stopped.
  func stop()
  /// Processes running audio input right now. Empty while stopped.
  func capturingProcesses() -> [MicrophoneCaptureProcess]
}

/// Reads `kAudioProcessPropertyIsRunningInput` on Core Audio's process objects.
/// Nothing is registered and nothing runs while stopped, so a user who never
/// turns the feature on pays nothing.
@MainActor
final class CoreAudioMicrophoneActivityMonitor: MicrophoneActivityMonitoring {
  private let observer = ProcessRunningStateObserver(
    selector: kAudioProcessPropertyIsRunningInput,
    label: "com.jonathanreed.Waves.microphone-activity",
    logger: Logger(subsystem: "com.jonathanreed.Waves", category: "CallDetection")
  )
  private var onChange: (@MainActor () -> Void)?

  var isRunning: Bool { onChange != nil }

  init() {}

  func start(onChange: @escaping @MainActor () -> Void) {
    guard self.onChange == nil else { return }
    self.onChange = onChange
    observer.start { [weak self] in
      Task { @MainActor [weak self] in self?.onChange?() }
    }
  }

  func stop() {
    guard onChange != nil else { return }
    onChange = nil
    observer.stop()
  }

  func capturingProcesses() -> [MicrophoneCaptureProcess] {
    guard isRunning else { return [] }
    let ownPID = ProcessInfo.processInfo.processIdentifier
    return CoreAudioProcessObjects.ids().compactMap { objectID in
      guard CoreAudioProcessObjects.readUInt32(objectID, kAudioProcessPropertyIsRunningInput) == 1,
        let pid = CoreAudioProcessObjects.readPID(objectID), pid > 0, pid != ownPID
      else { return nil }
      // Same helper-to-app resolution the backend uses for routing: walk the
      // executable path out to the outermost `.app`.
      let owningPath = RuntimeProcessIdentity.probe(pid: pid)?.outerBundlePath
      return MicrophoneCaptureProcess(
        pid: pid,
        reportedBundleID: CoreAudioProcessObjects.readBundleID(objectID),
        owningAppBundlePath: owningPath,
        owningAppBundleID: owningPath.flatMap { Bundle(path: $0)?.bundleIdentifier }
      )
    }
  }
}

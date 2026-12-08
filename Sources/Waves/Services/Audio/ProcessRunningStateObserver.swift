import AudioToolbox
import Foundation
import OSLog

/// Calls back whenever a per-process Core Audio running state may have
/// changed: `kAudioProcessPropertyIsRunningInput` or `...IsRunningOutput`.
///
/// macOS 27 never posts those two properties, though their values change.
/// It does post `kAudioProcessPropertyDevices` in the matching scope within
/// milliseconds when a process starts or stops IO in that direction, so each
/// process is observed on both.
///
/// One listener on the system's process list, one per process object, and a
/// slow poll that bounds how long a missed notification can go unnoticed.
/// Nothing is registered while stopped. All state lives on `queue`, which is
/// also where Core Audio delivers the listener blocks.
final class ProcessRunningStateObserver: @unchecked Sendable {
  static let fallbackPollInterval: DispatchTimeInterval = .seconds(5)

  private let processAddresses: [AudioObjectPropertyAddress]
  private let queue: DispatchQueue
  private let logger: Logger
  private var onChange: (@Sendable () -> Void)?
  private var processListListener: AudioObjectPropertyListenerBlock?
  private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
  private var pollTimer: DispatchSourceTimer?
  private var isChangeScheduled = false

  init(selector: AudioObjectPropertySelector, label: String, logger: Logger) {
    let scope =
      selector == kAudioProcessPropertyIsRunningInput
      ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    self.processAddresses = [
      CoreAudioProcessObjects.address(selector),
      AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyDevices, mScope: scope, mElement: kAudioObjectPropertyElementMain),
    ]
    self.queue = DispatchQueue(label: label)
    self.logger = logger
  }

  /// `onChange` runs on the observer's queue. Starting while running does
  /// nothing.
  func start(onChange: @escaping @Sendable () -> Void) {
    queue.async { [self] in
      guard self.onChange == nil else { return }
      self.onChange = onChange

      var listAddress = CoreAudioProcessObjects.address(kAudioHardwarePropertyProcessObjectList)
      let listListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.scheduleChange(syncsListeners: true)
      }
      let status = AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &listAddress, queue, listListener)
      if status == noErr {
        processListListener = listListener
      } else {
        logger.warning("Process list listener unavailable (OSStatus: \(status)); relying on the fallback poll.")
      }
      syncProcessListeners()

      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(deadline: .now() + Self.fallbackPollInterval, repeating: Self.fallbackPollInterval)
      timer.setEventHandler { [weak self] in
        self?.scheduleChange(syncsListeners: true)
      }
      timer.resume()
      pollTimer = timer
    }
  }

  /// Removes every listener. Once this returns, `onChange` is not called again.
  /// Safe to call when stopped; never call it from `onChange`.
  func stop() {
    queue.sync {
      guard onChange != nil else { return }
      onChange = nil
      pollTimer?.cancel()
      pollTimer = nil
      if let processListListener {
        var listAddress = CoreAudioProcessObjects.address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectRemovePropertyListenerBlock(
          AudioObjectID(kAudioObjectSystemObject), &listAddress, queue, processListListener)
        self.processListListener = nil
      }
      for objectID in Array(processListeners.keys) {
        removeProcessListener(objectID)
      }
    }
  }

  /// Coalesces a burst of notifications (a browser starting several helpers)
  /// into one callback.
  private func scheduleChange(syncsListeners: Bool) {
    guard onChange != nil else { return }
    if syncsListeners { syncProcessListeners() }
    guard !isChangeScheduled else { return }
    isChangeScheduled = true
    queue.async { [weak self] in
      guard let self else { return }
      self.isChangeScheduled = false
      self.onChange?()
    }
  }

  /// Keeps exactly one listener, on every address, per live process object.
  private func syncProcessListeners() {
    let current = Set(CoreAudioProcessObjects.ids())
    for objectID in Set(processListeners.keys).subtracting(current) {
      removeProcessListener(objectID)
    }
    for objectID in current.subtracting(processListeners.keys) {
      let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.scheduleChange(syncsListeners: false)
      }
      var registered = false
      for var address in processAddresses {
        registered = AudioObjectAddPropertyListenerBlock(objectID, &address, queue, listener) == noErr || registered
      }
      if registered { processListeners[objectID] = listener }
    }
  }

  private func removeProcessListener(_ objectID: AudioObjectID) {
    guard let listener = processListeners.removeValue(forKey: objectID) else { return }
    // The object may already be gone; Core Audio drops its listeners with it.
    for var address in processAddresses {
      AudioObjectRemovePropertyListenerBlock(objectID, &address, queue, listener)
    }
  }
}

/// Reads on Core Audio's per-process objects.
enum CoreAudioProcessObjects {
  static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  static func ids() -> [AudioObjectID] {
    var address = address(kAudioHardwarePropertyProcessObjectList)
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
    let elementSize = MemoryLayout<AudioObjectID>.size
    guard size > 0, Int(size) % elementSize == 0 else { return [] }
    var ids = [AudioObjectID](repeating: .unknown, count: Int(size) / elementSize)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.prefix(Int(size) / elementSize).filter { $0 != .unknown }
  }

  static func readUInt32(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var address = address(selector)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr,
      size == UInt32(MemoryLayout<UInt32>.size)
    else { return nil }
    return value
  }

  static func readPID(_ objectID: AudioObjectID) -> pid_t? {
    var address = address(kAudioProcessPropertyPID)
    var pid = pid_t()
    var size = UInt32(MemoryLayout<pid_t>.size)
    guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid) == noErr,
      size == UInt32(MemoryLayout<pid_t>.size)
    else { return nil }
    return pid
  }

  static func readBundleID(_ objectID: AudioObjectID) -> String? {
    var address = address(kAudioProcessPropertyBundleID)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr,
      let string = value?.takeRetainedValue() as String?,
      !string.isEmpty
    else { return nil }
    return string
  }
}

// Everything the harness has to ask macOS from outside Waves. Times are mach
// host seconds, the same clock as lib.host_now().
//
//   probe permissions | devices | frontmost
//   probe activate|hide|quit <pid>
//   probe windows <pid>
//   probe ax <pid> dump | audit | menu <title> | select-row <text> | rows <window title>
//   probe ax <pid> click-status-item | collapse-overflow
//   probe ax <pid> find|press <role> <name>
//   probe ax <pid> step <role> <name> AXIncrement|AXDecrement
//   probe ax <pid> wait <role> <name> present|absent <seconds>
//   probe record <input device UID> <hertz>...      (until killed)
//   probe watch <window id> <x> <y> <w> <h>         (window points; until killed)
import AVFoundation
import AppKit
import ApplicationServices
import CoreAudio
import ScreenCaptureKit

setvbuf(stdout, nil, _IOLBF, 0)

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e9
func now() -> Double { Double(mach_absolute_time()) * secondsPerTick }

func emit(_ value: Any) {
  let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
  print(String(data: data, encoding: .utf8)!)
}
func fail(_ message: String, _ code: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(code)
}

// MARK: - Accessibility

func raw(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func text(_ element: AXUIElement, _ name: String) -> String {
  guard let value = raw(element, name) else { return "" }
  if let string = value as? String { return string }
  if let attributed = value as? NSAttributedString { return attributed.string }
  if let number = value as? NSNumber { return number.stringValue }
  return ""
}
func related(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
  (raw(element, name) as? [AXUIElement]) ?? []
}
func one(_ element: AXUIElement, _ name: String) -> AXUIElement? {
  guard let value = raw(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
  return (value as! AXUIElement)
}
func role(_ element: AXUIElement) -> String { text(element, kAXRoleAttribute) }
func frame(_ element: AXUIElement) -> CGRect {
  var origin = CGPoint.zero
  var size = CGSize.zero
  if let value = raw(element, kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &origin) }
  if let value = raw(element, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
  return CGRect(origin: origin, size: size)
}
func box(_ rect: CGRect) -> [String: Any] {
  ["x": rect.minX, "y": rect.minY, "w": rect.width, "h": rect.height]
}
/// What VoiceOver would read as the control's name. A help tag is not a name.
func name(_ element: AXUIElement) -> String {
  for attribute in [kAXDescriptionAttribute, kAXTitleAttribute, "AXAttributedDescription"] {
    let value = text(element, attribute)
    if !value.isEmpty { return value }
  }
  if let label = one(element, kAXTitleUIElementAttribute) {
    let value = text(label, kAXValueAttribute)
    return value.isEmpty ? text(label, kAXTitleAttribute) : value
  }
  // VoiceOver reads a text field's placeholder when it has no label.
  return text(element, kAXPlaceholderValueAttribute)
}
@discardableResult
func walk(_ element: AXUIElement, _ depth: Int = 0, _ visit: (AXUIElement, Int) -> Bool) -> Bool {
  if visit(element, depth) { return true }
  guard depth < 60 else { return false }
  for child in related(element, kAXChildrenAttribute) where walk(child, depth + 1, visit) { return true }
  return false
}
func windows(of app: AXUIElement) -> [AXUIElement] { related(app, kAXWindowsAttribute) }
/// Only windows are searched, so menu items never match a control.
func match(_ app: AXUIElement, _ wantedRole: String, _ wanted: String) -> AXUIElement? {
  var found: AXUIElement?
  for window in windows(of: app) {
    walk(window) { element, _ in
      guard role(element) == wantedRole, name(element).localizedCaseInsensitiveContains(wanted)
      else { return false }
      found = element
      return true
    }
    if found != nil { break }
  }
  return found
}
func ancestor(_ element: AXUIElement, role wanted: String) -> AXUIElement? {
  var current: AXUIElement? = element
  while let candidate = current, role(candidate) != wanted { current = one(candidate, kAXParentAttribute) }
  return current
}

let controlRoles: Set<String> = [
  "AXButton", "AXSlider", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
  "AXTextField", "AXTextArea", "AXComboBox", "AXIncrementor", "AXDisclosureTriangle", "AXLink",
  "AXSwitch", "AXColorWell",
]
let valueRoles: Set<String> = [
  "AXSlider", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXTextField", "AXTextArea",
  "AXComboBox", "AXIncrementor", "AXDisclosureTriangle", "AXSwitch", "AXColorWell",
]
// Window and scroll bar chrome belongs to AppKit, not to Waves.
let chromeSubroles: Set<String> = [
  "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
  "AXIncrementArrow", "AXDecrementArrow", "AXIncrementPage", "AXDecrementPage",
]

func audit(_ app: AXUIElement) -> [[String: Any]] {
  windows(of: app).map { window in
    var controls: [[String: Any]] = []
    walk(window) { element, _ in
      let kind = role(element)
      if kind == "AXScrollBar" { return false }
      guard controlRoles.contains(kind), !chromeSubroles.contains(text(element, kAXSubroleAttribute))
      else { return false }
      let needsValue = valueRoles.contains(kind)
      controls.append([
        "role": kind, "name": name(element), "needsValue": needsValue,
        "hasValue": raw(element, kAXValueAttribute) != nil
          || !text(element, kAXValueDescriptionAttribute).isEmpty,
        "frame": box(frame(element)),
      ])
      return false
    }
    return ["title": text(window, kAXTitleAttribute), "frame": box(frame(window)), "controls": controls]
  }
}

func overflowControl(_ host: AXUIElement) -> AXUIElement? {
  var found: AXUIElement?
  walk(host) { element, _ in
    guard text(element, "AXIdentifier") == "menu-bar-overflow-indicator" else { return false }
    found = element
    return true
  }
  return found
}

/// The one real click in the harness: a window-style menu bar extra ignores
/// accessibility and per-process events. It waits for the owner to be idle,
/// checks the point belongs to our Waves, and puts the pointer back.
func clickOnce(_ target: CGRect, ownedBy pid: pid_t) {
  let anyInput = CGEventType(rawValue: ~0)!
  let deadline = now() + 45
  while CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) < 2 {
    if now() > deadline { fail("the Mac was in use; not clicking") }
    usleep(100_000)
  }
  let point = CGPoint(x: target.midX, y: target.midY)
  var hit: AXUIElement?
  var owner: pid_t = 0
  if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
    let hit
  {
    AXUIElementGetPid(hit, &owner)
  }
  guard owner == pid else { fail("the menu bar item is hidden or covered") }
  let before = CGEvent(source: nil)?.location ?? .zero
  for type in [CGEventType.leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
      .post(tap: .cghidEventTap)
    usleep(60_000)
  }
  CGWarpMouseCursorPosition(before)
}

func runAccessibility(_ pid: pid_t, _ arguments: [String]) {
  guard AXIsProcessTrusted() else { fail("accessibility is not granted", 3) }
  let app = AXUIElementCreateApplication(pid)
  AXUIElementSetMessagingTimeout(app, 5)
  func argument(_ index: Int) -> String { arguments.count > index ? arguments[index] : "" }
  switch argument(0) {
  case "dump":
    for window in windows(of: app) {
      walk(window) { element, depth in
        print(
          String(repeating: " ", count: depth)
            + "\(role(element)) name=\(name(element)) value=\(text(element, kAXValueAttribute))"
            + " id=\(text(element, "AXIdentifier")) \(frame(element))")
        return false
      }
    }
  case "audit":
    emit(audit(app))
  case "find", "press", "step":
    guard let element = match(app, argument(1), argument(2)) else { fail("not found") }
    if argument(0) == "find" {
      var result: [String: Any] = ["frame": box(frame(element)), "value": text(element, kAXValueAttribute)]
      if let row = ancestor(element, role: "AXRow") { result["row"] = box(frame(row)) }
      if let window = ancestor(element, role: "AXWindow") { result["window"] = box(frame(window)) }
      emit(result)
    } else {
      let action = argument(0) == "press" ? kAXPressAction : argument(3)
      let before = now()
      let status = AXUIElementPerformAction(element, action as CFString)
      guard status == .success else { fail("action failed: \(status.rawValue)") }
      emit(["t": before, "returned": now()])
    }
  case "wait":
    let wantPresent = argument(3) == "present"
    let deadline = now() + (Double(argument(4)) ?? 10)
    while true {
      let started = now()
      let present = match(app, argument(1), argument(2)) != nil
      // A tree that cannot be read yet is not evidence that something is gone.
      if present == wantPresent, wantPresent || !windows(of: app).isEmpty {
        emit(["t": now(), "walkSeconds": now() - started])
        return
      }
      if now() > deadline { fail("timed out") }
      usleep(5_000)
    }
  case "menu":
    guard let bar = one(app, kAXMenuBarAttribute) else { fail("no menu bar") }
    var done = false
    walk(bar) { element, _ in
      guard role(element) == "AXMenuItem", text(element, kAXTitleAttribute).hasPrefix(argument(1))
      else { return false }
      done = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
      return true
    }
    if !done { fail("no menu item") }
  case "click-status-item":
    let host = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
      .map { AXUIElementCreateApplication($0.processIdentifier) }
    var item = one(app, "AXExtrasMenuBar").flatMap { related($0, kAXChildrenAttribute).first }
    if item == nil, let host {
      // From macOS 27 another process hosts the item; it keeps its owner's pid.
      walk(host) { element, _ in
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        guard owner == pid, role(element) == "AXButton" || role(element) == "AXMenuBarItem" else { return false }
        item = element
        return true
      }
    }
    guard let item else { fail("no menu bar item") }
    // Next to a notch the item can sit under the overflow control, where a
    // click does nothing. Open the overflow first.
    var expanded = false
    if let overflow = host.flatMap(overflowControl), frame(overflow).intersects(frame(item)) {
      expanded = AXUIElementPerformAction(overflow, kAXPressAction as CFString) == .success
      usleep(1_200_000)
    }
    clickOnce(frame(item), ownedBy: pid)
    emit(["expandedOverflow": expanded])
  case "collapse-overflow":
    if let host = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first,
      let overflow = overflowControl(AXUIElementCreateApplication(host.processIdentifier))
    {
      AXUIElementPerformAction(overflow, kAXPressAction as CFString)
    }
  case "select-row":
    var target: AXUIElement?
    for window in windows(of: app) where target == nil {
      walk(window) { element, _ in
        guard role(element) == "AXRow" else { return false }
        // Static text only: a section heading can carry the same word as a row.
        // A row with a count badge reads as name "Pinned", value "6".
        let hit = walk(element) { child, _ in
          role(child) == "AXStaticText"
            && (name(child) == argument(1) || text(child, kAXValueAttribute) == argument(1))
        }
        if hit { target = element }
        return hit
      }
    }
    guard let target,
      AXUIElementSetAttributeValue(target, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
    else { fail("no row \(argument(1))") }
  case "rows":
    // The first text of each row in the window titled <title>, top to bottom.
    var titles: [String] = []
    for window in windows(of: app) where text(window, kAXTitleAttribute) == argument(1) {
      var outline: AXUIElement?
      walk(window) { element, _ in
        if role(element) == "AXOutline" || role(element) == "AXTable" { outline = element }
        return outline != nil
      }
      for row in outline.map({ related($0, kAXRowsAttribute) }) ?? [] {
        walk(row) { child, _ in
          guard role(child) == "AXStaticText" else { return false }
          titles.append(text(child, kAXValueAttribute))
          return true
        }
      }
    }
    emit(titles)
  default:
    fail("unknown ax command")
  }
}

// MARK: - Windows

func windowList(_ pid: pid_t) -> [[String: Any]] {
  let all =
    CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
  func bounds(_ window: [String: Any]) -> CGRect {
    CGRect(dictionaryRepresentation: window[kCGWindowBounds as String] as! CFDictionary) ?? .zero
  }
  var result: [[String: Any]] = []
  var above: [CGRect] = []  // the list is front to back
  for window in all {
    let rect = bounds(window)
    if (window[kCGWindowOwnerPID as String] as? Int32) == pid {
      var covered = 0
      for column in 0..<20 {
        for line in 0..<20 {
          let point = CGPoint(
            x: rect.minX + rect.width * (Double(column) + 0.5) / 20,
            y: rect.minY + rect.height * (Double(line) + 0.5) / 20)
          if above.contains(where: { $0.contains(point) }) { covered += 1 }
        }
      }
      var entry = box(rect)
      entry["id"] = window[kCGWindowNumber as String] ?? 0
      entry["layer"] = window[kCGWindowLayer as String] ?? 0
      entry["title"] = window[kCGWindowName as String] ?? ""
      entry["covered"] = Double(covered) / 400
      result.append(entry)
    } else if (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
      // Ordinary and floating windows only: the Dock keeps a clear full-screen
      // window at a higher level, which would count everything as covered.
      (0..<20).contains(window[kCGWindowLayer as String] as? Int ?? 0)
    {
      above.append(rect)
    }
  }
  return result
}

// MARK: - Audio

func address(
  _ selector: AudioObjectPropertySelector,
  _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T {
  var query = address(selector)
  var value = initial
  var size = UInt32(MemoryLayout<T>.size)
  _ = withUnsafeMutablePointer(to: &value) {
    AudioObjectGetPropertyData(object, &query, 0, nil, &size, $0)
  }
  return value
}
func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
  let value: Unmanaged<CFString>? = property(object, selector, nil)
  return value.map { $0.takeRetainedValue() as String } ?? ""
}
func deviceIDs() -> [AudioDeviceID] {
  var query = address(kAudioHardwarePropertyDevices)
  var size: UInt32 = 0
  AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &query, 0, nil, &size)
  var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
  AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &query, 0, nil, &size, &ids)
  return ids
}
func channels(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
  var query = address(kAudioDevicePropertyStreamConfiguration, scope)
  var size: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(device, &query, 0, nil, &size) == noErr, size > 0 else { return 0 }
  let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
  defer { memory.deallocate() }
  guard AudioObjectGetPropertyData(device, &query, 0, nil, &size, memory) == noErr else { return 0 }
  return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self))
    .reduce(0) { $0 + Int($1.mNumberChannels) }
}

final class Captured: @unchecked Sendable {
  private let lock = NSLock()
  private var chunks: [(time: Double, samples: [Float])] = []
  func append(_ time: Double, _ samples: [Float]) {
    lock.lock()
    chunks.append((time, samples))
    lock.unlock()
  }
  func take() -> [(time: Double, samples: [Float])] {
    lock.lock()
    defer { lock.unlock() }
    let result = chunks
    chunks = []
    return result
  }
}

/// Prints "t a1 a2 ..." every 2.5 ms: the amplitude of each frequency in a
/// 10 ms Hann window centred on t.
func record(_ uid: String, _ frequencies: [Double]) -> Never {
  // Never ask: an unanswered prompt would be on the owner's screen.
  guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
    fail("microphone access is not granted", 3)
  }
  guard let device = deviceIDs().first(where: { string($0, kAudioDevicePropertyDeviceUID) == uid })
  else { fail("no such device") }
  let rate: Double = property(device, kAudioDevicePropertyNominalSampleRate, 0.0)
  let captured = Captured()
  var procID: AudioDeviceIOProcID?
  let status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { _, input, inputTime, _, _ in
    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    guard let first = buffers.first, let data = first.mData else { return }
    let width = max(1, Int(first.mNumberChannels))
    let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * width)
    let source = data.assumingMemoryBound(to: Float.self)
    captured.append(
      Double(inputTime.pointee.mHostTime) * secondsPerTick, (0..<frames).map { source[$0 * width] })
  }
  guard status == noErr, let procID, AudioDeviceStart(device, procID) == noErr else {
    fail("could not record")
  }
  let window = Int(rate * 0.010)
  let hop = Int(rate * 0.0025)
  let taper = (0..<window).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(window)) }
  let taperSum = taper.reduce(0, +)
  var pending: [Float] = []
  var pendingStart = 0.0
  while true {
    usleep(10_000)
    for chunk in captured.take() {
      // Re-anchored on every buffer, so a dropped buffer cannot shift later times.
      pendingStart = chunk.time - Double(pending.count) / rate
      pending += chunk.samples
    }
    var offset = 0
    while offset + window <= pending.count {
      var line = String(format: "%.4f", pendingStart + (Double(offset) + Double(window) / 2) / rate)
      for frequency in frequencies {
        var real = 0.0
        var imaginary = 0.0
        for index in 0..<window {
          let sample = Double(pending[offset + index]) * taper[index]
          let angle = 2 * Double.pi * frequency * Double(index) / rate
          real += sample * cos(angle)
          imaginary += sample * sin(angle)
        }
        line += String(format: " %.6f", 2 * (real * real + imaginary * imaginary).squareRoot() / taperSum)
      }
      print(line)
      offset += hop
    }
    pending.removeFirst(offset)
    pendingStart += Double(offset) / rate
  }
}

// MARK: - Screen

/// Prints "t changedPixels" for every frame in which the given part of the
/// window differs from the frame before it.
final class Watcher: NSObject, SCStreamOutput, @unchecked Sendable {
  let region: CGRect
  var previous: [UInt32] = []
  init(region: CGRect) { self.region = region }

  func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard
      let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      let info = attachments.first,
      (info[.status] as? Int) == SCFrameStatus.complete.rawValue,
      let displayed = info[.displayTime] as? UInt64,
      let image = CMSampleBufferGetImageBuffer(buffer)
    else { return }
    CVPixelBufferLockBaseAddress(image, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(image) else { return }
    let stride = CVPixelBufferGetBytesPerRow(image)
    let area = region.integral.intersection(
      CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image)))
    var current: [UInt32] = []
    for line in Int(area.minY)..<Int(area.maxY) {
      let start = base.advanced(by: line * stride + Int(area.minX) * 4)
        .assumingMemoryBound(to: UInt32.self)
      current += UnsafeBufferPointer(start: start, count: Int(area.width))
    }
    if previous.isEmpty {
      print("ready")
    } else if previous.count == current.count {
      var changed = 0
      for (a, b) in zip(previous, current) where a != b {
        // Ignore one or two steps of rounding noise per channel.
        if (0..<3).contains(where: { abs(Int((a >> ($0 * 8)) & 255) - Int((b >> ($0 * 8)) & 255)) > 6 }) {
          changed += 1
        }
      }
      if changed > 0 { print(String(format: "%.4f %d", Double(displayed) * secondsPerTick, changed)) }
    }
    previous = current
  }
}

func watch(_ windowID: CGWindowID, _ points: CGRect) {
  guard CGPreflightScreenCaptureAccess() else { fail("screen recording is not granted", 3) }
  Task {
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
      guard let window = content.windows.first(where: { $0.windowID == windowID }) else { fail("no window") }
      let filter = SCContentFilter(desktopIndependentWindow: window)
      let scale = Double(filter.pointPixelScale)
      let configuration = SCStreamConfiguration()
      configuration.width = Int(window.frame.width * scale)
      configuration.height = Int(window.frame.height * scale)
      configuration.pixelFormat = kCVPixelFormatType_32BGRA
      configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
      configuration.showsCursor = false
      configuration.ignoreShadowsSingleWindow = true
      let watcher = Watcher(
        region: CGRect(
          x: points.minX * scale, y: points.minY * scale,
          width: points.width * scale, height: points.height * scale))
      let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
      try stream.addStreamOutput(watcher, type: .screen, sampleHandlerQueue: DispatchQueue(label: "watch"))
      try await stream.startCapture()
      // Held for as long as the process runs.
      _ = Unmanaged.passRetained(stream)
      _ = Unmanaged.passRetained(watcher)
    } catch {
      fail("capture failed: \(error.localizedDescription)")
    }
  }
  dispatchMain()
}

// MARK: - Commands

let arguments = Array(CommandLine.arguments.dropFirst())
func pid(_ index: Int) -> pid_t {
  guard arguments.count > index, let value = pid_t(arguments[index]) else { fail("expected a pid") }
  return value
}
_ = NSApplication.shared

switch arguments.first {
case "permissions":
  // All four are read-only checks; none of them can raise a prompt.
  typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
  var audioCapture = false
  if let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW),
    let symbol = dlsym(handle, "TCCAccessPreflight")
  {
    audioCapture = unsafeBitCast(symbol, to: Preflight.self)("kTCCServiceAudioCapture" as CFString, nil) == 0
  }
  let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
  emit([
    "accessibility": AXIsProcessTrusted(),
    "screenRecording": CGPreflightScreenCaptureAccess(),
    "microphone": AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
    "audioCapture": audioCapture,
    "screenAwakeAndUnlocked": (session["CGSSessionScreenIsLocked"] as? Bool) != true
      && CGDisplayIsAsleep(CGMainDisplayID()) == 0,
  ])
case "devices":
  let output: AudioDeviceID = property(
    AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, 0)
  emit(
    deviceIDs().map { device in
      [
        "uid": string(device, kAudioDevicePropertyDeviceUID),
        "name": string(device, kAudioObjectPropertyName),
        "inputs": channels(device, kAudioObjectPropertyScopeInput),
        "outputs": channels(device, kAudioObjectPropertyScopeOutput),
        "defaultOutput": device == output,
      ] as [String: Any]
    })
case "frontmost":
  emit(Int(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0))
case "activate":
  // A background process cannot activate another app through AppKit; the
  // accessibility attribute can. Verify with `windows` that it worked.
  NSRunningApplication(processIdentifier: pid(1))?.unhide()
  let target = AXUIElementCreateApplication(pid(1))
  AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
  NSRunningApplication(processIdentifier: pid(1))?.activate(options: [.activateAllWindows])
case "hide":
  NSRunningApplication(processIdentifier: pid(1))?.hide()
case "quit":
  NSRunningApplication(processIdentifier: pid(1))?.terminate()
case "windows":
  emit(windowList(pid(1)))
case "ax":
  runAccessibility(pid(1), Array(arguments.dropFirst(2)))
case "record":
  guard arguments.count > 2 else { fail("usage: probe record <uid> <hertz>...") }
  record(arguments[1], arguments.dropFirst(2).compactMap(Double.init))
case "watch":
  let numbers = arguments.dropFirst().compactMap(Double.init)
  guard numbers.count == 5 else { fail("usage: probe watch <window> <x> <y> <w> <h>") }
  watch(CGWindowID(numbers[0]), CGRect(x: numbers[1], y: numbers[2], width: numbers[3], height: numbers[4]))
default:
  fail("unknown command")
}

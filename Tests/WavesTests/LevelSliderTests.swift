import AppKit
import Testing
import WavesAudioCore

@testable import Waves

@MainActor
@Test func scrollingAListNeverChangesAVolume() throws {
  let rig = SliderRig(volume: 0.25)

  // A vertical swipe that wobbles sideways, then a plain wheel notch.
  try rig.swipe([(dx: 1, dy: -9), (dx: -12, dy: -2)])
  rig.slider.scrollWheel(with: try scrollEvent(dx: 0, dy: -1, precise: false))
  // A swipe that began somewhere else and drifted over the slider.
  rig.slider.scrollWheel(with: try scrollEvent(dx: -20, dy: 0, phase: .changed))

  #expect(rig.volumes.isEmpty)
  #expect(rig.editing.isEmpty)
  #expect(rig.list.scrolls == 5)
}

@MainActor
@Test func aHorizontalSwipeStartingOnTheSliderAdjustsAndCommitsOnce() throws {
  let rig = SliderRig(volume: 0.25)
  // A store that has not caught up yet must not pull the knob back mid-gesture.
  rig.slider.onChange = { [unowned rig] volume in
    rig.volumes.append(volume)
    rig.slider.show(.init(level: nil), volume: 0.25)
  }

  // Fingers moving right with natural scrolling off report negative deltas.
  try rig.swipe([(dx: -9, dy: 1), (dx: -9, dy: -3)])

  #expect(rig.volumes.count == 2)
  #expect(rig.volumes.first.map { $0 > 0.25 } == true)
  #expect(rig.volumes.last.map { $0 > rig.volumes[0] } == true)
  #expect(rig.editing == [true, false])
  #expect(rig.list.scrolls == 0)
}

@MainActor
@Test func aSwipeCutOffByTheSliderLeavingStillCommits() throws {
  let rig = SliderRig(volume: 0.25)
  for (index, phase) in [CGScrollPhase.began, .changed].enumerated() {
    rig.slider.scrollWheel(with: try scrollEvent(dx: -9, dy: 0, phase: phase))
    #expect(rig.volumes.count == index + 1)
  }

  rig.slider.removeFromSuperview()

  #expect(rig.editing == [true, false])
}

@MainActor
@Test func optionWithTheWheelAdjustsOneStep() throws {
  let rig = SliderRig(volume: 0.25)

  rig.slider.scrollWheel(with: try scrollEvent(dx: 0, dy: 1, precise: false, option: true))

  #expect(rig.volumes == [VolumeTaper.steppedVolume(from: 0.25, increasing: true)])
  #expect(rig.editing == [true, false])
}

@MainActor
@Test func arrowKeysAndVoiceOverStepTheVolumeAndSpeakThePercentage() throws {
  let rig = SliderRig(volume: 0.25)
  let element = try #require(
    NSAccessibility.unignoredDescendant(of: rig.slider) as? any NSAccessibilityProtocol)

  rig.slider.keyDown(with: try keyEvent(NSRightArrowFunctionKey))
  #expect(rig.volumes.last == 0.3)
  #expect(element.accessibilityValueDescription() == "30%")

  #expect(element.accessibilityPerformDecrement())
  #expect(rig.volumes.last == 0.25)
  #expect(element.accessibilityLabel() == "Music volume")
  #expect(rig.editing == [true, false, true, false])
}

@MainActor
@Test func doubleClickingTheKnobReturnsToFullVolume() throws {
  let rig = SliderRig(volume: 0.25)
  // Knob centre for a quarter volume: half way along the 200 point track.
  // Never send a single click here: AppKit's tracking loop runs a nested event
  // loop that ends the whole test run early, still reporting success.
  rig.slider.mouseDown(with: try rig.mouse(.leftMouseDown, x: 100, clicks: 2))

  #expect(rig.volumes == [1])
  #expect(rig.editing == [true, false])
}

@MainActor
@Test func aDisabledSliderIgnoresEveryAdjustment() throws {
  let rig = SliderRig(volume: 0.25)
  rig.slider.isEnabled = false

  rig.slider.keyDown(with: try keyEvent(NSRightArrowFunctionKey))
  try rig.swipe([(dx: -9, dy: 0)])

  #expect(rig.volumes.isEmpty)
}

@MainActor
private final class SliderRig {
  final class List: NSView {
    var scrolls = 0
    override func scrollWheel(with event: NSEvent) { scrolls += 1 }
  }

  let slider = LevelNSSlider(frame: NSRect(x: 0, y: 0, width: 200, height: LevelNSSlider.height))
  let list = List(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.borderless],
    backing: .buffered, defer: true)
  var volumes: [Float] = []
  private(set) var editing: [Bool] = []

  init(volume: Float) {
    window.isReleasedWhenClosed = false
    window.contentView = list
    list.addSubview(slider)
    slider.show(.init(level: nil), volume: volume)
    slider.describe(label: "Music volume", value: nil, help: nil)
    slider.onChange = { [unowned self] in volumes.append($0) }
    slider.onEditingChanged = { [unowned self] in editing.append($0) }
  }

  func mouse(_ type: NSEvent.EventType, x: CGFloat, clicks: Int = 1) throws -> NSEvent {
    try #require(
      NSEvent.mouseEvent(
        with: type, location: slider.convert(NSPoint(x: x, y: 9), to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
        clickCount: clicks, pressure: 1))
  }

  func swipe(_ deltas: [(dx: Int32, dy: Int32)]) throws {
    for (index, delta) in deltas.enumerated() {
      slider.scrollWheel(
        with: try scrollEvent(dx: delta.dx, dy: delta.dy, phase: index == 0 ? .began : .changed))
    }
    slider.scrollWheel(with: try scrollEvent(dx: 0, dy: 0, phase: .ended))
  }
}

private func scrollEvent(
  dx: Int32, dy: Int32, phase: CGScrollPhase? = nil, precise: Bool = true, option: Bool = false
) throws -> NSEvent {
  let event = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2, wheel1: dy,
      wheel2: dx, wheel3: 0))
  if let phase {
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
  }
  event.flags = option ? .maskAlternate : []
  return try #require(NSEvent(cgEvent: event))
}

private func keyEvent(_ key: Int) throws -> NSEvent {
  let character = String(try #require(UnicodeScalar(key)))
  return try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, characters: character, charactersIgnoringModifiers: character,
      isARepeat: false, keyCode: 0))
}

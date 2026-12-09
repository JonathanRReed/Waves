import AppKit
import SwiftUI
import WavesAudioCore

/// An app's volume slider with its live signal inside the track.
///
/// Volumes in and out are the stored linear values; the knob follows
/// `VolumeTaper`. Every user adjustment, however it is made, is bracketed by
/// `onEditingChanged(true)` and `onEditingChanged(false)`: commit on `false`.
struct LevelSlider: NSViewRepresentable {
  let volume: Float
  /// Linear amplitude before the volume is applied, or nil for an app Waves
  /// does not meter.
  var level: Float? = nil
  let color: NSColor
  var isMuted = false
  /// Marks the level the app can go back to.
  var previousVolume: Float? = nil
  let label: String
  /// What VoiceOver reads as the value. Defaults to the percentage.
  var valueDescription: String? = nil
  var help: String? = nil
  let onChange: (Float) -> Void
  let onEditingChanged: (Bool) -> Void

  func makeNSView(context: Context) -> LevelNSSlider {
    LevelNSSlider()
  }

  func updateNSView(_ slider: LevelNSSlider, context: Context) {
    slider.onChange = onChange
    slider.onEditingChanged = onEditingChanged
    slider.isEnabled = context.environment.isEnabled
    slider.show(
      .init(
        level: level,
        color: color,
        isMuted: isMuted,
        previousVolume: previousVolume,
        reducesMotion: context.environment.accessibilityReduceMotion,
        increasesContrast: context.environment.colorSchemeContrast == .increased
      ),
      volume: volume
    )
    slider.describe(label: label, value: valueDescription, help: help)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: LevelNSSlider, context: Context
  ) -> CGSize? {
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 160
    return CGSize(width: width, height: LevelNSSlider.height)
  }
}

/// The control behind `LevelSlider`. AppKit keeps tracking, focus and
/// accessibility; everything visible is a layer, so a level poll animates one
/// layer's width and lays nothing out.
final class LevelNSSlider: NSSlider {
  struct Appearance {
    var level: Float?
    var color = NSColor.secondaryLabelColor
    var isMuted = false
    var previousVolume: Float?
    var reducesMotion = false
    var increasesContrast = false
  }

  static let height: CGFloat = 18
  fileprivate static let knobSize: CGFloat = 16
  private static let trackHeight: CGFloat = 6

  var onChange: (Float) -> Void = { _ in }
  var onEditingChanged: (Bool) -> Void = { _ in }

  private var volume: Float = 0
  private var shown = Appearance()
  private var isEditing = false
  private var swipe = Swipe.elsewhere

  private let track = CALayer()
  private let fill = CALayer()
  private let meter = CALayer()
  private let tick = CALayer()
  private let knob = CALayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    cell = LevelSliderCell()
    minValue = 0
    maxValue = 1
    isContinuous = true
    target = self
    action = #selector(knobMoved)
    wantsLayer = true
    for part in [track, fill, tick, knob] {
      layer?.addSublayer(part)
    }
    // Clipped by the fill and parked just left of it, so silence shows nothing.
    fill.addSublayer(meter)
    fill.masksToBounds = true
    meter.anchorPoint = .zero
    for part in [track, fill, meter] { part.cornerRadius = Self.trackHeight / 2 }
    tick.cornerRadius = 1
    knob.cornerRadius = Self.knobSize / 2
    knob.shadowRadius = 1.5
    knob.shadowOffset = CGSize(width: 0, height: 1)
    knob.shadowPath = CGPath(
      ellipseIn: CGRect(x: 0, y: 0, width: Self.knobSize, height: Self.knobSize), transform: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ appearance: Appearance, volume newVolume: Float) {
    let levelChanged = appearance.level != shown.level
    shown = appearance
    // The knob belongs to the user until they let go.
    if !isEditing {
      volume = newVolume
      doubleValue = VolumeTaper.position(forVolume: newVolume)
    }
    render(animatingLevel: levelChanged && !appearance.reducesMotion)
  }

  func describe(label: String, value: String?, help: String?) {
    cell?.setAccessibilityLabel(label)
    cell?.setAccessibilityValueDescription(value ?? "\(Int((volume * 100).rounded()))%")
    cell?.setAccessibilityHelp(help)
    toolTip = help
  }

  // MARK: Adjusting

  private func beginEditing() {
    isEditing = true
    onEditingChanged(true)
  }

  private func endEditing() {
    isEditing = false
    onEditingChanged(false)
  }

  private func report(_ newVolume: Float) {
    volume = newVolume
    cell?.setAccessibilityValueDescription("\(Int((newVolume * 100).rounded()))%")
    render(animatingLevel: false)
    onChange(newVolume)
  }

  /// One complete adjustment: a key press, wheel notch or double-click.
  private func adjust(to newVolume: Float) {
    guard isEnabled, newVolume != volume else { return }
    beginEditing()
    doubleValue = VolumeTaper.position(forVolume: newVolume)
    report(newVolume)
    endEditing()
  }

  fileprivate func step(increasing: Bool) {
    adjust(to: VolumeTaper.steppedVolume(from: volume, increasing: increasing))
  }

  /// The drag, and anything else AppKit changes the value for.
  @objc private func knobMoved() {
    guard let newVolume = VolumeTaper.volume(forPosition: doubleValue) else { return }
    if isEditing {
      report(newVolume)
    } else {
      beginEditing()
      report(newVolume)
      endEditing()
    }
  }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    if event.clickCount == 2, knobFrame.contains(convert(event.locationInWindow, from: nil)) {
      adjust(to: 1)
      return
    }
    beginEditing()
    super.mouseDown(with: event)
    endEditing()
  }

  override func keyDown(with event: NSEvent) {
    switch event.specialKey {
    case .leftArrow, .downArrow: step(increasing: false)
    case .rightArrow, .upArrow: step(increasing: true)
    default: super.keyDown(with: event)
    }
  }

  // MARK: Scrolling

  private enum Swipe {
    /// No gesture of this slider's: it began somewhere else.
    case elsewhere
    case undecided(began: NSEvent)
    case adjusting
    case scrolling
    /// Its momentum is swallowed so a flick cannot keep moving the volume.
    case adjusted
  }

  /// Scrolling a list must never change a volume, so only a horizontal swipe
  /// that starts here, or Option with any scroll, adjusts. `super` is never
  /// called: `NSSlider` would adjust on every wheel event.
  override func scrollWheel(with event: NSEvent) {
    let option = event.modifierFlags.contains(.option)
    let dx = event.scrollingDeltaX
    let dy = event.scrollingDeltaY
    // Rightward or upward on the device, whatever the scroll direction setting.
    let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
    let delta = abs(dx) > abs(dy) ? sign * dx : option ? -sign * dy : 0

    if event.phase.isEmpty, event.momentumPhase.isEmpty {
      if option, isEnabled, delta != 0 {
        step(increasing: delta > 0)
      } else {
        forwardScroll(event)
      }
      return
    }

    if event.phase.contains(.began) {
      if case .adjusting = swipe { endEditing() }
      swipe = isEnabled ? .undecided(began: event) : .scrolling
    }
    let isOver = event.phase.contains(.ended) || event.phase.contains(.cancelled)

    switch swipe {
    case .elsewhere, .scrolling:
      forwardScroll(event)
    case .adjusted:
      if event.momentumPhase.isEmpty { forwardScroll(event) }
    case .undecided(let began):
      if dx == 0, dy == 0 {
        // Held back until the direction is known; a gesture that ends without
        // one still reaches the list whole.
        if isOver {
          forwardScroll(began)
          forwardScroll(event)
          swipe = .elsewhere
        }
      } else if option || abs(dx) > abs(dy) {
        swipe = .adjusting
        beginEditing()
        nudge(by: delta)
      } else {
        swipe = .scrolling
        if began !== event { forwardScroll(began) }
        forwardScroll(event)
      }
    case .adjusting:
      if isOver {
        swipe = .adjusted
        endEditing()
      } else {
        nudge(by: delta)
      }
    }
  }

  /// A swipe cut off by the view leaving its window gets no final event.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil, case .adjusting = swipe {
      swipe = .elsewhere
      endEditing()
    }
  }

  private func nudge(by points: CGFloat) {
    let position = min(max(doubleValue + points / max(1, travel), 0), 1)
    guard position != doubleValue, let newVolume = VolumeTaper.volume(forPosition: position)
    else { return }
    doubleValue = position
    report(newVolume)
  }

  private func forwardScroll(_ event: NSEvent) {
    nextResponder?.scrollWheel(with: event)
  }

  // MARK: Drawing

  /// How far the knob's centre can move.
  private var travel: CGFloat { max(0, bounds.width - Self.knobSize) }

  fileprivate var knobFrame: NSRect {
    NSRect(
      x: travel * doubleValue, y: bounds.midY - Self.knobSize / 2,
      width: Self.knobSize, height: Self.knobSize)
  }

  override func layout() {
    super.layout()
    render(animatingLevel: false)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    render(animatingLevel: false)
  }

  override var isEnabled: Bool {
    didSet { alphaValue = isEnabled ? 1 : 0.4 }
  }

  private func render(animatingLevel: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    let trackRect = CGRect(
      x: 0, y: bounds.midY - Self.trackHeight / 2,
      width: bounds.width, height: Self.trackHeight)
    track.frame = trackRect
    let knobCenter = knobFrame.midX
    fill.frame = CGRect(
      x: 0, y: trackRect.minY, width: knobCenter, height: Self.trackHeight)

    let amplitude = shown.isMuted ? 0 : Double(shown.level ?? 0)
    let signal = MeterBallistics.normalize(amplitude)
    let meterWidth = Self.trackHeight + knobCenter * signal
    let previousWidth = meter.presentation()?.bounds.width ?? meter.bounds.width
    meter.position = CGPoint(x: -Self.trackHeight, y: 0)
    meter.bounds.size = CGSize(width: meterWidth, height: Self.trackHeight)
    if animatingLevel, window != nil {
      let ease = CABasicAnimation(keyPath: "bounds.size.width")
      ease.fromValue = previousWidth
      // Fast rise; the fall spans one poll so it never stops between readings.
      ease.duration = meterWidth > previousWidth ? 0.08 : 0.3
      meter.add(ease, forKey: "level")
    }

    if let previous = shown.previousVolume {
      tick.isHidden = false
      let x = Self.knobSize / 2 + travel * VolumeTaper.position(forVolume: previous)
      tick.frame = CGRect(x: x - 1, y: bounds.midY - 6, width: 2, height: 12)
    } else {
      tick.isHidden = true
    }
    knob.frame = knobFrame

    effectiveAppearance.performAsCurrentDrawingAppearance {
      let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      let strong = shown.increasesContrast
      let ink = NSColor.labelColor
      track.backgroundColor = ink.withAlphaComponent(0.10).cgColor
      track.borderWidth = strong ? 1 : 0
      track.borderColor = ink.withAlphaComponent(0.55).cgColor
      let soft: CGFloat = signal > 0 ? (strong ? 0.55 : 0.36) : (strong ? 0.75 : 0.50)
      fill.backgroundColor =
        shown.isMuted
        ? ink.withAlphaComponent(strong ? 0.40 : 0.16).cgColor
        : shown.color.withAlphaComponent(soft).cgColor
      meter.backgroundColor = shown.color.cgColor
      tick.backgroundColor = ink.withAlphaComponent(0.75).cgColor
      knob.backgroundColor =
        NSColor(
          white: shown.isMuted ? (isDark ? 0.52 : 0.80) : (isDark ? 0.90 : 1), alpha: 1
        ).cgColor
      knob.borderWidth = strong || !isDark ? 0.5 : 0
      knob.borderColor = ink.withAlphaComponent(strong ? 0.8 : 0.2).cgColor
      knob.shadowOpacity = isDark ? 0.45 : 0.2
    }
  }
}

private final class LevelSliderCell: NSSliderCell {
  private var slider: LevelNSSlider? { controlView as? LevelNSSlider }

  override var knobThickness: CGFloat { LevelNSSlider.knobSize }

  override func barRect(flipped: Bool) -> NSRect {
    controlView?.bounds ?? .zero
  }

  override func knobRect(flipped: Bool) -> NSRect {
    slider?.knobFrame ?? .zero
  }

  override func drawBar(inside rect: NSRect, flipped: Bool) {}

  override func drawKnob(_ knobRect: NSRect) {}

  override func focusRingMaskBounds(forFrame cellFrame: NSRect, in controlView: NSView) -> NSRect {
    knobRect(flipped: controlView.isFlipped)
  }

  override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {
    NSBezierPath(ovalIn: knobRect(flipped: controlView.isFlipped)).fill()
  }

  override func accessibilityPerformIncrement() -> Bool {
    slider?.step(increasing: true)
    return true
  }

  override func accessibilityPerformDecrement() -> Bool {
    slider?.step(increasing: false)
    return true
  }
}

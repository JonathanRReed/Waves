import Foundation
import Testing
import WavesAudioCore

// MARK: - dB normalization

@Test func meterNormalizeSilenceMapsToZero() {
  #expect(MeterBallistics.normalize(0.0) == 0)
  // Anything at/below the floor amplitude reads empty.
  let floorAmplitude = pow(10.0, MeterBallistics.floorDB / 20.0)
  #expect(MeterBallistics.normalize(floorAmplitude) < 0.001)
  // Below the floor clamps to 0, never negative.
  #expect(MeterBallistics.normalize(floorAmplitude / 10) == 0)
}

@Test func meterNormalizeLiftsQuietAudioAboveLinear() {
  // The whole point of the dB map: a quiet -20 dBFS signal that a linear meter
  // would barely show (0.1 width) should register as a clearly-visible reading.
  let quiet = pow(10.0, -20.0 / 20.0)  // 0.1 linear, −20 dBFS
  let mapped = MeterBallistics.normalize(quiet)
  #expect(mapped > 0.5)
  #expect(mapped < 1.0)
}

@Test func meterNormalizeClampsAboveFullScale() {
  // A boosted sample over 1.0 must not exceed full width.
  #expect(MeterBallistics.normalize(2.5) == 1.0)
}

@Test func meterNormalizeNonFiniteInputsReturnZero() {
  #expect(MeterBallistics.normalize(Double.nan) == 0)
  #expect(MeterBallistics.normalize(Double.infinity) == 0)
  #expect(MeterBallistics.normalize(-Double.infinity) == 0)
  #expect(MeterBallistics.normalize(Float.nan) == 0)
  #expect(MeterBallistics.normalize(Float.infinity) == 0)
  #expect(MeterBallistics.normalize(-Float.infinity) == 0)
  #expect(MeterBallistics.normalize(0.5, floorDB: Double.nan) == 0)
  #expect(MeterBallistics.normalize(0.5, floorDB: Double.infinity) == 0)
}

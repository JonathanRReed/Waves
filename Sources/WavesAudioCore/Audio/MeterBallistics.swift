import Foundation

/// Maps audio amplitude to the visible range of the volume slider.
public enum MeterBallistics {
  /// Amplitude floor in dBFS: at or below this the meter reads empty. -54 dBFS
  /// sits in the pro -50…-60 range — quiet program material still moves the bar,
  /// but the noise floor doesn't.
  public static let floorDB: Double = -54

  /// Gamma applied after the dB normalization. <1 lifts the lower range so quiet
  /// audio is visible while the top few dB compress like a VU.
  public static let topGamma: Double = 0.85

  /// Maps a linear amplitude (0…1) to a normalized meter position (0…1) on a dB
  /// scale with a fixed floor, then applies `topGamma`. Inputs are clamped, so
  /// 0 and negative amplitudes map to 0 and ≥1.0 maps to 1.
  public static func normalize(_ amplitude: Double, floorDB dbFloor: Double = floorDB) -> Double {
    guard amplitude.isFinite, dbFloor.isFinite else { return 0 }
    let db = 20 * log10(max(amplitude, 1e-5))
    let span = max(1e-6, -dbFloor)  // floor is negative; span = 0 dBFS − floor
    let position = (db - dbFloor) / span
    return pow(min(1, max(0, position)), topGamma)
  }

  /// `Float` convenience for the meter views (levels arrive as `Float`).
  public static func normalize(_ amplitude: Float, floorDB dbFloor: Double = floorDB) -> Float {
    Float(normalize(Double(amplitude), floorDB: dbFloor))
  }

}

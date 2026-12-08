import Foundation
import WavesAudioCore
import WavesRealtimeSupport

struct TapRenderState: Sendable {
  var volume: Float
  var volumeBoost: Float
  var isMuted: UInt32
  var isActive: UInt32
}

/// Callback-shared render state. The backing C11 atomics are allocated during
/// controller setup and are the callback's only shared state. The callback
/// never locks, tries a lock, allocates, logs, or hops into actor work.
final class TapRenderStateBox: @unchecked Sendable {
  private let state: OpaquePointer

  init(initialState: TapRenderState) {
    guard
      let state = WavesAtomicTapRenderStateCreate(
        initialState.volume,
        initialState.volumeBoost,
        initialState.isMuted,
        initialState.isActive
      )
    else {
      fatalError("Could not allocate callback render state.")
    }
    self.state = state
  }

  deinit {
    WavesAtomicTapRenderStateDestroy(state)
  }

  func read() -> TapRenderState {
    var volume: Float = 0
    var volumeBoost: Float = 0
    var isMuted: UInt32 = 0
    var isActive: UInt32 = 0
    WavesAtomicTapRenderStateLoadControls(state, &volume, &volumeBoost, &isMuted, &isActive)
    return TapRenderState(volume: volume, volumeBoost: volumeBoost, isMuted: isMuted, isActive: isActive)
  }

  func writeVolumeAndMute(volume: Float, volumeBoost: Float, muted: Bool) {
    WavesAtomicTapRenderStateStoreControls(state, volume, volumeBoost, muted ? 1 : 0)
  }

  func holdLevels(
    peak: Float,
    rms: Float,
    sourcePeak: Float,
    analysisRMS: Float,
    voiceBandEnergy: Float
  ) {
    WavesAtomicTapRenderStateHoldLevels(state, peak, rms, sourcePeak, analysisRMS, voiceBandEnergy)
  }

  func clearLevels() {
    WavesAtomicTapRenderStateClearLevels(state)
  }

  /// The loudest levels rendered since the previous call. Has one reader: a
  /// second one would take the peaks the first is waiting for.
  func takeLevels() -> AudioLevels {
    var peak: Float = 0
    var rms: Float = 0
    var sourcePeak: Float = 0
    WavesAtomicTapRenderStateTakeLevels(state, &peak, &rms, &sourcePeak)
    return AudioLevels(peak: peak, rms: rms, sourcePeak: sourcePeak)
  }

  func readAdaptiveAnalysis() -> AdaptiveAnalysisLevels {
    var rms: Float = 0
    var voiceBandEnergy: Float = 0
    WavesAtomicTapRenderStateLoadAnalysis(state, &rms, &voiceBandEnergy)
    return AdaptiveAnalysisLevels(rms: rms, voiceBandEnergy: voiceBandEnergy)
  }

  func markRenderTick() {
    WavesAtomicTapRenderStateMarkRenderTick(state)
  }

  func readRenderTick() -> UInt64 {
    WavesAtomicTapRenderStateReadRenderTick(state)
  }

  func flagGeometryMismatch() {
    WavesAtomicTapRenderStateFlagGeometryMismatch(state)
  }

  func consumeGeometryMismatch() -> Bool {
    WavesAtomicTapRenderStateConsumeGeometryMismatch(state)
  }

  func setInactive() {
    WavesAtomicTapRenderStateSetInactive(state)
  }
}

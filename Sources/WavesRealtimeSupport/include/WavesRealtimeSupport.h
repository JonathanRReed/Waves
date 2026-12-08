#ifndef WAVES_REALTIME_SUPPORT_H
#define WAVES_REALTIME_SUPPORT_H

#include <stdbool.h>
#include <stdint.h>

typedef struct WavesAtomicTapRenderState WavesAtomicTapRenderState;

WavesAtomicTapRenderState *WavesAtomicTapRenderStateCreate(
    float volume,
    float volumeBoost,
    uint32_t isMuted,
    uint32_t isActive);
void WavesAtomicTapRenderStateDestroy(WavesAtomicTapRenderState *state);
void WavesAtomicTapRenderStateLoadControls(
    const WavesAtomicTapRenderState *state,
    float *volume,
    float *volumeBoost,
    uint32_t *isMuted,
    uint32_t *isActive);
void WavesAtomicTapRenderStateStoreControls(
    WavesAtomicTapRenderState *state,
    float volume,
    float volumeBoost,
    uint32_t isMuted);
/// Raises the held meter levels to at least these values and stores the
/// analysis values as they are. Callback side.
void WavesAtomicTapRenderStateHoldLevels(
    WavesAtomicTapRenderState *state,
    float peakLevel,
    float rmsLevel,
    float sourcePeakLevel,
    float analysisRMS,
    float voiceBandEnergy);
/// Sets every level to silence, dropping any held peak. Callback side.
void WavesAtomicTapRenderStateClearLevels(WavesAtomicTapRenderState *state);
/// Returns the held meter levels and resets them, so each read covers exactly
/// the buffers rendered since the previous one.
void WavesAtomicTapRenderStateTakeLevels(
    WavesAtomicTapRenderState *state,
    float *peakLevel,
    float *rmsLevel,
    float *sourcePeakLevel);
void WavesAtomicTapRenderStateLoadAnalysis(
    const WavesAtomicTapRenderState *state,
    float *analysisRMS,
    float *voiceBandEnergy);
void WavesAtomicTapRenderStateMarkRenderTick(WavesAtomicTapRenderState *state);
uint64_t WavesAtomicTapRenderStateReadRenderTick(const WavesAtomicTapRenderState *state);
void WavesAtomicTapRenderStateSetInactive(WavesAtomicTapRenderState *state);
void WavesAtomicTapRenderStateFlagGeometryMismatch(WavesAtomicTapRenderState *state);
bool WavesAtomicTapRenderStateConsumeGeometryMismatch(WavesAtomicTapRenderState *state);

#endif

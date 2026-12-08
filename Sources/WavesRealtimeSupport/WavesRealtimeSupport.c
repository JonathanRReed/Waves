#include "WavesRealtimeSupport.h"

#include <stdatomic.h>
#include <stdlib.h>

struct WavesAtomicTapRenderState {
  _Atomic(float) volume;
  _Atomic(float) volumeBoost;
  _Atomic(uint32_t) isMuted;
  _Atomic(uint32_t) isActive;
  _Atomic(float) peakLevel;
  _Atomic(float) rmsLevel;
  _Atomic(float) sourcePeakLevel;
  _Atomic(float) analysisRMS;
  _Atomic(float) voiceBandEnergy;
  _Atomic(uint64_t) renderTick;
  _Atomic(bool) geometryMismatch;
};

WavesAtomicTapRenderState *WavesAtomicTapRenderStateCreate(
    float volume, float volumeBoost, uint32_t isMuted, uint32_t isActive) {
  WavesAtomicTapRenderState *state = malloc(sizeof(*state));
  if (state == NULL) return NULL;
  atomic_init(&state->volume, volume);
  atomic_init(&state->volumeBoost, volumeBoost);
  atomic_init(&state->isMuted, isMuted);
  atomic_init(&state->isActive, isActive);
  atomic_init(&state->peakLevel, 0);
  atomic_init(&state->rmsLevel, 0);
  atomic_init(&state->sourcePeakLevel, 0);
  atomic_init(&state->analysisRMS, 0);
  atomic_init(&state->voiceBandEnergy, 0);
  atomic_init(&state->renderTick, 0);
  atomic_init(&state->geometryMismatch, false);
  return state;
}

void WavesAtomicTapRenderStateDestroy(WavesAtomicTapRenderState *state) { free(state); }

void WavesAtomicTapRenderStateLoadControls(
    const WavesAtomicTapRenderState *state, float *volume, float *volumeBoost,
    uint32_t *isMuted, uint32_t *isActive) {
  *volume = atomic_load_explicit(&state->volume, memory_order_acquire);
  *volumeBoost = atomic_load_explicit(&state->volumeBoost, memory_order_acquire);
  *isMuted = atomic_load_explicit(&state->isMuted, memory_order_acquire);
  *isActive = atomic_load_explicit(&state->isActive, memory_order_acquire);
}

void WavesAtomicTapRenderStateStoreControls(
    WavesAtomicTapRenderState *state, float volume, float volumeBoost,
    uint32_t isMuted) {
  atomic_store_explicit(&state->volume, volume, memory_order_release);
  atomic_store_explicit(&state->volumeBoost, volumeBoost, memory_order_release);
  atomic_store_explicit(&state->isMuted, isMuted, memory_order_release);
}

// Lock-free: the only other party is a reader swapping in zero, so the loop
// retries at most once per read.
static void hold_max(_Atomic(float) *slot, float value) {
  float current = atomic_load_explicit(slot, memory_order_relaxed);
  while (value > current &&
         !atomic_compare_exchange_weak_explicit(
             slot, &current, value, memory_order_release, memory_order_relaxed)) {
  }
}

void WavesAtomicTapRenderStateHoldLevels(
    WavesAtomicTapRenderState *state, float peakLevel, float rmsLevel,
    float sourcePeakLevel, float analysisRMS, float voiceBandEnergy) {
  hold_max(&state->peakLevel, peakLevel);
  hold_max(&state->rmsLevel, rmsLevel);
  hold_max(&state->sourcePeakLevel, sourcePeakLevel);
  atomic_store_explicit(&state->analysisRMS, analysisRMS, memory_order_release);
  atomic_store_explicit(&state->voiceBandEnergy, voiceBandEnergy, memory_order_release);
}

void WavesAtomicTapRenderStateClearLevels(WavesAtomicTapRenderState *state) {
  atomic_store_explicit(&state->peakLevel, 0, memory_order_release);
  atomic_store_explicit(&state->rmsLevel, 0, memory_order_release);
  atomic_store_explicit(&state->sourcePeakLevel, 0, memory_order_release);
  atomic_store_explicit(&state->analysisRMS, 0, memory_order_release);
  atomic_store_explicit(&state->voiceBandEnergy, 0, memory_order_release);
}

void WavesAtomicTapRenderStateTakeLevels(
    WavesAtomicTapRenderState *state, float *peakLevel, float *rmsLevel,
    float *sourcePeakLevel) {
  *peakLevel = atomic_exchange_explicit(&state->peakLevel, 0, memory_order_acq_rel);
  *rmsLevel = atomic_exchange_explicit(&state->rmsLevel, 0, memory_order_acq_rel);
  *sourcePeakLevel = atomic_exchange_explicit(&state->sourcePeakLevel, 0, memory_order_acq_rel);
}

void WavesAtomicTapRenderStateLoadAnalysis(
    const WavesAtomicTapRenderState *state, float *analysisRMS, float *voiceBandEnergy) {
  *analysisRMS = atomic_load_explicit(&state->analysisRMS, memory_order_acquire);
  *voiceBandEnergy = atomic_load_explicit(&state->voiceBandEnergy, memory_order_acquire);
}

void WavesAtomicTapRenderStateMarkRenderTick(WavesAtomicTapRenderState *state) {
  atomic_fetch_add_explicit(&state->renderTick, 1, memory_order_relaxed);
}

uint64_t WavesAtomicTapRenderStateReadRenderTick(const WavesAtomicTapRenderState *state) {
  return atomic_load_explicit(&state->renderTick, memory_order_acquire);
}

void WavesAtomicTapRenderStateSetInactive(WavesAtomicTapRenderState *state) {
  atomic_store_explicit(&state->isActive, 0, memory_order_release);
}

void WavesAtomicTapRenderStateFlagGeometryMismatch(WavesAtomicTapRenderState *state) {
  atomic_store_explicit(&state->geometryMismatch, true, memory_order_release);
}

bool WavesAtomicTapRenderStateConsumeGeometryMismatch(WavesAtomicTapRenderState *state) {
  return atomic_exchange_explicit(&state->geometryMismatch, false, memory_order_acq_rel);
}

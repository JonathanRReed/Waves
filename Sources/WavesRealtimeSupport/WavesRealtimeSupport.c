#include "WavesRealtimeSupport.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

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

struct WavesOutputChannelMap {
  uint32_t tapChannelCount;
  uint32_t outputStreamCount;
  uint32_t frameCapacity;
  uint32_t frameCount;
  uint32_t *outputChannelsPerStream;
  // Per tap channel: the output stream and channel within it, and the gain.
  uint32_t *destinationStream;
  uint32_t *destinationChannel;
  float *destinationGain;
  float *samples;
  AudioBufferList tapBuffers;
};

WavesOutputChannelMap *WavesOutputChannelMapCreate(
    uint32_t tapChannelCount, const uint32_t *outputChannelsPerStream,
    uint32_t outputStreamCount, const uint32_t *destinationChannels,
    uint32_t frameCapacity) {
  if (tapChannelCount == 0 || outputStreamCount == 0 || frameCapacity == 0) return NULL;
  uint32_t totalOutputChannels = 0;
  for (uint32_t stream = 0; stream < outputStreamCount; stream++) {
    if (outputChannelsPerStream[stream] == 0) return NULL;
    totalOutputChannels += outputChannelsPerStream[stream];
  }
  for (uint32_t channel = 0; channel < tapChannelCount; channel++) {
    if (destinationChannels[channel] >= totalOutputChannels) return NULL;
  }

  WavesOutputChannelMap *map = calloc(1, sizeof(*map));
  if (map == NULL) return NULL;
  map->tapChannelCount = tapChannelCount;
  map->outputStreamCount = outputStreamCount;
  map->frameCapacity = frameCapacity;
  map->outputChannelsPerStream = calloc(outputStreamCount, sizeof(uint32_t));
  map->destinationStream = calloc(tapChannelCount, sizeof(uint32_t));
  map->destinationChannel = calloc(tapChannelCount, sizeof(uint32_t));
  map->destinationGain = calloc(tapChannelCount, sizeof(float));
  map->samples = calloc((size_t)frameCapacity * tapChannelCount, sizeof(float));
  if (map->outputChannelsPerStream == NULL || map->destinationStream == NULL ||
      map->destinationChannel == NULL || map->destinationGain == NULL || map->samples == NULL) {
    WavesOutputChannelMapDestroy(map);
    return NULL;
  }
  memcpy(map->outputChannelsPerStream, outputChannelsPerStream, outputStreamCount * sizeof(uint32_t));

  for (uint32_t channel = 0; channel < tapChannelCount; channel++) {
    uint32_t sharing = 0;
    for (uint32_t other = 0; other < tapChannelCount; other++) {
      if (destinationChannels[other] == destinationChannels[channel]) sharing++;
    }
    map->destinationGain[channel] = 1.0f / (float)sharing;
    uint32_t remaining = destinationChannels[channel];
    uint32_t stream = 0;
    while (remaining >= outputChannelsPerStream[stream]) {
      remaining -= outputChannelsPerStream[stream];
      stream++;
    }
    map->destinationStream[channel] = stream;
    map->destinationChannel[channel] = remaining;
  }

  map->tapBuffers.mNumberBuffers = 1;
  map->tapBuffers.mBuffers[0].mNumberChannels = tapChannelCount;
  map->tapBuffers.mBuffers[0].mData = map->samples;
  return map;
}

void WavesOutputChannelMapDestroy(WavesOutputChannelMap *map) {
  if (map == NULL) return;
  free(map->outputChannelsPerStream);
  free(map->destinationStream);
  free(map->destinationChannel);
  free(map->destinationGain);
  free(map->samples);
  free(map);
}

AudioBufferList *WavesOutputChannelMapPrepare(WavesOutputChannelMap *map, const AudioBufferList *output) {
  if (output == NULL || output->mNumberBuffers != map->outputStreamCount) return NULL;
  uint32_t frameCount = 0;
  for (uint32_t stream = 0; stream < map->outputStreamCount; stream++) {
    const AudioBuffer *buffer = &output->mBuffers[stream];
    uint32_t channels = map->outputChannelsPerStream[stream];
    uint32_t frameBytes = channels * (uint32_t)sizeof(float);
    if (buffer->mNumberChannels != channels || buffer->mData == NULL ||
        buffer->mDataByteSize % frameBytes != 0) {
      return NULL;
    }
    uint32_t frames = buffer->mDataByteSize / frameBytes;
    if (stream == 0) {
      frameCount = frames;
    } else if (frames != frameCount) {
      return NULL;
    }
  }
  if (frameCount > map->frameCapacity) return NULL;
  map->frameCount = frameCount;
  map->tapBuffers.mBuffers[0].mDataByteSize = frameCount * map->tapChannelCount * (uint32_t)sizeof(float);
  return &map->tapBuffers;
}

void WavesOutputChannelMapWrite(const WavesOutputChannelMap *map, AudioBufferList *output) {
  for (uint32_t stream = 0; stream < map->outputStreamCount; stream++) {
    memset(output->mBuffers[stream].mData, 0, output->mBuffers[stream].mDataByteSize);
  }
  const float *tap = map->samples;
  for (uint32_t channel = 0; channel < map->tapChannelCount; channel++) {
    uint32_t stride = map->outputChannelsPerStream[map->destinationStream[channel]];
    float *destination = (float *)output->mBuffers[map->destinationStream[channel]].mData
        + map->destinationChannel[channel];
    float gain = map->destinationGain[channel];
    for (uint32_t frame = 0; frame < map->frameCount; frame++) {
      destination[frame * stride] += gain * tap[frame * map->tapChannelCount + channel];
    }
  }
}

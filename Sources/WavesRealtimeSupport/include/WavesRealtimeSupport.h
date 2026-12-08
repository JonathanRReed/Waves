#ifndef WAVES_REALTIME_SUPPORT_H
#define WAVES_REALTIME_SUPPORT_H

#include <CoreAudio/CoreAudioTypes.h>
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

/// Carries a tap's interleaved Float32 channels to an output device whose
/// streams are laid out differently (a four-channel interface, a mono
/// speakerphone). The tap is rendered into the map's own buffer list, which
/// has the tap's layout, and then written into the device's buffers.
typedef struct WavesOutputChannelMap WavesOutputChannelMap;

/// Off the realtime thread. `destinationChannels` holds, for each tap
/// channel, the 0-based channel across all output streams that receives it;
/// tap channels that share a destination are averaged. NULL when the layout
/// cannot be mapped or memory is short.
WavesOutputChannelMap *WavesOutputChannelMapCreate(
    uint32_t tapChannelCount,
    const uint32_t *outputChannelsPerStream,
    uint32_t outputStreamCount,
    const uint32_t *destinationChannels,
    uint32_t frameCapacity);
void WavesOutputChannelMapDestroy(WavesOutputChannelMap *map);
/// Realtime. Sizes the map's buffer list to the frames `output` holds and
/// returns it, or NULL when `output` is not the layout the map was made for
/// or holds more frames than the map can.
AudioBufferList *WavesOutputChannelMapPrepare(WavesOutputChannelMap *map, const AudioBufferList *output);
/// Realtime, after `Prepare` succeeded for `output`: writes the rendered tap
/// channels into `output` and silences every other channel.
void WavesOutputChannelMapWrite(const WavesOutputChannelMap *map, AudioBufferList *output);

#endif

#ifndef MIXGLIDE_DSP_H
#define MIXGLIDE_DSP_H
#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>
typedef struct AMRenderState AMRenderState;
AMRenderState *AMCreate(float sampleRate, uint32_t inputOffset);
void AMDestroy(AMRenderState *state);
void AMFenceOutput(AMRenderState *state);
void AMSetGain(AMRenderState *state, float gain);
uint32_t AMInFlight(AMRenderState *state);
uint64_t AMCallbacks(AMRenderState *state);
uint64_t AMRenderedFrames(AMRenderState *state);
uint64_t AMNonzeroFrames(AMRenderState *state);
void AMSetMetering(AMRenderState *state, bool enabled);
void AMSetSpectrum(AMRenderState *state, bool enabled);
bool AMReadSpectrum(AMRenderState *state, float *left, float *right, uint32_t count);
float AMTakeInputPeak(AMRenderState *state);
OSStatus AMIOProc(AudioDeviceID device, const AudioTimeStamp *now, const AudioBufferList *input,
 const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *context);
OSStatus AMRegister(AudioDeviceID device, AMRenderState *state, AudioDeviceIOProcID *proc);
OSStatus AMRegisterMonitor(AudioDeviceID device, AMRenderState *state, AudioDeviceIOProcID *proc);
OSStatus AMEnableTapInputOnly(AudioDeviceID device, AudioDeviceIOProcID proc, uint32_t tapStreamIndex);
bool AMIsolationFailed(AMRenderState *state);
bool AMVerifyTapInputOnly(AudioDeviceID device, AudioDeviceIOProcID proc, uint32_t tapStreamIndex);
void AMRequireDisabledMonoInput(AMRenderState *state, bool planar);
int AMSelfTest(void);
#endif

#include "AudioDSP.h"
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stddef.h>
#include <stdio.h>
// One HAL producer and one control-side consumer. Keep the newest samples
// even if the UI stalls. A stereo pair is published in a single atomic word.
typedef struct {
 uint32_t mask;
 _Atomic(uint64_t) written, reserved;
 _Atomic(uint64_t) frames[];
} AMSpectrumRing;

static uint32_t spectrumCapacity(float rate) {
 // Budget 110 ms for the analysis window and jitter at 30 Hz. Round up
 // to a power of two so wrapping needs only a mask in the realtime callback.
 uint32_t capacity = 8192;
 double needed = fmin(384000, fmax(0, rate)) * 0.110;
 while (capacity < needed) capacity *= 2;
 return capacity;
}

struct AMRenderState {
 AMSpectrumRing *ring;
 _Atomic(bool) spectrumEnabled, spectrumWriting;
 uint64_t lastRead;
 uint32_t capacity;
 _Atomic(float) target;
 _Atomic(bool) fenced, isolationFailed;
 _Atomic(uint32_t) inFlight;
 _Atomic(uint64_t) callbacks;
 _Atomic(uint64_t) nonzeroFrames;
 _Atomic(uint64_t) renderedFrames;
 _Atomic(bool) metering;
 _Atomic(float) inputPeak;
 float current, step;
 uint32_t inputOffset;
 bool requireDisabledMono, planarTap;
};
AMRenderState *AMCreate(float rate, uint32_t offset) {
 AMRenderState *s = calloc(1, sizeof(*s));
 if (!s) return NULL;
 atomic_init(&s->target, 0); atomic_init(&s->fenced, false); atomic_init(&s->inFlight, 0); atomic_init(&s->callbacks, 0); atomic_init(&s->nonzeroFrames, 0); atomic_init(&s->renderedFrames, 0);
 s->capacity = spectrumCapacity(rate);
 atomic_init(&s->isolationFailed, false);
 atomic_init(&s->spectrumEnabled, false);
 atomic_init(&s->spectrumWriting, false);
 atomic_init(&s->metering, false); atomic_init(&s->inputPeak, -1);
 if (!atomic_is_lock_free(&s->target) || !atomic_is_lock_free(&s->fenced) || !atomic_is_lock_free(&s->isolationFailed) || !atomic_is_lock_free(&s->inFlight) || !atomic_is_lock_free(&s->callbacks) || !atomic_is_lock_free(&s->nonzeroFrames) || !atomic_is_lock_free(&s->renderedFrames) || !atomic_is_lock_free(&s->metering) || !atomic_is_lock_free(&s->inputPeak)) { free(s); return NULL; }
 s->step = 1.0f / fmaxf(rate * 0.01f, 1); s->inputOffset = offset; return s;
}
void AMDestroy(AMRenderState *s) { if (s) free(s->ring); free(s); }
void AMFenceOutput(AMRenderState *s) { atomic_store_explicit(&s->fenced,true,memory_order_release); }
void AMSetGain(AMRenderState *s, float g) { atomic_store_explicit(&s->target, fmaxf(0,fminf(1,g)), memory_order_relaxed); }
uint32_t AMInFlight(AMRenderState *s) { return atomic_load_explicit(&s->inFlight,memory_order_acquire); }
uint64_t AMCallbacks(AMRenderState *s) { return atomic_load_explicit(&s->callbacks,memory_order_relaxed); }
uint64_t AMRenderedFrames(AMRenderState *s) { return atomic_load_explicit(&s->renderedFrames,memory_order_relaxed); }
uint64_t AMNonzeroFrames(AMRenderState *s) { return atomic_load_explicit(&s->nonzeroFrames,memory_order_relaxed); }
void AMSetSpectrum(AMRenderState *s, bool enabled) {
 // Only the control actor allocates or releases storage. If the callback
 // is already copying on disable, defer release until the next poll or destroy.
 if (!enabled && !s->ring) return;
 if (enabled && atomic_load(&s->spectrumEnabled)) return;
 atomic_store(&s->spectrumEnabled, false);
 if (atomic_load(&s->spectrumWriting)) return;
 free(s->ring);
 s->ring = NULL;
 if (!enabled) return;
 s->ring = calloc(1, sizeof(*s->ring) + s->capacity * sizeof(s->ring->frames[0]));
 if (!s->ring) return;
 atomic_init(&s->ring->written, 0);
 atomic_init(&s->ring->reserved, 0);
 s->ring->mask = s->capacity - 1;
 for (uint32_t i = 0; i < s->capacity; ++i) atomic_init(&s->ring->frames[i], 0);
 s->lastRead = 0;
 atomic_store(&s->spectrumEnabled, true);
}

static void captureSpectrum(AMRenderState *s, const float *left, const float *right,
                            uint32_t ls, uint32_t rs, uint32_t frames) {
 if (!atomic_load_explicit(&s->spectrumEnabled, memory_order_relaxed)) return;
 // Sequentially consistent recheck pairs with disable before touching the ring.
 atomic_store(&s->spectrumWriting, true);
 if (!atomic_load(&s->spectrumEnabled)) {
  atomic_store(&s->spectrumWriting, false);
  return;
 }
 AMSpectrumRing *ring = s->ring;
 uint64_t start = atomic_load_explicit(&ring->written, memory_order_relaxed);
 atomic_store_explicit(&ring->reserved, start + frames, memory_order_relaxed);
 uint32_t first = frames > s->capacity ? frames - s->capacity : 0;
 for (uint32_t i = first; i < frames; ++i) {
  float pair[2] = {left[i * ls], right[i * rs]};
  uint64_t bits;
  memcpy(&bits, pair, sizeof(bits));
  atomic_store_explicit(&ring->frames[(start + i) & ring->mask], bits, memory_order_release);
 }
 atomic_store_explicit(&ring->written, start + frames, memory_order_release);
 atomic_store(&s->spectrumWriting, false);
}

bool AMReadSpectrum(AMRenderState *s, float *left, float *right, uint32_t count) {
 if (!left || !right || !count || count > s->capacity || !atomic_load(&s->spectrumEnabled)) return false;
 AMSpectrumRing *ring = s->ring;
 uint64_t end = atomic_load_explicit(&ring->written, memory_order_acquire);
 if (end == s->lastRead || end < count) return false;
 for (uint32_t i = 0; i < count; ++i) {
  uint64_t bits = atomic_load_explicit(&ring->frames[(end - count + i) & ring->mask], memory_order_acquire);
  float pair[2];
  memcpy(pair, &bits, sizeof(bits));
  left[i] = pair[0];
  right[i] = pair[1];
 }
 // If any slot came from a later lap, its acquire also observes the writer's
 // reservation. Discard that window without ever delaying the producer.
 if (atomic_load_explicit(&ring->reserved, memory_order_relaxed) - end > s->capacity - count) return false;
 s->lastRead = end;
 return true;
}
void AMSetMetering(AMRenderState *s, bool enabled) {
 atomic_store_explicit(&s->metering, enabled, memory_order_relaxed);
 if (!enabled) { AMSetSpectrum(s, false); (void)AMTakeInputPeak(s); }
}
float AMTakeInputPeak(AMRenderState *s) {
 return atomic_exchange_explicit(&s->inputPeak, -1, memory_order_relaxed);
}
static void AMAccumulatePeak(AMRenderState *s, float peak) {
 float previous = atomic_load_explicit(&s->inputPeak, memory_order_relaxed);
 while (peak > previous && !atomic_compare_exchange_weak_explicit(&s->inputPeak, &previous, peak,
                                                                  memory_order_relaxed, memory_order_relaxed)) {}
}
// Channel lookup is bounded by the device's AudioBufferList. No allocations, locks, logging or ARC.
static float *channel(const AudioBufferList *list, uint32_t ch, uint32_t *stride, uint32_t *frames) {
 if (!list) return NULL;
 for (uint32_t b=0;b<list->mNumberBuffers;b++) {
  const AudioBuffer *v=&list->mBuffers[b];
  if (ch < v->mNumberChannels) {
   *stride=v->mNumberChannels; *frames= v->mNumberChannels ? v->mDataByteSize/(sizeof(float)*v->mNumberChannels):0;
   return v->mData ? ((float*)v->mData)+ch : NULL;
  }
  ch-=v->mNumberChannels;
 }
 return NULL;
}
// Configured before registration. HAL leaves disabled streams in the
// buffer list with NULL mData. Never read even one sample on a mismatch.
void AMRequireDisabledMonoInput(AMRenderState *s, bool planar) {
 s->requireDisabledMono = true;
 s->planarTap = planar;
}
bool AMIsolationFailed(AMRenderState *s) {
 return atomic_load_explicit(&s->isolationFailed,memory_order_acquire);
}
static bool isolatedTap(const AMRenderState *s, const AudioBufferList *in) {
 const UInt32 tapBuffers = s->planarTap ? 2 : 1;
 if (!in || in->mNumberBuffers != tapBuffers + 1 || s->inputOffset > 1) return false;
 const AudioBuffer *mic = &in->mBuffers[s->inputOffset ? 0 : tapBuffers];
 if (mic->mData || mic->mNumberChannels != 1) return false;
 for (UInt32 i=0; i<tapBuffers; ++i) {
  const AudioBuffer *tap = &in->mBuffers[s->inputOffset+i];
  if (tap->mNumberChannels != 2/tapBuffers || !tap->mData) return false;
 }
 return true;
}
OSStatus AMIOProc(AudioDeviceID d,const AudioTimeStamp *n,const AudioBufferList *in,const AudioTimeStamp *it,AudioBufferList *out,const AudioTimeStamp *ot,void *ctx) {
 AMRenderState *s=ctx;
 if (!s || !out) return noErr;
 atomic_fetch_add_explicit(&s->inFlight,1,memory_order_acquire);
 for(uint32_t b=0;b<out->mNumberBuffers;b++) if(out->mBuffers[b].mData) memset(out->mBuffers[b].mData,0,out->mBuffers[b].mDataByteSize);
 if(atomic_load_explicit(&s->fenced,memory_order_acquire)) {
  atomic_fetch_sub_explicit(&s->inFlight,1,memory_order_release);
  return noErr;
 }
 if (s->requireDisabledMono && !isolatedTap(s,in)) {
  AMFenceOutput(s);
  atomic_store_explicit(&s->isolationFailed,true,memory_order_release);
  atomic_fetch_sub_explicit(&s->inFlight,1,memory_order_release);
  return noErr;
 }
 uint32_t inputChannels=0,outputChannels=0;
 if(in) for(uint32_t b=0;b<in->mNumberBuffers;b++) inputChannels+=in->mBuffers[b].mNumberChannels;
 for(uint32_t b=0;b<out->mNumberBuffers;b++) outputChannels+=out->mBuffers[b].mNumberChannels;
 const int layoutValid=inputChannels==(s->requireDisabledMono ? 3 : s->inputOffset+2) && outputChannels==2;
 uint32_t is[2]={0},os[2]={0},nf[2]={0},of[2]={0};
 float *ip[2],*op[2];
 for(uint32_t c=0;c<2;c++) { ip[c]=channel(in,s->inputOffset+c,&is[c],&nf[c]); op[c]=channel(out,c,&os[c],&of[c]); }
 uint32_t frames = fminf(fminf(nf[0],nf[1]),fminf(of[0],of[1]));
 float target=atomic_load_explicit(&s->target,memory_order_relaxed); uint64_t nonzero=0;
 const bool metering=atomic_load_explicit(&s->metering,memory_order_relaxed);
 float peak=0;
 if(layoutValid&&ip[0]&&ip[1]&&op[0]&&op[1]) for(uint32_t f=0;f<frames;f++) {
  float delta=target-s->current; s->current += fmaxf(-s->step,fminf(s->step,delta));
  float l=ip[0][f*is[0]],r=ip[1][f*is[1]];
  if (s->current > 0) { op[0][f*os[0]]=l*s->current; op[1][f*os[1]]=r*s->current; }
  float left=fabsf(l),right=fabsf(r);
  if(left>0.000001f || right>0.000001f) nonzero++;
  if(metering) {
   if(left>peak) peak=left;
   if(right>peak) peak=right;
  }
 }
 if(metering && layoutValid && ip[0] && ip[1] && op[0] && op[1] && frames>0) {
  AMAccumulatePeak(s,peak);
  captureSpectrum(s,ip[0],ip[1],is[0],is[1],frames);
 }
 if(layoutValid&&ip[0]&&ip[1]&&op[0]&&op[1]) atomic_fetch_add_explicit(&s->renderedFrames,frames,memory_order_relaxed);
 atomic_fetch_add_explicit(&s->callbacks,1,memory_order_relaxed);
 atomic_fetch_add_explicit(&s->nonzeroFrames,nonzero,memory_order_relaxed);
 atomic_fetch_sub_explicit(&s->inFlight,1,memory_order_release);
 return noErr;
}
OSStatus AMRegister(AudioDeviceID d, AMRenderState *s, AudioDeviceIOProcID *proc) { return AudioDeviceCreateIOProcID(d, AMIOProc, s, proc); }
static OSStatus AMMonitorIOProc(AudioDeviceID d, const AudioTimeStamp *n, const AudioBufferList *in,
                                const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
 AMRenderState *s=ctx;
 atomic_fetch_add_explicit(&s->inFlight,1,memory_order_acquire);
 if (!atomic_load_explicit(&s->fenced,memory_order_acquire) && in) {
  uint32_t channels=0;
  for (uint32_t b=0;b<in->mNumberBuffers;b++) channels+=in->mBuffers[b].mNumberChannels;
  uint32_t leftStride=0,rightStride=0,leftFrames=0,rightFrames=0;
  const float *left=channel(in,0,&leftStride,&leftFrames),*right=channel(in,1,&rightStride,&rightFrames);
  if (channels==2 && left && right && leftFrames>0 && leftFrames==rightFrames) {
   float peak=0;
   for (uint32_t frame=0;frame<leftFrames;frame++) {
    float l=fabsf(left[frame*leftStride]),r=fabsf(right[frame*rightStride]);
    if (l>peak) peak=l;
    if (r>peak) peak=r;
   }
   AMAccumulatePeak(s,peak);
   captureSpectrum(s,left,right,leftStride,rightStride,leftFrames);
  }
 }
 atomic_fetch_sub_explicit(&s->inFlight,1,memory_order_release);
 return noErr;
}
OSStatus AMRegisterMonitor(AudioDeviceID d, AMRenderState *s, AudioDeviceIOProcID *proc) {
 return AudioDeviceCreateIOProcID(d, AMMonitorIOProc, s, proc);
}
OSStatus AMEnableTapInputOnly(AudioDeviceID d, AudioDeviceIOProcID proc, uint32_t tapStreamIndex) {
 AudioObjectPropertyAddress a={kAudioDevicePropertyStreams,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
 UInt32 bytes=0; OSStatus e=AudioObjectGetPropertyDataSize(d,&a,0,NULL,&bytes); if(e) return e;
 UInt32 count=bytes/sizeof(AudioStreamID); if(!count || tapStreamIndex>=count) return kAudioHardwareBadDeviceError;
 size_t size=offsetof(AudioHardwareIOProcStreamUsage,mStreamIsOn)+count*sizeof(UInt32);
 AudioHardwareIOProcStreamUsage *u=calloc(1,size); if(!u) return kAudioHardwareUnspecifiedError;
 u->mIOProc=(void*)proc; u->mNumberStreams=count; u->mStreamIsOn[tapStreamIndex]=1;
 a.mSelector=kAudioDevicePropertyIOProcStreamUsage;
 e=AudioObjectSetPropertyData(d,&a,0,NULL,(UInt32)size,u); free(u); return e;
}
bool AMVerifyTapInputOnly(AudioDeviceID d, AudioDeviceIOProcID proc, uint32_t index) {
 if (!proc || index > 1) return false;
 AudioObjectPropertyAddress a={kAudioDevicePropertyIOProcStreamUsage,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
 UInt32 size=offsetof(AudioHardwareIOProcStreamUsage,mStreamIsOn)+2*sizeof(UInt32);
 AudioHardwareIOProcStreamUsage *u=calloc(1,size);
 if (!u) return false;
 u->mIOProc=(void*)proc;
 u->mNumberStreams=2;
 UInt32 actual=size;
 OSStatus status=AudioObjectGetPropertyData(d,&a,0,NULL,&actual,u);
 bool valid=status==noErr && actual==size && u->mNumberStreams==2 &&
            u->mStreamIsOn[index]==1 && u->mStreamIsOn[1-index]==0;
 free(u);
 return valid;
}
int AMSelfTest(void) {
 float in[2048],out[2048]; for(int i=0;i<2048;i++) in[i]=1;
 AudioBufferList a={.mNumberBuffers=1,.mBuffers={{2,sizeof(in),in}}};
 AudioBufferList b={.mNumberBuffers=1,.mBuffers={{2,sizeof(out),out}}};
 AMRenderState *s=AMCreate(48000,0); if(!s) return 1;
 AMSetGain(s,0.5); AMIOProc(0,NULL,&a,NULL,&b,NULL,s);
 if(fabsf(out[2047]-0.5f)>0.00001 || !(out[0]>0&&out[0]<0.01)) return 2;
 AMSetGain(s,0); AMIOProc(0,NULL,&a,NULL,&b,NULL,s);
 if(fabsf(out[2047])>0.00001 || AMCallbacks(s)!=2 || AMNonzeroFrames(s)!=2048) return 3;
 AMDestroy(s);
 // Two independent render states. This verifies DSP isolation, not Core Audio process isolation.
 AMRenderState *x=AMCreate(48000,0), *y=AMCreate(48000,0); if(!x||!y) return 4;
 AMSetGain(x,0.25f); AMSetGain(y,0.75f);
 AMIOProc(0,NULL,&a,NULL,&b,NULL,x); if(fabsf(out[2047]-0.25f)>0.00001f) return 5;
 AMIOProc(0,NULL,&a,NULL,&b,NULL,y); if(fabsf(out[2047]-0.75f)>0.00001f) return 6;
 AMDestroy(x); AMDestroy(y);
 // Planar stereo, plus a physical-input prefix that must not be copied to output.
 float physical[1024],left[1024],right[1024],ol[1024],orr[1024];
 for(int i=0;i<1024;i++) { physical[i]=99; left[i]=0.5f; right[i]=-0.5f; }
 struct { UInt32 count; AudioBuffer buffers[3]; } pi={3,{{1,sizeof(physical),physical},{1,sizeof(left),left},{1,sizeof(right),right}}};
 struct { UInt32 count; AudioBuffer buffers[2]; } po={2,{{1,sizeof(ol),ol},{1,sizeof(orr),orr}}};
 s=AMCreate(48000,1); AMSetGain(s,1); AMIOProc(0,NULL,(AudioBufferList*)&pi,NULL,(AudioBufferList*)&po,NULL,s);
 if(fabsf(ol[1023]-0.5f)>0.00001f || fabsf(orr[1023]+0.5f)>0.00001f) return 7;
 for(int i=1;i<480;i++) if(fabsf(ol[i]-ol[i-1])>0.0011f) return 8;
 pi.buffers[1].mData=NULL; AMIOProc(0,NULL,(AudioBufferList*)&pi,NULL,(AudioBufferList*)&po,NULL,s);
 for(int i=0;i<1024;i++) if(ol[i]!=0 || orr[i]!=0) return 9;
 AMDestroy(s);

 // A duplex route must see the disabled mono slot, even if the tap
 // is first. Unexpected hardware samples permanently fence this renderer.
 for(int first=0;first<=1;first++) {
  struct { UInt32 count; AudioBuffer buffers[2]; } duplex={.count=2};
  duplex.buffers[first]=(AudioBuffer){2,sizeof(in),in};
  duplex.buffers[1-first]=(AudioBuffer){1,sizeof(physical),NULL};
  s=AMCreate(48000,first); if(!s) return 20;
  AMRequireDisabledMonoInput(s,false); AMSetGain(s,1); AMSetMetering(s,true);
  AMIOProc(0,NULL,(AudioBufferList*)&duplex,NULL,&b,NULL,s);
  if(AMRenderedFrames(s)!=1024 || out[2047]!=1 || AMTakeInputPeak(s)!=1) return 21;
  duplex.buffers[1-first].mData=physical;
  AMIOProc(0,NULL,(AudioBufferList*)&duplex,NULL,&b,NULL,s);
  if(!AMIsolationFailed(s) || AMRenderedFrames(s)!=1024 || AMTakeInputPeak(s)!=-1) return 22;
  for(int i=0;i<2048;i++) if(out[i]!=0) return 23;
  duplex.buffers[1-first].mData=NULL;
  AMIOProc(0,NULL,(AudioBufferList*)&duplex,NULL,&b,NULL,s);
  if(AMRenderedFrames(s)!=1024 || AMInFlight(s)!=0) return 24;
  AMDestroy(s);
 }
 pi.buffers[0].mData=NULL; pi.buffers[1].mData=left;
 s=AMCreate(48000,1); if(!s) return 25;
 AMRequireDisabledMonoInput(s,true); AMSetGain(s,1);
 AMIOProc(0,NULL,(AudioBufferList*)&pi,NULL,&b,NULL,s);
 if(AMRenderedFrames(s)!=1024 || out[2047]!=-0.5f) return 26;
 AMIOProc(0,NULL,&a,NULL,&b,NULL,s);
 if(AMRenderedFrames(s)!=1024 || out[2047]!=0) return 27;
 AMDestroy(s);
 puts("DSP PASS: duplex disabled mono slot, reversed order, planar tap, missing or active hardware input fenced");

 float signal[] = {0, -0.75f, 0, 0};
 float silence[] = {0, 0, 0, 0};
 float muted[] = {1, 1, 1, 1};
 AudioBufferList source = {.mNumberBuffers=1,.mBuffers={{2,sizeof(signal),signal}}};
 AudioBufferList quiet = {.mNumberBuffers=1,.mBuffers={{2,sizeof(silence),silence}}};
 AudioBufferList playback = {.mNumberBuffers=1,.mBuffers={{2,sizeof(muted),muted}}};
 s = AMCreate(48000,0); if(!s) return 10;
 AMIOProc(0,NULL,&source,NULL,&playback,NULL,s);
 if(AMTakeInputPeak(s)!=-1) return 11;
 AMSetMetering(s,true);
 AMIOProc(0,NULL,&source,NULL,&playback,NULL,s);
 AMIOProc(0,NULL,&quiet,NULL,&playback,NULL,s);
 if(muted[1]!=0 || AMTakeInputPeak(s)!=0.75f || AMTakeInputPeak(s)!=-1) return 12;
 AMMonitorIOProc(0,NULL,&quiet,NULL,NULL,NULL,s);
 if(AMTakeInputPeak(s)!=0) return 13;
 AMMonitorIOProc(0,NULL,&source,NULL,NULL,NULL,s);
 if(AMTakeInputPeak(s)!=0.75f) return 14;
 float l[2],r[2];
 AMSetSpectrum(s,true);
 AMMonitorIOProc(0,NULL,&source,NULL,NULL,NULL,s);
 if(!AMReadSpectrum(s,l,r,2) || l[0]!=0 || r[0]!=-0.75f || AMReadSpectrum(s,l,r,2)) return 16;
 AMSetSpectrum(s,false);
 (void)AMTakeInputPeak(s);
 AMFenceOutput(s);
 AMMonitorIOProc(0,NULL,&source,NULL,NULL,NULL,s);
 if(AMTakeInputPeak(s)!=-1 || AMInFlight(s)!=0) return 15;
 AMDestroy(s);
 puts("DSP PASS: stereo gain, slew, mute, independent states, input layout, counters, and pre-gain metering");
 return 0;
}

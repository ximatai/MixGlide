// Exercise the production callback directly. No devices, taps or playback.
#include "../Sources/AudioDSP.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

static void exercise(unsigned rate) {
    const unsigned sizes[] = {32, 64, 127, 256, 512, 1024};
    const float gains[] = {0.25f, 0, 1, 0.01f, 0.7f, 0};
    AMRenderState *a = AMCreate(rate, 0), *b = AMCreate(rate, 0);
    assert(a && b);
    AMSetGain(b, 0.5f);
    AMSetMetering(a, true);
    AMSetSpectrum(a, true);
    float left[2048], right[2048];
    float ia[2048], ib[2048], oa[2048], ob[2048];
    unsigned frames = 0, callbacks = 0;
    float previous = 0;
    while (frames < rate * 60) {
        unsigned count = sizes[callbacks % 6];
        if (count > rate * 60 - frames) count = rate * 60 - frames;
        const unsigned bytes = 2 * count * sizeof(float);
        AudioBufferList inputA = {1, {{2, bytes, ia}}}, inputB = {1, {{2, bytes, ib}}};
        AudioBufferList outputA = {1, {{2, bytes, oa}}}, outputB = {1, {{2, bytes, ob}}};
        float target = gains[(callbacks / 9) % 6];
        AMSetGain(a, target);
        for (unsigned i = 0; i < count; ++i) {
            ia[2*i] = 1;
            ia[2*i+1] = -0.25f;
            ib[2*i] = (frames+i) % 2 ? 0.5f : -0.5f;
            ib[2*i+1] = 0;
        }
        assert(AMIOProc(0, NULL, &inputA, NULL, &outputA, NULL, a) == noErr);
        assert(AMIOProc(0, NULL, &inputB, NULL, &outputB, NULL, b) == noErr);
        assert(AMTakeInputPeak(a) == 1 && AMTakeInputPeak(b) == -1);
        for (unsigned i = 0; i < count; ++i) {
            float gain = oa[2*i];
            assert(isfinite(gain) && gain >= 0 && gain <= 1);
            assert(fabsf(gain - previous) <= 100.0f / rate + 1e-6f);
            assert(fabsf(gain - target) <= fabsf(previous - target) + 1e-6f);
            assert(oa[2*i+1] == -0.25f * gain);
            if (frames + i > rate / 100) assert(ob[2*i] == 0.5f * ib[2*i]);
            assert(ob[2*i+1] == 0);
            previous = gain;
        }
        if (callbacks % 6 == 5 && frames >= 2048) {
            assert(AMReadSpectrum(a, left, right, 2048));
            assert(!AMReadSpectrum(a, left, right, 2048));
            for (unsigned i = 0; i < 2048; ++i) assert(left[i] == 1 && right[i] == -0.25f);
        }
        if (callbacks % 9 == 8) assert(previous == target);
        frames += count;
        ++callbacks;
    }
    AMSetMetering(a, false);
    assert(!AMReadSpectrum(a, left, right, 2048));
    AMSetMetering(a, true);
    AMSetSpectrum(a, true);
    assert(!AMReadSpectrum(a, left, right, 2048));
    AMFenceOutput(a);
    AMSetGain(a, 1);
    AudioBufferList in = {1, {{2, sizeof ia, ia}}}, out = {1, {{2, sizeof oa, oa}}};
    for (unsigned i = 0; i < 2048; ++i) oa[i] = 1;
    assert(AMIOProc(0, NULL, &in, NULL, &out, NULL, a) == noErr);
    for (unsigned i = 0; i < 2048; ++i) assert(oa[i] == 0);
    assert(AMRenderedFrames(a) == frames && AMRenderedFrames(b) == frames);
    assert(AMCallbacks(a) == callbacks && AMCallbacks(b) == callbacks);
    assert(AMInFlight(a) == 0 && AMInFlight(b) == 0);
    AMDestroy(a);
    AMDestroy(b);
    printf("PASS: offline dual DSP %u Hz, %u frames per stream, %u callbacks per stream\n", rate, frames, callbacks);
}

static void latestWindow(unsigned rate, unsigned count) {
    AMRenderState *s = AMCreate(rate, 0);
    assert(s);
    AMSetMetering(s, true);
    AMSetSpectrum(s, true);
    float input[512], output[512], left[8192], right[8192];
    AudioBufferList in = {1, {{2, sizeof input, input}}}, out = {1, {{2, sizeof output, output}}};
    unsigned end = 0;
    for (unsigned poll = 0; poll < 20; ++poll) {
        // Poll at 30Hz, then simulate a blocked UI and several ring wraps.
        unsigned blocks = poll == 10 ? 512 : (rate + 7679) / 7680;
        for (unsigned b = 0; b < blocks; ++b) {
            for (unsigned i = 0; i < 256; ++i) {
                input[2*i] = (float)(end + i) / 1048576;
                input[2*i+1] = -input[2*i];
            }
            AMIOProc(0, NULL, &in, NULL, &out, NULL, s);
            end += 256;
        }
        assert(AMReadSpectrum(s, left, right, count) == (end >= count));
        if (end < count) continue;
        for (unsigned i = 0; i < count; ++i) {
            assert(left[i] == (float)(end - count + i) / 1048576 && right[i] == -left[i]);
        }
        assert(!AMReadSpectrum(s, left, right, count));
    }
    AMDestroy(s);
    printf("PASS: latest contiguous stereo window at %u Hz including stalled reader\n", rate);
}

int main(void) {
    latestWindow(44100, 2048);
    latestWindow(96000, 4096);
    latestWindow(192000, 8192);
    latestWindow(384000, 8192);
    exercise(44100);
    exercise(48000);
    exercise(96000);
    return 0;
}

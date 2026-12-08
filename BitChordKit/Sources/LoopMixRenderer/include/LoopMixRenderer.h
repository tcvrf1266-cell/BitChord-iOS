// BitChord: plain C face of the Automix loop mix renderer (loop_mix_renderer.cpp, kept as the
// Android build compiles it), the iOS counterpart of app/src/main/cpp/jni/loopmix_jni.cpp.
//
// C rather than C++ so Swift imports it as an ordinary Clang module, as AutomixAnalyzer's header
// is: nothing that depends on Automix has to turn on Swift/C++ interoperability.
//
// On iOS the mix is rendered ahead of time on a worker thread, not inside an audio callback, so
// every call here may allocate. A renderer is used from one thread at a time.
//
// Copyright (C) 2026 Kushagra Singh. GPL-3.0-or-later, with the rest of BitChord.

#ifndef BITCHORD_LOOP_MIX_RENDERER_H
#define BITCHORD_LOOP_MIX_RENDERER_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct bc_loopmix_renderer bc_loopmix_renderer;

/// The two decks.
enum { BC_LOOPMIX_OUT = 0, BC_LOOPMIX_IN = 1 };

/// What an envelope drives: the deck's gain (linear), its 250 Hz low shelf (dB), its high-pass (Hz).
enum { BC_LOOPMIX_GAIN = 0, BC_LOOPMIX_LOW_DB = 1, BC_LOOPMIX_HIGH_PASS_HZ = 2 };

/// A renderer at `sample_rate`, or NULL when it can't be made.
bc_loopmix_renderer *bc_loopmix_create(int32_t sample_rate);
void bc_loopmix_destroy(bc_loopmix_renderer *renderer);

/// Loads deck `index` (BC_LOOPMIX_OUT or BC_LOOPMIX_IN): `frames` planar samples per channel
/// starting at track second `region_start`, the loop in region samples, where it lets go
/// (unwrapped samples; 1e18 for never), and the beat knots (mix frames, unwrapped positions).
/// Every array is copied.
void bc_loopmix_set_deck(bc_loopmix_renderer *renderer, int32_t index,
                         const float *left, const float *right, int64_t frames,
                         double region_start, int64_t loop_start, int64_t loop_end, double release_at,
                         const double *knot_frames, const double *knot_positions, int32_t knots,
                         bool run_on, double stop_at, double preroll, float level);

/// One automation curve on deck `index`: `points` (time in mix seconds, value) pairs.
void bc_loopmix_set_envelope(bc_loopmix_renderer *renderer, int32_t index, int32_t kind,
                             const double *times, const float *values, int32_t points, bool exponential);

/// Once both decks are loaded, before the first render.
void bc_loopmix_prepare(bc_loopmix_renderer *renderer);

/// The earliest mix frame anything renders at (negative: before the outgoing loop starts).
int64_t bc_loopmix_first_frame(const bc_loopmix_renderer *renderer);

/// Renders `frames` interleaved stereo frames from mix frame `frame`. Frames must be asked for in order.
void bc_loopmix_render(bc_loopmix_renderer *renderer, int64_t frame, float *interleaved, int32_t frames);

/// Fades deck `index` out over 25 ms once it plays track second `track_seconds` past its loop's release.
void bc_loopmix_set_fade_out(bc_loopmix_renderer *renderer, int32_t index, double track_seconds);

#ifdef __cplusplus
}
#endif

#endif  // BITCHORD_LOOP_MIX_RENDERER_H

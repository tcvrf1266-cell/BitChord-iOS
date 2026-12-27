// BitChord: C bridge to the loop mix renderer; see include/LoopMixRenderer.h.
//
// Copyright (C) 2026 Kushagra Singh. GPL-3.0-or-later, with the rest of BitChord.
#include "LoopMixRenderer.h"

#include <algorithm>
#include <new>

#include "loop_mix_renderer.h"

using bitchord::loopmix::Deck;
using bitchord::loopmix::Envelope;
using bitchord::loopmix::Renderer;

struct bc_loopmix_renderer {
  explicit bc_loopmix_renderer(int sampleRate) : renderer(sampleRate) {}
  Renderer renderer;
};

namespace {

Deck* DeckOf(bc_loopmix_renderer* handle, int32_t index) {
  if (handle == nullptr || index < 0 || index > 1) return nullptr;
  return &handle->renderer.deck(index);
}

}  // namespace

extern "C" {

bc_loopmix_renderer* bc_loopmix_create(int32_t sample_rate) {
  if (sample_rate <= 0) return nullptr;
  return new (std::nothrow) bc_loopmix_renderer(sample_rate);
}

void bc_loopmix_destroy(bc_loopmix_renderer* renderer) { delete renderer; }

void bc_loopmix_set_deck(bc_loopmix_renderer* renderer, int32_t index,
                         const float* left, const float* right, int64_t frames,
                         double region_start, int64_t loop_start, int64_t loop_end, double release_at,
                         const double* knot_frames, const double* knot_positions, int32_t knots,
                         bool run_on, double stop_at, double preroll, float level) {
  Deck* deck = DeckOf(renderer, index);
  if (deck == nullptr || left == nullptr || right == nullptr || frames < 0) return;
  deck->left.assign(left, left + frames);
  deck->right.assign(right, right + frames);
  deck->regionStart = region_start;
  deck->loopStart = loop_start;
  deck->loopEnd = loop_end;
  deck->releaseAt = release_at;
  if (knot_frames == nullptr || knot_positions == nullptr || knots < 0) return;
  deck->knotTimes.assign(knot_frames, knot_frames + knots);
  deck->knotPositions.assign(knot_positions, knot_positions + knots);
  deck->runOn = run_on;
  deck->stopAt = stop_at;
  deck->preroll = preroll;
  deck->level = level;
}

void bc_loopmix_set_envelope(bc_loopmix_renderer* renderer, int32_t index, int32_t kind,
                             const double* times, const float* values, int32_t points, bool exponential) {
  Deck* deck = DeckOf(renderer, index);
  if (deck == nullptr || times == nullptr || values == nullptr || points < 0) return;
  Envelope* envelope = kind == BC_LOOPMIX_GAIN ? &deck->gain
                       : kind == BC_LOOPMIX_LOW_DB ? &deck->lowDb
                       : kind == BC_LOOPMIX_HIGH_PASS_HZ ? &deck->highPassHz
                       : nullptr;
  if (envelope == nullptr) return;
  envelope->times.assign(times, times + points);
  envelope->values.assign(values, values + points);
  envelope->exponential = exponential;
}

void bc_loopmix_prepare(bc_loopmix_renderer* renderer) {
  if (renderer != nullptr) renderer->renderer.prepare();
}

int64_t bc_loopmix_first_frame(const bc_loopmix_renderer* renderer) {
  return renderer != nullptr ? renderer->renderer.firstFrame() : 0;
}

void bc_loopmix_render(bc_loopmix_renderer* renderer, int64_t frame, float* interleaved, int32_t frames) {
  if (renderer == nullptr || interleaved == nullptr || frames <= 0) return;
  renderer->renderer.render(frame, interleaved, frames);
}

void bc_loopmix_set_fade_out(bc_loopmix_renderer* renderer, int32_t index, double track_seconds) {
  Deck* deck = DeckOf(renderer, index);
  if (deck == nullptr) return;
  deck->fadeOutAt.store(track_seconds < 0 ? -1.0
                                          : deck->releasedPositionOf(track_seconds, renderer->renderer.sampleRate()));
}

}  // extern "C"

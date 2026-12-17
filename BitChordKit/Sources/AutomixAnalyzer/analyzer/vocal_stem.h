/*
 * BitChord: the vocal stem from open-unmix's vocals target.
 *
 * Licensed under the GNU General Public License, version 3 or later, as the
 * rest of BitChord.
 */

// Turns the model's vocals magnitude into audio: the mixture's own complex
// STFT (the same framing as vocal_spectrogram.h, so frame f of the mask lines
// up with frame f of the spectrum) is scaled bin by bin by a soft mask in
// 0...1, and resynthesised by weighted overlap-add. With a mask of all ones it
// gives the input back to rounding; all zeros gives silence.
//
// Planar stereo at kVocalSpectrogramSampleRate in, the same out, the same
// length. O(n log n), allocates: a worker thread's job, never the audio
// thread's.

#pragma once

#include <cstddef>
#include <vector>

namespace bitchord::smart {

/**
 * `mask` is [channel][bin][frame] flattened with `mask_stride` frames per
 * (channel, bin) row (the model's fixed width may exceed the frames this
 * input has; only the first `frames` of each row are read). Values are
 * clamped to 0...1. Returns an empty result when the rate or the channel
 * count is wrong, the channels differ in length, the input is shorter than
 * one padded frame, or the mask is too small for the input's frames.
 */
std::vector<std::vector<float>> ApplyVocalMask(
  const std::vector<std::vector<float>>& channels,
  double sample_rate,
  const float* mask,
  size_t mask_count,
  size_t mask_stride
);

}  // namespace bitchord::smart

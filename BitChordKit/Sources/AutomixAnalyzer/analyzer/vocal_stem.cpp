/*
 * BitChord: the vocal stem from open-unmix's vocals target.
 *
 * Licensed under the GNU General Public License, version 3 or later, as the
 * rest of BitChord.
 */

#include "vocal_stem.h"

#include <algorithm>
#include <cmath>
#include <complex>
#include <vector>

#include "vocal_spectrogram.h"

namespace bitchord::smart {
namespace {

constexpr double kPi = 3.14159265358979323846;

// Unnormalized in-place radix-2 FFT, `inverse` flips the twiddles' sign. Each
// analyzer file keeps its own copy (see vocal_spectrogram.cpp).
void Fft(std::vector<std::complex<double>>& values, bool inverse) {
  const size_t size = values.size();
  for (size_t index = 1, swapped = 0; index < size; ++index) {
    size_t bit = size >> 1;
    for (; swapped & bit; bit >>= 1) swapped ^= bit;
    swapped ^= bit;
    if (index < swapped) std::swap(values[index], values[swapped]);
  }
  const double sign = inverse ? 2.0 : -2.0;
  for (size_t length = 2; length <= size; length <<= 1) {
    const std::complex<double> root = std::polar(1.0, sign * kPi / length);
    for (size_t start = 0; start < size; start += length) {
      std::complex<double> weight(1, 0);
      for (size_t offset = 0; offset < length / 2; ++offset) {
        const auto even = values[start + offset];
        const auto odd = values[start + offset + length / 2] * weight;
        values[start + offset] = even + odd;
        values[start + offset + length / 2] = even - odd;
        weight *= root;
      }
    }
  }
}

}  // namespace

std::vector<std::vector<float>> ApplyVocalMask(
  const std::vector<std::vector<float>>& channels,
  double sample_rate,
  const float* mask,
  size_t mask_count,
  size_t mask_stride
) {
  std::vector<std::vector<float>> result;
  if (std::abs(sample_rate - kVocalSpectrogramSampleRate) > 1.0) return result;
  if (channels.size() != kVocalSpectrogramChannels || mask == nullptr) return result;
  const size_t length = channels.front().size();
  if (channels[1].size() != length) return result;

  constexpr size_t fft = kVocalSpectrogramFft;
  constexpr size_t hop = kVocalSpectrogramHop;
  constexpr size_t bins = kVocalSpectrogramBins;
  const size_t pad = fft / 2;
  if (length <= pad + 1) return result;
  const size_t padded_length = length + 2 * pad;
  const size_t frames = (padded_length - fft) / hop + 1;
  if (mask_stride < frames || mask_count < kVocalSpectrogramChannels * bins * mask_stride) return result;

  // Periodic Hann for analysis and synthesis, as vocal_spectrogram.cpp.
  std::vector<double> window(fft);
  for (size_t index = 0; index < fft; ++index) {
    window[index] = 0.5 - 0.5 * std::cos(2.0 * kPi * static_cast<double>(index) / fft);
  }
  // Σ window² over the frames covering each padded sample: what overlap-add
  // of window·ifft(window·x) has to be divided by to give x back.
  std::vector<double> norm(padded_length, 0.0);
  for (size_t frame = 0; frame < frames; ++frame) {
    for (size_t index = 0; index < fft; ++index) norm[frame * hop + index] += window[index] * window[index];
  }

  result.assign(kVocalSpectrogramChannels, std::vector<float>(length, 0.0f));
  std::vector<double> padded(padded_length);
  std::vector<double> sum(padded_length);
  std::vector<std::complex<double>> spectrum(fft);
  for (size_t channel = 0; channel < kVocalSpectrogramChannels; ++channel) {
    const auto& in = channels[channel];
    // Reflect padding, as torch.stft(center=True, pad_mode="reflect").
    for (size_t index = 0; index < pad; ++index) padded[index] = in[pad - index];
    for (size_t index = 0; index < length; ++index) padded[pad + index] = in[index];
    for (size_t index = 1; index <= pad; ++index) padded[pad + length - 1 + index] = in[length - 1 - index];
    std::fill(sum.begin(), sum.end(), 0.0);

    const float* rows = mask + channel * bins * mask_stride;
    for (size_t frame = 0; frame < frames; ++frame) {
      const size_t start = frame * hop;
      for (size_t index = 0; index < fft; ++index) {
        spectrum[index] = std::complex<double>(padded[start + index] * window[index], 0.0);
      }
      Fft(spectrum, false);
      for (size_t bin = 0; bin < bins; ++bin) {
        const double gain = std::clamp(static_cast<double>(rows[bin * mask_stride + frame]), 0.0, 1.0);
        spectrum[bin] *= gain;
      }
      // A real signal's spectrum: the upper half mirrors the lower.
      for (size_t bin = 1; bin < fft / 2; ++bin) spectrum[fft - bin] = std::conj(spectrum[bin]);
      Fft(spectrum, true);
      for (size_t index = 0; index < fft; ++index) {
        sum[start + index] += spectrum[index].real() / fft * window[index];
      }
    }
    auto& out = result[channel];
    for (size_t index = 0; index < length; ++index) {
      const double weight = norm[pad + index];
      out[index] = weight > 1e-9 ? static_cast<float>(sum[pad + index] / weight) : 0.0f;
    }
  }
  return result;
}

}  // namespace bitchord::smart

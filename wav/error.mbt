// Hound -- A wav encoding and decoding library in Rust
// Copyright (C) 2015 Ruud van Asseldonk
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// A copy of the License has been included in the root of the repository.
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// MoonBit port of the error taxonomy of `hound::Error` (reference/hound-src/
// src/lib.rs). Hound's single `FormatError(&'static str)` / `IoError` pair is
// split into explicit variants so callers can branch on the exact failure; the
// original message text is kept in `describe` where a variant corresponds to
// one hound check.

///|
/// Every failure that the WAV reader or writer can report.
///
/// The variants mirror the checks in hound's `src/read.rs` and `src/write.rs`;
/// hound's `FormatError("...")` strings become dedicated variants. Streaming
/// `IoError` cannot occur because this port works on an in-memory `Bytes`;
/// a premature end of input is `Truncated(offset)` instead.
#derive(Eq, Debug)
pub(all) enum WavError {
  /// Input ended while reading a field/chunk that starts at `offset`.
  Truncated(Int32)
  /// The file does not start with the four bytes `RIFF`.
  BadRiffTag
  /// The `WAVE` form type at offset 8 is missing or wrong.
  BadWaveTag
  /// A `data` chunk was found before any `fmt ` chunk.
  MissingFmtChunk
  /// The chunk stream ended without a `data` chunk.
  MissingDataChunk
  /// The `fmt ` chunk declares fewer than the 16 required bytes.
  InvalidFmtChunkSize(Int32)
  /// `nChannels` is zero.
  ZeroChannels
  /// `nBlockAlign` is not a whole multiple of `nChannels`, so the container
  /// width (`block_align / channels`) and frame count are undefined. Carries
  /// `(block_align, channels)`. Rejected before any integer-division guess.
  BlockAlignNotMultipleOfChannels(Int32, Int32)
  /// `wBitsPerSample` exceeds the container (`block_align / channels` bytes).
  /// Carries `(bits_per_sample, container_bits)`.
  SampleBitsExceedContainer(Int32, Int32)
  /// `nAvgBytesPerSec != nBlockAlign * nSamplesPerSec` (or the product
  /// overflows 32 bits, as in hound's `checked_mul`).
  InconsistentFmtChunk
  /// `wBitsPerSample` is not a multiple of 8.
  BitsNotMultipleOf8(Int32)
  /// `wBitsPerSample` is zero.
  ZeroBitsPerSample
  /// A format tag other than PCM (1), IEEE float (3) or EXTENSIBLE (0xFFFE).
  UnsupportedFormatTag(Int32)
  /// A fmt chunk size that the chosen format does not allow. PCM accepts 16,
  /// 18 and 40; IEEE float accepts 16 and 18.
  UnsupportedFmtChunkSize(Int32)
  /// PCM (`wFormatTag == 1`) inside an extended WAVEFORMATEX-style fmt chunk
  /// (18 or 40 bytes) uses a bit depth other than 8, 16 or 24. Plain 16-byte
  /// PCMWAVEFORMAT allows 32-bit PCM, and WAVE_FORMAT_EXTENSIBLE (tag 0xFFFE,
  /// 40-byte fmt) accepts 32-bit PCM as well; this error is only about the
  /// tag-1 extended-header path.
  UnsupportedPcmBits(Int32)
  /// IEEE float WAVEFORMATEX has a non-zero `cbSize`.
  UnexpectedWaveFormatExSize(Int32)
  /// IEEE float with a bit depth other than 32 or 64.
  UnsupportedFloatBits(Int32)
  /// WAVE_FORMAT_EXTENSIBLE fmt chunk is shorter than 40 bytes.
  UnsupportedExtensibleFmtSize(Int32)
  /// WAVE_FORMAT_EXTENSIBLE `cbSize` is not 22.
  UnexpectedExtensibleCbSize(Int32)
  /// The 16-byte SubFormat GUID is neither KSDATAFORMAT_SUBTYPE_PCM nor
  /// KSDATAFORMAT_SUBTYPE_IEEE_FLOAT.
  UnsupportedSubFormat
  /// The effective bit depth is not implemented (integer: 8/16/24/32,
  /// float: 32/64).
  UnsupportedSampleBits(Int32)
  /// The `(bits_per_sample, bytes_per_sample)` pair is not implemented.
  /// Supported layouts: Int (8,1) (16,2) (24,3) (24,4) (32,4);
  /// Float (32,4) (64,8).
  UnsupportedContainerLayout(Int32, Int32)
  /// A `fact` chunk is shorter than its 4-byte sample count.
  InvalidFactChunkSize(Int32)
  /// Sample rate is zero or does not fit in a signed 32-bit `Int`.
  InvalidSampleRate(Int64)
  /// `data` chunk length is not a multiple of the container sample size.
  DataNotMultipleOfSampleSize
  /// The number of sample values is not a multiple of the channel count.
  DataNotMultipleOfChannels
  /// Channel count is not in `1..=65535`.
  InvalidChannelCount(Int32)
  /// `block_align = channels * bytes_per_sample` does not fit in 16 bits.
  BlockAlignOverflow(Int32)
  /// `byte_rate = sample_rate * block_align` does not fit in 32 bits.
  ByteRateOverflow(Int64)
  /// The encoded file (header + data + pad) does not fit in the supported
  /// 2 GiB - 1 in-memory limit.
  DataTooLarge
  /// The sample data is not a whole number of frames (writer side).
  IncompleteFrame
  /// A sample value does not fit in `bits_per_sample` bits (integer writer).
  SampleOutOfRange(Int32)
  /// The operation needs the other sample format (e.g. `decode_int` on float
  /// data, or `from_float_samples` on an integer spec).
  InvalidSampleFormat
}

///|
/// Human-readable message for a `WavError`.
pub fn WavError::describe(self : WavError) -> String {
  match self {
    Truncated(offset) =>
      "unexpected end of input while reading at byte offset " +
      offset.to_string()
    BadRiffTag => "no RIFF tag found"
    BadWaveTag => "no WAVE tag found"
    MissingFmtChunk => "missing fmt chunk"
    MissingDataChunk => "missing data chunk"
    InvalidFmtChunkSize(n) => "invalid fmt chunk size " + n.to_string()
    ZeroChannels => "file contains zero channels"
    BlockAlignNotMultipleOfChannels(block_align, channels) =>
      "block align " +
      block_align.to_string() +
      " is not a multiple of the channel count " +
      channels.to_string()
    SampleBitsExceedContainer(bits, container_bits) =>
      "bits per sample " +
      bits.to_string() +
      " exceeds the container size of " +
      container_bits.to_string() +
      " bits"
    InconsistentFmtChunk =>
      "inconsistent fmt chunk: byte rate does not equal block align * sample rate"
    BitsNotMultipleOf8(bits) =>
      "bits per sample " + bits.to_string() + " is not a multiple of 8"
    ZeroBitsPerSample => "bits per sample is 0"
    UnsupportedFormatTag(tag) => "unsupported format tag " + tag.to_string()
    UnsupportedFmtChunkSize(n) => "unexpected fmt chunk size " + n.to_string()
    UnsupportedPcmBits(bits) =>
      "bits per sample " +
      bits.to_string() +
      " is not valid for a PCM WAVEFORMATEX header (8, 16 or 24); 32-bit PCM requires the 16-byte PCMWAVEFORMAT or WAVE_FORMAT_EXTENSIBLE"
    UnexpectedWaveFormatExSize(n) =>
      "unexpected WAVEFORMATEX size " + n.to_string()
    UnsupportedFloatBits(bits) =>
      "unsupported IEEE float bits per sample " + bits.to_string()
    UnsupportedExtensibleFmtSize(n) =>
      "WAVE_FORMAT_EXTENSIBLE fmt chunk size " +
      n.to_string() +
      " is smaller than 40"
    UnexpectedExtensibleCbSize(n) =>
      "unexpected WAVEFORMATEXTENSIBLE size " + n.to_string()
    UnsupportedSubFormat => "unsupported WAVE_FORMAT_EXTENSIBLE subformat GUID"
    UnsupportedSampleBits(bits) =>
      "unsupported bits per sample " + bits.to_string()
    UnsupportedContainerLayout(bits, bytes) =>
      "unsupported sample layout: " +
      bits.to_string() +
      " bits in a " +
      bytes.to_string() +
      "-byte container"
    InvalidFactChunkSize(n) =>
      "invalid fact chunk size " +
      n.to_string() +
      " (a sample count of 4 bytes is required)"
    InvalidSampleRate(rate) =>
      "sample rate " + rate.to_string() + " is out of range"
    DataNotMultipleOfSampleSize =>
      "data chunk length is not a multiple of sample size"
    DataNotMultipleOfChannels => "invalid data chunk length"
    InvalidChannelCount(channels) =>
      "invalid channel count " + channels.to_string()
    BlockAlignOverflow(value) =>
      "block align " + value.to_string() + " does not fit in 16 bits"
    ByteRateOverflow(value) =>
      "byte rate " + value.to_string() + " does not fit in 32 bits"
    DataTooLarge => "encoded WAV exceeds the supported size limit"
    IncompleteFrame => "data length is not a multiple of the frame size"
    SampleOutOfRange(index) =>
      "sample at index " +
      index.to_string() +
      " does not fit in bits_per_sample bits"
    InvalidSampleFormat => "sample format differs from the requested operation"
  }
}

///|
/// Internal error used to propagate `WavError` through the parser with `raise`.
///
/// The public API keeps `Result[..., WavError]` (a plain enum, matching the
/// rest of this repository); `WavFile::parse` converts this private wrapper
/// back into `WavError` at the boundary.
priv suberror WavFailure {
  Failure(WavError)
}

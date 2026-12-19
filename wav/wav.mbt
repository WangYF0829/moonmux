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
// MoonBit port of `WavSpec`, `SampleFormat`, `WavReader` header validation and
// sample decoding from hound 3.5.1 (`src/lib.rs`, `src/read.rs`). See
// `verification/M6-wav.md` for the function-by-function mapping and for the
// deliberate deviations (64-bit float, RIFF pad bytes, proactive layout
// validation).

///|
/// WAVE format tag for integer PCM.
pub const WAVE_FORMAT_PCM : Int32 = 0x0001

///|
/// WAVE format tag for IEEE floating point samples.
pub const WAVE_FORMAT_IEEE_FLOAT : Int32 = 0x0003

///|
/// WAVE format tag for `WAVEFORMATEXTENSIBLE`.
pub const WAVE_FORMAT_EXTENSIBLE : Int32 = 0xFFFE

///|
/// Whether samples are stored as integer PCM or IEEE floating point.
#derive(Eq, Debug)
pub(all) enum SampleFormat {
  /// Integer PCM (tag 1, or tag 0xFFFE with the PCM SubFormat GUID).
  Int
  /// IEEE float (tag 3, or tag 0xFFFE with the IEEE float SubFormat GUID).
  Float
}

///|
/// The audio format parameters of a WAV file.
///
/// `bits_per_sample` is the number of significant bits per sample, not the
/// container width: a 24-in-4 file has `bits_per_sample == 24` and
/// `bytes_per_sample == 4` on `WavFile`.
#derive(Eq, Debug)
pub(all) struct WavSpec {
  /// Number of channels (interleaved).
  channels : Int32
  /// Sample frames per second.
  sample_rate : Int32
  /// Significant bits per sample (8/16/24/32 integer, 32/64 float).
  bits_per_sample : Int32
  /// Integer or IEEE float samples.
  sample_format : SampleFormat
}

///|
/// A parsed or constructed WAV file.
///
/// `data` holds the raw, interleaved sample bytes of the first `data` chunk
/// exactly as stored (without the RIFF pad byte). Interpretation is described
/// by `spec`, `bytes_per_sample` and `channel_mask`. Build values with
/// `WavFile::parse`, `WavFile::new`, `WavFile::new_with_layout`,
/// `WavFile::from_int_samples` or `WavFile::from_float_samples`.
pub(all) struct WavFile {
  /// Audio format parameters (effective bits, after EXTENSIBLE fallback).
  spec : WavSpec
  /// Raw interleaved sample bytes of the first `data` chunk.
  data : Bytes
  /// Number of sample frames (samples per channel), derived from `data` by
  /// the parser and every constructor. Because `WavFile` is `pub(all)`, a
  /// hand-built record can carry a stale `frames` value; prefer
  /// `checked_frames()` (validated) or `sample_count()` (derived from
  /// `data`) when the record did not come from this library's constructors.
  frames : Int32
  /// Container bytes per sample (`block_align / channels`); 4 for 24-in-4.
  bytes_per_sample : Int32
  /// Format tag as found in the `fmt ` chunk: 1, 3 or 0xFFFE. For files built
  /// with `WavFile::new*` this is the tag that `to_bytes` will write.
  format_tag : Int32
  /// EXTENSIBLE `dwChannelMask`; 0 when the fmt chunk is not EXTENSIBLE.
  channel_mask : UInt32
  /// First `dwSampleLength` of a `fact` chunk, when one preceded `data`.
  /// Hound parses and ignores this value; the frame count always comes from
  /// the `data` chunk length.
  fact_frames : UInt32?
}

// Little-endian 32-bit values of the four-byte ASCII chunk identifiers.

///|
const FOURCC_RIFF : Int64 = 0x46464952L // "RIFF"

///|
const FOURCC_WAVE : Int64 = 0x45564157L // "WAVE"

///|
const FOURCC_FMT : Int64 = 0x20746D66L // "fmt "

///|
const FOURCC_FACT : Int64 = 0x74636166L // "fact"

///|
const FOURCC_DATA : Int64 = 0x61746164L // "data"

///|
/// Read a little-endian `u16` (0..65535), bounds checked.
fn read_u16_le(data : Bytes, offset : Int32) -> Int32 raise WavFailure {
  if offset < 0 || offset > data.length() - 2 {
    raise WavFailure::Failure(WavError::Truncated(offset))
  }
  data[offset].to_int() | (data[offset + 1].to_int() << 8)
}

///|
/// Read a little-endian `u32` (0..2^32-1) as `Int64`, bounds checked.
fn read_u32_le(data : Bytes, offset : Int32) -> Int64 raise WavFailure {
  if offset < 0 || offset > data.length() - 4 {
    raise WavFailure::Failure(WavError::Truncated(offset))
  }
  data[offset].to_int64() |
  (data[offset + 1].to_int64() << 8) |
  (data[offset + 2].to_int64() << 16) |
  (data[offset + 3].to_int64() << 24)
}

///|
/// Require `data[offset .. offset + len)` to exist.
fn check_range(
  data : Bytes,
  offset : Int32,
  len : Int32,
) -> Unit raise WavFailure {
  if offset < 0 ||
    len < 0 ||
    offset > data.length() ||
    len > data.length() - offset {
    raise WavFailure::Failure(WavError::Truncated(offset))
  }
}

///|
/// Convert a chunk's declared 32-bit length to `Int`, rejecting lengths that
/// run past the end of the in-memory input. Fail-closed replacement for
/// hound's streaming `skip_bytes` / read-into-EOF failures.
fn chunk_len_to_int(
  len : Int64,
  payload_start : Int32,
  data : Bytes,
) -> Int32 raise WavFailure {
  let remaining = data.length() - payload_start
  if len < 0L || len > remaining.to_int64() {
    raise WavFailure::Failure(WavError::Truncated(payload_start))
  }
  len.to_int()
}

///|
/// Offset of the next chunk after a payload ending at `payload_start + len`.
/// RIFF pads odd-length chunks with one byte; the pad is skipped when present.
fn next_chunk_pos(
  payload_start : Int32,
  len : Int32,
  total_len : Int32,
) -> Int32 {
  let end = payload_start + len
  if (len & 1) == 1 && end < total_len {
    end + 1
  } else {
    end
  }
}

///|
/// Whether `bits` has a decoder in this port for `format`.
fn bits_supported(format : SampleFormat, bits : Int32) -> Bool {
  match format {
    SampleFormat::Int => bits == 8 || bits == 16 || bits == 24 || bits == 32
    SampleFormat::Float => bits == 32 || bits == 64
  }
}

///|
/// Whether `(bits, bytes)` is a layout that the reader can decode and the
/// writer can emit. 24-in-4 is the only layout where the container is wider
/// than the significant bits.
fn layout_supported(format : SampleFormat, bits : Int32, bytes : Int32) -> Bool {
  match format {
    SampleFormat::Int =>
      match (bits, bytes) {
        (8, 1) => true
        (16, 2) => true
        (24, 3) => true
        (24, 4) => true
        (32, 4) => true
        _ => false
      }
    SampleFormat::Float =>
      match (bits, bytes) {
        (32, 4) => true
        (64, 8) => true
        _ => false
      }
  }
}

///|
/// The default channel mask that hound's writer assigns: one bit per channel
/// in the least significant bits, clamped to the 18 defined speaker positions.
pub fn default_channel_mask(channels : Int32) -> UInt32 {
  let n = if channels > 18 { 18 } else if channels < 0 { 0 } else { channels }
  let mut mask = 0U
  let mut i = 0
  while i < n {
    mask = mask | (1U << i)
    i = i + 1
  }
  mask
}

///|
/// Whether the 16-byte SubFormat GUID at `offset` is a standard
/// KSDATAFORMAT_SUBTYPE with the given first byte (1 = PCM, 3 = IEEE float).
///
/// The full GUID is compared, not only its first bytes:
/// PCM        00000001-0000-0010-8000-00aa00389b71
/// IEEE_FLOAT 00000003-0000-0010-8000-00aa00389b71
/// stored in little-endian byte order for the first three fields.
fn subformat_guid_is(data : Bytes, offset : Int32, first : Int32) -> Bool {
  data[offset].to_int() == first &&
  data[offset + 1].to_int() == 0x00 &&
  data[offset + 2].to_int() == 0x00 &&
  data[offset + 3].to_int() == 0x00 &&
  data[offset + 4].to_int() == 0x00 &&
  data[offset + 5].to_int() == 0x00 &&
  data[offset + 6].to_int() == 0x10 &&
  data[offset + 7].to_int() == 0x00 &&
  data[offset + 8].to_int() == 0x80 &&
  data[offset + 9].to_int() == 0x00 &&
  data[offset + 10].to_int() == 0x00 &&
  data[offset + 11].to_int() == 0xAA &&
  data[offset + 12].to_int() == 0x00 &&
  data[offset + 13].to_int() == 0x38 &&
  data[offset + 14].to_int() == 0x9B &&
  data[offset + 15].to_int() == 0x71
}

///|
/// Parsed `fmt ` chunk plus its container layout.
priv struct ParsedFmt {
  spec : WavSpec
  bytes_per_sample : Int32
  format_tag : Int32
  channel_mask : UInt32
}

///|
/// Port of `WavReader::read_fmt_chunk` and its three format-specific helpers
/// (`read_wave_format_pcm`, `read_wave_format_ieee_float`,
/// `read_wave_format_extensible`) from hound's `src/read.rs`.
///
/// `start` is the first payload byte; `chunk_len` is the declared payload
/// length and is known to be fully present in `data`.
fn read_fmt_chunk(
  data : Bytes,
  start : Int32,
  chunk_len : Int32,
) -> ParsedFmt raise WavFailure {
  if chunk_len < 16 {
    raise WavFailure::Failure(WavError::InvalidFmtChunkSize(chunk_len))
  }
  // Hound reads the fields it needs through its ReadExt helpers, so a fmt
  // chunk whose declared payload is cut short is a read failure. The slice
  // parser makes that explicit up front.
  check_range(data, start, chunk_len)

  let format_tag = read_u16_le(data, start)
  let channels = read_u16_le(data, start + 2)
  let sample_rate = read_u32_le(data, start + 4)
  let byte_rate = read_u32_le(data, start + 8)
  let block_align = read_u16_le(data, start + 12)
  let bits_per_sample = read_u16_le(data, start + 14)

  if channels == 0 {
    raise WavFailure::Failure(WavError::ZeroChannels)
  }
  // nBlockAlign must be a whole multiple of nChannels: otherwise the
  // per-channel container width (and therefore the frame count) is undefined.
  // Reject instead of silently rounding down with integer division.
  // Keep hound's `SampleBitsExceedContainer` precedence for cases such as
  // block_align < channels (bytes_per_sample == 0): the old error is more
  // specific about the impossible bit depth, and the divisibility error still
  // catches non-multiple layouts whose bits fit the rounded-down container.
  let bytes_per_sample = block_align / channels
  // bits_per_sample may be smaller than the container (24-in-4), but never
  // larger. (hound: `Some(bits) > bytes.checked_mul(8)`; bytes is u16 so a
  // value above 8191 overflows and is rejected there as well.)
  if bits_per_sample > bytes_per_sample * 8 {
    raise WavFailure::Failure(
      WavError::SampleBitsExceedContainer(bits_per_sample, bytes_per_sample * 8),
    )
  }
  if block_align % channels != 0 {
    raise WavFailure::Failure(
      WavError::BlockAlignNotMultipleOfChannels(block_align, channels),
    )
  }
  // nAvgBytesPerSec is redundant but validated, exactly like hound's
  // `(block_align as u32).checked_mul(n_samples_per_sec)`.
  let byte_rate_expected = block_align.to_int64() * sample_rate
  if byte_rate_expected > 0xFFFFFFFFL || byte_rate != byte_rate_expected {
    raise WavFailure::Failure(WavError::InconsistentFmtChunk)
  }
  if bits_per_sample % 8 != 0 {
    raise WavFailure::Failure(WavError::BitsNotMultipleOf8(bits_per_sample))
  }
  if bits_per_sample == 0 {
    raise WavFailure::Failure(WavError::ZeroBitsPerSample)
  }
  // Hound stores the sample rate as an unconstrained u32. This port stores it
  // in a MoonBit `Int`; zero and values above 2^31 - 1 are rejected so that a
  // parsed value can always be written back.
  if sample_rate < 1L || sample_rate > 2147483647L {
    raise WavFailure::Failure(WavError::InvalidSampleRate(sample_rate))
  }

  let mut sample_format = SampleFormat::Int
  let mut effective_bits = bits_per_sample
  let mut channel_mask = 0U

  if format_tag == WAVE_FORMAT_PCM {
    // PCMWAVEFORMAT is 16 bytes, WAVEFORMATEX is 18, and a 40-byte chunk is
    // common in the wild (nonstandard-01.wav). Other sizes are rejected.
    let is_wave_format_ex = if chunk_len == 16 {
      false
    } else if chunk_len == 18 || chunk_len == 40 {
      true
    } else {
      raise WavFailure::Failure(WavError::UnsupportedFmtChunkSize(chunk_len))
    }
    if is_wave_format_ex {
      // cbSize is read but ignored for PCM (nonzero values occur in practice).
      let _cb_size = read_u16_le(data, start + 16)
      // WAVEFORMATEX PCM officially allows only 8/16 bits; hound also accepts
      // 24 (and rejects 32, which needs the 16-byte PCMWAVEFORMAT or
      // EXTENSIBLE).
      match bits_per_sample {
        8 | 16 | 24 => ()
        _ =>
          raise WavFailure::Failure(
            WavError::UnsupportedPcmBits(bits_per_sample),
          )
      }
    }
    // Hound skips the remaining 22 bytes of a 40-byte PCM fmt chunk; this
    // slice parser has already range-checked the whole chunk and ignores them.
  } else if format_tag == WAVE_FORMAT_IEEE_FLOAT {
    let is_wave_format_ex = chunk_len == 18
    if !is_wave_format_ex && chunk_len != 16 {
      raise WavFailure::Failure(WavError::UnsupportedFmtChunkSize(chunk_len))
    }
    if is_wave_format_ex {
      let cb_size = read_u16_le(data, start + 16)
      if cb_size != 0 {
        raise WavFailure::Failure(WavError::UnexpectedWaveFormatExSize(cb_size))
      }
    }
    // Hound only supports 32-bit float here. 64-bit float (bits 64, 8-byte
    // container, SubFormat IEEE_FLOAT) is this port's documented extension.
    if bits_per_sample != 32 && bits_per_sample != 64 {
      raise WavFailure::Failure(WavError::UnsupportedFloatBits(bits_per_sample))
    }
    sample_format = SampleFormat::Float
  } else if format_tag == WAVE_FORMAT_EXTENSIBLE {
    if chunk_len < 40 {
      raise WavFailure::Failure(
        WavError::UnsupportedExtensibleFmtSize(chunk_len),
      )
    }
    let cb_size = read_u16_le(data, start + 16)
    if cb_size != 22 {
      raise WavFailure::Failure(WavError::UnexpectedExtensibleCbSize(cb_size))
    }
    let valid_bits_per_sample = read_u16_le(data, start + 18)
    channel_mask = read_u32_le(data, start + 20).to_uint()
    let is_pcm = subformat_guid_is(data, start + 24, 0x01)
    let is_float = subformat_guid_is(data, start + 24, 0x03)
    if is_pcm {
      sample_format = SampleFormat::Int
    } else if is_float {
      sample_format = SampleFormat::Float
    } else {
      raise WavFailure::Failure(WavError::UnsupportedSubFormat)
    }
    // Fall back to the container's wBitsPerSample when wValidBitsPerSample is
    // zero (nonstandard-02.wav), or when the header is otherwise odd.
    if valid_bits_per_sample > 0 {
      effective_bits = valid_bits_per_sample
    }
  } else {
    raise WavFailure::Failure(WavError::UnsupportedFormatTag(format_tag))
  }

  // Hound does not re-check the effective bits after the EXTENSIBLE valid-bits
  // override; this port does, so a parsed value is always decodable and
  // re-encodable.
  if effective_bits > bytes_per_sample * 8 {
    raise WavFailure::Failure(
      WavError::SampleBitsExceedContainer(effective_bits, bytes_per_sample * 8),
    )
  }
  if !bits_supported(sample_format, effective_bits) {
    raise WavFailure::Failure(WavError::UnsupportedSampleBits(effective_bits))
  }
  if !layout_supported(sample_format, effective_bits, bytes_per_sample) {
    raise WavFailure::Failure(
      WavError::UnsupportedContainerLayout(effective_bits, bytes_per_sample),
    )
  }
  let spec : WavSpec = {
    channels,
    sample_rate: sample_rate.to_int(),
    bits_per_sample: effective_bits,
    sample_format,
  }
  let parsed : ParsedFmt = { spec, bytes_per_sample, format_tag, channel_mask, }
  parsed
}

///|
/// Parse a complete WAV file from memory.
///
/// Mirrors `WavReader::new` (`read_wave_header` + `read_until_data` +
/// `read_fmt_chunk`): the `RIFF`/`WAVE` tags are checked, chunks are scanned
/// until the first `data` chunk, unknown chunks are skipped, `fact` is
/// consumed, the *last* `fmt ` before `data` wins, and everything after the
/// first `data` chunk is ignored (hound stops reading there).
///
/// Validation failures are returned as `WavError`; malformed input never
/// panics. Unlike hound's streaming reader, the declared `data` payload must
/// actually be present (otherwise `Truncated`).
pub fn WavFile::parse(bytes : Bytes) -> Result[WavFile, WavError] {
  Ok(parse_wav(bytes)) catch {
    WavFailure::Failure(e) => Err(e)
  }
}

///|
/// Raising implementation of `WavFile::parse`.
fn parse_wav(bytes : Bytes) -> WavFile raise WavFailure {
  if read_u32_le(bytes, 0) != FOURCC_RIFF {
    raise WavFailure::Failure(WavError::BadRiffTag)
  }
  // The RIFF size field is read (for parity with hound's read_wave_header)
  // but, like hound, not trusted: waveformatex-8bit-11025Hz-mono.wav has a
  // declared size that does not match the physical file and must still parse.
  let _riff_size = read_u32_le(bytes, 4)
  if read_u32_le(bytes, 8) != FOURCC_WAVE {
    raise WavFailure::Failure(WavError::BadWaveTag)
  }

  let mut pos = 12
  let mut fmt : ParsedFmt? = None
  let mut fact_frames : UInt32? = None
  let mut data_start = -1
  let mut data_len = 0
  let mut searching = true
  while searching {
    if pos >= bytes.length() {
      // Hound's chunk-header read hits EOF here (an IO error); no data chunk
      // was found before the end of input.
      raise WavFailure::Failure(WavError::MissingDataChunk)
    }
    if bytes.length() - pos < 8 {
      raise WavFailure::Failure(WavError::Truncated(pos))
    }
    let kind = read_u32_le(bytes, pos)
    let len64 = read_u32_le(bytes, pos + 4)
    let payload = pos + 8
    if kind == FOURCC_FMT {
      let chunk_len = chunk_len_to_int(len64, payload, bytes)
      fmt = Some(read_fmt_chunk(bytes, payload, chunk_len))
      pos = next_chunk_pos(payload, chunk_len, bytes.length())
    } else if kind == FOURCC_FACT {
      let chunk_len = chunk_len_to_int(len64, payload, bytes)
      // Hound reads a u32 sample count from the fact chunk and ignores it.
      // Requiring a complete 4-byte count (and skipping any extra payload) is
      // the fail-closed version of that read.
      if chunk_len < 4 {
        raise WavFailure::Failure(WavError::InvalidFactChunkSize(chunk_len))
      }
      fact_frames = Some(read_u32_le(bytes, payload).to_uint())
      pos = next_chunk_pos(payload, chunk_len, bytes.length())
    } else if kind == FOURCC_DATA {
      // The fmt chunk must precede the data chunk. Everything after the first
      // data chunk is ignored (hound returns from read_until_data there).
      match fmt {
        None => raise WavFailure::Failure(WavError::MissingFmtChunk)
        Some(_) => {
          data_len = chunk_len_to_int(len64, payload, bytes)
          data_start = payload
          searching = false
        }
      }
    } else {
      // Unknown chunk (LIST, JUNK, bext, afsp, ...): skip payload and pad.
      let chunk_len = chunk_len_to_int(len64, payload, bytes)
      pos = next_chunk_pos(payload, chunk_len, bytes.length())
    }
  }

  let parsed = match fmt {
    Some(f) => f
    None => raise WavFailure::Failure(WavError::MissingFmtChunk)
  }
  let num_samples = data_len / parsed.bytes_per_sample
  if num_samples * parsed.bytes_per_sample != data_len {
    raise WavFailure::Failure(WavError::DataNotMultipleOfSampleSize)
  }
  if num_samples % parsed.spec.channels != 0 {
    raise WavFailure::Failure(WavError::DataNotMultipleOfChannels)
  }
  let frames = num_samples / parsed.spec.channels
  let data = bytes
    .exact_view(start=data_start, end=data_start + data_len)
    .to_owned()
  let file : WavFile = {
    spec: parsed.spec,
    data,
    frames,
    bytes_per_sample: parsed.bytes_per_sample,
    format_tag: parsed.format_tag,
    channel_mask: parsed.channel_mask,
    fact_frames,
  }
  file
}

///|
/// Number of bytes in one interleaved frame (`block_align` for canonical
/// files): `channels * bytes_per_sample`.
pub fn WavFile::block_align(self : WavFile) -> Int32 {
  self.spec.channels * self.bytes_per_sample
}

///|
/// Number of interleaved sample values, derived from `data` via the validated
/// layout (`checked_sample_count`) rather than from the public `frames` field.
/// For records built by the parser/constructors this equals `frames *
/// channels`; for a hand-built record with a stale `frames` it still reports
/// the count implied by `data`.
pub fn WavFile::sample_count(self : WavFile) -> Int32 {
  match checked_sample_count(self, self.spec.sample_format) {
    Ok(n) => n
    Err(_) =>
      if self.bytes_per_sample > 0 {
        self.data.length() / self.bytes_per_sample
      } else {
        0
      }
  }
}

///|
/// Validated frame count derived from `data` and the declared layout. This
/// does not trust the public `frames` field, so it can be used to cross-check
/// a `WavFile` record constructed outside the library constructors.
pub fn WavFile::checked_frames(self : WavFile) -> Result[Int32, WavError] {
  let format = self.spec.sample_format
  let count = match checked_sample_count(self, format) {
    Ok(n) => n
    Err(e) => return Err(e)
  }
  if self.spec.channels < 1 {
    return Err(WavError::InvalidChannelCount(self.spec.channels))
  }
  if count % self.spec.channels != 0 {
    return Err(WavError::DataNotMultipleOfChannels)
  }
  Ok(count / self.spec.channels)
}

///|
/// Whether the parsed fmt chunk used the WAVE_FORMAT_EXTENSIBLE tag.
pub fn WavFile::is_extensible(self : WavFile) -> Bool {
  self.format_tag == WAVE_FORMAT_EXTENSIBLE
}

///|
/// Validate that `self` has a supported layout and a whole number of frames.
/// Returns the number of interleaved sample values.
fn checked_sample_count(
  self : WavFile,
  format : SampleFormat,
) -> Result[Int32, WavError] {
  if self.spec.channels < 1 || self.spec.channels > 65535 {
    return Err(WavError::InvalidChannelCount(self.spec.channels))
  }
  if !bits_supported(format, self.spec.bits_per_sample) {
    return Err(WavError::UnsupportedSampleBits(self.spec.bits_per_sample))
  }
  if !layout_supported(format, self.spec.bits_per_sample, self.bytes_per_sample) {
    return Err(
      WavError::UnsupportedContainerLayout(
        self.spec.bits_per_sample,
        self.bytes_per_sample,
      ),
    )
  }
  let block = self.spec.channels.to_int64() * self.bytes_per_sample.to_int64()
  if block <= 0L || self.data.length().to_int64() % block != 0L {
    return Err(WavError::DataNotMultipleOfChannels)
  }
  Ok(self.data.length() / self.bytes_per_sample)
}

///|
/// Decode all interleaved samples of integer PCM data, sign-extending 8, 16,
/// 24 and 32-bit values to `Int`.
///
/// The returned array has `frames * channels` entries. 24-in-4 samples ignore
/// the most significant container byte and sign-extend bit 23, as hound's
/// `read_le_i24_4` does. Fails with `InvalidSampleFormat` for float data.
pub fn WavFile::decode_int(self : WavFile) -> Result[Array[Int32], WavError] {
  if self.spec.sample_format != SampleFormat::Int {
    return Err(WavError::InvalidSampleFormat)
  }
  let count = match checked_sample_count(self, SampleFormat::Int) {
    Ok(n) => n
    Err(e) => return Err(e)
  }
  let data = self.data
  let bits = self.spec.bits_per_sample
  let bps = self.bytes_per_sample
  let out : Array[Int32] = []
  let mut i = 0
  while i < count {
    let o = i * bps
    let value = match (bits, bps) {
      (8, 1) => data[o].to_int() - 128
      (16, 2) => {
        let u = data[o].to_int() | (data[o + 1].to_int() << 8)
        if u >= 0x8000 {
          u - 0x10000
        } else {
          u
        }
      }
      (24, 3) => {
        let u = data[o].to_int() |
          (data[o + 1].to_int() << 8) |
          (data[o + 2].to_int() << 16)
        if u >= 0x800000 {
          u - 0x1000000
        } else {
          u
        }
      }
      (24, 4) => {
        // Hound's read_le_i24_4: keep the low 24 bits, sign-extend bit 23,
        // ignore the fourth container byte.
        let u = data[o].to_int() |
          (data[o + 1].to_int() << 8) |
          (data[o + 2].to_int() << 16)
        if u >= 0x800000 {
          u - 0x1000000
        } else {
          u
        }
      }
      (32, 4) => {
        let u : Int64 = data[o].to_int64() |
          (data[o + 1].to_int64() << 8) |
          (data[o + 2].to_int64() << 16) |
          (data[o + 3].to_int64() << 24)
        if u >= 0x80000000L {
          (u - 0x100000000L).to_int()
        } else {
          u.to_int()
        }
      }
      _ => return Err(WavError::UnsupportedContainerLayout(bits, bps))
    }
    out.push(value)
    i = i + 1
  }
  Ok(out)
}

///|
/// Decode all interleaved samples of IEEE float data as `Double`.
///
/// 32-bit floats are widened exactly to `Double`; 64-bit floats are returned
/// losslessly. Fails with `InvalidSampleFormat` for integer data.
pub fn WavFile::decode_float(self : WavFile) -> Result[Array[Double], WavError] {
  if self.spec.sample_format != SampleFormat::Float {
    return Err(WavError::InvalidSampleFormat)
  }
  let count = match checked_sample_count(self, SampleFormat::Float) {
    Ok(n) => n
    Err(e) => return Err(e)
  }
  let data = self.data
  let bits = self.spec.bits_per_sample
  let bps = self.bytes_per_sample
  let out : Array[Double] = []
  let mut i = 0
  while i < count {
    let o = i * bps
    let value = if bits == 32 {
      let u : Int64 = data[o].to_int64() |
        (data[o + 1].to_int64() << 8) |
        (data[o + 2].to_int64() << 16) |
        (data[o + 3].to_int64() << 24)
      Float::reinterpret_from_uint(u.to_uint()).to_double()
    } else {
      let lo : Int64 = data[o].to_int64() |
        (data[o + 1].to_int64() << 8) |
        (data[o + 2].to_int64() << 16) |
        (data[o + 3].to_int64() << 24)
      let hi : Int64 = data[o + 4].to_int64() |
        (data[o + 5].to_int64() << 8) |
        (data[o + 6].to_int64() << 16) |
        (data[o + 7].to_int64() << 24)
      Int64::reinterpret_as_double(lo | (hi << 32))
    }
    out.push(value)
    i = i + 1
  }
  Ok(out)
}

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
// MoonBit port of the canonical writer in hound 3.5.1 (`src/write.rs`):
// `WavWriter::new_with_spec_ex`, `write_headers`, `write_waveformat`,
// `write_pcmwaveformat`, `write_waveformatextensible`, `channel_mask`,
// `update_header` and the sample encoders of `src/lib.rs` (`Sample::write*`).
// The whole-file `to_bytes` replaces the seek-back header update.

///|
/// Layout computed from a `WavSpec` and a container width.
priv struct LayoutPlan {
  /// `channels * bytes_per_sample` (fits u16).
  block_align : Int32
  /// `sample_rate * block_align` (fits u32).
  byte_rate : Int64
  /// Canonical format tag: 1 (PCM), 3 (IEEE float) or 0xFFFE (EXTENSIBLE).
  format_tag : Int32
  /// Channel mask that will actually be written (0 unless EXTENSIBLE).
  channel_mask : UInt32
  /// 44 bytes for a 16-byte PCMWAVEFORMAT header, 68 for EXTENSIBLE.
  header_len : Int32
}

///|
/// Validate a spec + container + channel mask and derive the canonical header
/// fields. This is the shared gate of `WavFile::new_with_layout`,
/// `from_int_samples`, `from_float_samples` and `to_bytes`.
fn plan_layout(
  spec : WavSpec,
  bytes_per_sample : Int32,
  channel_mask : UInt32,
) -> Result[LayoutPlan, WavError] {
  if spec.channels < 1 || spec.channels > 65535 {
    return Err(WavError::InvalidChannelCount(spec.channels))
  }
  if spec.sample_rate < 1 {
    return Err(WavError::InvalidSampleRate(spec.sample_rate.to_int64()))
  }
  if !bits_supported(spec.sample_format, spec.bits_per_sample) {
    return Err(WavError::UnsupportedSampleBits(spec.bits_per_sample))
  }
  if !layout_supported(
      spec.sample_format,
      spec.bits_per_sample,
      bytes_per_sample,
    ) {
    return Err(
      WavError::UnsupportedContainerLayout(
        spec.bits_per_sample,
        bytes_per_sample,
      ),
    )
  }
  // Supported layouts imply 1 <= bytes_per_sample <= 8, so the product fits
  // comfortably in Int.
  let block64 = spec.channels.to_int64() * bytes_per_sample.to_int64()
  if block64 > 65535L {
    return Err(WavError::BlockAlignOverflow(block64.to_int()))
  }
  let block_align = block64.to_int()
  let byte_rate = spec.sample_rate.to_int64() * block64
  if byte_rate > 0xFFFFFFFFL {
    return Err(WavError::ByteRateOverflow(byte_rate))
  }
  // Hound writes the older 16-byte PCMWAVEFORMAT header whenever it can
  // (two channels or fewer, and at most 16 bits per sample); everything else
  // uses WAVE_FORMAT_EXTENSIBLE with a 40-byte fmt chunk and cbSize 22.
  let extensible = spec.channels > 2 || spec.bits_per_sample > 16
  let format_tag = if extensible {
    WAVE_FORMAT_EXTENSIBLE
  } else if spec.sample_format == SampleFormat::Float {
    WAVE_FORMAT_IEEE_FLOAT
  } else {
    WAVE_FORMAT_PCM
  }
  let effective_mask = if extensible { channel_mask } else { 0U }
  let header_len = if extensible { 68 } else { 44 }
  let plan : LayoutPlan = {
    block_align,
    byte_rate,
    format_tag,
    channel_mask: effective_mask,
    header_len,
  }
  Ok(plan)
}

///|
/// Write a little-endian 16-bit header field (`0 <= value <= 65535`).
fn put_u16_le(buf : Buffer, value : Int32) -> Unit {
  buf.write_byte((value & 0xFF).to_byte())
  buf.write_byte(((value >> 8) & 0xFF).to_byte())
}

///|
/// Write a little-endian 32-bit header field (`0 <= value <= 2^32 - 1`).
fn put_u32_le(buf : Buffer, value : Int64) -> Unit {
  buf.write_byte((value & 0xFFL).to_int().to_byte())
  buf.write_byte(((value >> 8) & 0xFFL).to_int().to_byte())
  buf.write_byte(((value >> 16) & 0xFFL).to_int().to_byte())
  buf.write_byte(((value >> 24) & 0xFFL).to_int().to_byte())
}

///|
/// Write a KSDATAFORMAT_SUBTYPE GUID: `first` is 0x01 for PCM, 0x03 for IEEE
/// float. The remaining 15 bytes are identical for both.
fn put_subformat_guid(buf : Buffer, first : Int32) -> Unit {
  buf.write_byte(first.to_byte())
  buf.write_byte((0 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0x10 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0x80 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0xAA : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte((0x38 : Byte))
  buf.write_byte((0x9B : Byte))
  buf.write_byte((0x71 : Byte))
}

///|
/// Build a `WavFile` from raw sample bytes with the canonical container width
/// `bytes_per_sample = ceil(bits_per_sample / 8)` and hound's default channel
/// mask (`default_channel_mask(channels)`; only observable for EXTENSIBLE).
///
/// The data length must be a whole number of frames; a zero-length `data` is
/// a valid zero-frame file. Errors: `InvalidSampleFormat` is not used here;
/// invalid specs/data produce `InvalidChannelCount`, `InvalidSampleRate`,
/// `UnsupportedSampleBits`, `UnsupportedContainerLayout`,
/// `BlockAlignOverflow`, `ByteRateOverflow`, `IncompleteFrame`, or
/// `DataTooLarge`.
pub fn WavFile::new(spec : WavSpec, data : Bytes) -> Result[WavFile, WavError] {
  WavFile::new_with_layout(
    spec,
    data,
    (spec.bits_per_sample + 7) / 8,
    default_channel_mask(spec.channels),
  )
}

///|
/// Build a `WavFile` from raw sample bytes with an explicit container width
/// and EXTENSIBLE channel mask.
///
/// Use this for 24-in-4 (`spec.bits_per_sample == 24`,
/// `bytes_per_sample == 4`) and for a non-default `dwChannelMask` (e.g. 4
/// channels with `0x33`). Sample bytes are copied **verbatim**: the fourth
/// container byte of each 24-in-4 sample is preserved by `to_bytes` and
/// ignored on decode, matching hound's `read_le_i24_4`; only
/// `from_int_samples` writes a zero fourth byte when it constructs data.
/// For specs that encode as PCMWAVEFORMAT (channels <= 2 and bits <= 16) the
/// mask is not representable and is ignored (stored as 0, not written).
///
/// The canonical tag is chosen like hound's writer: tag 1 for PCM and tag 3
/// for IEEE float when `channels <= 2 && bits <= 16` (in practice only PCM
/// reaches this branch), otherwise tag 0xFFFE with a 40-byte fmt chunk,
/// `wValidBitsPerSample = spec.bits_per_sample`, container bits
/// `bytes_per_sample * 8`, and `cbSize = 22`.
pub fn WavFile::new_with_layout(
  spec : WavSpec,
  data : Bytes,
  bytes_per_sample : Int32,
  channel_mask : UInt32,
) -> Result[WavFile, WavError] {
  let plan = match plan_layout(spec, bytes_per_sample, channel_mask) {
    Ok(plan) => plan
    Err(e) => return Err(e)
  }
  if data.length() % plan.block_align != 0 {
    return Err(WavError::IncompleteFrame)
  }
  let pad = data.length() & 1
  let total = plan.header_len.to_int64() +
    data.length().to_int64() +
    pad.to_int64()
  if total > 2147483647L {
    return Err(WavError::DataTooLarge)
  }
  let frames = data.length() / plan.block_align
  let file : WavFile = {
    spec,
    data,
    frames,
    bytes_per_sample,
    format_tag: plan.format_tag,
    channel_mask: plan.channel_mask,
    fact_frames: None,
  }
  Ok(file)
}

///|
/// Whether an integer sample value fits in `bits` bits (two's complement).
fn int_sample_fits(value : Int32, bits : Int32) -> Bool {
  if bits == 8 {
    value >= -128 && value <= 127
  } else if bits == 16 {
    value >= -32768 && value <= 32767
  } else if bits == 24 {
    value >= -8388608 && value <= 8388607
  } else {
    // 32-bit values are represented by every MoonBit Int.
    true
  }
}

///|
/// Append the low `count` little-endian bytes of `value`.
fn write_low_bytes(buf : Buffer, value : Int32, count : Int32) -> Unit {
  let mut i = 0
  while i < count {
    buf.write_byte(((value >> (8 * i)) & 0xFF).to_byte())
    i = i + 1
  }
}

///|
/// Encode integer samples into raw little-endian sample data and wrap it in a
/// canonical `WavFile`.
///
/// This is the ergonomic replacement for hound's generic
/// `WavWriter::write_sample` loop: every sample is range checked against
/// `spec.bits_per_sample` (`SampleOutOfRange(index)`; hound's `TooWide`), then
/// written as 8-bit offset-binary, 16/24/32-bit two's complement. The number
/// of samples must be a multiple of `spec.channels` (`IncompleteFrame`).
///
/// `bytes_per_sample` defaults to `ceil(bits / 8)`; pass `bytes_per_sample=4`
/// for 24-in-4. `channel_mask` defaults to `default_channel_mask(channels)`
/// and only applies when the canonical header is EXTENSIBLE.
pub fn WavFile::from_int_samples(
  spec : WavSpec,
  samples : Array[Int32],
  bytes_per_sample? : Int32,
  channel_mask? : UInt32,
) -> Result[WavFile, WavError] {
  if spec.sample_format != SampleFormat::Int {
    return Err(WavError::InvalidSampleFormat)
  }
  if !bits_supported(SampleFormat::Int, spec.bits_per_sample) {
    return Err(WavError::UnsupportedSampleBits(spec.bits_per_sample))
  }
  let container = match bytes_per_sample {
    Some(b) => b
    None => (spec.bits_per_sample + 7) / 8
  }
  let mask = match channel_mask {
    Some(m) => m
    None => default_channel_mask(spec.channels)
  }
  if spec.channels < 1 {
    return Err(WavError::InvalidChannelCount(spec.channels))
  }
  if samples.length() % spec.channels != 0 {
    return Err(WavError::IncompleteFrame)
  }
  match plan_layout(spec, container, mask) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let buf = Buffer(capacity=samples.length() * container)
  let bits = spec.bits_per_sample
  let mut i = 0
  while i < samples.length() {
    let value = samples[i]
    if !int_sample_fits(value, bits) {
      return Err(WavError::SampleOutOfRange(i))
    }
    // 8-bit WAV is unsigned (offset binary); all wider integer formats are
    // little-endian two's complement. Masking to the significant bits also
    // implements hound's 24-in-4 zero padding of the fourth byte.
    let raw = if bits == 8 {
      value + 128
    } else if bits == 16 {
      value & 0xFFFF
    } else if bits == 24 {
      value & 0xFFFFFF
    } else {
      value
    }
    write_low_bytes(buf, raw, container)
    i = i + 1
  }
  WavFile::new_with_layout(spec, buf.to_bytes(), container, mask)
}

///|
/// Encode floating point samples (as `Double`) into raw IEEE 754 little-endian
/// sample data and wrap it in a canonical `WavFile`.
///
/// A 32-bit float spec converts each value to `Float` (round to nearest, as
/// hound's `f32` writer would); a 64-bit spec stores the `Double` losslessly.
/// `bytes_per_sample` is always 4 (float32) or 8 (float64); other values are
/// rejected with `UnsupportedContainerLayout`. `channel_mask` behaves as in
/// `from_int_samples`. The canonical header for any float spec is
/// EXTENSIBLE, because float32/64 exceeds 16 bits.
pub fn WavFile::from_float_samples(
  spec : WavSpec,
  samples : Array[Double],
  bytes_per_sample? : Int32,
  channel_mask? : UInt32,
) -> Result[WavFile, WavError] {
  if spec.sample_format != SampleFormat::Float {
    return Err(WavError::InvalidSampleFormat)
  }
  if !bits_supported(SampleFormat::Float, spec.bits_per_sample) {
    return Err(WavError::UnsupportedSampleBits(spec.bits_per_sample))
  }
  let container = match bytes_per_sample {
    Some(b) => b
    None => (spec.bits_per_sample + 7) / 8
  }
  let mask = match channel_mask {
    Some(m) => m
    None => default_channel_mask(spec.channels)
  }
  if spec.channels < 1 {
    return Err(WavError::InvalidChannelCount(spec.channels))
  }
  if samples.length() % spec.channels != 0 {
    return Err(WavError::IncompleteFrame)
  }
  match plan_layout(spec, container, mask) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let buf = Buffer(capacity=samples.length() * container)
  let mut i = 0
  while i < samples.length() {
    if spec.bits_per_sample == 32 {
      buf.write_float_le(Float::from_double(samples[i]))
    } else {
      buf.write_double_le(samples[i])
    }
    i = i + 1
  }
  WavFile::new_with_layout(spec, buf.to_bytes(), container, mask)
}

///|
/// Serialize `self` to a canonical RIFF/WAVE byte stream.
///
/// This is not a byte-preserving "re-encode the original container" operation:
/// trailing chunks, `fact`, list chunks, original fmt padding and the original
/// tag choice are not preserved. It is hound's writer layout:
///
/// * `channels <= 2 && bits <= 16`: 44-byte file with a 16-byte
///   PCMWAVEFORMAT fmt chunk (tag 1, or tag 3 for float);
/// * otherwise: 68-byte-prefix file with a 40-byte WAVE_FORMATEXTENSIBLE fmt
///   chunk, `cbSize = 22`, `wValidBitsPerSample = spec.bits_per_sample`,
///   container bits = `bytes_per_sample * 8`, and the channel mask (the
///   parsed EXTENSIBLE mask when `format_tag == 0xFFFE`, otherwise hound's
///   `default_channel_mask(channels)`).
///
/// Sample bytes are copied verbatim, so decoding the result yields identical
/// samples/spec/data. RIFF odd-length padding is emitted for the `data` chunk
/// (hound's writer does not emit it; see the verification report). The RIFF
/// size field is filled in from the actual serialized length. Errors mirror
/// `WavFile::new_with_layout` (`InvalidChannelCount`, `InvalidSampleRate`,
/// `UnsupportedSampleBits`, `UnsupportedContainerLayout`,
/// `BlockAlignOverflow`, `ByteRateOverflow`, `IncompleteFrame`,
/// `DataTooLarge`).
pub fn WavFile::to_bytes(self : WavFile) -> Result[Bytes, WavError] {
  // A parsed EXTENSIBLE file carries its mask. A parsed tag-1/tag-3 file has
  // channel_mask 0 because no mask exists in that header; when it is
  // re-encoded as EXTENSIBLE (e.g. tag-3 float32 -> canonical EXTENSIBLE) use
  // hound's default assignment rather than zero.
  let mask = if self.format_tag == WAVE_FORMAT_EXTENSIBLE {
    self.channel_mask
  } else {
    default_channel_mask(self.spec.channels)
  }
  let plan = match plan_layout(self.spec, self.bytes_per_sample, mask) {
    Ok(plan) => plan
    Err(e) => return Err(e)
  }
  if self.data.length() % plan.block_align != 0 {
    return Err(WavError::IncompleteFrame)
  }
  let data_len = self.data.length().to_int64()
  let pad = self.data.length() & 1
  let total = plan.header_len.to_int64() + data_len + pad.to_int64()
  if total > 2147483647L {
    return Err(WavError::DataTooLarge)
  }
  let riff_size = total - 8L
  let spec = self.spec
  let buf = Buffer(capacity=total.to_int())
  // RIFF header. The four-byte identifiers are written as their little-endian
  // 32-bit values, which yields the ASCII bytes in file order.
  put_u32_le(buf, FOURCC_RIFF)
  put_u32_le(buf, riff_size)
  put_u32_le(buf, FOURCC_WAVE)
  put_u32_le(buf, FOURCC_FMT)
  if plan.format_tag == WAVE_FORMAT_EXTENSIBLE {
    put_u32_le(buf, 40L)
    put_u16_le(buf, WAVE_FORMAT_EXTENSIBLE)
    put_u16_le(buf, spec.channels)
    put_u32_le(buf, spec.sample_rate.to_int64())
    put_u32_le(buf, plan.byte_rate)
    put_u16_le(buf, plan.block_align)
    put_u16_le(buf, self.bytes_per_sample * 8)
    put_u16_le(buf, 22)
    put_u16_le(buf, spec.bits_per_sample)
    put_u32_le(buf, plan.channel_mask.to_int64())
    if spec.sample_format == SampleFormat::Float {
      put_subformat_guid(buf, 0x03)
    } else {
      put_subformat_guid(buf, 0x01)
    }
  } else {
    put_u32_le(buf, 16L)
    put_u16_le(buf, plan.format_tag)
    put_u16_le(buf, spec.channels)
    put_u32_le(buf, spec.sample_rate.to_int64())
    put_u32_le(buf, plan.byte_rate)
    put_u16_le(buf, plan.block_align)
    put_u16_le(buf, spec.bits_per_sample)
  }
  put_u32_le(buf, FOURCC_DATA)
  put_u32_le(buf, data_len)
  buf.write_bytesview(self.data.exact_view())
  if pad == 1 {
    buf.write_byte((0 : Byte))
  }
  Ok(buf.to_bytes())
}

///|
/// Convenience wrapper: build a canonical `WavFile` from `spec` + raw sample
/// bytes and serialize it with `WavFile::to_bytes`.
pub fn encode_wav(spec : WavSpec, data : Bytes) -> Result[Bytes, WavError] {
  match WavFile::new(spec, data) {
    Err(e) => Err(e)
    Ok(file) => file.to_bytes()
  }
}

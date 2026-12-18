// Write-path verification for the WAV encoder.
//
// The vectors below are the same ones authored independently in
// tools/oracle/wav_oracle.py (`WRITE_CASES`). Each test builds a WavFile with
// `from_int_samples` / `from_float_samples`, serializes it, checks every
// metadata field and the decoded samples after re-parsing. The on-disk
// `testdata/wav/roundtrip/<name>` corpus is written by the corpus test in
// wav_samples_test.mbt (`write_roundtrip_file`); this suite stays in memory
// so the two suites neither race nor overwrite each other. The oracle's
// `--check` parses those files again and requires them to be byte-identical
// to its own canonical RIFF encoder output. `check_canonical_header`
// additionally checks the emitted header bytes directly (fmt length, tag,
// block align, byte rate, container bits, valid bits, cbSize, channel mask,
// GUID, data length and RIFF size).

///|
fn encode_case(file : @wav.WavFile, name : String) -> Bytes {
  let bytes = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes failed for " + name + ": " + e.describe())
  }
  bytes
}

///|
/// Assert that a fallible writer call failed with exactly `expected`.
/// `assert_eq` cannot be used on `Result[WavFile, WavError]` directly because
/// `WavFile` (which contains `Bytes`) has no `Eq`/`Debug` derive.
fn[T] expect_err(
  result : Result[T, @wav.WavError],
  expected : @wav.WavError,
) -> Unit raise {
  match result {
    Ok(_) => abort("expected error " + expected.describe() + ", but got Ok")
    Err(e) => assert_eq(e, expected)
  }
}

///|
fn u16_at(data : Bytes, offset : Int32) -> Int32 {
  data[offset].to_int() | (data[offset + 1].to_int() << 8)
}

///|
fn u32_at(data : Bytes, offset : Int32) -> Int32 {
  let lo = data[offset].to_int() |
    (data[offset + 1].to_int() << 8) |
    (data[offset + 2].to_int() << 16) |
    (data[offset + 3].to_int() << 24)
  lo
}

///|
/// Assert the canonical header layout emitted by `to_bytes`.
fn check_canonical_header(
  encoded : Bytes,
  channels : Int32,
  rate : Int32,
  bits : Int32,
  container : Int32,
  expect_tag : Int32,
  expect_mask : UInt32,
  format : @wav.SampleFormat,
  data_len : Int32,
) -> Unit raise {
  let header_len = if expect_tag == @wav.WAVE_FORMAT_EXTENSIBLE {
    68
  } else {
    44
  }
  let expected_total = header_len + data_len + (data_len & 1)
  assert_eq(encoded.length(), expected_total)
  assert_true(encoded[0:4].to_owned() == b"RIFF")
  assert_eq(u32_at(encoded, 4), expected_total - 8)
  assert_true(encoded[8:12].to_owned() == b"WAVE")
  assert_true(encoded[12:16].to_owned() == b"fmt ")
  let block_align = channels * container
  if expect_tag == @wav.WAVE_FORMAT_EXTENSIBLE {
    // 40-byte WAVEFORMATEXTENSIBLE fmt chunk.
    assert_eq(u32_at(encoded, 16), 40)
    assert_eq(u16_at(encoded, 20), 0xFFFE)
    assert_eq(u16_at(encoded, 22), channels)
    assert_eq(u32_at(encoded, 24), rate)
    assert_eq(u32_at(encoded, 28), rate * block_align)
    assert_eq(u16_at(encoded, 32), block_align)
    assert_eq(u16_at(encoded, 34), container * 8) // wBitsPerSample = container
    assert_eq(u16_at(encoded, 36), 22) // cbSize
    assert_eq(u16_at(encoded, 38), bits) // wValidBitsPerSample
    assert_eq(u32_at(encoded, 40), expect_mask.reinterpret_as_int())
    match format {
      @wav.SampleFormat::Int =>
        assert_true(encoded[44:60].to_owned() == guid_pcm())
      @wav.SampleFormat::Float =>
        assert_true(encoded[44:60].to_owned() == guid_float())
    }
    assert_true(encoded[60:64].to_owned() == b"data")
    assert_eq(u32_at(encoded, 64), data_len)
  } else {
    // 16-byte PCMWAVEFORMAT fmt chunk.
    assert_eq(u32_at(encoded, 16), 16)
    assert_eq(u16_at(encoded, 20), expect_tag)
    assert_eq(u16_at(encoded, 22), channels)
    assert_eq(u32_at(encoded, 24), rate)
    assert_eq(u32_at(encoded, 28), rate * block_align)
    assert_eq(u16_at(encoded, 32), block_align)
    assert_eq(u16_at(encoded, 34), bits)
    assert_true(encoded[36:40].to_owned() == b"data")
    assert_eq(u32_at(encoded, 40), data_len)
  }
  if data_len % 2 == 1 {
    assert_eq(encoded[encoded.length() - 1].to_int(), 0)
  }
}

///|
/// Build one integer write case, verify it end to end, and write the bytes.
fn int_case(
  name : String,
  channels : Int32,
  rate : Int32,
  bits : Int32,
  container : Int32,
  samples : Array[Int32],
  expect_tag : Int32,
  expect_mask : UInt32,
  expect_size : Int32,
  channel_mask? : UInt32,
) -> Unit raise {
  let spec : @wav.WavSpec = {
    channels,
    sample_rate: rate,
    bits_per_sample: bits,
    sample_format: @wav.SampleFormat::Int,
  }
  let default_container = (bits + 7) / 8
  let built = match (channel_mask, container == default_container) {
    (None, true) => @wav.WavFile::from_int_samples(spec, samples)
    (None, false) =>
      @wav.WavFile::from_int_samples(spec, samples, bytes_per_sample=container)
    (Some(mask), true) =>
      @wav.WavFile::from_int_samples(spec, samples, channel_mask=mask)
    (Some(mask), false) =>
      @wav.WavFile::from_int_samples(
        spec,
        samples,
        bytes_per_sample=container,
        channel_mask=mask,
      )
  }
  let file = match built {
    Ok(f) => f
    Err(e) => abort(name + ": from_int_samples failed: " + e.describe())
  }
  let data_len = samples.length() * container
  assert_eq(file.spec, spec)
  assert_eq(file.frames, samples.length() / channels)
  assert_eq(file.bytes_per_sample, container)
  assert_eq(file.data.length(), data_len)
  assert_eq(file.format_tag, expect_tag)
  assert_eq(file.channel_mask, expect_mask)
  assert_true(file.fact_frames is None)
  assert_eq(file.block_align(), channels * container)
  assert_eq(file.sample_count(), samples.length())
  assert_eq(fnv1a32(file.data), data_fnv(name))
  expect_samples_i(int_samples(file), samples)

  let encoded = encode_case(file, name)
  assert_eq(encoded.length(), expect_size)
  check_canonical_header(
    encoded,
    channels,
    rate,
    bits,
    container,
    expect_tag,
    expect_mask,
    @wav.SampleFormat::Int,
    data_len,
  )
  // Canonical bytes parse back to the same spec and the same samples.
  let parsed = parse_ok(encoded)
  assert_eq(parsed.spec, spec)
  assert_eq(parsed.frames, file.frames)
  assert_eq(parsed.bytes_per_sample, container)
  assert_eq(parsed.format_tag, expect_tag)
  assert_eq(parsed.channel_mask, expect_mask)
  assert_true(parsed.data == file.data)
  expect_samples_i(int_samples(parsed), samples)
  // Re-encoding the parsed file is a fixed point.
  match parsed.to_bytes() {
    Ok(again) => assert_true(again == encoded)
    Err(e) => abort(name + ": second to_bytes failed: " + e.describe())
  }
}

///|
/// Build one floating-point write case, verify it end to end, and write it.
fn float_case(
  name : String,
  channels : Int32,
  rate : Int32,
  bits : Int32,
  container : Int32,
  samples : Array[Double],
  expect_tag : Int32,
  expect_mask : UInt32,
  expect_size : Int32,
  channel_mask? : UInt32,
) -> Unit raise {
  let spec : @wav.WavSpec = {
    channels,
    sample_rate: rate,
    bits_per_sample: bits,
    sample_format: @wav.SampleFormat::Float,
  }
  let default_container = (bits + 7) / 8
  let built = match (channel_mask, container == default_container) {
    (None, true) => @wav.WavFile::from_float_samples(spec, samples)
    (None, false) =>
      @wav.WavFile::from_float_samples(
        spec,
        samples,
        bytes_per_sample=container,
      )
    (Some(mask), true) =>
      @wav.WavFile::from_float_samples(spec, samples, channel_mask=mask)
    (Some(mask), false) =>
      @wav.WavFile::from_float_samples(
        spec,
        samples,
        bytes_per_sample=container,
        channel_mask=mask,
      )
  }
  let file = match built {
    Ok(f) => f
    Err(e) => abort(name + ": from_float_samples failed: " + e.describe())
  }
  let data_len = samples.length() * container
  assert_eq(file.spec, spec)
  assert_eq(file.frames, samples.length() / channels)
  assert_eq(file.bytes_per_sample, container)
  assert_eq(file.data.length(), data_len)
  assert_eq(file.format_tag, expect_tag)
  assert_eq(file.channel_mask, expect_mask)
  assert_eq(fnv1a32(file.data), data_fnv(name))
  expect_samples_f(float_samples(file), samples)

  let encoded = encode_case(file, name)
  assert_eq(encoded.length(), expect_size)
  check_canonical_header(
    encoded,
    channels,
    rate,
    bits,
    container,
    expect_tag,
    expect_mask,
    @wav.SampleFormat::Float,
    data_len,
  )
  let parsed = parse_ok(encoded)
  assert_eq(parsed.spec, spec)
  assert_eq(parsed.frames, file.frames)
  assert_eq(parsed.bytes_per_sample, container)
  assert_eq(parsed.format_tag, expect_tag)
  assert_eq(parsed.channel_mask, expect_mask)
  assert_true(parsed.data == file.data)
  expect_samples_f(float_samples(parsed), samples)
  match parsed.to_bytes() {
    Ok(again) => assert_true(again == encoded)
    Err(e) => abort(name + ": second to_bytes failed: " + e.describe())
  }
}

///|
/// Expected FNV-1a of the raw sample bytes for each write case. These are
/// emitted by tools/oracle/wav_oracle.py (`write_cases[].data_fnv1a32`); the
/// oracle's `--check` verifies the bytes in testdata/wav/roundtrip/.
fn data_fnv(name : String) -> UInt32 {
  if name == "pcm16_mono.wav" {
    0x8F37057EU
  } else if name == "pcm16_stereo.wav" {
    0x16101C32U
  } else if name == "pcm8_mono_odd.wav" {
    0xB0EECB36U
  } else if name == "pcm8_stereo.wav" {
    0x040A958CU
  } else if name == "pcm24_mono_ext.wav" {
    0x2B6E1103U
  } else if name == "pcm24_in4_stereo_ext.wav" {
    0x3DE182B7U
  } else if name == "pcm32_stereo_ext.wav" {
    0x3C38E989U
  } else if name == "pcm16_4ch_ext_mask0x33.wav" {
    0x16101C32U
  } else if name == "pcm16_3ch_ext_defaultmask.wav" {
    0xCE142BC0U
  } else if name == "pcm8_3ch_ext.wav" {
    0x05A21A3AU
  } else if name == "float32_mono_ext.wav" {
    0x2393C2A7U
  } else if name == "float32_stereo_ext.wav" {
    0x99F2CE42U
  } else if name == "float64_stereo_ext.wav" {
    0x020EA568U
  } else if name == "float64_mono_ext.wav" {
    0x8F3FE194U
  } else {
    abort("no expected data FNV for " + name)
  }
}

///|
test "write: 16-bit PCM mono (plain 44-byte PCMWAVEFORMAT)" {
  int_case("pcm16_mono.wav", 1, 44100, 16, 2, [2, -3, 5, -7], 1, 0U, 52)
}

///|
test "write: 16-bit PCM stereo (plain fmt, interleaved frames)" {
  int_case(
    "pcm16_stereo.wav",
    2,
    44100,
    16,
    2,
    [2, -3, 5, -7, 11, -13, 17, -19],
    1,
    0U,
    60,
  )
}

///|
test "write: 8-bit PCM mono, odd data length gets a RIFF pad byte" {
  int_case("pcm8_mono_odd.wav", 1, 8000, 8, 1, [-128, 0, 127], 1, 0U, 48)
}

///|
test "write: 8-bit PCM stereo (offset-binary encoding, negative values)" {
  int_case(
    "pcm8_stereo.wav",
    2,
    11025,
    8,
    1,
    [-128, -53, 89, 127, 0, -1, 1, 64],
    1,
    0U,
    52,
  )
}

///|
test "write: 24-bit PCM mono becomes EXTENSIBLE (valid bits 24, container 24)" {
  int_case(
    "pcm24_mono_ext.wav",
    1,
    48000,
    24,
    3,
    [-17, 4194319, -6291437, 8355817],
    0xFFFE,
    1U,
    80,
  )
}

///|
test "write: 24-in-4 stereo EXTENSIBLE (valid bits 24, container 32)" {
  int_case(
    "pcm24_in4_stereo_ext.wav",
    2,
    48000,
    24,
    4,
    [-96, 23052, 8388607, -8360672],
    0xFFFE,
    3U,
    84,
  )
}

///|
test "write: 32-bit PCM stereo EXTENSIBLE (signed extremes)" {
  int_case(
    "pcm32_stereo_ext.wav",
    2,
    48000,
    32,
    4,
    [19, -229373, 33587161, -2147483497],
    0xFFFE,
    3U,
    84,
  )
}

///|
test "write: 4-channel 16-bit PCM EXTENSIBLE with explicit channelMask 0x33" {
  // 0x33 = FL | FR | BL | BR, deliberately different from the default 0x0F
  // for four channels.
  int_case(
    "pcm16_4ch_ext_mask0x33.wav",
    4,
    44100,
    16,
    2,
    [2, -3, 5, -7, 11, -13, 17, -19],
    0xFFFE,
    0x33U,
    84,
    channel_mask=0x33U,
  )
}

///|
test "write: 3-channel 16-bit PCM gets EXTENSIBLE and the default mask 0x7" {
  // channels > 2 forces EXTENSIBLE even though bits <= 16; the mask is
  // default_channel_mask(3) = 0b111.
  int_case(
    "pcm16_3ch_ext_defaultmask.wav",
    3,
    44100,
    16,
    2,
    [1, 2, 3, -1, -2, -3, 32767, -32768, 0, 100, -100, 7],
    0xFFFE,
    0x7U,
    92,
  )
}

///|
test "write: 3-channel 8-bit PCM gets EXTENSIBLE (container bits 8, valid bits 8)" {
  int_case(
    "pcm8_3ch_ext.wav",
    3,
    22050,
    8,
    1,
    [-128, 0, 127, 1, -1, 64],
    0xFFFE,
    0x7U,
    74,
  )
}

///|
test "write: float32 mono EXTENSIBLE (GUID 3, valid bits 32)" {
  float_case(
    "float32_mono_ext.wav",
    1,
    44100,
    32,
    4,
    [2.0, 3.0, -16411.0, 1019.0],
    0xFFFE,
    1U,
    84,
  )
}

///|
test "write: float32 stereo EXTENSIBLE with mask 0x3" {
  float_case(
    "float32_stereo_ext.wav",
    2,
    48000,
    32,
    4,
    [0.25, -0.5, 1.0, -1.0, 0.0, 0.125, -0.125, 3.5],
    0xFFFE,
    3U,
    100,
  )
}

///|
test "write: float64 stereo EXTENSIBLE (extension: 64-bit float)" {
  float_case(
    "float64_stereo_ext.wav",
    2,
    96000,
    64,
    8,
    [0.25, -0.5, 1.0, -1.0, 0.125, -0.125, 3.5, 100.25],
    0xFFFE,
    3U,
    132,
  )
}

///|
test "write: float64 mono EXTENSIBLE (extension: 64-bit float)" {
  float_case(
    "float64_mono_ext.wav",
    1,
    44100,
    64,
    8,
    [2.0, 3.0, -16411.5, 1019.0],
    0xFFFE,
    1U,
    100,
  )
}

///|
test "write: 24-in-4 stereo output is byte-identical to hound's sample" {
  // hound's `s24_wav_write` test asserts the same equality for
  // WavWriter::new_with_spec_ex with bytes_per_sample 4. This is the
  // strongest single write check: header and samples match a real file.
  let spec : @wav.WavSpec = {
    channels: 2,
    sample_rate: 48000,
    bits_per_sample: 24,
    sample_format: @wav.SampleFormat::Int,
  }
  let file = match
    @wav.WavFile::from_int_samples(
      spec,
      [-96, 23052, 8388607, -8360672],
      bytes_per_sample=4,
    ) {
    Ok(f) => f
    Err(e) => abort("from_int_samples: " + e.describe())
  }
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  let expected = fixture("waveformatextensible-24bit-4byte-48kHz-stereo.wav")
  assert_true(encoded == expected)
  assert_eq(encoded.length(), 84)
}

///|
test "write: encode_wav and WavFile::new agree with from_int_samples" {
  let spec : @wav.WavSpec = {
    channels: 1,
    sample_rate: 44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  let raw = concat([le16(2), le16(-3), le16(5), le16(-7)])
  let via_new = match @wav.WavFile::new(spec, raw) {
    Ok(f) => f
    Err(e) => abort("new: " + e.describe())
  }
  let via_samples = match @wav.WavFile::from_int_samples(spec, [2, -3, 5, -7]) {
    Ok(f) => f
    Err(e) => abort("from_int_samples: " + e.describe())
  }
  assert_eq(via_new.spec, via_samples.spec)
  assert_true(via_new.data == via_samples.data)
  let from_new = match via_new.to_bytes() {
    Ok(b) => b
    Err(e) => abort("new.to_bytes: " + e.describe())
  }
  let from_samples = match via_samples.to_bytes() {
    Ok(b) => b
    Err(e) => abort("samples.to_bytes: " + e.describe())
  }
  let from_encode = match @wav.encode_wav(spec, raw) {
    Ok(b) => b
    Err(e) => abort("encode_wav: " + e.describe())
  }
  assert_true(from_new == from_samples)
  assert_true(from_new == from_encode)
  assert_eq(from_new.length(), 52)
  expect_samples_i(int_samples(parse_ok(from_new)), [2, -3, 5, -7])
}

///|
test "write: channel_mask is ignored (stored as 0) when the canonical fmt is not EXTENSIBLE" {
  let spec : @wav.WavSpec = {
    channels: 2,
    sample_rate: 44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  let raw = concat([le16(2), le16(-3), le16(5), le16(-7)])
  let file = match @wav.WavFile::new_with_layout(spec, raw, 2, 0x33U) {
    Ok(f) => f
    Err(e) => abort("new_with_layout: " + e.describe())
  }
  assert_eq(file.format_tag, 1)
  assert_eq(file.channel_mask, 0U)
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  assert_eq(encoded.length(), 52)
  assert_eq(parse_ok(encoded).channel_mask, 0U)
}

///|
test "write error: integer samples outside the bit-depth range report SampleOutOfRange" {
  let spec8 : @wav.WavSpec = {
    channels: 1,
    sample_rate: 8000,
    bits_per_sample: 8,
    sample_format: @wav.SampleFormat::Int,
  }
  // Index 1 is the offending value in each case.
  expect_err(
    @wav.WavFile::from_int_samples(spec8, [0, 128]),
    @wav.WavError::SampleOutOfRange(1),
  )
  expect_err(
    @wav.WavFile::from_int_samples(spec8, [0, -129]),
    @wav.WavError::SampleOutOfRange(1),
  )
  // 127 and -128 are the valid 8-bit extremes and encode successfully.
  assert_true(@wav.WavFile::from_int_samples(spec8, [127, -128]) is Ok(_))
  let spec16 : @wav.WavSpec = {
    channels: 1,
    sample_rate: 8000,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(spec16, [0, 0, 32768]),
    @wav.WavError::SampleOutOfRange(2),
  )
  expect_err(
    @wav.WavFile::from_int_samples(spec16, [-32769]),
    @wav.WavError::SampleOutOfRange(0),
  )
  let spec24 : @wav.WavSpec = {
    channels: 1,
    sample_rate: 8000,
    bits_per_sample: 24,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(spec24, [8388608]),
    @wav.WavError::SampleOutOfRange(0),
  )
  expect_err(
    @wav.WavFile::from_int_samples(spec24, [-8388609]),
    @wav.WavError::SampleOutOfRange(0),
  )
  assert_true(
    @wav.WavFile::from_int_samples(spec24, [8388607, -8388608]) is Ok(_),
  )
  // 32-bit Int samples always fit.
  let spec32 : @wav.WavSpec = {
    channels: 1,
    sample_rate: 8000,
    bits_per_sample: 32,
    sample_format: @wav.SampleFormat::Int,
  }
  assert_true(
    @wav.WavFile::from_int_samples(spec32, [-2147483648, 2147483647]) is Ok(_),
  )
}

///|
test "write error: incomplete frames and invalid specs are rejected" {
  let spec16 : @wav.WavSpec = {
    channels: 2,
    sample_rate: 44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  // 3 samples for 2 channels.
  expect_err(
    @wav.WavFile::from_int_samples(spec16, [1, 2, 3]),
    @wav.WavError::IncompleteFrame,
  )
  // Raw data with a partial frame.
  expect_err(
    @wav.WavFile::new(spec16, b"\x01\x02\x03"),
    @wav.WavError::IncompleteFrame,
  )
  // Zero channels.
  let zero_channels : @wav.WavSpec = {
    channels: 0,
    sample_rate: 44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(zero_channels, []),
    @wav.WavError::InvalidChannelCount(0),
  )
  // More channels than the u16 header field can represent.
  let too_many : @wav.WavSpec = {
    channels: 70000,
    sample_rate: 44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(too_many, []),
    @wav.WavError::InvalidChannelCount(70000),
  )
  // Zero / negative sample rate.
  let zero_rate : @wav.WavSpec = {
    channels: 1,
    sample_rate: 0,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(zero_rate, []),
    @wav.WavError::InvalidSampleRate(0L),
  )
  let neg_rate : @wav.WavSpec = {
    channels: 1,
    sample_rate: -44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(neg_rate, []),
    @wav.WavError::InvalidSampleRate(-44100L),
  )
  // Unsupported bit depths for each format.
  let bits20 : @wav.WavSpec = {
    channels: 1,
    sample_rate: 44100,
    bits_per_sample: 20,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(bits20, []),
    @wav.WavError::UnsupportedSampleBits(20),
  )
  let float16 : @wav.WavSpec = {
    channels: 1,
    sample_rate: 44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Float,
  }
  expect_err(
    @wav.WavFile::from_float_samples(float16, [0.0]),
    @wav.WavError::UnsupportedSampleBits(16),
  )
  // Wrong sample format for the chosen constructor.
  expect_err(
    @wav.WavFile::from_int_samples(
      @wav.WavSpec::{
        channels: 1,
        sample_rate: 44100,
        bits_per_sample: 32,
        sample_format: @wav.SampleFormat::Float,
      },
      [1],
    ),
    @wav.WavError::InvalidSampleFormat,
  )
  expect_err(
    @wav.WavFile::from_float_samples(
      @wav.WavSpec::{
        channels: 1,
        sample_rate: 44100,
        bits_per_sample: 16,
        sample_format: @wav.SampleFormat::Int,
      },
      [1.0],
    ),
    @wav.WavError::InvalidSampleFormat,
  )
  // Unsupported container layout: 16 bits in a 4-byte container, and float32
  // in an 8-byte container (only 24-in-4 is allowed to be wider than bits).
  expect_err(
    @wav.WavFile::from_int_samples(
      @wav.WavSpec::{
        channels: 1,
        sample_rate: 8000,
        bits_per_sample: 16,
        sample_format: @wav.SampleFormat::Int,
      },
      [1],
      bytes_per_sample=4,
    ),
    @wav.WavError::UnsupportedContainerLayout(16, 4),
  )
  expect_err(
    @wav.WavFile::from_float_samples(
      @wav.WavSpec::{
        channels: 1,
        sample_rate: 8000,
        bits_per_sample: 32,
        sample_format: @wav.SampleFormat::Float,
      },
      [1.0],
      bytes_per_sample=8,
    ),
    @wav.WavError::UnsupportedContainerLayout(32, 8),
  )
}

///|
test "write error: block_align and byte_rate overflow checks" {
  // 65535 channels * 2 bytes = 131070 > 65535: does not fit the u16
  // nBlockAlign field.
  let too_wide : @wav.WavSpec = {
    channels: 65535,
    sample_rate: 8000,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(too_wide, []),
    @wav.WavError::BlockAlignOverflow(131070),
  )
  // 2 channels * 2 bytes * 2,000,000,000 Hz = 8,000,000,000 > 2^32 - 1: does
  // not fit the u32 nAvgBytesPerSec field.
  let too_fast : @wav.WavSpec = {
    channels: 2,
    sample_rate: 2000000000,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  expect_err(
    @wav.WavFile::from_int_samples(too_fast, []),
    @wav.WavError::ByteRateOverflow(8000000000L),
  )
}

///|
test "write/read: float64 special values survive bit-exactly through data (including -0.0)" {
  // Float samples travel as raw bits, so infinities and negative zero must
  // survive encode -> parse -> decode. (NaN is not compared with ==; the
  // oracle's byte equality covers arbitrary bit patterns.)
  let spec : @wav.WavSpec = {
    channels: 1,
    sample_rate: 8000,
    bits_per_sample: 64,
    sample_format: @wav.SampleFormat::Float,
  }
  let values : Array[Double] = [0.0, -0.0, 1.0e300, -1.0e300, 1.0e-300]
  let file = match @wav.WavFile::from_float_samples(spec, values) {
    Ok(f) => f
    Err(e) => abort("from_float_samples: " + e.describe())
  }
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  let decoded = float_samples(parse_ok(encoded))
  assert_eq(decoded.length(), 5)
  assert_eq(decoded[0], 0.0)
  assert_eq(decoded[1], 0.0)
  assert_eq(decoded[2], 1.0e300)
  assert_eq(decoded[3], -1.0e300)
  assert_eq(decoded[4], 1.0e-300)
  // Raw bytes: negative zero is 0x8000000000000000 (little-endian: 00..00 80).
  assert_eq(file.data[8].to_int(), 0)
  assert_eq(file.data[15].to_int(), 128) // Byte 0x80 = 128 as an unsigned byte
}

///|
test "write/read: public-struct invariants are re-checked at encode/decode time" {
  // WavFile's fields are public, so a caller can build an inconsistent value
  // with a struct literal. to_bytes and decode_* must fail closed rather than
  // trust it.
  let spec : @wav.WavSpec = {
    channels: 1,
    sample_rate: 44100,
    bits_per_sample: 16,
    sample_format: @wav.SampleFormat::Int,
  }
  let bad : @wav.WavFile = {
    spec,
    data: b"\x01\x02\x03",
    frames: 1,
    bytes_per_sample: 2,
    format_tag: 1,
    channel_mask: 0U,
    fact_frames: None,
  }
  expect_err(bad.to_bytes(), @wav.WavError::IncompleteFrame)
  expect_err(bad.decode_int(), @wav.WavError::DataNotMultipleOfChannels)
  let bad_spec : @wav.WavSpec = {
    channels: 1,
    sample_rate: 44100,
    bits_per_sample: 20,
    sample_format: @wav.SampleFormat::Int,
  }
  let bad2 : @wav.WavFile = {
    spec: bad_spec,
    data: b"\x00\x00\x00",
    frames: 1,
    bytes_per_sample: 3,
    format_tag: 1,
    channel_mask: 0U,
    fact_frames: None,
  }
  expect_err(bad2.to_bytes(), @wav.WavError::UnsupportedSampleBits(20))
  expect_err(bad2.decode_int(), @wav.WavError::UnsupportedSampleBits(20))
}

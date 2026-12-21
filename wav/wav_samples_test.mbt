// Sample-driven verification of the WAV reader against the pinned hound
// 3.5.1 test corpus (reference/hound-src/testsamples, Apache-2.0; bundled license:
// LICENSES/ruuda-hound-Apache-2.0.txt).
//
// Every fixture is parsed from testdata/wav/ (a byte-identical copy) and
// checked field by field against the independent oracle output in
// testdata/wav/expected.json. Expected sample values for the small files are
// the exact values asserted by hound's own tests in src/read.rs; pop.wav's
// values, the data offsets and the FNV-1a hashes come from
// tools/oracle/wav_oracle.py. `--check` on the oracle reconciles expected.json
// with the fixtures themselves.

///|
fn fixture(name : String) -> Bytes {
  let path = "testdata/wav/" + name
  @fs.read_file_to_bytes(path) catch {
    _ => abort("cannot read fixture " + path)
  }
}

///|
fn parse_ok(bytes : Bytes) -> @wav.WavFile {
  match @wav.WavFile::parse(bytes) {
    Ok(file) => file
    Err(e) => abort("expected a valid WAV, got: " + e.describe())
  }
}

///|
fn parse_err(bytes : Bytes) -> @wav.WavError {
  match @wav.WavFile::parse(bytes) {
    Ok(_) => abort("expected WAV parse to fail, but it succeeded")
    Err(e) => e
  }
}

///|
/// FNV-1a 32-bit over the raw sample bytes. The oracle computes the same
/// function over the `data` payload it locates independently.
fn fnv1a32(data : Bytes) -> UInt32 {
  let mut h = 2166136261U
  let mut i = 0
  while i < data.length() {
    h = (h ^ data[i].to_uint()) * 16777619U
    i = i + 1
  }
  h
}

///|
fn int_samples(file : @wav.WavFile) -> Array[Int32] {
  match file.decode_int() {
    Ok(samples) => samples
    Err(e) => abort("decode_int failed: " + e.describe())
  }
}

///|
fn float_samples(file : @wav.WavFile) -> Array[Double] {
  match file.decode_float() {
    Ok(samples) => samples
    Err(e) => abort("decode_float failed: " + e.describe())
  }
}

///|
/// Assert the metadata shared by every integer fixture and the invariants
/// that tie `data`, `frames`, `bytes_per_sample` and the spec together.
fn expect_int(
  file : @wav.WavFile,
  channels : Int32,
  sample_rate : Int32,
  bits : Int32,
  format_tag : Int32,
  bytes_per_sample : Int32,
  frames : Int32,
  channel_mask : UInt32,
) -> Unit raise {
  assert_eq(file.spec.channels, channels)
  assert_eq(file.spec.sample_rate, sample_rate)
  assert_eq(file.spec.bits_per_sample, bits)
  match file.spec.sample_format {
    @wav.SampleFormat::Int => ()
    @wav.SampleFormat::Float => abort("expected SampleFormat::Int")
  }
  assert_eq(file.format_tag, format_tag)
  assert_eq(file.bytes_per_sample, bytes_per_sample)
  assert_eq(file.frames, frames)
  assert_eq(file.channel_mask, channel_mask)
  assert_eq(file.block_align(), channels * bytes_per_sample)
  assert_eq(file.sample_count(), frames * channels)
  assert_eq(file.data.length(), frames * channels * bytes_per_sample)
  assert_eq(file.is_extensible(), format_tag == @wav.WAVE_FORMAT_EXTENSIBLE)
}

///|
fn expect_float(
  file : @wav.WavFile,
  channels : Int32,
  sample_rate : Int32,
  bits : Int32,
  format_tag : Int32,
  bytes_per_sample : Int32,
  frames : Int32,
  channel_mask : UInt32,
) -> Unit raise {
  assert_eq(file.spec.channels, channels)
  assert_eq(file.spec.sample_rate, sample_rate)
  assert_eq(file.spec.bits_per_sample, bits)
  match file.spec.sample_format {
    @wav.SampleFormat::Float => ()
    @wav.SampleFormat::Int => abort("expected SampleFormat::Float")
  }
  assert_eq(file.format_tag, format_tag)
  assert_eq(file.bytes_per_sample, bytes_per_sample)
  assert_eq(file.frames, frames)
  assert_eq(file.channel_mask, channel_mask)
  assert_eq(file.block_align(), channels * bytes_per_sample)
  assert_eq(file.sample_count(), frames * channels)
  assert_eq(file.data.length(), frames * channels * bytes_per_sample)
  assert_eq(file.is_extensible(), format_tag == @wav.WAVE_FORMAT_EXTENSIBLE)
}

///|
/// Assert that the parsed payload is exactly the declared data slice of the
/// original file (oracle: data_offset / data_length) and that its FNV-1a hash
/// agrees with the oracle.
fn expect_payload(
  file : @wav.WavFile,
  bytes : Bytes,
  data_offset : Int32,
  data_length : Int32,
  expected_fnv : UInt32,
) -> Unit raise {
  assert_eq(file.data.length(), data_length)
  let expected = bytes[data_offset:data_offset + data_length].to_owned()
  assert_true(file.data == expected)
  assert_eq(fnv1a32(file.data), expected_fnv)
}

///|
/// Exact expected sample arrays for the small fixtures (from hound's tests)
/// and for pop.wav (from tools/oracle/wav_oracle.py).
fn expect_samples_i(
  samples : Array[Int32],
  expected : Array[Int32],
) -> Unit raise {
  assert_eq(samples.length(), expected.length())
  let mut i = 0
  while i < expected.length() {
    assert_eq(samples[i], expected[i])
    i = i + 1
  }
}

///|
fn expect_samples_f(
  samples : Array[Double],
  expected : Array[Double],
) -> Unit raise {
  assert_eq(samples.length(), expected.length())
  let mut i = 0
  while i < expected.length() {
    assert_eq(samples[i], expected[i])
    i = i + 1
  }
}

///|
test "fixture nonstandard-01.wav: 40-byte PCM fmt chunk, 24-bit stereo" {
  let bytes = fixture("nonstandard-01.wav")
  let file = parse_ok(bytes)
  // Tag 1 with a 40-byte fmt chunk and 24 bits (WAVEFORMATEX would not allow
  // 24); 2 channels, 3-byte container, one frame. Hound accepts this
  // nonstandard header and so must the port.
  expect_int(file, 2, 48000, 24, 1, 3, 1, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 802, 6, 0x7F77879DU)
  expect_samples_i(int_samples(file), [0, 0])
}

///|
test "fixture nonstandard-02.wav: EXTENSIBLE valid-bits 0 falls back to 32" {
  let bytes = fixture("nonstandard-02.wav")
  let file = parse_ok(bytes)
  // wValidBitsPerSample is 0, so the effective depth is the container's
  // wBitsPerSample (32); the SubFormat GUID selects integer PCM.
  expect_int(file, 2, 48000, 32, 0xFFFE, 4, 2, 3U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 68, 16, 0x3C38E989U)
  expect_samples_i(int_samples(file), [19, -229373, 33587161, -2147483497])
}

///|
test "fixture pcmwaveformat-16bit-44100Hz-mono-extra.wav: skips LIST chunk" {
  let bytes = fixture("pcmwaveformat-16bit-44100Hz-mono-extra.wav")
  let file = parse_ok(bytes)
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 78, 8, 0x8F37057EU)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
}

///|
test "fixture pcmwaveformat-16bit-44100Hz-mono.wav: hound's canonical four samples" {
  let bytes = fixture("pcmwaveformat-16bit-44100Hz-mono.wav")
  let file = parse_ok(bytes)
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 44, 8, 0x8F37057EU)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
}

///|
test "fixture pcmwaveformat-24bit-4byte-48kHz-stereo.wav: 24-in-4 via tag 1" {
  let bytes = fixture("pcmwaveformat-24bit-4byte-48kHz-stereo.wav")
  let file = parse_ok(bytes)
  // A PCMWAVEFORMAT (16-byte fmt) with 24 significant bits in a 4-byte
  // container, as written by arecord; sign extension comes from bit 23.
  expect_int(file, 2, 48000, 24, 1, 4, 2, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 44, 16, 0x3DE182B7U)
  expect_samples_i(int_samples(file), [-96, 23052, 8388607, -8360672])
}

///|
test "fixture pcmwaveformat-8bit-44100Hz-mono.wav: 8-bit offset binary" {
  let bytes = fixture("pcmwaveformat-8bit-44100Hz-mono.wav")
  let file = parse_ok(bytes)
  expect_int(file, 1, 44100, 8, 1, 1, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 44, 4, 0x117B7135U)
  // 8-bit WAV stores unsigned values; hound (and this port) expose
  // value - 128 as a signed sample, so byte 147 is 19 and byte 1 is -127.
  expect_samples_i(int_samples(file), [19, -53, 89, -127])
  assert_eq(bytes[44].to_int(), 147)
  assert_eq(bytes[47].to_int(), 1)
}

///|
test "fixture pop.wav: 100 frames of EXTENSIBLE 16-bit mono PCM" {
  let bytes = fixture("pop.wav")
  let file = parse_ok(bytes)
  expect_int(file, 1, 44100, 16, 0xFFFE, 2, 100, 1U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 68, 200, 0x2B94F4A6U)
  let samples = int_samples(file)
  assert_eq(samples.length(), 100)
  expect_samples_i(samples[:12].to_owned(), [
    0, 2052, 4097, 6126, 8130, 10103, 12036, 13921, 15752, 17521, 19222, 20846,
  ])
  expect_samples_i(samples[92:100].to_owned(), [
    -16160, -14343, -12469, -10546, -8582, -6584, -4560, -2518,
  ])
  let mut max = samples[0]
  let mut min = samples[0]
  let mut i = 0
  while i < samples.length() {
    if samples[i] > max {
      max = samples[i]
    }
    if samples[i] < min {
      min = samples[i]
    }
    i = i + 1
  }
  assert_eq(max, 32766)
  assert_eq(min, -32765)
}

///|
test "fixture waveformatex-16bit-44100Hz-mono-extra.wav: skips LIST chunk" {
  let bytes = fixture("waveformatex-16bit-44100Hz-mono-extra.wav")
  let file = parse_ok(bytes)
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 80, 8, 0x8F37057EU)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
}

///|
test "fixture waveformatex-16bit-44100Hz-mono.wav: 18-byte WAVEFORMATEX fmt" {
  let bytes = fixture("waveformatex-16bit-44100Hz-mono.wav")
  let file = parse_ok(bytes)
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 46, 8, 0x8F37057EU)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
}

///|
test "fixture waveformatex-16bit-44100Hz-stereo.wav: interleaved stereo" {
  let bytes = fixture("waveformatex-16bit-44100Hz-stereo.wav")
  let file = parse_ok(bytes)
  expect_int(file, 2, 44100, 16, 1, 2, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 46, 16, 0x16101C32U)
  expect_samples_i(int_samples(file), [2, -3, 5, -7, 11, -13, 17, -19])
}

///|
test "fixture waveformatex-8bit-11025Hz-mono.wav: bogus RIFF size and cbSize ignored" {
  let bytes = fixture("waveformatex-8bit-11025Hz-mono.wav")
  let file = parse_ok(bytes)
  // This real-world Quake file declares a RIFF size of 16478 for a 50-byte
  // file and a cbSize of 21834 in an 18-byte PCM fmt chunk. Hound reads the
  // tags and ignores both; the port does the same.
  assert_eq(bytes.length(), 50)
  expect_int(file, 1, 11025, 8, 1, 1, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 46, 4, 0x4B95F515U)
  // The data bytes are zero; for 8-bit PCM that means -128.
  assert_eq(bytes[46].to_int(), 0)
  expect_samples_i(int_samples(file), [-128, -128, -128, -128])
}

///|
test "fixture waveformatex-ieeefloat-44100Hz-mono.wav: plain tag 3 float32" {
  let bytes = fixture("waveformatex-ieeefloat-44100Hz-mono.wav")
  let file = parse_ok(bytes)
  expect_float(file, 1, 44100, 32, 3, 4, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 46, 16, 0x2393C2A7U)
  expect_samples_f(float_samples(file), [2.0, 3.0, -16411.0, 1019.0])
}

///|
test "fixture waveformatextensible-24bit-192kHz-mono.wav: EXTENSIBLE PCM 24" {
  let bytes = fixture("waveformatextensible-24bit-192kHz-mono.wav")
  let file = parse_ok(bytes)
  expect_int(file, 1, 192000, 24, 0xFFFE, 3, 4, 1U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 68, 12, 0x2B6E1103U)
  expect_samples_i(int_samples(file), [-17, 4194319, -6291437, 8355817])
}

///|
test "fixture waveformatextensible-24bit-4byte-48kHz-stereo.wav: EXTENSIBLE 24-in-4" {
  let bytes = fixture("waveformatextensible-24bit-4byte-48kHz-stereo.wav")
  let file = parse_ok(bytes)
  // Container bits are 32 (wBitsPerSample), valid bits 24. The effective
  // depth is 24 and the fourth byte of each sample is ignored.
  expect_int(file, 2, 48000, 24, 0xFFFE, 4, 2, 3U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 68, 16, 0x3DE182B7U)
  expect_samples_i(int_samples(file), [-96, 23052, 8388607, -8360672])
  // The payload is byte-identical to the tag-1 24-in-4 sample above, so only
  // the header distinguishes the two.
  expect_int(
    parse_ok(fixture("pcmwaveformat-24bit-4byte-48kHz-stereo.wav")),
    2,
    48000,
    24,
    1,
    4,
    2,
    0U,
  )
}

///|
test "fixture waveformatextensible-32bit-48kHz-stereo.wav: EXTENSIBLE PCM 32" {
  let bytes = fixture("waveformatextensible-32bit-48kHz-stereo.wav")
  let file = parse_ok(bytes)
  expect_int(file, 2, 48000, 32, 0xFFFE, 4, 2, 3U)
  assert_true(file.fact_frames is None)
  expect_payload(file, bytes, 68, 16, 0x3C38E989U)
  expect_samples_i(int_samples(file), [19, -229373, 33587161, -2147483497])
}

///|
test "fixture waveformatextensible-ieeefloat-44100Hz-mono.wav: fact chunk, trailing chunks ignored" {
  let bytes = fixture("waveformatextensible-ieeefloat-44100Hz-mono.wav")
  let file = parse_ok(bytes)
  expect_float(file, 1, 44100, 32, 0xFFFE, 4, 4, 1U)
  // The fact chunk before data holds 4 frames; hound reads and ignores it.
  // afsp/LIST after the data chunk are never visited (hound stops at data).
  assert_eq(file.fact_frames, Some(4U))
  expect_payload(file, bytes, 80, 16, 0x2393C2A7U)
  expect_samples_f(float_samples(file), [2.0, 3.0, -16411.0, 1019.0])
  assert_eq(bytes.length(), 236)
  // Trailing chunks are dropped by the canonical encoder, which is shorter
  // than the original file.
  match file.to_bytes() {
    Ok(reencoded) => assert_eq(reencoded.length(), 84)
    Err(e) => abort("to_bytes failed: " + e.describe())
  }
}

///|
test "all fixtures: every byte of the data chunk is reachable through decode" {
  // Compares the decoded sample arrays against the raw payload for the
  // integer fixtures: count must always be data_length / bytes_per_sample.
  let int_fixtures : Array[String] = [
    "nonstandard-01.wav", "nonstandard-02.wav", "pcmwaveformat-16bit-44100Hz-mono-extra.wav",
    "pcmwaveformat-16bit-44100Hz-mono.wav", "pcmwaveformat-24bit-4byte-48kHz-stereo.wav",
    "pcmwaveformat-8bit-44100Hz-mono.wav", "pop.wav", "waveformatex-16bit-44100Hz-mono-extra.wav",
    "waveformatex-16bit-44100Hz-mono.wav", "waveformatex-16bit-44100Hz-stereo.wav",
    "waveformatex-8bit-11025Hz-mono.wav", "waveformatextensible-24bit-192kHz-mono.wav",
    "waveformatextensible-24bit-4byte-48kHz-stereo.wav", "waveformatextensible-32bit-48kHz-stereo.wav",
  ]
  let mut i = 0
  while i < int_fixtures.length() {
    let file = parse_ok(fixture(int_fixtures[i]))
    let samples = int_samples(file)
    assert_eq(samples.length(), file.data.length() / file.bytes_per_sample)
    assert_eq(samples.length(), file.frames * file.spec.channels)
    i = i + 1
  }
}

///|
test "all fixtures: re-encode preserves spec, frames and sample bytes" {
  let names : Array[String] = [
    "nonstandard-01.wav", "nonstandard-02.wav", "pcmwaveformat-16bit-44100Hz-mono-extra.wav",
    "pcmwaveformat-16bit-44100Hz-mono.wav", "pcmwaveformat-24bit-4byte-48kHz-stereo.wav",
    "pcmwaveformat-8bit-44100Hz-mono.wav", "pop.wav", "waveformatex-16bit-44100Hz-mono-extra.wav",
    "waveformatex-16bit-44100Hz-mono.wav", "waveformatex-16bit-44100Hz-stereo.wav",
    "waveformatex-8bit-11025Hz-mono.wav", "waveformatex-ieeefloat-44100Hz-mono.wav",
    "waveformatextensible-24bit-192kHz-mono.wav", "waveformatextensible-24bit-4byte-48kHz-stereo.wav",
    "waveformatextensible-32bit-48kHz-stereo.wav", "waveformatextensible-ieeefloat-44100Hz-mono.wav",
  ]
  let mut i = 0
  while i < names.length() {
    let name = names[i]
    let original = parse_ok(fixture(name))
    let encoded = match original.to_bytes() {
      Ok(b) => b
      Err(e) => abort("to_bytes failed for " + name + ": " + e.describe())
    }
    let again = parse_ok(encoded)
    // spec equality (channels, rate, bits, format) via the Eq derive.
    assert_eq(again.spec, original.spec)
    assert_eq(again.frames, original.frames)
    assert_eq(again.bytes_per_sample, original.bytes_per_sample)
    assert_true(again.data == original.data)
    // Decoded values agree as well (stronger than raw bytes for 24-in-4,
    // whose fourth byte is canonicalised to zero).
    match (original.spec.sample_format, again.spec.sample_format) {
      (@wav.SampleFormat::Int, @wav.SampleFormat::Int) =>
        assert_true(int_samples(again) == int_samples(original))
      (@wav.SampleFormat::Float, @wav.SampleFormat::Float) =>
        assert_true(float_samples(again) == float_samples(original))
      _ => abort("sample format changed on re-encode for " + name)
    }
    // Serializing the re-parsed file again yields identical bytes.
    match again.to_bytes() {
      Ok(encoded_again) => assert_true(encoded_again == encoded)
      Err(e) =>
        abort("second to_bytes failed for " + name + ": " + e.describe())
    }
    i = i + 1
  }
}

///|
test "fixtures that are already canonical re-encode byte-for-byte" {
  // These hound samples use exactly the layout hound's writer emits (16-byte
  // PCMWAVEFORMAT for <=2 channels and <=16 bits; 40-byte EXTENSIBLE with
  // hound's default channel mask otherwise), have no trailing chunks and no
  // fact chunk, so canonical re-encoding reproduces them exactly.
  let names : Array[String] = [
    "pcmwaveformat-16bit-44100Hz-mono.wav", "pcmwaveformat-8bit-44100Hz-mono.wav",
    "waveformatextensible-24bit-192kHz-mono.wav", "waveformatextensible-24bit-4byte-48kHz-stereo.wav",
    "waveformatextensible-32bit-48kHz-stereo.wav",
  ]
  let mut i = 0
  while i < names.length() {
    let name = names[i]
    let bytes = fixture(name)
    let file = parse_ok(bytes)
    let encoded = match file.to_bytes() {
      Ok(b) => b
      Err(e) => abort("to_bytes failed for " + name + ": " + e.describe())
    }
    assert_true(encoded == bytes)
    i = i + 1
  }
}

///|
test "decode type mismatch reports InvalidSampleFormat" {
  let float_file = parse_ok(fixture("waveformatex-ieeefloat-44100Hz-mono.wav"))
  let int_file = parse_ok(fixture("pcmwaveformat-16bit-44100Hz-mono.wav"))
  match float_file.decode_int() {
    Ok(_) => abort("decode_int must reject float data")
    Err(e) =>
      match e {
        @wav.WavError::InvalidSampleFormat => ()
        _ => abort("wrong error: " + e.describe())
      }
  }
  match int_file.decode_float() {
    Ok(_) => abort("decode_float must reject integer data")
    Err(e) =>
      match e {
        @wav.WavError::InvalidSampleFormat => ()
        _ => abort("wrong error: " + e.describe())
      }
  }
}

// ---------------------------------------------------------------------------
// Malformed-input coverage (kept close to parser checks in wav.mbt).

///|
fn wav_test_bytes(arr : ArrayView[Byte]) -> Bytes {
  let b = Buffer()
  for x in arr {
    b.write_byte(x)
  }
  b.to_bytes()
}

///|
fn wav_test_mutated(bytes : Bytes, offset : Int32, value : Byte) -> Bytes {
  let arr = bytes.to_array()
  arr[offset] = value
  wav_test_bytes(arr[:])
}

///|
test "malformed WAV inputs are rejected with typed errors" {
  // Empty input: truncated header.
  match parse_err(b"") {
    @wav.WavError::Truncated(_) => ()
    e => abort("empty input: " + e.describe())
  }
  let base = fixture("pcmwaveformat-16bit-44100Hz-mono.wav")
  // Bad RIFF tag.
  match parse_err(wav_test_mutated(base, 0, (0x58 : Byte))) {
    @wav.WavError::BadRiffTag => ()
    e => abort("bad RIFF: " + e.describe())
  }
  // Bad WAVE tag.
  match parse_err(wav_test_mutated(base, 8, (0x58 : Byte))) {
    @wav.WavError::BadWaveTag => ()
    e => abort("bad WAVE: " + e.describe())
  }
  // Zero channels (fmt payload offset 12: tag at 20, channels at 22).
  match parse_err(wav_test_mutated(base, 22, (0 : Byte))) {
    @wav.WavError::ZeroChannels => ()
    e => abort("zero channels: " + e.describe())
  }
  // Unsupported format tag (2 = ADPCM).
  match parse_err(wav_test_mutated(base, 20, (2 : Byte))) {
    @wav.WavError::UnsupportedFormatTag(_) => ()
    e => abort("unsupported format tag: " + e.describe())
  }
  // Inconsistent byte rate.
  match parse_err(wav_test_mutated(base, 28, (1 : Byte))) {
    @wav.WavError::InconsistentFmtChunk => ()
    e => abort("inconsistent fmt: " + e.describe())
  }
  // Truncated data chunk.
  let arr = base.to_array()
  let cut = wav_test_bytes(arr[0:arr.length() - 2])
  let err = parse_err(cut)
  match err {
    @wav.WavError::Truncated(_) | @wav.WavError::DataNotMultipleOfSampleSize =>
      ()
    e => abort("truncated data: " + e.describe())
  }
}
// ---------------------------------------------------------------------------
// Canonical write-path corpus. These are the same 14 cases as WRITE_CASES in
// tools/oracle/wav_oracle.py; the files are written to testdata/wav/roundtrip/
// so that `python tools/oracle/wav_oracle.py --check` can verify the bytes
// produced by the MoonBit writer against the oracle's independent encoder.

///|
fn int_spec(channels : Int32, rate : Int32, bits : Int32) -> @wav.WavSpec {
  {
    channels,
    sample_rate: rate,
    bits_per_sample: bits,
    sample_format: @wav.SampleFormat::Int,
  }
}

///|
fn float_spec(channels : Int32, rate : Int32, bits : Int32) -> @wav.WavSpec {
  {
    channels,
    sample_rate: rate,
    bits_per_sample: bits,
    sample_format: @wav.SampleFormat::Float,
  }
}

///|
fn write_roundtrip_file(name : String, bytes : Bytes) -> Unit {
  let dir = "testdata/wav/roundtrip"
  if !@fs.path_exists(dir) {
    @fs.create_dir(dir) catch {
      _ => ()
    }
  }
  @fs.write_bytes_to_file(dir + "/" + name, bytes) catch {
    _ => abort("cannot write roundtrip fixture " + name)
  }
}

///|
fn encode_roundtrip_or_abort(file : @wav.WavFile) -> Bytes {
  match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes failed: " + e.describe())
  }
}

///|
test "write-path corpus for oracle: all 14 canonical cases" {
  // 1. pcm16_mono
  let f = match
    @wav.WavFile::from_int_samples(int_spec(1, 44100, 16), [2, -3, 5, -7]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm16_mono.wav", encode_roundtrip_or_abort(f))
  // 2. pcm16_stereo
  let f = match
    @wav.WavFile::from_int_samples(int_spec(2, 44100, 16), [
      2, -3, 5, -7, 11, -13, 17, -19,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm16_stereo.wav", encode_roundtrip_or_abort(f))
  // 3. pcm8_mono_odd (odd data length -> RIFF pad)
  let f = match
    @wav.WavFile::from_int_samples(int_spec(1, 8000, 8), [-128, 0, 127]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm8_mono_odd.wav", encode_roundtrip_or_abort(f))
  // 4. pcm8_stereo
  let f = match
    @wav.WavFile::from_int_samples(int_spec(2, 11025, 8), [
      -128, -53, 89, 127, 0, -1, 1, 64,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm8_stereo.wav", encode_roundtrip_or_abort(f))
  // 5. pcm24_mono_ext
  let f = match
    @wav.WavFile::from_int_samples(int_spec(1, 48000, 24), [
      -17, 4194319, -6291437, 8355817,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm24_mono_ext.wav", encode_roundtrip_or_abort(f))
  // 6. pcm24_in4_stereo_ext (container 4 bytes, mask 3)
  let f = match
    @wav.WavFile::from_int_samples(
      int_spec(2, 48000, 24),
      [-96, 23052, 8388607, -8360672],
      bytes_per_sample=4,
      channel_mask=3U,
    ) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm24_in4_stereo_ext.wav", encode_roundtrip_or_abort(f))
  // 7. pcm32_stereo_ext
  let f = match
    @wav.WavFile::from_int_samples(int_spec(2, 48000, 32), [
      19, -229373, 33587161, -2147483497,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm32_stereo_ext.wav", encode_roundtrip_or_abort(f))
  // 8. pcm16_4ch_ext_mask0x33
  let f = match
    @wav.WavFile::from_int_samples(
      int_spec(4, 44100, 16),
      [2, -3, 5, -7, 11, -13, 17, -19],
      channel_mask=0x33U,
    ) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file(
    "pcm16_4ch_ext_mask0x33.wav",
    encode_roundtrip_or_abort(f),
  )
  // 9. pcm16_3ch_ext_defaultmask
  let f = match
    @wav.WavFile::from_int_samples(int_spec(3, 44100, 16), [
      1, 2, 3, -1, -2, -3, 32767, -32768, 0, 100, -100, 7,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file(
    "pcm16_3ch_ext_defaultmask.wav",
    encode_roundtrip_or_abort(f),
  )
  // 10. pcm8_3ch_ext
  let f = match
    @wav.WavFile::from_int_samples(int_spec(3, 22050, 8), [
      -128, 0, 127, 1, -1, 64,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("pcm8_3ch_ext.wav", encode_roundtrip_or_abort(f))
  // 11. float32_mono_ext
  let f = match
    @wav.WavFile::from_float_samples(float_spec(1, 44100, 32), [
      2.0, 3.0, -16411.0, 1019.0,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("float32_mono_ext.wav", encode_roundtrip_or_abort(f))
  // 12. float32_stereo_ext
  let f = match
    @wav.WavFile::from_float_samples(
      float_spec(2, 48000, 32),
      [0.25, -0.5, 1.0, -1.0, 0.0, 0.125, -0.125, 3.5],
      channel_mask=3U,
    ) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("float32_stereo_ext.wav", encode_roundtrip_or_abort(f))
  // 13. float64_stereo_ext
  let f = match
    @wav.WavFile::from_float_samples(
      float_spec(2, 96000, 64),
      [0.25, -0.5, 1.0, -1.0, 0.125, -0.125, 3.5, 100.25],
      channel_mask=3U,
    ) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("float64_stereo_ext.wav", encode_roundtrip_or_abort(f))
  // 14. float64_mono_ext
  let f = match
    @wav.WavFile::from_float_samples(float_spec(1, 44100, 64), [
      2.0, 3.0, -16411.5, 1019.0,
    ]) {
    Ok(f) => f
    Err(e) => abort(e.describe())
  }
  write_roundtrip_file("float64_mono_ext.wav", encode_roundtrip_or_abort(f))
  assert_true(@fs.path_exists("testdata/wav/roundtrip/pcm16_mono.wav"))
}

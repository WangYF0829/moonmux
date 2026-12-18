// Tests for Ogg -> WAV decoding with the vendored/ecosystem decoders.

///|
fn wav_fixture(name : String) -> Bytes {
  @fs.read_file_to_bytes("testdata/media/" + name) catch {
    _ => abort("cannot read testdata/media/" + name)
  }
}

///|
fn parse_wav_or_abort(bytes : Bytes) -> @wav.WavFile {
  match @wav.WavFile::parse(bytes) {
    Ok(f) => f
    Err(e) => abort("generated WAV is invalid: " + e.describe())
  }
}

///|
fn wav_ints(file : @wav.WavFile) -> Array[Int32] {
  match file.decode_int() {
    Ok(a) => a
    Err(e) => abort("decode_int: " + e.describe())
  }
}

///|
test "to-wav: legal 60ms CELT Opus (code 3, M=3) decodes to 2880 frames, 16 and 24 bit" {
  let ogg = wav_fixture("opus_60ms_celt_mono.ogg")
  let wav16 = match to_wav(ogg, 16) {
    Ok(b) => b
    Err(e) => abort("to_wav 60ms 16-bit: " + e)
  }
  let f16 = parse_wav_or_abort(wav16)
  assert_eq(f16.spec.channels, 1)
  assert_eq(f16.spec.sample_rate, 48000)
  assert_eq(f16.spec.bits_per_sample, 16)
  assert_eq(f16.frames, 2880)
  assert_eq(f16.data.length(), 5760)
  // 60 ms, not zero frames.
  assert_eq(f16.frames.to_int64() * 1000L / 48000L, 60L)
  let s16 = wav_ints(f16)
  assert_eq(s16.length(), 2880)
  // Not silent: the 440 Hz sine has real energy.
  let mut max_abs = 0
  for v in s16 {
    let a = if v < 0 { -v } else { v }
    if a > max_abs {
      max_abs = a
    }
  }
  assert_true(max_abs > 1000)

  let wav24 = match to_wav(ogg, 24) {
    Ok(b) => b
    Err(e) => abort("to_wav 60ms 24-bit: " + e)
  }
  let f24 = parse_wav_or_abort(wav24)
  assert_eq(f24.spec.bits_per_sample, 24)
  assert_eq(f24.frames, 2880)
  assert_eq(f24.data.length(), 2880 * 3)
  let s24 = wav_ints(f24)
  assert_eq(s24.length(), 2880)
  // 24-bit is ~256x the 16-bit quantization of the same samples.
  let mut i = 0
  while i < 16 {
    let diff = s24[i] - s16[i] * 256
    assert_true(diff >= -400 && diff <= 400)
    i = i + 1
  }
}

///|
test "to-wav: 500ms and 3s CELT Opus streams decode to exact frame counts" {
  let w500 = match to_wav(wav_fixture("opus_500ms_celt_mono.ogg"), 16) {
    Ok(b) => b
    Err(e) => abort("to_wav 500ms: " + e)
  }
  let f500 = parse_wav_or_abort(w500)
  assert_eq(f500.frames, 24000)
  assert_eq(f500.spec.channels, 1)
  assert_eq(f500.spec.sample_rate, 48000)

  let w3 = match to_wav(wav_fixture("opus_3s_celt_mono.ogg"), 16) {
    Ok(b) => b
    Err(e) => abort("to_wav 3s: " + e)
  }
  let f3 = parse_wav_or_abort(w3)
  assert_eq(f3.frames, 144000)
  assert_eq(f3.data.length(), 288000)
}

///|
test "to-wav: 2.5s stereo Vorbis decodes to 110250 stereo frames" {
  let bytes = match to_wav(wav_fixture("vorbis_2500ms_stereo.ogg"), 16) {
    Ok(b) => b
    Err(e) => abort("to_wav vorbis: " + e)
  }
  let f = parse_wav_or_abort(bytes)
  assert_eq(f.spec.channels, 2)
  assert_eq(f.spec.sample_rate, 44100)
  assert_eq(f.frames, 110250)
  assert_eq(f.data.length(), 110250 * 4)
  let s = wav_ints(f)
  assert_eq(s.length(), 220500)
  // 24-bit Vorbis as well (same frame count, 3 bytes per sample per channel).
  let b24 = match to_wav(wav_fixture("vorbis_2500ms_stereo.ogg"), 24) {
    Ok(b) => b
    Err(e) => abort("to_wav vorbis 24: " + e)
  }
  let f24 = parse_wav_or_abort(b24)
  assert_eq(f24.spec.bits_per_sample, 24)
  assert_eq(f24.frames, 110250)
  assert_eq(f24.data.length(), 110250 * 2 * 3)
}

///|
test "to-wav: unsupported Opus modes/stereo and bad bits are rejected with clear errors" {
  // 60ms hybrid (config 15) is a legal Opus stream, but moonopus 0.2.2 only
  // decodes CELT-only fullband configs 28-31. The error must say so.
  match to_wav(wav_fixture("opus_60ms_hybrid_mono.ogg"), 16) {
    Err(e) => {
      assert_true(e.contains("CELT-only"))
      assert_true(e.contains("28-31"))
    }
    Ok(_) => abort("hybrid Opus must be rejected by the CELT-only decoder")
  }
  // Stereo Opus: moonopus 0.2.2 is mono-only.
  match to_wav(wav_fixture("opus_1s_stereo.ogg"), 16) {
    Err(e) => assert_true(e.contains("mono"))
    Ok(_) => abort("stereo Opus must be rejected by the mono-only decoder")
  }
  // Bits other than 16/24.
  match to_wav(wav_fixture("opus_60ms_celt_mono.ogg"), 8) {
    Err(e) => assert_true(e.contains("16 or 24"))
    Ok(_) => abort("8-bit must be rejected")
  }
  // Non-codec / garbage bytes must fail, never panic.
  match to_wav(b"hello world", 16) {
    Err(_) => ()
    Ok(_) => abort("garbage must be rejected")
  }
}

// C11/C14 WAV hardening tests: non-divisible block_align is rejected before
// any frame-count guess; public `frames` is cross-checked by
// checked_frames()/sample_count(); comment/describe accuracy for
// UnsupportedPcmBits (32-bit PCM accepted by PCMWAVEFORMAT and EXTENSIBLE,
// rejected only for the tag-1 extended WAVEFORMATEX path).

///|
test "C14: block_align not divisible by channels is rejected (3ch block_align 5 / 8)" {
  // 3 channels, block_align=5, bits=8, data=30 bytes: integer division used
  // to give bytes_per_sample=1 and frames=10 (should be undefined/rejected).
  let bad5 = wrap_riff(
    concat([
      chunk(b"fmt ", fmt_base(1, 3, 48000, 240000, 5, 8)),
      chunk(b"data", Bytes::make(30, 0)),
    ]),
  )
  match @wav.WavFile::parse(bad5) {
    Ok(_) => abort("3ch block_align=5 must be rejected")
    Err(e) => assert_eq(e, @wav.WavError::BlockAlignNotMultipleOfChannels(5, 3))
  }
  // 3 channels, block_align=8, bits=16, data=48 bytes: used to yield frames=8.
  let bad8 = wrap_riff(
    concat([
      chunk(b"fmt ", fmt_base(1, 3, 48000, 384000, 8, 16)),
      chunk(b"data", Bytes::make(48, 0)),
    ]),
  )
  match @wav.WavFile::parse(bad8) {
    Ok(_) => abort("3ch block_align=8 must be rejected")
    Err(e) => assert_eq(e, @wav.WavError::BlockAlignNotMultipleOfChannels(8, 3))
  }
  // A divisible 3-channel layout with the same shape is still accepted and
  // frames/sample_count/block_align agree.
  let good = wrap_riff(
    concat([
      chunk(b"fmt ", fmt_base(1, 3, 48000, 288000, 6, 16)),
      chunk(b"data", Bytes::make(36, 0)),
    ]),
  )
  let f = match @wav.WavFile::parse(good) {
    Ok(f) => f
    Err(e) => abort("valid 3ch layout rejected: " + e.describe())
  }
  assert_eq(f.frames, 6)
  assert_eq(f.sample_count(), 18)
  assert_eq(f.block_align(), 6)
  match f.checked_frames() {
    Ok(n) => assert_eq(n, 6)
    Err(e) => abort("checked_frames: " + e.describe())
  }
  // The byte-rate consistency check still applies after the divisibility check.
  let bad_rate = wrap_riff(
    concat([
      chunk(b"fmt ", fmt_base(1, 3, 48000, 1, 6, 16)),
      chunk(b"data", Bytes::make(36, 0)),
    ]),
  )
  match @wav.WavFile::parse(bad_rate) {
    Ok(_) => abort("inconsistent byte rate must be rejected")
    Err(e) => assert_eq(e, @wav.WavError::InconsistentFmtChunk)
  }
}

///|
test "C14: checked_frames/sample_count derive from data and ignore a stale public frames field" {
  let good = wrap_riff(
    concat([
      chunk(b"fmt ", fmt_base(1, 2, 48000, 192000, 4, 16)),
      chunk(b"data", Bytes::make(8, 0)),
    ]),
  )
  let f = match @wav.WavFile::parse(good) {
    Ok(f) => f
    Err(e) => abort("valid 2ch layout rejected: " + e.describe())
  }
  assert_eq(f.frames, 2)
  assert_eq(f.sample_count(), 4)
  // `WavFile` is pub(all): a hand-built/tampered record may carry stale
  // frames. The validated helper and sample_count still reflect the data.
  let stale : @wav.WavFile = {
    spec: f.spec,
    data: f.data,
    frames: 999,
    bytes_per_sample: f.bytes_per_sample,
    format_tag: f.format_tag,
    channel_mask: f.channel_mask,
    fact_frames: f.fact_frames,
  }
  assert_eq(stale.frames, 999)
  assert_eq(stale.sample_count(), 4)
  match stale.checked_frames() {
    Ok(n) => assert_eq(n, 2)
    Err(e) =>
      abort("checked_frames should recompute from data: " + e.describe())
  }
  // to_bytes serializes the actual data length, not the stale frames field.
  let encoded = match stale.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  assert_eq(encoded.length(), 44 + 8)
  match @wav.WavFile::parse(encoded) {
    Ok(back) => assert_eq(back.frames, 2)
    Err(e) => abort("roundtrip parse: " + e.describe())
  }
  // checked_frames reports invalid layouts instead of trusting frames.
  // 2 bytes is not a whole 4-byte frame (2 channels × 16-bit) for this layout.
  let bad : @wav.WavFile = {
    spec: f.spec,
    data: Bytes::make(2, 0),
    frames: 2,
    bytes_per_sample: f.bytes_per_sample,
    format_tag: f.format_tag,
    channel_mask: f.channel_mask,
    fact_frames: f.fact_frames,
  }
  match bad.checked_frames() {
    Ok(_) =>
      abort("data not a multiple of the frame size must fail checked_frames")
    Err(e) => assert_eq(e, @wav.WavError::DataNotMultipleOfChannels)
  }
  let bad_layout : @wav.WavFile = {
    spec: f.spec,
    data: f.data,
    frames: 2,
    bytes_per_sample: 3,
    format_tag: f.format_tag,
    channel_mask: f.channel_mask,
    fact_frames: f.fact_frames,
  }
  match bad_layout.checked_frames() {
    Ok(_) => abort("unsupported container layout must fail checked_frames")
    Err(e) => assert_eq(e, @wav.WavError::UnsupportedContainerLayout(16, 3))
  }
  // describe() messages for the C11/C14 error variants are specific.
  assert_true(
    @wav.WavError::BlockAlignNotMultipleOfChannels(5, 3)
    .describe()
    .contains("block align 5"),
  )
  assert_true(
    @wav.WavError::BlockAlignNotMultipleOfChannels(5, 3)
    .describe()
    .contains("channel count 3"),
  )
}

///|
test "C11: UnsupportedPcmBits applies to tag-1 extended headers only; 32-bit PCM accepted elsewhere" {
  // Tag 1 + 16-byte PCMWAVEFORMAT with 32-bit PCM is accepted (existing
  // behaviour, now documented consistently).
  let pcm32 = wrap_riff(
    concat([
      chunk(b"fmt ", fmt_base(1, 2, 48000, 384000, 8, 32)),
      chunk(b"data", Bytes::make(16, 0)),
    ]),
  )
  let f32 = match @wav.WavFile::parse(pcm32) {
    Ok(f) => f
    Err(e) => abort("32-bit PCMWAVEFORMAT must be accepted: " + e.describe())
  }
  assert_eq(f32.spec.bits_per_sample, 32)
  assert_eq(f32.frames, 2)
  // Tag 1 + 18-byte WAVEFORMATEX with 32-bit PCM is rejected with
  // UnsupportedPcmBits (the tag-1 extended-header limitation).
  let fmt18_ex = concat([fmt_base(1, 2, 48000, 384000, 8, 32), le16(0)])
  let pcm32_ex = wrap_riff(
    concat([chunk(b"fmt ", fmt18_ex), chunk(b"data", Bytes::make(16, 0))]),
  )
  match @wav.WavFile::parse(pcm32_ex) {
    Ok(_) =>
      abort("tag-1 18-byte WAVEFORMATEX with 32-bit PCM must be rejected")
    Err(e) => assert_eq(e, @wav.WavError::UnsupportedPcmBits(32))
  }
  // WAVE_FORMAT_EXTENSIBLE (tag 0xFFFE, 40-byte fmt) with 32-bit PCM is
  // accepted, so the error must not claim EXTENSIBLE rejects 32-bit PCM.
  let ext32 = wrap_riff(
    concat([
      chunk(b"fmt ", ext_fmt(2, 48000, 384000, 8, 32, 32, 3, guid_pcm())),
      chunk(b"data", Bytes::make(16, 0)),
    ]),
  )
  let e32 = match @wav.WavFile::parse(ext32) {
    Ok(f) => f
    Err(e) => abort("EXTENSIBLE 32-bit PCM must be accepted: " + e.describe())
  }
  assert_eq(e32.spec.bits_per_sample, 32)
  assert_eq(e32.frames, 2)
  let msg = @wav.WavError::UnsupportedPcmBits(32).describe()
  assert_true(msg.contains("WAVE_FORMAT_EXTENSIBLE"))
  assert_true(msg.contains("32-bit PCM"))
}

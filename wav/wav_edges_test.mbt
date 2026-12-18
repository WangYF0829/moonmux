// Positive edge-case tests for hound-compatible reader behaviour and for the
// port's documented extensions (RIFF pad bytes, float64, proactive layout
// validation). Byte-level builders (`le16`, `le32`, `le24`, `concat`, `chunk`,
// `wrap_riff`, `fmt_base`, `ext_fmt`, ...) live in wav_errors_test.mbt and are
// shared by the blackbox test package.

///|
test "edge: odd-length unknown chunks are skipped using their pad byte" {
  // JUNK len 3 (pad 1) before fmt, LIST len 5 (pad 1) between fmt and data.
  // Without pad handling the fmt/data headers would be read at the wrong
  // offset and parsing would fail. Hound itself does not skip pad bytes; this
  // is a deliberate RIFF-spec fix in the port (no hound sample needs it).
  let body = concat([
    chunk(b"JUNK", b"\x01\x02\x03"),
    chunk(b"fmt ", pcm16_fmt()),
    chunk(b"LIST", b"abcde"),
    chunk(b"data", pcm16_data()),
  ])
  let file = parse_ok(wrap_riff(body))
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
  // The pad byte after the odd JUNK chunk is skipped, not appended anywhere.
  // The data payload is the last 8 bytes of the body (the two odd chunks add
  // a pad byte each before it).
  expect_payload(file, body, body.length() - 8, 8, 0x8F37057EU)
}

///|
test "edge: pad byte value is not validated (nonzero pad is tolerated)" {
  // RIFF says the pad byte should be zero. Neither hound nor this port reads
  // it, so a non-zero pad must not derail chunk scanning.
  let padded = concat([
    chunk(b"fmt ", pcm16_fmt()),
    b"JUNK",
    le32(3),
    b"\x01\x02\x03",
    b"\xAA",
    chunk(b"data", pcm16_data()),
  ])
  let file = parse_ok(wrap_riff(padded))
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
}

///|
test "edge: zero-length data chunk is a valid zero-frame file" {
  let original = wrap_riff(
    concat([chunk(b"fmt ", pcm16_fmt()), chunk(b"data", b"")]),
  )
  let file = parse_ok(original)
  expect_int(file, 1, 44100, 16, 1, 2, 0, 0U)
  let samples = int_samples(file)
  assert_eq(samples.length(), 0)
  assert_eq(file.data.length(), 0)
  // Canonical re-encode of the empty file: 44-byte header, no data bytes,
  // riff size 36. It parses back to the same zero-frame spec.
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  assert_eq(encoded.length(), 44)
  assert_true(encoded == original)
  let again = parse_ok(encoded)
  expect_int(again, 1, 44100, 16, 1, 2, 0, 0U)
  assert_true(encoded[4:8].to_owned() == le32(36))
}

///|
test "edge: odd-length 8-bit data (3 bytes) parses with or without the pad byte" {
  let fmt = fmt_base(1, 1, 8000, 8000, 1, 8)
  // With a RIFF pad byte after the 3 data bytes (the canonical writer emits
  // one; hound's writer would not).
  // 8-bit samples are offset binary: -128 -> 0x00, 0 -> 0x80, 127 -> 0xFF.
  let original = wrap_riff(
    concat([chunk(b"fmt ", fmt), chunk(b"data", b"\x00\x80\xff")]),
  )
  assert_eq(original.length(), 48)
  assert_eq(original[47].to_int(), 0)
  let file = parse_ok(original)
  expect_int(file, 1, 8000, 8, 1, 1, 3, 0U)
  expect_samples_i(int_samples(file), [-128, 0, 127])
  assert_eq(file.data.length(), 3) // the pad byte is not sample data
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  assert_true(encoded == original)
  // Without the pad byte the file is 47 bytes; hound stops at the data chunk
  // and so does the port, so it is accepted just the same.
  let no_pad = concat([
    b"RIFF",
    le32(39),
    b"WAVE",
    chunk(b"fmt ", fmt),
    b"data",
    le32(3),
    b"\x00\x80\xff",
  ])
  assert_eq(no_pad.length(), 47)
  let file2 = parse_ok(no_pad)
  expect_int(file2, 1, 8000, 8, 1, 1, 3, 0U)
  expect_samples_i(int_samples(file2), [-128, 0, 127])
}

///|
test "edge: duplicate fmt chunks: the last fmt before data wins (hound spec_opt overwrite)" {
  let fmt8 = fmt_base(1, 1, 44100, 44100, 1, 8)
  // The first header describes 8-bit mono and is otherwise valid; the second
  // describes 16-bit mono and matches the 4 data bytes. Hound assigns
  // `spec_opt = Some(spec)` for each fmt, so the last one is used.
  let body = concat([
    chunk(b"fmt ", fmt8),
    chunk(b"fmt ", pcm16_fmt()),
    chunk(b"data", pcm16_data()),
  ])
  let file = parse_ok(wrap_riff(body))
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
}

///|
test "edge: fact before data is consumed (value exposed, frames still from data)" {
  // 8-byte fact: 4-byte count 7 plus 4 extra bytes that must be skipped.
  let fact8 = concat([le32(7), le32(0)])
  let body = concat([
    chunk(b"fact", fact8),
    chunk(b"fmt ", pcm16_fmt()),
    chunk(b"data", pcm16_data()),
  ])
  let file = parse_ok(wrap_riff(body))
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  assert_eq(file.fact_frames, Some(7U))
  // The fact count is ignored for framing: the data chunk still has 4 frames.
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
  // u32 fact counts are stored as UInt, so 0xFFFFFFFF is representable.
  let max_fact = wrap_riff(
    concat([
      chunk(b"fact", le32(-1)),
      chunk(b"fmt ", pcm16_fmt()),
      chunk(b"data", pcm16_data()),
    ]),
  )
  let file2 = parse_ok(max_fact)
  assert_eq(file2.fact_frames, Some(0xFFFFFFFFU))
  assert_eq(file2.frames, 4)
}

///|
test "edge: chunks after the first data chunk (fact, JUNK, garbage) are ignored" {
  let body = concat([
    chunk(b"fmt ", pcm16_fmt()),
    chunk(b"data", pcm16_data()),
    chunk(b"fact", le32(9)),
    chunk(b"JUNK", b"zz"),
    b"\xde\xad\xbe\xef",
  ])
  let file = parse_ok(wrap_riff(body))
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  assert_true(file.fact_frames is None)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
  // Canonical re-encode drops everything after data: 44 + 8 bytes.
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  assert_eq(encoded.length(), 52)
}

///|
test "edge: multiple data chunks: only the first one is read (hound semantics)" {
  let first = concat([le16(2), le16(-3)])
  let second = concat([le16(99), le16(100)])
  let body = concat([
    chunk(b"fmt ", pcm16_fmt()),
    chunk(b"data", first),
    chunk(b"data", second),
  ])
  let file = parse_ok(wrap_riff(body))
  expect_int(file, 1, 44100, 16, 1, 2, 2, 0U)
  expect_samples_i(int_samples(file), [2, -3])
  // The second data chunk is not merged into the first.
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  assert_eq(encoded.length(), 48)
  expect_samples_i(int_samples(parse_ok(encoded)), [2, -3])
}

///|
test "edge: RIFF size field is not trusted (0, 0xFFFFFFFF, too-small all parse)" {
  // hound's read_wave_header returns the declared size but WavReader::new
  // never validates it against the physical input; the real-world sample
  // waveformatex-8bit-11025Hz-mono.wav also has a wrong size.
  let sizes : Array[Int32] = [0, 44, 46, 1000, -1]
  let mut i = 0
  while i < sizes.length() {
    let file = parse_ok(pcm16_with_riff_size(sizes[i]))
    expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
    expect_samples_i(int_samples(file), [2, -3, 5, -7])
    i = i + 1
  }
}

///|
test "edge: data length field bounds the read; extra physical bytes are ignored" {
  // The data chunk declares 4 bytes (2 samples) but 8 bytes are physically
  // present. hound computes num_samples from the declared length and only
  // reads that many, so the trailing 4 bytes are ignored.
  let body = concat([
    chunk(b"fmt ", pcm16_fmt()),
    b"data",
    le32(4),
    pcm16_data(),
  ])
  let file = parse_ok(wrap_riff(body))
  expect_int(file, 1, 44100, 16, 1, 2, 2, 0U)
  expect_samples_i(int_samples(file), [2, -3])
  expect_payload(file, body, 8 + 16 + 8, 4, 0x5057FD3BU)
}

///|
test "edge hound nuance: 16-byte PCMWAVEFORMAT with 32 bits is accepted" {
  // hound only restricts bit depth inside the 18/40-byte WAVEFORMATEX PCM
  // branch. A 16-byte PCMWAVEFORMAT with 32 bits passes the header checks and
  // is decodable as signed 32-bit PCM.
  let fmt = fmt_base(1, 1, 8000, 32000, 4, 32)
  let data = concat([le32(-1), le32(2147483647)])
  let file = parse_ok(
    wrap_riff(concat([chunk(b"fmt ", fmt), chunk(b"data", data)])),
  )
  expect_int(file, 1, 8000, 32, 1, 4, 2, 0U)
  assert_true(file.fact_frames is None)
  expect_samples_i(int_samples(file), [-1, 2147483647])
}

///|
test "edge hound nuance: 18-byte PCM WAVEFORMATEX allows 24 bits (cbSize ignored)" {
  // cbSize is read but not interpreted for PCM (nonzero values are common).
  let fmt = concat([fmt_base(1, 1, 48000, 144000, 3, 24), le16(123)])
  assert_eq(fmt.length(), 18)
  let data = concat([le24(-17), le24(4194319)])
  let file = parse_ok(
    wrap_riff(concat([chunk(b"fmt ", fmt), chunk(b"data", data)])),
  )
  expect_int(file, 1, 48000, 24, 1, 3, 2, 0U)
  expect_samples_i(int_samples(file), [-17, 4194319])
}

///|
test "edge hound nuance: 40-byte PCM fmt chunk with cbSize and extra bytes is accepted" {
  // Nonstandard-01.wav uses this shape. hound reads cbSize, skips the
  // remaining 22 bytes of the 40-byte chunk; this port range-checks the whole
  // chunk and ignores the extra bytes.
  let fmt = concat([
    fmt_base(1, 1, 44100, 88200, 2, 16),
    le16(999),
    Bytes::make(22, (0 : Byte)),
  ])
  assert_eq(fmt.length(), 40)
  let file = parse_ok(
    wrap_riff(concat([chunk(b"fmt ", fmt), chunk(b"data", pcm16_data())])),
  )
  expect_int(file, 1, 44100, 16, 1, 2, 4, 0U)
  expect_samples_i(int_samples(file), [2, -3, 5, -7])
}

///|
test "edge: 16-byte IEEE float tag 3 with 32 bits is accepted" {
  // hound's read_wave_format_ieee_float accepts chunk_len 16 or 18. 2.0f is
  // 0x40000000, 3.0f is 0x40400000.
  let fmt = fmt_base(3, 1, 44100, 176400, 4, 32)
  let data = concat([le32(0x40000000), le32(0x40400000)])
  let file = parse_ok(
    wrap_riff(concat([chunk(b"fmt ", fmt), chunk(b"data", data)])),
  )
  expect_float(file, 1, 44100, 32, 3, 4, 2, 0U)
  expect_samples_f(float_samples(file), [2.0, 3.0])
}

///|
test "edge extension: plain tag 3 with 64 bits (16-byte fmt) is accepted" {
  // Hound rejects 64-bit float. This port extends the same layout to 64 bits
  // (8-byte container) for both tag 3 and EXTENSIBLE. 2.0 is
  // 0x4000000000000000: little-endian 00 00 00 00 00 00 00 40.
  let fmt = fmt_base(3, 1, 44100, 352800, 8, 64)
  let data = concat([le32(0), le32(0x40000000)])
  let file = parse_ok(
    wrap_riff(concat([chunk(b"fmt ", fmt), chunk(b"data", data)])),
  )
  expect_float(file, 1, 44100, 64, 3, 8, 1, 0U)
  expect_samples_f(float_samples(file), [2.0])
}

///|
test "edge: EXTENSIBLE valid bits 0 falls back to the 32-bit container" {
  let fmt = ext_fmt(2, 48000, 384000, 8, 32, 0, 3, guid_pcm())
  let data = concat([le32(19), le32(-229373), le32(33587161), le32(-2147483497)])
  let file = parse_ok(
    wrap_riff(concat([chunk(b"fmt ", fmt), chunk(b"data", data)])),
  )
  expect_int(file, 2, 48000, 32, 0xFFFE, 4, 2, 3U)
  assert_true(file.fact_frames is None)
  expect_samples_i(int_samples(file), [19, -229373, 33587161, -2147483497])
}

///|
test "edge: 24-in-4 ignores the fourth container byte even when it is nonzero" {
  // hound's read_le_i24_4 keeps bits 0..23, sign-extends bit 23 and discards
  // the top container byte entirely. Put 0xA5/0x7F/0xFF/0x01 there and the
  // decoded values must still be the low-24-bit values.
  let fmt = ext_fmt(2, 48000, 384000, 8, 32, 24, 3, guid_pcm())
  let data = concat([
    le24(-96),
    b"\xa5",
    le24(23052),
    b"\x7f",
    le24(8388607),
    b"\xff",
    le24(-8360672),
    b"\x01",
  ])
  assert_eq(data.length(), 16)
  let file = parse_ok(
    wrap_riff(concat([chunk(b"fmt ", fmt), chunk(b"data", data)])),
  )
  expect_int(file, 2, 48000, 24, 0xFFFE, 4, 2, 3U)
  expect_samples_i(int_samples(file), [-96, 23052, 8388607, -8360672])
  // to_bytes copies the raw sample bytes verbatim, so the ignored fourth
  // bytes survive a parse -> to_bytes round trip unchanged. (Only
  // from_int_samples / from_float_samples canonicalise them to zero.)
  let encoded = match file.to_bytes() {
    Ok(b) => b
    Err(e) => abort("to_bytes: " + e.describe())
  }
  assert_eq(encoded.length(), 84)
  assert_true(encoded[68:84].to_owned() == data)
  assert_eq(encoded[68 + 3].to_int(), 0xA5)
  assert_eq(encoded[68 + 7].to_int(), 0x7F)
  assert_eq(encoded[68 + 11].to_int(), 0xFF)
  assert_eq(encoded[68 + 15].to_int(), 0x01)
  expect_samples_i(int_samples(parse_ok(encoded)), [
    -96, 23052, 8388607, -8360672,
  ])
}

// Decoder boundary tests for the pipeline: audit items A2, B3, B4, B5, C13.
//
// These tests construct malformed / modified Ogg streams from real fixtures
// with our own checked Ogg writer, then exercise `to_wav` (and, for the root
// cause, the vendored decoders directly).

///|
fn fixture_bytes(rel : String) -> Bytes {
  @fs.read_file_to_bytes(rel) catch {
    _ => abort("cannot read " + rel)
  }
}

///|
fn fixture_pages(ogg : Bytes) -> Array[@ogg.Page] {
  match @ogg.parse_pages(ogg.exact_view()) {
    Ok(p) => p
    Err(e) => abort("parse_pages: " + e.describe())
  }
}

///|
fn fixture_packets(ogg : Bytes) -> Array[Bytes] {
  let pages = fixture_pages(ogg)
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => abort("packets_of_pages: " + e.describe())
  }
  let out : Array[Bytes] = []
  for p in packets {
    out.push(p.data)
  }
  out
}

///|
fn encode_pages_checked(pages : Array[@ogg.Page]) -> Bytes {
  match @ogg.encode_pages(pages) {
    Ok(b) => b
    Err(e) => abort("encode_pages: " + e.describe())
  }
}

///|
fn bytes_prefix(data : Bytes, n : Int32) -> Bytes {
  let buf = @buffer.Buffer()
  let mut i = 0
  while i < n && i < data.length() {
    buf.write_byte(data[i])
    i = i + 1
  }
  buf.to_bytes()
}

///|
fn bytes_concat(a : Bytes, b : Bytes) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(a.exact_view())
  buf.write_bytesview(b.exact_view())
  buf.to_bytes()
}

///|
/// Build a Vorbis Ogg stream shaped like the real fixtures:
/// page 0 = ID header, page 1 = comment + setup, page 2 = all audio packets.
/// `final_granule` is the granule of the audio page (which carries EOS).
fn build_vorbis_ogg(
  headers : Array[Bytes],
  audio : Array[Bytes],
  final_granule : Int64,
) -> Bytes {
  let w = @ogg.PacketWriter::new()
  let serial = 0x5652U
  w.write_packet(headers[0], serial, @ogg.PacketWriteEndInfo::EndPage, 0L)
  w.write_packet(headers[1], serial, @ogg.PacketWriteEndInfo::NormalPacket, 0L)
  w.write_packet(headers[2], serial, @ogg.PacketWriteEndInfo::EndPage, 0L)
  let mut i = 0
  while i < audio.length() {
    if i + 1 == audio.length() {
      w.write_packet(
        audio[i],
        serial,
        @ogg.PacketWriteEndInfo::EndStream,
        final_granule,
      )
    } else {
      w.write_packet(
        audio[i],
        serial,
        @ogg.PacketWriteEndInfo::NormalPacket,
        0L,
      )
    }
    i = i + 1
  }
  w.to_bytes()
}

///|
/// Build an Opus Ogg stream from explicit packets (one packet per page).
fn build_opus_ogg_serial(
  packets : Array[Bytes],
  final_granule : Int64,
  serial : UInt32,
) -> Bytes {
  let w = @ogg.PacketWriter::new()
  let mut i = 0
  while i < packets.length() {
    if i + 1 == packets.length() {
      w.write_packet(
        packets[i],
        serial,
        @ogg.PacketWriteEndInfo::EndStream,
        final_granule,
      )
    } else {
      w.write_packet(packets[i], serial, @ogg.PacketWriteEndInfo::EndPage, 0L)
    }
    i = i + 1
  }
  w.to_bytes()
}

///|
fn build_opus_ogg(packets : Array[Bytes], final_granule : Int64) -> Bytes {
  build_opus_ogg_serial(packets, final_granule, 0x0F00U)
}

///|
fn with_page_payload(page : @ogg.Page, payload : Bytes) -> @ogg.Page {
  {
    header_type: page.header_type,
    granule_position: page.granule_position,
    serial: page.serial,
    sequence: page.sequence,
    checksum: page.checksum,
    segments: page.segments,
    payload,
  }
}

///|
fn patch_le_i16(data : Bytes, at : Int32, value : Int32) -> Bytes {
  let buf = @buffer.Buffer()
  let mut i = 0
  while i < data.length() {
    if i == at {
      buf.write_byte((value & 0xFF).to_byte())
    } else if i == at + 1 {
      buf.write_byte(((value >> 8) & 0xFF).to_byte())
    } else {
      buf.write_byte(data[i])
    }
    i = i + 1
  }
  buf.to_bytes()
}

///|
/// Copy an Opus Ogg stream with OpusHead.output_gain (Q7.8 dB, at bytes 16..18
/// of the first packet) replaced; page CRC is recomputed by encode_pages.
fn with_opus_output_gain(ogg : Bytes, gain_q78 : Int32) -> Bytes {
  let pages = fixture_pages(ogg)
  let p0 = pages[0]
  if p0.payload.length() < 19 {
    abort("first Opus page payload is shorter than OpusHead")
  }
  let patched = patch_le_i16(p0.payload, 16, gain_q78)
  let out : Array[@ogg.Page] = [with_page_payload(p0, patched)]
  let mut i = 1
  while i < pages.length() {
    out.push(pages[i])
    i = i + 1
  }
  encode_pages_checked(out)
}

///|
/// Copy an Opus Ogg stream with the last page's granule position replaced.
fn with_final_granule(ogg : Bytes, granule : Int64) -> Bytes {
  let pages = fixture_pages(ogg)
  let out : Array[@ogg.Page] = []
  let mut i = 0
  while i < pages.length() {
    if i + 1 == pages.length() {
      let p = pages[i]
      out.push({
        header_type: p.header_type,
        granule_position: granule,
        serial: p.serial,
        sequence: p.sequence,
        checksum: p.checksum,
        segments: p.segments,
        payload: p.payload,
      })
    } else {
      out.push(pages[i])
    }
    i = i + 1
  }
  encode_pages_checked(out)
}

///|
fn expected_gain_peak(base_peak : Int32, gain_q78 : Int32) -> Int32 {
  let factor = @math.pow(10.0, gain_q78.to_double() / (20.0 * 256.0))
  (base_peak.to_double() * factor).to_int()
}

///|
fn abs_int(v : Int32) -> Int32 {
  if v < 0 {
    -v
  } else {
    v
  }
}

///|
test "to-wav: Vorbis empty audio packets (first/middle), truncated setup and packet anomalies are rejected (A2)" {
  let full = fixture_bytes("testdata/ogg/vorbis_sample.ogg")
  let pkts = fixture_packets(full)
  assert_true(pkts.length() >= 20)
  let headers : Array[Bytes] = [pkts[0], pkts[1], pkts[2]]
  let audio : Array[Bytes] = []
  let mut i = 3
  while i < pkts.length() {
    audio.push(pkts[i])
    i = i + 1
  }

  // Rebuilt baseline is still a structurally valid, single-stream Ogg file.
  let legal = build_vorbis_ogg(headers, audio, 44100L)
  assert_true(!@ogg.has_errors(@ogg.verify_bytes(legal.exact_view())))

  // 1) Empty audio packet at the first audio position.
  let empty_first_audio : Array[Bytes] = [b""]
  for a in audio {
    empty_first_audio.push(a)
  }
  let empty_first = build_vorbis_ogg(headers, empty_first_audio, 44100L)
  match to_wav(empty_first, 16) {
    Err(e) => {
      assert_true(e.contains("Vorbis audio packet 1"))
      assert_true(e.contains("empty"))
    }
    Ok(_) =>
      abort("empty Vorbis audio packet at first position must be rejected")
  }
  // Root cause: the vendored decoder itself must return Err, not OOB-read.
  match @moonvorbis.decode_ogg(empty_first) {
    Err(_) => ()
    Ok(_) => abort("vendored moonvorbis accepted an empty first audio packet")
  }

  // 2) Empty audio packet at the 10th audio position (index 9, middle).
  let empty_mid_audio : Array[Bytes] = []
  let mut j = 0
  while j < audio.length() {
    if j == 9 {
      empty_mid_audio.push(b"")
    }
    empty_mid_audio.push(audio[j])
    j = j + 1
  }
  let empty_mid = build_vorbis_ogg(headers, empty_mid_audio, 44100L)
  match to_wav(empty_mid, 16) {
    Err(e) => {
      assert_true(e.contains("Vorbis audio packet 10"))
      assert_true(e.contains("empty"))
    }
    Ok(_) =>
      abort("empty Vorbis audio packet at 10th position must be rejected")
  }
  match @moonvorbis.decode_ogg(empty_mid) {
    Err(_) => ()
    Ok(_) =>
      abort("vendored moonvorbis accepted an empty mid-stream audio packet")
  }

  // 3) 7-byte setup (magic only) and other truncated setup prefixes: the
  // pipeline must return Err (never a panic / out-of-bounds read).
  let setup = headers[2]
  let cuts : Array[Int32] = [7, 8, 16, 32, 64, setup.length() - 1]
  for cut in cuts {
    let bad_headers : Array[Bytes] = [
      headers[0],
      headers[1],
      bytes_prefix(setup, cut),
    ]
    let bad = build_vorbis_ogg(bad_headers, [audio[0]], 0L)
    match to_wav(bad, 16) {
      Err(e) =>
        if cut == 7 {
          assert_true(e.contains("Vorbis setup header"))
          assert_true(e.contains("at least 8"))
        } else {
          assert_true(e.contains("Vorbis decode failed") || e.contains("setup"))
        }
      Ok(_) =>
        abort(
          "truncated Vorbis setup (" +
          cut.to_string() +
          " bytes) must be rejected",
        )
    }
    match @moonvorbis.decode_ogg(bad) {
      Err(_) => ()
      Ok(_) =>
        abort("vendored moonvorbis accepted truncated setup " + cut.to_string())
    }
  }

  // 4) Comment header with bad magic / too short.
  let bad_comment_headers : Array[Bytes] = [
    headers[0],
    b"\x03vorbis",
    headers[2],
  ]
  let bad_comment = build_vorbis_ogg(bad_comment_headers, [audio[0]], 0L)
  match to_wav(bad_comment, 16) {
    Err(e) => assert_true(e.contains("Vorbis comment header"))
    Ok(_) => abort("bad Vorbis comment header must be rejected")
  }

  // 5) Header-type (LSB=1) packet in the audio region.
  let bad_audio = build_vorbis_ogg(headers, [b"\x01"], 0L)
  match to_wav(bad_audio, 16) {
    Err(e) => assert_true(e.contains("packet type bit 1"))
    Ok(_) => abort("header-type packet in Vorbis audio region must be rejected")
  }
}

///|
test "to-wav: OpusHead output_gain (Q7.8 dB) is applied to Opus WAV only (B3)" {
  let base_ogg = fixture_bytes("testdata/media/opus_500ms_celt_mono.ogg")
  // gain=0 patch must reproduce the fixture byte-for-byte.
  assert_true(with_opus_output_gain(base_ogg, 0).equal(base_ogg))

  let gains : Array[Int32] = [0, 256, -256, 1536, -1536, 6144]
  let wavs : Array[Bytes] = []
  let sums : Array[Int64] = []
  let peaks : Array[Int32] = []
  for gain in gains {
    let ogg = with_opus_output_gain(base_ogg, gain)
    assert_true(!@ogg.has_errors(@ogg.verify_bytes(ogg.exact_view())))
    let bytes = match to_wav(ogg, 16) {
      Ok(b) => b
      Err(e) => abort("to_wav gain " + gain.to_string() + ": " + e)
    }
    let f = parse_wav_or_abort(bytes)
    assert_eq(f.spec.channels, 1)
    assert_eq(f.spec.sample_rate, 48000)
    assert_eq(f.spec.bits_per_sample, 16)
    assert_eq(f.frames, 24000)
    assert_eq(f.data.length(), 24000 * 2)
    let s = wav_ints(f)
    assert_eq(s.length(), 24000)
    let mut sum : Int64 = 0L
    let mut peak = 0
    for v in s {
      let a = abs_int(v)
      sum += a.to_int64()
      if a > peak {
        peak = a
      }
    }
    wavs.push(bytes)
    sums.push(sum)
    peaks.push(peak)
  }

  // Every nonzero gain produces a different WAV than gain=0.
  let nonzero : Array[Int32] = [1, 2, 3, 4, 5]
  for idx in nonzero {
    assert_true(!wavs[idx].equal(wavs[0]))
  }
  // Energy ordering follows 10^(gain / (20*256)): -6, -1, 0, +1, +6, +24 dB.
  assert_true(sums[4] < sums[2])
  assert_true(sums[2] < sums[0])
  assert_true(sums[0] < sums[1])
  assert_true(sums[1] < sums[3])
  assert_true(sums[3] < sums[5])
  // Peaks scale by the RFC 7845 §5.1 factor (within integer quantization).
  let base_peak = peaks[0]
  assert_true(base_peak > 1000 && base_peak < 30000)
  let scaled : Array[Int32] = [1, 2, 3, 4]
  for idx in scaled {
    let expected = expected_gain_peak(base_peak, gains[idx])
    let diff = abs_int(peaks[idx] - expected)
    assert_true(diff <= 8)
  }
  // +24 dB would overflow 16-bit PCM; output must clip to full scale, not wrap.
  assert_eq(peaks[5], 32767)
}

///|
test "to-wav: Opus granule is checked as Int64 and over-long/wrapped granules are rejected (B4)" {
  let base_ogg = fixture_bytes("testdata/media/opus_500ms_celt_mono.ogg")
  // Fixture: 9 x 60 ms CELT frames decode to 25920 samples; pre-skip 312;
  // nominal granule 24312 => 24000 output frames.
  let base_wav = match to_wav(base_ogg, 16) {
    Ok(b) => b
    Err(e) => abort("to_wav baseline: " + e)
  }
  let base_f = parse_wav_or_abort(base_wav)
  assert_eq(base_f.frames, 24000)

  // Maximum representable output: granule 25920 => 25920 - 312 = 25608 frames.
  let max_wav = match to_wav(with_final_granule(base_ogg, 25920L), 16) {
    Ok(b) => b
    Err(e) =>
      abort("granule 25920 (all decoded samples) must be accepted: " + e)
  }
  let max_f = parse_wav_or_abort(max_wav)
  assert_eq(max_f.frames, 25608)
  assert_eq(max_f.data.length(), 25608 * 2)

  // One sample beyond the decodable output, and the Int32-truncation cases:
  //   2^32 + 312       -> old code truncated to 312 and emitted 0 frames
  //   2^32 + 312 + 100 -> old code truncated to 412 and emitted 100 frames
  //   2^32 + 24312     -> old code truncated to 24312 and "succeeded" with 24000
  let bad_granules : Array[Int64] = [
    25921L, 4294967608L, 4294967708L, 4294991608L,
  ]
  for g in bad_granules {
    let bad = with_final_granule(base_ogg, g)
    match to_wav(bad, 16) {
      Err(e) => {
        assert_true(e.contains("granule"))
        assert_true(e.contains("超出可输出帧数"))
      }
      Ok(_) => abort("granule " + g.to_string() + " must be rejected")
    }
  }
  // Root-cause check on the vendored decoder: Err (not 0/100 frames).
  let bad = with_final_granule(base_ogg, 4294967708L)
  match @moonopus.decode_opus_pcm(bad) {
    Err(e) => assert_true(e.contains("granule"))
    Ok(samples) =>
      abort(
        "decode_opus_pcm accepted wrapped granule and produced " +
        samples.length().to_string() +
        " samples",
      )
  }
}

///|
test "to-wav: grossly overlong Vorbis granules are rejected and bounded end padding clamps (B5)" {
  let full = fixture_bytes("testdata/ogg/vorbis_sample.ogg")
  let pkts = fixture_packets(full)
  // 48 packets = 3 headers + 45 audio; real 1 s stereo 44.1 kHz sample
  // (decoded before trim: 44608 samples, nominal final granule 44100).
  assert_eq(pkts.length(), 48)
  let headers : Array[Bytes] = [pkts[0], pkts[1], pkts[2]]
  let audio : Array[Bytes] = []
  let mut i = 3
  while i < pkts.length() {
    audio.push(pkts[i])
    i = i + 1
  }
  assert_eq(audio.length(), 45)

  // Legal trimming: granule=22050 (half of the 44100-frame sample) must work.
  let trimmed = build_vorbis_ogg(headers, audio, 22050L)
  let wav = match to_wav(trimmed, 16) {
    Ok(b) => b
    Err(e) => abort("legal Vorbis granule 22050 trim failed: " + e)
  }
  let f = parse_wav_or_abort(wav)
  assert_eq(f.spec.channels, 2)
  assert_eq(f.spec.sample_rate, 44100)
  assert_eq(f.frames, 22050)
  assert_eq(f.data.length(), 22050 * 2 * 2)

  // A 5-packet real audio prefix decodes to 3648 frames. Treated as a
  // complete stream with granule 3648 it is legal (exact boundary).
  let prefix5 : Array[Bytes] = []
  for j in 0..<5 {
    prefix5.push(audio[j])
  }
  let w5 = match to_wav(build_vorbis_ogg(headers, prefix5, 3648L), 16) {
    Ok(b) => b
    Err(e) => abort("legal 5-packet Vorbis prefix (granule 3648): " + e)
  }
  let f5 = parse_wav_or_abort(w5)
  assert_eq(f5.frames, 3648)
  assert_eq(f5.data.length(), 3648 * 2 * 2)

  // Bounded encoder end padding is legal: a real ffmpeg/libvorbis 3.794 s file
  // has granule 167315 while both it and ffmpeg decode 166400 frames (~915
  // frames of end padding). Allow up to the Vorbis maximum block size (8192)
  // and clamp to the decoded length, matching ffmpeg.
  let small_pad = build_vorbis_ogg(headers, prefix5, 3649L)
  match to_wav(small_pad, 16) {
    Ok(b) => {
      let fp = parse_wav_or_abort(b)
      assert_eq(fp.frames, 3648)
      assert_eq(fp.data.length(), 3648 * 2 * 2)
    }
    Err(e) =>
      abort("bounded Vorbis end padding (3649 vs 3648) must clamp: " + e)
  }

  // Granules beyond decoded + 8192 are grossly inconsistent and must Err.
  let bad_granules : Array[Int64] = [20000L, 92100L, 1099511627776L]
  for g in bad_granules {
    let bad = build_vorbis_ogg(headers, prefix5, g)
    match to_wav(bad, 16) {
      Err(e) => {
        assert_true(e.contains("granule"))
        assert_true(e.contains("end-padding bound"))
      }
      Ok(_) =>
        abort(
          "Vorbis granule " +
          g.to_string() +
          " above decoded 3648 + 8192 must be rejected",
        )
    }
  }

  // Full 1 s B5 repro: granule 92100 while only 44608 samples decode; far
  // beyond the 8192-frame end-padding bound -> Err.
  let bad_full = build_vorbis_ogg(headers, audio, 92100L)
  match to_wav(bad_full, 16) {
    Err(e) => {
      assert_true(e.contains("granule"))
      assert_true(e.contains("end-padding bound"))
    }
    Ok(_) => abort("Vorbis granule 92100 above decoded 44608 must be rejected")
  }

  // Deleted packet with a grossly impossible granule: drop the last of the 5
  // audio packets and claim 3648+20000 -> Err. A *small* deletion gap (<=8192
  // frames) cannot be distinguished from legal encoder end padding using the
  // Ogg granule alone and is a documented residual limitation (the report's
  // full-track 44032-vs-44100 case is of this kind).
  let prefix4 : Array[Bytes] = []
  for j in 0..<4 {
    prefix4.push(audio[j])
  }
  let deleted = build_vorbis_ogg(headers, prefix4, 3648L + 20000L)
  match to_wav(deleted, 16) {
    Err(e) => {
      assert_true(e.contains("granule"))
      assert_true(e.contains("end-padding bound"))
    }
    Ok(w) => {
      let fd = parse_wav_or_abort(w)
      abort(
        "Vorbis stream with a grossly overlong granule must be rejected (got " +
        fd.frames.to_string() +
        " frames)",
      )
    }
  }
  match @moonvorbis.decode_ogg(deleted) {
    Err(_) => ()
    Ok(_) => abort("vendored moonvorbis accepted a grossly overlong granule")
  }
}

///|
test "to-wav: Opus DTX/empty frames, empty packets and chained/multiplexed Ogg are rejected (C13)" {
  let base = fixture_bytes("testdata/media/opus_60ms_celt_mono.ogg")
  let pkts = fixture_packets(base)
  assert_eq(pkts.length(), 4)
  let head = pkts[0]
  let tags = pkts[1]
  let a0 = pkts[2]
  let a1 = pkts[3]

  // 0-byte Opus audio packet: pipeline preflight rejects before decoding.
  let empty_audio : Array[Bytes] = [head, tags, b""]
  match to_wav(build_opus_ogg(empty_audio, 3192L), 16) {
    Err(e) => {
      assert_true(e.contains("Opus audio packet 1"))
      assert_true(e.contains("empty"))
    }
    Ok(_) => abort("empty Opus audio packet must be rejected")
  }

  // DTX / empty frames: 1-byte CELT packet [0xf8] (config 31, mono, code 0)
  // has a 0-byte frame payload; [0xf8, 0x00] has a 1-byte frame payload. The
  // CELT-only decoder has no PLC,
  // so both must be rejected (never decoded as silence).
  let dtx_packets : Array[Bytes] = [b"\xf8", b"\xf8\x00"]
  for dtx in dtx_packets {
    let stream : Array[Bytes] = [head, tags, dtx]
    match to_wav(build_opus_ogg(stream, 0L), 16) {
      Err(e) => assert_true(e.contains("DTX") || e.contains("PLC"))
      Ok(_) =>
        abort("Opus DTX/empty frame must be rejected, not treated as silence")
    }
  }
  // Code 3 CBR with M=3 zero-length frames ([0xfb, 0x03]): rejected as
  // DTX/PLC (or malformed if a stricter packet validator runs first).
  let zero_frames : Array[Bytes] = [head, tags, b"\xfb\x03"]
  match to_wav(build_opus_ogg(zero_frames, 0L), 16) {
    Err(e) =>
      assert_true(
        e.contains("DTX") || e.contains("PLC") || e.contains("malformed"),
      )
    Ok(_) => abort("zero-length Opus code-3 frames must be rejected")
  }

  // Grouped multiplexing with two logical streams (all BOS pages precede any
  // data page, so this is structurally valid Ogg): to_wav only supports a
  // single non-chained stream and must reject.
  let w = @ogg.PacketWriter::new()
  let s1 = 0x1111U
  let s2 = 0x2222U
  let endpage = @ogg.PacketWriteEndInfo::EndPage
  w.write_packet(head, s1, endpage, 0L)
  w.write_packet(head, s2, endpage, 0L)
  w.write_packet(tags, s1, endpage, 0L)
  w.write_packet(tags, s2, endpage, 0L)
  w.write_packet(a0, s1, endpage, 0L)
  w.write_packet(a0, s2, endpage, 0L)
  w.write_packet(a1, s1, @ogg.PacketWriteEndInfo::EndStream, 3192L)
  w.write_packet(a1, s2, @ogg.PacketWriteEndInfo::EndStream, 3192L)
  let multi = w.to_bytes()
  match to_wav(multi, 16) {
    Err(e) =>
      assert_true(
        e.contains("non-chained") ||
        e.contains("BOS") ||
        e.contains("verification"),
      )
    Ok(_) => abort("multiplexed Ogg streams must be rejected by to-wav")
  }

  // Chained streams: two complete Opus streams back to back (distinct serials)
  // must also be rejected.
  let chained = bytes_concat(
    build_opus_ogg_serial([head, tags, a0, a1], 3192L, 0x1111U),
    build_opus_ogg_serial([head, tags, a0, a1], 3192L, 0x2222U),
  )
  match to_wav(chained, 16) {
    Err(_) => ()
    Ok(_) => abort("chained Ogg streams must be rejected by to-wav")
  }
}

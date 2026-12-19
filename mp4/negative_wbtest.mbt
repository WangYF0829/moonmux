// MP4 fail-closed validation tests: Int64 box/sample-table bounds (A1),
// complete Opus packet validation on remux (A3), dOps/OpusHead channel mapping
// semantics (A4/B2), strict sample tables and duplicate box rejection
// (B10/N1), OpusTags trailing padding on remux (B1), and unsigned
// input_sample_rate (C12).

// ---------------------------------------------------------------- test helpers

///|
fn vt_u32(v : Int32) -> Bytes {
  let b = Buffer(capacity=4)
  push_u32be(b, v)
  b.to_bytes()
}

///|
fn vt_patch_u32(data : Bytes, off : Int32, v : Int32) -> Bytes {
  let b = Buffer(capacity=data.length())
  b.write_bytesview(data.exact_view(start=0, end=off))
  push_u32be(b, v)
  b.write_bytesview(data.exact_view(start=off + 4, end=data.length()))
  b.to_bytes()
}

///|
fn vt_patch_byte(data : Bytes, off : Int32, v : Byte) -> Bytes {
  let b = Buffer(capacity=data.length())
  b.write_bytesview(data.exact_view(start=0, end=off))
  b.write_byte(v)
  b.write_bytesview(data.exact_view(start=off + 1, end=data.length()))
  b.to_bytes()
}

///|
fn vt_find_tag(data : Bytes, tag : String) -> Int32 {
  let t = @utf8.encode(tag)
  let n = data.length()
  let mut found = -1
  let mut i = 0
  while i + 4 <= n && found < 0 {
    if data[i] == t[0] &&
      data[i + 1] == t[1] &&
      data[i + 2] == t[2] &&
      data[i + 3] == t[3] {
      found = i
    }
    i = i + 1
  }
  if found < 0 {
    abort("tag not found in test MP4: " + tag)
  }
  found
}

///|
/// Build an OpusHead with pre_skip=312, output_gain=0, version=1. For
/// non-zero families, streams/coupled/mapping are written after the family.
fn vt_head(
  channels : Int32,
  family : Int32,
  streams : Int32,
  coupled : Int32,
  mapping : Array[Int32],
  rate : Int32,
) -> Bytes {
  let b = Buffer()
  b.write_bytesview(b"OpusHead".exact_view())
  b.write_byte((1 : Byte))
  b.write_byte(channels.to_byte())
  b.write_byte((0x38 : Byte)) // pre_skip 312 = 0x0138 LE
  b.write_byte((0x01 : Byte))
  b.write_uint_le(rate.reinterpret_as_uint())
  b.write_byte((0 : Byte))
  b.write_byte((0 : Byte))
  b.write_byte(family.to_byte())
  if family != 0 {
    b.write_byte(streams.to_byte())
    b.write_byte(coupled.to_byte())
    for m in mapping {
      b.write_byte(m.to_byte())
    }
  }
  b.to_bytes()
}

///|
fn vt_ftyp() -> Bytes {
  ftyp_box("M4A ", 0, ["M4A ", "isom", "iso2", "mp41"])
}

///|
fn vt_chunk_offset() -> Int32 {
  vt_ftyp().length() + 8
}

///|
fn vt_stsd_for_entry(entry : Bytes) -> Bytes {
  full_box("stsd", 0, 0, concat_bytes([u32_one(), entry]))
}

///|
/// Build an Opus sample entry with explicit channelcount and dOps boxes
/// (allows constructing malformed/mismatched entries for negative tests).
fn vt_opus_entry_with_dops(
  entry_channels : Int32,
  dops_boxes : Array[Bytes],
) -> Bytes {
  let body = Buffer(capacity=64)
  push_u16be(body, 0)
  push_u16be(body, 0)
  push_u16be(body, 0)
  push_u16be(body, 1) // data_reference_index
  push_u16be(body, 0) // version
  push_u16be(body, 0) // revision
  push_u32be(body, 0) // vendor
  push_u16be(body, entry_channels)
  push_u16be(body, 16) // sample_size
  push_u16be(body, 0) // compression_id
  push_u16be(body, 0) // packet_size
  push_u32be(body, 48000 << 16) // sample_rate 16.16
  for d in dops_boxes {
    body.write_bytesview(d.exact_view())
  }
  box("Opus", body.to_bytes())
}

///|
fn vt_movie_duration(total_samples : Int32, pre_skip : Int32) -> Int32 {
  let content = if total_samples > pre_skip {
    total_samples - pre_skip
  } else {
    0
  }
  ((content.to_int64() * 1000L + 47999L) / 48000L).to_int()
}

///|
fn vt_mp4_from_moov_children(
  moov_children : Array[Bytes],
  mdat_payload : Bytes,
) -> Bytes {
  concat_bytes([
    vt_ftyp(),
    box("mdat", mdat_payload),
    box("moov", concat_bytes(moov_children)),
  ])
}

///|
fn vt_mp4_from_trak_children(
  pre_skip : Int32,
  total_samples : Int32,
  trak_children : Array[Bytes],
  mdat_payload : Bytes,
) -> Bytes {
  let md = vt_movie_duration(total_samples, pre_skip)
  let trak = box("trak", concat_bytes(trak_children))
  vt_mp4_from_moov_children([mvhd_box(1000, md), trak], mdat_payload)
}

///|
fn vt_minf_from_stbl_box(stbl : Bytes) -> Bytes {
  box("minf", concat_bytes([smhd_box(), dinf_box(), stbl]))
}

///|
fn vt_minf_of_stbl_children(stbl_children : Array[Bytes]) -> Bytes {
  vt_minf_from_stbl_box(box("stbl", concat_bytes(stbl_children)))
}

///|
fn vt_mp4_from_stbl_children(
  pre_skip : Int32,
  total_samples : Int32,
  stbl_children : Array[Bytes],
  mdat_payload : Bytes,
) -> Bytes {
  let md = vt_movie_duration(total_samples, pre_skip)
  let content = if total_samples > pre_skip {
    total_samples - pre_skip
  } else {
    0
  }
  let mdia = box(
    "mdia",
    concat_bytes([
      mdhd_box(48000, total_samples),
      hdlr_box("soun", "SoundHandler"),
      vt_minf_of_stbl_children(stbl_children),
    ]),
  )
  let trak = box(
    "trak",
    concat_bytes([tkhd_box(1, md), edts_box(pre_skip, content), mdia]),
  )
  vt_mp4_from_moov_children([mvhd_box(1000, md), trak], mdat_payload)
}

///|
fn vt_stsc_box(
  entries : Array[(Int32, Int32, Int32)],
  version : Int32,
  flags : Int32,
) -> Bytes {
  let b = Buffer(capacity=8 + entries.length() * 12)
  push_u32be(b, entries.length())
  for e in entries {
    let (first, spc, desc) = e
    push_u32be(b, first)
    push_u32be(b, spc)
    push_u32be(b, desc)
  }
  full_box("stsc", version, flags, b.to_bytes())
}

///|
fn vt_stco_raw_box(
  offsets : Array[Int32],
  version : Int32,
  flags : Int32,
) -> Bytes {
  let b = Buffer(capacity=8 + offsets.length() * 4)
  push_u32be(b, offsets.length())
  for v in offsets {
    push_u32be(b, v)
  }
  full_box("stco", version, flags, b.to_bytes())
}

///|
fn vt_co64_box(offsets : Array[Int64]) -> Bytes {
  let b = Buffer(capacity=8 + offsets.length() * 8)
  push_u32be(b, offsets.length())
  for v in offsets {
    push_u32be(b, (v >> 32).to_int())
    push_u32be(b, v.to_int())
  }
  full_box("co64", 0, 0, b.to_bytes())
}

///|
fn vt_two_sample_children(head : Bytes) -> Array[Bytes] {
  let runs : Array[(Int32, Int32)] = [(1, 2880), (1, 312)]
  let sizes : Array[Int32] = [2, 2]
  [
    stsd_box(head),
    stts_box(runs),
    stsc_box(2),
    stsz_box(sizes),
    stco_box(vt_chunk_offset()),
  ]
}

///|
fn vt_two_sample_mp4(head : Bytes) -> Bytes {
  vt_mp4_from_stbl_children(
    312,
    3192,
    vt_two_sample_children(head),
    b"\xfb\x03\xfb\x03",
  )
}

///|
fn vt_simple_mp4(head : Bytes) -> Bytes {
  let runs : Array[(Int32, Int32)] = [(1, 2880)]
  let sizes : Array[Int32] = [2]
  let stbl : Array[Bytes] = [
    stsd_box(head),
    stts_box(runs),
    stsc_box(1),
    stsz_box(sizes),
    stco_box(vt_chunk_offset()),
  ]
  vt_mp4_from_stbl_children(0, 2880, stbl, b"\xfb\x03")
}

///|
fn vt_expect_inspect_err(data : Bytes, needle : String) -> Unit {
  match inspect(data) {
    Err(e) =>
      if !e.contains(needle) {
        abort("expected inspect error containing '" + needle + "', got: " + e)
      }
    Ok(info) =>
      abort(
        "expected inspect error containing '" +
        needle +
        "', got " +
        info.tracks.length().to_string() +
        " track(s)",
      )
  }
}

///|
fn vt_expect_demux_err(data : Bytes, needle : String) -> Unit {
  match demux_mp4_opus(data) {
    Err(e) =>
      if !e.contains(needle) {
        abort("expected demux error containing '" + needle + "', got: " + e)
      }
    Ok(_) => abort("expected demux error containing '" + needle + "'")
  }
}

///|
fn vt_ogg_of_packets(
  first : Bytes,
  tags : Bytes,
  audio : Array[Bytes],
  last_granule : Int64,
) -> Bytes {
  let writer = @ogg.PacketWriter::new()
  let serial : UInt32 = 0x1234U
  writer.write_packet(first, serial, @ogg.PacketWriteEndInfo::EndPage, 0L)
  writer.write_packet(tags, serial, @ogg.PacketWriteEndInfo::EndPage, 0L)
  let mut cum = 0L
  let mut i = 0
  while i < audio.length() {
    let dur = match @codec.opus_packet_samples(audio[i].exact_view()) {
      Ok(v) => v.to_int64()
      Err(_) => 0L
    }
    cum = cum + dur
    let info = if i + 1 == audio.length() {
      @ogg.PacketWriteEndInfo::EndStream
    } else {
      @ogg.PacketWriteEndInfo::NormalPacket
    }
    let granule = if i + 1 == audio.length() { last_granule } else { cum }
    writer.write_packet(audio[i], serial, info, granule)
    i = i + 1
  }
  writer.to_bytes()
}

// ---------------------------------------------------------------- A1: bounds

///|
test "mp4 A1: oversized and wrapped box sizes are typed errors, never panics" {
  // 32-byte ftyp + top-level free box with size 0x7FFFFFFF. At offset 24 the
  // old Int32 `off + size` wrapped negative and walked past the file.
  let b = Buffer()
  b.write_bytesview(ftyp_box("M4A ", 0, ["M4A ", "isom"]).exact_view())
  push_u32be(b, 0x7FFFFFFF)
  b.write_bytesview(b"free".exact_view())
  let evil = b.to_bytes()
  assert_eq(evil.length(), 32)
  assert_true(is_mp4(evil.exact_view()))
  vt_expect_inspect_err(evil, "exceeds")
  vt_expect_demux_err(evil, "exceeds")
  // Unsigned sizes >= 2^31 must not turn negative or wrap.
  let base = ftyp_box("M4A ", 0, ["M4A ", "isom"])
  for raw in [0x80000000, -1, 0xFFFFFFF8] {
    let c = Buffer()
    c.write_bytesview(base.exact_view())
    push_u32be(c, raw)
    c.write_bytesview(b"free".exact_view())
    vt_expect_inspect_err(c.to_bytes(), "exceeds")
  }
  // A size smaller than the 8-byte header is rejected.
  let tiny = Buffer()
  tiny.write_bytesview(base.exact_view())
  push_u32be(tiny, 4)
  tiny.write_bytesview(b"free".exact_view())
  vt_expect_inspect_err(tiny.to_bytes(), "out of range")
  // 64-bit largesize: huge positive and negative wrap values are rejected.
  let big = Buffer()
  big.write_bytesview(base.exact_view())
  push_u32be(big, 1)
  big.write_bytesview(b"free".exact_view())
  push_u32be(big, 0x7FFFFFFF)
  push_u32be(big, -1)
  vt_expect_inspect_err(big.to_bytes(), "exceeds")
  let negbig = Buffer()
  negbig.write_bytesview(base.exact_view())
  push_u32be(negbig, 1)
  negbig.write_bytesview(b"free".exact_view())
  push_u32be(negbig, -1)
  push_u32be(negbig, -1)
  vt_expect_inspect_err(negbig.to_bytes(), "out of range")
  // The same 0x7FFFFFFF child box nested one level deep (inside moov).
  let child = Buffer()
  push_u32be(child, 0x7FFFFFFF)
  child.write_bytesview(b"free".exact_view())
  let nested = concat_bytes([base, box("moov", child.to_bytes())])
  vt_expect_inspect_err(nested, "exceeds")
}

///|
test "mp4 A1: sample-table entry counts and pos+size cannot wrap Int32" {
  let head = vt_head(1, 0, 1, 0, [], 48000)
  let base = vt_two_sample_mp4(head)
  match inspect(base) {
    Ok(info) => {
      assert_eq(info.tracks.length(), 1)
      assert_eq(info.tracks[0].sample_count, 2)
      assert_eq(info.tracks[0].total_samples, 3192L)
    }
    Err(e) => abort("valid custom baseline rejected: " + e)
  }
  // stts entry count 0x20000000: entries * 8 wraps Int32 to 0.
  let stts_body = vt_find_tag(base, "stts") + 4
  let bad_stts = vt_patch_u32(base, stts_body + 4, 0x20000000)
  vt_expect_inspect_err(bad_stts, "stts entry table is truncated")
  vt_expect_demux_err(bad_stts, "stts entry table is truncated")
  // stsc entry count 0x15555556: entries * 12 wraps Int32 to 8.
  let stsc_body = vt_find_tag(base, "stsc") + 4
  let bad_stsc = vt_patch_u32(base, stsc_body + 4, 0x15555556)
  vt_expect_inspect_err(bad_stsc, "stsc entry table is truncated")
  vt_expect_demux_err(bad_stsc, "stsc entry table is truncated")
  // stts second entry count 0x7FFFFFFF: out.length() + n used to wrap
  // negative and enter ~2^31 push iterations. Must fail immediately.
  let bad_n = vt_patch_u32(base, stts_body + 16, 0x7FFFFFFF)
  vt_expect_inspect_err(bad_n, "more samples than stsz")
  vt_expect_demux_err(bad_n, "more samples than stsz")
  // stsz count / stco count out of range.
  let stsz_body = vt_find_tag(base, "stsz") + 4
  vt_expect_inspect_err(
    vt_patch_u32(base, stsz_body + 8, 0x20000000),
    "sample count is out of range",
  )
  let stco_body = vt_find_tag(base, "stco") + 4
  vt_expect_inspect_err(
    vt_patch_u32(base, stco_body + 4, 0x20000000),
    "chunk offset count is out of range",
  )
  // stsz uniform sample size with the sign bit set is rejected.
  vt_expect_inspect_err(
    vt_patch_u32(base, stsz_body + 4, -2147483648),
    "uniform sample size is out of range",
  )
  // pos + size wrapping Int32: stco offset 0x7FFFFFF0 + stsz size 0x20.
  let stco_entry = stco_body + 8
  let stsz_first = stsz_body + 12
  let wrap1 = vt_patch_u32(
    vt_patch_u32(base, stco_entry, 0x7FFFFFF0),
    stsz_first,
    0x20,
  )
  vt_expect_inspect_err(wrap1, "points outside the file")
  vt_expect_demux_err(wrap1, "points outside the file")
  // offset 0x40000000 + size 0x40000000 -> 2^31, which wrapped to INT_MIN.
  let wrap2 = vt_patch_u32(
    vt_patch_u32(base, stco_entry, 0x40000000),
    stsz_first,
    0x40000000,
  )
  vt_expect_inspect_err(wrap2, "points outside the file")
  vt_expect_demux_err(wrap2, "points outside the file")
  // Each bad field alone is also rejected.
  vt_expect_inspect_err(
    vt_patch_u32(base, stco_entry, 0x40000000),
    "points outside the file",
  )
  vt_expect_inspect_err(
    vt_patch_u32(base, stsz_first, 0x40000000),
    "points outside the file",
  )
  // co64 offsets beyond Int32 range are rejected (no truncation to Int32).
  let stbl : Array[Bytes] = [
    stsd_box(head),
    stts_box([(1, 2880), (1, 312)]),
    stsc_box(2),
    stsz_box([2, 2]),
    vt_co64_box([40L]),
  ]
  let co64_ok = vt_mp4_from_stbl_children(312, 3192, stbl, b"\xfb\x03\xfb\x03")
  match inspect(co64_ok) {
    Ok(info) => assert_eq(info.tracks[0].sample_count, 2)
    Err(e) => abort("valid co64 MP4 rejected: " + e)
  }
  for bad_off in [0x80000000L, 0x100000000L, 0x7FFFFFFFFFFFFFFFL] {
    let bad_stbl : Array[Bytes] = [
      stsd_box(head),
      stts_box([(1, 2880), (1, 312)]),
      stsc_box(2),
      stsz_box([2, 2]),
      vt_co64_box([bad_off]),
    ]
    let m = vt_mp4_from_stbl_children(312, 3192, bad_stbl, b"\xfb\x03\xfb\x03")
    vt_expect_inspect_err(m, "co64 chunk offset is out of range")
  }
}

// ------------------------------------------------- B10: stsd/stsc semantics

///|
test "mp4 B10: multiple stsd entries, description_index and stsc order/mapping are rejected" {
  let head = vt_head(1, 0, 1, 0, [], 48000)
  let payload = b"\xfb\x03\xfb\x03"
  let entry = opus_sample_entry(head)
  let runs2 : Array[(Int32, Int32)] = [(2, 960)]
  // stsd entry_count = 2 with two entries.
  let two_stsd = full_box("stsd", 0, 0, concat_bytes([vt_u32(2), entry, entry]))
  let stbl_two : Array[Bytes] = [
    two_stsd,
    stts_box(runs2),
    stsc_box(2),
    stsz_box([2, 2]),
    stco_box(vt_chunk_offset()),
  ]
  let m_two = vt_mp4_from_stbl_children(0, 1920, stbl_two, payload)
  vt_expect_inspect_err(m_two, "sample entries")
  vt_expect_demux_err(m_two, "sample entries")
  // entry_count = 1 but a second entry follows: extra/trailing data.
  let extra_stsd = full_box(
    "stsd",
    0,
    0,
    concat_bytes([u32_one(), entry, entry]),
  )
  let stbl_extra : Array[Bytes] = [
    extra_stsd,
    stts_box(runs2),
    stsc_box(2),
    stsz_box([2, 2]),
    stco_box(vt_chunk_offset()),
  ]
  vt_expect_inspect_err(
    vt_mp4_from_stbl_children(0, 1920, stbl_extra, payload),
    "extra sample entries",
  )
  // description_index = 2 (and 0) are unsupported.
  for desc in [2, 0] {
    let stbl : Array[Bytes] = [
      stsd_box(head),
      stts_box(runs2),
      vt_stsc_box([(1, 2, desc)], 0, 0),
      stsz_box([2, 2]),
      stco_box(vt_chunk_offset()),
    ]
    let m = vt_mp4_from_stbl_children(0, 1920, stbl, payload)
    vt_expect_inspect_err(m, "sample_description_index")
    vt_expect_demux_err(m, "sample_description_index")
  }
  // stsc first run must start at chunk 1.
  let first2 : Array[Bytes] = [
    stsd_box(head),
    stts_box(runs2),
    vt_stsc_box([(2, 2, 1)], 0, 0),
    stsz_box([2, 2]),
    stco_box(vt_chunk_offset()),
  ]
  vt_expect_inspect_err(
    vt_mp4_from_stbl_children(0, 1920, first2, payload),
    "must start at chunk 1",
  )
  // Out-of-order runs and duplicate first_chunk values.
  let runs3 : Array[(Int32, Int32)] = [(3, 960)]
  for runs in [[(1, 1, 1), (3, 1, 1), (2, 1, 1)], [(1, 1, 1), (1, 1, 1)]] {
    let stbl : Array[Bytes] = [
      stsd_box(head),
      stts_box(runs3),
      vt_stsc_box(runs, 0, 0),
      stsz_box([2, 2, 2]),
      stco_box(vt_chunk_offset()),
    ]
    vt_expect_inspect_err(
      vt_mp4_from_stbl_children(0, 2880, stbl, b"\xfb\x03\xfb\x03\xfb\x03"),
      "strictly increasing",
    )
  }
  // A run starting past the last chunk described by stco is contradictory;
  // previously it was silently ignored when all samples were already mapped.
  let beyond : Array[Bytes] = [
    stsd_box(head),
    stts_box([(1, 960)]),
    vt_stsc_box([(1, 1, 1), (2, 1, 1)], 0, 0),
    stsz_box([2]),
    stco_box(vt_chunk_offset()),
  ]
  let m_beyond = vt_mp4_from_stbl_children(0, 960, beyond, b"\xfb\x03")
  vt_expect_inspect_err(m_beyond, "beyond the chunk offset table")
  vt_expect_demux_err(m_beyond, "beyond the chunk offset table")
  // stsc maps 3 samples per chunk while stsz counts only 2: previously the
  // `sample_idx < count` loop silently dropped the excess mapping.
  let too_many : Array[Bytes] = [
    stsd_box(head),
    stts_box(runs2),
    vt_stsc_box([(1, 3, 1)], 0, 0),
    stsz_box([2, 2]),
    stco_box(vt_chunk_offset()),
  ]
  let m_many = vt_mp4_from_stbl_children(0, 1920, too_many, payload)
  vt_expect_inspect_err(m_many, "more samples than stsz")
  vt_expect_demux_err(m_many, "more samples than stsz")
  // stsc maps only 1 sample while stsz counts 2.
  let too_few : Array[Bytes] = [
    stsd_box(head),
    stts_box(runs2),
    vt_stsc_box([(1, 1, 1)], 0, 0),
    stsz_box([2, 2]),
    stco_box(vt_chunk_offset()),
  ]
  vt_expect_inspect_err(
    vt_mp4_from_stbl_children(0, 1920, too_few, payload),
    "map only 1 of 2",
  )
  // Valid ordered two-chunk mapping: chunk 1 -> 1 sample, chunk 2 -> 1 sample.
  let good : Array[Bytes] = [
    stsd_box(head),
    stts_box(runs2),
    vt_stsc_box([(1, 1, 1), (2, 1, 1)], 0, 0),
    stsz_box([2, 2]),
    vt_stco_raw_box([vt_chunk_offset(), vt_chunk_offset() + 2], 0, 0),
  ]
  let m_good = vt_mp4_from_stbl_children(0, 1920, good, payload)
  match inspect(m_good) {
    Ok(info) => assert_eq(info.tracks[0].sample_count, 2)
    Err(e) => abort("valid stsc mapping rejected: " + e)
  }
}

// ---------------------------------------------------- N1/B10: box strictness

///|
test "mp4 B10/N1: FullBox version and flags are validated strictly" {
  let head = vt_head(1, 0, 1, 0, [], 48000)
  let base = vt_two_sample_mp4(head)
  // stsd/stts/stsc/stsz/stco/hdlr allow only version 0 and require flags 0.
  for tag in ["stsd", "stts", "stsc", "stsz", "stco", "hdlr"] {
    let body = vt_find_tag(base, tag) + 4
    vt_expect_inspect_err(
      vt_patch_byte(base, body, (1 : Byte)),
      "unsupported " + tag + " version 1",
    )
    vt_expect_inspect_err(
      vt_patch_byte(base, body + 1, (1 : Byte)),
      tag + " has non-zero flags",
    )
  }
  // mdhd/mvhd allow versions 0 and 1, but flags must be zero and versions
  // above 1 are unsupported.
  for tag in ["mdhd", "mvhd"] {
    let body = vt_find_tag(base, tag) + 4
    vt_expect_inspect_err(
      vt_patch_byte(base, body, (2 : Byte)),
      "unsupported " + tag + " version 2",
    )
    vt_expect_inspect_err(
      vt_patch_byte(base, body + 1, (1 : Byte)),
      tag + " has non-zero flags",
    )
  }
  // co64 is a FullBox too.
  let co64_children : Array[Bytes] = [
    stsd_box(head),
    stts_box([(1, 2880), (1, 312)]),
    stsc_box(2),
    stsz_box([2, 2]),
    vt_co64_box([40L]),
  ]
  let co64_base = vt_mp4_from_stbl_children(
    312, 3192, co64_children, b"\xfb\x03\xfb\x03",
  )
  let co64_body = vt_find_tag(co64_base, "co64") + 4
  vt_expect_inspect_err(
    vt_patch_byte(co64_base, co64_body, (1 : Byte)),
    "unsupported co64 version 1",
  )
  vt_expect_inspect_err(
    vt_patch_byte(co64_base, co64_body + 1, (1 : Byte)),
    "co64 has non-zero flags",
  )
  // mdhd version 1 is accepted (timescale at body+20).
  let v1_payload = Buffer(capacity=32)
  let mut z = 0
  while z < 16 {
    v1_payload.write_byte((0 : Byte))
    z = z + 1
  }
  push_u32be(v1_payload, 48000) // timescale at mdhd body + 20
  push_u32be(v1_payload, 0) // duration hi
  push_u32be(v1_payload, 3192) // duration lo
  push_u32be(v1_payload, 0) // language + pre_defined
  let mdhd_v1 = full_box("mdhd", 1, 0, v1_payload.to_bytes())
  let mdia = box(
    "mdia",
    concat_bytes([
      mdhd_v1,
      hdlr_box("soun", "SoundHandler"),
      vt_minf_of_stbl_children(vt_two_sample_children(head)),
    ]),
  )
  let trak = box(
    "trak",
    concat_bytes([tkhd_box(1, 60), edts_box(312, 2880), mdia]),
  )
  let v1_mp4 = vt_mp4_from_moov_children(
    [mvhd_box(1000, 60), trak],
    b"\xfb\x03\xfb\x03",
  )
  match inspect(v1_mp4) {
    Ok(info) => assert_eq(info.tracks[0].sample_count, 2)
    Err(e) => abort("valid mdhd v1 MP4 rejected: " + e)
  }
}

///|
test "mp4 N1: duplicate key boxes are rejected instead of last-wins" {
  let head = vt_head(1, 0, 1, 0, [], 48000)
  let payload = b"\xfb\x03\xfb\x03"
  let stsd = stsd_box(head)
  let stts = stts_box([(1, 2880), (1, 312)])
  let stsc = stsc_box(2)
  let stsz = stsz_box([2, 2])
  let stco = stco_box(vt_chunk_offset())
  let standard : Array[Bytes] = [stsd, stts, stsc, stsz, stco]
  // Duplicate sample-table boxes.
  let dup_cases : Array[(String, Array[Bytes])] = [
    ("stsd", [stsd, stsd, stts, stsc, stsz, stco]),
    ("stts", [stsd, stts, stts, stsc, stsz, stco]),
    ("stsc", [stsd, stts, stsc, stsc, stsz, stco]),
    ("stsz", [stsd, stts, stsc, stsz, stsz, stco]),
    ("stco", [stsd, stts, stsc, stsz, stco, stco]),
  ]
  for c in dup_cases {
    let (tag, children) = c
    let m = vt_mp4_from_stbl_children(312, 3192, children, payload)
    vt_expect_inspect_err(m, "duplicate " + tag)
    vt_expect_demux_err(m, "duplicate " + tag)
  }
  // stco and co64 together, and duplicate co64.
  let both : Array[Bytes] = [stsd, stts, stsc, stsz, stco, vt_co64_box([40L])]
  vt_expect_inspect_err(
    vt_mp4_from_stbl_children(312, 3192, both, payload),
    "both stco and co64",
  )
  let dup_co64 : Array[Bytes] = [
    stsd,
    stts,
    stsc,
    stsz,
    vt_co64_box([40L]),
    vt_co64_box([40L]),
  ]
  vt_expect_inspect_err(
    vt_mp4_from_stbl_children(312, 3192, dup_co64, payload),
    "duplicate co64",
  )
  // Duplicate dOps inside the Opus sample entry.
  let dup_dops_entry = vt_opus_entry_with_dops(1, [
    dops_box(head),
    dops_box(head),
  ])
  let dup_dops_stbl : Array[Bytes] = [
    vt_stsd_for_entry(dup_dops_entry),
    stts,
    stsc,
    stsz,
    stco,
  ]
  let m_dup_dops = vt_mp4_from_stbl_children(312, 3192, dup_dops_stbl, payload)
  vt_expect_inspect_err(m_dup_dops, "duplicate dOps")
  vt_expect_demux_err(m_dup_dops, "duplicate dOps")
  // Duplicate mdhd / hdlr / minf inside mdia.
  let mdia_body : Array[Bytes] = [
    mdhd_box(48000, 3192),
    hdlr_box("soun", "SoundHandler"),
    vt_minf_of_stbl_children(standard),
  ]
  // mdia = [mdhd, hdlr, minf]; insert a duplicate at position 0/1/2.
  for idx in [0, 1, 2] {
    let mdia_children : Array[Bytes] = []
    let mut i = 0
    while i <= mdia_body.length() {
      if i == idx {
        mdia_children.push(mdia_body[idx])
      }
      if i < mdia_body.length() {
        mdia_children.push(mdia_body[i])
      }
      i = i + 1
    }
    let expected = if idx == 0 {
      "duplicate mdhd"
    } else if idx == 1 {
      "duplicate hdlr"
    } else {
      "duplicate minf"
    }
    let mdia = box("mdia", concat_bytes(mdia_children))
    let m = vt_mp4_from_trak_children(
      312,
      3192,
      [tkhd_box(1, 60), edts_box(312, 2880), mdia],
      payload,
    )
    vt_expect_inspect_err(m, expected)
  }
  // Duplicate stbl inside minf.
  let stbl_box = box("stbl", concat_bytes(standard))
  let dup_stbl_minf = box(
    "minf",
    concat_bytes([smhd_box(), dinf_box(), stbl_box, stbl_box]),
  )
  let dup_stbl_mdia = box(
    "mdia",
    concat_bytes([
      mdhd_box(48000, 3192),
      hdlr_box("soun", "SoundHandler"),
      dup_stbl_minf,
    ]),
  )
  vt_expect_inspect_err(
    vt_mp4_from_trak_children(
      312,
      3192,
      [tkhd_box(1, 60), edts_box(312, 2880), dup_stbl_mdia],
      payload,
    ),
    "duplicate stbl",
  )
  // Duplicate mdia / tkhd / edts inside trak.
  let good_mdia = box("mdia", concat_bytes(mdia_body))
  let tkhd = tkhd_box(1, 60)
  let edts = edts_box(312, 2880)
  let trak_cases : Array[(String, Array[Bytes])] = [
    ("mdia", [tkhd, edts, good_mdia, good_mdia]),
    ("tkhd", [tkhd, tkhd, edts, good_mdia]),
    ("edts", [tkhd, edts, edts, good_mdia]),
  ]
  for c in trak_cases {
    let (tag, children) = c
    vt_expect_inspect_err(
      vt_mp4_from_trak_children(312, 3192, children, payload),
      "duplicate " + tag,
    )
  }
  // Duplicate mvhd inside moov.
  let good_trak = box("trak", concat_bytes([tkhd, edts, good_mdia]))
  vt_expect_inspect_err(
    vt_mp4_from_moov_children(
      [mvhd_box(1000, 60), mvhd_box(1000, 60), good_trak],
      payload,
    ),
    "duplicate mvhd",
  )
  // Duplicate ftyp and duplicate moov at top level.
  let base = vt_two_sample_mp4(head)
  let ftyp_len = be32_at(base, 0)
  let dup_ftyp = concat_bytes([mp4_slice(base, 0, ftyp_len), base])
  vt_expect_inspect_err(dup_ftyp, "duplicate ftyp")
  let moov_start = vt_find_tag(base, "moov") - 4
  let moov_box_bytes = mp4_slice(base, moov_start, base.length())
  let dup_moov = concat_bytes([base, moov_box_bytes])
  vt_expect_inspect_err(dup_moov, "duplicate moov")
}

// -------------------------------------------------------- A4/B2: Opus mapping

///|
test "mp4 A4/B2: dOps and sample entry channel mapping semantics are validated" {
  // Valid mono family 0 round-trip.
  let mono = vt_head(1, 0, 1, 0, [], 48000)
  let mono_mp4 = vt_simple_mp4(mono)
  match inspect(mono_mp4) {
    Ok(info) => {
      assert_eq(info.tracks[0].channels, 1)
      assert_eq(info.tracks[0].mapping_family, 0)
      assert_eq(info.tracks[0].channel_mapping.length(), 0)
    }
    Err(e) => abort("valid mono MP4 rejected: " + e)
  }
  match demux_mp4_opus(mono_mp4) {
    Ok(ogg) => {
      let pkts = ogg_packets_of(ogg)
      match @codec.parse_opus_head(pkts[0].data.exact_view()) {
        Ok(h) => {
          assert_eq(h.channels, 1)
          assert_eq(h.channel_mapping.length(), 1)
          assert_eq(h.channel_mapping[0], 0)
        }
        Err(e) => abort("rebuilt OpusHead invalid: " + e.describe())
      }
    }
    Err(e) => abort("demux valid mono MP4: " + e)
  }
  // Valid stereo family 0: dOps has no mapping table; rebuilt OpusHead
  // materializes [0, 1].
  let stereo = vt_head(2, 0, 1, 1, [], 48000)
  let stereo_mp4 = vt_simple_mp4(stereo)
  match inspect(stereo_mp4) {
    Ok(info) => {
      assert_eq(info.tracks[0].channels, 2)
      assert_eq(info.tracks[0].mapping_family, 0)
    }
    Err(e) => abort("valid stereo MP4 rejected: " + e)
  }
  // Invalid dOps channel mapping family semantics.
  let bad_heads : Array[(Bytes, String)] = [
    // family 0 with 3 channels.
    (vt_head(3, 0, 1, 2, [], 48000), "family 0 allows only 1 or 2 channels"),
    // family 1 with 9 channels (C <= 8 required).
    (
      vt_head(9, 1, 9, 0, [0, 1, 2, 3, 4, 5, 6, 7, 8], 48000),
      "at most 8 channels",
    ),
    // family 1 with S = 255, M = 255: S + M > 255.
    (vt_head(2, 1, 255, 255, [0, 1], 48000), "exceeds 255"),
    // family 1 with S = 1, M = 5: coupled > streams.
    (vt_head(2, 1, 1, 5, [0, 1], 48000), "exceeds stream count"),
    // family 1 with stream count zero.
    (vt_head(2, 1, 0, 0, [0, 1], 48000), "stream count is zero"),
    // mapping index 3 with S + M = 3 is out of range.
    (vt_head(2, 1, 2, 1, [3, 0], 48000), "out of range"),
  ]
  for c in bad_heads {
    let (head, needle) = c
    let m = vt_simple_mp4(head)
    vt_expect_inspect_err(m, needle)
    vt_expect_demux_err(m, needle)
  }
  // Valid family 1: C=2/S=2/M=1 and C=8/S=4/M=2 (with silent channels).
  let fam1_small = vt_head(2, 1, 2, 1, [0, 1], 48000)
  match inspect(vt_simple_mp4(fam1_small)) {
    Ok(info) => {
      let t = info.tracks[0]
      assert_eq(t.mapping_family, 1)
      assert_eq(t.stream_count, 2)
      assert_eq(t.coupled_count, 1)
      assert_eq(t.channel_mapping.length(), 2)
      assert_eq(t.channel_mapping[0], 0)
      assert_eq(t.channel_mapping[1], 1)
    }
    Err(e) => abort("valid family 1 (C=2/N=2/M=1) rejected: " + e)
  }
  let fam1_big = vt_head(8, 1, 4, 2, [0, 1, 2, 3, 4, 5, 255, 255], 48000)
  let big_mp4 = vt_simple_mp4(fam1_big)
  match inspect(big_mp4) {
    Ok(info) => {
      let t = info.tracks[0]
      assert_eq(t.channels, 8)
      assert_eq(t.mapping_family, 1)
      assert_eq(t.stream_count, 4)
      assert_eq(t.coupled_count, 2)
      assert_eq(t.channel_mapping.length(), 8)
      assert_eq(t.channel_mapping[6], 255)
      assert_eq(t.channel_mapping[7], 255)
    }
    Err(e) => abort("valid family 1 C=8/N=4/M=2 rejected: " + e)
  }
  // to-ogg rebuilds OpusHead from dOps; the rebuilt head must pass the codec
  // parser with the same mapping semantics.
  match demux_mp4_opus(big_mp4) {
    Ok(ogg) => {
      let pkts = ogg_packets_of(ogg)
      match @codec.parse_audio_header(pkts[0].data.exact_view()) {
        Ok(Some(@codec.AudioHeader::Opus(h))) => {
          assert_eq(h.channels, 8)
          assert_eq(h.mapping_family, 1)
          assert_eq(h.stream_count, 4)
          assert_eq(h.coupled_count, 2)
          assert_eq(h.channel_mapping.length(), 8)
          assert_eq(h.channel_mapping[6], 255)
          assert_eq(h.channel_mapping[7], 255)
        }
        _ => abort("rebuilt family 1 OpusHead was not accepted")
      }
    }
    Err(e) => abort("demux valid family 1 C=8/N=4/M=2: " + e)
  }
  // Sample entry channelcount must match dOps OutputChannelCount.
  let mismatch_a = vt_opus_entry_with_dops(2, [
    dops_box(vt_head(1, 0, 1, 0, [], 48000)),
  ])
  let mismatch_b = vt_opus_entry_with_dops(1, [
    dops_box(vt_head(2, 0, 1, 1, [], 48000)),
  ])
  for entry in [mismatch_a, mismatch_b] {
    let runs : Array[(Int32, Int32)] = [(1, 2880)]
    let sizes : Array[Int32] = [2]
    let stbl : Array[Bytes] = [
      vt_stsd_for_entry(entry),
      stts_box(runs),
      stsc_box(1),
      stsz_box(sizes),
      stco_box(vt_chunk_offset()),
    ]
    let m = vt_mp4_from_stbl_children(0, 2880, stbl, b"\xfb\x03")
    vt_expect_inspect_err(m, "does not match dOps")
    vt_expect_demux_err(m, "does not match dOps")
  }
  // Missing dOps.
  let no_dops = vt_opus_entry_with_dops(1, [])
  let runs : Array[(Int32, Int32)] = [(1, 2880)]
  let sizes : Array[Int32] = [2]
  let stbl_no : Array[Bytes] = [
    vt_stsd_for_entry(no_dops),
    stts_box(runs),
    stsc_box(1),
    stsz_box(sizes),
    stco_box(vt_chunk_offset()),
  ]
  vt_expect_inspect_err(
    vt_mp4_from_stbl_children(0, 2880, stbl_no, b"\xfb\x03"),
    "has no dOps box",
  )
}

///|
test "mp4 A4/B2: malformed dOps payload lengths and version are rejected" {
  let mono = vt_head(1, 0, 1, 0, [], 48000)
  let fam1 = vt_head(2, 1, 2, 1, [0, 1], 48000)
  let mono_payload = mp4_slice(dops_box(mono), 8, dops_box(mono).length())
  let fam1_payload = mp4_slice(dops_box(fam1), 8, dops_box(fam1).length())
  // family 0 payload is exactly 11 bytes; family 1 is 13 + C = 15 bytes.
  assert_eq(mono_payload.length(), 11)
  assert_eq(fam1_payload.length(), 15)
  // Extra trailing bytes in dOps are rejected.
  let mono_extra = concat_bytes([mono_payload, b"\x00"])
  let fam1_extra = concat_bytes([fam1_payload, b"\x00"])
  // Truncated dOps payloads.
  let mono_short = mp4_slice(mono_payload, 0, 10)
  let fam1_short = mp4_slice(fam1_payload, 0, 14)
  // dOps version must be 0 (byte 0 is the version, not a FullBox).
  let version1 = vt_patch_byte(mono_payload, 0, (1 : Byte))
  let cases : Array[(Bytes, Int32, String)] = [
    (box("dOps", mono_extra), 1, "exactly 11 bytes"),
    (
      box("dOps", fam1_extra),
      2,
      "trailing bytes after the channel mapping table",
    ),
    (box("dOps", mono_short), 1, "shorter than 11 bytes"),
    (box("dOps", fam1_short), 2, "channel mapping table is truncated"),
    (box("dOps", version1), 1, "unsupported dOps version 1"),
  ]
  for c in cases {
    let (bad_dops, channels, needle) = c
    let entry = vt_opus_entry_with_dops(channels, [bad_dops])
    let runs : Array[(Int32, Int32)] = [(1, 2880)]
    let sizes : Array[Int32] = [2]
    let stbl : Array[Bytes] = [
      vt_stsd_for_entry(entry),
      stts_box(runs),
      stsc_box(1),
      stsz_box(sizes),
      stco_box(vt_chunk_offset()),
    ]
    let m = vt_mp4_from_stbl_children(0, 2880, stbl, b"\xfb\x03")
    vt_expect_inspect_err(m, needle)
    vt_expect_demux_err(m, needle)
  }
}

// ------------------------------------------- A3/B1: remux and to-ogg checks

///|
test "mp4 A3: remux rejects malformed Opus packets and to-ogg validates samples" {
  let fix = ogg_packets_of(mp4_fixture("opus_60ms_celt_mono.ogg"))
  assert_eq(fix.length(), 4)
  let head = fix[0].data
  let tags = fix[1].data
  let last_granule = fix[fix.length() - 1].absgp_page
  // The report's [fb 43] (padding flag without a padding-length byte) and
  // other R2-R7 malformed packets must all be rejected by remux.
  let b1276 = Buffer()
  b1276.write_byte((0xfb : Byte))
  let mut k = 0
  while k < 1276 {
    b1276.write_byte((0 : Byte))
    k = k + 1
  }
  let bads : Array[Bytes] = [
    b"\xfb\x43",
    b"\xfb\x83",
    b"\xfb\x03\xaa\xbb",
    b"\xf9\x00",
    b"\xfa",
    b"\xfb",
    b"",
    b1276.to_bytes(),
  ]
  let mut bi = 0
  while bi < bads.length() {
    let ogg = vt_ogg_of_packets(head, tags, [bads[bi]], last_granule)
    match remux_ogg_opus(ogg) {
      Err(e) => assert_true(e.contains("invalid"))
      Ok(_) => abort("remux accepted malformed Opus packet #" + bi.to_string())
    }
    bi = bi + 1
  }
  // Valid synthetic code-3 packet [fb 03] (M=3, 60 ms) still remuxes.
  let valid_ogg = vt_ogg_of_packets(head, tags, [b"\xfb\x03"], 2880L)
  let valid_mp4 = match remux_ogg_opus(valid_ogg) {
    Ok(b) => b
    Err(e) => abort("remux valid [fb 03] failed: " + e)
  }
  match inspect(valid_mp4) {
    Ok(info) => {
      assert_eq(info.tracks[0].sample_count, 1)
      assert_eq(info.tracks[0].total_samples, 2880L)
    }
    Err(e) => abort("inspect remuxed valid packet: " + e)
  }
  // to-ogg validates each MP4 sample as an Opus packet: a structurally valid
  // MP4 whose sample payload is [fb 43] is rejected by demux_mp4_opus.
  let mono = vt_head(1, 0, 1, 0, [], 48000)
  let runs : Array[(Int32, Int32)] = [(1, 2880)]
  let sizes : Array[Int32] = [2]
  let bad_stbl : Array[Bytes] = [
    stsd_box(mono),
    stts_box(runs),
    stsc_box(1),
    stsz_box(sizes),
    stco_box(vt_chunk_offset()),
  ]
  let bad_sample_mp4 = vt_mp4_from_stbl_children(0, 2880, bad_stbl, b"\xfb\x43")
  // inspect is metadata-only and accepts it; to-ogg must reject it.
  match inspect(bad_sample_mp4) {
    Ok(info) => assert_eq(info.tracks[0].sample_count, 1)
    Err(e) => abort("metadata-only inspect of sample table failed: " + e)
  }
  vt_expect_demux_err(bad_sample_mp4, "not a valid Opus packet")
  // A valid synthetic sample round-trips through to-ogg.
  let good_mp4 = vt_simple_mp4(mono)
  match demux_mp4_opus(good_mp4) {
    Ok(ogg) => {
      assert_true(!@ogg.has_errors(@ogg.verify_bytes(ogg.exact_view())))
      let pkts = ogg_packets_of(ogg)
      assert_eq(pkts.length(), 3)
      assert_true(pkts[2].data.equal(b"\xfb\x03"))
    }
    Err(e) => abort("to-ogg valid synthetic MP4: " + e)
  }
}

///|
test "mp4 B1: remux accepts OpusTags trailing zero padding and opaque tail" {
  let fix = ogg_packets_of(mp4_fixture("opus_60ms_celt_mono.ogg"))
  let head = fix[0].data
  let tags = fix[1].data
  let audio : Array[Bytes] = [fix[2].data, fix[3].data]
  let last_granule = fix[fix.length() - 1].absgp_page
  let baseline_ogg = vt_ogg_of_packets(head, tags, audio, last_granule)
  let baseline_mp4 = match remux_ogg_opus(baseline_ogg) {
    Ok(b) => b
    Err(e) => abort("remux baseline failed: " + e)
  }
  // Trailing zero padding (RFC 7845 §5.2, LSB = 0): accepted, ignored in MP4.
  let padded_tags = Buffer()
  padded_tags.write_bytesview(tags.exact_view())
  let mut z = 0
  while z < 8 {
    padded_tags.write_byte((0 : Byte))
    z = z + 1
  }
  let padded_ogg = vt_ogg_of_packets(
    head,
    padded_tags.to_bytes(),
    audio,
    last_granule,
  )
  let padded_mp4 = match remux_ogg_opus(padded_ogg) {
    Ok(b) => b
    Err(e) => abort("remux zero-padded OpusTags failed: " + e)
  }
  assert_true(padded_mp4.equal(baseline_mp4))
  // Opaque LSB = 1 trailing data: also accepted by remux.
  let opaque_tags = Buffer()
  opaque_tags.write_bytesview(tags.exact_view())
  opaque_tags.write_byte((0x01 : Byte))
  opaque_tags.write_byte((0xAA : Byte))
  opaque_tags.write_byte((0xBB : Byte))
  let opaque_ogg = vt_ogg_of_packets(
    head,
    opaque_tags.to_bytes(),
    audio,
    last_granule,
  )
  let opaque_mp4 = match remux_ogg_opus(opaque_ogg) {
    Ok(b) => b
    Err(e) => abort("remux opaque-tail OpusTags failed: " + e)
  }
  assert_true(opaque_mp4.equal(baseline_mp4))
  match inspect(padded_mp4) {
    Ok(info) => {
      assert_eq(info.tracks[0].sample_count, 2)
      assert_eq(info.tracks[0].total_samples, 3192L)
    }
    Err(e) => abort("inspect padded-tags remux: " + e)
  }
}

///|
test "mp4 C12: input_sample_rate is unsigned and survives to-ogg rebuild" {
  for rate in [-2147483648, -1] {
    let head = vt_head(1, 0, 1, 0, [], rate)
    let mp4 = vt_simple_mp4(head)
    match inspect(mp4) {
      Ok(info) => {
        let t = info.tracks[0]
        assert_true(t.input_sample_rate > 2147483647U)
      }
      Err(e) => abort("inspect unsigned rate: " + e)
    }
    match demux_mp4_opus(mp4) {
      Ok(ogg) => {
        let pkts = ogg_packets_of(ogg)
        match @codec.parse_opus_head(pkts[0].data.exact_view()) {
          Ok(h) =>
            if rate == -1 {
              assert_eq(h.input_sample_rate, 4294967295U)
            } else {
              assert_eq(h.input_sample_rate, 2147483648U)
            }
          Err(e) => abort("rebuilt OpusHead rate parse: " + e.describe())
        }
      }
      Err(e) => abort("to-ogg unsigned-rate MP4: " + e)
    }
  }
}

///|
test "mp4 A3: all valid Opus media fixtures remux and round-trip to-ogg" {
  let names : Array[String] = [
    "opus_60ms_celt_mono.ogg", "opus_500ms_celt_mono.ogg", "opus_1s_20ms_mono.ogg",
    "opus_3s_celt_mono.ogg", "opus_1s_stereo.ogg", "opus_60ms_hybrid_mono.ogg",
  ]
  for name in names {
    let ogg = mp4_fixture(name)
    let orig = ogg_packets_of(ogg)
    let expected_channels = orig[0].data[9].to_int()
    let mp4 = match remux_ogg_opus(ogg) {
      Ok(b) => b
      Err(e) => abort(name + ": remux failed: " + e)
    }
    match inspect(mp4) {
      Ok(info) => {
        assert_eq(info.tracks.length(), 1)
        assert_eq(info.tracks[0].codec, "Opus")
        assert_eq(info.tracks[0].channels, expected_channels)
        assert_true(info.tracks[0].sample_count >= 1)
      }
      Err(e) => abort(name + ": inspect remuxed MP4: " + e)
    }
    let back = match demux_mp4_opus(mp4) {
      Ok(b) => b
      Err(e) => abort(name + ": to-ogg failed: " + e)
    }
    assert_true(!@ogg.has_errors(@ogg.verify_bytes(back.exact_view())))
    let bp = ogg_packets_of(back)
    assert_true(bp.length() >= 3)
    assert_true(bp.length() <= orig.length())
    assert_true(bp[0].data.equal(orig[0].data))
    // MP4 samples are copied verbatim; end-trim only affects stts durations,
    // so every emitted audio packet equals the corresponding original one.
    let mut i = 2
    while i < bp.length() {
      assert_true(bp[i].data.equal(orig[i].data))
      i = i + 1
    }
  }
}

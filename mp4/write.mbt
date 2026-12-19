// mp4/write.mbt — Opus-in-MP4 (ISOBMFF) remuxer: Ogg Opus bytes -> .m4a bytes.
//
// The design follows the Opus-in-ISOBMFF mapping (dOps + `Opus` sample entry)
// and the legacy moonmux writer that ffmpeg/ffprobe accepted:
//   * layout ftyp + mdat + moov (single chunk; stco offset known before moov);
//   * every Ogg audio packet becomes one MP4 sample; sample duration comes
//     from the Opus TOC (RFC 6716) and is trimmed to the Ogg final granule;
//   * edts/elst skips pre-skip; `roll` sample group marks pre-roll;
//   * dOps is a plain box (NOT a FullBox) with big-endian fields.
// Only a single logical Opus stream with no chaining is accepted; anything
// else is rejected instead of silently dropping data.

///|
priv struct PktGroup {
  serial : UInt32
  packets : Array[@ogg.Packet]
}

///|
fn group_packets_by_serial(packets : Array[@ogg.Packet]) -> Array[PktGroup] {
  let groups : Array[PktGroup] = []
  for p in packets {
    let mut found = false
    for g in groups {
      if g.serial == p.stream_serial {
        g.packets.push(p)
        found = true
      }
    }
    if !found {
      groups.push({ serial: p.stream_serial, packets: [p], })
    }
  }
  groups
}

///|
fn ftyp_box(major : String, minor : Int32, brands : Array[String]) -> Bytes {
  let body = Buffer(capacity=8 + brands.length() * 4)
  push_fourcc(body, major)
  push_u32be(body, minor)
  for b in brands {
    push_fourcc(body, b)
  }
  box("ftyp", body.to_bytes())
}

///|
fn identity_matrix(buf : Buffer) -> Unit {
  let values : Array[Int32] = [
    0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000,
  ]
  for v in values {
    push_u32be(buf, v)
  }
}

///|
fn mvhd_box(timescale : Int32, duration : Int32) -> Bytes {
  let body = Buffer(capacity=100)
  push_u32be(body, 0)
  push_u32be(body, 0)
  push_u32be(body, timescale)
  push_u32be(body, duration)
  push_u32be(body, 0x00010000)
  push_u16be(body, 0x0100)
  push_u16be(body, 0)
  push_u32be(body, 0)
  push_u32be(body, 0)
  identity_matrix(body)
  let mut i = 0
  while i < 6 {
    push_u32be(body, 0)
    i = i + 1
  }
  push_u32be(body, 2)
  full_box("mvhd", 0, 0, body.to_bytes())
}

///|
fn tkhd_box(track_id : Int32, duration : Int32) -> Bytes {
  let body = Buffer(capacity=90)
  push_u32be(body, 0)
  push_u32be(body, 0)
  push_u32be(body, track_id)
  push_u32be(body, 0)
  push_u32be(body, duration)
  push_u32be(body, 0)
  push_u32be(body, 0)
  push_u16be(body, 0)
  push_u16be(body, 0)
  push_u16be(body, 0x0100)
  push_u16be(body, 0)
  identity_matrix(body)
  push_u32be(body, 0)
  push_u32be(body, 0)
  full_box("tkhd", 0, 0x000007, body.to_bytes())
}

///|
fn edts_box(pre_skip : Int32, content_samples : Int32) -> Bytes {
  let body = Buffer(capacity=12)
  push_u32be(body, 1)
  let seg_duration = ((content_samples.to_int64() * 1000L + 47999L) / 48000L).to_int()
  push_u32be(body, seg_duration)
  push_u32be(body, pre_skip)
  push_u16be(body, 1)
  push_u16be(body, 0)
  let elst = full_box("elst", 0, 0, body.to_bytes())
  box("edts", elst)
}

///|
fn roll_group_boxes(pre_skip : Int32, sample_count : Int32) -> Bytes {
  let roll = if pre_skip <= 0 {
    0
  } else if pre_skip > 32767 {
    -32767
  } else {
    -pre_skip
  }
  let sgpd_body = Buffer(capacity=14)
  push_fourcc(sgpd_body, "roll")
  push_u32be(sgpd_body, 2)
  push_u32be(sgpd_body, 1)
  push_u16be(sgpd_body, roll & 0xFFFF)
  let sgpd = full_box("sgpd", 1, 0, sgpd_body.to_bytes())
  let sbgp_body = Buffer(capacity=16)
  push_fourcc(sbgp_body, "roll")
  push_u32be(sbgp_body, 1)
  push_u32be(sbgp_body, sample_count)
  push_u32be(sbgp_body, 1)
  let sbgp = full_box("sbgp", 0, 0, sbgp_body.to_bytes())
  concat_bytes([sgpd, sbgp])
}

///|
fn mdhd_box(timescale : Int32, duration : Int32) -> Bytes {
  let body = Buffer(capacity=24)
  push_u32be(body, 0)
  push_u32be(body, 0)
  push_u32be(body, timescale)
  push_u32be(body, duration)
  push_u16be(body, 0x55C4)
  push_u16be(body, 0)
  full_box("mdhd", 0, 0, body.to_bytes())
}

///|
fn hdlr_box(handler : String, name : String) -> Bytes {
  let body = Buffer(capacity=24 + name.length())
  push_u32be(body, 0)
  push_fourcc(body, handler)
  push_u32be(body, 0)
  push_u32be(body, 0)
  push_u32be(body, 0)
  let mut i = 0
  while i < name.length() {
    match name.get_char(i) {
      Some(c) => push_u8(body, c.to_int())
      None => ()
    }
    i = i + 1
  }
  push_u8(body, 0)
  full_box("hdlr", 0, 0, body.to_bytes())
}

///|
fn smhd_box() -> Bytes {
  let body = Buffer(capacity=4)
  push_u16be(body, 0)
  push_u16be(body, 0)
  full_box("smhd", 0, 0, body.to_bytes())
}

///|
fn dinf_box() -> Bytes {
  let url = full_box("url ", 0, 1, b"")
  let dref_payload = concat_bytes([u32_one(), url])
  let dref = full_box("dref", 0, 0, dref_payload)
  box("dinf", dref)
}

///|
fn u32_one() -> Bytes {
  let b = Buffer(capacity=4)
  push_u32be(b, 1)
  b.to_bytes()
}

///|
/// dOps: OpusSpecificBox (Opus-in-ISOBMFF). NOT a FullBox: the first byte is
/// its own Version field. All multi-byte fields are big-endian.
fn dops_box(opus_head : Bytes) -> Bytes {
  let channels = opus_head[9].to_int()
  let pre_skip = opus_head[10].to_int() | (opus_head[11].to_int() << 8)
  let input_rate = opus_head[12].to_int() |
    (opus_head[13].to_int() << 8) |
    (opus_head[14].to_int() << 16) |
    (opus_head[15].to_int() << 24)
  let gain = opus_head[16].to_int() | (opus_head[17].to_int() << 8)
  let family = opus_head[18].to_int()
  let body = Buffer(capacity=16 + channels)
  push_u8(body, 0) // Version
  push_u8(body, channels)
  push_u16be(body, pre_skip)
  push_u32be(body, input_rate)
  push_u16be(body, gain) // Q7.8 dB, opaque pass-through
  push_u8(body, family)
  if family != 0 && opus_head.length() >= 21 + channels {
    push_u8(body, opus_head[19].to_int())
    push_u8(body, opus_head[20].to_int())
    let mut i = 0
    while i < channels {
      push_u8(body, opus_head[21 + i].to_int())
      i = i + 1
    }
  }
  box("dOps", body.to_bytes())
}

///|
fn opus_sample_entry(opus_head : Bytes) -> Bytes {
  let channels = opus_head[9].to_int()
  let body = Buffer(capacity=120)
  push_u16be(body, 0)
  push_u16be(body, 0)
  push_u16be(body, 0)
  push_u16be(body, 1) // data_reference_index
  push_u16be(body, 0) // version
  push_u16be(body, 0) // revision
  push_u32be(body, 0) // vendor
  push_u16be(body, channels)
  push_u16be(body, 16) // sample_size
  push_u16be(body, 0) // compression_id
  push_u16be(body, 0) // packet_size
  push_u32be(body, 48000 << 16) // sample_rate 16.16
  body.write_bytesview(dops_box(opus_head).exact_view())
  box("Opus", body.to_bytes())
}

///|
fn stsd_box(opus_head : Bytes) -> Bytes {
  let payload = concat_bytes([u32_one(), opus_sample_entry(opus_head)])
  full_box("stsd", 0, 0, payload)
}

///|
fn stts_box(runs : Array[(Int32, Int32)]) -> Bytes {
  let body = Buffer(capacity=8 + runs.length() * 8)
  push_u32be(body, runs.length())
  for r in runs {
    let (count, delta) = r
    push_u32be(body, count)
    push_u32be(body, delta)
  }
  full_box("stts", 0, 0, body.to_bytes())
}

///|
fn stsc_box(sample_count : Int32) -> Bytes {
  let body = Buffer(capacity=20)
  push_u32be(body, 1)
  push_u32be(body, 1)
  push_u32be(body, sample_count)
  push_u32be(body, 1)
  full_box("stsc", 0, 0, body.to_bytes())
}

///|
fn stsz_box(sizes : Array[Int32]) -> Bytes {
  let body = Buffer(capacity=12 + sizes.length() * 4)
  push_u32be(body, 0)
  push_u32be(body, sizes.length())
  for s in sizes {
    push_u32be(body, s)
  }
  full_box("stsz", 0, 0, body.to_bytes())
}

///|
fn stco_box(offset : Int32) -> Bytes {
  let body = Buffer(capacity=8)
  push_u32be(body, 1)
  push_u32be(body, offset)
  full_box("stco", 0, 0, body.to_bytes())
}

///|
fn moov_box(
  opus_head : Bytes,
  total_samples : Int32,
  pre_skip : Int32,
  runs : Array[(Int32, Int32)],
  sizes : Array[Int32],
  chunk_offset : Int32,
) -> Bytes {
  let content_samples = if total_samples > pre_skip {
    total_samples - pre_skip
  } else {
    0
  }
  let movie_duration = ((content_samples.to_int64() * 1000L + 47999L) / 48000L).to_int()
  let mvhd = mvhd_box(1000, movie_duration)
  let tkhd = tkhd_box(1, movie_duration)
  let mdhd = mdhd_box(48000, total_samples)
  let hdlr = hdlr_box("soun", "SoundHandler")
  let stbl = box(
    "stbl",
    concat_bytes([
      stsd_box(opus_head),
      stts_box(runs),
      stsc_box(sizes.length()),
      stsz_box(sizes),
      stco_box(chunk_offset),
      roll_group_boxes(pre_skip, sizes.length()),
    ]),
  )
  let minf = box("minf", concat_bytes([smhd_box(), dinf_box(), stbl]))
  let mdia = box("mdia", concat_bytes([mdhd, hdlr, minf]))
  let edts = edts_box(pre_skip, content_samples)
  let trak = box("trak", concat_bytes([tkhd, edts, mdia]))
  box("moov", concat_bytes([mvhd, trak]))
}

///|
/// Remux a single-stream Ogg Opus input to Opus-in-MP4. Returns the file
/// bytes; the caller writes them. Every audio packet is validated by the full
/// RFC 6716 packet validator (R1–R7: TOC, frame count/lengths, 120 ms limit,
/// padding, CBR/VBR layout) and its duration comes from that parse; OpusHead
/// and OpusTags are validated semantically by codec.parse_audio_header /
/// parse_opus_tags (trailing OpusTags padding is accepted per RFC 7845 §5.2).
pub fn remux_ogg_opus(ogg_data : Bytes) -> Result[Bytes, String] {
  let findings = @ogg.verify_bytes(ogg_data.exact_view())
  let mut first_err = ""
  for f in findings {
    if first_err == "" {
      match f.severity {
        @ogg.Error => first_err = f.message
        @ogg.Warning => ()
      }
    }
  }
  if first_err != "" {
    return Err("Ogg input failed verification: " + first_err)
  }
  let pages = match @ogg.parse_pages(ogg_data.exact_view()) {
    Ok(p) => p
    Err(e) => return Err("cannot parse Ogg pages: " + e.describe())
  }
  let mut bos_count = 0
  for pg in pages {
    if @ogg.is_bos(pg.header_type) {
      bos_count = bos_count + 1
    }
  }
  if bos_count != 1 {
    return Err(
      "only one non-chained Ogg logical stream is supported (found " +
      bos_count.to_string() +
      " BOS pages)",
    )
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => return Err("packet assembly failed: " + e.describe())
  }
  let groups = group_packets_by_serial(packets)
  if groups.length() != 1 {
    return Err(
      "only one logical stream is supported (found " +
      groups.length().to_string() +
      " streams)",
    )
  }
  let pkts = groups[0].packets
  if pkts.length() < 3 {
    return Err(
      "Opus stream needs OpusHead, OpusTags and at least one audio packet",
    )
  }
  let header = match @codec.parse_audio_header(pkts[0].data.exact_view()) {
    Ok(Some(h)) => h
    Ok(None) =>
      return Err("first packet is not an OpusHead or Vorbis ID header")
    Err(e) => return Err("OpusHead parse failed: " + e.describe())
  }
  match header {
    @codec.AudioHeader::Opus(_) => ()
    @codec.AudioHeader::Vorbis(_) =>
      return Err("remux supports Opus only (input is Vorbis)")
  }
  match @codec.parse_opus_tags(pkts[1].data.exact_view()) {
    Ok(_) => ()
    Err(e) => return Err("OpusTags packet is invalid: " + e.describe())
  }
  let pre_skip = header.pre_skip()
  let opus_head = pkts[0].data
  let datas : Array[Bytes] = []
  let sizes : Array[Int32] = []
  let deltas : Array[Int32] = []
  let mut total_samples = 0L
  let mut i = 2
  while i < pkts.length() {
    match @codec.opus_packet_samples(pkts[i].data.exact_view()) {
      Ok(samples) => {
        let next = total_samples + samples.to_int64()
        if next > 2147483647L {
          return Err("Opus total samples exceed the 32-bit mdhd limit")
        }
        total_samples = next
        datas.push(pkts[i].data)
        sizes.push(pkts[i].data.length())
        deltas.push(samples)
      }
      Err(msg) =>
        return Err(
          "audio packet " + (i - 1).to_string() + " is invalid: " + msg,
        )
    }
    i = i + 1
  }
  if sizes.length() == 0 || total_samples <= 0L {
    return Err("Opus stream has no encodable audio packet")
  }
  // End-trim: Ogg's final granule may be smaller than the sum of packet
  // durations (last packet carries end-trim). Trim the excess from the tail.
  let last_granule = pkts[pkts.length() - 1].absgp_page
  let expected_total : Int64 = if last_granule >= 0L &&
    last_granule <= 2147483647L {
    last_granule
  } else {
    total_samples
  }
  while total_samples > expected_total && datas.length() > 0 {
    let last = datas.length() - 1
    let d = deltas[last]
    let excess = total_samples - expected_total
    if d.to_int64() <= excess {
      let _ = datas.pop()
      let _ = sizes.pop()
      let _ = deltas.pop()
      total_samples = total_samples - d.to_int64()
    } else {
      let trimmed = d.to_int64() - excess
      deltas[last] = trimmed.to_int()
      total_samples = expected_total
    }
  }
  if sizes.length() == 0 || total_samples <= 0L {
    return Err("Opus stream has no encodable audio packet after end-trim")
  }
  let runs : Array[(Int32, Int32)] = []
  let mut j = 0
  while j < deltas.length() {
    let mut k = j + 1
    while k < deltas.length() && deltas[k] == deltas[j] {
      k = k + 1
    }
    runs.push((k - j, deltas[j]))
    j = k
  }
  let mdat = Buffer()
  for d in datas {
    mdat.write_bytesview(d.exact_view())
  }
  let ftyp = ftyp_box("M4A ", 0, ["M4A ", "isom", "iso2", "mp41"])
  let mdat_bytes = box("mdat", mdat.to_bytes())
  let chunk_offset = ftyp.length() + 8
  let moov = moov_box(
    opus_head,
    total_samples.to_int(),
    pre_skip,
    runs,
    sizes,
    chunk_offset,
  )
  let total_len = ftyp.length().to_int64() +
    mdat_bytes.length().to_int64() +
    moov.length().to_int64()
  if total_len > 2147483647L {
    return Err("resulting MP4 exceeds the 2 GiB single-file limit")
  }
  let file = concat_bytes([ftyp, mdat_bytes, moov])
  // Self-check with our own reader before handing the bytes to the caller.
  match inspect(file) {
    Err(e) => Err("generated MP4 failed self-inspection: " + e)
    Ok(info) =>
      if info.tracks.length() != 1 {
        Err("generated MP4 failed self-inspection (no audio track)")
      } else {
        Ok(file)
      }
  }
}

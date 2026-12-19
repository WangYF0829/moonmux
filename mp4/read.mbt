// mp4/read.mbt — inspect Opus-in-MP4 and convert MP4 (Opus) back to Ogg.
//
// Supports the boxes written by mp4/write.mbt as well as ffmpeg's standard
// Opus-in-MP4 layout: ftyp / moov / trak / mdia / minf / stbl with an `Opus`
// sample entry + dOps, stts, stsc, stsz (fixed or per-sample), stco/co64.
// Only Opus audio tracks are understood in depth; other sample entries are
// reported by fourcc in `info` but cannot be converted with `to-ogg`.

///|
pub(all) struct Mp4TrackInfo {
  codec : String
  channels : Int32
  sample_rate : Int32
  /// OpusHead/dOps input sample rate (unsigned 32-bit, informational; 0 =
  /// unspecified). Kept unsigned so values above INT32_MAX display correctly.
  input_sample_rate : UInt32
  pre_skip : Int32
  output_gain : Int32
  mapping_family : Int32
  stream_count : Int32
  coupled_count : Int32
  channel_mapping : Array[Int32]
  sample_count : Int32
  total_samples : Int64
  content_samples : Int64
}

///|
pub(all) struct Mp4Info {
  major_brand : String
  movie_timescale : Int32
  movie_duration : Int64
  tracks : Array[Mp4TrackInfo]
}

///|
priv struct ParsedTrack {
  info : Mp4TrackInfo
  samples : Array[Bytes]
  durations : Array[Int32]
}

///|
priv struct ParsedMp4 {
  info : Mp4Info
  tracks : Array[ParsedTrack]
}

///|
priv struct DopsInfo {
  channels : Int32
  pre_skip : Int32
  input_sample_rate : UInt32
  output_gain : Int32
  mapping_family : Int32
  stream_count : Int32
  coupled_count : Int32
  channel_mapping : Array[Int32]
}

///|
/// Validate a FullBox header (version byte + 24-bit flags) at `body`.
/// Only version 0 is accepted unless `allow_version_1` is set; flags must be
/// zero for every box we interpret (fragmented/encrypted variants are out of
/// scope and must fail closed).
fn check_full_box(
  data : Bytes,
  body : Int32,
  end : Int32,
  tag : String,
  allow_version_1 : Bool,
) -> Result[Unit, String] {
  if end - body < 4 {
    return Err(tag + " is truncated")
  }
  let version = data[body].to_int()
  let flags = (data[body + 1].to_int() << 16) |
    (data[body + 2].to_int() << 8) |
    data[body + 3].to_int()
  if flags != 0 {
    return Err(tag + " has non-zero flags: 0x" + flags.to_string())
  }
  if version != 0 && !(allow_version_1 && version == 1) {
    return Err("unsupported " + tag + " version " + version.to_string())
  }
  Ok(())
}

///|
/// Validate Opus channel-mapping semantics shared by OpusHead and dOps
/// (RFC 7845 §5.1.1): family 0 allows only 1 or 2 channels; family 1 allows
/// 1..8 channels; every non-zero family needs stream_count >= 1,
/// coupled_count <= stream_count, stream_count + coupled_count <= 255, and
/// each mapping index < stream_count + coupled_count or 255 (silence).
fn validate_opus_mapping(
  channels : Int32,
  family : Int32,
  stream_count : Int32,
  coupled_count : Int32,
  mapping : Array[Int32],
  what : String,
) -> Result[Unit, String] {
  if channels <= 0 || channels > 255 {
    return Err(what + ": channel count out of range")
  }
  if family == 0 {
    if channels > 2 {
      return Err(what + ": mapping family 0 allows only 1 or 2 channels")
    }
    return Ok(())
  }
  if family == 1 && channels > 8 {
    return Err(what + ": mapping family 1 allows at most 8 channels")
  }
  if stream_count <= 0 {
    return Err(what + ": stream count is zero")
  }
  if coupled_count < 0 || coupled_count > stream_count {
    return Err(what + ": coupled count exceeds stream count")
  }
  if stream_count + coupled_count > 255 {
    return Err(what + ": stream count + coupled count exceeds 255")
  }
  let decoded = stream_count + coupled_count
  if mapping.length() != channels {
    return Err(what + ": channel mapping table length mismatch")
  }
  let mut i = 0
  while i < mapping.length() {
    let m = mapping[i]
    if m != 255 && (m < 0 || m >= decoded) {
      return Err(what + ": channel mapping index out of range")
    }
    i = i + 1
  }
  Ok(())
}

///|
/// Parse and validate a `dOps` OpusSpecificBox (Opus-in-ISOBMFF §4.3.2).
/// Not a FullBox: byte 0 is its own Version field, all multi-byte fields are
/// big-endian. The payload must be exactly the defined fields: 11 bytes for
/// family 0, 13 + channels bytes otherwise.
fn parse_dops(
  data : Bytes,
  body : Int32,
  end : Int32,
) -> Result[DopsInfo, String] {
  let len = end - body
  if len < 11 {
    return Err("dOps box is shorter than 11 bytes")
  }
  let version = data[body].to_int()
  if version != 0 {
    return Err("unsupported dOps version " + version.to_string())
  }
  let channels = data[body + 1].to_int()
  if channels <= 0 {
    return Err("dOps channel count is zero")
  }
  let pre_skip = be16_at(data, body + 2)
  let input_sample_rate = be32_at(data, body + 4).reinterpret_as_uint()
  let gain_raw = be16_at(data, body + 8)
  let output_gain = if gain_raw >= 0x8000 {
    gain_raw - 0x10000
  } else {
    gain_raw
  }
  let family = data[body + 10].to_int()
  if family == 0 {
    if len != 11 {
      return Err("dOps with mapping family 0 must be exactly 11 bytes")
    }
    match
      validate_opus_mapping(
        channels,
        0,
        1,
        if channels > 1 {
          channels - 1
        } else {
          0
        },
        [],
        "dOps",
      ) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    return Ok({
      channels,
      pre_skip,
      input_sample_rate,
      output_gain,
      mapping_family: 0,
      stream_count: 1,
      coupled_count: if channels > 1 {
        channels - 1
      } else {
        0
      },
      channel_mapping: [],
    })
  }
  if len < 13 + channels {
    return Err("dOps channel mapping table is truncated")
  }
  if len != 13 + channels {
    return Err("dOps has trailing bytes after the channel mapping table")
  }
  let stream_count = data[body + 11].to_int()
  let coupled_count = data[body + 12].to_int()
  let mapping : Array[Int32] = []
  let mut i = 0
  while i < channels {
    mapping.push(data[body + 13 + i].to_int())
    i = i + 1
  }
  match
    validate_opus_mapping(
      channels, family, stream_count, coupled_count, mapping, "dOps",
    ) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  Ok({
    channels,
    pre_skip,
    input_sample_rate,
    output_gain,
    mapping_family: family,
    stream_count,
    coupled_count,
    channel_mapping: mapping,
  })
}

///|
priv struct SampleEntry {
  codec : String
  channels : Int32
  sample_rate : Int32
  dops : DopsInfo?
}

///|
fn parse_stsd(data : Bytes, span : BoxSpan) -> Result[SampleEntry, String] {
  let body = span.body
  let end = span.end
  if end - body < 8 {
    return Err("stsd is truncated")
  }
  match check_full_box(data, body, end, "stsd", false) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let entry_count = be32_at(data, body + 4)
  if entry_count < 1 {
    return Err("stsd has no sample entry")
  }
  if entry_count != 1 {
    return Err(
      "stsd has " +
      entry_count.to_string() +
      " sample entries; only a single sample description is supported",
    )
  }
  let entry = match read_box_span(data, body + 8, end) {
    Ok(s) => s
    Err(e) => return Err("stsd entry: " + e)
  }
  if entry.end != end {
    return Err(
      "stsd has trailing data or extra sample entries after the first entry",
    )
  }
  if entry.tag == "Opus" {
    let eb = entry.body
    if entry.end - eb < 28 {
      return Err("Opus sample entry is shorter than 28 bytes")
    }
    let entry_version = be16_at(data, eb + 8)
    if entry_version != 0 {
      return Err(
        "unsupported Opus sample entry version " + entry_version.to_string(),
      )
    }
    let mut dops : DopsInfo? = None
    let walk = walk_boxes(data, eb + 28, entry.end, fn(child) {
      if child.tag == "dOps" {
        match dops {
          Some(_) => return Err("duplicate dOps box in Opus sample entry")
          None => ()
        }
        match parse_dops(data, child.body, child.end) {
          Ok(d) => {
            dops = Some(d)
            Ok(())
          }
          Err(e) => Err(e)
        }
      } else {
        Ok(())
      }
    })
    match walk {
      Ok(_) => ()
      Err(e) => return Err("Opus sample entry: " + e)
    }
    let d = match dops {
      Some(d) => d
      None => return Err("Opus sample entry has no dOps box")
    }
    let entry_channels = be16_at(data, eb + 16)
    if entry_channels != d.channels {
      return Err(
        "Opus sample entry channel count " +
        entry_channels.to_string() +
        " does not match dOps channel count " +
        d.channels.to_string(),
      )
    }
    Ok({
      codec: "Opus",
      channels: d.channels,
      sample_rate: 48000,
      dops: Some(d),
    })
  } else {
    // Unknown sample entry: report its fourcc and generic audio fields.
    if entry.end - entry.body < 28 {
      return Err("audio sample entry is shorter than 28 bytes")
    }
    Ok({
      codec: entry.tag,
      channels: be16_at(data, entry.body + 16),
      sample_rate: be32_at(data, entry.body + 24) >> 16,
      dops: None,
    })
  }
}

///|
fn parse_stts(
  data : Bytes,
  span : BoxSpan,
  count : Int32,
) -> Result[Array[Int32], String] {
  let body = span.body
  let end = span.end
  if end - body < 8 {
    return Err("stts is truncated")
  }
  match check_full_box(data, body, end, "stts", false) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let entries = be32_at(data, body + 4)
  if entries < 0 {
    return Err("stts entry count is out of range")
  }
  // Compare in Int64: entries * 8 can wrap Int32 for large malicious counts.
  if 8L + entries.to_int64() * 8L > (end - body).to_int64() {
    return Err("stts entry table is truncated")
  }
  if entries > 5000000 {
    return Err("stts entry count is out of range")
  }
  let out : Array[Int32] = []
  let mut i = 0
  while i < entries {
    let n = be32_at(data, body + 8 + i * 8)
    let delta = be32_at(data, body + 12 + i * 8)
    if n < 0 || delta <= 0 {
      return Err("stts has a negative count or non-positive delta")
    }
    if out.length().to_int64() + n.to_int64() > count.to_int64() {
      return Err("stts describes more samples than stsz")
    }
    let mut k = 0
    while k < n {
      out.push(delta)
      k = k + 1
    }
    i = i + 1
  }
  if out.length() != count {
    return Err(
      "stts sample count " +
      out.length().to_string() +
      " does not match stsz count " +
      count.to_string(),
    )
  }
  Ok(out)
}

///|
priv struct StscRun {
  first_chunk : Int32
  samples_per_chunk : Int32
}

///|
fn parse_stsc(data : Bytes, span : BoxSpan) -> Result[Array[StscRun], String] {
  let body = span.body
  let end = span.end
  if end - body < 8 {
    return Err("stsc is truncated")
  }
  match check_full_box(data, body, end, "stsc", false) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let entries = be32_at(data, body + 4)
  if entries <= 0 {
    return Err("stsc has no entries")
  }
  // Compare in Int64: entries * 12 can wrap Int32 for large malicious counts.
  if 8L + entries.to_int64() * 12L > (end - body).to_int64() {
    return Err("stsc entry table is truncated")
  }
  if entries > 5000000 {
    return Err("stsc entry count is out of range")
  }
  let out : Array[StscRun] = []
  let mut prev_first = 0
  let mut i = 0
  while i < entries {
    let first = be32_at(data, body + 8 + i * 12)
    let spc = be32_at(data, body + 12 + i * 12)
    let desc = be32_at(data, body + 16 + i * 12)
    if first <= 0 || spc < 0 {
      return Err("stsc has an invalid entry")
    }
    if desc != 1 {
      return Err(
        "stsc sample_description_index " +
        desc.to_string() +
        " is unsupported (only 1 is supported)",
      )
    }
    if i == 0 {
      if first != 1 {
        return Err("stsc must start at chunk 1")
      }
    } else if first <= prev_first {
      return Err("stsc runs are not in strictly increasing chunk order")
    }
    prev_first = first
    out.push({ first_chunk: first, samples_per_chunk: spc, })
    i = i + 1
  }
  Ok(out)
}

///|
fn parse_stsz(data : Bytes, span : BoxSpan) -> Result[Array[Int32], String] {
  let body = span.body
  let end = span.end
  if end - body < 12 {
    return Err("stsz is truncated")
  }
  match check_full_box(data, body, end, "stsz", false) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let uniform = be32_at(data, body + 4)
  let count = be32_at(data, body + 8)
  if count < 0 || count > 5000000 {
    return Err("stsz sample count is out of range")
  }
  let out : Array[Int32] = []
  if uniform != 0 {
    // sample_size is unsigned 32-bit; anything above INT32_MAX cannot fit in
    // memory or index a Bytes we hold, so reject before materializing it.
    if uniform < 0 {
      return Err("stsz uniform sample size is out of range")
    }
    let mut i = 0
    while i < count {
      out.push(uniform)
      i = i + 1
    }
  } else {
    // Compare in Int64: count * 4 can wrap Int32 for large counts.
    if 12L + count.to_int64() * 4L > (end - body).to_int64() {
      return Err("stsz size table is truncated")
    }
    let mut i = 0
    while i < count {
      let s = be32_at(data, body + 12 + i * 4)
      if s < 0 {
        return Err("stsz has a sample size out of range")
      }
      out.push(s)
      i = i + 1
    }
  }
  Ok(out)
}

///|
fn parse_chunk_offsets(
  data : Bytes,
  span : BoxSpan,
) -> Result[Array[Int32], String] {
  let body = span.body
  let end = span.end
  let tag = span.tag
  if end - body < 8 {
    return Err(tag + " is truncated")
  }
  match check_full_box(data, body, end, tag, false) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let n = be32_at(data, body + 4)
  if n < 0 || n > 5000000 {
    return Err("chunk offset count is out of range")
  }
  let out : Array[Int32] = []
  if tag == "stco" {
    if 8L + n.to_int64() * 4L > (end - body).to_int64() {
      return Err("stco table is truncated")
    }
    let mut i = 0
    while i < n {
      let v = be32_at(data, body + 8 + i * 4)
      if v < 0 {
        return Err("stco chunk offset is out of range")
      }
      out.push(v)
      i = i + 1
    }
  } else {
    if 8L + n.to_int64() * 8L > (end - body).to_int64() {
      return Err("co64 table is truncated")
    }
    let mut i = 0
    while i < n {
      let v = be64_at(data, body + 8 + i * 8)
      if v < 0L || v > 2147483647L {
        return Err("co64 chunk offset is out of range")
      }
      out.push(v.to_int())
      i = i + 1
    }
  }
  Ok(out)
}

///|
priv struct StblRaw {
  mut stsd : BoxSpan?
  mut stts : BoxSpan?
  mut stsc : BoxSpan?
  mut stsz : BoxSpan?
  mut stco : BoxSpan?
  mut co64 : BoxSpan?
}

///|
fn parse_stbl(
  data : Bytes,
  span : BoxSpan,
  timescale : Int32,
) -> Result[ParsedTrack, String] {
  let raw : StblRaw = {
    stsd: None,
    stts: None,
    stsc: None,
    stsz: None,
    stco: None,
    co64: None,
  }
  let walk = walk_boxes(data, span.body, span.end, fn(child) {
    match child.tag {
      "stsd" => {
        match raw.stsd {
          Some(_) => return Err("duplicate stsd box")
          None => ()
        }
        raw.stsd = Some(child)
      }
      "stts" => {
        match raw.stts {
          Some(_) => return Err("duplicate stts box")
          None => ()
        }
        raw.stts = Some(child)
      }
      "stsc" => {
        match raw.stsc {
          Some(_) => return Err("duplicate stsc box")
          None => ()
        }
        raw.stsc = Some(child)
      }
      "stsz" => {
        match raw.stsz {
          Some(_) => return Err("duplicate stsz box")
          None => ()
        }
        raw.stsz = Some(child)
      }
      "stco" => {
        match raw.stco {
          Some(_) => return Err("duplicate stco box")
          None => ()
        }
        raw.stco = Some(child)
      }
      "co64" => {
        match raw.co64 {
          Some(_) => return Err("duplicate co64 box")
          None => ()
        }
        raw.co64 = Some(child)
      }
      _ => ()
    }
    Ok(())
  })
  match walk {
    Ok(_) => ()
    Err(e) => return Err("stbl: " + e)
  }
  let stsd = match raw.stsd {
    Some(s) => s
    None => return Err("stbl has no stsd")
  }
  let stts = match raw.stts {
    Some(s) => s
    None => return Err("stbl has no stts")
  }
  let stsc = match raw.stsc {
    Some(s) => s
    None => return Err("stbl has no stsc")
  }
  let stsz = match raw.stsz {
    Some(s) => s
    None => return Err("stbl has no stsz")
  }
  let entry = match parse_stsd(data, stsd) {
    Ok(e) => e
    Err(e) => return Err(e)
  }
  let sizes = match parse_stsz(data, stsz) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let count = sizes.length()
  let durations = match parse_stts(data, stts, count) {
    Ok(d) => d
    Err(e) => return Err(e)
  }
  let runs = match parse_stsc(data, stsc) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  let offsets = if raw.stco is Some(s) {
    if raw.co64 is Some(_) {
      return Err("stbl has both stco and co64 chunk offset boxes")
    }
    match parse_chunk_offsets(data, s) {
      Ok(o) => o
      Err(e) => return Err(e)
    }
  } else if raw.co64 is Some(s) {
    match parse_chunk_offsets(data, s) {
      Ok(o) => o
      Err(e) => return Err(e)
    }
  } else {
    return Err("stbl has no stco/co64")
  }
  // Runs are already validated to start at chunk 1 and be strictly
  // increasing; a run starting past the last chunk described by stco/co64
  // is contradictory, not ignorable.
  if runs[runs.length() - 1].first_chunk > offsets.length() {
    return Err("stsc references chunks beyond the chunk offset table")
  }
  let samples : Array[Bytes] = []
  let mut sample_idx = 0
  let mut chunk = 1
  let mut run_i = 0
  let run_count = runs.length()
  let count64 = count.to_int64()
  let data_len64 = data.length().to_int64()
  while chunk <= offsets.length() {
    while run_i + 1 < run_count && runs[run_i + 1].first_chunk <= chunk {
      run_i = run_i + 1
    }
    let spc = runs[run_i].samples_per_chunk
    // Every chunk maps exactly `spc` samples; stsz count is the total number
    // of samples. Mapping more than that is contradictory (previously the
    // excess was silently ignored by `sample_idx < count`).
    if sample_idx.to_int64() + spc.to_int64() > count64 {
      return Err(
        "stsc/stco map more samples than stsz count " + count.to_string(),
      )
    }
    let mut pos = offsets[chunk - 1].to_int64()
    let mut k = 0
    while k < spc {
      let size = sizes[sample_idx]
      let end = pos + size.to_int64()
      // Int64 comparison: `pos + size` cannot wrap past the file end.
      if pos < 0L || size < 0 || end > data_len64 {
        return Err(
          "sample " + sample_idx.to_string() + " points outside the file",
        )
      }
      let sb = Buffer(capacity=size)
      sb.write_bytesview(data.exact_view(start=pos.to_int(), end=end.to_int()))
      samples.push(sb.to_bytes())
      pos = end
      sample_idx = sample_idx + 1
      k = k + 1
    }
    chunk = chunk + 1
  }
  if sample_idx != count {
    return Err(
      "stsc/stco map only " +
      sample_idx.to_string() +
      " of " +
      count.to_string() +
      " samples",
    )
  }
  let mut total_samples = 0L
  for d in durations {
    total_samples = total_samples + d.to_int64()
  }
  let (pre_skip, input_rate, gain, family, sc, cc, mapping) = match entry.dops {
    Some(d) =>
      (
        d.pre_skip,
        d.input_sample_rate,
        d.output_gain,
        d.mapping_family,
        d.stream_count,
        d.coupled_count,
        d.channel_mapping,
      )
    None => (0, 0U, 0, 0, 1, 0, [])
  }
  let content = if total_samples > pre_skip.to_int64() {
    total_samples - pre_skip.to_int64()
  } else {
    0L
  }
  let info : Mp4TrackInfo = {
    codec: entry.codec,
    channels: entry.channels,
    sample_rate: if entry.sample_rate > 0 {
      entry.sample_rate
    } else {
      timescale
    },
    input_sample_rate: input_rate,
    pre_skip,
    output_gain: gain,
    mapping_family: family,
    stream_count: sc,
    coupled_count: cc,
    channel_mapping: mapping,
    sample_count: count,
    total_samples,
    content_samples: content,
  }
  Ok({ info, samples, durations, })
}

///|
priv struct MdiaRaw {
  mut timescale : Int32
  mut handler : String
  mut stbl : BoxSpan?
  mut mdhd_seen : Bool
  mut hdlr_seen : Bool
  mut minf_seen : Bool
}

///|
fn parse_mdia(data : Bytes, span : BoxSpan) -> Result[ParsedTrack, String] {
  let raw : MdiaRaw = {
    timescale: 0,
    handler: "",
    stbl: None,
    mdhd_seen: false,
    hdlr_seen: false,
    minf_seen: false,
  }
  let walk = walk_boxes(data, span.body, span.end, fn(child) {
    match child.tag {
      "mdhd" => {
        if raw.mdhd_seen {
          return Err("duplicate mdhd box")
        }
        raw.mdhd_seen = true
        let b = child.body
        let end = child.end
        if end - b < 4 {
          return Err("mdhd is truncated")
        }
        match check_full_box(data, b, end, "mdhd", true) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        let version = data[b].to_int()
        if version == 0 {
          if end - b < 24 {
            Err("mdhd is truncated")
          } else {
            raw.timescale = be32_at(data, b + 12)
            Ok(())
          }
        } else if version == 1 {
          if end - b < 32 {
            Err("mdhd v1 is truncated")
          } else {
            raw.timescale = be32_at(data, b + 20)
            Ok(())
          }
        } else {
          Err("unsupported mdhd version")
        }
      }
      "hdlr" => {
        if raw.hdlr_seen {
          return Err("duplicate hdlr box")
        }
        raw.hdlr_seen = true
        let b = child.body
        let end = child.end
        if end - b < 12 {
          return Err("hdlr is truncated")
        }
        match check_full_box(data, b, end, "hdlr", false) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        raw.handler = fourcc_at(data, b + 8)
        Ok(())
      }
      "minf" => {
        if raw.minf_seen {
          return Err("duplicate minf box")
        }
        raw.minf_seen = true
        let inner = walk_boxes(data, child.body, child.end, fn(m) {
          if m.tag == "stbl" {
            match raw.stbl {
              Some(_) => return Err("duplicate stbl box")
              None => ()
            }
            raw.stbl = Some(m)
          }
          Ok(())
        })
        inner
      }
      _ => Ok(())
    }
  })
  match walk {
    Ok(_) => ()
    Err(e) => return Err("mdia: " + e)
  }
  if raw.timescale <= 0 {
    return Err("mdia has no valid mdhd timescale")
  }
  if raw.handler != "soun" {
    return Err("track is not an audio track (handler=" + raw.handler + ")")
  }
  let stbl = match raw.stbl {
    Some(s) => s
    None => return Err("mdia/minf has no stbl")
  }
  parse_stbl(data, stbl, raw.timescale)
}

///|
fn parse_trak(data : Bytes, span : BoxSpan) -> Result[ParsedTrack, String] {
  let mut mdia : BoxSpan? = None
  let mut tkhd_seen = false
  let mut edts_seen = false
  let walk = walk_boxes(data, span.body, span.end, fn(child) {
    match child.tag {
      "mdia" => {
        match mdia {
          Some(_) => return Err("duplicate mdia box")
          None => ()
        }
        mdia = Some(child)
      }
      "tkhd" => {
        if tkhd_seen {
          return Err("duplicate tkhd box")
        }
        tkhd_seen = true
      }
      "edts" => {
        if edts_seen {
          return Err("duplicate edts box")
        }
        edts_seen = true
      }
      _ => ()
    }
    Ok(())
  })
  match walk {
    Ok(_) => ()
    Err(e) => return Err("trak: " + e)
  }
  match mdia {
    Some(m) => parse_mdia(data, m)
    None => Err("trak has no mdia")
  }
}

///|
fn parse_mvhd(data : Bytes, span : BoxSpan) -> Result[(Int32, Int64), String] {
  let b = span.body
  if span.end - b < 20 {
    return Err("mvhd is truncated")
  }
  match check_full_box(data, b, span.end, "mvhd", true) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let version = data[b].to_int()
  if version == 0 {
    // Duration is unsigned 32-bit; be32_at returns a signed Int, so a value
    // with the top bit set must be widened explicitly instead of staying
    // negative (a corrupted high byte used to produce a negative duration).
    let raw_dur = be32_at(data, b + 16)
    let dur = if raw_dur < 0 {
      raw_dur.to_int64() + 4294967296L
    } else {
      raw_dur.to_int64()
    }
    Ok((be32_at(data, b + 12), dur))
  } else if version == 1 {
    if span.end - b < 32 {
      return Err("mvhd v1 is truncated")
    }
    let dur = be64_at(data, b + 24)
    if dur < 0L {
      return Err("mvhd v1 duration is negative")
    }
    Ok((be32_at(data, b + 20), dur))
  } else {
    Err("unsupported mvhd version")
  }
}

///|
fn parse_mp4(data : Bytes) -> Result[ParsedMp4, String] {
  if !is_mp4(data.exact_view()) {
    return Err("not an MP4/ISOBMFF file (missing ftyp)")
  }
  let mut major = ""
  let mut movie_timescale = 0
  let mut movie_duration = 0L
  let mut has_ftyp = false
  let mut has_moov = false
  let mut has_mvhd = false
  let tracks : Array[ParsedTrack] = []
  let walk = walk_boxes(data, 0, data.length(), fn(top) {
    match top.tag {
      "ftyp" => {
        if has_ftyp {
          return Err("duplicate ftyp box")
        }
        has_ftyp = true
        if top.end - top.body >= 8 {
          major = fourcc_at(data, top.body)
        }
        Ok(())
      }
      "moov" => {
        if has_moov {
          return Err("duplicate moov box")
        }
        has_moov = true
        walk_boxes(data, top.body, top.end, fn(child) {
          match child.tag {
            "mvhd" =>
              if has_mvhd {
                Err("duplicate mvhd box")
              } else {
                match parse_mvhd(data, child) {
                  Ok((ts, dur)) => {
                    has_mvhd = true
                    movie_timescale = ts
                    movie_duration = dur
                    Ok(())
                  }
                  Err(e) => Err(e)
                }
              }
            "trak" =>
              match parse_trak(data, child) {
                Ok(t) => {
                  tracks.push(t)
                  Ok(())
                }
                Err(e) => Err(e)
              }
            _ => Ok(())
          }
        })
      }
      _ => Ok(())
    }
  })
  match walk {
    Ok(_) => ()
    Err(e) => return Err("MP4 parse error: " + e)
  }
  if major == "" {
    return Err("MP4 parse error: ftyp has no major brand")
  }
  if !has_moov {
    return Err("MP4 parse error: missing moov box")
  }
  if !has_mvhd || movie_timescale <= 0 {
    return Err("MP4 parse error: missing or invalid mvhd box")
  }
  let infos : Array[Mp4TrackInfo] = []
  for t in tracks {
    infos.push(t.info)
  }
  Ok({
    info: {
      major_brand: major,
      movie_timescale,
      movie_duration,
      tracks: infos,
    },
    tracks,
  })
}

///|
/// Detect an ISOBMFF/MP4 file by its `ftyp` box at offset 4.
pub fn is_mp4(data : BytesView) -> Bool {
  if data.length() < 12 {
    return false
  }
  data[4] == 0x66 && data[5] == 0x74 && data[6] == 0x79 && data[7] == 0x70
}

///|
/// Parse enough of an MP4 file to report brand, duration and audio tracks.
pub fn inspect(data : Bytes) -> Result[Mp4Info, String] {
  match parse_mp4(data) {
    Ok(p) => Ok(p.info)
    Err(e) => Err(e)
  }
}

///|
fn push_u16le(buf : Buffer, v : Int32) -> Unit {
  push_u8(buf, v & 0xFF)
  push_u8(buf, (v >> 8) & 0xFF)
}

///|
fn push_u32le(buf : Buffer, v : Int32) -> Unit {
  push_u8(buf, v & 0xFF)
  push_u8(buf, (v >> 8) & 0xFF)
  push_u8(buf, (v >> 16) & 0xFF)
  push_u8(buf, (v >> 24) & 0xFF)
}

///|
/// Convert a single-track Opus MP4 back to Ogg Opus. Audio packets are copied
/// byte-for-byte; OpusHead is rebuilt from dOps; comments are not stored in
/// MP4, so a minimal OpusTags (vendor "moonmux", no comments) is emitted.
pub fn demux_mp4_opus(data : Bytes) -> Result[Bytes, String] {
  let parsed = match parse_mp4(data) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  if parsed.tracks.length() != 1 {
    return Err(
      "only a single-track Opus MP4 is supported (found " +
      parsed.tracks.length().to_string() +
      " tracks)",
    )
  }
  let track = parsed.tracks[0]
  let info = track.info
  if info.codec != "Opus" {
    return Err("the track is not Opus (codec=" + info.codec + ")")
  }
  if track.samples.length() == 0 {
    return Err("MP4 track contains no samples")
  }
  let head = Buffer(capacity=32)
  head.write_bytesview(@utf8.encode("OpusHead").exact_view())
  push_u8(head, 1) // version
  push_u8(head, info.channels)
  push_u16le(head, info.pre_skip)
  push_u32le(head, info.input_sample_rate.reinterpret_as_int())
  push_u16le(head, info.output_gain & 0xFFFF)
  push_u8(head, info.mapping_family)
  if info.mapping_family != 0 {
    push_u8(head, info.stream_count)
    push_u8(head, info.coupled_count)
    let mut i = 0
    while i < info.channel_mapping.length() {
      push_u8(head, info.channel_mapping[i])
      i = i + 1
    }
  }
  let head_bytes = head.to_bytes()
  // Re-check the rebuilt OpusHead with the same codec parser used for Ogg
  // input: the generated stream must be Opus-semantically valid, not merely
  // structurally valid Ogg.
  match @codec.parse_opus_head(head_bytes.exact_view()) {
    Ok(_) => ()
    Err(e) => return Err("rebuilt OpusHead failed validation: " + e.describe())
  }
  // Every MP4 sample must be a structurally valid RFC 6716 Opus packet;
  // otherwise to-ogg would emit a container-valid Ogg with invalid payloads.
  let mut si = 0
  while si < track.samples.length() {
    match @codec.opus_packet_samples(track.samples[si].exact_view()) {
      Ok(_) => ()
      Err(e) =>
        return Err(
          "MP4 sample " + si.to_string() + " is not a valid Opus packet: " + e,
        )
    }
    si = si + 1
  }
  let tags = match
    @codec.encode_opus_tags({ vendor: "moonmux", comments: [], trailing: b"", }) {
    Ok(b) => b
    Err(e) => return Err("cannot encode OpusTags: " + e.describe())
  }
  let writer = @ogg.PacketWriter::new()
  let serial : UInt32 = 0x4D4F4F4EU
  writer.write_packet(head_bytes, serial, @ogg.PacketWriteEndInfo::EndPage, 0L)
  writer.write_packet(tags, serial, @ogg.PacketWriteEndInfo::EndPage, 0L)
  let mut cum = 0L
  let mut i = 0
  while i < track.samples.length() {
    cum = cum + track.durations[i].to_int64()
    let end_info = if i + 1 == track.samples.length() {
      @ogg.PacketWriteEndInfo::EndStream
    } else {
      @ogg.PacketWriteEndInfo::NormalPacket
    }
    writer.write_packet(track.samples[i], serial, end_info, cum)
    i = i + 1
  }
  let out = writer.to_bytes()
  let findings = @ogg.verify_bytes(out.exact_view())
  if @ogg.has_errors(findings) {
    return Err("generated Ogg failed verification")
  }
  Ok(out)
}

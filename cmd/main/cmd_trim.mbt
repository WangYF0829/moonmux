// `seek` (read-only page lookup by time) and `chop` (page-precision trim).

///|
fn content_ms_of_granule(
  granule : Int64,
  pre_skip : Int64,
  rate : Int64,
) -> Int64 {
  let c = if granule > pre_skip { granule - pre_skip } else { 0L }
  if rate <= 0L {
    0L
  } else {
    c * 1000L / rate
  }
}

///|
fn content_samples_of_granule(granule : Int64, pre_skip : Int64) -> Int64 {
  if granule > pre_skip {
    granule - pre_skip
  } else {
    0L
  }
}

///|
/// (pre_skip, sample_rate) for the first audio header in `packets`.
fn ogg_time_params(
  packets : Array[@ogg.Packet],
) -> Result[(Int64, Int64), String] {
  if packets.length() == 0 {
    return Err("no packets")
  }
  match @codec.parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(h)) => Ok((h.pre_skip().to_int64(), h.sample_rate().to_int64()))
    Ok(None) => Err("first packet is not OpusHead or Vorbis ID")
    Err(e) => Err("codec header: " + e.describe())
  }
}

///|
fn run_seek(input : String, target_ms : Int64, segment : Int32) -> Int32 {
  let data = read_input_or_exit(input)
  let (pages, starts, ends) = match scan_pages_ex(data) {
    Ok(x) => x
    Err(e) => {
      eprintln("moonmux: seek: " + e)
      return 1
    }
  }
  let (parts, _) = split_page_segments(pages, starts)
  if segment < 1 || segment > parts.length() {
    eprintln(
      "moonmux: seek: segment " +
      segment.to_string() +
      " out of range (file has " +
      parts.length().to_string() +
      " segment(s))",
    )
    return 1
  }
  let part = parts[segment - 1]
  let part_bytes = if parts.length() == 1 {
    data
  } else {
    page_slices_to_bytes(data, starts, ends, part)
  }
  let part_pages = match @ogg.parse_pages(part_bytes.exact_view()) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: seek: " + e.describe())
      return 1
    }
  }
  let packets = match @ogg.packets_of_pages(part_pages) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: seek: " + e.describe())
      return 1
    }
  }
  // Codec headers give the real time base. Synthetic Ogg fixtures have no
  // Opus/Vorbis header; for them treat granule units as milliseconds so that
  // `seek` can still locate pages by granule (the read-only lookup does not
  // need to decode anything).
  let (pre_skip, rate) = match ogg_time_params(packets) {
    Ok(x) => x
    Err(_) => (0L, 1000L)
  }
  let mut prev_g = 0L
  let mut chosen = part[0]
  let mut chosen_start_ms = 0L
  let mut chosen_granule = 0L
  let mut i = 0
  while i < part.length() {
    let pi = part[i]
    let p = pages[pi]
    let start_ms = content_ms_of_granule(prev_g, pre_skip, rate)
    if start_ms <= target_ms {
      chosen = pi
      chosen_start_ms = start_ms
      chosen_granule = prev_g
    }
    let end_g = if p.granule_position >= 0L {
      p.granule_position
    } else {
      prev_g
    }
    prev_g = end_g
    i = i + 1
  }
  println(
    "seek: segment=" +
    segment.to_string() +
    " page=" +
    chosen.to_string() +
    " offset=" +
    starts[chosen].to_string() +
    " time_ms=" +
    chosen_start_ms.to_string() +
    " granule=" +
    chosen_granule.to_string() +
    " (target_ms=" +
    target_ms.to_string() +
    ")",
  )
  0
}

///|
fn is_unfinished_page(p : @ogg.Page) -> Bool {
  p.segments.length() > 0 && p.segments[p.segments.length() - 1] == 255
}

///|
fn run_chop(
  input : String,
  output : String,
  start_ms : Int64,
  end_ms : Int64,
) -> Int32 {
  let data = read_input_or_exit(input)
  let err = ogg_first_error(data)
  if err != "" {
    eprintln("moonmux: chop: " + err)
    return 1
  }
  let (pages, starts, ends) = match scan_pages_ex(data) {
    Ok(x) => x
    Err(e) => {
      eprintln("moonmux: chop: " + e)
      return 1
    }
  }
  let mut bos_count = 0
  for p in pages {
    if @ogg.is_bos(p.header_type) {
      bos_count = bos_count + 1
    }
  }
  if bos_count != 1 {
    eprintln(
      "moonmux: chop: only single-stream, non-chained Ogg files are supported",
    )
    return 1
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: chop: " + e.describe())
      return 1
    }
  }
  if packets.length() < 3 {
    eprintln("moonmux: chop: stream has too few packets")
    return 1
  }
  let header = match @codec.parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(h)) => h
    Ok(None) => {
      eprintln("moonmux: chop: first packet is not OpusHead or Vorbis ID")
      return 1
    }
    Err(e) => {
      eprintln("moonmux: chop: codec header: " + e.describe())
      return 1
    }
  }
  let is_opus = header.is_opus()
  let pre_skip = header.pre_skip().to_int64()
  let rate = header.sample_rate().to_int64()
  let header_packets = if is_opus { 2 } else { 3 }
  // cumulative packet endings per page -> first audio page after header pages.
  let n = pages.length()
  let mut audio_start = n
  let mut cum = 0
  let mut i = 0
  while i < n {
    let mut ended = 0
    for seg in pages[i].segments {
      if seg < 255 {
        ended = ended + 1
      }
    }
    cum = cum + ended
    if cum > header_packets {
      audio_start = i
      break
    }
    i = i + 1
  }
  if audio_start >= n {
    eprintln("moonmux: chop: stream has no audio pages")
    return 1
  }
  // Page time ranges (using the granule of the previous page as page start).
  let start_g : Array[Int64] = Array::make(n, 0L)
  let end_g : Array[Int64] = Array::make(n, 0L)
  let start_t : Array[Int64] = Array::make(n, 0L)
  let end_t : Array[Int64] = Array::make(n, 0L)
  let mut prev_g = 0L
  i = 0
  while i < n {
    start_g[i] = prev_g
    start_t[i] = content_ms_of_granule(prev_g, pre_skip, rate)
    let eg = if pages[i].granule_position >= 0L {
      pages[i].granule_position
    } else {
      prev_g
    }
    end_g[i] = eg
    end_t[i] = content_ms_of_granule(eg, pre_skip, rate)
    prev_g = eg
    i = i + 1
  }
  let mut a = audio_start
  while a < n && end_t[a] <= start_ms {
    a = a + 1
  }
  if a >= n {
    eprintln("moonmux: chop: start_ms is beyond the end of the stream")
    return 1
  }
  // Do not start in the middle of a continued packet.
  while a > audio_start && @ogg.is_continued(pages[a].header_type) {
    a = a - 1
  }
  let mut b = a
  let mut j = a
  while j < n && start_t[j] < end_ms {
    b = j
    j = j + 1
  }
  // Ensure the last selected page ends on a packet boundary (otherwise keep
  // adding pages until one does).
  while b + 1 < n && is_unfinished_page(pages[b]) {
    b = b + 1
  }
  if is_unfinished_page(pages[b]) {
    eprintln(
      "moonmux: chop: cannot cut at a packet boundary (truncated stream)",
    )
    return 1
  }
  let base_samples = content_samples_of_granule(start_g[a], pre_skip)
  let out = Buffer()
  // Header pages: keep them, but for Opus clear pre-skip in OpusHead so the
  // output timeline starts at 0 without dropping samples from the first page.
  if is_opus {
    let head = packets[0].data
    let hb = Buffer(capacity=head.length())
    let mut k = 0
    while k < head.length() {
      let v = if k == 10 || k == 11 { 0 } else { head[k].to_int() }
      hb.write_byte(v.to_byte())
      k = k + 1
    }
    let new_head = hb.to_bytes()
    if pages[0].segments.length() != 1 || pages[0].segments[0] != head.length() {
      eprintln("moonmux: chop: OpusHead is not alone on the first page")
      return 1
    }
    let np : @ogg.Page = {
      header_type: pages[0].header_type,
      granule_position: 0L,
      serial: pages[0].serial,
      sequence: pages[0].sequence,
      checksum: 0U,
      segments: [new_head.length()],
      payload: new_head,
    }
    match @ogg.encode_page(np) {
      Ok(bytes) => out.write_bytesview(bytes.exact_view())
      Err(e) => {
        eprintln("moonmux: chop: " + e.describe())
        return 1
      }
    }
    let mut hpi = 1
    while hpi < audio_start {
      out.write_bytesview(data.exact_view(start=starts[hpi], end=ends[hpi]))
      hpi = hpi + 1
    }
  } else {
    let mut hpi = 0
    while hpi < audio_start {
      out.write_bytesview(data.exact_view(start=starts[hpi], end=ends[hpi]))
      hpi = hpi + 1
    }
  }
  let mut pi = a
  while pi <= b {
    let p = pages[pi]
    let ng = if p.granule_position < 0L {
      -1L
    } else {
      let c = if p.granule_position > pre_skip {
        p.granule_position - pre_skip
      } else {
        0L
      }
      if c > base_samples {
        c - base_samples
      } else {
        0L
      }
    }
    let ht = if pi == b { (p.header_type & 3) | 4 } else { p.header_type & 3 }
    let np : @ogg.Page = {
      header_type: ht,
      granule_position: ng,
      serial: p.serial,
      // Pages before `a` were dropped (whole pages; a page boundary is not a
      // packet boundary for sequence numbering), so renumber the output
      // sequence contiguously: headers 0..audio_start-1, then audio pages.
      sequence: (audio_start + (pi - a)).reinterpret_as_uint(),
      checksum: 0U,
      segments: p.segments,
      payload: p.payload,
    }
    match @ogg.encode_page(np) {
      Ok(bytes) => out.write_bytesview(bytes.exact_view())
      Err(e) => {
        eprintln("moonmux: chop: " + e.describe())
        return 1
      }
    }
    pi = pi + 1
  }
  let result = out.to_bytes()
  let err2 = ogg_first_error(result)
  if err2 != "" {
    eprintln("moonmux: chop: generated output failed verification: " + err2)
    return 1
  }
  if !fs_put_bytes(output, result) {
    eprintln("moonmux: chop: cannot write output: " + output)
    return 2
  }
  let last_ng = if is_opus {
    let c = content_samples_of_granule(pages[b].granule_position, pre_skip)
    if c > base_samples {
      c - base_samples
    } else {
      0L
    }
  } else {
    let c = if pages[b].granule_position > 0L {
      pages[b].granule_position
    } else {
      0L
    }
    if c > base_samples {
      c - base_samples
    } else {
      0L
    }
  }
  println(
    "chop: " +
    input +
    " -> " +
    output +
    " (pages " +
    a.to_string() +
    ".." +
    b.to_string() +
    ", " +
    result.length().to_string() +
    " bytes, duration=" +
    format_ms(last_ng * 1000L / rate) +
    ")",
  )
  0
}

// `cat`, `split`, `extract` and `tag`: page/packet level editing helpers.

///|
fn scan_pages_ex(
  data : Bytes,
) -> Result[(Array[@ogg.Page], Array[Int32], Array[Int32]), String] {
  let view = data.exact_view()
  let pages : Array[@ogg.Page] = []
  let starts : Array[Int32] = []
  let ends : Array[Int32] = []
  let n = data.length()
  let mut pos = 0
  while pos < n {
    let at = @ogg.find_capture(view, pos)
    if at < 0 {
      break
    }
    match @ogg.parse_page_at(view, at, verify_crc=true) {
      Ok((p, next)) => {
        pages.push(p)
        starts.push(at)
        ends.push(next)
        pos = next
      }
      Err(e) => return Err("at offset " + at.to_string() + ": " + e.describe())
    }
  }
  if pages.length() == 0 {
    return Err("no Ogg pages found")
  }
  Ok((pages, starts, ends))
}

///|
fn ogg_first_error(data : Bytes) -> String {
  let findings = @ogg.verify_bytes(data.exact_view())
  let mut msg = ""
  for f in findings {
    if msg == "" {
      match f.severity {
        @ogg.Error => msg = f.message
        @ogg.Warning => ()
      }
    }
  }
  msg
}

///|
fn index_of_u32(arr : Array[UInt32], v : UInt32) -> Int32 {
  let mut i = 0
  while i < arr.length() {
    if arr[i] == v {
      return i
    }
    i = i + 1
  }
  -1
}

///|
fn page_slices_to_bytes(
  data : Bytes,
  starts : Array[Int32],
  ends : Array[Int32],
  idxs : Array[Int32],
) -> Bytes {
  let buf = Buffer()
  for idx in idxs {
    buf.write_bytesview(data.exact_view(start=starts[idx], end=ends[idx]))
  }
  buf.to_bytes()
}

///|
/// Page boundaries of chained segments: a new segment begins at a BOS page
/// after every logical stream seen so far has ended.
fn split_page_segments(
  pages : Array[@ogg.Page],
  starts : Array[Int32],
) -> (Array[Array[Int32]], Array[Int32]) {
  let parts : Array[Array[Int32]] = []
  let part_offsets : Array[Int32] = []
  let mut cur : Array[Int32] = []
  let mut seen : Array[UInt32] = []
  let mut eos : Array[UInt32] = []
  let mut i = 0
  while i < pages.length() {
    let p = pages[i]
    if @ogg.is_bos(p.header_type) && cur.length() > 0 {
      let mut all_eos = true
      for s in seen {
        if index_of_u32(eos, s) < 0 {
          all_eos = false
        }
      }
      if all_eos {
        parts.push(cur)
        part_offsets.push(starts[cur[0]])
        cur = []
        seen = []
        eos = []
      }
    }
    cur.push(i)
    if index_of_u32(seen, p.serial) < 0 {
      seen.push(p.serial)
    }
    if @ogg.is_eos(p.header_type) && index_of_u32(eos, p.serial) < 0 {
      eos.push(p.serial)
    }
    i = i + 1
  }
  if cur.length() > 0 {
    parts.push(cur)
    part_offsets.push(starts[cur[0]])
  }
  (parts, part_offsets)
}

///|
fn run_cat(inputs : Array[String], output : String) -> Int32 {
  if reject_output_alias("cat", inputs, output) {
    return 2
  }
  let out = Buffer()
  let used : Array[UInt32] = []
  let mut next_new : UInt32 = 0x80000000U
  let mut total_pages = 0
  let mut k = 0
  while k < inputs.length() {
    let data = read_input_or_exit(inputs[k])
    let err = ogg_first_error(data)
    if err != "" {
      eprintln("moonmux: cat: " + inputs[k] + ": " + err)
      return 1
    }
    let (pages, starts, ends) = match scan_pages_ex(data) {
      Ok(x) => x
      Err(e) => {
        eprintln("moonmux: cat: " + inputs[k] + ": " + e)
        return 1
      }
    }
    let from : Array[UInt32] = []
    let to : Array[UInt32] = []
    let mut i = 0
    while i < pages.length() {
      let p = pages[i]
      let mut mapped_idx = index_of_u32(from, p.serial)
      if mapped_idx < 0 {
        let mut mapped = p.serial
        if index_of_u32(used, p.serial) >= 0 {
          while index_of_u32(used, next_new) >= 0 {
            next_new = next_new + 1U
          }
          mapped = next_new
          next_new = next_new + 1U
        }
        from.push(p.serial)
        to.push(mapped)
        used.push(mapped)
        mapped_idx = from.length() - 1
      }
      let mapped = to[mapped_idx]
      if mapped == p.serial {
        out.write_bytesview(data.exact_view(start=starts[i], end=ends[i]))
      } else {
        let np : @ogg.Page = {
          header_type: p.header_type,
          granule_position: p.granule_position,
          serial: mapped,
          sequence: p.sequence,
          checksum: 0U,
          segments: p.segments,
          payload: p.payload,
        }
        match @ogg.encode_page(np) {
          Ok(b) => out.write_bytesview(b.exact_view())
          Err(e) => {
            eprintln("moonmux: cat: cannot re-encode page: " + e.describe())
            return 1
          }
        }
      }
      total_pages = total_pages + 1
      i = i + 1
    }
    k = k + 1
  }
  let result = out.to_bytes()
  let err = ogg_first_error(result)
  if err != "" {
    eprintln("moonmux: cat: generated output failed verification: " + err)
    return 1
  }
  match atomic_write_file(output, result, allow_overwrite=true) {
    Ok(_) => ()
    Err(msg) => {
      eprintln("moonmux: cat: " + msg)
      return 2
    }
  }
  println(
    "cat: " +
    inputs.length().to_string() +
    " input(s) -> " +
    output +
    " (" +
    total_pages.to_string() +
    " pages, " +
    result.length().to_string() +
    " bytes)",
  )
  0
}

///|
fn run_split(input : String, outdir : String) -> Int32 {
  if @fs.path_exists(win_path(strip_trailing_seps(outdir))) {
    eprintln("moonmux: split: output directory already exists: " + outdir)
    return 2
  }
  let data = read_input_or_exit(input)
  let err = ogg_first_error(data)
  if err != "" {
    eprintln("moonmux: split: " + err)
    return 1
  }
  let (pages, starts, ends) = match scan_pages_ex(data) {
    Ok(x) => x
    Err(e) => {
      eprintln("moonmux: split: " + e)
      return 1
    }
  }
  let (parts, _) = split_page_segments(pages, starts)
  let summary = "split: " +
    input +
    " -> " +
    outdir +
    " (" +
    parts.length().to_string() +
    " part(s))"
  // Stage every part in a sibling staging directory and publish the whole
  // directory atomically (no-clobber, no partial output on failure).
  match
    atomic_publish_dir(outdir, fn(
      staging : String,
    ) -> Result[String, (Int32, String)] {
      let mut k = 0
      while k < parts.length() {
        let name = "part" + (k + 1).to_string() + ".ogg"
        let bytes = if parts.length() == 1 {
          data
        } else {
          page_slices_to_bytes(data, starts, ends, parts[k])
        }
        let mut ok = true
        @fs.write_bytes_to_file(win_path(join_path(staging, name)), bytes) catch {
          _ => ok = false
        }
        if !ok {
          return Err((2, "cannot write " + join_path(outdir, name)))
        }
        k = k + 1
      }
      Ok(summary)
    }) {
    Ok(s) => {
      let mut k = 0
      while k < parts.length() {
        println(
          "  part" +
          (k + 1).to_string() +
          ".ogg: " +
          parts[k].length().to_string() +
          " pages",
        )
        k = k + 1
      }
      println(s)
      0
    }
    Err((code, msg)) => {
      eprintln("moonmux: split: " + msg)
      code
    }
  }
}

///|
fn run_extract(input : String, n : Int32, output : String) -> Int32 {
  if reject_output_alias("extract", [input], output) {
    return 2
  }
  let data = read_input_or_exit(input)
  let err = ogg_first_error(data)
  if err != "" {
    eprintln("moonmux: extract: " + err)
    return 1
  }
  let (pages, starts, ends) = match scan_pages_ex(data) {
    Ok(x) => x
    Err(e) => {
      eprintln("moonmux: extract: " + e)
      return 1
    }
  }
  let order : Array[UInt32] = []
  for p in pages {
    if index_of_u32(order, p.serial) < 0 {
      order.push(p.serial)
    }
  }
  if n < 1 || n > order.length() {
    eprintln(
      "moonmux: extract: stream index " +
      n.to_string() +
      " out of range (file has " +
      order.length().to_string() +
      " logical stream(s))",
    )
    return 1
  }
  let target = order[n - 1]
  let idxs : Array[Int32] = []
  let mut i = 0
  while i < pages.length() {
    if pages[i].serial == target {
      idxs.push(i)
    }
    i = i + 1
  }
  let bytes = page_slices_to_bytes(data, starts, ends, idxs)
  let err2 = ogg_first_error(bytes)
  if err2 != "" {
    eprintln("moonmux: extract: extracted stream failed verification: " + err2)
    return 1
  }
  match atomic_write_file(output, bytes, allow_overwrite=true) {
    Ok(_) => ()
    Err(msg) => {
      eprintln("moonmux: extract: " + msg)
      return 2
    }
  }
  println(
    "extract: stream " +
    n.to_string() +
    " (serial=" +
    target.to_string() +
    ", " +
    idxs.length().to_string() +
    " pages) -> " +
    output,
  )
  0
}

///|
fn comment_key_lower(comment : String) -> String {
  let mut i = 0
  while i < comment.length() {
    match comment.get_char(i) {
      Some(c) =>
        if c.to_int() == 61 {
          return comment[0:i].to_owned().to_lower()
        } else {
          i = i + 1
        }
      None => break
    }
  }
  comment.to_lower()
}

///|
fn run_tag(input : String, output : String, edits : Array[String]) -> Int32 {
  if reject_output_alias("tag", [input], output) {
    return 2
  }
  let data = read_input_or_exit(input)
  let err = ogg_first_error(data)
  if err != "" {
    eprintln("moonmux: tag: " + err)
    return 1
  }
  if edits.length() == 0 {
    match atomic_write_file(output, data, allow_overwrite=true) {
      Ok(_) => ()
      Err(msg) => {
        eprintln("moonmux: tag: " + msg)
        return 2
      }
    }
    println("tag: no edits; copied input to " + output)
    return 0
  }
  let pages = match @ogg.parse_pages(data.exact_view()) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: tag: " + e.describe())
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
      "moonmux: tag: only single-stream, non-chained Ogg files are supported",
    )
    return 1
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: tag: " + e.describe())
      return 1
    }
  }
  if packets.length() < 3 {
    eprintln("moonmux: tag: stream has too few packets")
    return 1
  }
  let header = match @codec.parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(h)) => h
    Ok(None) => {
      eprintln("moonmux: tag: first packet is not OpusHead or Vorbis ID")
      return 1
    }
    Err(e) => {
      eprintln("moonmux: tag: codec header: " + e.describe())
      return 1
    }
  }
  let is_opus = header.is_opus()
  let old_list = if is_opus {
    match @codec.parse_opus_tags(packets[1].data.exact_view()) {
      Ok(c) => c
      Err(e) => {
        eprintln("moonmux: tag: OpusTags: " + e.describe())
        return 1
      }
    }
  } else {
    match @codec.parse_vorbis_comment(packets[1].data.exact_view()) {
      Ok(c) => c
      Err(e) => {
        eprintln("moonmux: tag: VorbisComment: " + e.describe())
        return 1
      }
    }
  }
  // Apply edits in order: KEY=VALUE replaces all entries with that key;
  // KEY= removes them. Key comparison is ASCII case-insensitive.
  let comments : Array[String] = []
  for c in old_list.comments {
    comments.push(c)
  }
  for edit in edits {
    let mut eq = -1
    let mut i = 0
    while i < edit.length() {
      match edit.get_char(i) {
        Some(c) => if c.to_int() == 61 && eq < 0 { eq = i } else { i = i + 1 }
        None => break
      }
    }
    if eq <= 0 {
      eprintln("moonmux: tag: edit must be KEY=VALUE or KEY= : '" + edit + "'")
      return 1
    }
    let key = edit[0:eq].to_owned()
    let value = edit[eq + 1:].to_owned()
    let key_l = key.to_lower()
    // In-place, order-preserving rewrite ("保序改写"): the first existing
    // entry with this key is replaced at its original position; later
    // duplicates are dropped. KEY= drops every entry. A new key is appended.
    let updated : Array[String] = []
    let mut replaced = false
    for c in comments {
      if comment_key_lower(c) == key_l {
        if !replaced && value != "" {
          updated.push(key + "=" + value)
          replaced = true
        }
      } else {
        updated.push(c)
      }
    }
    if !replaced && value != "" {
      updated.push(key + "=" + value)
    }
    comments.truncate(0)
    for c in updated {
      comments.push(c)
    }
  }
  let new_list : @codec.CommentList = {
    vendor: old_list.vendor,
    comments,
    trailing: old_list.trailing,
  }
  let new_packet = if is_opus {
    match @codec.encode_opus_tags(new_list) {
      Ok(b) => b
      Err(e) => {
        eprintln("moonmux: tag: cannot encode OpusTags: " + e.describe())
        return 1
      }
    }
  } else {
    match @codec.encode_vorbis_comment(new_list) {
      Ok(b) => b
      Err(e) => {
        eprintln("moonmux: tag: cannot encode VorbisComment: " + e.describe())
        return 1
      }
    }
  }
  // Recompute the EndPage hints from the original page lacing.
  let end_flags : Array[Bool] = Array::make(packets.length(), false)
  let mut finished = 0
  for pg in pages {
    let mut ended = 0
    for seg in pg.segments {
      if seg < 255 {
        ended = ended + 1
      }
    }
    if ended > 0 {
      finished = finished + ended
      if finished > 0 && finished <= end_flags.length() {
        end_flags[finished - 1] = true
      }
    }
  }
  let writer = @ogg.PacketWriter::new()
  let serial = packets[0].stream_serial
  let mut i = 0
  while i < packets.length() {
    let p = packets[i]
    let payload = if i == 1 { new_packet } else { p.data }
    let info = if i + 1 == packets.length() {
      @ogg.PacketWriteEndInfo::EndStream
    } else if end_flags[i] {
      @ogg.PacketWriteEndInfo::EndPage
    } else {
      @ogg.PacketWriteEndInfo::NormalPacket
    }
    match writer.write_packet_checked(payload, serial, info, p.absgp_page) {
      Ok(_) => ()
      Err(e) => {
        eprintln("moonmux: tag: internal writer error: " + e.describe())
        return 1
      }
    }
    i = i + 1
  }
  let out = match writer.to_bytes_checked() {
    Ok(b) => b
    Err(e) => {
      eprintln("moonmux: tag: internal writer error: " + e.describe())
      return 1
    }
  }
  let err2 = ogg_first_error(out)
  if err2 != "" {
    eprintln("moonmux: tag: generated output failed verification: " + err2)
    return 1
  }
  match atomic_write_file(output, out, allow_overwrite=true) {
    Ok(_) => ()
    Err(msg) => {
      eprintln("moonmux: tag: " + msg)
      return 2
    }
  }
  println(
    "tag: " +
    input +
    " -> " +
    output +
    " (" +
    comments.length().to_string() +
    " comment(s))",
  )
  0
}

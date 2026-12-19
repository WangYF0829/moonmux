// `demux` / `mux`: a simple, verified packet-level round trip.
//
// demux  <input.ogg> <outdir>   ->  <outdir>/manifest.txt
//                                   <outdir>/s1/000000.bin, ...
//                                   <outdir>/s2/000000.bin, ...
// mux    <dir> <output.ogg>     ->  one Ogg physical stream rebuilt from a
//                                   demux directory (BOS pages first, then the
//                                   remaining packets stream by stream).
//
// Manifest format (text, LF separated; token order is fixed):
//   moonmux-demux v1
//   stream <1-based index> serial=<u32 decimal> packets=<count>
//   <file> <length> <absgp> <end_page:0|1>       (one line per packet)
//   ...
// `file` is a bare filename inside the stream's s<index>/ directory.
// `absgp` is the granule of the page on which the packet ended.
// `end_page` is an EndPage hint: 1 for the last packet completed on each
// original page (computed from the page lacing, not from the RFC "last in
// page" flag). This keeps each packet's granule intact even when a page ended
// with a continued partial packet.
//
// mux writes every BOS page first, in manifest stream order, then the
// remaining packets stream by stream. Page interleaving/chaining of the input,
// empty pages and junk bytes are therefore not preserved byte-for-byte; packet
// bytes and per-packet granules are (see tools/verify_demux_mux.py).

///|
fn join_path(dir : String, name : String) -> String {
  if dir.has_suffix("/") || dir.has_suffix("\\") {
    dir + name
  } else {
    dir + "/" + name
  }
}

///|
fn pad6(n : Int32) -> String {
  let mut s = n.to_string()
  while s.length() < 6 {
    s = "0" + s
  }
  s
}

///|
/// Write one demux directory. Returns `Ok(summary)` or `Err((exit_code, msg))`.
fn demux_write(
  outdir : String,
  groups : Array[StreamGroup],
) -> Result[String, (Int32, String)] {
  // Stage the complete directory next to `outdir` and publish it with one
  // atomic non-replacing rename: concurrent creation of `outdir` is detected
  // at publish time, and a failure never leaves a partial output directory.
  atomic_publish_dir(outdir, fn(
    staging : String,
  ) -> Result[String, (Int32, String)] {
    let mut manifest = "moonmux-demux v1\n"
    let mut total_packets = 0
    let mut si = 0
    while si < groups.length() {
      let g = groups[si]
      // end_page[k] = packet k is the last packet completed on its original page
      // (count of lacing values < 255 in that page's segment table). Pages whose
      // last segments all belong to a continued packet contribute no hint.
      let end_flags : Array[Bool] = Array::make(g.packets.length(), false)
      let mut finished = 0
      for pg in g.pages {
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
      let sdir = join_path(staging, "s" + (si + 1).to_string())
      if !fs_make_dir(sdir) {
        return Err(
          (
            2,
            "cannot create stream directory: " +
            join_path(outdir, "s" + (si + 1).to_string()),
          ),
        )
      }
      manifest = manifest +
        "stream " +
        (si + 1).to_string() +
        " serial=" +
        g.serial.to_string() +
        " packets=" +
        g.packets.length().to_string() +
        "\n"
      let mut k = 0
      while k < g.packets.length() {
        let pkt = g.packets[k]
        let name = pad6(k) + ".bin"
        let target = win_path(join_path(sdir, name))
        let mut ok = true
        @fs.write_bytes_to_file(target, pkt.data) catch {
          _ => ok = false
        }
        if !ok {
          return Err(
            (
              2,
              "cannot write packet file: " +
              join_path(outdir, "s" + (si + 1).to_string() + "/" + name),
            ),
          )
        }
        manifest = manifest +
          name +
          " " +
          pkt.data.length().to_string() +
          " " +
          pkt.absgp_page.to_string() +
          " " +
          (if end_flags[k] { "1" } else { "0" }) +
          "\n"
        total_packets = total_packets + 1
        k = k + 1
      }
      si = si + 1
    }
    let mpath = win_path(join_path(staging, "manifest.txt"))
    let mut mok = true
    @fs.write_string_to_file(mpath, manifest) catch {
      _ => mok = false
    }
    if !mok {
      return Err(
        (2, "cannot write manifest: " + join_path(outdir, "manifest.txt")),
      )
    }
    Ok(
      "demux: " +
      outdir +
      " (" +
      groups.length().to_string() +
      " stream(s), " +
      total_packets.to_string() +
      " packet(s))",
    )
  })
}

///|
fn run_demux(input : String, outdir : String) -> Int32 {
  let data = read_input_or_exit(input)
  // Validate first: never create an output directory for a broken input.
  let findings = @ogg.verify_bytes(data.exact_view())
  if @ogg.has_errors(findings) {
    eprintln("moonmux: demux: input failed verification:")
    let mut shown = 0
    for f in findings {
      match f.severity {
        Error => {
          eprintln("  ERROR: " + f.message)
          shown = shown + 1
        }
        Warning => ()
      }
    }
    let _ = shown
    return 1
  }
  let pages = match @ogg.parse_pages(data.exact_view()) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: demux: " + e.describe())
      return 1
    }
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: demux: packet assembly failed: " + e.describe())
      return 1
    }
  }
  let groups = group_streams(pages, packets)
  match demux_write(outdir, groups) {
    Ok(summary) => {
      println(summary)
      let mut si = 0
      while si < groups.length() {
        let g = groups[si]
        println(
          "  s" +
          (si + 1).to_string() +
          ": serial=" +
          g.serial.to_string() +
          " pages=" +
          g.pages.length().to_string() +
          " packets=" +
          g.packets.length().to_string(),
        )
        si = si + 1
      }
      0
    }
    Err((code, msg)) => {
      eprintln("moonmux: demux: " + msg)
      code
    }
  }
}

///|
priv struct MuxPacket {
  file : String
  length : Int32
  absgp : Int64
  end_page : Bool
}

///|
priv struct MuxStream {
  index : Int32
  serial : UInt32
  packets : Array[MuxPacket]
}

///|
/// Strict decimal Int64: optional leading '-', at least one digit, no other
/// characters, no overflow (mirrors legacy `parse_int_strict`, which fixed the
/// old parser that silently skipped non-digits).
fn parse_dec_i64(s : String) -> Int64? {
  if s.length() == 0 {
    return None
  }
  let mut i = 0
  let mut neg = false
  match s.get_char(0) {
    Some(c) =>
      if c.to_int() == 45 {
        neg = true
        i = 1
      }
    None => return None
  }
  if i >= s.length() {
    return None
  }
  let mut v : Int64 = 0L
  while i < s.length() {
    match s.get_char(i) {
      Some(c) => {
        let d = c.to_int() - 48
        if d < 0 || d > 9 {
          return None
        }
        if v > (9223372036854775807L - d.to_int64()) / 10L {
          return None
        }
        v = v * 10L + d.to_int64()
      }
      None => return None
    }
    i = i + 1
  }
  Some(if neg { -v } else { v })
}

///|
fn manifest_tokens(line : String) -> Array[String] {
  let out : Array[String] = []
  for t in line.split(" ") {
    if t.length() > 0 {
      out.push(t.to_owned())
    }
  }
  out
}

///|
/// True if `name` (or its stem before the first dot) is a Windows reserved
/// device name: CON, PRN, AUX, NUL, COM1..COM9, LPT1..LPT9 (case-insensitive).
fn is_windows_reserved_name(name : String) -> Bool {
  let mut stem = name
  let mut i = 0
  while i < name.length() {
    match name.get_char(i) {
      Some(c) =>
        if c.to_int() == 46 {
          stem = name[0:i].to_owned()
          break
        } else {
          i = i + 1
        }
      None => break
    }
  }
  let low = stem.to_lower()
  if low == "con" || low == "prn" || low == "aux" || low == "nul" {
    return true
  }
  if low.length() == 4 && (low.has_prefix("com") || low.has_prefix("lpt")) {
    match low.get_char(3) {
      Some(c) => {
        let d = c.to_int() - 48
        return d >= 1 && d <= 9
      }
      None => ()
    }
  }
  false
}

///|
/// Validate a packet basename from a demux manifest. Beyond path separators
/// and `.`/`..`, this rejects Windows-invalid characters (`< > : " | ? *`
/// and control bytes), names ending in a dot or space, and reserved device
/// names (CON, PRN, AUX, NUL, COM1..COM9, LPT1..LPT9, with or without an
/// extension), so a crafted manifest can never address a device or escape its
/// stream directory.
fn safe_packet_name(name : String) -> Bool {
  if name.length() == 0 || name == "." || name == ".." {
    return false
  }
  if name.contains("/") || name.contains("\\") || name.contains(":") {
    return false
  }
  if name.has_suffix(".") || name.has_suffix(" ") {
    return false
  }
  let mut i = 0
  while i < name.length() {
    match name.get_char(i) {
      Some(c) => {
        let v = c.to_int()
        if v < 0x20 {
          return false
        }
        if v == 60 || v == 62 || v == 34 || v == 124 || v == 63 || v == 42 {
          return false
        }
      }
      None => return false
    }
    i = i + 1
  }
  if is_windows_reserved_name(name) {
    return false
  }
  true
}

///|
/// Parse and validate a manifest. Returns a readable error string on any
/// malformed/ambiguous line; never guesses.
fn parse_manifest(text : String) -> Result[Array[MuxStream], String] {
  let streams : Array[MuxStream] = []
  let mut header_seen = false
  let mut in_stream = false
  let mut cur_index = 0
  let mut cur_serial = 0U
  let mut cur_packets : Array[MuxPacket] = []
  let mut cur_expected = 0
  let mut line_no = 0
  for raw in text.split("\n") {
    line_no = line_no + 1
    let line = raw.trim()
    if line.length() == 0 {
      continue
    }
    let toks = manifest_tokens(line.to_owned())
    if toks.length() == 0 {
      continue
    }
    if !header_seen {
      if toks.length() == 2 && toks[0] == "moonmux-demux" && toks[1] == "v1" {
        header_seen = true
        continue
      }
      return Err(
        "manifest line " +
        line_no.to_string() +
        ": expected header 'moonmux-demux v1'",
      )
    }
    if toks[0] == "stream" {
      if in_stream {
        if cur_packets.length() != cur_expected {
          return Err(
            "manifest: stream " +
            cur_index.to_string() +
            " declares " +
            cur_expected.to_string() +
            " packets but has " +
            cur_packets.length().to_string(),
          )
        }
        streams.push({
          index: cur_index,
          serial: cur_serial,
          packets: cur_packets,
        })
      }
      if toks.length() != 4 {
        return Err(
          "manifest line " + line_no.to_string() + ": malformed stream header",
        )
      }
      let idx = match parse_dec_i64(toks[1]) {
        Some(v) =>
          if v < 1L || v > 100000L {
            return Err(
              "manifest line " + line_no.to_string() + ": bad stream index",
            )
          } else {
            v.to_int()
          }
        None =>
          return Err(
            "manifest line " + line_no.to_string() + ": bad stream index",
          )
      }
      if idx != streams.length() + 1 {
        return Err(
          "manifest line " +
          line_no.to_string() +
          ": stream index must be " +
          (streams.length() + 1).to_string(),
        )
      }
      if !toks[2].has_prefix("serial=") || !toks[3].has_prefix("packets=") {
        return Err(
          "manifest line " +
          line_no.to_string() +
          ": expected serial=<n> packets=<n>",
        )
      }
      let serial = match parse_dec_i64(toks[2][7:].to_owned()) {
        Some(v) =>
          if v < 0L || v > 4294967295L {
            return Err(
              "manifest line " + line_no.to_string() + ": serial out of range",
            )
          } else {
            (v & 0xFFFFFFFFL).to_int().reinterpret_as_uint()
          }
        None =>
          return Err(
            "manifest line " + line_no.to_string() + ": bad serial value",
          )
      }
      let count = match parse_dec_i64(toks[3][8:].to_owned()) {
        Some(v) =>
          if v < 0L || v > 1000000L {
            return Err(
              "manifest line " + line_no.to_string() + ": bad packet count",
            )
          } else {
            v.to_int()
          }
        None =>
          return Err(
            "manifest line " + line_no.to_string() + ": bad packet count",
          )
      }
      let mut dup = false
      for s in streams {
        if s.serial == serial {
          dup = true
        }
      }
      if dup {
        return Err(
          "manifest line " +
          line_no.to_string() +
          ": duplicate serial " +
          serial.to_string(),
        )
      }
      cur_index = idx
      cur_serial = serial
      cur_expected = count
      cur_packets = []
      in_stream = true
      continue
    }
    if !in_stream {
      return Err(
        "manifest line " + line_no.to_string() + ": packet line before stream",
      )
    }
    if toks.length() != 4 {
      return Err(
        "manifest line " + line_no.to_string() + ": malformed packet line",
      )
    }
    if !safe_packet_name(toks[0]) {
      return Err(
        "manifest line " +
        line_no.to_string() +
        ": unsafe packet file name '" +
        toks[0] +
        "'",
      )
    }
    let length = match parse_dec_i64(toks[1]) {
      Some(v) =>
        if v < 0L || v > 268435456L {
          return Err(
            "manifest line " + line_no.to_string() + ": bad packet length",
          )
        } else {
          v.to_int()
        }
      None =>
        return Err(
          "manifest line " + line_no.to_string() + ": bad packet length",
        )
    }
    let absgp = match parse_dec_i64(toks[2]) {
      Some(v) => v
      None =>
        return Err(
          "manifest line " + line_no.to_string() + ": bad packet granule",
        )
    }
    let end_page = if toks[3] == "1" {
      true
    } else if toks[3] == "0" {
      false
    } else {
      return Err(
        "manifest line " + line_no.to_string() + ": end_page must be 0 or 1",
      )
    }
    cur_packets.push({ file: toks[0], length, absgp, end_page, })
  }
  if !header_seen {
    return Err("manifest: missing 'moonmux-demux v1' header")
  }
  if in_stream {
    if cur_packets.length() != cur_expected {
      return Err(
        "manifest: stream " +
        cur_index.to_string() +
        " declares " +
        cur_expected.to_string() +
        " packets but has " +
        cur_packets.length().to_string(),
      )
    }
    streams.push({ index: cur_index, serial: cur_serial, packets: cur_packets, })
  }
  if streams.length() == 0 {
    return Err("manifest contains no streams")
  }
  Ok(streams)
}

///|
fn mux_read_packet(
  dir : String,
  st : MuxStream,
  p : MuxPacket,
) -> Result[Bytes, (Int32, String)] {
  let path = join_path(join_path(dir, "s" + st.index.to_string()), p.file)
  let data = @fs.read_file_to_bytes(win_path(path)) catch {
    _ => return Err((2, "cannot read packet file: " + path))
  }
  if data.length() != p.length {
    return Err(
      (
        1,
        "packet length mismatch for " +
        path +
        ": manifest says " +
        p.length.to_string() +
        ", file has " +
        data.length().to_string(),
      ),
    )
  }
  Ok(data)
}

///|
fn run_mux(dir : String, output : String) -> Int32 {
  if @fs.path_exists(win_path(output)) {
    eprintln("moonmux: mux: output already exists: " + output)
    return 2
  }
  if !@fs.path_exists(win_path(dir)) {
    eprintln("moonmux: mux: input directory not found: " + dir)
    return 2
  }
  let mpath = join_path(dir, "manifest.txt")
  let text = @fs.read_file_to_string(win_path(mpath)) catch {
    _ => {
      eprintln("moonmux: mux: cannot read manifest: " + mpath)
      return 2
    }
  }
  let streams = match parse_manifest(text) {
    Ok(s) => s
    Err(msg) => {
      eprintln("moonmux: mux: " + msg)
      return 1
    }
  }
  let mut si = 0
  while si < streams.length() {
    if streams[si].packets.length() == 0 {
      eprintln(
        "moonmux: mux: stream " +
        streams[si].index.to_string() +
        " has no packets (empty streams are not supported by mux)",
      )
      return 1
    }
    si = si + 1
  }
  let inputs : Array[String] = [mpath]
  for st in streams {
    for p in st.packets {
      inputs.push(join_path(join_path(dir, "s" + st.index.to_string()), p.file))
    }
  }
  if reject_output_alias("mux", inputs, output) {
    return 2
  }
  let writer = @ogg.PacketWriter::new()
  let mut total_packets = 0
  let multi_stream = streams.length() > 1
  // First pass: one BOS page per stream, in manifest order.
  si = 0
  while si < streams.length() {
    let st = streams[si]
    let first = st.packets[0]
    let data = match mux_read_packet(dir, st, first) {
      Ok(d) => d
      Err((code, msg)) => {
        eprintln("moonmux: mux: " + msg)
        return code
      }
    }
    if st.packets.length() == 1 {
      match
        writer.write_packet_checked(
          data,
          st.serial,
          @ogg.PacketWriteEndInfo::EndStream,
          first.absgp,
        ) {
        Ok(_) => ()
        Err(e) => {
          eprintln("moonmux: mux: internal writer error: " + e.describe())
          return 1
        }
      }
    } else if multi_stream || first.end_page {
      // For a single stream the manifest hint reproduces the original BOS page
      // (which may hold several packets, e.g. zero_len_packet/max_page). With
      // several streams every BOS page is ended after its first packet so that
      // the BOS pages stay in manifest stream order and precede all later
      // pages; the first packet's absgp is the original page granule either way.
      match
        writer.write_packet_checked(
          data,
          st.serial,
          @ogg.PacketWriteEndInfo::EndPage,
          first.absgp,
        ) {
        Ok(_) => ()
        Err(e) => {
          eprintln("moonmux: mux: internal writer error: " + e.describe())
          return 1
        }
      }
    } else {
      match
        writer.write_packet_checked(
          data,
          st.serial,
          @ogg.PacketWriteEndInfo::NormalPacket,
          first.absgp,
        ) {
        Ok(_) => ()
        Err(e) => {
          eprintln("moonmux: mux: internal writer error: " + e.describe())
          return 1
        }
      }
    }
    total_packets = total_packets + 1
    si = si + 1
  }
  // Second pass: remaining packets, stream by stream. A packet marked
  // end_page ends its page; the final packet of the stream ends it (EOS).
  si = 0
  while si < streams.length() {
    let st = streams[si]
    let mut k = 1
    while k < st.packets.length() {
      let p = st.packets[k]
      let data = match mux_read_packet(dir, st, p) {
        Ok(d) => d
        Err((code, msg)) => {
          eprintln("moonmux: mux: " + msg)
          return code
        }
      }
      let info = if k + 1 == st.packets.length() {
        @ogg.PacketWriteEndInfo::EndStream
      } else if p.end_page {
        @ogg.PacketWriteEndInfo::EndPage
      } else {
        @ogg.PacketWriteEndInfo::NormalPacket
      }
      match writer.write_packet_checked(data, st.serial, info, p.absgp) {
        Ok(_) => ()
        Err(e) => {
          eprintln("moonmux: mux: internal writer error: " + e.describe())
          return 1
        }
      }
      total_packets = total_packets + 1
      k = k + 1
    }
    si = si + 1
  }
  let out = match writer.to_bytes_checked() {
    Ok(b) => b
    Err(e) => {
      eprintln("moonmux: mux: internal writer error: " + e.describe())
      return 1
    }
  }
  let findings = @ogg.verify_bytes(out.exact_view())
  if @ogg.has_errors(findings) {
    eprintln(
      "moonmux: mux: internal error: generated output failed verification:",
    )
    for f in findings {
      match f.severity {
        Error => eprintln("  ERROR: " + f.message)
        Warning => ()
      }
    }
    return 1
  }
  let page_count = match @ogg.parse_pages(out.exact_view()) {
    Ok(p) => p.length()
    Err(_) => 0
  }
  match atomic_write_file(output, out, allow_overwrite=false) {
    Ok(_) => ()
    Err(msg) => {
      eprintln("moonmux: mux: " + msg)
      return 2
    }
  }
  println(
    "mux: " +
    dir +
    " -> " +
    output +
    " (" +
    streams.length().to_string() +
    " stream(s), " +
    total_packets.to_string() +
    " packet(s), " +
    page_count.to_string() +
    " page(s), " +
    out.length().to_string() +
    " bytes)",
  )
  0
}

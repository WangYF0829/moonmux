// Shared helpers for the CLI: file input, JSON escaping, stream grouping and
// small formatting utilities.

///|
const MAX_INPUT_BYTES : Int32 = 256 * 1024 * 1024

///|
/// Read the whole input file, or exit(2) with a diagnostic on I/O error or if
/// it exceeds the documented 256 MiB input cap.
fn read_input_or_exit(path : String) -> Bytes {
  let data = @fs.read_file_to_bytes(win_path(path)) catch {
    IOError(msg) => {
      eprintln("moonmux: cannot read '" + path + "': " + msg)
      @env.exit(2)
    }
  }
  if data.length() > MAX_INPUT_BYTES {
    eprintln(
      "moonmux: input is " +
      data.length().to_string() +
      " bytes; the limit is " +
      MAX_INPUT_BYTES.to_string() +
      " bytes (256 MiB)",
    )
    @env.exit(2)
  }
  data
}

///|
/// JSON-escape a string (UTF-8 preserved, quotes/backslashes/control chars
/// escaped).
fn json_escape(s : String) -> String {
  let bytes = @utf8.encode(s)
  let buf = Buffer(capacity=bytes.length() + 8)
  let hex = "0123456789abcdef"
  let mut i = 0
  while i < bytes.length() {
    let v = bytes[i].to_int()
    if v == 0x22 {
      buf.write_byte((0x5C : Byte))
      buf.write_byte((0x22 : Byte))
    } else if v == 0x5C {
      buf.write_byte((0x5C : Byte))
      buf.write_byte((0x5C : Byte))
    } else if v == 0x0A {
      buf.write_byte((0x5C : Byte))
      buf.write_byte((0x6E : Byte))
    } else if v == 0x0D {
      buf.write_byte((0x5C : Byte))
      buf.write_byte((0x72 : Byte))
    } else if v == 0x09 {
      buf.write_byte((0x5C : Byte))
      buf.write_byte((0x74 : Byte))
    } else if v < 0x20 {
      buf.write_byte((0x5C : Byte))
      buf.write_byte((0x75 : Byte))
      buf.write_byte((0x30 : Byte))
      buf.write_byte((0x30 : Byte))
      buf.write_byte(hex[(v >> 4) & 0xF].to_int().to_byte())
      buf.write_byte(hex[v & 0xF].to_int().to_byte())
    } else {
      buf.write_byte(bytes[i])
    }
    i = i + 1
  }
  let out = @utf8.decode(buf.to_bytes().exact_view()) catch { _ => "" }
  out
}

///|
/// JSON string literal (with quotes).
fn jstr(s : String) -> String {
  "\"" + json_escape(s) + "\""
}

///|
fn bool_str(b : Bool) -> String {
  if b {
    "true"
  } else {
    "false"
  }
}

///|
/// Lower-case hex string for a byte buffer (no prefix).
fn bytes_to_hex(bytes : Bytes) -> String {
  let hex = "0123456789abcdef"
  let mut s = ""
  let mut i = 0
  while i < bytes.length() {
    let v = bytes[i].to_int()
    let hi = (v >> 4) & 0xF
    let lo = v & 0xF
    s = s + hex[hi:hi + 1].to_owned() + hex[lo:lo + 1].to_owned()
    i = i + 1
  }
  s
}

///|
/// Lower-case SHA-256 hex digest of a byte buffer.
fn sha256_hex(bytes : Bytes) -> String {
  let digest = @crypto.sha256(bytes)
  let buf = Buffer(capacity=digest.length())
  let mut i = 0
  while i < digest.length() {
    buf.write_byte(digest[i])
    i = i + 1
  }
  bytes_to_hex(buf.to_bytes())
}

///|
/// A logical stream: its pages (in physical order) and packets.
priv struct StreamGroup {
  serial : UInt32
  pages : Array[@ogg.Page]
  packets : Array[@ogg.Packet]
}

///|
fn find_group(groups : Array[StreamGroup], serial : UInt32) -> Int32 {
  let mut i = 0
  while i < groups.length() {
    if groups[i].serial == serial {
      return i
    }
    i = i + 1
  }
  -1
}

///|
/// Group pages and packets by logical stream, preserving first-seen order.
fn group_streams(
  pages : Array[@ogg.Page],
  packets : Array[@ogg.Packet],
) -> Array[StreamGroup] {
  let groups : Array[StreamGroup] = []
  for p in pages {
    let idx = find_group(groups, p.serial)
    if idx < 0 {
      groups.push({ serial: p.serial, pages: [p], packets: [], })
    } else {
      groups[idx].pages.push(p)
    }
  }
  for p in packets {
    let idx = find_group(groups, p.stream_serial)
    if idx >= 0 {
      groups[idx].packets.push(p)
    }
  }
  groups
}

///|
/// Last non-negative granule position among these pages, or -1.
fn last_granule(pages : Array[@ogg.Page]) -> Int64 {
  let mut i = pages.length() - 1
  while i >= 0 {
    if pages[i].granule_position >= 0L {
      return pages[i].granule_position
    }
    i = i - 1
  }
  -1L
}

///|
fn pad3(n : Int64) -> String {
  if n < 10L {
    "00" + n.to_string()
  } else if n < 100L {
    "0" + n.to_string()
  } else {
    n.to_string()
  }
}

///|
/// Format milliseconds as "S.mmm s".
fn format_ms(ms : Int64) -> String {
  let secs = ms / 1000L
  let rem = ms % 1000L
  secs.to_string() + "." + pad3(rem) + " s"
}

///|
/// Duration in milliseconds for a stream, or None if the granule is unknown.
fn stream_duration_ms(g : StreamGroup, header : @codec.AudioHeader) -> Int64? {
  let last = last_granule(g.pages)
  if last < 0L {
    return None
  }
  let samples = if header.is_opus() {
    last - header.pre_skip().to_int64()
  } else {
    last
  }
  let rate = header.sample_rate().to_int64()
  if samples < 0L || rate <= 0L {
    return Some(0L)
  }
  Some(samples * 1000L / rate)
}

///|
/// Human-readable page flags: "BOS", "EOS", "CONT", or "-".
fn flags_text(header_type : Int32) -> String {
  let parts : Array[String] = []
  if @ogg.is_continued(header_type) {
    parts.push("CONT")
  }
  if @ogg.is_bos(header_type) {
    parts.push("BOS")
  }
  if @ogg.is_eos(header_type) {
    parts.push("EOS")
  }
  if parts.length() == 0 {
    return "-"
  }
  let mut s = parts[0]
  let mut i = 1
  while i < parts.length() {
    s = s + "|" + parts[i]
    i = i + 1
  }
  s
}

///|
/// Strictly parse an Ogg file from byte 0: every byte must belong to a
/// contiguous page (no leading garbage, no trailing garbage). Returns an
/// error message on the first structural/CRC problem.
fn parse_pages_strict(data : BytesView) -> Result[Array[@ogg.Page], String] {
  let pages : Array[@ogg.Page] = []
  let n = data.length()
  let mut pos = 0
  while pos < n {
    if @ogg.find_capture(data, pos) != pos {
      return Err(
        "non-page bytes at offset " +
        pos.to_string() +
        " (expected an OggS capture pattern)",
      )
    }
    match @ogg.parse_page_at(data, pos, verify_crc=true) {
      Ok((page, next)) => {
        pages.push(page)
        pos = next
      }
      Err(e) => return Err("at offset " + pos.to_string() + ": " + e.describe())
    }
  }
  if pages.length() == 0 {
    return Err("empty input (no Ogg pages)")
  }
  Ok(pages)
}

///|
/// Count distinct serials in a page list (first-seen order).
fn count_streams(pages : Array[@ogg.Page]) -> Int32 {
  let serials : Array[UInt32] = []
  for p in pages {
    let mut found = false
    for s in serials {
      if s == p.serial {
        found = true
      }
    }
    if !found {
      serials.push(p.serial)
    }
  }
  serials.length()
}

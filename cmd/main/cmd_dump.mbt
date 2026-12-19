// `dump`: list every Ogg page with its byte offset and header fields.
// With --json, also emit the reassembled packets (length/flags/granule and
// data_hex for packets up to 64 bytes) for differential verification.
//
// `dump` is fail-closed for structure and packet assembly: a malformed page,
// a structural verification error (missing/duplicate BOS, EOS/sequence/
// continuation errors, an unfinished trailing packet, late grouped BOS, ...)
// or a packet-assembly failure is reported on stderr with exit code 1 instead
// of being printed as an empty/partial packet list with exit 0. With --json,
// failures emit a JSON error object on stdout (`file`, `error`, `errors`,
// `warnings`, `findings`) and nothing else.

///|
fn dump_json_findings(findings : Array[@ogg.Finding]) -> String {
  let mut fs = ""
  let mut k = 0
  while k < findings.length() {
    let f = findings[k]
    let sev = match f.severity {
      @ogg.Error => "error"
      @ogg.Warning => "warning"
    }
    if k > 0 {
      fs = fs + ","
    }
    fs = fs +
      "{\"severity\":" +
      jstr(sev) +
      ",\"code\":" +
      jstr(f.code) +
      ",\"message\":" +
      jstr(f.message) +
      "}"
    k = k + 1
  }
  fs
}

///|
/// Report a dump failure (stderr always; JSON error object when `json`) and
/// return exit code 1.
fn dump_fail(
  path : String,
  json : Bool,
  error_msg : String,
  findings : Array[@ogg.Finding],
) -> Int32 {
  let mut errors = 1
  let mut warnings = 0
  for f in findings {
    match f.severity {
      @ogg.Error => errors = errors + 1
      @ogg.Warning => warnings = warnings + 1
    }
  }
  eprintln("moonmux: dump: " + error_msg)
  for f in findings {
    match f.severity {
      @ogg.Error => eprintln("  ERROR [" + f.code + "]: " + f.message)
      @ogg.Warning => eprintln("  WARNING [" + f.code + "]: " + f.message)
    }
  }
  if json {
    println(
      "{\"file\":" +
      jstr(path) +
      ",\"error\":" +
      jstr(error_msg) +
      ",\"errors\":" +
      errors.to_string() +
      ",\"warnings\":" +
      warnings.to_string() +
      ",\"findings\":[" +
      dump_json_findings(findings) +
      "]}",
    )
  }
  1
}

///|
fn run_dump(path : String, json : Bool) -> Int32 {
  let data = read_input_or_exit(path)
  let view = data.exact_view()
  let pages : Array[@ogg.Page] = []
  let offsets : Array[Int32] = []
  let n = data.length()
  let mut pos = 0
  while pos < n {
    let at = @ogg.find_capture(view, pos)
    if at < 0 {
      break
    }
    match @ogg.parse_page_at(view, at, verify_crc=true) {
      Ok((page, next)) => {
        pages.push(page)
        offsets.push(at)
        pos = next
      }
      Err(e) =>
        return dump_fail(
          path,
          json,
          "at offset " + at.to_string() + ": " + e.describe(),
          [],
        )
    }
  }
  if pages.length() == 0 {
    return dump_fail(path, json, "no Ogg pages found", [])
  }
  // Structural validation (BOS/EOS/sequence/continuation/late BOS/unfinished
  // packet/packet assembly). Any error-level finding means the assembled
  // packet list is not trustworthy, so do not print it as a success.
  let findings = @ogg.verify_pages(pages)
  if @ogg.has_errors(findings) {
    let mut first = "structural verification failed"
    for f in findings {
      match f.severity {
        @ogg.Error => {
          first = f.message
          break
        }
        @ogg.Warning => ()
      }
    }
    return dump_fail(path, json, first, findings)
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) =>
      return dump_fail(path, json, "packet assembly failed: " + e.describe(), [
        {
          severity: @ogg.Error,
          code: "packet_assembly_failed",
          message: e.describe(),
        },
      ])
  }
  if json {
    let mut pages_json = ""
    let mut i = 0
    while i < pages.length() {
      let p = pages[i]
      if i > 0 {
        pages_json = pages_json + ","
      }
      let mut segs_json = ""
      let mut k = 0
      while k < p.segments.length() {
        if k > 0 {
          segs_json = segs_json + ","
        }
        segs_json = segs_json + p.segments[k].to_string()
        k = k + 1
      }
      let total_len = 27 + p.segments.length() + p.payload.length()
      pages_json = pages_json +
        "{\"index\":" +
        i.to_string() +
        ",\"offset\":" +
        offsets[i].to_string() +
        ",\"total_len\":" +
        total_len.to_string() +
        ",\"serial\":" +
        p.serial.to_string() +
        ",\"sequence\":" +
        p.sequence.to_string() +
        ",\"granule\":" +
        p.granule_position.to_string() +
        ",\"flags\":" +
        p.header_type.to_string() +
        ",\"continued\":" +
        bool_str(@ogg.is_continued(p.header_type)) +
        ",\"bos\":" +
        bool_str(@ogg.is_bos(p.header_type)) +
        ",\"eos\":" +
        bool_str(@ogg.is_eos(p.header_type)) +
        ",\"segment_count\":" +
        p.segments.length().to_string() +
        ",\"segments\":[" +
        segs_json +
        "],\"payload_len\":" +
        p.payload.length().to_string() +
        "}"
      i = i + 1
    }
    let mut packets_json = ""
    let mut j = 0
    while j < packets.length() {
      let pkt = packets[j]
      if j > 0 {
        packets_json = packets_json + ","
      }
      let mut s = "{\"serial\":" +
        pkt.stream_serial.to_string() +
        ",\"length\":" +
        pkt.data.length().to_string() +
        ",\"granule\":" +
        pkt.absgp_page.to_string() +
        ",\"first_in_page\":" +
        bool_str(pkt.first_packet_pg) +
        ",\"last_in_page\":" +
        bool_str(pkt.last_packet_pg) +
        ",\"first_in_stream\":" +
        bool_str(pkt.first_packet_stream) +
        ",\"last_in_stream\":" +
        bool_str(pkt.last_packet_stream)
      if pkt.data.length() <= 64 {
        s = s + ",\"data_hex\":" + jstr(bytes_to_hex(pkt.data))
      } else {
        s = s + ",\"sha256\":" + jstr(sha256_hex(pkt.data))
      }
      s = s + "}"
      packets_json = packets_json + s
      j = j + 1
    }
    println(
      "{\"file\":" +
      jstr(path) +
      ",\"pages\":[" +
      pages_json +
      "],\"packets\":[" +
      packets_json +
      "]}",
    )
  } else {
    println("file: " + path)
    println("pages: " + pages.length().to_string())
    let mut i = 0
    while i < pages.length() {
      let p = pages[i]
      let total = 27 + p.segments.length() + p.payload.length()
      println(
        "page " +
        i.to_string() +
        ": offset=" +
        offsets[i].to_string() +
        " len=" +
        total.to_string() +
        " serial=" +
        p.serial.to_string() +
        " seq=" +
        p.sequence.to_string() +
        " granule=" +
        p.granule_position.to_string() +
        " flags=" +
        flags_text(p.header_type) +
        " segments=" +
        p.segments.length().to_string() +
        " payload=" +
        p.payload.length().to_string(),
      )
      i = i + 1
    }
  }
  0
}

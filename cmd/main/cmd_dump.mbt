// `dump`: list every Ogg page with its byte offset and header fields.
// With --json, also emit the reassembled packets (length/flags/granule and
// data_hex for packets up to 64 bytes) for differential verification.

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
      Err(e) => {
        eprintln(
          "moonmux: dump: at offset " + at.to_string() + ": " + e.describe(),
        )
        return 1
      }
    }
  }
  if pages.length() == 0 {
    eprintln("moonmux: dump: no Ogg pages found")
    return 1
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(_) => []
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

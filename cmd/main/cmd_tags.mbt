// `tags`: print vendor string and user comments per audio stream.

///|
fn run_tags(path : String) -> Int32 {
  let data = read_input_or_exit(path)
  let pages = match parse_pages_strict(data.exact_view()) {
    Ok(p) => p
    Err(msg) => {
      eprintln("moonmux: tags: " + msg)
      return 1
    }
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: tags: packet assembly failed: " + e.describe())
      return 1
    }
  }
  let groups = group_streams(pages, packets)
  let mut failed = false
  let mut si = 0
  while si < groups.length() {
    let g = groups[si]
    println(
      "stream " + (si + 1).to_string() + ": serial=" + g.serial.to_string(),
    )
    if g.packets.length() == 0 {
      println("  codec: unknown (no packets)")
      si = si + 1
      continue
    }
    match @codec.parse_audio_header(g.packets[0].data.exact_view()) {
      Ok(Some(h)) => {
        println("  codec: " + h.codec_name())
        if g.packets.length() < 2 {
          eprintln(
            "moonmux: tags: stream " +
            (si + 1).to_string() +
            " has no comment packet",
          )
          failed = true
        } else {
          let parsed = if h.is_opus() {
            @codec.parse_opus_tags(g.packets[1].data.exact_view())
          } else {
            @codec.parse_vorbis_comment(g.packets[1].data.exact_view())
          }
          match parsed {
            Ok(c) => {
              println("  vendor: " + c.vendor)
              println("  comments: " + c.comments.length().to_string())
              for cm in c.comments {
                println("  comment: " + cm)
              }
            }
            Err(e) => {
              eprintln(
                "moonmux: tags: stream " +
                (si + 1).to_string() +
                ": " +
                e.describe(),
              )
              failed = true
            }
          }
        }
      }
      Ok(None) => println("  codec: unknown")
      Err(e) => {
        eprintln(
          "moonmux: tags: stream " +
          (si + 1).to_string() +
          " header: " +
          e.describe(),
        )
        failed = true
      }
    }
    si = si + 1
  }
  if failed {
    1
  } else {
    0
  }
}

// `info`: show container and per-stream metadata for an Ogg or WAV file.

///|
fn has_bytes_at(data : BytesView, offset : Int32, tag : String) -> Bool {
  let t = @utf8.encode(tag)
  if offset < 0 || data.length() - offset < t.length() {
    return false
  }
  let mut i = 0
  while i < t.length() {
    if data[offset + i] != t[i] {
      return false
    }
    i = i + 1
  }
  true
}

///|
fn is_wav_input(data : BytesView) -> Bool {
  has_bytes_at(data, 0, "RIFF") && has_bytes_at(data, 8, "WAVE")
}

///|
fn run_info_wav(path : String, data : Bytes, json : Bool) -> Int32 {
  let file = match @wav.WavFile::parse(data) {
    Ok(f) => f
    Err(e) => {
      eprintln("moonmux: info: wav: " + e.describe())
      return 1
    }
  }
  let spec = file.spec
  let fmt_name = match spec.sample_format {
    @wav.SampleFormat::Int => "pcm"
    @wav.SampleFormat::Float => "ieee_float"
  }
  let container_bits = file.bytes_per_sample * 8
  let mut duration_ms : Int64 = 0L
  if spec.sample_rate > 0 {
    duration_ms = file.frames.to_int64() * 1000L / spec.sample_rate.to_int64()
  }
  if json {
    println(
      "{\"file\":" +
      jstr(path) +
      ",\"size\":" +
      data.length().to_string() +
      ",\"container\":\"wav\",\"format\":" +
      jstr(fmt_name) +
      ",\"channels\":" +
      spec.channels.to_string() +
      ",\"sample_rate\":" +
      spec.sample_rate.to_string() +
      ",\"bits_per_sample\":" +
      spec.bits_per_sample.to_string() +
      ",\"container_bits\":" +
      container_bits.to_string() +
      ",\"channel_mask\":" +
      file.channel_mask.to_string() +
      ",\"frames\":" +
      file.frames.to_string() +
      ",\"duration_ms\":" +
      duration_ms.to_string() +
      "}",
    )
  } else {
    println("file: " + path)
    println("size: " + data.length().to_string() + " bytes")
    println("container: wav")
    let fmt_text = match spec.sample_format {
      @wav.SampleFormat::Int => "PCM (integer)"
      @wav.SampleFormat::Float => "IEEE float"
    }
    println("format: " + fmt_text)
    println("channels: " + spec.channels.to_string())
    println("sample_rate: " + spec.sample_rate.to_string())
    println("bits_per_sample: " + spec.bits_per_sample.to_string())
    println("container_bits: " + container_bits.to_string())
    if spec.channels > 2 || spec.bits_per_sample > 16 {
      println("channel_mask: 0x" + file.channel_mask.to_string())
    }
    println("frames: " + file.frames.to_string())
    println("duration: " + format_ms(duration_ms))
  }
  0
}

///|
fn run_info_mp4(path : String, data : Bytes, json : Bool) -> Int32 {
  let info = match @mp4.inspect(data) {
    Ok(i) => i
    Err(e) => {
      eprintln("moonmux: info: mp4: " + e)
      return 1
    }
  }
  if json {
    let mut tracks_json = ""
    let mut i = 0
    while i < info.tracks.length() {
      let t = info.tracks[i]
      if i > 0 {
        tracks_json = tracks_json + ","
      }
      let mut mapping_json = ""
      let mut k = 0
      while k < t.channel_mapping.length() {
        if k > 0 {
          mapping_json = mapping_json + ","
        }
        mapping_json = mapping_json + t.channel_mapping[k].to_string()
        k = k + 1
      }
      let dur_ms = ms_of_samples(t.content_samples)
      tracks_json = tracks_json +
        "{\"index\":" +
        (i + 1).to_string() +
        ",\"codec\":" +
        jstr(t.codec) +
        ",\"channels\":" +
        t.channels.to_string() +
        ",\"sample_rate\":" +
        t.sample_rate.to_string() +
        ",\"samples\":" +
        t.sample_count.to_string() +
        ",\"total_samples\":" +
        t.total_samples.to_string() +
        ",\"content_samples\":" +
        t.content_samples.to_string() +
        ",\"pre_skip\":" +
        t.pre_skip.to_string() +
        ",\"input_sample_rate\":" +
        t.input_sample_rate.to_string() +
        ",\"output_gain\":" +
        t.output_gain.to_string() +
        ",\"mapping_family\":" +
        t.mapping_family.to_string() +
        ",\"channel_mapping\":[" +
        mapping_json +
        "],\"duration_ms\":" +
        dur_ms.to_string() +
        "}"
      i = i + 1
    }
    println(
      "{\"file\":" +
      jstr(path) +
      ",\"size\":" +
      data.length().to_string() +
      ",\"container\":\"mp4\",\"major_brand\":" +
      jstr(info.major_brand) +
      ",\"movie_timescale\":" +
      info.movie_timescale.to_string() +
      ",\"movie_duration\":" +
      info.movie_duration.to_string() +
      ",\"tracks\":[" +
      tracks_json +
      "]}",
    )
  } else {
    println("file: " + path)
    println("size: " + data.length().to_string() + " bytes")
    println("container: mp4")
    println("major_brand: " + info.major_brand)
    println("tracks: " + info.tracks.length().to_string())
    let mut i = 0
    while i < info.tracks.length() {
      let t = info.tracks[i]
      println(
        "track " +
        (i + 1).to_string() +
        ": codec=" +
        t.codec +
        " channels=" +
        t.channels.to_string() +
        " sample_rate=" +
        t.sample_rate.to_string() +
        " samples=" +
        t.sample_count.to_string() +
        " pre_skip=" +
        t.pre_skip.to_string() +
        " duration=" +
        format_ms(ms_of_samples(t.content_samples)),
      )
      i = i + 1
    }
  }
  0
}

///|
fn run_info(path : String, json : Bool) -> Int32 {
  let data = read_input_or_exit(path)
  if @mp4.is_mp4(data.exact_view()) {
    return run_info_mp4(path, data, json)
  }
  if is_wav_input(data.exact_view()) {
    return run_info_wav(path, data, json)
  }
  let pages = match @ogg.parse_pages(data.exact_view()) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: info: " + e.describe())
      return 1
    }
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => {
      eprintln("moonmux: info: packet assembly failed: " + e.describe())
      return 1
    }
  }
  let groups = group_streams(pages, packets)
  let mut bad = false
  let mut streams_json = ""
  if !json {
    println("file: " + path)
    println("size: " + data.length().to_string() + " bytes")
    println("container: ogg")
    println("pages: " + pages.length().to_string())
    println("streams: " + groups.length().to_string())
  }
  let mut si = 0
  while si < groups.length() {
    let g = groups[si]
    let n_pkts = g.packets.length()
    let mut header : @codec.AudioHeader? = None
    let mut header_err : String? = None
    if n_pkts > 0 {
      match @codec.parse_audio_header(g.packets[0].data.exact_view()) {
        Ok(Some(h)) => header = Some(h)
        Ok(None) => ()
        Err(e) => header_err = Some(e.describe())
      }
    }
    match header_err {
      Some(msg) => {
        eprintln(
          "moonmux: info: stream " + (si + 1).to_string() + " header: " + msg,
        )
        bad = true
      }
      None => ()
    }
    // Comment metadata (best effort: info remains useful if comments are bad).
    let mut comments : @codec.CommentList? = None
    match header {
      Some(h) =>
        if n_pkts >= 2 {
          let parsed = if h.is_opus() {
            @codec.parse_opus_tags(g.packets[1].data.exact_view())
          } else {
            @codec.parse_vorbis_comment(g.packets[1].data.exact_view())
          }
          match parsed {
            Ok(c) => comments = Some(c)
            Err(e) =>
              eprintln(
                "moonmux: info: stream " +
                (si + 1).to_string() +
                " comments: " +
                e.describe(),
              )
          }
        }
      None => ()
    }
    if json {
      let mut s = "{\"index\":" +
        (si + 1).to_string() +
        ",\"serial\":" +
        g.serial.to_string()
      match header {
        Some(h) => {
          s = s +
            ",\"codec\":" +
            jstr(h.codec_name()) +
            ",\"channels\":" +
            h.channels().to_string() +
            ",\"sample_rate\":" +
            h.sample_rate().to_string()
          if h.is_opus() {
            s = s + ",\"pre_skip\":" + h.pre_skip().to_string()
          }
          match stream_duration_ms(g, h) {
            Some(ms) => s = s + ",\"duration_ms\":" + ms.to_string()
            None => ()
          }
          match h {
            Opus(oh) =>
              if oh.mapping_family != 0 {
                s = s +
                  ",\"mapping_family\":" +
                  oh.mapping_family.to_string() +
                  ",\"stream_count\":" +
                  oh.stream_count.to_string() +
                  ",\"coupled_count\":" +
                  oh.coupled_count.to_string()
              }
            Vorbis(_) => ()
          }
        }
        None => s = s + ",\"codec\":\"unknown\""
      }
      s = s +
        ",\"pages\":" +
        g.pages.length().to_string() +
        ",\"packets\":" +
        g.packets.length().to_string()
      match comments {
        Some(c) => {
          s = s + ",\"vendor\":" + jstr(c.vendor) + ",\"comments\":["
          let mut k = 0
          while k < c.comments.length() {
            if k > 0 {
              s = s + ","
            }
            s = s + jstr(c.comments[k])
            k = k + 1
          }
          s = s + "]"
        }
        None => ()
      }
      s = s + "}"
      if si > 0 {
        streams_json = streams_json + ","
      }
      streams_json = streams_json + s
    } else {
      println("")
      println(
        "stream " + (si + 1).to_string() + ": serial=" + g.serial.to_string(),
      )
      match header {
        Some(h) => {
          println("  codec: " + h.codec_name())
          println("  channels: " + h.channels().to_string())
          println("  sample_rate: " + h.sample_rate().to_string())
          if h.is_opus() {
            println("  pre_skip: " + h.pre_skip().to_string())
            match h {
              Opus(oh) =>
                if oh.mapping_family != 0 {
                  println("  mapping_family: " + oh.mapping_family.to_string())
                  println("  stream_count: " + oh.stream_count.to_string())
                  println("  coupled_count: " + oh.coupled_count.to_string())
                }
              Vorbis(_) => ()
            }
          }
          match stream_duration_ms(g, h) {
            Some(ms) => println("  duration: " + format_ms(ms))
            None => println("  duration: unknown")
          }
        }
        None => println("  codec: unknown")
      }
      println("  pages: " + g.pages.length().to_string())
      println("  packets: " + g.packets.length().to_string())
      match comments {
        Some(c) => {
          println("  vendor: " + c.vendor)
          println("  comments: " + c.comments.length().to_string())
        }
        None => ()
      }
    }
    si = si + 1
  }
  if json {
    println(
      "{\"file\":" +
      jstr(path) +
      ",\"size\":" +
      data.length().to_string() +
      ",\"container\":\"ogg\",\"pages\":" +
      pages.length().to_string() +
      ",\"streams\":[" +
      streams_json +
      "]}",
    )
  }
  if bad {
    1
  } else {
    0
  }
}

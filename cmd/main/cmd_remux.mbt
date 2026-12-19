// `remux` (Ogg Opus -> Opus-in-MP4), `to-ogg` (MP4 Opus -> Ogg Opus) and
// `to-wav` (Ogg Opus/Vorbis -> WAV PCM) CLI commands.

///|
fn ms_of_samples(samples : Int64) -> Int64 {
  (samples * 1000L + 23999L) / 48000L
}

///|
fn run_remux(input : String, output : String) -> Int32 {
  if reject_output_alias("remux", [input], output) {
    return 2
  }
  let data = read_input_or_exit(input)
  let bytes = match @mp4.remux_ogg_opus(data) {
    Ok(b) => b
    Err(msg) => {
      eprintln("moonmux: remux: " + msg)
      return 1
    }
  }
  match atomic_write_file(output, bytes, allow_overwrite=true) {
    Ok(_) => ()
    Err(msg) => {
      eprintln("moonmux: remux: " + msg)
      return 2
    }
  }
  match @mp4.inspect(bytes) {
    Ok(info) =>
      if info.tracks.length() > 0 {
        let t = info.tracks[0]
        println(
          "remux: " +
          input +
          " -> " +
          output +
          " (" +
          bytes.length().to_string() +
          " bytes, " +
          t.codec +
          ", " +
          t.channels.to_string() +
          " ch / " +
          t.sample_rate.to_string() +
          " Hz, " +
          t.sample_count.to_string() +
          " samples, " +
          format_ms(ms_of_samples(t.content_samples)) +
          ")",
        )
      } else {
        println(
          "remux: wrote " +
          output +
          " (" +
          bytes.length().to_string() +
          " bytes)",
        )
      }
    Err(_) =>
      println(
        "remux: wrote " + output + " (" + bytes.length().to_string() + " bytes)",
      )
  }
  0
}

///|
fn run_to_ogg(input : String, output : String) -> Int32 {
  if reject_output_alias("to-ogg", [input], output) {
    return 2
  }
  let data = read_input_or_exit(input)
  let bytes = match @mp4.demux_mp4_opus(data) {
    Ok(b) => b
    Err(msg) => {
      eprintln("moonmux: to-ogg: " + msg)
      return 1
    }
  }
  match atomic_write_file(output, bytes, allow_overwrite=true) {
    Ok(_) => ()
    Err(msg) => {
      eprintln("moonmux: to-ogg: " + msg)
      return 2
    }
  }
  let pages = match @ogg.parse_pages(bytes.exact_view()) {
    Ok(p) => p.length()
    Err(_) => 0
  }
  let packets = match @ogg.parse_pages(bytes.exact_view()) {
    Ok(p) =>
      match @ogg.packets_of_pages(p) {
        Ok(ps) => ps.length()
        Err(_) => 0
      }
    Err(_) => 0
  }
  println(
    "to-ogg: " +
    input +
    " -> " +
    output +
    " (" +
    bytes.length().to_string() +
    " bytes, " +
    pages.to_string() +
    " pages, " +
    packets.to_string() +
    " packets)",
  )
  0
}

///|
fn run_to_wav(input : String, output : String, bits : Int32) -> Int32 {
  if reject_output_alias("to-wav", [input], output) {
    return 2
  }
  let data = read_input_or_exit(input)
  let bytes = match @pipeline.to_wav(data, bits) {
    Ok(b) => b
    Err(msg) => {
      eprintln("moonmux: to-wav: " + msg)
      return 1
    }
  }
  match atomic_write_file(output, bytes, allow_overwrite=true) {
    Ok(_) => ()
    Err(msg) => {
      eprintln("moonmux: to-wav: " + msg)
      return 2
    }
  }
  match @wav.WavFile::parse(bytes) {
    Ok(f) =>
      println(
        "to-wav: " +
        input +
        " -> " +
        output +
        " (" +
        bytes.length().to_string() +
        " bytes, " +
        f.spec.channels.to_string() +
        " ch / " +
        f.spec.sample_rate.to_string() +
        " Hz / " +
        f.spec.bits_per_sample.to_string() +
        "-bit PCM, " +
        f.frames.to_string() +
        " frames, " +
        format_ms(f.frames.to_int64() * 1000L / f.spec.sample_rate.to_int64()) +
        ")",
      )
    Err(_) =>
      println(
        "to-wav: wrote " +
        output +
        " (" +
        bytes.length().to_string() +
        " bytes)",
      )
  }
  0
}

// pipeline/to_wav.mbt — Ogg Opus / Vorbis -> WAV (PCM 16 or 24 bit).
//
// Flow: the Ogg input is first validated with our own container layer
// (verify_bytes, single non-chained logical stream). The compressed packets
// are then decoded by the pure-MoonBit ecosystem decoders and re-encoded as
// WAV by our own wav writer, so both container boundaries are ours.

///|
pub fn to_wav(ogg_data : Bytes, bits : Int32) -> Result[Bytes, String] {
  if bits != 16 && bits != 24 {
    return Err(
      "WAV sample width must be 16 or 24 bits (got " + bits.to_string() + ")",
    )
  }
  let findings = @ogg.verify_bytes(ogg_data.exact_view())
  let mut first_err = ""
  for f in findings {
    if first_err == "" {
      match f.severity {
        @ogg.Error => first_err = f.message
        @ogg.Warning => ()
      }
    }
  }
  if first_err != "" {
    return Err("Ogg input failed verification: " + first_err)
  }
  let pages = match @ogg.parse_pages(ogg_data.exact_view()) {
    Ok(p) => p
    Err(e) => return Err("cannot parse Ogg pages: " + e.describe())
  }
  let mut bos_count = 0
  for pg in pages {
    if @ogg.is_bos(pg.header_type) {
      bos_count = bos_count + 1
    }
  }
  if bos_count != 1 {
    return Err(
      "only one non-chained Ogg logical stream is supported (found " +
      bos_count.to_string() +
      " BOS pages; split chained files first)",
    )
  }
  let packets = match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => return Err("packet assembly failed: " + e.describe())
  }
  if packets.length() < 3 {
    return Err("Ogg stream has too few packets")
  }
  let header = match @codec.parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(h)) => h
    Ok(None) =>
      return Err("first packet is not an OpusHead or Vorbis ID header")
    Err(e) => return Err("codec header parse failed: " + e.describe())
  }
  match header {
    @codec.AudioHeader::Opus(oh) => {
      if oh.channels != 1 {
        return Err(
          "Opus decode is limited to mono by LL728/moonopus@0.2.2 (input has " +
          oh.channels.to_string() +
          " channel(s)); Vorbis inputs support stereo",
        )
      }
      // moonopus 0.2.2 decodes CELT-only fullband configs 28-31 only.
      let mut i = 2
      while i < packets.length() {
        let d = packets[i].data
        if d.length() == 0 || d[0].to_int() >> 3 < 28 {
          return Err(
            "Opus decode only supports CELT-only fullband configs 28-31 in " +
            "LL728/moonopus@0.2.2 (audio packet " +
            (i - 1).to_string() +
            " is another Opus mode/bandwidth)",
          )
        }
        i = i + 1
      }
      match @moonopus.decode_opus_pcm(ogg_data) {
        Err(e) => Err("Opus decode failed: " + e)
        Ok(samples) => {
          let ints : Array[Int32] = []
          let mut k = 0
          while k < samples.length() {
            ints.push(quantize(samples[k], bits))
            k = k + 1
          }
          encode_wav_bytes(1, 48000, bits, ints)
        }
      }
    }
    @codec.AudioHeader::Vorbis(_) =>
      match @moonvorbis.decode_ogg(ogg_data) {
        Err(e) => Err("Vorbis decode failed: " + e)
        Ok(stream) => {
          let channels = stream.channels()
          let rate = stream.sample_rate()
          if channels <= 0 || rate <= 0 {
            return Err("Vorbis stream reports invalid channels/sample rate")
          }
          let pcm = stream.pcm()
          if pcm.length() != channels {
            return Err("Vorbis decoder returned an unexpected channel layout")
          }
          let frames = if pcm.length() == 0 { 0 } else { pcm[0].length() }
          let ints : Array[Int32] = []
          let mut f = 0
          while f < frames {
            let mut c = 0
            while c < channels {
              let v = if f < pcm[c].length() {
                pcm[c][f].to_double()
              } else {
                0.0
              }
              ints.push(quantize(v, bits))
              c = c + 1
            }
            f = f + 1
          }
          encode_wav_bytes(channels, rate, bits, ints)
        }
      }
  }
}

///|
/// Floating sample in [-1, 1] -> signed integer PCM. The same 32767 / 8388607
/// scaling as the legacy pipeline is used (truncate toward zero, clamp).
fn quantize(s : Double, bits : Int32) -> Int32 {
  if bits == 24 {
    let v = (s * 8388607.0).to_int()
    if v > 8388607 {
      8388607
    } else if v < -8388608 {
      -8388608
    } else {
      v
    }
  } else {
    let v = (s * 32767.0).to_int()
    if v > 32767 {
      32767
    } else if v < -32768 {
      -32768
    } else {
      v
    }
  }
}

///|
fn encode_wav_bytes(
  channels : Int32,
  sample_rate : Int32,
  bits : Int32,
  samples : Array[Int32],
) -> Result[Bytes, String] {
  let spec : @wav.WavSpec = {
    channels,
    sample_rate,
    bits_per_sample: bits,
    sample_format: @wav.SampleFormat::Int,
  }
  match @wav.WavFile::from_int_samples(spec, samples) {
    Err(e) => Err("WAV encoding failed: " + e.describe())
    Ok(file) =>
      match file.to_bytes() {
        Ok(b) => Ok(b)
        Err(e) => Err("WAV serialization failed: " + e.describe())
      }
  }
}

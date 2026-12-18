// Codec metadata dispatch: identify the audio codec from the first packet of
// an Ogg logical stream and expose common fields for `info`.

///|
pub(all) enum AudioHeader {
  Opus(OpusHead)
  Vorbis(VorbisId)
}

///|
/// Inspect a stream's first packet. Returns:
///   Ok(Some(header)) if it is a recognized OpusHead / Vorbis ID header,
///   Ok(None)         if it is neither (not an audio stream we know),
///   Err(...)         if the magic matched but the header is malformed.
pub fn parse_audio_header(
  packet : BytesView,
) -> Result[AudioHeader?, CodecError] {
  if tag_at(packet, 0, "OpusHead") {
    match parse_opus_head(packet) {
      Ok(h) => Ok(Some(Opus(h)))
      Err(e) => Err(e)
    }
  } else if is_vorbis_id(packet) {
    match parse_vorbis_id(packet) {
      Ok(h) => Ok(Some(Vorbis(h)))
      Err(e) => Err(e)
    }
  } else {
    Ok(None)
  }
}

///|
/// Human-readable codec name: "Opus" or "Vorbis".
pub fn AudioHeader::codec_name(self : AudioHeader) -> String {
  match self {
    Opus(_) => "Opus"
    Vorbis(_) => "Vorbis"
  }
}

///|
/// Channel count from the identification header.
pub fn AudioHeader::channels(self : AudioHeader) -> Int32 {
  match self {
    Opus(h) => h.channels
    Vorbis(h) => h.channels
  }
}

///|
/// Playback sample rate: always 48000 for Opus (RFC 7845); the header field
/// for Vorbis is the actual sample rate.
pub fn AudioHeader::sample_rate(self : AudioHeader) -> UInt32 {
  match self {
    Opus(_) => 48000U
    Vorbis(h) => h.sample_rate
  }
}

///|
/// Codec-defined pre-skip in 48 kHz PCM samples (0 for Vorbis).
pub fn AudioHeader::pre_skip(self : AudioHeader) -> Int32 {
  match self {
    Opus(h) => h.pre_skip
    Vorbis(_) => 0
  }
}

///|
/// Whether the header was Opus.
pub fn AudioHeader::is_opus(self : AudioHeader) -> Bool {
  match self {
    Opus(_) => true
    Vorbis(_) => false
  }
}

// OpusHead parsing (RFC 7845 section 5.1).
//
// Layout (all multi-byte fields little-endian):
//   0..8   magic "OpusHead"
//   8      version (u8; 1 for RFC 7845; values > 15 MUST be rejected)
//   9      channel count (u8; non-zero)
//   10..12 pre-skip (u16)
//   12..16 input sample rate (u32; informational)
//   16..18 output gain (i16, Q7.8 dB)
//   18     channel mapping family (u8)
//   if family == 0: no further fields on the wire; channels must be 1 or 2
//                   (the implicit mapping [0] / [0,1] is materialized in the
//                   returned `channel_mapping`)
//   else: 19 stream count (u8), 20 coupled count (u8),
//         21..21+channels channel mapping bytes
//
// Channel mapping validation (RFC 7845 §5.1.1): family 0 allows only 1 or 2
// channels; family 1 allows 1..8 channels; every non-zero family needs a
// non-zero stream count, coupled_count <= stream_count,
// stream_count + coupled_count <= 255, and each mapping byte either below
// stream_count + coupled_count or the special value 255 (pure silence).
// Trailing bytes after the defined fields are tolerated as permitted
// additional data of a compatible future minor version (RFC 7845 §5.1).
//
// No decoding is performed; this is pure header metadata.

///|
pub(all) struct OpusHead {
  version : Int32
  channels : Int32
  pre_skip : Int32
  /// Input sample rate recorded by the encoder (informational; Opus output is
  /// always 48 kHz).
  input_sample_rate : UInt32
  /// Q7.8 dB output gain (signed).
  output_gain : Int32
  mapping_family : Int32
  stream_count : Int32
  coupled_count : Int32
  /// Materialized channel mapping (one value per channel). For mapping family
  /// 0 this is the implicit identity mapping `[0]` (mono) or `[0, 1]`
  /// (stereo), per RFC 7845 §5.1.1.1; for other families it holds the
  /// mapping table bytes from the header. 255 means a silent channel.
  channel_mapping : Array[Int32]
}

///|
/// Parse an `OpusHead` packet.
pub fn parse_opus_head(packet : BytesView) -> Result[OpusHead, CodecError] {
  let n = packet.length()
  if n < 8 || !tag_at(packet, 0, "OpusHead") {
    return Err(BadMagic("OpusHead"))
  }
  if n < 19 {
    return Err(TooShort("OpusHead"))
  }
  let version = packet[8].to_int()
  if version < 1 || version > 15 {
    return Err(UnsupportedVersion("OpusHead", version))
  }
  let channels = packet[9].to_int()
  if channels == 0 {
    return Err(InvalidData("OpusHead: channel count is zero"))
  }
  let pre_skip = read_u16_le(packet, 10)
  let input_sample_rate = read_u32_le_unsigned(packet, 12)
  let output_gain = read_i16_le(packet, 16)
  let mapping_family = packet[18].to_int()
  if mapping_family == 0 {
    if channels > 2 {
      return Err(
        InvalidData(
          "OpusHead: mapping family 0 allows only 1 or 2 channels, got " +
          channels.to_string(),
        ),
      )
    }
    let mapping : Array[Int32] = []
    let mut c = 0
    while c < channels {
      mapping.push(c)
      c = c + 1
    }
    return Ok({
      version,
      channels,
      pre_skip,
      input_sample_rate,
      output_gain,
      mapping_family,
      stream_count: 1,
      coupled_count: channels - 1,
      channel_mapping: mapping,
    })
  }
  // Mapping family != 0: stream count, coupled count, mapping table.
  if mapping_family == 1 && channels > 8 {
    return Err(
      InvalidData(
        "OpusHead: mapping family 1 allows at most 8 channels, got " +
        channels.to_string(),
      ),
    )
  }
  if n < 21 + channels {
    return Err(TooShort("OpusHead channel mapping table"))
  }
  let stream_count = packet[19].to_int()
  let coupled_count = packet[20].to_int()
  if stream_count == 0 {
    return Err(InvalidData("OpusHead: stream count is zero"))
  }
  if coupled_count > stream_count {
    return Err(
      InvalidData(
        "OpusHead: coupled count " +
        coupled_count.to_string() +
        " exceeds stream count " +
        stream_count.to_string(),
      ),
    )
  }
  if stream_count + coupled_count > 255 {
    return Err(
      InvalidData(
        "OpusHead: stream count + coupled count " +
        (stream_count + coupled_count).to_string() +
        " exceeds 255",
      ),
    )
  }
  let mapping : Array[Int32] = []
  let mut i = 0
  while i < channels {
    let m = packet[21 + i].to_int()
    if m != 255 && m >= stream_count + coupled_count {
      return Err(
        InvalidData(
          "OpusHead: channel mapping value " +
          m.to_string() +
          " out of range for stream_count=" +
          stream_count.to_string() +
          ", coupled_count=" +
          coupled_count.to_string(),
        ),
      )
    }
    mapping.push(m)
    i = i + 1
  }
  Ok({
    version,
    channels,
    pre_skip,
    input_sample_rate,
    output_gain,
    mapping_family,
    stream_count,
    coupled_count,
    channel_mapping: mapping,
  })
}

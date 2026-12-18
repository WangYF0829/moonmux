// Vorbis identification header parsing (Vorbis I specification, section 4.2.2).
//
// Layout (little-endian):
//   0      packet type 0x01
//   1..7   "vorbis"
//   7..11  version (u32; must be 0)
//   11     channel count (u8; non-zero)
//   12..16 sample rate (u32; non-zero)
//   16..20 bitrate maximum (s32)
//   20..24 bitrate nominal (s32)
//   24..28 bitrate minimum (s32)
//   28     blocksize byte: low nibble = log2(blocksize_0),
//          high nibble = log2(blocksize_1)
//   29     framing flag (bit 0 must be set)
//
// Only metadata is parsed; no audio decoding or setup parsing is done.

///|
pub(all) struct VorbisId {
  channels : Int32
  sample_rate : UInt32
  bitrate_maximum : Int32
  bitrate_nominal : Int32
  bitrate_minimum : Int32
  /// Short block size in samples (power of two, 64..8192).
  blocksize_0 : Int32
  /// Long block size in samples (power of two, 64..8192, >= blocksize_0).
  blocksize_1 : Int32
}

///|
/// True if `packet` looks like a Vorbis identification header.
pub fn is_vorbis_id(packet : BytesView) -> Bool {
  packet.length() >= 7 && packet[0].to_int() == 1 && tag_at(packet, 1, "vorbis")
}

///|
/// Parse a Vorbis identification header.
pub fn parse_vorbis_id(packet : BytesView) -> Result[VorbisId, CodecError] {
  if !is_vorbis_id(packet) {
    return Err(BadMagic("Vorbis identification header"))
  }
  if packet.length() < 30 {
    return Err(TooShort("Vorbis identification header"))
  }
  if packet.length() != 30 {
    return Err(
      InvalidData(
        "Vorbis identification header must be 30 bytes, got " +
        packet.length().to_string(),
      ),
    )
  }
  let version = read_u32_le(packet, 7)
  if version != 0 {
    return Err(UnsupportedVersion("Vorbis identification header", version))
  }
  let channels = packet[11].to_int()
  if channels == 0 {
    return Err(
      InvalidData("Vorbis identification header: channel count is zero"),
    )
  }
  let sample_rate = read_u32_le_unsigned(packet, 12)
  if sample_rate == 0U {
    return Err(InvalidData("Vorbis identification header: sample rate is zero"))
  }
  let bitrate_maximum = read_u32_le(packet, 16)
  let bitrate_nominal = read_u32_le(packet, 20)
  let bitrate_minimum = read_u32_le(packet, 24)
  let bs = packet[28].to_int()
  let blocksize_0 = 1 << (bs & 0x0F)
  let blocksize_1 = 1 << ((bs >> 4) & 0x0F)
  if blocksize_0 < 64 ||
    blocksize_0 > 8192 ||
    blocksize_1 < 64 ||
    blocksize_1 > 8192 {
    return Err(
      InvalidData(
        "Vorbis identification header: block sizes out of range (" +
        blocksize_0.to_string() +
        ", " +
        blocksize_1.to_string() +
        ")",
      ),
    )
  }
  if blocksize_0 > blocksize_1 {
    return Err(
      InvalidData(
        "Vorbis identification header: blocksize_0 > blocksize_1 (" +
        blocksize_0.to_string() +
        " > " +
        blocksize_1.to_string() +
        ")",
      ),
    )
  }
  if (packet[29].to_int() & 1) != 1 {
    return Err(
      InvalidData("Vorbis identification header: framing bit is not set"),
    )
  }
  Ok({
    channels,
    sample_rate,
    bitrate_maximum,
    bitrate_nominal,
    bitrate_minimum,
    blocksize_0,
    blocksize_1,
  })
}

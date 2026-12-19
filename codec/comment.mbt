// OpusTags / VorbisComment metadata parsing and serialization.
//
// Implemented from RFC 7845 section 5.2 (OpusTags) and the Vorbis I
// specification section 5.2 (comment header). No decoding is involved.
//
// Layout (both):
//   magic (OpusTags: "OpusTags" 8 bytes; Vorbis: 0x03 + "vorbis" 7 bytes)
//   vendor_length : u32 LE
//   vendor        : UTF-8 bytes
//   comment_count : u32 LE
//   repeat comment_count times:
//     length : u32 LE
//     string : UTF-8 "KEY=VALUE"
//   (Vorbis only) framing bit byte with bit 0 set.
//
// After an OpusTags comment list, RFC 7845 §5.2 allows zero padding or other
// unspecified binary data. If the least-significant bit of the first such
// byte is 1, editors SHOULD preserve it; if it is 0, it MAY be treated as
// padding and truncated or discarded. `CommentList.trailing` keeps this tail
// verbatim (including zero padding) so that parse -> encode and the `tag`
// rewrite preserve it byte-for-byte. Vorbis comment headers have no trailing
// data: their framing bit is followed by the end of the packet.
//
// This layer is intentionally strict about structural lengths and UTF-8; it
// does not validate the key/value semantics on read (only on write).

///|
/// A decoded comment header: vendor string plus "KEY=VALUE" user comments.
/// For OpusTags, `trailing` holds the opaque bytes after the comment list
/// (RFC 7845 §5.2: zero padding or unspecified data); it is empty for Vorbis
/// comment headers and is re-emitted verbatim by `encode_opus_tags`.
pub(all) struct CommentList {
  vendor : String
  comments : Array[String]
  trailing : Bytes
}

///|
fn decode_utf8_copy(
  data : BytesView,
  start : Int32,
  end : Int32,
  what : String,
) -> Result[String, CodecError] {
  let bytes = slice_bytes_copy(data, start, end)
  let s = @utf8.decode(bytes.exact_view()) catch {
    _ => return Err(InvalidUtf8(what))
  }
  Ok(s)
}

///|
/// Parse the common comment block beginning at `start`. Returns the list and
/// the offset just past the block (including the framing byte if requested).
fn parse_comment_block(
  data : BytesView,
  start : Int32,
  has_framing : Bool,
  what : String,
) -> Result[(CommentList, Int32), CodecError] {
  let n = data.length()
  let mut pos = start
  if n - pos < 4 {
    return Err(TooShort(what))
  }
  let vendor_len = read_u32_le(data, pos)
  pos = pos + 4
  if vendor_len < 0 || vendor_len > n - pos {
    return Err(InvalidData(what + ": vendor length out of range"))
  }
  let vendor = match
    decode_utf8_copy(data, pos, pos + vendor_len, "vendor string") {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  pos = pos + vendor_len
  if n - pos < 4 {
    return Err(TooShort(what))
  }
  let count = read_u32_le(data, pos)
  pos = pos + 4
  // Each comment needs at least a 4-byte length prefix; reject absurd counts
  // before allocating.
  if count < 0 || count > (n - pos) / 4 {
    return Err(InvalidData(what + ": comment count out of range"))
  }
  let comments : Array[String] = []
  let mut i = 0
  while i < count {
    if n - pos < 4 {
      return Err(TooShort(what))
    }
    let len = read_u32_le(data, pos)
    pos = pos + 4
    if len < 0 || len > n - pos {
      return Err(InvalidData(what + ": comment length out of range"))
    }
    let s = match decode_utf8_copy(data, pos, pos + len, "comment") {
      Ok(s) => s
      Err(e) => return Err(e)
    }
    comments.push(s)
    pos = pos + len
    i = i + 1
  }
  if has_framing {
    if n - pos < 1 {
      return Err(TooShort(what))
    }
    if (data[pos].to_int() & 1) != 1 {
      return Err(InvalidData(what + ": framing bit is not set"))
    }
    pos = pos + 1
  }
  Ok(({ vendor, comments, trailing: b"", }, pos))
}

///|
/// Parse an OpusTags packet (`OpusTags` header + comment list).
///
/// Any bytes following the comment list are accepted as `trailing` (RFC 7845
/// §5.2 permits zero padding or other binary data there); they are kept so
/// that rewriting the tags can preserve them.
pub fn parse_opus_tags(packet : BytesView) -> Result[CommentList, CodecError] {
  if !tag_at(packet, 0, "OpusTags") {
    return Err(BadMagic("OpusTags"))
  }
  match parse_comment_block(packet, 8, false, "OpusTags") {
    Ok((list, end)) => {
      let trailing = slice_bytes_copy(packet, end, packet.length())
      Ok({ vendor: list.vendor, comments: list.comments, trailing, })
    }
    Err(e) => Err(e)
  }
}

///|
/// Parse a Vorbis comment header (0x03 + "vorbis" + comment list + framing).
pub fn parse_vorbis_comment(
  packet : BytesView,
) -> Result[CommentList, CodecError] {
  if packet.length() < 7 ||
    packet[0].to_int() != 3 ||
    !tag_at(packet, 1, "vorbis") {
    return Err(BadMagic("Vorbis comment"))
  }
  match parse_comment_block(packet, 7, true, "Vorbis comment") {
    Ok((list, end)) => {
      if end != packet.length() {
        return Err(InvalidData("trailing bytes after Vorbis comment list"))
      }
      Ok(list)
    }
    Err(e) => Err(e)
  }
}

///|
/// Validate that a user comment is `KEY=VALUE` with a legal Vorbis key:
/// non-empty ASCII 0x20..0x7D, excluding '='. The value may be any UTF-8.
fn validate_user_comment(comment : String) -> Bool {
  let bytes = @utf8.encode(comment)
  let mut eq = -1
  let mut i = 0
  while i < bytes.length() {
    if bytes[i].to_int() == 0x3D {
      eq = i
      break
    }
    let c = bytes[i].to_int()
    if c < 0x20 || c > 0x7D {
      return false
    }
    i = i + 1
  }
  eq > 0
}

///|
fn write_comment_block(
  buf : Buffer,
  list : CommentList,
  what : String,
) -> Result[Unit, CodecError] {
  let vendor_bytes = @utf8.encode(list.vendor)
  buf.write_uint_le(vendor_bytes.length().reinterpret_as_uint())
  buf.write_bytesview(vendor_bytes.exact_view())
  let mut i = 0
  while i < list.comments.length() {
    if !validate_user_comment(list.comments[i]) {
      return Err(
        InvalidData(
          what + ": invalid user comment (must be KEY=VALUE with a legal key)",
        ),
      )
    }
    i = i + 1
  }
  buf.write_uint_le(list.comments.length().reinterpret_as_uint())
  let mut j = 0
  while j < list.comments.length() {
    let b = @utf8.encode(list.comments[j])
    buf.write_uint_le(b.length().reinterpret_as_uint())
    buf.write_bytesview(b.exact_view())
    j = j + 1
  }
  Ok(())
}

///|
/// Serialize an OpusTags packet: header, vendor, comments, then
/// `list.trailing` verbatim (RFC 7845 §5.2 padding / unspecified tail).
pub fn encode_opus_tags(list : CommentList) -> Result[Bytes, CodecError] {
  let buf = Buffer()
  let magic = @utf8.encode("OpusTags")
  buf.write_bytesview(magic.exact_view())
  match write_comment_block(buf, list, "OpusTags") {
    Ok(_) => {
      buf.write_bytesview(list.trailing.exact_view())
      Ok(buf.to_bytes())
    }
    Err(e) => Err(e)
  }
}

///|
/// Serialize a Vorbis comment header (with the framing byte). Vorbis comment
/// headers cannot carry trailing data; a non-empty `list.trailing` is rejected.
pub fn encode_vorbis_comment(list : CommentList) -> Result[Bytes, CodecError] {
  if list.trailing.length() != 0 {
    return Err(InvalidData("Vorbis comment header cannot carry trailing data"))
  }
  let buf = Buffer()
  buf.write_byte((3 : Byte))
  let magic = @utf8.encode("vorbis")
  buf.write_bytesview(magic.exact_view())
  match write_comment_block(buf, list, "Vorbis comment") {
    Ok(_) => {
      buf.write_byte((1 : Byte))
      Ok(buf.to_bytes())
    }
    Err(e) => Err(e)
  }
}

// mp4/box.mbt — minimal ISOBMFF box writing/reading helpers (big-endian).
// Pure MoonBit, no third-party dependency; layout per ISO/IEC 14496-12.

///|
fn push_u8(buf : Buffer, v : Int32) -> Unit {
  buf.write_byte(v.to_byte())
}

///|
fn push_u16be(buf : Buffer, v : Int32) -> Unit {
  push_u8(buf, (v >> 8) & 0xFF)
  push_u8(buf, v & 0xFF)
}

///|
fn push_u32be(buf : Buffer, v : Int32) -> Unit {
  push_u8(buf, (v >> 24) & 0xFF)
  push_u8(buf, (v >> 16) & 0xFF)
  push_u8(buf, (v >> 8) & 0xFF)
  push_u8(buf, v & 0xFF)
}

///|
fn push_fourcc(buf : Buffer, tag : String) -> Unit {
  buf.write_bytesview(@utf8.encode(tag).exact_view())
}

///|
fn concat_bytes(parts : Array[Bytes]) -> Bytes {
  let mut n = 0
  for p in parts {
    n = n + p.length()
  }
  let buf = Buffer(capacity=n)
  for p in parts {
    buf.write_bytesview(p.exact_view())
  }
  buf.to_bytes()
}

///|
fn box(tag : String, payload : Bytes) -> Bytes {
  let buf = Buffer(capacity=8 + payload.length())
  push_u32be(buf, 8 + payload.length())
  push_fourcc(buf, tag)
  buf.write_bytesview(payload.exact_view())
  buf.to_bytes()
}

///|
fn full_box(
  tag : String,
  version : Int32,
  flags : Int32,
  payload : Bytes,
) -> Bytes {
  let head = Buffer(capacity=4)
  push_u8(head, version)
  push_u8(head, (flags >> 16) & 0xFF)
  push_u8(head, (flags >> 8) & 0xFF)
  push_u8(head, flags & 0xFF)
  box(tag, concat_bytes([head.to_bytes(), payload]))
}

///|
fn be16_at(data : Bytes, off : Int32) -> Int32 {
  (data[off].to_int() << 8) | data[off + 1].to_int()
}

///|
fn be32_at(data : Bytes, off : Int32) -> Int32 {
  (data[off].to_int() << 24) |
  (data[off + 1].to_int() << 16) |
  (data[off + 2].to_int() << 8) |
  data[off + 3].to_int()
}

///|
fn be64_at(data : Bytes, off : Int32) -> Int64 {
  let hi = be32_at(data, off).to_int64()
  let lo = be32_at(data, off + 4).to_int64()
  (hi << 32) | (lo & 0xFFFFFFFFL)
}

///|
fn fourcc_at(data : Bytes, off : Int32) -> String {
  @utf8.decode(data.exact_view(start=off, end=off + 4)) catch {
    _ => ""
  }
}

///|
/// A top-level / child box header: tag, body start, box end. The size field
/// is validated against `limit` in Int64 before any conversion, so a size
/// that would wrap an Int32 past the container end is rejected instead of
/// yielding a negative or out-of-range end. A size of 1 reads the 64-bit
/// largesize, and a size of 0 means "to end of container".
/// Returns `(tag, body_start, end)`.
priv struct BoxSpan {
  tag : String
  body : Int32
  end : Int32
}

///|
fn read_box_span(
  data : Bytes,
  off : Int32,
  limit : Int32,
) -> Result[BoxSpan, String] {
  if off < 0 || limit < off || limit > data.length() {
    return Err("box header offset out of bounds")
  }
  let off64 = off.to_int64()
  let limit64 = limit.to_int64()
  if limit64 - off64 < 8L {
    return Err("truncated box header")
  }
  let raw_size = be32_at(data, off)
  let tag = fourcc_at(data, off + 4)
  // Box sizes are unsigned 32-bit on the wire; widen before comparing.
  let mut size = raw_size.to_int64() & 0xFFFFFFFFL
  let mut body = off64 + 8L
  if raw_size == 1 {
    if limit64 - off64 < 16L {
      return Err("truncated 64-bit box size")
    }
    let big = be64_at(data, off + 8)
    if big < 16L {
      return Err("box size out of range: " + tag)
    }
    size = big
    body = off64 + 16L
  } else if raw_size == 0 {
    size = limit64 - off64
  } else if size < 8L {
    return Err("box size out of range: " + tag)
  }
  // `size` is non-negative here, so `size > limit - off` cannot overflow and
  // also bounds the end offset by the container (which is <= data.length()).
  if size < body - off64 || size > limit64 - off64 {
    return Err("box '" + tag + "' exceeds its container")
  }
  Ok({ tag, body: body.to_int(), end: (off64 + size).to_int(), })
}

///|
/// Collect direct children of `[start, end)` and invoke `f` on each valid
/// child box; malformed/truncated child headers abort with an error.
fn walk_boxes(
  data : Bytes,
  start : Int32,
  end : Int32,
  f : (BoxSpan) -> Result[Unit, String],
) -> Result[Unit, String] {
  let mut off = start
  while off < end {
    let span = match read_box_span(data, off, end) {
      Ok(s) => s
      Err(e) => return Err(e)
    }
    match f(span) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    // read_box_span guarantees a box is at least 8 bytes and ends at or
    // before `end`, so `off` strictly increases and the loop terminates.
    off = span.end
  }
  Ok(())
}

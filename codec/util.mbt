// Small little-endian readers shared inside the codec package.

///|
fn read_u16_le(data : BytesView, offset : Int32) -> Int32 {
  data[offset].to_int() | (data[offset + 1].to_int() << 8)
}

///|
fn read_u32_le(data : BytesView, offset : Int32) -> Int32 {
  let b0 = data[offset].to_int().reinterpret_as_uint()
  let b1 = data[offset + 1].to_int().reinterpret_as_uint()
  let b2 = data[offset + 2].to_int().reinterpret_as_uint()
  let b3 = data[offset + 3].to_int().reinterpret_as_uint()
  (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)).reinterpret_as_int()
}

///|
fn read_i16_le(data : BytesView, offset : Int32) -> Int32 {
  let u = read_u16_le(data, offset)
  if u >= 0x8000 {
    u - 0x10000
  } else {
    u
  }
}

///|
fn read_u32_le_unsigned(data : BytesView, offset : Int32) -> UInt32 {
  let b0 = data[offset].to_int().reinterpret_as_uint()
  let b1 = data[offset + 1].to_int().reinterpret_as_uint()
  let b2 = data[offset + 2].to_int().reinterpret_as_uint()
  let b3 = data[offset + 3].to_int().reinterpret_as_uint()
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
fn tag_at(data : BytesView, offset : Int32, tag : String) -> Bool {
  let t = @utf8.encode(tag)
  let n = t.length()
  if offset < 0 || data.length() - offset < n {
    return false
  }
  let mut i = 0
  while i < n {
    if data[offset + i] != t[i] {
      return false
    }
    i = i + 1
  }
  true
}

///|
fn slice_bytes_copy(bytes : BytesView, start : Int32, end : Int32) -> Bytes {
  let buf = Buffer(capacity=end - start)
  let mut i = start
  while i < end {
    buf.write_byte(bytes[i])
    i = i + 1
  }
  buf.to_bytes()
}

// Tests for the Ogg CRC-32. Vectors come from RustAudio/ogg `src/crc.rs`
// (BSD-3-Clause, see reference/ogg-src/LICENSE).

///|
test "crc32: reference vector b\"==!\"" {
  assert_eq(crc32(b"==!".exact_view()), 0x9F858776U)
  assert_eq(crc32_bitwise(b"==!".exact_view()), 0x9F858776U)
}

///|
test "crc32: reference 58-byte page vector with zeroed CRC field" {
  let page : Array[Byte] = [
    0x4f, 0x67, 0x67, 0x53, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x74, 0xa3, 0x90, 0x5b, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x01, 0x1e, 0x01, 0x76, 0x6f, 0x72, 0x62, 0x69, 0x73, 0x00, 0x00, 0x00, 0x00,
    0x02, 0x44, 0xac, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0xb5, 0x01, 0x00,
    0x00, 0x00, 0x00, 0x00, 0xb8, 0x01,
  ]
  let buf = Buffer()
  let mut i = 0
  while i < page.length() {
    buf.write_byte(page[i])
    i = i + 1
  }
  let bytes = buf.to_bytes()
  assert_eq(crc32(bytes.exact_view()), 0x3D4E946DU)
  assert_eq(crc32_bitwise(bytes.exact_view()), 0x3D4E946DU)
  // First 27 bytes (header only, checksum field already zero).
  assert_eq(crc32(bytes.exact_view(start=0, end=27)), 0x7B374DB8U)
}

///|
test "crc32: table and bitwise agree on deterministic pseudo-random data" {
  let buf = Buffer()
  let mut i = 0
  while i < 4096 {
    let v = (i * 37 + 11) & 0xFF
    buf.write_byte(v.to_byte())
    i = i + 1
  }
  let data = buf.to_bytes()
  let table = crc32(data.exact_view())
  let bits = crc32_bitwise(data.exact_view())
  assert_eq(table, bits)
  // Incremental update must equal one-shot.
  let first = crc32_update(0U, data.exact_view(start=0, end=1234))
  let second = crc32_update(
    first,
    data.exact_view(start=1234, end=data.length()),
  )
  assert_eq(second, table)
}

///|
test "crc32: page range with zeroed checksum field matches zeroed copy" {
  let buf = Buffer()
  let mut i = 0
  while i < 80 {
    buf.write_byte(((i * 13 + 7) & 0xFF).to_byte())
    i = i + 1
  }
  let raw = buf.to_bytes()
  let zeroed = Buffer()
  let mut j = 0
  while j < raw.length() {
    let b = if j >= 22 && j < 26 { (0 : Byte) } else { raw[j] }
    zeroed.write_byte(b)
    j = j + 1
  }
  let expected = crc32(zeroed.to_bytes().exact_view())
  assert_eq(crc32_page_range(raw.exact_view(), 0, raw.length()), expected)
}

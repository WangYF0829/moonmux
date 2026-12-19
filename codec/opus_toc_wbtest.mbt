// Tests for RFC 6716 Opus packet validation and TOC duration parsing.

///|
fn toc_samples(bytes : Array[Byte]) -> Result[Int32, String] {
  let b = Buffer()
  for x in bytes {
    b.write_byte(x)
  }
  opus_packet_samples(b.to_bytes().exact_view())
}

///|
/// Build a packet from `prefix` followed by `repeat` copies of `fill`.
fn toc_packet_with_fill(
  prefix : Array[Byte],
  fill : Byte,
  repeat : Int32,
) -> Result[Int32, String] {
  let b = Buffer()
  for x in prefix {
    b.write_byte(x)
  }
  let mut i = 0
  while i < repeat {
    b.write_byte(fill)
    i = i + 1
  }
  opus_packet_samples(b.to_bytes().exact_view())
}

///|
fn expect_toc_err(result : Result[Int32, String], needle : String) -> Unit {
  match result {
    Err(e) =>
      if !e.contains(needle) {
        abort("expected error containing '" + needle + "', got: " + e)
      }
    Ok(v) =>
      abort(
        "expected error containing '" +
        needle +
        "', got Ok(" +
        v.to_string() +
        ")",
      )
  }
}

///|
test "opus packet: every configuration's one-frame duration matches RFC 6716 table 2" {
  // (config, frame samples at 48 kHz)
  let expected : Array[(Int32, Int32)] = [
    (0, 480),
    (1, 960),
    (2, 1920),
    (3, 2880),
    (4, 480),
    (5, 960),
    (6, 1920),
    (7, 2880),
    (8, 480),
    (9, 960),
    (10, 1920),
    (11, 2880),
    (12, 480),
    (13, 960),
    (14, 480),
    (15, 960),
    (16, 120),
    (17, 240),
    (18, 480),
    (19, 960),
    (20, 120),
    (21, 240),
    (22, 480),
    (23, 960),
    (24, 120),
    (25, 240),
    (26, 480),
    (27, 960),
    (28, 120),
    (29, 240),
    (30, 480),
    (31, 960),
  ]
  let mut i = 0
  while i < expected.length() {
    let (config, samples) = expected[i]
    let toc = config << 3
    // A one-byte code 0 packet is a single zero-length (DTX) frame, which is
    // structurally valid and lasts one TOC frame duration.
    match toc_samples([toc.to_byte()]) {
      Ok(got) => assert_eq(got, samples)
      Err(e) => abort("config " + config.to_string() + ": " + e)
    }
    i = i + 1
  }
}

///|
test "opus packet: code 1 and code 2 are two frames with RFC length rules" {
  // Code 1: N=1 -> two zero-length frames.
  assert_eq(toc_samples([((31 << 3) | 1).to_byte()]), Ok(1920))
  // SILK WB 60 ms (config 11) code 1 -> 2 x 2880 = 5760 (exactly 120 ms).
  assert_eq(toc_samples([((11 << 3) | 1).to_byte()]), Ok(5760))
  // Code 2 needs a complete first frame length byte: one byte is [R4].
  expect_toc_err(toc_samples([((31 << 3) | 2).to_byte()]), "[R4]")
  // First frame length 0, second frame takes the one remaining byte.
  assert_eq(
    toc_samples([((31 << 3) | 2).to_byte(), (0 : Byte), (0xAA : Byte)]),
    Ok(1920),
  )
  // First frame length 5 cannot fit in a 2-byte packet.
  expect_toc_err(toc_samples([((31 << 3) | 2).to_byte(), (5 : Byte)]), "[R4]")
  // A 252..255 first length byte requires a second length byte.
  expect_toc_err(
    toc_samples([((31 << 3) | 2).to_byte(), (0xFC : Byte)]),
    "[R4]",
  )
  // Explicit first length 252 + a 252-byte first frame, second frame empty.
  let len252 : Array[Byte] = [
    ((31 << 3) | 2).to_byte(),
    (0xFC : Byte),
    (0 : Byte),
  ]
  let mut k = 0
  while k < 252 {
    len252.push((0x11 : Byte))
    k = k + 1
  }
  assert_eq(toc_samples(len252), Ok(1920))
}

///|
test "opus packet: code 3 legal 60 ms packets (M=3), padding and VBR layouts" {
  // CBR, M=3, no frame data.
  assert_eq(toc_samples([0xfb, 0x03]), Ok(2880))
  // M=1 and M=2 code 3 packets.
  assert_eq(toc_samples([0xfb, 0x01]), Ok(960))
  assert_eq(toc_samples([0xfb, 0x02]), Ok(1920))
  // CBR with one payload byte per frame: 3 bytes total -> 3 equal frames.
  assert_eq(toc_samples([0xfb, 0x03, 1, 2, 3]), Ok(2880))
  // Padding bit with a zero padding-length byte: P = 1 <= N - 2 = 1.
  assert_eq(toc_samples([0xfb, 0x43, 0x00]), Ok(2880))
  // One padding byte: padding-length byte = 1 (P = 2 = N - 2, R = 0).
  assert_eq(toc_samples([0xfb, 0x43, 0x01, 0x00]), Ok(2880))
  // Padding on M=1 with one frame data byte after the padding header.
  assert_eq(toc_samples([0xfb, 0x41, 0x00, 0xAA]), Ok(960))
  // Two-byte padding length: 0xFF 0x00 encodes 254 padding bytes;
  // P = 2 + 254 = 256 = N - 2 for N = 258, R = 0.
  assert_eq(
    toc_packet_with_fill([0xfb, 0x43, 0xFF, 0x00], (0 : Byte), 254),
    Ok(2880),
  )
  // VBR M=3: two explicit zero lengths, implicit last frame zero.
  assert_eq(toc_samples([0xfb, 0x83, 0x00, 0x00]), Ok(2880))
  // VBR with frame lengths [1, 0, 0]: sum 1, data byte consumed by frame 0.
  assert_eq(toc_samples([0xfb, 0x83, 0x01, 0x00, 0xAA]), Ok(2880))
  // VBR + padding: padding length 0, two explicit lengths 0/0.
  assert_eq(toc_samples([0xfb, 0xC3, 0x00, 0x00, 0x00]), Ok(2880))
  // Hybrid fullband 20 ms (config 15, TOC 0x7b) x 3 frames = 60 ms.
  assert_eq(toc_samples([0x7b, 0x03]), Ok(2880))
  assert_eq(toc_samples([0x7b, 0x43, 0x00]), Ok(2880))
  assert_eq(toc_samples([0x7b, 0x83, 0x00, 0x00]), Ok(2880))
}

///|
test "opus packet: code 3 frame-count byte uses v/p/M bits and enforces 120 ms" {
  // config 0 = SILK NB 10 ms (480 samples). M=12 -> 5760 (120 ms, allowed).
  assert_eq(toc_samples([0x03, 12]), Ok(5760))
  // M=13 -> 6240 > 5760 -> rejected.
  expect_toc_err(toc_samples([0x03, 13]), "120 ms")
  // 48 frames of 2.5 ms (config 16..19 -> 120 samples) = 5760 allowed.
  assert_eq(toc_samples([0x83, 48]), Ok(5760))
  // 49 frames is over the RFC maximum of 48.
  expect_toc_err(toc_samples([0x83, 49]), "48")
  // 20 ms frames: M=6 is exactly 120 ms; M=7 exceeds it.
  assert_eq(toc_samples([0xfb, 0x06]), Ok(5760))
  expect_toc_err(toc_samples([0xfb, 0x07]), "120 ms")
  // 60 ms frames: M=2 is 120 ms; M=3 exceeds it.
  assert_eq(toc_samples([0x5b, 0x02]), Ok(5760))
  expect_toc_err(toc_samples([0x5b, 0x03]), "120 ms")
  // M=0 is invalid, also with padding / VBR bits set (0x40, 0x80).
  expect_toc_err(toc_samples([0xfb, 0x00]), "zero frames")
  expect_toc_err(toc_samples([0xfb, 0x40]), "zero frames")
  expect_toc_err(toc_samples([0xfb, 0x80]), "zero frames")
}

///|
test "opus packet: malformed code 3 padding, CBR and VBR are rejected [R1]-[R7]" {
  // [R1] empty packet.
  expect_toc_err(opus_packet_samples(b"".exact_view()), "empty")
  // Code 3 needs its frame-count byte.
  expect_toc_err(toc_samples([0xfb]), "frame-count byte")
  // The report's 2-byte [fb 43]: padding flag set but no padding-length byte.
  expect_toc_err(toc_samples([0xfb, 0x43]), "missing padding length")
  // Padding length byte 0xFF announces a second length byte that is absent.
  expect_toc_err(toc_samples([0xfb, 0x43, 0xFF]), "second padding length")
  // Padding length 1 in a 3-byte packet: P = 2 > N - 2 = 1.
  expect_toc_err(toc_samples([0xfb, 0x43, 0x01]), "padding exceeds")
  // Two-byte padding header 0xFF 0x00 in a 4-byte packet: P = 256 > 2.
  expect_toc_err(toc_samples([0xfb, 0x43, 0xFF, 0x00]), "padding exceeds")
  // CBR payload 2 bytes cannot be split into M=3 equal frames.
  expect_toc_err(toc_samples([0xfb, 0x03, 0x01, 0x02]), "not a multiple")
  // Padding header consumes one byte; the one remaining payload byte is not
  // a multiple of M=3 (it is not silently treated as padding).
  expect_toc_err(toc_samples([0xfb, 0x43, 0x00, 0xAA]), "not a multiple")
  // VBR M=3 without the M-1 explicit frame lengths.
  expect_toc_err(toc_samples([0xfb, 0x83]), "[R7]")
  expect_toc_err(toc_samples([0xfb, 0x83, 0x00]), "[R7]")
  // VBR explicit lengths 2+2 exceed the zero payload bytes left for them.
  expect_toc_err(toc_samples([0xfb, 0x83, 0x02, 0x02]), "[R7]")
  // [R2] code 2 implicit second frame exceeds 1275 bytes.
  expect_toc_err(toc_packet_with_fill([0xfa, 0x00], (0 : Byte), 1276), "[R2]")
  // [R2] code 0 implicit frame exceeds 1275 bytes.
  expect_toc_err(toc_packet_with_fill([0xF8], (0 : Byte), 1276), "[R2]")
  // [R2] code 3 VBR implicit last frame exceeds 1275 bytes.
  expect_toc_err(
    toc_packet_with_fill([0xfb, 0x83, 0x00, 0x00], (0 : Byte), 1276),
    "[R2]",
  )
  // [R2] CBR M=1 frame exceeds 1275 bytes.
  expect_toc_err(toc_packet_with_fill([0xfb, 0x01], (0 : Byte), 1276), "[R2]")
}

///|
test "opus packet: code 1/code 0 1275-byte boundaries and odd length rule" {
  // Code 1: even total length is rejected [R3].
  expect_toc_err(toc_samples([0xF9, 0x00]), "[R3]")
  // Code 1: N = 2551 -> two 1275-byte frames, allowed.
  assert_eq(toc_packet_with_fill([0xF9], (0x22 : Byte), 2550), Ok(1920))
  // Code 1: N = 2553 -> 1276 bytes per frame, exceeds [R2].
  expect_toc_err(toc_packet_with_fill([0xF9], (0x22 : Byte), 2552), "[R2]")
  // Code 0: 1275 payload bytes allowed, 1276 rejected.
  assert_eq(toc_packet_with_fill([0xF8], (0x33 : Byte), 1275), Ok(960))
  expect_toc_err(toc_packet_with_fill([0xF8], (0x33 : Byte), 1276), "[R2]")
  // Code 2: explicit first length 0 + 1275-byte second frame is allowed.
  assert_eq(toc_packet_with_fill([0xFA, 0x00], (0x44 : Byte), 1275), Ok(1920))
}

///|
test "opus code3 padding-bit helper" {
  assert_eq(opus_code3_padding_bit(b"\xfb\x43".exact_view()), Some(true))
  assert_eq(opus_code3_padding_bit(b"\xfb\x03".exact_view()), Some(false))
  assert_eq(opus_code3_padding_bit(b"\xf8\x03".exact_view()), None)
  // Helper only inspects the bit; full validation of [fb 43] is an error.
  expect_toc_err(toc_samples([0xfb, 0x43]), "missing padding length")
}

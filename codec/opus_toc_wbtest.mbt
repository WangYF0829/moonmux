// Tests for RFC 6716 Opus packet duration parsing.

///|
fn toc_samples(bytes : Array[Byte]) -> Result[Int32, String] {
  let b = Buffer()
  for x in bytes {
    b.write_byte(x)
  }
  opus_packet_samples(b.to_bytes().exact_view())
}

///|
test "opus toc: every configuration's one-frame duration matches RFC 6716 table 2" {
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
    match toc_samples([toc.to_byte()]) {
      Ok(got) => assert_eq(got, samples)
      Err(e) => abort("config " + config.to_string() + ": " + e)
    }
    i = i + 1
  }
}

///|
test "opus toc: code 1 and code 2 are two frames" {
  // config 31 (CELT FB 20 ms) -> 960 each; code 1 = 0xfb | 1? no: code in low 2 bits.
  assert_eq(toc_samples([(31 << 3) | 1]), Ok(1920))
  assert_eq(toc_samples([(31 << 3) | 2]), Ok(1920))
  // SILK WB 60 ms (config 11) code 1 -> 2 x 2880 = 5760 (still <= 120 ms).
  assert_eq(toc_samples([(11 << 3) | 1]), Ok(5760))
}

///|
test "opus toc: legal 60 ms packet packed as 3 x 20 ms (code 3, M=3) is 2880 samples" {
  // The acceptance case: CELT fullband mono, config 31 (TOC 0xfb), VBR=0,
  // padding=0, M=3 -> second byte 0x03. The legacy parser did 0x03 >> 2 == 0
  // and reported "code 3 signals zero frames".
  assert_eq(toc_samples([0xfb, 0x03]), Ok(2880))
  // Same framing with the padding bit set (second byte 0x43) and with
  // VBR=1 / VBR=1+padding (0x83, 0xC3) is still M=3 -> 2880 samples.
  assert_eq(toc_samples([0xfb, 0x43]), Ok(2880))
  assert_eq(toc_samples([0xfb, 0x83]), Ok(2880))
  assert_eq(toc_samples([0xfb, 0xC3]), Ok(2880))
  // Hybrid fullband 20 ms (config 15, TOC 0x7b) x 3 frames = 60 ms as well.
  assert_eq(toc_samples([0x7b, 0x03]), Ok(2880))
  assert_eq(toc_samples([0x7b, 0x43]), Ok(2880))
  assert_eq(toc_samples([0x7b, 0x83]), Ok(2880))
  // M=1 and M=2 must not be misread as zero either.
  assert_eq(toc_samples([0xfb, 0x01]), Ok(960))
  assert_eq(toc_samples([0xfb, 0x02]), Ok(1920))
}

///|
test "opus toc: code 3 frame-count byte uses the low six bits" {
  // config 0 = SILK NB 10 ms (480 samples). M=12 -> 5760 (120 ms, allowed).
  assert_eq(toc_samples([0x03, 12]), Ok(5760))
  // M=13 -> 6240 > 5760 -> rejected.
  match toc_samples([0x03, 13]) {
    Err(e) => assert_true(e.contains("120 ms"))
    _ => abort("M=13 with 10 ms frames must exceed 120 ms")
  }
  // 48 frames of 2.5 ms (config 16..19 -> 120 samples) = 5760 allowed.
  assert_eq(toc_samples([(16 << 3) | 3, 48]), Ok(5760))
  // 49 frames is over the RFC maximum.
  match toc_samples([(16 << 3) | 3, 49]) {
    Err(e) => assert_true(e.contains("48"))
    _ => abort("M=49 must be rejected")
  }
  // M=0 is invalid.
  match toc_samples([0xfb, 0x00]) {
    Err(e) => assert_true(e.contains("zero frames"))
    _ => abort("M=0 must be rejected")
  }
  // With v/p bits set, M=0 is still zero (0x40 has p=1, M=0):
  match toc_samples([0xfb, 0x40]) {
    Err(e) => assert_true(e.contains("zero frames"))
    _ => abort("M=0 with padding bit must be rejected")
  }
}

///|
test "opus toc: malformed inputs return errors, never panic" {
  match opus_packet_samples(b"".exact_view()) {
    Err(_) => ()
    _ => abort("empty packet")
  }
  // code 3 needs a second byte.
  match toc_samples([0xfb]) {
    Err(e) => assert_true(e.contains("frame-count byte"))
    _ => abort("code 3 with 1 byte")
  }
  // A 6-byte SILK packet (config 3 code 0) is fine for duration purposes.
  assert_eq(toc_samples([0x18, 0, 0, 0, 0, 0]), Ok(2880))
  // Padding-bit helper.
  assert_eq(opus_code3_padding_bit(b"\xfb\x43".exact_view()), Some(true))
  assert_eq(opus_code3_padding_bit(b"\xfb\x03".exact_view()), Some(false))
  assert_eq(opus_code3_padding_bit(b"\xf8\x03".exact_view()), None)
}

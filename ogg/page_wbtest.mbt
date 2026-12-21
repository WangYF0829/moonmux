// ---------------------------------------------------------------------------
// RustAudio/ogg 0.9.1 — BSD-3-Clause notice（随包保留；完整文本亦见
// LICENSES/RustAudio-ogg-BSD-3-Clause.txt 与 THIRD_PARTY.md）
// This source file is distributed with moonmux's Ogg layer, which ports or
// exercises RustAudio/ogg 0.9.1. The upstream copyright, conditions and
// disclaimer are retained verbatim below:
//
// NOTE:
// The full list of contributors can be obtained by looking
// at the VCS log (originally, this crate was git versioned,
// there you can do "git shortlog -sn" for this task).
//
// License text
// ------------
// Copyright (c) 2016-2017 est31 <MTest31@outlook.com> and contributors
// Copyright (c) 2002-2015 Xiph.org Foundation
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// - Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// - Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// - Neither the name of the Xiph.org Foundation nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// ``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION
// OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
// ---------------------------------------------------------------------------
// Whitebox tests for Ogg page parse/serialize (M1).

///|
fn test_payload(n : Int32) -> Bytes {
  let buf = Buffer(capacity=n)
  let mut i = 0
  while i < n {
    buf.write_byte(((i * 29 + 3) & 0xFF).to_byte())
    i = i + 1
  }
  buf.to_bytes()
}

///|
test "page: encode/parse roundtrip with multi-segment and zero-length packet" {
  let payload = test_payload(260)
  let page : Page = {
    header_type: FLAG_BOS,
    granule_position: 123456789L,
    serial: 0xDEADBEEFU,
    sequence: 7U,
    checksum: 0U,
    segments: [5, 0, 255],
    payload,
  }
  let bytes = match encode_page(page) {
    Ok(b) => b
    Err(e) => abort("encode failed: " + e.describe())
  }
  assert_eq(bytes.length(), 27 + 3 + 260)
  // Capture + version + flags.
  assert_eq(bytes[0].to_int(), 0x4F)
  assert_eq(bytes[1].to_int(), 0x67)
  assert_eq(bytes[2].to_int(), 0x67)
  assert_eq(bytes[3].to_int(), 0x53)
  assert_eq(bytes[4].to_int(), 0)
  assert_eq(bytes[5].to_int(), 0x02)
  // Checksum field equals CRC with that field zeroed.
  let stored = bytes[22].to_int().reinterpret_as_uint() |
    (bytes[23].to_int().reinterpret_as_uint() << 8) |
    (bytes[24].to_int().reinterpret_as_uint() << 16) |
    (bytes[25].to_int().reinterpret_as_uint() << 24)
  assert_eq(stored, crc32_page_range(bytes.exact_view(), 0, bytes.length()))

  match parse_page_at(bytes.exact_view(), 0) {
    Ok((got, next)) => {
      assert_eq(next, bytes.length())
      assert_eq(got.header_type, page.header_type)
      assert_eq(got.granule_position, page.granule_position)
      assert_eq(got.serial, page.serial)
      assert_eq(got.sequence, page.sequence)
      assert_eq(got.checksum, stored)
      assert_eq(got.segments.length(), 3)
      assert_eq(got.segments[0], 5)
      assert_eq(got.segments[1], 0)
      assert_eq(got.segments[2], 255)
      assert_eq(got.payload.length(), 260)
      assert_true(got.payload.equal(payload))
    }
    Err(e) => abort("parse failed: " + e.describe())
  }
}

///|
test "page: empty page (zero segments) roundtrip" {
  let page : Page = {
    header_type: FLAG_EOS,
    granule_position: -1L,
    serial: 1U,
    sequence: 0U,
    checksum: 0U,
    segments: [],
    payload: b"",
  }
  let bytes = match encode_page(page) {
    Ok(b) => b
    Err(e) => abort("encode failed: " + e.describe())
  }
  assert_eq(bytes.length(), 27)
  match parse_page_at(bytes.exact_view(), 0) {
    Ok((got, next)) => {
      assert_eq(next, 27)
      assert_eq(got.segments.length(), 0)
      assert_eq(got.payload.length(), 0)
      assert_eq(got.granule_position, -1L)
    }
    Err(e) => abort("parse failed: " + e.describe())
  }
}

///|
test "page: 255 segments accepted, 256 rejected" {
  let payload = test_payload(255)
  let segs : Array[Int32] = []
  let mut i = 0
  while i < 255 {
    segs.push(1)
    i = i + 1
  }
  let page : Page = {
    header_type: 0,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: segs,
    payload,
  }
  match encode_page(page) {
    Ok(bytes) => assert_eq(bytes.length(), 27 + 255 + 255)
    Err(e) => abort("255 segments should encode: " + e.describe())
  }
  let too_many : Array[Int32] = []
  let mut j = 0
  while j < 256 {
    too_many.push(0)
    j = j + 1
  }
  let bad : Page = {
    header_type: 0,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: too_many,
    payload: b"",
  }
  match encode_page(bad) {
    Ok(_) => abort("256 segments must be rejected")
    Err(InvalidData(_)) => ()
    Err(e) => abort("unexpected error: " + e.describe())
  }
}

///|
test "page: segment sum mismatch is rejected by encode_page" {
  let page : Page = {
    header_type: 0,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: [5, 5],
    payload: test_payload(9),
  }
  match encode_page(page) {
    Ok(_) => abort("mismatched segments must be rejected")
    Err(InvalidData(_)) => ()
    Err(e) => abort("unexpected error: " + e.describe())
  }
}

///|
test "page: CRC mismatch is detected (and can be disabled)" {
  let payload = test_payload(16)
  let page : Page = {
    header_type: 0,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: [16],
    payload,
  }
  let bytes = match encode_page(page) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  // Flip one payload byte without updating CRC.
  let arr = bytes.to_array()
  arr[27 + 1 + 3] = (arr[27 + 1 + 3].to_int() ^ 0x01).to_byte()
  let bad = Buffer()
  let mut i = 0
  while i < arr.length() {
    bad.write_byte(arr[i])
    i = i + 1
  }
  let bad_bytes = bad.to_bytes()
  match parse_page_at(bad_bytes.exact_view(), 0) {
    Ok(_) => abort("corrupted page must fail CRC check")
    Err(CrcMismatch(_, _)) => ()
    Err(e) => abort("expected CrcMismatch, got: " + e.describe())
  }
  // With CRC verification off, the same bytes parse.
  match parse_page_at(bad_bytes.exact_view(), 0, verify_crc=false) {
    Ok((got, _)) => assert_eq(got.payload.length(), 16)
    Err(e) => abort("verify_crc=false should parse: " + e.describe())
  }
}

///|
test "page: truncation at every boundary is a typed error, not a crash" {
  let page : Page = {
    header_type: 0,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: [3, 4],
    payload: test_payload(7),
  }
  let bytes = match encode_page(page) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  let total = bytes.length()
  let mut cut = 0
  while cut < total {
    // Cut the page: prefix only.
    let prefix_buf = Buffer(capacity=cut)
    let mut i = 0
    while i < cut {
      prefix_buf.write_byte(bytes[i])
      i = i + 1
    }
    match parse_page_at(prefix_buf.to_bytes().exact_view(), 0) {
      Ok(_) => abort("truncated page at " + cut.to_string() + " must fail")
      Err(Truncated(_)) | Err(InvalidVersion(_)) => ()
      Err(e) =>
        abort(
          "unexpected error at cut " + cut.to_string() + ": " + e.describe(),
        )
    }
    cut = cut + 1
  }
}

///|
test "page: reserved flag bits rejected; bad version rejected" {
  let page : Page = {
    header_type: 0,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: [1],
    payload: test_payload(1),
  }
  let bytes = match encode_page(page) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  let arr = bytes.to_array()
  arr[5] = (0x08 : Byte)
  let buf = Buffer()
  let mut i = 0
  while i < arr.length() {
    buf.write_byte(arr[i])
    i = i + 1
  }
  match parse_page_at(buf.to_bytes().exact_view(), 0, verify_crc=false) {
    Ok(_) => abort("reserved flags must be rejected")
    Err(InvalidFlags(8)) => ()
    Err(e) => abort("expected InvalidFlags, got: " + e.describe())
  }
  let arr2 = bytes.to_array()
  arr2[4] = (1 : Byte)
  let buf2 = Buffer()
  let mut j = 0
  while j < arr2.length() {
    buf2.write_byte(arr2[j])
    j = j + 1
  }
  match parse_page_at(buf2.to_bytes().exact_view(), 0, verify_crc=false) {
    Ok(_) => abort("nonzero version must be rejected")
    Err(InvalidVersion(1)) => ()
    Err(e) => abort("expected InvalidVersion, got: " + e.describe())
  }
}

///|
test "page: encode_page rejects reserved flags and out-of-range segment" {
  let bad_flags : Page = {
    header_type: 0x80,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: [0],
    payload: b"",
  }
  match encode_page(bad_flags) {
    Ok(_) => abort("reserved flags must be rejected")
    Err(InvalidFlags(_)) => ()
    Err(e) => abort(e.describe())
  }
  let bad_seg : Page = {
    header_type: 0,
    granule_position: 0L,
    serial: 0U,
    sequence: 0U,
    checksum: 0U,
    segments: [256],
    payload: b"",
  }
  match encode_page(bad_seg) {
    Ok(_) => abort("segment 256 must be rejected")
    Err(InvalidData(_)) => ()
    Err(e) => abort(e.describe())
  }
}

///|
test "pages: concatenated pages parse in order; recapture skips junk and trailing junk is ignored" {
  let p1 : Page = {
    header_type: FLAG_BOS,
    granule_position: 0L,
    serial: 42U,
    sequence: 0U,
    checksum: 0U,
    segments: [3],
    payload: test_payload(3),
  }
  let p2 : Page = {
    header_type: FLAG_EOS,
    granule_position: 100L,
    serial: 42U,
    sequence: 1U,
    checksum: 0U,
    segments: [4],
    payload: test_payload(4),
  }
  let a = match encode_page(p1) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  let b = match encode_page(p2) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  // junk + page1 + page2 + trailing junk
  let out = Buffer()
  out.write_bytesview(b"JUNK".exact_view())
  out.write_bytesview(a.exact_view())
  out.write_bytesview(b.exact_view())
  out.write_bytesview(b"tail".exact_view())
  let all = out.to_bytes()
  match parse_pages(all.exact_view()) {
    Ok(pages) => {
      assert_eq(pages.length(), 2)
      assert_eq(pages[0].sequence, 0U)
      assert_eq(pages[1].sequence, 1U)
      assert_eq(pages[0].serial, 42U)
      assert_eq(pages[1].granule_position, 100L)
    }
    Err(e) => abort("parse_pages failed: " + e.describe())
  }
  // No capture pattern at all -> NoCapturePattern.
  match parse_pages(b"not an ogg file".exact_view()) {
    Ok(_) => abort("non-Ogg input must fail")
    Err(NoCapturePattern) => ()
    Err(e) => abort("expected NoCapturePattern, got: " + e.describe())
  }
}

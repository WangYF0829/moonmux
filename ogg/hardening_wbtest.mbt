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
// Hardening tests for the Ogg layer: C8 (header_type range), C9 (PacketWriter
// ended state), C10/N6 (checked CRC range) and B13 (physical BOS ordering
// plus stable finding codes shared with the independent oracle).

///|
fn hw_page(
  serial : UInt32,
  seq : UInt32,
  granule : Int64,
  flags : Int32,
  payload : Bytes,
) -> Bytes {
  let page : Page = {
    header_type: flags,
    granule_position: granule,
    serial,
    sequence: seq,
    checksum: 0U,
    segments: [payload.length()],
    payload,
  }
  match encode_page(page) {
    Ok(b) => b
    Err(e) => abort("hw_page encode: " + e.describe())
  }
}

///|
fn hw_codes(findings : Array[Finding]) -> Array[String] {
  let out : Array[String] = []
  for f in findings {
    if !out.contains(f.code) {
      out.push(f.code)
    }
  }
  out
}

///|
test "C8: encode_page validates the complete Int32 header_type (no byte truncation)" {
  // 0x100 would truncate to 0x00, 0x101 to 0x01, -256 to 0x00: all must be
  // rejected instead of silently encoding a different page.
  let bad_values : Array[Int32] = [
    0x08, 0x10, 0x80, 0xFF, 0x100, 0x101, 0x1FF, -1, -255, -256, 0x10000000,
  ]
  for bad in bad_values {
    let page : Page = {
      header_type: bad,
      granule_position: 0L,
      serial: 1U,
      sequence: 0U,
      checksum: 0U,
      segments: [1],
      payload: b"x",
    }
    match encode_page(page) {
      Ok(_) => abort("header_type " + bad.to_string() + " must be rejected")
      Err(InvalidFlags(v)) => assert_eq(v, bad)
      Err(e) => abort("header_type " + bad.to_string() + ": " + e.describe())
    }
  }
  // Valid flag combinations 0..7 encode and round-trip unchanged.
  let mut flags = 0
  while flags < 8 {
    let bytes = hw_page(5U, 0U, 1L, flags, b"y")
    assert_eq(bytes[5].to_int(), flags)
    match parse_page_at(bytes.exact_view(), 0) {
      Ok((p, next)) => {
        assert_eq(p.header_type, flags)
        assert_eq(next, bytes.length())
      }
      Err(e) => abort("valid flags " + flags.to_string() + ": " + e.describe())
    }
    flags = flags + 1
  }
}

///|
test "C9: checked PacketWriter rejects writes after EndStream and keeps old API fail-closed" {
  // Checked API: the error is returned, no bytes are appended, and the writer
  // reports a sticky error via error()/to_bytes_checked().
  let w = PacketWriter::new()
  assert_true(!w.has_error())
  match
    w.write_packet_checked(b"first", 7U, PacketWriteEndInfo::EndStream, 1L) {
    Ok(_) => ()
    Err(e) => abort("first EndStream write failed: " + e.describe())
  }
  assert_true(w.is_ended(7U))
  let before = w.to_bytes()
  match w.write_packet_checked(b"late", 7U, PacketWriteEndInfo::EndPage, 2L) {
    Ok(_) => abort("writing after EndStream must fail")
    Err(InvalidData(msg)) => assert_true(msg.contains("after EndStream"))
    Err(e) => abort("unexpected error: " + e.describe())
  }
  let after = w.to_bytes()
  assert_true(after.equal(before))
  assert_true(w.has_error())
  match w.error() {
    Some(msg) => assert_true(msg.contains("after EndStream"))
    None => abort("sticky error must be observable")
  }
  match w.to_bytes_checked() {
    Ok(_) => abort("to_bytes_checked must surface the sticky error")
    Err(InvalidData(_)) => ()
    Err(e) => abort("unexpected error: " + e.describe())
  }
  // The emitted stream still contains exactly the one valid packet.
  let w2 = PacketWriter::new()
  match w2.write_packet_checked(b"a", 9U, PacketWriteEndInfo::EndStream, 1L) {
    Ok(_) => ()
    Err(e) => abort(e.describe())
  }
  // Legacy Unit-returning API: the late packet is dropped, not appended; the
  // failure stays observable through error()/to_bytes_checked().
  w2.write_packet(b"b", 9U, PacketWriteEndInfo::EndPage, 2L)
  assert_true(w2.has_error())
  let bytes = w2.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(p) => p
    Err(e) => abort(e.describe())
  }
  assert_eq(pages.length(), 1)
  let packets = match packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => abort(e.describe())
  }
  assert_eq(packets.length(), 1)
  assert_true(packets[0].data.equal(b"a"))
  // Another still-open serial remains writable; only the ended serial fails.
  let w3 = PacketWriter::new()
  match w3.write_packet_checked(b"a", 1U, PacketWriteEndInfo::EndStream, 1L) {
    Ok(_) => ()
    Err(e) => abort(e.describe())
  }
  match w3.write_packet_checked(b"b", 2U, PacketWriteEndInfo::EndStream, 2L) {
    Ok(_) => ()
    Err(e) =>
      abort("independent serial should still be writable: " + e.describe())
  }
  assert_true(w3.is_ended(1U))
  assert_true(w3.is_ended(2U))
  assert_true(!w3.has_error())
  match w3.to_bytes_checked() {
    Ok(b) => {
      let ps = match parse_pages(b.exact_view()) {
        Ok(p) => p
        Err(e) => abort(e.describe())
      }
      assert_eq(ps.length(), 2)
    }
    Err(e) => abort(e.describe())
  }
}

///|
test "C10/N6: crc32_page_range_checked rejects invalid ranges and accepts empty ranges" {
  let buf = Buffer()
  let mut i = 0
  while i < 32 {
    buf.write_byte(((i * 17 + 3) & 0xFF).to_byte())
    i = i + 1
  }
  let data = buf.to_bytes()
  let view = data.exact_view()
  // Invalid: start > end, negative start/end, end past the buffer, start past it.
  let invalid : Array[(Int32, Int32)] = [
    (5, 4),
    (1, 0),
    (-1, 4),
    (-1, -1),
    (0, 33),
    (32, 33),
    (40, 41),
    (33, 33),
  ]
  for pair in invalid {
    match crc32_page_range_checked(view, pair.0, pair.1) {
      Ok(v) =>
        abort(
          "invalid range [" +
          pair.0.to_string() +
          "," +
          pair.1.to_string() +
          ") returned " +
          v.to_string(),
        )
      Err(InvalidData(msg)) => assert_true(msg.contains("invalid CRC range"))
      Err(e) => abort("unexpected error: " + e.describe())
    }
  }
  // Empty range within bounds is valid and has CRC 0.
  match crc32_page_range_checked(view, 0, 0) {
    Ok(v) => assert_eq(v, 0U)
    Err(e) => abort(e.describe())
  }
  match crc32_page_range_checked(view, 32, 32) {
    Ok(v) => assert_eq(v, 0U)
    Err(e) => abort(e.describe())
  }
  // Valid non-empty range agrees with the bitwise definition over the same
  // bytes with relative 22..25 zeroed.
  let zeroed_buf = Buffer()
  for j in 0..<data.length() {
    if j >= 22 && j < 26 {
      zeroed_buf.write_byte(0)
    } else {
      zeroed_buf.write_byte(data[j])
    }
  }
  let expected = crc32_bitwise(zeroed_buf.to_bytes().exact_view())
  match crc32_page_range_checked(view, 0, 32) {
    Ok(v) => {
      assert_eq(v, expected)
      // The legacy wrapper keeps its signature and returns the same value.
      assert_eq(crc32_page_range(view, 0, 32), expected)
    }
    Err(e) => abort(e.describe())
  }
}

///|
test "B13: verify enforces physical grouped-BOS ordering; grouped and chained stay valid" {
  let a = 0x000A0A0AU
  let b = 0x000B0B0BU
  let bos = FLAG_BOS
  let eos = FLAG_EOS
  // Late BOS: B's BOS appears after A data pages while A is still open.
  let late = hw_page(a, 0U, 1L, bos, b"a0") +
    hw_page(a, 1U, 2L, 0, b"a1") +
    hw_page(b, 0U, 3L, bos, b"b0") +
    hw_page(b, 1U, 4L, eos, b"b1") +
    hw_page(a, 2U, 5L, eos, b"a2")
  let findings = verify_bytes(late.exact_view())
  assert_true(has_errors(findings))
  assert_true(hw_codes(findings).contains("late_bos"))
  // The grouped BOS/continuation/sequence rules still report only late_bos.
  let errs : Array[String] = []
  for f in findings {
    match f.severity {
      Error => if !errs.contains(f.code) { errs.push(f.code) }
      Warning => ()
    }
  }
  assert_eq(errs.length(), 1)
  assert_eq(errs[0], "late_bos")
  // Valid all-BOS-first grouped stream.
  let grouped = hw_page(a, 0U, 1L, bos, b"a0") +
    hw_page(b, 0U, 1L, bos, b"b0") +
    hw_page(a, 1U, 2L, eos, b"a1") +
    hw_page(b, 1U, 2L, eos, b"b1")
  let gf = verify_bytes(grouped.exact_view())
  assert_true(!has_errors(gf))
  assert_true(!hw_codes(gf).contains("late_bos"))
  // Valid chained stream: B's BOS comes after A's EOS, not after A data.
  let chained = hw_page(a, 0U, 1L, bos, b"a0") +
    hw_page(a, 1U, 2L, eos, b"a1") +
    hw_page(b, 0U, 1L, bos, b"b0") +
    hw_page(b, 1U, 2L, eos, b"b1")
  let cf = verify_bytes(chained.exact_view())
  assert_true(!has_errors(cf))
  assert_true(!hw_codes(cf).contains("late_bos"))
}

///|
test "B13/V1: verify findings carry stable oracle-compatible codes for structural errors and warnings" {
  // Missing EOS.
  let no_eos = hw_page(1U, 0U, 1L, FLAG_BOS, b"a") +
    hw_page(1U, 1U, 2L, 0, b"b")
  assert_true(
    hw_codes(verify_bytes(no_eos.exact_view())).contains("missing_eos"),
  )
  // Page after EOS.
  let after_eos = hw_page(2U, 0U, 1L, FLAG_BOS | FLAG_EOS, b"a") +
    hw_page(2U, 1U, 2L, FLAG_EOS, b"b")
  let af = hw_codes(verify_bytes(after_eos.exact_view()))
  assert_true(af.contains("page_after_eos"))
  assert_true(!af.contains("missing_eos"))
  // Duplicate BOS and sequence gap.
  let dup = hw_page(3U, 0U, 1L, FLAG_BOS, b"a") +
    hw_page(3U, 1U, 2L, FLAG_BOS, b"b") +
    hw_page(3U, 2U, 3L, FLAG_EOS, b"c")
  assert_true(
    hw_codes(verify_bytes(dup.exact_view())).contains("duplicate_bos"),
  )
  let gap = hw_page(4U, 0U, 1L, FLAG_BOS, b"a") +
    hw_page(4U, 2U, 2L, 0, b"b") +
    hw_page(4U, 3U, 3L, FLAG_EOS, b"c")
  let gf = hw_codes(verify_bytes(gap.exact_view()))
  assert_true(gf.contains("sequence_gap"))
  assert_true(!gf.contains("missing_eos"))
  // Granule warnings (both oracle warning codes):
  //  * stream 5: page 0 ends mid-packet (255 lacing bytes) but has a granule,
  //    page 1 continues and completes it with EOS;
  //  * stream 6: EOS page completes a packet but has granule -1.
  // Grouped BOS order is valid (A0, B0, then data pages).
  let warn = hw_page(5U, 0U, 5L, FLAG_BOS, Bytes::make(255, 97)) +
    hw_page(6U, 0U, 1L, FLAG_BOS, b"b") +
    hw_page(5U, 1U, 0L, FLAG_EOS | 0x01, b"a") +
    hw_page(6U, 1U, -1L, FLAG_EOS, b"c")
  let wf = verify_bytes(warn.exact_view())
  assert_true(!has_errors(wf))
  let wc = hw_codes(wf)
  assert_true(wc.contains("granule_set_without_packet_end"))
  assert_true(wc.contains("granule_minus_one_with_packet_end"))
  // Missing BOS / unfinished trailing packet.
  let no_bos = hw_page(6U, 0U, 1L, FLAG_EOS, b"a")
  let nf = hw_codes(verify_bytes(no_bos.exact_view()))
  assert_true(nf.contains("missing_bos"))
  let page = hw_page(7U, 0U, 1L, FLAG_BOS, b"ab")
  // Re-encode the page with a trailing 255 lacing and 255 more bytes so the
  // packet is unfinished at EOF (bytes 0..26 header, 27 lacing, 28 payload).
  let unfinished : Page = {
    header_type: FLAG_BOS | FLAG_EOS,
    granule_position: -1L,
    serial: 7U,
    sequence: 0U,
    checksum: 0U,
    segments: [2, 255],
    payload: Bytes::make(257, 88),
  }
  let ub = match encode_page(unfinished) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  let uf = hw_codes(verify_bytes(ub.exact_view()))
  assert_true(uf.contains("incomplete_packet"))
  assert_true(page.length() > 0)
}

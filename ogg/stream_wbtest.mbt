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
// Whitebox tests for the Ogg packet reader/writer state machines (M2).

///|
fn mk_bytes(n : Int32, seed : Int32) -> Bytes {
  let buf = Buffer(capacity=n)
  let mut i = 0
  while i < n {
    buf.write_byte(((i * 31 + seed) & 0xFF).to_byte())
    i = i + 1
  }
  buf.to_bytes()
}

///|
test "packet writer/reader: simple single stream with BOS, EndPage and EOS" {
  let w = PacketWriter::new()
  let a = mk_bytes(10, 1)
  let b = mk_bytes(20, 2)
  let c = mk_bytes(30, 3)
  w.write_packet(a, 0x1234U, EndPage, 10L)
  w.write_packet(b, 0x1234U, NormalPacket, 20L)
  w.write_packet(c, 0x1234U, EndStream, 30L)
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(p) => p
    Err(e) => abort("parse_pages: " + e.describe())
  }
  // EndPage after packet a, then page with b+c (c ends stream).
  assert_eq(pages.length(), 2)
  assert_true(is_bos(pages[0].header_type))
  assert_true(!is_eos(pages[0].header_type))
  assert_eq(pages[0].sequence, 0U)
  assert_eq(pages[0].granule_position, 10L)
  assert_eq(pages[0].segments.length(), 1)
  assert_eq(pages[0].segments[0], 10)
  assert_true(!is_bos(pages[1].header_type))
  assert_true(is_eos(pages[1].header_type))
  assert_eq(pages[1].sequence, 1U)
  assert_eq(pages[1].granule_position, 30L)
  assert_eq(pages[1].segments.length(), 2)
  assert_eq(pages[1].segments[0], 20)
  assert_eq(pages[1].segments[1], 30)

  let packets = match packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => abort("packets: " + e.describe())
  }
  assert_eq(packets.length(), 3)
  assert_true(packets[0].data.equal(a))
  assert_true(packets[1].data.equal(b))
  assert_true(packets[2].data.equal(c))
  assert_true(packets[0].first_in_stream())
  assert_true(packets[0].first_in_page())
  assert_true(packets[0].last_in_page())
  assert_true(!packets[0].last_in_stream())
  assert_true(packets[1].first_in_page())
  assert_true(!packets[1].last_in_page())
  assert_true(!packets[2].first_in_page())
  assert_true(packets[2].last_in_page())
  assert_true(packets[2].last_in_stream())
  assert_eq(packets[0].absgp(), 10L)
  // absgp_page is the granule of the page the packet ended in; b and c share
  // page 1, whose granule is c's absgp (30).
  assert_eq(packets[1].absgp(), 30L)
  assert_eq(packets[2].absgp(), 30L)
  assert_eq(packets[0].serial(), 0x1234U)
}

///|
test "packet writer/reader: cross-page packet has -1 granule on intermediate page and is glued" {
  let w = PacketWriter::new()
  // 70000 bytes: 274 full 255 segments + remainder => spans pages.
  let big = mk_bytes(70000, 7)
  w.write_packet(big, 7U, EndStream, 123L)
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(p) => p
    Err(e) => abort(e.describe())
  }
  assert_true(pages.length() >= 2)
  // First page must be full of 255 segments of 255 and have granule -1.
  assert_eq(pages[0].segments.length(), 255)
  assert_eq(pages[0].segments[0], 255)
  assert_eq(pages[0].granule_position, -1L)
  assert_true(is_bos(pages[0].header_type))
  assert_true(!is_eos(pages[0].header_type))
  // Next page starts with continued flag.
  assert_true(is_continued(pages[1].header_type))
  // Last page carries EOS and the packet's granule.
  let last = pages[pages.length() - 1]
  assert_true(is_eos(last.header_type))
  assert_eq(last.granule_position, 123L)

  let packets = match packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => abort(e.describe())
  }
  assert_eq(packets.length(), 1)
  assert_true(packets[0].data.equal(big))
  // Reference/oracle semantics: first_in_stream mirrors the BOS page and the
  // packet's final page is not the BOS page, so this is false for a stream
  // whose first packet spans pages. last_in_stream is true (EOS page).
  assert_true(!packets[0].first_in_stream())
  assert_true(packets[0].last_in_stream())
}

///|
test "packet writer: exact multiple of 255 needs a terminating zero segment" {
  let w = PacketWriter::new()
  let p = mk_bytes(255 * 255, 9)
  w.write_packet(p, 9U, EndStream, 1L)
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  // 65025 bytes -> 256 segments -> 2 pages: 255*255 payload, then a 0-length
  // terminating segment on the continued page.
  assert_eq(pages.length(), 2)
  assert_eq(pages[0].segments.length(), 255)
  assert_eq(pages[1].segments.length(), 1)
  assert_eq(pages[1].segments[0], 0)
  assert_true(is_continued(pages[1].header_type))
  let packets = match packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  assert_eq(packets.length(), 1)
  assert_true(packets[0].data.equal(p))
}

///|
test "packet writer/reader: 255 one-byte packets fill exactly one page" {
  let w = PacketWriter::new()
  let mut i = 0
  while i < 255 {
    w.write_packet(mk_bytes(1, i), 5U, NormalPacket, i.to_int64())
    i = i + 1
  }
  w.write_packet(mk_bytes(2, 99), 5U, EndStream, 300L)
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  // First 255 packets fill page 0 exactly; the last packet goes to page 1.
  assert_eq(pages.length(), 2)
  assert_eq(pages[0].segments.length(), 255)
  assert_eq(pages[0].granule_position, 254L)
  assert_eq(pages[1].segments.length(), 1)
  assert_eq(pages[1].granule_position, 300L)
  let packets = match packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  assert_eq(packets.length(), 256)
  assert_eq(packets[0].data.length(), 1)
  assert_eq(packets[254].data.length(), 1)
  assert_eq(packets[255].data.length(), 2)
  assert_true(packets[255].last_in_stream())
}

///|
test "packet writer/reader: multiple interleaved logical streams" {
  let w = PacketWriter::new()
  let a1 = mk_bytes(11, 1)
  let b1 = mk_bytes(22, 2)
  let a2 = mk_bytes(33, 3)
  let b2 = mk_bytes(44, 4)
  let a3 = mk_bytes(55, 5)
  // Interleave pages of serial 1 and serial 2.
  w.write_packet(a1, 1U, EndPage, 1L)
  w.write_packet(b1, 2U, EndPage, 2L)
  w.write_packet(a2, 1U, EndPage, 3L)
  w.write_packet(b2, 2U, EndPage, 4L)
  w.write_packet(a3, 1U, EndStream, 5L)
  w.write_packet(b2, 2U, EndStream, 6L) // send another b2 to close serial 2
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  assert_eq(pages.length(), 6)
  let packets = match packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  assert_eq(packets.length(), 6)
  // Physical order is preserved (page order): a1, b1, a2, b2, a3, b2.
  assert_eq(packets[0].serial(), 1U)
  assert_eq(packets[1].serial(), 2U)
  assert_eq(packets[2].serial(), 1U)
  assert_eq(packets[3].serial(), 2U)
  assert_eq(packets[4].serial(), 1U)
  assert_eq(packets[5].serial(), 2U)
  assert_true(packets[0].first_in_stream())
  assert_true(packets[1].first_in_stream())
  assert_true(!packets[2].first_in_stream())
  assert_true(packets[4].last_in_stream())
  assert_true(packets[5].last_in_stream())
  assert_true(packets[0].data.equal(a1))
  assert_true(packets[1].data.equal(b1))
  assert_true(packets[2].data.equal(a2))
  assert_true(packets[3].data.equal(b2))
  assert_true(packets[4].data.equal(a3))
}

///|
test "packet writer/reader: zero-length packets survive round-trip" {
  let w = PacketWriter::new()
  w.write_packet(b"", 3U, NormalPacket, 0L)
  w.write_packet(b"x", 3U, NormalPacket, 1L)
  w.write_packet(b"", 3U, EndStream, 2L)
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  let packets = match packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  assert_eq(packets.length(), 3)
  assert_eq(packets[0].data.length(), 0)
  assert_eq(packets[1].data.length(), 1)
  assert_eq(packets[2].data.length(), 0)
  assert_true(packets[2].last_in_stream())
}

///|
test "packet reader: continuation flag mismatch is rejected on a fresh reader" {
  let w = PacketWriter::new()
  let big = mk_bytes(70000, 11)
  w.write_packet(big, 4U, EndStream, 9L)
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  assert_true(pages.length() >= 2)
  // Remove the continued flag from page 1 and re-encode with valid CRC.
  let p1 = pages[1]
  let broken : Page = {
    header_type: p1.header_type & (0xFF ^ FLAG_CONTINUED),
    granule_position: p1.granule_position,
    serial: p1.serial,
    sequence: p1.sequence,
    checksum: 0U,
    segments: p1.segments,
    payload: p1.payload,
  }
  match encode_page(broken) {
    Ok(_) => ()
    Err(e) => abort(e.describe())
  }
  let reader = PacketSetReader::new()
  match reader.push_page(pages[0]) {
    Ok(_) => ()
    Err(e) => abort("page 0 should be accepted: " + e.describe())
  }
  match reader.push_page(broken) {
    Ok(_) => abort("continuation mismatch must be rejected")
    Err(InvalidData(_)) => ()
    Err(e) => abort("unexpected error: " + e.describe())
  }
}

///|
test "packet reader: missing BOS is rejected on a fresh reader" {
  let w = PacketWriter::new()
  w.write_packet(mk_bytes(3, 1), 8U, EndPage, 1L)
  w.write_packet(mk_bytes(4, 2), 8U, EndStream, 2L)
  let bytes = w.to_bytes()
  let pages = match parse_pages(bytes.exact_view()) {
    Ok(v) => v
    Err(e) => abort(e.describe())
  }
  let p0 = pages[0]
  let no_bos : Page = {
    header_type: p0.header_type & (0xFF ^ FLAG_BOS),
    granule_position: p0.granule_position,
    serial: p0.serial,
    sequence: p0.sequence,
    checksum: 0U,
    segments: p0.segments,
    payload: p0.payload,
  }
  let reader = PacketSetReader::new()
  match reader.push_page(no_bos) {
    Ok(_) => abort("missing BOS must be rejected")
    Err(InvalidData(_)) => ()
    Err(e) => abort("unexpected error: " + e.describe())
  }
}

///|
test "packet reader: from_bytes convenience and read_all agree with read_packet loop" {
  let w = PacketWriter::new()
  w.write_packet(mk_bytes(5, 1), 1U, EndPage, 0L)
  w.write_packet(mk_bytes(6, 2), 1U, NormalPacket, 1L)
  w.write_packet(mk_bytes(7, 3), 1U, EndStream, 2L)
  let bytes = w.to_bytes()
  let reader = match PacketReader::from_bytes(bytes.exact_view()) {
    Ok(r) => r
    Err(e) => abort(e.describe())
  }
  let all = match reader.read_all() {
    Ok(p) => p
    Err(e) => abort(e.describe())
  }
  assert_eq(all.length(), 3)
  assert_eq(all[0].data.length(), 5)
  assert_eq(all[1].data.length(), 6)
  assert_eq(all[2].data.length(), 7)
  match reader.read_packet() {
    Ok(None) => ()
    Ok(Some(_)) => abort("reader should be exhausted")
    Err(e) => abort(e.describe())
  }
  match reader.read_packet_expected() {
    Ok(_) => abort("expected an error at end of stream")
    Err(InvalidData(_)) => ()
    Err(e) => abort(e.describe())
  }
}

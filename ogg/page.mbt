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
// Ogg page parsing and serialization.
//
// Ported from RustAudio/ogg 0.9.1 `src/reading.rs` (PageParser / OggPage) and
// the page layout in `src/writing.rs` (BSD-3-Clause).
// Copyright (c) 2016-2017 est31 <MTest31@outlook.com> and contributors.
// Copyright (c) 2002-2015 Xiph.org Foundation.
// See LICENSES/RustAudio-ogg-BSD-3-Clause.txt and THIRD_PARTY.md.
//
// Page layout (RFC 3533):
//   offset  size  field
//   0       4     capture pattern "OggS"
//   4       1     stream structure version (0)
//   5       1     header type flags (0x01 continued, 0x02 BOS, 0x04 EOS)
//   6       8     granule position (signed little-endian; -1 = none)
//   14      4     stream serial number
//   18      4     page sequence number
//   22      4     CRC-32 (computed over the whole page with this field zero)
//   26      1     number of page segments (0..255)
//   27      N     segment table (N = page segments, each 0..255)
//   27+N    M     payload (M = sum of the segment table)

///|
pub const FLAG_CONTINUED : Int32 = 0x01

///|
pub const FLAG_BOS : Int32 = 0x02

///|
pub const FLAG_EOS : Int32 = 0x04

///|
pub const HEADER_SIZE : Int32 = 27

///|
pub const MAX_SEGMENTS : Int32 = 255

///|
pub const MAX_PAGE_PAYLOAD : Int32 = 65025

///|
/// A parsed Ogg page. `segments` keeps the original lacing values (one per
/// segment, 0..255); `payload` is the concatenation of all segment bytes.
pub(all) struct Page {
  header_type : Int32
  granule_position : Int64
  serial : UInt32
  sequence : UInt32
  checksum : UInt32
  segments : Array[Int32]
  payload : Bytes
}

///|
/// True if the page starts with a continued packet.
pub fn is_continued(header_type : Int32) -> Bool {
  (header_type & FLAG_CONTINUED) != 0
}

///|
/// True if this is the first page of a logical bitstream.
pub fn is_bos(header_type : Int32) -> Bool {
  (header_type & FLAG_BOS) != 0
}

///|
/// True if this is the last page of a logical bitstream.
pub fn is_eos(header_type : Int32) -> Bool {
  (header_type & FLAG_EOS) != 0
}

///|
fn read_u32_le(data : BytesView, offset : Int32) -> UInt32 {
  let b0 = data[offset].to_int().reinterpret_as_uint()
  let b1 = data[offset + 1].to_int().reinterpret_as_uint()
  let b2 = data[offset + 2].to_int().reinterpret_as_uint()
  let b3 = data[offset + 3].to_int().reinterpret_as_uint()
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
fn read_i64_le(data : BytesView, offset : Int32) -> Int64 {
  let lo = read_u32_le(data, offset).to_uint64()
  let hi = read_u32_le(data, offset + 4).to_uint64()
  (lo | (hi << 32)).reinterpret_as_int64()
}

///|
/// Byte offset of the next "OggS" capture pattern at or after `from`, or -1.
pub fn find_capture(data : BytesView, from : Int32) -> Int32 {
  let n = data.length()
  let mut i = if from < 0 { 0 } else { from }
  while i + 4 <= n {
    if data[i].to_int() == 0x4F &&
      data[i + 1].to_int() == 0x67 &&
      data[i + 2].to_int() == 0x67 &&
      data[i + 3].to_int() == 0x53 {
      return i
    }
    i = i + 1
  }
  -1
}

///|
/// Serialize the fixed 27-byte page header (with the given checksum field).
fn page_header_bytes(
  header_type : Int32,
  granule_position : Int64,
  serial : UInt32,
  sequence : UInt32,
  checksum : UInt32,
  segment_count : Int32,
) -> Bytes {
  let buf = Buffer(capacity=HEADER_SIZE)
  buf.write_byte((0x4F : Byte))
  buf.write_byte((0x67 : Byte))
  buf.write_byte((0x67 : Byte))
  buf.write_byte((0x53 : Byte))
  buf.write_byte((0 : Byte))
  buf.write_byte(header_type.to_byte())
  buf.write_int64_le(granule_position)
  buf.write_uint_le(serial)
  buf.write_uint_le(sequence)
  buf.write_uint_le(checksum)
  buf.write_byte(segment_count.to_byte())
  buf.to_bytes()
}

///|
/// Serialize a segment table (one byte per lacing value).
fn page_segments_bytes(segments : Array[Int32]) -> Bytes {
  let buf = Buffer(capacity=segments.length())
  let mut i = 0
  while i < segments.length() {
    buf.write_byte(segments[i].to_byte())
    i = i + 1
  }
  buf.to_bytes()
}

///|
/// Validate a page and serialize it to bytes (recomputing the CRC).
///
/// Fails with `InvalidData` if the segment table is longer than 255 entries,
/// any segment is outside 0..255, or the segment sizes do not sum to the
/// payload length. `header_type` must be a complete Int32 in 0..255 carrying
/// only the RFC 3533 bits 0x01 (continued), 0x02 (BOS) and 0x04 (EOS); any
/// other value (including 0x100, 0x101, -256, ...) is rejected with
/// `InvalidFlags` rather than being truncated by a byte conversion. This is
/// the "checked" serialization entry point.
pub fn encode_page(page : Page) -> Result[Bytes, OggError] {
  let segments = page.segments
  let nseg = segments.length()
  if nseg > MAX_SEGMENTS {
    return Err(InvalidData("too many page segments: " + nseg.to_string()))
  }
  let mut payload_len = 0
  let mut i = 0
  while i < nseg {
    let s = segments[i]
    if s < 0 || s > 255 {
      return Err(InvalidData("segment value out of range: " + s.to_string()))
    }
    payload_len = payload_len + s
    i = i + 1
  }
  let actual_payload = page.payload.length()
  if payload_len != actual_payload {
    return Err(
      InvalidData(
        "segment table sums to " +
        payload_len.to_string() +
        " but payload has " +
        actual_payload.to_string() +
        " bytes",
      ),
    )
  }
  if page.header_type < 0 ||
    page.header_type > 0xFF ||
    (page.header_type & 0xF8) != 0 {
    return Err(InvalidFlags(page.header_type))
  }
  let zero_header = page_header_bytes(
    page.header_type,
    page.granule_position,
    page.serial,
    page.sequence,
    0U,
    nseg,
  )
  let seg_bytes = page_segments_bytes(segments)
  let mut crc = crc32_update(0U, zero_header.exact_view())
  crc = crc32_update(crc, seg_bytes.exact_view())
  crc = crc32_update(crc, page.payload.exact_view())
  let final_header = page_header_bytes(
    page.header_type,
    page.granule_position,
    page.serial,
    page.sequence,
    crc,
    nseg,
  )
  let out = Buffer(capacity=HEADER_SIZE + nseg + actual_payload)
  out.write_bytesview(final_header.exact_view())
  out.write_bytesview(seg_bytes.exact_view())
  out.write_bytesview(page.payload.exact_view())
  Ok(out.to_bytes())
}

///|
/// Serialize several pages into one physical stream (in order).
pub fn encode_pages(pages : Array[Page]) -> Result[Bytes, OggError] {
  let out = Buffer()
  let mut i = 0
  while i < pages.length() {
    match encode_page(pages[i]) {
      Ok(bytes) => out.write_bytesview(bytes.exact_view())
      Err(e) => return Err(e)
    }
    i = i + 1
  }
  Ok(out.to_bytes())
}

///|
/// Parse a single Ogg page starting exactly at `offset` (which must point to
/// the "OggS" capture pattern). Returns the page and the offset just past it.
///
/// Checks: capture pattern, version == 0, reserved flag bits == 0, segment
/// table/payload truncation, and (when `verify_crc` is true) the stored CRC.
/// `allow_reserved_flags` is an internal verification hook: when true the
/// page is parsed even if reserved flag bits are set, so `verify_bytes` can
/// report `reserved_flag_bits` and still inspect the page's stream/sequence
/// state (mirroring the independent oracle). All other checks are unchanged.
pub fn parse_page_at(
  data : BytesView,
  offset : Int32,
  verify_crc~ : Bool = true,
  allow_reserved_flags~ : Bool = false,
) -> Result[(Page, Int32), OggError] {
  let n = data.length()
  if offset < 0 || offset > n {
    return Err(InvalidData("page offset out of range"))
  }
  if n - offset < HEADER_SIZE {
    return Err(Truncated(offset))
  }
  if !(data[offset].to_int() == 0x4F &&
    data[offset + 1].to_int() == 0x67 &&
    data[offset + 2].to_int() == 0x67 &&
    data[offset + 3].to_int() == 0x53) {
    return Err(NoCapturePattern)
  }
  let version = data[offset + 4].to_int()
  if version != 0 {
    return Err(InvalidVersion(version))
  }
  let header_type = data[offset + 5].to_int()
  if !allow_reserved_flags && (header_type & 0xF8) != 0 {
    return Err(InvalidFlags(header_type))
  }
  let granule_position = read_i64_le(data, offset + 6)
  let serial = read_u32_le(data, offset + 14)
  let sequence = read_u32_le(data, offset + 18)
  let checksum = read_u32_le(data, offset + 22)
  let nseg = data[offset + 26].to_int()
  if n - offset < HEADER_SIZE + nseg {
    return Err(Truncated(offset))
  }
  let segments : Array[Int32] = []
  let mut payload_len = 0
  let mut k = 0
  while k < nseg {
    let s = data[offset + HEADER_SIZE + k].to_int()
    segments.push(s)
    payload_len = payload_len + s
    k = k + 1
  }
  let payload_start = offset + HEADER_SIZE + nseg
  if n - payload_start < payload_len {
    return Err(Truncated(offset))
  }
  let total = HEADER_SIZE + nseg + payload_len
  if verify_crc {
    let actual = match crc32_page_range_checked(data, offset, offset + total) {
      Ok(crc) => crc
      Err(e) => return Err(e)
    }
    if actual != checksum {
      return Err(CrcMismatch(checksum, actual))
    }
  }
  let payload_buf = Buffer(capacity=payload_len)
  let mut j = 0
  while j < payload_len {
    payload_buf.write_byte(data[payload_start + j])
    j = j + 1
  }
  let page : Page = {
    header_type,
    granule_position,
    serial,
    sequence,
    checksum,
    segments,
    payload: payload_buf.to_bytes(),
  }
  Ok((page, offset + total))
}

///|
/// Parse all Ogg pages from a byte buffer.
///
/// Like the Rust reference's `PacketReader`, non-page bytes before an "OggS"
/// capture pattern are skipped (recapture), and trailing non-page bytes after
/// the last complete page are ignored. A page that starts but is truncated or
/// has a bad CRC is an error — it is not silently skipped.
///
/// Returns `NoCapturePattern` if no page at all was found.
pub fn parse_pages(
  data : BytesView,
  verify_crc~ : Bool = true,
) -> Result[Array[Page], OggError] {
  let pages : Array[Page] = []
  let n = data.length()
  let mut pos = 0
  while pos < n {
    let at = find_capture(data, pos)
    if at < 0 {
      break
    }
    let parsed = parse_page_at(data, at, verify_crc~)
    match parsed {
      Ok((page, next)) => {
        pages.push(page)
        pos = next
      }
      Err(e) => return Err(e)
    }
  }
  if pages.length() == 0 {
    return Err(NoCapturePattern)
  }
  Ok(pages)
}

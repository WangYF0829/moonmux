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
// Ogg packet reading state machine.
//
// Ported from RustAudio/ogg 0.9.1 `src/reading.rs`:
//   - `BasePacketReader` / `PacketReader` / `Packet` / `PageInfo` semantics
//     (state machine: per-serial page cache, cross-page packet gluing,
//     first/last-in-page/stream flags, continuation checks).
// Copyright (c) 2016-2017 est31 <MTest31@outlook.com> and contributors.
// Copyright (c) 2002-2015 Xiph.org Foundation.
// See LICENSES/RustAudio-ogg-BSD-3-Clause.txt and THIRD_PARTY.md.
//
// Deviations from the Rust reference:
//   - Packets are read from an in-memory `Array[Page]` (no generic Read/Seek).
//   - `seek_absgp` and the async module are not ported.
//   - `Page` fields are exposed for `dump`/`verify`.

///|
/// A logical Ogg packet, possibly assembled from several pages.
pub(all) struct Packet {
  /// The packet payload bytes.
  data : Bytes
  /// True iff this packet is the first one starting in its final page.
  first_packet_pg : Bool
  /// True iff this packet is the first one of the logical stream.
  first_packet_stream : Bool
  /// True iff this packet is the last one starting in its final page.
  last_packet_pg : Bool
  /// True iff this packet is the last one of the logical stream.
  last_packet_stream : Bool
  /// Absolute granule position of the last page the packet was in (-1 = none).
  absgp_page : Int64
  /// Checksum of the last page the packet was in.
  checksum_page : UInt32
  /// Serial number of the logical stream this packet belongs to.
  stream_serial : UInt32
}

///|
/// True iff the packet is the first one starting in its final page.
pub fn Packet::first_in_page(self : Packet) -> Bool {
  self.first_packet_pg
}

///|
/// True iff the packet is the first one of the logical stream.
pub fn Packet::first_in_stream(self : Packet) -> Bool {
  self.first_packet_stream
}

///|
/// True iff the packet is the last one starting in its final page.
pub fn Packet::last_in_page(self : Packet) -> Bool {
  self.last_packet_pg
}

///|
/// True iff the packet is the last one of the logical stream.
pub fn Packet::last_in_stream(self : Packet) -> Bool {
  self.last_packet_stream
}

///|
/// Absolute granule position of the page the packet ended in (-1 = none).
pub fn Packet::absgp(self : Packet) -> Int64 {
  self.absgp_page
}

///|
/// Serial of the logical stream.
pub fn Packet::serial(self : Packet) -> UInt32 {
  self.stream_serial
}

///|
/// Checksum of the page the packet ended in.
pub fn Packet::checksum(self : Packet) -> UInt32 {
  self.checksum_page
}

///|
/// (offset, length) of one packet (or trailing partial packet) in a page body.
pub struct PacketPosition {
  offset : Int32
  length : Int32
}

///|
/// Cached state for one logical stream. Mirrors `PageBaseInfo` + `PageInfo`
/// of the Rust reference (flags, packet positions, page body, overlap list).
pub struct PageInfo {
  mut starts_with_continued : Bool
  first_page : Bool
  last_page : Bool
  absgp : Int64
  checksum : UInt32
  packet_positions : Array[PacketPosition]
  mut ends_with_continued : Bool
  mut packet_count : Int32
  mut packet_idx : Int32
  mut page_body : Bytes
  mut last_overlap_pck : Array[Bytes]
}

///|
fn slice_copy(bytes : Bytes, start : Int32, end : Int32) -> Bytes {
  let buf = Buffer(capacity=end - start)
  let mut i = start
  while i < end {
    buf.write_byte(bytes[i])
    i = i + 1
  }
  buf.to_bytes()
}

///|
/// Build the cached info for a parsed page. Mirrors `PageParser::parse_segments`:
/// walk the lacing values, record (offset, length) for each packet ending in
/// the page and a trailing partial packet if the page ends with a 255 segment.
fn page_info_of(page : Page) -> PageInfo {
  let starts_continued = is_continued(page.header_type)
  let mut ends_continued = starts_continued
  let positions : Array[PacketPosition] = []
  let mut packet_count = 0
  let mut cur_size = 0
  let mut cur_offs = 0
  let mut i = 0
  let nseg = page.segments.length()
  while i < nseg {
    let seg = page.segments[i]
    cur_size = cur_size + seg
    ends_continued = seg >= 255
    if seg < 255 {
      positions.push({ offset: cur_offs, length: cur_size, })
      cur_offs = cur_offs + cur_size
      cur_size = 0
      packet_count = packet_count + 1
    }
    i = i + 1
  }
  if ends_continued {
    positions.push({ offset: cur_offs, length: cur_size, })
  }
  {
    starts_with_continued: starts_continued,
    first_page: is_bos(page.header_type),
    last_page: is_eos(page.header_type),
    absgp: page.granule_position,
    checksum: page.checksum,
    packet_positions: positions,
    ends_with_continued: ends_continued,
    packet_count,
    packet_idx: 0,
    page_body: page.payload,
    last_overlap_pck: [],
  }
}

///|
/// Low-level packet reader: feed pages with `push_page`, then pull packets
/// with `read_packet`. This is the `BasePacketReader` of the Rust reference.
pub struct PacketSetReader {
  serials : Array[UInt32]
  infos : Array[PageInfo]
  mut stream_with_stuff : UInt32?
  mut has_seeked : Bool
}

///|
/// Construct a new, empty `PacketSetReader`.
pub fn PacketSetReader::new() -> PacketSetReader {
  { serials: [], infos: [], stream_with_stuff: None, has_seeked: false, }
}

///|
fn PacketSetReader::find_info_index(
  self : PacketSetReader,
  serial : UInt32,
) -> Int32 {
  let mut i = 0
  while i < self.serials.length() {
    if self.serials[i] == serial {
      return i
    }
    i = i + 1
  }
  -1
}

///|
/// Extract the next packet from the cached page data, or `None` if a new page
/// has to be pushed first. Mirrors `BasePacketReader::read_packet`.
pub fn PacketSetReader::read_packet(self : PacketSetReader) -> Packet? {
  match self.stream_with_stuff {
    None => None
    Some(serial) => {
      let idx = self.find_info_index(serial)
      if idx < 0 {
        return None
      }
      let info = self.infos[idx]
      if info.packet_idx >= info.packet_positions.length() {
        return None
      }
      let pos = info.packet_positions[info.packet_idx]
      let need_to_glue = info.packet_idx == 0 &&
        info.starts_with_continued &&
        !(info.ends_with_continued && info.packet_positions.length() == 1)
      let packet_content = if need_to_glue {
        let buf = Buffer()
        let mut k = 0
        while k < info.last_overlap_pck.length() {
          buf.write_bytesview(info.last_overlap_pck[k].exact_view())
          k = k + 1
        }
        let mut j = pos.offset
        let end = pos.offset + pos.length
        while j < end {
          buf.write_byte(info.page_body[j])
          j = j + 1
        }
        info.last_overlap_pck = []
        buf.to_bytes()
      } else {
        slice_copy(info.page_body, pos.offset, pos.offset + pos.length)
      }
      let first_pck_in_pg = info.packet_idx == 0
      let first_pck_overall = info.first_page && first_pck_in_pg
      // "last in page" (public packet flag): the page's final segment ends
      // this packet, i.e. the page has no trailing continued packet. This is
      // RFC 3533 semantics and matches the independent oracle's
      // `last_in_page = (segment_index == last segment)`.
      let last_pck_in_pg = !info.ends_with_continued &&
        info.packet_idx + 1 == info.packet_positions.length()
      let last_pck_overall = info.last_page && last_pck_in_pg
      // Internal state-machine condition for "all packet-ending slots of this
      // page have been emitted" (mirrors RustAudio/ogg `is_last_pck_in_pg`):
      // it must also drain the page when the page ends with a partial packet.
      let page_drained = info.packet_idx +
        1 +
        (if info.ends_with_continued { 1 } else { 0 }) ==
        info.packet_positions.length()
      let absgp = info.absgp
      let checksum = info.checksum
      info.packet_idx = info.packet_idx + 1
      if page_drained {
        self.stream_with_stuff = None
      }
      self.infos[idx] = info
      Some({
        data: packet_content,
        first_packet_pg: first_pck_in_pg,
        first_packet_stream: first_pck_overall,
        last_packet_pg: last_pck_in_pg,
        last_packet_stream: last_pck_overall,
        absgp_page: absgp,
        checksum_page: checksum,
        stream_serial: serial,
      })
    }
  }
}

///|
/// Push one parsed page into the state machine. Mirrors
/// `BasePacketReader::push_page`: validates BOS/continuation continuity
/// (unless the reader is in post-seek tolerant mode) and remembers a trailing
/// partial packet so that it can be glued to its continuation.
pub fn PacketSetReader::push_page(
  self : PacketSetReader,
  page : Page,
) -> Result[Unit, OggError] {
  let info = page_info_of(page)
  let idx = self.find_info_index(page.serial)
  if idx >= 0 {
    let prev = self.infos[idx]
    if info.first_page {
      return Err(
        InvalidData("duplicate BOS page for stream " + page.serial.to_string()),
      )
    }
    if info.starts_with_continued != prev.ends_with_continued {
      if !self.has_seeked {
        return Err(
          InvalidData(
            "continued flag mismatch for stream " +
            page.serial.to_string() +
            " at page sequence " +
            page.sequence.to_string(),
          ),
        )
      }
      // Post-seek tolerant mode: drop the continued packet.
      prev.last_overlap_pck.clear()
      if info.starts_with_continued {
        if info.packet_positions.length() > 0 {
          let _ = info.packet_positions.remove(0)
        }
        if info.packet_count != 0 {
          info.packet_count = info.packet_count - 1
        } else {
          info.ends_with_continued = false
        }
      }
    } else if info.starts_with_continued {
      if prev.packet_idx < prev.packet_positions.length() {
        let pos = prev.packet_positions[prev.packet_idx]
        if pos.length != prev.page_body.length() {
          prev.last_overlap_pck.push(
            slice_copy(prev.page_body, pos.offset, pos.offset + pos.length),
          )
        } else {
          prev.last_overlap_pck.push(prev.page_body)
          prev.page_body = b""
        }
      }
    }
    info.packet_idx = 0
    info.last_overlap_pck = prev.last_overlap_pck
    self.infos[idx] = info
    self.serials[idx] = page.serial
  } else {
    if !self.has_seeked {
      if !info.first_page || info.starts_with_continued {
        return Err(
          InvalidData(
            "logical stream " +
            page.serial.to_string() +
            " does not start with a non-continued BOS page",
          ),
        )
      }
    } else if info.starts_with_continued {
      if info.packet_positions.length() > 0 {
        let _ = info.packet_positions.remove(0)
      }
      if info.packet_count != 0 {
        info.packet_count = info.packet_count - 1
      } else {
        info.ends_with_continued = false
      }
      info.starts_with_continued = false
    }
    info.packet_idx = 0
    info.last_overlap_pck = []
    self.serials.push(page.serial)
    self.infos.push(info)
  }
  if info.packet_count > 0 {
    self.stream_with_stuff = Some(page.serial)
  } else {
    self.stream_with_stuff = None
  }
  Ok(())
}

///|
/// Reset cached state; after this the reader tolerates continued/partial pages
/// as a seek result. Mirrors `BasePacketReader::update_after_seek`.
pub fn PacketSetReader::update_after_seek(self : PacketSetReader) -> Unit {
  self.serials.clear()
  self.infos.clear()
  self.stream_with_stuff = None
  self.has_seeked = true
}

///|
/// Read all packets from a list of parsed pages, in physical order, with the
/// same state machine as the Rust `PacketReader`.
pub fn packets_of_pages(pages : Array[Page]) -> Result[Array[Packet], OggError] {
  let reader = PacketReader::new(pages)
  let out : Array[Packet] = []
  let mut done = false
  while !done {
    match reader.read_packet() {
      Ok(Some(p)) => out.push(p)
      Ok(None) => done = true
      Err(e) => return Err(e)
    }
  }
  Ok(out)
}

///|
/// Convenience reader: parses pages from bytes and yields packets.
pub struct PacketReader {
  pages : Array[Page]
  mut page_idx : Int32
  base : PacketSetReader
}

///|
/// Construct a `PacketReader` over already parsed pages.
pub fn PacketReader::new(pages : Array[Page]) -> PacketReader {
  { pages, page_idx: 0, base: PacketSetReader::new(), }
}

///|
/// Construct a `PacketReader` by parsing Ogg pages from bytes.
pub fn PacketReader::from_bytes(
  data : BytesView,
  verify_crc~ : Bool = true,
) -> Result[PacketReader, OggError] {
  match parse_pages(data, verify_crc~) {
    Ok(pages) => Ok(PacketReader::new(pages))
    Err(e) => Err(e)
  }
}

///|
/// Read the next packet. Returns `Ok(None)` when the physical stream ends.
pub fn PacketReader::read_packet(
  self : PacketReader,
) -> Result[Packet?, OggError] {
  let mut done = false
  while !done {
    match self.base.read_packet() {
      Some(p) => return Ok(Some(p))
      None => ()
    }
    if self.page_idx >= self.pages.length() {
      done = true
    } else {
      let page = self.pages[self.page_idx]
      self.page_idx = self.page_idx + 1
      match self.base.push_page(page) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    }
  }
  Ok(None)
}

///|
/// Like `read_packet`, but a physical end-of-stream is an error.
pub fn PacketReader::read_packet_expected(
  self : PacketReader,
) -> Result[Packet, OggError] {
  match self.read_packet() {
    Ok(Some(p)) => Ok(p)
    Ok(None) =>
      Err(InvalidData("expected an Ogg packet but reached end of stream"))
    Err(e) => Err(e)
  }
}

///|
/// Read all remaining packets.
pub fn PacketReader::read_all(
  self : PacketReader,
) -> Result[Array[Packet], OggError] {
  let out : Array[Packet] = []
  let mut done = false
  while !done {
    match self.read_packet() {
      Ok(Some(p)) => out.push(p)
      Ok(None) => done = true
      Err(e) => return Err(e)
    }
  }
  Ok(out)
}

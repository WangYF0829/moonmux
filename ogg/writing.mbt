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
// Ogg packet writing state machine.
//
// Ported from RustAudio/ogg 0.9.1 `src/writing.rs`
// (PacketWriter / PacketWriteEndInfo) (BSD-3-Clause).
// Copyright (c) 2016-2017 est31 <MTest31@outlook.com> and contributors.
// Copyright (c) 2002-2015 Xiph.org Foundation.
// See LICENSES/RustAudio-ogg-BSD-3-Clause.txt and THIRD_PARTY.md.
//
// The writer accumulates packets per logical stream and emits pages eagerly
// according to the reference rules:
//   - a page is emitted when its 255-segment table is full, or when the caller
//     marks a packet as EndPage / EndStream;
//   - a packet that does not fit is continued in the next page (continued flag);
//   - the page granule is the absgp of the last packet that *finishes* on it,
//     or -1 if no packet finishes there;
//   - the first page of each serial has BOS; EndStream marks EOS.
//
// This in-memory rewrite writes to an internal Buffer (`to_bytes`).

///|
/// Controls whether writing a packet ends a page or the whole logical stream.
pub(all) enum PacketWriteEndInfo {
  /// Normal packet; page is flushed only when full.
  NormalPacket
  /// Flush the current page after this packet (page continues, no EOS).
  EndPage
  /// Finish the logical stream: flush the page and set EOS.
  EndStream
}

///|
fn has_overflow(x : Int32?) -> Bool {
  match x {
    Some(_) => true
    None => false
  }
}

///|
priv struct CurPacket {
  data : Bytes
  absgp : Int64
}

///|
struct CurrentPageState {
  mut first_page : Bool
  mut sequence_num : UInt32
  mut segment_cnt : Int32
  lacing : Array[Int32]
  data : Array[CurPacket]
  mut pck_this_overflow_idx : Int32?
  mut pck_last_overflow_idx : Int32?
}

///|
fn new_page_state() -> CurrentPageState {
  {
    first_page: true,
    sequence_num: 0U,
    segment_cnt: 0,
    lacing: Array::make(255, 0),
    data: [],
    pck_this_overflow_idx: None,
    pck_last_overflow_idx: None,
  }
}

///|
fn write_slice(buf : Buffer, bytes : Bytes, start : Int32, end : Int32) -> Unit {
  let mut i = start
  while i < end {
    buf.write_byte(bytes[i])
    i = i + 1
  }
}

///|
fn page_header_for(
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
/// Writer for packets into one or more interleaved Ogg logical streams.
pub struct PacketWriter {
  serials : Array[UInt32]
  states : Array[CurrentPageState]
  ended : Array[Bool]
  mut recorded_error : String?
  out : Buffer
}

///|
/// Create an empty writer.
pub fn PacketWriter::new() -> PacketWriter {
  { serials: [], states: [], ended: [], recorded_error: None, out: Buffer(), }
}

///|
fn PacketWriter::find_state(self : PacketWriter, serial : UInt32) -> Int32 {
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
fn PacketWriter::state_index(self : PacketWriter, serial : UInt32) -> Int32 {
  let found = self.find_state(serial)
  if found >= 0 {
    return found
  }
  self.serials.push(serial)
  self.states.push(new_page_state())
  self.ended.push(false)
  self.serials.length() - 1
}

///|
/// Emit the current page of stream `idx`. `last_page` sets EOS.
fn PacketWriter::emit_page(
  self : PacketWriter,
  idx : Int32,
  last_page : Bool,
) -> Unit {
  let st = self.states[idx]
  let serial = self.serials[idx]
  let segment_cnt = st.segment_cnt
  let mut flags = 0
  if has_overflow(st.pck_last_overflow_idx) {
    flags = flags | 0x01
  }
  if st.first_page {
    flags = flags | 0x02
  }
  if last_page {
    flags = flags | 0x04
  }
  // Granule of the last packet that finishes on this page, else -1.
  let mut last_finishing_absgp = -1L
  let mut i = 0
  while i < st.data.length() {
    let is_last = i + 1 == st.data.length()
    if !(is_last && has_overflow(st.pck_this_overflow_idx)) {
      last_finishing_absgp = st.data[i].absgp
    }
    i = i + 1
  }
  // Build the page with a zero checksum first, then compute CRC over it and
  // prepend a header carrying the real checksum.
  let body = Buffer()
  body.write_bytesview(
    page_header_for(
      flags,
      last_finishing_absgp,
      serial,
      st.sequence_num,
      0U,
      segment_cnt,
    ).exact_view(),
  )
  let mut s = 0
  while s < segment_cnt {
    body.write_byte(st.lacing[s].to_byte())
    s = s + 1
  }
  let mut p = 0
  while p < st.data.length() {
    let pkt = st.data[p]
    let mut start = 0
    if p == 0 && has_overflow(st.pck_last_overflow_idx) {
      match st.pck_last_overflow_idx {
        Some(v) => start = v
        None => ()
      }
    }
    let mut end = pkt.data.length()
    if p + 1 == st.data.length() && has_overflow(st.pck_this_overflow_idx) {
      match st.pck_this_overflow_idx {
        Some(v) => end = v
        None => ()
      }
    }
    if start < 0 {
      start = 0
    }
    if end > pkt.data.length() {
      end = pkt.data.length()
    }
    if end > start {
      write_slice(body, pkt.data, start, end)
    }
    p = p + 1
  }
  let body_bytes = body.to_bytes()
  let crc = crc32(body_bytes.exact_view())
  let final_header = page_header_for(
    flags,
    last_finishing_absgp,
    serial,
    st.sequence_num,
    crc,
    segment_cnt,
  )
  self.out.write_bytesview(final_header.exact_view())
  write_slice(self.out, body_bytes, HEADER_SIZE, body_bytes.length())

  // Reset the page state (mirrors `PacketWriter::write_page` tail).
  self.states[idx].first_page = false
  self.states[idx].sequence_num = st.sequence_num + 1U
  self.states[idx].segment_cnt = 0
  if has_overflow(st.pck_this_overflow_idx) {
    let last = st.data[st.data.length() - 1]
    self.states[idx].data.clear()
    self.states[idx].data.push(last)
  } else {
    self.states[idx].data.clear()
  }
  self.states[idx].pck_last_overflow_idx = st.pck_this_overflow_idx
  self.states[idx].pck_this_overflow_idx = None
}

///|
/// Internal unchecked write, called only after the ended/error guards pass.
fn PacketWriter::write_packet_impl(
  self : PacketWriter,
  pck : Bytes,
  serial : UInt32,
  inf : PacketWriteEndInfo,
  absgp : Int64,
) -> Unit {
  let is_end_stream = match inf {
    EndStream => true
    _ => false
  }
  let is_normal = match inf {
    NormalPacket => true
    _ => false
  }
  let idx = self.state_index(serial)
  self.states[idx].data.push({ data: pck, absgp, })

  let cont_len = pck.length()
  let last_data_segment_size = cont_len % 255
  let needed_segments = cont_len / 255 + 1
  let mut segment_in_page_i = self.states[idx].segment_cnt
  let mut at_page_end = false
  let mut segment_i = 0
  while segment_i < needed_segments {
    at_page_end = false
    let lacing = self.states[idx].lacing
    if segment_i + 1 < needed_segments {
      lacing[segment_in_page_i] = 255
    } else {
      lacing[segment_in_page_i] = last_data_segment_size
    }
    self.states[idx].segment_cnt = segment_in_page_i + 1
    segment_in_page_i = (segment_in_page_i + 1) % 255
    if segment_in_page_i == 0 {
      if segment_i + 1 < needed_segments {
        // Page full, more segments of this packet still to come.
        self.states[idx].pck_this_overflow_idx = Some((segment_i + 1) * 255)
        self.emit_page(idx, false)
      } else {
        // Page full and this is the final segment needed.
        self.emit_page(idx, is_end_stream)
        self.states[idx].pck_this_overflow_idx = None
        self.states[idx].pck_last_overflow_idx = None
      }
      at_page_end = true
    }
    segment_i = segment_i + 1
  }
  if !is_normal && !at_page_end {
    self.emit_page(idx, is_end_stream)
    self.states[idx].pck_last_overflow_idx = None
  }
  if is_end_stream {
    self.ended[idx] = true
  }
}

///|
/// Record a sticky writer error (the first one wins) without raising.
fn PacketWriter::note_error(self : PacketWriter, message : String) -> Unit {
  match self.recorded_error {
    None => self.recorded_error = Some(message)
    Some(_) => ()
  }
}

///|
/// Write one packet to the logical stream `serial`, reporting protocol
/// errors.
///
/// `inf` forces a page flush (`EndPage`) or ends the logical stream
/// (`EndStream`, sets EOS). `absgp` is the packet's absolute granule
/// position; the page granule is derived from the last packet finishing on it.
///
/// Each logical stream is closed by `EndStream`: any later write to the same
/// serial (and any write after an earlier error) returns
/// `Err(InvalidData(...))`, records a sticky error on the writer and emits
/// no bytes. Other, still-open serials are unaffected. The legacy
/// `write_packet` entry point discards the `Result`; use this checked entry
/// point or inspect `error()` / `to_bytes_checked()`.
pub fn PacketWriter::write_packet_checked(
  self : PacketWriter,
  pck : Bytes,
  serial : UInt32,
  inf : PacketWriteEndInfo,
  absgp : Int64,
) -> Result[Unit, OggError] {
  match self.recorded_error {
    Some(msg) => return Err(InvalidData(msg))
    None => ()
  }
  let existing = self.find_state(serial)
  if existing >= 0 && self.ended[existing] {
    let msg = "packet written to logical stream " +
      serial.to_string() +
      " after EndStream"
    self.note_error(msg)
    return Err(InvalidData(msg))
  }
  self.write_packet_impl(pck, serial, inf, absgp)
  Ok(())
}

///|
/// Write one packet to the logical stream `serial`.
///
/// `inf` forces a page flush (`EndPage`) or ends the logical stream
/// (`EndStream`, sets EOS). `absgp` is the packet's absolute granule
/// position; the page granule is derived from the last packet finishing on it.
///
/// This compatibility entry point returns `Unit` so existing callers (for
/// example the MP4 writer) keep their signature. Protocol violations — a
/// write to a serial already closed by `EndStream`, or any write after an
/// earlier violation — are never appended: they record a sticky error that
/// can be observed through `error()` / `to_bytes_checked()`; new code should
/// prefer `write_packet_checked` and handle the returned error.
pub fn PacketWriter::write_packet(
  self : PacketWriter,
  pck : Bytes,
  serial : UInt32,
  inf : PacketWriteEndInfo,
  absgp : Int64,
) -> Unit {
  match self.write_packet_checked(pck, serial, inf, absgp) {
    Ok(_) => ()
    Err(_) => ()
  }
}

///|
/// First sticky protocol error recorded by this writer, or `None`.
pub fn PacketWriter::error(self : PacketWriter) -> String? {
  self.recorded_error
}

///|
/// True if this writer recorded a protocol error (e.g. writing after
/// `EndStream`).
pub fn PacketWriter::has_error(self : PacketWriter) -> Bool {
  match self.recorded_error {
    Some(_) => true
    None => false
  }
}

///|
/// True if `serial` has been closed by `EndStream`.
pub fn PacketWriter::is_ended(self : PacketWriter, serial : UInt32) -> Bool {
  let idx = self.find_state(serial)
  idx >= 0 && self.ended[idx]
}

///|
/// Checked form of `to_bytes`: returns the recorded protocol error, if any,
/// instead of silently returning a truncated/incorrect stream.
pub fn PacketWriter::to_bytes_checked(
  self : PacketWriter,
) -> Result[Bytes, OggError] {
  match self.recorded_error {
    Some(msg) => Err(InvalidData(msg))
    None => Ok(self.out.to_bytes())
  }
}

///|
/// The bytes written so far (all emitted pages). Protocol errors are not
/// signalled here for signature compatibility; inspect `error()` or use
/// `to_bytes_checked()` when writes may follow `EndStream`.
pub fn PacketWriter::to_bytes(self : PacketWriter) -> Bytes {
  self.out.to_bytes()
}

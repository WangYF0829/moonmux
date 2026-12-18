// Ogg packet writing state machine.
//
// Ported from RustAudio/ogg 0.9.1 `src/writing.rs`
// (PacketWriter / PacketWriteEndInfo) (BSD-3-Clause).
// Copyright (c) 2016-2017 est31 <MTest31@outlook.com> and contributors.
// Copyright (c) 2002-2015 Xiph.org Foundation.
// See reference/ogg-src/LICENSE and THIRD_PARTY.md.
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
  out : Buffer
}

///|
/// Create an empty writer.
pub fn PacketWriter::new() -> PacketWriter {
  { serials: [], states: [], out: Buffer(), }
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
/// Write one packet to the logical stream `serial`.
///
/// `inf` forces a page flush (`EndPage`) or ends the logical stream
/// (`EndStream`, sets EOS). `absgp` is the packet's absolute granule
/// position; the page granule is derived from the last packet finishing on it.
pub fn PacketWriter::write_packet(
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
}

///|
/// The bytes written so far (all emitted pages).
pub fn PacketWriter::to_bytes(self : PacketWriter) -> Bytes {
  self.out.to_bytes()
}

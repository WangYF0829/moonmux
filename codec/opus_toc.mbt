// Opus packet TOC parsing for packet duration (RFC 6716 §3.1, §3.2.5).
//
// This is what an Opus-in-MP4 muxer needs to fill stts / mdhd, and what the
// CLI needs to reject malformed Opus packets before remuxing.
//
// The frame-count byte of a != 0,2,3 packet (code 3) is laid out MSB-first in
// RFC 6716 Figure 5:
//
//     0
//     0 1 2 3 4 5 6 7
//    +-+-+-+-+-+-+-+-+
//    |v|p|     M     |
//    +-+-+-+-+-+-+-+-+
//
// So v = byte >> 7, p = (byte >> 6) & 1 and M = byte & 0x3F. (A previous
// implementation in this project's legacy version used `byte >> 2`, which
// reads M=3 as 16 (-> "exceeds 120 ms") and M=1..3 without the v/p bits as
// 0 (-> "zero frames"). A legal 60 ms Opus packet is commonly 3 x 20 ms with
// code 3, M=3; that was the acceptance failure this rewrite fixes.)

///|
fn opus_frame_samples_of_config(config : Int32) -> Int32 {
  if config <= 11 {
    // SILK NB/MB/WB: 10/20/40/60 ms.
    let k = config & 3
    if k == 3 {
      2880
    } else {
      480 << k
    }
  } else if config <= 15 {
    // Hybrid SWB/FB: 10/20 ms.
    480 << ((config - 12) & 1)
  } else {
    // CELT NB/WB/SWB/FB: 2.5/5/10/20 ms.
    120 << (config & 3)
  }
}

///|
/// Number of 48 kHz samples decoded from one Opus packet (before container
/// trimming by granule/pre-skip). Checks the RFC 6716 R5 limit: a packet's
/// audio duration must not exceed 120 ms (5760 samples).
pub fn opus_packet_samples(data : BytesView) -> Result[Int32, String] {
  if data.length() == 0 {
    return Err("empty Opus packet")
  }
  let toc = data[0].to_int()
  let config = (toc >> 3) & 0x1F
  let code = toc & 0x03
  let frame = opus_frame_samples_of_config(config)
  let frames = if code == 0 {
    1
  } else if code == 1 || code == 2 {
    2
  } else {
    if data.length() < 2 {
      return Err("Opus code 3 packet is missing its frame-count byte")
    }
    let b = data[1].to_int()
    let m = b & 0x3F
    if m == 0 {
      return Err("Opus code 3 packet signals zero frames (M=0)")
    }
    if m > 48 {
      return Err("Opus code 3 frame count exceeds the RFC maximum of 48")
    }
    m
  }
  let total = frame * frames
  if total > 5760 {
    return Err("Opus packet duration exceeds the RFC limit of 120 ms")
  }
  Ok(total)
}

///|
/// Whether a code-3 packet carries the Opus padding bit. Exposed for tests
/// and diagnostics; duration calculation itself does not need it.
pub fn opus_code3_padding_bit(data : BytesView) -> Bool? {
  if data.length() < 2 || (data[0].to_int() & 0x03) != 3 {
    return None
  }
  Some(((data[1].to_int() >> 6) & 1) == 1)
}

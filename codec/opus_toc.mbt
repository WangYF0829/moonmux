// Opus packet parsing and validation (RFC 6716 §3.1–§3.2, §3.4 [R1]–[R7]).
//
// This is what an Opus-in-MP4 muxer needs to fill stts / mdhd, and what the
// CLI needs to reject malformed Opus packets before remuxing. It validates
// the complete self-describing packet framing, not only the TOC duration:
//
//   * [R1] a packet is at least one byte;
//   * [R2] no frame (explicit or implicit) may exceed 1275 bytes;
//   * [R3] a code 1 packet's total length must be odd (two equal frames);
//   * [R4] a code 2 packet needs a complete first frame length field that
//     does not exceed the remaining bytes;
//   * [R5] a code 3 packet has 1..48 frames and at most 120 ms of audio;
//   * [R6] code 3 padding: the encoded padding length plus the padding bytes
//     (P) must be no more than N - 2, and CBR payload bytes must be an exact
//     multiple of the frame count;
//   * [R7] code 3 VBR: the M - 1 explicit frame lengths must fit before the
//     padding and their total (plus the implicit last frame) must fit in the
//     remaining bytes.
//
// The rules mirror the vendored decoder's `parse_opus_packet`
// (vendor/moonopus/opus_packet.mbt) so `remux` and `to-wav` agree on which
// packets are well formed.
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
/// Decode one RFC 6716 §3.2.1 frame length field at `pos`, bounded by `end`.
/// Returns `(frame_length, bytes_consumed)`.
fn decode_opus_frame_length(
  data : BytesView,
  pos : Int32,
  end : Int32,
) -> Result[(Int32, Int32), String] {
  if pos >= end {
    return Err("truncated frame length")
  }
  let b1 = data[pos].to_int()
  if b1 < 252 {
    return Ok((b1, 1))
  }
  if end - pos < 2 {
    return Err("frame length needs a second byte")
  }
  let b2 = data[pos + 1].to_int()
  // 252..255 + second byte: max 255*4+255 = 1275.
  Ok((b2 * 4 + b1, 2))
}

///|
/// Validate one Opus packet (RFC 6716 §3.1–§3.2, including §3.4 constraints
/// [R1]–[R7]) and return its duration in 48 kHz samples (the sum of all frame
/// durations, before any container trimming by granule/pre-skip).
///
/// A packet whose duration exceeds 120 ms (5760 samples) is rejected. Zero-
/// length frames (DTX) are structurally legal and contribute their TOC frame
/// duration; callers that cannot decode them reject them separately.
pub fn opus_packet_samples(data : BytesView) -> Result[Int32, String] {
  let n = data.length()
  if n == 0 {
    return Err("malformed Opus packet [R1]: empty packet")
  }
  let toc = data[0].to_int()
  let config = (toc >> 3) & 0x1F
  let code = toc & 0x03
  let frame = opus_frame_samples_of_config(config)
  let total = if code == 0 {
    // §3.2.2: TOC is followed by the single frame (N - 1 bytes).
    let flen = n - 1
    if flen > 1275 {
      return Err(
        "malformed Opus packet [R2]: implicit frame exceeds 1275 bytes",
      )
    }
    frame
  } else if code == 1 {
    // §3.2.3: two frames of (N - 1) / 2 bytes; [R3] N must be odd.
    if n % 2 == 0 {
      return Err("malformed Opus packet [R3]: code 1 packet length must be odd")
    }
    let half = (n - 1) / 2
    if half > 1275 {
      return Err(
        "malformed Opus packet [R2]: implicit frame exceeds 1275 bytes",
      )
    }
    frame * 2
  } else if code == 2 {
    // §3.2.4: explicit first frame length, second frame is the remainder.
    if n < 2 {
      return Err(
        "malformed Opus packet [R4]: code 2 packet too short for a frame length",
      )
    }
    let (n1, used) = match decode_opus_frame_length(data, 1, n) {
      Ok(v) => v
      Err(e) => return Err("malformed Opus packet [R4]: " + e)
    }
    let rest = n - 1 - used
    if n1 > rest {
      return Err(
        "malformed Opus packet [R4]: first frame length exceeds remaining bytes",
      )
    }
    let second = rest - n1
    if second > 1275 {
      return Err(
        "malformed Opus packet [R2]: implicit frame exceeds 1275 bytes",
      )
    }
    frame * 2
  } else {
    // §3.2.5: code 3 — frame count byte (v|p|M), optional padding length,
    // then CBR or VBR frame data.
    if n < 2 {
      return Err(
        "malformed Opus packet [R6]: code 3 packet needs a frame-count byte",
      )
    }
    let fcb = data[1].to_int()
    let is_vbr = (fcb & 0x80) != 0
    let has_padding = (fcb & 0x40) != 0
    let m = fcb & 0x3F
    if m == 0 {
      return Err("malformed Opus packet [R5]: zero frames (frame count M=0)")
    }
    if m > 48 {
      return Err(
        "malformed Opus packet [R5]: frame count exceeds the RFC maximum of 48",
      )
    }
    if m * frame > 5760 {
      return Err(
        "malformed Opus packet [R5]: packet duration exceeds the RFC limit of 120 ms",
      )
    }
    let mut pos = 2
    let mut padding_bytes = 0
    if has_padding {
      if pos >= n {
        return Err("malformed Opus packet [R6]: missing padding length")
      }
      let first = data[pos].to_int()
      pos = pos + 1
      if first < 255 {
        padding_bytes = first
      } else {
        if pos >= n {
          return Err(
            "malformed Opus packet [R6]: missing second padding length byte",
          )
        }
        padding_bytes = 254 + data[pos].to_int()
        pos = pos + 1
      }
      // [R6]: P = padding-length bytes + trailing padding bytes <= N - 2.
      if pos - 2 + padding_bytes > n - 2 {
        return Err("malformed Opus packet [R6]: padding exceeds packet bounds")
      }
    }
    let content_end = n - padding_bytes
    if is_vbr {
      // [R7]: M - 1 explicit frame lengths, then frame data; the last frame
      // takes the remaining bytes before the padding.
      let mut sum = 0
      let mut i = 1
      while i < m {
        let (len, used) = match
          decode_opus_frame_length(data, pos, content_end) {
          Ok(v) => v
          Err(e) => return Err("malformed Opus packet [R7]: " + e)
        }
        pos = pos + used
        sum = sum + len
        i = i + 1
      }
      if sum > content_end - pos {
        return Err(
          "malformed Opus packet [R7]: explicit frame lengths exceed packet",
        )
      }
      let last = content_end - pos - sum
      if last > 1275 {
        return Err(
          "malformed Opus packet [R2]: implicit frame exceeds 1275 bytes",
        )
      }
      m * frame
    } else {
      // [R6]: CBR payload (N - 2 - P) must be an exact multiple of M; each
      // frame no larger than 1275 bytes.
      let r = content_end - pos
      if r % m != 0 {
        return Err(
          "malformed Opus packet [R6]: CBR payload is not a multiple of the frame count",
        )
      }
      let flen = r / m
      if flen > 1275 {
        return Err(
          "malformed Opus packet [R2]: implicit frame exceeds 1275 bytes",
        )
      }
      m * frame
    }
  }
  if total > 5760 {
    return Err(
      "malformed Opus packet [R5]: packet duration exceeds the RFC limit of 120 ms",
    )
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

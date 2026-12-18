// Error-path and edge-case tests for the WAV reader.
//
// Every malformed input is assembled from explicit RIFF chunks with small
// byte-building helpers, so the test states exactly which header field is
// wrong. Expected errors are the port's typed `WavError` variants that mirror
// hound's checks in reference/hound-src/src/read.rs; the comments note the
// hound behaviour or the deliberate deviation.

///|
fn le16(v : Int32) -> Bytes {
  let buf = Buffer(capacity=2)
  buf.write_byte((v & 0xFF).to_byte())
  buf.write_byte(((v >> 8) & 0xFF).to_byte())
  buf.to_bytes()
}

///|
fn le24(v : Int32) -> Bytes {
  let buf = Buffer(capacity=3)
  buf.write_byte((v & 0xFF).to_byte())
  buf.write_byte(((v >> 8) & 0xFF).to_byte())
  buf.write_byte(((v >> 16) & 0xFF).to_byte())
  buf.to_bytes()
}

///|
fn le32(v : Int32) -> Bytes {
  let buf = Buffer(capacity=4)
  buf.write_byte((v & 0xFF).to_byte())
  buf.write_byte(((v >> 8) & 0xFF).to_byte())
  buf.write_byte(((v >> 16) & 0xFF).to_byte())
  buf.write_byte(((v >> 24) & 0xFF).to_byte())
  buf.to_bytes()
}

///|
fn concat(parts : Array[Bytes]) -> Bytes {
  let mut n = 0
  let mut i = 0
  while i < parts.length() {
    n = n + parts[i].length()
    i = i + 1
  }
  let buf = Buffer(capacity=n)
  i = 0
  while i < parts.length() {
    buf.write_bytesview(parts[i].exact_view())
    i = i + 1
  }
  buf.to_bytes()
}

///|
/// One RIFF chunk: fourcc, u32 length, payload, and a zero pad byte when the
/// payload length is odd (RIFF rule).
fn chunk(tag : Bytes, payload : Bytes) -> Bytes {
  let pad = if payload.length() % 2 == 1 { b"\x00" } else { b"" }
  concat([tag, le32(payload.length()), payload, pad])
}

///|
/// `RIFF` + size + `WAVE` + body, with a correct size field.
fn wrap_riff(body : Bytes) -> Bytes {
  concat([b"RIFF", le32(4 + body.length()), b"WAVE", body])
}

///|
/// A 16-byte WAVEFORMAT base: tag, channels, rate, byte rate, block align,
/// bits per sample.
fn fmt_base(
  tag : Int32,
  channels : Int32,
  sample_rate : Int32,
  byte_rate : Int32,
  block_align : Int32,
  bits : Int32,
) -> Bytes {
  concat([
    le16(tag),
    le16(channels),
    le32(sample_rate),
    le32(byte_rate),
    le16(block_align),
    le16(bits),
  ])
}

///|
/// KSDATAFORMAT_SUBTYPE_PCM in WAVEFORMATEXTENSIBLE byte order.
fn guid_pcm() -> Bytes {
  b"\x01\x00\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x71"
}

///|
/// KSDATAFORMAT_SUBTYPE_IEEE_FLOAT in WAVEFORMATEXTENSIBLE byte order.
fn guid_float() -> Bytes {
  b"\x03\x00\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x71"
}

///|
/// A 40-byte WAVE_FORMAT_EXTENSIBLE fmt payload. `container_bits` is the
/// base `wBitsPerSample`; `valid_bits` is `wValidBitsPerSample`.
fn ext_fmt(
  channels : Int32,
  sample_rate : Int32,
  byte_rate : Int32,
  block_align : Int32,
  container_bits : Int32,
  valid_bits : Int32,
  mask : Int32,
  guid : Bytes,
) -> Bytes {
  concat([
    fmt_base(
      0xFFFE, channels, sample_rate, byte_rate, block_align, container_bits,
    ),
    le16(22),
    le16(valid_bits),
    le32(mask),
    guid,
  ])
}

///|
/// A 16-byte plain PCM (tag 1) mono 16-bit header at 44100 Hz.
fn pcm16_fmt() -> Bytes {
  fmt_base(1, 1, 44100, 88200, 2, 16)
}

///|
/// The four hound samples [2, -3, 5, -7] as 16-bit little-endian bytes.
fn pcm16_data() -> Bytes {
  concat([le16(2), le16(-3), le16(5), le16(-7)])
}

///|
fn valid_pcm16_file() -> Bytes {
  wrap_riff(concat([chunk(b"fmt ", pcm16_fmt()), chunk(b"data", pcm16_data())]))
}

///|
/// Build a file with the canonical PCM16 mono header and mutate its RIFF size
/// field to `riff_size`.
fn pcm16_with_riff_size(riff_size : Int32) -> Bytes {
  concat([
    b"RIFF",
    le32(riff_size),
    b"WAVE",
    chunk(b"fmt ", pcm16_fmt()),
    chunk(b"data", pcm16_data()),
  ])
}

///|
test "error: input shorter than the RIFF header reports Truncated at the failing field" {
  // hound's read_4_bytes / read_le_u32 fail with an IO error at the first
  // field that runs past EOF; the slice port reports the same offset.
  assert_eq(parse_err(b""), @wav.WavError::Truncated(0))
  assert_eq(parse_err(b"RIF"), @wav.WavError::Truncated(0))
  assert_eq(parse_err(b"RIFF"), @wav.WavError::Truncated(4))
  assert_eq(parse_err(b"RIFF\x00\x00\x00\x00"), @wav.WavError::Truncated(8))
  assert_eq(parse_err(b"RIFF\x00\x00\x00\x00WAV"), @wav.WavError::Truncated(8))
  assert_eq(
    parse_err(b"RIFF\x00\x00\x00\x00WAVE"),
    @wav.WavError::MissingDataChunk,
  )
}

///|
test "error: bad RIFF / WAVE tags" {
  assert_eq(
    parse_err(concat([b"RIFX", le32(4), b"WAVE"])),
    @wav.WavError::BadRiffTag,
  )
  assert_eq(
    parse_err(concat([b"riff", le32(4), b"WAVE"])),
    @wav.WavError::BadRiffTag,
  )
  assert_eq(
    parse_err(concat([b"RIFF", le32(4), b"WAVX"])),
    @wav.WavError::BadWaveTag,
  )
  assert_eq(
    parse_err(concat([b"RIFF", le32(4), b"AVI "])),
    @wav.WavError::BadWaveTag,
  )
}

///|
test "error: missing fmt chunk (data first, or only unknown chunks)" {
  // hound: read_until_data returns "missing fmt chunk" when data comes first.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([chunk(b"data", pcm16_data()), chunk(b"fmt ", pcm16_fmt())]),
      ),
    ),
    @wav.WavError::MissingFmtChunk,
  )
  // No chunks at all after WAVE: EOF while waiting for data.
  assert_eq(
    parse_err(concat([b"RIFF", le32(4), b"WAVE"])),
    @wav.WavError::MissingDataChunk,
  )
  // fmt present, data absent.
  assert_eq(
    parse_err(wrap_riff(chunk(b"fmt ", pcm16_fmt()))),
    @wav.WavError::MissingDataChunk,
  )
  // Unknown chunks only, then EOF, still no data and no fmt.
  assert_eq(
    parse_err(wrap_riff(chunk(b"junk", b"1234"))),
    @wav.WavError::MissingDataChunk,
  )
}

///|
test "error: truncated chunk headers, fmt payload, unknown payload and data payload" {
  // 4 bytes left after WAVE: too short for an 8-byte chunk header.
  assert_eq(
    parse_err(concat([b"RIFF", le32(4), b"WAVE", b"fmt ", le32(16)])),
    @wav.WavError::Truncated(20),
  )
  // 6 bytes of a chunk header.
  assert_eq(
    parse_err(concat([b"RIFF", le32(8), b"WAVE", b"JUNK", b"\x05\x00"])),
    @wav.WavError::Truncated(12),
  )
  // Unknown chunk declares 100 bytes, only 3 are physically present.
  assert_eq(
    parse_err(
      concat([b"RIFF", le32(11), b"WAVE", b"JUNK", le32(100), b"\x01\x02\x03"]),
    ),
    @wav.WavError::Truncated(20),
  )
  // A complete fmt header but no fmt payload bytes.
  assert_eq(
    parse_err(concat([b"RIFF", le32(12), b"WAVE", b"fmt ", le32(16)])),
    @wav.WavError::Truncated(20),
  )
  // Declared data length (8) exceeds the 4 physical payload bytes.
  let truncated_data = concat([
    b"RIFF",
    le32(40),
    b"WAVE",
    chunk(b"fmt ", pcm16_fmt()),
    b"data",
    le32(8),
    b"\x01\x02\x03\x04",
  ])
  assert_eq(parse_err(truncated_data), @wav.WavError::Truncated(44))
  // A physically truncation of a valid file fails closed as well. Hound's
  // streaming reader accepts the header and only fails while iterating
  // samples; the whole-file port reports the missing bytes up front.
  let valid = valid_pcm16_file()
  assert_eq(
    parse_err(valid[:valid.length() - 4].to_owned()),
    @wav.WavError::Truncated(44),
  )
}

///|
test "error: fmt chunk size below 16" {
  assert_eq(
    parse_err(
      wrap_riff(
        concat([chunk(b"fmt ", b"\x01\x00\x01\x00"), chunk(b"data", b"")]),
      ),
    ),
    @wav.WavError::InvalidFmtChunkSize(4),
  )
  // 15 bytes is still below the 16-byte WAVEFORMAT minimum.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", pcm16_fmt()[:15].to_owned()),
          chunk(b"data", pcm16_data()),
        ]),
      ),
    ),
    @wav.WavError::InvalidFmtChunkSize(15),
  )
}

///|
test "error: zero channels, zero bits, non-multiple-of-8 bits" {
  // Zero channels is checked before everything else (hound: "file contains
  // zero channels").
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 0, 44100, 0, 0, 16)),
          chunk(b"data", b""),
        ]),
      ),
    ),
    @wav.WavError::ZeroChannels,
  )
  // bits = 0: bits % 8 == 0 so hound reaches its dedicated zero check.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 44100, 88200, 2, 0)),
          chunk(b"data", b""),
        ]),
      ),
    ),
    @wav.WavError::ZeroBitsPerSample,
  )
  // bits = 12 is not a multiple of 8; the byte-rate is consistent so the
  // dedicated hound check triggers.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 44100, 176400, 4, 12)),
          chunk(b"data", b""),
        ]),
      ),
    ),
    @wav.WavError::BitsNotMultipleOf8(12),
  )
}

///|
test "error: bits per sample may not exceed the block_align/channels container" {
  // 24 bits claimed in a 2-byte container (block_align 2, one channel).
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 44100, 88200, 2, 24)),
          chunk(b"data", b""),
        ]),
      ),
    ),
    @wav.WavError::SampleBitsExceedContainer(24, 16),
  )
  // block_align smaller than channels gives bytes_per_sample 0; hound then
  // rejects because bits > 0. (channels 2, block_align 1, bits 8.)
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 2, 44100, 44100, 1, 8)),
          chunk(b"data", b""),
        ]),
      ),
    ),
    @wav.WavError::SampleBitsExceedContainer(8, 0),
  )
}

///|
test "error: inconsistent nAvgBytesPerSec (including the u32 overflow case)" {
  // Off by one.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 44100, 88201, 2, 16)),
          chunk(b"data", pcm16_data()),
        ]),
      ),
    ),
    @wav.WavError::InconsistentFmtChunk,
  )
  // hound uses a checked u32 multiply: block_align * sample_rate overflowing
  // u32 is rejected even if the stored byte rate wraps to the low 32 bits.
  // 65535 * 70000 = 4,587,450,000 > 2^32 - 1.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 70000, 0, 65535, 8)),
          chunk(b"data", b""),
        ]),
      ),
    ),
    @wav.WavError::InconsistentFmtChunk,
  )
}

///|
test "error: unsupported sample rates (zero and above Int range)" {
  // Hound stores the u32 and (with a matching zero byte rate) would accept
  // rate 0. This port rejects it so a parsed file is always writable.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 0, 0, 2, 16)),
          chunk(b"data", pcm16_data()),
        ]),
      ),
    ),
    @wav.WavError::InvalidSampleRate(0L),
  )
  // 2^31: block_align 1 * rate 2^31 = 0x80000000 fits u32, so the byte-rate
  // check passes, but the value does not fit MoonBit's signed 32-bit Int.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, -2147483648, -2147483648, 1, 8)),
          chunk(b"data", b"\x80"),
        ]),
      ),
    ),
    @wav.WavError::InvalidSampleRate(2147483648L),
  )
}

///|
test "error: unsupported format tags (ADPCM=2, ALAW=6, MP3=0x0055, 0)" {
  let data = pcm16_data()
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(2, 1, 44100, 88200, 2, 16)),
          chunk(b"data", data),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedFormatTag(2),
  )
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(6, 1, 44100, 88200, 2, 16)),
          chunk(b"data", data),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedFormatTag(6),
  )
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(0x0055, 1, 44100, 88200, 2, 16)),
          chunk(b"data", data),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedFormatTag(0x0055),
  )
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(0, 1, 44100, 88200, 2, 16)),
          chunk(b"data", data),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedFormatTag(0),
  )
}

///|
test "error: PCM fmt chunk sizes other than 16/18/40" {
  // 20-byte PCM fmt payload.
  let payload20 = concat([pcm16_fmt(), b"\x00\x00\x00\x00"])
  assert_eq(
    parse_err(
      wrap_riff(
        concat([chunk(b"fmt ", payload20), chunk(b"data", pcm16_data())]),
      ),
    ),
    @wav.WavError::UnsupportedFmtChunkSize(20),
  )
  // 14 bytes would be caught by the < 16 check, not this one.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", pcm16_fmt()[:14].to_owned()),
          chunk(b"data", pcm16_data()),
        ]),
      ),
    ),
    @wav.WavError::InvalidFmtChunkSize(14),
  )
}

///|
test "error: WAVEFORMATEX PCM rejects 32 bits, and non-PCMEXT layouts are rejected" {
  // 18-byte PCM WAVEFORMATEX with 32 bits: hound rejects ("bits per sample is
  // not 8 or 16"; it allows 8/16/24 only inside a WAVEFORMATEX PCM header).
  let pcm_ex32 = concat([fmt_base(1, 1, 44100, 176400, 4, 32), le16(0)])
  assert_eq(
    parse_err(
      wrap_riff(
        concat([chunk(b"fmt ", pcm_ex32), chunk(b"data", b"\x00\x00\x00\x00")]),
      ),
    ),
    @wav.WavError::UnsupportedPcmBits(32),
  )
  // 18-byte PCM WAVEFORMATEX with 24 bits is accepted (see positive test).
  // A 16-byte PCMWAVEFORMAT may carry 32 bits (ced, below).
  // PCM 16-byte header with 40 bits in a 5-byte container: hound parses the
  // header, then cannot decode; this port rejects it at parse time.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 8000, 40000, 5, 40)),
          chunk(b"data", b"\x00\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedSampleBits(40),
  )
  // PCM 16-byte header with 32 bits in an 8-byte container: no decoder in
  // hound or this port for that layout.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 1, 8000, 64000, 8, 32)),
          chunk(b"data", b"\x00\x00\x00\x00\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedContainerLayout(32, 8),
  )
}

///|
test "error: IEEE float fmt chunk validation" {
  // 20-byte IEEE float fmt payload: hound only allows 16 or 18.
  let float_ex20 = concat([
    fmt_base(3, 1, 44100, 176400, 4, 32),
    b"\x00\x00\x00\x00",
  ])
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", float_ex20),
          chunk(b"data", b"\x00\x00\x00\x00\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedFmtChunkSize(20),
  )
  // 18-byte WAVEFORMATEX with a non-zero cbSize is rejected for float.
  let float_ex18_bad = concat([fmt_base(3, 1, 44100, 176400, 4, 32), le16(2)])
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", float_ex18_bad),
          chunk(b"data", b"\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnexpectedWaveFormatExSize(2),
  )
  // Float tag with 16 bits: hound only supports 32 (this port also 64).
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(3, 1, 8000, 16000, 2, 16)),
          chunk(b"data", b"\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedFloatBits(16),
  )
  // 64 bits in a 4-byte container exceeds the container capacity first.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(3, 1, 8000, 32000, 4, 64)),
          chunk(b"data", b"\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::SampleBitsExceedContainer(64, 32),
  )
}

///|
test "error: EXTENSIBLE fmt chunk must be at least 40 bytes" {
  let fmt39 = ext_fmt(1, 8000, 32000, 4, 32, 32, 1, guid_pcm())[:39].to_owned()
  assert_eq(
    parse_err(
      wrap_riff(
        concat([chunk(b"fmt ", fmt39), chunk(b"data", b"\x00\x00\x00\x00")]),
      ),
    ),
    @wav.WavError::UnsupportedExtensibleFmtSize(39),
  )
  // 16 bytes with the EXTENSIBLE tag: base fields are fine, then size check.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(0xFFFE, 1, 8000, 32000, 4, 32)),
          chunk(b"data", b"\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedExtensibleFmtSize(16),
  )
}

///|
test "error: EXTENSIBLE cbSize must be 22 and SubFormat GUID must be known" {
  // cbSize = 0 instead of 22 (still a 40-byte payload).
  let bad_cb = concat([
    fmt_base(0xFFFE, 1, 8000, 32000, 4, 32),
    le16(0),
    le16(32),
    le32(1),
    guid_pcm(),
  ])
  assert_eq(
    parse_err(
      wrap_riff(
        concat([chunk(b"fmt ", bad_cb), chunk(b"data", b"\x00\x00\x00\x00")]),
      ),
    ),
    @wav.WavError::UnexpectedExtensibleCbSize(0),
  )
  // cbSize = 23.
  let bad_cb23 = concat([
    fmt_base(0xFFFE, 1, 8000, 32000, 4, 32),
    le16(23),
    le16(32),
    le32(1),
    guid_pcm(),
  ])
  assert_eq(
    parse_err(
      wrap_riff(
        concat([chunk(b"fmt ", bad_cb23), chunk(b"data", b"\x00\x00\x00\x00")]),
      ),
    ),
    @wav.WavError::UnexpectedExtensibleCbSize(23),
  )
  // Only the first GUID byte is wrong: the full 16-byte GUID is compared.
  let bad_guid = b"\x02\x00\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x71"
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", ext_fmt(1, 8000, 32000, 4, 32, 32, 1, bad_guid)),
          chunk(b"data", b"\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedSubFormat,
  )
  // A suffix difference deep inside the GUID must also be rejected (hound
  // compares all 16 bytes).
  let bad_suffix = b"\x01\x00\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x72"
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", ext_fmt(1, 8000, 32000, 4, 32, 32, 1, bad_suffix)),
          chunk(b"data", b"\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedSubFormat,
  )
}

///|
test "error: EXTENSIBLE valid bits must fit the container and be a supported depth" {
  // valid_bits 40 in a 32-bit container. Hound only checks wBitsPerSample
  // before the override; this port also checks the effective value.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", ext_fmt(1, 8000, 32000, 4, 32, 40, 1, guid_pcm())),
          chunk(b"data", b"\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::SampleBitsExceedContainer(40, 32),
  )
  // valid_bits 20 (multiple of 8, within the container) has no decoder.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", ext_fmt(1, 8000, 32000, 4, 32, 20, 1, guid_pcm())),
          chunk(b"data", b"\x00\x00\x00\x00\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedSampleBits(20),
  )
  // A FLOAT GUID with 24 valid bits is likewise unsupported (float accepts
  // 32 and 64 only).
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", ext_fmt(1, 8000, 32000, 4, 32, 24, 1, guid_float())),
          chunk(b"data", b"\x00\x00\x00\x00\x00\x00\x00\x00"),
        ]),
      ),
    ),
    @wav.WavError::UnsupportedSampleBits(24),
  )
}

///|
test "error: fact chunk must hold a 4-byte sample count and be physically present" {
  // fact length 2.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fact", b"\x01\x00"),
          chunk(b"fmt ", pcm16_fmt()),
          chunk(b"data", pcm16_data()),
        ]),
      ),
    ),
    @wav.WavError::InvalidFactChunkSize(2),
  )
  // fact length 0.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fact", b""),
          chunk(b"fmt ", pcm16_fmt()),
          chunk(b"data", pcm16_data()),
        ]),
      ),
    ),
    @wav.WavError::InvalidFactChunkSize(0),
  )
  // fact declares 4 bytes, only 2 are physically present.
  let truncated_fact = concat([
    b"RIFF",
    le32(27),
    b"WAVE",
    b"fact",
    le32(4),
    b"\x01\x00",
  ])
  assert_eq(parse_err(truncated_fact), @wav.WavError::Truncated(20))
}

///|
test "error: data chunk length must be a whole number of samples and channels" {
  // 16-bit mono, 7 data bytes: 7 / 2 = 3 samples with 1 trailing byte.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", pcm16_fmt()),
          chunk(b"data", b"\x01\x02\x03\x04\x05\x06\x07"),
        ]),
      ),
    ),
    @wav.WavError::DataNotMultipleOfSampleSize,
  )
  // 16-bit stereo, 6 data bytes: 3 sample values for 2 channels.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 2, 44100, 176400, 4, 16)),
          chunk(b"data", b"\x01\x02\x03\x04\x05\x06"),
        ]),
      ),
    ),
    @wav.WavError::DataNotMultipleOfChannels,
  )
  // 8-bit stereo, 3 data bytes: 3 values for 2 channels.
  assert_eq(
    parse_err(
      wrap_riff(
        concat([
          chunk(b"fmt ", fmt_base(1, 2, 8000, 16000, 2, 8)),
          chunk(b"data", b"\x80\x80\x80"),
        ]),
      ),
    ),
    @wav.WavError::DataNotMultipleOfChannels,
  )
}

///|
test "error: malformed inputs never panic (typed errors for every bad buffer)" {
  // A deterministic collection of corrupted buffers: every one must return a
  // typed error, and parse must not abort or hang. Sizes stay tiny.
  let mut seed = 12345
  let mut i = 0
  while i < 64 {
    seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
    let n = seed % 100
    let buf = Buffer(capacity=n)
    let mut j = 0
    while j < n {
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
      buf.write_byte(((seed >> 8) & 0xFF).to_byte())
      j = j + 1
    }
    let blob = buf.to_bytes()
    match @wav.WavFile::parse(blob) {
      Ok(_) => () // random bytes might in principle form a valid tiny WAV
      Err(e) => assert_true(e.describe().length() > 0)
    }
    i = i + 1
  }
  // Mutations of a valid header at every byte offset must all be handled
  // without a crash: either a typed error, a valid parse with a different
  // header, or (for data bytes) the original value flipped.
  let valid = valid_pcm16_file()
  let mut k = 0
  while k < valid.length() {
    let mutated = concat([
      valid[:k].to_owned(),
      b"\xff",
      valid[k + 1:].to_owned(),
    ])
    match @wav.WavFile::parse(mutated) {
      Ok(_) => ()
      Err(e) => assert_true(e.describe().length() > 0)
    }
    k = k + 1
  }
}

///|
test "error: WavError::describe is non-empty and specific" {
  assert_eq(
    @wav.WavError::ZeroChannels.describe(),
    "file contains zero channels",
  )
  assert_eq(@wav.WavError::BadRiffTag.describe(), "no RIFF tag found")
  assert_eq(
    @wav.WavError::SampleBitsExceedContainer(24, 16).describe(),
    "bits per sample 24 exceeds the container size of 16 bits",
  )
  assert_eq(
    @wav.WavError::Truncated(44).describe(),
    "unexpected end of input while reading at byte offset 44",
  )
  assert_eq(
    @wav.WavError::UnsupportedFormatTag(2).describe(),
    "unsupported format tag 2",
  )
  assert_true(@wav.WavError::InvalidSampleFormat.describe().length() > 0)
}

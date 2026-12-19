// Whitebox tests for codec metadata: real fixture coverage + malformed cases +
// encode/decode round trips.

///|
fn wbtest_opus_packets() -> Array[@ogg.Packet] raise {
  let data = @fs.read_file_to_bytes("testdata/ogg/opus_sample.opus")
  let pages = match @ogg.parse_pages(data.exact_view()) {
    Ok(v) => v
    Err(e) => abort("parse opus_sample: " + e.describe())
  }
  match @ogg.packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort("packets opus_sample: " + e.describe())
  }
}

///|
fn wbtest_vorbis_packets() -> Array[@ogg.Packet] raise {
  let data = @fs.read_file_to_bytes("testdata/ogg/vorbis_sample.ogg")
  let pages = match @ogg.parse_pages(data.exact_view()) {
    Ok(v) => v
    Err(e) => abort("parse vorbis_sample: " + e.describe())
  }
  match @ogg.packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort("packets vorbis_sample: " + e.describe())
  }
}

///|
fn make_opus_head_bytes(
  version : Int32,
  channels : Int32,
  pre_skip : Int32,
  rate : Int32,
  gain : Int32,
  family : Int32,
) -> Bytes {
  let b = Buffer()
  b.write_bytesview(b"OpusHead".exact_view())
  b.write_byte(version.to_byte())
  b.write_byte(channels.to_byte())
  b.write_byte((pre_skip & 0xFF).to_byte())
  b.write_byte(((pre_skip >> 8) & 0xFF).to_byte())
  b.write_uint_le(rate.reinterpret_as_uint())
  b.write_byte((gain & 0xFF).to_byte())
  b.write_byte(((gain >> 8) & 0xFF).to_byte())
  b.write_byte(family.to_byte())
  b.to_bytes()
}

///|
test "real fixture: OpusHead fields" {
  let packets = wbtest_opus_packets()
  assert_eq(packets.length(), 303)
  match parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(Opus(h))) => {
      assert_eq(h.version, 1)
      assert_eq(h.channels, 1)
      assert_eq(h.pre_skip, 312)
      assert_eq(h.input_sample_rate, 48000U)
      assert_eq(h.output_gain, 0)
      assert_eq(h.mapping_family, 0)
      assert_eq(h.stream_count, 1)
      assert_eq(h.coupled_count, 0)
      assert_eq(h.channel_mapping.length(), 1)
      assert_eq(h.channel_mapping[0], 0)
    }
    Ok(None) => abort("OpusHead not recognized")
    Ok(Some(Vorbis(_))) => abort("wrong codec")
    Err(e) => abort("OpusHead parse error: " + e.describe())
  }
  match parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(h)) => {
      assert_eq(h.codec_name(), "Opus")
      assert_eq(h.channels(), 1)
      assert_eq(h.sample_rate(), 48000U)
      assert_eq(h.pre_skip(), 312)
      assert_true(h.is_opus())
    }
    _ => abort("AudioHeader dispatch failed")
  }
}

///|
test "real fixture: OpusTags fields and byte-exact re-encode" {
  let packets = wbtest_opus_packets()
  match parse_opus_tags(packets[1].data.exact_view()) {
    Ok(tags) => {
      assert_eq(tags.vendor, "Lavf61.7.100")
      assert_eq(tags.comments.length(), 1)
      assert_eq(tags.comments[0], "encoder=Lavc61.19.100 libopus")
      match encode_opus_tags(tags) {
        Ok(bytes) => assert_true(bytes.equal(packets[1].data))
        Err(e) => abort("encode_opus_tags: " + e.describe())
      }
    }
    Err(e) => abort("OpusTags parse: " + e.describe())
  }
}

///|
test "real fixture: Vorbis ID header fields" {
  let packets = wbtest_vorbis_packets()
  assert_eq(packets.length(), 48)
  match parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(Vorbis(h))) => {
      assert_eq(h.channels, 2)
      assert_eq(h.sample_rate, 44100U)
      assert_eq(h.blocksize_0, 256)
      assert_eq(h.blocksize_1, 2048)
    }
    Ok(None) => abort("Vorbis ID not recognized")
    Ok(Some(Opus(_))) => abort("wrong codec")
    Err(e) => abort("Vorbis ID parse: " + e.describe())
  }
  match parse_audio_header(packets[0].data.exact_view()) {
    Ok(Some(h)) => {
      assert_eq(h.codec_name(), "Vorbis")
      assert_eq(h.channels(), 2)
      assert_eq(h.sample_rate(), 44100U)
      assert_eq(h.pre_skip(), 0)
      assert_true(!h.is_opus())
    }
    _ => abort("AudioHeader dispatch failed")
  }
}

///|
test "real fixture: Vorbis comment fields and byte-exact re-encode" {
  let packets = wbtest_vorbis_packets()
  match parse_vorbis_comment(packets[1].data.exact_view()) {
    Ok(comments) => {
      assert_eq(
        comments.vendor,
        "Xiph.Org libVorbis I 20200704 (Reducing Environment)",
      )
      assert_eq(comments.comments.length(), 1)
      assert_eq(comments.comments[0], "ENCODER=libsndfile")
      match encode_vorbis_comment(comments) {
        Ok(bytes) => assert_true(bytes.equal(packets[1].data))
        Err(e) => abort("encode_vorbis_comment: " + e.describe())
      }
    }
    Err(e) => abort("Vorbis comment parse: " + e.describe())
  }
}

///|
test "OpusHead: version, channel count and mapping validation" {
  // Version 16 is invalid per RFC 7845.
  let bad_ver = make_opus_head_bytes(16, 1, 0, 48000, 0, 0)
  match parse_opus_head(bad_ver.exact_view()) {
    Err(UnsupportedVersion(_, 16)) => ()
    _ => abort("version 16 must be rejected")
  }
  // Family 0 allows at most 2 channels.
  let bad_ch = make_opus_head_bytes(1, 3, 0, 48000, 0, 0)
  match parse_opus_head(bad_ch.exact_view()) {
    Err(InvalidData(_)) => ()
    _ => abort("family 0 with 3 channels must be rejected")
  }
  // Negative output gain is preserved (two's complement i16).
  let neg = make_opus_head_bytes(1, 2, 312, 48000, -256, 0)
  match parse_opus_head(neg.exact_view()) {
    Ok(h) => {
      assert_eq(h.channels, 2)
      assert_eq(h.output_gain, -256)
      assert_eq(h.coupled_count, 1)
      assert_eq(h.channel_mapping.length(), 2)
    }
    Err(e) => abort(e.describe())
  }
  // Family 1: 2 channels, 2 streams, 1 coupled, mapping [0, 1].
  let b = Buffer()
  b.write_bytesview(make_opus_head_bytes(1, 2, 312, 44100, 0, 1).exact_view())
  b.write_byte((2 : Byte))
  b.write_byte((1 : Byte))
  b.write_byte((0 : Byte))
  b.write_byte((1 : Byte))
  match parse_opus_head(b.to_bytes().exact_view()) {
    Ok(h) => {
      assert_eq(h.mapping_family, 1)
      assert_eq(h.stream_count, 2)
      assert_eq(h.coupled_count, 1)
      assert_eq(h.channel_mapping[0], 0)
      assert_eq(h.channel_mapping[1], 1)
    }
    Err(e) => abort(e.describe())
  }
  // Family 1 mapping value out of range (stream+coupled = 3 -> 3 is invalid).
  let c = Buffer()
  c.write_bytesview(make_opus_head_bytes(1, 2, 312, 44100, 0, 1).exact_view())
  c.write_byte((2 : Byte))
  c.write_byte((1 : Byte))
  c.write_byte((0 : Byte))
  c.write_byte((3 : Byte))
  match parse_opus_head(c.to_bytes().exact_view()) {
    Err(InvalidData(_)) => ()
    _ => abort("mapping value out of range must be rejected")
  }
  // Silent channel mapping (255) is allowed.
  let d = Buffer()
  d.write_bytesview(make_opus_head_bytes(1, 2, 312, 44100, 0, 1).exact_view())
  d.write_byte((2 : Byte))
  d.write_byte((1 : Byte))
  d.write_byte((255 : Byte))
  d.write_byte((1 : Byte))
  match parse_opus_head(d.to_bytes().exact_view()) {
    Ok(h) => assert_eq(h.channel_mapping[0], 255)
    Err(e) => abort(e.describe())
  }
  // Truncated header and wrong magic.
  let full = make_opus_head_bytes(1, 1, 0, 48000, 0, 0)
  let truncated = Buffer()
  let mut i = 0
  while i < 15 {
    truncated.write_byte(full[i])
    i = i + 1
  }
  match parse_opus_head(truncated.to_bytes().exact_view()) {
    Err(TooShort(_)) => ()
    _ => abort("truncated OpusHead must be TooShort")
  }
  match parse_opus_head(b"NotOpusHead......".exact_view()) {
    Err(BadMagic(_)) => ()
    _ => abort("bad magic must be rejected")
  }
}

///|
test "Vorbis ID: version, framing, block size validation" {
  let packets = wbtest_vorbis_packets()
  let raw = packets[0].data
  // Bad version (at offset 7).
  let arr = raw.to_array()
  arr[7] = (1 : Byte)
  let buf = Buffer()
  for x in arr {
    buf.write_byte(x)
  }
  match parse_vorbis_id(buf.to_bytes().exact_view()) {
    Err(UnsupportedVersion(_, 1)) => ()
    _ => abort("version 1 must be rejected")
  }
  // Framing bit cleared.
  let arr2 = raw.to_array()
  arr2[29] = (0 : Byte)
  let buf2 = Buffer()
  for x in arr2 {
    buf2.write_byte(x)
  }
  match parse_vorbis_id(buf2.to_bytes().exact_view()) {
    Err(InvalidData(_)) => ()
    _ => abort("cleared framing bit must be rejected")
  }
  // Block sizes swapped (low nibble > high nibble).
  let arr3 = raw.to_array()
  arr3[28] = (0x8B : Byte) // blocksize_0 = 2048, blocksize_1 = 256
  let buf3 = Buffer()
  for x in arr3 {
    buf3.write_byte(x)
  }
  match parse_vorbis_id(buf3.to_bytes().exact_view()) {
    Err(InvalidData(_)) => ()
    _ => abort("blocksize_0 > blocksize_1 must be rejected")
  }
  // Wrong packet type.
  let arr4 = raw.to_array()
  arr4[0] = (2 : Byte)
  let buf4 = Buffer()
  for x in arr4 {
    buf4.write_byte(x)
  }
  match parse_vorbis_id(buf4.to_bytes().exact_view()) {
    Err(BadMagic(_)) => ()
    _ => abort("wrong packet type must be BadMagic")
  }
}

///|
test "comment lists: encode/parse round trip and invalid inputs" {
  let list : CommentList = {
    vendor: "moonmux test",
    comments: ["TITLE=hello", "ARTIST=张三", "EMPTY="],
    trailing: b"",
  }
  let opus = match encode_opus_tags(list) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  match parse_opus_tags(opus.exact_view()) {
    Ok(got) => {
      assert_eq(got.vendor, "moonmux test")
      assert_eq(got.comments.length(), 3)
      assert_eq(got.comments[1], "ARTIST=张三")
    }
    Err(e) => abort(e.describe())
  }
  let vorbis = match encode_vorbis_comment(list) {
    Ok(b) => b
    Err(e) => abort(e.describe())
  }
  match parse_vorbis_comment(vorbis.exact_view()) {
    Ok(got) => {
      assert_eq(got.vendor, "moonmux test")
      assert_eq(got.comments.length(), 3)
      assert_eq(got.comments[2], "EMPTY=")
    }
    Err(e) => abort(e.describe())
  }
  // Invalid user comment (no '=') is rejected on encode.
  let bad : CommentList = {
    vendor: "v",
    comments: ["NOEQUALS"],
    trailing: b"",
  }
  match encode_opus_tags(bad) {
    Err(InvalidData(_)) => ()
    _ => abort("comment without '=' must be rejected")
  }
  // Invalid UTF-8 in a comment is rejected.
  let raw = Buffer()
  raw.write_bytesview(b"OpusTags".exact_view())
  raw.write_uint_le(3U)
  raw.write_bytesview(b"ven".exact_view())
  raw.write_uint_le(1U)
  raw.write_uint_le(3U)
  raw.write_byte((0x4B : Byte))
  raw.write_byte((0x3D : Byte))
  raw.write_byte((0xFF : Byte))
  match parse_opus_tags(raw.to_bytes().exact_view()) {
    Err(InvalidUtf8(_)) => ()
    _ => abort("invalid UTF-8 comment must be rejected")
  }
  // Truncated comment block.
  let short = Buffer()
  short.write_bytesview(b"OpusTags".exact_view())
  short.write_uint_le(5U) // claims 5 vendor bytes, only 2 present
  short.write_bytesview(b"ab".exact_view())
  match parse_opus_tags(short.to_bytes().exact_view()) {
    Err(InvalidData(_)) => ()
    _ => abort("truncated vendor must be InvalidData")
  }
  // Trailing bytes after a Vorbis comment list are rejected.
  let trailing = Buffer()
  trailing.write_bytesview(vorbis.exact_view())
  trailing.write_byte((0 : Byte))
  match parse_vorbis_comment(trailing.to_bytes().exact_view()) {
    Err(InvalidData(_)) => ()
    _ => abort("trailing byte must be rejected")
  }
  // Missing framing byte for Vorbis.
  let no_frame = Buffer()
  let mut j = 0
  while j < vorbis.length() - 1 {
    no_frame.write_byte(vorbis[j])
    j = j + 1
  }
  match parse_vorbis_comment(no_frame.to_bytes().exact_view()) {
    Err(_) => ()
    Ok(_) => abort("missing framing byte must fail")
  }
}

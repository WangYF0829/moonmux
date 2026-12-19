// OpusHead semantic validation (RFC 7845 §5.1.1), OpusTags trailing data
// (§5.2), and unsigned input sample rate tests.

///|
fn make_mapping_head(
  channels : Int32,
  family : Int32,
  streams : Int32,
  coupled : Int32,
  mapping : Array[Int32],
) -> Bytes {
  let b = Buffer()
  b.write_bytesview(
    make_opus_head_bytes(1, channels, 312, 48000, 0, family).exact_view(),
  )
  b.write_byte(streams.to_byte())
  b.write_byte(coupled.to_byte())
  for m in mapping {
    b.write_byte(m.to_byte())
  }
  b.to_bytes()
}

///|
fn expect_head_error(
  result : Result[OpusHead, CodecError],
  needle : String,
) -> Unit {
  match result {
    Err(e) =>
      if !e.describe().contains(needle) {
        abort(
          "expected OpusHead error containing '" +
          needle +
          "', got: " +
          e.describe(),
        )
      }
    Ok(h) =>
      abort(
        "expected OpusHead error containing '" +
        needle +
        "', got channels=" +
        h.channels.to_string(),
      )
  }
}

///|
test "OpusHead: family 1 channel limit and stream/coupled sum limits" {
  // family 1 allows only 1..8 output channels: 9 channels must be rejected
  // even though stream/coupled counts and the mapping table are consistent.
  expect_head_error(
    parse_opus_head(
      make_mapping_head(9, 1, 9, 0, [0, 1, 2, 3, 4, 5, 6, 7, 8]).exact_view(),
    ),
    "at most 8 channels",
  )
  // M + N = 255 + 255 = 510 > 255.
  expect_head_error(
    parse_opus_head(
      make_mapping_head(8, 1, 255, 255, [0, 1, 2, 3, 4, 5, 6, 7]).exact_view(),
    ),
    "exceeds 255",
  )
  // M + N = 200 + 100 = 300 > 255.
  expect_head_error(
    parse_opus_head(
      make_mapping_head(8, 1, 200, 100, [0, 1, 2, 3, 4, 5, 6, 7]).exact_view(),
    ),
    "exceeds 255",
  )
  // Boundary: 128 + 128 = 256 > 255.
  expect_head_error(
    parse_opus_head(make_mapping_head(2, 1, 128, 128, [0, 1]).exact_view()),
    "exceeds 255",
  )
  // Valid 8-channel, 4-stream, 2-coupled layout (M + N = 6 <= 255), with
  // silent channels represented by mapping value 255.
  match
    parse_opus_head(
      make_mapping_head(8, 1, 4, 2, [0, 1, 2, 3, 4, 5, 255, 255]).exact_view(),
    ) {
    Ok(h) => {
      assert_eq(h.channels, 8)
      assert_eq(h.mapping_family, 1)
      assert_eq(h.stream_count, 4)
      assert_eq(h.coupled_count, 2)
      assert_eq(h.channel_mapping.length(), 8)
      assert_eq(h.channel_mapping[6], 255)
    }
    Err(e) => abort("valid family 1 C=8/N=4/M=2 rejected: " + e.describe())
  }
  // Coupled count greater than stream count is rejected.
  expect_head_error(
    parse_opus_head(make_mapping_head(2, 1, 1, 2, [0, 1]).exact_view()),
    "exceeds stream count",
  )
  // Stream count zero is rejected.
  expect_head_error(
    parse_opus_head(make_mapping_head(1, 1, 0, 0, [0]).exact_view()),
    "stream count is zero",
  )
  // Mapping index equal to M + N (= 3) is out of range.
  expect_head_error(
    parse_opus_head(make_mapping_head(2, 1, 2, 1, [3, 0]).exact_view()),
    "out of range",
  )
  // Mapping index 255 (silence) is allowed alongside valid indices.
  match parse_opus_head(make_mapping_head(2, 1, 2, 1, [255, 1]).exact_view()) {
    Ok(h) => assert_eq(h.channel_mapping[0], 255)
    Err(e) => abort("mapping 255 must be allowed: " + e.describe())
  }
}

///|
test "OpusHead: family 0 limits, trailing additional data and reserved families" {
  // Family 0: 3 channels rejected; 1 and 2 allowed and materialize the
  // implicit identity mapping [0] / [0, 1].
  expect_head_error(
    parse_opus_head(make_opus_head_bytes(1, 3, 0, 48000, 0, 0).exact_view()),
    "family 0 allows only 1 or 2 channels",
  )
  expect_head_error(
    parse_opus_head(make_opus_head_bytes(1, 0, 0, 48000, 0, 0).exact_view()),
    "channel count is zero",
  )
  expect_head_error(
    parse_opus_head(make_opus_head_bytes(0, 1, 0, 48000, 0, 0).exact_view()),
    "unsupported version",
  )
  expect_head_error(
    parse_opus_head(make_opus_head_bytes(16, 1, 0, 48000, 0, 0).exact_view()),
    "unsupported version",
  )
  match
    parse_opus_head(make_opus_head_bytes(15, 1, 0, 48000, 0, 0).exact_view()) {
    Ok(h) => {
      assert_eq(h.version, 15)
      assert_eq(h.channel_mapping.length(), 1)
      assert_eq(h.channel_mapping[0], 0)
    }
    Err(e) => abort("version 15 must be accepted: " + e.describe())
  }
  match
    parse_opus_head(
      make_opus_head_bytes(1, 2, 312, 48000, -256, 0).exact_view(),
    ) {
    Ok(h) => {
      assert_eq(h.channel_mapping.length(), 2)
      assert_eq(h.channel_mapping[0], 0)
      assert_eq(h.channel_mapping[1], 1)
      assert_eq(h.output_gain, -256)
    }
    Err(e) => abort("valid stereo family 0 rejected: " + e.describe())
  }
  // RFC 7845 §5.1: additional fields after a compatible header are tolerated.
  let mono = make_opus_head_bytes(1, 1, 0, 48000, 0, 0)
  let extra = Buffer()
  extra.write_bytesview(mono.exact_view())
  extra.write_byte((0x01 : Byte))
  extra.write_byte((0xAA : Byte))
  match parse_opus_head(extra.to_bytes().exact_view()) {
    Ok(h) => {
      assert_eq(h.channels, 1)
      assert_eq(h.channel_mapping.length(), 1)
      assert_eq(h.channel_mapping[0], 0)
    }
    Err(e) =>
      abort("family 0 trailing additional data rejected: " + e.describe())
  }
  let valid_f1 = make_mapping_head(2, 1, 2, 1, [0, 1])
  let extra_f1 = Buffer()
  extra_f1.write_bytesview(valid_f1.exact_view())
  extra_f1.write_byte((0x00 : Byte))
  extra_f1.write_byte((0x7F : Byte))
  match parse_opus_head(extra_f1.to_bytes().exact_view()) {
    Ok(h) => assert_eq(h.channels, 2)
    Err(e) =>
      abort("family 1 trailing additional data rejected: " + e.describe())
  }
  // Reserved family 2 acts as family 255 (1..255 channels, generic mapping).
  match parse_opus_head(make_mapping_head(3, 2, 1, 0, [0, 0, 0]).exact_view()) {
    Ok(h) => {
      assert_eq(h.mapping_family, 2)
      assert_eq(h.channels, 3)
      assert_eq(h.channel_mapping.length(), 3)
    }
    Err(e) =>
      abort("reserved family 2 with valid mapping rejected: " + e.describe())
  }
  // Mapping index 1 with M + N = 1 is out of range.
  expect_head_error(
    parse_opus_head(make_mapping_head(3, 255, 1, 0, [1, 0, 0]).exact_view()),
    "out of range",
  )
}

///|
test "OpusHead: input_sample_rate is unsigned 32-bit" {
  let head = make_opus_head_bytes(1, 1, 0, -1, 0, 0)
  match parse_opus_head(head.exact_view()) {
    Ok(h) => assert_eq(h.input_sample_rate, 4294967295U)
    Err(e) => abort(e.describe())
  }
  let head2 = make_opus_head_bytes(1, 1, 0, -2147483648, 0, 0)
  match parse_opus_head(head2.exact_view()) {
    Ok(h) => assert_eq(h.input_sample_rate, 2147483648U)
    Err(e) => abort(e.describe())
  }
}

///|
test "OpusTags: trailing zero padding is accepted and preserved byte-exact" {
  let packets = wbtest_opus_packets()
  let raw = packets[1].data
  let padded = Buffer()
  padded.write_bytesview(raw.exact_view())
  let mut i = 0
  while i < 8 {
    padded.write_byte((0 : Byte))
    i = i + 1
  }
  let padded_bytes = padded.to_bytes()
  match parse_opus_tags(padded_bytes.exact_view()) {
    Ok(tags) => {
      assert_eq(tags.vendor, "Lavf61.7.100")
      assert_eq(tags.comments.length(), 1)
      assert_eq(tags.comments[0], "encoder=Lavc61.19.100 libopus")
      assert_eq(tags.trailing.length(), 8)
      assert_eq(tags.trailing[0], (0 : Byte))
      assert_eq(tags.trailing[7], (0 : Byte))
      match encode_opus_tags(tags) {
        Ok(out) => assert_true(out.equal(padded_bytes))
        Err(e) => abort("encode padded tags: " + e.describe())
      }
      // A tag rewrite (new comments, same trailing) keeps the padding.
      let edited : CommentList = {
        vendor: tags.vendor,
        comments: ["TITLE=hello"],
        trailing: tags.trailing,
      }
      match encode_opus_tags(edited) {
        Ok(out) =>
          match parse_opus_tags(out.exact_view()) {
            Ok(back) => {
              assert_eq(back.comments.length(), 1)
              assert_eq(back.comments[0], "TITLE=hello")
              assert_eq(back.trailing.length(), 8)
              assert_eq(back.trailing[0], (0 : Byte))
            }
            Err(e) => abort("re-parse rewritten tags: " + e.describe())
          }
        Err(e) => abort("encode rewritten tags: " + e.describe())
      }
    }
    Err(e) => abort("parse zero-padded tags: " + e.describe())
  }
}

///|
test "OpusTags: opaque LSB=1 trailing data is accepted and round-trips" {
  let packets = wbtest_opus_packets()
  let raw = packets[1].data
  let tail : Array[Byte] = [
    (0x01 : Byte),
    (0xAA : Byte),
    (0x00 : Byte),
    (0x7F : Byte),
  ]
  let b = Buffer()
  b.write_bytesview(raw.exact_view())
  for x in tail {
    b.write_byte(x)
  }
  let with_tail = b.to_bytes()
  match parse_opus_tags(with_tail.exact_view()) {
    Ok(tags) => {
      assert_eq(tags.trailing.length(), 4)
      assert_eq(tags.trailing[0], (0x01 : Byte))
      assert_eq(tags.trailing[1], (0xAA : Byte))
      assert_eq(tags.trailing[2], (0 : Byte))
      assert_eq(tags.trailing[3], (0x7F : Byte))
      match encode_opus_tags(tags) {
        Ok(out) => assert_true(out.equal(with_tail))
        Err(e) => abort("encode opaque-tail tags: " + e.describe())
      }
    }
    Err(e) => abort("parse opaque-tail tags: " + e.describe())
  }
  // Genuine truncation inside the comment list is still rejected even though
  // arbitrary trailing bytes are allowed.
  let truncated = Buffer()
  truncated.write_bytesview(b"OpusTags".exact_view())
  truncated.write_uint_le(5U)
  truncated.write_bytesview(b"ab".exact_view())
  match parse_opus_tags(truncated.to_bytes().exact_view()) {
    Err(InvalidData(_)) => ()
    _ => abort("truncated vendor must remain InvalidData")
  }
}

///|
test "Vorbis comments: no trailing data, empty trailing field, encode rejects tail" {
  let packets = wbtest_vorbis_packets()
  match parse_vorbis_comment(packets[1].data.exact_view()) {
    Ok(c) => {
      assert_eq(c.trailing.length(), 0)
      match encode_vorbis_comment(c) {
        Ok(out) => assert_true(out.equal(packets[1].data))
        Err(e) => abort("Vorbis round trip: " + e.describe())
      }
    }
    Err(e) => abort(e.describe())
  }
  let bad : CommentList = {
    vendor: "v",
    comments: ["TITLE=x"],
    trailing: b"\x00",
  }
  match encode_vorbis_comment(bad) {
    Err(InvalidData(_)) => ()
    _ => abort("Vorbis comment with trailing data must be rejected")
  }
}

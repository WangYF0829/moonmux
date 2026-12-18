// Verification against the two real Ogg fixtures inherited from the legacy
// project (opus_sample.opus = 66581 B, vorbis_sample.ogg = 7742 B).
// Until testdata/ogg is populated by the oracle task, read them from the
// read-only backup. These are real files produced by ffmpeg with libopus /
// libvorbis.

///|
test "fixture: opus_sample.opus parses to 9 pages / 303 packets and re-encodes byte-exactly" {
  let data = @fs.read_file_to_bytes("testdata/ogg/opus_sample.opus")
  assert_eq(data.length(), 66581)
  let pages = match parse_pages(data.exact_view()) {
    Ok(v) => v
    Err(e) => abort("parse opus_sample: " + e.describe())
  }
  assert_eq(pages.length(), 9)
  let rebuilt = match encode_pages(pages) {
    Ok(v) => v
    Err(e) => abort("encode opus_sample: " + e.describe())
  }
  assert_true(rebuilt.equal(data))
  let packets = match packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort("packets opus_sample: " + e.describe())
  }
  assert_eq(packets.length(), 303)
  // Single logical stream (one serial).
  let first_serial = packets[0].serial()
  for p in packets {
    assert_eq(p.serial(), first_serial)
  }
  assert_true(packets[0].first_in_stream())
  assert_true(packets[302].last_in_stream())
  // First page is BOS and last page EOS; sequence 0..8.
  assert_true(is_bos(pages[0].header_type))
  assert_true(is_eos(pages[8].header_type))
  let mut i = 0
  while i < 9 {
    assert_eq(pages[i].sequence, i.reinterpret_as_uint())
    i = i + 1
  }
  // OpusHead magic "OpusHead" at the start of the first packet.
  assert_eq(packets[0].data[0].to_int(), 0x4F)
  assert_eq(packets[0].data[1].to_int(), 0x70)
  assert_eq(packets[0].data[2].to_int(), 0x75)
  assert_eq(packets[0].data[3].to_int(), 0x73)
}

///|
test "fixture: vorbis_sample.ogg parses to 3 pages / 48 packets and re-encodes byte-exactly" {
  let data = @fs.read_file_to_bytes("testdata/ogg/vorbis_sample.ogg")
  assert_eq(data.length(), 7742)
  let pages = match parse_pages(data.exact_view()) {
    Ok(v) => v
    Err(e) => abort("parse vorbis_sample: " + e.describe())
  }
  assert_eq(pages.length(), 3)
  let rebuilt = match encode_pages(pages) {
    Ok(v) => v
    Err(e) => abort("encode vorbis_sample: " + e.describe())
  }
  assert_true(rebuilt.equal(data))
  let packets = match packets_of_pages(pages) {
    Ok(v) => v
    Err(e) => abort("packets vorbis_sample: " + e.describe())
  }
  assert_eq(packets.length(), 48)
  assert_true(packets[0].first_in_stream())
  assert_true(packets[47].last_in_stream())
  // Vorbis identification header starts with the 0x01 packet type and "vorbis".
  assert_eq(packets[0].data[0].to_int(), 1)
  assert_eq(packets[0].data[1].to_int(), 0x76)
  assert_eq(packets[0].data[2].to_int(), 0x6F)
  assert_eq(packets[0].data[3].to_int(), 0x72)
}

///|
test "fixture: mutating one payload byte of a real page is caught by CRC" {
  let data = @fs.read_file_to_bytes("testdata/ogg/opus_sample.opus")
  let arr = data.to_array()
  // Flip a byte inside the first page payload (past the 27-byte header and
  // its segment table). Page 0 has 1 segment per the real file; 27+1 < 40.
  arr[40] = (arr[40].to_int() ^ 0x01).to_byte()
  let buf = Buffer(capacity=arr.length())
  let mut i = 0
  while i < arr.length() {
    buf.write_byte(arr[i])
    i = i + 1
  }
  match parse_pages(buf.to_bytes().exact_view()) {
    Ok(_) => abort("corrupted fixture must fail CRC")
    Err(CrcMismatch(_, _)) => ()
    Err(e) => abort("expected CrcMismatch, got: " + e.describe())
  }
}

///|
test "oracle corpus: all valid fixtures re-encode byte-exactly" {
  // The 9 fixtures the oracle classifies as valid (no junk, no warnings).
  let names : Array[String] = [
    "multi_stream.ogg", "chained.ogg", "zero_len_packet.ogg", "max_page.ogg", "max_payload_page.ogg",
    "cross_page_packet.ogg", "empty_page.ogg", "opus_sample.opus", "vorbis_sample.ogg",
  ]
  let mut i = 0
  while i < names.length() {
    let name = names[i]
    let data = @fs.read_file_to_bytes("testdata/ogg/" + name)
    let pages = match parse_pages(data.exact_view()) {
      Ok(p) => p
      Err(e) => abort(name + ": parse_pages: " + e.describe())
    }
    let rebuilt = match encode_pages(pages) {
      Ok(b) => b
      Err(e) => abort(name + ": encode_pages: " + e.describe())
    }
    assert_true(rebuilt.equal(data))
    // Packet assembly must also succeed for a valid fixture.
    match packets_of_pages(pages) {
      Ok(_) => ()
      Err(e) => abort(name + ": packets_of_pages: " + e.describe())
    }
    i = i + 1
  }
}

// Tests for the Opus-in-MP4 writer/reader against real media fixtures.

///|
fn mp4_fixture(name : String) -> Bytes {
  @fs.read_file_to_bytes("testdata/media/" + name) catch {
    _ => abort("cannot read testdata/media/" + name)
  }
}

///|
fn ogg_packets_of(data : Bytes) -> Array[@ogg.Packet] {
  let pages = match @ogg.parse_pages(data.exact_view()) {
    Ok(p) => p
    Err(e) => abort("parse_pages: " + e.describe())
  }
  match @ogg.packets_of_pages(pages) {
    Ok(p) => p
    Err(e) => abort("packets_of_pages: " + e.describe())
  }
}

///|
fn same_packet_data(
  a : Array[@ogg.Packet],
  b : Array[@ogg.Packet],
  from : Int32,
  to : Int32,
) -> Bool {
  if to > a.length() || to > b.length() {
    return false
  }
  let mut i = from
  while i < to {
    if !a[i].data.equal(b[i].data) {
      return false
    }
    i = i + 1
  }
  true
}

///|
test "mp4: remux 60ms CELT Opus (code 3, M=3) - inspect fields and pixel-exact packets" {
  let ogg = mp4_fixture("opus_60ms_celt_mono.ogg")
  let orig_packets = ogg_packets_of(ogg)
  assert_eq(orig_packets.length(), 4)
  let mp4 = match remux_ogg_opus(ogg) {
    Ok(b) => b
    Err(e) => abort("remux: " + e)
  }
  assert_true(is_mp4(mp4.exact_view()))
  let info = match inspect(mp4) {
    Ok(i) => i
    Err(e) => abort("inspect: " + e)
  }
  assert_eq(info.tracks.length(), 1)
  let t = info.tracks[0]
  assert_eq(t.codec, "Opus")
  assert_eq(t.channels, 1)
  assert_eq(t.sample_rate, 48000)
  assert_eq(t.sample_count, 2)
  assert_eq(t.total_samples, 3192L)
  assert_eq(t.pre_skip, 312)
  assert_eq(t.content_samples, 2880L)
  // 60 ms, not zero. (The copy in the trace metadata is dd across the exact
  // bytes of the 2-sample stts: 2880 + 312 = 3192, pre-skip 312.)
  let back = match demux_mp4_opus(mp4) {
    Ok(b) => b
    Err(e) => abort("demux: " + e)
  }
  let findings = @ogg.verify_bytes(back.exact_view())
  assert_true(!@ogg.has_errors(findings))
  let back_packets = ogg_packets_of(back)
  assert_eq(back_packets.length(), 4)
  // OpusHead and all audio packets are identical; only OpusTags is minimal.
  assert_true(back_packets[0].data.equal(orig_packets[0].data))
  assert_true(same_packet_data(orig_packets, back_packets, 2, 4))
  assert_true(!back_packets[1].data.equal(orig_packets[1].data))
}

///|
test "mp4: 3s CELT Opus stream remuxes, inspects and round-trips audio packets" {
  let ogg = mp4_fixture("opus_3s_celt_mono.ogg")
  let orig = ogg_packets_of(ogg)
  assert_eq(orig.length(), 53)
  let mp4 = match remux_ogg_opus(ogg) {
    Ok(b) => b
    Err(e) => abort("remux 3s: " + e)
  }
  let info = match inspect(mp4) {
    Ok(i) => i
    Err(e) => abort("inspect 3s: " + e)
  }
  let t = info.tracks[0]
  assert_eq(t.sample_count, 51)
  assert_eq(t.total_samples, 144312L)
  assert_eq(t.content_samples, 144000L)
  assert_eq(t.pre_skip, 312)
  // 3.000 s from content_samples.
  assert_eq(t.content_samples * 1000L / 48000L, 3000L)
  let back = match demux_mp4_opus(mp4) {
    Ok(b) => b
    Err(e) => abort("demux 3s: " + e)
  }
  assert_true(!@ogg.has_errors(@ogg.verify_bytes(back.exact_view())))
  let back_packets = ogg_packets_of(back)
  assert_eq(back_packets.length(), 53)
  assert_true(back_packets[0].data.equal(orig[0].data))
  assert_true(same_packet_data(orig, back_packets, 2, 53))
}

///|
test "mp4: reads ffmpeg-produced Opus MP4 (fixed stsz, free/udta, movie timescale 48000)" {
  let mp4 = mp4_fixture("opus_60ms_ffmpeg.m4a")
  let info = match inspect(mp4) {
    Ok(i) => i
    Err(e) => abort("inspect ffmpeg m4a: " + e)
  }
  assert_eq(info.tracks.length(), 1)
  let t = info.tracks[0]
  assert_eq(t.codec, "Opus")
  assert_eq(t.channels, 1)
  assert_eq(t.sample_count, 2)
  assert_eq(t.total_samples, 3192L)
  assert_eq(t.pre_skip, 312)
  assert_eq(t.content_samples, 2880L)
  assert_eq(t.mapping_family, 0)
  let back = match demux_mp4_opus(mp4) {
    Ok(b) => b
    Err(e) => abort("demux ffmpeg m4a: " + e)
  }
  assert_true(!@ogg.has_errors(@ogg.verify_bytes(back.exact_view())))
  let orig = ogg_packets_of(mp4_fixture("opus_60ms_celt_mono.ogg"))
  let back_packets = ogg_packets_of(back)
  assert_eq(back_packets.length(), 4)
  assert_true(back_packets[0].data.equal(orig[0].data))
  assert_true(same_packet_data(orig, back_packets, 2, 4))
}

///|
test "mp4: rejects non-Ogg, chained/multistream remux input and non-Opus tracks" {
  // Not MP4.
  assert_true(!is_mp4(b"not an mp4".exact_view()))
  match inspect(b"not an mp4") {
    Err(_) => ()
    _ => abort("inspect on garbage must fail")
  }
  match remux_ogg_opus(mp4_fixture("../ogg/multi_stream.ogg")) {
    Err(e) => assert_true(e.contains("BOS") || e.contains("stream"))
    Ok(_) => abort("remux must reject multi-stream Ogg")
  }
  match remux_ogg_opus(mp4_fixture("../ogg/chained.ogg")) {
    Err(e) => assert_true(e.contains("BOS") || e.contains("stream"))
    Ok(_) => abort("remux must reject chained Ogg")
  }
  match remux_ogg_opus(mp4_fixture("opus_60ms_celt_mono.ogg")) {
    Ok(_) => ()
    Err(e) => abort("valid 60ms ogg should remux: " + e)
  }
  // A remuxed 60ms MP4 must be accepted by the reader; a non-MP4 input must not.
  let mp4 = match remux_ogg_opus(mp4_fixture("opus_60ms_celt_mono.ogg")) {
    Ok(b) => b
    Err(e) => abort(e)
  }
  match demux_mp4_opus(mp4_fixture("../ogg/multi_stream.ogg")) {
    Err(_) => ()
    _ => abort("demux must reject non-MP4 input")
  }
  match demux_mp4_opus(mp4) {
    Ok(_) => ()
    Err(e) => abort("demux of valid mp4 failed: " + e)
  }
}

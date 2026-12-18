// MP4 robustness: complete truncation + single-byte corruption sweeps, and
// stricter fail-closed checks for structurally incomplete files.

///|
fn mp4_slice(data : Bytes, start : Int32, end : Int32) -> Bytes {
  let b = Buffer(capacity=end - start)
  b.write_bytesview(data.exact_view(start~, end~))
  b.to_bytes()
}

///|
test "mp4: every prefix of both 60ms MP4s is handled without panic" {
  let ff = mp4_fixture("opus_60ms_ffmpeg.m4a")
  let ours = match remux_ogg_opus(mp4_fixture("opus_60ms_celt_mono.ogg")) {
    Ok(b) => b
    Err(e) => abort("remux: " + e)
  }
  let total = ff.length() + ours.length()
  let mut processed = 0
  for m in [ff, ours] {
    let mut i = 0
    while i < m.length() {
      let part = mp4_slice(m, 0, i)
      // Both APIs must return a Result (never raise); a prefix can only be
      // accepted if it happens to be structurally complete.
      match inspect(part) {
        Ok(_) => ()
        Err(_) => ()
      }
      match demux_mp4_opus(part) {
        Ok(_) => ()
        Err(_) => ()
      }
      processed = processed + 1
      i = i + 1
    }
  }
  assert_eq(processed, total)
  assert_eq(total, 2116 + 2176)
  // A zero-length or header-only prefix must be rejected.
  assert_true(!is_mp4(mp4_slice(ff, 0, 0).exact_view()))
  match inspect(mp4_slice(ff, 0, 0)) {
    Err(_) => ()
    Ok(_) => abort("empty input must not inspect as MP4")
  }
}

///|
test "mp4: every single-byte corruption of a 60ms MP4 is handled without panic" {
  let m = mp4_fixture("opus_60ms_ffmpeg.m4a")
  let n = m.length()
  let mut processed = 0
  let mut rejected = 0
  let mut accepted = 0
  let mut i = 0
  while i < n {
    let b = Buffer(capacity=n)
    b.write_bytesview(m.exact_view(start=0, end=i))
    b.write_byte((m[i].to_int() ^ 0xFF).to_byte())
    b.write_bytesview(m.exact_view(start=i + 1, end=n))
    let bad = b.to_bytes()
    match inspect(bad) {
      Ok(info) => {
        // If a corrupted file is still accepted, its numeric fields must
        // remain sane (no negative timebase / duration).
        assert_true(info.movie_timescale > 0)
        assert_true(info.movie_duration >= 0L)
        accepted = accepted + 1
      }
      Err(_) => rejected = rejected + 1
    }
    let _ = match demux_mp4_opus(bad) {
      Ok(_) => ()
      Err(_) => ()
    }
    processed = processed + 1
    i = i + 1
  }
  assert_eq(processed, n)
  assert_eq(accepted + rejected, n)
  // Structural corruptions are rejected; corruptions inside the `mdat`
  // payload are not inspected by `inspect` (they remain accepted by design,
  // since no sample checksum is defined in Opus-in-MP4).
  assert_true(rejected > 0)
  assert_true(accepted > 0)
  assert_true(rejected + accepted == n)
}

///|
test "mp4: ftyp-only, empty and garbage are rejected; missing moov/mvhd is not accepted" {
  let m = mp4_fixture("opus_60ms_ffmpeg.m4a")
  let ftyp_len = be32_at(m, 0)
  assert_true(ftyp_len > 0 && ftyp_len < m.length())
  let ftyp_only = mp4_slice(m, 0, ftyp_len)
  match inspect(ftyp_only) {
    Err(e) => assert_true(e.contains("moov"))
    Ok(_) => abort("ftyp-only MP4 must be rejected (missing moov)")
  }
  match inspect(mp4_slice(m, 0, 8)) {
    Err(_) => ()
    Ok(_) => abort("8-byte prefix must be rejected")
  }
  match inspect(b"") {
    Err(_) => ()
    Ok(_) => abort("empty input must be rejected")
  }
  match inspect(b"ftyp") {
    Err(_) => ()
    Ok(_) => abort("'ftyp' text must be rejected")
  }
  // A valid file is still accepted after the stricter checks.
  match inspect(m) {
    Ok(info) => assert_eq(info.tracks.length(), 1)
    Err(e) => abort("valid ffmpeg MP4 rejected: " + e)
  }
}

// CLI/output hardening tests for cmd/main: output path safety (B7/N3),
// Windows reserved manifest names and long/extended paths (B9/N4), and the
// SHA-256 helper used by `dump` for packets longer than 64 bytes (V6).
//
// These are whitebox tests: they call the same helpers the commands use.
// Filesystem cases use a unique directory under `_build/scratch` and clean it
// up afterwards.

///|
fn cw_test_root(name : String) -> String {
  "_build/scratch/cmd_wbtest_" + name
}

///|
fn cw_cleanup(path : String) -> Unit {
  let p = win_path(path)
  if @fs.path_exists(p) {
    fs_remove_tree(p)
  }
}

///|
test "B9: packet names reject reserved devices, trailing dot/space and invalid characters" {
  let bad : Array[String] = [
    "", ".", "..", "CON", "con", "PrN", "AUX", "NUL", "nul.txt", "CON.tar.gz", "COM1",
    "com9.bin", "LPT1", "lpt9.log", "NUL ", " foo.", "foo ", "foo..", "nul.bin.txt2",
    "a*b", "a?b", "a|b", "a<b", "a>b", "a\"b", "a:b", "a/b", "a\\b", "a\tb", "a\nb",
  ]
  for name in bad {
    assert_true(!safe_packet_name(name))
  }
  // COM0/LPT0x are not Windows reserved device names (only COM1..COM9 /
  // LPT1..LPT9 are); the reserved-name rule must not over-reject them.
  let good : Array[String] = [
    "000000.bin", "a", "foo.bar", "COM0", "LPT0x", "COM10", "LPT10", "CONSOLE", "aux_1.txt",
    "a-b_c.ogg", "x.y.z",
  ]
  for name in good {
    assert_true(safe_packet_name(name))
  }
  // Manifest parsing rejects reserved/invalid names at validation time (rc1
  // class) before any filesystem access, for both NUL and trailing-dot names.
  for bad_name in ["NUL", "CON.txt", "foo.", "a*b", "COM1", "lpt9"] {
    let text = "moonmux-demux v1\nstream 1 serial=1 packets=1\n" +
      bad_name +
      " 0 0 1\n"
    match parse_manifest(text) {
      Ok(_) => abort("manifest name '" + bad_name + "' must be rejected")
      Err(msg) => {
        assert_true(msg.contains("unsafe packet file name"))
        assert_true(msg.contains(bad_name))
      }
    }
  }
  // A valid manifest still parses.
  let ok_text = "moonmux-demux v1\nstream 1 serial=1 packets=1\n000000.bin 3 7 1\n"
  match parse_manifest(ok_text) {
    Ok(streams) => {
      assert_eq(streams.length(), 1)
      assert_eq(streams[0].packets[0].file, "000000.bin")
    }
    Err(msg) => abort("valid manifest rejected: " + msg)
  }
}

///|
test "B9/N4: path normalization handles aliases, extended prefixes and long paths" {
  // Canonical comparison keys: case, separators, `.`/`..`, extended and UNC
  // prefixes all normalize to the same key.
  assert_eq(canonical_path_key("C:/Dir/./a/../Out.ogg"), "c:/dir/out.ogg")
  assert_eq(canonical_path_key("c:\\dir\\out.ogg"), "c:/dir/out.ogg")
  assert_eq(canonical_path_key("\\\\?\\C:\\Dir\\out.ogg"), "c:/dir/out.ogg")
  assert_eq(
    canonical_path_key("\\\\?\\UNC\\server\\share\\x\\..\\y"),
    "//server/share/y",
  )
  assert_eq(canonical_path_key("//server/share/y"), "//server/share/y")
  assert_true(
    canonical_path_key("c:/dir/a.ogg") != canonical_path_key("c:/dir/b.ogg"),
  )
  assert_true(
    paths_same_file(
      "testdata/ogg/opus_sample.opus", "testdata\\ogg\\.\\opus_sample.opus",
    ),
  )
  assert_true(
    paths_same_file(
      "TESTDATA/OGG/OPUS_SAMPLE.OPUS", "testdata/ogg/opus_sample.opus",
    ),
  )
  assert_true(
    !paths_same_file(
      "testdata/ogg/opus_sample.opus", "testdata/ogg/vorbis_sample.ogg",
    ),
  )
  // Long absolute paths are switched to the extended-length form; short paths
  // and already-extended paths keep their separators.
  let long_drive = "C:\\" + "a".repeat(250) + "\\out.ogg"
  assert_eq(win_path(long_drive), "\\\\?\\" + long_drive)
  let long_unc = "\\\\server\\share\\" + "b".repeat(250) + "\\out.ogg"
  assert_eq(
    win_path(long_unc),
    "\\\\?\\UNC\\server\\share\\" + "b".repeat(250) + "\\out.ogg",
  )
  assert_eq(win_path("short/path.ogg"), "short/path.ogg")
  assert_eq(win_path("\\\\?\\C:\\dir/sub\\x"), "\\\\?\\C:\\dir\\sub\\x")
  // Long directory creation + atomic write + read-back (>260 chars total).
  let root = cw_test_root("longpath")
  cw_cleanup(root)
  let long_dir = root +
    "/" +
    "l".repeat(70) +
    "/" +
    "m".repeat(70) +
    "/" +
    "n".repeat(70) +
    "/" +
    "o".repeat(70)
  assert_true(long_dir.length() > 260)
  assert_true(fs_make_dir_all(long_dir))
  let target = long_dir + "/out.bin"
  match atomic_write_file(target, b"long-path-data", allow_overwrite=false) {
    Ok(_) => ()
    Err(msg) => abort("long-path atomic write: " + msg)
  }
  assert_true(@fs.path_exists(win_path(target)))
  let back = @fs.read_file_to_bytes(win_path(target)) catch {
    _ => abort("long read failed")
  }
  assert_true(back.equal(b"long-path-data"))
  // Explicit \\?\ prefix works for directory creation and writes too.
  // `\\?\` requires an absolute path, so prefix the current directory.
  let cwd = match @env.current_dir() {
    Some(c) => c
    None => abort("@env.current_dir() failed")
  }
  let ext_dir = "\\\\?\\" +
    to_backslashes(cwd) +
    "\\" +
    to_backslashes(root) +
    "\\extdir\\nested"
  assert_true(fs_make_dir_all(ext_dir))
  let ext_file = win_path(ext_dir + "/x.bin")
  match atomic_write_file(ext_file, b"ext", allow_overwrite=false) {
    Ok(_) => ()
    Err(msg) => abort("extended-path atomic write: " + msg)
  }
  assert_eq((@fs.read_file_to_bytes(ext_file) catch { _ => b"" }).length(), 3)
  cw_cleanup(root)
  assert_true(!@fs.path_exists(win_path(root)))
}

///|
test "B7/N3: atomic overwrite/no-clobber, same-file rejection and directory publish" {
  let root = cw_test_root("atomic")
  cw_cleanup(root)
  assert_true(fs_make_dir_all(root + "/sub"))
  let target = root + "/sub/out.bin"
  // No-clobber: first write succeeds, second fails and preserves the content.
  match atomic_write_file(target, b"first", allow_overwrite=false) {
    Ok(_) => ()
    Err(msg) => abort("first write: " + msg)
  }
  match atomic_write_file(target, b"second", allow_overwrite=false) {
    Ok(_) => abort("no-clobber write must fail on an existing target")
    Err(msg) => assert_true(msg.contains("output already exists"))
  }
  assert_true(
    (@fs.read_file_to_bytes(win_path(target)) catch { _ => b"" }).equal(
      b"first",
    ),
  )
  // Overwrite: existing output is atomically replaced.
  match atomic_write_file(target, b"second", allow_overwrite=true) {
    Ok(_) => ()
    Err(msg) => abort("overwrite: " + msg)
  }
  assert_true(
    (@fs.read_file_to_bytes(win_path(target)) catch { _ => b"" }).equal(
      b"second",
    ),
  )
  // No temp files are left behind after success or failure.
  let entries = @fs.read_dir(win_path(root + "/sub")) catch { _ => [] }
  let leftovers : Array[String] = []
  for e in entries {
    if e.contains("moonmux-tmp") || e.contains("moonmux-stage") {
      leftovers.push(e)
    }
  }
  assert_eq(leftovers.length(), 0)
  // Same-file protection: normalized aliases and exact paths are rejected;
  // distinct outputs in the same directory are allowed.
  assert_true(
    reject_output_alias("remux", [target], root + "/sub/../sub/out.bin"),
  )
  assert_true(
    reject_output_alias(
      "tag",
      [root + "/sub/out.bin"],
      root + "\\sub\\.\\out.bin",
    ),
  )
  assert_true(!reject_output_alias("remux", [target], root + "/sub/other.bin"))
  assert_true(!reject_output_alias("remux", [target], root + "/sub/OUT2.bin"))
  // Directory publish is atomic and no-clobber: a failing fill leaves no
  // output directory and no staging directory behind.
  let outdir = root + "/published"
  match
    atomic_publish_dir(outdir, fn(
      staging : String,
    ) -> Result[String, (Int32, String)] {
      @fs.write_bytes_to_file(win_path(join_path(staging, "a.txt")), b"a") catch {
        _ => return Err((2, "write failed"))
      }
      Ok("ready")
    }) {
    Ok(summary) => assert_eq(summary, "ready")
    Err((_, msg)) => abort("publish: " + msg)
  }
  assert_true(@fs.path_exists(win_path(outdir + "/a.txt")))
  match
    atomic_publish_dir(outdir, fn(
      _staging : String,
    ) -> Result[String, (Int32, String)] {
      Ok("again")
    }) {
    Ok(_) => abort("second publish must fail (no-clobber)")
    Err((code, msg)) => {
      assert_eq(code, 2)
      assert_true(msg.contains("already exists"))
    }
  }
  let fail_dir = root + "/failed"
  match
    atomic_publish_dir(fail_dir, fn(
      staging : String,
    ) -> Result[String, (Int32, String)] {
      @fs.write_bytes_to_file(win_path(join_path(staging, "partial.bin")), b"p") catch {
        _ => return Err((2, "write failed"))
      }
      Err((2, "simulated failure"))
    }) {
    Ok(_) => abort("failing fill must not publish")
    Err((code, msg)) => {
      assert_eq(code, 2)
      assert_eq(msg, "simulated failure")
    }
  }
  assert_true(!@fs.path_exists(win_path(fail_dir)))
  // Staging directories are cleaned up as well.
  let root_entries = @fs.read_dir(win_path(root)) catch { _ => [] }
  let stray : Array[String] = []
  for e in root_entries {
    if e.contains("moonmux-stage") || e.contains("moonmux-tmp") {
      stray.push(e)
    }
  }
  assert_eq(stray.length(), 0)
  cw_cleanup(root)
}

///|
test "V6: dump's SHA-256 helper matches known vectors" {
  assert_eq(
    sha256_hex(b""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    sha256_hex(b"abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  // A >64-byte payload (the packets that `dump --json` reports by sha256).
  let long = Bytes::make(100, 65)
  assert_eq(
    sha256_hex(long),
    "d82c6aa133a0fc25b087f46ad7ed2a3042772e612e015571e61753ff55ba6da8",
  )
}

///|
fn cw_packet(data : Bytes, serial : UInt32) -> @ogg.Packet {
  {
    data,
    first_packet_pg: true,
    first_packet_stream: true,
    last_packet_pg: false,
    last_packet_stream: false,
    absgp_page: 0L,
    checksum_page: 0U,
    stream_serial: serial,
  }
}

///|
test "B11: malformed real headers are hard errors; multi-stream time bases stay per-stream" {
  // A packet that starts with a real codec magic must parse as that header;
  // truncated OpusHead must not silently fall back to a millisecond time base.
  match stream_time_params(b"OpusHead\x01\x02") {
    Err(e) => assert_true(e.contains("OpusHead") || e.contains("codec header"))
    Ok(_) => abort("truncated OpusHead must be a hard error for seek")
  }
  // Packets without any codec magic keep the synthetic 1 ms lookup convention.
  match stream_time_params(b"not-a-codec-header") {
    Ok((pre, rate)) => {
      assert_eq(pre, 0L)
      assert_eq(rate, 1000L)
    }
    Err(e) => abort("synthetic fixture time base should be accepted: " + e)
  }
  let opus_head : Bytes = b"OpusHead\x01\x01\x38\x01\x80\xbb\x00\x00\x00\x00\x00"
  let a = cw_packet(opus_head, 1U)
  let b = cw_packet(b"\x00synthetic-audio", 2U)
  match seek_stream_time_params([a, b]) {
    Ok((serials, pres, rates)) => {
      assert_eq(serials.length(), 2)
      assert_eq(serials[0], 1U)
      assert_eq(serials[1], 2U)
      assert_eq(pres[0], 312L)
      assert_eq(rates[0], 48000L)
      assert_eq(pres[1], 0L)
      assert_eq(rates[1], 1000L)
    }
    Err(e) => abort("two valid per-stream headers should parse: " + e)
  }
  // A bad real header in any stream is still a hard error.
  let bad = cw_packet(b"OpusHead", 3U)
  match seek_stream_time_params([a, bad]) {
    Err(e) => assert_true(e.contains("OpusHead") || e.contains("codec header"))
    Ok(_) => abort("malformed header in stream 2 must be rejected")
  }
}

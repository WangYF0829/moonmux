// Hardening tests for CLI parsing: B6 (no integer wrap at Int32/Int64
// boundaries) and C7 (help unknown topic / extra arguments are usage errors).

///|
test "B6: parse_nonneg_i64 parses beyond Int32 without wrapping and rejects overflow" {
  let ok : Array[(String, Int64)] = [
    ("0", 0L),
    ("2147483647", 2147483647L),
    ("2147483648", 2147483648L),
    ("2147483649", 2147483649L),
    ("21474836480", 21474836480L),
    ("2147483648123", 2147483648123L),
    ("999999999999", 999999999999L),
    ("9223372036854775807", 9223372036854775807L),
  ]
  for pair in ok {
    match parse_nonneg_i64(pair.0) {
      Some(v) => assert_eq(v, pair.1)
      None => abort("expected Some for " + pair.0)
    }
  }
  let bad : Array[String] = [
    "", "-1", "+1", " 1", "1 ", "1a", "0x10", "2147483648x", "9223372036854775808",
    "99999999999999999999",
  ]
  for s in bad {
    match parse_nonneg_i64(s) {
      None => ()
      Some(v) => abort("'" + s + "' must be rejected, got " + v.to_string())
    }
  }
}

///|
test "B6: seek/chop use safe Int64 values; extract/segment reject Int32 overflow with rc2" {
  // 2147483648 / 2147483649 / 21474836480 used to wrap to negative or zero.
  match parse_args(["seek", "a.ogg", "2147483648"]) {
    Ok(Seek(p, ms, seg)) => {
      assert_eq(p, "a.ogg")
      assert_eq(ms, 2147483648L)
      assert_eq(seg, 1)
    }
    _ => abort("seek 2147483648 must parse as a positive Int64")
  }
  match parse_args(["seek", "a.ogg", "2147483649"]) {
    Ok(Seek(_, ms, _)) => assert_eq(ms, 2147483649L)
    _ => abort("seek 2147483649")
  }
  match parse_args(["seek", "a.ogg", "21474836480"]) {
    Ok(Seek(_, ms, _)) => assert_eq(ms, 21474836480L)
    _ => abort("seek 21474836480")
  }
  match parse_args(["chop", "a.ogg", "b.ogg", "2147483648", "2147483649"]) {
    Ok(Chop(_, _, start, end)) => {
      assert_eq(start, 2147483648L)
      assert_eq(end, 2147483649L)
    }
    _ => abort("chop 2147483648 2147483649")
  }
  match parse_args(["chop", "a.ogg", "b.ogg", "21474836480", "21474836481"]) {
    Ok(Chop(_, _, start, end)) => {
      assert_eq(start, 21474836480L)
      assert_eq(end, 21474836481L)
    }
    _ => abort("chop 21474836480 21474836481")
  }
  // Int64 overflow and non-digits are usage errors (exit 2 in main).
  for
    args in [
      ["seek", "a.ogg", "9223372036854775808"],
      ["seek", "a.ogg", "99999999999999999999"],
      ["chop", "a.ogg", "b.ogg", "99999999999999999999", "1"],
      ["chop", "a.ogg", "b.ogg", "0", "9223372036854775808"],
      ["seek", "a.ogg", "-2147483648"],
      ["chop", "a.ogg", "b.ogg", "-1", "5"],
    ] {
    match parse_args(args) {
      Err(e) => assert_true(e.usage.length() > 0)
      Ok(_) => abort("expected usage error for " + args[2])
    }
  }
  // A start above Int32 is valid for chop only when end > start.
  match parse_args(["chop", "a.ogg", "b.ogg", "2147483648", "2147483648"]) {
    Err(e) => assert_true(e.message.contains("greater than start_ms"))
    _ => abort("equal start/end must be rejected")
  }
  // Stream indices and segment indices are Int32-bounded: > 2147483647 is
  // rejected as an out-of-range usage error instead of wrapping.
  for
    args in [
      ["extract", "a.ogg", "2147483648", "b.ogg"],
      ["extract", "a.ogg", "21474836480", "b.ogg"],
      ["extract", "a.ogg", "4294967296", "b.ogg"],
    ] {
    match parse_args(args) {
      Err(e) => assert_true(e.message.contains("out of range"))
      _ => abort("extract index overflow must be rejected")
    }
  }
  for
    args in [
      ["seek", "a.ogg", "10", "2147483648"],
      ["seek", "a.ogg", "10", "21474836480"],
    ] {
    match parse_args(args) {
      Err(e) => assert_true(e.message.contains("out of range"))
      _ => abort("seek segment overflow must be rejected")
    }
  }
  // Valid index boundaries remain accepted; 0 is still rejected.
  match parse_args(["extract", "a.ogg", "2147483647", "b.ogg"]) {
    Ok(Extract(_, n, _)) => assert_eq(n, 2147483647)
    _ => abort("extract max Int32 index")
  }
  match parse_args(["seek", "a.ogg", "0", "2147483647"]) {
    Ok(Seek(_, ms, seg)) => {
      assert_eq(ms, 0L)
      assert_eq(seg, 2147483647)
    }
    _ => abort("seek max Int32 segment")
  }
}

///|
test "C7: help with unknown topic or extra arguments is a usage error; valid help stays exit 0" {
  match parse_args(["help", "bogus"]) {
    Err(e) => {
      assert_true(e.message.contains("unknown help topic"))
      assert_true(e.message.contains("bogus"))
      assert_true(e.usage.contains("Usage: moonmux"))
    }
    _ => abort("help bogus must fail")
  }
  match parse_args(["help", "bogus", "extra"]) {
    Err(e) => assert_true(e.message.contains("unknown help topic"))
    _ => abort("help bogus extra must fail")
  }
  for
    args in [
      ["help", "info", "extra"],
      ["help", "--help", "extra"],
      ["help", "-h", "extra"],
    ] {
    match parse_args(args) {
      Err(e) => assert_true(e.message.contains("at most one command name"))
      _ => abort("help with extra arguments must fail")
    }
  }
  match parse_args(["--help", "bogus"]) {
    Err(e) => assert_true(e.message.contains("unknown help topic"))
    _ => abort("--help bogus must fail")
  }
  // Valid help forms remain accepted.
  match parse_args(["help"]) {
    Ok(Help) => ()
    _ => abort("help")
  }
  match parse_args(["help", "--help"]) {
    Ok(Help) => ()
    _ => abort("help --help")
  }
  match parse_args(["help", "-h"]) {
    Ok(Help) => ()
    _ => abort("help -h")
  }
  match parse_args(["help", "info"]) {
    Ok(HelpFor(cmd)) => assert_eq(cmd, "info")
    _ => abort("help info")
  }
  match parse_args(["--help", "info"]) {
    Ok(HelpFor(cmd)) => assert_eq(cmd, "info")
    _ => abort("--help info")
  }
  // Plain unknown commands still yield exit-2-class errors.
  match parse_args(["bogus"]) {
    Err(e) => assert_true(e.message.contains("unknown command"))
    _ => abort("bogus command")
  }
  // usage_for remains a total text helper (does not decide exit codes).
  assert_true(usage_for("nonexistent").contains("unknown command"))
}

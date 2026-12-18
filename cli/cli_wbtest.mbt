// Unit tests for pure CLI argument parsing.

///|
test "cli: no args is a usage error; help aliases work" {
  match parse_args([]) {
    Err(e) => assert_true(e.message.contains("missing command"))
    Ok(_) => abort("empty args must fail")
  }
  for a in [["help"], ["-h"], ["--help"]] {
    match parse_args(a) {
      Ok(Help) => ()
      _ => abort("expected Help for " + a[0])
    }
  }
  match parse_args(["help", "info"]) {
    Ok(HelpFor(cmd)) => assert_eq(cmd, "info")
    _ => abort("help info should be HelpFor")
  }
  match parse_args(["version"]) {
    Ok(Version) => ()
    _ => abort("version should parse")
  }
  match parse_args(["--version"]) {
    Ok(Version) => ()
    _ => abort("--version should parse")
  }
  match parse_args(["version", "x"]) {
    Err(e) => assert_true(e.message.contains("version takes no arguments"))
    _ => abort("version x should fail")
  }
}

///|
test "cli: info/verify/dump/tags success forms and option positions" {
  match parse_args(["info", "a.ogg"]) {
    Ok(Info(path, json)) => {
      assert_eq(path, "a.ogg")
      assert_eq(json, false)
    }
    _ => abort("info a.ogg")
  }
  match parse_args(["info", "--json", "a.ogg"]) {
    Ok(Info(path, json)) => {
      assert_eq(path, "a.ogg")
      assert_eq(json, true)
    }
    _ => abort("info --json a.ogg")
  }
  match parse_args(["info", "a.ogg", "--json"]) {
    Ok(Info(path, json)) => {
      assert_eq(path, "a.ogg")
      assert_eq(json, true)
    }
    _ => abort("info a.ogg --json")
  }
  match parse_args(["verify", "b.ogg", "--json"]) {
    Ok(Verify(path, json)) => {
      assert_eq(path, "b.ogg")
      assert_eq(json, true)
    }
    _ => abort("verify b.ogg --json")
  }
  match parse_args(["dump", "c.ogg"]) {
    Ok(Dump(path, json)) => {
      assert_eq(path, "c.ogg")
      assert_eq(json, false)
    }
    _ => abort("dump c.ogg")
  }
  match parse_args(["dump", "--json", "c.ogg"]) {
    Ok(Dump(path, json)) => {
      assert_eq(path, "c.ogg")
      assert_eq(json, true)
    }
    _ => abort("dump --json c.ogg")
  }
  match parse_args(["tags", "d.ogg"]) {
    Ok(Tags(path)) => assert_eq(path, "d.ogg")
    _ => abort("tags d.ogg")
  }
}

///|
test "cli: subcommand help" {
  for cmd in ["info", "verify", "dump", "tags"] {
    let args = [cmd, "--help"]
    match parse_args(args) {
      Ok(HelpFor(got)) => assert_eq(got, cmd)
      _ => abort("expected HelpFor " + cmd)
    }
    let args2 = [cmd, "-h"]
    match parse_args(args2) {
      Ok(HelpFor(got)) => assert_eq(got, cmd)
      _ => abort("expected HelpFor " + cmd + " (-h)")
    }
  }
}

///|
test "cli: usage errors are specific and exit-code class 2" {
  // Missing file.
  match parse_args(["info"]) {
    Err(e) => assert_true(e.message.contains("missing input file"))
    _ => abort("info without file")
  }
  // Extra positional argument is named in the message.
  match parse_args(["info", "a.ogg", "b.ogg"]) {
    Err(e) => {
      assert_true(e.message.contains("extra"))
      assert_true(e.message.contains("b.ogg"))
    }
    _ => abort("info with two files")
  }
  // Unknown option.
  match parse_args(["info", "a.ogg", "--bogus"]) {
    Err(e) => assert_true(e.message.contains("--bogus"))
    _ => abort("unknown option")
  }
  // --json is valid for info/verify/dump but not tags.
  match parse_args(["tags", "a.ogg", "--json"]) {
    Err(e) => assert_true(e.message.contains("not valid"))
    _ => abort("tags --json must fail")
  }
  // Unknown command and unknown global option.
  match parse_args(["frobnicate"]) {
    Err(e) => assert_true(e.message.contains("unknown command"))
    _ => abort("unknown command")
  }
  match parse_args(["--frobnicate"]) {
    Err(e) => assert_true(e.message.contains("unknown option"))
    _ => abort("unknown global option")
  }
  // usage text is attached to subcommand errors.
  match parse_args(["verify"]) {
    Err(e) => assert_true(e.usage.contains("moonmux verify"))
    _ => abort("verify usage missing")
  }
}

///|
test "cli: usage lists all implemented commands and mentions out-of-scope" {
  let u = usage()
  assert_true(u.contains("info"))
  assert_true(u.contains("verify"))
  assert_true(u.contains("dump"))
  assert_true(u.contains("tags"))
  assert_true(u.contains("to-wav"))
  assert_true(usage_for("info").contains("moonmux info"))
  assert_true(usage_for("nonexistent").contains("unknown command"))
}

///|
test "cli: demux/mux take exactly two positional arguments" {
  match parse_args(["demux", "in.ogg", "outdir"]) {
    Ok(Demux(a, b)) => {
      assert_eq(a, "in.ogg")
      assert_eq(b, "outdir")
    }
    _ => abort("demux in.ogg outdir")
  }
  match parse_args(["mux", "dir", "out.ogg"]) {
    Ok(Mux(a, b)) => {
      assert_eq(a, "dir")
      assert_eq(b, "out.ogg")
    }
    _ => abort("mux dir out.ogg")
  }
  match parse_args(["demux"]) {
    Err(e) => assert_true(e.message.contains("missing arguments"))
    _ => abort("demux with no arguments must fail")
  }
  match parse_args(["demux", "in.ogg"]) {
    Err(e) => assert_true(e.message.contains("requires two arguments"))
    _ => abort("demux with one argument must fail")
  }
  match parse_args(["mux", "a", "b", "c"]) {
    Err(e) => assert_true(e.message.contains("takes exactly two"))
    _ => abort("mux with three arguments must fail")
  }
  match parse_args(["demux", "--json", "in.ogg", "outdir"]) {
    Err(e) => assert_true(e.message.contains("not valid"))
    _ => abort("demux --json must fail")
  }
  match parse_args(["mux", "--help"]) {
    Ok(HelpFor(cmd)) => assert_eq(cmd, "mux")
    _ => abort("mux --help")
  }
  assert_true(usage().contains("demux <input.ogg> <dir>"))
  assert_true(usage().contains("mux <dir> <output.ogg>"))
  assert_true(usage_for("demux").contains("moonmux demux"))
  assert_true(usage_for("mux").contains("moonmux mux"))
}

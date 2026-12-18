// Help/usage coverage for every command (including the M7/M8 commands).

///|
test "cli: every command accepts --help, -h and help <cmd>" {
  let cmds = [
    "info", "verify", "dump", "tags", "demux", "mux", "remux", "to-ogg", "to-wav",
    "cat", "split", "extract", "tag", "seek", "chop",
  ]
  let mut seen = 0
  for cmd in cmds {
    match parse_args([cmd, "--help"]) {
      Ok(HelpFor(got)) => assert_eq(got, cmd)
      _ => abort("--help failed for " + cmd)
    }
    match parse_args([cmd, "-h"]) {
      Ok(HelpFor(got)) => assert_eq(got, cmd)
      _ => abort("-h failed for " + cmd)
    }
    match parse_args(["help", cmd]) {
      Ok(HelpFor(got)) => assert_eq(got, cmd)
      _ => abort("help <cmd> failed for " + cmd)
    }
    let u = usage_for(cmd)
    assert_true(u.contains("moonmux " + cmd))
    assert_true(usage().contains(cmd))
    seen = seen + 1
  }
  assert_eq(seen, 15)
}

///|
test "cli: new commands reject --json and unknown options; --help wins after positionals" {
  for
    args in [
      ["cat", "--json", "a.ogg", "b.ogg"],
      ["split", "a.ogg", "dir", "--json"],
      ["extract", "a.ogg", "1", "b.ogg", "--json"],
      ["tag", "a.ogg", "b.ogg", "K=V", "--json"],
      ["seek", "a.ogg", "10", "--json"],
      ["chop", "a.ogg", "b.ogg", "0", "10", "--json"],
      ["remux", "a.ogg", "b.m4a", "--bogus"],
      ["to-ogg", "a.m4a", "b.ogg", "--bogus"],
      ["to-wav", "a.ogg", "b.wav", "--bogus"],
    ] {
    match parse_args(args) {
      Err(e) => {
        assert_true(
          e.message.contains("--json") || e.message.contains("--bogus"),
        )
        assert_true(e.usage.length() > 0)
      }
      _ => abort("options must be rejected: " + args[0])
    }
  }
  match parse_args(["remux", "a.ogg", "b.m4a", "--help"]) {
    Ok(HelpFor(got)) => assert_eq(got, "remux")
    _ => abort("--help should win after positionals")
  }
  match parse_args(["chop", "a.ogg", "b.ogg", "0", "10", "--help"]) {
    Ok(HelpFor(got)) => assert_eq(got, "chop")
    _ => abort("chop --help after positionals")
  }
}

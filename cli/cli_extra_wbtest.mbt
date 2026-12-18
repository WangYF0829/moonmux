// Parser tests for remux / to-ogg / to-wav / cat / split / extract / tag /
// seek / chop (the acceptance and editing commands added in M7/M8).

///|
test "cli: remux, to-ogg, to-wav parsing" {
  match parse_args(["remux", "in.ogg", "out.m4a"]) {
    Ok(Remux(a, b)) => {
      assert_eq(a, "in.ogg")
      assert_eq(b, "out.m4a")
    }
    _ => abort("remux parse")
  }
  match parse_args(["to-ogg", "in.m4a", "out.ogg"]) {
    Ok(ToOgg(a, b)) => {
      assert_eq(a, "in.m4a")
      assert_eq(b, "out.ogg")
    }
    _ => abort("to-ogg parse")
  }
  match parse_args(["to-wav", "in.ogg", "out.wav"]) {
    Ok(ToWav(a, b, bits)) => {
      assert_eq(a, "in.ogg")
      assert_eq(b, "out.wav")
      assert_eq(bits, 16)
    }
    _ => abort("to-wav default bits parse")
  }
  match parse_args(["to-wav", "in.ogg", "out.wav", "24"]) {
    Ok(ToWav(_, _, bits)) => assert_eq(bits, 24)
    _ => abort("to-wav 24 parse")
  }
  match parse_args(["to-wav", "in.ogg", "out.wav", "32"]) {
    Err(e) => assert_true(e.message.contains("16 or 24"))
    _ => abort("to-wav 32 bits must fail")
  }
  match parse_args(["to-wav", "in.ogg"]) {
    Err(e) => assert_true(e.message.contains("requires two arguments"))
    _ => abort("to-wav with one arg must fail")
  }
  assert_true(usage().contains("remux <in.ogg> <out.m4a>"))
  assert_true(usage().contains("to-ogg <in.m4a> <out.ogg>"))
  assert_true(usage().contains("to-wav <in.ogg> <out.wav>"))
}

///|
test "cli: cat takes one or more inputs plus an output (last positional)" {
  match parse_args(["cat", "a.ogg", "b.ogg", "out.ogg"]) {
    Ok(Cat(inputs, out)) => {
      assert_eq(inputs.length(), 2)
      assert_eq(inputs[0], "a.ogg")
      assert_eq(inputs[1], "b.ogg")
      assert_eq(out, "out.ogg")
    }
    _ => abort("cat two inputs")
  }
  match parse_args(["cat", "a.ogg", "out.ogg"]) {
    Ok(Cat(inputs, out)) => {
      assert_eq(inputs.length(), 1)
      assert_eq(out, "out.ogg")
    }
    _ => abort("cat one input")
  }
  match parse_args(["cat", "only.ogg"]) {
    Err(e) => assert_true(e.message.contains("input file and an output file"))
    _ => abort("cat with one positional must fail")
  }
}

///|
test "cli: split/extract parsing and validation" {
  match parse_args(["split", "in.ogg", "parts"]) {
    Ok(Split(a, b)) => {
      assert_eq(a, "in.ogg")
      assert_eq(b, "parts")
    }
    _ => abort("split parse")
  }
  match parse_args(["split", "in.ogg"]) {
    Err(e) => assert_true(e.message.contains("requires two arguments"))
    _ => abort("split one arg")
  }
  match parse_args(["extract", "in.ogg", "2", "out.ogg"]) {
    Ok(Extract(a, n, b)) => {
      assert_eq(a, "in.ogg")
      assert_eq(n, 2)
      assert_eq(b, "out.ogg")
    }
    _ => abort("extract parse")
  }
  match parse_args(["extract", "in.ogg", "0", "out.ogg"]) {
    Err(e) => assert_true(e.message.contains(">= 1"))
    _ => abort("extract index 0")
  }
  match parse_args(["extract", "in.ogg", "x", "out.ogg"]) {
    Err(e) => assert_true(e.message.contains("positive integer"))
    _ => abort("extract non-numeric index")
  }
  match parse_args(["extract", "in.ogg", "1"]) {
    Err(e) => assert_true(e.message.contains("three arguments"))
    _ => abort("extract missing output")
  }
}

///|
test "cli: tag edits are KEY=VALUE or KEY= and tag allows zero edits" {
  match parse_args(["tag", "in.ogg", "out.ogg", "TITLE=Moon", "ARTIST="]) {
    Ok(Tag(a, b, edits)) => {
      assert_eq(a, "in.ogg")
      assert_eq(b, "out.ogg")
      assert_eq(edits.length(), 2)
      assert_eq(edits[0], "TITLE=Moon")
      assert_eq(edits[1], "ARTIST=")
    }
    _ => abort("tag parse")
  }
  match parse_args(["tag", "in.ogg", "out.ogg"]) {
    Ok(Tag(_, _, edits)) => assert_eq(edits.length(), 0)
    _ => abort("tag with zero edits")
  }
  match parse_args(["tag", "in.ogg", "out.ogg", "NOEQUALS"]) {
    Err(e) => assert_true(e.message.contains("KEY=VALUE"))
    _ => abort("tag edit without '='")
  }
  match parse_args(["tag", "in.ogg"]) {
    Err(e) =>
      assert_true(e.message.contains("requires <input.ogg> <output.ogg>"))
    _ => abort("tag missing output")
  }
}

///|
test "cli: seek and chop numeric arguments" {
  match parse_args(["seek", "in.ogg", "2500"]) {
    Ok(Seek(p, ms, seg)) => {
      assert_eq(p, "in.ogg")
      assert_eq(ms, 2500L)
      assert_eq(seg, 1)
    }
    _ => abort("seek default segment")
  }
  match parse_args(["seek", "in.ogg", "500", "2"]) {
    Ok(Seek(_, ms, seg)) => {
      assert_eq(ms, 500L)
      assert_eq(seg, 2)
    }
    _ => abort("seek segment 2")
  }
  match parse_args(["seek", "in.ogg", "-1"]) {
    Err(_) => ()
    _ => abort("negative seek time must fail")
  }
  match parse_args(["seek", "in.ogg", "500", "0"]) {
    Err(e) => assert_true(e.message.contains(">= 1"))
    _ => abort("seek segment 0")
  }
  match parse_args(["chop", "in.ogg", "out.ogg", "1000", "3000"]) {
    Ok(Chop(a, b, s, e)) => {
      assert_eq(a, "in.ogg")
      assert_eq(b, "out.ogg")
      assert_eq(s, 1000L)
      assert_eq(e, 3000L)
    }
    _ => abort("chop parse")
  }
  match parse_args(["chop", "in.ogg", "out.ogg", "3000", "1000"]) {
    Err(e) => assert_true(e.message.contains("greater than start_ms"))
    _ => abort("chop reversed range")
  }
  match parse_args(["chop", "in.ogg", "out.ogg", "1000"]) {
    Err(e) => assert_true(e.message.contains("four arguments"))
    _ => abort("chop missing end")
  }
  assert_true(usage_for("chop").contains("moonmux chop"))
  assert_true(usage_for("seek").contains("moonmux seek"))
  assert_true(usage_for("tag").contains("moonmux tag"))
  assert_true(usage_for("cat").contains("moonmux cat"))
  assert_true(usage_for("split").contains("moonmux split"))
  assert_true(usage_for("extract").contains("moonmux extract"))
}

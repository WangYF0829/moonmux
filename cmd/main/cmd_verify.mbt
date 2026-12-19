// `verify`: strict container validation. Exit 0 when there are no error-level
// findings (warnings are allowed), 1 otherwise.

///|
fn run_verify(path : String, json : Bool) -> Int32 {
  let data = read_input_or_exit(path)
  let findings = @ogg.verify_bytes(data.exact_view())
  let pages = match @ogg.parse_pages(data.exact_view()) {
    Ok(p) => p
    Err(_) => []
  }
  let mut errors = 0
  let mut warnings = 0
  let mut i = 0
  while i < findings.length() {
    match findings[i].severity {
      Error => errors = errors + 1
      Warning => warnings = warnings + 1
    }
    i = i + 1
  }
  let packet_count = match @ogg.packets_of_pages(pages) {
    Ok(p) => p.length()
    Err(_) => 0
  }
  let streams = count_streams(pages)
  let ok = errors == 0
  if json {
    let mut fs = ""
    let mut k = 0
    while k < findings.length() {
      let f = findings[k]
      let sev = match f.severity {
        Error => "error"
        Warning => "warning"
      }
      if k > 0 {
        fs = fs + ","
      }
      fs = fs +
        "{\"severity\":" +
        jstr(sev) +
        ",\"code\":" +
        jstr(f.code) +
        ",\"message\":" +
        jstr(f.message) +
        "}"
      k = k + 1
    }
    println(
      "{\"file\":" +
      jstr(path) +
      ",\"ok\":" +
      (if ok { "true" } else { "false" }) +
      ",\"pages\":" +
      pages.length().to_string() +
      ",\"streams\":" +
      streams.to_string() +
      ",\"packets\":" +
      packet_count.to_string() +
      ",\"errors\":" +
      errors.to_string() +
      ",\"warnings\":" +
      warnings.to_string() +
      ",\"findings\":[" +
      fs +
      "]}",
    )
  } else {
    println("file: " + path)
    println(
      "pages: " +
      pages.length().to_string() +
      ", streams: " +
      streams.to_string() +
      ", packets: " +
      packet_count.to_string(),
    )
    let mut j = 0
    while j < findings.length() {
      let f = findings[j]
      let prefix = match f.severity {
        Error => "ERROR: "
        Warning => "WARNING: "
      }
      println(prefix + f.message)
      j = j + 1
    }
    if ok {
      println("result: OK (" + warnings.to_string() + " warning(s))")
    } else {
      println(
        "result: FAILED (" +
        errors.to_string() +
        " error(s), " +
        warnings.to_string() +
        " warning(s))",
      )
    }
  }
  if ok {
    0
  } else {
    1
  }
}

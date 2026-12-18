// Structural verification for parsed Ogg pages.
//
// This is not a port of a specific Rust function: it applies the RFC 3533
// invariants that the ported reader relies on and reports all findings instead
// of stopping at the first problem. It complements the strict page parser (CRC,
// version, reserved flags, truncation) and the packet state machine.

///|
pub(all) enum Severity {
  Error
  Warning
}

///|
pub(all) struct Finding {
  severity : Severity
  message : String
}

///|
/// True if any finding is an error.
pub fn has_errors(findings : Array[Finding]) -> Bool {
  for f in findings {
    match f.severity {
      Error => return true
      Warning => ()
    }
  }
  false
}

///|
/// Verify page-level invariants and packet assembly. The caller is expected to
/// have parsed the pages strictly (capture/version/CRC/truncation).
pub fn verify_pages(pages : Array[Page]) -> Array[Finding] {
  let findings : Array[Finding] = []
  if pages.length() == 0 {
    findings.push({ severity: Error, message: "no Ogg pages found", })
    return findings
  }
  // Group pages by logical stream serial (in first-seen order).
  let serials : Array[UInt32] = []
  let groups : Array[Array[Page]] = []
  let mut idx = 0
  while idx < pages.length() {
    let p = pages[idx]
    let mut g = -1
    let mut j = 0
    while j < serials.length() {
      if serials[j] == p.serial {
        g = j
        break
      }
      j = j + 1
    }
    if g < 0 {
      serials.push(p.serial)
      groups.push([])
      g = serials.length() - 1
    }
    groups[g].push(p)
    idx = idx + 1
  }
  let mut si = 0
  while si < groups.length() {
    let g = groups[si]
    let serial = serials[si]
    let tag = "stream " + serial.to_string() + ": "
    let first = g[0]
    if !is_bos(first.header_type) {
      findings.push({
        severity: Error,
        message: tag + "first page does not have BOS flag",
      })
    }
    if is_continued(first.header_type) {
      findings.push({
        severity: Error,
        message: tag + "first page has the continued flag set",
      })
    }
    if first.sequence != 0U {
      findings.push({
        severity: Error,
        message: tag +
        "first page sequence is " +
        first.sequence.to_string() +
        " (expected 0)",
      })
    }
    let mut i = 0
    while i < g.length() {
      let p = g[i]
      let seq = p.sequence.to_string()
      if i > 0 {
        if is_bos(p.header_type) {
          findings.push({
            severity: Error,
            message: tag + "page " + seq + ": BOS flag on a non-first page",
          })
        }
        let prev = g[i - 1]
        let prev_ends_continued = prev.segments.length() > 0 &&
          prev.segments[prev.segments.length() - 1] == 255
        let starts_continued = is_continued(p.header_type)
        if starts_continued != prev_ends_continued {
          findings.push({
            severity: Error,
            message: tag +
            "page " +
            seq +
            ": continued flag mismatch (page starts continued=" +
            starts_continued.to_string() +
            ", previous page ends with unfinished packet=" +
            prev_ends_continued.to_string() +
            ")",
          })
        }
        let expected = first.sequence + i.reinterpret_as_uint()
        if p.sequence != expected {
          findings.push({
            severity: Error,
            message: tag +
            "page " +
            seq +
            ": sequence gap (expected " +
            expected.to_string() +
            ")",
          })
        }
      }
      if is_eos(p.header_type) && i + 1 < g.length() {
        findings.push({
          severity: Error,
          message: tag + "page " + seq + ": EOS flag on a non-final page",
        })
      }
      if i + 1 == g.length() && !is_eos(p.header_type) {
        findings.push({
          severity: Error,
          message: tag + "last page " + seq + " does not have the EOS flag",
        })
      }
      let mut ends = 0
      for s in p.segments {
        if s < 255 {
          ends = ends + 1
        }
      }
      if ends > 0 && p.granule_position == -1L {
        findings.push({
          severity: Warning,
          message: tag +
          "page " +
          seq +
          ": contains " +
          ends.to_string() +
          " completed packet(s) but granule position is -1",
        })
      }
      if p.granule_position < -1L {
        findings.push({
          severity: Warning,
          message: tag +
          "page " +
          seq +
          ": negative granule position other than -1",
        })
      }
      i = i + 1
    }
    // The stream's final page must not leave a packet unfinished.
    let last_page = g[g.length() - 1]
    if last_page.segments.length() > 0 &&
      last_page.segments[last_page.segments.length() - 1] == 255 {
      findings.push({
        severity: Error,
        message: tag +
        "stream ends with an unfinished packet (final page's last segment is 255)",
      })
    }
    si = si + 1
  }
  // Packet assembly (BOS/continuation order, cross-page gluing).
  match packets_of_pages(pages) {
    Ok(_) => ()
    Err(e) =>
      findings.push({
        severity: Error,
        message: "packet assembly failed: " + e.describe(),
      })
  }
  findings
}

///|
/// Verify a whole Ogg byte buffer using RFC 3533 / RustAudio/ogg semantics:
/// non-page bytes between valid pages (leading, inter-page, trailing) are
/// recaptured and reported as warnings; a page that starts with a valid
/// capture pattern but is malformed (bad CRC/version/flags/truncated) is an
/// error. All findings are returned; `has_errors` decides the exit code.
pub fn verify_bytes(data : BytesView) -> Array[Finding] {
  let findings : Array[Finding] = []
  let pages : Array[Page] = []
  let n = data.length()
  if n == 0 {
    findings.push({ severity: Error, message: "empty input (no Ogg pages)", })
    return findings
  }
  let mut pos = 0
  let mut page_error = false
  while pos < n {
    let at = find_capture(data, pos)
    if at < 0 {
      findings.push({
        severity: Warning,
        message: "trailing non-page bytes: " +
        (n - pos).to_string() +
        " byte(s) at offset " +
        pos.to_string(),
      })
      break
    }
    if at > pos {
      findings.push({
        severity: Warning,
        message: "skipped " +
        (at - pos).to_string() +
        " non-page byte(s) at offset " +
        pos.to_string(),
      })
    }
    match parse_page_at(data, at, verify_crc=true) {
      Ok((p, next)) => {
        pages.push(p)
        pos = next
      }
      Err(e) => {
        findings.push({
          severity: Error,
          message: "at offset " + at.to_string() + ": " + e.describe(),
        })
        page_error = true
        break
      }
    }
  }
  if pages.length() == 0 {
    if !page_error {
      findings.push({ severity: Error, message: "no Ogg pages found", })
    }
    return findings
  }
  let structural = verify_pages(pages)
  for f in structural {
    findings.push(f)
  }
  findings
}

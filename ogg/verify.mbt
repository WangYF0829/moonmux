// ---------------------------------------------------------------------------
// RustAudio/ogg 0.9.1 — BSD-3-Clause notice（随包保留；完整文本亦见
// LICENSES/RustAudio-ogg-BSD-3-Clause.txt 与 THIRD_PARTY.md）
// This source file is distributed with moonmux's Ogg layer, which ports or
// exercises RustAudio/ogg 0.9.1. The upstream copyright, conditions and
// disclaimer are retained verbatim below:
//
// NOTE:
// The full list of contributors can be obtained by looking
// at the VCS log (originally, this crate was git versioned,
// there you can do "git shortlog -sn" for this task).
//
// License text
// ------------
// Copyright (c) 2016-2017 est31 <MTest31@outlook.com> and contributors
// Copyright (c) 2002-2015 Xiph.org Foundation
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// - Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// - Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// - Neither the name of the Xiph.org Foundation nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// ``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION
// OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
// ---------------------------------------------------------------------------
// Structural verification for parsed Ogg pages.
//
// This is not a port of a specific Rust function: it applies the RFC 3533
// invariants that the ported reader relies on and reports all findings instead
// of stopping at the first problem. It complements the strict page parser (CRC,
// version, reserved flags, truncation) and the packet state machine.
//
// Every finding carries a stable machine-readable `code` matching the
// independent Python oracle (`tools/oracle/ogg_oracle.py`); `severity` and
// `message` remain for humans. Codes are part of the differential contract
// checked by `tools/verify_ogg_cli.py`.

///|
pub(all) enum Severity {
  Error
  Warning
}

///|
pub(all) struct Finding {
  severity : Severity
  /// Stable machine-readable code (e.g. `bad_crc`, `missing_eos`,
  /// `granule_set_without_packet_end`, `late_bos`).
  code : String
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
fn index_of_serial(arr : Array[UInt32], v : UInt32) -> Int32 {
  let mut i = 0
  while i < arr.length() {
    if arr[i] == v {
      return i
    }
    i = i + 1
  }
  -1
}

///|
fn has_error_code(findings : Array[Finding], code : String) -> Bool {
  for f in findings {
    match f.severity {
      Error => if f.code == code { return true }
      Warning => ()
    }
  }
  false
}

///|
/// Verify page-level invariants and packet assembly. The caller is expected to
/// have parsed the pages (strictly for CRC/version/truncation; reserved flag
/// bits are reported here as `reserved_flag_bits`, mirroring the oracle).
pub fn verify_pages(pages : Array[Page]) -> Array[Finding] {
  let findings : Array[Finding] = []
  if pages.length() == 0 {
    findings.push({
      severity: Error,
      code: "no_ogg_pages",
      message: "no Ogg pages found",
    })
    return findings
  }
  // Physical-order rule for grouped multiplexing (RFC 3533 §4 / Appendix A):
  // all BOS pages of a group must precede every data page. A new logical
  // stream may only start with BOS after data pages when every earlier stream
  // has already ended (chained streams). Late BOS while any earlier stream is
  // still open is an error.
  let seen_serials : Array[UInt32] = []
  let ended_serials : Array[UInt32] = []
  let mut seen_data_page = false
  let mut pi = 0
  while pi < pages.length() {
    let p = pages[pi]
    let first_seen = index_of_serial(seen_serials, p.serial) < 0
    if first_seen && is_bos(p.header_type) && seen_data_page {
      let open_tags : Array[String] = []
      for s in seen_serials {
        if index_of_serial(ended_serials, s) < 0 {
          open_tags.push(s.to_string())
        }
      }
      if open_tags.length() > 0 {
        findings.push({
          severity: Error,
          code: "late_bos",
          message: "page " +
          pi.to_string() +
          " (serial " +
          p.serial.to_string() +
          "): BOS page for a new logical stream appears after data pages while stream(s) " +
          open_tags[0] +
          " have not ended; grouped multiplexing requires all BOS pages before any data page",
        })
      }
    }
    if first_seen {
      seen_serials.push(p.serial)
    }
    if is_eos(p.header_type) && index_of_serial(ended_serials, p.serial) < 0 {
      ended_serials.push(p.serial)
    }
    if !is_bos(p.header_type) {
      seen_data_page = true
    }
    pi = pi + 1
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
        code: "missing_bos",
        message: tag + "first page does not have BOS flag",
      })
    }
    if is_continued(first.header_type) {
      findings.push({
        severity: Error,
        code: "unexpected_continuation",
        message: tag + "first page has the continued flag set",
      })
    }
    if first.sequence != 0U {
      findings.push({
        severity: Error,
        code: "sequence_start_nonzero",
        message: tag +
        "first page sequence is " +
        first.sequence.to_string() +
        " (expected 0)",
      })
    }
    let mut seen_eos = false
    let mut i = 0
    while i < g.length() {
      let p = g[i]
      let seq = p.sequence.to_string()
      if i > 0 {
        if is_bos(p.header_type) {
          findings.push({
            severity: Error,
            code: "duplicate_bos",
            message: tag + "page " + seq + ": BOS flag on a non-first page",
          })
        }
        if seen_eos {
          findings.push({
            severity: Error,
            code: "page_after_eos",
            message: tag +
            "page " +
            seq +
            ": page appears after a page carrying the EOS flag",
          })
        }
        let prev = g[i - 1]
        let prev_ends_continued = prev.segments.length() > 0 &&
          prev.segments[prev.segments.length() - 1] == 255
        let starts_continued = is_continued(p.header_type)
        if starts_continued != prev_ends_continued {
          findings.push({
            severity: Error,
            code: if starts_continued {
              "unexpected_continuation"
            } else {
              "continuation_flag_missing"
            },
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
          let delta = (p.sequence.to_uint64() - expected.to_uint64()) &
            0xFFFFFFFFUL
          let code = if delta < 0x80000000UL {
            "sequence_gap"
          } else {
            "sequence_out_of_order"
          }
          findings.push({
            severity: Error,
            code,
            message: tag +
            "page " +
            seq +
            ": sequence gap (expected " +
            expected.to_string() +
            ")",
          })
        }
      }
      if is_eos(p.header_type) {
        seen_eos = true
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
          code: "granule_minus_one_with_packet_end",
          message: tag +
          "page " +
          seq +
          ": contains " +
          ends.to_string() +
          " completed packet(s) but granule position is -1",
        })
      }
      if ends == 0 && p.granule_position != -1L {
        findings.push({
          severity: Warning,
          code: "granule_set_without_packet_end",
          message: tag +
          "page " +
          seq +
          ": carries granule " +
          p.granule_position.to_string() +
          " but no packet ends on it (RFC 3533 uses -1 for that case)",
        })
      }
      if p.granule_position < -1L {
        findings.push({
          severity: Warning,
          code: "granule_negative_other_than_minus_one",
          message: tag +
          "page " +
          seq +
          ": negative granule position other than -1",
        })
      }
      i = i + 1
    }
    let last_page = g[g.length() - 1]
    if !seen_eos {
      findings.push({
        severity: Error,
        code: "missing_eos",
        message: tag +
        "last page " +
        last_page.sequence.to_string() +
        " does not have the EOS flag",
      })
    }
    // The stream's final page must not leave a packet unfinished.
    if last_page.segments.length() > 0 &&
      last_page.segments[last_page.segments.length() - 1] == 255 {
      findings.push({
        severity: Error,
        code: "incomplete_packet",
        message: tag +
        "stream ends with an unfinished packet (final page's last segment is 255)",
      })
    }
    si = si + 1
  }
  // Packet assembly (BOS/continuation order, cross-page gluing). Failures
  // already explained by a structural finding above (missing/duplicate BOS,
  // continuation mismatch) are not double-reported.
  match packets_of_pages(pages) {
    Ok(_) => ()
    Err(e) => {
      let explained = has_error_code(findings, "missing_bos") ||
        has_error_code(findings, "duplicate_bos") ||
        has_error_code(findings, "continuation_flag_missing") ||
        has_error_code(findings, "unexpected_continuation")
      if !explained {
        findings.push({
          severity: Error,
          code: "packet_assembly_failed",
          message: "packet assembly failed: " + e.describe(),
        })
      }
    }
  }
  findings
}

///|
/// Classify a `Truncated` page parse failure from the raw bytes at `at`
/// (`parse_page_at` keeps one `Truncated` variant for all three stages).
fn truncated_page_code(data : BytesView, at : Int32) -> String {
  let n = data.length()
  if n - at < HEADER_SIZE {
    return "truncated_header"
  }
  let nseg = data[at + 26].to_int()
  if n - at < HEADER_SIZE + nseg {
    return "truncated_segment_table"
  }
  "truncated_payload"
}

///|
/// Verify a whole Ogg byte buffer using RFC 3533 / RustAudio/ogg semantics:
/// non-page bytes between valid pages (leading, inter-page, trailing) are
/// recaptured and reported as warnings; a page that starts with a valid
/// capture pattern but is malformed (bad CRC/version/flags/truncated) is an
/// error. All findings are returned; `has_errors` decides the exit code.
///
/// Error/warning codes follow the independent oracle:
///   bad_crc, invalid_version, reserved_flag_bits, truncated_header,
///   truncated_segment_table, truncated_payload, empty_input, no_ogg_pages,
///   missing_bos, duplicate_bos, missing_eos, page_after_eos, sequence_gap,
///   sequence_out_of_order, continuation_flag_missing,
///   unexpected_continuation, incomplete_packet, late_bos,
///   packet_assembly_failed
///   leading_junk, skipped_junk, trailing_junk,
///   granule_set_without_packet_end, granule_minus_one_with_packet_end,
///   granule_negative_other_than_minus_one
pub fn verify_bytes(data : BytesView) -> Array[Finding] {
  let findings : Array[Finding] = []
  let pages : Array[Page] = []
  let n = data.length()
  if n == 0 {
    findings.push({
      severity: Error,
      code: "empty_input",
      message: "empty input (no Ogg pages)",
    })
    return findings
  }
  let mut pos = 0
  let mut page_error = false
  while pos < n {
    let at = find_capture(data, pos)
    if at < 0 {
      // With no pages at all, junk-only input is reported as no_ogg_pages
      // (no separate trailing_junk warning), matching the oracle.
      if pages.length() > 0 && !page_error {
        findings.push({
          severity: Warning,
          code: "trailing_junk",
          message: "trailing non-page bytes: " +
          (n - pos).to_string() +
          " byte(s) at offset " +
          pos.to_string(),
        })
      }
      break
    }
    if at > pos {
      findings.push({
        severity: Warning,
        code: if pos == 0 {
          "leading_junk"
        } else {
          "skipped_junk"
        },
        message: "skipped " +
        (at - pos).to_string() +
        " non-page byte(s) at offset " +
        pos.to_string(),
      })
    }
    match parse_page_at(data, at, verify_crc=true, allow_reserved_flags=true) {
      Ok((p, next)) => {
        if (p.header_type & 0xF8) != 0 {
          findings.push({
            severity: Error,
            code: "reserved_flag_bits",
            message: "at offset " +
            at.to_string() +
            ": reserved Ogg header-type flag bits set: " +
            p.header_type.to_string(),
          })
        }
        pages.push(p)
        pos = next
      }
      Err(e) => {
        let code = match e {
          CrcMismatch(_, _) => "bad_crc"
          InvalidVersion(_) => "invalid_version"
          InvalidFlags(_) => "reserved_flag_bits"
          Truncated(_) => truncated_page_code(data, at)
          NoCapturePattern => "no_ogg_pages"
          InvalidData(_) => "invalid_page"
        }
        findings.push({
          severity: Error,
          code,
          message: "at offset " + at.to_string() + ": " + e.describe(),
        })
        page_error = true
        break
      }
    }
  }
  if pages.length() == 0 {
    if !page_error {
      findings.push({
        severity: Error,
        code: "no_ogg_pages",
        message: "no Ogg pages found",
      })
    }
    return findings
  }
  let structural = verify_pages(pages)
  for f in structural {
    findings.push(f)
  }
  findings
}

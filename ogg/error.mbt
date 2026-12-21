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
// Error type for the Ogg container layer.
//
// The variants mirror the failures of RustAudio/ogg's `OggReadError` plus
// explicit structural checks of RFC 3533. `describe` is for user-facing text;
// CLI exit-code mapping should match on the variant, not on the string.

///|
pub(all) enum OggError {
  /// No "OggS" capture pattern was found.
  NoCapturePattern
  /// The stream structure version byte was not zero.
  InvalidVersion(Int32)
  /// Reserved header-type flag bits (3..7) were set.
  InvalidFlags(Int32)
  /// A page header, segment table or payload ends before its declared length.
  /// Carries the byte offset of the page start.
  Truncated(Int32)
  /// Stored CRC-32 does not match the computed value: (stored, computed).
  CrcMismatch(UInt32, UInt32)
  /// A structural constraint was violated; carries a human-readable reason.
  InvalidData(String)
}

///|
fn hex32(v : UInt32) -> String {
  let digits : Array[String] = [
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
  ]
  let mut s = ""
  let mut i = 7
  while i >= 0 {
    let d = ((v >> (i * 4)) & 0xFU).reinterpret_as_int()
    s = s + digits[d]
    i = i - 1
  }
  "0x" + s
}

///|
/// Human-readable message for an `OggError`.
pub fn OggError::describe(self : OggError) -> String {
  match self {
    NoCapturePattern => "no OggS capture pattern found"
    InvalidVersion(v) => "invalid Ogg stream structure version " + v.to_string()
    InvalidFlags(f) =>
      "reserved Ogg header-type flag bits set: " +
      hex32(f.reinterpret_as_uint())
    Truncated(off) => "truncated Ogg page at byte offset " + off.to_string()
    CrcMismatch(stored, computed) =>
      "Ogg page CRC mismatch: stored " +
      hex32(stored) +
      ", computed " +
      hex32(computed)
    InvalidData(msg) => "invalid Ogg data: " + msg
  }
}

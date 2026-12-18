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

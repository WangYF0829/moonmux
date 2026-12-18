// Errors for the codec metadata layer (`OpusHead`, `Vorbis ID`, comments).

///|
pub(all) enum CodecError {
  /// A header was shorter than its minimum fixed size.
  TooShort(String)
  /// Magic bytes did not match the expected header type.
  BadMagic(String)
  /// A version field has an unsupported value.
  UnsupportedVersion(String, Int32)
  /// Any other invalid field/structure; carries the reason.
  InvalidData(String)
  /// A string field was not valid UTF-8.
  InvalidUtf8(String)
}

///|
/// Human-readable message for a `CodecError`.
pub fn CodecError::describe(self : CodecError) -> String {
  match self {
    TooShort(what) => what + " is too short"
    BadMagic(what) => "bad magic for " + what
    UnsupportedVersion(what, v) =>
      what + " has unsupported version " + v.to_string()
    InvalidData(msg) => msg
    InvalidUtf8(what) => what + " is not valid UTF-8"
  }
}

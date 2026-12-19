// Command-line argument parsing for the rewritten moonmux CLI.
// Pure logic only: takes argv (without program name), returns a Command or a
// help/usage text. No file I/O happens here.

///|
pub const VERSION : String = "0.10.0"

///|
pub(all) enum Command {
  Info(String, Bool)
  Verify(String, Bool)
  Dump(String, Bool)
  Tags(String)
  Demux(String, String)
  Mux(String, String)
  Remux(String, String)
  ToOgg(String, String)
  ToWav(String, String, Int32)
  Cat(Array[String], String)
  Split(String, String)
  Extract(String, Int32, String)
  Tag(String, String, Array[String])
  Seek(String, Int64, Int32)
  Chop(String, String, Int64, Int64)
  Version
  Help
  HelpFor(String)
}

///|
pub(all) struct CliError {
  message : String
  usage : String
}

///|
/// Global usage text.
pub fn usage() -> String {
  let s = StringBuilder()
  s.write_string(
    "moonmux " +
    VERSION +
    " — Ogg/WAV container toolkit\n\n" +
    "Usage: moonmux <command> [options]\n\n" +
    "Commands:\n" +
    "  info <file> [--json]     show container/stream information\n" +
    "  verify <file> [--json]   validate Ogg structure (CRC, BOS/EOS, sequence, continuation)\n" +
    "  dump <file> [--json]     list pages (offset, serial, sequence, granule, flags, sizes)\n" +
    "  tags <file>              list identification/vendor/comments per stream\n" +
    "  demux <input.ogg> <dir>  extract one packet file per logical stream + manifest\n" +
    "  mux <dir> <output.ogg>   rebuild an Ogg file from a demux directory\n" +
    "  remux <in.ogg> <out.m4a> Ogg Opus -> Opus-in-MP4 (no decode; single stream)\n" +
    "  to-ogg <in.m4a> <out.ogg> MP4 (Opus) -> Ogg Opus\n" +
    "  to-wav <in.ogg> <out.wav> [16|24]  decode Ogg Opus/Vorbis to WAV PCM\n" +
    "  cat <a.ogg> ... <out.ogg> concatenate Ogg files (serial collisions remapped)\n" +
    "  split <in.ogg> <dir>     split a chained Ogg file into part1.ogg, part2.ogg, ...\n" +
    "  extract <in.ogg> <n> <out.ogg>  page-exact copy of logical stream n\n" +
    "  tag <in.ogg> <out.ogg> [KEY=VALUE ...]  rewrite comments (KEY= deletes)\n" +
    "  seek <in.ogg> <ms> [segment]  page at or before a time (read-only)\n" +
    "  chop <in.ogg> <out.ogg> <start_ms> <end_ms>  page-precision trim\n" +
    "  version                  print the version\n" +
    "  help [command]           show this help or a command's usage\n\n" +
    "Options:\n" +
    "  -h, --help               show help (also after a command)\n" +
    "  --version                print the version\n\n" +
    "Exit codes: 0 success; 1 data/validation error; 2 usage or I/O error.\n" +
    "Decoding for to-wav uses the pure-MoonBit LL728/moonopus (CELT mono) and\n" +
    "LL728/moonvorbis decoders; other codecs/modes are rejected with a message.\n",
  )
  s.to_string()
}

///|
fn usage_info() -> String {
  "Usage: moonmux info <file> [--json]\n  Show container and stream information (Ogg; WAV when built).\n"
}

///|
fn usage_verify() -> String {
  "Usage: moonmux verify <file> [--json]\n  Validate an Ogg file: page CRC, BOS/EOS, sequence continuity,\n  continuation flags and packet assembly. Exit 0 if no errors.\n"
}

///|
fn usage_dump() -> String {
  "Usage: moonmux dump <file> [--json]\n  List every Ogg page with offset, length, serial, sequence, granule,\n  flags, segment count and payload length. --json also includes packets.\n"
}

///|
fn usage_tags() -> String {
  "Usage: moonmux tags <file>\n  Print vendor string and user comments per audio stream.\n"
}

///|
fn usage_demux() -> String {
  "Usage: moonmux demux <input.ogg> <outdir>\n  Extract every packet of every logical stream into <outdir>/s<N>/NNNNNN.bin\n  and write <outdir>/manifest.txt (needed by `mux`). <outdir> must not exist.\n  The whole input is validated and reassembled in memory before anything is written.\n"
}

///|
fn usage_mux() -> String {
  "Usage: moonmux mux <dir> <output.ogg>\n  Rebuild a single Ogg physical stream from a directory produced by `demux`.\n  All BOS pages are written first, then the remaining packets stream by stream.\n  <output.ogg> must not exist; the result is validated before it is written.\n"
}

///|
fn usage_remux() -> String {
  "Usage: moonmux remux <input.ogg> <output.m4a>\n  Remux a single-stream, non-chained Ogg Opus file into Opus-in-MP4.\n  Audio packets are copied; no decoding. Input is verified first and the\n  result is self-inspected before it is written.\n"
}

///|
fn usage_to_ogg() -> String {
  "Usage: moonmux to-ogg <input.m4a> <output.ogg>\n  Convert a single-track Opus-in-MP4 file back to Ogg Opus. Audio packets are\n  copied byte-for-byte; OpusHead comes from dOps; comments are not preserved\n  (a minimal OpusTags is written).\n"
}

///|
fn usage_to_wav() -> String {
  "Usage: moonmux to-wav <input.ogg> <output.wav> [16|24]\n  Decode a single Ogg Opus or Ogg Vorbis stream to PCM WAV (16-bit default,\n  or 24-bit). Opus decoding is provided by LL728/moonopus@0.2.2 (CELT-only,\n  mono, fullband configs 28-31); Vorbis decoding by LL728/moonvorbis@0.1.4.\n"
}

///|
fn usage_cat() -> String {
  "Usage: moonmux cat <a.ogg> <b.ogg> [...] <output.ogg>\n  Concatenate Ogg files into one physical stream. Pages are passed through\n  byte-for-byte unless a serial collides with an earlier file, in which case\n  that page is re-encoded with a fresh serial (CRC recomputed).\n"
}

///|
fn usage_split() -> String {
  "Usage: moonmux split <input.ogg> <outdir>\n  Split a chained Ogg stream at its chain boundaries into <outdir>/part1.ogg,\n  part2.ogg, ... Pages are copied byte-for-byte. <outdir> must not exist.\n"
}

///|
fn usage_extract() -> String {
  "Usage: moonmux extract <input.ogg> <n> <output.ogg>\n  Copy logical stream number <n> (1-based, order of first appearance) into a\n  standalone Ogg file. Pages of the selected stream are copied byte-for-byte.\n"
}

///|
fn usage_tag() -> String {
  "Usage: moonmux tag <input.ogg> <output.ogg> [KEY=VALUE ...]\n  Rewrite the comment header (OpusTags or VorbisComment) of a single-stream\n  Ogg file. KEY=VALUE replaces all entries with that key; KEY= deletes them.\n  With no edits the comment packet is kept unchanged.\n"
}

///|
fn usage_seek() -> String {
  "Usage: moonmux seek <input.ogg> <ms> [segment]\n  Print the page at or before the given millisecond (page index, byte offset,\n  page start time). <segment> selects a chained segment (default 1).\n"
}

///|
fn usage_chop() -> String {
  "Usage: moonmux chop <input.ogg> <output.ogg> <start_ms> <end_ms>\n  Page-precision trim of a single-stream Ogg file. Header pages are kept and\n  the output timeline starts at 0 (Opus pre-skip is cleared). Page boundaries\n  mean the cut may be up to one page earlier/later than requested.\n"
}

///|
/// Per-command usage text; `command` is the subcommand name.
pub fn usage_for(command : String) -> String {
  match command {
    "info" => usage_info()
    "verify" => usage_verify()
    "dump" => usage_dump()
    "tags" => usage_tags()
    "demux" => usage_demux()
    "mux" => usage_mux()
    "remux" => usage_remux()
    "to-ogg" => usage_to_ogg()
    "to-wav" => usage_to_wav()
    "cat" => usage_cat()
    "split" => usage_split()
    "extract" => usage_extract()
    "tag" => usage_tag()
    "seek" => usage_seek()
    "chop" => usage_chop()
    "help" | "version" => usage()
    _ => "moonmux: unknown command '" + command + "'\n\n" + usage()
  }
}

///|
fn is_known_command(command : String) -> Bool {
  match command {
    "info"
    | "verify"
    | "dump"
    | "tags"
    | "demux"
    | "mux"
    | "remux"
    | "to-ogg"
    | "to-wav"
    | "cat"
    | "split"
    | "extract"
    | "tag"
    | "seek"
    | "chop"
    | "help"
    | "version" => true
    _ => false
  }
}

///|
fn usage_of(command : String) -> String {
  match command {
    "info" => usage_info()
    "verify" => usage_verify()
    "dump" => usage_dump()
    "tags" => usage_tags()
    "demux" => usage_demux()
    "mux" => usage_mux()
    "remux" => usage_remux()
    "to-ogg" => usage_to_ogg()
    "to-wav" => usage_to_wav()
    "cat" => usage_cat()
    "split" => usage_split()
    "extract" => usage_extract()
    "tag" => usage_tag()
    "seek" => usage_seek()
    "chop" => usage_chop()
    _ => usage()
  }
}

///|
/// Strict non-negative decimal Int64 for numeric CLI arguments (rejects
/// signs, whitespace, non-digits and overflow above 2^63-1). Returns `None`
/// otherwise. No value is ever wrapped or truncated.
fn parse_nonneg_i64(s : String) -> Int64? {
  if s.length() == 0 {
    return None
  }
  let mut v : Int64 = 0L
  let mut i = 0
  while i < s.length() {
    match s.get_char(i) {
      Some(c) => {
        let d = c.to_int() - 48
        if d < 0 || d > 9 {
          return None
        }
        if v > (9223372036854775807L - d.to_int64()) / 10L {
          return None
        }
        v = v * 10L + d.to_int64()
      }
      None => return None
    }
    i = i + 1
  }
  Some(v)
}

///|
/// Parse argv (without the program name).
///
/// Contract:
///   - `moonmux`, `moonmux help`, `moonmux -h`, `moonmux --help` -> Help
///   - `moonmux version`, `moonmux --version` -> Version
///   - `<cmd> --help` / `<cmd> -h` -> HelpFor(cmd)
///   - options (`--json`, `--help`) may appear before or after the path
///   - any other option or extra positional is a usage error (exit 2)
pub fn parse_args(args : Array[String]) -> Result[Command, CliError] {
  if args.length() == 0 {
    return Err({ message: "missing command", usage: usage(), })
  }
  let first = args[0]
  if first == "help" || first == "-h" || first == "--help" {
    if args.length() == 1 {
      return Ok(Help)
    }
    let topic = args[1]
    if topic == "--help" || topic == "-h" {
      if args.length() > 2 {
        return Err({
          message: "help takes at most one command name; extra: " + args[2],
          usage: usage(),
        })
      }
      return Ok(Help)
    }
    if !is_known_command(topic) {
      return Err({
        message: "unknown help topic: '" + topic + "'",
        usage: usage(),
      })
    }
    if args.length() > 2 {
      return Err({
        message: "help takes at most one command name; extra: " + args[2],
        usage: usage(),
      })
    }
    return Ok(HelpFor(topic))
  }
  if first == "version" || first == "--version" {
    if args.length() > 1 {
      return Err({ message: "version takes no arguments", usage: usage(), })
    }
    return Ok(Version)
  }
  if !is_known_command(first) {
    if first.has_prefix("-") {
      return Err({ message: "unknown option: " + first, usage: usage(), })
    }
    return Err({ message: "unknown command: " + first, usage: usage(), })
  }
  // Parse the remaining arguments of a known subcommand.
  let cmd = first
  let mut json = false
  let mut help = false
  let positional : Array[String] = []
  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      help = true
    } else if a == "--json" {
      if cmd != "info" && cmd != "verify" && cmd != "dump" {
        return Err({
          message: "option --json is not valid for '" + cmd + "'",
          usage: usage_of(cmd),
        })
      }
      json = true
    } else if a.has_prefix("-") && a != "-" {
      return Err({ message: "unknown option: " + a, usage: usage_of(cmd), })
    } else {
      positional.push(a)
    }
    i = i + 1
  }
  if help {
    return Ok(HelpFor(cmd))
  }
  if cmd == "cat" {
    if positional.length() < 2 {
      return Err({
        message: "'cat' requires at least one input file and an output file: <a.ogg> [...] <output.ogg>",
        usage: usage_of(cmd),
      })
    }
    let inputs : Array[String] = []
    let mut k = 0
    while k + 1 < positional.length() {
      inputs.push(positional[k])
      k = k + 1
    }
    return Ok(Cat(inputs, positional[positional.length() - 1]))
  }
  if cmd == "split" {
    if positional.length() < 2 {
      return Err({
        message: "'split' requires two arguments: <input.ogg> <outdir>",
        usage: usage_of(cmd),
      })
    }
    if positional.length() > 2 {
      return Err({
        message: "'split' takes exactly two arguments; extra: " + positional[2],
        usage: usage_of(cmd),
      })
    }
    return Ok(Split(positional[0], positional[1]))
  }
  if cmd == "extract" {
    if positional.length() < 3 {
      return Err({
        message: "'extract' requires three arguments: <input.ogg> <stream-index> <output.ogg>",
        usage: usage_of(cmd),
      })
    }
    if positional.length() > 3 {
      return Err({
        message: "'extract' takes exactly three arguments; extra: " +
        positional[3],
        usage: usage_of(cmd),
      })
    }
    let n = match parse_nonneg_i64(positional[1]) {
      Some(v) =>
        if v < 1L {
          return Err({
            message: "stream index must be >= 1 (got '" + positional[1] + "')",
            usage: usage_of(cmd),
          })
        } else if v > 2147483647L {
          return Err({
            message: "stream index is out of range (max 2147483647): '" +
            positional[1] +
            "'",
            usage: usage_of(cmd),
          })
        } else {
          v.to_int()
        }
      None =>
        return Err({
          message: "stream index must be a positive integer (got '" +
          positional[1] +
          "')",
          usage: usage_of(cmd),
        })
    }
    return Ok(Extract(positional[0], n, positional[2]))
  }
  if cmd == "tag" {
    if positional.length() < 2 {
      return Err({
        message: "'tag' requires <input.ogg> <output.ogg> [KEY=VALUE ...]",
        usage: usage_of(cmd),
      })
    }
    let edits : Array[String] = []
    let mut k = 2
    while k < positional.length() {
      if !positional[k].contains("=") {
        return Err({
          message: "tag edit must be KEY=VALUE or KEY= (got '" +
          positional[k] +
          "')",
          usage: usage_of(cmd),
        })
      }
      edits.push(positional[k])
      k = k + 1
    }
    return Ok(Tag(positional[0], positional[1], edits))
  }
  if cmd == "seek" {
    if positional.length() < 2 {
      return Err({
        message: "'seek' requires <input.ogg> <ms> [segment]",
        usage: usage_of(cmd),
      })
    }
    if positional.length() > 3 {
      return Err({
        message: "'seek' takes two or three arguments; extra: " + positional[3],
        usage: usage_of(cmd),
      })
    }
    let ms = match parse_nonneg_i64(positional[1]) {
      Some(v) => v
      None =>
        return Err({
          message: "seek time must be a non-negative integer (milliseconds), got '" +
          positional[1] +
          "'",
          usage: usage_of(cmd),
        })
    }
    let seg = if positional.length() == 3 {
      match parse_nonneg_i64(positional[2]) {
        Some(v) =>
          if v < 1L {
            return Err({
              message: "segment index must be >= 1 (got '" +
              positional[2] +
              "')",
              usage: usage_of(cmd),
            })
          } else if v > 2147483647L {
            return Err({
              message: "segment index is out of range (max 2147483647): '" +
              positional[2] +
              "'",
              usage: usage_of(cmd),
            })
          } else {
            v.to_int()
          }
        None =>
          return Err({
            message: "segment index must be a positive integer (got '" +
            positional[2] +
            "'",
            usage: usage_of(cmd),
          })
      }
    } else {
      1
    }
    return Ok(Seek(positional[0], ms, seg))
  }
  if cmd == "chop" {
    if positional.length() < 4 {
      return Err({
        message: "'chop' requires four arguments: <input.ogg> <output.ogg> <start_ms> <end_ms>",
        usage: usage_of(cmd),
      })
    }
    if positional.length() > 4 {
      return Err({
        message: "'chop' takes exactly four arguments; extra: " + positional[4],
        usage: usage_of(cmd),
      })
    }
    let start = match parse_nonneg_i64(positional[2]) {
      Some(v) => v
      None =>
        return Err({
          message: "chop start_ms must be a non-negative integer (got '" +
          positional[2] +
          "'",
          usage: usage_of(cmd),
        })
    }
    let end = match parse_nonneg_i64(positional[3]) {
      Some(v) => v
      None =>
        return Err({
          message: "chop end_ms must be a non-negative integer (got '" +
          positional[3] +
          "'",
          usage: usage_of(cmd),
        })
    }
    if end <= start {
      return Err({
        message: "chop end_ms must be greater than start_ms",
        usage: usage_of(cmd),
      })
    }
    return Ok(Chop(positional[0], positional[1], start, end))
  }
  if cmd == "demux" ||
    cmd == "mux" ||
    cmd == "remux" ||
    cmd == "to-ogg" ||
    cmd == "to-wav" {
    if positional.length() == 0 {
      return Err({
        message: "missing arguments for '" + cmd + "'",
        usage: usage_of(cmd),
      })
    }
    if positional.length() < 2 {
      let shape = if cmd == "demux" {
        "<input.ogg> <outdir>"
      } else if cmd == "mux" {
        "<dir> <output.ogg>"
      } else if cmd == "remux" {
        "<input.ogg> <output.m4a>"
      } else if cmd == "to-ogg" {
        "<input.m4a> <output.ogg>"
      } else {
        "<input.ogg> <output.wav> [16|24]"
      }
      return Err({
        message: "'" + cmd + "' requires two arguments: " + shape,
        usage: usage_of(cmd),
      })
    }
    let max_args = if cmd == "to-wav" { 3 } else { 2 }
    if positional.length() > max_args {
      let what = if cmd == "to-wav" {
        "two or three arguments"
      } else {
        "exactly two arguments"
      }
      return Err({
        message: "'" +
        cmd +
        "' takes " +
        what +
        "; extra: " +
        positional[max_args],
        usage: usage_of(cmd),
      })
    }
    if cmd == "demux" {
      return Ok(Demux(positional[0], positional[1]))
    }
    if cmd == "mux" {
      return Ok(Mux(positional[0], positional[1]))
    }
    if cmd == "remux" {
      return Ok(Remux(positional[0], positional[1]))
    }
    if cmd == "to-ogg" {
      return Ok(ToOgg(positional[0], positional[1]))
    }
    let bits = if positional.length() == 3 {
      if positional[2] == "16" {
        16
      } else if positional[2] == "24" {
        24
      } else {
        return Err({
          message: "to-wav sample width must be 16 or 24 (got '" +
          positional[2] +
          "')",
          usage: usage_of(cmd),
        })
      }
    } else {
      16
    }
    return Ok(ToWav(positional[0], positional[1], bits))
  }
  if positional.length() == 0 {
    return Err({
      message: "missing input file for '" + cmd + "'",
      usage: usage_of(cmd),
    })
  }
  if positional.length() > 1 {
    let mut extra = positional[1]
    let mut k = 2
    while k < positional.length() {
      extra = extra + " " + positional[k]
      k = k + 1
    }
    return Err({
      message: "'" + cmd + "' takes exactly one input file; extra: " + extra,
      usage: usage_of(cmd),
    })
  }
  let path = positional[0]
  match cmd {
    "info" => Ok(Info(path, json))
    "verify" => Ok(Verify(path, json))
    "dump" => Ok(Dump(path, json))
    "tags" => Ok(Tags(path))
    _ => Err({ message: "unhandled command: " + cmd, usage: usage(), })
  }
}

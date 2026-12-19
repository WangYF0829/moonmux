// Output/path safety helpers for the CLI: same-file detection, Windows
// reserved-name / long-path handling, and atomic temp-file-then-rename writes.
//
// Policy (documented in the review report / README):
//   * `demux`, `mux` and `split` never overwrite an existing file or directory
//     (exit 2). The final publish is an atomic rename that fails if the target
//     appeared concurrently (no check-then-write TOCTOU window).
//   * The other write commands (`remux`, `to-ogg`, `to-wav`, `cat`, `extract`,
//     `tag`, `chop`) replace an existing output atomically (temp file in the
//     same directory + MoveFileExW REPLACE_EXISTING), so an interrupted or
//     failed run never leaves a truncated/half-written output.
//   * Every write command rejects an output path that refers to one of its
//     input files (normalized path alias, existing file identity/hardlink,
//     or case/separator differences) with exit 2.
//   * `demux`/`split` stage the whole directory and publish it with one
//     atomic rename; a failure leaves no partial output directory.
//
// Rename is done with Win32 `MoveFileExW` (wide-character MoonBit strings are
// passed directly, matching moonbitlang/x/fs native conventions); no new
// package dependency is introduced.

///|
#borrow(old, new)
extern "C" fn move_file_ex_w(
  old : String,
  new : String,
  flags : UInt32,
) -> Int32 = "MoveFileExW"

///|
const MOVEFILE_REPLACE_EXISTING : UInt32 = 0x1U

///|
const MOVEFILE_WRITE_THROUGH : UInt32 = 0x8U

///|
fn to_backslashes(s : String) -> String {
  if !s.contains("/") {
    return s
  }
  let sb = StringBuilder()
  for c in s.to_array() {
    if c.to_int() == 47 {
      sb.write_char('\\')
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Code unit at `i`, or -1 when out of range.
fn char_code_at(s : String, i : Int32) -> Int32 {
  match s.get_char(i) {
    Some(c) => c.to_int()
    None => -1
  }
}

///|
/// Translate a filesystem path for Windows API calls. Absolute paths of 240+
/// characters (drive or UNC) are converted to the `\\?\` / `\\?\UNC\`
/// extended-length form so paths longer than MAX_PATH work; forward slashes
/// in an already-extended path are normalized to backslashes. Short paths are
/// returned unchanged (so POSIX-style separators keep working on Windows).
fn win_path(path : String) -> String {
  if path.has_prefix("\\\\?\\") {
    return to_backslashes(path)
  }
  if path.length() < 240 {
    return path
  }
  let mut p = to_backslashes(path)
  // `\\?\` paths must be absolute. A long relative path is resolved against
  // the current directory first (otherwise it would silently stay relative
  // and fail at MAX_PATH); ordinary short relative paths keep their old form.
  let drive_abs = p.length() >= 3 &&
    char_code_at(p, 1) == 58 &&
    is_sep_int(char_code_at(p, 2))
  let unc_abs = p.length() >= 2 &&
    char_code_at(p, 0) == 92 &&
    char_code_at(p, 1) == 92
  if !drive_abs && !unc_abs {
    match @env.current_dir() {
      Some(cwd) => {
        let base = to_backslashes(cwd)
        p = if base.has_suffix("\\") { base + p } else { base + "\\" + p }
      }
      None => return path
    }
  }
  if p.length() >= 2 && char_code_at(p, 0) == 92 && char_code_at(p, 1) == 92 {
    return "\\\\?\\UNC\\" + p[2:].to_owned()
  }
  if p.length() >= 3 && char_code_at(p, 1) == 58 && char_code_at(p, 2) == 92 {
    return "\\\\?\\" + p
  }
  path
}

///|
fn is_sep_int(v : Int32) -> Bool {
  v == 47 || v == 92
}

///|
/// Parent of a normalized output directory path (used to stage siblings).
fn strip_trailing_seps(path : String) -> String {
  let n = path.length()
  let mut end = n
  while end > 1 {
    let c = path.get_char(end - 1)
    match c {
      Some(ch) =>
        if is_sep_int(ch.to_int()) {
          // Keep roots such as "C:\" or "/" or "\\?\C:\".
          if end == 3 && char_code_at(path, 1) == 58 {
            break
          }
          if end <= 5 && path.has_prefix("\\\\?\\") {
            break
          }
          end = end - 1
        } else {
          break
        }
      None => break
    }
  }
  path[0:end].to_owned()
}

///|
/// Canonical comparison key for a path: case-folded, forward slashes,
/// extended/UNC prefixes unified, `.`/`..` and duplicate separators removed.
/// Used only for alias detection, never for filesystem access.
fn canonical_path_key(path : String) -> String {
  let mut s = path.to_lower()
  let sb = StringBuilder()
  for c in s.to_array() {
    if c.to_int() == 92 {
      sb.write_char('/')
    } else {
      sb.write_char(c)
    }
  }
  s = sb.to_string()
  if s.has_prefix("//?/") || s.has_prefix("//./") {
    s = s[4:].to_owned()
    if s.has_prefix("unc/") {
      s = "//" + s[4:].to_owned()
    }
  }
  let abs = s.has_prefix("/")
  let segs : Array[String] = []
  for seg in s.split("/") {
    if seg.length() == 0 || seg == "." {
      continue
    }
    if seg == ".." {
      if segs.length() > 0 && segs[segs.length() - 1] != ".." {
        let _ = segs.pop()
      } else if !abs {
        segs.push("..")
      }
    } else {
      segs.push(seg.to_owned())
    }
  }
  let prefix = if s.has_prefix("//") { "//" } else if abs { "/" } else { "" }
  let out = StringBuilder()
  out.write_string(prefix)
  let mut i = 0
  while i < segs.length() {
    if i > 0 {
      out.write_char('/')
    }
    out.write_string(segs[i])
    i = i + 1
  }
  out.to_string()
}

///|
/// True if two paths refer to the same existing file (identity/hardlink/
/// symlink) or would name the same path once aliases are normalized.
fn paths_same_file(a : String, b : String) -> Bool {
  if canonical_path_key(a) == canonical_path_key(b) {
    return true
  }
  let pa = win_path(a)
  let pb = win_path(b)
  if @fs.path_exists(pa) && @fs.path_exists(pb) {
    let ia = @fs.identity(pa) catch { _ => None }
    let ib = @fs.identity(pb) catch { _ => None }
    match (ia, ib) {
      (Some(x), Some(y)) => return x == y
      _ => ()
    }
  }
  false
}

///|
/// Exit-2 guard: reject `output` when it refers to any input file. Returns
/// true (after printing a diagnostic) when the command must stop.
fn reject_output_alias(
  cmd : String,
  inputs : Array[String],
  output : String,
) -> Bool {
  for inp in inputs {
    if paths_same_file(inp, output) {
      eprintln(
        "moonmux: " + cmd + ": output path refers to the input file: " + output,
      )
      return true
    }
  }
  false
}

///|
fn fs_make_dir(path : String) -> Bool {
  let mut ok = true
  @fs.create_dir(win_path(path)) catch {
    _ => ok = false
  }
  ok
}

///|
/// Create a directory and any missing parents. Recognizes drive roots,
/// UNC shares (`\\server\share\...`, `//server/share/...`) and extended
/// prefixes (`\\?\C:\...`, `\\?\UNC\server\share\...`): prefix components
/// that are not real directories are never passed to `create_dir`. Long
/// absolute paths are converted to `\\?\` form by `win_path`.
fn fs_make_dir_all(path : String) -> Bool {
  let p = win_path(strip_trailing_seps(path))
  if @fs.path_exists(p) {
    return true
  }
  if p.length() == 0 {
    return false
  }
  let n = p.length()
  let mut start = 0
  if p.has_prefix("\\\\?\\") {
    if n >= 8 && p[4:8].to_lower() == "unc\\" {
      // \\?\UNC\server\share\... : skip server and share.
      start = 8
      let mut seen = 0
      while start < n && seen < 2 {
        match p.get_char(start) {
          Some(c) => if is_sep_int(c.to_int()) { seen = seen + 1 }
          None => ()
        }
        start = start + 1
      }
    } else {
      // \\?\C:\... : skip the drive root.
      start = 4
      while start < n {
        match p.get_char(start) {
          Some(c) =>
            if is_sep_int(c.to_int()) {
              start = start + 1
              break
            }
          None => ()
        }
        start = start + 1
      }
    }
  } else if p.has_prefix("\\\\") {
    // \\server\share\... : skip server and share.
    start = 2
    let mut seen = 0
    while start < n && seen < 2 {
      match p.get_char(start) {
        Some(c) => if is_sep_int(c.to_int()) { seen = seen + 1 }
        None => ()
      }
      start = start + 1
    }
  } else if n >= 3 && char_code_at(p, 1) == 58 && is_sep_int(char_code_at(p, 2)) {
    // C:\... : skip the drive root.
    start = 3
  }
  let mut i = start
  while i < n {
    match p.get_char(i) {
      Some(c) =>
        if is_sep_int(c.to_int()) && i > start {
          let prefix = p[0:i].to_owned()
          if !@fs.path_exists(prefix) {
            if !fs_make_dir(prefix) {
              return false
            }
          }
        }
      None => ()
    }
    i = i + 1
  }
  if @fs.path_exists(p) {
    return true
  }
  fs_make_dir(p)
}

///|
/// Remove a directory tree (best effort). Used only to clean up our own
/// staging directories after a failed write/publish.
fn fs_remove_tree(path : String) -> Unit {
  let p = win_path(path)
  let entries = @fs.read_dir(p) catch { _ => return () }
  for name in entries {
    let child = win_path(join_path(p, name))
    let is_dir = @fs.is_dir(child) catch { _ => false }
    if is_dir {
      fs_remove_tree(child)
    } else {
      @fs.remove_file(child) catch {
        _ => ()
      }
    }
  }
  @fs.remove_dir(p) catch {
    _ => ()
  }
}

///|
fn ensure_parent_dir(target : String) -> Bool {
  // Find the last path separator and create the parent chain if needed.
  let p = to_backslashes(target)
  let mut i = p.length() - 1
  while i > 0 {
    let c = char_code_at(p, i)
    if is_sep_int(c) {
      let parent = p[0:i].to_owned()
      if parent.length() == 0 {
        return true
      }
      // Keep drive root / extended root intact.
      let parent_norm = if parent.has_suffix(":") {
        parent + "\\"
      } else {
        parent
      }
      return fs_make_dir_all(parent_norm)
    }
    i = i - 1
  }
  true
}

///|
/// Atomically write `bytes` to `path`: write a sibling temp file completely,
/// sync it, then MoveFileExW it onto the target. With `allow_overwrite=false`
/// the rename does not replace an existing target (atomic no-clobber); with
/// `allow_overwrite=true` an existing target is replaced atomically. On any
/// failure the temp file is removed and the previous target (if any) is left
/// untouched. Returns a human-readable error on failure.
fn atomic_write_file(
  path : String,
  bytes : Bytes,
  allow_overwrite~ : Bool,
) -> Result[Unit, String] {
  let target = win_path(path)
  let last = target.get_char(target.length() - 1)
  match last {
    Some(c) =>
      if is_sep_int(c.to_int()) {
        return Err("output path names a directory: " + path)
      }
    None => return Err("empty output path")
  }
  if !allow_overwrite && @fs.path_exists(target) {
    return Err("output already exists: " + path)
  }
  if !ensure_parent_dir(target) {
    return Err("cannot create output directory for: " + path)
  }
  // Reserve a unique sibling temp file with CreateNew (exclusive), write it
  // completely and sync before publishing.
  let mut attempt = 0
  let mut tmp = ""
  let mut prepared = false
  while attempt < 100 && !prepared {
    let suffix = if attempt == 0 { "" } else { attempt.to_string() }
    tmp = target + ".moonmux-tmp" + suffix
    let f = @fs.create(tmp, allow_existing=false) catch {
      _ =>
        if @fs.path_exists(tmp) {
          attempt = attempt + 1
          continue
        } else {
          return Err("cannot create temporary file for: " + path)
        }
    }
    let mut write_ok = true
    f.write(bytes.exact_view()) catch {
      _ => write_ok = false
    }
    if write_ok {
      f.sync() catch {
        _ => ()
      }
    }
    f.close()
    if !write_ok {
      @fs.remove_file(tmp) catch {
        _ => ()
      }
      return Err("cannot write output: " + path)
    }
    prepared = true
  }
  if !prepared {
    return Err("cannot create temporary file for: " + path)
  }
  let flags = if allow_overwrite {
    MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH
  } else {
    MOVEFILE_WRITE_THROUGH
  }
  let moved = move_file_ex_w(to_backslashes(tmp), to_backslashes(target), flags)
  if moved == 0 {
    @fs.remove_file(tmp) catch {
      _ => ()
    }
    if !allow_overwrite && @fs.path_exists(target) {
      return Err("output already exists: " + path)
    }
    return Err("cannot publish output atomically: " + path)
  }
  Ok(())
}

///|
/// Stage an output directory at a unique sibling path, run `fill(staging)`,
/// then publish the whole directory with an atomic non-replacing rename.
/// `fill` returns `Ok(summary)` or `Err((exit_code, message))`; on any error
/// the staging tree is removed and `outdir` is never created.
fn atomic_publish_dir(
  outdir : String,
  fill : (String) -> Result[String, (Int32, String)],
) -> Result[String, (Int32, String)] {
  let clean_outdir = strip_trailing_seps(outdir)
  let target = win_path(clean_outdir)
  if @fs.path_exists(target) {
    return Err((2, "output directory already exists: " + outdir))
  }
  // Ensure the parent directory exists, then pick a fresh sibling staging dir.
  let parent = to_backslashes(target)
  let mut last_sep = -1
  let mut i = parent.length() - 1
  while i >= 0 {
    if is_sep_int(char_code_at(parent, i)) {
      last_sep = i
      break
    }
    i = i - 1
  }
  if last_sep > 0 {
    let parent_dir = parent[0:last_sep].to_owned()
    if parent_dir.length() > 0 &&
      !parent_dir.has_suffix(":") &&
      !fs_make_dir_all(parent_dir) {
      return Err((2, "cannot create output directory: " + outdir))
    }
  }
  let mut attempt = 0
  let mut staging = ""
  let mut made = false
  while attempt < 100 && !made {
    let suffix = if attempt == 0 { "" } else { attempt.to_string() }
    staging = target + ".moonmux-stage" + suffix
    if !@fs.path_exists(staging) && fs_make_dir(staging) {
      made = true
    } else {
      attempt = attempt + 1
    }
  }
  if !made {
    return Err((2, "cannot create output directory: " + outdir))
  }
  match fill(staging) {
    Ok(summary) => {
      let moved = move_file_ex_w(
        to_backslashes(staging),
        to_backslashes(target),
        MOVEFILE_WRITE_THROUGH,
      )
      if moved == 0 {
        fs_remove_tree(staging)
        if @fs.path_exists(target) {
          return Err((2, "output directory already exists: " + outdir))
        }
        return Err((2, "cannot publish output directory atomically: " + outdir))
      }
      Ok(summary)
    }
    Err((code, msg)) => {
      fs_remove_tree(staging)
      Err((code, msg))
    }
  }
}

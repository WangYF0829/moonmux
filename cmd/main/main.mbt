// moonmux CLI entry point: argument dispatch only. Command implementations live
// in cmd_*.mbt; argument parsing lives in the `cli` package; container logic
// lives in `ogg/`, `codec/` and `wav/`.

///|
fn main {
  let argv = @env.args()
  let args : Array[String] = []
  let mut i = 1
  while i < argv.length() {
    args.push(argv[i])
    i = i + 1
  }
  match @cli.parse_args(args) {
    Ok(cmd) => {
      let code = match cmd {
        Info(path, json) => run_info(path, json)
        Verify(path, json) => run_verify(path, json)
        Dump(path, json) => run_dump(path, json)
        Tags(path) => run_tags(path)
        Demux(input, outdir) => run_demux(input, outdir)
        Mux(dir, output) => run_mux(dir, output)
        Remux(input, output) => run_remux(input, output)
        ToOgg(input, output) => run_to_ogg(input, output)
        ToWav(input, output, bits) => run_to_wav(input, output, bits)
        Cat(inputs, output) => run_cat(inputs, output)
        Split(input, outdir) => run_split(input, outdir)
        Extract(input, n, output) => run_extract(input, n, output)
        Tag(input, output, edits) => run_tag(input, output, edits)
        Seek(input, ms, segment) => run_seek(input, ms, segment)
        Chop(input, output, start_ms, end_ms) =>
          run_chop(input, output, start_ms, end_ms)
        Version => {
          println("moonmux " + @moonmux.VERSION)
          0
        }
        Help => {
          println(@cli.usage())
          0
        }
        HelpFor(command) => {
          println(@cli.usage_for(command))
          0
        }
      }
      @env.exit(code)
    }
    Err(e) => {
      eprintln("moonmux: " + e.message)
      eprintln("")
      eprintln(e.usage)
      @env.exit(2)
    }
  }
}

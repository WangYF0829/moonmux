name = "WangYF0829/moonmux"

version = "0.10.0"

readme = "README.md"

repository = "https://github.com/WangYF0829/moonmux"

license = "Apache-2.0"

keywords = [
  "ogg",
  "wav",
  "mp4",
  "opus",
  "vorbis",
  "audio",
  "container",
  "mux",
  "demux",
]

description = "MoonBit audio container toolkit: Ogg, WAV and Opus-in-MP4 read/write, remux, Opus/Vorbis decode to WAV, page/packet editing and a native CLI. Container code is a verified rewrite; decoding is delegated to pure-MoonBit decoders in pipeline/."

preferred_target = "native"

supported_targets = [ "native" ]

import {
  "moonbitlang/x@0.5.10",
  "LL728/moonopus@0.2.2",
  "LL728/moonvorbis@0.1.4",
}

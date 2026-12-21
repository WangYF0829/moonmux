# 第三方声明

本项目是旧 `moonmux` 代码库的重写。实现方式是对现有、宽松许可的实现进行移植，而不是
凭空发明格式行为。精确固定的快照记录在仓库的 `reference/SOURCES.json`；`reference/`
不随发布包分发，**随发布包分发的完整第三方许可证文本在 `LICENSES/`**：
`LICENSES/RustAudio-ogg-BSD-3-Clause.txt`、`LICENSES/ruuda-hound-Apache-2.0.txt`，
并同样保留在根 `LICENSE`、`NOTICE`、本文件与移植源码文件头中。

| 组件 | 版本 / 提交 | 许可证 | 用途 |
|---|---|---|---|
| [RustAudio/ogg](https://github.com/RustAudio/ogg) | 0.9.1 / `2a34e08e36cf3ed438005ccb113d8c596032cdaf` | BSD-3-Clause | `ogg/` 的参考（CRC、页格式、包读写） |
| [ruuda/hound](https://github.com/ruuda/hound) | 3.5.1 / `9a11bf0f8229e6f990b4365b1332c9aec5317d9d` | Apache-2.0 | `wav/` 的参考（RIFF/WAVE 读写） |
| [moonbitlang/x](https://github.com/moonbitlang/x) | 0.5.10（moon.mod） | Apache-2.0 | CLI 与测试的文件 I/O（`moonbitlang/x/fs`） |
| [LL728/moonopus](https://mooncakes.io/docs/LL728/moonopus) | 0.2.2，vendored 为主模块子包 `vendor/moonopus/`（非 registry 依赖） | Apache-2.0（含 libopus notice：`vendor/moonopus/LICENSE-LIBOPUS`） | 仅 `pipeline/` 的 Opus 解码；CELT-only、mono、configs 28–31。本地补丁：RFC 6716 code-3 位序、output_gain、granule Int64 等（`vendor/README.md`） |
| [LL728/moonvorbis](https://mooncakes.io/docs/LL728/moonvorbis) | 0.1.4，vendored 为主模块子包 `vendor/moonvorbis/`（非 registry 依赖） | Apache-2.0 | 仅 `pipeline/` 的 Vorbis 解码（支持 stereo）。本地边界加固补丁：BitReader 越界、截断 setup/音频包、有界 granule 校验（见 `vendor/README.md`） |

## RustAudio/ogg（BSD-3-Clause）

RustAudio/ogg 0.9.1，`https://github.com/RustAudio/ogg`，用于 `ogg/` 包的参考与移植
（`reference/ogg-src/` 是仓库内固定快照，不随发布包分发）。移植代码来自
`reference/ogg-src/src/{crc.rs,reading.rs,writing.rs,lib.rs}`；文件级对应关系见
`docs/PORTING.md`。随包完整许可证文本：`LICENSES/RustAudio-ogg-BSD-3-Clause.txt`。
移植源码文件（`ogg/crc.mbt`、`ogg/page.mbt`、`ogg/reading.mbt`、`ogg/writing.mbt` 等）
头部保留版权声明、许可条件、免责声明及随包许可证路径。

```
NOTE:
The full list of contributors can be obtained by looking
at the VCS log (originally, this crate was git versioned,
there you can do "git shortlog -sn" for this task).

License text
------------
Copyright (c) 2016-2017 est31 <MTest31@outlook.com> and contributors
Copyright (c) 2002-2015 Xiph.org Foundation

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

- Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of the Xiph.org Foundation nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION
OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## ruuda/hound（Apache-2.0）

Copyright Ruud van Asseldonk。随包完整许可证文本：
`LICENSES/ruuda-hound-Apache-2.0.txt`（与根 `LICENSE` 同为 Apache-2.0）。
移植代码来自 `reference/hound-src/src/{lib.rs,read.rs,write.rs}`；见 `docs/PORTING.md`；
`wav/wav.mbt`、`wav/write.mbt`、`wav/error.mbt` 文件头保留 hound 的版权与 Apache-2.0 声明。

## moonbitlang/x（Apache-2.0）

仅原生 CLI 与测试用于读写文件。容器包（`ogg/`、`wav/`、`codec/`、`mp4/`）
没有任何第三方依赖。

## LL728/moonopus 0.2.2（Apache-2.0）—— vendored，含本地补丁

从 mooncakes 包复制了生产源码、`moon.pkg`、README 与许可证文件到
`vendor/moonopus/`（测试/golden 未复制）。2026-12-19 起它是主模块子包
`WangYF0829/moonmux/vendor/moonopus`（移除了独立 `moon.mod`/`moon.work` 声明，
`moon.mod` 不再依赖 registry 版本），由 `pipeline/` 直接导入，使发布包携带补丁。
功能性改动包括 `opus_packet.mbt`：RFC 6716 Figure 5 规定 TOC code-3 帧数字节
MSB-first（`v = b>>7`、`p = (b>>6)&1`、`M = b&0x3F`），上游却用了 `b>>2` / LSB 位，
会把合法 60 ms（`0xfb 0x03`，M=3）Opus 包拒绝为 “frame count must not be zero”；
另有 output_gain、granule Int64 等补丁。补丁见 `vendor/README.md`；验证见
`verification/M7-acceptance-60ms.md`。

## LL728/moonvorbis 0.1.4（Apache-2.0）

以打过补丁的副本 vendored 在 `vendor/moonvorbis/`，2026-12-19 起为主模块子包
`WangYF0829/moonmux/vendor/moonvorbis`（非 registry 依赖），仅被 `pipeline/` 导入。
补丁包括 BitReader 边界检查、截断 setup/音频包拒绝、granule 超实解 +8192 帧以上拒绝
（≤8192 帧合法尾部 padding 裁到实际长度）、链式/多流拒绝等；≤8192 帧删包缺口是
已披露残留限制；见 `vendor/README.md` 的补丁清单。上游
`README.md` 与 `LICENSE` 原样保留，上游 README 中“BitReader 带越界检查”的
描述在本副本中才真正成立。解码 Vorbis I；帧数遵循 Ogg granule。
与 ffmpeg 在旧 `vorbis_sample.ogg` 上的保真度差异及解码性能限制记录在 README 与
`verification/M8-real-world-audit.md`。

## 仅测试工具（不随发布，不是运行时依赖）

- `ffmpeg` / `ffprobe` 静态构建（BtbN FFmpeg-Builds，GPL 构建）仅在可用时作为外部
  一致性 oracle。它不被链接、不随项目分发、也不是库或 CLI 的运行时依赖。
- `reference/hound-src/testsamples/` 的上游测试样本复制到 `testdata/wav/`，仅用于验证
  （Apache-2.0；署名见上）。
- `reference/ogg-src/src/test.rs` 与 `src/crc.rs` 的测试向量作为参考向量使用并署名。
- `testdata/media/` 是 ffmpeg/libopus/libvorbis 生成的真实编码媒体（正弦音）与一个
  ffmpeg 生成的 Opus MP4，仅作测试 fixture，不属于任何发布二进制。
- vendored `moonopus` 保留上游 Apache-2.0 的 `LICENSE` 与 `LICENSE-LIBOPUS`；其
  `README.md` 保持原样（补丁说明在 `vendor/README.md`）。

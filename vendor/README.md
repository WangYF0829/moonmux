# vendored 依赖

## `moonopus/` —— 打过补丁的 `LL728/moonopus@0.2.2`

- 上游：MoonBit 包 `LL728/moonopus@0.2.2`（Apache-2.0；见 `moonopus/LICENSE` 与
  `moonopus/LICENSE-LIBOPUS`，后者是上游随包附带的 libopus 衍生声明）。
- 来源：mooncakes 包中的生产 `.mbt` 文件、`moon.mod`、`moon.pkg`、README 与许可证文件；
  未复制测试/golden 文件。
- vendored 原因：上游 `opus_packet.mbt` 把 TOC code-3 帧数字节读成 `fcb >> 2`（并把
  `v`/`p` 当作 LSB）。RFC 6716 §3.2.5 / Figure 5 规定该字节 MSB-first 为
  `|v|p| M |`。合法 60 ms 包 `0xfb 0x03`（v=0,p=0,M=3）会被上游算成 M=0，并以
  “frame count must not be zero” 拒绝。这正是旧 `moonmux` 拒绝 60 ms 验收文件的同一 bug。
- 补丁（唯一功能改动，`moonopus/opus_packet.mbt`）：

  ```diff
  -    let vbr = (fcb & 1) != 0
  -    let has_padding = (fcb & 2) != 0
  -    let m = fcb >> 2
  +    // RFC 6716 Figure 5 is MSB-first: |v|p| M | (M = low 6 bits).
  +    let vbr = (fcb & 0x80) != 0
  +    let has_padding = (fcb & 0x40) != 0
  +    let m = fcb & 0x3F
  ```

  其余文件保持上游内容（可能经过 `moon fmt` 的格式调整）。补丁用真实 libopus 文件验证：
  500 ms、3 s、6 s 的 code-3 Opus 流解码出精确帧数（24000 / 144000 / 288000），PCM 与
  ffmpeg 相差 2–3 LSB；真实录像音轨的 10.67 s 60 ms 流解码 512000 帧、对 ffmpeg
  max 1 LSB。见 `verification/M7-acceptance-60ms.md` 与
  `verification/M8-real-world-audit.md`。
- 接入方式（2026-12-19 起）：`vendor/moonopus` 作为**本模块子包**
  `WangYF0829/moonmux/vendor/moonopus`，由 `pipeline/` 直接导入；已移除其
  `moon.mod` 与 `moon.work` member 声明，`moon.mod` 不再依赖 registry 的
  `LL728/moonopus`。这样发布包/消费者实际编译 vendored 补丁，而不会回退到
  未打补丁的 registry 版本（`moon tree` 只应显示 `moonbitlang/x`）。

## `moonvorbis/` —— 打过补丁的 `LL728/moonvorbis@0.1.4`

- 上游：MoonBit 包 `LL728/moonvorbis@0.1.4`（Apache-2.0；见
  `moonvorbis/LICENSE` 与 `moonvorbis/README.md`，保留上游版权与原始 README）。
- 来源：mooncakes 包中的生产 `.mbt` 文件、`moon.mod`、`moon.pkg`、README 与
  LICENSE；未复制测试、demo、cmd、tools、docs、index.html。`moon.pkg` 仅移除
  wasm-gc 的 `options(link: ...)` 导出配置与 wbtest 测试导入（本地 native
  构建不需要，且新版 moon 要求该选项带 `pkgtype`）。
- vendored 原因：上游 `bitreader.mbt` 的 `read_bit` 直接
  `unsafe_get(pos >> 3)` 无边界检查；空音频 packet 或截断 setup 可越界读，
  导致 PCM 静默污染或进程 Panic（审查报告 A2）。另外上游
  `vorbis_stream.mbt` 在 granule 大于实解长度时静默按当前长度截短（B5），
  `vorbis_comment.mbt` 的长度运算可在 Int32 上回绕后越界。
- 补丁（moonmux 本地改动，按文件）：
  1. `bitreader.mbt`：`read_bit` 改用有界索引，到达末尾后返回 0 并置
     `overrun` 标志（不再前进、不越界读）；新增 `pub fn overrun()`；
     `skip` / `byte_align` / `seek` 越界时置位并把位置钳到末尾。
  2. `decoder.mbt`：模式号越界返回 Err；音频包解析结束时若 `overrun()`
     返回 `"truncated audio packet ..."`，不把补出的 0 位当作有效帧。
  3. `vorbis_setup.mbt`、`vorbis_info.mbt`、`mapping.mbt`、`codebook.mbt`：
     校验 BitReader overrun、mode→mapping→floor/residue→codebook 下标引用、
     声道数/采样率、耦合声道下标、codebook 维度/条目、lookup 幂的 Int32
     溢出；截断 setup 返回 Err。
  4. `vorbis_comment.mbt`：长度字段先按剩余字节数做无符号比较再转下标，
     消除 `pos + len` Int32 回绕导致的 `exact_view` 越界 panic。
  5. `vorbis_stream.mbt`：`trim_to_granule` 改为
     `Result[Unit, String]`：各声道长度不等、有音频样本但无 granule 时返回 Err；
     granule 比实解样本多出 ≤8192 帧（Vorbis 最大块大小）时视为合法编码器
     尾部 padding，裁到实际解码长度（与 ffmpeg 一致：真实 ffmpeg/libvorbis
     3.794 s 文件 granule 167315、双方解码 166400 帧）；超过 8192 帧（如
     92100、2^40）仍返回 Err。合法 granule 仍按其裁短（如 22050）。
     `push_page` 只在音频页推进 granule 并拒绝回退；`decode_ogg` 额外拒绝
     链式/多流（BOS/serial 检查）与未完成尾包。**残留限制**：≤8192 帧的
     删包缺口与合法尾部 padding 在容器层不可区分，不会被拒绝。
  6. `floor0.mbt`、`wav.mbt`：替换新版 core 下已弃用的
     `Double::from_int` / `Buffer::write_bytes`，使 `--deny-warn` 干净。
- 接入方式（2026-12-19 起）：`vendor/moonvorbis` 作为**本模块子包**
  `WangYF0829/moonmux/vendor/moonvorbis`，由 `pipeline/` 直接导入；已移除其
  `moon.mod` 与 `moon.work` member 声明，`moon.mod` 不再依赖 registry 的
  `LL728/moonvorbis`。发布包/消费者因此使用 vendored 补丁，而不是 registry
  的未修复版本。
- 支持范围不变（Vorbis I、stereo；`to_wav` 仍只接受单条非链式逻辑流）。
  新增的拒绝针对畸形/截断输入：空音频包、截断 setup、非音频/非注释/非
  setup 头、granule 超过实解+8192 帧、granule 回退、无 granule 的音频流、
  链式/复用流；≤8192 帧的删包缺口是已披露的残留限制。

`moonbitlang/x@0.5.10` 仅用于 CLI 与测试的文件 I/O（Apache-2.0）。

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
- workspace 接入：`moon.work` 将 `vendor/moonopus` 列为 member；`pipeline/` 以
  `LL728/moonopus` 导入。`moon.mod` 仍声明依赖版本供工具/registry 元数据使用，但同名
  本地 workspace member 优先（已删除 `.mooncakes/LL728/moonopus` 后重建验证）。

`LL728/moonvorbis@0.1.4` 没有 vendored、没有修改；通过 `.mooncakes` 从 registry
使用（Apache-2.0）。

`moonbitlang/x@0.5.10` 仅用于 CLI 与测试的文件 I/O（Apache-2.0）。

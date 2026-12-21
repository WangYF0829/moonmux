# moonmux（重写版）

纯 MoonBit 音频容器工具链：**Ogg**（RFC 3533）、**WAV**（RIFF/WAVE）与
**Opus-in-MP4**（ISO/IEC 14496-12）的读写、页/包级编辑、解码为 WAV，以及一个
原生 CLI。

本仓库是旧 `moonmux` v0.9.9 的干净重写。容器与元数据代码移植自宽松许可的参考实现：
Ogg 层来自 [RustAudio/ogg](https://github.com/RustAudio/ogg)（BSD-3-Clause），
WAV 层来自 [ruuda/hound](https://github.com/ruuda/hound)（Apache-2.0）；**随发布包附带
完整第三方许可证全文与声明**：`LICENSES/RustAudio-ogg-BSD-3-Clause.txt`、
`LICENSES/ruuda-hound-Apache-2.0.txt`、`NOTICE`、`THIRD_PARTY.md`；移植源码头也保留
版权声明、许可条件与免责声明。详见 [`docs/PORTING.md`](docs/PORTING.md) 与
[`THIRD_PARTY.md`](THIRD_PARTY.md)。
解码交给纯 MoonBit 生态解码器，并且只放在 `pipeline/`。

> **当前范围说明（已完成功能、项目边界、验证与未实现项）见 `verification/` 下的
> M0–M9 报告与日志。** 内部申报材料仅本地保存，不随仓库或发布包提供；本 README 是
> 使用/构建说明，边界声明以 `verification/` 的实际验证记录为准。

## 当前状态（2026-12-21，v0.10.2 已发布）

已发布到 mooncakes：`WangYF0829/moonmux@0.10.2`（`moon add WangYF0829/moonmux@0.10.2`；
2026-12-21，Latest）；GitHub：<https://github.com/WangYF0829/moonmux>（`master`，匿名提交），
release：<https://github.com/WangYF0829/moonmux/releases/tag/v0.10.2>。
`v0.10.2` 是 v0.10.1 的**许可证合规修复版**；旧版 `v0.10.1`、`v0.10.0` 已发布包/tag/release
与 mooncakes 0.2.0–0.9.9 仍按历史保留（旧 GitHub tags/releases 已于 2026-12-18 清理）。
**因 v0.10.1 发布包遗漏 RustAudio/ogg 的 BSD-3-Clause 许可文本，请使用 v0.10.2。**

> **许可证合规（2026-12-21）**：`ogg/` 移植自 RustAudio/ogg（BSD-3-Clause）。发布包现随包
> 附带 `LICENSES/RustAudio-ogg-BSD-3-Clause.txt` 完整全文，`NOTICE` 与 `THIRD_PARTY.md`
> 内联完整版权声明、再分发条件与免责声明，`ogg/*.mbt` 源码头全部保留同一 BSD 许可块；
> 另随包附带 `LICENSES/ruuda-hound-Apache-2.0.txt`。

> **2026-12-19 审查修复**：按《moonmux 功能实现情况审查报告》修复 A/B/C/V 类与 N1–N6，
> 修复后 `moon test` **183/183**、`verify_all.py` **13 项全 PASS**（详见
> [`verification/M9-full-regression.md`](verification/M9-full-regression.md) §8）。
> `v0.10.2` 发布说明与已知限制见 GitHub release。

旧项目申报的 **15 个业务子命令**均已实现，另有 `version`/`help`（共 17 个命令名）：

| 领域 | 命令 / 功能 | 证据 |
|---|---|---|
| Ogg | CRC-32、页编解码、包读写、多逻辑流/链式流、`verify`（内存解析） | M1–M2、M0-oracle |
| 编解码器元数据 | OpusHead、Vorbis ID/comment、OpusTags/VorbisComment 读写、Opus TOC 帧数（RFC 6716） | M3、M4、M7 |
| WAV | PCM 8/16/24/32、IEEE float 32/64、Extensible、24-in-4、规范写回 | M6 |
| MP4 | Opus-in-MP4 `inspect`、Ogg Opus → MP4 `remux`、MP4 → Ogg `to-ogg` | **M7** |
| 解码 | Ogg Opus / Vorbis → WAV 16/24-bit（`to-wav`） | **M7** |
| CLI | 15 个业务子命令：`info`（Ogg/WAV/MP4）、`verify`、`dump`、`tags`、`demux`、`mux`、`remux`、`to-ogg`、`to-wav`、`cat`、`split`、`extract`、`tag`、`seek`、`chop`；另有 `version`、`help` | M4–M8 |
| 全量矩阵 | 5 个 Opus 长度（60 ms–6 s）+ 2 个 Vorbis + WAV + MP4：全部命令，**205 次调用 / 479 断言**（2026-12-19 修复后；原 195 次调用 / 444 断言） | **M7**、`verification/logs/acceptance-matrix.txt` |
| 真实素材 | 2 条真实录像音轨（Opus/Vorbis/AAC）+ 3 个 Windows 系统 WAV：**84 断言 / 62 次调用**（2026-12-19 修复后；原 73/60），并实测视频轨不支持 | **M8**、`verification/logs/realworld-audit.txt` |
| 边界/负例 | 16 个 WAV info 对账、15 命令 help/usage、tag 保序、cat/split/extract、seek/chop、8 类坏输入 × 14 命令：**304 次调用 / 628 断言**（2026-12-19 修复后；原 304 次调用 / 444 断言） | **M9**、`verification/logs/edgecases.txt` |
| 全量回归门禁 | `tools/verify_all.py` 一条命令跑 **13 项** = fmt/check/test/build（4）+ build 后 9 项：WAV oracle、Ogg oracle 自检（当前 18 项）、`make_fixtures --check`、`ogg_ffmpeg_check --no-write`（可选）、`verify_ogg_cli`（29 fixture）、`verify_demux_mux`（13 往返 + 10 负例，115 调用/1456 断言）、`verify_acceptance`（205/479）、`verify_edgecases`（304/628）、`verify_realworld`（62/84，可选）；v0.10.2 最终实测 **13/13 PASS、1154.2 s**（2026-12-18 的 10 阶段实测 397.4 s） | **M9**、`verification/logs/full-regression.txt` |

测试：`moon test --deny-warn --target native` → 2026-12-19 审查修复后 **183 tests，183 passed**
（ogg 31、codec 20、wav 84、mp4 18、pipeline 9、cli 16、cmd/main 5；2026-12-18 基线 143）。
2026-12-19 新增了 A/B/C 类定向负例（MP4 溢出/样本表、Opus 包结构、解码边界、CLI/输出/路径、
WAV `block_align`、seek 头/多流时基等）；测试日志见
`verification/logs/verify-all-moon-test.txt`。`moon fmt --check` 与
`moon check --deny-warn --target native` 通过。

**每次改动后必须重跑全量回归**（不是只跑受影响测试）：

```powershell
& 'D:\Miniconda\python.exe' tools\verify_all.py                 # 13 项，含真实素材
& 'D:\Miniconda\python.exe' tools\verify_all.py --skip-realworld # 12 执行 + 1 跳过（真实素材）
```

脚本逐项重跑 `fmt/check/test/build`、WAV oracle、Ogg oracle 自检（当前 18 项）、fixture 生成器
一致性、ffmpeg 外部对账（无 ffmpeg 时 SKIP，不伪报 PASS）、`verify_ogg_cli`（29 fixture）、
`verify_demux_mux`（13 往返 + 10 负例；115 调用/1456 断言）、`verify_acceptance`（205 调用/
479 断言）、`verify_edgecases`（304 调用/628 断言）、`verify_realworld`（62 调用/84 断言），
汇总到 `verification/logs/full-regression.txt`；任一阶段失败即整体 exit 1。`--skip-realworld`
或素材不足时 12 个执行阶段通过 + 1 个 SKIP，尾行是 `RESULT: PASS (realworld skipped) — ...`
（不打印“每个阶段均通过”，跳过阶段不计入通过）。各脚本在尾部打印并自校验
`COUNTS: commands=… assertions=…`；计数缺失/不等即该阶段 FAIL（V9）。改动后不全绿的提交
不要保留。

## 输入上限（256 MiB 硬上限，先整读；`mux` 例外）

- 除 `mux` 外的 **14 条业务子命令**（`info`、`verify`、`dump`、`tags`、`demux`、`remux`、
  `to-ogg`、`to-wav`、`cat`、`split`、`extract`、`tag`、`seek`、`chop`）都用
  `cmd/main/util.mbt` 的 `read_input_or_exit`：**先把输入文件整个读入内存，再检查大小**；
  上限 `MAX_INPUT_BYTES = 256 × 1024 × 1024 = 268,435,456` 字节（256 MiB）。
  超过上限（≥ 268,435,457 字节）立即 `exit 2`，stderr 为
  `moonmux: input is <N> bytes; the limit is 268435456 bytes (256 MiB)`，不产生输出；
  `cat` 的每个输入、`demux`/`split`/`extract`/`tag`/`chop` 的单个输入同样受限。
- `mux <dir> <output.ogg>` 不读单个输入文件（读 manifest 文本与各 packet 文件），**不套用**
  该 256 MiB 上限；manifest 文本、总包数、总大小与输出没有总量预算（单包声明长度由
  manifest 解析限制在 256 MiB 内，超大包会因长度不符被拒）。
- **256 MiB 是压缩输入文件（Ogg/WAV/MP4）的硬上限，不是 PCM 内存预算**：`to-wav` 的
  解码输出 PCM、中间 Float/Double/Int32 数组不设预算，小压缩输入仍可扩张出更大的 PCM
  （`to-wav`/`MOONMUX_MAX_PCM_MB` 预算未实现，见下文与 M8 §4）。

## 输出与覆盖策略（2026-12-19 修复 B7/N3）

- **不覆盖已有目标**：`demux`、`mux`、`split` 要求目标（目录/文件）不存在，已存在即
  `exit 2`。它们先在同级 staging 临时文件/目录写完整，再原子 rename 发布（rename 不替换
  已存在目标，关闭“检查-写入”TOCTOU 窗口）；失败不留半成品。
- **其余写命令覆盖已有输出（原子替换）**：`remux`、`to-ogg`、`to-wav`、`cat`、`extract`、
  `tag`、`chop` 保持“可重跑覆盖”的语义，但先写同目录临时文件，再用
  `MoveFileExW(REPLACE_EXISTING)` 原子替换；失败/中断不会留下截断或半成品输出。
- **禁止 in-place**：所有写命令都拒绝 `output` 与任一输入文件相同（规范化路径别名、大小写/
  分隔符差异、`.`/`..`、硬链接 identity 均识别），`exit 2`；`tag in.ogg in.ogg`、
  `chop in.ogg in.ogg ...`、`cat a b a` 等都不允许。`mux` 还拒绝 `output` 指向 manifest
  或包文件。注意：`remux`/`to-wav` 等仍会覆盖一个已存在的、与输入不同的输出文件，请勿把
  输入路径误写成输出路径。

## 60 ms Ogg Opus 验收特例（已修复并验证）

旧项目终审因“合法的 60 ms Ogg Opus 音频被误报为零帧，导致 MP4 转封装和 WAV 转换
无法完成”而未通过。旧 `codec/opus_toc.mbt` 把 TOC code 3 的帧数字段算成
`data[1] >> 2`；但 RFC 6716 Figure 5 是 MSB-first `|v|p| M |`，应满足
`v = b >> 7`、`p = (b >> 6) & 1`、**`M = b & 0x3F`**。合法的 60 ms 包
`TOC=0xfb, b1=0x03`（v=0,p=0,M=3，config 31 = CELT fullband 20 ms）于是被算成
`M=0`。同一处位序 bug 也存在于上游 `LL728/moonopus@0.2.2` 的 `opus_packet.mbt`；
我们在 [`vendor/moonopus`](vendor/README.md) 的 vendored 副本中修掉了它（M7 时为 3 行；
2026-12-19 另修 `output_gain`/granule Int64 等，见 `vendor/README.md`）。

新实现对该真实文件的端到端结果（`testdata/media/opus_60ms_celt_mono.ogg`，1608 B，
2 个 `0xfb 0x03` 音频包，`pre_skip=312`，末 granule `3192`）：

- `info`：**0.060 s**（不是零帧）；
- `remux` → 2116 B MP4；`info`/ffprobe：**0.060 s、2 samples、2880 content samples**；
- `to-wav` 16-bit：**2880 帧 / 0.060 s**；与 ffmpeg 直接解码逐样本对比 max **2 LSB**、
  mean **0.596 LSB**；24-bit 同样 2880 帧；
- `to-ogg`：OpusHead 与两个音频包 sha256 与源**逐字节相同**（仅 OpusTags 变为最小头）；
- 旧 exe 在同一文件上的 `remux` / `to-wav` 均报 “code=3 但帧数为 0” 并 exit 1
  （复现记录见 M7 报告 §2）。

细节、哈希、命令与限制：[`verification/M7-acceptance-60ms.md`](verification/M7-acceptance-60ms.md)。

## 真实工程素材补充验证（M8）

为回答“是否用真实音视频验证过”，本轮增加了
[`tools/verify_realworld.py`](tools/verify_realworld.py)，**仅测试用、不把用户素材入库**：

- **真实视频**：`<real-video-dir>/` 下两条 H.264 + AAC 录像（10.688 s 与 3.794 s，
  含真实非静音语音/音乐）。直接从视频输入 `info` / `to-ogg` → exit 1 并报
  `track is not an audio track (handler=vide)`；**当前不支持视频轨**（不产生假输出）。
  另用 ffmpeg 从视频抽音轨编码为真实内容素材做验证：
  - Opus CELT mono **60 ms**（10.666 s，13 pages，180 包，178 个音频包）：
    `info`/`verify`/`dump`/`tags`/`demux→mux`/`remux→ffprobe+ffmpeg→to-ogg`/
    `to-wav` 16&24/`tag` 增删/`seek`/`chop`/`extract`/`split`/`cat` 全部通过；
    `to-wav` 512000 帧，对 ffmpeg **max 1 LSB、mean 0.515 LSB**；耗时约 2–8 s（负载相关）；
  - Vorbis stereo 44.1 kHz（3.774 s）：`info`/`verify`/`dump`/`tags`/`demux→mux`/
    `to-wav` 帧数 166400 与 ffmpeg 一致，但对 ffmpeg max **1273 LSB**、mean **51.7 LSB**
    （独立解码器差异；见下“限制”）；`to-wav` 耗时 **约 84 s（正常负载；高负载实测 369 s，≈22–98× 实时）**，**性能限制**；
  - audio-only AAC MP4：`info` 能报 `codec=mp4a`、2ch/48000、samples=178；`to-ogg`
    exit 1 并报 `the track is not Opus (codec=mp4a)`；`remux` 不接受 Vorbis。
- **真实系统声音**：`C:\Windows\Media\{chimes,notify,Alarm01}.wav`（非静音 PCM16 stereo）
  → `info` 的 frames/channels/sample_rate/bits 与 Python `wave` 完全一致。

完整结果与逐项审计：[`verification/M8-real-world-audit.md`](verification/M8-real-world-audit.md)、
日志 [`verification/logs/realworld-audit.txt`](verification/logs/realworld-audit.txt)。
真实素材验证期间发现并修复了 `chop` 在“丢弃了 `a` 之前的音频页”时会保留原页序号、导致
`verify` 报 sequence gap 的 bug（`cmd/main/cmd_trim.mbt`）；矩阵新增
`chop3s_late`（3 s 文件 2000–4000 ms）回归用例，真实 10.7 s 文件 `chop 2000..4000` 也通过。

## 已验证的限制（不夸大）

- **Opus 解码**：vendored `LL728/moonopus@0.2.2` 只能解 **CELT-only、单声道、
  fullband configs 28–31**。SILK/hybrid 模式或 stereo 的合法 Opus 文件会被 `to-wav`
  以 exit 1 + 明确消息拒绝（已用真实 60 ms hybrid 与 1 s stereo 合法文件实测）；
  `remux`/`to-ogg` 只拷贝包，不受此限（mono/stereo、任意 Opus 模式都可转封装）。
- **Opus DTX / 空帧（PLC）**：vendored `moonopus@0.2.2` 不支持 DTX/空帧（PLC 丢包隐藏），
  `vendor/moonopus/README.md` 已明示。`to-wav` 遇到载荷 ≤1 字节的空帧/DTX 包会以 exit 1
  明确拒绝（不输出静音、不做 PLC 补偿）；`remux` 只做包结构校验，结构合法的零长 DTX 帧
  仍可转封装，`to-ogg` 原样拷贝、不解码。
  `vendor/moonopus/README.md` 还列明 Ogg 串联与多流复用不在支持范围（`to-wav` 只接受单条
  非链式逻辑流）。
- **Vorbis 解码**：vendored 的 `LL728/moonvorbis@0.1.4` 补丁副本（主模块子包，不依赖
  registry），stereo 支持。帧数遵循 Ogg granule；对 ≤8192 帧（Vorbis 最大块大小）的
  合法编码器尾部 padding，granule 可高于实际解码帧数并裁到实际解码长度（与 ffmpeg
  一致：真实 ffmpeg 文件 granule 167315、双方都输出 166400 帧）；超过该界限的 granule
  报错。**残留限制**：≤8192 帧的删包缺口与合法尾部 padding 仅凭 granule 不可区分，
  不会被拒绝。但样本值与 ffmpeg 有差异：ffmpeg 生成的
  2.5 s fixture max 218 / mean 2.2 LSB（帧数 110250 一致）；真实 3.77 s 音轨 max 1273 /
  mean 51.7 LSB（帧数 166400 一致）；
  旧 `vorbis_sample.ogg` 下 moonvorbis 给 granule 的 44100 帧而 ffmpeg 给 43972 帧，
  整体 max 1006 / mean 51 LSB，中段 mean≈3.6 LSB。**不宣称与 ffmpeg 逐样本等价。**
  此外纯 MoonBit 解码很慢：真实 3.77 s stereo 约 84–369 s（负载相关）；24.17 s stereo 在 >5 分钟后
  被终止（Opus 10.67 s 仅约 2 s）。长 Vorbis 的 `to-wav` 不具备工程可用性能。
- **MP4**：仅 Opus-in-MP4 单音轨；**不含视频轨、AAC/ALAC 转码、fMP4/任意 MP4 编辑**。
  真实 H.264+AAC 视频直接输入会在解析阶段明确报错（不支持视频轨）；
  audio-only AAC MP4 的 `info` 能读通用 sample entry（`codec=mp4a`），但 `to-ogg` 拒绝。
  `remux` 只接受单流、非链式 Ogg Opus；`to-ogg` 不保留注释（写最小 OpusTags，MP4 无对应字段）。
- **`verify` 只做 Ogg 容器结构校验**：检查 CRC-32、页序号、BOS/EOS、continuation、未完成包、
  granule 警告、坏字节重同步，以及 grouped 多流的**物理 BOS 排序**（所有 BOS 页必须早于
  任何数据页；否则 error `late_bos`；chained 流在前流全部 EOS 后出现新 BOS 仍合法，B13）；
  `--json` 的每条 finding 含 `severity`/`code`/`message`。**不解析 OpusHead/OpusTags，也不按
  RFC 6716 校验 Opus 包**
  （Vorbis 同理不校验 setup/包）。`verify` 返回 OK（0 error / 0 warning）**不等于 codec 合法**。
  `to-ogg` 先调用 `@ogg.verify_bytes` 做容器校验，随后对重建的 OpusHead 与各音频包做 codec
  校验；`remux` 对音频包做完整 RFC 6716 结构校验（R1–R7）；`to-wav` 先在 `ogg/verify`
  把关容器层，再交给解码器。
- **`chop`** 是**页精度**、非采样精度：头页保留、时间轴归零（Opus 清 pre-skip），
  保留的音频页 payload 不变但重排页序号；3 s 文件 1000–2000 ms → 0–2.034 s
  （页约 1 s）；真实 10.67 s 文件 2000–4000 ms → 3.060 s（页边界）。`seek` 只是页查找
  （非采样级）：每条逻辑流用自身首包的识别头与 granule 时基；首包带 OpusHead/Vorbis 头
  magic 但解析失败时报错 `exit 1`（不再回退到毫秒时基）；仅完全无 codec magic 的合成
  fixture 以 granule=ms 只读回退；grouped 多流按各流时基选“起始 ≤ target 且起始最大”的页
  （并列取物理后者），输出的 `time_ms`/`granule` 与所选页所属流一致（B11）。
- **`cat`/`split`/`extract`/`tag`**：`cat` 页透传、serial 冲突时重编码换号；`split` 按链
  边界拆（字节精确）；`extract` 逻辑流页精确拷贝（无 `--force`）；`tag` 仅支持单流
  Opus/Vorbis，`KEY=` 删除、`KEY=VALUE` 替换。
- **`info`**：Ogg、WAV、Opus-in-MP4；audio-only AAC MP4 可显示通用轨道信息；
   **带视频轨的 MP4 不支持**（`info`/`to-ogg` 均 exit 1）。
- **WAV `block_align` 非整除 / `WavFile.frames`（C14，2026-12-19 已修复）**：解析 `fmt` 时
  `block_align % channels != 0` 直接拒绝（`WavError::BlockAlignNotMultipleOfChannels(block_align, channels)`），
  不再用整数商猜每样本字节数；已解析/构造的 `WavFile.frames` 恒等于由 `data` 推导的值。
  `WavFile` 仍为 `pub(all)`，`frames` 字段为兼容保留（手工字面量可携带陈旧值）；跨校验用
  `WavFile::checked_frames() -> Result[Int32, WavError]`，`sample_count()` 也改为从 `data`
  经 `checked_sample_count` 推导（不再依赖公开 `frames`）。
- **错误类型口径**：`ogg`/`wav` 返回类型化枚举 `OggError`/`WavError`；`codec`/`mp4`/
  `pipeline` 的公开 `Result` 以 `String` 消息或 `CodecError` fail-closed 返回，不是统一的
  类型化错误枚举（C12，API 表见 `项目申报书.md`）。
- **Windows 路径（2026-12-19 修复 B9/N4 后）**：`mux` manifest 的包文件名拒绝 `CON`/`PRN`/
  `AUX`/`NUL`/`COM1–9`/`LPT1–9`（含扩展名，大小写不敏感）、尾点/尾空格、`< > : " / \ | ? *`
  与控制字符（manifest 解析阶段 `exit 1`，报 `unsafe packet file name`）；`demux` 正常生成
  的 6 位数字包名不会触发。目录/文件路径支持 UNC（`\\server\share\...`、
  `//server/share/...`）与 `\\?\`/`\\?\UNC\` 前缀；绝对路径 ≥240 字符自动转 `\\?\` 扩展
  形式（>260 字符长路径可工作）；普通短路径行为不变。`demux`/`split` 的 staging 目录与
  原子发布同样走这些路径转换。
- 整文件读入内存；256 MiB 是压缩输入硬上限（见上），未实现旧申报中的 2 GiB 流式、
  `to-wav` 内存/CPU 预算或 `MOONMUX_MAX_PCM_MB`、Vorbis setup gate 等（完整对比见 M8 报告 §4）。

## 与旧项目申报书的差异（截至 M8）

本次要求是“用真实不同长度音视频执行全部申报项目”。实际完成情况：

- 旧申报的 **15 个业务子命令全部实现**（另有 `version`/`help`），并在合成多长度素材矩阵 + 真实录像音轨/系统声音
  上实测；60 ms 验收特例修复。
- **旧申报中不在本轮新代码里的能力**（不得称为已完成）：
  - 独立 `manifest/` 公共模块（新库在 `cmd/main` 内读写 manifest 文本，无独立包/API）；
  - 增量/流式 `ogg.PageReader`、按大小攒页策略、页级补丁、granule 二分 `seek`、
    坏页重同步预算、链式流链接 API（新库提供内存页解析/包读写与 15 个业务子命令，另有 `version`/`help`）；
  - 流式 `WavWriter`、WAV 块保真逐字节往返（新 `wav/` 是规范写回，未知块/多余块不保真）；
  - Vorbis setup gate v3、`to-wav` 内存/CPU 双预算、2 GiB 闸门、`extract --force`
    幂等覆盖语义、旧版退出码/消息细节（如链式 `remux` 旧为 exit 2，新为 exit 1）；
  - 旧版 484 tests、覆盖率/CI/benchmark/确定性变异 fuzz 体系（新库 143 tests +
    独立 oracle + 矩阵 + 真实素材 + 边界/负例 + 一条命令全量回归；未移植
    CI/覆盖率/性能基准/fuzz 工具链，也未移植旧申报的流式/账本等库能力，详见 M9 §5）。
- **代码结构**：新库包为 `ogg`、`codec`、`wav`、`mp4`、`pipeline`、`cli`、
  `cmd/main`，没有 `manifest/`、`examples/`、`.github/` CI。

## 构建 / 测试

> 文档命令中的 `<workspace>`、`<repo>`、`<user>`、`<real-video-dir>` 是路径占位符，
> 请替换为本机实际路径；仓库内容不含真实姓名、邮箱或本地用户名；模块名与仓库 URL
> 使用公开 GitHub 账号 `WangYF0829`。

工具链：MoonBit `0.1.20261207`（moonc `v1.0.0-rc2+ca74ebe6d`）。本机位于
`.mooninstall/extracted`：

```powershell
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon check --deny-warn --target native      # 含 vendored moonopus/moonvorbis 子包
& $moon test  --deny-warn --target native      # 183 tests
& $moon fmt --check
& $moon build --deny-warn --target native cmd/main
```

`vendor/moonopus` 与 `vendor/moonvorbis` 是**本模块的子包**（`WangYF0829/moonmux/vendor/...`），
`pipeline/` 直接导入；`moon.mod` 不再依赖 registry 的 `LL728/moonopus`/`LL728/moonvorbis`，
只保留 `moonbitlang/x@0.5.10`。这样发布包与消费者都使用带本地补丁的解码器源码，不会出现
“本地工作区用 vendor、mooncakes 安装却回退到未打补丁 registry 版本”的问题（2026-12-19 修正）。
构建产物路径为：

`_build/native/debug/build/cmd/main/main.exe`

> **旧构建产物陷阱（N8）**：2026-12-19 已清理 `_build/native/debug/build/` 下两份旧版
> `main.exe`（曾位于 `build\cmd\main\main.exe`、`build\moonmux\moonmux\cmd\main\main.exe`，
> `version` 报 `moonmux 0.1.0`）。2026-12-21 移除 `moon.work`、改为子包布局后，构建输出路径
> 回到 `_build/native/debug/build/cmd/main/main.exe`；旧 workspace 布局路径
> `_build/native/debug/build/WangYF0829/moonmux/cmd/main/main.exe` 的旧版 exe 已删除，如重新
> 出现**不要使用**。请始终使用 `moon build --deny-warn --target native cmd/main` 生成的
> `_build/native/debug/build/cmd/main/main.exe`（`version` 报 `moonmux 0.10.2`）。

依赖边界：`ogg/`、`codec/`、`wav/`、`mp4/` **零三方运行时依赖**；只有 `pipeline/` 导入
解码器。`moonbitlang/x` 只用于文件 I/O 与摘要：`fs` 的生产用法**只在 `cmd/main`**（`cli/`
是纯参数解析、零导入；各包仅在 `for "test"`/`for "wbtest"` 中导入 `fs` 读 fixture）；
`moonbitlang/x/crypto`（SHA-256）只在 `cmd/main` 的 `dump` 输出中使用。
`vendor/moonopus` 与 `vendor/moonvorbis`（2026-12-19 起为主模块子包）是带本地补丁的第三方
源码，补丁清单见 `vendor/README.md`；`moon.mod` 不再声明这两个 registry 依赖。

## CLI 用法

```text
moonmux info <file> [--json]       容器/流元数据（Ogg、WAV、MP4）
moonmux verify <file> [--json]     Ogg 结构校验（无 error 时 exit 0）
moonmux dump <file> [--json]       页表；--json 同时给出 packet 摘要
moonmux tags <file>                每个音频流的 vendor + comments
moonmux demux <input.ogg> <dir>    每流拆包文件 + manifest.txt
moonmux mux <dir> <output.ogg>     由 demux 目录重建 Ogg
moonmux remux <in.ogg> <out.m4a>   Ogg Opus → Opus-in-MP4（不解码，单流）
moonmux to-ogg <in.m4a> <out.ogg>  MP4（Opus）→ Ogg Opus
moonmux to-wav <in.ogg> <out.wav> [16|24]  Ogg Opus/Vorbis → WAV PCM
moonmux cat <a.ogg> ... <out.ogg>  拼接 Ogg（serial 冲突时换号）
moonmux split <in.ogg> <dir>       按链边界拆成 part1.ogg, part2.ogg, ...
moonmux extract <in.ogg> <n> <out.ogg>  第 n 个逻辑流的页精确拷贝
moonmux tag <in.ogg> <out.ogg> [KEY=VALUE ...]  改写注释（KEY= 删除）
moonmux seek <in.ogg> <ms> [segment]  不晚于该时刻的页（只读）
moonmux chop <in.ogg> <out.ogg> <start_ms> <end_ms>  页精度裁剪
moonmux version | help [command]
```

> 上表是 **15 个业务子命令**，另有 `version` 与 `help`（`version` 只读打印版本，`help` 与
> 各子命令的 `--help`/`-h` 是帮助入口）。`help`/`help <已知命令>`/`help --help`/`help -h`
> 打印到 stdout 并 `exit 0`；`help <未知主题>`、`help <cmd> <多余参数>` 是用法错误
> （`exit 2`，stderr 报错并打印 usage）；普通未知命令仍 `exit 2`（C7）。
>
> `verify` 只校验 Ogg 容器结构（CRC/序号/BOS/EOS/continuation/granule 警告/物理 BOS 排序），
> 不解析 OpusHead/OpusTags、不校验 Opus 包；`verify` 通过不等于 codec 合法（见上文限制）。
> `verify`/`dump` 的 `--json` findings 含 `severity`/`code`/`message`。
>
> `dump` 对坏页、结构校验 error 或 packet 组装失败 `exit 1`（stderr 报错；`--json` 时 stdout
> 只输出错误对象 `{"file","error","errors","warnings","findings":[...]}`，不输出
> pages/packets）；合法的 warning-only 文件仍 `exit 0`。成功时 `--json` 对 >64 字节的包给出
> `sha256`，≤64 字节的包给出 `data_hex`（B8）。

退出码：`0` 成功（或仅 warning）、`1` 数据/校验/不支持、`2` 用法或 I/O 错误或输入超过
256 MiB 硬上限（`mux` 不套用该上限）；输出已存在（`demux`/`mux`/`split`）、输出与输入同
文件或写失败也为 `2`。
`--json` 仅 `info`、`verify`、`dump` 支持。变换命令先在内存中生成并校验，再经临时文件
原子写出（见“输出与覆盖策略”）；数据/校验错误不产生输出、失败不留半成品。

示例：

```powershell
$exe = '_build\native\debug\build\cmd\main\main.exe'
& $exe info   testdata\media\opus_60ms_celt_mono.ogg
#   duration: 0.060 s, pages: 3, packets: 4
& $exe remux  testdata\media\opus_60ms_celt_mono.ogg out.m4a
#   remux: ... (2116 bytes, Opus, 1 ch / 48000 Hz, 2 samples, 0.060 s)
& $exe info   out.m4a
#   track 1: codec=Opus channels=1 sample_rate=48000 samples=2 pre_skip=312 duration=0.060 s
& $exe to-wav testdata\media\opus_60ms_celt_mono.ogg out.wav
#   ... 1 ch / 48000 Hz / 16-bit PCM, 2880 frames, 0.060 s
& $exe to-ogg out.m4a back.ogg
& $exe verify back.ogg --json
```

## 验证

- **MoonBit 测试**（`moon test --deny-warn --target native`）全过：2026-12-19 审查修复后
  **183 tests，183 passed**（ogg 31、codec 20、wav 84、mp4 18、pipeline 9、cli 16、cmd/main 5；
  2026-12-18 基线 143）。新增定向负例见 `codec/opus_validation_wbtest.mbt`、
  `mp4/negative_wbtest.mbt`、`pipeline/decoder_boundaries_wbtest.mbt`、`ogg/hardening_wbtest.mbt`、
  `cli/cli_hardening_wbtest.mbt`、`cmd/main/cmd_hardening_wbtest.mbt`、`wav/wav_blockalign_test.mbt`；
  日志见 `verification/logs/verify-all-moon-test.txt`。
- **独立 Python oracle**：`ogg_oracle.py` + 29 fixtures → CLI 差分
  `tools/verify_ogg_cli.py` **PASS 29/29**（**46 次调用 / 5383 断言**；2026-12-19 起比较具体
  `error_codes`/`warning_codes`、页/包字段及 >64 B 包的 `sha256`，并含内嵌 `late_bos` 负例）；
  `wav_oracle.py` **PASS**
  （fixtures 16/16、fuzz 6/6、roundtrip 14/14；其中 **fuzz 6/6 在 Python oracle 解析器上执行**，
  MoonBit WAV 解析器的鲁棒性由 `wav/wav_errors_test.mbt` 的 64 个确定性随机缓冲 + 全字节
  变异 no-panic 测试覆盖，不能读成 MoonBit 解析器拒绝了这 6 个文件）；demux/mux **PASS**
  （13 往返 + 10 负例；**115 次调用 / 1456 断言**，含独立 oracle packet SHA-256 对账）。
- **ffmpeg/ffprobe**（`../ffmpeg/bin`，仅测试 oracle）：Ogg packet 计数、remux 与解码
  对账；矩阵中每个 Opus 长度的 MP4 都被 ffprobe 接受（时长 0.060–6.000 s、nb_frames
  等于音频包数），ffmpeg 解码 exit 0；`to-wav` PCM 对 ffmpeg max 2–3 LSB
  （mean ≈0.6 LSB）；真实 Opus 音轨 max 1 LSB（mean 0.515）。2026-12-19 起矩阵另核对 MP4
  解码帧数/PCM 与 ffmpeg 自身 copy-remux 的 m4a 参考（+10 调用 +35 断言）。
- **验收矩阵** `tools/verify_acceptance.py`：**205 次调用 / 479 断言 PASS**
  （2026-12-19 修复后；原 195/444；5 个 Opus 长度、1 s/2.5 s Vorbis、WAV、ffmpeg MP4；
  覆盖全部 15 个业务子命令与负例）。
  日志：`verification/logs/acceptance-matrix.txt`。
- **真实工程素材补充** `tools/verify_realworld.py`：**84 断言 / 62 次调用 PASS**
  （2026-12-19 修复后；原 73/60；真实 Vorbis 的 PCM 阈值/header 已纳入断言）
  （真实录像音轨 Opus/Vorbis/AAC、真实系统 WAV；真实视频轨“不支持”已明确记录）。
  日志：`verification/logs/realworld-audit.txt`。
- **边界/负例测试** `tools/verify_edgecases.py`：**304 次调用 / 628 断言 PASS**
  （2026-12-19 修复后；原 304/444；坏输入断言收紧）
  （16 个 WAV fixture 的 info 对 oracle；15 命令 help；tag 保序/大小写/含 `=` 值/
  重复键/删除/无改动；cat/split/extract 多流/链式/越界；seek/chop 边界；8 类坏输入 ×
  14 命令 fail-closed；mux 坏 manifest；demux 已有目录；2026-12-19 起补输出别名/in-place/
  保留名/长路径、dump 失败、seek 坏头、help 未知主题等定向用例）。日志：
  `verification/logs/edgecases.txt`。
- **全量回归入口** `tools/verify_all.py`：**13 项**（fmt/check/test/build + 9 项 build 后
  检查/脚本；真实素材与 ffmpeg 可用时全跑）。v0.10.2 最终实测 **13/13 PASS、
  1154.2 s**（2026-12-21 20:11:32–20:31:54；moon test 498.8 s、acceptance 524.8 s、
  realworld 90.4 s；耗时随负载波动），日志 `verification/logs/full-regression.txt`。新增日志：
  `verify-all-ogg-oracle-selftest.txt`、`verify-all-ogg-fixtures-check.txt`、
  `verify-all-ogg-ffmpeg-check.txt`；其余为 `verify-all-*.txt`。
- 证据文档：`M0-setup.md`、`M0-oracle.md`、`M1-4-ogg-codec-cli.md`、
  `M5-demux-mux.md`、`M6-wav.md`、**`M7-acceptance-60ms.md`**、
  **`M8-real-world-audit.md`**、**`M9-full-regression.md`**；原始日志在
  `verification/logs/`。

## 目录结构

```
moonmux/
├── ogg/            Ogg：CRC、页编解码、包读写、verify
├── codec/          OpusHead / Vorbis 头 / comments、Opus TOC（不解码）
├── wav/            WAV 读写（移植自 hound）
├── mp4/            Opus-in-MP4 写侧、读取/inspect、to-ogg
├── pipeline/       Ogg → WAV 解码（唯一引入解码器依赖的包）
├── cli/            纯参数解析
├── cmd/main/       原生 CLI 入口 + 命令实现
├── vendor/moonopus 主模块子包：打补丁的 LL728/moonopus@0.2.2（Apache-2.0）
├── vendor/moonvorbis 主模块子包：LL728/moonvorbis@0.1.4 vendored（BitReader 边界修复）
├── LICENSES/       随包第三方许可证全文（RustAudio/ogg BSD-3-Clause、ruuda/hound Apache-2.0）
├── reference/      固定上游快照（不随发布）
├── testdata/       ogg/、wav/、media/ fixture 与 oracle 期望
├── tools/oracle/   独立 Python oracle + fixture 生成器
└── verification/   各里程碑证据与日志
```

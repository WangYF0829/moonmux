# moonmux（重写版）

纯 MoonBit 音频容器工具链：**Ogg**（RFC 3533）、**WAV**（RIFF/WAVE）与
**Opus-in-MP4**（ISO/IEC 14496-12）的读写、页/包级编辑、解码为 WAV，以及一个
原生 CLI。

本仓库是旧 `moonmux` v0.9.9 的干净重写。容器与元数据代码移植自宽松许可的参考实现：
Ogg 层来自 [RustAudio/ogg](https://github.com/RustAudio/ogg)（BSD-3-Clause），
WAV 层来自 [ruuda/hound](https://github.com/ruuda/hound)（Apache-2.0）；详见
[`docs/PORTING.md`](docs/PORTING.md) 与 [`THIRD_PARTY.md`](THIRD_PARTY.md)。
解码交给纯 MoonBit 生态解码器，并且只放在 `pipeline/`。

> **当前范围说明（已完成功能、项目边界、验证与未实现项）见 `verification/` 下的
> M0–M9 报告与日志。** 内部申报材料仅本地保存，不随仓库或发布包提供；本 README 是
> 使用/构建说明，边界声明以 `verification/` 的实际验证记录为准。

## 当前状态（2026-12-18，v0.10.0 已发布）

已发布到 mooncakes：`WangYF0829/moonmux@0.10.0`（`moon add WangYF0829/moonmux@0.10.0`）；
GitHub：<https://github.com/WangYF0829/moonmux>（`master`，匿名根提交）。
旧版 tags/releases 已从 GitHub 清理；mooncakes 上 0.2.0–0.9.9 旧版本仍保留。

旧项目申报的 **15 条 CLI 命令**均已实现：

| 领域 | 命令 / 功能 | 证据 |
|---|---|---|
| Ogg | CRC-32、页编解码、包读写、多逻辑流/链式流、`verify`（内存解析） | M1–M2、M0-oracle |
| 编解码器元数据 | OpusHead、Vorbis ID/comment、OpusTags/VorbisComment 读写、Opus TOC 帧数（RFC 6716） | M3、M4、M7 |
| WAV | PCM 8/16/24/32、IEEE float 32/64、Extensible、24-in-4、规范写回 | M6 |
| MP4 | Opus-in-MP4 `inspect`、Ogg Opus → MP4 `remux`、MP4 → Ogg `to-ogg` | **M7** |
| 解码 | Ogg Opus / Vorbis → WAV 16/24-bit（`to-wav`） | **M7** |
| CLI | `info`（Ogg/WAV/MP4）、`verify`、`dump`、`tags`、`demux`、`mux`、`remux`、`to-ogg`、`to-wav`、`cat`、`split`、`extract`、`tag`、`seek`、`chop`、`version`、`help` | M4–M8 |
| 全量矩阵 | 5 个 Opus 长度（60 ms–6 s）+ 2 个 Vorbis + WAV + MP4：全部命令，**195 次调用 / 444 断言** | **M7**、`verification/logs/acceptance-matrix.txt` |
| 真实素材 | 2 条真实录像音轨（Opus/Vorbis/AAC）+ 3 个 Windows 系统 WAV：**73 断言 / 60 次调用**，并实测视频轨不支持 | **M8**、`verification/logs/realworld-audit.txt` |
| 边界/负例 | 16 个 WAV info 对账、15 命令 help/usage、tag 保序、cat/split/extract、seek/chop、8 类坏输入 × 14 命令：**304 次调用 / 444 断言** | **M9**、`verification/logs/edgecases.txt` |
| 全量回归门禁 | `tools/verify_all.py` 一条命令跑 10 个阶段（fmt/check/test/build + 4 个 oracle/脚本 + 真实素材），耗时随 Vorbis 解码/本机负载波动（约 6–30 分钟或更久；实测 377–1729 s） | **M9**、`verification/logs/full-regression.txt` |

测试：`moon test --deny-warn --target native` → **143 tests，143 passed**（M9 新增 5 条：
MP4 全前缀截断/全字节变异 3 条、15 命令 help 解析 2 条）；`moon fmt --check` 与
`moon check --deny-warn --target native` 通过。

**每次改动后必须重跑全量回归**（不是只跑受影响测试）：

```powershell
& 'D:\Miniconda\python.exe' tools\verify_all.py                 # 10 个阶段，含真实素材
& 'D:\Miniconda\python.exe' tools\verify_all.py --skip-realworld # 本机没有真实素材时
```

脚本逐阶段重跑 `fmt/check/test/build`、WAV oracle、Ogg 29 fixture 差分、demux/mux 13+9、
M7 矩阵（195/444）、M9 边界（304/444）、M8 真实素材（73/60），汇总到
`verification/logs/full-regression.txt`；任一阶段失败即整体 exit 1。改动后不全绿的提交
不要保留。

## 60 ms Ogg Opus 验收特例（已修复并验证）

旧项目终审因“合法的 60 ms Ogg Opus 音频被误报为零帧，导致 MP4 转封装和 WAV 转换
无法完成”而未通过。旧 `codec/opus_toc.mbt` 把 TOC code 3 的帧数字段算成
`data[1] >> 2`；但 RFC 6716 Figure 5 是 MSB-first `|v|p| M |`，应满足
`v = b >> 7`、`p = (b >> 6) & 1`、**`M = b & 0x3F`**。合法的 60 ms 包
`TOC=0xfb, b1=0x03`（v=0,p=0,M=3，config 31 = CELT fullband 20 ms）于是被算成
`M=0`。同一处位序 bug 也存在于上游 `LL728/moonopus@0.2.2` 的 `opus_packet.mbt`；
我们在 [`vendor/moonopus`](vendor/README.md) 的 vendored 副本中修掉了它（仅 3 行）。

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
- **Vorbis 解码**：`LL728/moonvorbis@0.1.4`，stereo 支持。帧数遵循 Ogg granule，
  但样本值与 ffmpeg 有差异：ffmpeg 生成的 2.5 s fixture max 218 / mean 2.2 LSB
  （帧数 110250 一致）；真实 3.77 s 音轨 max 1273 / mean 51.7 LSB（帧数 166400 一致）；
  旧 `vorbis_sample.ogg` 下 moonvorbis 给 granule 的 44100 帧而 ffmpeg 给 43972 帧，
  整体 max 1006 / mean 51 LSB，中段 mean≈3.6 LSB。**不宣称与 ffmpeg 逐样本等价。**
  此外纯 MoonBit 解码很慢：真实 3.77 s stereo 约 84–369 s（负载相关）；24.17 s stereo 在 >5 分钟后
  被终止（Opus 10.67 s 仅约 2 s）。长 Vorbis 的 `to-wav` 不具备工程可用性能。
- **MP4**：仅 Opus-in-MP4 单音轨；**不含视频轨、AAC/ALAC 转码、fMP4/任意 MP4 编辑**。
  真实 H.264+AAC 视频直接输入会在解析阶段明确报错（不支持视频轨）；
  audio-only AAC MP4 的 `info` 能读通用 sample entry（`codec=mp4a`），但 `to-ogg` 拒绝。
  `remux` 只接受单流、非链式 Ogg Opus；`to-ogg` 不保留注释（写最小 OpusTags，MP4 无对应字段）。
- **`chop`** 是**页精度**、非采样精度：头页保留、时间轴归零（Opus 清 pre-skip），
  保留的音频页 payload 不变但重排页序号；3 s 文件 1000–2000 ms → 0–2.034 s
  （页约 1 s）；真实 10.67 s 文件 2000–4000 ms → 3.060 s（页边界）。`seek` 只是页查找。
- **`cat`/`split`/`extract`/`tag`**：`cat` 页透传、serial 冲突时重编码换号；`split` 按链
  边界拆（字节精确）；`extract` 逻辑流页精确拷贝（无 `--force`）；`tag` 仅支持单流
  Opus/Vorbis，`KEY=` 删除、`KEY=VALUE` 替换。
- **`info`**：Ogg、WAV、Opus-in-MP4；audio-only AAC MP4 可显示通用轨道信息；
  **带视频轨的 MP4 不支持**（`info`/`to-ogg` 均 exit 1）。
- 整文件读入内存；未实现旧申报中的 2 GiB 流式、`to-wav` 内存/CPU 预算或
  `MOONMUX_MAX_PCM_MB`、Vorbis setup gate 等（完整对比见 M8 报告 §4）。

## 与旧项目申报书的差异（截至 M8）

本次要求是“用真实不同长度音视频执行全部申报项目”。实际完成情况：

- 旧申报的 **15 条 CLI 命令全部实现**，并在合成多长度素材矩阵 + 真实录像音轨/系统声音
  上实测；60 ms 验收特例修复。
- **旧申报中不在本轮新代码里的能力**（不得称为已完成）：
  - 独立 `manifest/` 公共模块（新库在 `cmd/main` 内读写 manifest 文本，无独立包/API）；
  - 增量/流式 `ogg.PageReader`、按大小攒页策略、页级补丁、granule 二分 `seek`、
    坏页重同步预算、链式流链接 API（新库提供内存页解析/包读写与 15 条 CLI）；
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
& $moon check --deny-warn --target native      # 含 vendored moonopus workspace 成员
& $moon test  --deny-warn --target native      # 143 tests
& $moon fmt --check
& $moon build --deny-warn --target native cmd/main
```

`moon.work` 把打补丁的 `vendor/moonopus` 作为 workspace member；
`LL728/moonvorbis@0.1.4` 与 `moonbitlang/x@0.5.10` 是 registry 依赖，由 moon 自动缓存。
由于 workspace 布局，构建产物路径为：

`_build/native/debug/build/WangYF0829/moonmux/cmd/main/main.exe`

依赖边界：`ogg/`、`codec/`、`wav/`、`mp4/` **零三方依赖**；只有 `pipeline/` 导入解码器，
CLI 只用 `moonbitlang/x/fs` 做文件 I/O。vendored `moonopus` 是唯一修改过的第三方包
（仅 RFC 6716 code-3 位序 3 行）。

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

退出码：`0` 成功（或仅 warning）、`1` 数据/校验/不支持、`2` 用法或 I/O 错误。
`--json` 仅 `info`、`verify`、`dump` 支持；变换命令先在内存中生成并校验，再写输出
（数据错误不产生半成品）。

示例：

```powershell
$exe = '_build\native\debug\build\WangYF0829\moonmux\cmd\main\main.exe'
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

- **143 条 MoonBit 测试**（`moon test --deny-warn --target native`）全过：
  ogg 26、codec 12（含 5 条 Opus TOC code-3）、wav 81、mp4 7（含全前缀截断 + 全字节
  变异 + 严格结构校验）、pipeline 4、cli 13（含 15 命令 help 解析）。
- **独立 Python oracle**：`ogg_oracle.py` + 29 fixtures → CLI 差分
  `tools/verify_ogg_cli.py` **PASS 29/29**；`wav_oracle.py` **PASS**
  （fixtures 16/16、fuzz 6/6、roundtrip 14/14）；demux/mux **PASS**
  （13 往返 + 9 负例，路径已更新并复跑）。
- **ffmpeg/ffprobe**（`../ffmpeg/bin`，仅测试 oracle）：Ogg packet 计数、remux 与解码
  对账；矩阵中每个 Opus 长度的 MP4 都被 ffprobe 接受（时长 0.060–6.000 s、nb_frames
  等于音频包数），ffmpeg 解码 exit 0；`to-wav` PCM 对 ffmpeg max 2–3 LSB
  （mean ≈0.6 LSB）；真实 Opus 音轨 max 1 LSB（mean 0.515）。
- **验收矩阵** `tools/verify_acceptance.py`：**195 次调用 / 444 断言 PASS**
  （5 个 Opus 长度、1 s/2.5 s Vorbis、WAV、ffmpeg MP4；覆盖全部 15 命令与负例）。
  日志：`verification/logs/acceptance-matrix.txt`。
- **真实工程素材补充** `tools/verify_realworld.py`：**73 断言 / 60 次调用 PASS**
  （真实录像音轨 Opus/Vorbis/AAC、真实系统 WAV；真实视频轨“不支持”已明确记录）。
  日志：`verification/logs/realworld-audit.txt`。
- **边界/负例测试** `tools/verify_edgecases.py`：**304 次调用 / 444 断言 PASS**
  （16 个 WAV fixture 的 info 对 oracle；15 命令 help；tag 保序/大小写/含 `=` 值/
  重复键/删除/无改动；cat/split/extract 多流/链式/越界；seek/chop 边界；8 类坏输入 ×
  14 命令 fail-closed；mux 坏 manifest；demux 已有目录）。日志：
  `verification/logs/edgecases.txt`。
- **全量回归入口** `tools/verify_all.py`：10 个阶段全部 PASS（含真实素材；耗时主要受
  纯 MoonBit Vorbis 解码与本机负载影响，约 6–30 分钟或更久）。日志：
  `verification/logs/full-regression.txt` 及各 `verify-all-*.txt`。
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
├── vendor/moonopus 打补丁的 LL728/moonopus@0.2.2（Apache-2.0），workspace member
├── moon.work       workspace："." + "vendor/moonopus"
├── reference/      固定上游快照（不随发布）
├── testdata/       ogg/、wav/、media/ fixture 与 oracle 期望
├── tools/oracle/   独立 Python oracle + fixture 生成器
└── verification/   各里程碑证据与日志
```

# M7 — 60 ms Ogg Opus 验收与多长度全量矩阵（M7/M8）

> 日期：2026-12-17（晚） · 工具链：moon `0.1.20261207` / moonc `v1.0.0-rc2+ca74ebe6d`
> · ffmpeg/ffprobe：`../ffmpeg/bin`（便携版，仅测试 oracle）
> · Python：`D:\Miniconda\python.exe` 3.13
> · 复现：`moon check --deny-warn --target native`、`moon fmt --check`、
>   `moon test --deny-warn --target native`、`python tools/verify_acceptance.py`
> · 完整矩阵日志：`verification/logs/acceptance-matrix.txt`
> · 真实素材补充验证（M8）：`verification/M8-real-world-audit.md`、`verification/logs/realworld-audit.txt`
> · 产物：`_build/scratch/acceptance_matrix/<fixture>.d/`（临时，未入库）
> · 2026-12-19 更新：本文件为 M7（2026-12-17）的历史验证记录；审查修复后的最终测试计数、
>   新增负例与全量回归以 M9 更新/最终日志为准。本文档已按审查修正 verify 边界、DTX/PLC、
>   256 MiB 上限与 fixture 自包含等口径。

## 1. 背景：旧项目终审失败与用户新要求

旧项目终审：**“合法的 60 ms Ogg Opus 音频被误报为零帧，导致申报的 MP4 转封装和
WAV 转换均无法完成”**。用户随后要求：

> 验证新重构的项目能不能完成这个任务，并进行全量验证：包括用真实的不同长度
> 音视频执行全部申报项目，不用再考虑旧项目了。

新重构最初按旧 `docs/SCOPE.md` 刻意不做 `to-wav`、MP4 和编辑命令。本轮按用户
要求把范围扩至旧申报的全部 15 个命令，并用真实多长度素材实测。

## 2. 根因：RFC 6716 code 3 帧数字段按位方向读错

旧 `moonmux_backup/codec/opus_toc.mbt` 对 TOC 字节后的帧数字节用
`data[1] >> 2` 取 `M`。**RFC 6716 §3.2.5 / Figure 5 的位图是 MSB-first**：

```
 0 1 2 3 4 5 6 7
+---+---+---------+
| v | p |   M     |
+---+---+---------+
```

即 `v = b >> 7`、`p = (b >> 6) & 1`、`M = b & 0x3F`。合法 60 ms 包
`TOC=0xfb`（config 31 = CELT fullband 20 ms，code 3）、`b1=0x03`
（v=0,p=0,M=3）在旧代码下得到 `M = 0` → “code=3 但帧数为 0”。同理，M=1..3
被读成 0；带 padding 的 M=3 被读成 16（>120 ms）。`0x7b 0x83`（Hybrid，
v=1）同样被误判。

**旧 exe 实测复现**（`moonmux_backup\_build\native\debug\build\cmd\main\main.exe`
对 `moonmux\_build\scratch\acceptance\v_audio60.ogg`，即本轮入库的
`testdata/media/opus_60ms_celt_mono.ogg`）：

```
> remux v_audio60.ogg out.m4a
错误: remux 失败 —— 第 1 个音频包非法：Opus 包 code=3 但帧数为 0
exit=1；未产生输出

> to-wav v_audio60.ogg out.wav
错误: 转码失败 —— 第 1 段：第 3 个 Opus 音频包的 TOC 无法解析（已拒绝解码）：Opus 包 code=3 但帧数为 0
exit=1
```

同一 bug 也存在于上游 `LL728/moonopus@0.2.2` 的 `opus_packet.mbt`
（`let vbr = (fcb & 1) != 0; let has_padding = (fcb & 2) != 0; let m = fcb >> 2`）。
因此仅修本项目 TOC 解析还不够：`to-wav` 把包交给 moonopus 时仍会被拒。
处理：`vendor/moonopus/opus_packet.mbt` 改为 RFC 位序
（`v = b&0x80, p = b&0x40, M = b&0x3F`），其余文件不变，见
`vendor/README.md`。M7 当时把 `vendor/moonopus` 作为 workspace member 覆盖 registry 缓存；
2026-12-19 起改为**主模块子包** `WangYF0829/moonmux/vendor/moonopus`（不再有 `moon.work` /
独立 `moon.mod`），确保发布包与消费者实际使用补丁副本，详见 M9 §8。

本轮新增/修改的关键实现：

| 文件 | 作用 |
|---|---|
| `codec/opus_toc.mbt` + `codec/opus_toc_wbtest.mbt` | 正确按 RFC 6716 解析 TOC（config 0–31、code 0/1/2/3、M、v/p、padding、120 ms 上限、帧长）；5 条测试 |
| `mp4/box.mbt`, `mp4/write.mbt`, `mp4/read.mbt` | Opus-in-MP4 写出、inspect、MP4→Ogg；不依赖第三方 |
| `pipeline/to_wav.mbt` | Ogg Opus/Vorbis → 16/24-bit WAV；仅此包引入解码器 |
| `cmd/main/cmd_remux.mbt` | `remux` / `to-ogg` / `to-wav` CLI |
| `cmd/main/cmd_info.mbt` | `info` 识别 MP4（`is_mp4`）并输出 track/samples/duration |
| `cmd/main/cmd_edit.mbt`, `cmd_trim.mbt` | `cat` / `split` / `extract` / `tag` / `seek` / `chop` |
| `cli/cli.mbt` | 15 命令的解析、usage、`--help`、参数错误约定 |
| `vendor/moonopus/` | 打补丁的纯 MoonBit Opus 解码器（Apache-2.0；2026-12-19 起为主模块子包） |
| `testdata/media/` | 真实多长度 fixture（ffmpeg/libopus/libvorbis 生成），见 §3 |
| `tools/verify_acceptance.py` | 全量矩阵（M7 时 195 次命令调用 / 444 断言；2026-12-19 修复后 205 次调用 / 479 断言，见 M9 §8） |

## 3. 真实素材（`testdata/media/`，全部入库）

除另注外均为 ffmpeg 7.x `lavfi sine` + `libopus`/`libvorbis` 真实编码：

| 文件 | 长度 | 编码/结构 | 说明 |
|---|---|---|---|
| `opus_60ms_celt_mono.ogg` | 60 ms | Opus CELT FB mono，2 包均 `fb 03`（code 3, M=3） | **验收特例**；1608 B；pre_skip=312，末 granule=3192 |
| `opus_500ms_celt_mono.ogg` | 500 ms | CELT mono，9 包 code 3 M=3 | 6662 B |
| `opus_1s_20ms_mono.ogg` | 1.000 s | CELT mono，51 包 code 0（20 ms） | 10064 B |
| `opus_3s_celt_mono.ogg` | 3.000 s | CELT mono，51 包 code 3 M=3 | 37040 B；页约 1 s/页 |
| `testdata/ogg/opus_sample.opus` | 6.000 s | 真实样本，301 音频包 | 原有真实素材 |
| `vorbis_2500ms_stereo.ogg` | 2.500 s | Vorbis I stereo 44100 Hz | 10926 B |
| `testdata/ogg/vorbis_sample.ogg` | 1.000 s | 原有真实 Vorbis 样本 | 44100 Hz/2ch |
| `sine_500ms_stereo.wav` | 0.500 s | PCM16 stereo 44100 | WAV info |
| `opus_60ms_ffmpeg.m4a` | 60 ms | ffmpeg 生成的 Opus MP4（fixed stsz、free/udta、mvhd timescale 48000） | 验证 reader 兼容 ffmpeg 布局 |
| `opus_60ms_hybrid_mono.ogg` | 60 ms | Opus Hybrid FB mono，包 `7b 43`（v=0,p=1,M=3） | 合法 60 ms 非 CELT；`to-wav` 明确拒绝（解码器限制） |
| `opus_1s_stereo.ogg` | 1.000 s | CELT stereo | `to-wav` 明确拒绝（moonopus 仅 mono） |

## 4. 验收特例：60 ms 全链路实测（ffprobe/ffmpeg 独立对账）

来源 `testdata/media/opus_60ms_celt_mono.ogg`（sha256 略；oracle 报告 pages=3、
packets=4；packet shas：head `21701d1a08…`，tags `93cf1a1ac1…`，
audio `7880ab76bc…`、`60610d130e…`；TOC `0xfb 0x03`，config 31，code 3，M=3，
每包 2880 samples）。OpusHead hex：`4f707573486561640101380180bb0000000000`
（version 1、1ch、pre_skip=312、input_rate=48000、gain=0、family 0）。

| 步骤 | 结果 |
|---|---|
| `info opus_60ms_celt_mono.ogg` | `duration: 0.060 s`、`pages: 3`、`packets: 4`（**非 0**） |
| `remux … out.m4a` | exit 0；2116 B（sha256 前缀 `859aba56213a21ec`）；`remux:` 行报告 `2 samples, 0.060 s` |
| `info out.m4a` / `--json` | container mp4；`track 1: codec=Opus channels=1 sample_rate=48000 samples=2 pre_skip=312 duration=0.060 s`；JSON 含 `total_samples:3192, content_samples:2880, duration_ms:60` |
| ffprobe out.m4a | format `mov,mp4,m4a,3gp,3g2,mj2`, duration `0.060000`, size `2116`；stream `codec_name=opus, channels=1, sample_rate=48000, nb_frames=2`；packets：`pts=-312 duration=2880 size=719`、`pts=2568 duration=312 size=719` |
| ffmpeg 解码 out.m4a | exit 0（输出 5448 帧 = 5760−pre_skip；与 ffmpeg 自己生成的 `opus_60ms_ffmpeg.m4a` 解码结果 **完全相同**：两者都是 5448 帧；ffprobe 的 edit list duration 仍为 0.060 s） |
| `to-ogg out.m4a back.ogg` | exit 0；1569 B，3 pages / 4 packets；`verify`: ok，0 errors / 0 warnings |
| OpusHead / 音频包比对 | `back.ogg` 的 OpusHead 与音频包 sha256 与源 **逐字节相同**（`21701d1a08…`、`7880ab76bc…`、`60610d130e…`）；仅 OpusTags 被替换为最小 `vendor=moonmux`（`5dc78bee3b…`） |
| ffmpeg 从 out.m4a 重封装 Ogg | `-c:a copy -f ogg` → oracle `--check` OK；OpusHead 与音频包同源（只有注释包被 ffmpeg 重写） |
| `to-wav … out16.wav` | exit 0；5804 B，1 ch / 48000 Hz / 16-bit PCM，**2880 frames, 0.060 s** |
| `to-wav … out24.wav 24` | exit 0；8708 B，24-bit，**2880 frames**（2880×3+44 字节） |
| PCM 对账 | 16-bit 对 ffmpeg 直接解码：frames 2880=2880；max abs diff **2 LSB**，mean **0.596 LSB**（仅 32767 vs 32768 量化取整差异） |

结论：**验收失败场景已完整修复并独立证实**——60 ms 合法 Opus 不再被误报零帧；
MP4 转封装与 WAV 转换均产出非空、时长 0.060 s、可被 ffmpeg/ffprobe 接受且音频
内容正确的文件；Opus 包在 Ogg↔MP4 往返中保持逐字节一致。

## 5. 全量矩阵（真实多长度素材 × 全部实现命令）

`tools/verify_acceptance.py`（日志 `verification/logs/acceptance-matrix.txt`）：
**195 次命令调用 / 444 条断言，全部 PASS**（M7 时；2026-12-19 修复后为 **205 次调用 / 479
断言**）。（M8 真实素材复跑时发现 `chop` 在丢弃
`a` 之前的音频页后仍沿用原页序号，导致 `verify` 报 sequence gap；已改为连续重排页序号，
并新增 `chop3s_late`（3 s 文件 2000–4000 ms）回归用例；详见 M8 报告。）分节：

### A. Opus 五长度（60 / 500 / 1000 / 3000 / 6000 ms）
每个长度均执行并通过：
- `info --json`（duration_ms=预期；pages/packets 与独立 oracle 一致）、`verify --json`（ok）、`dump --json`（逐页 serial/sequence/granule/flags/segments/payload_len 与 oracle 一致）、`tags`；
- `demux → mux`：oracle `--check` 通过，packet sha256 列表与源完全一致；
- `remux`：`info --json` track=Opus/1ch/48000，`samples`=音频包数（2/9/51/51/301），
  `content_samples`=2880/24000/48000/144000/288000，`duration_ms`=60/500/1000/3000/6000，
  `total_samples=content_samples+pre_skip`；ffprobe：format 含 mp4、duration 与预期差 <2 ms、
  codec=opus/1ch/48000、`nb_frames`=音频包数；ffmpeg 解码 exit 0；
  `to-ogg`：oracle 通过，OpusHead 与音频包 sha 与源一致；
- `to-wav` 16-bit 与 24-bit：WAV frames=2880/24000/48000/144000/288000，
  时长 = 60/500/1000/3000/6000 ms；16-bit 与 ffmpeg 解码逐样本对账：
  **max diff 2/2/3/2/2 LSB，mean ≈ 0.58–0.61 LSB**；
- 24-bit 文件大小/帧数/位宽断言通过。

### B. Vorbis（1 s 真实样本、2.5 s stereo）
- `info`/`verify`/`dump`/`tags`/`demux→mux`（oracle + pack
  sha）/`to-wav` 16 & 24-bit 通过；`remux` 对 Vorbis 干净拒绝（exit 1，无输出）。
- 帧数：1 s = 44100，2.5 s = 110250（均等于 Ogg granule 推导）；channels/rate/位宽正确。
- **解码器保真度局限（如实记录）**：
  - `vorbis_2500ms_stereo.ogg`（ffmpeg/libvorbis 生成）：与 ffmpeg 解码 frames 完全一致，
    max diff **218 LSB**，mean **2.235 LSB**；
  - `vorbis_sample.ogg`（旧真实样本）：moonvorbis 输出 granule 的 **44100** 帧，
    ffmpeg 输出 **43972** 帧（原生 vorbis 与 `-c:a libvorbis` 解码器均如此）；首/尾块两
    解码器差异较大：整体 max **1006 LSB**、mean **51.2 LSB**，中段（1000..40000 帧）
    mean ≈ 3.6 LSB。属于独立 Vorbis 解码器实现差异（旧 pipeline 也用同一
    moonvorbis），容器/帧数/位宽/时长正确，但不宣称与 ffmpeg 逐样本等价。

### C. WAV / MP4 info
- `sine_500ms_stereo.wav`：frames 22050、2ch/44100；`testdata/wav/pop.wav`：frames 100。
- ffmpeg 生成的 `opus_60ms_ffmpeg.m4a`：`info --json` 能读（Opus、2 samples、
  content 2880、60 ms、pre_skip 312）；`to-ogg` 输出 oracle 通过，OpusHead 与音频包
  与对应 Ogg 源逐字节一致。

### D. 编辑命令（真实文件）
- `cat` 3 个文件（60 ms+500 ms+3 s）：oracle 通过，packet sha 序列 = 各源拼接，ffmpeg 可解码；
  `cat` 同文件两次（serial 冲突）：输出 2 streams、oracle 通过、packet sha = 两倍、冲突 serial 被重映射。
- `split testdata/ogg/chained.ogg` → 2 个 part，两 part 字节串 == 原文件，oracle 各自通过；
  `split` 单流 → `part1.ogg` 与输入逐字节相同。
- `extract multi_stream.ogg` 的 stream 1/2 → 各自 oracle 通过，packet sha 等于对应流；
  `extract` 单流 1 → 与输入逐字节相同。
- `tag`（Opus 60 ms 与 Vorbis 2.5 s）：`TITLE=月光 ARTIST=示例作者` → oracle 通过、`tags`
  可见；head/音频包 sha 不变，仅 comment 包改变；`TITLE=` 删除后 TITLE 消失、ARTIST 保留。
- `seek`：3 s @1500 ms、60 ms @30 ms、chained 第 2 段 @500 ms 均 exit 0 并打印
  page/offset/time_ms；段号越界 exit 1；合成 chained fixture 无 codec 头时以 granule=ms 回退。
- `chop`（页精度，header 保留，时间轴归零）：
  - 60 ms 0..60 → 1608 B，verify OK，ffprobe 0.060 s，`to-wav` 仍为 2880 帧；
  - 3 s 1000..2000 → 24739 B，verify OK，ffmpeg 可解码；因页约 1 s，输出 0–2.034 s（页边界）；
  - **3 s 2000..4000 → `chop3s_late`**：丢弃 `a` 之前的音频页后页序号重排为连续
    （header 0..audio_start-1，随后 audio_start..），verify OK，ffprobe 1.986 s；
  - Vorbis 2.5 s 500..1500 → 9539 B，verify OK，ffmpeg 可解码；同样页精度 → 2.033 s。
  - 真实 10.67 s 文件 2000..4000 ms 实测见 M8（页精度输出 3.060 s，verify/ffmpeg 通过）。

### E. 负例与解码器边界
- `opus_60ms_hybrid_mono.ogg` → `to-wav` exit 1，stderr 含 “CELT-only … 28-31”，无输出；
- `opus_1s_stereo.ogg` → `to-wav` exit 1，stderr 含 “mono”，无输出；
- `remux multi_stream.ogg` / `chained.ogg` → exit 1，无输出；
- `to-ogg` 喂 Ogg → exit 1；`cat` 只给一个位置参数 → exit 2；
- `chop` 反向区间 → exit 2，无输出；`--json` 越界等由 CLI 测试覆盖。
- 矩阵还核对所有命令退出码仅为 0/1/2，无崩溃。

## 6. 单元/测试计数

- `moon check --deny-warn --target native`：通过。
- `moon fmt --check`：通过。
- `moon test --deny-warn --target native`：**143 tests, 143 passed, 0 failed**（2026-12-18 M9 后；
  2026-12-19 修复新增测试后的最终总数以 M9 更新/最终日志为准）：
  - 原有 120：ogg 26、codec 7、wav 81、cli 6；
  - M7 新增 18：Opus TOC 5；MP4 4（60 ms/3 s 往返、ffmpeg MP4、拒绝负例/inspect 字段）；
    pipeline 4（60 ms 16/24-bit、500 ms/3 s、Vorbis、拒绝边界）；CLI 解析 5
    （remux/to-ogg/to-wav、cat、split/extract、tag、seek/chop）；
  - M9 新增 5：MP4 robustness 3（全前缀截断、全字节变异、严格结构）；CLI help 2
    （15 命令 help/usage、新命令拒绝 `--json`/未知选项）。
- 旧 oracle 复跑（更新 exe 路径后）：
  - `tools/verify_ogg_cli.py`：**PASS 29 fixtures**（verify 分类 + page/packet 差分）；
  - `tools/verify_demux_mux.py`：**PASS 13 round-trips + 9 negative cases**（M7 时；2026-12-19
    后为 13 往返 + 10 负例、115 调用/1456 断言）；
- WAV oracle 结果沿用 M6（fixtures 16/16、fuzz 6/6、roundtrip 14/14；M7 时未改 WAV 代码；2026-12-19 修复 C11/C14 时已改 WAV，见 M6/M9 §8）。
- 矩阵：**195 commands / 444 assertions PASS**（M7 时；2026-12-19 修复后 205/479）。

## 7. 全 15 个业务子命令状态（另有 `version`/`help`）

| 命令 | 新重构 | 验证 |
|---|---|---|
| `info` | ✅ Ogg/WAV/**MP4** | 矩阵 A/B/C + 旧 29 fixture 差分 |
| `verify` | ✅ | 矩阵 + oracle |
| `dump` | ✅ | 矩阵逐页比对 |
| `tags` | ✅ | 矩阵 A/B |
| `demux` | ✅ | 矩阵 + M5（13 往返 + 10 负例，115 调用/1456 断言） |
| `mux` | ✅ | 矩阵 + M5 |
| `remux` | ✅ Ogg Opus→MP4 | 矩阵 A（5 长度，ffprobe/ffmpeg 对账） |
| `to-ogg` | ✅ MP4 Opus→Ogg | 矩阵 A/C（packet sha 对账） |
| `to-wav` | ✅ Ogg Opus/Vorbis→WAV 16/24 | 矩阵 A/B（帧数/时长/ffmpeg 对比） |
| `cat` | ✅ | 矩阵 D（含 serial 冲突） |
| `split` | ✅ | 矩阵 D（chained 2 段字节一致） |
| `extract` | ✅ | 矩阵 D（多流/单流） |
| `tag` | ✅ | 矩阵 D（增/改/删，Opus+Vorbis） |
| `seek` | ✅ | 矩阵 D（页查找、段选择、越界） |
| `chop` | ✅ 页精度（含序号重排） | 矩阵 D（60 ms/3 s/3 s-late/Vorbis，verify+ffmpeg）+ M8 真实 10.67 s |

## 8. 未实现 / 已知限制（不得夸大）

1. **Opus 解码覆盖**：`moonopus@0.2.2` 仅 CELT-only / mono / configs 28–31。
   SILK、hybrid、stereo 的合法 Opus 文件不能 `to-wav`（会 exit 1 并说明原因；
   本轮用 60 ms hybrid 与 1 s stereo 两个真实合法文件实测拒绝）。`remux`/`to-ogg`
   是包拷贝，不受此限。这是解码器覆盖限制，不是 TOC/容器错误；旧 pipeline 使用
   同一 moonopus，也没有覆盖。
   另：`moonopus@0.2.2` **不支持 Opus DTX/空帧（PLC）**（`vendor/moonopus/README.md` 明示）；
   `to-wav` 对载荷 ≤1 字节的空帧/DTX 包以 exit 1 明确拒绝（不输出静音、不做 PLC 隐藏）。
   `remux` 只做 RFC 6716 结构校验（结构合法的零长 DTX 帧仍可转封装），`to-ogg` 原样拷贝、
   不解码。Vorbis 空音频包/截断的 setup/comment 头也已由 `pipeline/to_wav.mbt` 预检拒绝
   （2026-12-19 修复 A2；vendored `moonvorbis` 的 BitReader 另加边界检查）。
2. **Vorbis 解码保真度与性能**：见 §5B 与 M8。帧数遵循 granule、容器正确，但与
   ffmpeg 在旧 `vorbis_sample.ogg` 首/尾块有差异（且 ffmpeg 输出帧数不同——它裁掉
   128 帧）；真实 3.77 s 音轨与 ffmpeg 帧数一致（166400）但 max 1273 / mean 51.7 LSB。
   2026-12-19 修复 A2 时把 `moonvorbis@0.1.4` 以 vendored 副本放入 `vendor/moonvorbis/`
   （仅 BitReader 边界检查 + 空包/截断头预检；解码算法未改，样本差异不变）。**性能**：真实 3.77 s stereo `to-wav` 约 84–369 s（负载相关），
   24.17 s stereo 超过 5 分钟后被终止；长 Vorbis 转 WAV 不具备工程可用性能。
3. **MP4**：仅单轨 Opus-in-MP4；不支持视频/AAC/fMP4/任意 MP4 编辑；`to-ogg` 不
   保留注释（MP4 无对应通用字段，写最小 OpusTags）；`remux` 仅单流、非链式 Ogg Opus。
   真实 H.264+AAC 视频直接输入 `info`/`to-ogg` 会在解析阶段 exit 1 并报
   “track is not an audio track (handler=vide)”；audio-only AAC MP4 的 `info` 可显示
   `codec=mp4a`，`to-ogg` 拒绝。MP4 负例：M9 增全前缀/全字节确定性变异（只要求不 panic）
   与严格结构负例；2026-12-19 修复 A1/B10/N1 后另补顶层 32 B 溢出、entries 回绕、
   `pos+size` 回绕、多 `stsd`/乱序 `stsc`/重复关键 box 等定向负例（无随机 fuzz 语料）。
4. **`chop`** 页精度而非采样精度：3 s→1000..2000 ms 实得 0–2.034 s；Opus 输出清
   pre-skip 以归零时间轴（头页保留，packet 有效载荷不变，页序号连续重排）；Vorbis 同理
   按 granule 重定基。无编码，故无法做到精确毫秒截取。真实 10.67 s 文件 2000..4000 ms
   实测输出 3.060 s。
5. **`seek`** 是页/granule 查找，不是 `PacketReader::seek_absgp` 的逐包移植；合成
   无 codec 头的 Ogg fixture 以 granule 当毫秒回退。
6. 整文件读入内存（除 `mux` 外 14 条业务子命令另有 256 MiB 压缩输入硬上限，先整读再检查，
   超过 exit 2；`mux` 不套用该上限；256 MiB 非 PCM 预算）；无 2 GiB 流式；Vorbis setup
   gate v3 未实现；wasm/js 未声明；
   旧库的 bug 兼容消息未逐一复刻。
7. `../moonmux_backup` 仅用于本轮复现旧故障与对照；**新实现与入库测试不依赖它**
   （C16 修复后 `codec/codec_wbtest.mbt` 的 fixture 改读仓库内 `testdata/ogg/`；MP4 布局按
   ISO 14496-12/Opus dOps 写，并以 ffmpeg 生成的 MP4 交叉验证）。
8. **旧申报中未移植到新代码的能力**（详见 M8 报告 §4）：独立 `manifest/` 公共模块、
   增量 `PageReader`/页级补丁/granule 二分 seek/坏页重同步预算、流式 `WavWriter` 与
   WAV 块保真往返、Vorbis setup gate v3、`to-wav` 内存/CPU 预算、`MOONMUX_MAX_PCM_MB`、
   2 GiB 闸门、`extract --force` 语义、旧退出码细节、484 tests/CI/覆盖率/benchmark/fuzz。
   因此只能声称“15 个旧业务子命令已实现并实测（另有 `version`/`help`）”，不能声称旧申报的全部库/工程能力已完成。
9. **`verify` 边界（N2）**：`verify` 只做 Ogg 容器结构校验，不解析 OpusHead/OpusTags、不按
   RFC 6716 校验 Opus 包；`verify` 返回 OK 不等于 codec 合法。`remux` 自 2026-12-19 起逐包
   做完整 Opus 结构校验（R1–R7）；`to-ogg` 在 `@ogg.verify_bytes` 容器校验后做 codec 校验；
   `to-wav` 先在 `ogg/verify` 把关容器层再交解码器（2026-12-19 核对/修复后口径）。

## 9. 复现

```powershell
Set-Location '<repo>'
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon check --deny-warn --target native
& $moon fmt --check
& $moon test  --deny-warn --target native
& $moon build --deny-warn --target native cmd/main
$exe = '_build\native\debug\build\WangYF0829\moonmux\cmd\main\main.exe'
& $exe info  testdata\media\opus_60ms_celt_mono.ogg
& $exe remux testdata\media\opus_60ms_celt_mono.ogg _build\scratch\a60.m4a
& $exe to-ogg _build\scratch\a60.m4a _build\scratch\a60_back.ogg
& $exe to-wav testdata\media\opus_60ms_celt_mono.ogg _build\scratch\a60.wav
& 'D:\Miniconda\python.exe' tools\verify_acceptance.py
& 'D:\Miniconda\python.exe' tools\verify_realworld.py   # 需要本机真实录像/系统 WAV
```

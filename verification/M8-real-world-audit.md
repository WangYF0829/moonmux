# M8 — 真实工程素材补充验证与逐项能力审计

> 日期：2026-12-17（深夜） · 工具链：moon `0.1.20261207` / moonc `v1.0.0-rc2+ca74ebe6d`
> · 脚本：[`tools/verify_realworld.py`](../tools/verify_realworld.py)
> · 日志：[`verification/logs/realworld-audit.txt`](logs/realworld-audit.txt)
> · 合成多长度矩阵（M7）：[`M7-acceptance-60ms.md`](M7-acceptance-60ms.md) ·
>   [`verification/logs/acceptance-matrix.txt`](logs/acceptance-matrix.txt)
> · 本脚本用到的真实录像/系统声音**仅本机测试，不入库**；需要本机存在
>   `<real-video-dir>/*.mp4` 与 `C:\Windows\Media\*.wav` 才能重跑。
> · 2026-12-19 更新：本文档为 M8（2026-12-17 深夜）的历史素材审计记录；审查修复后的最终
>   测试计数、修复项与全量回归以 M9 更新/最终日志为准。已补 verify 边界、DTX/PLC、256 MiB
>   上限与 fixture 自包含口径。

## 1. 为什么加这一轮

M7 的矩阵用的是 ffmpeg/libopus/libvorbis 生成的**多长度真实编码文件**（5 个 Opus 长度、
2 个 Vorbis、WAV、MP4）以及旧库的两个真实样本；但用户进一步问：
“**对于这个代码库的每个功能都正常工作吗，都经过实际工程（用真实音视频）验证了吗**”。
因此 M8 用**本机真实录像（H.264+AAC，含非静音语音/音乐）** 与 **Windows 系统声音 WAV**
再跑一遍端到端，并对“未支持/未实现”的部分逐项给出证据，而不是只重复合成 fixture。

## 2. 真实素材与结果（脚本实测，73 断言 / 60 次命令调用 / 约 90–395 s（负载相关），PASS；2026-12-19 修复后为 84 断言 / 62 次调用）

### 2.1 真实视频直接输入：**不支持视频轨**（已实测）

| 文件 | ffprobe | 我们的 `info` / `to-ogg` |
|---|---|---|
| `<real-video-dir>/1ec81a32…e441.mp4`（2.73 MB） | H.264 1280×720 + AAC 48 kHz stereo；10.688 s；平均 −30.8 dB，峰值 −10.7 dB（非静音） | exit 1；stderr：`MP4 parse error: track is not an audio track (handler=vide)`；无输出 |
| `<real-video-dir>/dd61772…a84.mp4`（1.03 MB） | H.264 1280×720 + AAC 48 kHz stereo；3.794 s；平均 −26.6 dB，峰值 −6.2 dB | 同上，exit 1，无输出 |

这是**已知能力边界**：新 `mp4/` 只面向 Opus-in-MP4 单音轨，`inspect` 遇到非 `soun` 轨即
fail closed；不会对真实视频吐出假结果。**不能声称支持真实视频容器/视频轨。**

### 2.2 真实录像音轨 → Opus CELT mono 60 ms：全部 15 命令实测通过

从 `1ec81a32…e441.mp4` 抽音轨，用 ffmpeg/libopus 编码为 126270 B 的
`real_opus_60ms_mono.ogg`（10.666 s，13 pages，180 包，其中 178 音频包，60 ms code-3）：

| 命令 / 检查 | 结果 |
|---|---|
| `info --json` | 10666 ms；pages=13；packets=180；与 oracle 一致 |
| `verify --json` / `dump --json` / `tags` | ok / 13 页一致 / vendor 可读 |
| `demux → mux` | oracle `--check` OK；packet sha256 列表与源完全一致 |
| `remux` → MP4 | 126489 B；`info --json`：Opus、178 samples、content_samples=512000；ffprobe：`duration=10.667000s`、`nb_frames=178`、opus/1ch/48 kHz；ffmpeg 可解码 |
| `to-ogg` | oracle OK；OpusHead 与 178 个音频包 sha 与源逐字节一致 |
| `to-wav` 16-bit | **512000 帧**（ffmpeg 解码 512000 帧）；对 ffmpeg **max 1 LSB / mean 0.515 LSB**；峰值 11693（非静音）；耗时约 2.0 s |
| `to-wav` 24-bit | 512000 帧 |
| `tag` 增/删 | oracle OK；`TITLE=真实录音` 可见、`TITLE=` 删除后消失；音频包不变 |
| `seek 5000` | exit 0：page=6，offset=48020，time_ms=4073 |
| `chop 2000..4000` | 36752 B，verify OK，ffmpeg 可解码，ffprobe 3.060 s（页精度） |
| `extract` / `split`（单流） | 输出与源逐字节相同 |
| `cat`（真实 Opus + 60 ms fixture） | oracle `--check` OK |

### 2.3 真实录像音轨 → Vorbis stereo 44.1 kHz：**能解码，但不保真、很慢**

从 `dd61772…a84.mp4` 抽音轨，用 libvorbis 编码为 47864 B 的 `real_vorbis_stereo.ogg`
（3.774 s，166400 帧，2ch/44100）：

- `info`/`verify`/`dump`/`tags`/`demux→mux`：全部通过（oracle + packet sha 一致）。
- `to-wav` 16-bit：**166400 帧**（与 ffmpeg 一致），2ch/44100；**耗时约 84–369 s（正常负载 ≈84 s；高负载实测 369 s ≈98× 实时；负载相关）**。
- 对 ffmpeg 解码：**max 1273 LSB、mean 51.67 LSB**（峰值 15980，非静音）。
  `moonvorbis@0.1.4` 与 ffmpeg 是两个独立解码器，中段对齐但瞬态/高频误差明显；
  **不宣称逐样本一致**。此外 24.17 s stereo 真实音轨的 `to-wav` 运行超过 5 分钟后被终止
  （M7 的 2.5 s fixture 可完成；长 Vorbis 的纯 MoonBit 解码性能不适合实际工程）。
- `remux` 对 Vorbis 干净拒绝（exit 1，无输出）；`to-ogg` 只接受 Opus MP4。

### 2.4 真实 Windows 系统声音 WAV（非静音）

| 文件 | 帧 / 声道 / 采样率 / 位深 | 峰值 | 我们的 `info --json` vs Python `wave` |
|---|---|---|---|
| `C:\Windows\Media\chimes.wav` | 54080 / 2 / 44100 / 16-bit | 2005 | 完全一致 |
| `C:\Windows\Media\notify.wav` | 57088 / 2 / 44100 / 16-bit | 2351 | 完全一致 |
| `C:\Windows\Media\Alarm01.wav` | 122868 / 2 / 22050 / 16-bit | 11405 | 完全一致 |

WAV 读/写库本身由 81 条测试 + `wav_oracle.py`（fixtures 16/16、fuzz 6/6、roundtrip 14/14）
覆盖；CLI 对 WAV 只提供 `info`。

### 2.5 真实音轨的 audio-only AAC MP4

从 `dd61772…a84.mp4` 用 ffmpeg 编出 60895 B 的 audio-only AAC MP4：

- `info --json`：container=mp4，`codec=mp4a`，2ch/48000，samples=178，duration≈3819 ms
  （通用 sample entry；不知道 AAC 细节，不声称解码/封装 AAC）。
- `to-ogg`：exit 1，`the track is not Opus (codec=mp4a)`，无输出。

## 3. 真实素材验证中发现并修复的 bug：`chop` 页序号断裂

对 10.67 s 真实 Opus 执行 `chop 2000 4000` 时第一次失败：

```
moonmux: chop: generated output failed verification: ... page 3: sequence gap (expected 2)
```

原因：`chop` 为页精度裁剪，丢弃了 `a` 之前的音频页，但保留的音频页仍沿用原
`p.sequence`（page 3,4,5…），而输出只包含 header 页（seq 0,1）→ 序号不连续。
M7 矩阵的 3 s/Vorbis 用例恰好都从 `audio_start` 开始，未暴露此问题。
修复（`cmd/main/cmd_trim.mbt`）：对保留的音频页按输出位置重排
`sequence = audio_start + (pi - a)`（`audio_start` 为 header 页数），header 页保持
0..audio_start-1。矩阵新增 `chop3s_late`（3 s 文件 2000–4000 ms，丢弃 audio 页 2）
回归用例；真实 10.67 s 文件 `chop 2000..4000` 输出 36752 B、verify OK、ffmpeg 可解码、
ffprobe 3.060 s。矩阵随之从 191/439 增至 **195 调用 / 444 断言**。

## 4. “每个功能都正常工作吗” —— 逐项审计（诚实回答）

**简短回答：对“已明确支持的命令/格式/输入”是，并且都用真实编码音频文件实测过；
但不是对任意音视频，且新代码没有实现旧申报的全部库/工程能力。** 具体如下。

### 4.1 新代码库已实现、已实测的功能（正常）

| 能力 | 证据 | 真实素材？ |
|---|---|---|
| Ogg CRC/页/包/verify/dump/tags/demux/mux（内存） | 143 tests（M9 后；M8 时 138）；oracle 29/29；矩阵 5 长度；M5 13 往返 + 10 负例 | 是的（真实录像音轨 Opus/Vorbis + 旧真实样本） |
| Opus TOC（含 60 ms code-3 M=3） | 5 条 TOC 测试；M7 60 ms 文件；真实 10.67 s 60 ms 流 | 是（真实音轨） |
| WAV 解析/规范写回 | 81 tests + wav_oracle 16/16、6/6、14/14；真实系统 WAV info | 是（Windows Media WAV） |
| Opus-in-MP4 inspect/remux/to-ogg | 5 条 MP4 测试；矩阵 5 长度 + ffmpeg 生成 MP4；真实 10.67 s 音轨 remux→ffprobe→ffmpeg→to-ogg | 是（真实音轨编码） |
| `to-wav` Opus（CELT mono 28–31） | 矩阵 5 长度（60 ms–6 s）；真实 10.67 s 流 512000 帧、max 1 LSB | 是 |
| `to-wav` Vorbis | 矩阵 2 长度；真实 3.77 s 流 166400 帧 | 是，但保真度/性能受限（§2.3） |
| `cat`/`split`/`extract`/`tag`/`seek`/`chop` | 矩阵 D；真实 Opus 文件执行（含 tag 中文、chop 晚起点）；`chop` bug 已修 | 是（真实音轨）+ 合成多流/chained fixture |
| 60 ms 验收特例全链路 | M7 §4；旧 exe 失败复现 | 是（ffmpeg/libopus 真实 60 ms 编码） |
| audio-only AAC MP4 `info` | M8 §2.5 | 是（真实音轨编码） |

### 4.2 **不能**声称正常/已验证的项

1. **真实视频（H.264/H.265 + AAC）容器**：`info` / `to-ogg` 明确 exit 1（`handler=vide`）；
   没有视频轨支持、没有视频解封装、没有 AAC/Vorbis-in-MP4。M8 已实测并记录。
2. **任意合法 Opus 的 `to-wav`**：hybrid / SILK / stereo 会被拒绝（`moonopus` 只支持
   CELT-only mono configs 28–31）。`remux`/`to-ogg` 不受限。M7 用合法 60 ms hybrid、
   1 s stereo 文件实测拒绝。**DTX/空帧（PLC）**同样不支持：`to-wav` 对载荷 ≤1 字节的
   空帧/DTX 包以 exit 1 明确拒绝（`vendor/moonopus/README.md` 明示）；`remux` 只做包结构
   校验（结构合法的零长 DTX 帧可转封装），`to-ogg` 原样拷贝不解码。
3. **Vorbis 的逐样本保真与性能**：见 §2.3；`to-wav` 能产出正确帧数/容器，但样本对
   ffmpeg max 1273 / mean 51.7 LSB（真实音轨）；真实 3.77 s 耗时约 84–369 s（负载相关），长文件超时。
4. **任意音频格式**：只接受 Ogg Opus、Ogg Vorbis（to-wav）、WAV（info）、Opus-in-MP4、
   audio-only MP4（info 通用）；MP3/FLAC/AAC 解码、ALAC 等均不支持。
5. **旧申报中的库/工程能力**（新代码未实现，详见 §4.3）：流式/增量 API、WAV 块保真、
   Vorbis setup gate、to-wav 预算、2 GiB 闸门、CI/覆盖率/benchmark/fuzz 等。
6. **`chop`/`seek` 的采样级精度**：只有页精度；`info` 不认识带视频轨的 MP4。
7. **`verify` 不是 codec 校验器（N2）**：`verify` 只做 Ogg 容器结构校验（CRC/序号/BOS/EOS/
   continuation/未完成包/granule 警告/重同步），不解析 OpusHead/OpusTags、不按 RFC 6716
   校验 Opus 包；`verify` OK 不等于 codec 合法。`to-ogg` 先调 `@ogg.verify_bytes` 做容器校验，
   随后（2026-12-19 修复后）对重建的 OpusHead 与各音频包做 codec 校验；`remux` 逐包做完整
   RFC 6716 结构校验；`to-wav` 由 `ogg/verify` 把关容器层后交解码器。
8. **输入上限是 256 MiB 压缩输入、不是 PCM 预算**：除 `mux` 外 14 条业务子命令先整读输入
   再检查 256×1024×1024=268,435,456 字节上限（超过 exit 2）；`mux` 不套用该上限；`to-wav`
   输出 PCM/中间数组无预算；无 `MOONMUX_MAX_PCM_MB`/2 GiB 流式。
9. **WAV `block_align` 非整除 / `WavFile.frames`（C14）**：继承 hound 的整数商
   `block_align / channels`，不拒绝畸形 `fmt`，`frames` 公开字段不与 data 交叉校验；影响
   限于 `info`/`sample_count()` 报告值，解码按 data 长度进行（见 M6 §5）。

### 4.3 旧申报书 vs 新代码：未移植项（不得说“全部申报项目都完成”）

| 旧申报能力 | 新代码状态 |
|---|---|
| 15 个 CLI 子命令 | ✅ 全部实现并实测（合成矩阵 + 真实音轨） |
| 独立 `manifest/` 模块/API | ❌ 仅 `cmd/main` 内读写 manifest 文本，无独立包 |
| 增量 `PageReader`、按大小攒页、页级补丁、granule 二分 `seek`、坏页重同步预算、链式流链接 API | ❌ 仅内存页解析/包读写；`seek` 为线性页查找 |
| 流式 `WavWriter`、WAV 块保真逐字节往返 | ❌ 整文件规范写回，未知块丢弃；无流式 API |
| Vorbis setup gate v3、内存/CPU 双预算、`MOONMUX_MAX_PCM_MB`、2 GiB 闸门、`extract --force`、旧退出码细节 | ❌ 未实现（例：旧链式 `remux` 为 exit 2，新为 exit 1） |
| 484 tests、覆盖率、CI、benchmark、确定性变异 fuzz | ❌ 新库 143 tests（2026-12-18）+ 独立 oracle + 矩阵 + 真实素材 + 边界/负例 + `verify_all` 回归；未移植这些工程体系（2026-12-19 修复后最终测试数以 M9/日志为准） |
| 包结构 `manifest/`、`examples/`、`.github/` | ❌ 新包为 `ogg`/`codec`/`wav`/`mp4`/`pipeline`/`cli`/`cmd/main` |

**结论：15 个旧业务子命令（另有 `version`/`help`）全部实现，且在真实编码音频（含真实录像音轨、系统声音）上
实测通过；60 ms 验收特例已修复；但新重构不是旧申报书的逐项等价实现，并且不支持
真实视频轨、任意 Opus 模式 to-wav、Vorbis 无损/高性能解码。** 这些限制已写入 README、
docs/SCOPE.md、M7/M8 报告，不能对外称“每个功能对任意输入都正常”。

## 5. 复现

```powershell
Set-Location '<repo>'
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon check --deny-warn --target native
& $moon fmt --check
& $moon test --deny-warn --target native      # 143 tests（M9 后）
& $moon build --deny-warn --target native cmd/main
& 'D:\Miniconda\python.exe' tools\verify_acceptance.py   # 205 次调用 / 479 断言（2026-12-19 修复后；最终以 lead 日志为准）
& 'D:\Miniconda\python.exe' tools\verify_realworld.py     # 84 断言 / 62 次调用（2026-12-19 修复后；需本机真实素材）
```

`tools/verify_realworld.py` 使用的素材路径：`<real-video-dir>\`
（真实 H.264+AAC 录像）与 `C:\Windows\Media\`（系统 WAV）；可用 `--video-dir` /
`--wav-dir` 覆盖。真实样本**不写入仓库**，日志与哈希/统计写入
`verification/logs/realworld-audit.txt`。

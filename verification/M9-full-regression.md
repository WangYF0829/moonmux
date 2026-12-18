# M9 — 全量测试补强与“每次改动后重跑每个功能”的回归门禁

> 日期：2026-12-18（凌晨） · 工具链：moon `0.1.20261207` / moonc `v1.0.0-rc2+ca74ebe6d`
> · 总入口：[`tools/verify_all.py`](../tools/verify_all.py) ·
>   汇总日志：[`verification/logs/full-regression.txt`](logs/full-regression.txt)
> · 本轮提交：见 git log 中 “M9” 提交（在本文件写入后提交）

## 1. 目标与做法

用户要求：“如果还有功能没测试，全量测试这个代码库的功能，确保能完成申报书中写到的
功能；每次改动项目后都要对每个功能重新测试，防止修复 bug 带出新 bug”。

本轮做法分三部分：

1. **补测当前代码库尚未系统覆盖的功能/边界**（不是只重复已有测试）；
2. **把全量回归固化为一条命令** `tools/verify_all.py`：每次改动后重跑
   fmt/check/test/build + 4 个独立 oracle/脚本 + 矩阵 + 边界 + 真实素材，任一失败即红；
3. **逐项核对旧申报书**：能测试的已实现项列证据；**未实现项明确列出，不能用“测试通过”
   代替功能实现**（见 §5）。测试的目标是“已实现功能无回归”；对不存在的功能，测试只能
   证明它不存在/被拒绝。

## 2. 本轮新增的测试（之前没覆盖或覆盖不足）

| 新增 | 内容 | 位置 |
|---|---|---|
| MP4 全前缀截断 | 对 `opus_60ms_ffmpeg.m4a`（2176 B）与自制 60 ms MP4（2116 B）**每一个前缀长度 0..len−1** 调 `inspect` 与 `demux_mp4_opus`：不得 panic；共 4292 个前缀 | `mp4/robust_wbtest.mbt` |
| MP4 全单字节变异 | 对 2176 B 的 ffmpeg MP4 **每个字节**做 `^0xFF` 变异，调 `inspect`/`demux_mp4_opus`：不得 panic；结构字节被拒绝、`mdat` 负载字节允许被接受；共 2176 个变异 | `mp4/robust_wbtest.mbt` |
| MP4 严格结构 | `ftyp` 只有头/缺 `moov`/缺 `mvhd`/空/垃圾输入必须拒绝；合法 MP4 仍可读 | `mp4/robust_wbtest.mbt`、`mp4/read.mbt` |
| 15 命令 help/usage | `--help`/`-h`/`help <cmd>` 对 15 条命令全部有效；新命令拒绝 `--json`/未知选项；`--help` 可在位置参数后 | `cli/cli_help_wbtest.mbt` |
| 边界/负例脚本 | 见 §3；**304 次 CLI 调用 / 444 条断言** | `tools/verify_edgecases.py` |
| 全量回归入口 | 10 个阶段，逐阶段不跳过；耗时随 Vorbis 解码/负载波动（约 6–30 分钟或更久；实测 377–1729 s） | `tools/verify_all.py` |

测试总数从 138 → **143**（+3 MP4 robustness、+2 CLI help）。`moon fmt --check`、
`moon check --deny-warn --target native`、`moon test --deny-warn --target native` 均通过。

## 3. `tools/verify_edgecases.py` 覆盖的内容（PASS：304 命令 / 444 断言）

1. **所有 15 命令的 help/usage**：`--version`/`version`/`help`；15 命令 ×
   (`--help`、`-h`、`help <cmd>`); 18 组错误用法（未知命令/选项、缺参、多余参数、
   `--json` 不支持、倒置区间、非数字等）→ exit 2。
2. **全部 16 个 `testdata/wav/*.wav`**：`info --json` 的 frames/channels/rate/bits/
   format/container_bits/channel_mask/size 与独立 `wav_oracle.py --dump` 逐项对比。
   - 说明：`pcmwaveformat-24bit-4byte-48kHz-stereo.wav` 的 `container_bits` 在本项目/
     旧 `info` 中是存储宽度 **32**（24-in-4），oracle 的 `container_bits` 字段在
     24-in-4 下是 24；测试改为对照 `bytes_per_sample*8`（=32），与旧 `info`
     “位深 24 位（容器 32 位）”一致——不是产品 bug，是 oracle 字段语义差异。
3. **`tag` 保序与边界**：新增键追加；替换已有键（大小写不敏感、`ENCODER`/`encoder`）
   保持在**原位置**；值含 `=`；同一命令重复键只保留最后值；删除键/删除不存在的键；
   无改动时输出与输入逐字节相同；Opus 与 Vorbis 都测；音频包不变；多流/WAV/非法
   edit/空 key 拒绝且无输出。
4. **`cat`/`split`/`extract`**：`cat` 多流、链式单输入（页透传字节一致）、多流+链式
   组合（4 流）；`split` 多流（1 个字节一致 part）、已存在目录 exit 2、缺输入 exit 2；
   `extract` 链式两段、越界 index exit 1、非 Ogg exit 1。
5. **`seek`/`chop` 边界**：seek 0/末尾/超过末尾/段 1/2/3/0/非 Ogg/缺失文件；
   chop 60 ms 全范围与尾页（解码仍 2880 帧）、500 ms 全范围与单页（≈0.5 s）、
   3 s 晚起点（2000–4000 → 1.986 s）、Vorbis 全范围（2.5 s）、越界/多流/链式/
   非 Ogg/缺失/非法数字全部拒绝且无输出。
6. **8 类坏输入 × 14 条命令 = 112 次 fail-closed**：
   空文件、随机文本、Ogg 截半（50 B / 50%）、Ogg 坏首字节（CRC/捕获）、WAV 截断、
   缺 `ftyp` 的 MP4、坏 `ftyp` 的 MP4；
   - `verify`：**8/8 exit 1**（严格校验）；
   - 写/变换命令（`to-wav`、`remux`、`to-ogg`、`split`、`extract`、`tag`、`chop`、
     `demux`、`cat`）：全部 exit 1/2 且**无输出/无半成品**；
   - 只读 `info`/`dump`/`seek`/`tags`：不崩溃、退出码仅 0/1/2。Ogg 截断/坏首页时
     与旧工具一致可读合法前缀（旧 `info`/`dump` 对截断 Ogg 也 exit 0 并打印提醒），
     严格失败由 `verify` 给出；`dump` 的字节级重同步由 `verify` 告警覆盖。
7. **`mux`/`demux` 边界**：`mux` 缺目录、缺 manifest、坏 manifest → exit 1/2 无输出；
   `demux` 已存在目录 → exit 2。

## 4. 本轮发现并修复的 bug（以及之前一轮的 chop）

| # | 问题 | 发现方式 | 修复 | 回归 |
|---|---|---|---|---|
| 1 | `chop` 丢弃 `a` 之前音频页后仍沿用原页序号 → `verify` 报 sequence gap | M8 真实 10.67 s Opus `chop 2000..4000` | 输出音频页序号重排为连续（`audio_start + (pi-a)`）；M8 修复（历史已整理） | M7 新增 `chop3s_late`；M8 真实素材；M9 边界 |
| 2 | `tag` 替换已有 comment 时把它移到了末尾，不符合申报书“保序改写” | 重新审查 tag 语义 | `cmd_edit.mbt`：替换在**原位置**进行、重复键只保留一个、删除删全部、新键追加 | M9 tag 保序用例（Opus/Vorbis、大小写、含 `=`） |
| 3 | `inspect` 对只有 `ftyp`/缺 `moov`/缺 `mvhd` 的文件仍返回 Ok（0 轨、duration 0）——不够 fail-closed | 新增 MP4 严格结构测试 | `parse_mp4` 要求 ftyp major brand、moov、mvhd 且 timescale>0；`parse_mvhd` v1 拒绝负时长 | M9 robust_wbtest；原有 MP4 5 条仍过 |
| 4 | 单字节变异把 mvhd v0 duration 高字节置 1 或 v1 伪版本产生**负时长**仍被接受 | 全字节变异测试（2176 个变异） | v0 duration 按无符号 32 位加宽到 Int64；v1 负值拒绝 | M9 robust_wbtest 全字节变异 |
| 5 | （非产品 bug）WAV oracle `container_bits` 在 24-in-4 下与旧/新 info 语义不同 | 16 个 WAV fixture 对账 | 测试改对照 `bytes_per_sample*8` = 32，与旧 info 一致 | M9 WAV 矩阵 |

## 5. 逐项核对申报书：**不能靠测试弥补未实现的功能**

旧 `moonmux_backup/项目申报书.md` 的“已实现功能”与“加固”列了远超 15 条 CLI 的库能力。
本轮逐项核对后：

### 5.1 已实现、并且现在有全量测试覆盖（可声称正常）

| 申报项 | 当前状态 / 证据 |
|---|---|
| Ogg 页/段/包解析与序列化、CRC、多逻辑流/链式解析、`verify`/`dump`/`tags` | 26 tests + 29 fixtures 差分 + M7 矩阵 + M9 边界 |
| `PacketReader`/`PacketWriter`（内存）、跨页包 | 26 tests + M5 13 往返 + M7 矩阵 |
| OpusHead、Vorbis ID、OpusTags/VorbisComment 读写 | 12 codec tests + M7/M9 tag 保序用例 |
| Opus TOC（含 60 ms code-3 M=3） | 5 条 TOC 测试 + 60 ms 验收 + 6 s/3 s/500 ms + 真实 10.67 s |
| WAV PCM 8/16/24/32、float 32/64、Extensible、24-in-4、规范写回 | 81 tests + wav oracle（16/16、fuzz 6/6、roundtrip 14/14）+ M9 16 fixture CLI info |
| Opus-in-MP4 inspect/remux/to-ogg（单音轨） | 8 MP4 tests（含全前缀/全字节/严格结构）+ 5 长度矩阵 + 真实音轨 + ffprobe/ffmpeg |
| `to-wav` Opus（CELT mono 28–31） | 4 pipeline tests + 5 长度矩阵 + 真实音轨（max 1 LSB） |
| `to-wav` Vorbis（保真度/性能受限） | 4 pipeline tests + 2 长度矩阵 + 真实音轨（帧数一致；样本差异见 M8） |
| 15 条 CLI 命令（`info demux mux cat split extract dump tags tag seek verify to-wav chop remux to-ogg`） | M7 矩阵（195/444）+ M8 真实素材（73/60）+ M9 边界（304/444） |
| 60 ms 验收特例全链路 | M7 §4、旧 exe 失败复现、新 exe 全通过 |
| 失败关闭/无 unsafe（新代码） | 4 类坏输入 × 14 命令 + 全前缀/全字节 MP4；`unsafe_*` 只在 vendored 上游 moonopus/moonvorbis 中，新代码未使用 |

### 5.2 申报书里**仍未实现**的库/工程能力（无法用测试声称完成）

- 独立 `manifest/` 公共模块/API（新库只在 `cmd/main` 内读写 manifest 文本）；
- 增量/流式 `ogg.PageReader`、按大小攒页策略、页级补丁、granule 二分 `seek`、
  坏页重同步预算、链式流链接 API；
- 流式 `WavWriter`、WAV 块保真逐字节往返（新 `wav/` 是规范写回，未知块丢弃）；
- Vorbis setup gate v3、`to-wav` 内存/CPU 双预算、`MOONMUX_MAX_PCM_MB`、2 GiB 闸门、
  `extract --force` 幂等覆盖语义、旧版退出码/消息细节（例：链式 `remux` 旧 exit 2，
  新 exit 1）；
- 旧版 484 tests、覆盖率、CI、benchmark、确定性变异 fuzz、安装检查/可复现包；
- 真实**视频轨**（H.264/AAC）支持；解码 Opus 的 SILK/hybrid/stereo 模式；
  Vorbis 逐样本保真与高性能解码；
- 新库包结构是 `ogg`/`codec`/`wav`/`mp4`/`pipeline`/`cli`/`cmd/main`，没有
  `manifest/`、`examples/`、`.github/`。

**结论：已实现的功能现在经过全量、可重复的测试（143 tests + 4 个脚本/矩阵共 195+304+
73 条断言级别）；但申报书中的上述库级/工程级功能尚未实现，不能声称“整份申报书已完成”。
若目标是“完成整份申报书”，下一步应按 §5.2 逐项实现并各自补测试；本轮不把未实现项伪装成
“已测试通过”。**

## 6. 全量回归门禁（每次改动后必跑）

`tools/verify_all.py` 的 10 个阶段（当前实测 **PASS**；耗时主要受纯 MoonBit Vorbis
解码与本机负载影响，实测约 6–30 分钟或更久（377–1729 s）；脚本对单命令的超时已放宽到 600 s，避免负载高时
把慢解码误判为失败）：

| 阶段 | 结果（本轮） |
|---|---|
| `moon fmt --check` | PASS |
| `moon check --deny-warn --target native` | PASS |
| `moon test --deny-warn --target native` | **143/143** PASS |
| `moon build --deny-warn --target native cmd/main` | PASS |
| `wav_oracle.py --check` | PASS |
| `verify_ogg_cli.py`（29 fixtures） | PASS 29/29 |
| `verify_demux_mux.py`（13 往返 + 9 负例） | PASS |
| `verify_acceptance.py`（195 命令 / 444 断言） | PASS |
| `verify_edgecases.py`（304 命令 / 444 断言） | PASS |
| `verify_realworld.py`（73 断言 / 60 命令，需真实素材） | PASS（90 s） |

- 汇总日志：`verification/logs/full-regression.txt`；
  静态日志：`verify-all-moon-{fmt,check,test,build}.txt`、`verify-all-wav-oracle.txt`、
  `verify-all-ogg-cli.txt`、`verify-all-demux-mux.txt`；
  脚本自身日志：`acceptance-matrix.txt`、`edgecases.txt`、`realworld-audit.txt`
  （均被本轮重跑覆盖为最新）。
- **规则**（已写入 `AGENTS.md` 第 8 条）：改代码/脚本/fixture/依赖/文档后必须运行
  `python tools/verify_all.py`（无真实素材时 `--skip-realworld`），全部 PASS 才可保留/
  提交；不得只跑单测或“只跑受影响测试”。`verify_all` 每次都重跑全部阶段，不做增量跳过。
- 本轮的 `verify_all` 末尾还打印了 `RESULT: PASS — 每个阶段均通过`。

## 7. 复现

```powershell
Set-Location '<repo>'
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon fmt --check
& $moon check --deny-warn --target native
& $moon test --deny-warn --target native          # 143 tests
& $moon build --deny-warn --target native cmd/main
& 'D:\Miniconda\python.exe' tools\verify_edgecases.py   # 304 命令 / 444 断言
& 'D:\Miniconda\python.exe' tools\verify_all.py          # 10 阶段全量回归
# 本机没有真实录像/Windows Media 时：
& 'D:\Miniconda\python.exe' tools\verify_all.py --skip-realworld
```

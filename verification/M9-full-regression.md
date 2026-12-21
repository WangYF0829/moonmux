# M9 — 全量测试补强与“每次改动后重跑每个功能”的回归门禁

> 日期：2026-12-18（凌晨） · 工具链：moon `0.1.20261207` / moonc `v1.0.0-rc2+ca74ebe6d`
> · 总入口：[`tools/verify_all.py`](../tools/verify_all.py) ·
>   汇总日志：[`verification/logs/full-regression.txt`](logs/full-regression.txt)
> · 本轮提交：见 git log 中 “M9” 提交（在本文件写入后提交）
> · **2026-12-19 更新**：按《moonmux 功能实现情况审查报告》修复 A/B/C/V 类问题后，本文件
>   的计数、阶段构成与“本轮发现并修复的 bug”属于 2026-12-18 的历史记录；修复后的最终
>   实测结果见 §8（**183 tests、13 项全量回归 PASS**；断言/调用计数与日志见 §8 与
>   `verification/logs/`）。

## 1. 目标与做法

用户要求：“如果还有功能没测试，全量测试这个代码库的功能，确保能完成申报书中写到的
功能；每次改动项目后都要对每个功能重新测试，防止修复 bug 带出新 bug”。

本轮做法分三部分：

1. **补测当前代码库尚未系统覆盖的功能/边界**（不是只重复已有测试）；
2. **把全量回归固化为一条命令** `tools/verify_all.py`：每次改动后重跑
   fmt/check/test/build + build 后 9 项（WAV oracle、Ogg oracle 自检、`make_fixtures --check`、
   `ogg_ffmpeg_check --no-write`、`verify_ogg_cli`、`verify_demux_mux`、`verify_acceptance`、
   `verify_edgecases`、`verify_realworld`），任一失败即红。
   **（2026-12-18 时为 10 个阶段：4 个构建/检查 + 5 个脚本 + realworld；2026-12-19 按审查 V2
   把 Ogg oracle 自检、生成器一致性、ffmpeg 外部对账纳入，增至 13 项。）**
3. **逐项核对旧申报书**：能测试的已实现项列证据；**未实现项明确列出，不能用“测试通过”
   代替功能实现**（见 §5）。测试的目标是“已实现功能无回归”；对不存在的功能，测试只能
   证明它不存在/被拒绝。

## 2. 本轮新增的测试（之前没覆盖或覆盖不足）

| 新增 | 内容 | 位置 |
|---|---|---|
| MP4 全前缀截断 | 对 `opus_60ms_ffmpeg.m4a`（2176 B）与自制 60 ms MP4（2116 B）**每一个前缀长度 0..len−1** 调 `inspect` 与 `demux_mp4_opus`：不得 panic；共 4292 个前缀 | `mp4/robust_wbtest.mbt` |
| MP4 全单字节变异 | 对 2176 B 的 ffmpeg MP4 **每个字节**做 `^0xFF` 变异，调 `inspect`/`demux_mp4_opus`：不得 panic（允许 `Ok` 或 `Err`，不是全部拒绝）；`mdat` 负载字节允许被接受；共 2176 个变异 | `mp4/robust_wbtest.mbt` |
| MP4 严格结构 | `ftyp` 只有头/缺 `moov`/缺 `mvhd`/空/垃圾输入必须拒绝；合法 MP4 仍可读 | `mp4/robust_wbtest.mbt`、`mp4/read.mbt` |
| 15 命令 help/usage | `--help`/`-h`/`help <cmd>` 对 15 条命令全部有效；新命令拒绝 `--json`/未知选项；`--help` 可在位置参数后 | `cli/cli_help_wbtest.mbt` |
| 边界/负例脚本 | 见 §3；**304 次 CLI 调用 / 444 条断言**（2026-12-18 基线；2026-12-19 修复后 304 调用 / 628 断言，见 §8） | `tools/verify_edgecases.py` |
| 全量回归入口 | 2026-12-18：10 个阶段 = fmt/check/test/build（4 个）+ build 后 5 个脚本（WAV oracle、Ogg 29 fixture 差分、demux/mux、acceptance 矩阵、edgecases 边界）+ realworld 真实素材（1 个）；2026-12-19 修复后改为 **13 项**（+ Ogg oracle 自检 18 项、`make_fixtures --check`、`ogg_ffmpeg_check --no-write`），`--skip-realworld` 或素材不足时 12 执行 + 1 SKIP；耗时随 Vorbis 解码/负载波动（约 6–30 分钟或更久；2026-12-18 实测 377–1729 s） | `tools/verify_all.py` |

测试总数从 138 → **143**（+3 MP4 robustness、+2 CLI help）。`moon fmt --check`、
`moon check --deny-warn --target native`、`moon test --deny-warn --target native` 均通过。

## 3. `tools/verify_edgecases.py` 覆盖的内容（2026-12-18 基线 PASS：304 次调用 / 444 断言）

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
6. **8 类坏输入 × 14 条命令 = 112 次 fail-closed**（2026-12-19 起坏输入断言收紧）：
   空文件、随机文本、Ogg 截半（50 B / 50%）、Ogg 坏首字节（CRC/捕获）、WAV 截断、
   缺 `ftyp` 的 MP4、坏 `ftyp` 的 MP4；
   - `verify`：**8/8 exit 1**（严格校验）；
   - 写/变换命令（`to-wav`、`remux`、`to-ogg`、`split`、`extract`、`tag`、`chop`、
     `demux`、`cat`）：全部 exit 1/2 且**无输出/无半成品**；
   - 只读 `info`/`dump`/`seek`/`tags`：不崩溃、退出码仅 0/1/2（仅 rc==0 时要求 stdout 非空，
     V7 修正）。Ogg 截断/坏首页时与旧工具一致可读合法前缀（旧 `info`/`dump` 对截断 Ogg 也
     exit 0 并打印提醒），严格失败由 `verify` 给出；2026-12-19 起 `dump` 对结构 error/packet
     组装失败改为 exit 1（B8），`seek` 对坏 Opus/Vorbis 头 exit 1（B11）。
7. **`mux`/`demux` 边界**：`mux` 缺目录、缺 manifest、坏 manifest → exit 1/2 无输出；
   `demux` 已存在目录 → exit 2。
8. **2026-12-19 新增定向用例**：输出与输入同文件/别名/硬链接/in-place（exit 2）；`demux`/
   `mux`/`split` 已存在目标不覆盖；其余写命令覆盖但原子替换；manifest 保留名/尾点/非法字符；
   UNC/`\\?\`/长路径；`dump` 失败 exit 1 与 `--json` 错误对象；`seek` 坏头/多流时基；`help`
   未知主题 exit 2；`verify` `late_bos` 等（脚本计数 304 调用/628 断言，见 §8/最终日志）。

## 4. 本轮发现并修复的 bug（以及之前一轮的 chop）

| # | 问题 | 发现方式 | 修复 | 回归 |
|---|---|---|---|---|
| 1 | `chop` 丢弃 `a` 之前音频页后仍沿用原页序号 → `verify` 报 sequence gap | M8 真实 10.67 s Opus `chop 2000..4000` | 输出音频页序号重排为连续（`audio_start + (pi-a)`）；M8 修复（历史已整理） | M7 新增 `chop3s_late`；M8 真实素材；M9 边界 |
| 2 | `tag` 替换已有 comment 时把它移到了末尾，不符合申报书“保序改写” | 重新审查 tag 语义 | `cmd_edit.mbt`：替换在**原位置**进行、重复键只保留一个、删除删全部、新键追加 | M9 tag 保序用例（Opus/Vorbis、大小写、含 `=`） |
| 3 | `inspect` 对只有 `ftyp`/缺 `moov`/缺 `mvhd` 的文件仍返回 Ok（0 轨、duration 0）——不够 fail-closed | 新增 MP4 严格结构测试 | `parse_mp4` 要求 ftyp major brand、moov、mvhd 且 timescale>0；`parse_mvhd` v1 拒绝负时长 | M9 robust_wbtest；原有 MP4 5 条仍过 |
| 4 | 单字节变异把 mvhd v0 duration 高字节置 1 或 v1 伪版本产生**负时长**仍被接受 | 全字节变异测试（2176 个变异） | v0 duration 按无符号 32 位加宽到 Int64；v1 负值拒绝 | M9 robust_wbtest 全字节变异 |
| 5 | （非产品 bug）WAV oracle `container_bits` 在 24-in-4 下与旧/新 info 语义不同 | 16 个 WAV fixture 对账 | 测试改对照 `bytes_per_sample*8` = 32，与旧 info 一致 | M9 WAV 矩阵 |

## 5. 逐项核对申报书：**不能靠测试弥补未实现的功能**

旧 `moonmux_backup/项目申报书.md` 的“已实现功能”与“加固”列了远超 15 个业务子命令的库能力。
本轮逐项核对后：

### 5.1 已实现、并且现在有全量测试覆盖（可声称正常）

| 申报项 | 当前状态 / 证据 |
|---|---|
| Ogg 页/段/包解析与序列化、CRC、多逻辑流/链式解析、`verify`/`dump`/`tags` | 26 tests + 29 fixtures 差分 + M7 矩阵 + M9 边界 |
| `PacketReader`/`PacketWriter`（内存）、跨页包 | 26 tests + M5 13 往返 + M7 矩阵 |
| OpusHead、Vorbis ID、OpusTags/VorbisComment 读写 | 12 codec tests + M7/M9 tag 保序用例 |
| Opus TOC（含 60 ms code-3 M=3） | 5 条 TOC 测试 + 60 ms 验收 + 6 s/3 s/500 ms + 真实 10.67 s |
| WAV PCM 8/16/24/32、float 32/64、Extensible、24-in-4、规范写回 | 81 tests + wav oracle（16/16、fuzz 6/6、roundtrip 14/14）+ M9 16 fixture CLI info |
| Opus-in-MP4 inspect/remux/to-ogg（单音轨） | 7 MP4 tests（mp4 4 条 + robust 3 条：全前缀/全字节/严格结构；审查 C6 已由“8”修正为“7”）+ 5 长度矩阵 + 真实音轨 + ffprobe/ffmpeg；2026-12-19 修复另增测试见 §8/最终日志 |
| `to-wav` Opus（CELT mono 28–31） | 4 pipeline tests + 5 长度矩阵 + 真实音轨（max 1 LSB） |
| `to-wav` Vorbis（保真度/性能受限） | 4 pipeline tests + 2 长度矩阵 + 真实音轨（帧数一致；样本差异见 M8） |
| 15 个业务子命令（`info demux mux cat split extract dump tags tag seek verify to-wav chop remux to-ogg`；另有 `version`/`help`） | M7 矩阵（195 调用/444 断言）+ M8 真实素材（73 断言/60 调用）+ M9 边界（304 调用/444 断言） |
| 60 ms 验收特例全链路 | M7 §4、旧 exe 失败复现、新 exe 全通过 |
| 失败关闭/无 unsafe（新代码） | **8 类**坏输入 × 14 命令 + 全前缀/全字节 MP4；`unsafe_*` 只在 vendored 上游 moonopus/moonvorbis 中，新代码未使用 |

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
  Vorbis 逐样本保真与高性能解码；Opus DTX/空帧（PLC）解码（vendored `moonopus@0.2.2`
  明示不支持，`to-wav` 明确拒绝）；
- 新库包结构是 `ogg`/`codec`/`wav`/`mp4`/`pipeline`/`cli`/`cmd/main`，没有
  `manifest/`、`examples/`、`.github/`。

**结论：已实现的功能现在经过全量、可重复的测试（2026-12-18 基线：143 tests + 5 个 build 后
脚本，矩阵 195 次调用/444 断言、边界 304 次调用/444 断言、真实素材 73 断言/60 调用；2026-12-19
修复后：5 个 `verify_*.py` + Ogg oracle 自检/生成器一致性/ffmpeg 对账，矩阵 205 调用/479 断言、
边界 304 调用/628 断言、真实素材 62 调用/84 断言、`verify_ogg_cli` 46 调用/5383 断言、
`verify_demux_mux` 115 调用/1456 断言；`moon test` 183 tests 全过（ogg 31、codec 20、wav 84、
mp4 18、pipeline 9、cli 16、cmd/main 5））；但申报书中的上述库级/
工程级功能尚未实现，不能声称“整份申报书已完成”。
若目标是“完成整份申报书”，下一步应按 §5.2 逐项实现并各自补测试；本轮不把未实现项伪装成
“已测试通过”。**

## 6. 全量回归门禁（每次改动后必跑）

`tools/verify_all.py` 的 **13 项**（2026-12-18 的 10 阶段实测 PASS、397.4 s；2026-12-19 修复后
改为 13 项；**v0.10.2 最终实测 2026-12-21 20:11:32–20:31:54：13/13 PASS、总耗时 1154.2 s**
（v0.10.1 一次 1029.6 s、修复版一次高负载 1792.4 s）；耗时主要受纯 MoonBit Vorbis 解码与
本机负载影响，约 10–30 分钟；脚本已放宽单命令超时）：

| # | 阶段 / 项 | 结果 |
|---|---|---|
| 1 | `moon fmt --check` | 2026-12-18 PASS |
| 2 | `moon check --deny-warn --target native` | 2026-12-18 PASS |
| 3 | `moon test --deny-warn --target native` | 2026-12-18 基线 **143/143**；2026-12-19 修复后 **183/183**（见 §8） |
| 4 | `moon build --deny-warn --target native cmd/main` | 2026-12-18 PASS |
| 5 | `wav_oracle.py --check` | PASS（fixtures 16/16、fuzz 6/6 为 Python oracle 侧、roundtrip 14/14） |
| 6 | `ogg_oracle.py --selftest` | **18 passed / 0 failed**（2026-12-19 起由 `verify_all` 校验 `>=18 passed` 且 0 failed） |
| 7 | `make_fixtures.py --check` | PASS（fixtures/expected/README 生成器一致性） |
| 8 | `ogg_ffmpeg_check.py --no-write` | 可选：ffmpeg/ffprobe 可用时 PASS；不可用 exit 3 → 记为 SKIP，不伪报 PASS |
| 9 | `verify_ogg_cli.py`（29 fixtures） | **46 命令 / 5383 断言**；具体 `error_codes`/`warning_codes`、>64 B `sha256`、内嵌 `late_bos` 负例 |
| 10 | `verify_demux_mux.py`（13 往返 + 10 负例） | **115 命令 / 1456 断言**（含独立 oracle packet SHA-256 对账） |
| 11 | `verify_acceptance.py` | **205 命令 / 479 断言**（原 195/444） |
| 12 | `verify_edgecases.py` | **304 命令 / 628 断言**（原 304/444） |
| 13 | `verify_realworld.py`（需真实素材：≥2 mp4 且 ≥1 系统 WAV） | **62 命令 / 84 断言**（原 60/73）；素材不足/`--skip-realworld` 时记为 SKIP |

- 汇总日志：`verification/logs/full-regression.txt`；
  静态日志：`verify-all-moon-{fmt,check,test,build}.txt`、`verify-all-wav-oracle.txt`、
  `verify-all-ogg-oracle-selftest.txt`、`verify-all-ogg-fixtures-check.txt`、
  `verify-all-ogg-ffmpeg-check.txt`、`verify-all-ogg-cli.txt`、`verify-all-demux-mux.txt`；
  脚本自身日志：`acceptance-matrix.txt`、`edgecases.txt`、`realworld-audit.txt`
  （均被本轮重跑覆盖为最新）。
- **V9 动态计数**：`verify_demux_mux`/`verify_acceptance`/`verify_edgecases`/`verify_realworld`/
  `verify_ogg_cli` 输出 `COUNTS: commands=… assertions=…` 并自校验；`verify_all` 再按
  `EXPECTED_COUNTS` 精确比对（缺失/不等 → 阶段 FAIL）。阶段名不再硬编码旧计数。
- **规则**（已写入 `AGENTS.md` 第 8 条）：改代码/脚本/fixture/依赖/文档后必须运行
  `python tools/verify_all.py`（无真实素材时 `--skip-realworld`），全部 PASS 才可保留/
  提交；不得只跑单测或“只跑受影响测试”。`verify_all` 每次重跑全部阶段，不做增量跳过。
- **V3/N5 跳过语义**：`--skip-realworld` 或素材不足（至少 2 个真实 mp4 且至少 1 个系统 WAV）
  时，真实素材阶段记为 SKIP：13 项中 **12 个执行阶段通过 + 1 个跳过**，尾行为
  `RESULT: PASS (realworld skipped) — 12 个执行阶段通过；跳过: verify_realworld（跳过阶段未验证，
  不能计入通过；改动后必须重跑本脚本）`，**不再打印“每个阶段均通过”**。ffmpeg 不可用时
  `ogg_ffmpeg_check` 同样 SKIP、不伪报 PASS。`verify_realworld.py` 单跑缺素材时打印
  `SKIP: realworld materials unavailable (...)` + `RESULT: SKIP`、exit 2。
- 2026-12-18 那轮的 `verify_all` 末尾打印 `RESULT: PASS — 每个阶段均通过`；2026-12-19 起按
  V3 改写。

## 7. 复现

```powershell
Set-Location '<repo>'
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon fmt --check
& $moon check --deny-warn --target native
& $moon test --deny-warn --target native          # 2026-12-19 修复后 183 tests
& $moon build --deny-warn --target native cmd/main
& 'D:\Miniconda\python.exe' tools\verify_edgecases.py   # 304 调用 / 628 断言
& 'D:\Miniconda\python.exe' tools\verify_all.py          # 13 项全量回归
# 本机没有真实录像/Windows Media 时（12 执行 + 1 SKIP）：
& 'D:\Miniconda\python.exe' tools\verify_all.py --skip-realworld
```

## 8. 2026-12-19 审查修复记录（实测结果）

依据《moonmux 功能实现情况审查报告》（A/B/C/V 类）的修复已合入工作树；v0.10.1 完成
vendored 解码器子包化；v0.10.2 完成随包许可证合规修复。**v0.10.2 最终实测
（2026-12-21 20:11:32–20:31:54）：`moon fmt --check`/`moon check --deny-warn`/
`moon test`（183/183，498.8 s）/`moon build` 全部 PASS；`verify_all.py` 13/13 PASS、
1154.2 s**（acceptance 205/479 524.8 s；edgecases 304/628 6.1 s；realworld 62/84
90.4 s；ogg_cli 46/5383、demux_mux 115/1456、WAV oracle 16/16、fuzz 6/6、roundtrip 14/14、
Ogg oracle 自检 18/18；日志均为最终重跑产物；v0.10.1 一次 1029.6 s、此前高负载一次
1792.4 s）。以下为修复项与对应验证位置：

| 审查项 | 修复摘要 | 主要位置 / 测试 |
|---|---|---|
| A1/B10/N1 | MP4 长度/偏移/样本表改 Int64 先检后算；拒绝多 `stsd` entry、`description_index≠1`、乱序/越界 `stsc`、`stco`/`co64` 并存、重复关键 box、FullBox version/flags；32 B 顶层溢出、entries 回绕、`pos+size` 回绕等负例 | `mp4/box.mbt`、`mp4/read.mbt`、`mp4/negative_wbtest.mbt`（11 条）、`mp4/robust_wbtest.mbt`（3 条）、`mp4/mp4_wbtest.mbt`（4 条） |
| A2/B3/B4/B5 | `moonvorbis@0.1.4` vendored 到 `vendor/moonvorbis/`（BitReader 有界/overrun、setup/comment/mapping/codebook 校验、`trim_to_granule` 返回 Result）；pipeline 空 Vorbis 包/短 setup/音频区 header 位预检；应用 `output_gain`；Opus granule 全程 Int64；Vorbis granule：实际为合法的编码器尾部 padding 留 ≤8192 帧并裁到实解长度（与 ffmpeg 一致，真实 ffmpeg 文件 granule 167315/解码 166400），超过界限仍报错；≤8192 帧的删包缺口与合法 padding 不可区分（残留限制，B5 部分修复） | `vendor/moonvorbis/*`、`vendor/moonopus/opus_decode.mbt`、`pipeline/to_wav.mbt`、`pipeline/decoder_boundaries_wbtest.mbt`（5 条）、`pipeline/to_wav_wbtest.mbt`（4 条）、`pipeline/moon.pkg`、`moon.work` |
| A3/A4/B1/B2 | `codec.opus_packet_samples`（签名不变）改为完整 RFC 6716 结构校验；`remux` 逐包调用；`to-ogg` 重建 OpusHead 后再校验并逐样本校验 Opus 包；dOps/OpusHead 声道映射语义（family0 1/2ch、family1 ≤8ch、S+C≤255 等）；`OpusTags` 尾随字节接受/保留（`CommentList.trailing`，`tag` 保留、`remux` 不保留） | `codec/opus_toc.mbt`、`codec/opus.mbt`、`codec/comment.mbt`、`mp4/read.mbt`、`mp4/write.mbt`、`vendor/moonopus/opus_head.mbt`、`cmd/main/cmd_edit.mbt`、`codec/codec_wbtest.mbt`（7）、`codec/opus_toc_wbtest.mbt`（7）、`codec/opus_validation_wbtest.mbt`（6） |
| B6/B7/B8/B9/B11/B13 | CLI 非负整数改 Int64 溢出检查；输出策略（`demux`/`mux`/`split` 不覆盖 + staging 原子 rename，其余写命令原子替换、拒绝 output==input、禁止 in-place）；`dump` 失败 exit 1 + `--json` 错误对象 + >64 B `sha256`；manifest 保留名/尾点/控制字符拒绝；UNC/`\\?\`/长路径（≥240 字符自动扩展）；`seek` 按流时基、坏头 exit 1；`verify` 物理 BOS 排序 `late_bos` + findings `code`（oracle 同步） | `cmd/main/output.mbt`（新）、`cmd/main/{util,cmd_demux_mux,cmd_dump,cmd_edit,cmd_trim,cmd_verify}.mbt`、`ogg/verify.mbt`、`tools/oracle/ogg_oracle.py`、`tools/verify_ogg_cli.py`（46/5383）、`tools/verify_demux_mux.py`（115/1456）、`tools/verify_edgecases.py`（304/628）；新增 `cmd/main`、`ogg`、`cli` 测试（条数见 lead 日志） |
| C7/C8/C9/C10 | `help` 未知主题/多余参数 exit 2；`encode_page` `header_type` 完整 0..255 校验；`PacketWriter` ended 状态 + `write_packet_checked`/`error`/`has_error`/`is_ended`/`to_bytes_checked`；`crc32_page_range_checked` + 旧 API 非法范围显式 abort | `cli/cli.mbt`、`ogg/page.mbt`、`ogg/writing.mbt`、`ogg/crc.mbt`、`ogg/verify.mbt`、`cmd/main/cmd_demux_mux.mbt`；`cli`/`ogg` 测试扩充（条数见 lead 日志） |
| C11/C14 | WAV 注释/`describe` 对齐（24-in-4 第 4 字节原样保留；`UnsupportedPcmBits` 范围）；`read_fmt_chunk` 拒绝 `block_align % channels != 0`（`BlockAlignNotMultipleOfChannels`），新增 `WavFile::checked_frames()`、`sample_count()` 从 `data` 推导 | `wav/wav.mbt`、`wav/error.mbt`、`wav/write.mbt`、`wav` 新增测试（条数以 lead 日志为准） |
| C16 | codec 白盒 fixture 改读仓库内 `testdata/ogg/opus_sample.opus`、`vorbis_sample.ogg`，不再依赖 `../moonmux_backup` | `codec/codec_wbtest.mbt` |
| N2 | `verify` 仍只做 Ogg 容器校验（不解析 codec）；`to-ogg`/`remux` 路径增加 codec 语义校验；文档同步边界 | `ogg/verify.mbt`、`mp4/read.mbt`、`mp4/write.mbt`、README/SCOPE/PORTING/申报书 |
| N8 | 文档提醒 `_build/native/debug/build/` 旧 exe 陷阱与唯一有效产物路径 | README、申报书、本文件 |
| V1–V10/N5 | 验证脚本补强：具体错误码/警告码比较、>64 B sha256、oracle 自检/生成器/ffmpeg 对账纳入全量、`--skip-realworld` 文案与判定统一、真实 Vorbis PCM 阈值/header 断言、坏输入断言收紧、动态 `COUNTS:` 校验、MP4 解码帧数/PCM 对账、WAV fuzz 口径注明 Python 侧、realworld 素材判定与 `--video-dir`/`--wav-dir` | `tools/verify_{all,ogg_cli,demux_mux,acceptance,edgecases,realworld}.py`、`tools/oracle/ogg_oracle.py`（自检 18 项） |

**最终计数（2026-12-19 审查修复后；由脚本自校验并由 verify_all 精确比对）**：
`moon test` **183 tests / 183 passed**（ogg 31、codec 20、wav 84、mp4 18、pipeline 9、cli 16、
cmd/main 5；2026-12-18 基线 143）；`verify_ogg_cli` 46 调用 / 5383 断言；
`verify_demux_mux` 115 / 1456；`verify_acceptance` 205 / 479；`verify_edgecases` 304 / 628；
`verify_realworld` 62 / 84（完整素材 2 视频 + 3 WAV；每少 1 个 WAV 减 1 调用 / 2 断言）；
`ogg_oracle --selftest` 18 项；`wav_oracle --check` 16/16、fuzz 6/6（Python 侧）、roundtrip 14/14。
日志：`verification/logs/verify-all-moon-test.txt`、`verification/logs/full-regression.txt`。

> **v0.10.1 发布结构修正（2026-12-19）**：验证“已发布包作为依赖”的消费场景时发现，
> 当 `vendor/moonopus`、`vendor/moonvorbis` 作为 workspace member 时，本地工作区使用补丁
> 副本，但消费 `WangYF0829/moonmux@0.10.0` 时 `moon tree` 解析到 registry 的
> `LL728/moonopus@0.2.2` / `LL728/moonvorbis@0.1.4`（**未含 A2/A3/B3/B4 等补丁**）。
> 0.10.1 起改为把两者作为**主模块子包** `WangYF0829/moonmux/vendor/{moonopus,moonvorbis}`：
> 删除独立 `moon.mod` 与 `moon.work`，`moon.mod` 只依赖 `moonbitlang/x@0.5.10`，
> `pipeline/` 直接导入子包。发布 dry-run 解压包 `moon check` 只使用缓存
> `moonbitlang/x`，解压包 `moon tree` 仅剩 `moonbitlang/x`；消费者不再回退未打补丁的
> registry 解码器。**0.10.1 是本修复第一次真正随发布包交付的版本；0.10.0 保持历史。**
>
> **发布验证（2026-12-19）**：`moon publish` 返回 `Server status: 200 OK`；`moon view
> WangYF0829/moonmux` 显示 `Latest: 0.10.1`、`Published: 2026-12-19T07:33:24Z`；
> 在全新临时项目中 `moon add WangYF0829/moonmux@0.10.1` 后 `moon tree` 只显示
> `WangYF0829/moonmux@0.10.1 → moonbitlang/x@0.5.10`（不再有 `LL728/*`），
> 且导入 `WangYF0829/moonmux/pipeline` 的 `moon check --deny-warn --target native`
> 通过。发布包 dry-run 解压检查只加载缓存 `moonbitlang/x`。
>
> **v0.10.2 许可证合规修复（2026-12-21）**：报名初审指出 v0.10.1 发布包包含移植自
> RustAudio/ogg 的 `ogg/` 源码，却排除了 `reference/ogg-src/LICENSE`，且源码头、
> `NOTICE`、`THIRD_PARTY.md` 未保留完整 BSD-3-Clause 条件与免责声明。v0.10.2 修复：
> 随包新增 `LICENSES/RustAudio-ogg-BSD-3-Clause.txt`（与上游 LICENSE 逐字节一致）
> 与 `LICENSES/ruuda-hound-Apache-2.0.txt`；`NOTICE`、`THIRD_PARTY.md` 内联完整版权、
> 再分发条件与免责声明；`ogg/*.mbt` 每个源文件头保留同一 BSD 许可块；`docs/PORTING.md`
> 与 README 指向随包许可证路径；发布 dry-run 需确认 `LICENSES/`、`NOTICE`、
> `THIRD_PARTY.md` 与带许可块的 `ogg/*.mbt` 全部在包内。
>
> **v0.10.2 发布验证（2026-12-21）**：`moon publish` 返回 `Server status: 200 OK`；
> `moon view WangYF0829/moonmux` 显示 `Latest: 0.10.2`、`Published: 2026-12-21T12:32:30Z`。
> 全新项目 `moon add WangYF0829/moonmux@0.10.2` 后 `moon tree` 只有
> `WangYF0829/moonmux@0.10.2 → moonbitlang/x@0.5.10`；实际下载到消费项目
> `.mooncakes/WangYF0829/moonmux/` 的包包含 `LICENSES/RustAudio-ogg-BSD-3-Clause.txt`
> （1739 B）、`LICENSES/ruuda-hound-Apache-2.0.txt`（11358 B）、`LICENSE`、`NOTICE`
> （4282 B）、`THIRD_PARTY.md`（7215 B），且 `ogg/crc.mbt` 等 11 个 `ogg/*.mbt`
> 均带完整 BSD 版权/条件/免责声明；导入 `pipeline` 的
> `moon check --deny-warn --target native` 通过。发布包 `moon.mod` 版本为 `0.10.2`。
>
> **构建路径核对（2026-12-21）**：移除 `moon.work`（改子包布局）后，`moon build --target native
> cmd/main` 的产物路径回到 `_build/native/debug/build/cmd/main/main.exe`（实测 `version` 报
> `moonmux 0.10.2`）；旧 workspace 布局路径 `_build/native/debug/build/WangYF0829/moonmux/
> cmd/main/main.exe` 下的旧 exe（报 `moonmux 0.10.0`）已删除，README/验证文档的路径说明已同步。

> **本机 MSVC 环境说明（2026-12-19）**：直接调用 `moon test` 时，本机曾出现
> `cl.exe error D8050`（`/Z7` 调试记录写入失败）与 `D8018`（链接器响应文件创建失败）；
> 这是 MSVC 工具链环境问题，不是代码/测试失败。本次最终回归在 `vcvars64.bat` 环境下，
> 用独立的可写 `TMP`/`TEMP` 与一个过滤 `/Z7` 的 `MOON_CC_WRAPPER` 完成；`moon fmt`/
> `moon check`/`moon test`/`moon build` 与全部验证阶段均 PASS。正常 Developer Prompt
> 或已正确配置 MSVC 环境的终端应可直接运行；若复现 D8050/D8018，请先检查 MSVC 环境与
> `TMP`/`TEMP` 可写性，不要误判为库缺陷。

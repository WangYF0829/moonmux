# M1–M4 — Ogg 容器层、codec 元数据与 CLI 验证记录

> 日期：2026-12-17 · 工具链：moon `0.1.20261207` / moonc `v1.0.0-rc2+ca74ebe6d`
> 参考：RustAudio/ogg 0.9.1（BSD-3-Clause，commit `2a34e08e36cf`）；映射见 `docs/PORTING.md`
> 证据日志：`verification/logs/`（`check.log`、`test.log`、`ogg-oracle-selftest.txt`、`ogg-cli-diff.txt` 等）

## 1. 交付内容

| 包/文件 | 内容 |
|---|---|
| `ogg/crc.mbt` | Ogg CRC-32（256 项查表 + 逐位参考实现 + page-range 零化 CRC 字段） |
| `ogg/error.mbt` | `OggError` 枚举 + `describe`（CRC 用十六进制） |
| `ogg/page.mbt` | `Page`、`parse_page_at`、`parse_pages`（recapture 语义）、`encode_page`、`encode_pages`、flags 判读 |
| `ogg/reading.mbt` | `Packet`、`PacketSetReader`（`BasePacketReader` 移植）、`PacketReader`、`packets_of_pages`；跨页包拼接、BOS/continued 校验、first/last 标志 |
| `ogg/writing.mbt` | `PacketWriter`、`PacketWriteEndInfo`（`NormalPacket`/`EndPage`/`EndStream`）；255 段、65025 负载、跨页、granule、BOS/EOS |
| `ogg/verify.mbt` | `verify_pages` + `verify_bytes`：CRC/结构发现（error/warning）、缺 EOS、未完成包、序号、continued、BOS/EOS、granule 警告、垃圾字节 recapture |
| `codec/opus.mbt` | `OpusHead` 解析（RFC 7845 §5.1）：版本、声道、pre-skip、input rate、输出增益、mapping family 0 / 1..255、stream/coupled/mapping 校验 |
| `codec/vorbis.mbt` | Vorbis identification header（Vorbis I §4.2.2）：版本、声道、采样率、码率、block sizes、framing |
| `codec/comment.mbt` | `CommentList`、`OpusTags`/VorbisComment 解析与序列化、UTF-8 校验、KEY=VALUE 校验 |
| `codec/codec.mbt` | `AudioHeader` 分派、`codec_name`/`channels`/`sample_rate`/`pre_skip` |
| `cli/cli.mbt` | 纯参数解析：`info`/`verify`/`dump`/`tags`/`version`/`help`、`--json`、`--help`、错误与 usage |
| `cmd/main/*` | `main` 分发、`util`（输入上限、JSON 转义、流分组、时长、十六进制）、`cmd_info`、`cmd_verify`、`cmd_dump`、`cmd_tags`；`info` 同时支持 Ogg 与 WAV |
| `ogg/*_wbtest.mbt`、`codec/codec_wbtest.mbt`、`cli/cli_wbtest.mbt` | M1–M4 时为 39 条测试（26 Ogg + 7 codec + 6 CLI；CLI 第 6 条为 M5 demux/mux 解析测试）；**当前测试总数与各包条数以 M9 及最终日志为准**（2026-12-19 修复新增测试） |

第三方运行时依赖：`ogg/`、`codec/` **零依赖**（`ogg/moon.pkg` 只在 `for "wbtest"` 中导入 `moonbitlang/x/fs` 读 fixture）；`cmd/main` 用 `moonbitlang/x/fs` + core。

## 2. 自动化测试结果

```
$env:MOON_HOME='<workspace>\.mooninstall\extracted'
moon check --deny-warn --target native   → EXIT 0
moon fmt --check                          → EXIT 0
moon test  --deny-warn --target native   → Total tests: 120, passed: 120, failed: 0
```

其中本里程碑相关：`ogg` 26、`codec` 7、`cli` 6；`wav` 81 见 `M6-wav.md`（22 → 81：wav-porter 补写 59 条错误/边界/写侧测试）。测试全部为真断言（没有 `assert_true(true)`、没有只调用不检查的测试）。

### M1 页层测试（`ogg/crc_wbtest.mbt`、`ogg/page_wbtest.mbt`，13 条）
- Rust 参考 `src/crc.rs` 三个 CRC 向量：`b"==!"`→`0x9F858776`；58 字节页向量（`reference/ogg-src/src/crc.rs` 的 `test_arr`，实际长度 58）→`0x3D4E946D`；前 27 字节→`0x7B374DB8`；查表 vs 逐位 4096 字节伪随机数据一致；分段 update 一致。
- 页往返（多段 + 零长包）、空页、255 段/256 段拒绝、段和与 payload 不符拒绝、CRC 损坏检测（可关闭）、每个截断长度逐字节测试、保留 flag/坏版本拒绝、拼接/垃圾 recapture。

### M2 流层测试（`ogg/stream_wbtest.mbt`，9 条）
- 单流 BOS/EndPage/EOS、**70000 字节跨页包**（中间页 granule=-1、后页 continued、EOS/granule）、`255×255=65025` 包需终止 0 段、255 个 1 字节包恰好满页、多逻辑流交织、零长包、continued 不匹配拒绝、缺 BOS 拒绝、`from_bytes`/`read_all`/`read_packet_expected`。
- 关键：`last_in_page` 与 `first_in_stream` 的定义按 RFC/oracle 语义校准（见 §6）；页耗尽（内部状态机）与公开 flag 分开计算。

### M3 codec 测试（`codec/codec_wbtest.mbt`，7 条）
- 真实 `opus_sample.opus`：`OpusHead` version 1、channels 1、pre_skip 312、input rate 48000、gain 0、family 0、stream 1/coupled 0；`OpusTags` vendor `Lavf61.7.100`、1 条 `encoder=Lavc61.19.100 libopus`，重编码 **逐字节等于 packet[1]**。
- 真实 `vorbis_sample.ogg`：Vorbis ID channels 2、44100 Hz、block sizes 256/2048；comment vendor `Xiph.Org libVorbis I 20200704 (Reducing Environment)`、1 条 `ENCODER=libsndfile`，重编码 **逐字节等于 packet[1]**。
- **fixture 自包含（C16）**：上述真实 fixture 位于仓库内 `testdata/ogg/opus_sample.opus`、`testdata/ogg/vorbis_sample.ogg`。2026-12-19 修复前 `codec/codec_wbtest.mbt` 曾硬编码仓库外兄弟目录 `../moonmux_backup/testdata`（干净克隆会失败）；现改为读取 `testdata/ogg/`，白盒测试自包含（SHA-256 与原 fixture 相同：`FD28CA…`、`1CC6C4…`）。
- 负向：OpusHead version 16、family 0 三声道、mapping 越界、截断、坏 magic；Vorbis version≠0、framing 清 0、block size 反序、错 packet type；comment 无 `=`、非法 UTF-8、截断 vendor、尾随字节、缺 framing。

### M4 CLI 测试（`cli/cli_wbtest.mbt`，6 条 = M4 基础 5 + M5 的 demux/mux 1 条）
- 空参数/help/version；`info`/`verify`/`dump`/`tags` 及 `--json` 位于路径前后；子命令 `--help`；缺文件/多余参数/未知选项/`--json` 非法命令/未知命令；usage 文本覆盖已实现命令并注明未实现。
- M5 增加：`demux`/`mux` 两参数解析、缺参/多参、`--json` 拒绝、`--help`、usage 文本（详见 `M5-demux-mux.md`）。

### 2.1 ffmpeg/ffprobe 外部对账（2026-12-17 晚，confirmed）

用户在工作区安装了便携式 ffmpeg/ffprobe（`<workspace>\ffmpeg\bin`，ffmpeg `n9.1-53-gc00b149001-20261216`）。修正 oracle 脚本的两处适配后（搜索 `<workspace>/ffmpeg/bin`；临时目录改到 `_build/tmp_oracle_ffmpeg` 避开 Windows 沙箱对 `tempfile` 0o700 目录的拒绝），运行 `tools/oracle/ogg_ffmpeg_check.py` → **exit 0 / status=confirmed**，并 `make_fixtures.py --external` 刷新 manifest/README，`make_fixtures.py --check` → OK。日志：`verification/logs/ogg-ffmpeg-check.txt`、`verification/logs/ogg-fixtures-check.txt`；完整细节见 `verification/M0-oracle.md` §11。

| 样本 | ffprobe | 包数核对 | ffmpeg remux → oracle 重解析 | 全量解码 |
|---|---|---|---|---|
| `opus_sample.opus` | opus, 1ch, 48000 Hz | `nb_read_packets=301` = 303 − 2 头包 ✓ | valid；9 页 / 1 流 / 303 包；仅 packet[1]（OpusTags，vendor 被 ffmpeg 重写）不同，其余 302 包逐字节相同 | rc=0 |
| `vorbis_sample.ogg` | vorbis, 2ch, 44100 Hz | `nb_read_packets=45` = 48 − 3 头包 ✓ | valid；3 页 / 1 流 / 48 包；仅 packet[1]（VorbisComment，vendor 重写）不同，其余 47 包逐字节相同 | rc=0 |

要点（不是放宽标准，而是 ffmpeg 实测语义）：`ffprobe -count_packets` 的 `nb_read_packets` 只数**音频包**（不含 OpusHead/OpusTags 或 Vorbis id/comment/setup 头包）；`ffmpeg -c:a copy -f ogg` 重封装会**重写注释头**（vendor 变 `Lavf63.16.100`），因此逐包 SHA 列表唯一不同的下标是 1；其余包严格逐字节比较，remux 也经 oracle 重新解析确认 valid/流数/包数一致。`external_reconciliation.json` 记录 `packet_sha256_lists_equal=false`、`differing_packet_indices=[1]`、`only_comment_header_differs=true`，没有粉饰。

## 3. 独立 oracle 差分验证（关键结果）

独立 oracle：`tools/oracle/ogg_oracle.py`（纯 Python 标准库、按 RFC 3533 从零实现；未 import/调用本库或 Rust 参考）。
自检：`python tools/oracle/ogg_oracle.py --selftest` → **17 passed, 0 failed**（CRC/页/包/边界/坏页/垃圾/序号/continued 等）。
语料：`testdata/ogg/` **29 个 fixture**（27 synthetic + 2 real；9 valid、4 warning-only、16 invalid）+ 29 份 expected JSON + `fixtures.json`（`make_fixtures.py --check` → OK）。

差分脚本：`D:\Miniconda\python.exe tools\verify_ogg_cli.py` → **RESULT: PASS（29 fixtures）**，日志 `verification/logs/ogg-cli-diff.txt`（2026-12-19 起为 46 调用 / 5383 断言，新增具体错误码/警告码、>64 B `sha256` 与内嵌 `late_bos` 负例，见 M9 §8）。对每个 fixture：

| 检查 | 内容 | 结果 |
|---|---|---|
| verify 分类 | `main.exe verify <f> --json` 的 `ok` 必须 == oracle `expected_valid`；exit 0/1 对应；valid 无 warning、warning-only 有 warning、invalid 有 error | 29/29 |
| 页差分 | valid/warning-only：`dump --json` 的页数与每页 `offset`、`total_len`、`serial`、`sequence`、`granule`、`flags`、`segments`、`payload_len` 与 expected JSON 全等 | 全部一致 |
| 包差分 | 按流逐包比较 `length`、`first_in_page`、`last_in_page`、`first_in_stream`、`last_in_stream`、`granule`；oracle 给出 `data_hex` 的包（≤64 B）内容一致 | 全部一致 |
| 真实样本 | opus_sample：9 页 / 1 流 / 303 包；vorbis_sample：3 页 / 1 流 / 48 包；verify=OK | 通过 |
| warning-only | `trailing_junk`、`leading_junk`、`junk_between_pages`（垃圾字节 → warning，recapture 后结构有效）、`warn_granule`（granule 警告） | verify=OK 且 warning>0 |
| invalid | bad_crc、truncated、bad_version、empty、junk_only、truncated_header、truncated_segment_table、seq_gap、missing_bos、missing_eos、continuation_missing、continuation_unexpected、reserved_flags、duplicate_bos、page_after_eos、unfinished_packet | 全部 rejected |

另：`ogg/fixture_wbtest.mbt` 对 **9 个 valid fixture** 校验 `parse_pages → encode_pages` **逐字节等于原文件**，并对真实样本逐页/逐包计数、头识别断言；`tools/oracle/make_fixtures.py --check` 通过。

### 本轮差分发现并对齐的语义（重要）
1. **`first_in_stream`/`last_in_stream`**：oracle 与 Rust 参考一致——镜像 `BOS`/`EOS` 页标志 + 页内 first/last；不是“流内第 0/最后包”。跨页首包（结束页非 BOS）`first_in_stream=false`。已把初稿的 `packets_emitted==0` 改回参考语义并更新测试。
2. **`last_in_page`**：oracle 采用 RFC 语义 = 页的最后一段结束该包（页无尾随未完成包）；Rust 参考内部 `is_last_pck_in_pg` 在存在尾随 partial 时会把最后一个“完成包”标记为 last。现实现：对外 flag 用 oracle/RFC 语义，内部“页耗尽”状态机用参考公式，两者分开（`reading.mbt`）。
3. **`missing EOS`**：oracle 判 error → `verify_pages` 从 warning 改为 error。
4. **`unfinished_packet`**：补最终页以 255 段结束（未完成包）→ error。
5. **垃圾字节**：`verify_bytes` 采用 recapture，垃圾只报 warning（与 oracle `trailing_junk`/`leading_junk`/`junk_between_pages` 的 valid 判定一致）；`parse_pages` 本身也 recapture。
6. **granule 警告**：含完成包但 granule=-1、granule<-1 → warning（`warn_granule`）。

## 4. CLI 实际使用验证（真实命令输出节选）

构建：`moon build --deny-warn --target native cmd/main` → `_build/native/debug/build/WangYF0829/moonmux/cmd/main/main.exe`。

```
$ main.exe version
moonmux 0.1.0

$ main.exe info ..\moonmux_backup\testdata\opus_sample.opus
file: ...
size: 66581 bytes
container: ogg
pages: 9
streams: 1
stream 1: serial=1647431420
  codec: Opus
  channels: 1
  sample_rate: 48000
  pre_skip: 312
  duration: 6.000 s
  pages: 9
  packets: 303
  vendor: Lavf61.7.100
  comments: 1

$ main.exe verify vorbis_sample.ogg --json
{"file":"...","ok":true,"pages":3,"streams":1,"packets":48,"errors":0,"warnings":0,"findings":[]}

$ main.exe dump vorbis_sample.ogg
page 0: offset=0 len=58 serial=568405772 seq=0 granule=0 flags=BOS segments=1 payload=30
page 1: offset=58 len=4275 serial=568405772 seq=1 granule=0 flags=- segments=18 payload=4230
page 2: offset=4333 len=3409 serial=568405772 seq=2 granule=44100 flags=EOS segments=45 payload=3337

$ main.exe tags opus_sample.opus
stream 1: serial=1647431420
  codec: Opus
  vendor: Lavf61.7.100
  comments: 1
  comment: encoder=Lavc61.19.100 libopus

$ main.exe info waveformatextensible-24bit-4byte-48kHz-stereo.wav
container: wav / format: PCM (integer) / channels: 2 / sample_rate: 48000 /
bits_per_sample: 24 / container_bits: 32 / channel_mask: 0x3 / frames: 2 / duration: 0.000 s
$ main.exe info pop.wav --json
{"file":"...","size":268,"container":"wav","format":"pcm","channels":1,"sample_rate":44100,
 "bits_per_sample":16,"container_bits":16,"channel_mask":1,"frames":100,"duration_ms":2}
```

退出码/错误路径实测：

| 场景 | 命令 | 结果 |
|---|---|---|
| 未知命令 | `bogus` | stderr 提示 + usage，exit 2 |
| 缺参数 | `info` | stderr `missing input file` + 子命令 usage，exit 2 |
| 不可读文件 | `info C:\no\such\file.ogg` | stderr `cannot read ...`，exit 2 |
| 坏 CRC（翻转第 100 字节） | `verify corrupt.opus` | stderr `at offset 47: Ogg page CRC mismatch: stored 0x… computed 0x…`，exit 1；`--json` → `{"file":...,"ok":false,"error":"..."}` |
| 截断（前 100 字节） | `verify trunc.opus` | `at offset 47: truncated Ogg page at byte offset 47`，exit 1 |
| 非 Ogg（README.md） | `verify README.md` | `no OggS capture pattern found`（无页 → error），exit 1；`junk_only`/`empty` fixture 同样被拒 |
| 子命令帮助 | `info --help` | exit 0 |
| `--json` 非法命令 | `tags ... --json` | exit 2（usage error） |

> 说明：`verify` 对 warning-only 文件 exit 0（`ok:true` 且 `warnings>0`）；`--json` 只含结构化结果，所有人类可读错误走 stderr。退出码约定：0=成功/仅 warning；1=数据/校验错误；2=用法/IO 错误或输入超过 **256 MiB 硬上限**（256×1024×1024=268,435,456 字节；除 `mux` 外 14 条业务子命令先整读再检查，超过 exit 2；`mux` 不套用该上限）。256 MiB 是压缩输入上限、非 PCM 预算；详见 README。

## 5. 明确未做 / 局限

- ~~**未做**：`cat`/`split`/`extract`/`tag`/`seek`/`chop` 等其余旧命令；MP4（M7 可选）；解码/转码（永久不做，依赖三方解码器）。~~
  **M7/M8 更新（2026-12-17，用户要求的新范围）**：上述命令、MP4（inspect/remux/to-ogg）与 `to-wav` 均已实现并全量验证，见 `README.md` 与 `verification/M7-acceptance-60ms.md`。M5 的 `demux`/`mux` 仍单独验证（`M5-demux-mux.md`）。本文档的 120 tests 等计数是当时 M4 的历史数字；当前为 143 tests（M9 后）。
- `verify_bytes` 遇到坏页（CRC/版本/截断）后只报该页错误并停止继续扫描；oracle 会保留坏页记录并继续。**分类（valid/invalid）一致**，但 finding 列表不如 oracle 详尽；这是已知差异。另：`verify` 只做 Ogg 容器结构校验，不解析 OpusHead/OpusTags、不按 RFC 6716 校验 Opus 包；`verify` OK 不等于 codec 合法（审查 N2）。
- 仅 native 目标；wasm-gc/js 未测试/未声明。
- 未做随机变异 fuzz（除 oracle 的 29 个固定边界 fixture 与 `fuzz/` WAV 6 个语料）；后续可加确定性随机变异。
- 本文档中的 120/143 等测试计数是历史里程碑记录；2026-12-19 修复后的最终测试总数、断言/调用计数与全量回归阶段数以 M9 更新及 `verification/logs/` 为准。
- 外部工具对账：2026-12-17 晚已用工作区便携 ffmpeg/ffprobe 完成，`external_reconciliation.json` → `status=confirmed`（见 §2.1 / `M0-oracle.md` §11）。
- `info` 对 Ogg 的 duration 用“最后非负 granule − pre_skip”估算（Opus）/ granule（Vorbis）；不解析 Vorbis setup，不验证 granule 语义一致性（只按容器值计算）。

## 6. 复现命令

```powershell
Set-Location <repo>
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon check --deny-warn --target native
& $moon test  --deny-warn --target native
& $moon fmt --check
& $moon build --deny-warn --target native cmd/main

$py = 'D:\Miniconda\python.exe'
& $py tools\oracle\ogg_oracle.py --selftest
& $py tools\oracle\make_fixtures.py --check
& $py tools\verify_ogg_cli.py
& $py tools\verify_demux_mux.py
& $py tools\oracle\wav_oracle.py --check
& $py tools\oracle\make_fixtures.py --check
& $py tools\oracle\ogg_ffmpeg_check.py
```

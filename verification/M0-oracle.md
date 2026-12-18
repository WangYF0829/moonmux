# M0 — 独立 Ogg oracle、语料与期望结果（oracle-builder）

状态：**已完成**（oracle v1.0.0；29 个 fixture + 29 份期望 JSON + manifest + 生成器；自检 17/17；CLI 实测全通过；lead 的 MoonBit 差分脚本对 29 个 fixture 全部 PASS，见 §6.2）。
后续更新（2026-12-17 晚）：用户在工作区安装了便携 ffmpeg/ffprobe，**外部对账已执行并 confirmed**；§6.3 记录的是当时未就绪的现场，最终结果与脚本修正见 **§11**。

日期：2026-12-17（Asia/Shanghai）。工作目录：`<repo>`；Python：`D:\Miniconda\python.exe`（3.13.12）。

---

## 1. 交付物与写作用域

| 路径 | 说明 |
|---|---|
| `tools/oracle/ogg_oracle.py` | 独立 RFC 3533 Ogg oracle（CRC-32 两套实现、页扫描/解析/校验、按逻辑流重组包、findings、JSON/文本报告、独立页/包写入器、`--selftest`、`--crc`、`--check`）。纯标准库。 |
| `tools/oracle/make_fixtures.py` | 确定性语料生成器/校验器；生成 `testdata/ogg/**`。`--check` 只读校验；`--external` 顺带刷新 ffmpeg 对账。 |
| `tools/oracle/ogg_ffmpeg_check.py` | 可选的外部对账脚本（只查找已安装的 ffmpeg/ffprobe，不下载/不安装；未就绪退出 3）。 |
| `tools/oracle/README.md` | 用法、JSON schema、finding 码表、判定语义、写入器 API、fixture/WAV 说明。 |
| `testdata/ogg/**` | 29 个 fixture（27 synthetic + 2 real）、`expected/<文件名>.json` ×29、`fixtures.json`、`README.md`（生成）、`external_reconciliation.json`。 |
| `verification/M0-oracle.md` | 本文件。 |

未改动：`moon.mod`、任何 `.mbt` 源码、`reference/**`、`tools/fetch_*.mjs`、`tools/cache/**`、`wav/**`、`testdata/wav/**`、`tools/oracle/wav_oracle.py`（wav-porter 产出）、`verification/M6-wav.md`。`tools/oracle/README.md` 由本任务编写并含一个 WAV oracle 指向节（wav-porter 的 WAV 细节以其 `--help` 与 `verification/M6-wav.md` 为准）。

---

## 2. 复现命令

```powershell
$py = 'D:\Miniconda\python.exe'
$p  = '<repo>'

& $py "$p\tools\oracle\ogg_oracle.py" --selftest
& $py "$p\tools\oracle\make_fixtures.py" --check
& $py "$p\tools\oracle\ogg_oracle.py" "$p\testdata\ogg\opus_sample.opus" --check
& $py "$p\tools\oracle\ogg_oracle.py" "$p\testdata\ogg\cross_page_packet.ogg" --dump-pages
& $py "$p\tools\oracle\ogg_oracle.py" --crc 3d3d21
& $py "$p\tools\oracle\ogg_ffmpeg_check.py"          # ffmpeg 就绪时运行；当前退出 3 并记录未就绪
& $py "$p\tools\oracle\make_fixtures.py" --external  # 同上 + 重新生成 manifest/README 反映外部状态
```

---

## 3. Oracle 实现方法（独立于本库实现）

### 3.1 依据与独立性声明

- **规范依据**：RFC 3533《The Ogg Encapsulation Format Version 0》（2026-12-17 通过 `https://www.rfc-editor.org/rfc/rfc3533.txt` 取回并逐节核对第 4/5/6 节：页头字段、段表/lacing、continued/BOS/EOS、granule=-1、CRC 多项式与零 CRC 字段规则、0 长包合法、255 段/最大页 65307 字节、grouping/chaining 语义）。
- **未参考**：没有阅读旧 `moonmux_backup` 的 Ogg 实现；没有 import/调用 MoonBit moonmux、Rust 参考实现或其构建产物；没有从 `reference/ogg-src` 复制解析/写入代码。
- **参考源只做两件事**：
  1. `reference/ogg-src/src/crc.rs` 的单测里 3 个**公开 CRC 测试向量**（`b"==!"→0x9f858776`、上游测试页→`0x3d4e946d`、其前 27 字节→`0x7b374db8`）作为 oracle 自检常量，代码中注明来源；
  2. 完成 oracle 后，阅读 `reference/ogg-src/src/reading.rs` 的 `Packet` 字段定义作为**第二意见**，据此把 `first_in_stream`/`last_in_stream` 映射为 `BOS/EOS 页标志 + 页内首/末槽`（`first_packet_stream`/`last_packet_stream` 语义），并确认参考实现不检查序号连续性、不校验保留位——oracle 在 RFC 基础上额外报告这些（见 §3.7、§8）。
- **只读访问旧库**：仅从 `moonmux_backup/testdata/` 逐字节复制两个真实样本，并计算 sha256；未读旧实现的 Ogg 源码。
- **依赖**：仅 Python 标准库（`argparse/hashlib/json/sys/pathlib/typing`；生成器另用 `pathlib`；外部对账脚本用 `subprocess/tempfile/shutil`）。

### 3.2 CRC-32（RFC 3533 参数）

参数：多项式 `0x04C11DB7`、初值 `0`、输入/输出不反射、末不异或、覆盖整页且计算时 CRC 字段（页内偏移 22..25）清零。

- `crc32_bitwise(data, crc=0)`：逐位实现（`crc ^= b<<24`，8 次 `(crc<<1) ^ poly` 当最高位为 1）。
- `crc32_table(data, crc=0)`：按 `table[i] = 8 次移位后的 (i<<24)` 生成 256 项表；`crc = ((crc<<8)&0xffffffff) ^ table[((crc>>24) ^ b)&0xff]`。
- `crc32 = crc32_table`；`calc_page_crc(page)` 把页字节 22..25 清零后重算。
- 两套实现+增量性质在 `--selftest` 中互相校验（40 组输入，含空、全 0/0xff、0..255、1000 字节模式、`OggS` 重复、LCG 生成的长度 0..96 字节序列；并验证 `crc(a+b) == crc(b, crc(a))`）。

**上游向量长度说明**：任务文字称上游测试页为“74 字节”，但 `reference/ogg-src/src/crc.rs:53-63` 的 `test_arr` 实际是 **58 字节**（`page_segments` 字节 26 = `0x01`，唯一 lacing 字节 27 = `0x1e`=30，27+1+30=58）。从源码提取数组后实测：长度 58、CRC `0x3d4e946d`、前 27 字节 CRC `0x7b374db8`、`b"==!"` CRC `0x9f858776`，三个期望值全部吻合。oracle 自检使用真实的上游 58 字节数组并断言长度/段数字段，未编造 74 字节向量。

### 3.3 独立写入器（fixture 生成与自检）

- `lace_packet(data)`：完整包 lacing = `[255]*(n//255) + [n%255]`；空包 `[0]`；255 的倍数以 `[...,0]` 终止（RFC §5 的 255/0 规则）。
- `lace_packets(packets)`：把若干完整包拼成一页的 `(segments, payload)`（不自动分页；>255 段由 `encode_page` 拒绝）。
- `encode_page(serial, sequence, granule, segments, payload=b"", flags=0, version=0, checksum_override=None)`：按 RFC 偏移写 27 字节头 + 段表 + 载荷（全部小端；granule 为 signed int64，`-1` 编码为 8×`0xff`），自动计算并写入 CRC。校验 serial/sequence 为 uint32、granule 为 int64、`0<=len(segments)<=255`、每个 lacing 0..255、`sum(segments)==len(payload)`、flags/version 为单字节；违规 `ValueError`（不静默截断）。
- `checksum_override`：写入指定 CRC 字段值而不写计算值，仅供构造 `bad_crc.ogg` 这类“其余字节合法、仅 CRC 错”的样本；正常调用不传。
- `encode_packets_page(...)`：单页装若干完整包（`lace_packets` + `encode_page`）。
- 写入器能力覆盖：任意 flags（BOS/EOS/continued/保留位）、任意 version、任意 granule、0 段空页、255 段页、65025 字节载荷页（total 65307，RFC 最大值）、跨页包（调用方手工指定每页段/载荷）、0 长包、255 倍数包、坏 CRC、重复 BOS 等。它**不是**生产 muxer：不做自动分页/序列号管理/codec 处理。

### 3.4 全文件扫描与页解析（`_scan_pages`）

从 `pos` 起 `data.find(b"OggS", pos)`：

1. 找不到 `OggS`：若尚无任何页 → `no_ogg_pages`（error，offset 0、length、sha256）；否则剩余字节 → `trailing_junk`（warning）；空文件在入口 → `empty_input`（error）。
2. `idx > pos`：跳过 `[pos, idx)` 垃圾——尚未解析出页时 `leading_junk`，否则 `skipped_junk`（均 warning，含 offset/length/sha256），然后从 `idx` 解析页。
3. `OggS` 后不足 27 字节 → `truncated_header`（error，offset/available/needed=27/sha256），停止。
4. 读 version、flags、granule(int64)、serial、sequence、checksum、page_segments；若 `27+page_segments` 超出文件 → `truncated_segment_table`（error，含 available/needed/段数/头字段），**不产生页记录**，停止。
5. 读段表并求 `payload_len=sum(segments)`、`total_len=27+page_segments+payload_len`；若超出文件 → `truncated_payload`（error，含 available/needed/header_len/payload_expected/payload_available/segments 及已解析头字段），不产生页记录，停止。
6. 整页可用：`calc_page_crc` 重算、比对存储值；检查 `version==0`、保留位 `flags&0xF8==0`。**只要结构完整就记录页**（即使 version≠0 或 CRC 错），页带 `checksum_ok`、`checksum_calc`、`admissible=(version==0 and checksum_ok)`、`error_codes`。
7. `pos = offset + total_len`，继续。CRC 错的页按段表算出的长度前进（不会把其载荷里的 `OggS` 误当新页）；对 CSV 页总长错误的畸形输入不做额外启发式。

页记录字段：`index, offset, total_len, header_len, version, flags, flags_hex, continued, bos, eos, reserved_bits, granule, serial, serial_hex, sequence, checksum, checksum_hex, checksum_calc, checksum_calc_hex, checksum_ok, segment_count, segments, payload_len, packet_count, ends_with_continued, admissible, error_codes`。其中 `header_len=27+segment_count`、`total_len=header_len+payload_len`、`packet_count=#lacing<255`（在该页完成的包数）、`ends_with_continued=(segments非空且末段==255)`。

### 3.5 按逻辑流重组包（`_assemble`）

- 只处理 `admissible` 页，按文件顺序；按 `serial` 首次出现顺序建流。状态：页列表、包列表、`partial`（未完成包/孤立 continued 链）、`prev_sequence`、`has_bos/has_eos`、首 BOS/EOS 页、`orphaned`、`error_codes/warning_codes`。
- **流级检查**（每页）：首 admissible 页无 BOS → `missing_bos`；非首页出现 BOS → `duplicate_bos`；`sequence != (prev+1) mod 2^32`：向前跳 `delta<2^31` → `sequence_gap`（`missing_pages=delta`），否则 → `sequence_out_of_order`（`backward_by`）；已见 EOS 后同流再出现页 → `page_after_eos`。页级 `reserved_flag_bits` 并入流的 `error_codes`。
- **granule 一致性**（warning）：`packet_count==0 且 granule!=-1` → `granule_set_without_packet_end`；`packet_count>0 且 granule==-1` → `granule_minus_one_with_packet_end`。不做 codec 语义判断。
- **段循环**：`cur` 为当前打开的累加器（`kind="valid"` 有起点，或 `kind="orphan"` 无有效起点）；每遇到 lacing `v` 就追加 `v` 字节；`v<255` 结束一个包槽（`slot` 自增）：valid → 生成 packet；orphan → 进入 `orphaned_partials` 并（若原因是 `unexpected_continuation`）在**该片段最终确定时**报一次 `unexpected_continuation`；`v==255` 继续；页末仍打开则存为 `partial`（`continued` 标志即“上一页以 255 结束”）。
- **continued 标志不一致**：
  - `continued=true` 但无未完成包：新建 orphan 累加器（`reason=unexpected_continuation`，`has_start=false`），直到终止/流结束；其首片段丢弃，后续槽按新包处理；
  - `continued=false` 但存在未完成包（含空段页情形）：报 `continuation_flag_missing`（本页 offset，带残包长度/sha256/起始页/序号），把残包以 `reason=continuation_flag_missing` 记入 `orphaned_partials` 并丢弃，然后本页按新包处理；
  - 零段页：无包完成。`continued=true` 且有待续包 → 包保持打开、不增字节（不报错）；`continued=true` 且无待续包 → 报 `unexpected_continuation`（0 字节 orphan）；`continued=false` 且有待续包 → 走 `continuation_flag_missing`。
- **packet 字段**：`index, length, sha256, granule(=结束页 granule), start_page_index/offset/sequence/segment_index, end_page_index/offset/sequence/segment_index, first_in_page, last_in_page, first_in_stream, last_in_stream, spans_pages, continued_from_previous_page`，以及仅 `length<=64` 时的 `data_hex`。边界标志：`first_in_page = slot==0`；`last_in_page = 终止段是该页末段`；`first_in_stream = 结束页 bos && first_in_page`；`last_in_stream = 结束页 eos && last_in_page`（镜像参考实现 `first_packet_pg/stream`、`last_packet_pg/stream`；`first_in_page` 对“续包结束在该页第 0 槽”也为 true）。
- **流结束（EOF 收尾，按流首次出现顺序）**：无 EOS → `missing_eos`（offset=EOF，last_page_index/offset/sequence）；仍有 valid 未完成包 → `incomplete_packet`（`at_eos=true` 时 offset/page_index/sequence 指向 EOS 页，否则指向 EOF 且 page_index/sequence 为 null；带 `start_*`、length、sha256）；仍有 orphan 链 → 按 `unexpected_continuation` 收尾；已 EOS 的流不报缺失。每个残包同时写入 `orphaned_partials`（reason：`continuation_flag_missing`/`unexpected_continuation`/`incomplete_at_eos`/`incomplete_at_eof`）。
- **结构性重组**：上述流级错误不阻止相邻完整包输出；`packets_total`/`streams[].packet_count` 只统计完整包，残包只在 `orphaned_partials`。`complete = has_bos && has_eos && error_codes==[]`。

### 3.6 顶层聚合

`valid = error_count==0`；`status = invalid | ok_with_warnings | ok`；`error_codes/warning_codes` 为 code 去重保序；`pages_total/pages_admissible/streams_total/streams_complete/packets_total/total_packet_bytes/orphaned_partials_total/junk_bytes_total`；`findings` 顺序：扫描/页级（文件偏移序）→ 重组流级（文件页序）→ EOF 收尾（流首次出现序）。完整 schema 与 finding 字段表见 `tools/oracle/README.md`。

### 3.7 验证策略与严重度（oracle 的规范判断）

| 类别 | 判定 | 依据 |
|---|---|---|
| CRC 错误、version≠0 | error；页记录保留但**隔离**（`admissible=false`，不参与重组） | RFC §6 CRC/版本 |
| 保留 flags 位（0x08+） | error；页**不隔离**（低 3 位仍可解释并重组） | RFC §6 只定义 bit 0x01/0x02/0x04；0x08+ 保留 |
| 截断头/段表/载荷、空文件、纯垃圾 | error；不完整页不进 `pages[]` | RFC 页结构；fail-closed |
| 缺 BOS、重复 BOS、缺 EOS、EOS 后同流页 | error（流 `complete=false`） | RFC §4/§6：流以 BOS 页开始、EOS 页结束 |
| 序号断档/回退 | error；包仍按 lacing 结构输出 | RFC §6 页序号用于检测丢页 |
| continued 标志不一致、包未完成 | error；受影响片段进 `orphaned_partials`，其余包保留 | RFC §5 包边界/延续语义 |
| 首/页间/尾随垃圾（无 `OggS` 候选） | warning；`valid=true`（`--strict` 才失败） | 参考实现忽略尾随垃圾/扫描重同步；Rust 参考 `UntilPageHeaderReader` 跳过非捕获字节 |
| granule 与完成包不一致 | warning；不影响 `complete` | RFC §6 对 `-1` 的描述；codec 语义不判断 |
| `OggS` 候选不足 27 字节 | error `truncated_header`（即使出现在尾部） | 捕获模式是同步标志；避免把半页静默当垃圾 |

> 与 Rust 参考的差异（有意为之，属于“验证增强”）：参考实现不检查序号连续性、缺/重复 BOS/EOS、page-after-EOS、保留位、granule 一致性；oracle 全部报告（前四类为 error，granule 为 warning）。这些策略只影响 `valid`/`error_codes`/`findings`，不改变页字段与正常包内容。

---

## 4. 自检（`--selftest`）

命令：`& 'D:\Miniconda\python.exe' tools\oracle\ogg_oracle.py --selftest` → 退出码 **0**，输出 **17 passed, 0 failed**。

| 用例 | 结果 | 关键断言/输出 |
|---|---|---|
| `crc_upstream_vectors` | PASS | 数组长 58、page_segments=1、lacing=30；`b"==!"→0x9f858776`；58 字节页→`0x3d4e946d`；前 27 字节→`0x7b374db8` |
| `crc_bitwise_vs_table_and_incremental` | PASS | 40 组确定性输入：逐位 == 查表；分段增量 == 一次；空输入 CRC=0 |
| `writer_lacing` | PASS | 长度 0..65030 的 lacing 形状/求和；空包 `[0]`；255 字节包 `[255,0]`；`lace_packets([b"", b"ab", 255×0xff, b""]) = [0,2,255,0,0]` |
| `writer_page_layout_crc_and_roundtrip` | PASS | 29 字节页各 RFC 偏移/小端字节；存储 CRC == 清零重算 CRC；granule=-1 的 8×0xff；解析回环字段与 flags |
| `zero_length_and_255_multiple_packets` | PASS | `[0,255,0,255,255,0,0,1,0]`；6 包长度 `[0,255,510,0,1,0]`；packet_count=6、payload=766；首末页/流标志 |
| `cross_page_packet_granule_and_flags` | PASS | 775 字节包跨页 0..2；页 granule `[1,-1,42]`；packet_count `[1,0,2]`；包 granule `[1,42,42]`；A/B/C 全部边界与 span 标志 |
| `max_page_255_segments_and_max_payload` | PASS | 255 个 1 字节包/页=537 字节；65025 载荷页=65307 字节；65030 字节跨页包；granule 77；无 `data_hex` 大包 |
| `interleaved_and_chained_streams` | PASS | 5 页交织→2 流/7 包（A:4,B:3；A pages [0,2,4]、B [1,3]）；2+2 页链接→2 流/5 包（3+2） |
| `empty_page_and_empty_stream_pages` | PASS | 中间 0 段页（27 字节、granule=-1、flags=0）合法；BOS\|EOS 空段页为 0 包完整流 |
| `bad_crc_and_bad_version_quarantine_pages` | PASS | 坏 CRC/version=1 页：`pages_total=1, admissible=0, streams=0, packets=0`；finding 的 stored/calc、offset/page_index/serial/sequence 精确 |
| `truncated_page_keeps_earlier_pages` | PASS | 末页截 5 字节：`[truncated_payload, missing_eos]`；前页保留 2 包；finding `needed/available/segments/payload_expected/payload_available` 精确；1 字节短同理 |
| `truncated_header_and_segment_table` | PASS | 7 字节候选→`truncated_header(avail 7, need 27)`；29 字节→`truncated_segment_table(avail 29, need 32, seg 5, serial 0x12345678, seq 3, granule 11)`；均无页记录 |
| `junk_trailing_leading_between_and_non_ogg` | PASS | trailing_junk：valid=true/ok_with_warnings、`--check` OK、`--check --strict` FAIL；leading/skipped junk offset 与 sha256；纯垃圾→`no_ogg_pages`；空→`empty_input` |
| `reserved_flags_granule_warnings_and_reserved_page` | PASS | flags=0x0E：error `reserved_flag_bits`、`admissible=true`、流有 1 包但 `complete=false`；两 granule warning 仅 warning、流 `complete=true`、`--strict` 才失败 |
| `sequence_gap_out_of_order_and_bos_eos_rules` | PASS | 断序 0,2,3（missing=1；包仍 3 个、end_sequence [0,2,3]）；回退（backward_by=2）；缺 BOS（first_in_stream 全 false）；缺 EOS（offset=EOF、last_page_index=1）；重复 BOS（两个 BOS 页首包 first_in_stream 均 true）；EOS 后页（eos_page_index=0、2 包、complete=false） |
| `continuation_mismatches_and_unfinished_packet` | PASS | 缺 continued：`continuation_flag_missing`、orphan 255 字节 X、packets done/end；意外 continued：`unexpected_continuation`、orphan "de" 无起点、packets abc/fgh；EOS 未完成包：`incomplete_packet(at_eos=true, len=510)`、packets [abc]、orphan `incomplete_at_eos` |
| `hex_helper_and_json_stability` | PASS | `decode_hex` 支持 `0x`/空白/`:`/混合大小写，拒绝奇数/非 hex；JSON 往返与重复序列化一致 |

开发过程中自检曾暴露 3 处**测试断言/测试数据**错误（非 oracle 解析逻辑）：单页多包时把非首包误期望为 `first_in_stream=true`（按参考语义应为 false）；两处断言误用不存在的 `packet.sequence` 键（应为 `end_sequence`）；`unfinished_packet` 的中间页 granule 误设为 4（无包完成应为 -1，否则按设计会额外产生 granule warning）。均已修正后 17/17。生成器早期另有 3 处人工数错字节数（trailing junk 31 而非 27；`--resync-junk--` 15 而非 16；`empty_page` 第 3 页 35 而非 36 字节），由 `expect` 守卫在生成时报错并已改正，说明期望值不是手写进 JSON 的，而是 oracle 输出 + 粗粒度断言双重校验。

---

## 5. CLI 实测

### 5.1 全 fixture 矩阵（29 个）

用一个内联 Python 驱动逐个调用 oracle 子进程（`D:\Miniconda\python.exe tools\oracle\ogg_oracle.py ...`）：

| 检查 | 结果 |
|---|---|
| `<fixture> --json`：退出码 0，stdout **逐字节等于** `testdata/ogg/expected/<文件名>.json` | **29/29 通过**（修正 stdout 在 Windows 上的 CRLF 翻译为 LF 后） |
| `--check <fixture>`：退出码 = 0（valid/warning_only，13 个）/ 1（invalid，16 个），首词 `OK`/`FAIL` | **29/29 通过** |
| `<fixture> --check --strict`：退出码 = 0（仅 valid，9 个）/ 1（warning_only 4 + invalid 16 = 20 个） | **29/29 通过** |
| `<fixture> --check --json`：退出码同上，stdout 可解析 JSON 且 `valid` 与退出码一致 | **29/29 通过** |
| 汇总 | `fails: none` |

实测输出样例：

```text
$ ogg_oracle.py testdata\ogg\opus_sample.opus --check
OK   opus_sample.opus  status=ok  pages=9 streams=1 packets=303 errors=0 warnings=0
$ ogg_oracle.py testdata\ogg\vorbis_sample.ogg --check
OK   vorbis_sample.ogg  status=ok  pages=3 streams=1 packets=48 errors=0 warnings=0
$ ogg_oracle.py testdata\ogg\trailing_junk.ogg --check
OK   trailing_junk.ogg  status=ok_with_warnings  pages=1 streams=1 packets=1 errors=0 warnings=1
$ ogg_oracle.py testdata\ogg\trailing_junk.ogg --check --strict   # exit=1
FAIL trailing_junk.ogg  status=ok_with_warnings  warning_codes=trailing_junk (--strict)  pages=1 streams=1 packets=1 errors=0 warnings=1
$ ogg_oracle.py testdata\ogg\bad_crc.ogg --check                  # exit=1
FAIL bad_crc.ogg  status=invalid  error_codes=bad_crc  pages=1 streams=0 packets=0 errors=1 warnings=0
$ ogg_oracle.py testdata\ogg\truncated.ogg --check                # exit=1
FAIL truncated.ogg  status=invalid  error_codes=truncated_payload,missing_eos  pages=1 streams=1 packets=2 errors=2 warnings=0
$ ogg_oracle.py testdata\ogg\warn_granule.ogg --check             # exit=0
OK   warn_granule.ogg  status=ok_with_warnings  pages=2 streams=1 packets=1 errors=0 warnings=2
$ ogg_oracle.py testdata\ogg\unfinished_packet.ogg --check        # exit=1
FAIL unfinished_packet.ogg  status=invalid  error_codes=incomplete_packet  pages=2 streams=1 packets=1 errors=1 warnings=0
$ ogg_oracle.py testdata\ogg\max_payload_page.ogg --check         # exit=0
OK   max_payload_page.ogg  status=ok  pages=2 streams=1 packets=1 errors=0 warnings=0
```

`--dump-pages` 样例（`cross_page_packet.ogg`，退出码 0）：

```text
file: cross_page_packet.ogg (868 bytes, sha256 eff6d68e4049be1f974ee91e541f8329fd7a712fce0bd5797ff8003c1c67e358)
pages: 3 (admissible 3)  streams: 1 (complete 1)  packets: 3  packet_bytes: 781  orphaned_partials: 0  junk_bytes: 0

pages (3):
  [0] @0 len=288 hdr=29 ver=0 flags=0x02(bos) granule=1 serial=0x0000eeee seq=0 crc=ok segs=2 payload=259 pkts=1 cont_end=yes adm=yes lacing=[4, 255]
  [1] @288 len=283 hdr=28 ver=0 flags=0x01(continued) granule=-1 serial=0x0000eeee seq=1 crc=ok segs=1 payload=255 pkts=0 cont_end=yes adm=yes lacing=[255]
  [2] @571 len=297 hdr=30 ver=0 flags=0x05(continued|eos) granule=42 serial=0x0000eeee seq=2 crc=ok segs=3 payload=267 pkts=2 cont_end=no adm=yes lacing=[255, 10, 2]
```

文本报告（`continuation_missing.ogg`）中 255 字节残包只出现在 `orphaned_partials`，`packets` 仅含 `done`(4B, granule 1) 与 `end`(3B, granule 2)；finding 给出 `previous_sequence=0`、`orphaned_length=255`、`orphaned_sha256=439d2673…`。完整输出可用 `--json` 查看，`expected/continuation_missing.ogg.json` 与 CLI 输出逐字节一致。

`--crc` 与错误路径：

```text
$ ogg_oracle.py --crc 3d3d21            # exit 0
input_hex: 3d3d21
bytes: 3
crc32: 0x9f858776
crc32_dec: 2676328310
crc32_le_hex: 7687859f
$ ogg_oracle.py --crc 3d3d21 --json     # {"input_hex":"3d3d21","bytes":3,"crc32":"0x9f858776","crc32_int":2676328310,"crc32_le_hex":"7687859f"}
$ ogg_oracle.py --crc zz                # exit 2, stderr: --crc: invalid hex digits ...
$ ogg_oracle.py --crc 0                 # exit 2, stderr: --crc: odd number of hex digits (1)
$ ogg_oracle.py does-not-exist.ogg      # exit 2, stderr: cannot read ... [Errno 2] ...
$ ogg_oracle.py                         # exit 2, stderr: a FILE is required ...
$ ogg_oracle.py empty.ogg --selftest    # exit 2, stderr: --selftest cannot be combined with FILE or --crc
```

---

## 6. 真实样本：oracle 结果与对账

### 6.1 样本与解析结果（数据来自 `expected/<name>.json`；与 CLI `--json` 逐字节一致）

| 样本 | 字节数 | sha256 | 与 `moonmux_backup/testdata` 逐字节一致 | status | 页 | 流 | 包 | 包字节 |
|---|---:|---|---|---|---:|---:|---:|---:|
| `opus_sample.opus` | 66,581 | `fd28caf50f00f08f712c5cc50e014127f78f1183d30e241f6daa2d1fe730829e` | 是 | `ok`（valid，0 error/0 warning） | 9 | 1 | 303 | 65,953 |
| `vorbis_sample.ogg` | 7,742 | `1cc6c480dea5f29766f0aba6e45de6b8d9b0037bc59382c8b1c4f8710371865d` | 是 | `ok`（valid，0 error/0 warning） | 3 | 1 | 48 | 7,597 |

`opus_sample.opus`（serial `0x6231cefc`，流完整 `complete=true`）：

- 页总长：`[47, 89, 9924, 9518, 13454, 14015, 9827, 9364, 343]`；页 granule：`[0, 0, 48000, 96000, 144000, 192000, 240000, 288000, 288312]`；每页完成包数：`[1, 1, 50, 50, 50, 50, 50, 50, 1]`（合计 303）；所有页 CRC 校验通过、version 0、无保留位。
- 首包：OpusHead，19 字节，sha256 `21701d1a…6df8b`，granule 0，`first_in_stream=true`；末包：314 字节，sha256 `8bd9011b…b480`，granule 288312，`last_in_stream=true`；无 0 长包、无跨页包；最大包 334 字节。
- 无 orphan、无垃圾、无 finding。

`vorbis_sample.ogg`（serial `0x21e12f0c`，流完整）：

- 页总长：`[58, 4275, 3409]`；页 granule：`[0, 0, 44100]`；每页完成包数：`[1, 2, 45]`（合计 48）；所有页 CRC 通过。
- 首包：Vorbis 识别头，30 字节，sha256 `8e1e4fbe…d0be`，granule 0，`first_in_stream=true`；末包：219 字节，sha256 `efccdbe7…0ea7`，granule 44100，`last_in_stream=true`；最大包 4140 字节；无 0 长包、无跨页包。
- 无 orphan、无垃圾、无 finding。

### 6.2 与 MoonBit 实现的差分对账（lead 的 `tools/verify_ogg_cli.py`）

lead 在 22:15 左右先同步其 MoonBit Ogg 核心在真实样本上得到 **opus 9 页 303 包、vorbis 3 页 48 包**，与 oracle 的 `pages_total/packets_total` **一致**。随后 lead 的差分脚本 `tools/verify_ogg_cli.py` 以本 oracle 的 `testdata/ogg/expected/*.json` 为基准对 MoonBit CLI（`main.exe verify/dump --json`）做了全量差分，结果 **RESULT: PASS（29 fixtures）**，记录在 `verification/M1-4-ogg-codec-cli.md` §3 与 `verification/logs/ogg-cli-diff.txt`（本 oracle 未调用/运行 MoonBit 代码；该部分由 lead 执行并记录）：

| 差分项 | 结果 |
|---|---|
| verify 分类：`verify <f> --json` 的 `ok` == oracle `expected_valid`，退出码 0/1 对应；valid 无 warning、warning-only 有 warning、invalid 有 error | 29/29 |
| 页差分（valid/warning-only 的 13 个）：`dump --json` 的页数及每页 `offset, total_len, serial, sequence, granule, flags, segments, payload_len` 与 expected JSON 全等 | 全部一致 |
| 包差分：按流逐包比较 `length, first_in_page, last_in_page, first_in_stream, last_in_stream, granule`；oracle 给出 `data_hex` 的包（≤64 B）内容一致 | 全部一致 |
| 真实样本：opus 9 页 / 1 流 / 303 包；vorbis 3 页 / 1 流 / 48 包；verify=OK | 通过 |
| warning-only：`trailing_junk`、`leading_junk`、`junk_between_pages`、`warn_granule` → verify=OK 且 warning>0 | 通过 |
| invalid 16 个：bad_crc、truncated、bad_version、empty、junk_only、truncated_header、truncated_segment_table、seq_gap、missing_bos、missing_eos、continuation_missing、continuation_unexpected、reserved_flags、duplicate_bos、page_after_eos、unfinished_packet → 全部 rejected | 通过 |

另据 `M1-4-ogg-codec-cli.md`：`ogg/fixture_wbtest.mbt` 对 9 个 valid fixture 校验 `parse_pages → encode_pages` **逐字节等于原文件**；`make_fixtures.py --check` 通过；日志 `verification/logs/ogg-cli-diff.txt` 29 行 `PASS`。

**差分过程中被 lead 采纳/对齐的语义**（摘自 `M1-4-ogg-codec-cli.md` §3，与本 oracle 的 expected 一致）：

1. `first_in_stream`/`last_in_stream` 镜像 `BOS`/`EOS` 页标志 + 页内 first/last（不是“流内第 0/最后包”）；跨页包结束后页非 BOS 时 `first_in_stream=false`。MoonBit 初稿的 `packets_emitted==0` 定义已按 oracle/参考语义改回。
2. `last_in_page` 采用 RFC/oracle 语义 = 页的最后一段结束该包（页无尾随未完成包）；Rust 参考内部 `is_last_pck_in_pg` 在存在尾随 partial 时会把最后一个“完成包”标为 last。MoonBit 现实现把对外 flag（oracle/RFC）与内部“页耗尽”状态机（参考公式）分开。
3. `missing EOS`：oracle 判 error → MoonBit `verify_pages` 从 warning 改为 error。
4. `unfinished_packet`：EOS/末尾页以 255 段结束（未完成包）→ error。
5. 垃圾字节：`verify_bytes` 采用 recapture，垃圾只报 warning（与 oracle `trailing_junk`/`leading_junk`/`junk_between_pages` 的 valid 判定一致）。
6. granule 警告：MoonBit 对“含完成包但 granule=-1”以及 granule<-1 报 warning；oracle 的 `warn_granule.ogg` 覆盖了 `granule_set_without_packet_end`（无完成包但 granule=5）与 `granule_minus_one_with_packet_end`（有完成包但 granule=-1）两类，差分通过。oracle 当前**未单独检查 granule<-1**（无 fixture 覆盖，见 §9）。

结论：29 个 fixture 的 verify 判定/退出码、valid/warning-only 的逐页字段、逐包 `length`/granule/边界标志与 ≤64 B 包内容全部与 oracle 期望一致，真实样本页/包计数一致；这是本 oracle 与独立 MoonBit 实现之间的完整差分证据。

### 6.3 外部工具（ffmpeg/ffprobe）对账：**当时未执行**（后续已完成，见 §11）

本机检查结果（2026-12-17 22:20–22:32 多次复查）：

- `Get-Command ffmpeg,ffprobe` / `where.exe` → 未找到；`D:\ffmpeg`、`D:\ffmpeg\bin`、`D:\tools`、`D:\tools\ffmpeg`、`D:\tools\ffmpeg\bin` 均不存在；`D:\` 根目录无 ffmpeg/tools 目录。
- `tools/cache/ffmpeg-master-latest-win64-gpl-shared.zip` 存在（33,434,840 字节，21:36:07），但用 `zipfile.ZipFile` 打开报 **`BadZipFile: File is not a zip file`**（不完整/损坏，未解压；其大小也低于 `tools/fetch_ffmpeg.mjs` 的 50MB 阈值）。按任务要求**没有自行下载/安装/解压**。
- 因此记录：**“ffmpeg 未就绪，未做外部对账”**。已写入 `testdata/ogg/external_reconciliation.json`：

```json
{
  "available": false,
  "status": "not_available",
  "note": "ffmpeg 未就绪，未做外部对账",
  "missing": ["ffmpeg", "ffprobe"],
  "searched": ["PATH (shutil.which)", "env FFMPEG_PATH / FFPROBE_PATH", "D:\\ffmpeg\\bin", "D:\\ffmpeg", "D:\\tools\\ffmpeg\\bin", "D:\\tools\\ffmpeg", "C:\\ffmpeg\\bin", "C:\\Program Files\\ffmpeg\\bin", "C:\\Program Files (x86)\\ffmpeg\\bin", "<repo>/tools/cache/** (extracted archives)"],
  "samples": {}
}
```

- `fixtures.json` 中：`external_tools.available=false, status="not_available", note="ffmpeg 未就绪，未做外部对账"`；两个真实样本 `external_confirmation.status="not_available"`、`confirmed=false`；全部 synthetic fixture 为 `status="not_applicable"`（非 codec 载荷的容器边界样本，不适用 ffmpeg 解码确认）。`testdata/ogg/README.md` 同步注明。
- `ogg_ffmpeg_check.py` 与 `--external` 已实际运行验证：未就绪路径退出码 **3**、写出上述 JSON、`make_fixtures.py --external` 正常完成生成（exit 0）。
- **就绪后的补齐步骤**（无需改代码）：把 ffmpeg/ffprobe 放到 PATH、`D:\ffmpeg\bin`、`D:\tools\ffmpeg\bin` 或 `tools/cache` 下解压目录（或设 `FFMPEG_PATH`/`FFPROBE_PATH`）→ 运行
  `& $py tools\oracle\ogg_ffmpeg_check.py`（退出 0=confirmed，1=mismatch，3=未就绪；`--json` 看详情），随后
  `& $py tools\oracle\make_fixtures.py --write`（或直接 `--external`，或 `python tools\oracle\make_fixtures.py --write`；注意 `--external` 不能与 `--check` 同用）刷新 `fixtures.json`/`README.md`；最后 `make_fixtures.py --check` 应仍为 `check OK`。
- 脚本对每个真实样本会做三件事并记录命令/退出码/输出摘要（stderr 截断 600 字符）：① `ffprobe -v error -count_packets -show_entries format=...:stream=... -of json`，与 oracle 的包数/流信息比对；② `ffmpeg -v error -nostdin -y -i <sample> -map 0:a:0 -c:a copy -f ogg <tmp>\remux.ogg`，用本 oracle 重解析 remux，比较页/流/包数、逐包 sha256 列表与长度列表；③ `ffmpeg -v error -nostdin -i <sample> -map 0:a:0 -f null -` 全量解码。`confirmed` 需 ①ffprobe 成功且 `nb_read_packets == oracle packets_total`、②remux 输出经 oracle 解析 valid 且流/包数一致、③解码退出码 0 同时成立；逐包 sha256 是否与源一致单独记录（`packet_sha256_lists_equal`），不强制（ffmpeg 重封装可能重写头/注释页）。**当前未运行这些命令，故不声称任何 ffmpeg 确认。**

---

## 7. 语料清单（29 个 fixture；完整详情在 `testdata/ogg/fixtures.json` 与 `testdata/ogg/README.md`）

总计（2026-12-17 晚 ffmpeg 对账刷新后）：`testdata/ogg/` 共 **62 个文件、780,129 字节** = fixture 29 个 **144,397** 字节 + expected 29 个 **552,818** 字节 + `fixtures.json` 43,456 字节 + `README.md` 32,075 字节 + `external_reconciliation.json` 7,383 字节。分类：valid **9** / warning_only **4** / invalid **16**；synthetic **27** + real **2**。

| fixture | kind | category | bytes | pages | streams | packets | valid | expected error codes | expected warning codes |
|---|---|---|---:|---:|---:|---:|---|---|---|
| `multi_stream.ogg` | synthetic | valid | 188 | 5 | 2 | 7 | true | — | — |
| `chained.ogg` | synthetic | valid | 133 | 4 | 2 | 5 | true | — | — |
| `zero_len_packet.ogg` | synthetic | valid | 802 | 1 | 1 | 6 | true | — | — |
| `max_page.ogg` | synthetic | valid | 537 | 1 | 1 | 255 | true | — | — |
| `max_payload_page.ogg` | synthetic | valid | 65,340 | 2 | 1 | 1 | true | — | — |
| `cross_page_packet.ogg` | synthetic | valid | 868 | 3 | 1 | 3 | true | — | — |
| `bad_crc.ogg` | synthetic | invalid | 39 | 1 | 0 | 0 | false | `bad_crc` | — |
| `truncated.ogg` | synthetic | invalid | 71 | 1 | 1 | 2 | false | `truncated_payload`, `missing_eos` | — |
| `trailing_junk.ogg` | synthetic | warning_only | 61 | 1 | 1 | 1 | true | — | `trailing_junk` |
| `bad_version.ogg` | synthetic | invalid | 35 | 1 | 0 | 0 | false | `invalid_version` | — |
| `empty.ogg` | synthetic | invalid | 0 | 0 | 0 | 0 | false | `empty_input` | — |
| `junk_only.ogg` | synthetic | invalid | 80 | 0 | 0 | 0 | false | `no_ogg_pages` | — |
| `leading_junk.ogg` | synthetic | warning_only | 50 | 1 | 1 | 1 | true | — | `leading_junk` |
| `junk_between_pages.ogg` | synthetic | warning_only | 73 | 2 | 1 | 2 | true | — | `skipped_junk` |
| `empty_page.ogg` | synthetic | valid | 93 | 3 | 1 | 3 | true | — | — |
| `truncated_header.ogg` | synthetic | invalid | 7 | 0 | 0 | 0 | false | `truncated_header` | — |
| `truncated_segment_table.ogg` | synthetic | invalid | 29 | 0 | 0 | 0 | false | `truncated_segment_table` | — |
| `seq_gap.ogg` | synthetic | invalid | 96 | 3 | 1 | 3 | false | `sequence_gap` | — |
| `missing_bos.ogg` | synthetic | invalid | 65 | 2 | 1 | 2 | false | `missing_bos` | — |
| `missing_eos.ogg` | synthetic | invalid | 62 | 2 | 1 | 2 | false | `missing_eos` | — |
| `continuation_missing.ogg` | synthetic | invalid | 319 | 2 | 1 | 2 | false | `continuation_flag_missing` | — |
| `continuation_unexpected.ogg` | synthetic | invalid | 65 | 2 | 1 | 2 | false | `unexpected_continuation` | — |
| `reserved_flags.ogg` | synthetic | invalid | 32 | 1 | 1 | 1 | false | `reserved_flag_bits` | — |
| `duplicate_bos.ogg` | synthetic | invalid | 87 | 3 | 1 | 3 | false | `duplicate_bos` | — |
| `page_after_eos.ogg` | synthetic | invalid | 58 | 2 | 1 | 2 | false | `page_after_eos` | — |
| `warn_granule.ogg` | synthetic | warning_only | 314 | 2 | 1 | 1 | true | — | `granule_set_without_packet_end`, `granule_minus_one_with_packet_end` |
| `unfinished_packet.ogg` | synthetic | invalid | 570 | 2 | 1 | 1 | false | `incomplete_packet` | — |
| `opus_sample.opus` | real_sample | valid | 66,581 | 9 | 1 | 303 | true | — | — |
| `vorbis_sample.ogg` | real_sample | valid | 7,742 | 3 | 1 | 48 | true | — | — |

关键构造摘要（逐页 lacing/载荷/serial/seq/granule 与期望字段的完整文字见 `testdata/ogg/README.md`；机器可读构造见 `fixtures.json`）：

- **含多包/跨页的 valid**：`zero_len_packet` = 单页 `[0,255,0,255,255,0,0,1,0]`，6 包长度 `[0,255,510,0,1,0]`；`max_page` = 255 个 1 字节包单页 537 字节；`max_payload_page` = p0 `[255]*255` 65025 字节载荷（total 65307）+ p1 `continued|EOS [5]` → 65030 字节包、granule 77；`cross_page_packet` = 3 页 775 字节包（A/B/C = 4/775/2 字节；页 granule `[1,-1,42]`；包 granule `[1,42,42]`）；`empty_page` = 中间 0 段页 27 字节、granule -1；`multi_stream` = A `0x11111111` 3 页 4 包 + B `0x22222222` 2 页 3 包，B 的 EOS 先于 A；`chained` = 流 `0xAAAA`（3 包）完整结束后流 `0xBBBB`（2 包）。
- **坏页/隔离**：`bad_crc`（39 字节，CRC 字段=计算值^0xFFFFFFFF，其余合法）、`bad_version`（35 字节，version=1，CRC 仍正确）→ 页记录保留、`admissible=false`、无流/包。
- **截断**：`truncated`（两页流末页缺 5 载荷字节 → `truncated_payload` + 级联 `missing_eos`，p0 保留 2 包）、`truncated_header`（7 字节 `OggS` 候选）、`truncated_segment_table`（29 字节，声明 5 段只有 2 段表字节）。
- **流状态**：`seq_gap`（0,2,3；缺 1）、`missing_bos`（首页 flags=0）、`missing_eos`（两页后 EOF）、`duplicate_bos`（第 2 页又 BOS）、`page_after_eos`（BOS|EOS 页后同流再来一页）、`reserved_flags`（flags=0x0E，保留位 0x08）、`continuation_missing`（p0 `[4,255]` 未完成，p1 无 continued）、`continuation_unexpected`（p0 完整，p1 `continued|EOS [2,3]`）、`unfinished_packet`（p0 `[3,255]`、p1 `continued|EOS [255]`，EOS 时仍未完成）。
- **垃圾/空**：`trailing_junk`（有效 30 字节页 + 31 字节不含 `OggS` 的垃圾）、`leading_junk`（20 字节前缀 + 有效页，页 offset=20）、`junk_between_pages`（两页间 15 字节垃圾，第 2 页 offset 顺延）、`junk_only`（74 字节文本）、`empty`（0 字节）。
- **granule warning-only**：`warn_granule`（p0 无包完成但 granule=5；p1 完成 258 字节包但 granule=-1；valid=true、流 complete=true、2 warnings）。

**确定性验证**：重新运行 `make_fixtures.py` 前后对当时的 61 个生成物（fixture/expected/manifest/README；不含后来新增的 `external_reconciliation.json`）取 SHA-256，`Compare-Object` 无差异（`deterministic: 61 files unchanged after regeneration`）；随后 `make_fixtures.py --check` 输出 `check OK: 29 fixtures, 29 expected JSON files, fixtures.json, README.md are up to date and match the generator`，退出码 0。`--check` 同时检测 fixture、expected、manifest、README 与生成器不一致以及多余文件。ffmpeg 对账刷新后（§11）`--check` 仍为 OK。

期望 JSON 内容：oracle 完整报告（§3/README schema），含每页全部字段（含 `checksum`、`checksum_calc`、`segments`）、每流全部字段、每包 `length/sha256/granule/start_*/end_*/first_in_*/last_in_*/spans_pages/...`、`orphaned_partials`、`findings`。例如 `cross_page_packet.ogg.json` 中 B 包：`length=775, granule=42, spans_pages=true, start_page_index=0, end_page_index=2, first_in_page=true, last_in_page=false, continued_from_previous_page=true`；C 包：`length=2, granule=42, first_in_page=false, last_in_page=true, last_in_stream=true`。

---

## 8. 供 lead 差分对接的要点

1. **比较层级**：① 页列表逐项（`offset,total_len,version,flags,granule,serial,sequence,checksum_ok,segment_count,segments,payload_len,packet_count`，可选 `checksum`/`checksum_calc`/`admissible`）；② 每流 `serial`、页归属、`has_bos/has_eos`、`sequence_contiguous`、包列表的 `length/sha256/granule/first_in_page/last_in_page/first_in_stream/last_in_stream/spans_pages/start_*/end_*`；③ 顶层 `valid`、`error_codes` 集合、`pages_total/streams_total/packets_total/orphaned_partials_total`。`findings[].message` 是说明文字，不建议逐字比对；建议比对 `code` 集合与关键数值字段（offset/serial/sequence/expected_sequence/orphaned_* 等）。
2. **字段名映射（MoonBit 侧若沿用 Rust 命名）**：`first_in_page ↔ first_packet_pg`，`last_in_page ↔ last_packet_pg`，`first_in_stream ↔ first_packet_stream`，`last_in_stream ↔ last_packet_stream`，`packets[].granule ↔ absgp_page`（结束页 granule），`length ↔ data.length()`，`sha256` 对 `data` 求 SHA-256；`start/end_page_index` 为 oracle 的全局 `pages[]` 下标（解析器返回的页数组下标一致时可直接比）。
3. **可能需要 lead 决策的策略差异（只影响 `valid`/`error_codes`/`warning_codes`/`complete`，不影响正常页字段与包数据）**：

| 场景 | oracle 判定 | 若 MoonBit `verify` 选择不同 |
|---|---|---|
| `trailing_junk.ogg` / `leading_junk.ogg` / `junk_between_pages.ogg` | valid=true，warning；`--check` 0，`--strict` 1 | 若把垃圾当 error：仅这 3 个的 `valid`/退出码不同；页 offset/packets 应仍一致 |
| `warn_granule.ogg` | valid=true，2 个 granule warning；流 complete=true | 若未实现 granule 检查：仅少 2 个 warning；`valid` 仍 true。若把它当 error：`valid=false` 但包数据一致 |
| `reserved_flags.ogg` | error `reserved_flag_bits`；页仍重组（1 包），流 error_codes 含该码 → complete=false；`admissible=true` | Rust 参考忽略保留位；若 MoonBit 不报：`valid` 可能为 true。若报 error 但隔离页：`streams/packets` 会与 oracle 不同（oracle 不隔离） |
| `bad_crc.ogg` / `bad_version.ogg` | 页记录保留（`admissible=false`），无流/包；错误分别 `bad_crc`/`invalid_version` | 若 MoonBit 在页解析阶段直接报错且不返回该页：`pages[]` 为空、但无流/包一致；比较时对这两个坏页 fixture 以 `valid=false` + 错误码为主 |
| `truncated.ogg` | 错误 `["truncated_payload","missing_eos"]`；保留 p0 的 2 包；末尾错误截断页无 page 记录 | 若 MoonBit 只报首个解析错误（不报 missing_eos）：`error_codes` 少 `missing_eos`，其余一致。oracle 认为“已解析出的流缺 EOS”也应报告 |
| `missing_bos` / `missing_eos` / `seq_gap` / `duplicate_bos` / `page_after_eos` / `continuation_*` / `unfinished_packet` | error（完整码表见 README）；完整包仍输出；残包进 `orphaned_partials` | Rust 参考不检查序号/BOS/EOS 完整性；若 MoonBit 尚未实现这些 verify 规则，`valid` 会与 oracle 不同（oracle 视为 invalid）；可按 code 逐项对齐 |
| `first_in_stream`/`last_in_stream` | 按 BOS/EOS 页标志 + 首/末槽（参考语义）：`missing_bos.ogg` 全 false；`duplicate_bos.ogg` 两处 true | 若 MoonBit 采用“流内首/末包”语义：仅在 `missing_bos`/`duplicate_bos`/`page_after_eos` 等畸形流上不同；正常流/真实样本一致 |
| `packets[].granule` | 结束页 granule（同页较早完成的包沿用页值），用 `last_in_page` 区分归属 | 若 MoonBit 仅对 `last_in_page` 的包填 granule、其余填 -1/null：需在比较脚本里做映射（oracle 的 `granule` 等价于参考 `absgp_page`） |

4. 如果 lead 的差分脚本需要**额外字段/额外样本**（例如 `skipped_junk` 中含 `OggS` 片段的场景、`truncated` 首帧、单页空流、`sequence_out_of_order` 的独立 fixture），可在 `make_fixtures.py` 的 `GENERATED` 加一条并重跑；当前 `sequence_out_of_order`、`empty_stream`、1 字节截断等已在 `--selftest` 覆盖但未单独落成 fixture（避免语料膨胀；需要可加）。

---

## 9. 局限与未决

- **外部对账未做**：ffmpeg/ffprobe 未就绪（见 §6.3）。真实样本目前只有“独立 oracle 解析 + 与 lead 的 MoonBit 实现计数一致”两层证据；`ffprobe`/`ffmpeg` 解码/remux 核对待工具可用后运行脚本补齐。未使用/未解压 `tools/cache` 中的损坏 zip。
- **oracle 自检的期望来源**：CRC 三个向量依赖上游公开单测常量；其余自检为“写入器 ↔ 解析器”互验 + 手工推演的字段断言（同一作者实现两侧，存在共同误解风险）。缓解：真实样本页/包计数与 lead 独立的 MoonBit 实现一致；页布局/CRC 与 RFC 及上游向量一致；未用第三方 Ogg 库做独立交叉验证（本机没有）。
- **非 codec 级**：不校验 OpusHead/Vorbis 头合法性、granule 的采样数语义、Vorbis setup；`opus_sample.opus`/`vorbis_sample.ogg` 只验证容器页/包/CRC 与边界标志，不验证解码正确性（待 ffmpeg）。
- **验证策略是 oracle 的判断**：RFC 3533 对 BOS/EOS/序号/垃圾/保留位等部分条款是描述性或 SHOULD；oracle 将缺 BOS/EOS、断序、重复 BOS、EOS 后页、continued 不一致、未完成包、保留位定为 error，垃圾与 granule 不一致定为 warning，CRC 失败/坏版本页隔离。与 MoonBit `verify` 的最终契约应由 lead 确认；页/包内容不受这些策略影响。
- **扫描器**：把任何 `OggS` 候选都按页起点处理（≥27 字节则按头解析；不足 27 字节即 `truncated_header`），因此垃圾若恰含 `OggS`+足够字节会被当坏页而非跳过（`trailing_junk.ogg` 的垃圾不含 `OggS`）；不做 libogg 式多字节重同步窗口/上限；CRC 错页按段表推导长度前进，不做“CRC 失败后从页内再搜 `OggS`”的恢复。
- **granule 检查仅两向 `-1` 规则**（warning），不判断页 granule 单调性、包 granule 归属（同页多包同值，见 §8 映射）。已知与 MoonBit `verify` 的一个未覆盖差异：MoonBit 对 `granule < -1` 且含完成包也报 warning；oracle 当前只把 `granule == -1` 视为哨兵，`granule < -1` 不产生 warning，且没有 fixture 覆盖该输入（29 个 fixture 的 granule 只有 -1/0/正值）。若需对齐可后续加 `granule_negative` warning 与对应 fixture；当前差分未受影响。
- **资源/规模**：整文件读入内存（fixture 最大 65KB；真实样本 66KB），未对超大/恶意输入设上限或做 fuzz 压测（本任务语料刻意很小）；`--check` 仅测结构，不是性能/DoS 评估。
- **上游向量“74 字节”笔误**：见 §3.2；实际 58 字节，CRC 值不变。若 lead 的测试也写死 74 字节数组，需以 `reference/ogg-src/src/crc.rs` 实际数组为准（或仅使用 CRC 期望常量）。
- **`tools/oracle/README.md` 的 WAV 节**：按 wav-porter 的 `wav_oracle.py --help` 与现有文件编写；WAV 的完整用法/证据以其脚本 `--help` 与 `verification/M6-wav.md` 为准（若 wav-porter 后续提供替换文案，直接更新该节即可，不影响 Ogg 部分）。

---

## 10. 结论

- 独立 oracle 已按 RFC 3533 从零实现并自检（17/17），覆盖 CRC 两套互验、页/段表/载荷/CRC、跨页包、逻辑流/链接/交织、BOS/EOS/序号/continued/orphan/granule/垃圾/截断/坏页等全部要求场景。
- 语料与期望已落盘且可确定性重建：29 fixture（含 2 个真实样本原样复制）、29 份 expected、manifest、README；`make_fixtures.py --check` 通过；CLI 的 `--json` 输出与 expected 逐字节一致，`--check`/`--strict`/`--json` 退出码与判定在 29 个 fixture 上全部符合预期。
- **与 MoonBit 实现的差分（lead 执行）：`tools/verify_ogg_cli.py` → RESULT: PASS（29 fixtures）**——verify 分类/退出码 29/29；13 个 valid/warning-only 的逐页字段全等；逐包 `length/granule/first_in_page/last_in_page/first_in_stream/last_in_stream` 与 ≤64 B 包内容一致；16 个 invalid 全部 rejected；真实样本 opus 9 页/303 包、vorbis 3 页/48 包一致（`verification/M1-4-ogg-codec-cli.md` §3、`verification/logs/ogg-cli-diff.txt`）。差分还推动 MoonBit 侧对齐了 `first_in_stream`/`last_in_stream`、`last_in_page`、缺 EOS 为 error、未完成包 error、垃圾 recapture 仅 warning 等语义（见 §6.2）。
- ffmpeg 外部对账：**已于后续完成并 confirmed，见 §11**。\n- 未决/待补：`granule < -1` 的 warning 语义未覆盖（§9）；其余按 `M1-4-ogg-codec-cli.md` 记录。

---

## 11. 后续更新（2026-12-17 晚）：ffmpeg 外部对账已完成

§6.3 的“未就绪”是当时的现场记录；用户随后在工作区安装了便携版 ffmpeg/ffprobe：

- `<workspace>\ffmpeg\bin\ffmpeg.exe`（ffmpeg `n9.1-53-gc00b149001-20261216`）
- `<workspace>\ffmpeg\bin\ffprobe.exe`（ffprobe 同版本）

对 `tools/oracle/ogg_ffmpeg_check.py` 的必要修正（均为验证脚本适配，不涉及 moonmux 实现）：

1. `find_tool` 增加工作区便携安装位置：`<workspace>/ffmpeg/bin`、`<workspace>/ffmpeg`、`<repo>/ffmpeg/bin`（同时仍支持 PATH、`FFMPEG_PATH`/`FFPROBE_PATH` 与原有目录）。
2. 临时目录改为 `_build/tmp_oracle_ffmpeg/run_<pid>`（普通权限目录，结束后 best-effort 删除）。原因：Python `tempfile.mkdtemp` 在 Windows 上创建 0o700 目录，在 DSH 沙箱下会 `PermissionError [WinError 5]` 无法列出/清理；旧脚本因此无法跑完。
3. **ffprobe 的 `nb_read_packets` 只统计音频包**：Opus 不含 `OpusHead`+`OpusTags`（2 个头包），Vorbis 不含 id/comment/setup（3 个头包）。实际：opus 301 = 303 − 2，vorbis 45 = 48 − 3。对账改为与 `oracle packets_total − header_packets` 比较，并记录 `header_packets_excluded_by_ffprobe` / `expected_audio_packets`。
4. **ffmpeg remux 会重写注释头**：`-c:a copy -f ogg` 会重新生成 `OpusTags`/VorbisComment（vendor 变为 ffmpeg 自己的 `Lavf63.16.100`），所以逐包 SHA 列表唯一不同的下标是 1（注释头包）；其余 302/47 个包逐字节相同。对账记录 `differing_packet_indices=[1]`、`only_comment_header_differs=true`，只有“除注释头外全部一致”才算 remux 对账通过；并在 `external_reconciliation.json` 的 `note` 中写明。`packet_sha256_lists_equal`/`packet_length_lists_equal` 仍如实为 `false`（不粉饰）。

实测结果（`D:\Miniconda\python.exe tools\oracle\ogg_ffmpeg_check.py` → exit 0）：

| 样本 | ffprobe | 包数核对 | remux（oracle 重解析） | 全量解码 | 结论 |
|---|---|---|---|---|---|
| opus_sample.opus | codec=opus ch=1 rate=48000 | 301 = 303−2 ✓ | valid, 9 页/1 流/303 包；仅 packet 1（OpusTags）不同 | rc=0 (stderr 空) | **confirmed** |
| vorbis_sample.ogg | codec=vorbis ch=2 rate=44100 | 45 = 48−3 ✓ | valid, 3 页/1 流/48 包；仅 packet 1（VorbisComment）不同 | rc=0 (stderr 空) | **confirmed** |

随后执行：

```powershell
& 'D:\Miniconda\python.exe' tools\oracle\make_fixtures.py --external   # exit 0
& 'D:\Miniconda\python.exe' tools\oracle\make_fixtures.py --check      # check OK
```

`testdata/ogg/external_reconciliation.json` 现为 `available=true, status="confirmed"`，`fixtures.json` 的 `external_tools`/两个真实样本 `external_confirmation` 已刷新为 confirmed；`testdata/ogg/README.md` 同步更新。§6.3 与 §7/§9 中“未就绪/未执行/文件大小”的旧数字仅代表当次快照，以刷新后的文件与本节为准。
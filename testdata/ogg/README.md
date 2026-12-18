# testdata/ogg — Ogg 语料与期望结果

本目录由 `tools/oracle/make_fixtures.py` **确定性生成**（不含时间戳）；不要手工编辑，改生成器或 `tools/oracle/ogg_oracle.py` 后重新生成：

```powershell
D:\Miniconda\python.exe tools\oracle\make_fixtures.py           # 重新生成 fixture / expected / manifest / 本 README
D:\Miniconda\python.exe tools\oracle\make_fixtures.py --check   # 只读校验磁盘内容是否与生成器一致
D:\Miniconda\python.exe tools\oracle\make_fixtures.py --external  # 可选：重新运行 ffmpeg/ffprobe 对账并更新 manifest
```

## 概览

- 语料：**29** 个 fixture = synthetic **27** + real_sample **2**；分类 valid **9** / warning_only **4** / invalid **16**。
- 字节数：fixture 合计 **144397** 字节；expected JSON 合计 **552818** 字节。
- oracle：`tools/oracle/ogg_oracle.py` v1.0.0（独立 Python 实现，规范 RFC 3533；不依赖本库/旧库/Rust 参考实现）。
- 外部对账：已就绪并通过 `ogg_ffmpeg_check.py` 对账（status=confirmed）；细节见 `external_reconciliation.json` 与 `verification/M0-oracle.md`。
- 机器可读索引：`fixtures.json`（含每个文件的字节数、sha256、期望分类/错误码/计数、构造方式、外部确认状态）；期望 JSON 在 `expected/<文件名>.json`（含全部页字段与每包 sha256/长度/granule/边界标志）。

## 判定语义（与 `tools/oracle/README.md` 一致）

- `valid` ⇔ `error_count == 0`；`status` ∈ `ok` / `ok_with_warnings` / `invalid`。warning 不使文件 invalid。
- `--check` 默认：valid（含 warning）→ 退出码 0；invalid → 1；`--check --strict` 时 warning 也判失败；用法/IO 错误 → 2。
- **页级隔离**：版本≠0 或 CRC 校验失败的页仍出现在 `pages[]`（`admissible=false`，带 `error_codes`），但不进入逻辑流/包重组；因此 `bad_crc.ogg`/`bad_version.ogg` 有页记录、无 stream/packet。
- **保留位**：`header_type_flag` 的 0x08+ 位非零是 error（`reserved_flag_bits`），但低 3 位仍可解释，页**不隔离**，照常参与重组。
- **不完整页**（截断的头/段表/载荷）不产生 `pages[]` 记录，细节（期望/可用字节数等）在 `findings`。
- **流校验**：缺 BOS（`missing_bos`）、重复 BOS（`duplicate_bos`）、缺 EOS（`missing_eos`）、EOS 后仍有同流页（`page_after_eos`）、序号断档/倒退（`sequence_gap`/`sequence_out_of_order`）、continued 标志与未完成包不一致（`continuation_flag_missing`/`unexpected_continuation`）、包未完成（`incomplete_packet`）均为 **error**。
- **垃圾**：首个 `OggS` 之前/两页之间被跳过的字节（`leading_junk`/`skipped_junk`）以及最后一页之后不含 `OggS` 的尾随字节（`trailing_junk`）均为 **warning**；纯垃圾/空文件为 error（`no_ogg_pages`/`empty_input`）；任何位置出现 `OggS` 候选但不足 27 字节按 `truncated_header` 处理。
- **granule 一致性**（仅 warning）：页无完成包但 granule≠-1（`granule_set_without_packet_end`），或有完成包但 granule=-1（`granule_minus_one_with_packet_end`）。granule 的 codec 语义不做判断。
- **包重组是结构性的**：即使出现断序/缺 BOS 等 error，只要 lacing 结构完整，完整包仍按顺序输出；`first_in_stream`/`last_in_stream` 按“结束页带 BOS/EOS 且包是该页第一个/最后一个包”计算（镜像 Rust 参考的 `first_packet_stream`/`last_packet_stream`），因此 `missing_bos.ogg` 的包 first_in_stream 均为 false，`duplicate_bos.ogg` 两个 BOS 页的首包都为 true。

## fixture 一览

| 文件 | 类别 | kind | bytes | pages | streams | packets | status | error_codes | warning_codes | 说明 |
|---|---|---|---:|---:|---:|---:|---|---|---|---|
| `multi_stream.ogg` | valid | synthetic | 188 | 5 | 2 | 7 | ok | - | - | 两个逻辑流按页交织（grouped multiplexing）：A 流 3 页 4 包，B 流 2 页 3 包；B 的 EOS 先于 A 的 EOS。 |
| `chained.ogg` | valid | synthetic | 133 | 4 | 2 | 5 | ok | - | - | 两个逻辑流串行链接（chaining）：第一个流完整结束后才开始第二个流。 |
| `zero_len_packet.ogg` | valid | synthetic | 802 | 1 | 1 | 6 | ok | - | - | 含 0 长包以及长度恰为 255/510 的包（以 lacing 0 终止）：验证 [0] 与 [255,0]/[255,255,0] 切分。 |
| `max_page.ogg` | valid | synthetic | 537 | 1 | 1 | 255 | ok | - | - | 单页 255 段载荷的极端页：255 个 1 字节包，page_segments=255，payload_len=255，total_len=537。 |
| `max_payload_page.ogg` | valid | synthetic | 65340 | 2 | 1 | 1 | ok | - | - | RFC 最大页：255 段全 255 → 65025 字节载荷，total_len=65307；该包跨到第 2 页（continued|EOS）才结束，granule 只写在结束页。 |
| `cross_page_packet.ogg` | valid | synthetic | 868 | 3 | 1 | 3 | ok | - | - | 包跨 3 页：A('head')、B(775 字节，page0 开始、page1 整页仅 255 延续、page2 结束)、C('ok')；granule 只写在包结束的页（page1 为 -1）。 |
| `bad_crc.ogg` | invalid | synthetic | 39 | 1 | 0 | 0 | invalid | bad_crc | - | 坏 CRC：页结构完整、版本 0、CRC 字段被写成 计算值^0xFFFFFFFF；期望 bad_crc，页进入 pages[] 但被隔离（不参与组包，无流/包）。 |
| `truncated.ogg` | invalid | synthetic | 71 | 1 | 1 | 2 | invalid | truncated_payload, missing_eos | - | 页尾截断：两页流（p0 BOS 正常，p1 EOS 含 10 字节载荷）在文件末尾被截掉 5 字节；期望 truncated_payload + missing_eos，p0 仍完整解析并产出包。 |
| `trailing_junk.ogg` | warning_only | synthetic | 61 | 1 | 1 | 1 | ok_with_warnings | - | trailing_junk | 有效页后附 31 字节不含 'OggS' 的垃圾：仅 trailing_junk 警告，不影响页/流/包；--check 返回 0，--strict 返回 1。 |
| `bad_version.ogg` | invalid | synthetic | 35 | 1 | 0 | 0 | invalid | invalid_version | - | 非零版本：stream_structure_version=1（该页 CRC 仍按实际字节正确计算）；期望 invalid_version，页进入 pages[] 但被隔离。 |
| `empty.ogg` | invalid | synthetic | 0 | 0 | 0 | 0 | invalid | empty_input | - | 0 字节空文件：期望 empty_input（不是合法 Ogg 物理位流）。 |
| `junk_only.ogg` | invalid | synthetic | 80 | 0 | 0 | 0 | invalid | no_ogg_pages | - | 纯非 Ogg 数据（无 'OggS'）：期望 no_ogg_pages。 |
| `leading_junk.ogg` | warning_only | synthetic | 50 | 1 | 1 | 1 | ok_with_warnings | - | leading_junk | 首个 'OggS' 前有 20 字节前缀垃圾：扫描器按捕获模式重新同步，leading_junk 警告；页 offset 变为 20，内容仍有效。 |
| `junk_between_pages.ogg` | warning_only | synthetic | 73 | 2 | 1 | 2 | ok_with_warnings | - | skipped_junk | 两页之间插入 15 字节不含 'OggS' 的垃圾：按捕获模式重同步，skipped_junk 警告，第二页 offset 顺延，流完整。 |
| `empty_page.ogg` | valid | synthetic | 93 | 3 | 1 | 3 | ok | - | - | 中间含一个 0 段页（page_segments=0，total_len=27，granule=-1，不完成包）：合法，包跨过空页继续由同一流重组。 |
| `truncated_header.ogg` | invalid | synthetic | 7 | 0 | 0 | 0 | invalid | truncated_header | - | 'OggS' 候选后不足 27 字节：期望 truncated_header（available=7, needed=27），不产生页记录。 |
| `truncated_segment_table.ogg` | invalid | synthetic | 29 | 0 | 0 | 0 | invalid | truncated_segment_table | - | 页头条声明 5 个段但段表被截断（只有 2 个段表字节）：期望 truncated_segment_table（available=29, needed=32）。 |
| `seq_gap.ogg` | invalid | synthetic | 96 | 3 | 1 | 3 | invalid | sequence_gap | - | 页序号断序：同流页序号 0,2,3（缺 seq=1）。期望 sequence_gap（expected=1, actual=2, missing_pages=1）；包仍按结构重组（3 包）。 |
| `missing_bos.ogg` | invalid | synthetic | 65 | 2 | 1 | 2 | invalid | missing_bos | - | 流的第一页没有 BOS 标志：期望 missing_bos（offset=0, page_index=0, sequence=0）；包仍重组，first_in_stream 全为 false，complete=false。 |
| `missing_eos.ogg` | invalid | synthetic | 62 | 2 | 1 | 2 | invalid | missing_eos | - | 流在 EOF 结束但无 EOS 页：期望 missing_eos（offset=EOF, last_page_index=1, last_sequence=1）；两包均完整，无 incomplete_packet。 |
| `continuation_missing.ogg` | invalid | synthetic | 319 | 2 | 1 | 2 | invalid | continuation_flag_missing | - | 上一页以 255 结束（包未完）但下一页未置 continued：期望 continuation_flag_missing；丢弃 255 字节残包（进 orphaned_partials），后续新包 'end' 正常重组。 |
| `continuation_unexpected.ogg` | invalid | synthetic | 65 | 2 | 1 | 2 | invalid | unexpected_continuation | - | 上一页没有未完成包但下一页置了 continued：期望 unexpected_continuation；该页首片段 'de'（lacing 2）无起点被丢弃进 orphaned_partials，其后新包 'fgh' 正常重组。 |
| `reserved_flags.ogg` | invalid | synthetic | 32 | 1 | 1 | 1 | invalid | reserved_flag_bits | - | header_type_flag 保留位 0x08 被置位（flags=0x0E）：期望 reserved_flag_bits；页仍按低位 BOS|EOS 参与重组，流有 1 包但 error，complete=false。 |
| `duplicate_bos.ogg` | invalid | synthetic | 87 | 3 | 1 | 3 | invalid | duplicate_bos | - | 同流出现第二个 BOS 页：期望 duplicate_bos（offset=p1 偏移, page_index=1, sequence=1）；3 包仍重组，complete=false。 |
| `page_after_eos.ogg` | invalid | synthetic | 58 | 2 | 1 | 2 | invalid | page_after_eos | - | EOS 页之后同流又出现一页：期望 page_after_eos（offset=p1 偏移）；两包仍重组，has_eos=true 但 complete=false。 |
| `warn_granule.ogg` | warning_only | synthetic | 314 | 2 | 1 | 1 | ok_with_warnings | - | granule_set_without_packet_end, granule_minus_one_with_packet_end | granule 与完成包不一致（仅警告）：p0 无包完成但 granule=5；p1 完成 1 包但 granule=-1。valid=true/status=ok_with_warnings；流 complete=true。 |
| `unfinished_packet.ogg` | invalid | synthetic | 570 | 2 | 1 | 1 | invalid | incomplete_packet | - | EOS 页结束时仍有未完成包（尾段仍为 255）：期望 incomplete_packet（at_eos=true，510 字节，start_page_index=0）；残包进 orphaned_partials，完整包 'abc' 保留。 |
| `opus_sample.opus` | valid | real_sample | 66581 | 9 | 1 | 303 | ok | - | - | 真实 Opus 样本，原样复制自 moonmux_backup/testdata/opus_sample.opus（未改动任何字节）。 |
| `vorbis_sample.ogg` | valid | real_sample | 7742 | 3 | 1 | 48 | ok | - | - | 真实 Vorbis 样本，原样复制自 moonmux_backup/testdata/vorbis_sample.ogg（未改动任何字节）。 |

## 构造与期望明细

### `multi_stream.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；188 字节；sha256 `20055c6818d9da37f067d06aae8ab5678788bcce7748bbccbe984baa296ddbfa`。
- 计数：pages=5，streams=2（complete 2），packets=7，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：A=0x11111111: p0 BOS seq0 granule0 lacing[7,7] 载荷 alpha-0|alpha-1; p1 seq1 granule20 lacing[7] alpha-2; p2 seq2 EOS granule40 lacing[7] alpha-3。B=0x22222222: p0 BOS seq0 granule10 lacing[6] beta-0; p1 seq1 EOS granule30 lacing[6,6] beta-1|beta-2。文件页序 A0,B0,A1,B1,A2。
- 期望 JSON：`testdata/ogg/expected/multi_stream.ogg.json`（sha256 `e0bcd327f2fd31af8ef28d848980a89eb3a0ba32191a8e1619430d373aa5b3bf`）。
- 外部确认：not_applicable

### `chained.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；133 字节；sha256 `cf2609bae8e3cc8db0e937d2303fcc7c5fcb040c5c8f332d44cdbf16a2e7bc9d`。
- 计数：pages=4，streams=2（complete 2），packets=5，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：流1=0x0000AAAA: p0 BOS seq0 granule1 [5,5] c1-a|c1-b; p1 EOS seq1 granule2 [5] c1-c。流2=0x0000BBBB: p0 BOS seq0 granule1 [4] c2-a; p1 EOS seq1 granule2 [4] c2-b。文件页序 流1p0,流1p1,流2p0,流2p1（4 页 2 流 5 包）。
- 期望 JSON：`testdata/ogg/expected/chained.ogg.json`（sha256 `a491c4f7311d51e09836d15bf76ca579f261c800ae5f281706cf851d4cc6ba47`）。
- 外部确认：not_applicable

### `zero_len_packet.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；802 字节；sha256 `64a849b3b18f0f07718c28bd3f96839114ee319ef254f35886c30bdd1349a275`。
- 计数：pages=1，streams=1（complete 1），packets=6，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：serial=0x00000007，单页 flags=BOS|EOS(0x06) seq=0 granule=42；包序列 ['', 'A'*255, 'B'*510, '', 'C', '']（6 包 766 字节）；lacing=[0,255,0,255,255,0,0,1,0]（9 段）。
- 期望 JSON：`testdata/ogg/expected/zero_len_packet.ogg.json`（sha256 `8b1857037973eea8b1bf2ac86e8bc8a7403105e39c476938392912f51776a4c8`）。
- 外部确认：not_applicable

### `max_page.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；537 字节；sha256 `8d4e46c4eb00f1a2de30cd485f85b0c64346509d0c82223442d8c842a895157b`。
- 计数：pages=1，streams=1（complete 1），packets=255，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：serial=0x0000CCCC，单页 flags=BOS|EOS seq=0 granule=255；lacing=[1]*255（255 段）；载荷=字节 0x00..0xFE 各成一个 1 字节包；packet_count=255。
- 期望 JSON：`testdata/ogg/expected/max_page.ogg.json`（sha256 `4fa589f0e1b34102102152ade57e7e04c3cc592dbb71ebe9c316d0ab9f4f5c81`）。
- 外部确认：not_applicable

### `max_payload_page.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；65340 字节；sha256 `a863b77d5b9d9ddd55056074c3468d46880c1c1c1855056a0020932f388cdac3`。
- 计数：pages=2，streams=1（complete 1），packets=1，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：serial=0x0000DDDD: p0 BOS seq0 granule=-1 lacing=[255]*255（65025 字节，包前半，无包完成）; p1 flags=continued|EOS seq1 granule=77 lacing=[5]（5 字节）；合成一个 65030 字节包。载荷为确定性字节 (i*31+7)&0xFF, i=0..65029。
- 期望 JSON：`testdata/ogg/expected/max_payload_page.ogg.json`（sha256 `b4dcbc8a1cbfa6e36750201ff30f0f7f57d4abe07ae7de7da46e6a1ceb2abd4b`）。
- 外部确认：not_applicable

### `cross_page_packet.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；868 字节；sha256 `eff6d68e4049be1f974ee91e541f8329fd7a712fce0bd5797ff8003c1c67e358`。
- 计数：pages=3，streams=1（complete 1），packets=3，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：serial=0x0000EEEE: p0 BOS seq0 granule=1 lacing=[4,255] 载荷 'head'+B[0:255]（A 完成，B 未完成）; p1 continued seq1 granule=-1 lacing=[255] 载荷 B[255:510]（无包完成）; p2 continued|EOS seq2 granule=42 lacing=[255,10,2] 载荷 B[510:775]+'ok'（B、C 完成）。B[i]=(i*7+3)&0xFF。
- 期望 JSON：`testdata/ogg/expected/cross_page_packet.ogg.json`（sha256 `25b74d888844946c353a31d908148a0075e13787970f7a6a166307e257f9c6b9`）。
- 外部确认：not_applicable

### `bad_crc.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；39 字节；sha256 `6912ba354290d0892b464b4d70aa92b46b725a76f3b9aee38175800337fa8337`。
- 计数：pages=1，streams=0（complete 0），packets=0，orphaned_partials=0。
- 期望错误码：`['bad_crc']`；期望警告码：`（无）`。
- 构造：serial=0x0000BAD0，单页 flags=BOS|EOS seq=0 granule=0 lacing=[11] 载荷 'hello world'；先算正常 CRC，再把 CRC 字段覆盖为 crc^0xFFFFFFFF（其余字节不变）。
- 期望 JSON：`testdata/ogg/expected/bad_crc.ogg.json`（sha256 `1e2bde96bbc7fa65913429d01e5b1b83c258eb03de9b0ad057941804affec93c`）。
- 外部确认：not_applicable

### `truncated.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；71 字节；sha256 `dd6926d60b4052b4c60e0c593310e9bd329281a43e5fd515216f2823b5de2995`。
- 计数：pages=1，streams=1（complete 0），packets=2，orphaned_partials=0。
- 期望错误码：`['truncated_payload', 'missing_eos']`；期望警告码：`（无）`。
- 构造：serial=0x0000C0DE: p0 BOS seq0 granule=1 lacing=[3,5] 载荷 'abc'+'hello'; p1 EOS seq1 granule=2 lacing=[6,4] 载荷 'world!'+'tail'（39 字节）。文件 = (p0+p1) 去掉最后 5 字节，即 p1 只有 34/39 字节（5/10 载荷字节）。
- 期望 JSON：`testdata/ogg/expected/truncated.ogg.json`（sha256 `a3aaf419c48c6110720b496ae83eebdbe4d80ccb11b83482125761e52d63c890`）。
- 外部确认：not_applicable

### `trailing_junk.ogg`

- 分类：**warning_only**（`expected_valid=true`，`status=ok_with_warnings`）；61 字节；sha256 `177cfe43f6c357bc702d33f66c649adc30e18557dd707bf9232d28a8f62b8c2e`。
- 计数：pages=1，streams=1（complete 1），packets=1，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`['trailing_junk']`。
- 构造：有效单页流 serial=0x00000042 flags=BOS|EOS seq=0 granule=1 lacing=[2] 载荷 'ok'（27 头 + 1 段表 + 2 载荷 = 30 字节）；后接垃圾 0xDEADBEEF*3 + 'junk after eos' + 5 个 0x00（12+14+5=31 字节），文件共 61 字节。
- 期望 JSON：`testdata/ogg/expected/trailing_junk.ogg.json`（sha256 `ce89293a2b8d4acde8951091cd37ed5ab816ebd14e93e3980142ed003ee9692e`）。
- 外部确认：not_applicable

### `bad_version.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；35 字节；sha256 `e1fa52c58659ee3cec5a87e1a28a96a3c29b4b8271f81cfce1291698514ed5b4`。
- 计数：pages=1，streams=0（complete 0），packets=0，orphaned_partials=0。
- 期望错误码：`['invalid_version']`；期望警告码：`（无）`。
- 构造：serial=0x00000BAD，单页 flags=BOS|EOS seq=0 granule=0 lacing=[7] 载荷 'version'；version 字段=1，CRC 覆盖含 version=1 的整页（零 CRC 字段）→ checksum_ok=true。
- 期望 JSON：`testdata/ogg/expected/bad_version.ogg.json`（sha256 `d8dace5407ac9e186831280f81cc901a2ecb417b4c2fb559bb3a00482121d06d`）。
- 外部确认：not_applicable

### `empty.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；0 字节；sha256 `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`。
- 计数：pages=0，streams=0（complete 0），packets=0，orphaned_partials=0。
- 期望错误码：`['empty_input']`；期望警告码：`（无）`。
- 构造：空文件，0 字节，sha256=e3b0c442...b855。
- 期望 JSON：`testdata/ogg/expected/empty.ogg.json`（sha256 `16e73f9dac2c77efa8cafa8bc232980a98a10d7005372c1830c204ff7c5b0c29`）。
- 外部确认：not_applicable

### `junk_only.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；80 字节；sha256 `f10bd1bfc3d97a25dd0ee89b8eb2cad5f5daf982c324a6d902ce05bdb2cbdcd6`。
- 计数：pages=0，streams=0（complete 0），packets=0，orphaned_partials=0。
- 期望错误码：`['no_ogg_pages']`；期望警告码：`（无）`。
- 构造：文本 'this is definitely not an ogg bitstream\n' 重复 2 次（74 字节），不含 'OggS'。
- 期望 JSON：`testdata/ogg/expected/junk_only.ogg.json`（sha256 `5eb4662b00a473c344ce4957ba9af1effc15226b209f1ca723f14c45931de643`）。
- 外部确认：not_applicable

### `leading_junk.ogg`

- 分类：**warning_only**（`expected_valid=true`，`status=ok_with_warnings`）；50 字节；sha256 `139c14fee77c2f877ef6c38625fa257e6177aaaf8a15e12ee62d6fc259e8aeb4`。
- 计数：pages=1，streams=1（complete 1），packets=1，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`['leading_junk']`。
- 构造：前缀 'ID3-ish-prefix-bytes'（20 字节，不含 OggS）+ 有效单页流 serial=0x00000042 flags=BOS|EOS seq=0 granule=1 lacing=[2] 'ok'。
- 期望 JSON：`testdata/ogg/expected/leading_junk.ogg.json`（sha256 `de46175913149cdaf262ac8b506a9a7cfeda2b84b207c361af9ff3c6d42e17d9`）。
- 外部确认：not_applicable

### `junk_between_pages.ogg`

- 分类：**warning_only**（`expected_valid=true`，`status=ok_with_warnings`）；73 字节；sha256 `14a81b19e341646ddac623c8db2a10c9c7e782e911a1da73eec18356d670f4ae`。
- 计数：pages=2，streams=1（complete 1），packets=2，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`['skipped_junk']`。
- 构造：serial=0x00000043: p0 BOS seq0 granule=1 [1] 'a'; 中间垃圾 '--resync-junk--'（15 字节）; p1 EOS seq1 granule=2 [1] 'b'。
- 期望 JSON：`testdata/ogg/expected/junk_between_pages.ogg.json`（sha256 `0dae569ff53c693c153275618bffaa4a9fa187dc7ce29c1d316ca54a700a70ca`）。
- 外部确认：not_applicable

### `empty_page.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；93 字节；sha256 `1b484f5b42d9edc917ad54b73ccd0803f299269513004ead67c91b2247cb72c2`。
- 计数：pages=3，streams=1（complete 1），packets=3，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：serial=0x0000E0E0: p0 BOS seq0 granule=5 [3] 'one'; p1 seq1 无 flags granule=-1 segments=[] payload=''（27 字节）; p2 EOS seq2 granule=9 [3,3] 'two'|'end'。
- 期望 JSON：`testdata/ogg/expected/empty_page.ogg.json`（sha256 `d09672482f7bbbd7ee4f8e350b61b9cd43b9422b023abf3f00c18bf86e7dc5e5`）。
- 外部确认：not_applicable

### `truncated_header.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；7 字节；sha256 `3997804a6c589948eb4dfea6e5beb58fba83ca48b723c9157e98971070bea91e`。
- 计数：pages=0，streams=0（complete 0），packets=0，orphaned_partials=0。
- 期望错误码：`['truncated_header']`；期望警告码：`（无）`。
- 构造：7 字节：'OggS' + version 0x00 + flags 0x02 + 1 个 0x00，随后 EOF。
- 期望 JSON：`testdata/ogg/expected/truncated_header.ogg.json`（sha256 `887fa01b969d2737908fc5cff2a8edbdbe9635a2ae4abbb5dddac9c8895b36b9`）。
- 外部确认：not_applicable

### `truncated_segment_table.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；29 字节；sha256 `38418f1f53f2a7a67a9646a76f03ebbeddac6ea365652587ec424d8aaad86381`。
- 计数：pages=0，streams=0（complete 0），packets=0，orphaned_partials=0。
- 期望错误码：`['truncated_segment_table']`；期望警告码：`（无）`。
- 构造：取 serial=0x12345678 seq=3 granule=11 flags=BOS|EOS、lacing=[10]*5 载荷 'P'*50 的 82 字节页，截为前 29 字节（27 头 + 2 段表字节）。
- 期望 JSON：`testdata/ogg/expected/truncated_segment_table.ogg.json`（sha256 `73ebe0740c86dbbe62770a924b2cfa08e25d12b5d42f9045805854696e9f52ff`）。
- 外部确认：not_applicable

### `seq_gap.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；96 字节；sha256 `4bf42ce0ac1b44be1a1d37a2fe520d7365b8245c7b863970dc5d2eccc1c55481`。
- 计数：pages=3，streams=1（complete 0），packets=3，orphaned_partials=0。
- 期望错误码：`['sequence_gap']`；期望警告码：`（无）`。
- 构造：serial=0x0000A1A1: p0 BOS seq0 granule=1 [4] 'zero'; p1 seq2 granule=2 [3] 'two'; p2 EOS seq3 granule=3 [5] 'three'。
- 期望 JSON：`testdata/ogg/expected/seq_gap.ogg.json`（sha256 `eec60294f2816ea242ac86aaf986600207578f69673f91e9f021f26dc1d51e58`）。
- 外部确认：not_applicable

### `missing_bos.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；65 字节；sha256 `cd3ce9f2d9ca125e1c5a3882b2b31b55154eca0ad1b829286b469780b12aa6f5`。
- 计数：pages=2，streams=1（complete 0），packets=2，orphaned_partials=0。
- 期望错误码：`['missing_bos']`；期望警告码：`（无）`。
- 构造：serial=0x0000B0B0: p0 flags=0 seq0 granule=1 [5] 'first'; p1 EOS seq1 granule=2 [4] 'last'。
- 期望 JSON：`testdata/ogg/expected/missing_bos.ogg.json`（sha256 `bbb2462763e6f7dc7c0df5b73717e838f66bdb5b9aafa02d9f374384aa1bf9f4`）。
- 外部确认：not_applicable

### `missing_eos.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；62 字节；sha256 `d1ddb13dedd3759e44f96c0394056c6ef296fa0fd13a7d720540f441070cd7e5`。
- 计数：pages=2，streams=1（complete 0），packets=2，orphaned_partials=0。
- 期望错误码：`['missing_eos']`；期望警告码：`（无）`。
- 构造：serial=0x0000E0E1: p0 BOS seq0 granule=1 [3] 'one'; p1 无 flags seq1 granule=2 [3] 'two'; 文件到此结束。
- 期望 JSON：`testdata/ogg/expected/missing_eos.ogg.json`（sha256 `a0b0bd09052f921d11d1ff209797c239141a2cf8632f97530123a784c79bceee`）。
- 外部确认：not_applicable

### `continuation_missing.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；319 字节；sha256 `a021736adfd729392ca24343b18e015a4a41673dfd2a3f4436f9b385ffeec8c2`。
- 计数：pages=2，streams=1（complete 0），packets=2，orphaned_partials=1。
- 期望错误码：`['continuation_flag_missing']`；期望警告码：`（无）`。
- 构造：serial=0x0000C0C0: p0 BOS seq0 granule=1 lacing=[4,255] 载荷 'done'+'X'*255（'done' 完成，'X'*255 为未完成包开头）; p1 EOS seq1 granule=2 flags=EOS（无 continued）lacing=[3] 载荷 'end'。
- 期望 JSON：`testdata/ogg/expected/continuation_missing.ogg.json`（sha256 `63083bfcabe523d99ad6166cfd9cd16001e17671716496ea2647bb10ef5191d5`）。
- 外部确认：not_applicable

### `continuation_unexpected.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；65 字节；sha256 `4334d08254797a0feeb09d3077c8656de97d66a90ccb52334ed9c995282e2b5c`。
- 计数：pages=2，streams=1（complete 0），packets=2，orphaned_partials=1。
- 期望错误码：`['unexpected_continuation']`；期望警告码：`（无）`。
- 构造：serial=0x0000C1C1: p0 BOS seq0 granule=1 [3] 'abc'; p1 flags=continued|EOS seq1 granule=9 lacing=[2,3] 载荷 'de'+'fgh'。
- 期望 JSON：`testdata/ogg/expected/continuation_unexpected.ogg.json`（sha256 `da016825d1ceb5b9a8fa101277f75db3bf5f6f6b1cecd579448ee27b310c954f`）。
- 外部确认：not_applicable

### `reserved_flags.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；32 字节；sha256 `b5aad909b2b056e97f0b5b723eff563a83c27aeabc955ae5214e0a7fd47ff5d2`。
- 计数：pages=1，streams=1（complete 0），packets=1，orphaned_partials=0。
- 期望错误码：`['reserved_flag_bits']`；期望警告码：`（无）`。
- 构造：serial=0x0000F00D，单页 flags=0x0E（bos|eos|reserved 0x08）seq=0 granule=3 lacing=[4] 载荷 'data'，CRC 正常。
- 期望 JSON：`testdata/ogg/expected/reserved_flags.ogg.json`（sha256 `9f75b755292138dac10796bd44bc345afb65e84adcb2bc409537d9054d2f86b4`）。
- 外部确认：not_applicable

### `duplicate_bos.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；87 字节；sha256 `77ceda33a35bacb4e201752816177ddf71468ea13b5bcb034dc77c21e75c3874`。
- 计数：pages=3，streams=1（complete 0），packets=3，orphaned_partials=0。
- 期望错误码：`['duplicate_bos']`；期望警告码：`（无）`。
- 构造：serial=0x0000D0D0: p0 BOS seq0 granule=1 [1] 'a'; p1 BOS seq1 granule=2 [1] 'b'; p2 EOS seq2 granule=3 [1] 'c'。
- 期望 JSON：`testdata/ogg/expected/duplicate_bos.ogg.json`（sha256 `1e27c4639b20f7cd6c0a6a330371533ccce0a3d2e233f52d954beedabae72744`）。
- 外部确认：not_applicable

### `page_after_eos.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；58 字节；sha256 `04b07c1843f889d2d61c8b935dc17e2a03db5ae9c9e4919c3d34ac0146f50d54`。
- 计数：pages=2，streams=1（complete 0），packets=2，orphaned_partials=0。
- 期望错误码：`['page_after_eos']`；期望警告码：`（无）`。
- 构造：serial=0x0000EAEA: p0 BOS|EOS seq0 granule=1 [1] 'a'; p1 无 flags seq1 granule=2 [1] 'b'。
- 期望 JSON：`testdata/ogg/expected/page_after_eos.ogg.json`（sha256 `0ea600396bf21159ceb43d75d1313a0164c395e4c4470eabb3e59360ddf6b021`）。
- 外部确认：not_applicable

### `warn_granule.ogg`

- 分类：**warning_only**（`expected_valid=true`，`status=ok_with_warnings`）；314 字节；sha256 `111dd3a715dbbbb477720e3aa5f153e1fd9a599b6750189197d9f9824724cbf9`。
- 计数：pages=2，streams=1（complete 1），packets=1，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`['granule_set_without_packet_end', 'granule_minus_one_with_packet_end']`。
- 构造：serial=0x0000C2C2: p0 BOS seq0 granule=5 lacing=[255] 载荷 'G'*255（包未完，无包完成，granule 应为 -1）; p1 continued|EOS seq1 granule=-1 lacing=[3] 载荷 'END'（完成 258 字节包，granule 不应为 -1）。
- 期望 JSON：`testdata/ogg/expected/warn_granule.ogg.json`（sha256 `455efb4c9b808f346cc424ce1684a87b994dd5efbd89b224c9c6fcf4214783dd`）。
- 外部确认：not_applicable

### `unfinished_packet.ogg`

- 分类：**invalid**（`expected_valid=false`，`status=invalid`）；570 字节；sha256 `391d0d35b7a40db54b398d3c0770e707702c67eb9ed40a3be5abbf9a81863795`。
- 计数：pages=2，streams=1（complete 0），packets=1，orphaned_partials=1。
- 期望错误码：`['incomplete_packet']`；期望警告码：`（无）`。
- 构造：serial=0x0000C3C3: p0 BOS seq0 granule=3 lacing=[3,255] 载荷 'abc'+'X'*255; p1 continued|EOS seq1 granule=-1 lacing=[255] 载荷 'Y'*255（仍无终止段）。
- 期望 JSON：`testdata/ogg/expected/unfinished_packet.ogg.json`（sha256 `a3f510c5f128c5352f3f8445d33b7999c76dbbabe529f6cdcc4b05c555aee58a`）。
- 外部确认：not_applicable

### `opus_sample.opus`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；66581 字节；sha256 `fd28caf50f00f08f712c5cc50e014127f78f1183d30e241f6daa2d1fe730829e`。
- 计数：pages=9，streams=1（complete 1），packets=303，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：逐字节复制 moonmux_backup/testdata/opus_sample.opus；sha256 与源文件一致；期望 status=ok、无 error/warning。
- 期望 JSON：`testdata/ogg/expected/opus_sample.opus.json`（sha256 `54881c0e3681a7b604fa7ad9811b0ed15308b3c3593a144686cb1133d2bf0a8e`）。
- 外部确认：confirmed

### `vorbis_sample.ogg`

- 分类：**valid**（`expected_valid=true`，`status=ok`）；7742 字节；sha256 `1cc6c480dea5f29766f0aba6e45de6b8d9b0037bc59382c8b1c4f8710371865d`。
- 计数：pages=3，streams=1（complete 1），packets=48，orphaned_partials=0。
- 期望错误码：`（无）`；期望警告码：`（无）`。
- 构造：逐字节复制 moonmux_backup/testdata/vorbis_sample.ogg；sha256 与源文件一致；期望 status=ok、无 error/warning。
- 期望 JSON：`testdata/ogg/expected/vorbis_sample.ogg.json`（sha256 `6210cda10f5911fc90882989adb8b3f161475cf2633b7e80b864d16c235873f2`）。
- 外部确认：confirmed

## 外部对账

- 状态：`confirmed` — ffprobe/ffmpeg 对账通过（ffprobe 的 nb_read_packets 只数音频包，不含 Opus/Vorbis 头包；ffmpeg remux 会重写注释头 packet，其余包逐字节一致；全量解码通过）
- ffmpeg：`<workspace>\ffmpeg\bin\ffmpeg.exe`；ffprobe：`<workspace>\ffmpeg\bin\ffprobe.exe`；版本：ffmpeg version n9.1-53-gc00b149001-20261216 Copyright (c) 2000-2026 the FFmpeg developers
- `opus_sample.opus`：status=confirmed，confirmed=True — ffprobe codec=opus channels=1 rate=48000 audio_packets=301 (oracle 303 total - 2 headers = 301 audio, match=True); remux valid=True packets=303 sha_equal=False comment_header_only_diff=True; decode rc=0
- `vorbis_sample.ogg`：status=confirmed，confirmed=True — ffprobe codec=vorbis channels=2 rate=44100 audio_packets=45 (oracle 48 total - 3 headers = 45 audio, match=True); remux valid=True packets=48 sha_equal=False comment_header_only_diff=True; decode rc=0
- 真实样本仍由独立 oracle 完整解析（页/流/包/CRC/边界），期望 JSON 不依赖 ffmpeg。

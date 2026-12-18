# tools/oracle — 独立 oracle（Ogg + WAV）

本目录放**独立于 moonmux 实现**的验证工具，只用 Python 标准库，供 MoonBit 重写做差分验证：

| 文件 | 作用 |
|---|---|
| `ogg_oracle.py` | **RFC 3533 Ogg 独立 oracle**：Ogg CRC-32、页解析/校验、按逻辑流重组包、JSON 报告、自检，以及一个独立 Ogg 写入器（页/包切分）。不 import/调用本库、旧库或 Rust 参考实现。 |
| `make_fixtures.py` | Ogg 语料确定性生成器：生成 `testdata/ogg/` 的 27 个边界样本 + 2 个真实样本、29 份期望 JSON、`fixtures.json` 与 `testdata/ogg/README.md`。`--check` 只读校验。 |
| `ogg_ffmpeg_check.py` | 可选的 ffmpeg/ffprobe 外部对账（仅真实样本；只查找已安装工具，**从不下载/安装**；未就绪时记录“ffmpeg 未就绪，未做外部对账”并退出 3）。 |
| `wav_oracle.py` | WAV oracle（由 wav-porter 提供，见下方 [WAV oracle](#wav-oracle)）。 |

> 运行环境：`D:\Miniconda\python.exe`（Python 3.13；不要用 WindowsApps 的 python stub）。所有脚本只用标准库。
> 工作目录示例均为 `<repo>`。

---

## Ogg oracle 快速开始

```powershell
$py = 'D:\Miniconda\python.exe'
$o  = 'tools\oracle\ogg_oracle.py'

& $py $o testdata\ogg\cross_page_packet.ogg              # 人类可读报告（摘要+页表+流+包+findings）
& $py $o testdata\ogg\cross_page_packet.ogg --json       # 完整 JSON（权威格式；与 expected/*.json 逐字节一致，LF 换行）
& $py $o testdata\ogg\cross_page_packet.ogg --dump-pages # 仅页表（文本）
& $py $o testdata\ogg\multi_stream.ogg --check           # 只输出一行判定；退出码 0=valid / 1=invalid
& $py $o testdata\ogg\trailing_junk.ogg --check --strict # warning 也算失败（退出码 1）
& $py $o testdata\ogg\bad_crc.ogg --check --json         # 打印完整 JSON，同时按 validity 返回退出码
& $py $o --crc 3d3d21                                    # 0x9f858776（b"==!"）
& $py $o --selftest                                      # 17 个内建自检（CRC 向量/交叉验证/写入器/解析器/全部错误类）
```

退出码：

| 模式 | 0 | 1 | 2 |
|---|---|---|---|
| 报告模式（默认 / `--json` / `--dump-pages`） | 分析完成（**即使文件 invalid 也返回 0**） | — | 用法错误 / 读文件失败 |
| `--check` | `valid`（`error_count==0`；warning 不失败） | invalid；或带 `--strict` 时存在 warning | 用法错误 / 读文件失败 |
| `--check --json` | 同上（stdout 为完整 JSON） | 同上 | 同上 |
| `--selftest` | 全部通过 | 存在失败用例 | 用法错误 |
| `--crc HEX` | 计算成功 | — | hex 非法 |

`--crc` 的输入是十六进制字节（忽略空白、`:`、`_`、`-`，允许 `0x` 前缀、大小写混合）；输出 `0x` 前缀 8 位小写十六进制。`--crc ... --json` 输出 `{input_hex, bytes, crc32, crc32_int, crc32_le_hex}`。

---

## Ogg JSON 报告 schema（`--json` 与 `expected/<name>.json`）

顶层对象（键顺序固定，`ensure_ascii=False`、2 空格缩进、LF 换行；**不含绝对路径、时间戳、耗时**，可逐字节复现）：

| 字段 | 类型 | 含义 |
|---|---|---|
| `oracle` / `oracle_version` / `spec` | str | `"ogg_oracle.py"` / `"1.0.0"` / `"RFC 3533 (Ogg encapsulation format version 0)"` |
| `file` | obj | `{name, size, sha256}`；`name` 为文件 basename，`sha256` 为整个文件字节的小写 hex |
| `valid` | bool | `error_count == 0`；**warning 不影响 valid** |
| `status` | str | `ok`（无 finding）/ `ok_with_warnings`（仅 warning）/ `invalid`（≥1 error） |
| `error_count` / `warning_count` | int | finding 条数（非去重） |
| `error_codes` / `warning_codes` | [str] | 按首次出现顺序去重的 code 列表 |
| `pages_total` / `pages_admissible` | int | 结构完整并记录到 `pages[]` 的页数 / 其中 `admissible=true` 的页数 |
| `streams_total` / `streams_complete` | int | 逻辑流数（按首次出现顺序）/ `complete=true` 的流数 |
| `packets_total` / `total_packet_bytes` | int | 所有流输出的完整包数 / 字节总数 |
| `orphaned_partials_total` | int | 被丢弃的残包片段总数 |
| `junk_bytes_total` | int | 被跳过的垃圾字节总数（`leading_junk` + `skipped_junk` + `trailing_junk`） |
| `pages` | [Page] | 所有结构完整的页（含 CRC 失败/版本非 0 的页） |
| `streams` | [Stream] | 按 serial 首次出现顺序 |
| `findings` | [Finding] | 所有 error/warning，含触发顺序 |

### Page（`pages[]` 元素）

| 字段 | 含义 |
|---|---|
| `index` | 全局页下标（0 起，与 `streams[].pages` 对应） |
| `offset` / `total_len` / `header_len` | 文件内起始偏移 / 整页字节数 / `27 + segment_count` |
| `version` | `stream_structure_version`（合法值 0） |
| `flags` / `flags_hex` | `header_type_flag` 原始字节 / `"0x.."` |
| `continued` / `bos` / `eos` | `flags & 0x01 / 0x02 / 0x04` |
| `reserved_bits` | `flags & 0xF8`（应为 0） |
| `granule` | `granule_position`，signed int64（`-1` 表示该页无包完成） |
| `serial` / `serial_hex` | `bitstream_serial_number` uint32 / `"0x%08x"` |
| `sequence` | `page_sequence_number` uint32 |
| `checksum` / `checksum_hex` | 页内存储的 CRC 字段 uint32 / hex |
| `checksum_calc` / `checksum_calc_hex` | 按规范把 CRC 字段清零后对整页重算的 CRC-32（`0x04c11db7`，初值 0，不反射，末不异或） |
| `checksum_ok` | `checksum == checksum_calc` |
| `segment_count` / `segments` | `page_segments`（0..255）/ lacing 值列表（每项 0..255） |
| `payload_len` | `sum(segments)`；`total_len = 27 + segment_count + payload_len` |
| `packet_count` | **在该页完成**的包数（`segments` 中 `<255` 的项数；被丢弃的残片/孤立片段不计入包） |
| `ends_with_continued` | 最后一个 segment == 255（包延续到下一页；空段页为 false） |
| `admissible` | `version == 0 and checksum_ok`；**只有 admissible 页参与逻辑流/包重组** |
| `error_codes` | 归属该页的 error code（`invalid_version` / `bad_crc` / `reserved_flag_bits`） |

页内偏移（相对页起点，与 RFC 3533 §6 一致）：capture 0–3 `"OggS"`；version 4；flags 5；granule 6–13（LE int64）；serial 14–17（LE uint32）；sequence 18–21（LE uint32）；CRC 22–25（LE uint32）；page_segments 26；segment table 27..；payload 紧随其后。

### Stream（`streams[]` 元素）

| 字段 | 含义 |
|---|---|
| `serial` / `serial_hex` | 逻辑流标识 |
| `pages` | 该流的全局页下标列表（只含 admissible 页，文件顺序） |
| `page_offsets` / `page_sequences` | 与 `pages` 一一对应的文件偏移 / 页序号 |
| `page_count` / `first_page_index` / `last_page_index` | 页数 / 首页、末页的全局下标 |
| `bos_page_index` / `eos_page_index` | 首个带 BOS 标志的页下标（无则 `null`）/ 首个带 EOS 标志的页下标（无则 `null`） |
| `has_bos` / `has_eos` | 流中是否出现过 BOS / EOS 标志 |
| `first_sequence` / `last_sequence` | 首/末页序号 |
| `sequence_contiguous` | 无 `sequence_gap` 且无 `sequence_out_of_order` |
| `complete` | `has_bos and has_eos and error_codes == []`（`error_codes` 已并入该流 admissible 页的页级 error，如 `reserved_flag_bits`） |
| `packet_count` / `bytes_total` | `len(packets)` / 包字节总数 |
| `first_packet_sha256` / `last_packet_sha256` | 首/末包 sha256（无包则 `null`） |
| `packets` | [Packet]，按结束顺序 |
| `orphaned_partials` | [Orphan]，被丢弃的残包片段（无起点的 continued 片段、缺 continued 标志的未完成包、EOF/EOS 时未完成包） |
| `error_codes` / `warning_codes` | 归属该流的 code（按出现顺序去重；页级 `reserved_flag_bits` 也在内，故该 fixture 的 stream 不算 complete） |

### Packet（`streams[].packets[]` 元素）

| 字段 | 含义 |
|---|---|
| `index` | 流内包下标（0 起） |
| `length` / `sha256` | 包字节数 / 包内容的 SHA-256（小写 hex） |
| `granule` | **结束页**的页级 `granule`（等于参考实现的 `absgp_page`）。注意：Ogg 只定义“该页最后一个完成包”的 granule；同页更早完成的包沿用同一页值，用 `last_in_page` 可判断归属 |
| `start_page_index` / `start_page_offset` / `start_sequence` / `start_segment_index` | 包第一个字节所在页下标/文件偏移/页序号/段下标 |
| `end_page_index` / `end_page_offset` / `end_sequence` / `end_segment_index` | 包最后一个字节（终止段）所在页下标/文件偏移/页序号/段下标 |
| `first_in_page` | 包在其**结束页**上占据第 0 个包槽（镜像 `first_packet_pg`；续包结束于该页时也为 true） |
| `last_in_page` | 包的终止段是结束页的最后一个 segment（镜像 `last_packet_pg`） |
| `first_in_stream` | `结束页带 BOS 标志 and first_in_page`（镜像 `first_packet_stream`；**不是**简单的 index==0） |
| `last_in_stream` | `结束页带 EOS 标志 and last_in_page`（镜像 `last_packet_stream`） |
| `spans_pages` | `start_page_index != end_page_index` |
| `continued_from_previous_page` | 结束页 `continued` 标志为真且包为第 0 槽（即包开头在上一页） |
| `data_hex` | **仅当 `length <= 64`** 时出现的包内容 hex（小写），便于人工核对；大包不含此键，以 `sha256` + `length` 为准 |

`first_in_stream` / `last_in_stream` 按标志计算（与 RustAudio/ogg 的 `Packet` 字段一致）：`missing_bos.ogg` 中所有包 `first_in_stream=false`；`duplicate_bos.ogg` 中两个 BOS 页的首包都为 true。

### Orphan（`streams[].orphaned_partials[]` 元素）

`{reason, has_start, length, sha256, start_page_index, start_page_offset, start_sequence, start_segment_index, end_page_index, end_sequence, end_segment_index}`

- `reason`: `continuation_flag_missing`（有合法起点的未完成包，下一页未置 continued，被丢弃） / `unexpected_continuation`（continued 片段无起点，`has_start=false`） / `incomplete_at_eos`（EOS 页结束时仍未完成） / `incomplete_at_eof`（EOF 时仍未完成且流无 EOS）。
- 残片**不会**进入 `packets`，其信息只在这里和对应 finding 中；`end_*` 为该片段最后一个已消费 segment 的位置。

### Finding（`findings[]` 元素）

通用字段：`severity`（`error`|`warning`）、`code`、`message`（英文、确定性）。流级 finding 另含 `serial`、`serial_hex`。定位字段：`offset`（相关页/字节的文件偏移）、`page_index`（全局页下标，若适用）、`sequence`。

**错误（error，使文件 invalid）：**

| code | 触发条件 | 主要附加字段 |
|---|---|---|
| `empty_input` | 0 字节文件 | `offset=0`, `size=0` |
| `no_ogg_pages` | 非空文件找不到任何 `OggS` 且未解析出页 | `offset=0`, `length`, `sha256` |
| `truncated_header` | 找到 `OggS` 候选但剩余 <27 字节（文件尾） | `offset`, `available`, `needed=27`, `sha256` |
| `truncated_segment_table` | 页头 27 字节完整但段表超出文件尾 | `offset`, `available`, `needed=27+segment_count`, `segment_count`, `version`, `flags`, `granule`, `serial`, `serial_hex`, `sequence` |
| `truncated_payload` | 段表完整但载荷不足 | `offset`, `available`（整页可用字节）, `needed`（整页声明字节）, `header_len`, `payload_expected`, `payload_available`, `segment_count`, `segments`, `version`, `flags`, `granule`, `serial`, `serial_hex`, `sequence`, `checksum` |
| `invalid_version` | 页 `version != 0`；页记录保留但 `admissible=false`（隔离） | `offset`, `page_index`, `version`, `serial`, `serial_hex`, `sequence` |
| `bad_crc` | 页 CRC 不匹配；页记录保留但 `admissible=false`（隔离） | `offset`, `page_index`, `serial`, `serial_hex`, `sequence`, `checksum`（存储值）, `checksum_calc`（重算值） |
| `reserved_flag_bits` | `flags & 0xF8 != 0`；页**不隔离**，仍按低 3 位参与重组 | `offset`, `page_index`, `flags`, `reserved_bits`, `serial`, `serial_hex`, `sequence` |
| `missing_bos` | 流的第一张 admissible 页没有 BOS 标志 | `offset`, `page_index`, `serial`, `serial_hex`, `sequence` |
| `duplicate_bos` | 流中非首页又出现 BOS 标志 | `offset`, `page_index`, `serial`, `serial_hex`, `sequence` |
| `sequence_gap` | 页序号 ≠ 上一页序号+1（mod 2³²）且向前跳（差值 < 2³¹） | `offset`, `page_index`, `serial`, `serial_hex`, `sequence`, `expected_sequence`, `previous_sequence`, `missing_pages` |
| `sequence_out_of_order` | 页序号相对期望值倒退（差值 ≥ 2³¹，视为回退/重复） | `offset`, `page_index`, `serial`, `serial_hex`, `sequence`, `expected_sequence`, `previous_sequence`, `backward_by` |
| `page_after_eos` | 已见过 EOS 后同 serial 又出现页 | `offset`, `page_index`, `serial`, `serial_hex`, `sequence`, `eos_page_index`, `eos_sequence` |
| `continuation_flag_missing` | 上一页以 255 结束（有未完成包）但本页未置 continued；残包丢弃 | `offset`（本页）, `page_index`, `sequence`, `previous_sequence`, `orphaned_length`, `orphaned_sha256`, `orphaned_start_page_index`, `orphaned_start_sequence` |
| `unexpected_continuation` | 本页置了 continued 但没有未完成包可续；无起点片段丢弃 | `offset`（起始页）, `page_index`（起始页）, `sequence`, `orphaned_length`, `orphaned_sha256`, `orphaned_end_page_index`, `orphaned_end_sequence` |
| `incomplete_packet` | 流结束时仍有未完成包：EOS 页以 255 结束（`at_eos=true`），或 EOF 时未完成（`at_eos=false`） | `offset`（EOS 页偏移，或 EOF）, `page_index`/`sequence`（EOS 页，或 `null`）, `at_eos`, `start_page_index`, `start_page_offset`, `start_sequence`, `start_segment_index`, `length`, `sha256` |
| `missing_eos` | 流在 EOF 结束但从未出现 EOS 标志（在 EOF 检查；即使文件因截断提前结束也会报） | `offset=EOF`, `serial`, `serial_hex`, `last_page_index`, `last_page_offset`, `last_sequence` |

**警告（warning，不使文件 invalid；`--check` 默认仍返回 0，`--strict` 才失败）：**

| code | 触发条件 | 主要附加字段 |
|---|---|---|
| `leading_junk` | 首个 `OggS` 之前的非空字节被跳过 | `offset=0`, `length`, `sha256`（junk 的 sha256） |
| `skipped_junk` | 两页之间重同步时跳过的字节 | `offset`（junk 起点）, `length`, `sha256` |
| `trailing_junk` | 最后一页之后、不含 `OggS` 候选的尾随字节 | `offset`（尾随起点）, `length`, `sha256` |
| `granule_set_without_packet_end` | 本页无包完成（`packet_count==0`）但 `granule != -1` | `offset`, `page_index`, `sequence`, `granule`, `packets_ended=0` |
| `granule_minus_one_with_packet_end` | 本页有包完成但 `granule == -1` | `offset`, `page_index`, `sequence`, `granule=-1`, `packets_ended` |

**finding 产生顺序**：先扫描/页级 finding（文件偏移顺序：leading/skipped junk、页级错误、trailing junk）；随后按文件页顺序产生重组过程中的流级 finding（BOS/EOS/序号 → granule warning → 续包残片/孤立片段）；最后按流首次出现顺序追加 EOF 检查（`missing_eos`，然后 `incomplete_packet` 或收尾 orphan）。`error_codes`/`warning_codes` 是 finding code 的去重保序列表。

### 语义/策略要点（差分对账前请读）

1. **扫描**：从当前位置查找 `OggS`。两页之间/首页之前的字节被跳过；若整文件无 `OggS` 且无页 → `no_ogg_pages`。最后一页之后剩余数据若不含完整 `OggS` 候选 → 仅 `trailing_junk` warning；**但任何位置出现 `OggS` 候选而不足 27 字节都是 `truncated_header` error**，不当作垃圾忽略。
2. **页隔离**：`admissible = (version == 0 and checksum_ok)`。CRC 失败或版本非 0 的页仍记录在 `pages[]`（字段齐全、`checksum_ok`/`admissible`/`error_codes` 如实），但**不进入流/包重组**。`reserved_flag_bits` 是 error 但不隔离页。非 admissible 页的 serial 不创建流。
3. **截断页**：`truncated_segment_table` / `truncated_payload` 的页不产生 `pages[]` 记录（细节在 finding 的 `available/needed/...`），扫描在该处停止；之前已解析的页与流保留。
4. **包重组是结构性的**：按 lacing 值切包（255 继续，<255 终止）；`continued` 标志与未完成包状态不一致时，把受影响片段丢入 `orphaned_partials` 并报 error，但**其余结构完整的包仍输出**。断序/缺 BOS/EOS/重复 BOS/EOS 后页等错误不阻止相邻完整包被重组（例如 `seq_gap.ogg` 仍输出 3 个包）。
5. **`granule == -1` 规则**：仅检查 `packet_count==0 ⇔ granule==-1` 这一 codec 无关部分，违反时是 **warning**；不解释 codec 的 granule 语义。
6. **`complete`**：`has_bos && has_eos && error_codes==[]`；`error_codes` 包含该流 admissible 页的页级 error（`reserved_flag_bits`）与流级 error。warning 不影响 `complete`（`warn_granule.ogg` 的流 complete=true）。
7. **`packets[].granule`**：取结束页的 `granule`（所有在该页完成的包同值）。若需要“仅最后一个完成包拥有 granule”，用 `last_in_page` 过滤。
8. **`packet_count` 容易混淆的三种计数**：页级 `packet_count` = 在该页完成的包数；流级 `packet_count` = 输出的完整包数；`packets_total` = 所有流完整包总数。`orphaned_partials` 不计入任何包数。
9. **空页/零段页**：`page_segments=0`、`payload_len=0`、`total_len=27` 合法；空段页 `granule=-1` 不触发 granule warning。`continued=1` 且无段且无未完成包 → `unexpected_continuation`；`continued=0` 且无段但有待续包 → `continuation_flag_missing` 并丢弃残包。
10. **`--check` 的“有效”**：默认只要求无 error；`trailing_junk.ogg`、`leading_junk.ogg`、`junk_between_pages.ogg`、`warn_granule.ogg` 是 `valid=true`/`ok_with_warnings`，`--check` 退出 0，`--check --strict` 退出 1。如果 MoonBit 的 `verify` 选择把尾随垃圾当错误，则只应影响这 4 个 warning_only fixture 的 `valid`/退出码判定；页/流/包数据仍应一致。

---

## 独立写入器（fixture 生成 & 自检用）

`ogg_oracle.py` 导出以下函数（`make_fixtures.py` 与 `--selftest` 使用；也是任务要求的“独立 Ogg 写入器”）：

```python
import ogg_oracle as ogg

ogg.lace_packet(data)                 # 单个完整包的 lacing 列表：255*(n//255) + [n%255]；空包 -> [0]；255 倍数以 0 结尾
ogg.lace_packets(packets)             # -> (segments, payload)：把若干完整包首尾相接成一个页的段表/载荷（不做分页）
ogg.encode_page(serial, sequence, granule, segments, payload=b"", flags=0,
                version=0, checksum_override=None)   # 单页 -> bytes，自动算 CRC 并写入；所有头字段调用方可控
ogg.encode_packets_page(serial, sequence, packets, granule=-1, flags=0,
                        version=0, checksum_override=None)  # 单页装入若干完整包
ogg.calc_page_crc(page)               # 对完整页（CRC 字段视为 0）重算 CRC
ogg.crc32(data, crc=0) / crc32_table(...) / crc32_bitwise(...)  # 同一 CRC-32 的查表/逐位实现（互相校验）
ogg.analyze(data, name="<memory>")    # 返回完整报告 dict（不抛异常；畸形输入变成 findings）
ogg.analyze_file(path) / ogg.dumps_report(report) / ogg.check_ok(report, strict=False) / ogg.check_line(...)
```

- `encode_page` 校验：serial/sequence 为 uint32、granule 为 int64（`-1` 编码为 8 个 `0xff`）、`0<=len(segments)<=255`、每个 lacing ∈ 0..255、`sum(segments)==len(payload)`；否则 `ValueError`。
- `checksum_override=<uint32>` 把指定值写入 CRC 字段而不写计算值——用于构造 `bad_crc.ogg`（其它字节保持合法）；正常用法不传。
- 任意 flags（含 BOS/EOS/continued/保留位）、任意 version、null 页（`segments=[], payload=b""`）、255 段页、65025 字节载荷页均可直接写；空页会由 `encode_page(..., segments=[], payload=b"")` 生成 27 字节页。
- 跨页包由调用方手工设计每页 `segments/payload`（如 `cross_page_packet.ogg`、`max_payload_page.ogg`、`continuation_*.ogg`）；`lace_packets` 只负责整包拼页，段数 >255 时 `encode_page` 会拒绝。
- 写入器不解析/校验 codec 负载，也不做自动分页/序列号管理；它是 fixture/自检工具，不是生产 muxer。

---

## 语料生成与 fixture 一览（`testdata/ogg/`）

```powershell
& $py tools\oracle\make_fixtures.py            # 重新生成：27 synthetic + 2 real + 29 expected + fixtures.json + README.md
& $py tools\oracle\make_fixtures.py --check    # 只读校验：fixture/expected/manifest/README 是否与生成器逐字节一致，且无多余文件；输出 check OK 或 PROBLEM 列表
& $py tools\oracle\make_fixtures.py --external # 先写 fixture，再跑 ogg_ffmpeg_check.py 更新 external_reconciliation.json，再写 manifest/README
& $py tools\oracle\ogg_ffmpeg_check.py         # 单独运行外部对账（= --external 中的步骤）；--json 打印结果，--no-write 不写文件
```

- 真实样本：`testdata/ogg/opus_sample.opus`、`testdata/ogg/vorbis_sample.ogg` 从 `moonmux_backup/testdata/` **逐字节复制**（sha256 与源一致），期望 JSON 由 oracle 独立解析生成。
- 合成样本：由上述写入器构造，覆盖多流交织/链接、0 长包、255 段页、65025 载荷页、跨页包（3 页）、坏 CRC、坏版本、页尾截断、段表截断、头截断、尾/首/页间垃圾、纯垃圾、空文件、空段页、断序/回退、缺/重复 BOS、缺 EOS、EOS 后页、continued 缺失/意外、保留标志位、未完成包、granule 异常（warning）。
- 每个 fixture 的字节数、sha256、分类（`valid` / `warning_only` / `invalid`）、期望错误/警告码、页/流/包计数、构造方法与外部确认状态都在 **`testdata/ogg/fixtures.json`**；逐页逐包的完整期望在 **`testdata/ogg/expected/<文件名>.json`**（CLI `--json` 输出与之逐字节相同）；中文构造明细见 **`testdata/ogg/README.md`**（由生成器渲染）。
- 当前统计：**29** 个 fixture（synthetic 27 + real 2；valid 9 / warning_only 4 / invalid 16），fixture 合计 **144,397** 字节，expected 合计 **552,818** 字节。
- 生成器不含时间戳/耗时/临时路径，重复运行逐字节一致；`--check` 通过即证明磁盘内容未漂移。
- 差分用法建议：对每个 fixture 跑 `ogg_oracle.py <file> --json` 与 MoonBit 输出，逐字段比较 `pages[]`（offset/total_len/version/flags/continued/bos/eos/reserved_bits/granule/serial/sequence/checksum_ok/segment_count/segments/payload_len/packet_count/ends_with_continued/admissible）、`streams[].packets[]` 的 `length`/`sha256`/`granule`/边界标志，以及 `valid`/`error_codes` 集合；`findings[].message` 是自然语言，不建议逐字比对。

### 外部对账（ffmpeg/ffprobe，可选、仅测试用）

`ogg_ffmpeg_check.py` 只查找**已安装**的工具（`FFMPEG_PATH`/`FFPROBE_PATH` 环境变量、PATH、`D:\ffmpeg\bin`、`D:\ffmpeg`、`D:\tools\ffmpeg\bin`、`D:\tools\ffmpeg`、`C:\ffmpeg\bin`、`C:\Program Files\ffmpeg\bin`、工作区便携安装 `<workspace>/ffmpeg/bin`、`<repo>/ffmpeg/bin`、`<repo>/tools/cache/**` 里已解压的 `ffmpeg.exe`/`ffprobe.exe`），**从不下载或安装**。对两个真实样本依次做：`ffprobe -count_packets` 核对 codec/声道/采样率/包数；`ffmpeg -c:a copy -f ogg <tmp>/remux.ogg` 后用本 oracle 重解析 remux 并比较页/流/包数与逐包 sha256 列表；`ffmpeg -f null -` 全量解码。结果写入 `testdata/ogg/external_reconciliation.json`（无时间戳/耗时/临时路径），并汇总进 `fixtures.json` 的 `external_tools` 与真实样本的 `external_confirmation`。

对账的两个 ffmpeg 语义（2026-12-17 实测后写入脚本，非放水）：

- `ffprobe` 的 `nb_read_packets` **只数音频包**，不数 codec 头包（Opus 2 个：OpusHead+OpusTags；Vorbis 3 个：id+comment+setup）。因此比较 `nb_read_packets == oracle packets_total − header_packets`（opus 301=303−2，vorbis 45=48−3），JSON 记录 `header_packets_excluded_by_ffprobe` 与 `expected_audio_packets`。
- `ffmpeg -c:a copy -f ogg` remux 会**重写注释头**（vendor 变为 ffmpeg 自己的 `Lavf…`）。所以逐包 sha256 列表唯一不同的下标是 1（OpusTags / VorbisComment）；其余包必须逐字节一致（`differing_packet_indices=[1]`、`only_comment_header_differs=true`）；`packet_sha256_lists_equal` 仍如实记录 `false`。remux 对账要求“完全一致”或“仅注释头不同”，再加 remux 经 oracle 解析 valid、流/包数一致。

- 退出码：`0` = 可用且全部确认；`1` = 可用但存在不一致；`3` = ffmpeg/ffprobe 未就绪（已记录“ffmpeg 未就绪，未做外部对账”）；`2` = 用法/异常。
- 写入 `external_reconciliation.json` 后需重新运行 `make_fixtures.py`（或直接 `make_fixtures.py --external`）让 manifest/README 反映最新状态；`make_fixtures.py --check` 会按当前 `external_reconciliation.json` 校验 manifest。
- **本机当前状态（2026-12-17 晚更新）**：用户安装了便携 ffmpeg/ffprobe 于 `<workspace>\ffmpeg\bin\`（`ffmpeg n9.1-53-gc00b149001-20261216` / ffprobe 同版本）。`external_reconciliation.json` 已刷新为 `available=true, status="confirmed"`：opus 与 vorbis 均 confirmed（ffprobe 音频包数 = 总包数 − 头包数；remux valid 且仅注释头 packet 不同；全量解码 rc=0）。`fixtures.json` 的 `external_tools` 与真实样本的 `external_confirmation` 同步为 confirmed。早期“未就绪/not_available”记录只是当时现场，完整过程见 `verification/M0-oracle.md` §11。
- **Windows 沙箱注意**：脚本的临时 remux 目录用 `_build/tmp_oracle_ffmpeg/run_<pid>`（普通权限）而非 Python `tempfile.mkdtemp`（0o700 目录在 DSH 沙箱下无法列出/清理，会 `[WinError 5]`）。

---

## `--selftest` 覆盖范围（17 例，全部通过）

1. `crc_upstream_vectors`：`b"==!"`→`0x9f858776`；上游 58 字节页→`0x3d4e946d`；其前 27 字节→`0x7b374db8`（向量常数取自 `reference/ogg-src/src/crc.rs` 测试；上游实际为 58 字节 = 27+1+30，任务文字中的“74 字节”与上游数组不符，详见 `verification/M0-oracle.md`）。
2. `crc_bitwise_vs_table_and_incremental`：40 组确定性输入上逐位实现 == 查表实现，分段增量 == 一次性。
3. `writer_lacing`：长度 0..65030 的 lacing；空包 `[0]`；255 倍数以 0 终止。
4. `writer_page_layout_crc_and_roundtrip`：29 字节页的 RFC 偏移、小端字段、CRC 字段清零规则、granule=-1、解析回环。
5. `zero_length_and_255_multiple_packets`：`[0,255,0,255,255,0,0,1,0]`、6 包（0/255/510/0/1/0 字节）。
6. `cross_page_packet_granule_and_flags`：3 页 775 字节包、页 granule `[1,-1,42]`、包 flags 与 `granule`。
7. `max_page_255_segments_and_max_payload`：255 段/255 个 1 字节包；65025 载荷页（65307 字节，RFC 最大页）+ 65030 字节跨页包。
8. `interleaved_and_chained_streams`：grouped（5 页→2 流 7 包）与 chained（2+2 页→2 流 5 包）。
9. `empty_page_and_empty_stream_pages`：中间 0 段页（27 字节、granule=-1）合法；BOS|EOS 空段页为 0 包完整流。
10. `bad_crc_and_bad_version_quarantine_pages`：坏 CRC / version=1 页记录保留、`admissible=false`、不建流。
11. `truncated_page_keeps_earlier_pages`：末尾截 5 字节：前页保留、`truncated_payload` + `missing_eos`、字段精确值。
12. `truncated_header_and_segment_table`：<27 字节头、段表截断；无页记录。
13. `junk_trailing_leading_between_and_non_ogg`：尾/首/页间垃圾 warning 与 offset；纯垃圾/空文件 error；`--check` 与 `--strict`。
14. `reserved_flags_granule_warnings_and_reserved_page`：保留位 error 但页参与重组；两种 granule warning 仅 warning。
15. `sequence_gap_out_of_order_and_bos_eos_rules`：断序/回退、缺 BOS/EOS、重复 BOS、EOS 后页的 code/字段/流状态/flags。
16. `continuation_mismatches_and_unfinished_packet`：缺/意外 continued、EOS 时未完成包；orphan 的长度/sha256/起止位置。
17. `hex_helper_and_json_stability`：`--crc` hex 解析、JSON 往返与确定性序列化。

---

## WAV oracle

WAV 侧的独立 oracle 由 wav-porter 提供：`tools/oracle/wav_oracle.py`（自包含，标准库）。常用命令：

```powershell
& $py tools\oracle\wav_oracle.py --check        # 校验 testdata/wav/expected.json、fixtures、fuzz 语料与 roundtrip 输出（MoonBit 写路径）
& $py tools\oracle\wav_oracle.py --quiet --check  # 只打印 RESULT 行
& $py tools\oracle\wav_oracle.py --dump <file.wav>  # 打印单个 WAV 的解析元数据/样本
& $py tools\oracle\wav_oracle.py                # 重新生成 testdata/wav/expected.json
```

WAV 语料/期望在 `testdata/wav/`（`expected.json`、真实/合成 WAV、`fuzz/`、`roundtrip/`）；证据与局限见 `verification/M6-wav.md`（wav-porter 产出）。`--help` 为权威用法说明。

---

## 独立性与局限

- **独立性**：`ogg_oracle.py` 的解析/CRC/写入逻辑按 RFC 3533 从零实现（CRC 逐位+查表两套互验），实现时未参照任何 moonmux 旧 Ogg 代码，也未调用/链接 Rust 参考实现；只把 `reference/ogg-src/src/crc.rs` 单元测试中的 3 个公开 CRC 常量作为自检向量，并在代码中注明来源。fixture 期望由同一 oracle 独立解析生成；真实样本的页/包计数与 lead 的 MoonBit 实现（opus 9 页/303 包、vorbis 3 页/48 包）一致，属于独立的实现间对账。
- **下游差分结果**：lead 的 `tools/verify_ogg_cli.py` 以本目录 `expected/*.json` 为基准对 MoonBit CLI 做全量差分，**29/29 fixture PASS**（verify 分类/退出码、valid/warning-only 逐页字段、逐包 length/granule/边界标志、≤64 B 包内容、invalid 全部 rejected、真实样本 9 页/303 包与 3 页/48 包）；记录见 `verification/M1-4-ogg-codec-cli.md` §3 与 `verification/logs/ogg-cli-diff.txt`。
- **局限**：
  - 不判断 codec 语义（Opus/Vorbis 头合法性、granule 的采样数含义、Vorbis setup 等）；只做容器结构。
  - `first_in_stream`/`last_in_stream` 按 BOS/EOS 页标志 + 页内位置计算（镜像参考实现的字段语义），不是“流内下标 0/最后”。
  - 缺 BOS/EOS、断序、保留位、granule 一致性等是**本 oracle 的验证策略**（部分超出 Rust 参考实现，RFC 3533 对部分条款是 SHOULD/描述性）；策略冲突时以 `expected/*.json` 的 `valid`/`error_codes` 为 oracle 判定，页/包数据本身不受这些策略影响。
  - 只做整文件内存解析（非流式），没有 Ogg Skeleton、多路复用时间对齐、seek/重同步窗口上限等逻辑；不对恶意超大输入做资源限制（fixture 都很小）。
  - 扫描器把“任何位置出现的 `OggS` 候选”都当作页起始：若垃圾中恰好含 `OggS` 且后随 ≥27 字节，会按页校验并报错，而不是当普通垃圾跳过。`trailing_junk.ogg` 的垃圾特意不含 `OggS`。
  - 外部对账依赖 ffmpeg/ffprobe；2026-12-17 晚已用工作区便携安装完成并 confirmed（见上）；ffprobe 只数音频包、ffmpeg remux 重写注释头，已按实测语义对账。
  - `data_hex` 仅对 ≤64 字节的包输出；大包请用 `sha256` + `length`。
- 验证记录、自检与 CLI 实测输出、fixture 清单、未决问题见 `verification/M0-oracle.md`。

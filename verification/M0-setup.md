# M0 — 环境、参考快照与基线（2026-12-17）

> 重写范围与里程碑见 `docs/SCOPE.md`；参考源映射见 `docs/PORTING.md`。
> 本文件记录 **开工基线**：目录、工具链、参考快照、可用/不可用工具、已做的初始决定。

## 1. 目录与旧库

| 项 | 值 |
|---|---|
| 新仓库 | `<repo>`（本仓库；git 历史已整理为单一干净提交，不再引用旧哈希） |
| 旧库 | 原 `moonmux/` 已改名 `<workspace>\moonmux_backup`（HEAD `bac31f3`，只读参考；代码不复制） |
| 旧库资料 | `_inspection/` 审查报告仍留在工作区根（面向旧库，行号不对应新库） |
| 新库跟踪 | 参考源快照在 `reference/`（排除发布包）；oracle/fixture 在 `tools/oracle/`、`testdata/`；证据在 `verification/` |

`moonmux/` 的已跟踪文件在整个重写过程中没有被旧代码覆盖；`git status` 干净后才提交。

## 2. 工具链（当前 latest，不使用旧 pin）

| 工具 | 版本 / 路径 |
|---|---|
| moon | `0.1.20261207 (454d7df 2026-12-07)` — `<workspace>\.mooninstall\extracted\bin\moon.exe`（不在 PATH） |
| moonc | `v1.0.0-rc2+ca74ebe6d (2026-12-04)` |
| moonrun | `0.1.20261207 (454d7df 2026-12-07)` |
| `MOON_HOME` | `<workspace>\.mooninstall\extracted`（每个 pwsh 调用都设置） |
| Python | `D:\Miniconda\python.exe` 3.13（oracle 只用标准库） |
| Node | v24.16.0（下载参考源/ffmpeg 尝试、部分脚本） |
| ffmpeg/ffprobe | **用户安装的便携版**：`<workspace>\ffmpeg\bin\{ffmpeg,ffprobe}.exe`（ffmpeg `n9.1-53-gc00b149001-20261216`）；仅测试/对账用，非运行时依赖 |
| ffmpeg/ffprobe | **未安装**（PATH、`D:\ffmpeg`、`D:\tools\ffmpeg` 均无；下载尝试因网络/权限未完成，见 §4） |
| bash | 不可用（Git Bash 启动失败）；所有 `.sh` 脚本不用于本仓库的验证入口 |

**所有 `moon` 命令都用 `--deny-warn --target native`，且不 pin 旧工具链**——旧库 P1 的教训（旧工具链 `--deny-warn` 失败被 pin 遮盖）不再出现。

## 3. 参考源快照

`reference/SOURCES.json` 记录 commit/日期/tar.gz sha256；解包源码在 `reference/ogg-src/`、`reference/hound-src/`。

| 组件 | 仓库 | 版本 / commit | 日期 | 许可 | tar.gz sha256 |
|---|---|---|---|---|---|
| Ogg | RustAudio/ogg | 0.9.1 / `2a34e08e36cf3ed438005ccb113d8c596032cdaf` | 2025-01-12 | BSD-3-Clause | `2e79f8a9…16da` |
| WAV | ruuda/hound | 3.5.1 / `9a11bf0f8229e6f990b4365b1332c9aec5317d9d` | 2026-08-09 | Apache-2.0 | `5f0c7820…7d92` |
| 文件 I/O | moonbitlang/x | 0.5.10（moon.mod；缓存离线可用） | — | Apache-2.0 | 生产文件 I/O 仅在 `cmd/main`（`cli/` 零导入，纯参数解析）；各包仅在测试中导入 `moonbitlang/x/fs` 读 fixture |

参考源与许可全文随仓库保存（`reference/*-src/LICENSE|license`），`THIRD_PARTY.md`/`NOTICE` 已登记。

## 4. 环境限制与未完成项

1. **ffmpeg 外部对账（2026-12-17 晚已完成）**：早先自动下载失败（GitHub API 403 / 直连超时；`tools/cache` 的 33,434,840 B 部分是损坏 zip，已作废）。用户随后在工作区安装便携版 ffmpeg/ffprobe（`<workspace>\ffmpeg\bin`）。已修复脚本的两处 Windows/ffmpeg 适配（搜索工作区路径；scratch 目录改用 `_build/tmp_oracle_ffmpeg` 避开沙箱对 0o700 tempdir 的拒绝），并按实测语义对账（ffprobe `nb_read_packets` 只数音频包 = 总数 − 头包数；ffmpeg remux 仅重写注释头 packet）。结果：`ogg_ffmpeg_check.py` exit 0，`external_reconciliation.json` → `status=confirmed`；`make_fixtures.py --external` exit 0；`--check` OK。详见 `verification/M0-oracle.md` §11、`verification/M1-4-ogg-codec-cli.md` §2.1。
2. **无 bash**：所有验证用 `moon`、`D:\Miniconda\python.exe`、Node、PowerShell 完成；未写/未跑 `.sh` 脚本。
3. 本机没有旧 CI pin 的 `0.1.20261117` 工具链；本仓库不使用 pin，全部以 latest 实测。
4. wasm-gc/js 目标暂不声明（`moon.mod` 的 `supported_targets = ["native"]`；库代码是纯函数，后续可加目标）。
5. 本地是**浅克隆**的旧库不影响新库；新库 git 为独立仓库（无远端）。

## 5. 已确定的范围（详见 docs/SCOPE.md）

- 做：Ogg 容器层（CRC/页/包/流/verify/dump/info/tags/demux/mux…）、WAV 读写、codec 元数据（OpusHead/Vorbis ID/comment）、native CLI。
- ~~不做：`to-wav`/解码（依赖 LL728/moonopus、moonvorbis）；Vorbis setup gate（只在解码前有意义）；MP4 可选、最后评估。~~
  **2026-12-17 M7 更新（用户要求）**：旧项目终审因 60 ms Ogg Opus 被判“零帧”失败后，用户要求新重构补全 MP4/remux、`to-wav`、`to-ogg` 及其余旧申报命令并做多长度真实素材全量验证。现已实现并验证；范围变更见 `docs/SCOPE.md`、`README.md`、`verification/M7-acceptance-60ms.md`。Vorbis setup gate 仍未实现。
- 旧库的 15 个命令现已全部实现（M4–M8）：`info demux mux cat split extract dump tags tag seek verify to-wav chop remux to-ogg`。

## 6. 里程碑（实际进度见各 verification 文件）

| 里程碑 | 内容 | 状态 |
|---|---|---|
| M0 | 目录迁移、参考快照、工具链、oracle 基础设施 | 完成（本文件 + `M0-oracle.md`） |
| M1–M2 | Ogg CRC/页/包读取/写/verify + 真实 fixture | 完成：`M1-4-ogg-codec-cli.md` |
| M3 | OpusHead / Vorbis ID / comments | 完成：同文件 |
| M4 | CLI `info` `verify` `dump` `tags`（Ogg+WAV info） | 完成：同文件 |
| M6 | WAV 读/写（hound 移植） | 完成：`M6-wav.md` |
| M5 | `demux` / `mux` 包级往返 + manifest | 完成：`M5-demux-mux.md`（13 往返 + 9 负例 PASS；2026-12-19 后为 13 往返 + 10 负例，115 调用/1456 断言） |
| M7 | MP4（inspect/remux/to-ogg）+ `to-wav` + 全部旧命令多长度真实素材全量验证 | 完成（2026-12-17）：`M7-acceptance-60ms.md`；2026-12-18 M9 时为 143 tests、矩阵 195 次调用 / 444 断言、边界 304 次调用 / 444 断言、`verify_all` 10 阶段 PASS；2026-12-19 修复后的最终计数/阶段数以 `M9-full-regression.md` 更新与日志为准 |
| M8 | `cat`/`split`/`extract`/`tag`/`seek`/`chop` | 完成（2026-12-17，含在 M7 矩阵与 `cmd/main/cmd_edit.mbt`、`cmd_trim.mbt`） |

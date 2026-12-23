# Changelog

格式参考 Keep a Changelog；版本号遵循 SemVer。

## [1.5.5] - 2026-12-23

- ISP 提示关联完整运行 ID、进程、轮次及到期时间。快速握手时省略提示，命令结束后替换等待状态。等待脚本支持按运行 ID 和轮次过滤。
- 握手后首次只读 info 明确超时时可重试一次，保留两次日志。不自动重试擦写，读保护策略不变。
- 关联探测报告提前阻断时保留原保护证据及本次是否重新探测。新增离线回归，未操作实板。

## [1.5.4] - 2026-12-23

- 串口 ISP 首帧发送后在工程 `.wch-loop/temp/isp_prompt.json` 写入本次提示（含 `run_id`、端口、模式、超时与 `message`）；新增 `scripts\wait_isp_prompt.ps1 -ProjectDir <工程> -TimeoutSec 30` 供 Agent 在后台启动 `probe` 后确定性等待并读取提示，避免依赖解析后台输出或误读上次运行标记。SKILL.md 与配置说明同步更新。
- 保护信息跨字段冲突（`Code Flash protected` 与 `CFG_ROM_READ`/`read protection` 语义矛盾）也标记 `protection=conflict`，写入与解除保护均在操作前阻断。
- `-IspProbeRunId` 先校验 Profile 中原始 `wchisp.boot_mode`，再将本次连接切换为 `ready`，避免无效配置被静默绕过。
- 报告摘要仅在存在 probe 保护信息时输出 Protection 行；仅有正向输出断言时单独输出 APP output matched。
- 离线回归补充跨字段保护冲突、无效 boot_mode + IspProbeRunId、wait_isp_prompt 提示读取/超时用例；本版未做实板测试。

## [1.5.3] - 2026-12-23

- 交互式 ISP 在串口就绪后提示操作。新增可选 `-IspProbeRunId`，在独立的下载阶段核对原工程、端口和设备身份。
- 保护信息冲突时阻止写入及解除保护，分开报告成功探测和操作阻断。读保护下继续禁止直接下载。
- 完善历史提示匹配、APP 输出断言报告、不同 Agent 的交互方式和无输出排查说明。仅离线验证。

## [1.5.2] - 2026-12-23

- 在 `SKILL.md` 增加「需要用户操作时」工作流：需要用户上电、按 BOOT、完成 `manual` 验收或确认破坏性操作时，Agent 必须使用当前平台的原生交互提问/弹窗工具（如 OpenCode 的 `question`）主动提示用户，而不是只输出聊天文字。
- 串口 ISP 等待时，Agent 应先后台启动等待命令，再立即用交互弹窗给出具体操作步骤并等待用户确认，随后读取后台命令结果继续；建议 `wchisp.timeout_s` 留足弹窗操作时间（如 90-120 秒）。
- 同步更新 `README.md` 与 `references/profiles.md`；脚本逻辑未变。离线回归通过；CH584 实板按“后台等待 + Agent 内 question 弹窗”流程完成只读 `probe`（`protection=read_protected`、flags 解析正确）及 `flash` 写保护中止复测（未执行烧录）。

## [1.5.1] - 2026-12-23

- 修复 `Get-IspFlags` 对 wchisp nightly 实际配置位输出的解析：支持 `[位段] 字段 0x值 (0b...)` 格式及紧凑格式，提取 `CFG_*`、`NO_KEY_SERIAL_DOWNLOAD`、`DOWNLOAD_CFG` 与 `WPROTECT`/`USER_CFG` 原值；`CFG_DEBUG_EN` 映射 `debug_access`，`CFG_ROM_READ=0` 映射 `read_protection=enabled` 并判定为 `read_protected`。
- CH58x 读保护在 `probe` 中报告 `read_protected`，`flash`/`run` 在擦除前中止；`isp-unprotect` 允许非 CH5x 的 `read_protected`，并在调用 wchisp 前明确拒绝 CH5x（其 `CFG_ROM_READ`/`USER_CFG` 布局不适用于 `wchisp config unprotect`）。
- `.wch-loop/state.json` 记录探测到的实际型号 `chip_line`，`auto` 按配置的型号或 `probe_match` 及 UID 匹配历史提示方式；不再复用 `model=null` 的旧状态。
- `dev\checks.ps1` 必需文件清单补充 `common.ps1`、`isp.ps1`、`isp_tool.ps1`、`isp_wait.py`。
- 离线回归补充真实 wchisp nightly CH58x 配置输出、读保护写入阻断、`isp-unprotect` 的 `read_protected` 路径与 CH5x 拒绝、状态型号匹配用例。CH584 实板（COM5 UART1 PA8/PA9，`power_on`）复测 `probe` 正确报告 `protection=read_protected`、配置字段与 `state.json` 型号；`flash` 在擦除前以 `Target protected` 中止且未生成写入日志。本版未在实板执行 flash/run。

## [1.5.0] - 2026-12-22

- 工程运行文件默认集中到 `.wch-loop/`，兼容旧配置、报告和备份。相对输出路径按工程解析，拦截指向 Skill 的运行输出。
- 串口 ISP 在首帧发送后才提示上电。新增可选 `auto`、超时后手动 BOOT 提示及工程内的上次握手偏好。
- 报告区分握手和物理 BOOT 操作证据，记录配置原值、保护状态、镜像填充与工具报告的擦除扇区数。
- 提前检查 HEX/ELF 地址，缩短共用串口时的重开等待，增加入口源码线索及离线回归。未做本版实板验证。

## [1.4.3] - 2026-12-22

- 增加一键安装和环境检查入口。Git 仓库原地链接，解压版部署至用户目录。
- 可识别 Codex、OpenCode 和 Claude Code，支持明确选择或自定义技能目录。保留同名目录和其他链接，返回安装或检查失败状态。
- 修正重复复制和 ZIP 更新时的目录嵌套问题。增加隔离部署测试。

## [1.4.2] - 2026-12-22

- 修复工具时在同一目录原子替换并复核 SHA-256。安装后复核失败时尝试恢复旧副本。
- ISP 帧头异常或等待超时时提示疑似 APP 输出及启动条件。精简入口中的低频操作说明，详细步骤保留在配置指南。

- 修复中文 Windows 下串口被占用时 `Get-IspTarget` 无法识别本地化错误（如“拒绝访问”）、未给出释放端口提示的问题。
- `isp-unprotect` 默认要求命中受测 SHA-256 的 wchisp 构建；外部构建需显式设置 `wchisp.allow_untested=true` 并记录警告，避免旧 `0.3.0` release 到解除阶段才失败。
- `doctor -Task wchisp -Fix` 可在替换包通过受测哈希校验后修复损坏的 runtime wchisp；`Install-IspTool` 只在哈希验证通过后覆盖损坏副本。
- wchisp 后端的 `monitor`/`serial` 不再静默忽略 `reset.mode`：记录 INFO 并明确需外部复位/BOOT 控制。
- 同步 `references/environment.md`（wchisp 任务、runtime、安装/哈希与版本）、`NOTICE`（wchisp GPL-2.0 外部工具）、README/Profile/故障排查说明，并扩展离线回归（中文端口占用、未受测解除保护拒绝、分阶段验收失败分支、runtime 修复）。

## [1.4.1] - 2026-12-22

- 统一 wchisp 发现和自检，复用受测 runtime，增加独立离线及 HTTPS 修复、哈希核验、版本与来源记录。ready 模式按需检查依赖。
- 改进串口占用、启动及备份提示。可用 -FlashRunId 关联分阶段的下载与功能验收，保留独立验证范围。
- 整合 1.4.0 实测后的保护检测及独立操作，重新打包。本版仅主机与离线验证。

## [1.4.0] - 2026-12-22

- 新增可选 UART ISP 后端 wchisp，支持限时等待上电握手、手动进入和已进入 ISP 三种场景。操作前提示跳线或重新上电条件。
- 加入 ISP 计划检查、同设备整片备份核验、协议校验和离线模拟。仅支持从 Code Flash 起点写入一段，不支持 ISP 导出或恢复。已在 CH32V208WBU6 上实板验证只读 probe、受保护目标拦截、修复版 wchisp（nightly 2026-11-15）解除保护、解除后 probe、单镜像 flash 和 ISP verify；`wchisp 0.3.0` release 的 `WriteConfig` 长度缺陷导致解除保护无效，需用修复构建。
- 新增显式 `isp-unprotect` 独立操作：要求 `-ConfirmUnprotect`，执行前核对 BootLoader、型号、UID 与 RDPR/WRP 保护状态，调用 `wchisp config unprotect` 并重新 `info` 确认；单独记录 `unprotect\unprotect.log`、`unprotect\after.log` 和报告，不自动续烧。保护状态解析补充 `write_protected`。

## [1.3.1] - 2026-12-22

- 精简使用和维护说明，合并最小配置、报告管理及首板接入指引，移除重复模板。运行脚本与 1.3.0 相同，无新增实板验证。

## [1.3.0] - 2026-12-22

- 支持任意外设接收命令、TCP/UDP、SDI 和串口，增加独立 OpenOCD 寄存器快照。
- 增加配置草稿、本机覆盖、资源锁、步骤耗时和断言报告。优化产物扫描，区分仅观察与可复用构建。
- 缩小 OpenOCD 警告兼容范围，支持可选保护状态和分区恢复。restore -Full 显式覆盖保护区。
- 验证修复与优化：
  - `debug` 改用 `echo "WCH_PC [reg pc]"` / `echo "WCH_SP [reg sp]"` 捕获（原裸 `reg pc` 在 WCH OpenOCD 0.11 启动会话不产生可捕获 stdout），解析 PC/SP 写入 `run.json` 与 `summary.md`；快照过程出错后核对身份再尝试 resume；新增 `debug.reset_after=true`（以 `reset run` 结束）缓解 CH32V208 上 OpenOCD resume 后 HSI-PLL 120 MHz / 串口 144000 时钟副作用；`assets/openocd_probe.tcl` 增加 `wch_loop_snapshot`、`wch_loop_protection` 钩子示例。
  - `init` 多候选 BIN 时 `build.bin` 写为 null（修复写入空对象 `{}`）；`-Save` 仅限 init、`-SkipMonitor` 等跳过开关仅限 run；tcp/udp 检查 host/port，command monitor `timeout_s` 默认 30 秒；网络 `monitor.log` 保存 `bytes=/peer=` 头与解码文本；`monitor` 类型 serial/sdi 兼容 `expect_regex`（归一化为 `expect.regex`，冲突报错）；`run.json.assertions` 反映实际生效断言。
  - 新增 `build.reuse_unchanged=true`：明确允许复用同一构建命令产生/确认且没有更新源码的未变化产物（仍执行源码时间检查）；`allow_older` 保持仅用于确认旧产物。
  - OpenOCD `protection=unknown` 在只读动作记录 INFO、写入/备份动作保留 WARN；闪存步骤记录提前到 preserve 回读前，`elapsed_ms` 不再把烧录耗时归入 preserve；摘要工具表未探测项标为 `(not detected or not used)`；debug 快照写入摘要。
- 验证范围：`dev\checks.ps1`、`dev\test_loop.py`、`dev\test_monitor.py` 全部通过。CH32V208RBT6 + WCH-LinkE 实板验证：OpenOCD 无打印 `run`（scope=selected，full_loop=false）、`debug` 默认 PC/SP 快照、自定义 snapshot、snapshot 失败后恢复 resume、`debug.reset_after` 后 115200 串口正常、OpenOCD 延迟复位 capture 全闭环（含 `[BOOT]/[CLK]`）、保护钩子返回 read_protected 时 backup 前阻断（临时 cfg 模拟，未修改真实保护位）、`build.reuse_unchanged` 下 OpenOCD capture 全闭环、旧 wlink Profile 全闭环。未在实板执行 restore（含分段/Full）、真实网络/BLE/SDI 采集；其他芯片/板卡需单独验证。

## [1.2.0] - 2026-12-22

- 增加离线 plan、backups、backup -Full 和带身份核对的 restore。
- 修复单镜像地址、容量回退、旧产物复用和自定义退出码误判，增加保护区哈希比较。
- 支持串口多步收发、外部测试超时和断言、可选静态检查策略、MAP 区域分析及设备状态报告。
- 增加 `wch-loop.cmd` 启动器，默认 `Restricted` 执行策略下可直接运行；报错补充可操作提示。
- 修复构建输入扫描把 `obj/`、`build*/` 下生成文件（如 `obj\makefile`）误判为更新源码的问题；独立 build 成功后同样写入 `reports/build-record.json`，使 `build` 后 `run` 能复用同一命令/路径/哈希的未变化产物。
- MAP 占用统计不再把 `.stack`/`.heap` 预留计入 `high_water`；串口触发复位时 `device_state` 记录实际复位结果。
- OpenOCD 实板修复：`assets/openocd_probe.tcl` 改用 `read_memory`（WCH OpenOCD 0.11 中 `mem2array` 已弃用并会中止），UID 输出与 wlink 相同的 `xx-xx-...` 格式；`Invoke-OpenOcd` 仅在退出码 0 且出现 `WCH_LOOP_DONE` 时忽略 WCH OpenOCD 0.11 `wlinke` 在 `flash write_image` 后的已知非致命行 `Error: Unsupported register (enum gdb_regno)(8)`（真实命令失败会退出非 0 且无完成标记，另有回读校验兜底）；备份清单补充 `openocd_version`。
- 验证范围：离线回归全部通过；CH32V208RBT6 + WCH-LinkE 实板完成 wlink 1.2.0 闭环（新 `capture` 配置与旧 `builtin_serial` 配置均 PASS，覆盖 build/静态检查/probe/备份复核/烧录/回读/串口）。OpenOCD 路径在 WCH OpenOCD 0.11.0+dev（`wlinke` + `sdi`，项目 board.cfg + `wch_loop_probe`）上完成实板闭环：probe/plan/backup/preserve/flash/verify/reset/serial 均 PASS（`full_loop=true`；openocd 备份 SHA-256 与 wlink 备份一致；1 KB 擦除块使镜像末尾所在扇区 0x2200..0x23ff 变为 0xFF，声明的 preserve 区域哈希不变；串口 670 字节周期帧断言通过，OpenOCD 采集前复位故不含启动 banner）。未在实板执行 restore 或擦除恢复；其他芯片/板卡需按项目单独验证。

## [1.1.0] - 2026-12-21

- 新增按任务调用的 CLI、工程线索检查、临时配置、分项环境诊断、通用串口采集和多项验收。
- 支持 WCH OpenOCD 板级配置、BIN/ELF/HEX 分段、保护区检查、备份校验及差异定位。
- 任务报告区分 scope 与 full_loop。未确认 UID 不复用备份。安装默认不自动修复依赖，按需传 -Fix。
- 增加离线回归。历史板卡记录仅代表当时版本，1.1.0 尚未实板验收。

## [1.0.0] - 2026-12-21

### Added
- 初版 `wch-closed-loop` Skill（仅支持沁恒 WCH 芯片，profile 驱动，不限芯片型号/功能/原理图）。
- `scripts/doctor.ps1`：环境自检（OS/PowerShell/Python+pyserial/WCH RISC-V GCC/make/cppcheck/wlink/串口/WCH-LinkE），
  输出 UTF-8 无 BOM 的 `env_report.json`；`-Fix` 用 winget 安装 Python/cppcheck/make、pip 安装 pyserial、
  从 `-OfflineDir` / `WCH_GCC_ARCHIVE` / 本机压缩包解压独立 WCH GCC（不依赖 MounRiver Studio）；
  `-Hardware` 读取芯片/UID 并在结束时执行 `wlink reset quit`。
- `scripts/closed_loop.ps1`：通用六步闭环（build → 静态分析 → probe → backup → flash → verify → reset+serial），
  支持 `build.cmd`、`static.cppcheck/analyzer`、`flash.custom_cmd`、`verify.custom_cmd|none`、`reset.mode`、
  `serial.verifier`（`builtin_serial` / `custom` / `none`）；逐步证据与 `run.json`、`summary.md`、`run.log`、
  `latest.json` 写入 `reports/runs/<stamp>_<runid>/`（UTF-8 无 BOM）。
- 首次/换板整片备份安全门槛（`backup.mode=first`，profile 可设 `off`）：按 UID 存储备份、分块 dump、
  记录 sha256 与恢复命令到 `backups/<uid>/manifest.json`；备份失败中止烧录。
- `scripts/serial_acceptance.py`：内置串口验收（[LED]/[DATA] 协议），支持 `--trigger` 复位触发，
  适用于规避 wlink attach 导致的 CH32V208 120 MHz 时钟副作用。
- `scripts/install.ps1`（复制安装 + 可选创建各 Agent skills 目录 junction + doctor）、
  `scripts/update.ps1`（`-Check` / git pull / `-FromZip` / `-FromDir`）、`scripts/prune.ps1`（清理旧 run，不动备份）。
- `profiles/ch32v208_eth_rs485_mb.json`：已在 CH32V208RBT6 / ETH-RS485-MB V1.03 / GPIO_Toggle 工程实测验证。
- `references/`：环境、profile 字段、硬件信息收集清单、故障排查、文档管理、Git 维护与分发说明。
- `assets/`：profile 模板、board.md 模板、.gitignore 模板、Makefile 示例、自定义验证器示例。
- 第三方：`third_party/wlink/wlink.exe` 0.1.3（MIT OR Apache-2.0，附许可证与 SHA256）。
- `dev/checks.ps1` + `dev/release.ps1`：发版前检查（UTF-8、脚本语法、JSON、wlink 哈希、禁止文件）与 zip 打包。

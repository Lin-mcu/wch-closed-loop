# Changelog

格式参考 Keep a Changelog；版本号遵循 SemVer。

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

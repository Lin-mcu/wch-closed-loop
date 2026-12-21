# Changelog

格式参考 Keep a Changelog；版本号遵循 SemVer。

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

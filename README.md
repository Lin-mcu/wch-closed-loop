# wch-closed-loop

V1.3.1 · Windows x64 · 沁恒 RISC-V MCU。可直接运行，也可由能执行本地命令的 Agent 调用。默认 wlink，可选 OpenOCD。型号支持取决于工具、探针和工程配置。

## 快速开始

获取源码或核对 `SHA256SUMS.txt` 后解压发布包。在根目录执行以下命令，无需安装插件。

```powershell
.\scripts\wch-loop.cmd doctor -Task base
.\scripts\wch-loop.cmd inspect -ProjectDir 'D:\Project'
```

`.cmd` 仅对启动的 PowerShell 进程使用 `-ExecutionPolicy Bypass`。也可直接用 `scripts\wch-loop.ps1`。旧入口 `scripts\closed_loop.ps1` 默认执行 `run`，可能写入设备。

- [Agent 工作流](SKILL.md) · [环境与依赖](references/environment.md) · [首板接入](references/hardware-onboarding.md)
- [命令、配置与报告](references/profiles.md) · [wlink 模板](assets/profile_template.json) · [OpenOCD 模板](assets/profile_openocd.json) · [故障排查](references/troubleshooting.md)

## 实测范围

V1.3.1 仅整理文档和模板。V1.3.0 在 CH32V208RBT6 + WCH-LinkE 的 GPIO_Toggle 工程上，wlink 和 OpenOCD 均完成写入、回读和串口断言。OpenOCD 无打印回读及 PC/SP 快照另有独立记录。`resume` 后时钟可能变化，允许复位时可用 `debug.reset_after=true`。

保护阻断用模拟钩子验证。该报告未覆盖真实读保护、实板恢复、其他型号或蓝牙、网络、SDI 实机采集。任意能输出数据的接收工具均可通过 `monitor.cmd` 接入，无需串口。

## 安装及更新

- `scripts\install.ps1` 默认只诊断。按需使用 `-LinkAgents` 创建 OpenCode 目录链接，`-AgentSkillDirs` 可指定其他目录。仅获授权后用 `-Fix` 安装依赖，离线工具目录用 `-OfflineDir` 指定。
- Git 安装可用 `scripts\update.ps1 -Check` 查看远程标签，运行 `scripts\update.ps1` 快进更新。解压安装使用 `scripts\update.ps1 -FromZip <新包路径>`。

## 数据和维护

默认备份在 `%LOCALAPPDATA%\wch-closed-loop\backups\<UID>\`。建议在工程内忽略 `reports/`、`backups/` 和 `*.local.json`。可用 `scripts\prune.ps1 -ProjectDir <工程> -Keep 30 -WhatIf` 预览过期报告，不清理备份。

在源码仓库维护 `VERSION` 与 [变更记录](CHANGELOG.md)。检查通过后可打包到 `dist/`，同时生成包内逐文件校验清单和外部 ZIP 校验值。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File dev\checks.ps1
python dev\test_loop.py
python dev\test_monitor.py
powershell -NoProfile -ExecutionPolicy Bypass -File dev\release.ps1
```

本仓库采用 MIT 许可，第三方 wlink 见 NOTICE。

# wch-closed-loop

**V1.3.0** 支持任意接收命令、网络采集和独立 OpenOCD 寄存器/内存快照（PC/SP 结构化输出，可配置 `debug.reset_after`）。无需串口。使用 `scripts\wch-loop.cmd init` 查看配置建议，`monitor` 采集，`debug` 会暂停目标，需要明确授权。见 [使用示例](references/profiles.md)。本版已在 CH32V208RBT6 + WCH-LinkE 上完成实板验证：OpenOCD 无打印烧录/回读、`debug` 快照/失败恢复/`reset_after`、OpenOCD 延迟复位串口采集（full_loop）、`wch_loop_protection` 钩子阻断（模拟 read_protected）、`build.reuse_unchanged` 与旧 wlink Profile；`restore` 分段/Full、真实网络/BLE/SDI 采集等仍仅离线验证，其他芯片/板卡需按项目单独验证。

适用于 Windows x64 的沁恒 RISC-V MCU 开发流程。可以直接用 PowerShell，也可由任意本地 Agent 调用。默认 wlink，可选项目配置的 WCH OpenOCD。芯片取决于工具支持和实际工程，无需通用框架预先登记型号。

## 快速使用

```powershell
$project = 'D:\Project'
.\scripts\wch-loop.cmd doctor -Task base
.\scripts\wch-loop.cmd inspect -ProjectDir $project
.\scripts\wch-loop.cmd build -ProjectDir $project
```

`.cmd` 启动器以进程级 `-ExecutionPolicy Bypass` 调用 PowerShell，默认 `Restricted` 策略下也可直接运行；也可用 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\wch-loop.ps1 <操作> -ProjectDir $project`。只需要仓库即可运行。inspect 输出候选命令和产物，build 执行工程构建并更新构建记录。用 plan 离线预览已有镜像，backups 查看历史备份。配置明确后按需选择 check、probe、backup、flash、verify、reset、serial、test。run 可能擦写目标。旧入口 closed_loop.ps1 继续可用。详见 [命令及配置](references/profiles.md) 和 [Agent 指南](SKILL.md)。

- [最小配置](assets/profile_minimal.json)、[通用模板](assets/profile_template.json)、[OpenOCD 模板](assets/profile_openocd.json)。
- 运行结果从 reports/latest.json 查找。退出码 0 只说明所选步骤通过，完整闭环另看 full_loop 和实际测试内容。
- 默认首次写入和换板前备份，历史备份放在本地用户数据目录。先确认擦除范围，保护引导程序与设备参数。不要将报告或固件备份放入共享仓库。
- [CH32V208 样例配置](profiles/ch32v208_eth_rs485_mb.json) 为历史实测配置，1.2.0 继续兼容。1.2.0 在 CH32V208RBT6 + WCH-LinkE 上完成 wlink 与 OpenOCD 两条路径的实板闭环（`full_loop=true`，含整片备份校验、烧录、回读、复位与串口断言；OpenOCD 需项目可信 `board.cfg` + `wch_loop_probe`）；`restore` 未在实板执行，其他沁恒芯片/板卡需按项目单独验证。
- 本仓库 MIT，第三方 wlink 见 NOTICE。

## 同事快速上手

### 方式 A：Git 克隆（推荐，便于更新）

```powershell
git clone <内网Git地址>/wch-closed-loop.git "$env:LOCALAPPDATA\wch-closed-loop\skill"
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\wch-closed-loop\skill\scripts\install.ps1" -LinkAgents
```

- `install.ps1` 默认只运行诊断。显式传入 `-Fix` 才会运行 `doctor.ps1 -Fix`：用 `winget` 安装缺失的 Python / cppcheck / make，`pip` 安装 pyserial，必要时从 `-OfflineDir`（或 `WCH_GCC_ARCHIVE`、本机 WCH 压缩包）解压独立 WCH GCC 到 `%LOCALAPPDATA%\wch-closed-loop\runtime\toolchain\`。不修改系统全局 PATH，不需要 MounRiver Studio。
- `-LinkAgents` 会在 `%USERPROFILE%\.config\opencode\skills\wch-closed-loop` 以及 `-AgentSkillDirs` 指定的目录创建指向安装目录的 junction；其他 Agent 可直接读取 `AGENTS.md`，或在各自 skills 目录手工建链接/复制。
- 之后在任意项目里让 Agent 使用 `wch-closed-loop` Skill，或直接运行脚本。更新：`scripts\update.ps1`（`git pull --ff-only` 后重跑安装自检）；`scripts\update.ps1 -Check` 查看远程 tag。

### 方式 B：发布 zip（无 Git / 离线）

下载 `wch-closed-loop-vX.Y.Z.zip` 与 `SHA256SUMS.txt` → 核对哈希 → 解压到任意目录 → 运行其中的 `scripts\install.ps1 -LinkAgents [-OfflineDir <离线工具目录>]`。
之后更新：`scripts\update.ps1 -FromZip <新 zip>`。企业内网不便访问外网时，把 `RISC-V Embedded GCC15.7z` 放进离线目录并用 `-OfflineDir` 指定。

## 维护与发版（维护人）

```powershell
# 发版前检查（UTF-8 无 BOM、PS 语法、Python 编译、JSON、wlink 哈希、禁止文件）
powershell -ExecutionPolicy Bypass -File dev\checks.ps1
python dev\test_loop.py
python dev\test_monitor.py
# 打包到 dist\：wch-closed-loop-v<版本>.zip + SHA256SUMS.txt（zip 内含逐文件 SHA256SUMS）
powershell -ExecutionPolicy Bypass -File dev\release.ps1
git tag -a v1.3.0 -m "wch-closed-loop 1.3.0"
git push origin main --tags
```

发布 zip 附带说明与升级流程见 `references\maintainer-git.md`。

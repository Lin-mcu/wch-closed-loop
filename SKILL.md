---
name: wch-closed-loop
description: 在 Windows x64 上分析、构建和验证沁恒 WCH RISC-V MCU 工程。支持 wlink 或 OpenOCD 备份、烧录、回读，多种日志采集、业务测试和独立 OpenOCD 快照。适合可运行本地命令的 Agent。
---

# wch-closed-loop

先明确本次要验证的功能和允许的设备操作。按需选择步骤，不要求固定型号、工程目录、串口或持久化 Profile。

## 从工程开始

在 Skill 根目录运行。新环境先检查基础依赖，再查看工程线索。

```powershell
$project = 'D:\Project'
.\scripts\wch-loop.cmd doctor -Task base
.\scripts\wch-loop.cmd inspect -ProjectDir $project
```

后续使用 `.\scripts\wch-loop.cmd <操作> -ProjectDir $project`，可加 `-ProfilePath <json>`。优先复用工程命令，运行前核对脚本、Profile 和 Tcl。仅补充当前操作缺少的信息。依赖按任务检查，未经授权不安装、不执行 `-Fix` 或修改全局 PATH。

| 需求 | 操作 |
|---|---|
| 编译或静态检查 | `build` 或 `check` |
| 预览已有镜像和写入范围 | `plan` |
| 查看备份或重新采集 | `backups` 或 `monitor`，无需重烧 |
| 验收业务功能 | `test` 执行工程测试 |
| 烧录并验证 | 按需使用 `probe`、`backup`、`flash`、`verify`、`reset`，或组合 `run` |

## 写入前

- 先确认授权。默认 wlink，可选项目配置的 OpenOCD。按[首板接入](references/hardware-onboarding.md)核对目标、地址、擦除粒度和保护区。身份不明、型号不符、越界或保护冲突时禁止写入，不自动解除读保护。
- 默认 `first` 在首次和换板时完成整片备份。失败即停止，禁止切换模式绕过。备份仅留本地。恢复前核对备份来源并取得明确授权，`restore -Full` 会覆盖保护区。

## 选择验收方式

- 有输出时可使用任意接收工具。蓝牙、Wi-Fi、USB 等可通过 `monitor.cmd` 接入，也可用内置 TCP、UDP、串口或 SDI。按工程设置断言。
- 无打印时可直接使用业务测试。需要查看 CPU 状态且获准暂停时，单独执行 OpenOCD `debug` 获取 PC/SP 快照。采集失败不自动暂停。CH32V208 实测 `resume` 后时钟可能变化，允许复位时可设 `debug.reset_after=true`。

从工程 `reports/latest.json` 找到 `run.json`，结合 `scope`、`full_loop`、`steps` 和实际断言说明验证范围。PASS 只覆盖所选任务，快照不能证明业务通过。失败时先查日志和 `device_state`，避免重复擦写。

详见[命令、配置和判定](references/profiles.md)、[故障排查](references/troubleshooting.md)及[安装和维护](README.md)。

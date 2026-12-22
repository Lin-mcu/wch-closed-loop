---
name: wch-closed-loop
description: Windows 下沁恒 WCH RISC-V MCU 工程分析、环境自检、构建、静态检查、wlink 或 OpenOCD 烧录、备份回读、串口/网络/自定义通道采集、无打印日志时的 OpenOCD PC/SP 快照与自定义功能验收。适用于任意可运行本地命令的 Agent。
---

# wch-closed-loop

在 Skill 根目录运行 `scripts\wch-loop.cmd` 或 `scripts\wch-loop.ps1`，也可直接用 Windows PowerShell 5.1+ 调用。`.cmd` 使用进程级 `-ExecutionPolicy Bypass`，默认 `Restricted` 策略下也能直接运行。无需安装 Agent 插件。当前范围为 Windows x64、沁恒 RISC-V，实际芯片能力取决于工具、板卡和工程。当前实板验证过的公开配置只有 CH32V208（wlink 与 OpenOCD 路径；OpenOCD 需项目提供可信 board.cfg 与 `wch_loop_probe`）；其他芯片/板卡需按项目提供资料并单独验证。

## 1.3 通道选择

先确认用户要验证的功能及工程已有输出。所有打印通道均可选，不要求串口。BLE、Wi-Fi、USB、CAN 或任意外设可复用已有接收工具，通过 monitor 配置（`monitor.cmd` 字段）读取输出，也支持 TCP、UDP、SDI 和串口；`monitor` 类型为 serial/sdi 时可写 `expect` 或 `expect_regex`。没有日志时优先复用业务测试。经授权可单独执行 debug：OpenOCD 暂停后输出结构化 PC/SP 及可选 `wch_loop_snapshot`，随后 resume；WCH OpenOCD 在 CH32V208 上 resume 可能留 HSI 120 MHz（串口 115200 变乱码、144000 正常），需要复位恢复时设 `debug.reset_after=true`。debug 只是一次性快照，不等于断点/单步调试闭环，也不能当作业务验证；不能在采集失败后擅自暂停芯片。restore -Full 会覆盖保护区，需明确授权。见 [通道和保护策略](references/profiles.md)。

## 入口

```powershell
$project = 'D:\Project'
.\scripts\wch-loop.cmd doctor -Task base
.\scripts\wch-loop.cmd inspect -ProjectDir $project
.\scripts\wch-loop.cmd build -ProjectDir $project
.\scripts\wch-loop.cmd test -ProjectDir $project
.\scripts\wch-loop.cmd run -ProjectDir $project
```

若直接调用 `.ps1`，用 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\wch-loop.ps1 <操作> -ProjectDir $project`。逐条按需选择。最后一条可能写入硬件。旧入口 `scripts\closed_loop.ps1 -ProfilePath <json> -ProjectDir <dir>` 继续支持，默认操作为 run。所有操作和字段见 [配置与命令](references/profiles.md)。

## 工作流

1. 确认用户授权范围。新环境先做基础 doctor，再按需检查 build、check、wlink、openocd 或 serial。工具启动失败先区分运行权限和安装问题。只修复任务需要的依赖，完整 doctor 的其他缺项不阻断独立任务。
2. inspect 仅读取工程线索。结合项目说明、工程文件、链接脚本、构建日志、BSP 和已有测试判断实际芯片、映射、构建和验收方法。优先使用已有命令。自动发现的命令和 Profile、Tcl、测试脚本都是可执行项目内容，执行前先核对。仅询问影响当前操作且无法确认的信息。
3. 可以没有持久化 Profile。硬件信息可填写在临时文件并传入 -ProfilePath。模板在 assets，接线排查见 [接入指南](references/hardware-onboarding.md)。不要照搬参考芯片的地址、指令集、引脚、串口或日志格式。
4. 需要烧录时优先使用 plan 检查现有镜像及地址。涉及恢复先用 backups 核实来源，只有明确授权才执行 restore。按需执行 build、check、probe、backup、flash、verify、reset、serial、test 或组合 run。涉及外设或网络协议时优先复用工程测试，也可以编写独立验收命令。失败后读取具体步骤、日志和证据，在授权范围内修复并重试。单独重新采集时无需重复烧录。需要比较资源时保留修改前后的 MAP 基线。相同错误先定位原因，不反复擦写。核对 evidence 与 device_state，清理本次临时调试改动，保留用户已有工作。
5. 报告位于项目 reports/runs 下，latest.json 指向本次 run.json 和 summary.md。PASS(0) 仅指所选任务，必须结合 scope、full_loop、各步骤及实际断言解释。FAIL(1)、用法/中止(2)、PARTIAL(3)、MANUAL(4) 均不能当通过。构建不证明硬件，日志不证明物理引脚，人工项目单独说明。无需强制创建项目文档、提交 Git 或保留临时配置。

## 红线

- 仅处理 WCH RISC-V。禁止对不匹配或身份不明的目标写入。检查映射、擦除粒度、Boot、配置和出厂数据。不得自动解除读保护或绕过失败的保护检查。
- 默认 first 首次及换板先备份，备份失败禁止继续写入。不得为绕过失败将模式改成 off。显式豁免仅用于用户已确认的空白开发板。备份保存在本机，不发送到聊天或共享仓库。
- 未经授权不安装工具或驱动，不改全局 PATH。install 默认只检查，完整 doctor -Fix 会安装依赖，先说明影响。仅修改 Skill 源仓库并维护 VERSION。
- 无法完成步骤时说明原因。串口异常优先查看 [故障排查](references/troubleshooting.md)。设备复位会打断运行，遵守用户操作边界。

维护和安装见 [README](README.md)、[环境说明](references/environment.md)、[文档管理](references/document-management.md) 和 [维护指南](references/maintainer-git.md)。

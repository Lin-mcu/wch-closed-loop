# 硬件信息收集清单（references/hardware-onboarding.md）

这是可选信息清单。先用 inspect、已有工程和文档收集线索，仅询问当前任务缺少的信息。按需保存配置和板卡记录。OpenOCD 和非串口项目见 [配置说明](profiles.md)。
**只收集闭环需要的最少信息；不要凭空猜测引脚或外设，不确定就让同事在原理图/板子上确认。**

## 第 1 轮：芯片与探针（决定能否烧录）

1. 芯片完整型号（丝印，如 `CH32V208RBT6`、`CH32V003F4P6`、`CH582F`、`CH32V307VCT6`…）——必须是沁恒 WCH 芯片。
2. 调试探针：WCH-LinkE / WCH-Link / 其他？是否 RV 模式？驱动装了吗（`wlink list` 是否能看到）？
3. 让同事接好板子运行 `doctor.ps1 -Hardware`，记录：`Attached chip:` 行、`Chip ESIG`（FlashSize、UID）、`Flash protected:`。
4. Flash 起始地址（通常 `0x08000000`，以芯片手册/工程链接脚本为准）；整片大小。
5. 是否开了读保护？是否允许整片擦除（会清掉原固件/参数）？

→ 得到 `chip.probe_match`（取 `Attached chip` 中能唯一识别芯片型号的子串/正则，如 `CH32V208`）、`chip.wlink_chip`（wlink `--chip` 参数，按 wlink 支持列表；`wlink flash --help` 可查看可能值）、`backup.size_bytes`（通常取 probe 的 `FlashSize`）。

## 第 2 轮：工程与工具链（决定能否构建/静态检查）

1. 工程位置、当前用什么构建（MRS 生成 Makefile / 自定义 Makefile / CMake / 其他）？
2. 是否已有独立的 `make` 目标可以产出 `.bin`？构建命令是什么、bin 在哪里？
3. 编译器前缀与参数：`riscv32-wch-elf-gcc`？`-march`、`-mabi`、启动文件、`-D` 宏（如 D6/D8/D8W）、优化级别？
4. 需要静态分析的文件列表、宏、include 路径；是否有已知需要 suppress 的告警？
5. 如果工程不能命令行构建：请同事提供一个能产出 bin 的构建脚本/命令，填 `build.cmd`（闭环不依赖 MRS IDE/插件）。

→ 得到 `build.cmd`、`build.bin`、`static.cppcheck.*`、`static.analyzer.*`。

## 第 3 轮：调试/打印通道与验收方式（决定如何判定成功）

1. 固件通过什么输出调试信息：UART（哪个 USART、引脚、复用/重映射、波特率、经由什么芯片到主机：CH340/板载 RS-485/其他）、USB-CDC、还是其他？
2. 主机侧如何区分该串口：固定 COM 号还是按 VID:PID（如 CH340 `1A86:7523`）？多路 CH340 时选哪一路？
3. 是否需要外设使能脚/方向控制（如 RS-485 自动方向电路无需软件控制；若有独立 DE 脚需说明由谁驱动）？
4. 期望现象是什么：闪灯（哪个引脚、周期、亮灭电平）、周期打印（格式、周期）、协议交互、AD 采样等；验收规则由同事定义。
5. 验收方式按工程选择：
   - 固件无 UART 但经 BLE/USB/CAN/Wi-Fi/网络等输出 → 配 `monitor`（`type` + `cmd` 任意接收工具，或 tcp/udp/sdi/serial；断言用 `expect_regex`，serial/sdi 也可用 `expect`）；
   - 固件打印固定文本/周期日志/对串口命令有确定回复 → 用默认 `serial.verifier=capture`，配置 `serial.expect`（contains/hex/regex/reject_regex/min_bytes）或 `serial.steps`（send_text/send_hex + expect + timeout_ms）；有断言才算完整功能验收；
   - 完全没有打印/通信输出且无可用业务测试 → 可在授权后用 `debug` 做 OpenOCD PC/SP（及可选板级 `wch_loop_snapshot`）一次性快照；它不算功能通过，不能替代断点/单步调试或业务验收；
   - 功能复杂、需网络/外设/多步交互 → 写进 `tests`（项目命令，支持 `expect_regex`、`timeout_s`、`retries`；退出 0 通过，4 人工），需要串口时也可在命令里调用项目自己的测试脚本；
   - 固件打印 `[LED]/[DATA]` 标准行 → 历史 `verifier=builtin_serial`（参考 GPIO_Toggle 的 main.c 格式）；
   - 其他自定义串口规则 → `verifier=custom` + 项目 Python 验证器（契约 `assets\custom_verifier_contract.md`、示例 `assets\custom_verifier_example.py`）；
   - 无法自动判定（如仅人手观察）→ `tests` 中 `"type":"manual"` 或自定义验证器返回 `MANUAL`，在 `board.md` 里标明，不得标记为自动 PASS。

→ 得到 `serial.*` / `tests`（或 `serial.enabled=false` + 说明），以及 `board.md` 的“期望现象与验收规则”。

## 第 4 轮：时钟/复位/已知坑

1. 外部晶振有无及频率；固件系统时钟配置（SYSCLK/HCLK/PCLK1/PCLK2）。
2. 是否需要特殊复位时序（复位脚、BOOT0 拉低等）→ `reset.mode`（默认 `wlink_reset_quit`）或 `reset.custom_cmd`。
3. 原理图上是否有其他会影响烧录/打印的电路（复位按键、BOOT 下拉、下载口占用的 SWD 引脚、串口转换芯片通道、RS-485 方向电路等）？
4. 是否已知调试器连接会改变时钟/外设状态（如 CH32V208 的 wlink attach 120 MHz 副作用；采集前复位即可）？

## 第 5 轮：安全与交付

1. 首次烧录是否已做整片备份？`backup.mode=first`（默认）会在首次/换 UID 时自动备份到 `%LOCALAPPDATA%\wch-closed-loop\backups\<UID>\` 并写 manifest+恢复命令；空板可协商 `backup.mode=off`。
2. 备份存放策略（个人目录/团队备份盘）与恢复演练（不要随意恢复；需要恢复时用 manifest 里的命令）。
3. 交付物：项目 `wch-loop.profile.json`、`docs\wch-loop\board.md` 按需入项目 Git；`reports\`/备份不入库。

## Agent 追问原则

- 每次只问必要项；能通过 `doctor.ps1 -Hardware`、读工程 Makefile/Link.ld/源码/旧 `device_debug.json` 推断的就不要问人。
- 硬件引脚、极性、波特率、时钟、芯片族参数不确定时不要猜；先给假设并请同事用原理图/实测确认。
- 首次跑通后把答案写回 `board.md` 与 profile 的 `notes`，下次无需重复询问。

# 项目 Profile 说明（references/profiles.md）

每个接入闭环的工程需要一个 `wch-loop.profile.json`（UTF-8 无 BOM，JSON）。默认查找顺序（`-ProjectDir` 或当前目录下）：
`wch-loop.profile.json` → `profile.json` → `docs\wch-loop\wch-loop.profile.json` → `docs\wch-loop\profile.json`。
也可用 `-ProfilePath` 显式指定。模板：`assets\profile_template.json`；已验证示例：`profiles\ch32v208_eth_rs485_mb.json`。

## 通用约束

- `schema_version` 必须为 `1`。
- `vendor` 必须为 `"wch"`（仅支持沁恒芯片，其他值直接报错退出 2）。
- 芯片型号、功能、原理图不限：只要工具链/烧录工具支持，都可以通过字段或 `custom_cmd`/自定义验证器接入。未在本 Skill 实测过的芯片/板子视为“模板/未验证”，首次跑通后把 profile 与 `board.md` 留在项目仓库，可复用的提升到 Skill `profiles\`。

## 字段参考

| 字段 | 必填 | 说明 |
|---|---|---|
| `name` | 是 | profile 名称（用于报告与 `latest.json`） |
| `description` | 否 | 一句话说明板子/芯片/功能 |
| `verified` | 否 | 已验证信息（日期、板子、skill 版本、备注），仅用于说明 |
| `vendor` | 是 | 固定 `"wch"` |
| `chip.probe_match` | 是 | 正则，匹配 `wlink status` 的 `Attached chip:` 行（如 `CH32V208` 匹配 `CH32V20X [CH32V208RBT6] (ChipID: ...)`）；不匹配立即中止 |
| `chip.wlink_chip` | 是 | `wlink flash --chip` 参数（如 `CH32V20X`；CH32V003/CH32V103/CH32V30X/CH57X/CH58X/CH59X/CH32L103/CH32X035/CH641/CH643 等按 wlink 支持值填写） |
| `chip.flash_base` | 是 | Flash 起始地址（十进制或 `0x...`） |
| `chip.flash_size_bytes` | 否 | 备用备份大小（当 probe 的 `FlashSize` 与 `backup.size_bytes` 都没有时使用） |
| `project.dir` | 否 | 工程目录（相对 profile 目录或绝对路径）；`-ProjectDir` 优先 |
| `build.cmd` | 是 | 构建命令（在工程目录用 `cmd.exe /c` 执行；`closed_loop.ps1` 会把 doctor 发现的 GCC bin 目录和 make 目录临时加到 PATH 前面） |
| `build.bin` | 是 | 相对工程目录的固件路径（或绝对路径；支持 `*` 通配取第一个） |
| `static.cppcheck.enabled` | 否 | 默认 true |
| `static.cppcheck.files/includes/defines/suppress/enable/std` | 否 | 分别对应 cppcheck 的文件列表、`-I`、`-D`、`--suppress`（默认 `missingIncludeSystem`、`unusedFunction`、`constParameterPointer`）、`--enable`（默认 `warning,performance,portability`）、`--std`（默认 `c99`）；`--template={file}:{line}:{column}: {severity}: {message} [{id}]`，任一 finding 即 FAIL |
| `static.analyzer.enabled` | 否 | 默认 true |
| `static.analyzer.files/includes/defines/flags/std` | 否 | `flags` 放架构/优化参数（如 `-march=rv32imac_xw`、`-mabi=ilp32`、`-Os`）；脚本再追加 `-Wall -Wextra -Werror -fanalyzer -c <file> -o <临时 .o>` |
| `flash.erase` | 否 | 默认 true（`wlink flash -e` 整片擦除）；false 时 backup 门槛自动跳过 |
| `flash.custom_cmd` | 否 | 非空则不用内置 wlink 烧录，改在工程目录执行该命令（可用环境变量 `WCH_LOOP_BIN`）；例如其他 WCH 烧录 CLI |
| `verify.mode` | 否 | `dump_compare`（默认，32 KB 分块 `wlink dump` 与 bin 逐字节比较）或 `none` |
| `verify.custom_cmd` | 否 | 非空则执行自定义校验命令（退出码 0 为通过） |
| `reset.mode` | 否 | `wlink_reset_quit`（默认）/ `custom` / `none` |
| `reset.custom_cmd` | 否 | `reset.mode=custom` 时的复位命令（在工程目录执行，退出码 0 为通过） |
| `serial.enabled` | 否 | 默认 true |
| `serial.port` | 否 | 如 `COM4`；`auto` 仅在能唯一识别到 CH340（VID `1A86` PID `7523`）时有效；可被命令行 `-SerialPort` 覆盖 |
| `serial.baud` / `serial.seconds` | 否 | 默认 115200 / 6.5 s |
| `serial.verifier` | 否 | `builtin_serial`（默认，`[LED]/[DATA]` 协议）/ `custom` / `none` |
| `serial.expect.led_period_ms` / `data_period_ms` / `min_data` | 否 | 内置验证器参数，默认 500 / 1000 / 2 |
| `serial.custom_verifier` | 否 | `verifier=custom` 时的 Python 脚本（相对工程目录或绝对路径），契约见 `assets\custom_verifier_contract.md` |
| `serial.custom_args` | 否 | 追加给自定义验证器的参数数组 |
| `backup.mode` | 否 | `first`（默认：首次/换板/UID 无匹配备份时必须先备份并校验，否则中止烧录）或 `off`（仅空板/开发板显式关闭） |
| `backup.size_bytes` | 否 | 备份字节数；0/缺省时用 probe 的 `FlashSize(NKB)`，再退到 `chip.flash_size_bytes` |
| `backup.chunk_bytes` | 否 | 备份/回读分块大小，默认 32768（0x8000） |
| `backup.dir` | 否 | 备份根目录（相对工程目录或绝对路径）；默认 `<数据目录>\backups`（`%LOCALAPPDATA%\wch-closed-loop\backups`） |
| `output.reports_dir` | 否 | 报告根目录（相对工程目录或绝对路径）；默认 `<工程>\reports`；可被命令行 `-ReportsDir` 覆盖 |
| `notes` | 否 | 自由文本备注（已知坑、构建说明等） |

## 内置串口验收协议（`verifier = builtin_serial`）

固件按 115200 8N1 打印（`serial_acceptance.py` 校验）：

```
[BOOT] ...                              可选
[CLK] ...                               可选（建议打印 RCC/时钟快照）
[READY] ...                             可选
[LED] t_ms=<n> state=<0|1> toggles=<n>  每 500 ms；state 交替、toggles +1、t_ms 间隔 = led_period_ms
[DATA] t_ms=<n> seq=<n> led=<0|1>       每 1000 ms；seq +1、t_ms 为 data_period_ms 整数倍、led 与同 t_ms 的 [LED] 一致
```

要求至少 `min_data` 条 `[DATA]` 与 `min_data*2` 条 `[LED]`。`--trigger` 复位后采集可同时拿到 `[BOOT]/[CLK]/[READY]`。报告写入 `serial\acceptance.json` 与 `serial\capture.log`。
可参考 `C:\Users\bingl\Desktop\闭环测试\GPIO_Toggle\User\main.c` 的打印实现。

## 非内置功能：自定义验证器

当功能不是 `[LED]/[DATA]` 协议时，设置 `"verifier": "custom"` 并提供 Python 脚本：
- 脚本接收 `--port --baud --seconds --out-dir`（以及 `custom_args`），在 `<out-dir>` 写 `verify.json`（`verdict`: `PASS` / `FAIL` / `MANUAL`，`problems`，`evidence`），退出码 0=PASS/MANUAL、1=FAIL；
- 脚本返回 `MANUAL` 时闭环结论为 `MANUAL`(exit 4)，不会当 PASS；
- 可用环境变量：`WCH_LOOP_RUN_DIR`、`WCH_LOOP_PROJECT_DIR`、`WCH_LOOP_WLINK`、`WCH_LOOP_BIN`；
- 默认脚本启动前已同步执行复位（`reset.mode`）；若需要抓启动 banner，可设 `reset.mode="none"` 让验证器自己打开串口后用 `WCH_LOOP_WLINK` 触发复位。

示例见 `assets\custom_verifier_example.py` 与 `assets\custom_verifier_contract.md`。

## 复位与 wlink 时钟副作用

- 默认 `reset.mode = "wlink_reset_quit"`：内置验证器通过 `--trigger` 在打开串口后执行 `wlink reset quit`；自定义验证器则在启动前同步执行 `wlink reset quit`。
- 原因：在 CH32V208 上实测 `wlink status/dump/reset run` 会把时钟切到 HSI-PLL 120 MHz（`RCC_CFGR0=0x0034040a`），USART1 `BRR=0x341` 随之变成 144000 波特，115200 主机读到乱码；`wlink reset quit` 触发真实复位后固件 `SystemInit` 恢复 HSE-PLL 96 MHz（`0x0029040a`）。
- 其他芯片如也有类似调试工具副作用，可同样靠 `reset.mode` 规避；不要跳过复位直接采集。

## 新建 profile 的步骤

1. 读 `references\hardware-onboarding.md`，向同事收集信息并填 `docs\wch-loop\board.md`。
2. 复制 `assets\profile_template.json` 到项目根 `wch-loop.profile.json`，按上表填写（先保证 `vendor: wch`、`chip.probe_match`、`build.cmd/bin`、`serial.port` 正确）。
3. `doctor.ps1 -Hardware -RequireTarget` 确认工具链、探针、串口、芯片/UID。
4. 若功能非内置协议：写自定义验证器并先用 `python <verifier> --port ... --out-dir <临时目录>` 单独调试。
5. 先 `closed_loop.ps1 -SkipFlash -SkipSerial` 验证构建与静态分析，再完整跑一遍（首次会触发整片备份门槛）。
6. 跑通后提交 `wch-loop.profile.json` 与 `docs\wch-loop\board.md`；把 `verified` 信息补齐。

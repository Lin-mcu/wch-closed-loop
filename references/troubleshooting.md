# 故障排查（references/troubleshooting.md）

按现象查表；每条先看证据文件（`reports\runs\<stamp>_<runid>\` 下对应步骤日志与 `run.json`）。入口为 `scripts\wch-loop.cmd <操作>`（或 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\wch-loop.ps1 <操作>`）；默认 `Restricted` 执行策略下直接运行 `.ps1` 会被拦，改用 `.cmd`。

## 串口相关

| 现象 | 可能原因 | 处理 |
|---|---|---|
| `serial` 步骤 `lines=0`、`only 0 [DATA] lines captured`，原始日志空 | ① 选错 COM 口（CH340 双通道 COM3/COM4 等）② 固件没打印/没初始化 UART/复用配置错 ③ 物理通道未接（TX/RX/共地、RS-485 方向电路）④ 波特率不匹配 ⑤ 芯片没跑起来 | 看 `doctor.ps1 -Hardware` 列出的串口、核对 profile `serial.port`；核对原理图确认调试 TX 接到 CH340 哪一路；确认固件确实每 500 ms/1 s 打印；换 `-SerialPort` 试另一路；必要时在固件打印 RCC/GPIO/UART 寄存器快照（`[CLK]` 行）确认外设已初始化 |
| 串口日志是**乱码**（可打印字符很少）但固件确实在跑 | ① **wlink attach 时钟副作用**：`wlink status/dump/reset run` 后芯片跑在 HSI-PLL 120 MHz（`RCC_CFGR0=0x0034040a`），USART BRR 按 96 MHz 配置导致实际波特率 144000，115200 主机读成乱码 ② 实际波特率/时钟配置与主机不一致 ③ 地线/信号完整性问题 | 先确认是哪个状态：用 144000 波特率读同一串口，若日志变干净即命中时钟副作用；解决：采集前执行 `wlink reset quit`。`run`（wlink）默认在打开串口后由 capture 触发器执行 `wlink reset quit`；单跑 `serial` 需 profile 设 `reset.mode=wlink_reset_quit`（默认不复位），旧 `builtin_serial` 用 `--trigger`。手工执行过 `wlink status/dump` 后先 `reset quit` 再抓。若 144000 也乱，核对时钟树/BRR 计算和 `serial.baud` |
| 串口周期在主机侧变成 0.8 倍/1.25 倍（如 `[DATA]` 间隔 ~0.8 s 或 ~1.25 s） | 芯片实际主频与固件 `SystemCoreClock` 不一致（调试器改了时钟、HSE 起振失败退回 HSI、PLL 配置错） | 固件启动打印 `[CLK] ctlr/cfgr0/exten/sysclk`；与期望值对比；`wlink reset quit` 后复测；检查 `system_ch32v20x.c` 中 `SetSysClock` 与 `SYSCLK_FREQ_*` 宏、链接脚本 RAM/Flash 配置 |
| 原始日志第一行是乱码，随后 `[BOOT]...` 正常 | 复位期间 TX 引脚为浮空输入，外设（如 RS-485 自动方向电路）在总线上产生约几十字节前导噪声（CH32V208/ETH-RS485-MB 实测 ~57 字节） | 正常现象；原始噪声保留在 `serial\capture.bin`。旧 `builtin_serial` 只解析 `[TAG]` 行自动忽略；新 `capture` 的 `expect.contains/regex` 尽量用 `[BOOT]`/`[CLK]` 等锚定文本 |
| `serial.port=auto` 失败（多个串口） | `auto` 仅在系统只有一个串口时生效；多串口环境（含多个 CH340）无法自动选择 | 在 profile 固定 `serial.port` 或传 `-SerialPort COMx`；`doctor.ps1 -Task serial` 的 `serial_ports` 项会列出所有 COM 口及 VID:PID |
| 串口 PASS 但启动 banner 缺失 | `serial` 单独运行时默认不复位；`reset.mode=none/custom` 时没有触发器；或 OpenOCD 默认在采集前复位导致错过早期输出 | 非必须项；要抓启动输出用 `run`（wlink）或 `serial` 且 `reset.mode=wlink_reset_quit`（capture 触发器在打开串口后复位）；旧内置验证器同理 |
| `run` FAIL：`Unconfirmed unchanged artifact` | 构建命令没有改变已有产物，且没有同一命令/路径/哈希的 `reports\build-record.json` 记录（例如升级 Skill 后的首次运行） | 用同一 profile 先执行一次 `build` 动作写入构建记录，再 `run`；或核对产物后直接执行 `flash`；确认无需重编才设 `build.allow_older=true` |
| `run` FAIL：`Artifact older than ...` | 有源码/构建脚本比产物新（增量构建漏编、生成文件干扰或确有待编源码） | 核对报错文件：真实源码较新则清理并重新完整构建；如为构建生成文件应排除（1.2.0 已排除 obj/build* 目录）；确认无需重编才设 `build.allow_older=true` |
| `run` FAIL：`Artifact changed after build` / `Image changed before verification` | 构建产物在流程中被其它进程改写或并发构建 | 停止并发写入后重跑完整流程 |
| OpenOCD 路径失败 | 未装 WCH OpenOCD、项目缺少可信 `board.cfg`、未实现 `wch_loop_probe`、`wch_loop_probe` 使用了已弃用的 `mem2array`、或 `flash.erase_block_bytes` 未配置 | 先跑 `doctor.ps1 -Task openocd`，按 `references\profiles.md` 的 OpenOCD 章节准备 cfg 与探测过程；先 `probe`、`backup` 核对再烧录。CH32V208RBT6 + WCH-LinkE + WCH OpenOCD 0.11 已实板验证；其他板卡自行核对 ID/UID 地址。WCH OpenOCD 0.11 在 `flash write_image` 后可能打印已知非致命 `Error: Unsupported register (enum gdb_regno)(8)`，只要退出码 0 且出现 `WCH_LOOP_DONE` 即由脚本忽略；其他错误仍为失败 |
| OpenOCD 写入后镜像末尾所在扇区变成 `0xFF` | OpenOCD 按擦除块擦除（实测 CH32V208 为 1 KB），镜像未覆盖的扇区尾部随擦除变为 `0xFF` | 预期行为；把需保留的引导/参数区声明为 `flash.preserve` 并确保不与被擦除块相交；需要完整原固件时使用写入前自动创建的整片备份 |
| OpenOCD 串口 PASS 但没有 `[BOOT]/[CLK]` | OpenOCD 在打开串口前已经 `reset run`，启动 banner 已输出 | 周期帧断言（如 `[DATA]`）可正常 PASS；需要抓启动日志时用自定义验证器/命令在打开串口后触发复位 |

## 探针 / 烧录 / 回读

| 现象 | 可能原因 | 处理 |
|---|---|---|
| `probe` FAIL：`wlink status did not report an attached chip` | WCH-Link 未插/驱动未装/处于 DAP 模式而非 RV 模式、SWD 线未接（SWDIO/SWCLK/GND/3V3）、板子没供电、芯片不被 wlink 支持 | `doctor.ps1 -Hardware` 查看；确认 `wlink list` 出现 `(RV mode)`；检查连线与供电；必要时用 `wlink mode-switch` 切 RV 模式；确认 wlink 支持该芯片族（否则用 `flash.custom_cmd` 接其他工具） |
| `probe` FAIL：`chip mismatch: expected /X/ but probe reported: Y` | profile `chip.probe_match` 与板上芯片不符，或拿错板子/工程 | 核对芯片丝印与 `chip.probe_match`；**不要绕过校验**；修改 profile 前确认链接脚本、启动文件、编译宏与芯片一致（例如 CH32V203RBT D6 vs CH32V208RBT6 D8W 的启动文件/Flash/RAM 不同） |
| `wlink flash` 失败/超时 | 芯片读保护、Flash 写保护、接线松动、Flash 地址不对、wlink 版本/芯片族参数不对 | 看 `flash\flash.log`；`wlink status` 看 `Flash protected`；确认 `chip.wlink_chip` 与 `chip.flash_base`；复位后重试 |
| `verify` FAIL：`diffBytes>0` | 烧录地址与链接脚本不一致、bin 不是刚构建的、Flash 回读被读保护/加密影响、烧录中断 | 比对 `build\build.log` 产物时间与 `bin_sha256`；核对链接脚本 `FLASH ORIGIN = 0x08000000`；重新烧录再验 |
| `verify`/备份 dump 报 `Invalid payload length` 或长度不足 | 单次 `wlink dump` 过长或跨块失败 | 减小 `backup.chunk_bytes`（如 16384/8192）；本 Skill 默认 32768 分块已实测可用；看 `flash\backup.log`/`flash\verify.log` 中失败地址 |
| `wlink dump` 输出带 ANSI 颜色 | 终端彩色输出；脚本已剥离 | 直接看日志即可 |

## 备份门槛

| 现象 | 可能原因 | 处理 |
|---|---|---|
| 进入 `backup` 步骤后 FAIL，未烧录 | dump 某块失败（探针断开/地址越界/读保护）、磁盘不可写、尺寸不对 | 看 `flash\backup.log` 与错误信息；确认 `backup.size_bytes` 或 probe `FlashSize` 是否与实际芯片一致；确认备份目录可写；修复后重跑（未生成完整备份不会烧录） |
| 想跳过备份 | 空板/首次验证且确认固件无价值 | 在 profile 设 `backup.mode="off"`（需明白会丢失原 Flash 内容）；**不要**手工伪造 manifest |
| 已有备份但每次重跑还备份 / 找不到旧备份 | manifest 所在 UID 目录不同（换了目录/机器）、UID 变化、sha256 校验不一致 | 默认备份在 `%LOCALAPPDATA%\wch-closed-loop\backups\<UID>\`；换机时把整个 `backups\` 拷贝过去或在 profile 用 `backup.dir` 指定团队共享目录；校验失败说明备份文件被改动/损坏，应重新备份 |
| 恢复原固件 | 需要回滚到备份内容 | 先 `wch-loop backups` 找到完整且校验有效的备份 ID（区域备份 `ranges.json` 不参与恢复），取得明确授权后执行 `wch-loop restore -BackupId <文件名>`：工具会先核对 UID/型号/容量/映射/后端，再新建整片备份，然后整片恢复并强制回读。禁止未经授权恢复；也可按 manifest 的 `restore_cmd` 手工恢复，执行前核对 sha256 与 UID。1.2.0 的 restore 仅离线模拟，尚未实板执行 |

## 环境 / 工具链（doctor）

| 现象 | 原因/处理 |
|---|---|
| `doctor`：`gcc MISSING` | 未装任何 WCH RISC-V GCC；把 `RISC-V Embedded GCC15.7z` 放 `-OfflineDir` 后 `doctor.ps1 -Fix`，或设 `WCH_GCC_DIR`；不需要装 MounRiver Studio |
| `doctor`：`make MISSING` | `doctor.ps1 -Fix`（winget `GnuWin32.Make`）或 `MAKE_PATH` 指向 make.exe；或使用已装 MRS 的 `Build_Tools\Make\bin\make.exe`（自动发现） |
| `doctor`：`python MISSING` / `pyserial MISSING` | `doctor.ps1 -Fix`；或 `winget install -e --id Python.Python.3.12` 后重开终端、`python -m pip install pyserial` |
| `doctor`：`cppcheck MISSING` | 可选；`doctor.ps1 -Fix` 安装（winget `Cppcheck.Cppcheck`）；不装则闭环 `PARTIAL` |
| `doctor`：`wlink WARN ... SHA256 mismatch` | `third_party\wlink\wlink.exe` 被改动或下载不完整；重新解压 release zip / 重新 clone；不要使用来源不明的 wlink |
| 解压 GCC `.7z` 失败 | 机器缺 7z.exe 且 tar.exe 解压失败：`winget install -e --id 7zip.7zip`，或用 `RISC-V Embedded GCC*.zip`；解压后若仍未找到 gcc，手工确认目录结构并设置 `WCH_GCC_DIR` |
| 闭环 `PARTIAL` | 存在降级/不可用步骤：常见为 cppcheck 缺失、未确认目标配置（如只有最小 profile 时 probe UNAVAILABLE，不会写硬件）、未配置检查或测试。看 `steps` 中 `(degraded)`/UNAVAILABLE 项；按任务补齐后用 `doctor.ps1 -Task ... -Fix` 重跑，不是代码失败 |
| 闭环 `ABORT`/exit 2 | profile 不存在/JSON 非法/非 WCH/缺字段/工程目录不存在，或动作所需配置缺失（如 flash 需要 `chip.probe_match`、wlink 还需 `chip.wlink_chip`；restore 不接自定义命令与 `-Image`）：按报错修 profile；模板 `assets\profile_template.json` |
| PowerShell 中文乱码 | 脚本已设置控制台 UTF-8；如仍乱码在命令前执行 `chcp 65001` 或用 Windows Terminal；所有文件应为 UTF-8 无 BOM（`dev\check_utf8.py` 可查） |

## 关于 wlink 连接副作用（已验证记录，2026-12-21，CH32V208RBT6）

- 正常固件时钟（烧录后复位或 `wlink reset quit`）：固件自报 `[CLK] ctlr=03038383 cfgr0=0029040a exten=00000a40 sysclk=96000000`（HSE-PLL 96 MHz），USART1 `BRR=0x341` → 115200，COM4@115200 正常。
- 执行过 `wlink status` / `wlink dump` / `wlink reset run` 之后：`RCC_CFGR0=0x0034040a`（HSI-PLL 120 MHz），`BRR` 仍 `0x341` → 实际 144000 波特，主机 115200 读到乱码；`[LED] t_ms` 的 500 ms 语义在主机侧表现为约 402 ms（1.25×）。
- 验证方法：乱码状态下把 COM4 开到 144000 读到干净文本；`wlink reset quit` 后再用 115200 读到干净文本且 `cfgr0=0029040a`。
- 结论：wlink 的 `run` 完整流程在串口验收前通过触发器执行 `wlink reset quit`（capture 写入 `settings.json` 的 trigger；旧内置验证器通过 `--trigger`；两者都在打开串口后触发以保留启动日志）。单独 `serial` 默认不复位，profile 设 `reset.mode=wlink_reset_quit` 才会触发；OpenOCD 默认在采集前复位。手工用 `wlink status/dump` 诊断后若直接抓串口，也会看到“乱码”——先 `wlink reset quit` 再抓。

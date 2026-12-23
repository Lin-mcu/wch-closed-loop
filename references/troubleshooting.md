# 故障排查（references/troubleshooting.md）

按现象查表；每条先看证据文件（`.wch-loop/reports/runs/<stamp>_<runid>/`（旧工程查看命令输出的 reports 路径） 下对应步骤日志与 `run.json`）。入口为 `scripts\wch-loop.cmd <操作>`（或 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\wch-loop.ps1 <操作>`）；默认 `Restricted` 执行策略下直接运行 `.ps1` 会被拦，改用 `.cmd`。

## 串口相关

若 ISP 提示 `Possible APP output`，例如帧头 `[5b, 44]` 可解码为 `[D`，可能仍在接收应用日志。先核对 COM 口和 ISP 引脚，再按板卡说明设置 BOOT 并复位或重新上电。可打印字符只是线索，不能证明实际启动模式。检查正常后先用 `probe` 确认目标。后台 `probe` 可用 [提示等待脚本](profiles.md#串口-isp)。若收到退出码 3，先查看后台结果。若未观察到提示，检查运行 ID 和后台进程，已结束的命令不再提示上电。

握手通过但首次 `info` 超时，查看 `flash/info-1.log`、`flash/info-2.log` 和 `evidence.isp_entry.info_retried`。两次都失败时确认端口占用、USB 驱动及串口重开时是否触发复位，再决定是否重新探测。不要直接重复下载。

| 现象 | 可能原因 | 处理 |
|---|---|---|
| `serial` 步骤 `lines=0`、`only 0 [DATA] lines captured`，原始日志空 | ① 选错 COM 口（CH340 双通道 COM3/COM4 等）② 固件没打印/没初始化 UART/复用配置错 ③ 物理通道未接（TX/RX/共地、RS-485 方向电路）④ 波特率不匹配 ⑤ 芯片没跑起来 | 看 `doctor.ps1 -Hardware` 列出的串口、核对 profile `serial.port`；核对原理图确认调试 TX 接到 CH340 哪一路；确认固件确实每 500 ms/1 s 打印；换 `-SerialPort` 试另一路；必要时在固件打印 RCC/GPIO/UART 寄存器快照（`[CLK]` 行）确认外设已初始化 |
| 串口日志是**乱码**（可打印字符很少）但固件确实在跑 | ① **wlink/OpenOCD attach 时钟副作用**：`wlink status/dump/reset run` 或 OpenOCD `debug` 的 halt/resume 后芯片跑在 HSI-PLL 120 MHz（`RCC_CFGR0=0x0034040a`），USART BRR 按 96 MHz 配置导致实际波特率 144000，115200 主机读成乱码 ② 实际波特率/时钟配置与主机不一致 ③ 地线/信号完整性问题 | 先确认是哪个状态：用 144000 波特率读同一串口，若日志变干净即命中时钟副作用；解决：采集前执行 `wlink reset quit` 或 `reset`。`run`（wlink）默认在打开串口后由 capture 触发器执行 `wlink reset quit`；`run`（OpenOCD + capture）默认打开串口后触发 `reset run`；单跑 `serial` 需 profile 设 `reset.mode=wlink_reset_quit`（默认不复位）。执行过 `debug` 后若需串口/定时继续工作，设 `debug.reset_after=true` 或先 `reset`。若 144000 也乱，核对时钟树/BRR 计算和 `serial.baud` |
| 串口周期在主机侧变成 0.8 倍/1.25 倍（如 `[DATA]` 间隔 ~0.8 s 或 ~1.25 s） | 芯片实际主频与固件 `SystemCoreClock` 不一致（调试器改了时钟、HSE 起振失败退回 HSI、PLL 配置错） | 固件启动打印 `[CLK] ctlr/cfgr0/exten/sysclk`；与期望值对比；`wlink reset quit` 后复测；检查 `system_ch32v20x.c` 中 `SetSysClock` 与 `SYSCLK_FREQ_*` 宏、链接脚本 RAM/Flash 配置 |
| 原始日志第一行是乱码，随后 `[BOOT]...` 正常 | 复位期间 TX 引脚为浮空输入，外设（如 RS-485 自动方向电路）在总线上产生约几十字节前导噪声（CH32V208/ETH-RS485-MB 实测 ~57 字节） | 正常现象；原始噪声保留在 `serial\capture.bin`。旧 `builtin_serial` 只解析 `[TAG]` 行自动忽略；新 `capture` 的 `expect.contains/regex` 尽量用 `[BOOT]`/`[CLK]` 等锚定文本 |
| `serial.port=auto` 失败（多个串口） | `auto` 仅在系统只有一个串口时生效；多串口环境（含多个 CH340）无法自动选择 | 在 profile 固定 `serial.port` 或传 `-SerialPort COMx`；`doctor.ps1 -Task serial` 的 `serial_ports` 项会列出所有 COM 口及 VID:PID |
| 串口 PASS 但启动 banner 缺失 | `serial` 单独运行时默认不复位；`reset.mode=none/custom` 时没有触发器；`reset.timing=before_capture` 或旧验证器仍在采集前复位 | 非必须项；v1.3 的 `run` + `capture`（wlink 用 reset quit 触发器，OpenOCD 用延迟 `reset run` 触发器）会在打开串口后复位，可捕获 `[BOOT]/[CLK]`；单独 `serial` 需 `reset.mode=wlink_reset_quit` |
| `run` FAIL：`Unconfirmed unchanged artifact` | 构建命令没有改变已有产物，且 `reports\build-record.json` 没有同一命令/路径/哈希且 origin 为 generated/reused 的记录（`build` 单独遇到未变化产物只记 observed，不会自动提升可信） | 重新生成固件（改源码或 clean rebuild）；或核对产物后设 `build.reuse_unchanged=true`（允许复用且仍执行源码时间检查，首次成功 run 后记录 reused）；或设 `build.allow_older=true`（仅确认无需重编时用）；或直接执行 `flash`（该次生效但不写可信记录） |
| `run` FAIL：`Artifact older than ...` | 有源码/构建脚本比产物新（增量构建漏编、生成文件干扰或确有待编源码） | 核对报错文件：真实源码较新则清理并重新完整构建；如为构建生成文件应排除（1.2.0 已排除 obj/build* 目录）；确认无需重编才设 `build.allow_older=true` |
| `run` FAIL：`Artifact changed after build` / `Image changed before verification` | 构建产物在流程中被其它进程改写或并发构建 | 停止并发写入后重跑完整流程 |
| OpenOCD 路径失败 | 未装 WCH OpenOCD、项目缺少可信 `board.cfg`、未实现 `wch_loop_probe`、`wch_loop_probe` 使用了已弃用的 `mem2array`、或 `flash.erase_block_bytes` 未配置 | 先跑 `doctor.ps1 -Task openocd`，按 `references\profiles.md` 的 OpenOCD 章节准备 cfg 与探测过程；先 `probe`、`backup` 核对再烧录。CH32V208RBT6 + WCH-LinkE + WCH OpenOCD 0.11 已实板验证；其他板卡自行核对 ID/UID 地址。WCH OpenOCD 0.11 在 `flash write_image` 后可能打印已知非致命 `Error: Unsupported register (enum gdb_regno)(8)`，只要退出码 0 且出现 `WCH_LOOP_DONE` 即由脚本忽略；其他错误仍为失败 |
| OpenOCD 写入后镜像末尾所在扇区变成 `0xFF` | OpenOCD 按擦除块擦除（实测 CH32V208 为 1 KB），镜像未覆盖的扇区尾部随擦除变为 `0xFF` | 预期行为；把需保留的引导/参数区声明为 `flash.preserve` 并确保不与被擦除块相交；需要完整原固件时使用写入前自动创建的整片备份 |
| OpenOCD 串口 PASS 但没有 `[BOOT]/[CLK]` | 使用了旧 `builtin_serial`/`reset.timing=before_capture`，或 `serial` 单独运行未设置复位 trigger | v1.3 `run` + `capture` 默认先开串口再触发 OpenOCD `reset run`（见 `serial\reset.log`），可抓启动 banner；旧验证器或 `before_capture` 按周期帧断言 |
| `debug` FAIL：`No PC/SP value in debug snapshot` | OpenOCD 未输出可捕获的 `WCH_PC`/`WCH_SP` 行（旧版裸 `reg pc` 在 WCH OpenOCD 0.11 启动上下文无 stdout），或板级 cfg/自定义 `wch_loop_snapshot` 破坏命令/连接 | 确认使用修复后的 v1.3（用 `echo "WCH_PC [reg pc]"` / `echo "WCH_SP [reg sp]"`）；看 `debug.log` 是否含这两行及 `WCH_LOOP_DONE`；检查 `openocd.config`/`wch_loop_probe`/连接；失败时报告 `device_state` 应显示 `debug failed; resume/reset run requested` |
| `debug` 后串口乱码或周期变 1.25 倍 | WCH OpenOCD 在 CH32V208 上 `resume` 后保持 HSI-PLL 120 MHz（实测 115200 乱码而 144000 正常） | 这是 OpenOCD 调试连接的时钟副作用；设置 `debug.reset_after=true`（快照后 `reset run`）或随后执行 `reset` 再抓串口；只读快照 `debug` 仍不算功能通过 |
| OpenOCD `WARN: protection status unknown` | 板级 cfg 未实现 `wch_loop_protection` 或返回 unknown；属可选钩子，不阻断但无法在写入前识别保护 | 在 board.cfg 按芯片手册实现 `wch_loop_protection`（返回 unprotected/unknown/read_protected/write_protected/protected，示例见 `assets\openocd_probe.tcl`）；只读动作现在只记 INFO |
| OpenOCD `protection BLOCKED` | `wch_loop_protection` 返回 read_protected/write_protected/protected，脚本在备份/写入前中止（实板验证用临时 cfg 模拟 read_protected） | 先确认芯片真实保护状态并按 WCH 工具流程处理；Skill 不会自动解除保护，也不会绕过该检查 |
| `monitor` 类型 serial/sdi 断言不生效或 `asserted=false` | 曾静默忽略 `expect_regex`；v1.3 已归一化为 `expect.regex`，同时给出冲突 regex 会报错 | serial/sdi 用 `expect` 对象（contains/hex/regex/min_bytes/reject_regex）或 `expect_regex` 均可；`assertions` 与实际生效字段一致；改后确认 `steps.serial.data.asserted=true` |
| `monitor` tcp/udp 失败或日志缺少内容 | host/port 未配置、端口被占/目标未监听；旧版 `monitor.log` 只有字节数 | v1.3 提前校验 tcp 需 host+port、udp 需 port；`monitor.log` 含 `bytes=/peer=` 头与解码文本、`monitor.bin` 保存原始字节；`monitor.stdout.log` 保存工具 stdout；先在本机回环确认再上板 |
| `monitor` 外部命令超时/挂住 | 未写 `timeout_s` 或命令不会在窗口内退出 | v1.3 `monitor.timeout_s` 默认 30 秒，超时记 FAIL；请让接收命令在采集窗口内退出并按需显式设 timeout_s |

## 探针 / 烧录 / 回读

| 现象 | 可能原因 | 处理 |
|---|---|---|
| `probe` FAIL：`wlink status did not report an attached chip` | WCH-Link 未插/驱动未装/处于 DAP 模式而非 RV 模式、SWD 线未接（SWDIO/SWCLK/GND/3V3）、板子没供电、芯片不被 wlink 支持 | `doctor.ps1 -Hardware` 查看；确认 `wlink list` 出现 `(RV mode)`；检查连线与供电；必要时用 `wlink mode-switch` 切 RV 模式；确认 wlink 支持该芯片族（否则用 `flash.custom_cmd` 接其他工具） |
| `probe` FAIL：`chip mismatch: expected /X/ but probe reported: Y` | profile `chip.probe_match` 与板上芯片不符，或拿错板子/工程 | 核对芯片丝印与 `chip.probe_match`；**不要绕过校验**；修改 profile 前确认链接脚本、启动文件、编译宏与芯片一致（例如 CH32V203RBT D6 vs CH32V208RBT6 D8W 的启动文件/Flash/RAM 不同） |
| `wlink flash` 失败/超时 | 芯片读保护、Flash 写保护、接线松动、Flash 地址不对、wlink 版本/芯片族参数不对 | 看 `flash\flash.log`；`wlink status` 看 `Flash protected`；确认 `chip.wlink_chip` 与 `chip.flash_base`；复位后重试 |
| `verify` FAIL：`diffBytes>0` | 烧录地址与链接脚本不一致、bin 不是刚构建的、Flash 回读被读保护/加密影响、烧录中断 | 比对 `build\build.log` 产物时间与 `bin_sha256`；核对链接脚本 `FLASH ORIGIN = 0x08000000`；重新烧录再验 |
| `verify`/备份 dump 报 `Invalid payload length` 或长度不足 | 单次 `wlink dump` 过长或跨块失败 | 减小 `backup.chunk_bytes`（如 16384/8192）；本 Skill 默认 32768 分块已实测可用；看 `flash\backup.log`/`flash\verify.log` 中失败地址 |
| `wlink dump` 输出带 ANSI 颜色 | 终端彩色输出；脚本已剥离 | 直接看日志即可 |
| 串口 ISP `probe` / `flash` FAIL：`Target protected` 或 `ISP target changed or protected` | RDPR 读保护（`protected`）或 WRP 写保护（`write_protected`）；Skill 不自动解除保护 | 先确认芯片原固件是否可丢弃。仅在明确授权后单独执行 `isp-unprotect -ProjectDir <工程> -ConfirmUnprotect`，成功后重新 probe 并再次取得烧录授权；不要手工绕过保护检查 |
| `isp-unprotect` FAIL：`already unprotected` / `Cannot confirm protection` / `Target mismatch` | 目标并未处于受保护状态、状态未知、UID/型号不匹配，或 Profile 缺少 `chip.uid`、`chip.model`/`probe_match`、`wchisp.port`、`flash.tool=wchisp` | 停止操作并核对 `probe.log`、Profile 与接线；缺少 `-ConfirmUnprotect` 时退出码 2 属预期，需用户明确授权后再加该开关 |
| `isp-unprotect` FAIL：`wchisp unprotect failed` 或 `Unprotect not confirmed` | `wchisp config unprotect` 退出非 0、解除后身份变化或重新读取仍非 `unprotected`；常见于 `wchisp 0.3.0` release 的 `WriteConfig` 长度缺陷（日志打印 `Code Flash unprotected` 但实际仍为 `protected`） | 查看 `unprotect\unprotect.log`、`unprotect\after.log` 和 `device_state`；改用包含 `WriteConfig` 修复的受测 wchisp 构建（已实测 `nightly` 2026-11-15）；仍不得直接继续烧录，先重新 probe 确认 `unprotected` 并重新取得烧录授权 |
| `isp-unprotect` FAIL：`requires a tested wchisp build` | 当前 wchisp 未命中受测 SHA-256（`wchisp.path` / `WCHISP_PATH` / PATH 外部版本） | 改用 `%LOCALAPPDATA%\wch-closed-loop\runtime\wchisp\nightly-20261115\wchisp.exe` 或运行 `doctor -Task wchisp -Fix -OfflineDir <目录>`；仅当已核对其他构建包含 `WriteConfig` 修复时才在 Profile 设 `wchisp.allow_untested=true` |
| 解除保护后想继续烧录 | `isp-unprotect` 只解除保护并记录报告，不自动续烧 | 重新运行 `probe` 核对 UID/型号/保护状态，记录新的 `unprotected` 证据；再次取得明确授权后才单独执行 `flash` 或 `run` |
| `doctor -Task wchisp -Fix` 修复损坏的 runtime 失败 | 替换包缺失、下载失败，或 EXE SHA-256 与受测 `nightly-20261115` 不一致 | 用 `-OfflineDir` 提供受测 `wchisp.exe` 或 `wchisp-win-x64.zip`；损坏的 runtime 只有在替换包哈希一致时才会被覆盖；上游 nightly 更新后哈希不符会停止，不要绕过校验 |
| wchisp Profile 里设置了 `reset.mode=custom` 但串口采集没有复位 | wchisp 后端的 `monitor`/`serial` 固定按 `reset.mode=none` 采集，不执行 `reset.custom_cmd` | 日志会记录 INFO；手动/外部完成复位或 BOOT 切换，或进行 `flash` 后用 `-FlashRunId` 在 `test`/`monitor` 中关联分阶段验收 |

## 备份门槛

| 现象 | 可能原因 | 处理 |
|---|---|---|
| 进入 `backup` 步骤后 FAIL，未烧录 | dump 某块失败（探针断开/地址越界/读保护）、磁盘不可写、尺寸不对 | 看 `flash\backup.log` 与错误信息；确认 `backup.size_bytes` 或 probe `FlashSize` 是否与实际芯片一致；确认备份目录可写；修复后重跑（未生成完整备份不会烧录） |
| 想跳过备份 | 空板/首次验证且确认固件无价值 | 在 profile 设 `backup.mode="off"`（需明白会丢失原 Flash 内容）；**不要**手工伪造 manifest |
| 已有备份但每次重跑还备份 / 找不到旧备份 | manifest 所在 UID 目录不同（换了目录/机器）、UID 变化、sha256 校验不一致 | 默认备份在工程 `.wch-loop/backups/<UID>/`，仍可识别旧公共目录；换机时把整个 `backups\` 拷贝过去或在 profile 用 `backup.dir` 指定团队共享目录；校验失败说明备份文件被改动/损坏，应重新备份 |
| 恢复原固件 | 需要回滚到备份内容 | 先 `wch-loop backups` 找到完整且校验有效的备份 ID（区域备份 `ranges.json` 不参与恢复），取得明确授权后执行 `wch-loop restore -BackupId <文件名>`：工具会先核对 UID/型号/容量/映射/后端，再新建整片备份，然后整片恢复并强制回读。禁止未经授权恢复；也可按 manifest 的 `restore_cmd` 手工恢复，执行前核对 sha256 与 UID。1.3.0 增加按 `flash.preserve` 分段恢复（仅 OpenOCD）与 `restore -Full`（覆盖保护区，需明确授权），但均只做过离线模拟，尚未实板执行 |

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
- 结论：wlink 的 `run` 完整流程在串口验收前通过触发器执行 `wlink reset quit`（capture 写入 `settings.json` 的 trigger；旧内置验证器通过 `--trigger`；两者都在打开串口后触发以保留启动日志）。v1.3 的 OpenOCD `run` + `capture` 默认也先开串口再触发 `reset run`（`serial\reset.log`），旧 `builtin_serial`/`reset.timing=before_capture` 仍在采集前复位。单独 `serial` 默认不复位，profile 设 `reset.mode=wlink_reset_quit` 才会触发。实板还发现 OpenOCD `debug` 的 halt/resume 后 CH32V208 同样会停在 HSI-PLL 120 MHz（COM4 144000 才干净），因此 `debug.reset_after=true` 或随后 `reset` 才能恢复 115200。手工用 `wlink status/dump` 诊断后若直接抓串口，也会看到“乱码”——先 `wlink reset quit` 再抓。

## ISP 下载通过但无应用输出

1. 对照当前构建的入口源码、串口初始化和板卡原理图，确认实际 UART、重映射、TX/RX 及接收器的物理连接。下载端口与应用输出通道可能不同。
2. 核对时钟、波特率、帧格式、内部环回、BOOT 恢复和复位设置。串口重开可能遗漏首行，可用周期心跳或业务请求验收。
3. 可用已有网口、无线或其他通道独立采集。需要暂停 CPU 时另获授权。不要仅因无输出就反复擦写、改动引脚或解除保护。

CH584 实测案例中 COM5 收到 UART1 PA8/PA9 的心跳。其他板卡以实际接线和固件为准。

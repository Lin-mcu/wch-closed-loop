# 项目配置与独立操作

## 自选日志来源与在线检查

串口完全可选。可以省略 monitor 和 serial，单独使用 tests 验收业务功能。monitor 优先于旧 serial。run -SkipMonitor 跳过打印，保留 tests。独立 monitor 仅采集，不构建、不烧录。先检查项目提供的命令和 cfg，脚本可能自行操作设备。

| 需求 | monitor 配置示例 |
|---|---|
| 蓝牙、USB、CAN、自定义工具等任意来源 | `{"type":"BLE","cmd":"python tools/read_ble.py","timeout_s":15,"expect_regex":"READY"}` |
| Wi-Fi 或网线 TCP，设备提供服务端 | `{"name":"Wi-Fi","type":"tcp","host":"192.0.2.1","port":9000,"seconds":6,"expect_regex":"READY","stop_on_success":true}` |
| UDP 接收，host 可限定源 IP | `{"type":"udp","bind":"127.0.0.1","port":9001,"seconds":5}` |
| 已启用 SDI 的 WCH-Link 虚拟串口 | `{"type":"sdi","port":"COM5","expect":{"contains":"READY"}}` |
| 普通串口 | `{"type":"serial","port":"COM3","baud":115200,"seconds":5}` |

表中对象作为顶层 monitor 字段的值。地址、端口及工具名只是示例。cmd 可单独提供，type 可自由命名，输出非空且退出 0 视为采集成功；monitor.timeout_s 缺省为 30 秒（超时失败）。请使用能在采集窗口内自行退出的接收命令。tcp/udp/command 用 `expect_regex` 作断言；serial/sdi 底层使用串口 capture 的 `expect` 对象，也可写顶层 `expect_regex`（会归一化为 `expect.regex`；两者同时给出且内容冲突时报错）。内置网络接收只依赖 Python 标准库，保存原始 `monitor.bin` 与含 `bytes=/peer=` 头和已解码文本的 `monitor.log`；TCP 需要 host/port，UDP 需要 port（host 可选限定来源）。蓝牙配对、无线接入、SDK 和外设初始化由项目或接收工具处理。UDP 默认监听全部 IPv4 接口，未指定 host 时只接收首个来源 IP 的后续数据。未指定断言的采集不作为功能证明。串口 stop_on_success 仅适用于单步正向条件，不提前结束禁止匹配检查。网络和外部命令 monitor 在复位后启动，可能错过启动帧。`run -SkipMonitor` 跳过 monitor（包括旧 serial 配置），保留 tests。

没有打印通道时，可在获得暂停 CPU 的授权后单独运行 `scripts\wch-loop.cmd debug -ProjectDir D:\Project`。需要可信的 WCH OpenOCD 配置和目标型号匹配。检查目标后 halt，自动输出 `WCH_PC`/`WCH_SP`（PC、SP 解析后写入 `run.json` 的 `steps.debug.data.pc/sp` 与 `summary.md`），并调用可选的板级过程 `wch_loop_snapshot`（输出追加到 `debug.log`；`assets\openocd_probe.tcl` 有注释示例）。默认随后 `resume`；若 `debug.reset_after=true` 则执行 `reset run`。失败时会核对身份并尝试恢复目标，`device_state` 记录 `debug failed; resume/reset run requested`。注意：WCH OpenOCD 0.11 在 CH32V208 上 `resume` 后可能保持 HSI-PLL 120 MHz（实测 COM4 115200 变乱码、144000 才正常），需要串口/定时继续工作时设 `debug.reset_after=true` 或随后执行 `reset`。详情见 `debug.log`。此操作可能影响中断、通信和看门狗。`debug` 不自动启动 GDB、不烧录、不把快照当作功能通过；需要断点/单步等完整调试时使用项目已有调试器（或由项目 tests 调用 GDB batch）。

## 工程与安全

- init 默认仅输出构建草稿，-Save 仅在没有 Profile 时写入。可选 wch-loop.local.json 覆盖已有配置节中的 serial.port、wlink.device、openocd.path、monitor.host/port/bind。不要提交本地路径。显式 -SerialPort 优先。
- 程序使用 Windows 当前会话命名互斥锁，按项目路径、探针选择、UID、串口和可选 monitor.resource 协调。竞争时立即中止。同一设备请保持一致的探针选择方式。外部工具及其他会话不受该锁约束。
- OpenOCD 板级 cfg 可实现可选的 `wch_loop_protection`，返回 unprotected、unknown、read_protected、write_protected 或 protected（`assets\openocd_probe.tcl` 有契约注释）；未实现时按 unknown 处理。明确保护会阻止备份或写入，不自动解锁；unknown 在写入类动作记录 WARN、只读动作记录 INFO。已知寄存器缓存异常须经原生回读确认，跳过回读则 PARTIAL。run 的通用 capture 默认先开串口再触发复位，reset.timing=before_capture 可用原时序。
- restore 默认按 preserve 跳过保护区，只有具备可靠扇区配置的 OpenOCD 可执行分段恢复。保护区与写入共享擦除块时拒绝。无保护区时恢复完整备份。**restore -Full 会覆盖保护区**，仅在已明确授权覆盖其数据时使用。仅恢复程序 Flash，不包含独立存储或选项字节。
- 报告记录 channel、assertions、evidence、device_state 和每步 elapsed_ms（自上次步骤记录起的墙钟时间，包含中间开销）。完整闭环仅证明实际配置的断言。build 只观察到未变化且无可信来源的文件时标为 observed，不通过重复 build 自动提升可信度。

## 计划、备份与恢复示例

以下命令均以 scripts\wch-loop.ps1 为入口，传 -ProjectDir 指定工程。

| 操作 | 用法 |
|---|---|
| plan | 读取已有镜像并生成分段计划，无构建、探测、擦写和项目测试。需要映射基址和可用范围。缺少目标匹配配置时降级。计划中的 lo、hi 是半开区间，wlink 的范围只代表写入字节，不能推断 -e 的真实擦除范围 |
| plan -Hardware | 额外探测并核对实际芯片，可能改变运行状态，不主动擦写。仅使用审查过的板级配置 |
| backups | 列出配置目录下的整片备份及哈希校验结果。ID 使用文件名，区域备份不参与 |
| backup -Full | 即使配置了 backup.range 也执行整片备份 |
| restore -BackupId 文件名 | 仅在明确授权恢复时执行。使用原生工具，检查唯一有效备份、UID、型号、容量、映射和已记录的后端。先新建整片备份，默认保留已声明区域并强制回读。详见 1.3 恢复说明 |

单镜像 BIN 按 images 元素 address、flash.address、chip.flash_base 依次取值。APP 偏移必须从实际链接布局确认。OpenOCD 可省略 config，此时仅在项目根目录能唯一识别含 wch_loop_probe 或 source wch_probe.tcl 的 cfg 时选用。OpenOCD 声明 preserve 后还会比较写入前后保护区分块哈希。实际擦除粒度仍须确认。

**构建与证据**。自动写入前检查已有镜像的时间和哈希。首次发现未变化且来源未知的镜像时，先核对产物：重新生成固件并核对，或明确执行 `flash`，或确认后设置 `build.reuse_unchanged=true`（允许复用构建命令未改变、且没有更新源码的同工程产物；仍执行源码时间检查；成功运行后记录 origin=reused），或设置 `build.allow_older=true`（同时允许旧产物，仅在确认无需重编时用）。`build-record.json` 保存最近一次成功构建（build 或 run）的命令、路径与哈希，同一命令/路径/哈希且来源为 generated 或 reused 可复用。时间戳检查仍是辅助判断：只扫描真实源码与构建脚本，忽略 `obj\`、`build`/`build_*`、`out`、`dist` 等生成目录中的文件。外部自带工具链可设 build.detect_tools=false。inspect 列出 cfg、launch、测试脚本和 GNU MAP 线索；构建报告 maps 中 high_water 是可解析段的最高结束偏移（不计 `.stack`/`.heap` 预留），可能含空洞或漏掉跨行段，不能替代实际运行内存测量。

static.policy 可选 strict（默认）、warn（首个检查出错后报告 WARN 并继续主流程）、off。reset.recover_read_failure=true 允许在身份已核对、未开始写入且未禁止复位时尝试恢复，默认不执行。写入后出现故障不自动重烧。device_state 记录命令结果，不保证目标已运行。

**交互示例**。仅在目标允许时发送命令。每一步仅匹配该步采集的数据，超时停止。acceptance.json 记录收发偏移和时延。

```json
{
  "serial": {
    "port": "COM6",
    "steps": [
      {"send_text":"AT\r\n","expect":"OK","timeout_ms":1000},
      {"send_hex":"01 02","expect":{"hex":"03 04"},"timeout_ms":500}
    ]
  },
  "tests":[{"name":"设备响应","cmd":"python tests/query.py","expect_regex":"DEVICE_READY","timeout_s":20,"retries":1}]
}
```

tests 的 timeout_s、retries、expect_regex 均可省略。超时记为 124 并尝试终止进程树。仅为可安全重复的测试设置重试，手动项和超时不重试。普通命令退出 0 可通过单项，只有实际配置的断言才计入功能证据。自定义烧录或校验不会单凭退出码获得 full_loop=true。检查 evidence 及原始输出，断言本身的有效性由工程负责。

## 命令

在仓库或安装目录下执行 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\wch-loop.ps1 <操作> -ProjectDir D:\Project`，或直接用 `scripts\wch-loop.cmd <操作> -ProjectDir D:\Project`（默认 `Restricted` 执行策略可用）。路径有空格时加双引号。doctor 使用自己的参数。

| 操作 | 范围 |
|---|---|
| doctor -Task base | 系统、PowerShell、脚本与数据目录。另可选 build、check、serial、wlink、openocd、all。build 按标准 GCC + Make 环境诊断，自带构建脚本按实际退出码判断 |
| init | 输出最小构建草稿 JSON；`-Save` 仅在无 Profile 时写入 `wch-loop.profile.json`；唯一候选才填 cmd/bin，否则为 null |
| inspect | 输出 JSON，包括构建候选、工程文件、已有产物和未确认线索。无运行报告，不执行构建 |
| monitor | 按 `monitor` 配置采集日志（command/tcp/udp/serial/sdi）；无打印通道时可省略 |
| debug | 单独执行 OpenOCD 快照：halt，读 PC/SP 及可选 `wch_loop_snapshot`，随后 resume 或 `debug.reset_after` 的 reset run；不烧录、不计功能通过 |
| build | 运行项目命令并确认产物，可传 -BuildCommand 和 -Image |
| check | 按 static 执行，不编译整个工程 |
| probe / backup | 探测目标 / 强制创建新备份 |
| flash | 使用已有产物，检查目标、备份、写入和按配置验证，不重新编译 |
| verify | 独立回读已有产物，即使 verify.mode 为 none 也会验证 |
| reset | 按工具复位 |
| serial | 仅采集或串口验收。没有串口配置时可传 -SerialPort COM6 |
| test | 仅执行 tests，可完全脱离串口、编译器及探针 |
| run | 构建、可选静态检查、硬件流程、可选 monitor/serial 和 tests。-SkipStatic、-SkipFlash、-SkipSerial、-SkipMonitor 仅用于 run；跳过写入仍会运行配置的测试，显式串口复位也可能操作硬件 |

默认硬件流程在操作完成后复位运行，包括单独 probe、backup 和 verify。探测会改变目标状态。reset.mode=none 关闭脚本追加的复位，底层工具本身仍可能停核或复位。连接或校验失败后应确认板卡状态。单独 serial 默认不复位。

## 配置来源

- -ProfilePath 可以指向项目以外的临时文件。否则依次查找工程根目录的 wch-loop.profile.json、profile.json 和 docs/wch-loop 下的同名文件。使用子目录配置时建议传 -ProjectDir，也可设置 project.dir（相对配置文件）。
- 无 Profile 也能 inspect、build、probe 和指定串口采集。构建只自动选择唯一的 tools/build.ps1、build.ps1、build.cmd、build.bat 或 Makefile。多个候选用 -BuildCommand 指定。默认只自动选唯一 BIN，通配符也必须唯一。缺少目标识别配置时 run 保留构建结果并返回 PARTIAL，独立 flash 在写入前中止。
- 可选 name、schema_version（默认 1）、vendor（默认 wch）、output.reports_dir。使用 -ReportsDir 可以覆盖输出目录。模板见 [wlink](../assets/profile_template.json)、[OpenOCD](../assets/profile_openocd.json)。所有 null 均表示未填写。不要直接照抄其他板卡的配置。

## 构建与检查

已有 make 工程只需指定命令和产物即可构建，例如以下临时 Profile。烧录时另行配置目标和地址。

```json
{"build":{"cmd":"make","bin":"build/firmware.bin"}}
```

build.cmd 在项目目录经 cmd.exe 执行，建议显式写出解释器、参数及引号。build.bin 可指向 BIN、ELF、HEX。build.elf 可额外指定 GNU size 的输入，默认尝试同名 ELF。在工具可用时记录 text、data、bss。精确分区、堆栈及多存储区占用仍需结合 MAP。构建失败不会使用历史文件。自动烧录前检查工程源码时间，若有未参与当前构建的较新源码，可在核实后设置布尔值 build.allow_older=true（或在确认无新源码、仅构造成果未变化时用 build.reuse_unchanged=true 允许复用同命令产物）。时间戳仅作辅助判断。

静态分析默认不启用，可以只设置 static.cmd，或配置 static.cppcheck 和 static.analyzer。两者支持 enabled、files、includes、defines、std。cppcheck 支持 enable 和 suppress，发现问题会失败。analyzer 支持 flags 和 werror，默认不强制 -Werror。只检查列出的文件，架构参数取自项目。缺少已请求的工具会降级。

## 目标和镜像

- chip.probe_match 是实际探测行的 PowerShell 正则，写入前必需。使用能区分目标的型号，chip.model 使用完整型号词匹配（需要系列或封装变体时只指定 probe_match），可加 chip.model、chip.uid 或 wlink 的 chip.chipid 核对。wlink 另需 chip.wlink_chip，取本机 wlink flash --help 给出的系列。多探针时配置 wlink.device 为稳定的 VID:PID:SERIAL，缺省仅允许唯一探针。执行期间不能换板。
- chip.flash_base 为本工具的物理映射起点，允许显式零。chip.flash_size_bytes 为可用窗口上限，不能大于探测容量。整片备份缺少探测容量时需提供 chip.physical_size 或明确的 backup.size_bytes，单位字节。备份覆盖从基址开始的连续程序 Flash，不自动包括选项字节、独立数据区或其他映射。
- 单 BIN 从 flash.address 写入，省略则使用 chip.flash_base。多镜像设置 flash.images，每个元素为 file 和 address。示例 `[{"file":"boot.bin","address":"0x0"},{"file":"app.bin","address":"0x4000"}]` 仅示意。ELF 使用 RISC-V ELF32 小端可执行文件的 PT_LOAD 物理地址，HEX 使用记录地址，两者均不要另填 address，需要 Python 3。地址不会自动重映射。所有段先检查后写入，回读按有效字节逐段对比。
- flash.erase 默认 true。wlink 首段传 -e，可能整片擦除，后续段不再指定 -e。只指定 APP 偏移不能保护 Boot。flash.preserve 为含 address 和 size 的区域数组。wlink 和自定义烧录无法由框架保证擦除边界，声明保护区后拒绝相应写入。OpenOCD 按确认的均匀擦除块取整检查。相交的段或擦除块需由工程先合并。擦除块内未写入的间隙数据可能丢失。多段操作不具备掉电原子性。
- backup.mode 默认 first，在每次写入前创建或复核整片备份，即使 erase=false。always 每次新建，manual 仅接受已核验备份，off 只供明确豁免的空白开发板。UID 缺失或不可用时不复用。独立 backup 可用 backup.range.address 和 backup.range.size 只读指定区域，单独记入 ranges.json，不用于解除整片备份要求。backup.dir 可选，默认在 WCH_LOOP_DATA 或本地应用数据目录下。backup.chunk_bytes 默认 32768。显式 backup.size_bytes 必须与整片容量一致。
- verify.mode 默认 dump_compare，可选 none。保留单 BIN 的 flash.custom_cmd 和单段 verify.custom_cmd，命令可读取 WCH_LOOP_BIN。自定义烧录另提供 WCH_LOOP_ADDRESS，必须由项目确认工具实际写入和擦除行为。不要使用未审查的命令。

## OpenOCD

选择 flash.tool=openocd。openocd.path、OPENOCD_PATH、PATH 或常见 MounRiver 安装位置用于定位可执行文件。使用支持当前 WCH 目标的版本。openocd.config 指向项目的可信 board.cfg，需先配置适配器、目标和 Flash bank。禁止在配置加载时自动擦写或解锁。

项目定义 Tcl 过程 wch_loop_probe，必须读取真实芯片，返回空格分隔的型号、UID（未知用 -）和十进制 Flash 字节数。每次 dump 和写入都会在同一 OpenOCD 会话内核对标识。可以使用 [辅助脚本](../assets/openocd_probe.tcl)（使用 `read_memory`；WCH OpenOCD 0.11 已弃用 `mem2array` 且会中止 Tcl 执行），在板级 cfg 末尾根据手册设置以下变量，尖括号需替换。

```tcl
set wch_id_address <实际芯片ID寄存器地址>
set wch_devices(<小写0x加8位十六进制ID>) {<真实型号> <十进制容量字节数>}
# 可选设置 wch_uid_address 与 wch_uid_words
source [find wch_probe.tcl]
```

把辅助脚本复制为工程中的 wch_probe.tcl 或调整 source 路径。使用非对齐 UID、不同 ID 格式或不支持 read_memory 的驱动时，项目需自行实现此过程。若启用 erase，填写 flash.erase_block_bytes，先核实驱动确实支持指定粒度擦除。禁止用固定字符串伪造探测结果。先执行 doctor -Task openocd、probe 和 backup，核对后再进行授权的烧录。OpenOCD 未随包分发。

**已验证 OpenOCD 实板配置（2026-12-22，CH32V208RBT6 + WCH-LinkE，WCH OpenOCD 0.11.0+dev，MounRiver Studio 3 自带）**：项目 board.cfg 使用 `adapter driver wlinke`、`transport select sdi`、`wlink_set_address 0x00000000`/`sdi newtap ...`、target `wch_riscv`、`flash bank ... wch_riscv 0x00000000 0 0 0 ...`（参考 OpenOCD `bin/wch-riscv.cfg`；Flash 自动探测 160 KB、1 KB 擦除块，`flash.erase_block_bytes=1024`、`chip.flash_base=0x0`）。实测 `wch_id_address=0x1ffff704` 返回完整 ChipID `0x2081053c`，`wch_uid_address=0x1ffff7e8`、`wch_uid_words=2` 输出的 UID 与 wlink 相同；`flash.images` 单 BIN 用 `flash.address=0x0`。完整 `run`（probe/plan/backup/preserve/flash/verify/reset/serial）已 PASS；OpenOCD 备份哈希与 wlink 备份一致。注意：WCH OpenOCD 0.11 在 `flash write_image` 后可能输出一条非致命 `Error: Unsupported register (enum gdb_regno)(8)`（后台寄存器回写），1.3 仅在写入阶段且退出码 0、出现 `WCH_LOOP_DONE` 时将单条精确匹配降为警告，真实命令失败仍会中止并由后续回读兜底；`flash write_image erase` 会按擦除块（实测 1 KB）整块擦除，镜像末尾所在扇区未写入部分变为 `0xFF`，需要保留的数据必须用 `flash.preserve` 并确认不与被擦除块相交；1.3.0 起 `run` + `capture` 在 OpenOCD 下默认先打开串口再触发复位（实板已捕获 `[BOOT]/[CLK]/[READY]/[LED]/[DATA]`，见 `serial/reset.log`）；旧 `builtin_serial` 或 `reset.timing=before_capture` 仍在采集前复位。

## 功能验收

```json
{
  "tests": [
    {"name":"网络响应","cmd":"python tests/check_response.py"},
    {"name":"显示","type":"manual","instructions":"核对屏幕是否出现目标画面"}
  ]
}
```

tests 顺序执行，每条命令独立保留 test_N.log。退出 0 通过，4 人工，其他失败。可使用 WCH_LOOP_PROJECT_DIR 和 WCH_LOOP_RUN_DIR。人工项不算自动通过。

serial.enabled 可关闭串口。serial.port=auto 仅在唯一串口时生效。默认 verifier=capture，支持 baud、seconds、data_bits、parity、stop_bits、encoding、send_hex 和 expect。expect 可组合 min_bytes、contains、hex、regex、reject_regex。仅采集默认至少收到 1 字节，保存 capture.bin、capture.log 和 acceptance.json（分块接收时间、偏移、长度）。未设置断言时不算完整功能验收。wlink 完整流程默认打开串口后触发 reset quit。OpenOCD 的 run + capture 默认打开串口后复位。自定义复位用 reset.mode=custom 和 reset.custom_cmd。

原 builtin_serial 专供历史 LED/DATA 案例，custom 仍支持 [旧串口契约](../assets/custom_verifier_contract.md)。新协议优先使用 tests。

## 判定

检查 reports/latest.json 指向的 run.json。scope=full 和 full_loop=true 要求构建、写入、校验和至少一项功能验收成功，且整体 PASS。只选部分步骤可以 PASS，但 full_loop=false。测试结论仅覆盖项目实际断言。缺少配置、无硬件、模拟测试、人工验收必须分别说明。

默认运行目录为 `reports/runs/<运行标识>/`，包含 `summary.md`、`run.json` 和步骤日志。`init`、`inspect`、`plan`、`backups` 不产生新运行目录，查看 `latest.json` 时核对操作和时间。调试快照见 `steps.debug.data`。

| 退出码 | 含义 |
|---|---|
| 0 | PASS，仅限所选任务 |
| 1 | FAIL，检查失败步骤、日志和设备状态 |
| 2 | 用法错误或中止 |
| 3 | PARTIAL，证据不完整 |
| 4 | MANUAL，仍需人工验收 |

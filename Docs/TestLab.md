# TwinDesk 单机测试

在 macOS 13 或更高版本、已安装 Xcode 命令行工具的 Mac 上，从项目根目录运行。测试依赖系统 Python 3 和 Swift 编译器，不需要下载 Python 包、登录开发者账号、连接第二台 Mac、授权辅助功能或输入监控。

| 目的 | 命令 | 额外覆盖 |
| --- | --- | --- |
| 检查本地修改 | `bash test-lab.sh quick` | 基础脚本、模拟设备和 1,000 轮内存往返 |
| 合并前回归 | `bash test-lab.sh standard` | 基础、回环、12,000 轮模拟往返、六项双进程故障、可用的窗口命中测试 |
| 持续观察 | `bash test-lab.sh endurance --minutes 30` | 标准范围、60,000 轮模拟往返以及一段 30 分钟的持续连接 |
| 过夜耐久 | `caffeinate -i bash test-lab.sh endurance --minutes 480 --window auto` | 运行期间阻止空闲睡眠，八小时持续回环，不要求屏幕常亮 |
| 无图形桌面或不想出现测试窗 | `bash test-lab.sh standard --window off` | 此窗口项目记为跳过 |
| 要求检查窗口 | `bash test-lab.sh standard --window on` | 无可用图形会话或测不到窗口时视为失败 |

默认运行标准组。`--window auto` 在标准和耐久模式检测当前用户的 Aqua 图形会话。窗口测试可短暂显示透明命中区域，不发送点击、不移动真实光标。锁屏时自动模式仍检查原生按钮和菜单，单独跳过窗口命中。指定 `--window on` 要求屏幕已解锁，无法命中时会失败。`--minutes` 只控制持续回环时长，范围 1 至 1,440，默认 30。`--timeout` 控制每组最长秒数，默认 300，持续回环单独加上设定的耐久时间。超时会终止该组的进程树并保留其余项目的结果。

三个模式均会运行适用于相应版本的附加组。Fleet 在一台 Mac 上模拟 A 和两台接收机，通过本地回环分别验证 20、200、1,000 次交替操作，含快速模式在内都要允许本地端口绑定。Network 在标准和耐久模式增加多设备重连及不同链路的独立性检查。旧版缺少某项能力时可单独跳过。

## 补充检查

| 命令 | 范围 |
| --- | --- |
| `bash Tools/check-runtime.sh` | 分开用 AddressSanitizer 和 ThreadSanitizer 运行三端回环及内存输入测试。 |
| `bash Tools/check-coverage.sh build/test-lab/coverage --controls` | 用命令行 LLVM 合并测试覆盖率并生成 HTML 和 JSON。`--controls` 包含原生菜单和按钮，`--window` 另测解锁后的窗口命中。 |
| `bash Tools/check-interface.sh` | 在普通和沙盒测试进程中枚举本机 Apple USB NCM 接口，用临时 UDP、TCP 端口验证单接口绑定。不监听、不发送消息或联系对端，无设备时返回 77。 |
| `bash Tools/check-sandbox.sh` | 对单独的网络测试端作临时签名，启用 App Sandbox 和网络收发权限，再运行本机双链路。没有启动完整应用或安装系统输入过滤器。 |
| `bash Tools/check-release.sh dist/TwinDesk.zip build/acceptance/baseline/dist/TwinDesk.zip` | 解压并校验当前包结构、版本、架构、签名。第二个路径可选，提供时还会对比两个版本的签名要求。 |
| `mkdir -p build/screens && LAB_FLEET_PREVIEWS="$PWD/build/screens" bash Tests/Fleet/run.sh quick` | 从实际 AppKit 视图导出离屏界面示例，不导出任何含配对码的界面。 |

覆盖率统计包含在测试二进制中的 Swift 代码，排除应用启动入口 `App.swift`、测试文件和测试编译条件未启用的生产分支。覆盖率无法证明系统级事件拦截与辅助功能授权可用。原始 LLVM 报告可能包含本机路径，适合本地阅读。

## 基线对照

以未改动的 0.3.4 快照为例。快照需要包含 `Sources/`、`Resources/`、`Tests/` 和 `test.sh`。只对可信的本地副本运行，下列命令会执行该副本中的测试代码。

```bash
mkdir -p build/acceptance/baseline
git archive 990ef8c | tar -x -C build/acceptance/baseline
bash test-lab.sh standard --source build/acceptance/baseline \
  --seed 34042026 --output build/acceptance/results/lab-034
bash test-lab.sh standard --seed 34042026 --output build/acceptance/results/lab-current
```

每次复制被测版本的代码和原有测试到独立临时目录，在副本中叠加当前的 `Tests/Lab` 和 `Tests/*/run.sh` 所在目录。版本取自副本的 Info.plist。报告还记录 Swift 源码摘要和压力测试种子。相同种子可以复现模拟轨迹，系统调度、随机端口和回环耗时会变动。原有测试会随版本变化，对比时应优先核对共用测试的结果。

## 覆盖和限制

- 快速模式执行 `bash test.sh`。标准和耐久模式执行包含这些用例的 `bash test.sh --loopback`，WindowServer 命中组单独执行 `bash test.sh --window-hit-test`。基础组遇到断言失败会提前退出，详情只列出已经通过的检查。
- 从 1.0.1 起，基础组用内存中的 A 端指针模拟系统在后台移动光标，覆盖左右边缘、上下移动、拖动、延迟偏移、返回和回置失败。B 端通过内存回调核对移动结果。此测试不会移动真实光标，仍须在两台 Mac 上检查后台运行时的可见效果。
- 1.0.2 的回程测试覆盖左右两侧精确到边、超出 1 至 11 点、快速折返、斜向运动、合并中的最后一次移动、拖选和边缘停留。Caps Lock 测试用内存替身模拟锁定状态，验证原始状态、回写通知、快速连按、系统拒绝写入、退出前恢复和多接收端隔离。不会改动真实键盘的锁定状态。指示灯表现和实际英文输入须用双机确认。
- 1.0.3 增加 B 返回 A 的落点检查。B 距边缘 2 点时，把 10 点位移按正整数拆成 512 种上报组合，分别覆盖左右两侧与连续、暂停两种间隔。模拟中，越界后由 A 接收后续移动，检查最终落点是否为边缘内 8 点。另测小数位移、点击、变向、不同高度显示器的斜向移动、鼠标重新关联和 B 最后一个位置消息的顺序。内存测试只验证计算和调用顺序，实际系统接管、光标跟随速度须由真机验证。
- 1.0.4 把模拟的可见光标与系统报告的位置分开。即使事件和位置查询始终返回起点，B 向边缘移动 200 点时，A 也应保持原位。再移动 10 点，检查 B 走完余下 2 点、A 接续 8 点。覆盖左右两侧、拖动、最后一次更新延迟、静止与退出后不再回置，以及连续回置失败。真机上仍需观察两块屏幕。
- 1.0.5 在 WindowServer 中检查后台透明窗口的实际命中、焦点、位置和失去命中后的退出条件。测试将光标图像和坐标操作替换为内存回调，模拟停放移动混入鼠标增量、分离失败、断开后重试以及旧重试与新接管的隔离。窗口命中和坐标正确仍不足以证明实体屏幕上的箭头已隐藏。用外接鼠标实测时请直接观察 A 屏幕，检查首次进入 B、左右折返、全屏、切换桌面和断线。
- 1.0.6 增加左右两侧快速进入、透明窗口首次被遮挡和停放后丢失、实际定位失败的区分。向 B 连续移动两次 10 点，第二次叠加 A 的 48 点反向停放，原始移动量与扣除停放后的结果吻合时应继续进入 B。再检查返程剩余 8 点。权限测试覆盖 A 的授权延迟、窗口焦点通知顺序和从菜单重新确认。模拟结果无法判定另一台 Mac 的终端安全策略是否会终止进程。
- 1.0.7 将 A 的可见箭头、系统坐标和 B 收到的位移分别建模。模拟 125 Hz 鼠标和 120 Hz 显示器，按半帧相位差在两次位置检查之间取样，检查 192 帧中每帧的位置。B 往返各 200 点，A 的模拟箭头应无偏移，回程仍接续 8 点。另测试未激活、隐藏或分离被拒，以及激活期间仅累积移动量。双连接组交替向 B 和 C 发送真实回环消息，在每次接管和交还消息处理后核对模拟光标归属。接收端测试还覆盖本机接手、最后一次移动晚到、恢复失败和断线。测试替换了实际光标操作，不能证明两台 Mac 同时刷新或系统一定执行隐藏请求。
- 两个独立进程运行相同的 `Tests/Lab/ProcessPeer.swift`，分别充当 A 和 B。启动前在 21000 至 25999 中随机检查一个回环端口的 UDP 和 TCP 绑定，避开 macOS 默认的出站临时端口范围。只有端口已占用才会重选，启动后发生的连接失败仍会直接报错。测试编译使用 `LAB_TESTING` 和 lo0，经过真实 UDP 发现、本机 TCP/TLS 和应用会话，临时配对码从匿名管道传入。没有应用入口、全局键鼠监听或真实钥匙串存取。B 用内存回调接收构造出的 Quartz 事件。
- 暂停 B 约 300 毫秒，在等待期间发送六轮动作，恢复后验证事件顺序。分别强停 A 或 B，在存活端等待连接关闭。暂停 A 的心跳，检查 B 主动超时。让 B 主线程阻塞 5.5 秒，确认超时后不会处理早已排队的返回事件。最后让 A 在同一主队列回调里连续发送 512 次移动，检查积压保护是否关闭会话。
- 断开时由夹具主动调用 B 的 `DesktopOutput.releaseAll()` 两次，核对修饰键、普通键和鼠标按钮各释放一次。强停 B 只能验证 A 感知连接关闭。此过程不验证真实桌面是否复位，也不假设系统会代替被强制终止的程序执行清理。
- 耐久阶段每轮将按键、按下鼠标和返回通过 A 发往 B，收到 B 完整释放的反馈后再发下一轮。此阶段使用同一对进程和同一条回环会话。随机多屏轨迹属于另一个内存压力测试组。
- 耐久报告列出总轮次、每个完整分钟轮次的最小值和最大值、单轮最长耗时、超过 100 毫秒的轮数以及两端测试进程各自的峰值驻留内存。单轮耗时包含进程间通信、回环及内存事件验证，不含轮间 50 毫秒间隔。RSS 由两个测试进程分别查询，不能替代完整应用的内存测量。耐久循环仅累计指标，每分钟提供进度，不保存逐个按键或逐轮样本。双端消息等待上限 10 秒，应用的心跳检查仍照常运行。
- `loopback_p50`、`loopback_p95` 统计原有用例 60 个移动样本从发送到解码的时间，没有性能门槛。`fault_to_exit` 计时包含故障施加和进程退出。两者都不能用于宣传 USB 或屏幕延迟。
- 真实 USB 插拔、macOS 权限、签名升级、F3 与系统快捷键、后台长时间驻留和外屏手感仍须按 [README 双机实测清单](../README.md#验证) 人工验收。

## 报告与持续集成

默认写入 `build/test-lab/<运行时间>/report.html` 和同目录的 `report.json`。指定 `--output` 会覆盖该目录中同名报告。HTML 无外部依赖，JSON 的 `results` 逐组列出状态、用时、退出码、已通过的断言标签和指标。每组保留前 100 条通过标签，`checks_total` 记录标签总数。通过记录的条数不等同于独立测试个数。

| 状态 | 解释 |
| --- | --- |
| PASS | 运行的组通过 |
| FAIL | 编译、断言、进程或环境失败 |
| TIMEOUT | 该组超时 |
| SKIP | 模式未启用、缺少图形会话、没有匹配的真机适配器或依赖未构建 |
| UNVERIFIED | 需真机人工核验，本工具不能得出结论 |

只要出现失败或超时，整体退出 1。参数有误退出 2。全部跳过退出 77。其余已执行项目通过时退出 0。GitHub Actions 在主分支推送和拉取请求时执行标准组，手动运行可选 30 分钟耐久模式。CI 任务限制为 55 分钟，显式跳过窗口命中，并上传报告，保留 14 天。过夜测试请在本机运行。

运行 `/usr/bin/python3 -B Tools/TestLab/runner_test.py` 可独立验证报告转义、脱敏、跳过、超时和失败退出，不需要 Swift 或本机网络。

## 新增测试组

创建 `Tests/<组名>/run.sh`。运行器用 Bash 调用，当前目录为被测副本根目录，首个参数为 `quick`、`standard` 或 `endurance`。临时文件使用 `LAB_TMPDIR`，Swift 模块缓存使用 `LAB_MODULE_CACHE`。随机种子和耐久分钟数分别由 `LAB_SEED`、`LAB_MINUTES` 提供。子进程应在同一进程组运行，避免退出后留下后台进程。

```text
PASS: checked handoff order
METRIC completed_rounds 12000 traces
```

成功退出 0，整组不适用时输出 `SKIP: 缘由` 并退出 77，失败输出 `FAIL: 简短原因` 并退出 1。指标按名称、数值和单位分列。输出只能包含固定测试标签、合成数据的编号或统计值。禁止输出配对码、密钥、设备标识、用户路径、键入内容或剪贴板。报告不收录原始进程日志。

## 生成 1.0 离线验收包

当前对照工具针对 0.3.4 与 1.0.0。保留原始快照后，按下表保存输出。在项目根目录运行，表中的文件名相对于 `build/acceptance/results/`。两次耐久测试可以并行。旧版对照预期压力与过期消息两组失败，先核查错误对应的明细。

| 结果名 | 用途 |
| --- | --- |
| `compare-034/`、`standard-100/` | 标准组，前者加 `--source build/acceptance/baseline` |
| `endurance-034/`、`endurance-100/` | 两端各运行 `endurance --minutes 480`，前者指定基线快照。锁屏时旧版加 `--window off`。 |
| `coverage/` | 运行 `bash Tools/check-coverage.sh build/acceptance/results/coverage --controls` |
| `zip.log`、`sanitize.log`、`sandbox.log` | 分别重定向保存 `Tools/check-release.sh`、`Tools/check-runtime.sh` 和 `Tools/check-sandbox.sh` 的成功输出 |

所有报告使用同一随机种子。若夜间锁屏，次日可将 `bash test-lab.sh standard --window on` 的复测报告保存到 `awake-100/`，将 `bash test.sh --window-hit-test` 和 `bash Tools/check-interface.sh` 的输出分别保存为 `morning-window.log` 与 `local-adapter.log`。验收工具会保留耐久报告原有的跳过项，将补测结果单列。

运行 `/usr/bin/python3 -B Tools/TestLab/acceptance.py` 会核对源码摘要、版本、故障组、安装包签名和耐久时长，再生成 `build/acceptance/TwinDesk-1.0.0/index.html` 及 `TwinDesk-1.0.0-Review.zip`。添加 `--preview` 可在耐久报告尚未完成时预览标准组数据，不会生成交付压缩包。只分发应用时使用 `dist/TwinDesk.zip`。

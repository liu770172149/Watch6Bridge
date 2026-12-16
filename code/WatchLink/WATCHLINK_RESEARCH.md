# WatchLink 内部代码调研

基线为 Git 提交 1ea1c33，应用 0.76.4（169）。按 app/src 下 Java、Kotlin 文件统计，生产代码 164 个文件、39,727 行，测试 93 个文件、8,807 行，包含空行与注释。本次沿入口和关键分支做静态追踪，未在手机、手表上验证。下文行号对应这一提交。

## 一、系统边界

WatchLink 把设置界面和宿主内执行逻辑打包在同一个 APK。用户在模块应用中授权、写配置、查看诊断。运行时由 LSPosed 在多个宿主进程加载代码，手机侧的手表通信主要复用华为运动健康现有服务和 SDK。仓库没有独立的表端工程。仅验证模块界面能启动，无法判断任何宿主链路是否打通。

- [构建配置](app/build.gradle.kts) 使用 Android 单 app 模块、Java 17、Compose、MIUIX 和 COUI。namespace 为 io.github.watchlink，安装包名为 io.github.maimaiguanfan.watchlink。Xposed API 是 compileOnly，service 库打进应用。
- [模块元数据](app/src/main/resources/META-INF/xposed/module.prop) 指定 API 最低 101、目标 102、静态作用域、保护模式和自动热重载。[作用域](app/src/main/resources/META-INF/xposed/scope.list) 包含六个包。应用 minSdk 26，但 WatchLinkModule.java:46 在 Android API 34 以下直接返回。排查兼容性时应分别看安装条件和注入条件。
- 源码导航基准为 [Java 根目录](app/src/main/java/io/github/watchlink) 和 [Kotlin 根目录](app/src/main/kotlin/io/github/watchlink)。除界面和更新器外，下列类大多在 Java 的 xposed 目录。

## 二、进程分工与生命周期

[WatchLinkModule.java](app/src/main/java/io/github/watchlink/xposed/WatchLinkModule.java) 40–137 行先保存进程名，再检查系统版本、首个包、TargetProfile、进程角色和模块所有者。scheduled 原子标志限制重复调度。进程匹配逻辑见 [TargetProfile.java](app/src/main/java/io/github/watchlink/alarm/probe/TargetProfile.java)。

| 宿主 | 进程和入口 | 负责的工作 |
|---|---|---|
| com.coloros.alarmclock | 主进程，ClockEarlyCapture | 捕获响铃、确认实例、接收手表操作，倒计时另走 ClockCountdownBridge |
| com.coloros.calendar | 主进程，CalendarLiveBridge | 识别日历强提醒，通过 CalendarDailyAlarms 管理会话 |
| com.oplus.pantanal.ums | 主进程，UmsFluidBridge | 从系统实时服务提取任务、生成增量事件和刷新快照 |
| com.oplus.wirelesssettings | 主进程，WirelessSettingsBridge | 提前安装无线设置相关观察逻辑，配合 Wi-Fi 同步 |
| com.heytap.mydevices | 主进程和 :cards | MyDevicesBridge 处理虚拟设备及缓存，MyDevicesCardsUiBridge 处理卡片展示 |
| com.huawei.health | 主进程及符合条件的辅助进程 | 安装 HealthPurificationBridge 后返回 |
| 同上 | :DaemonService | HealthDaemonLiveBridge 观察 NotificationPushListener，处理通知来源与移除捕获 |
| 同上 | :PhoneService | HealthAlarmBridge 组装提醒、实时卡片、Wi-Fi、睡眠、通知、电量等功能 |

**冷启动。** 部分事件可能早于 Application 就绪。模块同步安装 HostStartupCapture 和特定宿主的早期观察器，随后由 HostApplicationReady 触发安装。WatchLinkModule:277–301 将早期对象交给后台线程中的 [AlarmObserverInstaller](app/src/main/java/io/github/watchlink/xposed/AlarmObserverInstaller.java)。Daemon 和 cards 有独立入口。遇到“首次丢事件，第二次正常”，优先检查早期捕获、交接和回放。

**宿主适配。** AlarmObserverInstaller:119–171 为时钟、日历选择预扫描结果或符号解析器。ApkSymbolCache:26–50 将解析规则版本、APK 路径、长度和修改时间拼成指纹。缓存保存在宿主私有偏好中。升级宿主后若单项失效，先看对应 resolver 结果和方法匹配，再排查下游。修改解析规则时需检查 SCHEMA 是否同步变化。

**热重载。** WatchLinkModule:139–201 在净化、捕获或安装器忙时拒绝本次重载，记录 MODULE_HOT_RELOAD_DEFERRED。允许重载时先关闭旧钩子和桥接对象，再用系统类型保存包名、进程、上下文、类加载器和 APK 路径，供新类加载器恢复。配置写入成功和运行中宿主完成换版是两个独立状态。

## 三、设置如何抵达宿主

[WatchLinkController.kt](app/src/main/kotlin/io/github/watchlink/WatchLinkController.kt) 74–151 行管理界面生命周期和轮询，153–384 行封装控制请求与写入，395 行以后查询宿主及作用域。界面状态至少涉及三份证据。

1. ModuleScope.java:236–239 通过 LSPosed 服务取得 RemotePreferences，提交设置和更新时间。检查 commit 结果可以确认写入侧是否成功。
2. HostSettings.java:49–235 注册远端变化监听，部分布尔值写入本地偏好。并非所有键都共用同一读取方式，新增选项要逐项检查默认值、类型和回调。
3. ClockHostControl、CalendarHostControl、HealthHostControl 提供宿主查询通道。对照宿主回复、进程及模块版本，才能定位“开关已开，功能无效”。

新增开关可按 WatchLinkPrefs → ModuleScope → HostSettings → 功能桥接类 → 宿主状态回复 → Controller/UI 的顺序核查，再补 HostSettingsTest 和界面状态测试。

## 四、闹钟从响铃到手表操作

[ClockNovemberLive](app/src/main/java/io/github/watchlink/xposed/ClockNovemberLive.java) 142–180 行在开始响铃时启动确认，检查当前实例、父记录和计划行。一次回调只是候选事件。通过确认后由 ClockDailyAlarms 管理本次响铃会话。

1. ClockDailyAlarms:190–275 以 run、reminder、openIdentifier 标识会话，用 DailyAlarmWire 向运动健康发送 OPEN。AlarmDeliveryRetry 的轮询间隔为 2 秒，PhoneRingWire.MAX_AGE 为 15 秒，同时检查墙上时间和单调时钟。只有会话仍有效且正在响铃才发送。
2. [HealthAlarmBridge](app/src/main/java/io/github/watchlink/xposed/HealthAlarmBridge.java) 456–583 行验证来源、识别 END、处理真实提醒抢占手动测试，再检查已有会话和手表可用性。重复 OPEN 可直接返回已有状态。时钟收到确认后设置 queryOnly，运动健康若重启丢失状态则回报 DISPATCH_UNCONFIRMED，避免重复提醒。
3. 进入直接发送后发生异常，代码保留“可能已发出”的状态并安排超时。排障时应区分 WATCH_UNAVAILABLE、BUSY 和 DISPATCH_UNCONFIRMED，最后一种无法证明手表未收到。
4. HealthAlarmBridge:662–753 处理 SDK 观察和结果报告。ClockLiveActions:304–305 只有读回结果与本次动作证据都成立才报告 VERIFIED，否则为 UNCERTAIN。手表收到提醒和手机确实完成稍后提醒或关闭是不同验收点。

日历和倒计时共享部分提醒通道。上述 deliveryRetry 条件明确限定为普通时钟闹钟，不能将其重试语义直接套到日历或倒计时。

## 五、实时卡片的三层状态

UMS 的 UmsFluidBridge 与运动健康 Daemon 的 HealthDaemonLiveBridge 提供两条来源。PantanalFluidParser 负责解析流体事件。PhoneService 的 [HealthLiveWindowBridge](app/src/main/java/io/github/watchlink/xposed/HealthLiveWindowBridge.java) 汇合事件，处理多来源身份、刷新和提交。

| 状态 | 关键实现 | 诊断意义 |
|---|---|---|
| 来源是否仍存在 | HealthLiveWindowBridge:364–384、LiveWindowTracker:147 | 快照携带 complete，部分扫描缺少某项时不应据此关闭该项。刷新期间还要考虑新到的增量事件 |
| 当前应显示什么 | LiveWindowTracker:65–123 | 最多 8 个活跃键。内容指纹相同会取消过时待发更新。普通更新间隔 2.5 秒，游戏 0.9 秒，重要语义变化可立即发送 |
| 手机端是否已提交 | HealthLiveWindowBridge:388–459、LiveWindowDelivery | 非游戏的 UMS 和 Daemon 卡片进入可靠提交队列，最多 64 条记录，每轮尝试上限 4。该数字与活跃卡片上限含义不同 |

切换手表时，pumpDelivery 为旧设备标记恢复，清空当前队列和来源状态，要求重新刷新。打开卡片前先将设备与卡片身份记入 LiveCardJournal，进程崩溃后仍有依据清理旧卡。倒计时另有已发布键集合，游戏另有 GameReviveCoordinator。

HealthLiveWindowBridge:1044–1095 先尝试启动宿主服务，失败后尝试直接调用 SDK。START_SERVICE 或 DIRECT_SDK 对应手机端提交成功。**SUBMITTED 无法证明手表已经显示内容。** 若手机显示已提交但表端无卡，应继续对照目标设备、连接、能力支持和表端实际展示。

## 六、其他功能与验证重点

- **通知。** HealthAlarmBridge:165–183 组装睡眠勿扰、断连暂存、微信接管、通知移除和电量提醒。DisconnectNotificationQueue 限制 5 条、有效期 60 秒，支持按键移除和保留原始时间重新暂存。建议验证断连期间同一通知多次更新、撤回后重连、重连时勿扰发生变化。
- **Wi-Fi。** 设置端 WatchLinkController:371 提供单条同步，HealthWifiBridge:107–172 安装并跟踪 SDK 回执观察器。验收应区分请求发出、观察器就绪和收到结果。日志及测试样本应避开真实网络凭据。
- **设备卡。** MyDevicesBridge:47–61 持有虚拟包身份、缓存和多个宿主类型名。若列表中已有设备但面板空白，分别检查主进程数据和 :cards 渲染进程。宿主版本变化可能只影响其中一侧。
- **应用更新。** AppUpdater.kt:165–179、267–280、356–408 在可取得摘要时校验 SHA-256，并检查 APK 包名和签名摘要集合。摘要获取允许失败。签名集合严格相等，未来若轮换签名，应单独验证更新路径。

## 七、优先改进建议

以下是根据依赖关系提出的工程建议，尚未复现对应故障。

1. **先让应用回归测试持续运行。** 仓库当前唯一工作流 sync-module-release.yml 执行发布脚本测试。建议增加独立的 Android JVM 测试任务。93 个测试文件中 xposed 占 40 个、live 占 17 个、notify 占 12 个。文件数仅反映分布，不代表覆盖率。
2. **补跨进程验收。** 优先演练三组时序。闹钟 OPEN 已确认后重启 PhoneService，预期只查询且无第二次提醒。实时卡片打开后切换设备再切回，预期旧卡清理不会落到新设备。宿主忙时热重载，预期记录延后且不会重复注册回调。这些行为无法仅靠纯逻辑测试确认。
3. **按变化原因拆分代码。** WatchLinkApp.kt 3,050 行，WatchLinkController.kt 1,836 行。可先将页面和设置写入分组。HealthLiveWindowBridge 1,208 行，HealthAlarmBridge 1,109 行，建议先固定会话与重试行为测试，再分离安装生命周期、状态机和宿主调用。避免在一次修改中同时改变事件顺序和线程归属。
4. **诊断分阶段展示。** 将作用域、实际进程、解析结果、配置读取、手机提交、设备回执和动作读回分别标注。复用已有状态码，缺少证据时保留未知状态。

## 八、本次验证

- Python 发布同步脚本测试共 12 项，全部通过。命令为 python -B -m unittest discover -s .github/scripts -p "test_*.py"。
- 尝试执行 gradlew.bat --offline :app:testDebugUnitTest。当前终端没有可用的 java，JAVA_HOME 未设置，Gradle 未启动。没有获得应用编译、JVM 测试或真机联调结果。
- 本报告仅新增文档，未更改应用、测试、构建或发布逻辑。

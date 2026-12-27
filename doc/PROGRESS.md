# 开发进度与交接

## 当前音乐工作线（main / watchmusic）

- 2026-12-24：v0.3.6-fix2（versionCode 13）将桌面显示名由 `Watch6Bridge Music` 改为 `腕上音乐`，并将原 Wi-Fi 弧线 `bridge_icon.svg` 替换为 256×256 双音符 PNG `bridge_icon.png`。本地独立签名目录完整 API 26 编译签名通过（25s575ms），HAP SHA-256 `6d219dc50ea99fc1ae8de42222162c88fa7331ef35a6284b851354d190a83bbc`，HDC 安装启动并经 `bm dump` 核对版本为 `0.3.6-fix2`（versionCode 13），用户确认手表应用列表图标与文字显示正常；未改动音频/协议逻辑，双音源整曲播放与功耗验收仍待执行。

- 2026-12-22：合并 dev/watch-music 至 main，音乐工程迁至 `watchmusic/`，新建 `watchhomeass/`（独立网关设计文档，尚无实现）。合并后基线 8cae0ef：Dot 核验原 86 个音乐文件完整迁移，204 项协议／生命周期断言、25 项播放模拟及音频分段、收藏、安全会话回归全部通过。将两条音乐 Actions 的 push 和 job 条件切换到 main，保持官方 SDK、签名策略、应用包名及版本不变；main 独立 HAP 构建结果另记。

- 2026-12-21 本机基线 489fc26：真机出现反复缓冲，日志显示进度冻结后起流重试，未捕获对应 HTTP/AVPlayer 错误。诊断记录显示 respondData 返回 -3（缓冲满）后读取结束且不再有新 read。0.3.6-fix1（versionCode 12）改为保留当前分段、200ms 等待后继续投递，新 read/close/dispose 通过代际和可取消定时器终止旧等待。保留不含地址/凭据的停滞与分段统计。204 项协议断言、音频分段回归（增加满缓冲后续传及释放取消）通过。完整 API 26.0.1 构建签名 21s872ms，HAP SHA-256 d78c8183a46796172b0f985bb9c0ecf11047b9849e49049df9929973258e9569，安装启动成功。真机观察已从 150s 推进到 222s，越过此前约 125s 卡点。整曲、暂停/切歌及熄屏功耗仍待复测。满缓冲等待会周期唤醒，尚未测量功耗。

- 2026-12-19：v0.3.6-dev（versionCode 10）修复群晖歌单重复曲目。同页与跨页按歌单位置保留每一条，点播和书签区分重复条目，起流和收藏继续用原曲目 ID。204 项协议／生命周期断言、25 个播放模拟场景及收藏、音频分段和安全会话回归通过；真机仍待验收。

- v0.3.6-dev（versionCode 9）：实现 Audio Station 歌单／专辑／歌手、双音源本地收藏及睡眠定时退出，MP3 省流兼容不变。Dot 本地通过 192 项协议／生命周期断言、22 项播放与睡眠模拟以及收藏、音频分段和安全会话测试；真实 DSM 的歌单分页、WATCH 6 熄屏计时与签名安装仍待验收。见[一包验收清单](WATCH_MUSIC_036_PLAN.md#一次验收用例)。

- 稳定性与功耗第一轮：暂停、等待网络恢复、自动重试等待及播完时关闭播放器轮询；继续播放才恢复监测。进度只由播放器事件节流更新，监测不再重复刷新界面；持续卡顿时不重复写相同断点。恢复播放未进入 playing 时按原 45 秒窗口退出，允许手动重试。音质、TLS、选网策略及系统播控入口保持不变。Dot 环境通过 172 项协议/生命周期断言、19 个播放/分页/选网模拟场景及音频分段和会话存储模拟；实际功耗降幅待 WATCH 6 对照测量。

- 音源范围（2026-12-17）：取消 Navidrome / OpenSubsonic 的登录、曲库与播放计划，不再纳入开发或验收。继续维护 Jellyfin 和群晖 Audio Station 两个音源。

- 范围调整（2026-12-17）：蓝牙借网/手机网络接力暂不纳入开发与验收；后续可能开通 eSIM 使用手表独立蜂窝网络。既有 `NetBinder.ets` 改动保留，真机网络验收以 Wi-Fi/局域网及后续 eSIM 路径为准，v0.3.4-dev 中“下一轮先在蓝牙借网下…”的待办不再执行。

- v0.3.5-dev（对照基线 7debcc4）：暂停保留 AVSession 播控并停止后台音频任务；播放时限频保存书签，退出前台额外保存，冷启动恢复曲目与进度但不自动起播。Audio Station 顺序播放到页尾再读取下一页，保留上一曲；旧请求不能在切曲、暂停、退出后接管队列。HTTPS 登录可手动启用“记住登录”：按音源使用系统 Asset Store 保存会话而非密码、OTP；有网后向服务端验证，退出会关闭记住登录并清理，存储不可用则继续使用本次登录。Jellyfin 与 Audio Station 仍是唯一音源；不修改 FinTune/Android/main。手表端 Asset Store、熄屏耳机恢复及 DSM 会话寿命待真机验收。

- v0.3.4-dev（基线 cf8e428）蓝牙借网复查：WATCH 6 开 Wi-Fi 可播放，关闭 Wi-Fi 后曲库和起播都失败；同一部安卓手机用 4G/5G 能打开公网 HTTPS 群晖，手表应用市场也能下载，说明系统借网已通，尚未证实是 App 绑定残留。修订 `NetBinder.ets`（失网时串行解绑并交回系统，0 号网络不触发续播）、`PlayerModel.ets`（保留准备错误码及已有重试）、`SynologyClient.ets`（只记录 HTTP 和系统数字错误码）。本地 160 项协议/生命周期断言、11 个播放器与选网模拟场景、AudioRangeLoader 模拟回归全部通过，不能代替真机。下一轮先在蓝牙借网下打开未访问目录并播放原始音质，再从 Wi-Fi 播放中切换并检查续播位置；同时回归 Jellyfin 和 LAN Wi-Fi。未更改 TLS、播放器格式、Android 或其他音源。

- 0.3.4-dev（本地）针对真机 AVPlayer 5411001，Audio Station 原始流改用应用侧分段请求，禁止跳转并校验字节范围。160 项协议断言及 audio_range.test.cjs 模拟回归通过。SDK 26.0.1 完整签名构建成功，SHA-256 8a06b3e98f8ebce60cf051345ca158905591bdfb318e7fcc653288f7c6c02c28。手表已安装启动，用户确认 WATCH 6 已可正常播放。真机已验证实际出声。暂停、拖动、切歌及 MP3 转码待测，MP3 转码仍用系统直连。

- 0.3.3-dev（本地修复）在电脑端复现登录后表单会话返回 105。改用 Cookie 与 X-SYNO-TOKEN 后可用 HTTPS 读取服务信息、目录、歌曲及音频和封面各 256 字节，已注销。160 条断言通过。SDK 26.0.1 签名包 SHA-256 88872081f432fe25652699bd504989f42d104896f2c977132f44a7501875e51a，真机安装启动通过，待验证手表实际登录、连续播放与播放器跨域重定向行为。

- 0.3.2-dev（基于 f98c861 的本地改动）新增 Audio Station 局域网 HTTP 确认与地址限制。147 项协议及生命周期断言通过，本地电脑使用应用协议代码通过 7 项公开接口发现和版本路径检查。SDK 26.0.1 编译签名成功，HAP SHA-256 2d974d6a37766629348a7641f8ff0c9c1c589473c7bb495ccc6eca991dac396d。WATCH 6 真机已安装、启动。待验证手表网络、登录、播放及媒体重定向。

- 2026-12-16 · f98c861 / 0.3.1-dev。本地 Windows、SDK 26.0.1、TypeScript 5.8.3，117 项协议和生命周期断言通过。完整编译和调试签名成功，HAP SHA-256 为 21c843dabce5463382f1bd8e7dea1f8b576927297263a519f127780f86d44f33。WATCH 6（NIZ-AL00，HarmonyOS 7.0.0.130）通过 WLAN HDC 安装并启动，复查进程仍在运行，三项声明权限已授予。编译器提示异常处理、弃用接口、音频能力兼容性和音量权限。未验证音源网络路径、登录、播放、音量和后台播控。下一步先验证 Jellyfin 首曲播放及暂停恢复，再测 Audio Station。

- v0.3.1-dev 深度审查基线 054124c，审查记录见 [WATCH_CODE_REVIEW.md](WATCH_CODE_REVIEW.md)。修复队列所有权、旧异步结果、群晖曲目映射和分页、播放器重试/时间轴/超时、封面与会话清理；新增回归断言。实际编译/测试结果另记。

- v0.3.0-dev（源码 eb60419，2026-12-16）：HAP run [49770958037](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770958037) 成功，官方 SDK SHA-256 校验通过，CompileArkTS 6s151ms，BUILD SUCCESSFUL in 9s599ms，92 条 ArkTS 警告，无编译错误；工具链安装仍报告 1 项高危 npm 依赖提示，影响待核查。协议 run [49770957974](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770957974) 72 项断言通过。已下载 Artifact [16986125463](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770958037/artifacts/16986125463)，ZIP 和 HAP CRC 均通过，HAP 574534 bytes，SHA-256 29a3190329656474198ba9387a4c9ea12d9aad8ecd4b66135c9bfc96016619ff 与包内校验文件一致。module.json 版本 0.3.0-dev / versionCode 3，wearable，兼容/目标 API 26，modules.abc 已生成。未签名，未进行真实 NAS、设备安装、播放或 OTP 测试。

- be3d32f 协议 run 49770559304 实际通过 72 项断言；HAP run 49770559496 下载及校验通过，ArkTS 编译出现 6 处 10605038 动态 Record 字面量问题（编译器汇总 ERROR:7），修复为显式 Record 空对象与逐项赋值。等待新提交实际 HAP 结果。

- W2/W3：开始 Audio Station 7.0.3 / DSM 7.1.1-42962 双音源业务实现。新增 SynologyProtocol、SynologyClient 与 MusicClient 适配层，接入选择、登录/退出、分页文件夹及歌曲、原始流/MP3、封面、歌词。独立音源配置，内存 SID，切换停止播放，队列不保存请求 URL；不提前接入 Navidrome。常规 OTP 字段已接入，挑战 token、Secure SignIn 及真实 NAS 行为待验证。新增 35 项纯协议断言，实际测试与编译结果另记。

- HAP 首次成功：源码 8abe85f，run [49763835009](https://github.com/liu770172149/Watch6Bridge/actions/runs/49763835009)，官方 Linux CLI 26.0.1.450 下载 SHA-256 校验通过；JDK 21、Node 24.14.1、ohpm 26.0.1.220、Hvigor 6.26.22；CompileArkTS 通过，BUILD SUCCESSFUL in 7 s 804 ms。Artifact [16982166491](https://github.com/liu770172149/Watch6Bridge/actions/runs/49763835009/artifacts/16982166491) 已下载复核；未签名 HAP 505926 bytes，SHA-256 e5e37fd364ce8259d0c06091c37a33af6aab683e6e5687ef786d3a56ab0e3dba，与包内摘要一致；module.json 设备 wearable、包名 io.github.liu770172149.watch6bridge、版本 0.2.0-dev、兼容/目标 API 26。ZIP 校验通过。Artifact 2026-12-23 到期。协议 run 49763835309：37 项断言通过。93 条 ArkTS 警告（异常处理、弃用 API、设备能力与 ACCESS_NOTIFICATION_POLICY 等），工具链 pnpm 安装报告 1 个 high severity vulnerability，具体依赖与影响待核查，不能视为零风险。未签名，未安装/真机播放，Audio Station 业务和 Navidrome 未接入。

- HAP run 49763465914：SDK 校验及 Hvigor 初始化通过；PreBuild 报 00303038（hvigor-config.json5 必须存在 dependencies 字段）。改为空对象，保留官方内置插件。

- HAP run 49762565805 attempt 2：官方 CLI 下载、SHA-256、解压及 JDK 21 成功，实际 Node 24.14.1 / ohpm 26.0.1.220 / Hvigor 6.26.22。Hvigor 初始化失败 00303137（缺少用户 .npmrc）及 00308003（旧 file:hvigor 依赖路径不存在）；按构建器建议移除两个旧依赖，使用官方工具包内置插件，并为无配置的 runner 创建仅含公共 registry 的 .npmrc。尚未进入 ArkTS 源码检查。

- 所有者提供 Linux x64 CLI 26.0.1.450 官方下载链接与 SHA-256。依据官方 26.0.1 Release 配套表将 CI 与构建模型更新为 26.0.1 / Hvigor 6.26.22 / ohpm 26.0.1.220。compileSdkVersion 26.0.1，最低兼容和目标保持 26.0.0。链接有重复查询参数，需核对；连接不具备 Secrets 写入权限，待所有者保存两项 Secret 后下载校验和实际编译。未公开下载凭证。

- 新增 WATCH 6 独立 unsigned HAP 构建脚本与 Actions，锁定官方 CLI 26.0.0.865 / Hvigor 6.26.9 / JDK 21。需要所有者提供官网有效下载 URL 与独立核验 SHA-256（repository secrets），未得到 SDK 时预检明确失败；不发布、不签名。
- 新增 PlaybackIntent 播放代际与用户意图保护、取消延迟重试、断网回调隔离、后台任务/AVSession 释放、封面 HTTP/ImageSource/PixelMap 清理。暂停后系统媒体会话会释放，系统外部恢复能力待真机验证；旧事件与并发行为仍需 ArkTS 和真机检验。新增 16 个可移植生命周期断言（与原 21 项合计 37），GitHub Actions [49760650901](https://github.com/liu770172149/Watch6Bridge/actions/runs/49760650901) 已通过，日志 `Passed 37 protocol/lifecycle assertions`。HAP [49760650962](https://github.com/liu770172149/Watch6Bridge/actions/runs/49760650962) 预检失败：缺少官方工具包 URL 与 SHA-256，JDK 选择、SDK 下载及 ArkTS 编译均未执行，无 HAP。

- dev/watch-music 从 dca9b8e 创建。W1 迁移 FinTune 音乐源码至 watchmusic/，保留独立包名；增加 Jellyfin 音频流接口、HTTPS 地址约束、内存会话、网络注册与歌词 ticks 修正。
- W1 提交 fbc0138：已从远端回读 3 个纯协议 .ets、测试 TS 与 Python 脚本，5 个文件的 Git blob SHA 与本地副本逐个一致；当前云端 Node 22.16.0 / TypeScript 5.8.3 实际运行通过 21 项断言（HTTPS 校验、Jellyfin 音频流参数与断点偏移、群晖 API 发现与路径/版本检查）。独立 GitHub Actions 协议测试 [49759480343](https://github.com/liu770172149/Watch6Bridge/actions/runs/49759480343) 已通过，Node 22.23.5 / TypeScript 5.8.3，日志 `Passed 21 protocol assertions`。尚无 HAP 编译/签名/真机证据。AVSession 停止/暂停生命周期、延迟重试及资源释放需进一步修复。
- W2 已抽象音频流，曲库、认证、封面、歌词的统一层待实现。W3 已有 Audio Station 7.0.3 / DSM 7.1.1-42962 的 API 发现及版本校验基础；尚未连接真实 NAS。当时将 Navidrome 排在最后，现已取消。
- [音乐计划](WATCH_MUSIC_PLAN.md)、[HAP 构建预研](WATCH_HAP_BUILD.md)。Android 暂停；以下历史记录保留。

---

## 历史活动同步工作线（暂停）

历史阶段为 **M0 工程初始化**。首版目标是免 Root 手机向 WATCH 6 前台应用同步配送、导航和手机任务。

| 阶段 | 状态 | 已有证据或待完成条件 |
|---|---|---|
| M0 工程初始化 | 进行中 | main、README、计划和参考代码已入库。双端最小源码已新增；Android 云端构建、手机安装启动及通知授权连接通过（用户截图）；高德真实通知首次接收通过；v0.1.1-dev 导航解析已云端构建、单测及发布通过，真机三字段解析未成功且流体云变化期间普通回调未增加；待扩展公开通知诊断、撤销、外卖及 WATCH 6 验证 |
| M1 局域网验证 | 未开始 | 要验证热点互访、证书校验、配对、状态更新和断网恢复 |
| M2 手表界面 | 未开始 | 三类卡片在真机完成布局与表冠交互检查 |
| M3 手机伴侣 | 未开始 | 手机直接提供服务，无须电脑转发 |
| M4 真实通知 | 未开始 | 至少一种配送和一种导航应用完成真实通知测试 |
| M5 发布 | 未开始 | 记录兼容环境、安装流程、验收结果与产物 |

## 已有证据

- 2026-12-16：按仓库所有者要求下架三个旧版 Android APK 附件，清理不再保留的参考工程及相关文档链接。保留原始构建与验收记录，未来版本自动构建发布流程不变。

- 2026-12-16：v0.1.2-dev 源码 `7555a3e` 的 [GitHub Actions 49745194185](https://github.com/liu770172149/Watch6Bridge/actions/runs/49745194185) build、publish 均 success；单元测试任务、APK v2 签名、SHA-256 校验通过，日志 BUILD SUCCESSFUL in 3m 18s。历史构建通过，旧版 APK 附件已下架。11 项新增测试方法；Shizuku 授权、UMS 声明权限、通知快照均待真机验证，不代表 UMS 数据可读。

- 2026-12-16：v0.1.2-dev 新增官方 Shizuku API/provider 13.1.5 可选授权、UID 与远程权限检查、UMS Provider 声明诊断、Dhizuku 安装检测、公开通知扩展字段及前台 60 秒快照比较。只检查声明权限，不查询私有 UMS 数据、不执行命令、不绕过访问控制。快照仅比较允许的结构化字段和存在性，不比较原文。11 项新增合成测试，云端和真机结果待确认。

- 2026-12-16：用户提交 v0.1.1-dev 高德导航三张真机截图，ColorOS 流体云依次显示直行 90 米、直行 74 米、右转 42 米；三张截图普通通知发布/更新均为 1、撤销 0、标题 1、正文 1、展开正文 0、进度 1，导航状态变化 0、重复 0、未识别 1。证实本次测试区间普通通知回调未反映流体云变化，现有三字段解析未成功。不能据此断定所有普通通知字段或公开 API 均不可用。尚未验证导航结束撤销。截图未入库。

- 2026-12-16：v0.1.1-dev 源码 `3063d61` 的 [GitHub Actions 49741008128](https://github.com/liu770172149/Watch6Bridge/actions/runs/49741008128) build 和 publish 均 success，日志确认单元测试任务通过、BUILD SUCCESSFUL、v2 APK 签名及 SHA-256 校验。历史构建通过，旧版 APK 附件已下架。新增 16 项测试方法，原有 3 项保留；未做新版真机验证。


- 2026-12-16：新增 v0.1.1-dev 高德结构化解析、内存状态跟踪、卡片预览与合成回归测试。只读取用户选中的高德标准通知，输出有限枚举和距离，不保存原文、不联网。提交时云端结果待确认，真实通知字段值未验证。工作流移除首次发布复用特例，今后只发布本次成功构建。

- 2026-12-16：一加 12 / ColorOS 16 高德导航真机诊断截图：发布/更新 1，撤销 0，标题字段 1，正文字段 1，展开正文 0，进度字段 1；顶部流体云显示直行与 378 米。C02 高德首次真实通知事件接收及字段存在性部分通过。当前版本未读取字段值，不能证明普通通知包含 378 米、方向或有效进度，连续更新、结束撤销及其他来源仍待验证。未上传截图。

- 2026-12-16：用户提交一加 12 / ColorOS 16 真机运行截图，显示 Android 16 / API 36、0.1.0-dev、默认移动网络、通知权限已授权、监听服务已连接，美团/饿了么/高德均可勾选。Android 首页安装启动通过；未显示通知计数，真实事件接收、字段存在性、撤权、后台与局域网均未验证。历史 APK 附件已下架；发布任务 49738074076 第三次执行成功。证据为用户截图及 GitHub 构建/发布结果，未上传截图。

- 2026-12-16：云端构建 [49737048913](https://github.com/liu770172149/Watch6Bridge/actions/runs/49737048913) 成功，源码 `492283c`。日志确认 `BUILD SUCCESSFUL`、`:app:testDebugUnitTest`、APK v2 签名验证及 APK / 单测报告上传成功。真机未验收。配置 Releases 自动预发布；首次复用该已验证 APK，发布状态以 Actions 和 Releases 页面为准。首次发布 [49737950692](https://github.com/liu770172149/Watch6Bridge/actions/runs/49737950692) 下载及 APK SHA-256 校验通过，但创建 Release 返回 HTTP 403；GitHub API 要求开发分支含未进入默认分支的 workflow 文件时具备 Workflows 写权限。已配置专用仓库 secret `WATCH6BRIDGE_RELEASE_TOKEN` 的发布流程，等待所有者授权后重跑，不修改 main。

- 2026-12-16：Android 官方 Gradle 8.13 Wrapper 已提交（`e65f59e`），GitHub Actions 工作流已建立（`ce9ed38`）。首次及第二次云端运行失败于 `sdkmanager: command not found`，首次日志证实 Java 17、Gradle 8.13 与 Wrapper JAR 校验通过。`492283c` 修复 SDK 初始化，第三次构建 [49737048913](https://github.com/liu770172149/Watch6Bridge/actions/runs/49737048913) 已触发，记录此处时尚未取得成功产物。Android 编译、单测与真机安装仍待确认。main 未合并。

- 2026-12-16：用户确认手机为一加 12 / ColorOS 16。新增 `android/`、`watchmusic/` M0 最小源码与 [专项验收](M0_BOOTSTRAP.md)。仅静态工程准备；未执行 Gradle、Hvigor、HDC、ADB 或真机测试。

- Git 提交 `b45e101` 创建计划，`2801a6b` 收录 FinTune。保留的 FinTune 参考快照供手表工程开发参考。
- 本机已能使用 Git 和 Python。交接检查时 PATH 未找到 java 和 hdc。现有 adb 来自固件工具目录，开发时请使用 Android SDK 自带版本。
- 尚未在另一台未加密电脑上编译。未确认用户手表的实际固件、可用 SDK、网络路径或手机系统后台限制。参考作者的设备记录仅作起点。

## 历史活动同步工作线：下一次开发从哪里开始（暂停）

1. 按[环境指南](ENVIRONMENT.md)在目标电脑做一次干净克隆，记录工具版本、手机系统和表端固件，不记录账号、地址或设备序列号。
2. 按 [手表工程指南](../watchmusic/README.md) 和 [Android 工程指南](../android/README.md) 构建双端最小工程，完成本机调试签名、真机启动及 ColorOS 16 通知能力预研。
3. 完成 M0 后，优先验证模拟服务到手表的 HTTPS 请求及手机到手表的局域网可达性，按[测试清单](TESTING.md)记录结果，再进入卡片开发。

后续每次交接记录日期、提交、实际执行的检查、结果、剩余阻塞和下一步。未通过的检查保持未勾选。

- v0.3.1-dev 首轮审查修复已通过 108 项断言与 HAP 构建（49774643969，86 条警告）；第二轮修复零进度重试预算、旧播放器隔离、串行释放、封面响应上限及弃用上下文调用，待本轮 CI 复核。

- v0.3.1-dev 最终复查源码 0222630：117 项断言通过，HAP 构建成功（49775781665），75 条警告，Artifact 16987897508；完整验证见 WATCH_CODE_REVIEW.md。真机及构建工具链风险仍待核查。

- 2026-12-16：v0.3.1-dev 真机测试前修复两处 P1：等待 AVPlayer 确认暂停，失败保留实际播放状态及播控；弱网重试在本轮起流时只走一次备用选网，局域网 NAS 保留正常选网。Dot 环境使用 Node 运行原有 117 项协议断言与 5 组播放器/网络模拟回归，均通过；未用此结果替代 ArkTS 构建或真机验收。回归命令：`node watchmusic/tests/playback-recovery.test.cjs`（Node 24+）。HAP 和签名以本提交构建及设备验收为准。未扩展音源或跨页播放。

### 2026-12-27 腕上音乐网络复查（基线 beb3d50）

- P1：NetBinder.ets 原 61–105 行，绑定期间失网或退出可能留下旧绑定。跟踪绑定中 ID，退出时使排队任务失效并串行解绑，失败向调用方传播。EntryAbility、BrowsePage、LibraryBrowserView 处理拒绝。PlayerModel.ets 原 380–401 行，提前挂接断网回调。
- P2：合并网络事件，补注册缺失监听。AudioRangeLoader.ets 原 153–165 行，缓冲满时复用剩余数据并从 200 ms 逐步退避至 1 s，写入成功后复位。
- 本地播放模拟 28 场景通过，编译和其余协议测试见本提交 Actions。待真机复测两个音源切网续播、销毁重进、长时缓冲与功耗。

### 2026-12-27 起流与备用线路回归（基线 e685442）

- P1：PlayerModel.ets 原 134–142、381–400 行，起流失网与初始化拒绝并发时保留恢复意图，主动暂停除外。NetBinder.ets 原 71–89、297–307 行，公网起流改走备用网络后暂避故障 Wi-Fi 30 秒，不改变内网音源策略。
- P2：NetBinder.ets 原 144–165 行，补齐缺失监听，异步返回检查窗口代际，250 ms 合并能力事件。AudioRangeLoader.ets 原 153–177 行，连续满缓冲累计等待 60 秒后结束该读取，暂停或失网时重置计时。
- 本地 33 项播放与网络模拟、音频分段模拟通过。云端结果见本提交 Actions。待真机检查起流断网、主动暂停、Wi-Fi 切换及长时后台播放。

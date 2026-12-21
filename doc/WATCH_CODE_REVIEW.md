# WATCH 6 深度代码审查（v0.3.0-dev → v0.3.1-dev）

审查基线 054124c8287ea28ddbd889fbd5a5d45863d5fb78。行号均为审查基线，不是修复后行号。静态代码审查、第三方协议交叉核对与实际 CI 分开；尚未连接真实 NAS 或 WATCH 6。P0=安全/核心功能严重问题；P1=重要稳定性/功能；P2=维护/优化。没有发现已证实可远程利用的漏洞；P0 队列越账号是本地数据隔离缺陷，非已发生泄露。

| ID | 等级 | 基线文件/行 | 问题及证据 | 本轮处理 |
|---|---|---|---|---|
| R01 | P0 | common/AppConfig.ets:126-143; views/LibraryBrowserView.ets:149-169; pages/Index.ets:75-97 | 队列只按源存储，无服务器/账号归属，旧队列可能在更换账号或同源服务器后恢复 | QueueState 校验 owner，剔除 URL，拒绝历史无归属数据；群晖仅内存；退出清历史 |
| R02 | P1 | common/PlayerModel.ets:77-123, 284-340, 524-558 | 准备期暂停、切歌与重试的异步交错；seek 超时原逻辑仅在 isPlaying=true 内，准备阶段无法触发 | 代际检查、超时终止、异常处理与重试限额；继续审查真实回调 |
| R03 | P1 | common/PlayerModel.ets:195-222, 255-267, 295-301, 480-495 | 流偏移时 seek 使用绝对值；lastGoodPos 只增不减；长曲/剩余流时长错误 | PlaybackTimeline 相对时间轴转换、元数据优先、有效进度修正 |
| R04 | P1 | common/PlayerModel.ets:228-229, 161-179, 318-330 | playing 立即清零计数，短暂恢复会导致无限重连 | 保留一次曲目播放的有限重试预算；需实机断网回归 |
| R05 | P1 | common/SessionService.ets:46-57, 114-136 | 旧媒体会话回调可操作新队列；Promise 异步失败不被同步 catch 捕获 | 会话身份守卫、异步错误处理 |
| R06 | P1 | common/JellyfinClient.ets:101-155, 171-210; common/MusicClient.ets:38-41 | 401 被统一网络错误吞掉、重试旧会话、退出不注销服务端，ID 未编码 | 当前会话 401 信号、拒绝陈旧请求重试、Sessions/Logout、编码 ID；禁止记录凭证 |
| R07 | P1 | sources/synology/SynologyProtocol.ets:80-88; SynologyClient.ets:164-177 | 兼容性缺口：Folder 文件的 additional.song_id、Song 列表缺省 type/替代 items，未验证响应分页 | 按 DTO 分别映射、校验数组/offset/limit、去重与分页回退；合成测试 |
| R08 | P1 | pages/LyricsPage.ets:39-87, 121-166 | 页面离开后旧请求可能重启定时器；元数据或无时间戳行混入同步歌词 | 生命周期守卫、代际检查、单一计时器、时间戳排序过滤 |
| R09 | P1 | pages/PlayerPage.ets:92-162 | 快速切歌并发封面下载、图片解码无尺寸上限 | 销毁过期 HTTP 请求，限制响应大小，300×300 解码，释放资源；峰值下载与解码仍需实机测量 |
| R10 | P1 | common/NetBinder.ets:37-46, 151-183 | 任一网络丢失均触发暂停；IPv6 主机解析失败 | 按绑定 netId 过滤，修正 IPv6/IPv4 LAN 判定；选网并发及 VPN 仍需实测 |
| R11 | P1 | views/LoginView.ets:20-40; views/ServerConfigView.ets:17-36; views/LibraryBrowserView.ets:92-111; pages/BrowsePage.ets:125-138 | 页面销毁/换源/排序并发后旧响应可更新 UI | 结果代际、会话检查、页面生命周期守卫；登录离开后尽力注销 |
| R12 | P1 | views/MenuPanel.ets:255-279; SynologyClient.ets:122-123, 180-184 | 群晖 MP3 能力未用于菜单，选择后通用报错；AAC/码率不适用 | 根据能力显示 MP3，仍需 NAS 验证 |
| R13 | P1 待验证 | SynologyProtocol.ets:102-117; SynologyClient.ets:40-52, 81-87 | 二进制 URL 中 SID/SynoToken 必须按协议携带，系统/代理日志及跨源重定向行为未验证；HTTP SDK/AVPlayer 重定向控制需调查 | 保持 HTTPS，不主动记录 URL、不持久化凭证；仍需抓包及日志脱敏验收，不声称已消除泄露风险 |
| R14 | P1 待验证 | PlayerPage.ets:31,47-52,191-218; module.json5:13-25 | 音量 API 弃用、系统能力/权限告警 | 捕获异步失败；不增加 ACCESS_NOTIFICATION_POLICY，不盲目更换未验证 wearable API；需真机验证 |
| R15 | P1 待验证 | SessionService.ets:35-105 | 暂停销毁 AVSession 可能使蓝牙耳机不能恢复；后台任务启动停止失败需实机验证 | 保留现有策略，关闭旧会话回调；记录设备验证 |
| R16 | P2 | AppConfig.ets:27-150; MenuPanel.ets:142-176; BrowsePage.ets:86,110,147; LibraryBrowserView.ets:152,177,203,222; Index.ets:31,59,86 | Preferences 可能抛异常；getContext/AlertDialog/音量 API 弃用 | 补关键调用 catch；编译警告逐项归类，未全部迁移旧 API |
| R17 | P2 | entry/src/test/LocalUnit.test.ets:1-27; watch/oh-package.json5 | Hypium 只是模板，未纳入 CI，不能当作有效测试 | portable tests 扩充；Hypium 真机测试仍未配置 |
| R18 | P1 待验证 | watch/ci/build-hap.sh:29-33; run 49770958037 | 工具链 npm audit 报 1 high severity，日志未给包名/CVE | 不盲目升级 SDK 或 audit fix --force；后续在隔离 runner 定位依赖及 advisory |
| R19 | P2 | sources/MusicSourceProvider.ets:23-32; SynologyApiDiscovery.ets:19-32 | 地址端口范围未检查，发现路径/成功标志需严格验证 | 端口范围与路径/成功标志校验、回归测试 |
| R20 | P2 | watch/entry/src/main/ets/common/PlayerModel.ets:290-340; PlayerPage.ets:87-103; LyricsPage.ets:148-166 | 周期轮询功耗、长列表、封面图片峰值内存无法仅凭源码量化 | 页面退出停止轮询；后续实测功耗/内存，无性能数值承诺 |

## 文件覆盖

核心：common/AppConfig、CtxHolder、JellyfinClient、MusicClient、NetBinder、PlaybackIntent、PlayerModel、SessionService；entryability/EntryAbility；pages/BrowsePage、Index、LyricsPage、PlayerPage；sources/MusicSourceProvider、jellyfin/JellyfinStreamProvider、synology/SynologyApiDiscovery、SynologyClient、SynologyProtocol；views/LibraryBrowserView、LoginView、MenuPanel、ServerConfigView。重点检查凭证、协议、状态与生命周期。
工程：AppScope/app.json5、build-profile.json5.example、ci/build-hap.sh、code-linter.json5、entry/build-profile.json5、entry/hvigorfile.ts、entry/obfuscation-rules.txt、entry/oh-package.json5、module.json5、hvigor/hvigor-config.json5、hvigorfile.ts、oh-package.json5、README、第三方许可、Hypium 模板、portable tests。资源：两处 AppScope 资源、base/dark element、media SVG（foreground 内部渐变引用为本地片段）、layered_image、main_pages 与 router_map。检查路由/资源引用、权限与是否携带外部资源或密钥；没有对每个 UI 布局做真机像素级验证。
参考：https://music.aqzscn.cn/en/docs/notes/services/audiostation/ 、https://chrissong1994.github.io/synology-api/guide/apis/modules/AudioStation.html 、https://github.com/ZanwingMak/SynoMusic-OpenSource/blob/main/SynoMusic/Synology/AudioStationDTO.swift （仅协议字段参考，无复制实现）；https://developer.huawei.com/consumer/en/doc/harmonyos-references/arkts-apis-audio-audiomanager/ 。基线日志 https://github.com/liu770172149/Watch6Bridge/actions/runs/49770958037 。

## 真机验收门禁

用两套测试账号/同源不同服务器切换，确认不会看到旧曲库；快速切歌、准备期暂停/继续、断网恢复、播放到末尾、向前/向后 seek、长音轨、歌词页快速切换、封面快速切换、熄屏/耳机播控；群晖 OTP、原始 MP3/FLAC、MP3 转码、分页、封面/歌词、过期 SID；Jellyfin 回归。检查无未处理 Promise、资源泄漏或完整凭证输出。真实 NAS 版本及包构建号仍待确认。测试数据必须脱敏。


## 第二轮复查与基线警告逐条附录

首轮修复 `32f0be9`：协议 CI 108/108，HAP 编译成功（49774643969），警告 86（异常 54、弃用 21、设备能力 9、权限 2）。第二轮复查发现零进度重试重置预算、暂停/准备阶段旧实例归属及释放等待边界，改为明确自动重试标记、RetryBudget、播放器代际与串行释放；网络切换增加代际约束，过期会话重试前二次验证，封面 HTTP 最大响应限制 4 MiB，替换弃用 getContext 调用。仍需设备实测，并保留无法确认的 SDK 警告。npm 高危提示发生在 Hvigor 安装 pnpm@10.28.2 时；日志未给公告 ID，不能确认影响或直接执行 audit fix --force。生产 HAP 无 Node 运行时依赖，构建链风险仍未关闭。

以下 92 条均来自 v0.3.0-dev 的原始编译日志，位置为基线，不是修改后行号；异常警告不能一律视作缺陷，权限/能力须实机核验。

| # | 基线位置（watch/ 下） | 原始警告 |
|---|---|---|
| 1 | `entry/src/main/ets/common/JellyfinClient.ets:162:38` | Function may throw exceptions. Special handling is required. |
| 2 | `entry/src/main/ets/sources/synology/SynologyClient.ets:43:29` | Function may throw exceptions. Special handling is required. |
| 3 | `entry/src/main/ets/common/AppConfig.ets:27:37` | Function may throw exceptions. Special handling is required. |
| 4 | `entry/src/main/ets/common/AppConfig.ets:29:39` | Function may throw exceptions. Special handling is required. |
| 5 | `entry/src/main/ets/common/AppConfig.ets:33:17` | Function may throw exceptions. Special handling is required. |
| 6 | `entry/src/main/ets/common/AppConfig.ets:34:17` | Function may throw exceptions. Special handling is required. |
| 7 | `entry/src/main/ets/common/AppConfig.ets:35:17` | Function may throw exceptions. Special handling is required. |
| 8 | `entry/src/main/ets/common/AppConfig.ets:36:17` | Function may throw exceptions. Special handling is required. |
| 9 | `entry/src/main/ets/common/AppConfig.ets:42:37` | Function may throw exceptions. Special handling is required. |
| 10 | `entry/src/main/ets/common/AppConfig.ets:43:17` | Function may throw exceptions. Special handling is required. |
| 11 | `entry/src/main/ets/common/AppConfig.ets:44:17` | Function may throw exceptions. Special handling is required. |
| 12 | `entry/src/main/ets/common/AppConfig.ets:49:37` | Function may throw exceptions. Special handling is required. |
| 13 | `entry/src/main/ets/common/AppConfig.ets:50:17` | Function may throw exceptions. Special handling is required. |
| 14 | `entry/src/main/ets/common/AppConfig.ets:51:17` | Function may throw exceptions. Special handling is required. |
| 15 | `entry/src/main/ets/common/AppConfig.ets:52:17` | Function may throw exceptions. Special handling is required. |
| 16 | `entry/src/main/ets/common/AppConfig.ets:53:17` | Function may throw exceptions. Special handling is required. |
| 17 | `entry/src/main/ets/common/AppConfig.ets:58:37` | Function may throw exceptions. Special handling is required. |
| 18 | `entry/src/main/ets/common/AppConfig.ets:59:17` | Function may throw exceptions. Special handling is required. |
| 19 | `entry/src/main/ets/common/AppConfig.ets:60:17` | Function may throw exceptions. Special handling is required. |
| 20 | `entry/src/main/ets/common/AppConfig.ets:61:17` | Function may throw exceptions. Special handling is required. |
| 21 | `entry/src/main/ets/common/AppConfig.ets:65:37` | Function may throw exceptions. Special handling is required. |
| 22 | `entry/src/main/ets/common/AppConfig.ets:67:37` | Function may throw exceptions. Special handling is required. |
| 23 | `entry/src/main/ets/common/AppConfig.ets:68:37` | Function may throw exceptions. Special handling is required. |
| 24 | `entry/src/main/ets/common/AppConfig.ets:74:37` | Function may throw exceptions. Special handling is required. |
| 25 | `entry/src/main/ets/common/AppConfig.ets:75:17` | Function may throw exceptions. Special handling is required. |
| 26 | `entry/src/main/ets/common/AppConfig.ets:76:17` | Function may throw exceptions. Special handling is required. |
| 27 | `entry/src/main/ets/common/AppConfig.ets:80:37` | Function may throw exceptions. Special handling is required. |
| 28 | `entry/src/main/ets/common/AppConfig.ets:81:37` | Function may throw exceptions. Special handling is required. |
| 29 | `entry/src/main/ets/common/AppConfig.ets:88:37` | Function may throw exceptions. Special handling is required. |
| 30 | `entry/src/main/ets/common/AppConfig.ets:89:17` | Function may throw exceptions. Special handling is required. |
| 31 | `entry/src/main/ets/common/AppConfig.ets:90:17` | Function may throw exceptions. Special handling is required. |
| 32 | `entry/src/main/ets/common/AppConfig.ets:94:37` | Function may throw exceptions. Special handling is required. |
| 33 | `entry/src/main/ets/common/AppConfig.ets:95:37` | Function may throw exceptions. Special handling is required. |
| 34 | `entry/src/main/ets/common/AppConfig.ets:106:37` | Function may throw exceptions. Special handling is required. |
| 35 | `entry/src/main/ets/common/AppConfig.ets:110:19` | Function may throw exceptions. Special handling is required. |
| 36 | `entry/src/main/ets/common/AppConfig.ets:111:19` | Function may throw exceptions. Special handling is required. |
| 37 | `entry/src/main/ets/common/AppConfig.ets:114:37` | Function may throw exceptions. Special handling is required. |
| 38 | `entry/src/main/ets/common/AppConfig.ets:120:17` | Function may throw exceptions. Special handling is required. |
| 39 | `entry/src/main/ets/common/AppConfig.ets:121:17` | Function may throw exceptions. Special handling is required. |
| 40 | `entry/src/main/ets/common/AppConfig.ets:127:37` | Function may throw exceptions. Special handling is required. |
| 41 | `entry/src/main/ets/common/AppConfig.ets:128:17` | Function may throw exceptions. Special handling is required. |
| 42 | `entry/src/main/ets/common/AppConfig.ets:129:17` | Function may throw exceptions. Special handling is required. |
| 43 | `entry/src/main/ets/common/AppConfig.ets:133:37` | Function may throw exceptions. Special handling is required. |
| 44 | `entry/src/main/ets/common/AppConfig.ets:134:24` | Function may throw exceptions. Special handling is required. |
| 45 | `entry/src/main/ets/common/AppConfig.ets:139:37` | Function may throw exceptions. Special handling is required. |
| 46 | `entry/src/main/ets/common/AppConfig.ets:140:17` | Function may throw exceptions. Special handling is required. |
| 47 | `entry/src/main/ets/common/AppConfig.ets:141:17` | Function may throw exceptions. Special handling is required. |
| 48 | `entry/src/main/ets/common/AppConfig.ets:142:17` | Function may throw exceptions. Special handling is required. |
| 49 | `entry/src/main/ets/common/AppConfig.ets:143:17` | Function may throw exceptions. Special handling is required. |
| 50 | `entry/src/main/ets/common/AppConfig.ets:148:37` | Function may throw exceptions. Special handling is required. |
| 51 | `entry/src/main/ets/common/AppConfig.ets:149:17` | Function may throw exceptions. Special handling is required. |
| 52 | `entry/src/main/ets/common/AppConfig.ets:150:17` | Function may throw exceptions. Special handling is required. |
| 53 | `entry/src/main/ets/common/PlayerModel.ets:127:37` | The system capacity of this api 'media' is not supported on all devices |
| 54 | `entry/src/main/ets/common/PlayerModel.ets:127:43` | Function may throw exceptions. Special handling is required. |
| 55 | `entry/src/main/ets/common/PlayerModel.ets:128:48` | Function may throw exceptions. Special handling is required. |
| 56 | `entry/src/main/ets/common/PlayerModel.ets:341:36` | The system capacity of this api 'media' is not supported on all devices |
| 57 | `entry/src/main/ets/common/PlayerModel.ets:341:42` | Function may throw exceptions. Special handling is required. |
| 58 | `entry/src/main/ets/common/PlayerModel.ets:342:13` | Function may throw exceptions. Special handling is required. |
| 59 | `entry/src/main/ets/common/PlayerModel.ets:538:100` | Function may throw exceptions. Special handling is required. |
| 60 | `entry/src/main/ets/common/PlayerModel.ets:547:59` | Function may throw exceptions. Special handling is required. |
| 61 | `entry/src/main/ets/views/MenuPanel.ets:142:5` | 'AlertDialog' has been deprecated. |
| 62 | `entry/src/main/ets/views/MenuPanel.ets:142:17` | 'show' has been deprecated. |
| 63 | `entry/src/main/ets/views/MenuPanel.ets:158:5` | 'AlertDialog' has been deprecated. |
| 64 | `entry/src/main/ets/views/MenuPanel.ets:158:17` | 'show' has been deprecated. |
| 65 | `entry/src/main/ets/views/MenuPanel.ets:176:11` | Function may throw exceptions. Special handling is required. |
| 66 | `entry/src/main/ets/pages/BrowsePage.ets:86:24` | 'getContext' has been deprecated. |
| 67 | `entry/src/main/ets/pages/BrowsePage.ets:110:57` | 'getContext' has been deprecated. |
| 68 | `entry/src/main/ets/pages/BrowsePage.ets:147:29` | 'getContext' has been deprecated. |
| 69 | `entry/src/main/ets/pages/PlayerPage.ets:31:42` | The system capacity of this api 'audio' is not supported on all devices |
| 70 | `entry/src/main/ets/pages/PlayerPage.ets:47:19` | 'getVolume' has been deprecated. |
| 71 | `entry/src/main/ets/pages/PlayerPage.ets:47:29` | The system capacity of this api 'audio' is not supported on all devices |
| 72 | `entry/src/main/ets/pages/PlayerPage.ets:50:19` | 'getMaxVolume' has been deprecated. |
| 73 | `entry/src/main/ets/pages/PlayerPage.ets:50:32` | The system capacity of this api 'audio' is not supported on all devices |
| 74 | `entry/src/main/ets/pages/PlayerPage.ets:194:44` | 'getMaxVolume' has been deprecated. |
| 75 | `entry/src/main/ets/pages/PlayerPage.ets:194:57` | The system capacity of this api 'audio' is not supported on all devices |
| 76 | `entry/src/main/ets/pages/PlayerPage.ets:195:44` | 'getVolume' has been deprecated. |
| 77 | `entry/src/main/ets/pages/PlayerPage.ets:195:54` | The system capacity of this api 'audio' is not supported on all devices |
| 78 | `entry/src/main/ets/pages/PlayerPage.ets:203:19` | 'setVolume' has been deprecated. |
| 79 | `entry/src/main/ets/pages/PlayerPage.ets:203:19` | To use this API, you need to apply for the permissions: ohos.permission.ACCESS_NOTIFICATION_POLICY |
| 80 | `entry/src/main/ets/pages/PlayerPage.ets:203:29` | The system capacity of this api 'audio' is not supported on all devices |
| 81 | `entry/src/main/ets/pages/PlayerPage.ets:218:19` | 'setVolume' has been deprecated. |
| 82 | `entry/src/main/ets/pages/PlayerPage.ets:218:19` | To use this API, you need to apply for the permissions: ohos.permission.ACCESS_NOTIFICATION_POLICY |
| 83 | `entry/src/main/ets/pages/PlayerPage.ets:218:29` | The system capacity of this api 'audio' is not supported on all devices |
| 84 | `entry/src/main/ets/pages/PlayerPage.ets:470:44` | 'BEGIN' has been deprecated. |
| 85 | `entry/src/main/ets/entryability/EntryAbility.ets:15:42` | Function may throw exceptions. Special handling is required. |
| 86 | `entry/src/main/ets/views/LibraryBrowserView.ets:152:57` | 'getContext' has been deprecated. |
| 87 | `entry/src/main/ets/views/LibraryBrowserView.ets:177:29` | 'getContext' has been deprecated. |
| 88 | `entry/src/main/ets/views/LibraryBrowserView.ets:203:42` | 'getContext' has been deprecated. |
| 89 | `entry/src/main/ets/views/LibraryBrowserView.ets:222:24` | 'getContext' has been deprecated. |
| 90 | `entry/src/main/ets/pages/Index.ets:31:19` | 'getContext' has been deprecated. |
| 91 | `entry/src/main/ets/pages/Index.ets:59:26` | 'getContext' has been deprecated. |
| 92 | `entry/src/main/ets/pages/Index.ets:86:33` | 'getContext' has been deprecated. |


## 最终复查验证（2026-12-16）

- 构建源码：`02226300a80784ae3a8b81a4082fc29f01438b4a`；协议测试 run [49775781716](https://github.com/liu770172149/Watch6Bridge/actions/runs/49775781716)：117/117 断言通过；HAP run [49775781665](https://github.com/liu770172149/Watch6Bridge/actions/runs/49775781665)：官方 SDK SHA-256 校验、ArkTS 编译、unsigned HAP 上传通过，BUILD SUCCESSFUL in 10 s 827 ms。
- 警告 92 → 86 → 75，最终为异常 53、弃用 11、设备能力 9、权限 2。未屏蔽警告、未放宽证书验证、未新增权限。剩余警告保留为待实机核查项，不等价于 75 个已确认缺陷。
- [HAP Artifact 16987897508](https://github.com/liu770172149/Watch6Bridge/actions/runs/49775781665/artifacts/16987897508)：已下载并校验 ZIP SHA-256 与 Actions digest 一致，HAP CRC 校验通过，内含 ets/modules.abc、版本 0.3.1-dev / versionCode 4、bundle io.github.liu770172149.watch6bridge；HAP 633223 字节，SHA-256 `fc58668a0f6715ed97100f345949088ad8fe517a29d229683780812ff3bac202`，与包内清单一致。未签名、未安装真机。
- 构建依赖 pnpm@10.28.2 处于 [CVE-2026-55698](https://github.com/advisories/GHSA-w466-c33r-3gjp) 公告受影响范围；该公告修复版本为 10.34.2/11.5.3。CI audit 只报告 1 high，未给具体公告 ID，不断言是此 CVE；保留构建供应链风险，优先在隔离环境验证官方兼容更新，不运行不可信仓库/锁文件，不强制 audit fix。
- 仍待 DSM 7.1.1-42962 / Audio Station 7.0.3 和 WATCH 6 真机验收，包括 OTP、封面/歌词、流、重定向与 SID 日志、耳机播控、网络切换、系统权限、长时间内存/功耗。未开发 Navidrome。


## 2026-12-21 本机缓冲复查

基线 489fc2667abee89287e47707244bdd5d18052096，修改范围为 AudioRangeLoader、PlayerModel 诊断、版本和对应模拟回归。

- P1（已修复，继续真机复测）AudioRangeLoader 的 respondData 满缓冲分支提前终止 pump，诊断可见后续 read 停止。改为保留至多一个 BLOCK 的当前数据，等待可用空间，并由 read/close/dispose 取消。
- 检查取消后的代际门禁、HTTP finally 销毁、等待定时器清理，以及诊断文本不含地址、曲目或会话。TLS、同地址约束及无重定向约束沿用。
- P2（待量测）满缓冲时每 200ms 唤醒，等待期功耗待设备对照。SDK 文档描述 -3 后等待下一次读取，当前为实际设备未再回调时的兼容处理，需持续观察。
- 204 项协议断言、音频分段模拟通过，完整 HAP 编译签名通过。有限真机进度观察通过，不能替代整曲、切歌、暂停、熄屏和不同格式的验收。本次提交包含源码、诊断和回归用例。

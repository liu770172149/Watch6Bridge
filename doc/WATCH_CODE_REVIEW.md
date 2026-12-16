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

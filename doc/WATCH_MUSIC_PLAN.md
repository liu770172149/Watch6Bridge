# WATCH 6 独立音乐开发计划

目标 WATCH 6、API 26。保持 FinTune 原始参考快照不变。仅三音源：Jellyfin 第一，群晖 Audio Station 7.0.3 / DSM 7.1.1-42962 第二，Navidrome 最后。无 Android 依赖，不增加其他音源、离线下载等需求。

| 阶段 | 验收 | 状态 |
|---|---|---|
| W1 | FinTune 迁移、Jellyfin 真实播放、圆屏与系统播控 | 真机安装和启动通过，播放、圆屏与系统播控待验 |
| W2 | 统一认证、曲库、曲目、音频流、封面、歌词与音源隔离 | 双音源客户端及界面已接入，HAP 编译通过，真机待验 |
| W3 | Audio Station 动态 API 发现、登录、浏览、原始流、MP3 | 登录、SID、分页浏览、原始流/MP3 源码已接入，电脑已通过 HTTPS 登录、曲库及音频片段读取，手表已登录并显示歌曲，原始流分段修复待复测 |
| W4 | Audio Station 封面、歌词、续播、后台 | 封面/歌词接入，共用播放核心，待实测 |
| W5 | Navidrome OpenSubsonic 登录、曲库、播放 | 最后实施 |
| W6 | 三音源切换、稳定性、功耗及发布 | 待验证 |

范围决定（2026-12-17）：暂不将蓝牙借网/手机网络接力纳入开发与验收，后续可能开通 eSIM 使用手表独立蜂窝网络；真机网络验收以 Wi-Fi/局域网及后续 eSIM 路径为准，既有 NetBinder 改动保留。

W1 暂仅 HTTPS；证书验证不可关闭；HTTPS 支持可选的系统加密会话储存，重启时向服务端验证；不保存密码或 OTP，HTTP 始终仅内存。队列不得保存带认证参数的 URL。保留参考来源，不复制图片截图。网络注册及注销、登录清理、歌词单位已作初步调整；延迟重试、AVSession 长时任务关闭/暂停、封面资源释放、冷启动断点恢复仍需系统性修复。任何真机兼容性结论以实际测试为准。

Audio Station：通过 SYNO.API.Info 获取路径和版本，随后适配 SYNO.API.Auth 登录与 Audio Station Folder/Song/Stream 等接口。仅普通账号，默认 HTTPS，允许用户确认后使用私网 IPv4 HTTP，处理 OTP/会话失效，禁止日志记录 SID。DSM 7.1.1 不提供 AAC 转码；先验证原始流，再验证 MP3。SynologyClient 通过动态发现及表单 POST 实现只读曲库、认证、注销和歌词，流及封面使用会话请求头；首版 OTP 输入支持常规 otp_code，挑战 token / Secure SignIn 尚未实现。每页 100 条；浏览可手动翻页，顺序播放到队尾可接到下一页。默认原始流，MP3 需服务端报告能力，不支持指定转码码率。完整套件构建号与接口版本仍需真机 NAS 验证。

DSM 官方 https://kb.synology.com/en-global/DG/DSM_Login_Web_API_Guide/2 。业务 API 需要兼容测试。Navidrome 官方 https://www.navidrome.org/docs/developers/subsonic-api/ ，在前两音源稳定后实现。


v0.3.1-dev 代码审查及回归：见 [WATCH_CODE_REVIEW.md](WATCH_CODE_REVIEW.md)。不得将模拟断言作为真机验收。
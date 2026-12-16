# WATCH 6 独立音乐开发计划

目标 WATCH 6、API 26。保持 FinTune 原始参考快照不变。仅三音源：Jellyfin 第一，群晖 Audio Station 7.0.3 / DSM 7.1.1-42962 第二，Navidrome 最后。无 Android 依赖，不增加其他音源、离线下载等需求。

| 阶段 | 验收 | 状态 |
|---|---|---|
| W1 | FinTune 迁移、Jellyfin 真实播放、圆屏与系统播控 | 源码迁移，HAP/真机待验 |
| W2 | 统一认证、曲库、曲目、音频流、封面、歌词与音源隔离 | 播放流接口初步实现，其他待实现 |
| W3 | Audio Station 动态 API 发现、登录、浏览、原始流、MP3 | API 发现及版本校验基础，登录与业务待实现 |
| W4 | Audio Station 封面、歌词、续播、后台 | 待实现 |
| W5 | Navidrome OpenSubsonic 登录、曲库、播放 | 最后实施 |
| W6 | 三音源切换、稳定性、功耗及发布 | 待验证 |

W1 暂仅 HTTPS；证书验证不可关闭；认证保留内存，重启需登录。后续研究官方安全存储。队列不得保存带认证参数的 URL。保留参考来源，不复制图片截图。网络注册及注销、登录清理、歌词单位已作初步调整；延迟重试、AVSession 长时任务关闭/暂停、封面资源释放、冷启动断点恢复仍需系统性修复。任何真机兼容性结论以实际测试为准。

Audio Station：通过 SYNO.API.Info 获取路径和版本，随后适配 SYNO.API.Auth 登录与 Audio Station Folder/Song/Stream 等接口。仅普通账号、HTTPS，处理 OTP/会话失效，禁止日志记录 SID。DSM 7.1.1 不提供 AAC 转码；先验证原始流，再验证 MP3。当前 Discovery helper 只构造 URL 和校验返回路径/版本，不发送请求。完整套件构建号与接口版本仍需真机 NAS 验证。

DSM 官方 https://kb.synology.com/en-global/DG/DSM_Login_Web_API_Guide/2 。业务 API 需要兼容测试。Navidrome 官方 https://www.navidrome.org/docs/developers/subsonic-api/ ，在前两音源稳定后实现。

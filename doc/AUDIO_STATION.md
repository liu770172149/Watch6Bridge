# Audio Station 7.0.3 适配记录

目标：DSM 7.1.1-42962、Audio Station 7.0.3（具体 build 待 NAS 确认）。

资料：官方 DSM Login Web API Guide https://kb.synology.com/en-global/DG/DSM_Login_Web_API_Guide/2 、https://kb.synology.com/en-global/DG/DSM_Login_Web_API_Guide/3 ，Audio Station release notes https://www.synology.com/en-global/releaseNote/AudioStation 。业务协议交叉参考音流 https://music.aqzscn.cn/docs/notes/services/audiostation/ 、@fett/synology-api https://chrissong1994.github.io/synology-api/guide/apis/modules/AudioStation.html （含 7.0.3-5401 示例）和 N4S4/synology-api https://github.com/N4S4/synology-api/blob/master/synology_api/audiostation.py 。独立实现，仅参考接口字段；未复制客户端实现或真实示例凭证。

- SYNO.API.Info query，校验相对 CGI 路径与版本。SYNO.API.Auth 优先 v6，POST 表单携带账号密码、session=AudioStation、format=sid；支持常规 otp_code，不承诺新版 challenge/设备信任。
- Info.getinfo 用于权限及 MP3 能力；Folder.list v2、Song.list v3 分页、additional=song_tag,song_audio；duration 秒换算为 ticks，复用原 UI 模型。目录及全部歌曲分页 100 条，排序按支持字段，添加时间降级标题排序。
- Stream v2 stream；transcode 使用 /0.mp3 和 format=mp3。Cover v1 getsongcover；Lyrics v2 getlyrics，返回文本/LRC 复用现有解析。
- 登录后 SID/SynoToken 仅内存；业务 POST 使用表单，二进制流和封面按参考使用临时 URL 参数。不得持久化或主动输出完整 URL，反向代理访问日志也需注意脱敏。HTTPS 有效证书；不使用忽略证书选项。
- 仅原始音频、MP3（服务器报告能力时），无 AAC 转码、码率选择、群晖服务端时间偏移；断点走 AVPlayer seek，失败提示。退出/切换停止并尽力 logout，106/107/119 重新登录；不保存密码，不自动续期。
- Jellyfin 与 Audio Station 独立 Preferences，当前仅一个活动会话，切换需重新登录。群晖不恢复旧队列，队列不保存含凭证 URL。项目仅维护 Jellyfin 和 Audio Station；Navidrome / OpenSubsonic 接入已取消，见[音乐开发计划](WATCH_MUSIC_PLAN.md)。
- 真实 NAS 接口、OTP、网络重定向、权限、封面、音频流、后台播放及断网行为待使用者真机验证。测试只用合成数据；不上传真实 NAS 信息。


## 构建与验收证据

v0.3.0-dev（源码 eb60419，2026-12-16）：HAP run [49770958037](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770958037) 成功，官方 SDK SHA-256 校验通过，CompileArkTS 6s151ms，BUILD SUCCESSFUL in 9s599ms，92 条 ArkTS 警告，无编译错误；工具链安装仍报告 1 项高危 npm 依赖提示，影响待核查。协议 run [49770957974](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770957974) 72 项断言通过。已下载 Artifact [16986125463](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770958037/artifacts/16986125463)，ZIP 和 HAP CRC 均通过，HAP 574534 bytes，SHA-256 29a3190329656474198ba9387a4c9ea12d9aad8ecd4b66135c9bfc96016619ff 与包内校验文件一致。module.json 版本 0.3.0-dev / versionCode 3，wearable，兼容/目标 API 26，modules.abc 已生成。未签名，未进行真实 NAS、设备安装、播放或 OTP 测试。


v0.3.1-dev：支持 folder additional.song_id、Song.list songs/items 及缺省 type，分页校验 offset/limit，MP3 按能力显示；群晖播放历史仅内存会话。详见 WATCH_CODE_REVIEW.md。
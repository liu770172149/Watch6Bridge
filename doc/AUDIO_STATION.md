# Audio Station 7.0.3 适配记录

目标：DSM 7.1.1-42962、Audio Station 7.0.3（具体 build 待 NAS 确认）。

资料：官方 DSM Login Web API Guide https://kb.synology.com/en-global/DG/DSM_Login_Web_API_Guide/2 、https://kb.synology.com/en-global/DG/DSM_Login_Web_API_Guide/3 ，Audio Station release notes https://www.synology.com/en-global/releaseNote/AudioStation 。业务协议交叉参考音流 https://music.aqzscn.cn/docs/notes/services/audiostation/ 、@fett/synology-api https://chrissong1994.github.io/synology-api/guide/apis/modules/AudioStation.html （含 7.0.3-5401 示例）和 N4S4/synology-api https://github.com/N4S4/synology-api/blob/master/synology_api/audiostation.py 。独立实现，仅参考接口字段；未复制客户端实现或真实示例凭证。

- SYNO.API.Info query，校验相对 CGI 路径与版本。SYNO.API.Auth 优先 v6，POST 表单携带账号密码、session=AudioStation、format=sid；支持常规 otp_code，不承诺新版 challenge/设备信任。
- Info.getinfo 用于权限及 MP3 能力；Folder.list v2、Song.list v3 分页、additional=song_tag,song_audio；duration 秒换算为 ticks，复用原 UI 模型。目录及全部歌曲分页 100 条，排序按支持字段，添加时间降级标题排序。
- Stream v2 stream；transcode 使用 /0.mp3 和 format=mp3。Cover v1 getsongcover；Lyrics v2 getlyrics，返回文本/LRC 复用现有解析。
- 登录后 SID/SynoToken 仅内存；业务 POST 使用表单，二进制流和封面按参考使用临时 URL 参数。不得持久化或主动输出完整 URL，反向代理访问日志也需注意脱敏。HTTPS 有效证书；不使用忽略证书选项。
- 仅原始音频、MP3（服务器报告能力时），无 AAC 转码、码率选择、群晖服务端时间偏移；断点走 AVPlayer seek，失败提示。退出/切换停止并尽力 logout，106/107/119 重新登录；不保存密码，不自动续期。
- Jellyfin 与 Audio Station 独立 Preferences，当前仅一个活动会话，切换需重新登录。群晖不恢复旧队列，队列不保存含凭证 URL。Navidrome 不接入。
- 真实 NAS 接口、OTP、网络重定向、权限、封面、音频流、后台播放及断网行为待使用者真机验证。测试只用合成数据；不上传真实 NAS 信息。


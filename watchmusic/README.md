# Watch6Bridge Music

当前维护基线为 `main` / `watchmusic/`，版本 `0.3.6-fix1`（versionCode 12）。

独立 WATCH 6 音乐播放器，当前接入 Jellyfin 与 Audio Station（目标 DSM 7.1.1-42962 / 7.0.3），不计划接入其他音源。保留独立包名 io.github.liu770172149.watch6bridge。FinTune 移植部分保留原许可 LICENSE-FinTune；未复制参考截图、备份扩展及原作者签名。

## 本机构建

使用官方 DevEco Studio 26 / HarmonyOS API 26。将 build-profile.json5.example 复制为本地 build-profile.json5（已忽略），使用 IDE 匹配的 Hvigor/ohpm 插件及本人设备调试签名。检出 main 后打开 watchmusic/，Sync、Build HAP、HDC 真机 Run。旧开发分支已有未签名 HAP；仓库记录 fix1 本机签名安装启动与缓冲卡点改善，完整真机验收仍待执行。main 独立构建状态见 ../doc/WATCH_HAP_BUILD.md 与 Actions。

默认使用 HTTPS（有效证书）。Audio Station 额外支持局域网 HTTP。在「局域网 HTTP」中输入私网 IPv4 与端口（DSM 常用 5000），点击「测试并保存」并确认风险。仅接受 10/8、172.16/12、192.168/16 的标准点分十进制地址，不接受域名或路径。账号、密码、验证码和会话均可能被窃听或篡改，仅在可信网络使用低权限账号。应用不自动降级 HTTPS。HTTP 接口及封面请求禁用重定向，媒体流由系统播放器处理，重定向行为待验证。Jellyfin 仅支持 HTTPS；HTTPS 登录可选择“记住登录”。系统资产库只保存会话令牌，重启后向服务端验证；未勾选或仅 HTTP 时会话仍只在内存。禁止将真实服务器地址、凭证或曲库数据用作测试夹具。使用者自行验证网络与音频格式；系统播控、断点恢复和完整暂停生命周期仍需真机回归。

## 可移植协议测试

在装有 Python 3、Node.js 和 TypeScript 编译器 tsc 的开发环境运行：

    python3 watchmusic/tests/run_protocol_tests.py

测试直接复制纯协议 .ets 文件至临时目录，按 TypeScript 语法运行；不等价于 ArkTS 编译或真机测试。详见 ../doc/WATCH_MUSIC_PLAN.md 与 ../doc/WATCH_HAP_BUILD.md。

## Linux unsigned HAP CI

按 ../doc/WATCH_HAP_BUILD.md 配置官方 CLI 26.0.1.450、JDK 21，执行 bash watchmusic/ci/build-hap.sh。公开 Actions 仅上传 unsigned HAP 和摘要；安装需要设备授权签名。PlaybackIntent 回归测试仍是可移植测试，不代表 ArkTS 编译。


首个未签名 HAP：[构建产物](https://github.com/liu770172149/Watch6Bridge/actions/runs/49763835009/artifacts/16982166491)（2026-12-23 到期），来源 8abe85f；需本地设备授权签名后才能安装。

## Audio Station 首轮测试

启动选择 Audio Station，输入 NAS HTTPS 地址（例如 https://nas.example.com:5001），测试 API 发现后使用仅有 Audio Station 权限的普通账号登录。默认原始音频，服务端报告 MP3 能力时可在菜单选择 MP3。文件夹与全部歌曲每页 100 条，浏览可手动打开下一页，顺序播放到页尾会尝试继续下一页。可选恢复尚未过期的 HTTPS 会话；不支持 Secure SignIn/挑战 token、任意码率或 NAS 服务端时间偏移。旧版已有原始音频真机出声记录；本版续登录、切网和跨页待实测。切换音源或退出会停止播放并清理本地凭证，尽力注销 DSM 会话。不要分享真实 SID、完整播放 URL、NAS 日志或账号密码。

## v0.3.0-dev 双音源构建

v0.3.0-dev（源码 eb60419，2026-12-16）：HAP run [49770958037](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770958037) 成功，官方 SDK SHA-256 校验通过，CompileArkTS 6s151ms，BUILD SUCCESSFUL in 9s599ms，92 条 ArkTS 警告，无编译错误；工具链安装仍报告 1 项高危 npm 依赖提示，影响待核查。协议 run [49770957974](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770957974) 72 项断言通过。已下载 Artifact [16986125463](https://github.com/liu770172149/Watch6Bridge/actions/runs/49770958037/artifacts/16986125463)，ZIP 和 HAP CRC 均通过，HAP 574534 bytes，SHA-256 29a3190329656474198ba9387a4c9ea12d9aad8ecd4b66135c9bfc96016619ff 与包内校验文件一致。module.json 版本 0.3.0-dev / versionCode 3，wearable，兼容/目标 API 26，modules.abc 已生成。未签名，未进行真实 NAS、设备安装、播放或 OTP 测试。
历史 v0.3.0-dev 构建记录保留；当前在 Windows DevEco Studio 中检出 main、打开 watchmusic/，保留本地 build-profile.json5 与现有授权签名；从源码编译后安装。不要把真实账号、完整 URL 或签名配置提交到公开 GitHub。

## v0.3.1-dev 审查修复

见 ../doc/WATCH_CODE_REVIEW.md。Jellyfin 播放历史仅同服务器同用户恢复，旧无归属队列不恢复；退出登录清除播放历史。群晖队列仅当前内存会话。没有真实手表/NAS 验收。

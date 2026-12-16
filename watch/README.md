# Watch6Bridge Music W1

独立 WATCH 6 音乐播放器，当前迁移 Jellyfin，Audio Station 有 API 发现基础，Navidrome 尚未接入。保留独立包名 io.github.liu770172149.watch6bridge。FinTune 移植部分保留原许可 LICENSE-FinTune；未复制参考截图、备份扩展及原作者签名。

## 本机构建

使用官方 DevEco Studio 26 / HarmonyOS API 26。将 build-profile.json5.example 复制为本地 build-profile.json5（已忽略），使用 IDE 匹配的 Hvigor/ohpm 插件及本人设备调试签名。打开 watch/，Sync、Build HAP、HDC 真机 Run。已成功云端编译未签名 HAP，见 ../doc/WATCH_HAP_BUILD.md（真机签名、安装及播放尚未验收）。

W1 暂仅接受 HTTPS（有效证书）；凭证仅在内存，重启需重新登录。禁止将真实服务器地址、凭证或曲库数据用作测试夹具。使用者自行验证网络与音频格式；系统播控完整停止及暂停生命周期尚待修复。

## 可移植协议测试

在装有 Python 3、Node.js 和 TypeScript 编译器 tsc 的开发环境运行：

    python3 watch/tests/run_protocol_tests.py

测试直接复制纯协议 .ets 文件至临时目录，按 TypeScript 语法运行；不等价于 ArkTS 编译或真机测试。详见 ../doc/WATCH_MUSIC_PLAN.md 与 ../doc/WATCH_HAP_BUILD.md。

## Linux unsigned HAP CI

按 ../doc/WATCH_HAP_BUILD.md 配置官方 CLI 26.0.1.450、JDK 21，执行 bash watch/ci/build-hap.sh。公开 Actions 仅上传 unsigned HAP 和摘要；安装需要设备授权签名。PlaybackIntent 回归测试仍是可移植测试，不代表 ArkTS 编译。


首个未签名 HAP：[构建产物](https://github.com/liu770172149/Watch6Bridge/actions/runs/49763835009/artifacts/16982166491)（2026-12-23 到期），来源 8abe85f；需本地设备授权签名后才能安装。

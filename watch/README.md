# WATCH 6 M0 最小工程

API 26 / Stage / wearable。独立包名 `io.github.liu770172149.watch6bridge`。尚未编译、签名或真机安装。

1. 安装支持 wearable 和 API 26 的 DevEco Studio 与 HarmonyOS SDK。
2. 将 `build-profile.json5.example` 复制为本目录的 `build-profile.json5`（被根 .gitignore 排除）。
3. 在 DevEco Studio 打开本目录，使用 IDE 的 Hvigor 工具链同步。若 IDE 需要生成本地 Hvigor 包或 wrapper，使用 IDE 对应 SDK 的默认模板，不复制其他项目的签名信息。
4. 在 Project Structure / Signing Configs 使用自己的账号和已授权手表配置调试签名，令 default product 使用有效的 signingConfig。不要提交实际签名配置。
5. 开启 WATCH 6 开发者模式，按该固件支持的方式连接 HDC；使用 SDK 自带 `hdc list targets` 检查设备。
6. Build / Run entry 模块，验证首页“Watch6Bridge / v0.1.0-dev / M0 · 首页已加载”。
7. 记录实际 SDK、DevEco Studio、固件版本、HAP 构建结果和前后台生命周期日志。若图标或构建模板不适配本机 SDK，以 IDE wearable 模板修正并记录差异。

M0 不申请 INTERNET、后台运行或音频权限，不发起网络请求，不使用参考项目的应用包名。

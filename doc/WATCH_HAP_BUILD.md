# WATCH 6 HAP 构建预研

华为官方 DevEco Studio 26.0.0 / HarmonyOS 26.0.0 SDK 支持 API 26；官方命令行工具含 SDK，26.0.0+ 推荐 JDK 21。参考 https://developer.huawei.com/consumer/en/doc/doccenter-deveco-studio/ide-command-line-building-app 和 https://developer.huawei.com/consumer/en/doc/harmonyos-releases/deveco-studio-new-features-2600/ 。

优先使用官方 DevEco Studio 或 Command Line Tools，按对应版本文档配置 DEVECO_SDK_HOME、Node.js、ohpm、Hvigor。不要用未知来源 SDK 或 OpenHarmony SDK 替代目标 HarmonyOS SDK。FinTune 的 file:hvigor 与 file:hvigor-ohos-plugin 依赖需要对应工具链；未迁移 1.18MB 参考 wrapper JS，优先使用官方命令行工具。先核对 hvigorw --version、ohpm --version、API 26 SDK，使用 IDE 生成的本地 build-profile.json5。

当前云端无已验证 API 26 工具链，不能声称 HAP 编译成功。可考虑专用受信任 runner；公开仓库不得运行不可信 PR 的带密钥任务。先完成无签名编译，再在受信任设备签名，不上传证书私钥、不公开设备授权 Profile，不复用 Android 发布 PAT。HAP 安装需匹配包名、设备及签名。签名与发布独立验收。

可移植协议测试与 ArkTS/Hypium、HAP 实际编译分别记录；TypeScript 测试通过不等于 ArkTS 编译通过。

## Linux 云端构建调查

华为官方说明 Linux CLI 可构建 HAP（https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-command-line-building-app/）。候选 GitHub-hosted ubuntu runner + JDK 21 + 官方 Linux x64 Command Line Tools 26.0.0（内含 HarmonyOS API 26 SDK）。需从官方站点获得合法可用的具体工具包及校验值，确认下载授权、解压路径、SDK/插件版本和构建命令，不能使用未经验证的第三方 SDK 镜像。现已创建独立 watch-protocol.yml，仅用只读权限运行无凭证的 TypeScript 协议测试；该工作流不编译 HAP，也不创建发布。
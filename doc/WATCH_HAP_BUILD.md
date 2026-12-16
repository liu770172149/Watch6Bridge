# WATCH 6 HAP 构建

锁定华为官方 Linux x64 Command Line Tools 26.0.0.865（2026-10-31 Patch），HarmonyOS 26.0.0 Release SDK、Hvigor 6.26.9、ohpm 26.0.0.630、Node 24.14.1，JDK 21。官方资料：

- https://developer.huawei.com/consumer/cn/doc/harmonyos-releases/deveco-studio-new-features-2600/
- https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-command-line-building-app/
- https://developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos

官方 Linux 环境要求 glibc >= 2.28，内存至少 8 GB（推荐 16 GB），磁盘建议 100 GB 以上。标准 runner 的可用磁盘可能不够，首次实际构建需验证，不能声称满足全部推荐条件。

## GitHub Actions

watch-hap.yml 只在 dev/watch-music 的 watch/ 变更或该分支的手动触发时运行，contents: read，checkout 不保留凭证；只上传无签名 HAP 和 SHA256SUMS，7 天有效。不上传 SDK、缓存、签名材料或日志文件，不创建 Release。公开仓库不接受外部 PR 的带 secret 构建。

仓库所有者从华为下载中心取得 Linux x64 26.0.0.865 的官方有效直链和按官方完整性指引独立核对的 SHA-256。到 Settings > Secrets and variables > Actions > New repository secret 配置 DEVECO_CLI_URL、DEVECO_CLI_SHA256。不要提交链接、密钥或压缩包；临时下载 URL 失效时更新 secret。遵守 SDK 下载和使用条款，不重新分发 SDK。不使用未经核验的镜像。不把 SHA-256 仅从未可信的镜像计算后当官方校验值。

配置后可重新运行已有失败的 HAP workflow；也可在 dev/watch-music 推送 watch/ 改动触发。workflow_dispatch 在默认分支不存在时可能不可用。缺少两项参数时 preflight 明确失败，不执行 ArkTS 编译。

## 本地 Linux

官方工具包解压后设置 DEVECO_CLI_HOME 指向 command-line-tools，JDK 21 的 JAVA_HOME 和 PATH 已配置，在干净 checkout 执行 bash watch/ci/build-hap.sh。此脚本拒绝覆盖本地签名配置，使用 unsigned 模板，运行 ohpm install --all 和 hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon，检查 ZIP 结构后输出 watch/build/ci-hap。项目配置及命令仍需通过实际 SDK 验证，不能以脚本存在代替编译。

## 安装

未签名 HAP 不是可直接安装的 WATCH 6 测试包。需要所有者在受信任本地 DevEco Studio 环境用匹配应用包名、设备授权的调试证书和 Profile 签名后，通过 HDC 安装。不要在公开 CI 上传真实设备 Profile、私钥或签名密码。

当前 SDK URL / 校验值尚未取得，不代表已有 HAP；以实际 Actions 日志为准。

## 首次云端执行记录（2026-12-16）

- 源码 d739037e，HAP run [49760650962](https://github.com/liu770172149/Watch6Bridge/actions/runs/49760650962) checkout 成功，官方 SDK 配置预检失败（exit 1）；下载、编译和上传步骤跳过。没有 ArkTS 编译错误可供定位，也没有 HAP 产物。
- 协议与生命周期 run [49760650901](https://github.com/liu770172149/Watch6Bridge/actions/runs/49760650901) 成功，TypeScript 5.8.3，37 项断言通过。
- 配置两项仓库 Secret 后重跑失败的 HAP run，先确认工具链与实际 ArkTS 编译日志。
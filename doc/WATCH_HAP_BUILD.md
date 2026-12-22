# WATCH 6 HAP 构建

锁定华为官方 Linux x64 Command Line Tools 26.0.1.450（2026-11-30 Release），HarmonyOS 26.0.1 Release SDK、Hvigor 6.26.22、ohpm 26.0.1.220、Node 24.14.1，JDK 21。官方资料：

- https://developer.huawei.com/consumer/cn/doc/harmonyos-releases/deveco-studio-new-features-2601/
- https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-command-line-building-app/
- https://developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos

官方 Linux 环境要求 glibc >= 2.28，内存至少 8 GB（推荐 16 GB），磁盘建议 100 GB 以上。标准 runner 的可用磁盘可能不够，首次实际构建需验证，不能声称满足全部推荐条件。

## GitHub Actions

watch-hap.yml 只在 main 的 watchmusic/ 或本工作流文件变更、或 main 的手动触发时运行，contents: read，checkout 不保留凭证；只上传无签名 HAP 和 SHA256SUMS，7 天有效。不上传 SDK、缓存、签名材料或日志文件，不创建 Release。公开仓库不接受外部 PR 的带 secret 构建。

仓库所有者从华为下载中心取得 Linux x64 26.0.1.450 的官方有效直链和按官方完整性指引独立核对的 SHA-256。到 Settings > Secrets and variables > Actions > New repository secret 配置 DEVECO_CLI_URL、DEVECO_CLI_SHA256。不要提交链接、密钥或压缩包；临时下载 URL 失效时更新 secret。遵守 SDK 下载和使用条款，不重新分发 SDK。不使用未经核验的镜像。不把 SHA-256 仅从未可信的镜像计算后当官方校验值。

配置后可重新运行已有失败的 HAP workflow；也可在 main 推送 watchmusic/ 或对应工作流文件的改动触发，或通过 Actions 手动选择 main 运行。watch-protocol.yml 同样仅在 main 的 watchmusic/ 或自身工作流文件变更时触发。旧 dev/watch-music 的构建记录保留为历史。缺少两项参数时 preflight 明确失败，不执行 ArkTS 编译。

## 本地 Linux

官方工具包解压后设置 DEVECO_CLI_HOME 指向 command-line-tools，JDK 21 的 JAVA_HOME 和 PATH 已配置，在干净 checkout 执行 bash watchmusic/ci/build-hap.sh。此脚本拒绝覆盖本地签名配置，使用 unsigned 模板，运行 ohpm install --all 和 hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon，检查 ZIP 结构后输出 watchmusic/build/ci-hap。项目配置及命令仍需通过实际 SDK 验证，不能以脚本存在代替编译。

## 安装

未签名 HAP 不是可直接安装的 WATCH 6 测试包。需要所有者在受信任本地 DevEco Studio 环境用匹配应用包名、设备授权的调试证书和 Profile 签名后，通过 HDC 安装。不要在公开 CI 上传真实设备 Profile、私钥或签名密码。

所有者已提供 26.0.1.450 下载地址及 SHA-256；原始地址包含重复查询参数，需要从浏览器下载管理器核对完整有效链接。SHA-256 格式为 64 位十六进制，实际下载校验尚未执行。连接不支持写入 Actions Secrets，须由所有者在仓库设置中保存。链接与校验值未写入 Git。工程 compileSdkVersion=26.0.1，compatibleSdkVersion/targetSdkVersion 保持 26.0.0，实际兼容性以编译和真机为准。

## 首次云端执行记录（2026-12-16）

- 源码 d739037e，HAP run [49760650962](https://github.com/liu770172149/Watch6Bridge/actions/runs/49760650962) checkout 成功，官方 SDK 配置预检失败（exit 1）；下载、编译和上传步骤跳过。没有 ArkTS 编译错误可供定位，也没有 HAP 产物。
- 协议与生命周期 run [49760650901](https://github.com/liu770172149/Watch6Bridge/actions/runs/49760650901) 成功，TypeScript 5.8.3，37 项断言通过。
- 配置两项仓库 Secret 后重跑最新 26.0.1.450 提交对应的 HAP run，不能重跑旧版工具链提交。

## 第二次构建日志

Run 49762565805 attempt 2：下载校验成功，CLI 版本符合预期。修复 00303137 与 00308003：官方 all-in-one CLI 使用内置 Hvigor 插件，不需要参考工程的两个 file: 依赖；构建脚本仅在用户 .npmrc 不存在时创建公共 npm registry 配置。不改写现有 .npmrc，不写入凭证。


## 首次成功构建（2026-12-16）

- HAP 首次成功：源码 8abe85f，run [49763835009](https://github.com/liu770172149/Watch6Bridge/actions/runs/49763835009)，官方 Linux CLI 26.0.1.450 下载 SHA-256 校验通过；JDK 21、Node 24.14.1、ohpm 26.0.1.220、Hvigor 6.26.22；CompileArkTS 通过，BUILD SUCCESSFUL in 7 s 804 ms。Artifact [16982166491](https://github.com/liu770172149/Watch6Bridge/actions/runs/49763835009/artifacts/16982166491) 已下载复核；未签名 HAP 505926 bytes，SHA-256 e5e37fd364ce8259d0c06091c37a33af6aab683e6e5687ef786d3a56ab0e3dba，与包内摘要一致；module.json 设备 wearable、包名 io.github.liu770172149.watch6bridge、版本 0.2.0-dev、兼容/目标 API 26。ZIP 校验通过。Artifact 2026-12-23 到期。协议 run 49763835309：37 项断言通过。93 条 ArkTS 警告（异常处理、弃用 API、设备能力与 ACCESS_NOTIFICATION_POLICY 等），工具链 pnpm 安装报告 1 个 high severity vulnerability，具体依赖与影响待核查，不能视为零风险。未签名，未安装/真机播放，Audio Station 业务和 Navidrome 未接入。

旧版配置错误 00303137、00308003、00303038 已解决：初始化 .npmrc，移除失效依赖并保留 dependencies: {}。后续从实际警告及真机结果推进；不增加不必要权限，不盲目升级官方工具链依赖。

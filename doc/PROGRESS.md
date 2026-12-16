# 开发进度与交接

当前阶段为 **M0 工程初始化**。首版目标是免 Root 手机向 WATCH 6 前台应用同步配送、导航和手机任务。

| 阶段 | 状态 | 已有证据或待完成条件 |
|---|---|---|
| M0 工程初始化 | 进行中 | main、README、计划和参考代码已入库。双端最小源码已新增；Android 云端构建、手机安装启动及通知授权连接通过（用户截图）；真实通知、WATCH 6 编译与真机安装待验证 |
| M1 局域网验证 | 未开始 | 要验证热点互访、证书校验、配对、状态更新和断网恢复 |
| M2 手表界面 | 未开始 | 三类卡片在真机完成布局与表冠交互检查 |
| M3 手机伴侣 | 未开始 | 手机直接提供服务，无须电脑转发 |
| M4 真实通知 | 未开始 | 至少一种配送和一种导航应用完成真实通知测试 |
| M5 发布 | 未开始 | 记录兼容环境、安装流程、验收结果与产物 |

## 已有证据

- 2026-12-16：用户提交一加 12 / ColorOS 16 真机运行截图，显示 Android 16 / API 36、0.1.0-dev、默认移动网络、通知权限已授权、监听服务已连接，美团/饿了么/高德均可勾选。Android 首页安装启动通过；未显示通知计数，真实事件接收、字段存在性、撤权、后台与局域网均未验证。已发布 [Debug APK](https://github.com/liu770172149/Watch6Bridge/releases/tag/android-dev-5.3-492283cb)，发布任务 49738074076 第三次执行成功。证据为用户截图及 GitHub 构建/发布结果，未上传截图。

- 2026-12-16：云端构建 [49737048913](https://github.com/liu770172149/Watch6Bridge/actions/runs/49737048913) 成功，源码 `492283c`。日志确认 `BUILD SUCCESSFUL`、`:app:testDebugUnitTest`、APK v2 签名验证及 APK / 单测报告上传成功。真机未验收。配置 Releases 自动预发布；首次复用该已验证 APK，发布状态以 Actions 和 Releases 页面为准。首次发布 [49737950692](https://github.com/liu770172149/Watch6Bridge/actions/runs/49737950692) 下载及 APK SHA-256 校验通过，但创建 Release 返回 HTTP 403；GitHub API 要求开发分支含未进入默认分支的 workflow 文件时具备 Workflows 写权限。已配置专用仓库 secret `WATCH6BRIDGE_RELEASE_TOKEN` 的发布流程，等待所有者授权后重跑，不修改 main。

- 2026-12-16：Android 官方 Gradle 8.13 Wrapper 已提交（`e65f59e`），GitHub Actions 工作流已建立（`ce9ed38`）。首次及第二次云端运行失败于 `sdkmanager: command not found`，首次日志证实 Java 17、Gradle 8.13 与 Wrapper JAR 校验通过。`492283c` 修复 SDK 初始化，第三次构建 [49737048913](https://github.com/liu770172149/Watch6Bridge/actions/runs/49737048913) 已触发，记录此处时尚未取得成功产物。Android 编译、单测与真机安装仍待确认。main 未合并。

- 2026-12-16：用户确认手机为一加 12 / ColorOS 16。新增 `android/`、`watch/` M0 最小源码与 [专项验收](M0_BOOTSTRAP.md)。仅静态工程准备；未执行 Gradle、Hvigor、HDC、ADB 或真机测试。

- Git 提交 `b45e101` 创建计划，`2801a6b` 和 `0a43a4e` 分别收录 FinTune、WatchLink。此前从远端回读的 374 个参考文件与本地内容一致，文本比较允许换行差异。
- 本机已能使用 Git 和 Python。交接检查时 PATH 未找到 java 和 hdc。现有 adb 来自固件工具目录，开发时请使用 Android SDK 自带版本。
- 尚未在另一台未加密电脑上编译。未确认用户手表的实际固件、可用 SDK、网络路径或手机系统后台限制。参考作者的设备记录仅作起点。

## 下一次开发从哪里开始

1. 按[环境指南](ENVIRONMENT.md)在目标电脑做一次干净克隆，记录工具版本、手机系统和表端固件，不记录账号、地址或设备序列号。
2. 按 [手表工程指南](../watch/README.md) 和 [Android 工程指南](../android/README.md) 构建双端最小工程，完成本机调试签名、真机启动及 ColorOS 16 通知能力预研。
3. 完成 M0 后，优先验证模拟服务到手表的 HTTPS 请求及手机到手表的局域网可达性，按[测试清单](TESTING.md)记录结果，再进入卡片开发。

后续每次交接记录日期、提交、实际执行的检查、结果、剩余阻塞和下一步。未通过的检查保持未勾选。

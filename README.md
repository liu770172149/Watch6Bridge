# Watch6Bridge

在未 Root 的 Android 手机上收集用户选定的配送和导航通知，并将结构化状态和手机自建任务同步到 HUAWEI WATCH 6 的独立应用。首版要求两台设备位于可互访的局域网，手表应用在前台运行。

**项目处于 M0。** 当前仓库提供开发文档和FinTune 参考源码。自研 Android、HarmonyOS 工程与模拟服务尚未创建，暂无可安装的 Watch6Bridge APK 或 HAP。

## 换电脑后从这里开始

1. 阅读[开发进度](doc/PROGRESS.md)，确认当前任务和未验证的设备条件。
2. 按[环境搭建](doc/ENVIRONMENT.md)克隆仓库、检查文件、配置本机工具及调试签名。
3. 按[第一版计划](doc/DEVELOPMENT_PLAN_V1.md)先在 WATCH 6 启动最小应用，再验证局域网加密通信，最后完善卡片。
4. 查阅[参考源码导读](doc/REFERENCE.md)了解已有实现、许可证与适用边界。给 AI 编程助手的约定见 [AGENTS.md](AGENTS.md)。

首版还提供[架构说明](doc/ARCHITECTURE.md)、[接口草案](doc/PROTOCOL.md)和[验收清单](doc/TESTING.md)。这些文档记录设计目标，真机结果以进度记录为准。

仅同步允许的结构化字段。取餐码、验证码、完整通知正文和账号凭据不进入同步数据。手表系统级实况窗、熄屏持续刷新、外出直连及电脑发起任务留待后续验证。

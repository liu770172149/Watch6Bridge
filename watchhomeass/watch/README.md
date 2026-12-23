# 腕上智控（WATCH 6 独立鸿蒙 API 26 应用）

本目录为 `watchhomeass` 工作线（M2）的 HUAWEI WATCH 6 独立客户端工程，与 `watchmusic/` 完全隔离，不共享包名、状态或凭据。

## 工程定位

- 包名：`io.github.liu770172149.watchhomeass`
- 桌面名：`腕上智控`
- SDK：`compatibleSdkVersion 26.0.0` / `targetSdkVersion 26.0.0` / `compileSdkVersion 26.0.1`（HarmonyOS Stage Model）
- 权限最小化：仅申请 `ohos.permission.INTERNET`、`ohos.permission.GET_NETWORK_INFO`、`ohos.permission.VIBRATE`；不申请后台常驻与音频后台模式。

## 架构分层

- `entry/src/main/ets/protocol/`：纯 TypeScript / ArkTS 兼容子集的协议校验、防御解析与状态机（可直接被 `watchhomeass/tests/run_watch_protocol_tests.py` 编译测试）。
- `entry/src/main/ets/common/`：HarmonyOS 平台适配（Asset Store 凭据隔离、Preferences 非敏感偏好与未决操作持久化、无重定向 HTTPS 客户端、默认路由网络监听、轻震降级与全局控制器）。
- `entry/src/main/ets/pages/` 与 `views/`：适配 WATCH 6 圆屏的深色单列 `List` + `.onDigitalCrown` 表冠滚动界面（配对页、仪表盘、设置页）。

## 构建与签名

- 自动化编译由 `.github/workflows/watchhomeass-hap.yml` 使用官方 Linux Command Line Tools（Hvigor `6.26.22`）产出未签名 `WatchHomeAss-unsigned.hap` 与 `SHA256SUMS.txt`。
- 仓库不保存签名证书或 `build-profile.json5`；真机安装前请在本地使用自己的签名配置签名后再安装到 WATCH 6。

# 参考源码导读

FinTune 以普通文件快照收录。克隆主仓库即可读取，无须初始化子模块。建议先看参考实现，再独立设计 Watch6Bridge 的公共接口。

## FinTune · WATCH 6 应用

来源快照 `a75bd6a`，收录提交 `2801a6b`。[作者说明](../code/fintune/README.md)记录了 WATCH 6、466 × 466 圆屏和 API 26 环境。[许可证](../code/fintune/LICENSE)为 The Unlicense。

| 入口 | 值得参考 | 迁移边界 |
|---|---|---|
| [应用声明](../code/fintune/entry/src/main/module.json5) | wearable、网络权限 | 音频播放声明不适用于普通活动同步 |
| [首页](../code/fintune/entry/src/main/ets/pages/Index.ets) | 圆屏页面组织、导航和交互 | 自研卡片需另测长中文、进度和表冠 |
| [网络选择](../code/fintune/entry/src/main/ets/common/NetBinder.ets) | 网络改变与重新绑定 | 蜂窝网络通常无法访问同一局域网的手机地址，优先确认 Wi-Fi 路由 |
| [会话管理](../code/fintune/entry/src/main/ets/common/SessionService.ets) | 生命周期和释放资源 | 不沿用音乐播放保活逻辑 |
| [构建模板](../code/fintune/build-profile.json5.example) | SDK 和签名配置结构 | 使用本机签名，模板占位符不可直接构建 |

首版不使用宿主注入、UMS 私有数据、SmartEdge 或取餐码功能；仅使用已获用户授权的通知和手机手动输入。

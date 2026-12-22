# Watch6Bridge

当前工作线：HUAWEI WATCH 6 独立音乐播放器。仅支持 Jellyfin 和群晖 Audio Station（DSM 7.1.1-42962 / Audio Station 7.0.3）；Navidrome / OpenSubsonic 接入计划已取消。Android 伴侣与实时活动功能暂停，不需要手机通信。

- [音乐开发计划](doc/WATCH_MUSIC_PLAN.md)
- [音乐手表工程（watchmusic）](watchmusic/README.md)
- [腕上控制台网关设计（watchhomeass，尚未实现）](watchhomeass/watch6_control_gateway_plan.md)
- [HAP 构建预研](doc/WATCH_HAP_BUILD.md)
- [开发进度](doc/PROGRESS.md)
- [FinTune 参考源码](code/fintune/README.md)（原始快照不变）

当前维护基线为 `main`，音乐版本 `0.3.6-fix1`（versionCode 12）。原开发分支的协议测试及未签名 HAP 已通过；仓库记录真机安装启动并越过此前缓冲卡点，完整双音源、整曲播放与功耗验收仍待执行。main 独立构建结果以 [Actions](https://github.com/liu770172149/Watch6Bridge/actions) 为准。旧 Android 开发历史保留。公开仓库不接收真实服务器凭证及签名材料。

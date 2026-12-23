# Watch6Bridge 开发约定

## 接手顺序

- 从仓库根目录工作，所有路径相对仓库根目录。先看 [进度](doc/PROGRESS.md)、[首版计划](doc/DEVELOPMENT_PLAN_V1.md)和[环境](doc/ENVIRONMENT.md)，再检查 git status -sb。不要依赖之前的对话、固定盘符或个人目录。
- 若仓库根目录有 `.codegraph/`，定位或理解代码前先用 `codegraph explore "文件名或符号"` 或 codegraph_explore。未索引时直接检查源码，无须创建索引。
- 默认用中文沟通。把已实现、已验证和待验证分开记录。每次完成里程碑后更新进度、测试结果与下一步，保持计划中勾选状态一致。

## 当前工作线：WATCH 6 音乐（main / watchmusic）

- 独立手表应用只维护 Jellyfin 和 Audio Station（DSM 7.1.1-42962 / 套件 7.0.3）两个音源。Navidrome / OpenSubsonic 的登录、曲库与播放已取消，不纳入开发、测试或发布验收。Android、活动同步及其他业务继续暂停。
- 先读 [音乐开发计划](doc/WATCH_MUSIC_PLAN.md) 与 [HAP 构建预研](doc/WATCH_HAP_BUILD.md)。以下历史手机伴侣规则仅适用于暂停工作线。
- 以 main 为当前维护和 CI 基线；旧 dev/watch-music 保留历史。音乐任务只改 watchmusic/、相关文档及明确授权的手表 CI。保持 code/fintune/、android/、watchhomeass/ 不变（独立授权的对应工作线除外）。公开仓库不得提交真实账号、服务器地址、SID、Token 或签名材料。

## 活跃工作线：WATCH 6 腕上控制台（main / watchhomeass）

- 先读 `watchhomeass/WATCH_HOMEASS_V1_PLAN.md` 与 `watchhomeass/WATCH_HOMEASS_V1_DETAILED_PLAN.md`，按里程碑（M0 → M1 → M2 → M3）推进并同步勾选状态与验证记录。
- 目录隔离：仅修改 `watchhomeass/` 及 `.github/workflows/watchhomeass-*.yml`；保持 `watchmusic/`、`android/`、`code/fintune/`、`fintune/` 与未跟踪目录（如 `code/WatchLink/`）不变。
- 构建与验证方式：不在本机编译 Go 或 HarmonyOS HAP；所有编译、单测、FPK/HAP 打包与冒烟均由 GitHub Actions Linux runner 执行。推送前本机可执行 `node --check`、静态格式核对（如 Go `gofmt` 缩进/导入排序/LF/单末尾换行）与暂存区 UTF-8 校验。
- 网关与 Lucky 拓扑基线：飞牛原生网关仅配置转发端口（默认 `:8765`），直连仅放行私网/回环对端且仅挂载 `/watch/v1/*`；用户通过标准 Lucky Web 反向代理子规则（公网 HTTPS 域名 → `http://<fnOS 内网 IPv4>:<端口>`）转发，不依赖 Lucky 路径过滤或自定义请求头。
- 脱敏红线：公开仓库、日志与测试样例中绝不提交真实公网域名、真实 IPv4/IPv6、真实 `gatewayId`、Home Assistant Token、设备 Token、用户家中真实 `entity_id` 或签名证书。

## 产品边界（历史手机伴侣工作线）

手机没有 Root，使用者已安装 Shizuku、Dhizuku，但首版必须在缺少两者时正常运行。保留原版华为运动健康，不依赖 LSPosed、私有接口或修改宿主。目标是真机 WATCH 6，手表前台展示应用内卡片。不得将 FinTune 的音频后台模式用于普通数据同步。

- 自研代码按计划放入 `android/`、`watchmusic/`、`protocol/` 和 `simulator/`。未创建的目录按里程碑新增，音乐工作线可按原许可迁移参考实现至 watchmusic/，保留来源并使用独立包名；禁止直接发布原始参考快照。
- `code/fintune/` 是固定参考快照。未经明确要求不修改、不执行批量格式化、不覆盖原许可证。需要编译参考代码时使用独立副本。参考边界见[源码导读](doc/REFERENCE.md)。
- 手机先按白名单筛选，再生成允许的业务字段。拒绝原始通知、取餐码、验证码和凭据进入传输、日志、测试样例或 Git。无法安全解析时丢弃相应内容。

## 提交和验证

1. 按[测试清单](doc/TESTING.md)选择与改动相关的检查。没有设备或工具时写明未验证项，不能用模拟结果代替真机结果。
2. 本地可能开启透明加密。先逐个读取拟提交的文件，检查 UTF-8 文本与二进制格式，再按路径暂存。检查 Git 暂存对象和工作区内容是否一致，文本只允许预期的换行转换。遇到密文、私钥、签名配置或个人路径先排除并报告。
3. 检查 `git diff --cached --stat` 和 `git diff --cached --check`。仅在用户授权范围内推送。推送后从远端重新获取，核对提交 ID、可读性及文件内容。不要把本机回读等同于另一台机器构建成功。
4. **中文提交与自动触发 CI**：所有 Git commit message 统一使用中文。在用户授权的工作线内（如 `watchhomeass/`），每次完成代码或文档改动并通过提交前检查后，直接提交并推送到 `main` 以触发对应的 GitHub Actions workflow，持续跟踪至本次运行结束并向用户汇报真实结果（Run ID、结论与产物摘要）。

## 强制代码审查与质量门禁（音乐工作线）

每次实现后、合并前做独立于实现步骤的复查，不能以编译成功替代代码审查。记录审查基线 SHA、范围、文件与行号、复现条件、严重等级、修复提交和验证证据。P0=安全边界或核心功能严重破坏；P1=重要功能/稳定性问题；P2=维护性或非阻塞优化。确认缺陷与推测风险分开；P0 不允许带入发布，P1 必须明确处理或延期理由，P2 记录。逐文件覆盖新增和受影响的模块，跨音源检查权限、凭证、请求重定向、队列所有权、异步取消/代际、播放器/AVSession/HTTP/ImageSource/PixelMap/定时器生命周期、异常、低功耗及设备能力。所有日志与测试使用脱敏/合成数据，禁止放宽 TLS 或为消除警告增加非必要权限。每次修复增加能复现的回归测试（无法模拟系统行为则列真机步骤）；运行 portable protocol CI、ArkTS 完整 HAP 编译，分析新增警告及依赖审计提示。报告真实测试断言、构建 run/commit、HAP 摘要和剩余风险；无真机不称真机通过。不自动执行 npm audit fix --force 或更改官方 SDK。保持 code/fintune、android、watchhomeass 不变（独立授权的对应工作线除外）；仅在明确授权范围内提交至 main。审查记录见 doc/WATCH_CODE_REVIEW.md。

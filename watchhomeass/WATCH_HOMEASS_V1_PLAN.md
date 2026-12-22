# WATCH 6 腕上控制台 V1（飞牛 fnOS 原生网关 / 公网 HTTPS）

> 日期：2026-12-22。状态：M0 已通过 GitHub Actions；M1 已通过 GitHub Actions 原生 FPK 构建及 Linux 模拟生命周期，实机待验收；M2–M3 未实现。本文件为 V1 唯一执行基线。原 [网关总体构想](watch6_control_gateway_plan.md) 仅作历史参考。不得把原文的双路由、局域网 HTTP、群晖及 Docker 控制重新带入 V1。

## 1. 范围与首版交付

- 手表：HUAWEI WATCH 6，HarmonyOS API 26 / ArkTS，独立应用，不依赖手机伴侣 APP。手表 Wi-Fi 上网或开通 eSIM 后直接访问同一个公网 HTTPS 域名；尚未开通 eSIM 时先完成 Wi-Fi 真机验收。
- 服务端：飞牛 fnOS 上的原生第三方应用，建议 **Go + SQLite + YAML**，由官方 fnpack 生成 FPK；不要求 Docker，不修改 fnOS 系统组件。目标 fnOS 版本及 CPU 架构由实际设备确定后锁定，不预设 x86/ARM 均已兼容。
- 配置驱动：网关维护显示分组、顺序、标题、有限图标类型、风险以及动作白名单。部署后增删受支持的 HA 实体、场景、监测项或 WOL 目标只需调整网关配置，无需重签 HAP；新增交互类型或协议破坏性变更仍需升级客户端。
- 首版功能：

| 功能 | 内容 | 交互 |
|---|---|---|
| HA 状态 | 灯、开关、传感器、温湿度等已列入白名单的实体 | 只读 |
| HA 明确控制 | 灯/开关开启、关闭；非危险场景触发 | 单击或长按确认 |
| fnOS 状态 | CPU、内存、选定存储卷使用量和网关运行状态；不提供文件列表 | 只读 |
| WOL | 配置中固定的目标主机唤醒；可选只读在线状态 | 长按 800ms |

V1 不开发：局域网直连、私网 HTTP、LAN/WAN 自动回退/借网、Docker 查询/启动/停止/重启/容器操作、任意 Shell/脚本、NAS 重启/关机、门锁/安防/其他高影响控制、自动化常驻推送、手机通讯、公开任意 HA 服务；高风险动作类型仅保留协议扩展位并默认拒绝，不显示可执行入口。禁止直接调用或挂载 Docker Socket，不申请 Docker 用户组权限。

首版目标：网关 `0.1.0-1`（开发调试 FPK，符合 fnpack 数字修订号要求）、手表 `0.1.0-dev`（versionCode 1，独立包名建议 `io.github.liu770172149.watchhomeass`）；真机通过后才标记首版完成。

## 2. 架构与部署

```mermaid
flowchart LR
  W["WATCH 6 · Wi-Fi / eSIM"] -->|"唯一 HTTPS 域名"| R["反向代理：TLS 与限流"]
  R -->|"内网 HTTP（可选 TLS）/ 仅 Lucky IP"| G["fnOS 原生 watch-gateway"]
  G -->|"固定私网 HTTP 或 HTTPS"| HA["HA REST：专用低权限账户"]
  G --> N["fnOS 只读指标 / 固定 WOL"]
  G --> DB["SQLite：设备授权 / 操作状态 / 审计"]
  A["fnOS 管理员 · 原生 UI"] --> G
```

- 手表配置只有 `serverUrl`，例如 `https://watch-gateway.example.com`（占位）；不允许输入 HTTP、URL 凭证、任意 API 路径或跟随重定向。不关闭证书链、期限和主机名校验，也不在失败时降级。
- 建议使用独立子域名及可信 CA 证书，复用现有公网反向代理设施；外网只发布 `/watch/v1/` 明确列出的接口和方法，不发布 fnOS 管理页面、HA 管理 API、数据库或原生监听端口。原始服务 loopback 仅用于同机/本地开发；已确认 Lucky 与飞牛在同一局域网不同主机，生产网关绑定飞牛具体内网 IP，按 2026-12-22 用户最新决定使用内网 HTTP（可选启用后端 TLS 并校验证书），防火墙及网关仅允许 Lucky 精确私网 IP；HTTP 回源必须由 Lucky 可信转发 X-Forwarded-Proto=https 及 X-Forwarded-For，不把明文端口暴露至公网。
- fnOS 管理操作（生成配对码、撤销设备、更新配置）由飞牛管理员 UI 操作，经 fnOS 登录态和管理员校验的统一网关/Unix Socket；本机 CLI 仅诊断。手表入口使用自己的设备凭证，不依赖 fnOS 网页 Session，也不信任公网请求中的 fnOS 身份 Header。
- 网关到 HA 的地址由管理员配置，固定目标，不允许手表指定或透传 URL。依用户要求，HA 内网使用 HTTP，限制为明确 RFC1918/ULA 私网 IP 或 loopback；HTTPS 仍可选，公开地址必须 HTTPS。HA Token 在网关服务端安全保存，但 HTTP 内网传输未加密。WOL 仅由网关向固定 MAC 和网段发包，不是手表局域网通信。

## 3. fnOS 原生 FPK 实现

以飞牛官方开发平台原生应用模式为准。Go 单二进制可减少运行时依赖；SQLite 选择与目标平台兼容的实现并锁定依赖。不能在未实测前承诺固定内存或 FPK 大小。

| 组件 | 设计 |
|---|---|
| manifest | 唯一 appname（建议 Watch6Gateway），thirdparty，声明实际平台、最低已验证 OS、服务端口及冲突检查；包名升级时保持不变 |
| cmd/main | start/stop/status 幂等；启动须健康检查就绪；stop 优雅释放监听与数据库，status 不误判旧 PID；记录脱敏失败原因 |
| config/privilege | 以 package 用户运行，不以 root 提供公网服务；最小权限，不加入 Docker 或其他非必需系统组 |
| 配置与持久数据 | 使用 TRIM_PKGETC、TRIM_PKGVAR、TRIM_APPDEST、TRIM_PKGTMP 等官方环境变量；不写固定卷路径 |
| 安装/升级/卸载 | 配置及数据库迁移有版本和事务；升级保留配对与幂等记录；非法配置拒绝且保留上次可用配置；默认保留用户数据，删除需明确选择 |
| 监测来源 | 只读 Linux 系统信息或已确认可用的官方 fnOS API；不查任意文件路径，不依赖未公开系统接口；不可读项显示 unavailable |
| 管理 | V1 提供配置示例、管理员本地 CLI；GUI 非首版硬性要求；HA Token/网关密钥文件仅包用户可读（如 0600），禁止进入向导回显、日志、Git |

打包：使用官方 fnpack，制作匹配实机架构的 FPK。签名按实际 fnOS 工具链及证书流程执行；未签名调试包不得宣传为正式可安装发布包。最终在用户已有 fnOS 自定义应用环境完成安装与升级验收。无需对外上架。

## 4. 声明式配置

配置示意（虚构数据，不是实际部署凭据）：

```yaml
schema_version: 1
server:
  listen: "127.0.0.1:8765"
  pair_code_ttl_sec: 120
  idempotency_ttl_sec: 86400
  stale_after_sec: 30
ha:
  base_url: "https://ha.example.invalid"
  token_file: "ha-token"
groups:
  - id: home
    title: 常用家居
    items:
      - id: study_light
        type: ha_switch
        entity_id: light.study
        risk: low
        title: 书房灯
        icon: light
      - id: sleep_scene
        type: ha_scene
        entity_id: scene.good_night
        risk: medium
        title: 睡眠模式
      - id: temperature
        type: ha_state
        entity_id: sensor.room_temperature
        risk: readonly
        title: 室温
  - id: nas
    title: 飞牛与主机
    items:
      - id: nas_cpu
        type: metric_readonly
        provider: cpu_percent
        risk: readonly
        title: CPU
      - id: wol_pc
        type: wol
        mac: "AA:BB:CC:DD:EE:FF"
        broadcast: "192.0.2.255"
        risk: medium
        title: 唤醒电脑
```

配置必须校验类型、重复 ID、枚举、数量、长度、HA 实体/服务白名单及 WOL 合法固定目标；未知类型、高风险、任意命令及未授权实体默认拒绝。配置变更递增 revision。服务端根据已验证配置判定动作与风险，客户端提交的 risk、实体 ID、MAC、脚本、URL 均不作为授权依据。场景由管理员确认其全部效果都属于许可范围，否则 V1 不纳入。

## 5. 设备协议与状态机

API 使用固定 `/watch/v1` 前缀、JSON、UTF-8，响应包含 schemaVersion、gatewayId（稳定安装实例 ID）及 serverTime；解析未知可选字段时容错，未知动作类型则隐藏/禁用。限制请求和响应体大小、并发与字段长度。

| 方法与路径 | 用途 / 认证 |
|---|---|
| GET /watch/v1/health | 最小连通信息、协议版本；匿名但限流，不泄露主机详情 |
| POST /watch/v1/pair | 一次性六位码 + 客户端随机设备标识；TLS + 严格限流 |
| DELETE /watch/v1/pair | 吊销当前设备；Bearer 认证，失败时保留撤销待确认状态或提示管理员撤销 |
| GET /watch/v1/dashboard | Bearer；仅返回该设备白名单项、revision、updatedAt、单项状态时间及 available |
| POST /watch/v1/actions/{action_id} | Bearer；X-Request-Id，严格匹配 revision 与期望状态；服务端白名单授权 |
| GET /watch/v1/operations/{request_id} | Bearer；只允许查询自己的操作状态，超时后的唯一恢复路径 |

配对由管理员本机生成，码 120s、单次原子消费；最多 5 次失败后锁定，且全局/来源/有效码维度均限流，不能通过变更 deviceId 绕过。HTTPS 下返回随机高熵设备 Token（至少 256bit），数据库只存其哈希与设备授权、有效期、吊销状态；支持管理员查看、撤销和重新配对，旧 Token 失效。手表 Asset Store 存 Token 与 gatewayId/地址，切换域名或实例时不复用旧凭证。无需保存 NAS 或 HA 密码。V1 高风险操作不开放，因此先使用 TLS + 强 Token + 白名单 + 幂等；不引入半成品 HMAC 或签名密钥交换，未来增加高危动作时重新设计签名/挑战与防重放。

开启/关闭请求示例：

```json
{"revision":7,"expectedState":"off","desiredState":"on"}
```

禁止盲目 toggle，状态冲突返回 409 并刷新，不自动重试动作。HA 按官方 REST 读取 /api/states/{entity_id}、调用固定 turn_on/turn_off/scene.turn_on；服务受理后查询实际状态，不能仅因 HTTP 200 断言设备物理完成。

动作状态为 pending / succeeded / failed / unknown（结果无法确认）。执行前用 SQLite 事务写入设备 ID + UUID 请求 ID + 动作与规范化请求体指纹，原请求及重复包只能返回已有状态；相同 ID 不同参数返回 409。保留至少 24h（客户端重试窗口更短）；进程重启后未决操作标 unknown，禁止再次自动下发。对无法确认的外部副作用不得声称 exactly-once；仅在用户刷新确认后重新操作；同目标有未决操作时拒绝新动作。WOL/场景仅在确认请求实际发出/上游受理后报告“请求已发送”，不把发送成功当作主机已开机/场景已生效。

HTTP 错误：401 设备令牌无效/撤销（真实网关认证失败才清本地）；403 越权；409 状态/配置/幂等冲突；429 限流；502/504 上游失败，操作状态若不明确返回 unknown。HA 上游 401 不等于设备 Token 无效。

## 6. 手表端交互和低功耗

- 独立包名、独立 Asset Store 别名、独立 build 配置；复用 watchmusic 网络取消、异步代际、密钥存储、圆屏组件的思路，不引入音乐播放器、AVSession 或音频后台任务，不修改 watchmusic。
- 页面：PairPage（HTTPS 地址/六位码）→ DashboardPage（分组 ArcList、状态更新时间、网络状态、手动刷新）。设置页提供服务器地址、退出/解绑。
- 只读卡片不执行控制；low 单击确认状态后目标开/关；medium 长按 800ms，滑出、松手、失焦或退后台立即取消未完成手势。表冠仅滚动，禁止触发设备；高风险入口 V1 不显示。
- 进入或重新显示页面刷新一次；用户操作后按需更新对应卡片，不开 WebSocket、不持续轮询，不声明 KEEP_BACKGROUND_RUNNING。前台到达 30s 陈旧阈值后显示旧数据、禁止直接动作，点击先刷新并要求重新确认。
- 网络由 HarmonyOS 系统选择，手表只有一个公网域名。连接失败显示“网络不可用”，读请求可有限重试（最多一次）。POST 超时不自动发第二个动作，使用相同请求 ID 查状态。退后台取消 HTTP/定时器、清除旧页面回调（保存未决请求 ID，避免冷启动丢失操作身份）；已发动作不能假装取消，重返前台查原请求。
- 初始超时建议：单个 HA 查询 1.5s、并发有界、面板总上限 3s；WATCH 请求 5s，动作可快速返回 pending 并有限查询。指标需以实际 Wi-Fi/eSIM P50/P95 测量修订；不承诺 2 秒蜂窝切换。
- 可选轻震/结果反馈，使用 SensorServiceKit，按需声明 VIBRATE 并检查设备支持；不连续震动，不用秒级计时刷新 UI。

## 7. 工程结构与独立 CI

```text
watchhomeass/
  WATCH_HOMEASS_V1_PLAN.md
  gateway/                    # Go 服务、协议、HA/sysinfo/WOL providers、SQLite
    cmd/watch-gateway/
    internal/
    config.yaml.example
  fnos/                       # 原生 FPK manifest、cmd、config、wizard、图标
  watch/                      # API 26 独立 ArkTS 工程
  tests/                      # 合成数据和 HTTP mock、协议/生命周期回归
.github/workflows/watchhomeass-gateway.yml
.github/workflows/watchhomeass-hap.yml
```

- gateway CI：Go 测试（含并发/重启/安全负例）、静态检查、目标架构编译、fnOS 包结构校验、fnpack 构建及产物校验；签名与安装单独记录。
- 手表 CI：便携协议/状态机回归、官方 API 26 HAP 编译，复用现有已验证工具链，不复用音乐包名和产物路径。
- 仅触发 main 中 watchhomeass/ 或相应 workflow 变更；不触发或改动 watchmusic 的已有 CI；不修改 Android、FinTune、其他工作线。源码与配置样例公开，真实域名/HA Token/设备 Token/数据库/签名材料不入库。

## 8. 分阶段实现和一次验收

| 阶段 | 实施 | 退出条件 |
|---|---|---|
| M0 协议与网关底座 | Go 服务、SQLite、YAML 校验、配对/撤销/操作记录、代理规范和 mock 测试 | 过期码、码重放、越权、错误 Token、并发重复请求、请求指纹冲突和重启后 unknown 全部回归通过；所有公网 HTTP/重定向被拒绝 |
| M1 fnOS 和 HA | 原生 FPK 生命周期、HA 灯/开关/场景、传感器、fnOS 只读监测、固定 WOL | 模拟 HA 断开时其他卡片可用；操作结果核对；非 root 启动，停止/重启/覆盖升级保留配置；无 Docker 权限 |
| M2 手表主流程 | 安全配对、资产库、圆屏与表冠、低/中风险动作、弱网状态机、独立 HAP | 协议回归与官方 HAP 编译；WATCH 6 真机完成 HTTPS 配对、重启免登录、陈旧态、长按取消、超时查询原操作；签名安装由用户现有流程完成 |
| M3 一次实机验收 | fnOS 安装及升级，真实 HA，公网 Wi-Fi 与 eSIM（可用时） | 按下方清单全部适用项通过，归档 FPK/HAP/摘要/基线 SHA；eSIM 未开通则标未验收，不以模拟代替 |

实机验收清单：
- [ ] fnOS 原生 FPK 安装、启动、停止、重启、覆盖升级，权限与持久化文件检查；无 Docker 调用。
- [ ] 公网 HTTPS URL 有效证书访问；失效证书、HTTP、跨域重定向均失败；公网不能访问管理/原始端口。
- [ ] WATCH 6 首次配对、无效及过期短码、退出/管理员撤销、重启重连；不同网关地址不串凭据。
- [ ] HA 真实灯打开/关闭；场景、温湿度及 NAS 指标显示；HA 断网仅相关项 unavailable；无权限或未知操作拒绝。
- [ ] WOL 固定目标且长按确认；在线状态若有则单独判断，未确认不报成功。
- [ ] 同一个操作的并发重发、响应丢失、网关重启、配置 revision 冲突均不产生盲目重复执行。
- [ ] 表冠不触发任何动作、滑出/松手/熄屏取消未确认手势；前后台切换无遗留请求或定时器。
- [ ] 手表在家用 Wi-Fi 和其他网络通过同一 HTTPS 域名使用；eSIM 开通后关闭 Wi-Fi 单独验收。记录请求延迟、失败率、重试数及空闲功耗，不用假定网络切换结果。
- [ ] 真实日志、产物、公开仓库无泄漏凭证；完整代码审查 P0/P1、测试与签名/设备记录齐备。

## 9. 官方参考与尚未确认

- [飞牛官方开发者开放平台](https://github.com/FNOSP) · [fnOS 开发参考（官方仓库，2026-12-06 快照）](https://github.com/FNOSP/fnos-developer-skill) · [官方 FPK 构建与签名文档](https://developer.fnnas.com/docs/cli/fnpack/)；具体版本、签名及架构以开发时的 fnpack/实机为准。
- [Home Assistant REST API](https://developers.home-assistant.io/docs/api/rest/)：读取状态与调用实际动作；使用专用非管理员账号并验证可用权限。
- [华为发送网络请求](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/remote-communication-netsend-arkts/) · [Asset Store](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/asset-store-kit-overview/) · [表冠事件](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/ts-universal-events-crown/)。
- 未核实用户具体 fnOS 版本、架构、HA 版本、反代拓扑、eSIM 是否开通，以上均为实施前记录项；不要求向仓库提交真实地址或凭证。

**M0/M1 已完成自动化验证，下一阶段 M2。** 参见[细化实施记录](WATCH_HOMEASS_V1_DETAILED_PLAN.md#7-m0-实施记录2026-12-22)。已构建 M0 Linux 网关二进制，M1 [无签名 x86 FPK](https://github.com/liu770172149/Watch6Bridge/actions/runs/51002393548/artifacts/17522173974) 已构建并校验，见[细化实施记录](WATCH_HOMEASS_V1_DETAILED_PLAN.md#8-m1-实施记录2026-12-22)，HAP 尚未构建，未部署或控制任何真实设备。

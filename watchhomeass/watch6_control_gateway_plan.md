# WATCH 6 腕上极简控制台（NAS 轻量网关方案）详细设计计划

> 历史总体构想：2026-12-22 V1 范围已收敛为飞牛 fnOS 原生 FPK、唯一公网 HTTPS、无 Docker 控制。执行以 [V1 计划](WATCH_HOMEASS_V1_PLAN.md) 为准；本文件不作为当前开发需求。

本方案面向 **HUAWEI WATCH 6（HarmonyOS API 26 / ArkTS）**，通过在 NAS 上部署一个轻量自建网关（`watch-gateway`），统一聚合 **Home Assistant（HA）** 与 **局域网/本机服务器控制能力**，以声明式接口（Server-Driven UI）驱动手表端极简面板。

## 1. 设计目标与工程复用

- **零手机依赖**：手表通过局域网 Wi-Fi 或外网 eSIM/Wi-Fi 直连 NAS 网关，不依赖 Android/iOS 伴侣 App。
- **配置驱动、免重复发版**：面板分组、按钮顺序、风险等级与动作映射全部由 NAS 网关的 `config.yaml` 控制；后续增删灯光、场景、WOL 目标或服务器脚本时，手表端无需重新编译和签名安装 HAP。
- **最小权限与防误触优先**：手表端仅持有设备级受限 Token，不能传递任意 Shell 命令或任意 HA 实体；圆屏交互按风险分四档，防止袖口、湿手或表冠误触。
- **直接复用 `Watch6Bridge` 已验证底座**：
  - `NetBinder`：网络选网与链路管理。
  - `SecureLoginStore`：基于 `@kit.AssetStoreKit` 存储设备 Bearer Token 与签名密钥，不落明文。
  - 私网 IPv4 白名单与禁重定向策略：保障局域网 HTTP 调试/回退安全。
  - 现有 CI 与可移植协议测试思路（`run_protocol_tests.py` + `hvigor` 构建流水线）。

## 2. 总体架构与部署拓扑

```mermaid
flowchart LR
    W["HUAWEI WATCH 6 (ArkTS / API 26)"]
    LAN["局域网直连 (私网 IPv4 / 1200ms 超时)"]
    WAN["公网反代 HTTPS (Caddy / Nginx / Tunnel)"]
    GW["NAS 轻量网关 watch-gateway (Go 或 FastAPI)"]
    HA["Home Assistant REST API"]
    SRV["本机 / 局域网服务器 (系统指标 / WOL / 白名单脚本 / Docker)"]
    STORE["本地状态存储 (SQLite: 设备Token / 幂等缓存 / 审计日志)"]

    W -->|"优先"| LAN --> GW
    W -->|"回退"| WAN --> GW
    GW --> HA
    GW --> SRV
    GW --> STORE
```

### 2.1 技术选型建议

| 模块 | 推荐方案 | 说明 |
| :--- | :--- | :--- |
| **NAS 网关运行时** | **Go（单静态二进制）** 或 **Python FastAPI + Uvicorn** | Go 镜像仅 ~15MB、内存占用 < 20MB、并发拉取 HA 与系统指标极快；Python 写自定义脚本更直观。两者均用单容器部署。 |
| **持久化存储** | SQLite（单文件挂载卷） | 存设备配对记录（Token 哈希）、高危操作审计日志、10 秒幂等去重表，无需额外数据库容器。 |
| **部署方式** | 群晖 Container Manager / Docker Compose | 若需要发 **WOL（Wake-on-LAN）魔术包**，容器需使用 `network_mode: host` 以便发送二层局域网广播。 |
| **通信模式** | 短连接 HTTP REST（非 WebSocket） | 手表单次交互通常在 5–10 秒内结束；前台 `onPageShow` 拉快照、退后台取消在途请求，功耗最低且无断线重连负担。 |

### 2.2 Docker Compose 参考配置

```yaml
services:
  watch-gateway:
    image: watch-gateway:latest
    container_name: watch-gateway
    network_mode: host
    restart: unless-stopped
    environment:
      - TZ=Asia/Shanghai
      - LISTEN_ADDR=0.0.0.0:8765
      - HA_BASE_URL=http://127.0.0.1:8123
      - HA_TOKEN=${HA_LONG_LIVED_TOKEN}
    volumes:
      - ./config.yaml:/app/config.yaml:ro
      - ./data:/app/data
      # 如需控制 Docker 容器，按需只读或受限代理挂载，不建议直接暴露完整 root 权限
```

## 3. 声明式面板配置（`config.yaml`）

网关启动时加载 `config.yaml` 并校验白名单。手表只能看到并触发这里显式声明的 `id`。

```yaml
server:
  pair_code_ttl_sec: 120
  idempotency_ttl_sec: 10
  stale_after_sec: 30

groups:
  - id: home
    title: 常用家居
    items:
      - id: study_light
        title: 书房灯
        type: ha_toggle
        entity_id: light.study_ceiling
        risk: low
        icon: light

      - id: sleep_scene
        title: 睡眠模式
        type: ha_service
        domain: scene
        service: turn_on
        service_data:
          entity_id: scene.good_night
        risk: medium
        icon: moon

  - id: server
    title: NAS 与主机
    items:
      - id: nas_status
        title: NAS 状态
        type: metric_readonly
        provider: local_sysinfo
        risk: readonly
        icon: cpu

      - id: wol_workstation
        title: 唤醒主力机
        type: wol
        mac: "AA:BB:CC:DD:EE:FF"
        broadcast: "192.168.1.255"
        ping_host: "192.168.1.50"
        risk: medium
        icon: power

      - id: restart_jellyfin
        title: 重启 Jellyfin
        type: webhook_or_script
        command_key: restart_jellyfin
        risk: high
        confirm_text: "将中断当前媒体播放，确认重启？"
        icon: refresh
```

## 4. 通信协议规范（`watch-gateway` v1）

### 4.1 通用请求头与安全规则

| Header | 适用接口 | 说明 |
| :--- | :--- | :--- |
| `Authorization` | 除 `health`、`pair` 外全部接口 | `Bearer <device_token>` |
| `X-Request-Id` | 所有 `POST` 动作接口 | 客户端生成的 UUID v4，网关按 `(device_id, request_id)` 缓存 10 秒，重复请求直接返回上次结果。 |
| `X-Timestamp` | `high` 级动作必填（建议全量携带） | 秒级 Unix 时间戳，网关拒绝与服务器时间偏差超过 ±30 秒的请求。 |
| `X-Signature` | `high` 级动作必填 | `hex(HMAC-SHA256(signing_secret, method + "\n" + path + "\n" + timestamp + "\n" + request_id))`。 |

### 4.2 核心接口定义

#### 1) 健康检查：`GET /watch/v1/health`
用于手表端探测 `lanUrl` / `wanUrl` 连通性与时钟同步状态。
```json
{ "ok": true, "serverTime": 1766380000, "version": "1.0.0" }
```

#### 2) 一次性短码配对：`POST /watch/v1/pair`
管理员在 NAS CLI 或内网临时页执行生成 6 位配对码（有效期 120 秒，单次有效，错 5 次锁定 10 分钟）。手表输入 6 位数字换取凭证：

- **Request**:
```json
{ "code": "482913", "deviceName": "HUAWEI WATCH 6", "deviceId": "watch6-uuid" }
```
- **Response (`200 OK`)**:
```json
{
  "deviceToken": "wg_live_xxx...",
  "signingSecret": "sec_xxx...",
  "staleAfterSec": 30
}
```
手表拿到后立即写入系统 **Asset Store**，内存中仅保留运行时引用。

#### 3) 解绑设备：`DELETE /watch/v1/pair`
吊销当前 `deviceToken`，手表本地同步清空 Asset Store 凭证并退回配对页。

#### 4) 拉取面板快照：`GET /watch/v1/dashboard`
网关并发拉取配置的 HA 白名单实体（按实体并发调用或使用 HA `/api/template` 一次汇总，避免拉全量 `/api/states`）与本地服务器指标，单后端超时上限设为 `1500ms`，某项失败不影响其他卡片返回。

- **Response (`200 OK`)**:
```json
{
  "updatedAt": 1766380012,
  "staleAfterSec": 30,
  "groups": [
    {
      "id": "home",
      "title": "常用家居",
      "items": [
        {
          "id": "study_light",
          "title": "书房灯",
          "subtitle": "已开启",
          "state": "on",
          "risk": "low",
          "icon": "light",
          "available": true
        },
        {
          "id": "sleep_scene",
          "title": "睡眠模式",
          "subtitle": "场景触发",
          "state": "idle",
          "risk": "medium",
          "icon": "moon",
          "available": true
        }
      ]
    },
    {
      "id": "server",
      "title": "NAS 与主机",
      "items": [
        {
          "id": "nas_status",
          "title": "NAS 状态",
          "subtitle": "CPU 18% · 41°C",
          "state": "ok",
          "risk": "readonly",
          "icon": "cpu",
          "available": true
        },
        {
          "id": "wol_workstation",
          "title": "唤醒主力机",
          "subtitle": "离线",
          "state": "offline",
          "risk": "medium",
          "icon": "power",
          "available": true
        },
        {
          "id": "restart_jellyfin",
          "title": "重启 Jellyfin",
          "subtitle": "运行中",
          "state": "running",
          "risk": "high",
          "confirmText": "将中断当前媒体播放，确认重启？",
          "icon": "refresh",
          "available": true
        }
      ]
    }
  ]
}
```

#### 5) 执行控制动作：`POST /watch/v1/actions/{action_id}`
- **Request**:
```json
{ "expectedState": "on" }
```
说明：对于 `toggle` 类开关，可选带入 `expectedState`；若网关查询当前实际状态已与 `expectedState` 不符，可返回 `409 Conflict` 并附带最新卡片状态，避免盲切。
- **Response (`200 OK`)**:
```json
{
  "ok": true,
  "message": "书房灯已关闭",
  "item": {
    "id": "study_light",
    "title": "书房灯",
    "subtitle": "已关闭",
    "state": "off",
    "risk": "low",
    "icon": "light",
    "available": true
  }
}
```

### 4.3 错误码规范

| HTTP 状态码 | 业务码 `code` | 手表端处理策略 |
| :--- | :--- | :--- |
| `401` | `UNAUTHORIZED` | Token 失效或已吊销，清空本地凭证并跳转配对页 |
| `403` | `INVALID_SIGNATURE` | 签名或时间戳超差，提示检查手表时间或重新配对 |
| `409` | `STATE_CONFLICT` | 用返回的最新 `item` 刷新卡片，提示“状态已变化，请确认” |
| `429` | `RATE_LIMITED` | 触发限流，提示稍后再试 |
| `502` / `504` | `UPSTREAM_TIMEOUT` | 上游 HA 或目标主机无响应，保持其他卡片可用并双震提示 |

## 5. 安全与鉴权细节

1. **凭证隔离**：
   - HA 的 Long-Lived Access Token 仅存于 NAS 网关环境变量中，**永远不离开内网，不下发到手表**。
   - 网关数据库仅保存 `deviceToken` 的 `SHA-256` 哈希；手表端 `deviceToken` 与 `signingSecret` 存入 `@kit.AssetStoreKit`。
2. **公网暴露与双路由校验**：
   - `lanUrl`：严格沿用 `Watch6Bridge` 策略，只允许标准点分十进制私网 IPv4（`10/8`、`172.16/12`、`192.168/16`），禁用 HTTP 重定向，防止局域网劫持。
   - `wanUrl`：强制 `https://`，仅通过反向代理（Caddy / Nginx / Cloudflare Tunnel）暴露 `/watch/v1/*` 路径；**不要把配对码生成入口暴露到公网**（配对码只通过 NAS SSH CLI 或纯内网管理页生成）。
3. **命令执行安全**：
   - `webhook_or_script` 类型的动作在网关代码里映射到固定的参数数组（如 `exec.Command("docker", "restart", "jellyfin")`），严禁拼接字符串或调用 `sh -c`。
4. **审计日志**：
   - 每次 `POST /watch/v1/actions/*` 写入 SQLite 审计表：`timestamp`、`device_id`、`client_ip`、`route(lan/wan)`、`action_id`、`result`、`latency_ms`。

## 6. 手表端（HarmonyOS API 26）模块与防误触交互设计

### 6.1 模块划分（`watch-control`）

| 模块 | 职责 |
| :--- | :--- |
| `common/DualRouteClient.ets` | 管理 `lanUrl` / `wanUrl`；优先探测/请求 LAN（1200ms 超时），失败自动回退 WAN 并记录最近可用路由（缓存 60 秒以减少下次延迟）；`onPageHide` 时统一取消在途 HTTP 请求。 |
| `common/GatewayAuthStore.ets` | 复用 `SecureLoginStore`，读写 `deviceToken`、`signingSecret` 与路由配置，并提供 HMAC-SHA256 签名工具。 |
| `common/DashboardModel.ets` | 维护分组快照、`updatedAt`、陈旧态计算（`now - updatedAt > staleAfterSec`）、单卡执行锁（防连点）。 |
| `common/HapticFeedback.ets` | 封装 `@kit.SensorServiceKit` 震动反馈：轻触（进入长按）、确认（动作触发）、成功（单短震）、失败（双短震）。 |
| `pages/DashboardPage.ets` | 主控板页面：顶部精简状态条（`LAN/WAN` 圆点 + 更新时间）+ `ArcList` 卡片列表。 |
| `pages/HighRiskConfirmPage.ets` | `high` 级独立全屏红底确认页：滑块或旋转表冠确认 + 5 秒无操作自动返回。 |
| `pages/PairPage.ets` | 6 位数字键盘配对页 + 服务器 `lanUrl` / `wanUrl` 配置入口。 |
| `views/HoldActionCard.ets` | `medium` 级长按填充确认卡片组件。 |

### 6.2 四档防误触交互规范

| 风险等级 | 交互门槛 | 视觉反馈 | 触觉与状态反馈 |
| :--- | :--- | :--- | :--- |
| **`readonly`** | 点击仅刷新当前快照 | 中性深灰卡片，大字显示指标 | 无操作震动 |
| **`low`** | 单击触发 | 点击后立刻进入 `loading` 转圈并禁用按钮，防止重复点击 | 触发轻震；成功单短震 + 更新卡片色态；失败双短震 + 1.5s 顶部红条提示 |
| **`medium`** | **按住 800ms 填充触发**（`HoldActionCard`） | 按下时卡片底层出现自左向右（或环形边框）的平滑填充进度条；未满 800ms 松手或手指滑出卡片区域立即回弹取消 | 按下 150ms 后给一次轻微提示震动；填满 800ms 瞬间给明确确认震动并发送请求 |
| **`high`** | **点击进入独立全屏红底确认页 + 滑块滑到底（或表冠顺时针转满一圈）** | 居中显示动作名与 `confirmText`，底部放 5 秒倒计时条，超时自动取消返回 | 旋转/滑动到位时强震动触发，成功后自动返回主列表 |

### 6.3 圆屏防误触附加保护

- **表冠职责隔离**：在 `DashboardPage` 中，旋转表冠**仅绑定 `ArcList` 上下滚动**，不触发任何开关；只有在 `HighRiskConfirmPage` 获得焦点时，`onDigitalCrown` 才累积旋转角度用于确认解锁。
- **陈旧状态锁定**：当快照距上次刷新超过 `staleAfterSec`（默认 30 秒）时，卡片状态文字置灰并显示“刷新中”，此时禁止 `low` 级 `toggle` 直接下发，先完成一次快照刷新再允许点击，防止看着旧状态误操作。
- **无打断结果提示**：所有操作结果均通过顶部/底部自动消失的轻量 Toast（1.5 秒）与震动反馈传达，不弹阻塞式“确定”弹窗。

## 7. 分阶段实施与验收计划

| 阶段 | 核心目标 | 交付物 | 验收标准 |
| :--- | :--- | :--- | :--- |
| **M0：网关骨架与协议测试** | 搭起 `watch-gateway` 最小服务与可移植协议测试套件 | `gateway/` 源码、`config.yaml.example`、`Dockerfile`、`tests/run_gateway_tests.py` | 本地跑通 `health`、6 位码 `pair`、Token 鉴权、HMAC 签名校验、10 秒幂等去重与 `409` 冲突返回。 |
| **M1：HA 与服务器适配器** | 接入真实 HA REST API、NAS 系统指标与 WOL/白名单脚本 | `providers/ha`、`providers/sysinfo`、`providers/wol`、`providers/script` | `GET /dashboard` 在局域网 300ms 内返回；上游 HA 断开时服务器卡片仍正常返回；审计日志落库。 |
| **M2：手表端核心与防误触 UI** | 完成 WATCH 6 客户端主流程与四档交互组件 | `PairPage`、`DashboardPage`、`HoldActionCard`、`HighRiskConfirmPage`、`DualRouteClient` | 真机完成 6 位码配对、Asset Store 持久化重启免登录、`low` 单击 / `medium` 长按取消与触发 / `high` 滑块或表冠确认。 |
| **M3：双路由与弱网真机验收** | 完善 `LAN → WAN` 自动回退、陈旧态保护与功耗检查 | 完整签名 HAP、部署说明文档 | 断开 Wi-Fi 切 eSIM 后 2 秒内自动回退 `wanUrl`；退后台无残留轮询或挂起连接；弱网超时重试不重复触发开关。 |

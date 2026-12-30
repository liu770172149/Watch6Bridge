# WATCH 6 腕上控制台 V1 细化实施计划

> 日期：2026-12-23。状态：M0 已通过 GitHub Actions；M1（`0.1.0-4`）已通过 GitHub Actions 构建并在真实 fnOS + Lucky（公网 IPv6 HTTPS 反向代理）+ Home Assistant 环境下验证网关连通、路径隔离与实体中文下拉选择；M2（手表端 API 26 独立应用「腕上智控」`0.1.0-dev`）已通过 GitHub Actions 便携协议测试与官方 CLI 未签名 HAP 构建；本次 P1 修复版本为 M1 0.1.0-5 / M2 0.1.1-dev，CI 结果见末尾记录；待本地签名安装至 WATCH 6 开展 M3 真机验收。配套基线见 [WATCH_HOMEASS_V1_PLAN.md](WATCH_HOMEASS_V1_PLAN.md)。本地仅编辑、格式化和依赖锁定，不编译/执行测试。


> **2026-12-22 最新网络修订（优先于历史 TLS 规定）**：用户明确选择 Lucky → fnOS 与 fnOS → HA 均使用内网 HTTP；WATCH 6 → Lucky 仍强制公网 HTTPS。监听与 HA HTTP 地址限明确私网 IP，直接连接来源限 Lucky 精确 IP，HTTP 回源要求单一可信 X-Forwarded-Proto=https 及有效 X-Forwarded-For。内网 HTTP 携带未加密凭据，端口 8765 不直接公开；可选后端 TLS 保留。网关本地管理员 UI 不公开到 Lucky。

> **2026-12-22 M0 安全补充（覆盖下文冲突细节）**：Lucky 与飞牛位于同一局域网但不同系统，生产路径为 Lucky → fnOS 指定私网 IP 的 HTTPS 上游，验证证书并限制源 IP，同时通过主机防火墙禁止其他主机直接访问。loopback 明文仅用于本地调试。单设备配对码同一时间仅一个有效，错误尝试计数持久化，5 次失败锁定；设备 Token 默认 90 天有效，可撤销、轮换，重配分配新的服务端 deviceId 并吊销旧 Token。设备显式授权 item ID + 实际能力指纹，修改目标/风险后须由本机管理员重新授权，显示名称改变不要求重新配对。配对码发放和设备授权只经 0600 本机 Unix Socket。服务端以 Token 查到的设备 ID 为准，不信任请求中的 ID。HA 状态前置校验、配置/revision 和吊销、动作发送在有界串行调度下核对；同目标 pending 时拒绝其他请求，已收到旧请求仅查询其结果。后台确认有独立 6s 总预算，不继承客户端取消；客户端超时/重启仅查询原操作 ID，不自动重发。SQLite 使用 WAL、每连接 PRAGMA foreign_keys / busy_timeout / synchronous FULL，并限制单连接/单实例；写入失败不得下发，结果落盘失败保留阻塞/未决记录，重启变 unknown，不盲目重复。V1 不提供真实高风险、Docker、任意脚本操作。M0 provider 为显式 unavailable；真实 HA、Linux 指标及 WOL 留 M1。本地仅编辑和审查源码，不执行编译或自动化测试；GitHub CI 负责。实际 fnOS/Lucky 未部署。

## 1. 目标与已锁定决策

以 [WATCH_HOMEASS_V1_PLAN.md](WATCH_HOMEASS_V1_PLAN.md) 为唯一执行基线，本计划将 V1 的四个阶段（**M0 协议与网关底座 → M1 fnOS 原生 FPK 与 HA/Sysinfo/WOL → M2 手表端 API 26 主流程 → M3 实机验收**）细化为可直接落地的工程蓝图。

| 决策项 | 已确认方案 |
|---|---|
| 目标架构与拓扑 | 飞牛 fnOS 为 `x86_64`（`linux/amd64`），Lucky 与 fnOS 在同一局域网不同主机；HA 在局域网中；优先构建 `linux/amd64` FPK |
| 反向代理边界 | 由用户现有 **Lucky** 负责公网 HTTPS 与证书；网关不接管反代，默认监听 `127.0.0.1:8765` 仅限本机调试；实际跨主机部署须绑定飞牛具体私网 IP，默认内网 HTTP（可选 TLS），`trusted_proxies` 仅允许 Lucky 单一 IP，并用主机防火墙限制来源 |
| 数据库驱动 | 纯 Go `modernc.org/sqlite`（零 CGO、WAL 模式、事务版本迁移），避免 fnOS glibc 差异 |
| 本机管理与热重载 | 单二进制 `watch-gateway`（`serve` + `admin` 子命令）+ `$TRIM_PKGVAR/admin.sock`（`0600`）；热重载先全量校验，失败保留旧配置，成功原子切换并自动递增 `revision` |
| WOL 在线探测 | 可选固定 `ip:port` 纯 TCP 探测（500ms 超时），零特权需求；未配置 `probe_addr` 时仅发魔术包 |
| HA 动作核对策略 | 同步短窗回查（2s 内最多 3 次 `/api/states/{entity_id}`）；已到位返回 `200 succeeded`，未到位返回 `202 pending` 并后台延展至 6s 截断为 `unknown` |
| 手表 `low` 风险交互 | 新鲜态（`<30s`）单击直发目标开/关（携带 `expectedState`，无二次弹窗）；陈旧态（`>=30s`）或 `409` 冲突后单击先刷新再确认 |
| 手表圆屏分组布局 | 单页分组 `ArcList`（顶部状态与刷新 + 分组标题与卡片 + 底部设置入口），表冠仅滚动 |
| 公网 URL 校验与输入 | 允许 `https://host[:port]`（兼容 Lucky 自定义端口）；严格禁止 HTTP、userinfo 凭据、路径/查询串及重定向；配对页默认预填 `https://` |
| 网关 CI 与 FPK 打包 | 始终执行 Go 测试/竞态检查/amd64 编译/FPK 结构校验；默认使用官方 HTTPS 下载并固定摘要的 fnpack 1.3.4 生成未签名 FPK；可用成对官方 URL/SHA Secret 覆盖 |
| 编译约束 | 不在当前本机环境编译；全部代码编译与自动化测试均由 GitHub Actions Linux Runner 或目标环境执行 |

---

## 2. 安全边界与人工前置项

### Lucky 反向代理最小暴露清单（实施 M3 前由用户在 Lucky 中配置）
1. 仅放行 `/watch/v1/` 前缀下的白名单方法与路径（`GET /watch/v1/health`、`POST|DELETE /watch/v1/pair`、`GET /watch/v1/dashboard`、`POST /watch/v1/actions/*`、`GET /watch/v1/operations/*`），其余路径一律返回 `404` 或 `403`。
2. 禁止反代暴露 fnOS 管理端口、HA 管理接口、或未授权静态路径；转发时透传 `X-Forwarded-For` 并覆盖不可信转发头，并将后端指向 `https://<fnOS私网主机名>:8765`（Lucky 与 fnOS 不同主机，必须验证上游证书）。若 Lucky 当前版本无法验证上游证书，暂不开放公网，先使用受认证的安全内部通道。
3. 使用可信 CA 签发证书（如 Let's Encrypt / ZeroSSL），不要启用自签名证书。

### 仓库隔离与提交纪律
- 本工作线仅操作 `watchhomeass/` 及 `.github/workflows/watchhomeass-*.yml`，**严禁**修改 `watchmusic/`、`android/`、`code/fintune/` 及既有音乐 CI。
- 公开仓库严禁入库真实域名、Lucky 配置截图、HA Token、设备 Token、SQLite 文件及签名证书。
- 本地可能开启透明加密：提交前须逐文件校验 UTF-8 可读性与 Git 暂存区对象一致性（遵循 [AGENTS.md](../AGENTS.md)）。

---

## 3. 总体架构与状态机

### 系统拓扑

```mermaid
flowchart LR
  W["WATCH 6 (API 26 ArkTS)"] -->|"HTTPS https://host[:port]/watch/v1/*"| L["Lucky 反向代理 (TLS / 路径限制 / XFF)"]
  L -->|"内网 HTTP + 仅 Lucky IP"| G["fnOS 原生 watch-gateway (Go)"]
  G -->|"固定私网 HTTP(S) REST Bearer (专用低权限账号)"| HA["Home Assistant"]
  G -->|"/proc + statfs (只读)"| SYS["fnOS 系统指标"]
  G -->|"UDP:9 魔术包 / 可选 TCP:500ms"| LAN["固定 WOL 目标主机"]
  G -->|"WAL 事务"| DB["SQLite (设备/配对/幂等/审计)"]
  CLI["fnOS 管理员 CLI (watch-gateway admin)"] -->|"$TRIM_PKGVAR/admin.sock (0600)"| G
```

### 动作执行与弱网恢复状态机

```mermaid
stateDiagram-v2
  [*] --> pending: POST /actions (SQLite 事务落库 + 指纹锁定)
  pending --> succeeded: HA 短窗/后台回查匹配 desiredState\n或 WOL/Scene 上游受理确认
  pending --> failed: 上游明确拒绝(4xx) / 参数非法 / 网络发包失败
  pending --> unknown: 回查超 6s 未收敛 / 上游 5xx 超时 /\n网关进程重启时自动清理未决态
  succeeded --> [*]
  failed --> [*]
  unknown --> [*]
```

---

## 4. 分模块详细设计

### 4.1 M0 — Go 网关底座、协议与 SQLite 存储 (`watchhomeass/gateway/`)

#### 模块与文件清单
- `watchhomeass/gateway/go.mod` & `go.sum`
  - Module: `watchhomeass/gateway`（Go `1.26.12`（CI 固定补丁版本，开发时检查安全更新））。
  - 锁定依赖：`modernc.org/sqlite`、`gopkg.in/yaml.v3`、`github.com/google/uuid`（其余优先标准库 `net/http`、`crypto/rand`、`crypto/sha256`、`log/slog`）。
- `watchhomeass/gateway/cmd/watch-gateway/main.go`
  - 单二进制入口，支持两个顶层子命令：
    - `watch-gateway serve --config <path> --data-dir <dir> --socket <path>`
    - `watch-gateway admin <pair-create|devices|revoke|reload|config-check|status> [--socket <path>] [--config <path>]`
  - 优雅关闭：监听 `SIGINT`/`SIGTERM`，停止接受新请求、等待在途 HTTP 与后台核对协程在 5s 内收尾，安全关闭 SQLite 并清理 `admin.sock`。
- `watchhomeass/gateway/internal/config/config.go` & `validate.go`
  - 严格 YAML 解码（`KnownFields(true)` 拒绝未知字段防止拼写静默失效）。
  - 配置结构示例（虚构占位数据）：
    ```yaml
    schema_version: 1
    server:
      listen: "127.0.0.1:8765"        # 非 loopback 必须同时提供 tls_cert & tls_key
      tls_cert: ""
      tls_key: ""
      trusted_proxies: ["127.0.0.1/32", "::1/128"]
      pair_code_ttl_sec: 120          # 允许区间 [30, 300]
      idempotency_ttl_sec: 86400      # 最低 86400
      stale_after_sec: 30             # 允许区间 [10, 300]
      dashboard_timeout_ms: 3000
      item_timeout_ms: 1500
    ha:
      base_url: "https://ha.example.invalid"
      token_file: "ha-token"          # 相对 $TRIM_PKGETC 解析，启动时拒绝 world-readable 文件
    groups:
      - id: "home"
        title: "常用家居"
        items:
          - id: "study_light"
            type: "ha_switch"         # 枚举: ha_switch | ha_scene | ha_state | metric_readonly | wol
            entity_id: "light.study"  # ha_switch 仅允许 light.* / switch.*
            risk: "low"               # 枚举: readonly | low | medium（high 保留但验证拒绝）
            title: "书房灯"
            icon: "light"             # 有限图标枚举: light|switch|scene|temp|humidity|sensor|cpu|mem|disk|server|power
          - id: "nas_vol1"
            type: "metric_readonly"
            provider: "disk_usage"    # 枚举: cpu_percent | mem_percent | disk_usage | gateway_status
            mount_path: "/vol1"       # 仅 disk_usage 需要，禁止相对路径与 ..
            risk: "readonly"
            title: "存储卷1"
            icon: "disk"
          - id: "wol_pc"
            type: "wol"
            mac: "AA:BB:CC:DD:EE:FF"
            broadcast: "192.0.2.255"  # 固定 IPv4 广播地址
            probe_addr: "192.0.2.10:3389" # 可选，仅允许固定 IPv4:port（禁止域名防 SSRF/DNS rebinding）
            risk: "medium"            # WOL 强制至少 medium
            title: "唤醒电脑"
            icon: "power"
    ```
  - 强校验规则：
    - 全局上限：最多 16 个 group、总计最多 64 个 item；`id` 匹配 `^[a-z0-9][a-z0-9_-]{0,47}$` 且全局唯一；`title` ≤ 24 rune。
    - 风险与类型强绑定：`ha_state`/`metric_readonly` 必须为 `readonly`；`wol` 必须为 `medium`；`ha_scene` 强制 `medium`；`ha_switch` 仅允许 `low` 或 `medium`；任何 `high` 或未知 `type` 直接拒绝加载。
    - `ha_switch` 仅允许 `light.` 或 `switch.` 前缀；`ha_scene` 仅允许 `scene.` 前缀；`ha_state` 仅允许 `sensor.`、`binary_sensor.`、`light.`、`switch.` 前缀。
    - 计算规范化配置内容 SHA-256 哈希（`config_hash`），仅当校验通过且哈希变化时递增 SQLite 中的 `revision`。

#### SQLite 数据模型 (`watchhomeass/gateway/internal/store/`)

以下 SQL 为原细化示意；实际 M0 迁移、单活配对码、设备授权/到期与服务端 ID 以 [源文件](gateway/internal/store/store.go) 为准。
- 启用 `PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;`；库文件权限 `0600`，目录 `0700`。
- 版本化事务迁移表结构：
  ```sql
  CREATE TABLE IF NOT EXISTS meta (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
  );
  -- 固定写入: gateway_id (UUIDv4), config_revision (递增整数), config_hash (上次生效配置 SHA256), schema_version

  CREATE TABLE IF NOT EXISTS pair_codes (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    code_hash    TEXT NOT NULL UNIQUE,   -- SHA256(6位数字码 + server_pepper)
    created_at   INTEGER NOT NULL,
    expires_at   INTEGER NOT NULL,
    attempts     INTEGER NOT NULL DEFAULT 0,
    locked       INTEGER NOT NULL DEFAULT 0,
    consumed_at  INTEGER,
    consumed_by  TEXT
  );

  CREATE TABLE IF NOT EXISTS devices (
    device_id    TEXT PRIMARY KEY,       -- 客户端随机生成的 UUID
    device_name  TEXT NOT NULL,          -- 限长脱敏名称，如 "WATCH 6"
    token_hash   TEXT NOT NULL UNIQUE,   -- SHA256(256-bit token)
    created_at   INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL,
    revoked_at   INTEGER                 -- 非空即已吊销
  );

  CREATE TABLE IF NOT EXISTS operations (
    device_id           TEXT NOT NULL,
    request_id          TEXT NOT NULL,   -- 客户端 UUIDv4 (X-Request-Id)
    action_id           TEXT NOT NULL,
    request_fingerprint TEXT NOT NULL,   -- SHA256(canonical action_id + revision + expectedState + desiredState)
    status              TEXT NOT NULL,   -- pending | succeeded | failed | unknown
    http_status         INTEGER NOT NULL,
    result_json         TEXT NOT NULL,   -- 脱敏结果快照
    created_at          INTEGER NOT NULL,
    updated_at          INTEGER NOT NULL,
    expires_at          INTEGER NOT NULL,
    PRIMARY KEY (device_id, request_id)
  );
  CREATE INDEX IF NOT EXISTS idx_operations_expires ON operations(expires_at);

  CREATE TABLE IF NOT EXISTS audit_logs (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    ts         INTEGER NOT NULL,
    actor      TEXT NOT NULL,            -- device:<id> 或 admin:local
    event      TEXT NOT NULL,            -- pair_created|pair_ok|pair_fail|device_revoked|action_exec|config_reload
    target     TEXT NOT NULL,
    outcome    TEXT NOT NULL,
    detail     TEXT NOT NULL             -- 严格脱敏，禁止记录 token/pair_code/HA token
  );
  ```
- **启动恢复事务**：每次 `serve` 启动监听前执行 `UPDATE operations SET status='unknown', http_status=200, updated_at=?, result_json=... WHERE status='pending'`，防止重启后自动重放未决动作。

#### 限流与 `/watch/v1` HTTP 契约 (`internal/ratelimit/` & `internal/api/`)
- 限流维度：
  - `/watch/v1/pair`：全局（10 次/分钟）、来源 IP（5 次/分钟，严格校验 `trusted_proxies` 后提取最右非受信 `X-Forwarded-For`）、有效配对码（累计失败 5 次即数据库原子置 `locked=1`，无法靠更换 `deviceId` 绕过）。
  - `/watch/v1/health`：全局 + 来源 IP 限流（30 次/分钟/IP）。
  - 已认证接口：按 `device_id` 限流。
- 统一约束：请求体硬上限 `<= 16 KiB`；响应统一包含 `schemaVersion: 1`、`gatewayId`、`serverTime`（RFC3339 UTC）；拒绝未声明方法。
- 接口定义：
  1. `GET /watch/v1/health`：匿名 + 限流，返回最小健康信息，不泄露主机/HA 详情。
  2. `POST /watch/v1/pair`：请求 `{"pairCode":"123456","deviceId":"<uuid>","deviceName":"WATCH 6"}`；SQLite `BEGIN IMMEDIATE` 事务内原子消费，返回 256-bit `crypto/rand` 设备 Token 与当前 `revision`（库内仅存 SHA-256 哈希）。
  3. `DELETE /watch/v1/pair`：Bearer 认证，将当前设备 `revoked_at` 置位并写审计日志。
  4. `GET /watch/v1/dashboard`：Bearer 认证；在 `dashboard_timeout_ms`（3s）内有界并发（并发度 4）拉取各 provider；单项超时仅该项 `available: false`，返回 `revision`、`staleAfterSec`、`updatedAt`、`groups[]`。
  5. `POST /watch/v1/actions/{action_id}`：Bearer 认证；必填 `X-Request-Id`（UUIDv4）；请求体 `ha_switch` 传 `{"revision":7,"expectedState":"off","desiredState":"on"}`，`ha_scene`/`wol` 传 `{"revision":7}`。
     - 事务内查 `operations(device_id, request_id)`：同指纹原样返回已有状态，异指纹返回 `409 (idempotency_conflict)`。
     - 校验 `action_id` 白名单与风险等级（非 `readonly`/`high`，否则 `403`）。
     - 校验 `revision` 一致（否则 `409 revision_mismatch`）；`ha_switch` 核对当前状态匹配 `expectedState`（否则 `409 state_mismatch` 并附带最新状态）。
     - 先落库 `pending` 再释放 DB 事务执行上游：
       - `ha_switch`：调用 `light|switch/turn_on|off` 后，在 2s 短窗内按 300ms → 700ms → 1000ms 回查 `/api/states/{entity_id}`；匹配即落库 `succeeded` 返回 `200`；未匹配返回 `202 pending`，后台协程继续核对至 6s 超时落库 `unknown`。
       - `ha_scene`：调用 `scene/turn_on` 获 HTTP 200 受理后落库 `succeeded`（`message: "请求已发送"`）返回 `200`。
       - `wol`：发 UDP 魔术包成功后落库 `succeeded`（`message: "请求已发送"`）返回 `200`。
  6. `GET /watch/v1/operations/{request_id}`：Bearer 认证；仅允许查询本设备操作（查他人返回 `404`）。
- **本地管理接口 (`admin.sock`, `0600`)**：仅监听 Unix Domain Socket，提供 `/admin/pair-codes`、`/admin/devices`、`/admin/devices/{id}/revoke`、`/admin/reload`、`/admin/status`，公网完全不可达。

---

### 4.2 M1 — 业务 Providers 与飞牛 fnOS 原生 FPK

#### 业务 Providers (`watchhomeass/gateway/internal/providers/`)
- `ha/client.go`：
  - 固定管理员配置的 `ha.base_url` 与 `token_file`，禁用重定向（`CheckRedirect` 报错），不跳过 TLS 校验。
  - 隔离错误码：HA 返回 `401/403` 时记脱敏审计并向上返回 `502 (upstream_auth_error)`，绝不向手表透传 `401`。
  - 仅封装 `GET /api/states/{entity_id}`、`POST /api/services/{light|switch}/{turn_on|turn_off}`、`POST /api/services/scene/turn_on`。
- `sysinfo/linux.go`：
  - 纯只读采集，零外部命令、零目录遍历、零 Docker 调用：
    - `cpu_percent`：`/proc/stat` 快照差值（首次 150ms 采样）。
    - `mem_percent`：`/proc/meminfo` 的 `(MemTotal - MemAvailable) / MemTotal`。
    - `disk_usage`：对 YAML 显式声明的 `mount_path` 调用 `unix.Statfs`，路径不可读返回 `available: false`。
    - `gateway_status`：网关运行时间、已授权设备数与当前 `revision`。
- `wol/wol.go`：
  - 发送 102 字节 UDP 魔术包（`6×0xFF + 16×MAC`）至固定 `broadcast:9`。
  - 若配置 `probe_addr`（校验为固定 `IPv4:port`），发起 500ms `net.DialTimeout("tcp", ...)` 返回 `reachable`/`unknown`（端口不通不能断言关机）；未配置则仅支持发包不报在线态。

#### fnOS 原生 FPK 封装 (`watchhomeass/fnos/`)
- `manifest`：`appname = Watch6Gateway`、`version = 0.1.0-1`（FPK 版本修订号必须为数字）、`platform = x86`、第三方原生应用、无 Docker 依赖。
- `config/privilege`：`defaults.run-as = package`（非 root 运行），最小权限，不加入 `docker` 组。
- `cmd/main`：幂等 `start`/`stop`/`status`；全部路径使用 `$TRIM_APPDEST`、`$TRIM_PKGETC`、`$TRIM_PKGVAR`、`$TRIM_PKGTMP`；通过 PID + `/proc/<pid>/cmdline` 防旧 PID 误判；启动轮询 `admin.sock /admin/status` 确认就绪；停止 `SIGTERM` 最多等 8s 优雅释放监听与 SQLite。
- `cmd/install_init`, `upgrade_init`, `uninstall_init`：初始化 `0700` 目录与 `0600` Token 文件说明；升级保留 `$TRIM_PKGETC` 与 `$TRIM_PKGVAR/watch-gateway.db`；卸载默认保留用户数据。
- `bin/watch-gateway-admin`：管理员 SSH 便捷封装脚本（自动传入 `$TRIM_PKGVAR/admin.sock` 与 `$TRIM_PKGETC/config.yaml`）。
- `scripts/validate-fpk-layout.sh` & `build-fpk.sh`：静态检查脚本权限、禁止 `docker`/`root`/硬编码路径，并在 `fnpack` 可用时构建 `.fpk`。

---

### 4.3 M2 — 手表端独立应用 (`watchhomeass/watch/`)

参照 `watchmusic/` 已在 WATCH 6 API 26 验证通过的工程范式，独立构建，零共享状态与包名。

#### 工程与最小权限
- `AppScope/app.json5`：`bundleName: "io.github.liu770172149.watchhomeass"`，`versionCode: 1`，`versionName: "0.1.0-dev"`。
- `build-profile.json5.example`：对齐 `compatibleSdkVersion: "26.0.0"`、`targetSdkVersion: "26.0.0"`、`compileSdkVersion: "26.0.1"`、`runtimeOS: "HarmonyOS"`。
- `entry/src/main/module.json5`：`deviceTypes: ["wearable"]`，仅声明 `ohos.permission.INTERNET`、`ohos.permission.GET_NETWORK_INFO`、按需 `ohos.permission.VIBRATE`；**严禁**声明 `KEEP_BACKGROUND_RUNNING` 或音频后台模式。

#### 纯 TypeScript 便携协议与状态机层 (`entry/src/main/ets/protocol/`)
- `ServerUrl.ts`：严格校验 `https://host[:port]`（允许 Lucky 自定义端口 `1..65535`，拒绝 `http://`、`userinfo@`、路径、查询串、片段与空白字符）。
- `Models.ts` & `Parser.ts`：响应解析与防御性校验，未知可选字段容错，未知 `type` 或 `risk === 'high'` 自动过滤隐藏。
- `StateMachine.ts`：
  - 陈旧态判定（`>= staleAfterSec * 1000`）。
  - 异步代际令牌（`generation`）：退后台/切页/重配对/并发刷新时递增代际，丢弃过期回调。
  - 动作幂等与恢复：每次确认生成唯一 UUIDv4 `requestId` 写入 `PendingOpStore`（Preferences 持久化）；POST 超时或切后台返回后走 `GET /operations/{requestId}` 有限查询（最多 3 次，间隔 1.5s），绝不自动重发 POST。
  - `401` 仅在明确来自当前网关且匹配 `serverUrl + gatewayId` 时清本地凭据；网络错误/`502`/`504` 不清登录；`409` 立即标陈旧并刷新 `dashboard`。

#### ArkTS 平台适配与圆屏 UI (`entry/src/main/ets/`)
- `common/CredentialStore.ets`：使用 `@kit.AssetStoreKit` 独立别名 `watchhomeass-cred-v1` 存储 `{ serverUrl, gatewayId, deviceId, deviceToken }`，用后清零 `Uint8Array`，严格按 `serverUrl` 隔离凭据。
- `common/GatewayClient.ets`：使用 `@kit.NetworkKit`（`http.createHttp()`），强制 `maxRedirects: 0`、`usingCache: false`、`connectTimeout: 5000`、`readTimeout: 5000`；退后台或切页统一 `destroy()` 取消在途请求与定时器；读请求最多重试 1 次，写请求严禁自动重试。
- `common/Haptics.ets`：按需单次轻震（`@kit.SensorServiceKit`），不支持则静默降级。
- `pages/PairPage.ets`：默认预填 `https://` 地址输入 + 6 位数字配对码输入；区分地址格式错误、证书/网络失败、配对码错误或锁定。
- `pages/DashboardPage.ets`：单页分组 `ArcList` + `.onDigitalCrown` 仅滚动不触发设备动作；顶部状态头（更新时间、陈旧提示、网络状态、手动刷新）；`readonly` 不可点、`low` 新鲜单击直发/陈旧先刷新、`medium` 800ms 长按进度条（滑出/松手/失焦/熄屏/退后台立即取消）；底部进入 `SettingsPage`（展示脱敏地址/实例信息、解绑调用 `DELETE /watch/v1/pair`）。
- `ci/build-hap.sh`：复用 Hvigor `6.26.22`（CLI `26.0.1.450`）编译流程，产出 `watchhomeass/watch/build/ci-hap/WatchHomeAss-unsigned.hap` 与 `SHA256SUMS.txt`。

---

### 4.4 独立测试与双 CI 工作流 (`watchhomeass/tests/` & `.github/workflows/`)

- `watchhomeass/tests/run_watch_protocol_tests.py` + `*.test.cjs`：使用 TypeScript 5.8.3 + Node 编译并回归测试 `protocol/*.ts` 全部边界用例。
- `.github/workflows/watchhomeass-gateway.yml`：仅触发 `main` 上 `watchhomeass/gateway/**`、`watchhomeass/fnos/**` 或本 workflow 变更；执行 `go vet`、`go test -race`、`CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build`、FPK 目录静态校验；官方 fnpack 默认版本和 SHA-256 固定、可选成对覆盖；构建未签名 `.fpk` Artifact，CI 模拟原生 FPK 生命周期，不冒充真机安装。
- `.github/workflows/watchhomeass-hap.yml`：仅触发 `main` 上 `watchhomeass/watch/**`、`watchhomeass/tests/**` 或本 workflow 变更；先跑便携协议测试，再复用 `DEVECO_CLI_URL` / `DEVECO_CLI_SHA256` 编译未签名 HAP。

---

## 5. 验证与验收计划

### 5.1 自动化测试（CI / Linux 环境执行，不在本机编译）

1. **M0 网关核心与安全负例**（`go vet ./... && go test -race -v ./...`）：
   - 配对码过期、单次重放、5 次失败锁定、换 `deviceId` 无法绕过限流与锁定。
   - 错误/已吊销 Token 返回 `401`；未知或 `readonly`/`high` 动作返回 `403`。
   - 同一 `X-Request-Id` 10 并发重发仅执行 1 次上游调用；同 ID 异参返回 `409`。
   - `revision` 不匹配 / `expectedState` 不匹配返回 `409` 且不调用上游。
   - 模拟进程重启：遗留 `pending` 操作启动立刻转为 `unknown`，不再下发。
   - 配置热重载：非法 YAML / 越权实体 / 非私网监听或未配置精确私网代理拒绝并保留旧配置与旧 `revision`；合法变更原子切换并递增 `revision`。
   - 上游 HA `401` 转 `502`（不误发 `401`）；HA 重定向被拒绝；审计日志脱敏断言。
2. **M1 Provider 与 FPK 校验**：
   - Mock HA 测试 `ha_switch` 同步短窗确认、超时转 `202 pending` 异步收敛与 6s `unknown` 截断；HA 断连时 `sysinfo`/`wol` 仍正常返回。
   - `wol` 102 字节魔术包与固定 `probe_addr` 本地回环 TCP 探测单测。
   - `bash watchhomeass/fnos/scripts/validate-fpk-layout.sh` 通过。
3. **M2 手表端协议与 HAP 构建**：
   - `python3 watchhomeass/tests/run_watch_protocol_tests.py` 全量通过。
   - `bash watchhomeass/watch/ci/build-hap.sh` 编译通过且 `unzip -tq` 完整。

### 5.2 M3 实机验收清单（与基线逐条对齐）

- [ ] **fnOS FPK 生命周期**：在真实 x86_64 fnOS 完成安装、启动、停止、重启、覆盖升级；核实非 root 包用户、`$TRIM_PKGETC` / `$TRIM_PKGVAR` 持久化与零 Docker 依赖。
- [ ] **Lucky 公网 HTTPS 边界**：验证真实域名（含自定义端口，如适用）有效证书访问；HTTP、失效证书、跨域重定向失败；公网无法访问非 `/watch/v1/` 路径与管理通道。
- [ ] **WATCH 6 配对与凭据隔离**：首次配对、无效/过期/锁定码失败、退出/管理员撤销、重启免登录、切换域名不串凭据。
- [ ] **HA 真实控制与隔离**：真实灯开/关核对状态、场景触发、温湿度与 NAS 指标显示；HA 断连仅相关项 `unavailable`。
- [ ] **WOL 固定目标**：长按 800ms 唤醒并显示“请求已发送”；`probe_addr` 可达/未知只读探测准确（不把端口不可达认定为关机）。
- [ ] **并发与故障幂等**：并发重发、响应丢失、网关重启、`revision` 冲突均不产生盲目重复执行。
- [ ] **圆屏与低功耗**：表冠仅滚动不误触；长按滑出/松手/熄屏取消；30s 陈旧态禁止直发；前后台切换无遗留请求或定时器。
- [ ] **多网络实测**：家用 Wi-Fi 与外部网络通过同一公网 HTTPS 域名使用；eSIM 开通后关闭 Wi-Fi 单独验收并记录延迟/失败率/空闲功耗（未开通则标注未验收）。
- [ ] **代码审查与归档**：按 [AGENTS.md](../AGENTS.md) 逐文件独立代码审查，无 P0、无凭证泄露，归档 FPK/HAP SHA-256 与基线 SHA。

---

## 6. 分阶段推进顺序

1. **Stage M0**：落地 `watchhomeass/gateway/` 核心底座、SQLite 迁移、YAML 校验、配对/认证/限流/幂等、Unix Socket 管理 CLI、负例单测与 `watchhomeass-gateway.yml` 初始版。
2. **Stage M1**：补齐 HA / Linux Sysinfo / WOL（含 TCP 探测）Providers，落地 `watchhomeass/fnos/` 原生 FPK 封装、静态校验脚本与 CI `fnpack` 集成。
3. **Stage M2**：落地 `watchhomeass/watch/` API 26 工程、`watchhomeass/tests/` 便携协议测试与 `watchhomeass-hap.yml`。
4. **Stage M3**：结合真实 fnOS + Lucky + HA + WATCH 6 环境逐项完成实机验收与归档。


## 7. M0 实施记录（2026-12-22）

- 源码提交 [f30fa70](https://github.com/liu770172149/Watch6Bridge/commit/f30fa70f7ec0c5c79cb2324f5f9853e0be8b423a)，仅增改 watchhomeass 和其独立网关 CI；Go 1.26.12、依赖版本和 go.sum 已锁定；远端逐文件回读一致。
- GitHub Actions [50999540383](https://github.com/liu770172149/Watch6Bridge/actions/runs/50999540383) 通过 go mod verify、格式检查、go vet、go test -race 和 CGO_ENABLED=0 linux/amd64 编译。11 个顶层测试、11 个子测试通过（配置安全、授权、5 次失败锁定、过期/轮换、重复/冲突、后台核对、重启未知与模拟 SQLite 满盘等）。构建程序在 CI 执行 config-check 成功。
- [M0 Linux amd64 调试二进制](https://github.com/liu770172149/Watch6Bridge/actions/runs/50999540383/artifacts/17522665211) 已下载校验 ZIP 摘要、CRC、ELF 架构和包内 SHA256SUMS；二进制 SHA-256 `b3da96a4d159d422f49a83afa3515fb4d3170b379338a56a40f4d09ed4f8c4c7`。产物不是 FPK，也不是 HAP；真实 provider 显式 unavailable，不可用于控制实机。
- 尚未验证目标 fnOS 安装/生命周期、Lucky 上游 TLS 信任链、真实 HA/WOL/系统指标、WATCH 6。Lucky 后端应使用证书名称匹配飞牛内网地址对应的 DNS 名称，不能关闭证书校验；无验证支持则停止公网开放，待安全通道确认。下一阶段 M1 补齐 provider 和原生 FPK（不改音乐工程）。


## 8. M1 实施记录（2026-12-22）

- [2f785ea](https://github.com/liu770172149/Watch6Bridge/commit/2f785eaab469678b4b7de487d1034c23bc920c1c) 接入真实 HA HTTPS、CPU/内存/存储卷只读采集、固定目标 WOL 及非 root 原生 FPK 生命周期。HA Token 文件限制 0600、不跟随符号链接，拒绝重定向及非白名单动作；上游 401/403 返回 502，不误注销手表。CPU/内存和在线探测的结果不冒充物理设备完成。
- 初次 [CI 51001929343](https://github.com/liu770172149/Watch6Bridge/actions/runs/51001929343) Go vet、31 项测试（20 顶层 + 11 子测试）、编译、模拟安装启动停止升级均通过；fnpack 1.3.4 明确拒绝 0.1.0-dev 的非数字修订号。[ffd825d](https://github.com/liu770172149/Watch6Bridge/commit/ffd825dd07f7871d673c4b8d1dc67881a427482f) 将 FPK 版本改为 0.1.0-1，HAP 计划 0.1.0-dev 不变。
- [CI 51002393548](https://github.com/liu770172149/Watch6Bridge/actions/runs/51002393548): 格式、依赖锁定、go vet、31 项测试及 -race、Linux amd64、官方 fnpack 摘要校验、真实二进制在模拟 fnOS 环境配对/只读指标/撤销及安装/启停/重启/升级脚本、FPK 打包均通过。所有编译及自动化测试在 GitHub Actions；没有本地编译。
- [无签名 x86 FPK](https://github.com/liu770172149/Watch6Bridge/actions/runs/51002393548/artifacts/17522173974)，文件 Watch6Gateway-0.1.0-1-x86-unsigned.fpk，10008124 字节，SHA-256 `e9782a9cebe7cbb38949898eb64f2ffeadb2428641a9ce65bc5b05db02abef75`。下载校验 ZIP 摘要/CRC、FPK 摘要、manifest 版本/架构/包用户、app.tgz MD5、脚本权限，以及内嵌 binary 与独立构建 binary SHA-256 一致（`f07d3aee44c1204f60b9679b2583dc7ea65c6705f04565907ccfb119df4be985`）；无签名，未申请证书。CI 产物 2026-12-29 15:42（UTC+8）到期。
- 默认仅 loopback 只读监控，HA/WOL 必须管理员显式配置。参见 [fnOS 安装与配置](fnos/README.md)。真实 fnOS 应用中心安装及证书校验、Lucky TLS、实际 HA 和 WOL 均未验证；M2 独立 WATCH 6 HAP 未实现。M1 代码/构建完成，不等于实机验收。

## 9. M1 管理界面与持久化目录修订（2026-12-22）

用户已安装旧版 FPK，要求取消日常 SSH 配置，改为飞牛桌面管理界面，安装时选择配置路径并持久化所有网关配置。本阶段保持 M2 手表协议、音乐工程和无 Docker 范围不变。FPK 升级至 0.1.0-2，配置/证书/Token/配对数据库统一持久目录，旧版通过升级迁移且保留源数据。

- fnOS 统一网关管理员专用页面，与手表 HTTPS 端口独立；服务端检查官方管理员 Header 和 CSRF，Socket 不开放给普通本地用户。管理 UI 只通过 NAS 管理入口，不通过 Lucky 公开。
- 网关监听、Lucky 信任地址、TLS 上传、HA URL/Token/只读连接测试、分组/指标/HA/WOL、配对/设备授权和高级时限均可视化配置；原配置校验、原子保存、重启失败恢复旧配置，敏感内容不回显。
- 安装/第一次旧版升级向导支持默认所选存储卷或应用用户授权的自定义私有子目录。后续升级不移动持久化目录。具体流程见 [飞牛 FPK 使用说明](fnos/README.md)。
- CI 负责代码与模拟生命周期/管理 API 测试、独立 FPK 构建；真实飞牛桌面入口与代理 Socket 访问仍需用户安装验收。

**验证记录**：源码 `6f6b81f`，GitHub Actions [51010532957](https://github.com/liu770172149/Watch6Bridge/actions/runs/51010532957) 全部成功；23 个顶层 Go 测试与 11 个子测试、vet/race、JS 语法检查、管理 API 鉴权/CSRF/保存/回滚/授权/撤销、Linux 模拟安装/启动/停止/升级通过。产物 [17526468521](https://github.com/liu770172149/Watch6Bridge/actions/runs/51010532957/artifacts/17526468521)，未签名 `Watch6Gateway-0.1.0-2-x86-unsigned.fpk`（SHA-256 `ccb5390b8f3c4504d3ae21a8f3411ede4fb9be01c2246880ca1e089966857b02`），已下载校验外层 manifest、向导、UI 注册、内嵌 ELF 与独立构建一致；真实飞牛统一网关与桌面显示未验证。旧 0.1.0-1 用户已安装，推荐直接升级，不卸载。


## 10. M1 局域网 HTTP 调整（2026-12-22）

FPK 0.1.0-3 为管理界面增量升级。Lucky 公网 TLS 终止 + HTTP 内网回源，HA 支持固定私网 HTTP，均不放开公网明文访问。保留现有已启用的 TLS 配置直到管理员显式切换，存储目录及设备数据库不变。HA origin 变化仍要求新 Token、重新确认实体授权。新增严格代理来源及协议声明回归、禁止公网上的 HA HTTP、实际 CI runner 内网 HTTP listener、HA HTTP fixture 与管理 UI 保存切换校验。不改变手表 API、M2 计划或音乐工程。

**验证记录**：`ad6c315` 的 [CI 51011914192](https://github.com/liu770172149/Watch6Bridge/actions/runs/51011914192) 通过 24 个顶层 Go 测试与 15 个子测试、vet/race、JS 语法、HA HTTP fixture、真实 CI runner 私网 HTTP 回源（必须 HTTPS 协议声明）、UI 保存/回滚与生命周期模拟。产物 [17526693153](https://github.com/liu770172149/Watch6Bridge/actions/runs/51011914192/artifacts/17526693153)，未签名 `Watch6Gateway-0.1.0-3-x86-unsigned.fpk`，SHA-256 `7b0dc785ecc1e0b7464eeb1a6384e3f0313fe2f3c7ef31e31a85f5be27e43eea`。已下载验证 manifest、向导、UI、app.tgz 校验和、独立 ELF 一致；仍未在真实飞牛/Lucky/HA 或 WATCH 6 上验收。

## 11. M1 转发端口简化与 HA 实体下拉选择修订（2026-12-23）

FPK 0.1.0-4 为管理界面与配置体验增量升级，保持 M2 手表协议 (`/watch/v1/*`)、设备配对/授权安全模型、持久化目录及音乐工程不变：

- **纯转发端口配置**：管理界面「网络与反代」不再要求填写监听 IP:端口与 Lucky 私网 IP，改为仅配置转发端口号（默认 `8765`，范围 `1024–65535`）；网关监听 `:<port>` 并在应用层强制仅放行局域网私网（RFC1918/ULA）与本机回环直连，直接公网 IP 返回 `403`。页面自动根据本机私网 IPv4 拼出 Lucky 目标示例（`http://<飞牛IP>:<端口>`），移除内网 TLS 上传区（仅在旧版已配 TLS 时提供一键清除）。
- **Lucky 标准转发兼容与管理入口**：不再强制 Lucky 额外配置 `X-Forwarded-Proto: https` 定制头（若显式传入 `X-Forwarded-Proto: http` 仍拒绝；存在合法 `X-Forwarded-For` 时提取客户端 IP 用于限流）；同时放开飞牛局域网 HTTP 桌面管理入口操作（顶部改为非阻塞提示）。向下兼容旧版 `config.yaml` 中的具体 IP 与 `trusted_proxies` 字段。
- **HA 实体自动拉取与中文下拉选择**：新增 `GET /api/ha-entities`（后端流式解码 HA `GET /api/states`，过滤 V1 既有的 `light`/`switch`/`scene`/`sensor`/`binary_sensor` 5 类域，映射中文领域/设备类别/状态说明，可用实体排在 `unavailable` 之前）。「监控与控制」页自动拉取并支持刷新、关键字搜索、按项目类型过滤下拉、中文详情说明、自动填充空的显示名称/项目 ID/图标，以及 HA 离线时原值保留与降级手动编辑。
- **验证记录**：源码 `9369390`，GitHub Actions [51224733559](https://github.com/liu770172149/Watch6Bridge/actions/runs/51224733559) 全部步骤一次通过（依赖锁定、`node --check`、`gofmt`、`go vet`、`go test -race`、Linux amd64 编译、自定义转发端口私网无头访问、端口冲突回滚、合成 HA `/api/states` 中文实体拉取与生命周期冒烟）。未签名 FPK 产物 [17615764617](https://github.com/liu770172149/Watch6Bridge/actions/runs/51224733559/artifacts/17615764617)（`WatchHomeAss-M1-UI-fnOS-x86-unsigned-9369390d22dc9be2117bc047d54992645ad5866c`，ZIP 大小 `10267743` 字节，ZIP SHA-256 `482e618d9d1a3685a20aca42ec3a96b517575f3a5a0af130c27486a320510a33`，2026-12-30 10:07 UTC+8 到期），内含 `Watch6Gateway-0.1.0-4-x86-unsigned.fpk` 与 `SHA256SUMS.txt`；独立二进制产物 [17617411791](https://github.com/liu770172149/Watch6Bridge/actions/runs/51224733559/artifacts/17617411791)（ZIP SHA-256 `175188b11e8e78f44eeaf5e93a455ac40a137d2ab15f32463295b409ba3870db`）。已于 2026-12-23 在真实 x86_64 fnOS 完成 `0.1.0-4` 覆盖升级与桌面管理界面保存生效，验证 Lucky 公网 IPv6 HTTPS 反向代理（普通子规则：前端域名 -> 后端飞牛局域网 IPv4 HTTP 端口，无需在 Lucky 配路径过滤）访问 `/watch/v1/health` 返回 `200 ok`、访问根路径 `/` 返回 `404 not_found`，并验证真实 HA 连接与实体中文下拉选择及项目 ID 自动填充；手表配对、控制回查与 WOL 实机验收留待 M2/M3。

## 12. M2 实施记录（2026-12-23）

- **工程与权限边界**：新建独立工程 `watchhomeass/watch/`（包名 `io.github.liu770172149.watchhomeass`，桌面名「腕上智控」，`versionCode: 1`，`versionName: "0.1.0-dev"`，对齐 HarmonyOS API 26 `26.0.0/26.0.1`），与 `watchmusic/` 完全隔离。`module.json5` 仅声明 `ohos.permission.INTERNET`、`ohos.permission.GET_NETWORK_INFO`、`ohos.permission.VIBRATE`，零后台常驻权限与 `backgroundModes`。
- **便携协议与状态机层（`entry/src/main/ets/protocol/*.ets`）**：采用严格 ArkTS 兼容子集编写 `ServerUrl.ets`、`Uuid.ets`、`Models.ets`、`Parser.ets`、`StateMachine.ets`，同时供 Hvigor 生产编译与 `watchhomeass/tests/run_watch_protocol_tests.py` 直测。覆盖 `https://host[:port]`（含 IPv6 方括号与自定义端口、拦截控制字符/HTTP/路径/凭据）、高风险与未知类型过滤、`ha_switch` 与 `ha_scene`/`wol` 请求体契约隔离、陈旧态判定（`>= staleAfterSec`）、代际取消、有界 `GET /operations/{requestId}` 恢复（最多 3 次 × 1.5s，严禁自动重发 POST）、`401` 按 `gatewayId` 精确清凭据与 `409` 自动刷新。
- **平台适配与圆屏 UI（`common/`、`pages/`、`views/`）**：`@kit.AssetStoreKit` 独立别名 `watchhomeass-cred-v1` 存凭据并用后清零 `Uint8Array`；`Preferences` 记忆上次脱敏域名与在途 `pendingOp`；`@kit.NetworkKit` 强制 `maxRedirects: 0`、`usingCache: false`、5s 超时、退后台统一 `destroy()`、读最多重试 1 次 / 写 0 重试；默认走系统默认路由兼容蓝牙共享/Wi-Fi/eSIM 及 IPv6；UI 采用 AMOLED 纯黑底单列 `List` + `.onDigitalCrown` 仅滚动、配对页「测试连接」+ 6 位配对码、低风险单击直发/陈旧先刷新、中风险 800ms 卡片底部蓄力进度条（松手/滑出/失焦/退后台立即取消）+ 单次轻震、设置页脱敏诊断与二次确认解绑（远端不可达提供仅清本机凭据兜底）。
- **验证记录**：源码提交 `b63894b` / `942850e` / `28424b9` / `8f5b51d`，GitHub Actions [51234035205](https://github.com/liu770172149/Watch6Bridge/actions/runs/51234035205) 全部通过：
  - `protocol` job（`158254118851`）：最小权限与隐私静态校验通过；`typescript@5.8.3` 严格模式编译实际 `protocol/*.ets` 并全部通过 `watchhomeass/tests/watch_protocol.test.ts` 断言。
  - `hap` job（`158254215949`）：官方 Linux CLI `26.0.1.450` / Hvigor `6.26.22` 成功构建并通过 `unzip -tq` 校验。
  - 未签名 HAP 产物 [17622106096](https://github.com/liu770172149/Watch6Bridge/actions/runs/51234035205/artifacts/17622106096)（`WatchHomeAss-unsigned-8f5b51d68562102d8e0135002a9e20e6caada02a`，ZIP 大小 `97706` 字节，ZIP SHA-256 `bfeaaa8d975253cea6fae11fc578ec3bfb69ec015ba45168ae652aad1e23232f`，2026-12-30 11:05 UTC+8 到期），内含 `WatchHomeAss-unsigned.hap` 与 `SHA256SUMS.txt`。
  - **未验证项（转入 M3）**：尚未本地签名并安装到真实 HUAWEI WATCH 6，待真机完成配对、开关/场景/WOL 实控、圆屏交互与多网络（Wi-Fi / 蓝牙共享 / eSIM）验收及逐文件最终代码审查。

### M2 / M1 P1 复查修复（0.1.1-dev / 0.1.0-5）

- 基线 `a784fd0`，范围仅 watchhomeass 与独立 CI。动作和读取使用独立代际；动作在第一个 await 前占有唯一执行槽，先保存原 requestId 再发送，离开页面或后台不再发出尚未发送的 POST。取消轮询时清理定时器并唤醒等待，返回仪表盘自动核对原请求；手动刷新不抢占动作槽。
- 中风险长按使用仪表盘快照代际；刷新、后台和切换页面取消长按，完成时检查当前卡片、风险、revision 与新鲜度，过期后必须重新确认。仅接受匹配 gatewayId/requestId/actionId 的操作响应。
- 503/504、非 JSON、记录落盘不确定、404 与有界查询超时均保留原 ID，并阻拦新的控制请求；手动刷新或回到前台时只 GET 核对，绝不自动再次 POST。网关已持久化的终态（含失败或终态 unknown）或明确的前置拒绝才结束该记录；已过期、始终不存在的记录需要人工核对设备及授权后处理，不自动重发。正常刷新仍可查看状态。
- 配对、随机数、Preferences 与安全存储异常反馈并释放忙状态；清理标记先持久化，清理失败保留设置页且重启时优先重试，只有 AssetStore 确认删除（或确认为不存在）及本机记录清理成功才返回配对页。
- HA 实体拉取绑定已保存配置 hash 与请求代际；地址/Token 变化或保存开始时立即丢弃旧下拉数据，过期成功/失败响应都不能改写当前列表。
- 新增实际 AppController、GatewayClient、PrefsStore 源码的 Node/TypeScript 平台边界模拟测试与实际管理 UI 脚本的 Node VM 竞态测试；CI 运行全部回归、官方未签名 HAP/FPK 构建。真机签名、飞牛升级和控制验收仍待 M3；新增 CI 结果以对应运行记录为准。

- **最终 CI 与产物（2026-12-23）**：P1 主修复 `6af4752`、补强凭据清理互斥与代理 504 回查 `6228b71`；首次 FPK 因构建脚本写死旧版本失败，`73f6143` 将校验及产物命名统一为 manifest 中的版本。源码范围保持独立，未改变两段内网 HTTP / 公网 HTTPS 拓扑。
  - 手表源码 `6228b71`，[Actions 51239939637](https://github.com/liu770172149/Watch6Bridge/actions/runs/51239939637) 协议测试、66 项控制器断言、官方 API 26 CLI 完整 ArkTS 编译全部成功（8.742 秒；19 个不同的 ArkTS 警告位置，主要为可抛出异常的系统 API、既有随机数能力及文本解码提醒；未消除全部警告）。未签名 [HAP ZIP 17622583877](https://github.com/liu770172149/Watch6Bridge/actions/runs/51239939637/artifacts/17622583877)，109522 字节，SHA-256 `fa493f3c7e949b445ab76237f0ba450789f200943fa10dd21cb02ca2d94b1bcd`；内部 HAP `178dec27007cd6c11ebe1d6dc4b994f187c6821a8fd334626b5f679cb77949e1`，包名、版本 0.1.1-dev、versionCode 2 及校验文件已实际回读核对。
  - 网关源码 `73f6143`，[Actions 51240007496](https://github.com/liu770172149/Watch6Bridge/actions/runs/51240007496) Go vet/race 44 项测试/子测试、HA UI 四种竞态情景、Linux amd64 编译、官方 fnpack 原生 FPK 校验与模拟安装/启动/停止/升级、管理权限/CSRF/配对授权/回滚均成功。未签名 [FPK ZIP 17624151477](https://github.com/liu770172149/Watch6Bridge/actions/runs/51240007496/artifacts/17624151477)，10268105 字节，SHA-256 `54e4796410b125afea61aba0ac013e386b63820bfbd7a311b591617595862804`；内部 `Watch6Gateway-0.1.0-5-x86-unsigned.fpk` SHA-256 `bc907bc560b585cbf1470a1930d31015ab257e4daf48b80f450f9627dc73a19b`，校验、manifest 版本及 x86 ELF 已回读核对。上述 ZIP 均于 2026-12-30 约 11:43 UTC+8 到期。
  - 待 M3：飞牛覆盖升级后切换 HA 地址/Token 并验证下拉；签名 HAP 后真机验证快速点击、长按期间刷新、设置/前后台切换、弱网未决回查、解绑失败提示。CI 平台模拟并非真实手表实测。

### M2 手表端二轮独立审查与修复（0.1.2-dev，2026-12-23）

- 审查基线 `ece812d`，修复提交 `bfb838e`（范围仅 `watchhomeass/watch/` 与 `watchhomeass/tests/`，版本升级至 `0.1.2-dev` / `versionCode 3`）：
  - **P1 修复（未决锁定人工解除）**：`AppController.acknowledgeUnresolvedOperation()` 与 `DashboardView` 二次确认交互支持在网关永久 `404`、记录过期或本地 `pending_operation` 损坏时人工核对设备后清除本机未决记录，绝不自动重发 POST，清除成功后自动刷新仪表盘；存储失败保持锁定。
  - **P2 修复（5 项）**：`showOperationResult` 保留网关持久化错误码提示（`state_mismatch`/`upstream_auth_error`/`provider_unavailable`/`upstream_rejected`/`upstream_read_error`）；`DashboardView` 的 `ForEach` 键剔除 `updatedAt` 避免无状态变更时整表重建；`onBackground()` 停止 `NetworkMonitor`、`onForeground()` 重新挂载以降低后台唤醒；`GatewayClient.sendReadWithRetry` 的 400ms 重试定时器纳入 `cancelAll()` 即时取消；`AppStorage` 同步 `credentialBlocked`，使 `SettingsView` 在凭据阻塞态直接展示“重试清除本机凭据”。
- **CI 与产物验证**：GitHub Actions [51265111763](https://github.com/liu770172149/Watch6Bridge/actions/runs/51265111763) 全部通过：
  - `protocol` job（`158356236955`）：最小权限与隐私静态校验通过；便携协议与控制器回归测试全部通过，控制器断言增至 **97 项**（新增永久 404/损坏记录人工解除、失败码提示、`NetworkMonitor` 前后台启停、400ms 读重试退后台即时取消及 `credentialBlocked` 状态联动用例）。
  - `hap` job（`158356497252`）：官方 Linux CLI `26.0.1.450` / Hvigor `6.26.22` 完整 ArkTS 编译成功（`CompileArkTS 5s796ms`，`BUILD SUCCESSFUL in 10s147ms`，无新增编译警告）。
  - 未签名 [HAP ZIP 17633912175](https://github.com/liu770172149/Watch6Bridge/actions/runs/51265111763/artifacts/17633912175)（`WatchHomeAss-unsigned-bfb838eb0c202d8de45b7162a1d5779831571cb9`，115062 字节，ZIP SHA-256 `077ca90af4e02d24c3f4e5839a639cfd2b7c1887f7d36e574a7ac65e1d889be4`，2026-12-30 14:24 UTC+8 到期）。已实际下载校验内部 `WatchHomeAss-unsigned.hap`（383628 字节，SHA-256 `43631ea9e581e5488b52ed40bfa9d40cef3e60c5264895b072dba5ce8db3e8a1` 与 `SHA256SUMS.txt` 一致，ZIP CRC 完整，包名 `io.github.liu770172149.watchhomeass`，`versionName 0.1.2-dev` / `versionCode 3`，`wearable`，权限严格为 `INTERNET`/`GET_NETWORK_INFO`/`VIBRATE`，含 `ets/modules.abc`）。
- **剩余待真机验收（M3）**：需本地签名并安装至 HUAWEI WATCH 6 实测配对、开关/场景/WOL 实控、断网未决锁定与人工解除、列表刷新滚动稳定性、前后台切换与弱网/eSIM 延迟。


### 2026-12-23 WATCH 6 真机首轮连接验证

源码基线 2c0712e，腕上智控 0.1.2-dev（versionCode 3）。按用户本次指示在 Windows DevEco Studio / HarmonyOS SDK 26.0.1 独立目录完成编译及设备授权签名，签名构建 BUILD SUCCESSFUL in 25s196ms。HAP SHA-256 为 0848905ecabc2a1519ed24b8f38f8fd712c31e253d87804bb105935319f145c3。HDC 确认安装成功、启动成功及版本正确。

- 已验证：用户确认手表应用运行成功、网关连接成功、能读取数据。
- 待验证：开关、场景及 WOL 的实际控制结果，断网未决处理和人工解除，刷新滚动、前后台切换与弱网/eSIM 延迟。本次结果仅覆盖运行、连接和读数据，M3 整体验收仍未完成。
- 本地设备签名与 Profile 保存在独立构建目录，未加入仓库。

### 2026-12-24 腕上智控 0.1.3-dev 真机蓝牙共存选网与桌面图标修复

- **问题现象**：真机开启手机蓝牙连接时，HarmonyOS 将默认网络指向蓝牙共享通道 `wearabledistributednet`，导致手表端 `GET /watch/v1/dashboard` 快速失败（0.3–0.9 秒），且首次未同步成功时界面误显“暂无已授权设备”；另手表应用列表仅显示“腕上智控”文字而无桌面图标。
- **修复内容**（版本升至 `0.1.3-dev` / `versionCode 4`，范围仅 `watchhomeass/watch/` 与 `watchhomeass/tests/`）：
  - `NetworkMonitor.ets`：进程内优先绑定带 `NET_CAPABILITY_VALIDATED` 的 Wi-Fi / 蜂窝直连，双监听默认网与直连网事件，失网或无直连时主动以 `netId = 0` 解绑交回系统默认路由；`AppController.ets` 在配对、测试连接、刷新、未决恢复与解绑前等待 `ensureRoute()`。
  - `GatewayClient.ets`：传输失败日志补充脱敏后的系统数字错误码（不记录地址、Token 或响应体）。
  - `AppController.ets` / `DashboardView.ets`：新增 `hasSyncedOnce` 区分“尚未同步到网关状态”与“暂无已授权设备”。
  - `AppScope` / `entry` 媒体资源：将缺少 `width/height` 的 `app_icon.svg` 替换为 256×256 PNG `app_icon.png`。
  - `watch_controller.test.ts` 与 `PlatformMocks.ts`：补充 `ensureRoute()` 调用顺序与首次同步失败/成功 `hasSyncedOnce` 回归断言。
- **真机与构建验证**：本地独立签名目录编译通过（`BUILD SUCCESSFUL in 20s974ms`，无新增 ArkTS 警告），签名 HAP SHA-256 `17464e4d41b95466385cb1a65cf95e209a722e6869ac5a31f370a162c6e26295`。HDC 安装启动后，用户确认**手机蓝牙开启 + 手表 Wi-Fi 条件下刷新恢复正常**，且手表应用列表**已正常显示图标**。便携测试与未签名 HAP 构建结果待本提交 GitHub Actions 验证；开关/场景/WOL 实控、弱网未决恢复与 eSIM 仍待 M3 验收。

### 2026-12-26 腕上智控 0.1.4-dev 选网生命周期修复

基线 `f7a0055`，只修改腕上智控手表端（versionCode 5）及验证记录，不改变飞牛 FPK、腕上音乐、网关协议或选网优先级。

- P1：系统解绑失败时保留未清理的绑定标记，不把旧网络误报为已回退，后续选路/退出继续尝试；选路失败传递给当前请求，队列仍可继续处理下一次请求。
- P1：前后台、监听回调和异步选路按活动代际管理；后台停止监听后，已经发出的系统绑定调用无法取消，但会由同一串行队列随后的解绑清理，过期任务不再更新界面。绑定中的网络失效也纳入清理；较晚的失网回调不清除已选中的其他网络。
- P2：控制 POST 前先等待选路，再检查操作归属、revision、卡片状态与新鲜度，选路失败或进入后台时不发送；明确未发送才清除本机记录。原已发送未决请求仍仅查询结果；解除配对的路由等待也检查前台和请求代际。
- 验证：按项目约束不修改现有测试，执行 GitHub Actions 便携协议与控制器回归、官方 API 26 HAP 编译。现有平台 mock 不模拟真实 `setAppNet` 的延迟/失败；真机仍需在安全低影响的 HA 灯/开关上复测：蓝牙开启时关开 Wi-Fi、快速切前后台并刷新、切网期间点击一次、后台等待后返回、核对真实设备状态再恢复初态；不能把 CI 成功视为蓝牙独立借网或 eSIM 已通过。
- **CI 记录**：源码提交 `04507be`，[Actions 51910889471](https://github.com/liu770172149/Watch6Bridge/actions/runs/51910889471) 协议和控制器回归（101 项断言）及官方 HAP 编译均成功（7.926 秒，19 个不同 ArkTS 警告位置）。已实际回读 [未签名 HAP ZIP 17897855769](https://github.com/liu770172149/Watch6Bridge/actions/runs/51910889471/artifacts/17897855769)，126100 字节，ZIP SHA-256 `b9b4829ae4d2fb43b0a9b74f8f651ddd955c3f9a8021571a7b7eb5c9a7693281`；内部 HAP 411852 字节，SHA-256 `3539a0d5f9a1e1dd0f6b7f5780d25b5287f1283e6561e11f5071c447e7ad9e56`，核验 ZIP/HAP CRC、SHA256SUMS、包名、0.1.4-dev/versionCode 5；到期 2027-01-02 14:45 UTC+8。真机签名升级、系统选路及实际控制仍待上述验证。

### 2026-12-27 网络回归（基线 beb3d50）

- P1：NetworkMonitor 与 GatewayClient 共用选路和请求队列，取消时跳过排队请求。GET 传输失败后 30 秒内避开失败直连，按现有一次重试预算重新选路。系统默认仍可能指向同一网络。POST、DELETE 不自动重发。
- P2：合并排队选路，补注册缺失监听，忽略晚到的默认网络状态，后台启动不恢复监听，严格检查 IPv6 分组。
- 新增真实 NetworkMonitor 源码模拟边界测试，CI 结果见本提交 Actions。真机待测：仅 IPv6 网关、Wi-Fi 有公网但无 IPv6、切后台取消、动作期间切网并核对操作次数。

### 2026-12-27 控制指令排队复查（基线 e685442）

- P1：AppController.ets 原 708–740 行、GatewayClient.ets 原 113–126 行。在 HTTP 队列出队后、调用 request 前同步检查页面、凭据、revision、卡片和有效期，再标记发出。排队取消或过期时清除未发出记录，已发出但结果未知时仍只查询。
- P2：NetworkMonitor.ets 原 169–175 行，按直连网络 ID 记录冷却时间。自动重试前核对系统默认网络，避免已知故障线路；不拦截手动首次请求。
- 新增排队过期、切后台、两条直连连续失败与系统默认回到故障网络的测试。云端结果见本提交 Actions。待真机核对网关收到的 POST 次数与请求标识。

### 2026-12-29 临时闪卡三端复查（基线 9c50b10）

- [x] 手机 0.1.1-dev。按来源授权，短信开关管控广播与短信应用通知，微信和支付宝分别授权，默认隐藏镜像内容。WorkManager 只接收加密结构化数据，绑定配对设备，联网后最多两次退避补发。自动过期和明确的撤销结果分别处理，允许单独确认仅清除本机。
- [x] 网关 0.1.0-7。邮箱游标按服务器、用户名、INBOX 和 UIDVALIDITY 隔离，每批按顺序处理最多 20 封，成功变更与游标同事务提交，遇错停止并保留进度。旧全局 UID 不可确定归属，首次同步会重读最近 7 天，已手工删除的未来行程可能再次出现。支持多座位、部分退票和检票口更新。闪卡继续由网关内已配对设备共享。
- [x] 手表 0.1.6-dev。确认删除结果和卡片版本，删除与刷新互斥，前台最近过期时间单定时器。新客户端配对声明角色，旧手表协议缺少角色时保持兼容。
- [ ] 真机验收。先升级网关，再升级客户端。复测 ColorOS 后台调度、断网补发、真实 163 邮件与多人退票、代理异常、手表过期和后台切换。新增自动化用例执行结果见对应提交的 GitHub Actions。

### 2026-12-30 闪卡可靠性与交互（基线 c67b1b0）

- [x] 飞牛网关 0.1.0-8。邮箱按行程拆分，持久化结构化队列与 UID 游标，容量不足时按行程等待，异常记录独立处理。只有明确成功且发件地址符合规则的退票才进入退票处理，存疑时保留并提示核对。发件地址匹配不等于邮件身份认证。网关记录事件时间和删除标记，继续共享闪卡。
- [x] Android 0.1.2-dev。列车按北京时间发车后 6 小时过期，缺少时间按当日 23:59 推算，最多保留 16 天。候诊按来源、日期、诊室与号码分组，无号码单独保留。本地提醒按开关立即发送，默认隐藏内容，上传使用独立的加密任务。
- [x] WATCH 6 0.1.7-dev。单击看详情，长按确认销毁。闪卡按需渲染，支持单独手动刷新，不增加后台轮询，不延长设备状态有效期。手机、网页、手表均须携带所见版本才能删除。
- [ ] 先升级网关再升级手机和手表。旧客户端无版本删除将被拒绝。自动化结果见本提交 Actions。待真机验证弱网补发、蓝牙提醒、真实多段行程邮件、旋转表冠阅读及长按操作。

### 2026-12-30 163 邮箱真实 IMAP 搜索与退票措辞修复（0.1.0-9）

- **问题根因**：真实连接 `imap.163.com:993` 排查证实，163 IMAP 对带 `FROM` 条件的 `UID SEARCH`（如 `FROM "12306"` / `FROM "rails.com.cn"`）均返回 `OK` 与空结果而非错误，导致原 `err != nil` 降级分支永不触发；同时高频非 12306 通知邮件会挤占单次 20 封上限，且官方退票正文措辞「成功办理了退票业务」未命中原 `成功办理退票` 正则。
- **最小修复**（飞牛 FPK 升至 `0.1.0-9`，仅改动 `watchhomeass/gateway/` 与 `watchhomeass/fnos/manifest`）：
  - `mail163.go`：`uidSearch12306` 改为直接执行 `UID SEARCH SINCE <date>` 并由本地 `is12306Message(from, subject)` 过滤；拆分邮件头扫描上限（`maxHeaderScanPerSync = 120`）与 12306 正文拉取上限（`maxMailsPerSync = 20`），达到正文上限时停止推进未处理的新 UID；`refundConfirmRE` 扩展 `成功办理了?退票` 以覆盖官方退票措辞。
  - `mail163_test.go`：Mock IMAP 模拟 163 `FROM` 查询静默返回空结果的真实行为，补充超过 20 封非 12306 通知邮件前置时的单轮扫描同步测试，以及官方退票措辞单测。
- **验证**：自动化测试与 FPK 构建结果见本提交 GitHub Actions；飞牛覆盖升级 `0.1.0-9` 后待使用新 12306 行程/退票邮件做实机端到端验收。

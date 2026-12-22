# 飞牛 fnOS 原生 FPK（WATCH 6 Gateway M1 管理界面）

## 安装（无需 SSH）

1. 从 WatchHomeAss gateway CI 下载并解压 **Watch6Gateway-0.1.0-3-x86-unsigned.fpk**，在飞牛应用中心手动安装。已安装 0.1.0-1 / 0.1.0-2 的用户请直接升级，不要先卸载。本包用官方 fnpack 1.3.4 生成未签名调试包；系统若要求签名，使用自己的官方开发者证书，不绕过验证。
2. 安装向导选择存储位置。推荐“飞牛应用数据目录”，随所选存储卷保存在系统的应用数据目录。也可输入已有的 `/volN/...` 自定义父目录（须已通过飞牛授权应用用户写入、非其他用户可写共享路径）。程序创建专用私有 `Watch6Gateway/` 子目录，不修改父目录权限。向导使用官方支持的路径文本框，非文件管理器浏览控件。旧版第一次升级可迁移到自定义位置，原文件保留；后续升级继续使用之前选择的位置。
3. 应用中心启动，在飞牛 **HTTPS 管理入口**打开桌面 WATCH 6 网关图标。仅管理员可打开。状态卡显示网关监听地址、实际持久化目录及运行状态；初装只有本机 127.0.0.1:8765 和只读 CPU/内存/网关状态。
4. 所有正常配置通过界面完成，点击“保存并应用”后服务自动重启。新配置不能启动时恢复旧配置；管理界面仍可用。界面未保存内容不写入磁盘。

## 界面功能

- **网络与反代**：填飞牛实际私网 IP:8765，只填写 Lucky 实际私网 IP（界面自动补全 /32 或 /128）；默认不需要 TLS 证书。如果旧版曾上传证书，勾选“清除现有证书，切换为内网 HTTP”。公网仍由 Lucky 提供 HTTPS。仅在需要时可上传后端 PEM 证书及私钥启用 TLS。
- **Home Assistant**：填写内网 HTTP 地址（例如 `http://192.168.1.20:8123`）或经证书校验的 HTTPS origin（不含路径），以及专用低权限用户长期访问 Token。HTTP 仅允许明确的 RFC1918/ULA 私网 IP 或 loopback，不允许公网上的 HTTP、域名或重定向。点“保存并应用”可执行只读连接校验。更换 HA origin 必须重新输入 Token，原 HA 授权需重新确认。留空地址禁用 HA。Token、私钥不会在配置查询中返回。
- **监控与控制**：增删分组及项目，配置 CPU/内存/网关/指定实际挂载卷磁盘使用率、HA 只读状态、灯光/开关、场景、固定 MAC 和 IPv4 广播 WOL（可选固定 TCP 探测）。风险级别和类型受服务端校验限制，不提供 Docker 或任意脚本。
- **手表设备**：选择明确授权的项目，生成一次性 6 位配对码，查看设备及有效期，修改授权或撤销。控制目标/HA origin 变更会使旧能力授权失效，需管理员明确重新授权。M2 手表端尚未构建。
- **高级选项**：配对码、设备 Token、去重有效期、状态过期及读取超时；端口 8765 固定用于 FPK 服务注册。

## Lucky 示例（地址为占位，请填写实际 IP）

- 飞牛网关监听：`192.168.1.10:8765`；信任代理：`192.168.1.2`（Lucky）。
- Lucky 公网子规则：HTTPS 专属域名，目标 `http://192.168.1.10:8765`，仅反代 `/watch/v1/`，不反代飞牛管理页面。HTTP 公网入口不转发。不要将 8765 直接映射到公网。
- Lucky Web 服务进入定制模式，开启追加客户端协议头，自定义 Header Key 填 `X-Forwarded-Proto`。可信代理应由实际请求生成 `https` 和 `X-Forwarded-For`；不接受客户端冒充或重复协议头。参见 [Lucky 官方 Web 服务文档](https://www.lucky666.cn/docs/modules/web/)。
- 防火墙只允许 Lucky 的实际 IP 访问 8765。网关也校验直接连接来源、可信转发客户端地址以及 HTTP 回源时的 HTTPS 协议声明。Lucky 和飞牛不同主机：不能把其他代理、整个子网或公网源添加为信任代理。
- 内网两段 HTTP 上的设备令牌、配对码、控制数据及 HA Token 未加密，限可信局域网。对公网仍禁止 HTTP，手表端 HTTPS 要求不变。若内网并不可信，可继续启用经证书校验的后端 TLS。

## 数据持久化与安全

`/var/apps/Watch6Gateway/etc/storage.path` 保存所选数据位置。所选目录内 `config.yaml`、UI 上传的证书/私钥/HA Token、SQLite 数据库与配对密钥为持久数据，目录 0700、敏感文件 0600。UI 保存采用原子替换，失败回滚；配置、配对、设备权限和操作记录跨重启/升级保留。旧版通过 CLI 配置的外部 TLS 绝对路径继续引用原文件，建议在 UI 重新上传纳入所选目录。原旧版配置/数据不会被迁移脚本删除。卸载前备份私有数据目录；保留/清除取决于 fnOS 卸载选项，自定义目录也需备份。不要把含凭据的目录公开共享。

飞牛统一网关通过 `/app/Watch6Gateway` 转发至应用 `target/app.sock`，必须由已登录管理员访问；UI 检查官方转发身份 Header 与写操作 CSRF。UI 和管理员 CLI 使用独立 0600 Unix Socket，普通本地用户不能直连伪造 Header；真实 fnOS 的代理进程必须可访问该 Socket（root/包用户），不为兼容性降级到 0666。公网手表服务只负责设备 Token API，不挂载管理路由。使用飞牛 HTTPS 管理入口；禁止将管理页面暴露到公网。

高级故障诊断仍可用 `/var/apps/Watch6Gateway/target/bin/watch-gateway-admin status`，不是日常配置的必要步骤。管理界面启动不依赖手表端口可用，若地址/证书/端口冲突可在界面修正或重启。

## CI 与验收

由 GitHub Actions 执行 Go vet/race、JS 语法检查、Linux amd64 编译、真实二进制私网 HTTP 入站与 HTTPS 协议声明验证、HA HTTP fixture、模拟 fnOS 生命周期、UI API 管理权限与 CSRF、配对授权、配置持久化与启动失败回滚，并构建/静态校验 FPK。模拟 fnOS 验证不等同于实机应用中心、统一网关 Header/Socket 权限或 Lucky/HA/WATCH 6 真机验收。官方 fnpack 固定下载 SHA 来自两次官方 HTTPS 下载比较，非厂商签名，支持成对的官方 URL/SHA 覆盖。

官方参考：[统一网关](https://developer.fnnas.com/docs/core-concepts/gateway-registration/)、[安装向导](https://developer.fnnas.com/docs/core-concepts/wizard/)、[应用入口](https://developer.fnnas.com/docs/core-concepts/app-entry/)。

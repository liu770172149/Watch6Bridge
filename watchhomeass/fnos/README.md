# 飞牛 fnOS 原生 FPK（WATCH 6 Gateway M1）

## 安装与配置

从 WatchHomeAss gateway CI 的 M1 fnOS x86 artifact 下载 FPK。FPK 版本为 `0.1.0-1`（fnpack 要求数字修订后缀，应用仍属开发测试阶段）。官方 fnpack 1.3.4 用 `--nosign` 生成调试包，不是商店发布包。若应用中心要求可信开发者签名，请使用你自己的官方开发者证书重新打包；不绕过签名验证。尚未在目标 fnOS 真机安装，系统版本适配待验收。

1. 在应用中心手动安装 `Watch6Gateway-0.1.0-1-x86-unsigned.fpk`；应用启动、停止、状态由应用中心管理。初装不对局域网开放，仅监听 127.0.0.1:8765，只读 CPU/内存/网关状态。没有预置 HA 地址凭据、WOL 目标或控制权限。
2. SSH 登录飞牛管理员环境。官方稳定应用链接：`/var/apps/Watch6Gateway/etc`（配置），`/var/apps/Watch6Gateway/target`（程序），`/var/apps/Watch6Gateway/var/watch-gateway`（私有运行数据）。不硬编码存储卷位置。以包运行用户权限维护 `etc/config.yaml`；参考 `target/config.yaml.example`。HA Token 文件与 TLS 私钥仅包用户读写（0600），不复制到 Git 或发给他人。HA 需明确配置 HTTPS origin 与专用低权限 Token；V1 不接受明文 HA URL。
3. Lucky 在另一台系统：在 config.yaml 设置 `listen: "<飞牛私网IP>:8765"`，`tls_cert`、`tls_key` 为飞牛后端 TLS 绝对路径，`trusted_proxies` 仅配置 Lucky 私网 IP/32。防火墙限制 8765 仅 Lucky IP。配置 LB/Lucky HTTPS 上游证书校验（证书 SAN 匹配上游名）；不关闭验证。如果 Lucky 不能验证后端 TLS，则先不发布公网访问。公网只反代 /watch/v1/ 白名单接口，转发可信 XFF，不公开 socket 或 NAS/HA 管理入口。
4. 应用中心停止/启动（监听或 HA origin 变更必须重启）；管理员 CLI 用 `/var/apps/Watch6Gateway/target/bin/watch-gateway-admin config-check --port 8765`，运行后用 `... status`。CLI 本机管理员生成六位配对码：`... pair-create --items cpu,mem,gateway`；配置 HA 后仅授权确认过的实体 ID，通过 `... grant --device <id> --items cpu,study_light` 更新授权。
5. M2 尚无手表 HAP。先在本机/受控 HTTPS 测试 health、配对、只读 dashboard 与 revoke；真实 HA 动作须选择明确、低风险测试设备并验证状态。真实 WOL 仅固定配置目标，禁止随意试发。

升级脚本停止服务并保留配置和 SQLite 数据路径，不自动删除外部数据；卸载前自行备份 etc 与 var 中应用私有资料，fnOS 系统实际卸载保留选项待实机确认。配置变更采用校验后重启/管理员 reload，错误不应开放端口。

## CI

官方 fnpack 1.3.4 Linux amd64 从飞牛官方 HTTPS 下载链接获取，CI 按从官方 HTTPS 两次下载并比较得到的 SHA-256 固定值验证。官方未提供独立校验文件，不能将该值说成厂商签名。可用 FNPACK_URL/FNPACK_SHA256 的成对官方值覆盖。规范见 [fnOS 官方开发指南](https://developer.fnnas.com/docs/cli/fnpack) 与 [开发参考](https://github.com/FNOSP/fnos-developer-skill)。

CI 在模拟 fnOS 环境的非 root Linux runner 执行真实二进制及应用生命周期脚本、生成并校验 FPK，但不等同于 fnOS 应用中心实机安装验证。

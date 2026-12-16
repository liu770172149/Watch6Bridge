# 局域网通信协议草案 v1

本草案用于 M1 模拟服务和 M3 手机服务对齐。尚无可调用的服务。设备仅在可互访的局域网内使用 HTTPS。

## 配对与授权

手机显示当前服务地址、证书 SHA-256 指纹和一次性配对码。手表在提交配对码前须核对证书身份。M1 先验证真机网络库能否安全完成首次信任和后续校验。指纹发生变化时停止同步，要求重新配对。无法验证时只用脱敏样例做离线 UI 测试，不发送真实数据。

| 请求 | 行为 |
|---|---|
| GET /api/v1/health | 仅返回服务可用性，不含设备或活动信息 |
| POST /api/v1/pair | 提交一次性配对码，由手机确认绑定后签发仅供该手表使用的令牌 |
| GET /api/v1/activities | 返回完整活动快照，空列表表示没有活动 |
| GET /api/v1/activities/{id} | 返回单条活动，已结束或不存在返回 404 |
| DELETE /api/v1/pair | 使绑定和令牌失效，清除客户端缓存 |

业务请求和解除配对请求在 Authorization 请求头中携带 Bearer 令牌。缺少有效凭据时返回 401。每次只允许一个绑定，换表前先在手机上解除旧绑定。令牌不写入 URL 或日志。

## 完整快照示例

```json
{
  "activities": [
    {"id":"d1","type":"delivery","source":"meituan","title":"美团外卖","status":"骑手正在配送","remainingMinutes":5,"progress":80,"updatedAt":1797408000000},
    {"id":"n1","type":"navigation","source":"amap","title":"导航","status":"前方右转","distanceMeters":300,"road":"示例路","updatedAt":1797408000000},
    {"id":"t1","type":"task","source":"manual","title":"文件同步","status":"进行中","progress":35,"updatedAt":1797408000000}
  ]
}
```

活动 ID 在一次业务生命周期内保持不变。updatedAt 为 Unix 毫秒时间，progress 为 0 至 100 的百分数。剩余分钟数、距离、道路和进度只在有可靠数据时发送。标题与状态取自结构化字段，禁止直接复制整条通知或携带取餐码、验证码。

只有成功解析的完整快照可以移除缺失的卡片。请求超时、服务错误、响应损坏均显示同步异常，不当作空列表。鉴权失效时停止业务轮询并隐藏旧卡片。

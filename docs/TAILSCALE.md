# 固定域名：Tailscale Funnel 为什么这么配

## 为什么不用 cloudflared 的 quick tunnel

`cloudflared tunnel --url http://127.0.0.1:8787` 三十秒就能拿到
`https://<随机词>.trycloudflare.com`，**没有 uptime 承诺**，而且：

- 每次进程重启域名都变 → Gemini / Claude 里配置的 MCP 地址随之失效
- 免费隧道有并发与流量限制
- 换域名会让已签发的 OAuth 令牌作废（见下）

所以本套件的策略是：**Funnel 做正式入口，cloudflared 只做兜底**（Funnel 挂了临时顶一下）。

## 架构

```
公网 ──HTTPS──▶ tailscaled (Windows 服务，开机自启)
                     │  Funnel 配置持久化在 tailscaled 状态里
                     ▼
             127.0.0.1:8787  (GemBridge，由计划任务保活)
```

两条独立保活链，互不依赖：

- `LAGK-Task-Gateway`（AtLogOn）→ 拉起网关
- `Tailscale` 服务（Auto）→ 维持域名与隧道

## 三个一次性前置

1. **登录一次**（每台机器一次）

   ```powershell
   & 'C:\Program Files\Tailscale\tailscale.exe' up --accept-dns=false
   ```
   会打印 `https://login.tailscale.com/a/xxxx`，浏览器打开授权即可。

2. **启用 Funnel**（每个 tailnet 一次）

   ```powershell
   & 'C:\Program Files\Tailscale\tailscale.exe' funnel --bg 8787
   ```
   若输出 `Funnel is not enabled on your tailnet`，按提示打开
   `https://login.tailscale.com/f/funnel?node=<nodeid>` 点启用。这一步只能在浏览器里做，CLI 无权开。

3. **写回地址**（脚本自动做）

   ```powershell
   # 把 https://<node>.ts.net 持久化到 gateway.env，否则 /ui 与 doctor --live 仍显示旧地址
   POST http://127.0.0.1:8787/_local/api/runtime-url
   {"public_url":"https://<node>.ts.net","persist":true}
   ```

## 为什么 Funnel 而不只是 Serve

| | `tailscale serve` | `tailscale funnel` |
|---|---|---|
| 可访问范围 | 仅 tailnet 内设备 | 整个互联网 |
| 适用 | 自己几台设备互连 | 云端 AI（Gemini / Claude）回调你的机器 |
| 端口 | 任意 | 仅 443 / 8443 / 10000 |

云端 MCP 客户端不在你的 tailnet 里，所以必须 Funnel。

## 排障

| 现象 | 原因 | 处理 |
|---|---|---|
| 命令挂住无输出 | 输出被管道块缓冲，提示句被吞 | `*> $env:TEMP\f.log` 落盘再 `Get-Content` |
| 公网 502 / 超时 | 网关没起（计划任务没触发），或 Funnel 指向的端口没监听 | `manage.ps1 -Action status` 看 `/health` |
| 域名突然变了 | 执行过 `tailscale logout` 或换了 tailnet | 重新 `up` + `funnel --bg`，并重新写回地址 |
| `funnel status` 空 | `--bg` 没成功，通常是第 2 步没做 | 重跑 `funnel --bg 8787` 并读日志 |
| 手机能连、Gemini 不能 | 云端走了不同出口，或 ACL 未授权 funnel 属性 | 检查 tailnet ACL 的 `nodeAttrs: funnel` |

## 关闭

```powershell
& 'C:\Program Files\Tailscale\tailscale.exe' funnel --https=443 off
```

只关 Funnel，不影响 `tailscaled` 服务本身与你的私有网络。

# 发布前 checklist

按顺序做完再 push。

## 1. 替换占位符

```powershell
# 仓库 slug（README 里三处 https://github.com/<YOURNAME>/...）
(Get-Content README.md -Raw) -replace '<YOURNAME>', '你的GitHub用户名' | Set-Content README.md -Encoding utf8
```

再检查一遍：

```powershell
Select-String -Path README.md,docs\*.md -Pattern 'YOURNAME'
```

## 2. 别把本机私密数据带进仓库

```powershell
# 这些绝不能出现在仓库里
Test-Path "$env:USERPROFILE\.local-agent-gateway\gateway.env"   # token 在这里，仓库里不应有任何副本
Select-String -Path .\* -Pattern 'TASK_GATEWAY_TOKEN=[0-9a-f]{16,}' -ErrorAction SilentlyContinue
Select-String -Path .\* -Pattern 'ts\.net|trycloudflare\.com' -ErrorAction SilentlyContinue
```

`*.ts.net` / `trycloudflare.com` 出现在**文档示例**里没问题，出现在脚本硬编码里就要改成参数。

## 3. 建仓库并推送

```powershell
git init
git add .
git commit -m "feat: GemBridge Windows Kit - one-click installer for a persistent MCP gateway on Windows"

# 方式一：GitHub CLI（推荐）
winget install --id GitHub.cli -e
gh auth login
gh repo create gembridge-windows-kit --public --source=. --push `
  --description "One-click, reboot-proof Windows installer for the GemBridge MCP gateway (isolated venv + Tailscale Funnel + task-scheduler autostart)"

# 方式二：先建空仓库再推
git remote add origin https://github.com/<你的用户名>/gembridge-windows-kit.git
git branch -M main
git push -u origin main
```

## 4. 仓库设置

- Description 用上面那句英文（英文检索命中率更高）
- Topics：`mcp` `model-context-protocol` `gemini` `windows` `powershell` `tailscale` `cloudflared` `ai-tools` `installer`
- 勾选 Issues / Discussions
- Releases 打 `v1.0.0`，正文可直接粘下面这段

```markdown
## v1.0.0

首个可用版本。把 GemBridge 在 Windows 上装成常驻服务，解决四个真实问题：

- **依赖互斥**：独立 venv，不再把全局 starlette 从 1.10 降到 0.52 而废掉 fastapi
- **模块撞名**：`gateway` 这个顶层名不再污染全局 site-packages
- **域名会变**：Tailscale Funnel 提供永久 `https://<node>.ts.net`，并写回配置
- **cmd 吞行**：`.bat` 纯 ASCII，中文全部放 UTF-8 BOM 的 `.ps1`

包含：`install.ps1`（幂等/可 DryRun）、`manage.ps1`（菜单 + 非交互 Action）、
`uninstall.ps1`（默认预演）、四篇排障与 SOP 文档、CI 语法检查。
```

## 5. 发布后自测（在干净机器上）

1. `git clone` 到 `D:\tmp` 之类全新路径
2. `.\install.ps1 -DryRun` 应全程 `[DRY]` 且不报错
3. 正式跑一遍，确认打印出 `MCP Endpoint`
4. 重启电脑，确认登录后 `/health` 200 且域名不变
5. `.\uninstall.ps1` 预演 → `-Yes` 实删 → `where gembridge` 应找不到

---

## 维护提醒

上游版本升级时，只需确认这几处没变：

| 依赖的上游行为 | 出现位置 |
|---|---|
| `gembridge up/stop/restart/status/doctor --live/service install/pair/ui` | install.ps1、manage.ps1 |
| `~/.local-agent-gateway/gateway.env` 里的 `TASK_GATEWAY_TOKEN` / `TASK_GATEWAY_PUBLIC_URL` / `TASK_GATEWAY_WORKSPACE_ROOT` | install.ps1、manage.ps1 |
| `POST /_local/api/runtime-url {"public_url","persist"}` | install.ps1 |
| 计划任务名 `LAGK-Task-Gateway` | manage.ps1、uninstall.ps1 |
| `gateway/session_sync.py` 子命令 | docs/HANDOFF-SOP.md |

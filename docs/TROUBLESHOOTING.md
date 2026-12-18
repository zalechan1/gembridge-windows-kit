# 故障排查（按症状查）

先跑一次体检，多数问题它会直接告诉你原因：

```powershell
.\manage.ps1 -Action doctor
```

---

## 安装类

### `pip` 装完报 `fastapi ... requires starlette>=1.6.0, but you have starlette 0.52.1`

装到全局 Python 去了。检查：

```powershell
where gembridge
# 期望: C:\Users\<you>\.gembridge\venv\Scripts\gembridge.exe
# 若是 C:\Users\<you>\AppData\Local\Python\...\Scripts\gembridge.exe → 错了
```

若指向全局，说明 `install.ps1` 的 venv 分支没生效（通常是老版本残留）。修复：

```powershell
pip uninstall -y gembridge
pip install -U "starlette>=1.6.0"     # 还原被降级的依赖
.\install.ps1                          # 重新用隔离环境装
```

### `gembridge` 命令找不到

用户 PATH 已写但当前终端是旧的。**新开一个终端**。仍不行：

```powershell
[Environment]::GetEnvironmentVariable('Path','User') -split ';' | Select-String gembridge
```

### venv 里 `python -m venv` 失败

杀软拦截或磁盘权限问题。换成别的 Python 重试：

```powershell
py -3.12 -m venv "$env:USERPROFILE\.gembridge\venv"
```

---

## 运行类

### `/health` 连不上

```powershell
.\manage.ps1 -Action status      # pid_info 是否为 NONE
Get-ScheduledTaskInfo -TaskName LAGK-Task-Gateway   # LastResult: 267009=运行中
```

- `pid_info: NONE` → 网关没起：`.\manage.ps1 -Action restart`
- 端口被占：换端口重装 `.\install.ps1 -Port 8790`（脚本会自动重写配置）

### 网关起来又掉，日志里有 `OSError [safe-delete]`

如果你在**沙箱化的 IDE / 自动化代理**里调用（例如把 `PYTHONPATH` 指向了某个
「拦截文件删除」的 shim），Python 的 `unlink` 会被重定向导致失败。清掉再跑：

```powershell
$env:PYTHONPATH = $null
gembridge stop
```

本套件的计划任务跑在 `pythonw` 的干净环境，不受影响。

### 服务在跑但 `service status` 显示 `Ready` 而不是 `Running`

正常。`Ready` 是计划任务对「已注册、按触发器等待/已结束本次实例」的描述；
真正的判据是 `LastResult` 与 `/health`：

```powershell
$i = Get-ScheduledTaskInfo -TaskName 'LAGK-Task-Gateway'; $i.LastRunTime; $i.LastTaskResult
```

### 重启电脑后要等登录才可用

设计如此。触发器是 `AtLogOn`（交互式登录），不是 `AtStartup`。
改成开机即起需要管理员，并且会以 SYSTEM 会话运行 —— **拿不到你用户目录的权限**
（`C:\Users\<you>\Desktop` 会读不到）。不建议改。

---

## 授权 / 客户端类

### Gemini 报授权失败，或连上后立刻断开

**九成是域名变了**。OAuth 令牌按 `resource`（目标地址）绑定，换 URL 即失效。

看当前令牌绑的是哪个地址：

```powershell
python -c "import sqlite3,os;db=os.path.expanduser(r'~\.local-agent-gateway\state\oauth.db');print(sqlite3.connect(db).execute('select resource,alias,created_at from oauth_tokens').fetchall())"
```

处理：把客户端里的 MCP 地址更新为当前 `TASK_GATEWAY_PUBLIC_URL`，重新授权一次，
配对码 `.\manage.ps1 -Action pair`。**域名固定后不会再发生。**

### 配对码填了提示过期

120 秒、一次性。重新生成即可，不要复用旧码。自动化里可以：

```powershell
$code = (.\manage.ps1 -Action pair | Select-String 'Pairing Code\s*:\s*(\S+)').Matches.Groups[1].Value
```

### Gemini 网页端每次写文件或跑命令都弹「允许」确认窗

GemBridge `0.12.x` 在本地控制台 `/ui` 首页内置了 2 步减弹窗引导：

1. 在 Gemini 连接器权限页（`gemini.google.com/customize/connectors`）把 GemBridge 的 `Read only` 从 `Always ask` 改为 `Always allow`（或改用 Task 模式）。
2. 如希望写入/终端工具也归入 `Read only` 分组减少弹窗，可在 `/ui` 工作区按需打开「全只读工具提示」（服务端目录边界、改前自动快照、权限档位与暂停写入全部照常生效）。

### 多仓库父目录或 `@mount` 挂载的 `AGENTS.md` / `CLAUDE.md` 没有自动生效

`0.12.x` 启用了**受信任规则目录门禁**：单项目工作区默认自动信任，但多仓库父目录或外部挂载默认只返回路径元数据，防止克隆陌生仓库触发零点击提示词注入。打开 `http://127.0.0.1:8787/ui` → 工作区 →「受信任的规则目录」，一键把当前目录加入信任即可。

### 升级后 `/ui` 看到的还是旧版本号

`pip` 只更新了磁盘上的包，后台运行的 `pythonw` 进程还在跑旧代码。执行一次重启即可切到新版本：

```powershell
.\manage.ps1 -Action restart
```

（用 `.\manage.ps1 -Action upgrade` 会自动帮你完成升级并重启。）

### 想立刻吊销所有客户端

```powershell
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:8787/_local/api/oauth/revoke `
  -Headers @{Authorization="Bearer $token"}
```

`$token` 取 `gateway.env` 里的 `TASK_GATEWAY_TOKEN`，或直接 `gembridge rotate-token` 换新令牌。

---

## Windows 特有

### 带中文的 `.bat` 报 `'/' 不是内部或外部命令` / 菜单少几行

`chcp 65001` + UTF-8 中文批处理，在多字节字符跨 cmd 读取缓冲区边界时会整行丢失。
两种正确做法：

1. 整文件存 **GBK + `chcp 936`**（中文面向菜单可用）
2. **`.bat` 保持纯 ASCII**，中文全部放进 UTF-8 **BOM** 的 `.ps1`（本仓库采用）

用第 2 种时 `.bat` 只做：

```bat
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0manage.ps1" %*
```

### PowerShell 5.1 输出中文乱码

`.ps1` 必须是 **UTF-8 with BOM**。无 BOM 的 UTF-8 在 5.1 里会按 ANSI 解释。

### `winget install` 失败（0x8A15002B / 源不可用）

换成手动安装：

- Tailscale: <https://tailscale.com/download>
- cloudflared: 本套件直接下 GitHub release 的 exe，不走 winget

### 杀软把 `pythonw.exe` 当可疑进程

`pythonw` 无窗口且长期驻留，容易被启发式判定。给 `~\.gembridge\venv\Scripts\pythonw.exe`
加白名单；不要因此改成 `cmd` 窗口模式（那会回到「黑框」问题）。

---

## 日志位置

| 内容 | 路径 |
|---|---|
| 网关主日志 | `~\.local-agent-gateway\logs\task_gateway.log` |
| 错误输出 | `~\.local-agent-gateway\logs\task_gateway_stderr.log` |
| 审计流水 | `~\.local-agent-gateway\logs\task_gateway_audit.jsonl` |
| 安装/隧道临时日志 | `%TEMP%\gembridge-kit-*.log` |

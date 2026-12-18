# GemBridge Windows Kit

> 把 [GemBridge](https://github.com/mingzi206-gh/GemBridge) 在 Windows 上装成「装得干净、开机自起、域名固定、崩了自愈」的常驻 MCP 网关。

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform: Windows](https://img.shields.io/badge/Platform-Windows%2010%2F11-0078D4.svg)](#前置要求)
[![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE.svg)](#前置要求)
[![Upstream](https://img.shields.io/badge/upstream-gembridge%200.12.x-8A2BE2.svg)](https://github.com/mingzi206-gh/GemBridge)

本项目**不包含也不复制**上游源码，只提供 Windows 侧的安装编排、运维脚本与踩坑文档。上游是 MIT 许可，作者是 [@mingzi206](https://github.com/mingzi206-gh)。

---

## 一句话

官方安装是 `pip install gembridge`。在真实 Windows 上你会撞到四个问题，这个项目就是替你解决它们：

| 你一定会撞到的问题 | 现象 | 本套件的处理 |
|---|---|---|
| **依赖互斥** | `gembridge` 钉 `starlette<1.0`，而很多环境里 `fastapi` 需要 `starlette>=1.6`。直接装全局会把 starlette 从 `1.10.0` 降到 `0.52.1`，`pip` 警告 `fastapi is incompatible`，你其它 FastAPI 项目当场报废 | 全程装在独立 venv `~\.gembridge\venv`，全局 Python 一个包都不动 |
| **模块名撞车** | 上游顶层模块叫 `gateway`——极常见的名字。装进全局 site-packages，迟早和别的项目抢 `import gateway` | 同上，venv 天然隔离 |
| **域名会变** | `cloudflared` 免账号隧道每次重启给一个新的 `xxx.trycloudflare.com`。Gemini 里配好的地址，重启即失效 | 用 Tailscale Funnel 拿永久 `https://<node>.ts.net`，并写回 `TASK_GATEWAY_PUBLIC_URL` |
| **cmd 吞行** | 带中文的 `.bat` + `chcp 65001`，多字节字符跨 cmd 读取缓冲区边界时整行被吃掉，报 `'/' 不是内部或外部命令` | `.bat` 保持纯 ASCII，只做转发；所有中文 UI 放进 UTF-8 BOM 的 `.ps1` |

附带解决：无窗口开机自启（计划任务 + `pythonw`）、进程崩溃自愈（守护进程重拉）、一键体检、干净卸载。

---

## 前置要求

- Windows 10 1809+ / Windows 11
- Windows PowerShell 5.1（系统自带）或 PowerShell 7+
- Python 3.11+（没有的话脚本会用 `winget` 装 3.12）
- **不需要管理员权限**。只有 Tailscale 的 MSI 会请求一次提权；你也可以先自己装好 Tailscale 再运行

---

## 快速开始

```powershell
git clone https://github.com/zalechan1/gembridge-windows-kit.git
cd gembridge-windows-kit

# 先预演，看清它会做什么
powershell -ExecutionPolicy Bypass -File .\install.ps1 -DryRun

# 正式安装（默认把桌面作为工作目录，权限档位 power）
powershell -ExecutionPolicy Bypass -File .\install.ps1

# 进阶：指定工作目录 + 权限档位 + 额外只读挂载 + 自有反代/Cloudflare Named Tunnel 固定域名
powershell -ExecutionPolicy Bypass -File .\install.ps1 `
  -Workspace D:\code `
  -SecurityProfile standard `
  -ExtraRoots "docs:ro=D:\docs;libs=D:\libs" `
  -PublicUrl https://mcp.example.com
```

装完会打印类似：

```
  ============================================================
  MCP Endpoint : https://desktop-xxxx.tailxxxx.ts.net/mcp
  Local Console: http://127.0.0.1:8787/ui
  Workspace    : C:\Users\you\Desktop
  ============================================================
```

把 `MCP Endpoint` 填进 Gemini 的「自定义 MCP」，授权页弹出时生成配对码：

```powershell
.\manage.ps1 -Action pair
```

> **配对码 120 秒有效、一次性。** 过期就再生成一个，不要干等。

---

## 它到底做了什么

`install.ps1` 是**幂等**的：重复运行只会补齐缺失的步骤。

| 步骤 | 动作 | 幂等判断 |
|---|---|---|
| 0 | 检查工作目录、系统版本、权限 | 目录不存在则退出 |
| 1 | 解析 Python 3.11+（`py -3` → `python` → 常见路径），缺失则 `winget` 装 3.12 | 版本低于 3.11 视为无效 |
| 2 | 创建隔离 venv `~\.gembridge\venv` | 已存在则跳过 |
| 3 | `pip install -U "gembridge[office]"` | 装完校验 `gembridge --version` |
| 4 | 把 `venv\Scripts` 与 `bin` **追加**到用户 PATH | 已存在则不重复写 |
| 5 | 下载 `cloudflared.exe` 到 `~\gembridge\bin`（备用隧道） | 已存在且 >10MB 则跳过 |
| 6 | 初始化网关 → `service install` → `restart` → 轮询 `/health` | 配置已存在则复用 |
| 7 | Tailscale：未装则装 → 未登录则拉起登录并打印授权链接 → `funnel --bg 8787` → 写回公网地址 | 已在登录态则跳过 |
| 8 | 验收：本地 `/health`、公网 `/health`、`doctor --live` | 只读，不改状态 |

PATH 为什么是**追加**而不是前置：保证 `python` 仍解析到你原来的解释器，只有 `gembridge` 落到隔离环境。前置会把所有科学计算环境悄悄换掉，是很多「装完 Python 就炸」事故的根因。

---

## 架构

```mermaid
flowchart LR
    A["Gemini / Claude<br/>（云端 MCP 客户端）"] -->|"HTTPS + OAuth 2.1"| B["Tailscale Funnel<br/>https://node.ts.net"]
    B -->|"proxy → 127.0.0.1:8787"| C["GemBridge 网关<br/>/mcp  /health"]
    C --> D["本地控制台 /ui<br/>（公网 404，仅回环）"]
    C --> E["工作目录<br/>文件 / office / shell"]
    F["计划任务 LAGK-Task-Gateway<br/>AtLogOn · pythonw · 自愈"] -->|"守护"| C
    G["Tailscale 服务<br/>开机自启"] -->|"维持"| B
    H["cloudflared.exe<br/>（备用临时隧道）"] -.->|"可选"| C
```

两条链路互相独立：**网关**由计划任务保活，**域名**由 Tailscale 服务保活。所以「电脑重启后地址还在、服务自己起来」。

---

## 目录结构

```
gembridge-windows-kit/
├── install.ps1             # 一键安装（幂等，支持 -DryRun）
├── manage.ps1              # 管理控制台（菜单 + 非交互 -Action）
├── manage.bat              # 纯 ASCII 转发器，双击即用
├── uninstall.ps1           # 卸载（默认预演，-Yes 才真删）
├── scripts/
│   ├── publish.ps1         # 发布助手：替换占位符 + gh repo create + push
│   └── normalize-encoding.py  # 编码规范化（.ps1 加 BOM、.bat 保持 ASCII）
├── docs/
│   ├── TAILSCALE.md        # 固定域名：Funnel 原理与排障
│   ├── TROUBLESHOOTING.md  # 按症状查的故障表
│   ├── HANDOFF-SOP.md      # 多账号额度轮换 + 跨端接力话术
│   └── PUBLISH.md          # 发布前 checklist（改名、徽章、Release 正文）
├── .github/workflows/ci.yml
└── LICENSE / NOTICE.md
```

---

## 命令参考

```powershell
# 交互菜单（双击 manage.bat 等价）
.\manage.ps1

# 非交互
.\manage.ps1 -Action status          # 运行状态 + 地址
.\manage.ps1 -Action upgrade         # 一键升级隔离环境中的 gembridge[office] 并自动重启
.\manage.ps1 -Action upgrade -PinVersion 0.12.4   # 升级或回退到指定版本
.\manage.ps1 -Action version         # 对比当前版本与 PyPI 最新版本
.\manage.ps1 -Action doctor          # 环境体检 --live
.\manage.ps1 -Action pair            # 2 分钟配对码
.\manage.ps1 -Action ui              # 打开本地控制台
.\manage.ps1 -Action token           # 复制网关 Token 到剪贴板（不打印）
.\manage.ps1 -Action restart|stop
.\manage.ps1 -Action service-install # 注册开机自启
.\manage.ps1 -Action service-remove  # 取消开机自启
.\manage.ps1 -Action funnel          # Funnel 状态
.\manage.ps1 -Action logs            # 最近 40 行 stdout / stderr 日志
```

### `install.ps1` 常用参数

| 参数 | 默认值 | 说明 |
|---|---|---|
| `-Workspace` | `~\Desktop` | 暴露给 MCP 的主工作目录 |
| `-SecurityProfile` | `power` | 权限档位：`power` / `standard` / `read-only` |
| `-ExtraRoots` | 空 | 额外命名挂载，如 `'docs:ro=D:\docs;libs=D:\libs'` |
| `-PublicUrl` | 空 | 自有反代或 Cloudflare Named Tunnel 的固定 HTTPS 地址（传入后自动跳过 Tailscale） |
| `-TunnelProtocol` | `http2` | `cloudflared` 传输协议：`http2`（国内推荐）/ `quic` / `auto` |
| `-PinVersion` | 空 | 锁定安装特定版本的 `gembridge`（如 `0.12.4`） |
| `-DryRun` | 关 | 预演模式，只打印不改动系统 |

### GemBridge `0.12.x` 装完顺手配两件事（在 `/ui` 控制台）

1. **减少 Gemini 网页端重复「允许」弹窗**：打开 `http://127.0.0.1:8787/ui`，按首页的「2 步减弹窗引导」在 Gemini 连接器页将 `Read only` 设为 `Always allow`，按需在工作区开启「全只读工具提示」（服务端目录边界、改前快照、权限档位依然 100% 生效）。
2. **上下文规则与虚拟技能（`@skill:`）**：在 `/ui` 工作区可开启自动加载 `AGENTS.md` / `CLAUDE.md` / `GEMINI.md`，并把常用多仓父目录一键加入「受信任规则目录」，或勾选本机 `SKILL.md` 目录以只读虚拟路径暴露给网页端 AI。

PATH 生效后，也可以直接用上游 CLI：

```powershell
gembridge status
gembridge doctor --live
gembridge up --workspace D:\code --open
```

### 作为作者发布这个仓库

```powershell
winget install --id GitHub.cli -e
gh auth login
.\scripts\publish.ps1            # 预演
.\scripts\publish.ps1 -Yes       # 真发布：填占位符 + 建仓库 + push
```

---

## 安全模型（装完默认就是这套）

| 面 | 默认行为 |
|---|---|
| 公网暴露面 | 只有 `/mcp`（需 OAuth 2.1 或 Bearer）与 `/health`（只回 `{"ok":true}`） |
| 本地控制台 | `/ui`、`/_local/api/*` 在公网**一律 404**，仅 `127.0.0.1` 可访问 |
| 令牌 | 64 位十六进制，存 `gateway.env`（属主 ACL），`gembridge token` 只复制到剪贴板不打印 |
| 权限档位 | `read-only` < `standard` < `power`，安装默认 `power`（允许 shell）。生产环境建议改 `standard` |
| 受保护文件 | `AGENTS.md` / `ACTIVE_SESSIONS.md` / `CLAUDE.md` 在策略层被保护，工具默认不改写 |
| 工作目录 | 只暴露指定目录，跨出边界的路径被策略拒绝 |

想让 AI 只读不给写：

```powershell
gembridge up --workspace D:\docs --read-only
```

---

## 验收基线

装完后 `doctor --live` 应该是干净的一屏（这份来自真实装机）：

```
[PASS] runtime.python             Python 3.14.4 (...\.gembridge\venv\Scripts\python.exe)
[PASS] runtime.dependencies       starlette 0.52.1, uvicorn 0.56.0
[PASS] config.home_and_env        Found ...\gateway.env with owner-only ACL
[PASS] config.token               TASK_GATEWAY_TOKEN valid (length=64, distinct=16)
[PASS] config.workspace           Workspace valid: C:\Users\you\Desktop
[PASS] network.port_and_local_api GemBridge running on 127.0.0.1:8787 (/health 200, profile=POWER, tools=26)
[PASS] tunnel.readiness           cloudflared ready
[PASS] toolchain.local            git & rg available
[PASS] state.integrity            oauth.db=ok, task_jobs.db=ok
[PASS] tunnel.live_probe          GET https://<node>.ts.net/health -> HTTP 200
----------------------------------------------------------------
Summary: 10 passed, 0 warnings, 0 failed
```

`tunnel.live_probe` 是唯一的 WARN 来源：没配固定域名时它一定黄，别当成故障。

---

## 常见问题

完整表见 [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)，这里列最费时间的四个：

**① 换了域名后 Gemini 报授权失败**
OAuth 令牌按 `resource`（目标地址）绑定。换 URL 后旧令牌的 audience 对不上，**必须重新授权一次**。想看证据：

```powershell
python -c "import sqlite3;print(sqlite3.connect(r'%USERPROFILE%\.local-agent-gateway\state\oauth.db').execute('select resource,alias from oauth_tokens').fetchall())"
```

**② `tailscale funnel` 挂住没输出**
输出经管道时被块缓冲，`Funnel is not enabled on your tailnet` 那句被吞了。永远重定向到文件再看：

```powershell
& 'C:\Program Files\Tailscale\tailscale.exe' funnel --bg 8787 *> $env:TEMP\f.log; Get-Content $env:TEMP\f.log
```

**③ 批处理中文变乱码 / 行被吞**
不要写 `chcp 65001` + UTF-8 中文 `.bat`。本仓库的做法：`.bat` 纯 ASCII 转发，中文全部在 UTF-8 **BOM** 的 `.ps1` 里。

**④ `pip` 装完提示 `fastapi ... incompatible`**
说明装到全局去了。检查 `where gembridge` 是否指向 `~\.gembridge\venv\Scripts`；不是就说明 PATH 没生效（需要新开终端）。

---

## 与上游的关系

- 上游项目：[mingzi206-gh/GemBridge](https://github.com/mingzi206-gh/GemBridge)，PyPI 包名 `gembridge`，MIT。
- 本仓库只做 Windows 编排，**不含上游源码**，通过 `pip` 安装上游发行版。
- 上游升级通常无需改本仓库；如遇 CLI 参数变动，`install.ps1` 第 1 步的前置校验会明确报错。
- 发现上游 bug 请提到上游仓库；本仓库只处理「安装/运维/Windows 适配」层问题。

---

## Roadmap

- [x] `-SecurityProfile read-only|standard|power` 参数直通
- [x] 一键升级与版本锁定（`manage.ps1 -Action upgrade` / `-PinVersion`）
- [x] 多 workspace 挂载参数（`-ExtraRoots`）
- [x] 无 Tailscale 时的自定义公网地址 / Cloudflare Named Tunnel 直通（`-PublicUrl`）
- [ ] Winget 包（`winget install GemBridge.Kit`）
- [ ] 中英双语文档

---

## 贡献

欢迎 Issue / PR。改 `.ps1` 请保持 **PowerShell 5.1 兼容**（不用三元、`??`、`?.`）；改 `.bat` 请保持 **纯 ASCII**。CI 会查这两条。

---

## License

[MIT](LICENSE)。上游 GemBridge 亦为 MIT，署名见 [NOTICE.md](NOTICE.md)。

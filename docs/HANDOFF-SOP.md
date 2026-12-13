# 跨账号 / 跨端接力 SOP

目标：**额度见底时无缝换号**，让 Gemini 网页端、另一个 Google 账号、本地 IDE
共用同一份「做到哪了」的状态，而不是靠人肉复述。

上游内置了 `session_sync`（MCP 工具名同为 `session_sync`）：

- 唯一事实源：`~/.local-agent-gateway/state/sessions.db`（SQLite WAL）
- 只读视图：`<workspace>\ACTIVE_SESSIONS.md`（原子 `os.replace` 生成，**勿手改**）
- 子命令：`start` / `report` / `resume` / `finish` / `list` / `render` / `bind-worktree`

---

## 一、分场景用法

### 场景 A：Gemini 网页端做调研 / 批量整理

适合吃大文档、扫仓库、生成 Markdown。这类任务耗 token 快，适合「一号做、二号续」。

```
先用 session_sync start 开一个会话，objective 写清任务边界；
每完成一个阶段用 session_sync report 落一次进度（summary / next / blockers / findings）；
不要等做完才写，否则换号时信息全丢。
```

### 场景 B：本地 IDE / Antigravity 做编排与调试

额度留给强本地编排：多文件重构、跑测试、看栈回溯。同样走 `session_sync`，
好处是 IDE 侧写下的 `next`，网页端换号后能直接读到。

### 场景 C：A 号额度见底 → B 号接手

在 A 号里说：

> 用 `session_sync report` 把当前进度写进会话：目标、已完成、下一步、卡点、关键文件路径。
> 然后 `session_sync finish` 归档（或保留 active 让下一端 resume）。

在 B 号 / IDE 里第一句说：

> 读 `ACTIVE_SESSIONS.md`，用 `session_sync resume --latest --brief` 接上，
> 不要重复已经完成的工作。

`resume --brief` 返回的就是一行式状态，实测形态：

```
[session_id=s_48e96e… | status=active | project=C:/… | last_actor=gemini | updated=…]
| Goal: … | Progress: … | Next: … | Blockers: …
```

---

## 二、三端分工建议

| 端 | 适合 | 不适合 |
|---|---|---|
| Gemini 网页端 | 大文档调研、代码审查、批量 Markdown 整理、看本地 UI 截图、跑异步长测试 | 高频小步改文件（延迟高、额度烧得快） |
| 本地 IDE / Antigravity | 复杂调试、多文件重构、跑测试套件 | 需要云端大上下文的长文任务 |
| 另一个 Google 账号 | 承接额度耗尽后的续做 | 需要原账号历史上下文的任务（靠 handoff 补） |

关键不是「哪个端更强」，而是**状态不在模型脑子里，而在 `ACTIVE_SESSIONS.md` 里**。
只要每阶段都 `report`，换任何端都能接。

---

## 三、写出高质量 handoff 的四个字段

`report` 支持四个结构化字段，别只写 summary：

```jsonc
{
  "summary":  "已完成什么，含验证结论（不要写'差不多了'）",
  "next":     "下一件具体的事，含文件路径与命令",
  "blockers": "卡在哪，需要谁给什么（无则写'无'）",
  "findings": "刻意记下的判断依据，避免下一端重新推导"
}
```

反面例子：`summary: "基本改完了"` —— 下一端只能重读全部文件。
正面例子：`summary: "已把 install.ps1 的 venv 分支改成幂等；doctor --live 10/10 通过"`。

---

## 四、受保护文件

上游在策略层保护这三个文件，工具默认不改写：

- `AGENTS.md`
- `ACTIVE_SESSIONS.md`
- `CLAUDE.md`

`ACTIVE_SESSIONS.md` 由 `render` 原子生成，手改会在下次 `report` 时被覆盖。
要改内容请改 `sessions.db`（通过 CLI），不要改视图。

---

## 五、常见误区

| 误区 | 后果 | 正解 |
|---|---|---|
| 把 `ACTIVE_SESSIONS.md` 当记事本手改 | 下次 render 覆盖，改动丢失 | 用 `report` / `finish` |
| 只在任务全部完成后才 report | 换号时中途信息全丢 | 每阶段 report |
| 两个端同时 `start` 同一个 objective | 两个 active 会话互相覆盖预期 | 一端 `start`，另一端 `resume` |
| 换号后直接说「继续」 | 新会话没有上下文，重复劳动 | 先 `resume --latest --brief` |
| 用 `finish` 归档后还想接着做 | 归档会话不再出现在 Active 表 | 接着做就别 `finish`，用 `report` 留 active |

# NOTICE

This project (**GemBridge Windows Kit**) contains **no source code** from the
upstream project. It installs the upstream package from PyPI at runtime and
adds Windows-side orchestration scripts.

## Upstream dependency

- **Name:** GemBridge
- **PyPI:** `gembridge` (module: `gateway`)
- **Source:** https://github.com/mingzi206-gh/GemBridge
- **Author:** mingzi206
- **License:** MIT

```
MIT License — Copyright (c) mingzi206 and GemBridge contributors
```

## Third-party tools invoked (not bundled, except where noted)

| Tool | How it is obtained | License |
|---|---|---|
| Tailscale | installed via `winget` on user request | BSD-3-Clause |
| cloudflared | downloaded to `~\.gembridge\bin` from Cloudflare's official GitHub releases | Apache-2.0 |

## What this repository adds

- `install.ps1`, `manage.ps1`, `uninstall.ps1`, `manage.bat`
- Documentation covering Windows-specific pitfalls (dependency isolation,
  task-scheduler autostart, permanent HTTPS naming, cmd.exe encoding behaviour)

All original work in this repository is MIT licensed — see [LICENSE](LICENSE).

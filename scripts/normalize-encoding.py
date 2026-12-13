#!/usr/bin/env python3
"""把仓库脚本规范化到 Windows 友好编码（贡献者在改过文件后跑一次即可）。

规则:
  .ps1 / .psm1   -> UTF-8 with BOM + CRLF   (PowerShell 5.1 显示中文必需 BOM)
  .bat / .cmd    -> 纯 ASCII + CRLF         (cmd.exe 解析多字节会吞行)
  .md / .yml     -> UTF-8 无 BOM + LF

用法:
  python scripts/normalize-encoding.py
  python scripts/normalize-encoding.py --check   # CI 风格：只检查不修改
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BOM = b"\xef\xbb\xbf"

SKIP_DIRS = {".git", "__pycache__", ".venv", "venv"}


def read_text(p: Path) -> str:
    raw = p.read_bytes()
    for enc in ("utf-8-sig", "utf-8"):
        try:
            return raw.decode(enc).replace("\r\n", "\n").replace("\r", "\n")
        except UnicodeDecodeError:
            continue
    raise SystemExit(f"无法解码: {p}")


def target_of(p: Path) -> str | None:
    s = p.suffix.lower()
    if s in (".ps1", ".psm1"):
        return "ps"
    if s in (".bat", ".cmd"):
        return "bat"
    if s in (".md", ".yml", ".yaml") or p.name in (".gitignore", ".gitattributes", "LICENSE"):
        return "txt"
    return None


def wanted_bytes(kind: str, text: str) -> bytes:
    if kind == "ps":
        return BOM + text.replace("\n", "\r\n").encode("utf-8")
    if kind == "bat":
        try:
            return text.replace("\n", "\r\n").encode("ascii")
        except UnicodeEncodeError as exc:
            raise SystemExit(f"{exc}\n.bat 必须纯 ASCII：把中文提示移到 .ps1 里")
    return text.encode("utf-8")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="只检查，不写盘；不符合则退出码 1")
    args = ap.parse_args()

    bad: list[str] = []
    fixed = 0

    for p in sorted(ROOT.rglob("*")):
        if not p.is_file() or any(part in SKIP_DIRS for part in p.parts):
            continue
        kind = target_of(p)
        if kind is None:
            continue
        expect = wanted_bytes(kind, read_text(p))
        actual = p.read_bytes()
        if expect == actual:
            continue
        rel = p.relative_to(ROOT)
        if args.check:
            bad.append(f"{rel}  ({kind})")
        else:
            p.write_bytes(expect)
            print(f"normalized {rel}  ({kind})")
            fixed += 1

    if args.check:
        if bad:
            print("以下文件编码不符合规范：")
            for b in bad:
                print(f"  - {b}")
            print("\n运行 `python scripts/normalize-encoding.py` 修复。")
            return 1
        print("编码全部符合规范")
        return 0

    print(f"\n完成，修改 {fixed} 个文件")
    return 0


if __name__ == "__main__":
    sys.exit(main())

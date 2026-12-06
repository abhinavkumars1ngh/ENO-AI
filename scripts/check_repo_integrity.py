#!/usr/bin/env python3
"""Repository isolation, link integrity, and hygiene verification for ENO-AI."""
from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# Constructed dynamically so this script does not trigger its own forbidden-repo check.
FORBIDDEN_REPOS = [
    "ENO-" + "the-assistant",
    "ENO-" + "mobile-private",
]

SECRET_PATTERNS = [
    ("personal_mac_path", re.compile(r"(/Users/[a-z0-9._-]+/|/Volumes/[a-z0-9._-]+/)", re.I)),
    ("apple_team_id", re.compile(r"TRLU9" + r"MF4BM")),
    (
        "api_key_pattern",
        re.compile(
            r"(AIza[0-9A-Za-z_-]{30,}|sk-[A-Za-z0-9]{20,}|gsk_[A-Za-z0-9]{20,}"
            r"|sk-ant-[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,})"
        ),
    ),
    ("private_key_block", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
]

LINK_RX = re.compile(r"\[[^\]]*\]\(([^)]+)\)")
HEADING_RX = re.compile(r"^#{1,6}\s+(.+?)\s*$", re.MULTILINE)


def slugify_heading(text: str) -> str:
    clean = re.sub(r"[`*_~]", "", text).strip().lower()
    clean = re.sub(r"[^\w\s-]", "", clean)
    return re.sub(r"\s+", "-", clean)


def main() -> int:
    tracked = subprocess.check_output(
        ["git", "ls-files"], cwd=ROOT, text=True
    ).splitlines()
    errors: list[str] = []

    if (ROOT / ".gitmodules").exists():
        errors.append("Unauthorized .gitmodules file found.")

    for rel in tracked:
        p = ROOT / rel
        if p.is_symlink():
            errors.append(f"Tracked symlink not allowed: {rel}")
            continue
        if not p.is_file():
            continue

        data = p.read_bytes()
        for forbidden in FORBIDDEN_REPOS:
            if forbidden.lower().encode() in data.lower():
                errors.append(f"Forbidden repository reference '{forbidden}' in {rel}")

        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError:
            continue

        for name, rx in SECRET_PATTERNS:
            for m in rx.finditer(text):
                line_no = text.count("\n", 0, m.start()) + 1
                errors.append(f"Hygiene violation ({name}) in {rel}:L{line_no}")

        if rel.endswith(".md"):
            for m in LINK_RX.finditer(text):
                raw_target = m.group(1).strip()
                if not raw_target or raw_target.startswith(("http://", "https://", "mailto:", "#")):
                    continue
                target_path, _, anchor = raw_target.partition("#")
                resolved = (p.parent / target_path).resolve()
                if not resolved.exists():
                    errors.append(f"Broken relative link in {rel}: {raw_target}")
                elif anchor and resolved.is_file() and resolved.suffix == ".md":
                    headings = {
                        slugify_heading(h)
                        for h in HEADING_RX.findall(resolved.read_text(encoding="utf-8", errors="ignore"))
                    }
                    if anchor.lower() not in headings:
                        errors.append(f"Broken heading anchor in {rel}: {raw_target}")

    if errors:
        print(f"Repository integrity check FAILED ({len(errors)} issue(s)):", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(f"Repository integrity check PASSED ({len(tracked)} tracked files verified).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Repository and git history audit for PII, personal paths, emails, secrets, and PNG metadata."""

from __future__ import annotations

import argparse
import os
import re
import struct
import subprocess
import sys
from pathlib import Path
from typing import Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent

ALLOWED_HOME_USERNAMES = {
    "dev",
    "test",
    "tester",
    "user",
    "username",
    "you",
    "yourname",
    "a",
    "alice",
    "bob",
    "runner",
    "ci",
    "example",
}

ALLOWED_EMAIL_DOMAINS = {
    "example.com",
    "example.org",
    "example.net",
    "users.noreply.github.com",
    "xclane.local",
}

ALLOWED_EXACT_EMAILS = {
    "t@e.com",
}

FORBIDDEN_BASENAMES = {
    ".env",
    ".DS_Store",
    "id_rsa",
    "id_ed25519",
}

FORBIDDEN_EXTENSIONS = (
    ".p12",
    ".pfx",
    ".pem",
    ".key",
    ".mobileprovision",
    ".certSigningRequest",
)

FORBIDDEN_DIR_SUFFIXES = (
    ".xcuserdata",
    ".xcarchive",
)

HOME_PATH_RE = re.compile(
    r"(?:/Users/|/home/|C:\\Users\\)([A-Za-z0-9._-]+)",
)
EMAIL_RE = re.compile(r"\b([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})\b")

# Assemble token patterns without embedding contiguous literal prefixes in source.
PRIVATE_KEY_RE = re.compile(r"-----BEGIN " + r"[A-Z0-9 ]*PRIVATE KEY-----")
SECRET_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("private_key", PRIVATE_KEY_RE),
    ("github_token", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)" + r"_[A-Za-z0-9]{20,}\b")),
    ("github_pat", re.compile(r"\bgithub_pat" + r"_[A-Za-z0-9_]{20,}\b")),
    ("aws_access_key", re.compile(r"\bAKIA" + r"[0-9A-Z]{16}\b")),
    ("google_api_key", re.compile(r"\bAIza" + r"[0-9A-Za-z\-_]{35}\b")),
    ("slack_token", re.compile(r"\bxox[baprs]" + r"-[0-9A-Za-z-]{10,}\b")),
    ("provider_secret_key", re.compile(r"\bsk-(?:proj-|ant-api\d*-|live_|test_)" + r"[A-Za-z0-9_-]{16,}\b")),
    ("development_team", re.compile(r"\bDEVELOPMENT_TEAM\s*=\s*([A-Z0-9]{10})\b")),
]

PNG_HEADER = b"\x89PNG\r\n\x1a\n"
PNG_TEXT_CHUNKS = {b"tEXt", b"iTXt", b"zTXt"}


def redact(value: str) -> str:
    if len(value) <= 8:
        return "***"
    return f"{value[:4]}***({len(value)} chars)"


def git_lines(args: list[str]) -> list[str]:
    res = subprocess.run(
        ["git"] + args,
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    return [line for line in res.stdout.splitlines() if line]


def target_files(staged_only: bool) -> list[str]:
    if staged_only:
        return git_lines(["diff", "--cached", "--name-only", "--diff-filter=ACM"])
    tracked = git_lines(["ls-files"])
    untracked = git_lines(["ls-files", "--others", "--exclude-standard"])
    return sorted(set(tracked) | set(untracked))


def check_forbidden_filename(rel_path: str) -> str | None:
    p = Path(rel_path)
    name = p.name
    if name in FORBIDDEN_BASENAMES:
        return f"forbidden sensitive/local file `{rel_path}`"
    if name.startswith(".env.") and name != ".env.example":
        return f"forbidden env file `{rel_path}`"
    if name.endswith(FORBIDDEN_EXTENSIONS):
        return f"forbidden key/provisioning file `{rel_path}`"
    for part in p.parts[:-1]:
        if part.endswith(FORBIDDEN_DIR_SUFFIXES):
            return f"forbidden Xcode local/archive directory `{rel_path}`"
    return None


def is_allowed_email(email: str) -> bool:
    lowered = email.lower()
    if lowered in ALLOWED_EXACT_EMAILS:
        return True
    _, _, domain = lowered.partition("@")
    return domain in ALLOWED_EMAIL_DOMAINS or any(domain.endswith("." + d) for d in ALLOWED_EMAIL_DOMAINS)


def scan_text(rel_path: str, text: str, local_user: str | None) -> list[str]:
    findings: list[str] = []
    for line_no, line in enumerate(text.splitlines(), start=1):
        for match in HOME_PATH_RE.finditer(line):
            user = match.group(1)
            if user in ALLOWED_HOME_USERNAMES:
                continue
            if local_user and user == local_user:
                findings.append(f"{rel_path}:{line_no}: local username home path detected (`/Users/{redact(user)}`)")
            else:
                findings.append(f"{rel_path}:{line_no}: non-placeholder home path username (`{user}`)")

        for match in EMAIL_RE.finditer(line):
            email = match.group(1)
            if not is_allowed_email(email):
                findings.append(f"{rel_path}:{line_no}: non-allowlisted email `{redact(email)}`")

        for kind, pattern in SECRET_PATTERNS:
            for match in pattern.finditer(line):
                token = match.group(1) if match.lastindex else match.group(0)
                findings.append(f"{rel_path}:{line_no}: potential {kind} (`{redact(token)}`)")
    return findings


def check_png_metadata(rel_path: str, data: bytes) -> list[str]:
    if not data.startswith(PNG_HEADER):
        return [f"{rel_path}: invalid PNG header"]
    pos = len(PNG_HEADER)
    found_chunks: list[str] = []
    while pos + 12 <= len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        ctype = data[pos + 4 : pos + 8]
        if ctype in PNG_TEXT_CHUNKS:
            found_chunks.append(ctype.decode("latin1"))
        next_pos = pos + 12 + length
        if next_pos > len(data) or next_pos <= pos:
            break
        pos = next_pos
    if found_chunks:
        return [f"{rel_path}: contains PNG metadata text chunk(s): {', '.join(found_chunks)}"]
    return []


def scan_history(local_user: str | None) -> tuple[list[str], int]:
    findings: list[str] = []
    commits = git_lines(["log", "--all", "--format=%H\t%ae\t%ce\t%s"])
    for entry in commits:
        parts = entry.split("\t", 3)
        if len(parts) != 4:
            continue
        sha, author_email, committer_email, subject = parts
        short_sha = sha[:10]
        if not is_allowed_email(author_email):
            findings.append(f"commit {short_sha}: disallowed author email `{redact(author_email)}`")
        if not is_allowed_email(committer_email):
            findings.append(f"commit {short_sha}: disallowed committer email `{redact(committer_email)}`")
        findings.extend(scan_text(f"commit:{short_sha}", subject, local_user))
    return findings, len(commits)


def run_audit(staged_only: bool, check_history: bool) -> int:
    local_user = os.environ.get("USER") or os.environ.get("LOGNAME")
    files = target_files(staged_only=staged_only)
    findings: list[str] = []
    png_count = 0
    text_count = 0

    for rel_path in files:
        forbidden = check_forbidden_filename(rel_path)
        if forbidden:
            findings.append(forbidden)
            continue

        abs_path = REPO_ROOT / rel_path
        if not abs_path.is_file() or abs_path.is_symlink():
            continue

        raw = abs_path.read_bytes()
        if rel_path.lower().endswith(".png"):
            png_count += 1
            findings.extend(check_png_metadata(rel_path, raw))
            continue

        if b"\x00" in raw:
            continue

        text = raw.decode("utf-8", errors="replace")
        text_count += 1
        findings.extend(scan_text(rel_path, text, local_user))

    commit_count = 0
    if check_history:
        hist_findings, commit_count = scan_history(local_user)
        findings.extend(hist_findings)

    if findings:
        print(f"SECURITY AUDIT FAILED ({len(findings)} issue(s)):")
        for item in findings:
            print(f"  - {item}")
        return 1

    hist_suffix = f", {commit_count} commit(s) in history" if check_history else ""
    print(f"Security audit passed: {len(files)} file(s) checked ({text_count} text, {png_count} PNG{hist_suffix}); 0 PII/secret issues found.")
    return 0


def main(argv: Iterable[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Audit repository files and git history for PII, secrets, and metadata leaks.")
    parser.add_argument("--staged", action="store_true", help="Scan staged files instead of all tracked/untracked files.")
    parser.add_argument("--history", action="store_true", help="Also audit git commit author/committer emails and subjects across full history.")
    args = parser.parse_args(list(argv) if argv is not None else None)
    return run_audit(staged_only=args.staged, check_history=args.history)


if __name__ == "__main__":
    raise SystemExit(main())

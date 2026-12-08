#!/usr/bin/env python3
"""Fail when an internal-build source tree is not the developer's latest workspace.

Internal JustSee builds are archived in a detached signing worktree. That worktree is a snapshot: changes made
only in the main checkout are invisible there unless they were copied over. Compare every tracked modification,
deletion and untracked file before archiving and again immediately before uploading.

The signing worktree changes only the signing lines in the Xcode project, so those lines are ignored when the
project file is compared. Everything else must match.

Usage:
    Scripts/check-internal-source.py --source ~/.codex/worktrees/justsee-internal-90/tvbox-silicon
    Scripts/check-internal-source.py --source <worktree> --workspace /Users/djj/Documents/tvbox-silicon
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import stat
import subprocess
import sys
from pathlib import Path

PROJECT_FILE = "TVBox.xcodeproj/project.pbxproj"
SIGNING_SETTING = re.compile(
    r"^\s*(CODE_SIGN_STYLE|CODE_SIGN_IDENTITY|PROVISIONING_PROFILE_SPECIFIER)\s*="
)


def fail(message: str) -> "NoReturn":
    print(message, file=sys.stderr)
    raise SystemExit(2)


def git(root: Path, *args: str) -> bytes:
    result = subprocess.run(
        ["git", "-C", str(root), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", "replace").strip()
        fail(f"{root}: git {' '.join(args)} failed: {detail}")
    return result.stdout


def git_paths(root: Path, *args: str) -> set[str]:
    data = git(root, *args)
    return {
        item.decode("utf-8", "surrogateescape")
        for item in data.split(b"\0")
        if item
    }


def head(root: Path) -> str:
    return git(root, "rev-parse", "HEAD").decode().strip()


def default_workspace(source: Path) -> Path:
    configured = os.environ.get("JUSTSEE_WORKSPACE")
    if configured:
        return Path(configured).expanduser().resolve()
    listing = git(source, "worktree", "list", "--porcelain").decode(
        "utf-8", "surrogateescape"
    )
    for line in listing.splitlines():
        if line.startswith("worktree "):
            return Path(line.removeprefix("worktree ")).resolve()
    return source


def file_state(root: Path, relative: str) -> tuple[object, ...]:
    path = root / relative
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        return ("missing",)
    if stat.S_ISLNK(info.st_mode):
        return ("symlink", os.readlink(path))
    if not stat.S_ISREG(info.st_mode):
        return ("not a regular file", stat.S_IFMT(info.st_mode))
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return ("file", digest.hexdigest(), bool(info.st_mode & 0o111))


def project_state(root: Path) -> tuple[object, ...]:
    path = root / PROJECT_FILE
    try:
        text = path.read_text(encoding="utf-8", errors="surrogateescape")
    except FileNotFoundError:
        return ("missing",)
    normalized = "\n".join(
        line.rstrip()
        for line in text.splitlines()
        if not SIGNING_SETTING.match(line)
    )
    return ("project", hashlib.sha256(normalized.encode("utf-8", "surrogateescape")).hexdigest())


def describe(workspace_state: tuple[object, ...], source_state: tuple[object, ...]) -> str:
    if workspace_state[0] == "missing":
        return "only in the build source"
    if source_state[0] == "missing":
        return "only in the latest workspace"
    return "contents differ"


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Compare an internal-build source worktree with the latest local workspace."
    )
    parser.add_argument(
        "--source",
        type=Path,
        default=Path.cwd(),
        help="the internal-build source worktree (default: current directory)",
    )
    parser.add_argument(
        "--workspace",
        type=Path,
        help="the latest local workspace (default: JUSTSEE_WORKSPACE, else the main git worktree)",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=40,
        help="show at most this many differing files (default: 40)",
    )
    args = parser.parse_args()

    source = args.source.expanduser().resolve()
    if not source.is_dir():
        fail(f"build source does not exist: {source}")
    workspace = (args.workspace or default_workspace(source)).expanduser().resolve()
    if not workspace.is_dir():
        fail(f"workspace does not exist: {workspace}")

    workspace_head = head(workspace)
    source_head = head(source)

    changed = git_paths(workspace, "diff", "--name-only", "-z", "HEAD")
    changed |= git_paths(source, "diff", "--name-only", "-z", "HEAD")
    changed.discard(PROJECT_FILE)

    untracked = git_paths(workspace, "ls-files", "--others", "--exclude-standard", "-z")
    untracked |= git_paths(source, "ls-files", "--others", "--exclude-standard", "-z")

    problems: list[str] = []
    if workspace_head != source_head:
        problems.append(
            f"HEAD differs: workspace {workspace_head[:12]}, build source {source_head[:12]}"
        )

    compared = changed | untracked
    for relative in sorted(compared):
        workspace_state = file_state(workspace, relative)
        source_state = file_state(source, relative)
        if workspace_state != source_state:
            problems.append(f"{relative}: {describe(workspace_state, source_state)}")

    workspace_project = project_state(workspace)
    source_project = project_state(source)
    if workspace_project != source_project:
        problems.append(f"{PROJECT_FILE}: differs outside signing settings")

    if problems:
        print("FAIL: the internal-build source is not the latest local workspace.", file=sys.stderr)
        print(f"  workspace:  {workspace}", file=sys.stderr)
        print(f"  build tree: {source}", file=sys.stderr)
        print("  differences:", file=sys.stderr)
        for problem in problems[: args.limit]:
            print(f"    - {problem}", file=sys.stderr)
        if len(problems) > args.limit:
            print(f"    … and {len(problems) - args.limit} more", file=sys.stderr)
        print(
            "Sync the latest workspace into the build tree, rebuild, then run this check again before uploading.",
            file=sys.stderr,
        )
        return 1

    print(
        f"OK: build source matches {workspace} at {workspace_head[:12]} "
        f"({len(compared)} changed or untracked files compared; signing settings ignored)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

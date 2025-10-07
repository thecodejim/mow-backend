#!/usr/bin/env python3
"""
piptools_helper.py

A small CLI to manage Python deps with pip & pip-tools from inside the container.

Folder layout (inside the container):
- App code:              /app
- Requirements (mounted):/app/requirements
- This helper (copied):  /tools/piptools_helper.py

Typical usage:
  python /tools/piptools_helper.py compile --all
  python /tools/piptools_helper.py compile base
  python /tools/piptools_helper.py compile dev --upgrade
  python /tools/piptools_helper.py compile dev --upgrade-package Django djangorestframework
  python /tools/piptools_helper.py sync dev
  python /tools/piptools_helper.py outdated
  python /tools/piptools_helper.py check
  python /tools/piptools_helper.py add --file dev.in --package django-debug-toolbar
  python /tools/piptools_helper.py remove --file dev.in --package django-debug-toolbar
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path
from typing import Iterable

REQ_DIR = Path("/app/requirements").resolve()
TOOLS_DIR = Path("/tools").resolve()

FILES = {
    "base": {"in": REQ_DIR / "base.in", "txt": REQ_DIR / "base.txt"},
    "dev": {"in": REQ_DIR / "dev.in", "txt": REQ_DIR / "dev.txt"},
    "prod": {"in": REQ_DIR / "prod.in", "txt": REQ_DIR / "prod.txt"},
}


def die(msg: str, code: int = 2) -> None:
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(code)


def run(cmd: Iterable[str]) -> None:
    print(f"+ {' '.join(cmd)}")
    subprocess.run(cmd, check=True)


def ensure_paths() -> None:
    if not REQ_DIR.exists():
        die(f"Requirements directory not found: {REQ_DIR}")
    missing = [k for k, v in FILES.items() if not v["in"].exists()]
    if missing:
        die(f"Missing .in files for: {', '.join(missing)}")


def ensure_piptools() -> None:
    try:
        import piptools  # noqa: F401
        return
    except Exception:
        pass
    # Install pip & pip-tools if not present. Quiet but visible versions after.
    run([sys.executable, "-m", "pip", "install", "--upgrade", "pip", "pip-tools"])
    run([sys.executable, "-m", "pip", "--version"])
    run([sys.executable, "-m", "piptools", "--version"])


def pip_compile(in_file: Path, out_file: Path, upgrade: bool, upgrade_pkgs: list[str], generate_hashes: bool) -> None:
    ensure_piptools()
    cmd = [sys.executable, "-m", "piptools", "compile", str(in_file), "--output-file", str(out_file), "--resolver", "backtracking", "--allow-unsafe"]
    if generate_hashes:
        cmd.append("--generate-hashes")
    if upgrade:
        cmd.append("--upgrade")
    for pkg in upgrade_pkgs:
        cmd.extend(["--upgrade-package", pkg])
    run(cmd)


def pip_sync(lock_file: Path) -> None:
    ensure_piptools()
    cmd = [sys.executable, "-m", "piptools", "sync", str(lock_file)]
    run(cmd)


def pip_outdated() -> None:
    run([sys.executable, "-m", "pip", "list", "--outdated", "--format", "columns"])


def pip_check() -> None:
    run([sys.executable, "-m", "pip", "check"])


def add_requirement_line(target_in: Path, package_spec: str) -> None:
    if not target_in.exists():
        die(f"{target_in} not found")
    # Avoid duplicates (case-insensitive contains by normalized package name at start of line)
    normalized = package_spec.strip().lower()
    lines = target_in.read_text().splitlines()
    already = any(
        ln.strip().lower().startswith(normalized.split("[")[0].split("==")[0])  # basic heuristic
        for ln in lines
        if ln.strip() and not ln.strip().startswith("#") and not ln.strip().startswith("-r ")
    )
    if already:
        print(f"Already present in {target_in.name}: {package_spec}")
        return
    # Append with a newline, keeping existing ordering/comments intact
    with target_in.open("a", encoding="utf8") as f:
        if lines and not lines[-1].endswith("\n"):
            f.write("\n")
        f.write(f"{package_spec}\n")
    print(f"Added to {target_in.name}: {package_spec}")


def remove_requirement_line(target_in: Path, package_name: str) -> None:
    if not target_in.exists():
        die(f"{target_in} not found")
    pname = package_name.strip().lower()
    original = target_in.read_text().splitlines(keepends=True)
    kept = []
    removed = False
    for ln in original:
        s = ln.strip()
        if s and not s.startswith("#") and not s.startswith("-r "):
            head = s.split("[")[0].split("==")[0].split(">=")[0].split("<=")[0].split("~=")[0].strip().lower()
            if head == pname:
                removed = True
                continue
        kept.append(ln)
    if not removed:
        print(f"Package not found in {target_in.name}: {package_name}")
        return
    target_in.write_text("".join(kept))
    print(f"Removed from {target_in.name}: {package_name}")


def main() -> None:
    ensure_paths()

    p = argparse.ArgumentParser(description="Manage deps via pip & pip-tools.")
    sub = p.add_subparsers(dest="cmd", required=True)

    # compile
    pc = sub.add_parser("compile", help="Compile .in -> .txt (pin versions)")
    pc.add_argument("env", nargs="?", choices=["base", "dev", "prod"], help="Which file to compile")
    pc.add_argument("--all", action="store_true", help="Compile all (base, dev, prod)")
    pc.add_argument("--upgrade", action="store_true", help="Upgrade all packages to latest")
    pc.add_argument("--upgrade-package", dest="upgrade_pkgs", nargs="+", default=[], help="Upgrade one or more packages")
    pc.add_argument("--no-hashes", action="store_true", help="Do not generate hashes")

    # sync
    ps = sub.add_parser("sync", help="Install exactly what's in the lock file (pip-sync)")
    ps.add_argument("env", choices=["dev", "prod"], help="Which lock file to sync (dev.txt/prod.txt)")

    # outdated
    sub.add_parser("outdated", help="Show outdated installed packages")

    # check
    sub.add_parser("check", help="Run 'pip check' for conflicts")

    # add/remove
    pa = sub.add_parser("add", help="Append a package to an .in file (does not compile)")
    pa.add_argument("--file", required=True, choices=["base.in", "dev.in", "prod.in"])
    pa.add_argument("--package", required=True, help='e.g. "django-debug-toolbar" or "requests[socks]"')

    pr = sub.add_parser("remove", help="Remove a package line from an .in file (does not compile)")
    pr.add_argument("--file", required=True, choices=["base.in", "dev.in", "prod.in"])
    pr.add_argument("--package", required=True, help='Base package name, e.g. "requests"')

    # where
    sub.add_parser("where", help="Print important paths")

    args = p.parse_args()

    if args.cmd == "compile":
        gens_hashes = not args.no_hashes

        def do(one: str) -> None:
            meta = FILES[one]
            pip_compile(meta["in"], meta["txt"], upgrade=args.upgrade, upgrade_pkgs=args.upgrade_pkgs, generate_hashes=gens_hashes)

        if args.all:
            for key in ("base", "dev", "prod"):
                do(key)
        else:
            if not args.env:
                die("Specify env (base|dev|prod) or use --all")
            do(args.env)

    elif args.cmd == "sync":
        lock = FILES[args.env]["txt"]
        if not lock.exists():
            die(f"Lock file not found: {lock}")
        pip_sync(lock)

    elif args.cmd == "outdated":
        pip_outdated()

    elif args.cmd == "check":
        pip_check()

    elif args.cmd == "add":
        target = REQ_DIR / args.file
        add_requirement_line(target, args.package)

    elif args.cmd == "remove":
        target = REQ_DIR / args.file
        remove_requirement_line(target, args.package)

    elif args.cmd == "where":
        print(f"APP DIR : /app")
        print(f"TOOLS   : {TOOLS_DIR}")
        print(f"REQ DIR : {REQ_DIR}")
        for k, v in FILES.items():
            print(f"{k:5}  in: {v['in']}   txt: {v['txt']}")

    else:
        die("Unknown command")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        die(f"Command failed with exit code {e.returncode}", code=e.returncode)

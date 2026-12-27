#!/usr/bin/env bash
# SimplyDigital Laravel Permission Repair v1.0
# Ubuntu/Linux, Bash, Python 3, sudo. Preview by default; never chmod as root.
set -euo pipefail
exec /usr/bin/python3 -I - "$@" <<'PY'
import argparse
import grp
import json
import os
import pwd
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path

PACKAGE = re.compile(r"[a-z0-9][a-z0-9_.-]*/[a-z0-9][a-z0-9_.-]*\Z")
MANIFESTS = ("bootstrap/cache/packages.php", "bootstrap/cache/services.php")
ACL_KEYS = {"system.posix_acl_access", "system.posix_acl_default"}
PRIVATE_NAMES = {".git", ".ssh", ".gnupg", "auth.json", ".npmrc", ".netrc",
                 ".git-credentials", "credentials.json", "id_rsa", "id_ed25519"}

class Refusal(Exception):
    pass

def reject(message):
    raise Refusal(message)

def private_name(name):
    n = name.lower()
    return (n in PRIVATE_NAMES or n == ".env" or n.startswith(".env.")
            or n.endswith((".pem", ".key", ".p12", ".pfx")))

def inspect_path(path, root_dev, owner, group):
    # Refuse symlinks even in intermediate components; never follow path repositories.
    if os.path.realpath(path) != str(path):
        reject(f"Symbolic link or noncanonical path: {path}")
    s = path.lstat()
    if s.st_dev != root_dev:
        reject(f"Different filesystem: {path}")
    if not (stat.S_ISDIR(s.st_mode) or stat.S_ISREG(s.st_mode)):
        reject(f"Not a regular file or directory: {path}")
    if stat.S_ISREG(s.st_mode) and s.st_nlink != 1:
        reject(f"Multiple hard links: {path}")
    if s.st_uid != owner or s.st_gid != group:
        reject(f"Unexpected ownership/group: {path} (uid={s.st_uid}, gid={s.st_gid})")
    if ACL_KEYS.intersection(os.listxattr(path, follow_symlinks=False)):
        reject(f"Extended/default ACL requires administrator review: {path}")
    if s.st_mode & (stat.S_ISUID | stat.S_ISVTX) or (
            stat.S_ISREG(s.st_mode) and s.st_mode & stat.S_ISGID):
        reject(f"Unexpected special mode: {path}")
    return s

def mode_for(s):
    old = stat.S_IMODE(s.st_mode)
    # Preserve owner/other read/execute and directory setgid; remove group/other write.
    # Regular PHP files need group read, not execute; preserve existing executability.
    if stat.S_ISDIR(s.st_mode):
        return (old | 0o050) & ~0o022
    return (old | 0o040 | (0o010 if old & 0o111 else 0)) & ~0o022

def fingerprint(s):
    return (s.st_dev, s.st_ino, s.st_uid, s.st_gid, s.st_mode, s.st_nlink,
            s.st_size, s.st_ctime_ns, s.st_mtime_ns)

def plan_tree(path, add, dev):
    if private_name(path.name):
        reject(f"Private or repository metadata present: {path}")
    s = path.lstat()
    if s.st_dev != dev:
        reject(f"Different filesystem: {path}")
    add(path)
    if stat.S_ISDIR(s.st_mode):
        # No symlink traversal; add() refuses a symlink before recursion.
        for child in sorted(path.iterdir(), key=lambda p: p.name):
            plan_tree(child, add, dev)

def verify_web(web_user, checks):
    """Return effective access failures, not just chmod bit predictions."""
    code = """
import json, os, sys
checks = json.load(sys.stdin)
failures = []
for path, directory, need_read in checks:
    if need_read and not os.access(path, os.R_OK):
        failures.append([path, "not readable"])
    if directory and not os.access(path, os.X_OK):
        failures.append([path, "not traversable"])
    if os.access(path, os.W_OK):
        failures.append([path, "web identity can write"])
print(json.dumps(failures))
"""
    result = subprocess.run(
        ["sudo", "-u", web_user, "--", "/usr/bin/python3", "-I", "-c", code],
        input=json.dumps(checks), text=True, stdout=subprocess.PIPE, cwd="/",
        check=True)
    return json.loads(result.stdout)

def check_marker(app):
    # This is only the conventional Auditor marker, not a full database/recovery check.
    marker = app / "storage/app/security-auditor/live-recovery/pending.json"
    try:
        marker.lstat()
    except FileNotFoundError:
        return
    reject("Live recovery marker exists. Preserve evidence and resolve the hold first.")

def main():
    p = argparse.ArgumentParser(prog="laravel-permission-repair.sh", description=(
        "Preview or repair explicitly reviewed Laravel deployment permissions. "
        "Never changes ownership, credential files, host application tests or private Auditor directories."))
    p.add_argument("application", help="absolute Laravel application directory")
    p.add_argument("--web-user", default="www-data", help="actual serving account (default: www-data)")
    p.add_argument("--group", help="existing trusted serving group; default: web user's primary group")
    p.add_argument("--package", action="append", default=[], metavar="VENDOR/PACKAGE",
                   help="reviewed ordinary distribution package under vendor/; repeat as needed")
    p.add_argument("--bootstrap-manifests", action="store_true",
                   help="existing packages.php and services.php only; never config.php")
    p.add_argument("--protect-parents", action="store_true",
                   help="review read/traverse and remove group/other write bits on app root, vendor, bootstrap/cache and selected namespaces")
    p.add_argument("--apply", action="store_true", help="perform changes after interactive approval")
    p.add_argument("--confirm-quiesced", action="store_true",
                   help="attest traffic/writers held, recovery settled and backups verified; required with --apply")
    args = p.parse_args()
    if os.geteuid() == 0:
        reject("Run as the non-root deployment owner; do not sudo the script.")
    if args.apply and not args.confirm_quiesced:
        reject("--apply requires --confirm-quiesced and interactive approval.")
    if not (args.package or args.bootstrap_manifests or args.protect_parents):
        reject("Select explicit targets: --package, --bootstrap-manifests or --protect-parents.")
    app = Path(os.path.abspath(args.application))
    if os.path.realpath(app) != str(app) or not app.is_dir():
        reject("Application path must be a real canonical directory, not a link.")
    for name in ("artisan", "composer.json", "composer.lock"):
        f = app / name
        if not f.is_file() or os.path.realpath(f) != str(f):
            reject(f"Missing or linked Laravel prerequisite: {f}")
    if not (app / "vendor").is_dir():
        reject("Missing vendor directory.")
    web = pwd.getpwnam(args.web_user)
    group = grp.getgrnam(args.group).gr_gid if args.group else web.pw_gid
    owner = os.geteuid()
    if web.pw_uid in (0, owner):
        reject("Serving identity must be a separate non-root account.")
    if group not in os.getgrouplist(web.pw_name, web.pw_gid):
        reject("Serving account does not belong to the selected group.")
    if not shutil.which("sudo"):
        reject("sudo is required to verify access as the actual serving account.")
    check_marker(app)
    dev = app.stat().st_dev
    plan = {}
    def add(path):
        if path not in plan:
            s = inspect_path(path, dev, owner, group)
            plan[path] = (s, mode_for(s))
    roots = set()
    for name in args.package:
        if not PACKAGE.fullmatch(name) or any(t in (".", "..") for t in name.split("/")):
            reject(f"Invalid package name: {name!r}")
        root = app / "vendor" / name
        if not root.is_dir() or os.path.realpath(root) != str(root):
            reject(f"Missing/linked package root: {root}; local path repositories need independent review.")
        roots.add(root)
        plan_tree(root, add, dev)
    if args.bootstrap_manifests:
        for name in MANIFESTS:
            path = app / name
            try:
                s = path.lstat()
            except FileNotFoundError:
                print(f"SKIP: optional manifest absent: {path}")
                continue
            if not stat.S_ISREG(s.st_mode):
                reject(f"Manifest not a regular file: {path}")
            add(path)
    if args.protect_parents:
        for path in [app, app / "vendor", app / "bootstrap", app / "bootstrap/cache",
                     *(r.parent for r in roots)]:
            if not path.is_dir():
                reject(f"Missing expected parent: {path}")
            add(path)

    # Check ancestors not selected for correction as well; readability of a child
    # cannot protect it against replacement by a web-writable parent.
    ancestors = set()
    for path in set(plan) | {app / "vendor", app / "bootstrap/cache",
                             app / "composer.json", app / "composer.lock"}:
        for parent in path.parents:
            if not parent.is_dir() or os.path.realpath(parent) != str(parent):
                reject(f"Missing or linked ancestor: {parent}")
            ancestors.add(parent)
    external = sorted(ancestors - set(plan))
    ancestor_checks = [[str(path), True, False] for path in external]
    file_checks = [[str(app / f), False, True] for f in ("composer.json", "composer.lock")]
    # No changes if unmanaged ancestors are writable or inaccessible or manifests unsafe.
    pre_failures = verify_web(web.pw_name, ancestor_checks + file_checks)
    changes = [(path, s, new) for path, (s, new) in plan.items()
               if stat.S_IMODE(s.st_mode) != new]
    changes.sort(key=lambda item: (len(item[0].parts), str(item[0])))
    print(f"Application: {app}\nDeployment UID: {owner}\nWeb identity: {web.pw_name}")
    print(f"Mode: {'APPLY (approval pending)' if args.apply else 'PREVIEW (no changes)'}")
    print(f"Inspected {len(plan)} selected files/directories; {len(changes)} mode changes proposed.")
    for path, s, new in changes:
        print(f"  {stat.S_IMODE(s.st_mode):04o} -> {new:04o}  {path.relative_to(app)}")
    if pre_failures:
        for path, reason in pre_failures:
            print(f"BLOCK: {reason}: {path}", file=sys.stderr)
        reject("Unselected protected ancestors or Composer manifests require separate review. No changes applied.")
    if not args.apply:
        print("Preview complete. Review all listed changes before using --apply.")
        print("Review pending history/recovery, mount/link layout, effective serving group and separate web-cache permissions.")
        return 0

    check_marker(app)
    print("\nConfirm that this is an approved release, traffic and competing writers are held,")
    print("backups are verified, and no queued/running/recovery operation is unresolved.")
    try:
        with open("/dev/tty", "r+", encoding="utf-8") as tty:
            tty.write("Type REPAIR to apply exactly the displayed changes: ")
            tty.flush()
            answer = tty.readline().strip()
    except OSError:
        reject("Interactive terminal required. No changes applied.")
    if answer != "REPAIR":
        reject("Not confirmed. No changes applied.")
    check_marker(app)
    # Recheck every selected entry before the first permission change.
    for path, (s, _) in plan.items():
        if fingerprint(inspect_path(path, dev, owner, group)) != fingerprint(s):
            reject(f"Entry changed after planning: {path}")
    completed = 0
    try:
        for path, expected, new in changes:
            if fingerprint(inspect_path(path, dev, owner, group)) != fingerprint(expected):
                reject(f"Entry changed during repair: {path}")
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            if stat.S_ISDIR(expected.st_mode):
                flags |= os.O_DIRECTORY
            fd = os.open(path, flags)
            try:
                if fingerprint(os.fstat(fd)) != fingerprint(expected):
                    reject(f"Opened entry differs from plan: {path}")
                os.fchmod(fd, new)
                completed += 1
                if stat.S_IMODE(os.fstat(fd).st_mode) != new:
                    reject(f"Mode verification failed: {path}")
            finally:
                os.close(fd)
    except (OSError, Refusal) as e:
        reject(f"Repair stopped after {completed} mode changes: {e}. Keep traffic held; inspect and make a fresh plan.")
    checks = ancestor_checks + file_checks
    checks.extend([str(path), stat.S_ISDIR(s.st_mode), True]
                  for path, (s, _) in plan.items())
    try:
        failures = verify_web(web.pw_name, checks)
    except (OSError, subprocess.SubprocessError, ValueError) as e:
        reject(f"Applied {completed} mode changes, but web verification unavailable: {e}. Keep traffic held.")
    if failures:
        for path, reason in failures:
            print(f"FAIL: {reason}: {path}", file=sys.stderr)
        reject(f"Applied {completed} mode changes, but effective access failed. Keep traffic held.")
    print(f"PASS: {completed} mode changes applied; effective web access verified for selected entries and checked ancestors.")
    print("NOT a whole-release acceptance check. Run generic permission checks, verify actual web caches and")
    print("local path links separately, and complete independent served-application health checks before resuming traffic.")
    return 0

if __name__ == "__main__":
    try:
        sys.exit(main())
    except (Refusal, OSError, KeyError, ValueError, subprocess.SubprocessError) as e:
        print(f"STOP: {e}", file=sys.stderr)
        sys.exit(1)
PY

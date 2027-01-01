#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"

exec python3 - "$ROOT" "$@" <<'PY'
from __future__ import annotations

import fcntl
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Callable

IDENTIFIER = "io.github.adonis0123.glossa.preview"
DEFAULT_IDENTITY = "Glossa Self-Signed Code Signing"
DEFAULT_LSREGISTER = (
    "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
    "LaunchServices.framework/Versions/A/Support/lsregister"
)
LOCK_TIMEOUT_SECONDS = float(os.environ.get("GLOSSA_PREVIEW_LOCK_TIMEOUT", "120"))
SCENE_RE = re.compile(r"^[A-Za-z0-9_-]+$")
PASSTHROUGH_ENV_KEYS = (
    "GLOSSA_DEBUG_DARK",
    "GLOSSA_DEBUG_LANGUAGE",
    "GLOSSA_DEBUG_ENGINE",
    "GLOSSA_DEBUG_THEME",
    "GLOSSA_DEBUG_COMPACT",
    "GLOSSA_DEBUG_IMAGE",
    "GLOSSA_DEBUG_REAL_OCR",
    "GLOSSA_DEBUG_REAL_TRANSLATION",
    "GLOSSA_PREVIEW_OUTPUT",
    "GLOSSA_PREVIEW_TIMES",
    "GLOSSA_PREVIEW_LEASE",
)


def die(message: str, code: int = 1) -> None:
    sys.stderr.write(message.rstrip("\n") + "\n")
    sys.exit(code)


def validate_app_path(raw: str) -> Path:
    if not raw.startswith("/") or not raw.endswith("/GlossaPreview.app") or raw == "/GlossaPreview.app":
        die("Use an absolute GlossaPreview.app path.", 64)
    return Path(raw)


class KernelFileLock:
    # WHY: Keep the lockfile after unlocking so concurrent waiters always lock the same inode.
    def __init__(self, lock_path: Path) -> None:
        self.lock_path = lock_path
        self.fd: int | None = None

    def _open(self) -> int:
        if self.fd is None:
            self.lock_path.parent.mkdir(parents=True, exist_ok=True)
            self.fd = os.open(str(self.lock_path), os.O_CREAT | os.O_RDWR, 0o600)
        return self.fd

    def acquire(self, exclusive: bool, timeout: float = LOCK_TIMEOUT_SECONDS) -> None:
        fd = self._open()
        mode = fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH
        deadline = time.monotonic() + timeout
        delay = 0.05
        while True:
            try:
                fcntl.flock(fd, mode | fcntl.LOCK_NB)
                return
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    kind = "exclusive" if exclusive else "shared"
                    die(f"Timed out waiting for {kind} preview bundle lock: {self.lock_path}")
                time.sleep(min(delay, remaining))
                delay = min(delay * 1.5, 0.25)

    def downgrade_to_shared(self, timeout: float = LOCK_TIMEOUT_SECONDS) -> None:
        if self.fd is None:
            raise RuntimeError("Cannot downgrade an unacquired lock")
        self.acquire(exclusive=False, timeout=timeout)

    def acquire_exclusive_or_reuse_shared(
        self,
        check_ready: Callable[[], bool],
        timeout: float = LOCK_TIMEOUT_SECONDS,
    ) -> bool:
        """Acquire LOCK_EX, or return False holding LOCK_SH if check_ready() succeeds while waiting."""
        fd = self._open()
        deadline = time.monotonic() + timeout
        delay = 0.05
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except BlockingIOError:
                pass

            try:
                fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                if check_ready():
                    return False
                fcntl.flock(fd, fcntl.LOCK_UN)

            remaining = deadline - time.monotonic()
            if remaining <= 0:
                die(f"Timed out waiting for exclusive preview bundle lock: {self.lock_path}")
            time.sleep(min(delay, remaining))
            delay = min(delay * 1.5, 0.25)

    def release(self) -> None:
        if self.fd is not None:
            try:
                fcntl.flock(self.fd, fcntl.LOCK_UN)
            finally:
                os.close(self.fd)
                self.fd = None

    def __enter__(self) -> "KernelFileLock":
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.release()


def resolve_signing_fingerprint(identity: str) -> str:
    if identity == "-":
        return "ad-hoc"
    # WHY: The -v filter hides self-signed identities even when they have not expired.
    proc = subprocess.run(
        ["security", "find-identity", "-p", "codesigning"],
        capture_output=True,
        text=True,
    )
    identity_upper = identity.upper()
    matches: list[str] = []
    for line in proc.stdout.splitlines():
        if "Valid identities only" in line:
            break
        match = re.match(r'^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"([^"]+)"(.*)$', line)
        if not match:
            continue
        sha1, name, rest = match.group(1).upper(), match.group(2), match.group(3)
        if "CSSMERR_TP_CERT_EXPIRED" in rest or "CSSMERR_TP_CERT_REVOKED" in rest:
            continue
        if identity_upper == sha1 or identity == name:
            if sha1 not in matches:
                matches.append(sha1)
    if not matches:
        die(f"Code signing identity unavailable: {identity}")
    if len(matches) > 1:
        die(f"Ambiguous code signing identity ({len(matches)} matches): {identity}")
    return matches[0]


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def collect_resource_files(resources_dir: Path) -> list[Path]:
    files: list[Path] = []
    for name in ("AppIcon.icns", "RockyRail.jpg"):
        candidate = resources_dir / name
        if not candidate.is_file():
            die(f"Missing required preview resource: {candidate}")
        files.append(candidate)
    icons = sorted(resources_dir.glob("MenuBarIcon*.png"))
    if not icons:
        die(f"Missing MenuBarIcon*.png under {resources_dir}")
    files.extend(icons)
    return sorted(files, key=lambda p: p.name)


def compute_fingerprint(
    binary_path: Path,
    framework_dirs: list[Path],
    info_plist_src: Path,
    resource_files: list[Path],
    identity: str,
    cert_sha1: str,
) -> str:
    digest = hashlib.sha256()
    digest.update(f"preview-bundle-v5\0{IDENTIFIER}\0{identity}\0{cert_sha1}\n".encode())
    digest.update(f"BIN\0{file_sha256(binary_path)}\n".encode())
    digest.update(f"PLIST\0{file_sha256(info_plist_src)}\n".encode())
    for path in sorted(resource_files, key=lambda p: p.name):
        digest.update(f"RES\0{path.name}\0{file_sha256(path)}\n".encode())

    for framework_dir in sorted(framework_dirs, key=lambda p: p.name):
        entries: list[tuple[str, str, str]] = []
        for dirpath, dirnames, filenames in os.walk(framework_dir, followlinks=False):
            dirnames.sort()
            root_p = Path(dirpath)
            for name in sorted(dirnames):
                full = root_p / name
                if full.is_symlink():
                    entries.append((os.path.relpath(full, framework_dir), "L", os.readlink(full)))
            for name in sorted(filenames):
                full = root_p / name
                rel = os.path.relpath(full, framework_dir)
                if full.is_symlink():
                    entries.append((rel, "L", os.readlink(full)))
                elif full.is_file():
                    entries.append((rel, "F", file_sha256(full)))
        entries.sort()
        for rel, kind, value in entries:
            digest.update(f"FW\0{framework_dir.name}\0{kind}\0{rel}\0{value}\n".encode())
    return digest.hexdigest()


def extract_bundle_identifier(app: Path) -> str | None:
    plist = app / "Contents" / "Info.plist"
    if not plist.is_file():
        return None
    proc = subprocess.run(
        ["plutil", "-extract", "CFBundleIdentifier", "raw", str(plist)],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        return None
    return proc.stdout.strip()


def verify_bundle_signature(app: Path, expected_cert_sha1: str | None = None) -> bool:
    if not app.is_dir() or app.is_symlink():
        return False
    if extract_bundle_identifier(app) != IDENTIFIER:
        return False
    verify = subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", str(app)],
        capture_output=True,
        text=True,
    )
    if verify.returncode != 0:
        return False
    if expected_cert_sha1 is None:
        return True
    if expected_cert_sha1 == "ad-hoc":
        info = subprocess.run(
            ["codesign", "-dv", str(app)],
            capture_output=True,
            text=True,
        )
        if info.returncode != 0 or "Signature=adhoc" not in (info.stderr + info.stdout):
            return False
        with tempfile.TemporaryDirectory(prefix="glossa-cert-") as cert_dir:
            prefix = os.path.join(cert_dir, "cert")
            subprocess.run(
                ["codesign", "-d", f"--extract-certificates={prefix}", str(app)],
                capture_output=True,
                text=True,
            )
            return not Path(prefix + "0").exists()
    with tempfile.TemporaryDirectory(prefix="glossa-cert-") as cert_dir:
        prefix = os.path.join(cert_dir, "cert")
        extract = subprocess.run(
            ["codesign", "-d", f"--extract-certificates={prefix}", str(app)],
            capture_output=True,
            text=True,
        )
        cert0 = Path(prefix + "0")
        if extract.returncode != 0 or not cert0.is_file():
            return False
        actual_sha1 = hashlib.sha1(cert0.read_bytes()).hexdigest().upper()
        return actual_sha1 == expected_cert_sha1.upper()


def ensure_replaceable_destination(app: Path) -> None:
    if app.is_symlink():
        die(f"Refusing to overwrite symlink: {app}")
    if app.exists():
        if not app.is_dir() or extract_bundle_identifier(app) != IDENTIFIER:
            die(f"Refusing to overwrite non-preview path: {app}")


def read_fingerprint_file(fp_path: Path) -> str | None:
    if not fp_path.is_file() or fp_path.is_symlink():
        return None
    try:
        return fp_path.read_text(encoding="utf-8").strip()
    except OSError:
        return None


def cache_matches(app: Path, expected_fingerprint: str, expected_cert_sha1: str) -> bool:
    fp_path = Path(str(app) + ".fingerprint")
    if read_fingerprint_file(fp_path) != expected_fingerprint:
        return False
    return verify_bundle_signature(app, expected_cert_sha1)


def transactional_swap(app: Path, staged_app: Path, staged_fp: Path) -> None:
    ensure_replaceable_destination(app)
    fp_path = Path(str(app) + ".fingerprint")
    backup_dir = Path(tempfile.mkdtemp(prefix=".backup.", dir=str(app.parent)))
    backup_app = backup_dir / "GlossaPreview.app"
    backup_fp = backup_dir / "GlossaPreview.app.fingerprint"
    moved_old_app = False
    moved_old_fp = False
    placed_new_app = False
    placed_new_fp = False
    try:
        if fp_path.exists() or fp_path.is_symlink():
            os.rename(str(fp_path), str(backup_fp))
            moved_old_fp = True
        if app.exists():
            os.rename(str(app), str(backup_app))
            moved_old_app = True
        if app.exists() or app.is_symlink():
            raise RuntimeError(f"Failed to clear previous preview bundle: {app}")
        os.rename(str(staged_app), str(app))
        placed_new_app = True
        os.rename(str(staged_fp), str(fp_path))
        placed_new_fp = True
    except Exception:
        rollback_failed = False
        try:
            if placed_new_fp and (fp_path.exists() or fp_path.is_symlink()):
                fp_path.unlink()
            if placed_new_app and (app.exists() or app.is_symlink()):
                if app.is_dir() and not app.is_symlink():
                    shutil.rmtree(app)
                else:
                    app.unlink()
            if moved_old_app and backup_app.exists():
                os.rename(str(backup_app), str(app))
            if moved_old_fp and (backup_fp.exists() or backup_fp.is_symlink()):
                os.rename(str(backup_fp), str(fp_path))
        except Exception as rollback_err:
            rollback_failed = True
            sys.stderr.write(
                f"Rollback failed ({rollback_err}); preserving backup for manual recovery at: {backup_dir}\n"
            )
        finally:
            if not rollback_failed:
                shutil.rmtree(backup_dir, ignore_errors=True)
        raise
    else:
        shutil.rmtree(backup_dir, ignore_errors=True)


def locate_build_inputs(bin_dir: Path) -> tuple[Path, list[Path]]:
    binary = bin_dir / "Glossa"
    if not (binary.is_file() and os.access(binary, os.X_OK)):
        die(f"Missing executable build at {binary}")
    frameworks: dict[str, Path] = {}
    for folder in (bin_dir / "PackageFrameworks", bin_dir):
        frameworks.update({path.name: path for path in folder.glob("*.framework") if path.is_dir()})
    # WHY: The "before" pictures come from a commit that may be older than the clipboard database.
    needed = ["Sparkle.framework"] + (["SQLCipher.framework"] if b"SQLCipher.framework/" in binary.read_bytes() else [])
    for name in needed:
        if name not in frameworks:
            die(f"Missing {name} in {bin_dir}")
    return binary, sorted(frameworks.values(), key=lambda p: p.name)


def run_checked(cmd: list[str], quiet: bool = False) -> subprocess.CompletedProcess:
    proc = subprocess.run(cmd, capture_output=quiet, text=True)
    if proc.returncode != 0:
        if quiet:
            if proc.stdout:
                sys.stderr.write(proc.stdout)
            if proc.stderr:
                sys.stderr.write(proc.stderr)
        die(f"Command failed ({proc.returncode}): {' '.join(cmd)}", proc.returncode)
    return proc


def pack_under_exclusive_lock(
    root: Path,
    app: Path,
    bin_dir: Path,
    identity: str,
    cert_sha1: str,
) -> str:
    binary, frameworks = locate_build_inputs(bin_dir)
    resources_dir = root / "Resources"
    info_plist_src = resources_dir / "Info.plist"
    resource_files = collect_resource_files(resources_dir)

    source_fp = compute_fingerprint(binary, frameworks, info_plist_src, resource_files, identity, cert_sha1)
    if cache_matches(app, source_fp, cert_sha1):
        return source_fp

    ensure_replaceable_destination(app)
    app.parent.mkdir(parents=True, exist_ok=True)
    stage_dir = Path(tempfile.mkdtemp(prefix=".stage.", dir=str(app.parent)))
    try:
        stage_app = stage_dir / "GlossaPreview.app"
        stage_contents = stage_app / "Contents"
        stage_macos = stage_contents / "MacOS"
        stage_resources = stage_contents / "Resources"
        stage_frameworks = stage_contents / "Frameworks"
        stage_plist = stage_contents / "Info.plist"
        stage_plist_src = stage_dir / "Info.plist.src"

        stage_macos.mkdir(parents=True)
        stage_resources.mkdir(parents=True)
        stage_frameworks.mkdir(parents=True)

        shutil.copy2(info_plist_src, stage_plist_src)
        shutil.copy2(stage_plist_src, stage_plist)
        for res in resource_files:
            shutil.copy2(res, stage_resources / res.name)
        exe = stage_macos / "GlossaPreview"
        shutil.copy2(binary, exe)
        staged = [stage_frameworks / framework.name for framework in frameworks]
        for framework, target in zip(frameworks, staged):
            run_checked(["ditto", str(framework), str(target)])

        # WHY: Hash the staged inputs before signing mutates them. The original build can change during packaging.
        staged_resources = collect_resource_files(stage_resources)
        staged_fp_value = compute_fingerprint(
            exe, staged, stage_plist_src, staged_resources, identity, cert_sha1
        )

        for key, value in (
            ("CFBundleIdentifier", IDENTIFIER),
            ("CFBundleExecutable", "GlossaPreview"),
            ("CFBundleName", "Keyling Preview"),
            ("CFBundleDisplayName", "Keyling Preview"),
            ("CFBundleShortVersionString", "0.0.0"),
            ("CFBundleVersion", "1"),
        ):
            run_checked(["plutil", "-replace", key, "-string", value, str(stage_plist)])
        for key in (
            "SUFeedURL",
            "SUPublicEDKey",
            "SURequireSignedFeed",
            "SUVerifyUpdateBeforeExtraction",
            "NSScreenCaptureUsageDescription",
        ):
            run_checked(["plutil", "-remove", key, str(stage_plist)])
        run_checked(["plutil", "-lint", str(stage_plist)], quiet=True)

        otool = subprocess.run(["otool", "-l", str(exe)], capture_output=True, text=True, check=True)
        if "path @executable_path/../Frameworks " not in otool.stdout:
            run_checked(["install_name_tool", "-add_rpath", "@executable_path/../Frameworks", str(exe)])

        sign_target = "-" if identity == "-" else cert_sha1
        run_checked(["codesign", "--force", "--sign", sign_target, str(stage_app)])
        if not verify_bundle_signature(stage_app, cert_sha1):
            die(f"Signed preview bundle failed verification: {stage_app}")

        staged_fp_file = stage_dir / "fingerprint"
        staged_fp_file.write_text(staged_fp_value + "\n", encoding="utf-8")
        transactional_swap(app, stage_app, staged_fp_file)
        return staged_fp_value
    finally:
        shutil.rmtree(stage_dir, ignore_errors=True)


def build_open_command(app: Path, wait: bool = True) -> list[str]:
    args = ["/usr/bin/open", "-n", "-g"]
    if wait:
        args.append("-W")
    args.extend(["--env", "GLOSSA_STUBS=1"])
    batch = os.environ.get("GLOSSA_PREVIEW_BATCH", "")
    scene = os.environ.get("GLOSSA_DEBUG_SCENE", "")
    if batch:
        batch_path = Path(batch)
        if not batch.startswith("/") or not batch_path.is_file():
            die("Use an absolute preview batch manifest path.", 64)
        args.extend(["--env", f"GLOSSA_PREVIEW_BATCH={batch}"])
        if scene:
            if not SCENE_RE.match(scene):
                sys.exit(64)
            args.extend(["--env", f"GLOSSA_DEBUG_SCENE={scene}"])
    else:
        if not scene:
            die("Select a preview scene", 64)
        if not SCENE_RE.match(scene):
            sys.exit(64)
        args.extend(["--env", f"GLOSSA_DEBUG_SCENE={scene}"])

    for key in PASSTHROUGH_ENV_KEYS:
        value = os.environ.get(key, "")
        if value:
            args.extend(["--env", f"{key}={value}"])

    output = os.environ.get("GLOSSA_PREVIEW_OUTPUT", "")
    if output:
        args.extend(["--stdout", f"{output}.log", "--stderr", f"{output}.err"])

    args.extend([str(app), "--args", "-didShowOnboarding", "YES"])
    return args


def cmd_pack(root: Path, app: Path, bin_raw: str) -> None:
    if app.is_symlink():
        die(f"Invalid destination symlink: {app}")
    identity = os.environ.get("GLOSSA_SIGN_IDENTITY") or DEFAULT_IDENTITY
    cert_sha1 = resolve_signing_fingerprint(identity)
    bin_dir = Path(bin_raw)
    locate_build_inputs(bin_dir)
    lock_path = app.parent / ".bundle.lock"
    with KernelFileLock(lock_path) as lock:
        lock.acquire(exclusive=True)
        pack_under_exclusive_lock(root, app, bin_dir, identity, cert_sha1)


def cmd_run(root: Path, app: Path, bin_raw: str) -> None:
    if app.is_symlink():
        die(f"Invalid destination symlink: {app}")
    open_cmd = build_open_command(app, wait=True)
    identity = os.environ.get("GLOSSA_SIGN_IDENTITY") or DEFAULT_IDENTITY
    cert_sha1 = resolve_signing_fingerprint(identity)
    bin_dir = Path(bin_raw)
    resources_dir = root / "Resources"
    info_plist_src = resources_dir / "Info.plist"
    lock_path = app.parent / ".bundle.lock"

    def current_cache_ready() -> bool:
        binary, frameworks = locate_build_inputs(bin_dir)
        resource_files = collect_resource_files(resources_dir)
        source_fp = compute_fingerprint(binary, frameworks, info_plist_src, resource_files, identity, cert_sha1)
        return cache_matches(app, source_fp, cert_sha1)

    with KernelFileLock(lock_path) as lock:
        for _attempt in range(5):
            lock.acquire(exclusive=False)
            if current_cache_ready():
                proc = subprocess.run(open_cmd)
                sys.exit(proc.returncode)
            lock.release()

            got_exclusive = lock.acquire_exclusive_or_reuse_shared(current_cache_ready)
            if not got_exclusive:
                proc = subprocess.run(open_cmd)
                sys.exit(proc.returncode)

            published_fp = pack_under_exclusive_lock(root, app, bin_dir, identity, cert_sha1)
            lock.downgrade_to_shared()
            if cache_matches(app, published_fp, cert_sha1):
                proc = subprocess.run(open_cmd)
                sys.exit(proc.returncode)
            lock.release()
    die(f"Concurrent modifications prevented running a consistent preview bundle: {app}")


def cmd_promote(app: Path, staged_raw: str) -> None:
    staged_app = validate_app_path(staged_raw)
    if staged_app.is_symlink() or not staged_app.is_dir() or app.is_symlink():
        die("Invalid staged or destination preview app path.")
    staged_fp_file = Path(str(staged_app) + ".fingerprint")
    staged_fp_value = read_fingerprint_file(staged_fp_file)
    if not staged_fp_value:
        die(f"Missing fingerprint on staged preview bundle: {staged_app}")

    identity = os.environ.get("GLOSSA_SIGN_IDENTITY") or DEFAULT_IDENTITY
    cert_sha1 = resolve_signing_fingerprint(identity)
    if not verify_bundle_signature(staged_app, cert_sha1):
        die(f"Staged preview bundle failed signature or certificate check: {staged_app}")

    lock_path = app.parent / ".bundle.lock"
    with KernelFileLock(lock_path) as lock:
        lock.acquire(exclusive=True)
        if cache_matches(app, staged_fp_value, cert_sha1):
            shutil.rmtree(staged_app, ignore_errors=True)
            try:
                staged_fp_file.unlink()
            except FileNotFoundError:
                pass
            return

        ensure_replaceable_destination(app)
        app.parent.mkdir(parents=True, exist_ok=True)
        # WHY: Stage on the destination volume so each rename is atomic.
        incoming_dir = Path(tempfile.mkdtemp(prefix=".promote.", dir=str(app.parent)))
        try:
            incoming_app = incoming_dir / "GlossaPreview.app"
            incoming_fp = incoming_dir / "fingerprint"
            run_checked(["ditto", str(staged_app), str(incoming_app)])
            incoming_fp.write_text(staged_fp_value + "\n", encoding="utf-8")
            if not verify_bundle_signature(incoming_app, cert_sha1):
                die(f"Promoted staging copy failed verification: {incoming_app}")
            transactional_swap(app, incoming_app, incoming_fp)
        finally:
            shutil.rmtree(incoming_dir, ignore_errors=True)

        shutil.rmtree(staged_app, ignore_errors=True)
        try:
            staged_fp_file.unlink()
        except FileNotFoundError:
            pass


def cmd_open(app: Path) -> None:
    lease = os.environ.get("GLOSSA_PREVIEW_LEASE", "")
    has_render_output = bool(os.environ.get("GLOSSA_PREVIEW_OUTPUT") or os.environ.get("GLOSSA_PREVIEW_BATCH"))
    if not has_render_output and (not lease or not Path(lease).is_file()):
        die("Refusing unleased live preview launch. Use scripts/preview.sh instead.")
    # WHY: Waiting for a live preview to close would hold the shared lock across future rebuilds.
    open_cmd = build_open_command(app, wait=not bool(lease))
    lock_path = app.parent / ".bundle.lock"
    expected_fp = os.environ.get("GLOSSA_PREVIEW_EXPECTED_FINGERPRINT", "").strip()
    identity = os.environ.get("GLOSSA_SIGN_IDENTITY") or DEFAULT_IDENTITY
    expected_cert: str | None = resolve_signing_fingerprint(identity) if lease else None

    with KernelFileLock(lock_path) as lock:
        lock.acquire(exclusive=False)
        if lease:
            actual_fp = read_fingerprint_file(Path(str(app) + ".fingerprint"))
            if not actual_fp or (expected_fp and actual_fp != expected_fp):
                die(f"Preview bundle fingerprint missing or mismatched: {app}")
        if not verify_bundle_signature(app, expected_cert):
            die(f"Invalid or unsigned preview app: {app}")
        proc = subprocess.run(open_cmd)
        sys.exit(proc.returncode)


def unregister_one(lsregister: str, target: Path) -> None:
    last_err = ""
    for attempt in range(1, 4):
        proc = subprocess.run([lsregister, "-u", str(target)], capture_output=True, text=True)
        if proc.returncode == 0:
            return
        last_err = (proc.stderr or proc.stdout).strip()
        if attempt < 3:
            time.sleep(0.3)
    die(f"Failed to unregister {target} via {lsregister}: {last_err or 'unknown error'}")


def cmd_unregister(app: Path) -> None:
    lsregister = os.environ.get("GLOSSA_LSREGISTER") or DEFAULT_LSREGISTER
    if not (os.path.isfile(lsregister) and os.access(lsregister, os.X_OK)):
        die(f"LaunchServices tool not executable: {lsregister}")
    if not app.exists():
        die(f"Cannot unregister missing preview app: {app}")
    real_app = app.parent.resolve() / app.name
    unregister_one(lsregister, real_app)
    if str(real_app) != str(app) and app.exists():
        unregister_one(lsregister, app)


def main() -> None:
    if len(sys.argv) < 4:
        die("Expected pack, run, promote, open, or unregister with an absolute GlossaPreview.app path.", 64)
    root = Path(sys.argv[1])
    operation = sys.argv[2]
    app = validate_app_path(sys.argv[3])
    rest = sys.argv[4:]

    if operation == "pack":
        if len(rest) < 1:
            die("Missing SwiftPM directory", 64)
        cmd_pack(root, app, rest[0])
    elif operation == "run":
        if len(rest) < 1:
            die("Missing SwiftPM directory", 64)
        cmd_run(root, app, rest[0])
    elif operation == "promote":
        if len(rest) < 1:
            die("Missing staged preview app path", 64)
        cmd_promote(app, rest[0])
    elif operation == "open":
        cmd_open(app)
    elif operation == "unregister":
        cmd_unregister(app)
    else:
        die("Expected pack, run, promote, open, or unregister.", 64)


if __name__ == "__main__":
    main()
PY

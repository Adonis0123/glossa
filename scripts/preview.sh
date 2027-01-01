#!/usr/bin/env bash
# scripts/preview.sh [scene] [--dark] [--snapshot <absolute output prefix>]
# A live preview watches Sources once per second. Close with Ctrl-C. A failed
# build leaves the last working window open. --snapshot renders and exits.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"
scene=onboarding
dark=0
output=""
while (( $# )); do
    case "$1" in
        --dark) dark=1 ;;
        --snapshot) output="${2:?Missing output prefix}"; shift ;;
        *) scene="$1" ;;
    esac
    shift
done
if [[ ! "$scene" =~ ^[[:alnum:]_-]+$ ]] || ! grep -Fq "\"$scene\"" Sources/Glossa/AppDelegate.swift; then
    echo "Unknown preview scene." >&2
    exit 64
fi
raw_tmp="$(mktemp -d)" || exit 1
[[ -n "$raw_tmp" && -d "$raw_tmp" ]] || { echo "Failed to create temporary directory." >&2; exit 1; }
tmp="$(cd "$raw_tmp" && pwd -P)" || exit 1
[[ -n "$tmp" && "$tmp" != "/" && "$tmp" != "$ROOT" && "$tmp" != "$ROOT/"* ]] \
    || { echo "Refusing unsafe temporary directory: $tmp" >&2; exit 1; }
lease=""
generation=0
heartbeat_pid=""
bundle_dir="$ROOT/build/.preview-cache.noindex/live"
slot_dir="${GLOSSA_PREVIEW_SLOT_DIR:-$HOME/Library/Caches/macos-app-preview/io.github.adonis0123.glossa.preview}"
slot_lock="$slot_dir/live.lock"
slot_json="$slot_dir/live.slot.json"
app="$bundle_dir/GlossaPreview.app"
app_exe="$app/Contents/MacOS/GlossaPreview"
session_token="$(python3 -c 'import uuid; print(uuid.uuid4().hex)')"
slot_claimed=0

claim_live_slot() {
    local current_lease="${1:-}"
    [[ ! -L "$slot_dir" ]] || { echo "Refusing symlinked preview slot directory: $slot_dir" >&2; exit 1; }
    mkdir -p "$slot_dir" "$bundle_dir"
    python3 - "$slot_lock" "$slot_json" "$session_token" "$$" "$current_lease" "$app_exe" <<'PY'
import fcntl, json, os, signal, subprocess, sys, tempfile, time
from pathlib import Path

lock_path, slot_path, token, my_pid_s, new_lease, app_exe = sys.argv[1:7]
my_pid = int(my_pid_s)
tmp_roots = tuple(
    os.path.realpath(p)
    for p in {tempfile.gettempdir(), "/tmp", "/private/tmp"}
    if p
)

def is_safe_lease_path(raw: str) -> bool:
    if not raw or not os.path.isabs(raw):
        return False
    p = Path(raw)
    if p.is_symlink():
        return False
    parent_real = os.path.realpath(str(p.parent))
    return any(parent_real == r or parent_real.startswith(r + os.sep) for r in tmp_roots)

def pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True

def pid_command(pid: int) -> str:
    proc = subprocess.run(["ps", "-p", str(pid), "-o", "command="], capture_output=True, text=True, check=False)
    return proc.stdout.strip() if proc.returncode == 0 else ""

def preview_app_pids(exes: set[str]) -> list[int]:
    proc = subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True, check=False)
    out = []
    for line in proc.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[1].strip() in exes:
            try:
                out.append(int(parts[0]))
            except ValueError:
                pass
    return out

def stop_pid(pid: int, timeout: float = 2.0) -> None:
    if pid <= 1 or pid == my_pid or not pid_alive(pid):
        return
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and pid_alive(pid):
        time.sleep(0.05)

with open(lock_path, "a+", encoding="utf-8") as lf:
    fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
    slot_p = Path(slot_path)
    prev = None
    if slot_p.is_file() and not slot_p.is_symlink():
        try:
            prev = json.loads(slot_p.read_text(encoding="utf-8"))
        except Exception:
            prev = None
    stop_exes = {app_exe}
    if isinstance(prev, dict) and prev.get("token") != token:
        prev_exe = str(prev.get("appExecutable") or "")
        if os.path.isabs(prev_exe) and prev_exe.endswith("/GlossaPreview.app/Contents/MacOS/GlossaPreview"):
            stop_exes.add(prev_exe)
        old_lease = str(prev.get("leasePath") or "")
        if is_safe_lease_path(old_lease):
            for suffix in ("", ".closed"):
                target = Path(old_lease + suffix)
                if not target.is_symlink():
                    try:
                        target.unlink()
                    except OSError:
                        pass
        old_watcher = prev.get("watcherPid")
        if isinstance(old_watcher, int) and old_watcher != my_pid and pid_alive(old_watcher):
            cmd = pid_command(old_watcher)
            if "preview.sh" in cmd or "macos-dev.py" in cmd:
                stop_pid(old_watcher, timeout=2.0)
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline and preview_app_pids(stop_exes):
        time.sleep(0.1)
    for app_pid in preview_app_pids(stop_exes):
        stop_pid(app_pid, timeout=1.0)
    payload = {
        "token": token,
        "watcherPid": my_pid,
        "leasePath": new_lease,
        "appExecutable": app_exe,
    }
    tmp_slot = slot_p.with_name(f".slot-{my_pid}.tmp")
    tmp_slot.write_text(json.dumps(payload) + "\n", encoding="utf-8")
    os.replace(tmp_slot, slot_p)
PY
    slot_claimed=1
}

slot_is_ours() {
    python3 - "$slot_json" "$session_token" <<'PY'
import json, sys
from pathlib import Path
p = Path(sys.argv[1])
if not p.is_file():
    sys.exit(1)
try:
    data = json.loads(p.read_text(encoding="utf-8"))
except Exception:
    sys.exit(1)
sys.exit(0 if data.get("token") == sys.argv[2] else 1)
PY
}

# WHY: The app quits by itself once its lease is gone. This only steps in when it does not, and never touches the app of a newer session.
release_live_slot() {
    [[ "$slot_claimed" == "1" ]] || return 0
    python3 - "$slot_lock" "$slot_json" "$session_token" "$app_exe" <<'PY'
import fcntl, json, os, signal, subprocess, sys, time
from pathlib import Path
lock_path, slot_path, token, app_exe = sys.argv[1:5]

def app_pids():
    proc = subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True, check=False)
    rows = [line.strip().split(None, 1) for line in proc.stdout.splitlines()]
    return [int(row[0]) for row in rows if len(row) == 2 and row[1].strip() == app_exe]

def stop_app():
    for step in (None, signal.SIGTERM, signal.SIGKILL):
        for pid in app_pids() if step else []:
            try:
                os.kill(pid, step)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            if not app_pids():
                return
            time.sleep(0.1)
    print("The preview app is still running: " + " ".join(map(str, app_pids())), file=sys.stderr)

if not Path(lock_path).parent.is_dir():
    sys.exit(0)
with open(lock_path, "a+", encoding="utf-8") as lf:
    fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
    p = Path(slot_path)
    if p.is_file() and not p.is_symlink():
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
        except Exception:
            data = {}
        if data.get("token") == token:
            stop_app()
            try:
                os.unlink(p)
            except OSError:
                pass
PY
}

stop_heartbeat() {
    if [[ -n "${heartbeat_pid:-}" ]]; then
        kill "$heartbeat_pid" 2>/dev/null || true
        wait "$heartbeat_pid" 2>/dev/null || true
        heartbeat_pid=""
    fi
}
start_heartbeat() {
    local target="$1" parent_pid="$$"
    stop_heartbeat
    # WHY: The preview lease must survive slow builds and expire if the watcher dies.
    python3 - "$target" "$parent_pid" <<'PY' &
import os, signal, sys, time

path = sys.argv[1]
parent_pid = int(sys.argv[2])
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
signal.signal(signal.SIGINT, lambda *_: sys.exit(0))

def parent_alive():
    if os.getppid() != parent_pid:
        return False
    try:
        os.kill(parent_pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True

while os.path.exists(path) and parent_alive():
    try:
        os.utime(path, None)
    except OSError:
        break
    for _ in range(8):
        time.sleep(0.5)
        if not os.path.exists(path) or not parent_alive():
            sys.exit(0)
PY
    heartbeat_pid=$!
}
close_preview() {
    stop_heartbeat
    if [[ -n "$lease" ]]; then
        rm -f "$lease" "${lease}.closed"
        lease=""
    fi
}
exit_if_closed() {
    if [[ -n "$lease" && -f "${lease}.closed" ]]; then
        echo "Preview window closed; stopping watcher."
        exit 0
    fi
}
cleanup() {
    close_preview
    release_live_slot
    if [[ -n "${tmp:-}" && "$tmp" != "/" && "$tmp" != "$ROOT" && "$tmp" != "$ROOT/"* && -d "$tmp" ]]; then
        rm -rf "$tmp"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
export GLOSSA_DEBUG_SCENE="$scene" GLOSSA_DEBUG_DARK="$dark"
unset GLOSSA_PREVIEW_OUTPUT GLOSSA_PREVIEW_LEASE GLOSSA_PREVIEW_BATCH GLOSSA_PREVIEW_EXPECTED_FINGERPRINT
if [[ -n "$output" ]]; then
    [[ "$output" == /* ]] || { echo "Use an absolute output prefix." >&2; exit 64; }
    snap_app="$ROOT/build/.preview-cache.noindex/current/GlossaPreview.app"
    swift build -j 4
    bin="$(swift build --show-bin-path)"
    GLOSSA_PREVIEW_OUTPUT="$output" scripts/preview-bundle.sh run "$snap_app" "$bin"
    [[ -f "$output-0-0.png" ]] || { echo "No preview image found. Check $output.err" >&2; exit 1; }
    exit 0
fi
claim_live_slot ""
while true; do
    touch "$tmp/stamp"
    staged_dir="$tmp/staged"
    staged_app="$staged_dir/GlossaPreview.app"
    rm -rf "$staged_dir"
    mkdir -p "$staged_dir"
    if swift build -j 4 \
        && bin="$(swift build --show-bin-path)" \
        && scripts/preview-bundle.sh pack "$staged_app" "$bin" \
        && staged_fp="$(cat "$staged_app.fingerprint")" \
        && scripts/preview-bundle.sh promote "$app" "$staged_app"; then
        # WHY: Closed while this build ran. Opening the new one would bring back what was just put away.
        exit_if_closed
        close_preview
        generation=$((generation + 1))
        lease="$tmp/active-$generation"
        touch "$lease"
        claim_live_slot "$lease"
        if GLOSSA_PREVIEW_LEASE="$lease" GLOSSA_PREVIEW_EXPECTED_FINGERPRINT="$staged_fp" \
            scripts/preview-bundle.sh open "$app"; then
            start_heartbeat "$lease"
            echo "Previewing $scene (single-instance, no menu-bar icon). Close the window or press Ctrl-C to stop."
        else
            rm -f "$lease" "${lease}.closed"
            lease=""
            echo "Failed to launch preview. Waiting for the next change." >&2
        fi
    else
        echo "Build or pack failed. Waiting for the next change." >&2
    fi
    rm -rf "$staged_dir"
    while [[ -z "$(find Sources -name '*.swift' -newer "$tmp/stamp" -print -quit)" ]]; do
        exit_if_closed
        if ! slot_is_ours; then
            echo "Preview replaced by a newer session; exiting."
            exit 0
        fi
        sleep 1
    done
done

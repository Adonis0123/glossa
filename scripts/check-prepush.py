from __future__ import annotations

import ast
import importlib.util
import io
import json
import re
import shutil
import subprocess
import sys
import tokenize
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SLASH_EXTS = {".swift", ".cs", ".js", ".mjs", ".ts"}
HASH_EXTS = {".sh", ".ps1", ".yml", ".yaml", ".rb"}
XML_EXTS = {".xml", ".xaml", ".csproj"}
CODE_EXTS = SLASH_EXTS | HASH_EXTS | XML_EXTS | {".py"}


def run_step(label: str, cmd: list[str]) -> bool:
    print(f"[prepush] {label}")
    result = subprocess.run(cmd, cwd=ROOT)
    return result.returncode == 0


def check_conformance_schemas() -> bool:
    print("[prepush] Validate shared conformance JSON schemas")
    conformance_dir = ROOT / "shared" / "conformance"
    for path in sorted(conformance_dir.glob("*.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        if data.get("schemaVersion") != 1:
            print(f"error: invalid schemaVersion in {path.relative_to(ROOT)}", file=sys.stderr)
            return False
    pending_path = ROOT / "windows" / "conformance-pending.json"
    pending = json.loads(pending_path.read_text(encoding="utf-8"))
    if not isinstance(pending, list):
        print("error: windows/conformance-pending.json must be a JSON list", file=sys.stderr)
        return False
    return True


def check_swift_test_line_budget() -> bool:
    print("[prepush] Check Swift test nonblank-line budget")
    budget_path = ROOT / ".test-budget.json"
    tests_dir = ROOT / "Tests"
    if not budget_path.is_file() or not tests_dir.is_dir():
        return True
    limits = json.loads(budget_path.read_text(encoding="utf-8"))
    expected = limits.get("nonblank lines")
    actual = sum(
        1
        for path in tests_dir.rglob("*.swift")
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines()
        if line.strip()
    )
    if actual != expected:
        print(
            f"error: Tests/**/*.swift nonblank lines = {actual}, .test-budget.json expects {expected}. "
            "Run python3 scripts/check-test-budget.py --tighten on macOS or keep line count exact.",
            file=sys.stderr,
        )
        return False
    return True


def load_ratchet_config() -> tuple[re.Pattern[str] | None, re.Pattern[str]]:
    spec = importlib.util.spec_from_file_location("comment_ratchet", ROOT / "scripts" / "comment-ratchet.py")
    if spec is None or spec.loader is None:
        raise RuntimeError("Cannot load scripts/comment-ratchet.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    baseline = json.loads((ROOT / ".comment-baseline.json").read_text(encoding="utf-8"))
    cfg = baseline.get("config", {})
    excludes = cfg.get("exclude", [])
    markers = mod.DEFAULT_MARKERS + cfg.get("extraMarkers", [])
    exclude_re = re.compile("|".join(excludes)) if excludes else None
    marker_re = re.compile("|".join(markers))
    return exclude_re, marker_re


def resolve_base_ref() -> str | None:
    for ref in ("@{u}", "origin/main", "HEAD"):
        probe = subprocess.run(
            ["git", "rev-parse", "--verify", "--quiet", ref],
            cwd=ROOT,
            capture_output=True,
            text=True,
        )
        if probe.returncode == 0 and probe.stdout.strip():
            return ref
    return None


def collect_changed_files(base_ref: str | None) -> list[str]:
    changed: set[str] = set()
    if base_ref:
        diff_names = subprocess.run(
            ["git", "diff", "--name-only", "-z", base_ref],
            cwd=ROOT,
            capture_output=True,
            check=True,
        ).stdout
        changed.update(p for p in diff_names.decode("utf-8", errors="ignore").split("\0") if p)
    untracked = subprocess.run(
        ["git", "ls-files", "--others", "--exclude-standard", "-z"],
        cwd=ROOT,
        capture_output=True,
        check=True,
    ).stdout
    changed.update(p for p in untracked.decode("utf-8", errors="ignore").split("\0") if p)
    return sorted(changed)


def read_base_blob(base_ref: str | None, rel: str) -> str:
    if not base_ref:
        return ""
    probe = subprocess.run(
        ["git", "show", f"{base_ref}:{rel}"],
        cwd=ROOT,
        capture_output=True,
    )
    if probe.returncode != 0:
        return ""
    return probe.stdout.decode("utf-8", errors="ignore")


def python_comment_blocks(text: str) -> list[list[tuple[int, str]]]:
    # WHY: tokenize distinguishes real # comments from # text inside multiline string literals.
    lines = text.splitlines()
    comment_lines: list[tuple[int, str]] = []
    try:
        tokens = tokenize.generate_tokens(io.StringIO(text).readline)
        for tok in tokens:
            if tok.type == tokenize.COMMENT:
                lineno, col = tok.start
                if lineno == 1 and tok.string.startswith("#!"):
                    continue
                if 0 < lineno <= len(lines) and not lines[lineno - 1][:col].strip():
                    comment_lines.append((lineno, lines[lineno - 1]))
    except (tokenize.TokenError, IndentationError):
        return []
    blocks: list[list[tuple[int, str]]] = []
    current: list[tuple[int, str]] = []
    prev_line = -10
    for lineno, line in comment_lines:
        if current and lineno != prev_line + 1:
            blocks.append(current)
            current = []
        current.append((lineno, line))
        prev_line = lineno
    if current:
        blocks.append(current)
    return blocks


def python_docstring_lines(text: str) -> set[int]:
    # WHY: cloc counts Python triple-quoted docstrings as un-marked comments.
    try:
        tree = ast.parse(text)
    except SyntaxError:
        return set()
    lines = text.splitlines()
    doc_lines: set[int] = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and node.body:
            first = node.body[0]
            if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant) and isinstance(first.value.value, str):
                start = getattr(first, "lineno", None)
                end = getattr(first, "end_lineno", start)
                if start is not None and end is not None:
                    doc_lines.update(range(start, end + 1))
        elif isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
            start = getattr(node, "lineno", None)
            end = getattr(node, "end_lineno", start)
            if start is not None and end is not None and 0 < start <= len(lines):
                stripped = lines[start - 1].lstrip()
                if stripped.startswith(('"""', "'''", 'r"""', "r'''", 'f"""', "f'''")):
                    doc_lines.update(range(start, end + 1))
    return doc_lines


def comment_line_blocks(path: Path, text: str) -> list[list[tuple[int, str]]]:
    ext = path.suffix.lower()
    if ext == ".py":
        return python_comment_blocks(text)
    lines = text.splitlines()
    blocks: list[list[tuple[int, str]]] = []
    current: list[tuple[int, str]] = []
    in_block = False
    for idx, line in enumerate(lines, start=1):
        stripped = line.lstrip()
        if ext in SLASH_EXTS:
            if in_block:
                current.append((idx, line))
                if "*/" in stripped:
                    in_block = False
                    blocks.append(current)
                    current = []
            elif stripped.startswith("/*"):
                if current:
                    blocks.append(current)
                    current = []
                current.append((idx, line))
                if "*/" in stripped[2:]:
                    blocks.append(current)
                    current = []
                else:
                    in_block = True
            elif stripped.startswith("//"):
                current.append((idx, line))
            elif current:
                blocks.append(current)
                current = []
        elif ext in HASH_EXTS:
            if stripped.startswith("#") and not (idx == 1 and stripped.startswith("#!")):
                current.append((idx, line))
            elif current:
                blocks.append(current)
                current = []
        elif ext in XML_EXTS:
            if in_block:
                current.append((idx, line))
                if "-->" in stripped:
                    in_block = False
                    blocks.append(current)
                    current = []
            elif stripped.startswith("<!--"):
                if current:
                    blocks.append(current)
                    current = []
                current.append((idx, line))
                if "-->" in stripped[4:]:
                    blocks.append(current)
                    current = []
                else:
                    in_block = True
            elif current:
                blocks.append(current)
                current = []
    if current:
        blocks.append(current)
    return blocks


def unmarked_comment_entries(path: Path, text: str, marker_re: re.Pattern[str]) -> list[tuple[int, str]]:
    lines = text.splitlines()
    entries: list[tuple[int, str]] = []
    for block in comment_line_blocks(path, text):
        if any(marker_re.search(line) for _, line in block):
            continue
        for lineno, line in block:
            entries.append((lineno, line.strip()))
    if path.suffix.lower() == ".py":
        for lineno in sorted(python_docstring_lines(text)):
            preview = lines[lineno - 1].strip() if 0 < lineno <= len(lines) else ""
            entries.append((lineno, f"(python docstring counted by cloc) {preview}"))
    return entries


def check_comments_fallback() -> bool:
    print(
        "[prepush] cloc not found; running diff-based comment-ratchet fallback "
        "(install cloc for full baseline verification)",
        file=sys.stderr,
    )
    exclude_re, marker_re = load_ratchet_config()
    base_ref = resolve_base_ref()
    changed_files = collect_changed_files(base_ref)
    violations: list[str] = []
    for rel in changed_files:
        if exclude_re and exclude_re.search(rel):
            continue
        path = ROOT / rel
        if not path.is_file() or path.suffix.lower() not in CODE_EXTS:
            continue
        current_text = path.read_text(encoding="utf-8", errors="ignore")
        base_text = read_base_blob(base_ref, rel)
        base_entries = unmarked_comment_entries(path, base_text, marker_re) if base_text else []
        current_entries = unmarked_comment_entries(path, current_text, marker_re)
        if len(current_entries) > len(base_entries):
            violations.append(f"  {rel}: unmarked comments grew {len(base_entries)} -> {len(current_entries)}")
            for lineno, preview in current_entries:
                violations.append(f"    {rel}:{lineno}: {preview}")
    if violations:
        print("comment-ratchet fallback: unmarked full-line comments increased (add WHY:/HACK(<issue>)/ADR-<n> or remove):", file=sys.stderr)
        for item in violations:
            print(item, file=sys.stderr)
        return False
    print("[prepush] diff-based comment check ok")
    return True


def check_comments() -> bool:
    if shutil.which("cloc") is not None:
        return run_step("Check comment baseline (cloc)", [sys.executable, "scripts/comment-ratchet.py", "check"])
    return check_comments_fallback()


def main() -> int:
    checks = [
        run_step("Check generated L1 contracts", [sys.executable, "shared/scripts/generate.py", "--check"]),
        run_step("Check macOS shared contract parity", [sys.executable, "shared/scripts/check_macos_parity.py"]),
        check_conformance_schemas(),
        check_swift_test_line_budget(),
        check_comments(),
        run_step("Check unstaged whitespace/conflict markers", ["git", "diff", "--check"]),
        run_step("Check staged whitespace/conflict markers", ["git", "diff", "--cached", "--check"]),
    ]
    if not all(checks):
        print("[prepush] FAILED", file=sys.stderr)
        return 1
    print("[prepush] ALL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())

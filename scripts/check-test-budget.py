import argparse
import json
import os
import subprocess
import tempfile
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUDGET = ROOT / ".test-budget.json"
DEFAULT_JOBS = 2


def parse_jobs(raw, source):
    try:
        jobs = int(raw)
    except ValueError as error:
        raise SystemExit(f"Invalid {source}={raw!r}: expected an integer >= 1.") from error
    if jobs < 1:
        raise SystemExit(f"Invalid {source}={raw!r}: expected an integer >= 1.")
    return jobs


def default_jobs():
    raw = os.environ.get("GLOSSA_SWIFT_JOBS", "").strip()
    return parse_jobs(raw, "GLOSSA_SWIFT_JOBS") if raw else DEFAULT_JOBS


def cli_jobs(raw):
    try:
        jobs = int(raw)
    except ValueError as error:
        raise argparse.ArgumentTypeError("expected an integer >= 1") from error
    if jobs < 1:
        raise argparse.ArgumentTypeError("expected an integer >= 1")
    return jobs


def measure(stream):
    functions = {}
    finished = Counter()
    started_cases = Counter()
    cases = Counter()
    runs = Counter()
    for line in stream:
        record = json.loads(line)
        if record["version"] != 0:
            raise SystemExit("Unsupported Swift Testing event stream version")
        payload = record["payload"]
        kind = payload["kind"]
        if record["kind"] == "test" and kind == "function":
            functions[payload["id"]] = payload["isParameterized"]
        elif kind in ("runStarted", "runEnded"):
            runs[kind] += 1
        elif kind == "testEnded":
            finished[payload["testID"]] += 1
        elif kind == "testCaseStarted":
            started_cases[payload["testID"]] += 1
        elif kind == "testCaseEnded":
            cases[payload["testID"]] += 1
        elif kind == "testSkipped":
            raise SystemExit(f"Skipped test: {payload['testID']}")

    tests = ROOT / "Tests"
    missing = {p.name for p in tests.glob("*Tests") if p.is_dir()} - {f.split(".")[0] for f in functions}
    if missing or not functions or not runs["runEnded"] or runs["runStarted"] != runs["runEnded"]:
        raise SystemExit(f"Incomplete Swift Testing run. Missing targets: {sorted(missing)}")
    if started_cases != cases or cases.keys() - functions.keys():
        raise SystemExit("Incomplete or unrecognized Swift Testing case events")
    # WHY: Swift Testing v0 emits case events only for parameterized functions.
    for name, parameterized in functions.items():
        if finished[name] != 1 or parameterized != (cases[name] > 0):
            raise SystemExit(f"Incomplete or repeated test: {name}")

    lines = sum(1 for path in tests.rglob("*.swift") for line in path.read_text().splitlines() if line.strip())
    executions = sum(cases[name] if parameterized else 1 for name, parameterized in functions.items())
    return {"functions": len(functions), "cases": executions, "nonblank lines": lines}


def check_budget(counts, tighten):
    try:
        limits = json.loads(BUDGET.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise SystemExit(f"Cannot read {BUDGET.name}: {error}") from error
    if not isinstance(limits, dict) or limits.keys() != counts.keys() or any(
        type(limit) is not int or limit <= 0 for limit in limits.values()
    ):
        raise SystemExit(f"Invalid limits in {BUDGET.name}. Restore the last verified budget.")
    for metric, actual in counts.items():
        print(f"Test {metric}: {actual} / {limits[metric]}")
    if any(actual > limits[metric] for metric, actual in counts.items()):
        raise SystemExit("Test budget exceeded. Remove redundant coverage first. See CONTRIBUTING.md.")
    if counts == limits:
        return
    if not tighten:
        raise SystemExit("Tests shrank. Run python3 scripts/check-test-budget.py --tighten and include the updated budget.")
    BUDGET.write_text(json.dumps(counts, indent=2) + "\n", encoding="utf-8")
    print(f"Tightened {BUDGET.name}.")


def main():
    parser = argparse.ArgumentParser(description="Run all Swift tests and check the suite size.")
    parser.add_argument(
        "-j",
        "--jobs",
        type=cli_jobs,
        default=None,
        help="Maximum parallel Swift compiler jobs (default: GLOSSA_SWIFT_JOBS or 2).",
    )
    parser.add_argument("--tighten", action="store_true", help="Record reductions only after a successful full run.")
    args = parser.parse_args()
    jobs = args.jobs if args.jobs is not None else default_jobs()
    with tempfile.TemporaryDirectory() as directory:
        events = Path(directory) / "tests.jsonl"
        result = subprocess.run(["swift", "test", "-j", str(jobs), "--event-stream-version", "0",
                                 "--event-stream-output-path", events], cwd=ROOT)
        if result.returncode:
            raise SystemExit(result.returncode)
        try:
            with events.open(encoding="utf-8") as stream:
                counts = measure(stream)
        except (OSError, ValueError, KeyError) as error:
            raise SystemExit(f"Cannot measure the Swift test suite: {error}") from error
    check_budget(counts, args.tighten)


if __name__ == "__main__":
    main()

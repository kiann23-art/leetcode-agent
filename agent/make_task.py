# Builds the task text for one puzzle: the public problem description, starter code and header,
# the pow-fix line, and agent/task-instructions.txt. The real protection is that only three dataset fields are
# ever used; before writing, it also runs a sanity check (no test markers, no copy of the reference answer)
# and prints only "task ok" and counts (never any puzzle text).
#
# Usage: python3.12 -I agent/make_task.py DATASET_DIR TASK_ID OUT_FILE
#   DATASET_DIR: a LeetCodeDataset clone at commit 182cd19f (agent/run_one.sh passes LC_DATASET_DIR).
# Exit codes: 0 = task ok, 4 = any problem (one plain line says what).
# Read-only on the dataset. Uses ONLY problem_description, starter_code and prompt (the header).
# Never reads into the task, and never prints, test, completion, response, input_output or query.
# The one exception: completion (the reference answer) is kept in memory only for the sanity check that it is
# NOT in the task.
# Note: Python must parse each JSON line whole to find the puzzle, so the other fields pass through memory
# while parsing; they are dropped right away and never used.
import gzip
import json
import re
import subprocess
import sys
from pathlib import Path

DATA_REL = Path("data") / "LeetCodeDataset-v0.3.1-test.jsonl.gz"
EXPECTED_COMMIT = "182cd19f"
INSTRUCTIONS_FILE = Path(__file__).resolve().parent / "task-instructions.txt"
USED_FIELDS = ("problem_description", "starter_code", "prompt")
HEADER_NOTE = (
    "When your solution is graded, this header runs first, then your solution. "
    "Do not copy it into your solution file."
)
POW_FIX = "from builtins import pow"
FORBIDDEN = ("def check(candidate", "assert candidate")


def stop(message: str) -> None:
    print(f"make_task failed: {message}")
    sys.exit(4)


def check_dataset(dataset: Path) -> None:
    """Same idea as grader/grade.sh: right commit, no uncommitted changes."""
    try:
        head = subprocess.run(
            ["git", "-C", str(dataset), "rev-parse", "HEAD"], capture_output=True, text=True, check=True
        ).stdout.strip()
        dirty = subprocess.run(
            ["git", "-C", str(dataset), "--no-optional-locks", "status", "--porcelain"],
            capture_output=True, text=True, check=True,
        ).stdout
    except Exception:
        stop("cannot read the dataset's git state")
    if not head.startswith(EXPECTED_COMMIT):
        stop(f"dataset is at commit {head[:12]}, expected {EXPECTED_COMMIT}")
    if dirty.strip():
        stop("dataset copy has uncommitted changes")


def load_puzzle(data_file: Path, task_id: str) -> tuple[dict, str]:
    """Return the three allowed fields, and the reference answer (for the proof only)."""
    with gzip.open(data_file, "rt", encoding="utf-8") as f:
        for line in f:
            record = json.loads(line)
            if record.get("task_id") != task_id:
                continue
            for k in USED_FIELDS:
                if not isinstance(record.get(k), str):
                    stop(f"field {k} is missing or not text")
            kept = {k: record[k] for k in USED_FIELDS}
            reference = record.get("completion") or ""
            return kept, reference
    stop(f"no puzzle with task_id {task_id}")


def build_text(fields: dict, instructions: str) -> str:
    return (
        "You are solving one LeetCode-style puzzle in Python 3.12.\n\n"
        f"PROBLEM\n{fields['problem_description'].rstrip()}\n\n"
        f"STARTER CODE\n{fields['starter_code'].rstrip()}\n\n"
        f"HEADER\n{HEADER_NOTE}\n{fields['prompt'].rstrip()}\n{POW_FIX}\n\n"
        f"{instructions}"
    )


def main() -> None:
    if len(sys.argv) != 4:
        stop("usage: python3.12 -I agent/make_task.py DATASET_DIR TASK_ID OUT_FILE")
    dataset, task_id, out_file = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*", task_id):
        stop("TASK_ID must be letters, digits and dashes only")
    if out_file.exists():
        stop(f"output file already exists: {out_file}")

    check_dataset(dataset)
    try:
        instructions = INSTRUCTIONS_FILE.read_text(encoding="utf-8")
    except OSError:
        stop(f"cannot read {INSTRUCTIONS_FILE}")
    if not instructions.startswith("INSTRUCTIONS\n"):
        stop("agent/task-instructions.txt must start with the line INSTRUCTIONS")

    fields, reference = load_puzzle(dataset / DATA_REL, task_id)
    text = build_text(fields, instructions)

    # Proof, before anything is written.
    counts = {p: text.count(p) for p in FORBIDDEN}
    if any(counts.values()):
        stop("task text contains test-like text: " + ", ".join(f"{p!r}={n}" for p, n in counts.items()))
    reference = reference.strip()
    if not reference:
        stop("reference answer missing, so its absence cannot be proven")
    if reference in text:  # exact whole-answer match only
        stop("task text contains the reference answer")
    del reference

    try:
        with open(out_file, "x", encoding="utf-8") as f:
            f.write(text)
    except OSError:
        stop(f"cannot write {out_file}")

    print("task ok")
    print(" | ".join(f"{p}: {n}" for p, n in counts.items()) + " | reference answer found: no")


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as e:  # never print data, only the error type
        print(f"make_task failed: unexpected {type(e).__name__}")
        sys.exit(4)

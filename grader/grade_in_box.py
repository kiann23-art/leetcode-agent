"""Runs INSIDE the locked box only (started by grader/grade.sh).

Grades one answer, piped in on standard input, against /puzzle/puzzle.json,
using the dataset's own, unmodified eval_lcd/execution.py.
Exit codes: 0 = PASS, 1 = FAIL, 2 = grader error.
"""
import json
import sys

# python3 -I skips PYTHONPATH and the script's own folder, so add /lcd ourselves.
sys.path.insert(0, "/lcd")

PUZZLE_PATH = "/puzzle/puzzle.json"
TIMEOUT = 3.0  # seconds; same as the dataset's default
POW_FIX = "\nfrom builtins import pow\n"  # see docs/KNOWN_ISSUES.md
POW_RISKS = ("from math import *", "from math import pow", "pow =")
FIELDS = ("task_id", "prompt", "test", "entry_point")


def error(message):
    print(f"grader error: {message}", file=sys.stderr)
    return 2


def main():
    if len(sys.argv) not in (2, 3):
        return error("usage: grade_in_box.py TASK_ID [TIMEOUT_SECONDS]")
    task_id = sys.argv[1]
    timeout = TIMEOUT
    if len(sys.argv) == 3:
        try:
            timeout = float(sys.argv[2])
        except ValueError:
            return error(f"timeout must be a number, got {sys.argv[2]!r}")
        if not 1 <= timeout <= 120:
            return error(f"timeout must be from 1 to 120 seconds, got {sys.argv[2]!r}")

    try:
        from eval_lcd.execution import check_correctness
    except Exception as e:
        return error(f"cannot import eval_lcd.execution: {e}")

    try:
        with open(PUZZLE_PATH, encoding="utf-8") as f:
            puzzle = json.load(f)
    except Exception as e:
        return error(f"cannot read {PUZZLE_PATH}: {e}")
    if not all(isinstance(puzzle.get(k), str) for k in FIELDS):
        return error(f"puzzle file must have text fields {FIELDS}")
    if puzzle["task_id"] != task_id:
        return error(f"puzzle file is for {puzzle['task_id']!r}, not {task_id!r}")

    try:
        answer = sys.stdin.buffer.read().decode("utf-8")
    except Exception as e:
        return error(f"cannot read the answer: {e}")

    for risk in POW_RISKS:
        if risk in answer:
            print(f"WARNING {task_id}: answer contains {risk!r}, which can break 3-argument pow")

    # Pow fix on a COPY of the puzzle: header, then our fix line, then the answer.
    fixed = dict(puzzle)
    fixed["prompt"] = puzzle["prompt"] + POW_FIX

    result = check_correctness(fixed, answer, timeout=timeout)
    if result["passed"]:
        print(f"PASS {task_id}")
        return 0
    print(f"FAIL {task_id}: {result['result']}")
    return 1


def safe_main():
    # Any unexpected crash is a grader error (2), never a FAIL (1).
    try:
        return main()
    except BaseException as e:
        return error(f"unexpected {type(e).__name__}: {e}")


if __name__ == "__main__":
    sys.exit(safe_main())

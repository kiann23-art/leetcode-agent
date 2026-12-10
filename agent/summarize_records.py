# Summarizes a runs.jsonl file written by agent/record_run.py. Standard library only; reads records, never
# runs anything, and reads no environment variable other than LC_RECORDS_DIR.
#
# Usage: python3.12 -I agent/summarize_records.py [PATH/TO/runs.jsonl]
#   Without a path it reads $LC_RECORDS_DIR/runs.jsonl.
#
# Each puzzle counts once, by its latest record (the last line for that task_id). Prints:
#   - record lines by outcome, and how many puzzles have more than one record line;
#   - latest outcome per puzzle, by difficulty, and how many puzzles have no record yet;
#   - total model calls and agent seconds over all record lines (every line is a real run that used the model);
#   - PASS rate = PASS / (PASS + FAIL + NO_ANSWER), by difficulty and overall, with a Wilson 95% interval.
#     GRADER_ERROR, RUN_ERROR, INTERRUPTED and KEY_CHECK_FAILED are left out of the rate and listed separately.
# Puzzle totals are those of the LeetCodeDataset v0.3.1 test split at commit 182cd19f.
# Exit codes: 0 done; 1 the file is missing or a line is not a valid record.
import json
import math
import os
import sys
from collections import Counter

TOTALS = {"Easy": 48, "Medium": 101, "Hard": 79}
OUTCOMES = ["PASS", "FAIL", "NO_ANSWER", "GRADER_ERROR", "RUN_ERROR", "INTERRUPTED", "KEY_CHECK_FAILED"]
IN_RATE = {"PASS", "FAIL", "NO_ANSWER"}
Z = 1.959963984540054  # two-sided 95%


def wilson(passes, n):
    """Wilson score interval for passes out of n, as (low, high) fractions."""
    if n == 0:
        return None
    p = passes / n
    denom = 1 + Z * Z / n
    center = (p + Z * Z / (2 * n)) / denom
    half = Z * math.sqrt(p * (1 - p) / n + Z * Z / (4 * n * n)) / denom
    return max(0.0, center - half), min(1.0, center + half)


def rate_text(passes, n):
    if n == 0:
        return "no puzzles in the rate yet"
    low, high = wilson(passes, n)
    return f"{passes}/{n} = {100 * passes / n:.1f}% (Wilson 95%: {100 * low:.1f}% to {100 * high:.1f}%)"


def main():
    if len(sys.argv) > 2:
        print("usage: python3.12 -I agent/summarize_records.py [PATH/TO/runs.jsonl]")
        return 1
    if len(sys.argv) == 2:
        path = sys.argv[1]
    else:
        records_dir = os.environ.get("LC_RECORDS_DIR") or os.path.expanduser("~/.leetcode-agent/records")
        path = os.path.join(records_dir, "runs.jsonl")
    if not os.path.isfile(path):
        print(f"no records file at {path}")
        return 1

    lines = []
    with open(path, encoding="utf-8") as f:
        for number, line in enumerate(f, 1):
            if not line.strip():
                continue
            try:
                r = json.loads(line)
                lines.append((r["task_id"], r.get("difficulty") or "unknown", r["outcome"],
                              r.get("model_calls"), r.get("mini_seconds")))
            except (ValueError, KeyError, TypeError):
                print(f"{path} line {number} is not a valid record")
                return 1

    latest = {}
    line_counts = Counter()
    for task_id, difficulty, outcome, _, _ in lines:
        latest[task_id] = (difficulty, outcome)
        line_counts[task_id] += 1

    print(f"records file: {path}")
    by_line = Counter(outcome for _, _, outcome, _, _ in lines)
    print(f"record lines: {len(lines)} (" + ", ".join(f"{o} {by_line[o]}" for o in OUTCOMES if by_line[o]) + ")")
    repeats = sum(1 for c in line_counts.values() if c > 1)
    print(f"distinct puzzles with a record: {len(latest)}; puzzles with more than one record line: {repeats}"
          " (only the latest line of each counts below)")

    total = sum(TOTALS.values())
    print()
    print("latest outcome per puzzle:")
    header = ["difficulty"] + OUTCOMES + ["recorded", "no record yet"]
    rows = []
    difficulties = list(TOTALS) + sorted({d for d, _ in latest.values()} - set(TOTALS))
    for difficulty in difficulties + ["all"]:
        outcomes = Counter(o for d, o in latest.values() if difficulty in ("all", d))
        recorded = sum(outcomes.values())
        size = total if difficulty == "all" else TOTALS.get(difficulty)
        missing = "-" if size is None else str(size - recorded)
        rows.append([difficulty] + [str(outcomes[o]) for o in OUTCOMES] + [str(recorded), missing])
    widths = [max(len(r[i]) for r in [header] + rows) for i in range(len(header))]
    for r in [header] + rows:
        print("  " + "  ".join(cell.rjust(w) if i else cell.ljust(w) for i, (cell, w) in enumerate(zip(r, widths))))
    print(f"puzzles with no record yet: {total - sum(1 for d, _ in latest.values() if d in TOTALS)} of {total}")

    calls = [c for _, _, _, c, _ in lines if isinstance(c, int)]
    secs = [s for _, _, _, _, s in lines if isinstance(s, (int, float))]
    print()
    print(f"model calls, all record lines: {sum(calls)}"
          + (f" ({len(lines) - len(calls)} line(s) without a count)" if len(calls) < len(lines) else ""))
    print(f"agent seconds (mini_seconds), all record lines: {sum(secs)}"
          + (f" ({len(lines) - len(secs)} line(s) without a time)" if len(secs) < len(lines) else ""))

    print()
    print("PASS rate = PASS / (PASS + FAIL + NO_ANSWER), latest outcome per puzzle:")
    for difficulty in difficulties + ["all"]:
        outcomes = Counter(o for d, o in latest.values() if difficulty in ("all", d))
        n = sum(outcomes[o] for o in IN_RATE)
        print(f"  {difficulty}: {rate_text(outcomes['PASS'], n)}")
    left_out = Counter(o for _, o in latest.values() if o not in IN_RATE)
    if left_out:
        print("left out of the rate (to re-run or check): "
              + ", ".join(f"{o} {left_out[o]}" for o in OUTCOMES if left_out[o]))
    else:
        print("left out of the rate: none")
    return 0


if __name__ == "__main__":
    sys.exit(main())

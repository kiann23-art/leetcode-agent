#!/bin/sh
# Grade one answer file against one puzzle, inside the locked box.
# Usage: sh grader/grade.sh TASK_ID ANSWER_FILE [TIMEOUT_SECONDS]
#        TIMEOUT_SECONDS is optional: a plain number from 1 to 120. Without it the box uses 3.0
#        (the dataset's default); agent/run_one.sh always passes 90.
# Prints PASS or FAIL (from inside the box). Exit codes: 0 = PASS, 1 = FAIL, 2 = grader error.
# Puzzle text never goes into the repo: one trimmed puzzle record is written to a private temp file
# in the system temp folder, attached read-only to the box, and deleted when this script ends.
# Settings: LC_DATASET_DIR (required), LC_PYTHON, LC_IMAGE (see lib/settings.sh).
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/lib/settings.sh"

fail() { echo "grader error: $*" >&2; exit 2; }

DATASET=$(lc_dataset_dir) || exit 2
DATA_FILE="$DATASET/$LC_DATA_REL"
EXPECTED_COMMIT=$LC_EXPECTED_DATASET_COMMIT
[ -n "$LC_PYTHON" ] && [ -x "$LC_PYTHON" ] || fail "python3.12 not found (set LC_PYTHON)"

# 1. Check the inputs.
[ $# -eq 2 ] || [ $# -eq 3 ] || fail "usage: $0 TASK_ID ANSWER_FILE [TIMEOUT_SECONDS]"
TASK_ID=$1
ANSWER=$2
[ -f "$ANSWER" ] || fail "answer file not found: $ANSWER"
TIMEOUT=""
if [ $# -eq 3 ]; then
  TIMEOUT=$3
  case "$TIMEOUT" in
    ''|*[!0-9.]*|*.*.*|.*|*.) fail "TIMEOUT_SECONDS must be a plain number from 1 to 120, got: '$TIMEOUT'" ;;
  esac
  awk -v t="$TIMEOUT" 'BEGIN { exit !(t >= 1 && t <= 120) }' || fail "TIMEOUT_SECONDS must be from 1 to 120, got: $TIMEOUT"
fi

# 2. Check the dataset copy is still at the expected commit.
HEAD=$(git -C "$DATASET" rev-parse HEAD 2>/dev/null) || fail "cannot read the dataset's commit"
case "$HEAD" in
  "$EXPECTED_COMMIT"*) ;;
  *) fail "dataset is at commit $HEAD, expected $EXPECTED_COMMIT" ;;
esac
DIRTY=$(git -C "$DATASET" --no-optional-locks status --porcelain) || fail "cannot check the dataset for uncommitted changes"
[ -z "$DIRTY" ] || fail "dataset copy has uncommitted changes (run: git -C $DATASET status); refusing to grade"

# 3. Make a private temp file outside the repo. Delete it when this script ends, even on errors.
PUZZLE=$(mktemp -t lc-puzzle.XXXXXX) || fail "cannot make a temp file"
trap 'rm -f "$PUZZLE"' EXIT
trap 'exit 2' HUP INT TERM

# 4. Copy the ONE puzzle into it, keeping only the allowed fields.
#    This only reads text (JSON); it runs no puzzle code.
"$LC_PYTHON" -I - "$DATA_FILE" "$TASK_ID" "$PUZZLE" <<'EOF' || fail "could not extract puzzle $TASK_ID"
import gzip, json, sys
data_file, task_id, out_path = sys.argv[1:]
KEEP = ("task_id", "prompt", "test", "entry_point")
with gzip.open(data_file, "rt", encoding="utf-8") as f:
    for line in f:
        record = json.loads(line)
        if record.get("task_id") == task_id:
            break
    else:
        print(f"no puzzle with task_id {task_id!r}", file=sys.stderr)
        sys.exit(1)
with open(out_path, "w", encoding="utf-8") as f:
    json.dump({k: record[k] for k in KEEP}, f)
EOF

# 5. Grade inside the locked box, with the answer piped in.
set +e
if [ -n "$TIMEOUT" ]; then
  sh "$REPO/box/run.sh" --puzzle "$PUZZLE" python3 -I /grader/grade_in_box.py "$TASK_ID" "$TIMEOUT" < "$ANSWER"
else
  sh "$REPO/box/run.sh" --puzzle "$PUZZLE" python3 -I /grader/grade_in_box.py "$TASK_ID" < "$ANSWER"
fi
STATUS=$?
set -e
case "$STATUS" in
  0|1|2) exit "$STATUS" ;;
  *) fail "the box stopped with exit code $STATUS (for example out of memory, or a Docker problem)" ;;
esac

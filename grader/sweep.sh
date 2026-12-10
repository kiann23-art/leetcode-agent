#!/bin/sh
# Full sweep: grade every reference answer in the v0.3.1 test set, one at a time, inside the locked box.
# Usage: sh grader/sweep.sh [TIMEOUT_SECONDS]
#        TIMEOUT_SECONDS is optional and is passed to every grade.sh call (grade.sh checks it).
#        Without it, grade.sh uses its default of 3.0.
# Prints only counts, the task_ids of non-PASS puzzles, and the path of the detailed log.
# The detailed log (which can contain puzzle text) goes to the system temp folder, never into the repo.
# Exit codes: 0 = all PASS, 1 = at least one FAIL (and no grader errors), 2 = at least one grader error.
# Settings: LC_DATASET_DIR (required), LC_PYTHON, LC_IMAGE (see lib/settings.sh).
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/lib/settings.sh"
DATASET=$(lc_dataset_dir) || exit 2
DATA_FILE="$DATASET/$LC_DATA_REL"
[ -n "$LC_PYTHON" ] && [ -x "$LC_PYTHON" ] || { echo "sweep error: python3.12 not found (set LC_PYTHON)" >&2; exit 2; }

[ $# -le 1 ] || { echo "usage: $0 [TIMEOUT_SECONDS]" >&2; exit 2; }
HAVE_TIMEOUT=no
TIMEOUT=""
TIMEOUT_LABEL="default 3.0"
if [ $# -eq 1 ]; then
  HAVE_TIMEOUT=yes
  TIMEOUT=$1
  TIMEOUT_LABEL="$TIMEOUT seconds"
fi

# 1. Private temp folder outside the repo, deleted when this script ends, even on errors.
WORK=$(mktemp -d -t lc-sweep.XXXXXX) || { echo "sweep error: cannot make a temp folder" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
trap 'exit 2' HUP INT TERM
mkdir "$WORK/answers"

# 2. Detailed log in the system temp folder. This one is kept after the sweep so you can read it.
LOG=$(mktemp -t lc-sweep-log.XXXXXX) || { echo "sweep error: cannot make the log file" >&2; exit 2; }

# 3. Save each reference answer (the "completion" field) to its own file, named by task_id.
#    This only reads text (JSON); it runs no puzzle or answer code.
"$LC_PYTHON" -I - "$DATA_FILE" "$WORK" <<'EOF' || { echo "sweep error: could not extract reference answers" >&2; exit 2; }
import gzip, json, os, re, sys
data_file, work = sys.argv[1:]
ids = []
with gzip.open(data_file, "rt", encoding="utf-8") as f:
    for line in f:
        record = json.loads(line)
        task_id = record["task_id"]
        # task_ids become file names, so allow only lowercase letters, digits and dashes, and no repeats.
        if not re.fullmatch(r"[a-z0-9-]+", task_id) or task_id in ids:
            print(f"unsafe or repeated task_id: {task_id!r}", file=sys.stderr)
            sys.exit(1)
        with open(os.path.join(work, "answers", task_id + ".py"), "w", encoding="utf-8") as a:
            a.write(record["completion"])
        ids.append(task_id)
with open(os.path.join(work, "ids.txt"), "w", encoding="utf-8") as f:
    f.write("\n".join(ids) + "\n")
EOF

TOTAL=$(wc -l < "$WORK/ids.txt" | tr -d ' ')
echo "sweep: $TOTAL puzzles found, timeout: $TIMEOUT_LABEL, grading one at a time..."
echo "sweep started $(date -u '+%Y-%m-%d %H:%M:%S UTC'), $TOTAL puzzles, timeout: $TIMEOUT_LABEL" > "$LOG"

# 4. Grade each one with grader/grade.sh and record the exit code and output in the log.
PASS=0; FAIL=0; ERR=0; N=0
: > "$WORK/nonpass.txt"
while IFS= read -r TASK_ID; do
  if [ "$HAVE_TIMEOUT" = yes ]; then
    OUT=$(sh "$REPO/grader/grade.sh" "$TASK_ID" "$WORK/answers/$TASK_ID.py" "$TIMEOUT" < /dev/null 2>&1) && CODE=0 || CODE=$?
  else
    OUT=$(sh "$REPO/grader/grade.sh" "$TASK_ID" "$WORK/answers/$TASK_ID.py" < /dev/null 2>&1) && CODE=0 || CODE=$?
  fi
  printf '=== %s exit=%s\n%s\n' "$TASK_ID" "$CODE" "$OUT" >> "$LOG"
  case "$CODE" in
    0) PASS=$((PASS + 1)) ;;
    1) FAIL=$((FAIL + 1)); echo "FAIL   $TASK_ID" >> "$WORK/nonpass.txt" ;;
    *) ERR=$((ERR + 1));   echo "ERROR  $TASK_ID" >> "$WORK/nonpass.txt" ;;
  esac
  N=$((N + 1))
  if [ $((N % 20)) -eq 0 ]; then
    echo "progress: $N of $TOTAL done"
  fi
done < "$WORK/ids.txt"
echo "sweep finished $(date -u '+%Y-%m-%d %H:%M:%S UTC'): PASS=$PASS FAIL=$FAIL ERROR=$ERR" >> "$LOG"

# 5. Summary: counts and names only, no reasons.
echo
echo "PASS:          $PASS"
echo "FAIL:          $FAIL"
echo "grader errors: $ERR"
if [ -s "$WORK/nonpass.txt" ]; then
  echo "non-PASS task_ids:"
  sed 's/^/  /' "$WORK/nonpass.txt"
fi
echo "detailed log:  $LOG"

if [ "$ERR" -gt 0 ]; then exit 2; fi
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0

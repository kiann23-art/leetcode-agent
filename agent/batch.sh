#!/bin/sh
# Batch driver: picks puzzles of one difficulty reproducibly and runs agent/run_one.sh once per puzzle,
# in order, one at a time. Never retries, never runs in parallel, never deletes anything.
# Picking: all task_ids of that difficulty, sorted, minus any --exclude ids, then
#          Python's random.Random(SEED).sample(ids, COUNT).
# Prints the picked ids first, then one line per puzzle.
# Stops the batch at once on: exit code 4 from a run; two exit codes of 3 (no answer) in a row; or a quota or
# rate-limit line in a run's output or mini.out (only the count of such lines is printed).
#
# Usage: sh agent/batch.sh --difficulty Easy|Medium|Hard [--seed N] [--count N] [--out DIR] [--exclude TASK_ID]... [--list-only]
#   --seed     default 7
#   --count    default 5
#   --out      folder for each run's screen output; default $LC_BATCH_OUT_DIR/DIFFICULTY-seedN-countN
#   --exclude  leave this task_id out before sampling (may be given more than once)
#   --list-only  print the picked task_ids and stop: no key, no agent, no output folder
# Exit codes: 0 all picked puzzles run once; 1 bad options or setup; 3 two "no answer" runs in a row;
#             4 a run gave exit code 4; 5 a quota or rate-limit line was seen.
# Settings: see lib/settings.sh (LC_DATASET_DIR is required).
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/lib/settings.sh"
PAUSE=10
# Signs of a quota or rate-limit error (LiteLLM error class, Gemini status, HTTP reason, Gemini quota text).
RATE_PATTERN='RateLimitError|RESOURCE_EXHAUSTED|Too Many Requests|exceeded your current quota'

usage() { echo "batch stopped: $*"; echo "usage: sh agent/batch.sh --difficulty Easy|Medium|Hard [--seed N] [--count N] [--out DIR] [--exclude TASK_ID]... [--list-only]"; exit 1; }

DIFFICULTY=""
SEED=7
COUNT=5
OUT=""
EXCLUDES=""
LIST_ONLY=no
while [ $# -gt 0 ]; do
  case "$1" in
    --difficulty) [ $# -ge 2 ] || usage "--difficulty needs a value"; DIFFICULTY=$2; shift 2 ;;
    --seed)       [ $# -ge 2 ] || usage "--seed needs a value"; SEED=$2; shift 2 ;;
    --count)      [ $# -ge 2 ] || usage "--count needs a value"; COUNT=$2; shift 2 ;;
    --out)        [ $# -ge 2 ] || usage "--out needs a value"; OUT=$2; shift 2 ;;
    --exclude)    [ $# -ge 2 ] || usage "--exclude needs a value"
                  case "$2" in ''|-*|*[!A-Za-z0-9-]*) usage "--exclude must be a task_id" ;; esac
                  EXCLUDES="$EXCLUDES $2"; shift 2 ;;
    --list-only)  LIST_ONLY=yes; shift ;;
    *) usage "unknown option: $1" ;;
  esac
done
case "$DIFFICULTY" in Easy|Medium|Hard) ;; *) usage "--difficulty must be Easy, Medium or Hard" ;; esac
case "$SEED" in ''|*[!0-9]*) usage "--seed must be a whole number" ;; esac
case "$COUNT" in ''|*[!0-9]*|0) usage "--count must be a whole number of at least 1" ;; esac
[ -n "$OUT" ] || OUT="$LC_BATCH_OUT_DIR/$DIFFICULTY-seed$SEED-count$COUNT"

DATASET=$(lc_dataset_dir) || exit 1
[ -n "$LC_PYTHON" ] && [ -x "$LC_PYTHON" ] || { echo "batch stopped: python3.12 not found (set LC_PYTHON)"; exit 1; }
HEAD=$(git -C "$DATASET" rev-parse HEAD 2>/dev/null) || { echo "batch stopped: cannot read the dataset's commit"; exit 1; }
case "$HEAD" in
  "$LC_EXPECTED_DATASET_COMMIT"*) ;;
  *) echo "batch stopped: dataset is at commit $HEAD, expected $LC_EXPECTED_DATASET_COMMIT"; exit 1 ;;
esac

# Pick the puzzles. This only reads ids and difficulties (JSON); it runs no puzzle code.
# shellcheck disable=SC2086  # EXCLUDES is a list of checked task_ids
PUZZLES=$("$LC_PYTHON" -I - "$DATASET/$LC_DATA_REL" "$DIFFICULTY" "$SEED" "$COUNT" $EXCLUDES <<'EOF'
import gzip, json, random, sys
data_file, difficulty, seed, count, *exclude = sys.argv[1:]
ids = []
with gzip.open(data_file, "rt", encoding="utf-8") as f:
    for line in f:
        record = json.loads(line)
        if record.get("difficulty") == difficulty:
            ids.append(record["task_id"])
missing = [e for e in exclude if e not in ids]
if missing:
    print("not a " + difficulty + " task_id: " + " ".join(missing), file=sys.stderr)
    sys.exit(1)
ids = sorted(i for i in ids if i not in exclude)
if int(count) > len(ids):
    print(f"--count {count} is more than the {len(ids)} puzzles available", file=sys.stderr)
    sys.exit(1)
print("\n".join(random.Random(int(seed)).sample(ids, int(count))))
EOF
) || { echo "batch stopped: could not pick puzzles (see the line above)"; exit 1; }

echo "picked ($DIFFICULTY, seed $SEED, count $COUNT${EXCLUDES:+, excluding$EXCLUDES}):"
for id in $PUZZLES; do echo "  $id"; done
[ "$LIST_ONLY" = no ] || exit 0
echo "output folder: $OUT"

mkdir -p "$OUT" || { echo "batch stopped: cannot make $OUT"; exit 1; }
for id in $PUZZLES; do
  [ ! -e "$OUT/$id.out" ] || { echo "batch stopped: $OUT/$id.out already exists (not overwritten)"; exit 1; }
done

cd "$REPO" || { echo "batch stopped: cannot cd to $REPO"; exit 1; }
PREV=""
FIRST=yes
for id in $PUZZLES; do
  [ "$FIRST" = yes ] || sleep "$PAUSE"
  FIRST=no
  sh agent/run_one.sh "$id" > "$OUT/$id.out" 2>&1
  RC=$?
  GRADE=$(grep '^grade:' "$OUT/$id.out" | head -n 1)
  MINI=$(grep '^mini exit code:' "$OUT/$id.out" | head -n 1)
  SECS=$(grep '^seconds taken (mini):' "$OUT/$id.out" | head -n 1)
  RUN=$(sed -n 's/^run folder: //p' "$OUT/$id.out" | head -n 1)
  RATE=0
  for f in "$OUT/$id.out" "${RUN:-/nonexistent}/mini.out"; do
    [ -f "$f" ] || continue
    n=$(grep -Ec "$RATE_PATTERN" "$f")
    RATE=$((RATE + n))
  done
  echo "$id | exit $RC | ${GRADE:-grade: (none)} | ${MINI:-mini exit code: (none)} | ${SECS:-seconds taken (mini): (none)} | rate-limit lines: $RATE"
  if [ "$RC" -eq 4 ]; then
    echo "batch stopped: $id gave exit code 4 (pre-check, key-check or unexpected stop). See $OUT/$id.out"
    exit 4
  fi
  if [ "$RATE" -gt 0 ]; then
    echo "batch stopped: $id showed $RATE quota or rate-limit line(s)"
    exit 5
  fi
  if [ "$RC" -eq 3 ] && [ "$PREV" = 3 ]; then
    echo "batch stopped: two exit codes of 3 (no answer) in a row"
    exit 3
  fi
  PREV=$RC
done
echo "batch finished: all puzzles run once"

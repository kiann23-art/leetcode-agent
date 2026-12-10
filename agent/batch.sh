#!/bin/sh
# Batch driver: picks puzzles reproducibly and runs agent/run_one.sh once per puzzle, in order, one at a time.
# Never runs in parallel, never deletes anything, never runs a puzzle twice in one batch.
# Picking: all task_ids of that difficulty (or all 228 with --all), sorted, minus any --exclude ids, then
#   --order sorted (default): Python's random.Random(SEED).sample(ids, COUNT); when COUNT is every puzzle
#                             available, the plain sorted list is used instead.
#   --order shuffled:         random.Random(SEED).shuffle(ids), then the first COUNT, so any first part of the
#                             list is a random sample.
# Prints the picked ids first, then one line per run.
# --resume reads $LC_RECORDS_DIR/runs.jsonl (the latest record of each puzzle counts): it skips puzzles whose
#   last outcome is PASS, FAIL, NO_ANSWER or GRADER_ERROR and runs again those whose last outcome is RUN_ERROR
#   or INTERRUPTED. A last outcome of KEY_CHECK_FAILED stops the batch before anything runs.
#   A puzzle whose latest run in this output folder showed rate-limit lines (listed in OUT/rate_limited.txt and
#   not yet cleared in OUT/rate_limit_cleared.txt) is run again whatever its last outcome.
# Stops the batch on:
#   - exit code 4 from a run (pre-check, key check or interruption);
#   - two RUN_ERRORs in a row (NO_ANSWER does not count), or two runs in a row that wrote no record;
#   - a quota or rate-limit line in a run's output or mini.out (only counts of such lines are printed):
#     a daily limit ("PerDay" or "per day" in those lines) stops at once; otherwise the batch waits
#     LC_RATE_WAIT seconds (default 90) and goes on, and two runs in a row with such lines stop it.
#
# Usage: sh agent/batch.sh (--difficulty Easy|Medium|Hard|all | --all) [--seed N] [--count N]
#          [--order sorted|shuffled] [--exclude TASK_ID]... [--resume] [--max-runs N] [--pause N]
#          [--out DIR] [--list-only]
#   --seed      default 7
#   --count     default 5 for one difficulty, every puzzle for all
#   --order     default sorted (see above)
#   --exclude   leave this task_id out before picking (may be given more than once)
#   --resume    skip puzzles already recorded (see above)
#   --max-runs  stop cleanly (exit 0) after this many runs and print how many are left
#   --pause     seconds to wait between runs; default 0
#   --out       folder for each run's screen output; default $LC_BATCH_OUT_DIR/DIFFICULTY-seedN-countN
#               (with "-shuffled" added for --order shuffled)
#   --list-only print the picked task_ids (and, with --resume, what would be skipped) and stop:
#               no key, no agent, no output folder
# Exit codes: 0 done, or stopped by --max-runs; 1 bad options or setup;
#             3 two RUN_ERRORs in a row, or two runs in a row without a record;
#             4 a run gave exit code 4, or a puzzle's last record is KEY_CHECK_FAILED;
#             5 a daily rate limit, or rate-limit lines in two runs in a row.
# Settings: see lib/settings.sh (LC_DATASET_DIR is required). For tests only: LC_RUNNER replaces
#   agent/run_one.sh with another script, and LC_RATE_WAIT sets the wait after a short-term rate limit.
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/lib/settings.sh"
# Signs of a quota or rate-limit error (LiteLLM error class, Gemini status, HTTP reason, Gemini quota text).
RATE_PATTERN='RateLimitError|RESOURCE_EXHAUSTED|Too Many Requests|exceeded your current quota'
# Among those lines, signs that the daily quota (not a per-minute one) is used up.
DAILY_PATTERN='PerDay|[Pp]er day'
RUNNER=${LC_RUNNER:-$REPO/agent/run_one.sh}
RATE_WAIT=${LC_RATE_WAIT:-90}

USAGE="usage: sh agent/batch.sh (--difficulty Easy|Medium|Hard|all | --all) [--seed N] [--count N] [--order sorted|shuffled] [--exclude TASK_ID]... [--resume] [--max-runs N] [--pause N] [--out DIR] [--list-only]"
usage() { echo "batch stopped: $*"; echo "$USAGE"; exit 1; }

DIFFICULTY=""
SEED=7
COUNT=""
ORDER=sorted
OUT=""
EXCLUDES=""
LIST_ONLY=no
RESUME=no
MAX_RUNS=""
PAUSE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --difficulty) [ $# -ge 2 ] || usage "--difficulty needs a value"; DIFFICULTY=$2; shift 2 ;;
    --all)        DIFFICULTY=all; shift ;;
    --seed)       [ $# -ge 2 ] || usage "--seed needs a value"; SEED=$2; shift 2 ;;
    --count)      [ $# -ge 2 ] || usage "--count needs a value"; COUNT=$2; shift 2 ;;
    --order)      [ $# -ge 2 ] || usage "--order needs a value"; ORDER=$2; shift 2 ;;
    --out)        [ $# -ge 2 ] || usage "--out needs a value"; OUT=$2; shift 2 ;;
    --exclude)    [ $# -ge 2 ] || usage "--exclude needs a value"
                  case "$2" in ''|-*|*[!A-Za-z0-9-]*) usage "--exclude must be a task_id" ;; esac
                  EXCLUDES="$EXCLUDES $2"; shift 2 ;;
    --resume)     RESUME=yes; shift ;;
    --max-runs)   [ $# -ge 2 ] || usage "--max-runs needs a value"; MAX_RUNS=$2; shift 2 ;;
    --pause)      [ $# -ge 2 ] || usage "--pause needs a value"; PAUSE=$2; shift 2 ;;
    --list-only)  LIST_ONLY=yes; shift ;;
    *) usage "unknown option: $1" ;;
  esac
done
case "$DIFFICULTY" in Easy|Medium|Hard|all) ;; *) usage "--difficulty must be Easy, Medium, Hard or all" ;; esac
case "$SEED" in ''|*[!0-9]*) usage "--seed must be a whole number" ;; esac
if [ -z "$COUNT" ]; then
  if [ "$DIFFICULTY" = all ]; then COUNT=every; else COUNT=5; fi
else
  case "$COUNT" in *[!0-9]*|0*) usage "--count must be a whole number of at least 1" ;; esac
fi
case "$ORDER" in sorted|shuffled) ;; *) usage "--order must be sorted or shuffled" ;; esac
[ -z "$MAX_RUNS" ] || case "$MAX_RUNS" in *[!0-9]*|0*) usage "--max-runs must be a whole number of at least 1" ;; esac
case "$PAUSE" in ''|*[!0-9]*) usage "--pause must be a whole number of seconds" ;; esac
case "$RATE_WAIT" in ''|*[!0-9]*) usage "LC_RATE_WAIT must be a whole number of seconds" ;; esac
[ -f "$RUNNER" ] || usage "runner not found: $RUNNER"

DATASET=$(lc_dataset_dir) || exit 1
[ -n "$LC_PYTHON" ] && [ -x "$LC_PYTHON" ] || { echo "batch stopped: python3.12 not found (set LC_PYTHON)"; exit 1; }
HEAD=$(git -C "$DATASET" rev-parse HEAD 2>/dev/null) || { echo "batch stopped: cannot read the dataset's commit"; exit 1; }
case "$HEAD" in
  "$LC_EXPECTED_DATASET_COMMIT"*) ;;
  *) echo "batch stopped: dataset is at commit $HEAD, expected $LC_EXPECTED_DATASET_COMMIT"; exit 1 ;;
esac
RECORDS_FILE=""
[ "$RESUME" = no ] || RECORDS_FILE="$LC_RECORDS_DIR/runs.jsonl"

# Pick the puzzles and, with --resume, look up each one's latest record. This only reads ids, difficulties
# and record outcomes (JSON); it runs no puzzle code. Output: one line per picked puzzle,
# "TASK_ID ACTION LAST_OUTCOME" with ACTION run, skip or stop.
# shellcheck disable=SC2086  # EXCLUDES is a list of checked task_ids
PLAN=$("$LC_PYTHON" -I - "$DATASET/$LC_DATA_REL" "$DIFFICULTY" "$SEED" "$COUNT" "$ORDER" "$RECORDS_FILE" $EXCLUDES <<'EOF'
import gzip, json, os, random, sys
data_file, difficulty, seed, count, order, records_file, *exclude = sys.argv[1:]
ids = []
with gzip.open(data_file, "rt", encoding="utf-8") as f:
    for line in f:
        record = json.loads(line)
        if difficulty == "all" or record.get("difficulty") == difficulty:
            ids.append(record["task_id"])
missing = [e for e in exclude if e not in ids]
if missing:
    kind = "" if difficulty == "all" else " " + difficulty
    print("not a" + kind + " task_id: " + " ".join(missing), file=sys.stderr)
    sys.exit(1)
ids = sorted(i for i in ids if i not in exclude)
n = len(ids) if count == "every" else int(count)
if n > len(ids):
    print(f"--count {count} is more than the {len(ids)} puzzles available", file=sys.stderr)
    sys.exit(1)
rng = random.Random(int(seed))
if order == "shuffled":
    rng.shuffle(ids)
    picked = ids[:n]
elif n == len(ids):
    picked = ids
else:
    picked = rng.sample(ids, n)

last = {}
if records_file and os.path.exists(records_file):
    with open(records_file, encoding="utf-8") as f:
        for number, line in enumerate(f, 1):
            if not line.strip():
                continue
            try:
                r = json.loads(line)
                last[r["task_id"]] = r["outcome"]
            except (ValueError, KeyError, TypeError):
                print(f"{records_file} line {number} is not a valid record", file=sys.stderr)
                sys.exit(1)
done = {"PASS", "FAIL", "NO_ANSWER", "GRADER_ERROR"}
again = {"RUN_ERROR", "INTERRUPTED"}
for task_id in picked:
    outcome = last.get(task_id)
    if outcome is None or outcome in again:
        action = "run"
    elif outcome in done:
        action = "skip"
    elif outcome == "KEY_CHECK_FAILED":
        action = "stop"
    else:
        print(f"{task_id} has an unknown outcome in the records: {outcome}", file=sys.stderr)
        sys.exit(1)
    print(task_id, action, outcome or "-")
EOF
) || { echo "batch stopped: could not pick puzzles (see the line above)"; exit 1; }

N_PICKED=$(printf '%s\n' "$PLAN" | awk 'NF {n++} END {print n + 0}')
[ "$COUNT" != every ] || COUNT=$N_PICKED
ORDER_NOTE=""
[ "$ORDER" = sorted ] || ORDER_NOTE=", order $ORDER"
[ -n "$OUT" ] || { OUT="$LC_BATCH_OUT_DIR/$DIFFICULTY-seed$SEED-count$COUNT"; [ "$ORDER" = sorted ] || OUT="$OUT-$ORDER"; }
# Rate-limited runs: each one appends its task_id to RATE_FILE. A puzzle counts as still rate-limited while it
# appears there more often than in CLEARED_FILE, which gets a line when a later run of it shows no rate limit
# and writes a record. With --resume such a puzzle is run again whatever its last outcome (except
# KEY_CHECK_FAILED). Both files are only appended to; records are never changed.
RATE_FILE="$OUT/rate_limited.txt"
CLEARED_FILE="$OUT/rate_limit_cleared.txt"
id_count() { if [ -f "$2" ]; then grep -cxF -- "$1" "$2"; else echo 0; fi; }
if [ "$RESUME" = yes ] && [ -f "$RATE_FILE" ]; then
  PLAN=$(printf '%s\n' "$PLAN" | awk -v rl="$RATE_FILE" -v ok="$CLEARED_FILE" '
    BEGIN { while ((getline l < rl) > 0) if (l != "") r[l]++
            while ((getline l < ok) > 0) if (l != "") c[l]++ }
    { if ($2 != "stop" && r[$1] > c[$1]) { $2 = "run"; $3 = "rate-limited" } print }')
fi
PUZZLES=$(printf '%s\n' "$PLAN" | awk '{print $1}')
TO_RUN=$(printf '%s\n' "$PLAN" | awk '$2 == "run" {print $1}')
N_TO_RUN=$(printf '%s\n' "$PLAN" | awk '$2 == "run" {n++} END {print n + 0}')
N_SKIP=$(printf '%s\n' "$PLAN" | awk '$2 == "skip" {n++} END {print n + 0}')

echo "picked ($DIFFICULTY, seed $SEED, count $COUNT$ORDER_NOTE${EXCLUDES:+, excluding$EXCLUDES}):"
if [ "$RESUME" = no ]; then
  for id in $PUZZLES; do echo "  $id"; done
else
  printf '%s\n' "$PLAN" | awk '{
    if ($2 == "skip") note = "  (skip: last outcome " $3 ")"
    else if ($2 == "stop") note = "  (last outcome " $3 ")"
    else if ($3 == "rate-limited") note = "  (run again: rate-limited)"
    else if ($3 != "-") note = "  (run again: last outcome " $3 ")"
    else note = ""
    print "  " $1 note }'
  echo "records: $RECORDS_FILE$([ -f "$RECORDS_FILE" ] || echo ' (none yet)')"
  STOP_ID=$(printf '%s\n' "$PLAN" | awk '$2 == "stop" {print $1; exit}')
  if [ -n "$STOP_ID" ]; then
    echo "batch stopped: the last record of $STOP_ID is KEY_CHECK_FAILED; it is never re-run automatically. Check the key handling first."
    exit 4
  fi
  echo "to run: $N_TO_RUN | already recorded, skipped: $N_SKIP"
fi
[ "$LIST_ONLY" = no ] || exit 0
[ -z "${LC_RUNNER:-}" ] || echo "runner (LC_RUNNER): $RUNNER"
echo "output folder: $OUT"

mkdir -p "$OUT" || { echo "batch stopped: cannot make $OUT"; exit 1; }
if [ "$RESUME" = no ]; then
  for id in $TO_RUN; do
    [ ! -e "$OUT/$id.out" ] || { echo "batch stopped: $OUT/$id.out already exists (not overwritten)"; exit 1; }
  done
fi

cd "$REPO" || { echo "batch stopped: cannot cd to $REPO"; exit 1; }
RUNS=0
LEFT=$N_TO_RUN
PREV_RUN_ERROR=no
PREV_RATE=no
PREV_NO_RECORD=no
for id in $TO_RUN; do
  if [ -n "$MAX_RUNS" ] && [ "$RUNS" -ge "$MAX_RUNS" ]; then
    echo "batch paused: --max-runs $MAX_RUNS reached; $LEFT puzzle(s) left. Run again with --resume to go on."
    exit 0
  fi
  [ "$RUNS" -eq 0 ] || [ "$PAUSE" -eq 0 ] || sleep "$PAUSE"
  # Never overwrite an output file: a puzzle run again (after --resume) gets ID.2.out, ID.3.out, ...
  OUTFILE="$OUT/$id.out"
  k=2
  while [ -e "$OUTFILE" ]; do OUTFILE="$OUT/$id.$k.out"; k=$((k + 1)); done
  sh "$RUNNER" "$id" > "$OUTFILE" 2>&1
  RC=$?
  RUNS=$((RUNS + 1))
  LEFT=$((LEFT - 1))
  GRADE=$(grep '^grade:' "$OUTFILE" | head -n 1)
  MINI=$(grep '^mini exit code:' "$OUTFILE" | head -n 1)
  SECS=$(grep '^seconds taken (mini):' "$OUTFILE" | head -n 1)
  RUN=$(sed -n 's/^run folder: //p' "$OUTFILE" | head -n 1)
  OUTCOME=$(sed -n 's/^record written: .* (outcome \([A-Z_]*\))$/\1/p' "$OUTFILE" | head -n 1)
  RATE=0
  DAILY=0
  for f in "$OUTFILE" "${RUN:-/nonexistent}/mini.out"; do
    [ -f "$f" ] || continue
    n=$(grep -Ec "$RATE_PATTERN" "$f")
    d=$(grep -E "$RATE_PATTERN" "$f" | grep -Ec "$DAILY_PATTERN")
    RATE=$((RATE + n))
    DAILY=$((DAILY + d))
  done
  echo "$id | exit $RC | outcome ${OUTCOME:-(none)} | ${GRADE:-grade: (none)} | ${MINI:-mini exit code: (none)} | ${SECS:-seconds taken (mini): (none)} | rate-limit lines: $RATE"
  [ "$RATE" -eq 0 ] || echo "$id" >> "$RATE_FILE"
  if [ "$RC" -eq 4 ]; then
    echo "batch stopped: $id gave exit code 4 (pre-check, key check or interruption). See $OUTFILE"
    exit 4
  fi
  if [ "$RATE" -gt 0 ]; then
    if [ "$DAILY" -gt 0 ]; then
      echo "batch stopped: daily rate limit reached ($id showed $DAILY daily-limit line(s)); $LEFT puzzle(s) not started. Resume tomorrow with --resume."
      exit 5
    fi
    if [ "$PREV_RATE" = yes ]; then
      echo "batch stopped: rate-limit lines in two runs in a row ($id showed $RATE); $LEFT puzzle(s) not started. Resume later with --resume."
      exit 5
    fi
    PREV_RATE=yes
    # A rate-limited run is explained by the limit, so it does not count toward the RUN_ERROR or no-record stops.
    PREV_RUN_ERROR=no
    PREV_NO_RECORD=no
    if [ "$LEFT" -gt 0 ]; then
      echo "short-term rate limit: waiting $RATE_WAIT s, then going on ($id will be run again by --resume)"
      sleep "$RATE_WAIT"
    fi
    continue
  fi
  PREV_RATE=no
  if [ -z "$OUTCOME" ]; then
    if [ "$PREV_NO_RECORD" = yes ]; then
      echo "batch stopped: two runs in a row wrote no record (see $OUTFILE); $LEFT puzzle(s) not started"
      exit 3
    fi
    PREV_NO_RECORD=yes
  else
    PREV_NO_RECORD=no
    # A recorded run without rate-limit lines clears an earlier rate limit of this puzzle.
    n_rl=$(id_count "$id" "$RATE_FILE")
    n_ok=$(id_count "$id" "$CLEARED_FILE")
    while [ "$n_ok" -lt "$n_rl" ]; do echo "$id" >> "$CLEARED_FILE"; n_ok=$((n_ok + 1)); done
  fi
  if [ "$RC" -eq 3 ] && [ "$OUTCOME" != NO_ANSWER ]; then
    # Exit 3 without a NO_ANSWER record is treated as RUN_ERROR.
    if [ "$PREV_RUN_ERROR" = yes ]; then
      echo "batch stopped: two RUN_ERRORs in a row; $LEFT puzzle(s) not started"
      exit 3
    fi
    PREV_RUN_ERROR=yes
  else
    PREV_RUN_ERROR=no
  fi
done
echo "batch finished: $RUNS run(s) in this batch; every picked puzzle was started (those recorded as RUN_ERROR or INTERRUPTED, or rate-limited, are run again by --resume)"

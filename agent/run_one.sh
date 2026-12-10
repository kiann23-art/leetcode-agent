#!/bin/sh
# Runs the agent ONCE on one puzzle, then grades its answer inside the locked box, with one command.
# It checks everything first, writes all run files to $LC_RUNS_DIR/TASK_ID-YYYYMMDD-HHMMSSZ/
# (outside the repo), removes only the agent's own minisweagent- boxes afterwards, and prints a summary.
# Every run that started mini is recorded: RUN/record.json, plus one line in $LC_RECORDS_DIR/runs.jsonl and
# the answer in $LC_RECORDS_DIR/answers/ (agent/record_run.py).
#
# Usage: sh agent/run_one.sh [--check-only] TASK_ID
#   --check-only: do all checks and build task.txt, then stop. No mini, no model call, no record; the key
#                 variable is not required and not read.
# Settings: see lib/settings.sh. LC_DATASET_DIR is required. The API key is read from the variable named by
#   LC_KEY_VAR (default GEMINI_API_KEY) and handed to the one mini program only, as GEMINI_API_KEY.
# Exit codes: 0 PASS, 1 FAIL, 2 grader error, 3 no answer, 4 pre-check or key-check failure.
# Never: retry, run mini twice, print or export the key, use set -x, run answers outside the box,
# delete run files, git add/commit/push, edit the dataset, take the model or limits from the command line.
# Run only one copy at a time: the box cleanup assumes every minisweagent- box belongs to this run.
set -eu
DONE=no
# Any unexpected stop (a command failing under set -e) exits 4, never 1 or 2.
trap '[ "$DONE" = yes ] || exit 4' EXIT

REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/lib/settings.sh"
EXPECTED_COMMIT=$LC_EXPECTED_DATASET_COMMIT
VENV=$LC_VENV
MINI="$VENV/bin/mini"
PY=$LC_PYTHON
IMAGE=$LC_IMAGE
RUNS_DIR=$LC_RUNS_DIR
RECORDS=$LC_RECORDS_DIR
GRADE_TIMEOUT=90
CONFIG_FILES="mini_textbased.yaml agent/mini-docker.yaml agent/gemini-textbased.yaml"

precheck_fail() { echo "pre-check failed: $*"; exit 4; }

# ---------- 1. Pre-checks. A failure prints one line, exits 4 and removes nothing. ----------
CHECK_ONLY=no
if [ $# -ge 1 ] && [ "$1" = "--check-only" ]; then CHECK_ONLY=yes; shift; fi
[ $# -eq 1 ] || precheck_fail "usage: sh agent/run_one.sh [--check-only] TASK_ID"
TASK_ID=$1
case "$TASK_ID" in
  ''|-*|*[!A-Za-z0-9-]*) precheck_fail "TASK_ID must be letters, digits and dashes only (and not start with a dash)" ;;
esac

# The key: read once from the variable named by LC_KEY_VAR into a shell variable that is never exported,
# then removed from this script's environment, so only mini (and the two key checks) are given it.
# --check-only never uses the key, so it neither requires nor reads it; the variable is removed in both modes.
KEY_VALUE=""
case "$LC_KEY_VAR" in
  ''|[0-9]*|*[!A-Za-z0-9_]*) precheck_fail "LC_KEY_VAR must be a variable name (letters, digits, underscores)" ;;
esac
if [ "$CHECK_ONLY" = no ]; then
  eval "KEY_VALUE=\${$LC_KEY_VAR:-}"
  [ -n "$KEY_VALUE" ] || precheck_fail "$LC_KEY_VAR is not set"
  echo "key variable is set"
fi
unset "$LC_KEY_VAR"

DATASET=$(lc_dataset_dir 2>&1) || precheck_fail "$DATASET"
DATA_FILE="$DATASET/$LC_DATA_REL"
DATASET_HEAD=$(git -C "$DATASET" rev-parse HEAD 2>/dev/null) || precheck_fail "cannot read the dataset's commit"
case "$DATASET_HEAD" in
  "$EXPECTED_COMMIT"*) ;;
  *) precheck_fail "dataset is at commit $DATASET_HEAD, expected $EXPECTED_COMMIT" ;;
esac
DIRTY=$(git -C "$DATASET" --no-optional-locks status --porcelain) || precheck_fail "cannot check the dataset for uncommitted changes"
[ -z "$DIRTY" ] || precheck_fail "dataset copy has uncommitted changes"

[ -n "$PY" ] && [ -x "$PY" ] || precheck_fail "python3.12 not found (set LC_PYTHON)"

# Exit 0 = puzzle found, 1 = not found, 2 = could not read the dataset file.
set +e
"$PY" -I - "$DATA_FILE" "$TASK_ID" <<'EOF'
import gzip, json, sys
try:
    data_file, task_id = sys.argv[1:]
    with gzip.open(data_file, "rt", encoding="utf-8") as f:
        found = any(json.loads(line).get("task_id") == task_id for line in f)
except Exception:
    sys.exit(2)
sys.exit(0 if found else 1)
EOF
FOUND_RC=$?
set -e
case "$FOUND_RC" in
  0) ;;
  1) precheck_fail "no puzzle named $TASK_ID in the dataset" ;;
  *) precheck_fail "could not read the dataset file to look for $TASK_ID" ;;
esac

# Difficulty (a public field). Prints one word, or nothing if it cannot be read.
DIFFICULTY=$("$PY" -I - "$DATA_FILE" "$TASK_ID" 2>/dev/null <<'EOF'
import gzip, json, re, sys
data_file, task_id = sys.argv[1:]
with gzip.open(data_file, "rt", encoding="utf-8") as f:
    for line in f:
        record = json.loads(line)
        if record.get("task_id") == task_id:
            d = record.get("difficulty")
            if isinstance(d, str) and re.fullmatch(r"[A-Za-z]+", d):
                print(d)
            break
EOF
) || DIFFICULTY=""

ALL_NAMES=$(docker ps -a --format '{{.Names}}') || precheck_fail "cannot list Docker containers"
LEFT=$(printf '%s\n' "$ALL_NAMES" | grep '^minisweagent-' || true)
[ -z "$LEFT" ] || precheck_fail "leftover box(es) found, not removed: $(echo $LEFT)"

[ -x "$MINI" ] || precheck_fail "mini not found at $MINI (set LC_VENV)"
docker image inspect "$IMAGE" >/dev/null 2>&1 || precheck_fail "Docker image $IMAGE not found (build it, or set LC_IMAGE)"
# mini looks in the current folder first, so a stray copy there would replace mini's own file.
[ ! -e "$REPO/mini_textbased.yaml" ] || precheck_fail "a mini_textbased.yaml exists in the repo folder"
[ -f "$REPO/agent/mini-docker.yaml" ] || precheck_fail "agent/mini-docker.yaml not found"
[ -f "$REPO/agent/gemini-textbased.yaml" ] || precheck_fail "agent/gemini-textbased.yaml not found"

STAMP=$(date -u +%Y%m%d-%H%M%SZ)
RUN="$RUNS_DIR/$TASK_ID-$STAMP"
[ ! -e "$RUN" ] || precheck_fail "run folder already exists: $RUN"

# ---------- 2. Run folder and task text. ----------
mkdir -p "$RUNS_DIR"
mkdir "$RUN" || precheck_fail "cannot make run folder $RUN"
STARTED_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)
"$PY" -I "$REPO/agent/make_task.py" "$DATASET" "$TASK_ID" "$RUN/task.txt" || exit 4

if [ "$CHECK_ONLY" = yes ]; then
  echo "check-only ok"
  echo "run folder: $RUN"
  DONE=yes
  exit 0
fi
mkdir -p "$RECORDS" || precheck_fail "cannot make records folder $RECORDS"
mkdir -p "$LC_MINI_CONFIG_DIR" || precheck_fail "cannot make mini config folder $LC_MINI_CONFIG_DIR"

# ---------- 3. Box cleanup, also run by a trap if the script stops early. ----------
CLEANED=no
REMOVED=""
cleanup_boxes() {
  [ "$CLEANED" = yes ] && return 0
  CLEANED=yes
  i=0
  while [ "$i" -lt 15 ]; do   # up to 30 seconds, checking every 2 seconds
    LEFT=$(docker ps -a --format '{{.Names}}' 2>/dev/null | grep '^minisweagent-' || true)
    [ -z "$LEFT" ] && break
    sleep 2
    i=$((i + 1))
  done
  for n in $LEFT; do
    if docker rm -f "$n" >/dev/null 2>&1; then
      echo "removed box: $n"
      REMOVED="$REMOVED $n"
    else
      echo "WARNING: could not remove box $n"
    fi
  done
}
# If the run stops after mini started and before its record, record it as INTERRUPTED. Failures ignored.
MINI_STARTED=no
RECORDED=no
record_interrupted() {
  [ "$MINI_STARTED" = yes ] && [ "$RECORDED" = no ] || return 0
  RECORDED=yes
  "$PY" -I "$REPO/agent/record_run.py" write --interrupted --run-dir "$RUN" --task-id "$TASK_ID" \
    --started-utc "$STARTED_UTC" --difficulty "$DIFFICULTY" --script-exit-code 4 \
    --mini-exit-code "${MINI_RC:-}" --grade-timeout "$GRADE_TIMEOUT" --dataset-commit "$DATASET_HEAD" \
    --config-files "$CONFIG_FILES" \
    && "$PY" -I "$REPO/agent/record_run.py" append --run-dir "$RUN" --records-dir "$RECORDS" || true
}
trap 'cleanup_boxes; record_interrupted; [ "$DONE" = yes ] || exit 4' EXIT
trap 'exit 4' HUP INT TERM

# ---------- 4. Run mini ONCE. The key goes to this one program only. ----------
cd "$REPO"
# Build "-c FILE" for each name in CONFIG_FILES, in order (the one list used here and in the summary),
# then point mini's box at LC_IMAGE (mini reads "-c key=value" as a setting).
set --
for c in $CONFIG_FILES; do set -- "$@" -c "$c"; done
set -- "$@" -c "environment.image=$IMAGE"
START=$(date +%s)
MINI_STARTED=yes
set +e
GEMINI_API_KEY="$KEY_VALUE" LITELLM_LOCAL_MODEL_COST_MAP=True MSWEA_CONFIGURED=true \
  MSWEA_GLOBAL_CONFIG_DIR="$LC_MINI_CONFIG_DIR" \
  "$MINI" "$@" \
  -t "$(cat "$RUN/task.txt")" -o "$RUN/traj.json" --exit-immediately \
  < /dev/null > "$RUN/mini.out" 2>&1
MINI_RC=$?
set -e
SECONDS_TAKEN=$(( $(date +%s) - START ))
cleanup_boxes

# ---------- 5. Key check: counts only, the key is never printed. ----------
set +e
KEY_COUNTS=$(LC_KEY_CHECK="$KEY_VALUE" "$PY" -I - "$RUN/mini.out" "$RUN/traj.json" <<'EOF'
import os, sys
key = os.environ.get("LC_KEY_CHECK", "")
counts, ok = [], bool(key)
for path in sys.argv[1:]:
    try:
        n = open(path, encoding="utf-8", errors="replace").read().count(key) if key else -1
        counts.append(str(n))
        ok = ok and n == 0
    except FileNotFoundError:
        counts.append("missing")  # no file, so nothing leaked into it
print(f"mini.out {counts[0]}, traj.json {counts[1]}")
sys.exit(0 if ok else 1)
EOF
)
KEY_RC=$?
set -e
[ "$KEY_RC" -eq 0 ] || echo "WARNING: key check failed ($KEY_COUNTS)"

# ---------- 6. Read the trajectory and extract the answer. ----------
INFO=$("$PY" -I - "$RUN/traj.json" "$RUN/answer.py" <<'EOF'
import json, sys
try:
    t = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    print("no trajectory"); print("?"); print("no"); sys.exit(0)
info = t.get("info") or {}
print(info.get("exit_status", "?"))
print((info.get("model_stats") or {}).get("api_calls", "?"))
submission = info.get("submission") or ""
if submission.strip():
    with open(sys.argv[2], "x", encoding="utf-8") as f:
        f.write(submission)
    print("yes")
else:
    print("no")
EOF
) || INFO="could not read trajectory
?
no"
EXIT_STATUS=$(printf '%s\n' "$INFO" | sed -n 1p)
API_CALLS=$(printf '%s\n' "$INFO" | sed -n 2p)
HAS_ANSWER=$(printf '%s\n' "$INFO" | sed -n 3p)

# ---------- 7. Grade inside the locked box (only if there is an answer). ----------
if [ "$HAS_ANSWER" = yes ]; then
  set +e
  sh "$REPO/grader/grade.sh" "$TASK_ID" "$RUN/answer.py" "$GRADE_TIMEOUT" > "$RUN/grade.out" 2>&1
  GRADE_RC=$?
  set -e
  GRADE_LINE=$(tail -n 1 "$RUN/grade.out")
  # Trust the grade only if the exit code and grade.sh's own last line agree.
  FINAL=2
  if [ "$GRADE_RC" -eq 0 ] && [ "$GRADE_LINE" = "PASS $TASK_ID" ]; then
    FINAL=0
  elif [ "$GRADE_RC" -eq 1 ]; then
    case "$GRADE_LINE" in "FAIL $TASK_ID: "*) FINAL=1 ;; esac
  fi
else
  GRADE_RC=""
  GRADE_LINE="not graded: no answer"
  FINAL=3
fi

# ---------- 7b. Key check of the answer and grader output: counts only. ----------
set +e
KEY_COUNTS2=$(LC_KEY_CHECK="$KEY_VALUE" "$PY" -I - "$RUN/answer.py" "$RUN/grade.out" <<'EOF'
import os, sys
key = os.environ.get("LC_KEY_CHECK", "")
parts, ok = [], bool(key)
for path in sys.argv[1:]:
    name = os.path.basename(path)
    try:
        n = open(path, encoding="utf-8", errors="replace").read().count(key) if key else -1
        parts.append(f"{name} {n}")
        ok = ok and n == 0
    except FileNotFoundError:
        parts.append(f"{name} missing")  # no file, so nothing leaked into it
print(", ".join(parts))
sys.exit(0 if ok else 1)
EOF
)
KEY2_RC=$?
set -e
KEY_OK=yes
[ "$KEY_RC" -eq 0 ] || KEY_OK=no
if [ "$KEY2_RC" -ne 0 ]; then
  KEY_OK=no
  echo "WARNING: key check of answer.py and grade.out failed ($KEY_COUNTS2)"
fi
KEY_COUNTS="$KEY_COUNTS; $KEY_COUNTS2"
[ "$KEY_OK" = yes ] || FINAL=4

# ---------- 8. Summary: written to summary.txt and printed. ----------
# Works without git too (for example a downloaded zip): then the commit is "unknown" and repo_dirty is null in the record.
REPO_DIRTY_OPT=""
DIRTY_NOTE=""
if REPO_COMMIT=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null); then
  # records/ is left out, so records kept inside the repo folder do not make a run look dirty.
  if [ -n "$(git -C "$REPO" --no-optional-locks status --porcelain -- . ':(exclude)records')" ]; then
    REPO_DIRTY_OPT="--repo-dirty=yes"
    DIRTY_NOTE=" (with uncommitted changes)"
  else
    REPO_DIRTY_OPT="--repo-dirty=no"
  fi
else
  REPO_COMMIT=unknown
fi
IMAGE_ID=$(docker image inspect --format '{{.Id}}' "$IMAGE" | cut -c8-19)
VERSIONS=$("$VENV/bin/python" -I -c "import importlib.metadata as m; print('mini-swe-agent', m.version('mini-swe-agent') + ', litellm', m.version('litellm'))") || VERSIONS="unknown"
LITELLM_VERSION=$(printf '%s\n' "$VERSIONS" | sed -n 's/.*litellm //p')
MODEL=$(sed -n 's/^  model_name: *//p' "$REPO/agent/gemini-textbased.yaml" 2>/dev/null || true)
[ -n "$MODEL" ] || MODEL=unknown

{
  echo "task: $TASK_ID"
  echo "model: $MODEL"
  echo "mini exit code: $MINI_RC | exit status: $EXIT_STATUS | model calls: $API_CALLS"
  echo "seconds taken (mini): $SECONDS_TAKEN"
  echo "grade: $GRADE_LINE"
  echo "grader time limit: $GRADE_TIMEOUT"
  echo "key counts: $KEY_COUNTS"
  echo "boxes removed:${REMOVED:- none}"
  echo "run folder: $RUN"
  echo "repo commit: $REPO_COMMIT$DIRTY_NOTE"
  echo "dataset commit: $DATASET_HEAD"
  echo "box image: $IMAGE (ID $IMAGE_ID)"
  echo "versions: $VERSIONS"
  echo "config files, in order: $CONFIG_FILES"
  echo "script exit code: $FINAL"
} > "$RUN/summary.txt"
cat "$RUN/summary.txt"

# ---------- 9. Record: RUN/record.json, then one line in RECORDS/runs.jsonl. Never retried. ----------
FINISHED_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)
RECORDED=yes
set +e
"$PY" -I "$REPO/agent/record_run.py" write --run-dir "$RUN" --task-id "$TASK_ID" \
  --started-utc "$STARTED_UTC" --finished-utc "$FINISHED_UTC" --difficulty "$DIFFICULTY" \
  --script-exit-code "$FINAL" --mini-exit-code "$MINI_RC" --mini-seconds "$SECONDS_TAKEN" \
  --grade-timeout "$GRADE_TIMEOUT" --grade-rc "$GRADE_RC" --key-ok "$KEY_OK" --boxes-removed "$REMOVED" \
  --repo-commit "$REPO_COMMIT" ${REPO_DIRTY_OPT:+"$REPO_DIRTY_OPT"} --dataset-commit "$DATASET_HEAD" \
  --box-image-id "$IMAGE_ID" --litellm-version "$LITELLM_VERSION" --config-files "$CONFIG_FILES" \
  && "$PY" -I "$REPO/agent/record_run.py" append --run-dir "$RUN" --records-dir "$RECORDS"
REC_RC=$?
set -e
echo "records folder: $RECORDS"
if [ "$REC_RC" -eq 0 ]; then echo "record: written"; else echo "record: NOT WRITTEN (see line above)"; fi
DONE=yes
exit "$FINAL"

#!/bin/sh
# Run a command inside the locked box. Locks: read-only files, no admin, no internet, memory and process caps.
# Usage: box/run.sh COMMAND...                  (plain run, unchanged)
#        box/run.sh --puzzle FILE COMMAND...    (grading run: also attaches FILE, the grader folder
#                                                and the dataset's eval_lcd/execution.py, all read-only,
#                                                and lets text be piped in; needs LC_DATASET_DIR)
# Settings: LC_IMAGE, LC_DATASET_DIR (see lib/settings.sh).
set -eu
REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/lib/settings.sh"
if [ "${1:-}" = "--puzzle" ]; then
  [ $# -ge 3 ] || { echo "usage: $0 --puzzle FILE COMMAND..." >&2; exit 2; }
  PUZZLE=$(realpath "$2"); shift 2
  [ -f "$PUZZLE" ] || { echo "puzzle file not found: $PUZZLE" >&2; exit 2; }
  DATASET=$(lc_dataset_dir) || exit 2
  exec docker run --rm -i --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --network none --memory 512m --pids-limit 100 \
    --mount type=bind,source="$PUZZLE",target=/puzzle/puzzle.json,readonly \
    --mount type=bind,source="$REPO/grader",target=/grader,readonly \
    --mount type=bind,source="$DATASET/eval_lcd/execution.py",target=/lcd/eval_lcd/execution.py,readonly \
    "$LC_IMAGE" "$@"
fi
exec docker run --rm --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --network none --memory 512m --pids-limit 100 "$LC_IMAGE" "$@"

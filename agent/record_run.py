# Writes the durable record of one agent run: "write" saves RUN_DIR/record.json, and "append" adds that same
# record as one line to RECORDS_DIR/runs.jsonl (plus a copy of the answer in RECORDS_DIR/answers/).
# Standard library only. Never reads the environment, so it never sees the key.
#
# Usage:
#   python3.12 -I agent/record_run.py write  --run-dir DIR --task-id ID --started-utc T --script-exit-code N [more options]
#   python3.12 -I agent/record_run.py append --run-dir DIR --records-dir DIR
# Exit codes: 0 = done; 1 = "RECORD NOT WRITTEN: <reason>" was printed.
#
# Outcome rule (first match wins):
#   INTERRUPTED       --interrupted was given (the run stopped early; the trap records what is known)
#   KEY_CHECK_FAILED  --key-ok no
#   PASS              answer.py exists, grade exit code 0 and the grade line is exactly "PASS <task_id>"
#   FAIL              answer.py exists, grade exit code 1 and the grade line starts with "FAIL <task_id>: "
#   GRADER_ERROR      answer.py exists, anything else
#   NO_ANSWER         no answer.py, traj.json readable, mini exit code 0, and the agent stopped in a normal way
#                     (exit status Submitted, LimitsExceeded, TimeExceeded or RepeatedFormatError)
#   RUN_ERROR         no answer.py, anything else (mini crashed, no trajectory, model or API error)
import argparse
import hashlib
import json
import os
import re
import sys
from pathlib import Path

SCHEMA_VERSION = 1
GRADE_LINE_CAP = 300
ANSWER_CAP_BYTES = 20 * 1024
NORMAL_STOPS = {"Submitted", "LimitsExceeded", "TimeExceeded", "RepeatedFormatError"}
RUN_ID_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*-\d{8}-\d{6}Z")
# The script exit code each outcome should come with (run_one.sh's exit codes).
EXPECTED_EXIT = {"PASS": 0, "FAIL": 1, "GRADER_ERROR": 2, "NO_ANSWER": 3, "RUN_ERROR": 3,
                 "KEY_CHECK_FAILED": 4, "INTERRUPTED": 4}


class RecordError(Exception):
    pass


class Parser(argparse.ArgumentParser):
    def error(self, message):  # bad options also end in the loud line
        raise RecordError(f"bad options ({message})")


def opt_int(text):
    return None if text in ("", "none") else int(text)


def yes_no(text):
    if text not in ("yes", "no"):
        raise ValueError
    return text == "yes"


def sha256_of(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_traj(run_dir):
    """Return (info dict or None). Never returns message text."""
    try:
        t = json.loads((run_dir / "traj.json").read_text(encoding="utf-8"))
        info = t.get("info")
        return info if isinstance(info, dict) else None
    except Exception:
        return None


def dig(d, *keys):
    for k in keys:
        if not isinstance(d, dict):
            return None
        d = d.get(k)
    return d


def last_line(path):
    try:
        lines = [ln for ln in path.read_text(encoding="utf-8", errors="replace").splitlines() if ln.strip()]
    except OSError:
        return None
    return lines[-1][:GRADE_LINE_CAP] if lines else None


def decide_outcome(a, info, has_answer, grade_line):
    if a.interrupted:
        return "INTERRUPTED"
    if a.key_ok is False:
        return "KEY_CHECK_FAILED"
    if has_answer:
        if a.grade_rc == 0 and grade_line == f"PASS {a.task_id}":
            return "PASS"
        if a.grade_rc == 1 and grade_line and grade_line.startswith(f"FAIL {a.task_id}: "):
            return "FAIL"
        return "GRADER_ERROR"
    status = info.get("exit_status") if info else None
    if info is not None and a.mini_exit_code == 0 and status in NORMAL_STOPS:
        return "NO_ANSWER"
    return "RUN_ERROR"


def cmd_write(a):
    run_dir = Path(a.run_dir)
    if not run_dir.is_dir():
        raise RecordError(f"run folder not found: {run_dir}")
    run_id = run_dir.name
    if not RUN_ID_RE.fullmatch(run_id) or not run_id.startswith(a.task_id + "-"):
        raise RecordError(f"run folder name is not a valid run_id for {a.task_id}: {run_id}")
    out = run_dir / "record.json"
    if out.exists():
        raise RecordError(f"{out} already exists")

    info = read_traj(run_dir)
    config = dig(info, "config") or {}
    answer = run_dir / "answer.py"
    has_answer = answer.is_file()
    answer_bytes = answer.stat().st_size if has_answer else None
    task = run_dir / "task.txt"
    grade_line = last_line(run_dir / "grade.out") if has_answer else None
    outcome = decide_outcome(a, info, has_answer, grade_line)
    # Copy the answer only when the key check is known to have passed (so never for INTERRUPTED or KEY_CHECK_FAILED).
    answer_stored = bool(has_answer and answer_bytes <= ANSWER_CAP_BYTES and a.key_ok is True)

    record = {
        "schema_version": SCHEMA_VERSION,
        "run_id": run_id,
        "started_utc": a.started_utc,
        "finished_utc": a.finished_utc or None,
        "task_id": a.task_id,
        "difficulty": a.difficulty or None,
        "outcome": outcome,
        "script_exit_code": a.script_exit_code,
        "mini_exit_code": a.mini_exit_code,
        "agent_exit_status": dig(info, "exit_status"),
        "model_calls": dig(info, "model_stats", "api_calls"),
        "mini_seconds": a.mini_seconds,
        "grade_timeout_s": a.grade_timeout,
        "grade_line": grade_line,
        "key_counts_ok": a.key_ok,
        "model": dig(config, "model", "model_name"),
        "model_class": dig(config, "model_type"),
        "step_limit": dig(config, "agent", "step_limit"),
        "cost_tracking": dig(config, "model", "cost_tracking"),
        "task_sha256": sha256_of(task) if task.is_file() else None,
        "answer_sha256": sha256_of(answer) if has_answer else None,
        "answer_bytes": answer_bytes,
        "answer_stored": answer_stored,
        "boxes_removed": a.boxes_removed.split() if a.boxes_removed else [],
        "repo_commit": a.repo_commit or None,
        "repo_dirty": a.repo_dirty,
        "dataset_commit": a.dataset_commit or None,
        "box_image_id": a.box_image_id or None,
        "mini_version": dig(info, "mini_version"),
        "litellm_version": a.litellm_version or None,
        "config_files": a.config_files.split() if a.config_files else [],
        "backfilled": a.backfilled,
    }
    line = json.dumps(record, ensure_ascii=False, separators=(",", ":"))
    with open(out, "x", encoding="utf-8") as f:
        f.write(line + "\n")
        f.flush()
        os.fsync(f.fileno())
    print(f"record written: {out} (outcome {outcome})")
    if EXPECTED_EXIT.get(outcome) != a.script_exit_code:
        print(f"WARNING: outcome {outcome} does not match script exit code {a.script_exit_code}")


def cmd_append(a):
    run_dir, records_dir = Path(a.run_dir), Path(a.records_dir)
    if not records_dir.is_dir():
        raise RecordError(f"records folder not found: {records_dir}")
    try:
        text = (run_dir / "record.json").read_text(encoding="utf-8")
        record = json.loads(text)
    except Exception:
        raise RecordError(f"cannot read a valid {run_dir / 'record.json'}")
    if not isinstance(record, dict) or record.get("run_id") != run_dir.name:
        raise RecordError("record.json does not belong to this run folder")
    run_id = record["run_id"]

    log = records_dir / "runs.jsonl"
    seen = set()
    if log.exists():
        data = log.read_text(encoding="utf-8")
        if data and not data.endswith("\n"):
            raise RecordError(f"{log} does not end with a newline (possible partial line); not touched")
        for n, ln in enumerate(data.splitlines(), 1):
            try:
                obj = json.loads(ln)
                seen.add(obj["run_id"])
            except Exception:
                raise RecordError(f"{log} line {n} is not a valid record; not touched")
    if run_id in seen:
        raise RecordError(f"run_id {run_id} is already in {log}")

    if record.get("answer_stored"):
        answers = records_dir / "answers"
        answers.mkdir(exist_ok=True)
        src, dst = run_dir / "answer.py", answers / f"{run_id}.py"
        if not src.is_file() or sha256_of(src) != record.get("answer_sha256"):
            raise RecordError("answer.py is missing or does not match answer_sha256")
        if dst.exists():
            if sha256_of(dst) != record["answer_sha256"]:
                raise RecordError(f"{dst} exists with different content")
        else:
            with open(dst, "xb") as f:
                f.write(src.read_bytes())
                f.flush()
                os.fsync(f.fileno())

    line = json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n"
    with open(log, "a", encoding="utf-8") as f:
        f.write(line)
        f.flush()
        os.fsync(f.fileno())
    print(f"record appended: {log} ({run_id})")


def main():
    p = Parser(prog="record_run.py")
    sub = p.add_subparsers(dest="cmd", required=True, parser_class=Parser)
    w = sub.add_parser("write")
    w.add_argument("--run-dir", required=True)
    w.add_argument("--task-id", required=True)
    w.add_argument("--started-utc", required=True)
    w.add_argument("--finished-utc", default="")
    w.add_argument("--difficulty", default="")
    w.add_argument("--script-exit-code", type=int, required=True)
    w.add_argument("--mini-exit-code", type=opt_int, default=None)
    w.add_argument("--mini-seconds", type=opt_int, default=None)
    w.add_argument("--grade-timeout", type=opt_int, default=None)
    w.add_argument("--grade-rc", type=opt_int, default=None)
    w.add_argument("--key-ok", type=yes_no, default=None)
    w.add_argument("--interrupted", action="store_true")
    w.add_argument("--boxes-removed", default="")
    w.add_argument("--repo-commit", default="")
    w.add_argument("--repo-dirty", type=yes_no, default=None)
    w.add_argument("--dataset-commit", default="")
    w.add_argument("--box-image-id", default="")
    w.add_argument("--litellm-version", default="")
    w.add_argument("--config-files", default="")
    w.add_argument("--backfilled", action="store_true")
    ap = sub.add_parser("append")
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--records-dir", required=True)
    a = p.parse_args()
    (cmd_write if a.cmd == "write" else cmd_append)(a)


if __name__ == "__main__":
    try:
        main()
    except RecordError as e:
        print(f"RECORD NOT WRITTEN: {e}")
        sys.exit(1)
    except Exception as e:  # never print data, only the error type
        print(f"RECORD NOT WRITTEN: unexpected {type(e).__name__}")
        sys.exit(1)

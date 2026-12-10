# leetcode-agent

A small harness that runs a language-model agent on one LeetCode-style puzzle at a time, grades the answer
against the puzzle's hidden tests inside a locked Docker container, and records every run.

It uses the [LeetCodeDataset](https://github.com/newfacade/LeetCodeDataset) test split (v0.3.1, 228 puzzles),
the [mini-swe-agent](https://github.com/SWE-agent/mini-swe-agent) agent, and Google's Gemini models through
[LiteLLM](https://github.com/BerriAI/litellm).

**This repository contains no problem text, no hidden tests and no reference answers.** You download the
dataset yourself; the scripts read it from your copy at run time.

## How it works: four boxes

1. **Puzzle.** `agent/make_task.py` builds the task text from three public fields of one puzzle: the problem
   description, the starter code and the header that runs before every answer. It never uses the hidden tests
   or the reference answer, and checks that neither ended up in the text.
2. **Agent.** `agent/run_one.sh` starts mini-swe-agent once. The model writes and tests its solution by
   running commands inside a locked container, then submits it.
3. **Grader.** `grader/grade.sh` runs the submitted answer against the puzzle's hidden tests, again inside a
   locked container, using the dataset's own, unmodified evaluation code. Result: PASS, FAIL or grader error.
4. **Record.** `agent/record_run.py` writes one JSON line per run to `runs.jsonl` and keeps a copy of the
   answer, so every result can be traced back to its model, limits, versions and commits.

## Safety model

- Puzzle and answer code runs only inside the locked box, a Docker container started with: read-only file
  system (only `/tmp` is writable), all Linux capabilities dropped, no privilege escalation, no network,
  512 MB of memory, at most 100 processes. The same flags are used for the agent's commands (`agent/mini-docker.yaml`) and for grading (`box/run.sh`).
- Only one program gets the API key. `agent/run_one.sh` reads the key once, removes the variable from
  its own environment, and hands the key only to the mini-swe-agent process. Nothing is forwarded into the box.
  After each run the script counts how often the key appears in the agent's output, the trajectory, the answer
  and the grader output; any count other than 0 fails the run (exit code 4) and the answer is not stored.
- The scripts never print the key or write it to a file.
- Before every run the scripts check that the dataset is at commit 182cd19f with no local changes.
- There are no automatic retries: a batch never runs a puzzle twice. `--resume` (below) runs a puzzle again only
  if its last record is RUN_ERROR or INTERRUPTED, and never after KEY_CHECK_FAILED.
- Run files are kept outside the repository, because they can contain puzzle text and model output.

## Requirements

- Linux on x86_64 with Docker
- Python 3.12 on the host (standard library only for the scripts) and `git`
- A POSIX shell (`sh`), plus `awk`, `sed`, `grep`, `realpath` and `mktemp`
- A Gemini API key, for agent runs only (the grader and the lock test need no key)

## Setup

1. **Get the dataset at the pinned commit** and point `LC_DATASET_DIR` at it:

   ```
   git clone https://github.com/newfacade/LeetCodeDataset.git
   git -C LeetCodeDataset checkout 182cd19f
   export LC_DATASET_DIR="$PWD/LeetCodeDataset"
   ```

   Do not edit or `pip install` the dataset; the scripts refuse to run if it has local changes.

2. **Build the box image:**

   ```
   docker build -t lc-box:v1 box/
   ```

3. **Install the pinned Python packages** into their own environment (default `~/.leetcode-agent/venv`):

   ```
   python3.12 -m venv --without-pip ~/.leetcode-agent/venv
   python3.12 -m pip --python ~/.leetcode-agent/venv/bin/python install --require-hashes --no-deps --only-binary=:all: -r agent/requirements.lock.txt
   ```

   This needs pip for the host's Python 3.12 (on Debian/Ubuntu: `apt install python3-pip`). If
   `python3.12 -m venv` already includes pip on your system, `~/.leetcode-agent/venv/bin/pip install ...`
   with the same options also works.

4. **Provide the key** in the environment variable `GEMINI_API_KEY` (or name another variable with
   `LC_KEY_VAR`). Do not put it in a file inside this folder.

## Settings

All settings are environment variables with defaults (see `lib/settings.sh`). Only `LC_DATASET_DIR` is required.

| Variable | Meaning | Default |
|---|---|---|
| `LC_DATASET_DIR` | LeetCodeDataset clone at commit 182cd19f | none (required) |
| `LC_VENV` | Python environment holding mini-swe-agent | `$HOME/.leetcode-agent/venv` |
| `LC_RUNS_DIR` | One folder per agent run | `$HOME/.leetcode-agent/runs` |
| `LC_RECORDS_DIR` | `runs.jsonl` and `answers/` | `$HOME/.leetcode-agent/records` |
| `LC_MINI_CONFIG_DIR` | mini-swe-agent's global config folder | `$HOME/.leetcode-agent/mini-config` |
| `LC_BATCH_OUT_DIR` | Screen output of batch runs | `$HOME/.leetcode-agent/batch-out` |
| `LC_IMAGE` | Box image name | `lc-box:v1` |
| `LC_PYTHON` | Host Python 3.12 | `python3.12` found on `PATH` |
| `LC_KEY_VAR` | Name of the variable holding the API key | `GEMINI_API_KEY` |

The model and the agent's limits are set in `agent/gemini-textbased.yaml` (model
`gemini/gemini-3.5-flash-lite`, 15 model calls per run), not on the command line.

## Usage

**Check a puzzle without the key or the model** (runs the checks and builds the task text only; the key
variable does not need to be set and is not read):

```
sh agent/run_one.sh --check-only make-array-elements-equal-to-zero
```

**Run the agent on one puzzle**, grade it and record it:

```
sh agent/run_one.sh make-array-elements-equal-to-zero
```

**Run a batch** of puzzles, one at a time:

```
sh agent/batch.sh --difficulty Medium --seed 7 --count 5
```

`--difficulty` takes `Easy`, `Medium`, `Hard` or `all` (`--all` is short for `--difficulty all`). The batch
sorts the task_ids, leaves out any `--exclude TASK_ID`, and then picks:

- `--order sorted` (default): `random.Random(seed).sample(ids, count)`, or the plain sorted list when the count is
  every puzzle (the default for `--all`).
- `--order shuffled`: `random.Random(seed).shuffle(ids)` and the first `count`, so any first part of the list is a
  random sample.

Other options: `--resume` skips puzzles whose last record in `$LC_RECORDS_DIR/runs.jsonl` is PASS, FAIL,
NO_ANSWER or GRADER_ERROR and runs again those whose last record is RUN_ERROR or INTERRUPTED; `--max-runs N`
stops cleanly after N runs and prints how many are left; `--pause N` waits N seconds between runs (default 0);
`--list-only` prints the picks and stops.

The batch stops on exit code 4 from a run, on two RUN_ERRORs in a row (NO_ANSWER does not count), on two runs in
a row that wrote no record (exit code 3), or when a run shows quota or rate-limit lines: at once if they mention a
daily limit (`PerDay` or `per day`), otherwise after two such runs in a row. After a single short-term rate limit
it waits 90 seconds and goes on.

**Rate-limited runs are run again by `--resume`.** The batch output folder holds two files that are only ever
appended to:

- `rate_limited.txt`: the task_id of every run that showed rate-limit lines, one per line.
- `rate_limit_cleared.txt`: the task_id of a rate-limited puzzle once a later run of it shows no rate-limit lines
  and writes a record.

A puzzle counts as still rate-limited while its task_id appears more often in `rate_limited.txt` than in
`rate_limit_cleared.txt`. `--resume` runs such a puzzle again whatever its last outcome (a run cut short by a
rate limit can still end as PASS, FAIL or NO_ANSWER). Records are never changed. These files are found through
the output folder, so every resume must use the same `--difficulty`/`--all`, `--seed`, `--count`, `--order` and
`--exclude` options (and the same `--out`, if one was given): those options decide the default output folder.
`--max-runs` and `--pause` may change from one day to the next.

**Summarize the records** (each puzzle counted once, by its latest record; PASS rate with a Wilson 95% interval):

```
python3.12 -I agent/summarize_records.py "$LC_RECORDS_DIR/runs.jsonl"
```

**Grade one answer file yourself:**

```
sh grader/grade.sh TASK_ID path/to/answer.py 90
```

**Check the grader on all 228 reference answers** (no key, no model; about 4 minutes at 90 s):

```
sh grader/sweep.sh 90
```

**Lock test without a key:** see the comment at the top of `agent/scripted-lock-test.yaml`.

## Outcomes and exit codes

`agent/run_one.sh` exits with:

| Exit code | Meaning | Outcome in the record |
|---|---|---|
| 0 | The answer passed the hidden tests | `PASS` |
| 1 | The answer failed the hidden tests | `FAIL` |
| 2 | The grader could not give a clear result | `GRADER_ERROR` |
| 3 | No answer: the agent stopped without submitting, or the run itself failed | `NO_ANSWER` or `RUN_ERROR` |
| 4 | A pre-check failed, the key check failed, or the run was stopped | `KEY_CHECK_FAILED`, `INTERRUPTED` (pre-check failures are not recorded) |

`NO_ANSWER` means the agent stopped in a normal way (for example it reached the step limit) without an
answer; `RUN_ERROR` means mini-swe-agent or the model call failed.

`grader/grade.sh`: 0 PASS, 1 FAIL, 2 grader error. `grader/sweep.sh`: 0 all PASS, 1 at least one FAIL,
2 at least one grader error. `agent/batch.sh`: 0 done or stopped by `--max-runs`, 1 bad options or setup,
3 two RUN_ERRORs in a row or two runs in a row without a record, 4 a run gave exit code 4 or a puzzle's last
record is KEY_CHECK_FAILED, 5 a daily rate limit or rate-limit lines in two runs in a row.

## Record format

Each run that started the agent adds one JSON line to `$LC_RECORDS_DIR/runs.jsonl` (schema version 1) and,
when the run produced an answer and passed the key check, a copy of the answer in
`$LC_RECORDS_DIR/answers/<run_id>.py`. Fields:

`schema_version`, `run_id` (task_id plus UTC time), `started_utc`, `finished_utc`, `task_id`, `difficulty`,
`outcome`, `script_exit_code`, `mini_exit_code`, `agent_exit_status`, `model_calls`, `mini_seconds`,
`grade_timeout_s`, `grade_line`, `key_counts_ok`, `model`, `model_class`, `step_limit`, `cost_tracking`,
`task_sha256`, `answer_sha256`, `answer_bytes`, `answer_stored`, `boxes_removed`, `repo_commit`,
`repo_dirty`, `dataset_commit`, `box_image_id`, `mini_version`, `litellm_version`, `config_files`, `backfilled`.

When the code is not in a git checkout (for example a downloaded zip), `repo_commit` is `unknown` and
`repo_dirty` is `null`.

Records do not contain the problem text, the trajectory or the key. `grade_line` is the last line of the
grader's output, cut to 300 characters: for a FAIL it reads `FAIL <task_id>: timed out` or
`FAIL <task_id>: failed: <error message>`, and that error message comes from the failing code, so it may
include values the code was working with.

## Baseline run (all 228 puzzles)

A baseline run tries every puzzle once with the current settings. Keep its files apart from any earlier runs:

```
export LC_RECORDS_DIR="$HOME/.leetcode-agent/baseline/records"
export LC_RUNS_DIR="$HOME/.leetcode-agent/baseline/runs"
export LC_BATCH_OUT_DIR="$HOME/.leetcode-agent/baseline/batch-out"
mkdir -p "$LC_RECORDS_DIR" "$LC_RUNS_DIR" "$LC_BATCH_OUT_DIR"
sh agent/batch.sh --all --order shuffled --seed 7 --resume --max-runs 80
```

Run the same command again on later days: `--resume` skips what is already recorded, and `--order shuffled`
means the puzzles done so far are a random sample of all 228. Each run makes up to 15 model calls, so on a
free-tier key with a daily request limit, plan the number of runs per day (`--max-runs`) to fit it. If the
batch stops with exit code 5 and a daily-limit message, run the command again the next day. Check progress at
any time with `agent/summarize_records.py`.

At the end of the baseline, check that no puzzle is still rate-limited. The output folder of the command above is
`$LC_BATCH_OUT_DIR/all-seed7-count228-shuffled`; if it has no `rate_limited.txt`, no run was rate-limited.
Otherwise compare how often each task_id appears in the two files:

```
D="$LC_BATCH_OUT_DIR/all-seed7-count228-shuffled"
sort "$D/rate_limited.txt" | uniq -c > /tmp/rate-limited-counts.txt
sort "$D/rate_limit_cleared.txt" 2>/dev/null | uniq -c > /tmp/rate-cleared-counts.txt
diff /tmp/rate-limited-counts.txt /tmp/rate-cleared-counts.txt && echo "no puzzle is still rate-limited"
```

Only the lines `diff` prints that name a task_id matter: each one is a puzzle that still needs a run. Its
position lines (such as `1d0`) can be ignored. The same answer comes from the batch itself:
`sh agent/batch.sh --all --order shuffled --seed 7 --resume --list-only` marks such puzzles
`(run again: rate-limited)`.

## Limitations

- Results so far (`docs/RESULTS.md`) cover 16 distinct puzzles (6 Easy, 5 Medium, 5 Hard). The 15 batch
  puzzles were each tried once; the first Easy puzzle (`smallest-number-with-all-set-bits`) was tried more than
  once while the harness was being built and is excluded from the batch tables. That is an early signal, not a
  performance rate, and this project makes no claim about how well any model solves LeetCode.
- One model (`gemini/gemini-3.5-flash-lite`) and one set of limits were used.
- A PASS means the answer passed the dataset's hidden tests; a few puzzles have very small tests.
- The quota and rate-limit checks in `agent/batch.sh`, including the daily-limit check, are plain text matches
  that have not been tested against a real quota error.
- Known problems and their workarounds are listed in `docs/KNOWN_ISSUES.md`.

## API key and data use

Agent runs send the puzzle text and the agent's commands and outputs to Google's Gemini API. Free-tier API
keys can come with different data-use terms than paid ones (for example, use of your inputs to improve
Google's products). Read Google's current Gemini API terms before using a key with this project.

## Credits and licenses

This project's own code is released under the MIT License (see `LICENSE`). It does not include code from the
projects below; they are downloaded or installed separately.

- LeetCodeDataset by newfacade, MIT License. Used at run time from your own copy (commit 182cd19f),
  including its unmodified `eval_lcd/execution.py` for grading. The problem statements themselves come from
  LeetCode; this repository includes none of them.
- mini-swe-agent by Kilian A. Lieret and Carlos E. Jimenez, MIT License (version 2.4.6).
- LiteLLM by BerriAI, MIT License for the open-source package (version 1.92.2); its `enterprise/` folder
  has a separate license and is not used here.
- sortedcontainers by Grant Jenks, Apache License 2.0 (version 2.4.0), installed in the box image because
  some puzzles use it.
- The box image is based on the official `python:3.12-slim` Docker image.

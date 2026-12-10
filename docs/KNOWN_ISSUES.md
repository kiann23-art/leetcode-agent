# Known issues

## 1. `from math import *` breaks 3-argument `pow`

**What happens.** In LeetCodeDataset v0.3.1 (test split, 228 puzzles, commit 182cd19f), every puzzle's header
(the `prompt` field) contains the line `from math import *` (228 of 228). That import replaces Python's
built-in `pow` with `math.pow`, which accepts only 2 arguments. Any answer that calls `pow(base, exp, mod)`
then crashes:

```
from math import *
print(pow(2, 3, 5))      # TypeError: pow expected 2 arguments, got 3

from math import *
from builtins import pow
print(pow(2, 3, 5))      # 3
```

Both lines above were run inside the locked box.

**What this project does.** The grader (`grader/grade_in_box.py`) adds one line, `from builtins import pow`,
right after the header, on a copy of the puzzle record. The dataset is never edited. The task text shown to
the agent (`agent/make_task.py`) includes the same line after the header, so the agent sees what will run.
The grader also prints a warning if an answer itself contains `from math import *`, `from math import pow`
or `pow =`.

**Measured effect on the reference answers.** A sweep of all 228 reference answers with the fix switched off
(a temporary copy of the grader with `POW_FIX = ""`, locked box, 90 s limit) gave 228 PASS, 0 FAIL,
0 grader errors. A text scan finds 2 reference answers that call `pow` with 3 arguments
(`final-array-state-after-k-multiplication-operations-ii` and
`count-the-number-of-arrays-with-k-matching-adjacent-elements`); their hidden tests (2 and 1 asserts) never
reach those lines. So the fix changes no reference-answer result. It matters for other answers, such as
agent-written ones, that call 3-argument `pow` on a path the tests do reach. That effect has not been measured.

## 2. Some reference answers are slower than the dataset's 3-second default

With the dataset's default limit of 3.0 seconds per puzzle, some reference answers time out on this
machine. `agent/run_one.sh` therefore always grades with a 90-second limit; at 90 seconds all 228 reference
answers pass (see `docs/RESULTS.md`). `grader/grade.sh` and `grader/sweep.sh` keep 3.0 as their default
when no limit is given.

## 3. LiteLLM's tool-calling route needs `fastapi`

With mini-swe-agent's tool-calling model class (`model_class: litellm`), LiteLLM 1.92.2 loads extra server
code when tools are sent, and the run stops with `ModuleNotFoundError: No module named 'fastapi'`
(`fastapi` is not in `agent/requirements.lock.txt`). This project uses the text-based route instead:
`model_class: litellm_textbased` with mini-swe-agent's `mini_textbased.yaml`, where the agent writes each
command in a fenced `mswea_bash_command` block.

## 4. The cost limit does not protect runs with this model

`gemini/gemini-3.5-flash-lite` has no price in LiteLLM 1.92.2's local price list, so
`agent/gemini-textbased.yaml` sets `cost_tracking: ignore_errors`. Cost is then counted as 0, so
`cost_limit` never triggers. The only per-run limit is `step_limit: 15` (model calls).

## 5. The agent's own commands stop after 30 seconds

mini-swe-agent stops any single command after 30 seconds (its default). An agent that times its own
solution on large inputs can hit this limit repeatedly and run out of model calls before it submits.
This happened in one recorded Hard run (`maximize-active-section-with-trade-ii`, outcome NO_ANSWER).

## 6. Rebuilding the box image is not fully reproducible

`box/Dockerfile` pins the base image by digest
(`python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016`), but
`sortedcontainers==2.4.0` is installed from PyPI by version, without a file hash. A rebuild also gets a new
image ID (timestamps). Records store the image ID, so results from different builds can be told apart.

## 7. One run at a time

`agent/run_one.sh` removes every container whose name starts with `minisweagent-` after its run, and its
pre-check refuses to start if any exists. Running two copies at once (or other mini-swe-agent work on the same
Docker host) is not supported.

## 8. Rate-limit detection is untested

`agent/batch.sh` waits or stops when a run's output contains a quota or rate-limit line. The patterns it looks for
have not yet been checked against a real quota error, so an error worded differently would show up as
RUN_ERROR instead (two RUN_ERRORs in a row also stop the batch). The daily-limit check (`PerDay` or `per day`
in those lines) is untested in the same way: a daily limit it misses is treated as a short-term limit, and the
batch stops after the next rate-limited run.

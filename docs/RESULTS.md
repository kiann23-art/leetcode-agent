# Results

Small, early measurements. Every puzzle below was tried **once**; these are not performance rates.

## Setup used for all results

| Item | Value |
|---|---|
| Dataset | LeetCodeDataset v0.3.1, test split (228 puzzles: 48 Easy, 101 Medium, 79 Hard), commit 182cd19f |
| Agent | mini-swe-agent 2.4.6, text-based route, LiteLLM 1.92.2 |
| Model | `gemini/gemini-3.5-flash-lite` |
| Limits | 15 model calls per run; 30 s per agent command (mini 2.4.6 default); 90 s grading limit |
| Box | `box/Dockerfile`, base image pinned by digest |

## 1. Grader check on the dataset's reference answers

| Sweep | Limit | PASS | FAIL | Grader errors |
|---|---|---|---|---|
| With the pow fix (normal grader) | 90 s | 228 | 0 | 0 |
| Without the pow fix (see `docs/KNOWN_ISSUES.md`) | 90 s | 228 | 0 | 0 |

The sweep without the fix took 243 seconds of grading.

## 2. Size of the hidden tests

Counted by parsing each puzzle's `test` field (Python `ast`, no code run): the number of `assert`
statements per puzzle. No test has an assert inside a loop, so each assert runs once.

| Asserts | Puzzles |
|---|---|
| 0 | 0 |
| 1 | 1 |
| 2 | 1 |
| 3–5 | 0 |
| 6–10 | 2 |
| 11–20 | 0 |
| 21 or more | 224 |

Minimum 1, median 103, mean 101.9, maximum 266. The two puzzles with 1 and 2 asserts are
`count-the-number-of-arrays-with-k-matching-adjacent-elements` and
`final-array-state-after-k-multiplication-operations-ii`; a PASS on those says little.

## 3. Agent batches (5 puzzles per difficulty, one try each)

Per-run records are not included in this repository; the run figures below come from the author's own run logs.

Puzzles were picked by sorting all task_ids of one difficulty and taking `random.Random(7).sample(ids, 5)`.
For Easy, `smallest-number-with-all-set-bits` was left out before sampling because it had already been run.

| Difficulty | PASS | FAIL | NO_ANSWER | RUN_ERROR |
|---|---|---|---|---|
| Easy | 5 | 0 | 0 | 0 |
| Medium | 5 | 0 | 0 | 0 |
| Hard | 4 | 0 | 1 | 0 |

Per run:

| Difficulty | task_id | Outcome | Model calls | Seconds (agent) |
|---|---|---|---|---|
| Easy | make-array-elements-equal-to-zero | PASS | 6 | 41 |
| Easy | count-substrings-that-satisfy-k-constraint-i | PASS | 2 | 13 |
| Easy | maximum-subarray-with-equal-products | PASS | 6 | 43 |
| Easy | sum-of-variable-length-subarrays | PASS | 3 | 33 |
| Easy | check-if-digits-are-equal-in-string-after-operations-i | PASS | 2 | 9 |
| Medium | longest-common-prefix-after-at-most-one-removal | PASS | 6 | 36 |
| Medium | eat-pizzas | PASS | 7 | 48 |
| Medium | maximize-the-number-of-target-nodes-after-connecting-trees-i | PASS | 5 | 21 |
| Medium | reach-end-of-array-with-max-score | PASS | 2 | 10 |
| Medium | construct-string-with-minimum-cost-easy | PASS | 3 | 60 |
| Hard | maximize-active-section-with-trade-ii | NO_ANSWER (step limit reached) | 15 | 236 |
| Hard | find-the-count-of-monotonic-pairs-i | PASS | 3 | 12 |
| Hard | maximum-frequency-of-an-element-after-performing-operations-ii | PASS | 3 | 31 |
| Hard | count-connected-components-in-lcm-graph | PASS | 6 | 29 |
| Hard | count-number-of-balanced-permutations | PASS | 5 | 35 |

Whole-batch times: Easy 240 s, Medium 300 s, Hard 450 s (including 10-second pauses between runs).
No run showed a rate-limit error, and the API key was found 0 times in every record and stored answer.

The same picks should come from:

```
sh agent/batch.sh --difficulty Easy --exclude smallest-number-with-all-set-bits --pause 10
sh agent/batch.sh --difficulty Medium --pause 10
sh agent/batch.sh --difficulty Hard --pause 10
```

## What these results do not show

- Results cover 16 distinct puzzles (6 Easy, 5 Medium, 5 Hard). The 15 batch puzzles above were each tried
  once; the first Easy puzzle (`smallest-number-with-all-set-bits`) was tried more than once while the harness
  was being built and is excluded from the batch tables. This is an early signal, not a performance rate, and
  another try can give a different answer.
- They say nothing about other models, other limits, or the puzzles that were not picked.
- A PASS means the answer passed the dataset's hidden tests, not that it is correct for every input.

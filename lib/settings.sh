# Shared settings for the shell scripts. Sourced (". lib/settings.sh"), never run on its own.
# Every setting can be overridden by exporting an environment variable of the same name before running a script.
# Only LC_DATASET_DIR is required; everything else has a default.
#
#   LC_DATASET_DIR      LeetCodeDataset clone at commit 182cd19f            (required, no default)
#   LC_VENV             Python environment that holds mini-swe-agent      default: $HOME/.leetcode-agent/venv
#   LC_RUNS_DIR         one folder per agent run (task, trajectory, ...)  default: $HOME/.leetcode-agent/runs
#   LC_RECORDS_DIR      runs.jsonl and answers/                           default: $HOME/.leetcode-agent/records
#   LC_MINI_CONFIG_DIR  mini-swe-agent's own global config folder          default: $HOME/.leetcode-agent/mini-config
#   LC_BATCH_OUT_DIR    screen output of batch runs                        default: $HOME/.leetcode-agent/batch-out
#   LC_IMAGE            the locked box's Docker image                      default: lc-box:v1
#   LC_PYTHON           host Python 3.12 used by the scripts               default: python3.12 found on PATH
#   LC_KEY_VAR          NAME of the variable that holds the API key        default: GEMINI_API_KEY

LC_DATASET_DIR=${LC_DATASET_DIR:-}
LC_VENV=${LC_VENV:-$HOME/.leetcode-agent/venv}
LC_RUNS_DIR=${LC_RUNS_DIR:-$HOME/.leetcode-agent/runs}
LC_RECORDS_DIR=${LC_RECORDS_DIR:-$HOME/.leetcode-agent/records}
LC_MINI_CONFIG_DIR=${LC_MINI_CONFIG_DIR:-$HOME/.leetcode-agent/mini-config}
LC_BATCH_OUT_DIR=${LC_BATCH_OUT_DIR:-$HOME/.leetcode-agent/batch-out}
LC_IMAGE=${LC_IMAGE:-lc-box:v1}
LC_PYTHON=${LC_PYTHON:-$(command -v python3.12 || true)}
LC_KEY_VAR=${LC_KEY_VAR:-GEMINI_API_KEY}

# The dataset commit is fixed on purpose: every result depends on it.
LC_EXPECTED_DATASET_COMMIT=182cd19f
LC_DATA_REL=data/LeetCodeDataset-v0.3.1-test.jsonl.gz

# lc_dataset_dir: prints the dataset folder as an absolute path, or prints one line and returns 1.
lc_dataset_dir() {
  if [ -z "$LC_DATASET_DIR" ]; then
    echo "LC_DATASET_DIR is not set: point it at a LeetCodeDataset clone at commit $LC_EXPECTED_DATASET_COMMIT" >&2
    return 1
  fi
  (cd "$LC_DATASET_DIR" 2>/dev/null && pwd) || { echo "LC_DATASET_DIR is not a folder: $LC_DATASET_DIR" >&2; return 1; }
}

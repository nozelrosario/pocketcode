#!/data/data/com.termux/files/usr/bin/env bash

# Re-exec under bash if invoked via POSIX sh/dash (e.g. `sh llama-termux.sh`)
if [ -z "${BASH_VERSION:-}" ]; then
    if command -v bash >/dev/null 2>&1; then
        exec bash "$0" "$@"
    elif [ -x /data/data/com.termux/files/usr/bin/bash ]; then
        exec /data/data/com.termux/files/usr/bin/bash "$0" "$@"
    else
        echo "ERROR: bash is required. Run: bash $0 $*" >&2
        exit 1
    fi
fi

# ==============================================================================
# Isolated Termux llama.cpp Router-Mode Server & Multi-Model Manager
# Runs llama-server in router mode (--models-dir, --models-max, --jinja)
# inside a single isolated root directory ($LLAMA_WORKDIR, default ~/llama-local).
# ==============================================================================

set -euo pipefail

SCRIPT_NAME="$(basename "${BASH_SOURCE[0]:-$0}")"
SCRIPT_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd -P || pwd)"
SCRIPT_SELF_PATH="${SCRIPT_SELF_DIR}/${SCRIPT_NAME}"
GLOBAL_CLI_NAME="llm-server"

# ------------------------------------------------------------------------------
# Colors & Logging
# ------------------------------------------------------------------------------
if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'
    CYAN=$'\033[0;36m'
    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    NC=$'\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    CYAN=''
    BOLD=''
    DIM=''
    NC=''
fi

log_info()    { printf '%b[INFO]%b %s - %s\n' "$BLUE" "$NC" "$(date +'%T')" "$1"; }
log_success() { printf '%b[SUCCESS]%b %s - %s\n' "$GREEN" "$NC" "$(date +'%T')" "$1"; }
log_warn()    { printf '%b[WARN]%b %s - %s\n' "$YELLOW" "$NC" "$(date +'%T')" "$1" >&2; }
log_error()   { printf '%b[ERROR]%b %s - %s\n' "$RED" "$NC" "$(date +'%T')" "$1" >&2; }
log_step()    { ui_header "$1"; }

term_width() {
    local cols=""
    if [[ "${LLAMA_UI_WIDTH:-}" =~ ^[1-9][0-9]*$ ]]; then
        cols="$LLAMA_UI_WIDTH"
    elif [[ -t 1 || -t 2 || -t 0 ]]; then
        if command -v tput >/dev/null 2>&1; then
            cols="$(tput cols 2>/dev/null || true)"
        fi
        if [[ ! "$cols" =~ ^[1-9][0-9]*$ ]] && command -v stty >/dev/null 2>&1; then
            local sz=""
            sz="$(stty size </dev/tty 2>/dev/null || true)"
            cols="${sz##* }"
        fi
    fi
    if [[ ! "$cols" =~ ^[1-9][0-9]*$ ]]; then
        cols="${COLUMNS:-44}"
    fi
    [[ "$cols" =~ ^[1-9][0-9]*$ ]] || cols="44"
    (( cols < 28 )) && cols=28
    echo "$cols"
}

ui_rule_width() {
    local cols
    cols="$(term_width)"
    (( cols > 54 )) && cols=54
    echo "$cols"
}

repeat_dash() {
    local count="${1:-42}"
    (( count < 1 )) && count=1
    local pad=""
    printf -v pad '%*s' "$count" ""
    printf '%s' "${pad// /-}"
}

truncate_to_width() {
    local str="$1"
    local max_len="$2"
    if (( max_len <= 3 )); then
        printf '%s' "${str:0:$max_len}"
        return
    fi
    if (( ${#str} > max_len )); then
        printf '%s...' "${str:0:$((max_len - 3))}"
    else
        printf '%s' "$str"
    fi
}

wrap_text() {
    local indent="$1"
    local text="$2"
    local max_w="${3:-$(ui_rule_width)}"
    local color="${4:-}"
    [[ -n "$text" ]] || return 0

    local avail=$(( max_w - ${#indent} ))
    (( avail < 16 )) && avail=16
    local reset=""
    [[ -n "$color" ]] && reset="$NC"

    local wrapped
    wrapped="$(awk -v w="$avail" '
        {
            gsub(/\r/, "", $0);
            n = split($0, words, /[[:space:]]+/);
            line = "";
            for (i = 1; i <= n; i++) {
                word = words[i];
                if (word == "") continue;
                if (line == "") {
                    line = word;
                } else if (length(line) + 1 + length(word) <= w) {
                    line = line " " word;
                } else {
                    print line;
                    line = word;
                }
            }
            if (line != "") print line;
        }
    ' <<<"$text")"

    local l
    while IFS= read -r l; do
        [[ -n "$l" ]] || continue
        printf '%s%b%s%b\n' "$indent" "$color" "$l" "$reset"
    done <<<"$wrapped"
}

pretty_path() {
    local p="$1"
    printf '%s' "${p/#"$HOME"/\~}"
}

ui_header() {
    local title="$1"
    local subtitle="${2:-}"
    local w
    w="$(ui_rule_width)"
    local prefix="-- ${title} "
    if (( ${#prefix} + 2 > w )); then
        prefix="-- $(truncate_to_width "$title" "$(( w - 6 ))") "
    fi
    local tail=$(( w - ${#prefix} ))
    (( tail < 2 )) && tail=2
    printf '\n%b%s%s%b\n' "${CYAN}${BOLD}" "$prefix" "$(repeat_dash "$tail")" "$NC"
    if [[ -n "$subtitle" ]]; then
        wrap_text " " "$subtitle" "$w" "$DIM"
    fi
}

ui_footer() {
    local w
    w="$(ui_rule_width)"
    printf '%b%s%b\n' "$CYAN" "$(repeat_dash "$w")" "$NC"
}

ui_menu_item() {
    local key="$1"
    local label="$2"
    local desc="${3:-}"
    local w
    w="$(ui_rule_width)"
    local head
    head="$(printf '  %b%s)%b %s' "$BOLD" "$key" "$NC" "$label")"
    printf '%s\n' "$head"
    if [[ -n "$desc" ]]; then
        wrap_text "     " "$desc" "$w" "$DIM"
    fi
}

ui_kv() {
    local label="$1"
    local val="$2"
    local w
    w="$(ui_rule_width)"
    local lw=$(( ${#label} + 3 ))
    if (( lw + ${#val} <= w )); then
        printf '  %b%s:%b %s\n' "$BOLD" "$label" "$NC" "$val"
    else
        printf '  %b%s:%b\n' "$BOLD" "$label" "$NC"
        wrap_text "    " "$val" "$w"
    fi
}

ui_pause() {
    local msg="${1:-Press Enter to continue...}"
    if [[ -t 0 ]]; then
        printf '\n'
        read -r -p "$msg" _ || true
    fi
}

# ------------------------------------------------------------------------------
# Isolation Paths & Built-in Defaults
# ------------------------------------------------------------------------------
LLAMA_WORKDIR="${LLAMA_WORKDIR:-$HOME/llama-local}"
HF_ENDPOINT="${HF_ENDPOINT:-https://huggingface.co}"
HF_ENDPOINT="${HF_ENDPOINT%/}"

set_workdir_paths() {
    local dir="$1"
    dir="${dir/#\~/$HOME}"
    dir="${dir%/}"
    [[ -n "$dir" ]] || dir="$HOME/llama-local"
    LLAMA_WORKDIR="$dir"

    MODELS_DIR="$LLAMA_WORKDIR/models"
    CACHE_DIR="$LLAMA_WORKDIR/cache"
    MMPROJ_DIR="$LLAMA_WORKDIR/mmproj"
    LIB_DIR="$LLAMA_WORKDIR/lib"
    LOGS_DIR="$LLAMA_WORKDIR/logs"
    RUN_DIR="$LLAMA_WORKDIR/run"
    CONFIG_DIR="$LLAMA_WORKDIR/config"
    BIN_DIR="$LLAMA_WORKDIR/bin"

    LOG_FILE="$LOGS_DIR/llama-server.log"
    PID_FILE="$RUN_DIR/router.pid"
    ROUTER_ENV_FILE="$RUN_DIR/router.env"
    MODELS_INI_FILE="$CONFIG_DIR/models.ini"
    MODELS_INI_EXAMPLE="$CONFIG_DIR/models.ini.example"
    PROFILES_DIR="$CONFIG_DIR/profiles"
    PI_SNIPPET_FILE="$CONFIG_DIR/pi-models-snippet.json"
    PI_SYNC_TARGETS_FILE="$CONFIG_DIR/pi-sync-targets"
    HF_TOKEN_FILE="$CONFIG_DIR/hf_token"
    WEBUI_CONFIG_FILE="$CONFIG_DIR/webui.json"
    INSTALLED_SCRIPT="$BIN_DIR/llama-termux.sh"
}

set_workdir_paths "$LLAMA_WORKDIR"

DEFAULT_HOST="127.0.0.1"
DEFAULT_PORT="8080"
DEFAULT_CTX="16384"
DEFAULT_THREADS="4"
DEFAULT_MODELS_MAX="1"
DEFAULT_BACKEND="auto"
DEFAULT_GPU_LAYERS=""
DEFAULT_VK_DISABLE_COOPMAT="0"
DEFAULT_VK_DISABLE_INT_DOT="0"
DEFAULT_VK_DISABLE_F16="0"
DEFAULT_NO_AUTOLOAD="0"
DEFAULT_FOREGROUND="0"
DEFAULT_NO_METRICS="0"
DEFAULT_NO_UI="0"
DEFAULT_PI_TARGET="auto"
DEFAULT_PROFILE=""
DEFAULT_PARALLEL=""
DEFAULT_FLASH_ATTN=""
DEFAULT_BATCH_SIZE=""
DEFAULT_UBATCH_SIZE=""
DEFAULT_CACHE_TYPE_K=""
DEFAULT_CACHE_TYPE_V=""
DEFAULT_REASONING_BUDGET=""
DEFAULT_REASONING_FORMAT=""
DEFAULT_REASONING_PRESERVE=""
DEFAULT_TEMP=""
DEFAULT_TOP_P=""
DEFAULT_MIN_P=""
DEFAULT_TOP_K=""
DEFAULT_REPEAT_PENALTY=""
DEFAULT_SLEEP_IDLE=""
DEFAULT_API_KEY=""
DEFAULT_EXTRA_ARGS=""
DEFAULT_HF_REPO="unsloth/gemma-4-E2B-it-GGUF"
DEFAULT_HF_QUANT="Q4_0"

# Capture environment overrides before parsing CLI flags
ENV_HOST="${LLAMA_HOST:-}"
ENV_PORT="${LLAMA_PORT:-}"
ENV_CTX="${LLAMA_CTX:-}"
ENV_THREADS="${LLAMA_THREADS:-}"
ENV_MODELS_MAX="${LLAMA_MODELS_MAX:-}"
ENV_BACKEND="${LLAMA_BACKEND:-}"
ENV_GPU_LAYERS="${LLAMA_GPU_LAYERS:-}"
ENV_VK_DISABLE_COOPMAT="${LLAMA_VK_DISABLE_COOPMAT:-}"
ENV_VK_DISABLE_INT_DOT="${LLAMA_VK_DISABLE_INT_DOT:-}"
ENV_VK_DISABLE_F16="${LLAMA_VK_DISABLE_F16:-}"
ENV_NO_AUTOLOAD="${LLAMA_NO_AUTOLOAD:-}"
ENV_FOREGROUND="${LLAMA_FOREGROUND:-}"
ENV_NO_METRICS="${LLAMA_NO_METRICS:-}"
ENV_NO_UI="${LLAMA_NO_UI:-}"
ENV_PI_TARGET="${LLAMA_PI_TARGET:-}"
ENV_PROFILE="${LLAMA_PROFILE:-}"
ENV_PARALLEL="${LLAMA_PARALLEL:-}"
ENV_FLASH_ATTN="${LLAMA_FLASH_ATTN:-}"
ENV_BATCH_SIZE="${LLAMA_BATCH_SIZE:-}"
ENV_UBATCH_SIZE="${LLAMA_UBATCH_SIZE:-}"
ENV_CACHE_TYPE_K="${LLAMA_CACHE_TYPE_K:-}"
ENV_CACHE_TYPE_V="${LLAMA_CACHE_TYPE_V:-}"
ENV_REASONING_BUDGET="${LLAMA_REASONING_BUDGET:-}"
ENV_REASONING_FORMAT="${LLAMA_REASONING_FORMAT:-}"
ENV_REASONING_PRESERVE="${LLAMA_REASONING_PRESERVE:-}"
ENV_TEMP="${LLAMA_TEMP:-}"
ENV_TOP_P="${LLAMA_TOP_P:-}"
ENV_MIN_P="${LLAMA_MIN_P:-}"
ENV_TOP_K="${LLAMA_TOP_K:-}"
ENV_REPEAT_PENALTY="${LLAMA_REPEAT_PENALTY:-}"
ENV_SLEEP_IDLE="${LLAMA_SLEEP_IDLE_SECONDS:-}"
ENV_API_KEY="${LLAMA_API_KEY:-}"
ENV_EXTRA_ARGS="${LLAMA_EXTRA_ARGS:-}"
ENV_HF_TOKEN="${HF_TOKEN:-}"

# CLI flag overrides (populated during arg parsing)
CLI_HOST=""
CLI_PORT=""
CLI_CTX=""
CLI_THREADS=""
CLI_MODELS_MAX=""
CLI_BACKEND=""
CLI_GPU_LAYERS=""
CLI_VK_DISABLE_COOPMAT=""
CLI_VK_DISABLE_INT_DOT=""
CLI_VK_DISABLE_F16=""
CLI_NO_AUTOLOAD=""
CLI_FOREGROUND=""
CLI_NO_METRICS=""
CLI_NO_UI=""
CLI_HF_TOKEN_FILE=""
CLI_PI_TARGET=""
CLI_PROFILE=""
CLI_PARALLEL=""
CLI_FLASH_ATTN=""
CLI_BATCH_SIZE=""
CLI_UBATCH_SIZE=""
CLI_CACHE_TYPE_K=""
CLI_CACHE_TYPE_V=""
CLI_REASONING_BUDGET=""
CLI_REASONING_FORMAT=""
CLI_REASONING_PRESERVE=""
CLI_TEMP=""
CLI_TOP_P=""
CLI_MIN_P=""
CLI_TOP_K=""
CLI_REPEAT_PENALTY=""
CLI_SLEEP_IDLE=""
CLI_API_KEY=""
CLI_EXTRA_ARGS=""

# Subcommand-specific arguments
COMMAND=""
SUB_REPO=""
SUB_FILE=""
SUB_QUANT=""
SUB_NAME=""
SUB_MMPROJ_MODE=""
SUB_MMPROJ_FILE=""
SUB_UNLOAD_ALL="0"
SUB_RELEASE_WAKELOCK="0"
SUB_SYNC_PI="0"
SUB_WATCH="0"
SUB_INTERVAL="2"
SUB_FROM_PROFILE=""
SUB_TARGET_MODEL=""
SUB_GLOBAL_PROFILE="0"
SUB_BENCH_MODE=""
SUB_BENCH_REPS="2"
SUB_BENCH_PROMPT="256"
SUB_BENCH_GEN="64"
SUB_YES="0"
SUB_FOLLOW="0"
SUB_LOG_LINES="80"
POSITIONAL_ARGS=()

# Effective runtime configuration
HOST="$DEFAULT_HOST"
PORT="$DEFAULT_PORT"
CTX="$DEFAULT_CTX"
THREADS="$DEFAULT_THREADS"
MODELS_MAX="$DEFAULT_MODELS_MAX"
REQUESTED_BACKEND="$DEFAULT_BACKEND"
ACTIVE_BACKEND="cpu"
ACTIVE_DEVICE="none"
GPU_LAYERS="$DEFAULT_GPU_LAYERS"
VK_DISABLE_COOPMAT="$DEFAULT_VK_DISABLE_COOPMAT"
VK_DISABLE_INT_DOT="$DEFAULT_VK_DISABLE_INT_DOT"
VK_DISABLE_F16="$DEFAULT_VK_DISABLE_F16"
NO_AUTOLOAD="$DEFAULT_NO_AUTOLOAD"
FOREGROUND="$DEFAULT_FOREGROUND"
NO_METRICS="$DEFAULT_NO_METRICS"
NO_UI="$DEFAULT_NO_UI"
PI_TARGET="$DEFAULT_PI_TARGET"
PROFILE="$DEFAULT_PROFILE"
PARALLEL="$DEFAULT_PARALLEL"
FLASH_ATTN="$DEFAULT_FLASH_ATTN"
BATCH_SIZE="$DEFAULT_BATCH_SIZE"
UBATCH_SIZE="$DEFAULT_UBATCH_SIZE"
CACHE_TYPE_K="$DEFAULT_CACHE_TYPE_K"
CACHE_TYPE_V="$DEFAULT_CACHE_TYPE_V"
REASONING_BUDGET="$DEFAULT_REASONING_BUDGET"
REASONING_FORMAT="$DEFAULT_REASONING_FORMAT"
REASONING_PRESERVE="$DEFAULT_REASONING_PRESERVE"
TEMP="$DEFAULT_TEMP"
TOP_P="$DEFAULT_TOP_P"
MIN_P="$DEFAULT_MIN_P"
TOP_K="$DEFAULT_TOP_K"
REPEAT_PENALTY="$DEFAULT_REPEAT_PENALTY"
SLEEP_IDLE="$DEFAULT_SLEEP_IDLE"
API_KEY="$DEFAULT_API_KEY"
EXTRA_ARGS="$DEFAULT_EXTRA_ARGS"

# Active router.env values
ENVFILE_HOST=""
ENVFILE_PORT=""
ENVFILE_CTX=""
ENVFILE_THREADS=""
ENVFILE_MODELS_MAX=""
ENVFILE_BACKEND=""
ENVFILE_REQUESTED_BACKEND=""
ENVFILE_DEVICE=""
ENVFILE_GPU_LAYERS=""
ENVFILE_VK_DISABLE_COOPMAT=""
ENVFILE_VK_DISABLE_INT_DOT=""
ENVFILE_VK_DISABLE_F16=""
ENVFILE_NO_AUTOLOAD=""
ENVFILE_NO_METRICS=""
ENVFILE_NO_UI=""
ENVFILE_PRESET_ACTIVE=""
ENVFILE_PARALLEL=""
ENVFILE_FLASH_ATTN=""
ENVFILE_BATCH_SIZE=""
ENVFILE_UBATCH_SIZE=""
ENVFILE_CACHE_TYPE_K=""
ENVFILE_CACHE_TYPE_V=""
ENVFILE_REASONING_BUDGET=""
ENVFILE_REASONING_FORMAT=""
ENVFILE_REASONING_PRESERVE=""
ENVFILE_TEMP=""
ENVFILE_TOP_P=""
ENVFILE_MIN_P=""
ENVFILE_TOP_K=""
ENVFILE_REPEAT_PENALTY=""
ENVFILE_SLEEP_IDLE=""
ENVFILE_API_KEY=""
ENVFILE_EXTRA_ARGS=""

# Internal state
PKG_UPDATED="0"
TAIL_PID=""
LLAMA_CHILD_PID=""
SELECTED_HF_PATH=""
LAST_HF_TREE_JSON=""
SETUP_WIZARD_RAN="0"
DETECTED_VULKAN_DEV=""
DETECTED_OPENCL_DEV=""

# ------------------------------------------------------------------------------
# Help & Usage
# ------------------------------------------------------------------------------
usage() {
    cat <<EOF
${BOLD}${SCRIPT_NAME}${NC} — Isolated llama.cpp Router-Mode Server & Model Manager for Termux

${BOLD}USAGE:${NC}
  ./${SCRIPT_NAME} [command] [options]
  (Run with no arguments in an interactive terminal to launch the setup wizard.)

${BOLD}COMMANDS:${NC}
  wizard
      Launch the interactive guided wizard menu.
  up [--repo <hf-repo> [--file <exact.gguf> | --quant <Q4_0>]] [options]
      Interactive wizard (or non-interactive with -y): runs setup, ensures a model
      exists (defaults to ${DEFAULT_HF_REPO} ${DEFAULT_HF_QUANT} only if models/ is empty),
      starts llama-server in router mode, syncs pi-models-snippet.json, and prints status.
  setup [--backend auto|vulkan|opencl|cpu]
      Guided setup (or non-interactive with -y): installs Termux dependencies
      (llama-cpp, curl, jq, Vulkan + OpenCL packages in auto mode) and initializes \$LLAMA_WORKDIR.
  pull | download [--repo <hf-repo>] [--file <exact.gguf> | --quant <Q4_0>] [--name <target.gguf>] [--mmproj | --no-mmproj] [--mmproj-file <file>]
      Download a GGUF model via curl+jq into \$LLAMA_WORKDIR/models/. Detects vision projectors
      (mmproj-*.gguf), prompts interactively (or auto-downloads with --mmproj), and links in models.ini.
  models | list
      List discovered models with live status (loaded/loading/unloaded) and disk size.
  load | use | switch [<model-id>] [--profile <name>] [--mmproj | --no-mmproj]
      Load or switch to a model via POST /models/load (interactive menu if omitted).
      If a vision projector exists on disk, prompts to load with or without vision.
  unload [<model-id> | --all]
      Unload one model or all loaded models via POST /models/unload to free RAM.
  remove | rm [<model-id>] [-y|--yes]
      Interactive picker if omitted. Unloads if active, deletes the GGUF file
      (plus matching .part and stale models.ini section), reloads router & Pi config.
  rescan
      Trigger GET /models?reload=1 and regenerate pi-models-snippet.json.
  start | stop [--release-wake-lock] | restart | status | logs [-f] [-n <lines>] | url
      Manage the router process. 'stop' preserves Termux wake-lock for other tabs
      unless '--release-wake-lock' is passed. 'url' prints http://<host>:<port>/v1.
  chat | ui | open [-y|--yes]
      Open llama-server's built-in Llama Chat UI in your phone browser
      (prompts to start router if stopped, or auto-starts with -y).
  stats | monitor | top [--watch|-w] [--interval <sec>]
      Show realtime CPU, RAM, active model, context/KV cache, and input/output token stats.
  test-tools [<model-id>]
      Verify OpenAI tool-calling support via POST /v1/chat/completions.
  bench | benchmark [--model <id>] [--mode quick|deep] [--reps <n>] [--n-prompt <n>] [--n-gen <n>]
      Run llama-bench across available backends (Quick) or sweep -ngl,
      int-dot/f16/coopmat, flash-attn, and KV types (Deep), smoke-test winners
      with real chat/tool calling, save report in logs/, and save/apply to a profile.
  devices | --list-devices
      List detected Vulkan/OpenCL GPU devices via llama-server --list-devices.
  presets-init [-y|--yes]
      Generate \$LLAMA_WORKDIR/config/models.ini from local GGUF files (without version = 1).
  profile | profiles [list|show|create|apply|delete] ...
      Compose, clone, inspect, and apply reusable inference/sampling/reasoning profiles
      (built-in: mobile-balanced [default], mobile-coding, fast-chat, deep-thinking).
  vision [status|enable|disable] [<model-id>] [--repo <hf-repo>] [--mmproj-file <file>] [-y|--yes]
      Inspect, enable (download & link mmproj projector in \$LLAMA_WORKDIR/mmproj/), or
      disable vision/image-upload support for downloaded models.
  sync-pi [--pi-target auto|termux|proot|all] [-y|--yes]
      Auto-detect Pi installation (Native Termux and/or PRoot Ubuntu) and merge
      pi-models-snippet.json into models.json. Synced targets auto-update on future pulls.
  install-cli [-y|--yes] | uninstall-cli [-y|--yes]
      Install or remove the global '${GLOBAL_CLI_NAME}' command (\$PREFIX/bin/${GLOBAL_CLI_NAME}
      -> \$LLAMA_WORKDIR/bin/llama-termux.sh). Automatically offered during setup.
  help | --help | -h
      Show this help message.

${BOLD}GLOBAL OPTIONS (env overrides in parentheses):${NC}
  --host <addr>          Bind address (LLAMA_HOST, default: ${DEFAULT_HOST})
  --port <port>          Listen port (LLAMA_PORT, default: ${DEFAULT_PORT})
  --ctx <tokens>         Context window size (LLAMA_CTX, default: ${DEFAULT_CTX})
  --threads <n>          CPU thread count (LLAMA_THREADS, default: ${DEFAULT_THREADS})
  --models-max <n>       Max concurrently loaded models (LLAMA_MODELS_MAX, default: ${DEFAULT_MODELS_MAX})
  --backend <mode>       auto | vulkan | opencl | cpu (LLAMA_BACKEND, default: ${DEFAULT_BACKEND})
  --gpu-layers, -ngl <n> Offloaded layers: auto, all, 0, or <N> (LLAMA_GPU_LAYERS)
  --vk-disable-coopmat   Disable Vulkan coopmat (LLAMA_VK_DISABLE_COOPMAT=1)
  --no-vk-disable-coopmat Enable Vulkan coopmat (LLAMA_VK_DISABLE_COOPMAT=0)
  --vk-disable-int-dot   Disable Vulkan int dot (LLAMA_VK_DISABLE_INT_DOT=1)
  --no-vk-disable-int-dot Enable Vulkan int dot (LLAMA_VK_DISABLE_INT_DOT=0)
  --vk-disable-f16       Disable Vulkan fp16 math (LLAMA_VK_DISABLE_F16=1)
  --no-vk-disable-f16    Enable Vulkan fp16 math (LLAMA_VK_DISABLE_F16=0)
  --no-autoload          Pass --no-models-autoload (LLAMA_NO_AUTOLOAD=1)
  --no-metrics           Disable llama-server --metrics endpoint (LLAMA_NO_METRICS=1)
  --no-ui, --no-webui    Disable built-in Llama Chat UI (LLAMA_NO_UI=1)
  --ui, --webui          Enable built-in Llama Chat UI (LLAMA_NO_UI=0)
  --foreground           Run router attached to terminal with clean shutdown traps
  --watch, -w            Live refresh for 'stats' (use --interval <sec>, default: 2)
  --pi-target <target>   auto | termux | proot | all (LLAMA_PI_TARGET, default: ${DEFAULT_PI_TARGET})
  --sync-pi              Sync updated models to Pi models.json after up/pull/rescan/remove
  --hf-token-file <path> Read Hugging Face token from file (default: \$LLAMA_WORKDIR/config/hf_token)
  --mmproj               Auto-download & link vision projector on pull, or force vision on load
  --no-mmproj            Skip vision projector on pull, or load text-only (no vision) on load
  --mmproj-file <file>   Specific mmproj-*.gguf file to download during pull/vision enable
  -y, --yes              Skip interactive wizard/confirmation prompts

${BOLD}ADVANCED SERVER & PROFILE OPTIONS (env overrides in parentheses):${NC}
  --profile <name>           Apply built-in or saved profile to [*] / load target (LLAMA_PROFILE)
  --parallel, -np <n>        Server slots / parallel decoding, -1=auto (LLAMA_PARALLEL)
  --flash-attn, -fa <mode>   auto | on | off (LLAMA_FLASH_ATTN)
  --batch-size, -b <n>       Logical prompt batch size (LLAMA_BATCH_SIZE)
  --ubatch-size, -ub <n>     Physical micro-batch size (LLAMA_UBATCH_SIZE)
  --cache-type-k <type>      KV K type on CPU: f32|f16|bf16|q8_0|q4_0... (LLAMA_CACHE_TYPE_K)
  --cache-type-v <type>      KV V type on CPU: f32|f16|bf16|q8_0|q4_0... (LLAMA_CACHE_TYPE_V)
  --reasoning-budget <n>     -1=unlimited, 0=disable thinking, N>0=cap (LLAMA_REASONING_BUDGET)
  --reasoning-format <fmt>   auto | none | deepseek | deepseek-legacy (LLAMA_REASONING_FORMAT)
  --reasoning-preserve       Keep thinking trace across history (LLAMA_REASONING_PRESERVE=1)
  --no-reasoning-preserve    Strip prior turns' thinking trace (LLAMA_REASONING_PRESERVE=0)
  --temp <float>             Sampling temperature (LLAMA_TEMP)
  --top-p <float>            Nucleus top-p (LLAMA_TOP_P)
  --min-p <float>            Min-p sampling floor (LLAMA_MIN_P)
  --top-k <n>                Top-k vocabulary limit (LLAMA_TOP_K)
  --repeat-penalty <float>   Repetition penalty (LLAMA_REPEAT_PENALTY)
  --sleep-idle-seconds <n>   Unload/sleep after idle seconds, -1=off (LLAMA_SLEEP_IDLE_SECONDS)
  --api-key <key>            Require Bearer API key on endpoints (LLAMA_API_KEY)
  --extra-args "<flags>"     Extra raw flags passed through to llama-server (LLAMA_EXTRA_ARGS)
  LLAMA_VK_DISABLE_INT_DOT=1 Disable Vulkan integer dot product (env override)

${BOLD}ISOLATION & ENVIRONMENT:${NC}
  LLAMA_WORKDIR          Root directory for all models, cache, libs, logs, run, config
                         (default: \$HOME/llama-local)
  HF_TOKEN               Optional Hugging Face read-only token for gated/restricted models
  HF_ENDPOINT            Optional Hugging Face base URL (default: https://huggingface.co)
EOF
}

# ------------------------------------------------------------------------------
# Validation & Helpers
# ------------------------------------------------------------------------------
normalize_bool() {
    local val="${1:-0}"
    case "${val,,}" in
        1|true|yes|y|on) echo "1" ;;
        0|false|no|n|off|"") echo "0" ;;
        *)
            log_error "Invalid boolean value: '$val'"
            exit 1
            ;;
    esac
}

is_positive_int() {
    [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

is_nonneg_int() {
    [[ "$1" =~ ^[0-9]+$ ]]
}

is_nonneg_float() {
    [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

is_int_ge_neg1() {
    [[ "$1" =~ ^(-1|[0-9]+)$ ]]
}

validate_kv_cache_type() {
    case "$1" in
        f32|f16|bf16|f8_e4m3|q8_0|q4_0|q4_1|iq4_nl|q5_0|q5_1) return 0 ;;
        *) return 1 ;;
    esac
}

validate_reasoning_format() {
    case "$1" in
        auto|none|deepseek|deepseek-legacy) return 0 ;;
        *) return 1 ;;
    esac
}

validate_flash_attn() {
    case "$1" in
        auto|on|off) return 0 ;;
        *) return 1 ;;
    esac
}

validate_gpu_layers() {
    case "$1" in
        ""|auto|all) return 0 ;;
        *) [[ "$1" =~ ^[0-9]+$ ]] ;;
    esac
}

validate_backend_value() {
    case "$1" in
        auto|vulkan|opencl|cpu) return 0 ;;
        *) return 1 ;;
    esac
}

validate_profile_name() {
    [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]
}

validate_runtime_options() {
    if ! is_positive_int "$PORT" || (( PORT > 65535 )); then
        log_error "Invalid --port '$PORT' (must be 1..65535)."
        exit 1
    fi
    if ! is_positive_int "$CTX"; then
        log_error "Invalid --ctx '$CTX' (must be a positive integer)."
        exit 1
    fi
    if ! is_positive_int "$THREADS"; then
        log_error "Invalid --threads '$THREADS' (must be a positive integer)."
        exit 1
    fi
    if ! is_positive_int "$MODELS_MAX"; then
        log_error "Invalid --models-max '$MODELS_MAX' (must be a positive integer)."
        exit 1
    fi
    if ! validate_backend_value "$REQUESTED_BACKEND"; then
        log_error "Invalid --backend '$REQUESTED_BACKEND' (expected: auto, vulkan, opencl, or cpu)."
        exit 1
    fi
    if ! validate_gpu_layers "$GPU_LAYERS"; then
        log_error "Invalid --gpu-layers '$GPU_LAYERS' (expected: auto, all, or non-negative integer)."
        exit 1
    fi
    if [[ -n "$SUB_BENCH_MODE" ]]; then
        case "$SUB_BENCH_MODE" in
            quick|deep) ;;
            *)
                log_error "Invalid --mode '$SUB_BENCH_MODE' (expected: quick or deep)."
                exit 1
                ;;
        esac
    fi
    if ! is_positive_int "$SUB_BENCH_REPS"; then
        log_error "Invalid --reps '$SUB_BENCH_REPS' (must be a positive integer)."
        exit 1
    fi
    if ! is_positive_int "$SUB_BENCH_PROMPT"; then
        log_error "Invalid --n-prompt '$SUB_BENCH_PROMPT' (must be a positive integer)."
        exit 1
    fi
    if ! is_positive_int "$SUB_BENCH_GEN"; then
        log_error "Invalid --n-gen '$SUB_BENCH_GEN' (must be a positive integer)."
        exit 1
    fi
    if [[ -z "$HOST" ]]; then
        log_error "Invalid --host (cannot be empty)."
        exit 1
    fi
    case "$PI_TARGET" in
        auto|termux|proot|all) ;;
        *)
            log_error "Invalid --pi-target '$PI_TARGET' (expected: auto, termux, proot, or all)."
            exit 1
            ;;
    esac
    if ! is_positive_int "$SUB_INTERVAL"; then
        log_error "Invalid --interval '$SUB_INTERVAL' (must be a positive integer in seconds)."
        exit 1
    fi
    if [[ -n "$PARALLEL" ]] && { [[ "$PARALLEL" != "-1" ]] && ! is_positive_int "$PARALLEL"; }; then
        log_error "Invalid --parallel '$PARALLEL' (expected: -1 or positive integer)."
        exit 1
    fi
    if [[ -n "$FLASH_ATTN" ]] && ! validate_flash_attn "$FLASH_ATTN"; then
        log_error "Invalid --flash-attn '$FLASH_ATTN' (expected: auto, on, or off)."
        exit 1
    fi
    if [[ -n "$BATCH_SIZE" ]] && ! is_positive_int "$BATCH_SIZE"; then
        log_error "Invalid --batch-size '$BATCH_SIZE' (must be a positive integer)."
        exit 1
    fi
    if [[ -n "$UBATCH_SIZE" ]] && ! is_positive_int "$UBATCH_SIZE"; then
        log_error "Invalid --ubatch-size '$UBATCH_SIZE' (must be a positive integer)."
        exit 1
    fi
    if [[ -n "$CACHE_TYPE_K" ]] && ! validate_kv_cache_type "$CACHE_TYPE_K"; then
        log_error "Invalid --cache-type-k '$CACHE_TYPE_K' (e.g. f16, q8_0, q4_0)."
        exit 1
    fi
    if [[ -n "$CACHE_TYPE_V" ]] && ! validate_kv_cache_type "$CACHE_TYPE_V"; then
        log_error "Invalid --cache-type-v '$CACHE_TYPE_V' (e.g. f16, q8_0, q4_0)."
        exit 1
    fi
    if [[ -n "$REASONING_BUDGET" ]] && ! is_int_ge_neg1 "$REASONING_BUDGET"; then
        log_error "Invalid --reasoning-budget '$REASONING_BUDGET' (expected: -1, 0, or positive integer)."
        exit 1
    fi
    if [[ -n "$REASONING_FORMAT" ]] && ! validate_reasoning_format "$REASONING_FORMAT"; then
        log_error "Invalid --reasoning-format '$REASONING_FORMAT' (expected: auto, none, deepseek, deepseek-legacy)."
        exit 1
    fi
    if [[ -n "$TEMP" ]] && ! is_nonneg_float "$TEMP"; then
        log_error "Invalid --temp '$TEMP' (expected non-negative number)."
        exit 1
    fi
    if [[ -n "$TOP_P" ]] && ! is_nonneg_float "$TOP_P"; then
        log_error "Invalid --top-p '$TOP_P' (expected 0.0..1.0)."
        exit 1
    fi
    if [[ -n "$MIN_P" ]] && ! is_nonneg_float "$MIN_P"; then
        log_error "Invalid --min-p '$MIN_P' (expected 0.0..1.0)."
        exit 1
    fi
    if [[ -n "$TOP_K" ]] && ! is_nonneg_int "$TOP_K"; then
        log_error "Invalid --top-k '$TOP_K' (expected non-negative integer)."
        exit 1
    fi
    if [[ -n "$REPEAT_PENALTY" ]] && ! is_nonneg_float "$REPEAT_PENALTY"; then
        log_error "Invalid --repeat-penalty '$REPEAT_PENALTY' (expected non-negative number)."
        exit 1
    fi
    if [[ -n "$SLEEP_IDLE" ]] && ! is_int_ge_neg1 "$SLEEP_IDLE"; then
        log_error "Invalid --sleep-idle-seconds '$SLEEP_IDLE' (expected -1 or non-negative seconds)."
        exit 1
    fi
}

confirm_action() {
    local prompt_msg="$1"
    if [[ "$SUB_YES" == "1" ]]; then
        return 0
    fi
    if [[ ! -t 0 ]]; then
        log_error "Confirmation required in non-interactive mode. Re-run with -y / --yes."
        exit 1
    fi
    local reply=""
    read -r -p "$prompt_msg [y/N]: " reply || true
    [[ "$reply" =~ ^[Yy]$ ]]
}

format_bytes() {
    local bytes="${1:-0}"
    if [[ ! "$bytes" =~ ^[0-9]+$ ]]; then
        echo "-"
        return
    fi
    awk -v b="$bytes" 'BEGIN {
        split("B KiB MiB GiB TiB", u, " ");
        i = 1;
        while (b >= 1024 && i < 5) {
            b /= 1024;
            i++;
        }
        if (i == 1) printf "%d %s", b, u[i];
        else printf "%.2f %s", b, u[i];
    }'
}

file_size_bytes() {
    local path="$1"
    if [[ ! -f "$path" ]]; then
        echo ""
        return
    fi
    stat -c '%s' "$path" 2>/dev/null || wc -c < "$path" | tr -d '[:space:]'
}

parse_cli_args() {
    while (( $# > 0 )); do
        case "$1" in
            -h|--help)
                usage
                exit 0
                ;;
            --host)
                [[ $# -ge 2 ]] || { log_error "Missing value for --host"; exit 1; }
                CLI_HOST="$2"; shift 2
                ;;
            --host=*)
                CLI_HOST="${1#*=}"; shift
                ;;
            --port)
                [[ $# -ge 2 ]] || { log_error "Missing value for --port"; exit 1; }
                CLI_PORT="$2"; shift 2
                ;;
            --port=*)
                CLI_PORT="${1#*=}"; shift
                ;;
            --ctx)
                [[ $# -ge 2 ]] || { log_error "Missing value for --ctx"; exit 1; }
                CLI_CTX="$2"; shift 2
                ;;
            --ctx=*)
                CLI_CTX="${1#*=}"; shift
                ;;
            --threads)
                [[ $# -ge 2 ]] || { log_error "Missing value for --threads"; exit 1; }
                CLI_THREADS="$2"; shift 2
                ;;
            --threads=*)
                CLI_THREADS="${1#*=}"; shift
                ;;
            --models-max)
                [[ $# -ge 2 ]] || { log_error "Missing value for --models-max"; exit 1; }
                CLI_MODELS_MAX="$2"; shift 2
                ;;
            --models-max=*)
                CLI_MODELS_MAX="${1#*=}"; shift
                ;;
            --backend)
                [[ $# -ge 2 ]] || { log_error "Missing value for --backend"; exit 1; }
                CLI_BACKEND="$2"; shift 2
                ;;
            --backend=*)
                CLI_BACKEND="${1#*=}"; shift
                ;;
            --gpu-layers|-ngl|--n-gpu-layers)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_GPU_LAYERS="$2"; shift 2
                ;;
            --gpu-layers=*|--n-gpu-layers=*)
                CLI_GPU_LAYERS="${1#*=}"; shift
                ;;
            --vk-disable-coopmat)
                CLI_VK_DISABLE_COOPMAT="1"; shift
                ;;
            --no-vk-disable-coopmat)
                CLI_VK_DISABLE_COOPMAT="0"; shift
                ;;
            --vk-disable-int-dot)
                CLI_VK_DISABLE_INT_DOT="1"; shift
                ;;
            --no-vk-disable-int-dot)
                CLI_VK_DISABLE_INT_DOT="0"; shift
                ;;
            --vk-disable-f16)
                CLI_VK_DISABLE_F16="1"; shift
                ;;
            --no-vk-disable-f16)
                CLI_VK_DISABLE_F16="0"; shift
                ;;
            --list-devices)
                COMMAND="devices"; shift
                ;;
            --mode)
                [[ $# -ge 2 ]] || { log_error "Missing value for --mode"; exit 1; }
                SUB_BENCH_MODE="${2,,}"; shift 2
                ;;
            --mode=*)
                SUB_BENCH_MODE="${1#*=}"; SUB_BENCH_MODE="${SUB_BENCH_MODE,,}"; shift
                ;;
            --reps)
                [[ $# -ge 2 ]] || { log_error "Missing value for --reps"; exit 1; }
                SUB_BENCH_REPS="$2"; shift 2
                ;;
            --reps=*)
                SUB_BENCH_REPS="${1#*=}"; shift
                ;;
            --n-prompt)
                [[ $# -ge 2 ]] || { log_error "Missing value for --n-prompt"; exit 1; }
                SUB_BENCH_PROMPT="$2"; shift 2
                ;;
            --n-prompt=*)
                SUB_BENCH_PROMPT="${1#*=}"; shift
                ;;
            --n-gen)
                [[ $# -ge 2 ]] || { log_error "Missing value for --n-gen"; exit 1; }
                SUB_BENCH_GEN="$2"; shift 2
                ;;
            --n-gen=*)
                SUB_BENCH_GEN="${1#*=}"; shift
                ;;
            --no-autoload)
                CLI_NO_AUTOLOAD="1"; shift
                ;;
            --no-metrics)
                CLI_NO_METRICS="1"; shift
                ;;
            --no-ui|--no-webui)
                CLI_NO_UI="1"; shift
                ;;
            --ui|--webui)
                CLI_NO_UI="0"; shift
                ;;
            --foreground)
                CLI_FOREGROUND="1"; shift
                ;;
            -w|--watch)
                SUB_WATCH="1"; shift
                ;;
            --interval)
                [[ $# -ge 2 ]] || { log_error "Missing value for --interval"; exit 1; }
                SUB_INTERVAL="$2"; shift 2
                ;;
            --interval=*)
                SUB_INTERVAL="${1#*=}"; shift
                ;;
            --hf-token-file)
                [[ $# -ge 2 ]] || { log_error "Missing value for --hf-token-file"; exit 1; }
                CLI_HF_TOKEN_FILE="$2"; shift 2
                ;;
            --hf-token-file=*)
                CLI_HF_TOKEN_FILE="${1#*=}"; shift
                ;;
            --pi-target)
                [[ $# -ge 2 ]] || { log_error "Missing value for --pi-target"; exit 1; }
                CLI_PI_TARGET="$2"; shift 2
                ;;
            --pi-target=*)
                CLI_PI_TARGET="${1#*=}"; shift
                ;;
            --sync-pi)
                SUB_SYNC_PI="1"; shift
                ;;
            --release-wake-lock)
                SUB_RELEASE_WAKELOCK="1"; shift
                ;;
            --profile)
                [[ $# -ge 2 ]] || { log_error "Missing value for --profile"; exit 1; }
                CLI_PROFILE="$2"; shift 2
                ;;
            --profile=*)
                CLI_PROFILE="${1#*=}"; shift
                ;;
            --from)
                [[ $# -ge 2 ]] || { log_error "Missing value for --from"; exit 1; }
                SUB_FROM_PROFILE="$2"; shift 2
                ;;
            --from=*)
                SUB_FROM_PROFILE="${1#*=}"; shift
                ;;
            --model)
                [[ $# -ge 2 ]] || { log_error "Missing value for --model"; exit 1; }
                SUB_TARGET_MODEL="$2"; shift 2
                ;;
            --model=*)
                SUB_TARGET_MODEL="${1#*=}"; shift
                ;;
            --global)
                SUB_GLOBAL_PROFILE="1"; shift
                ;;
            --parallel|-np)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_PARALLEL="$2"; shift 2
                ;;
            --parallel=*)
                CLI_PARALLEL="${1#*=}"; shift
                ;;
            --flash-attn|-fa)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_FLASH_ATTN="$2"; shift 2
                ;;
            --flash-attn=*)
                CLI_FLASH_ATTN="${1#*=}"; shift
                ;;
            --batch-size|-b)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_BATCH_SIZE="$2"; shift 2
                ;;
            --batch-size=*)
                CLI_BATCH_SIZE="${1#*=}"; shift
                ;;
            --ubatch-size|-ub)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_UBATCH_SIZE="$2"; shift 2
                ;;
            --ubatch-size=*)
                CLI_UBATCH_SIZE="${1#*=}"; shift
                ;;
            --cache-type-k|-ctk)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_CACHE_TYPE_K="$2"; shift 2
                ;;
            --cache-type-k=*)
                CLI_CACHE_TYPE_K="${1#*=}"; shift
                ;;
            --cache-type-v|-ctv)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_CACHE_TYPE_V="$2"; shift 2
                ;;
            --cache-type-v=*)
                CLI_CACHE_TYPE_V="${1#*=}"; shift
                ;;
            --reasoning-budget)
                [[ $# -ge 2 ]] || { log_error "Missing value for --reasoning-budget"; exit 1; }
                CLI_REASONING_BUDGET="$2"; shift 2
                ;;
            --reasoning-budget=*)
                CLI_REASONING_BUDGET="${1#*=}"; shift
                ;;
            --reasoning-format)
                [[ $# -ge 2 ]] || { log_error "Missing value for --reasoning-format"; exit 1; }
                CLI_REASONING_FORMAT="$2"; shift 2
                ;;
            --reasoning-format=*)
                CLI_REASONING_FORMAT="${1#*=}"; shift
                ;;
            --reasoning-preserve)
                CLI_REASONING_PRESERVE="1"; shift
                ;;
            --no-reasoning-preserve)
                CLI_REASONING_PRESERVE="0"; shift
                ;;
            --temp|--temperature)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                CLI_TEMP="$2"; shift 2
                ;;
            --temp=*|--temperature=*)
                CLI_TEMP="${1#*=}"; shift
                ;;
            --top-p)
                [[ $# -ge 2 ]] || { log_error "Missing value for --top-p"; exit 1; }
                CLI_TOP_P="$2"; shift 2
                ;;
            --top-p=*)
                CLI_TOP_P="${1#*=}"; shift
                ;;
            --min-p)
                [[ $# -ge 2 ]] || { log_error "Missing value for --min-p"; exit 1; }
                CLI_MIN_P="$2"; shift 2
                ;;
            --min-p=*)
                CLI_MIN_P="${1#*=}"; shift
                ;;
            --top-k)
                [[ $# -ge 2 ]] || { log_error "Missing value for --top-k"; exit 1; }
                CLI_TOP_K="$2"; shift 2
                ;;
            --top-k=*)
                CLI_TOP_K="${1#*=}"; shift
                ;;
            --repeat-penalty)
                [[ $# -ge 2 ]] || { log_error "Missing value for --repeat-penalty"; exit 1; }
                CLI_REPEAT_PENALTY="$2"; shift 2
                ;;
            --repeat-penalty=*)
                CLI_REPEAT_PENALTY="${1#*=}"; shift
                ;;
            --sleep-idle-seconds)
                [[ $# -ge 2 ]] || { log_error "Missing value for --sleep-idle-seconds"; exit 1; }
                CLI_SLEEP_IDLE="$2"; shift 2
                ;;
            --sleep-idle-seconds=*)
                CLI_SLEEP_IDLE="${1#*=}"; shift
                ;;
            --api-key)
                [[ $# -ge 2 ]] || { log_error "Missing value for --api-key"; exit 1; }
                CLI_API_KEY="$2"; shift 2
                ;;
            --api-key=*)
                CLI_API_KEY="${1#*=}"; shift
                ;;
            --extra-args)
                [[ $# -ge 2 ]] || { log_error "Missing value for --extra-args"; exit 1; }
                CLI_EXTRA_ARGS="$2"; shift 2
                ;;
            --extra-args=*)
                CLI_EXTRA_ARGS="${1#*=}"; shift
                ;;
            --repo)
                [[ $# -ge 2 ]] || { log_error "Missing value for --repo"; exit 1; }
                SUB_REPO="$2"; shift 2
                ;;
            --repo=*)
                SUB_REPO="${1#*=}"; shift
                ;;
            --file)
                [[ $# -ge 2 ]] || { log_error "Missing value for --file"; exit 1; }
                SUB_FILE="$2"; shift 2
                ;;
            --file=*)
                SUB_FILE="${1#*=}"; shift
                ;;
            --quant)
                [[ $# -ge 2 ]] || { log_error "Missing value for --quant"; exit 1; }
                SUB_QUANT="$2"; shift 2
                ;;
            --quant=*)
                SUB_QUANT="${1#*=}"; shift
                ;;
            --name)
                [[ $# -ge 2 ]] || { log_error "Missing value for --name"; exit 1; }
                SUB_NAME="$2"; shift 2
                ;;
            --name=*)
                SUB_NAME="${1#*=}"; shift
                ;;
            --mmproj)
                SUB_MMPROJ_MODE="yes"; shift
                ;;
            --no-mmproj)
                SUB_MMPROJ_MODE="no"; shift
                ;;
            --mmproj-file)
                [[ $# -ge 2 ]] || { log_error "Missing value for --mmproj-file"; exit 1; }
                SUB_MMPROJ_FILE="$2"; SUB_MMPROJ_MODE="yes"; shift 2
                ;;
            --mmproj-file=*)
                SUB_MMPROJ_FILE="${1#*=}"; SUB_MMPROJ_MODE="yes"; shift
                ;;
            --all)
                SUB_UNLOAD_ALL="1"; shift
                ;;
            -y|--yes)
                SUB_YES="1"; shift
                ;;
            -f|--follow)
                SUB_FOLLOW="1"; shift
                ;;
            -n|--lines)
                [[ $# -ge 2 ]] || { log_error "Missing value for $1"; exit 1; }
                SUB_LOG_LINES="$2"; shift 2
                ;;
            --)
                shift
                while (( $# > 0 )); do
                    POSITIONAL_ARGS+=("$1")
                    shift
                done
                ;;
            -*)
                log_error "Unknown option: $1"
                echo "Run './${SCRIPT_NAME} --help' for usage." >&2
                exit 1
                ;;
            *)
                if [[ -z "$COMMAND" ]]; then
                    COMMAND="$1"
                else
                    POSITIONAL_ARGS+=("$1")
                fi
                shift
                ;;
        esac
    done

    if [[ -z "$COMMAND" ]]; then
        if [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
            COMMAND="wizard"
        else
            usage
            exit 0
        fi
    fi

    if [[ "$COMMAND" == "help" ]]; then
        usage
        exit 0
    fi
}

# ------------------------------------------------------------------------------
# router.env Persistence & Config Precedence
# ------------------------------------------------------------------------------
read_router_env() {
    ENVFILE_HOST=""
    ENVFILE_PORT=""
    ENVFILE_CTX=""
    ENVFILE_THREADS=""
    ENVFILE_MODELS_MAX=""
    ENVFILE_BACKEND=""
    ENVFILE_REQUESTED_BACKEND=""
    ENVFILE_DEVICE=""
    ENVFILE_GPU_LAYERS=""
    ENVFILE_VK_DISABLE_COOPMAT=""
    ENVFILE_VK_DISABLE_INT_DOT=""
    ENVFILE_VK_DISABLE_F16=""
    ENVFILE_NO_AUTOLOAD=""
    ENVFILE_NO_METRICS=""
    ENVFILE_NO_UI=""
    ENVFILE_PRESET_ACTIVE=""
    ENVFILE_PARALLEL=""
    ENVFILE_FLASH_ATTN=""
    ENVFILE_BATCH_SIZE=""
    ENVFILE_UBATCH_SIZE=""
    ENVFILE_CACHE_TYPE_K=""
    ENVFILE_CACHE_TYPE_V=""
    ENVFILE_REASONING_BUDGET=""
    ENVFILE_REASONING_FORMAT=""
    ENVFILE_REASONING_PRESERVE=""
    ENVFILE_TEMP=""
    ENVFILE_TOP_P=""
    ENVFILE_MIN_P=""
    ENVFILE_TOP_K=""
    ENVFILE_REPEAT_PENALTY=""
    ENVFILE_SLEEP_IDLE=""
    ENVFILE_API_KEY=""
    ENVFILE_EXTRA_ARGS=""

    [[ -f "$ROUTER_ENV_FILE" ]] || return 0

    local key val
    while IFS='=' read -r key val; do
        [[ -z "$key" || "$key" == \#* ]] && continue
        val="${val%\"}"
        val="${val#\"}"
        val="${val%\'}"
        val="${val#\'}"
        case "$key" in
            LLAMA_ACTIVE_HOST)               ENVFILE_HOST="$val" ;;
            LLAMA_ACTIVE_PORT)               ENVFILE_PORT="$val" ;;
            LLAMA_ACTIVE_CTX)                ENVFILE_CTX="$val" ;;
            LLAMA_ACTIVE_THREADS)            ENVFILE_THREADS="$val" ;;
            LLAMA_ACTIVE_MODELS_MAX)         ENVFILE_MODELS_MAX="$val" ;;
            LLAMA_ACTIVE_BACKEND)            ENVFILE_BACKEND="$val" ;;
            LLAMA_ACTIVE_REQUESTED_BACKEND)  ENVFILE_REQUESTED_BACKEND="$val" ;;
            LLAMA_ACTIVE_DEVICE)             ENVFILE_DEVICE="$val" ;;
            LLAMA_ACTIVE_GPU_LAYERS)         ENVFILE_GPU_LAYERS="$val" ;;
            LLAMA_ACTIVE_VK_DISABLE_COOPMAT) ENVFILE_VK_DISABLE_COOPMAT="$val" ;;
            LLAMA_ACTIVE_VK_DISABLE_INT_DOT) ENVFILE_VK_DISABLE_INT_DOT="$val" ;;
            LLAMA_ACTIVE_VK_DISABLE_F16)     ENVFILE_VK_DISABLE_F16="$val" ;;
            LLAMA_ACTIVE_NO_AUTOLOAD)        ENVFILE_NO_AUTOLOAD="$val" ;;
            LLAMA_ACTIVE_NO_METRICS)         ENVFILE_NO_METRICS="$val" ;;
            LLAMA_ACTIVE_NO_UI)              ENVFILE_NO_UI="$val" ;;
            LLAMA_ACTIVE_PRESET_ACTIVE)      ENVFILE_PRESET_ACTIVE="$val" ;;
            LLAMA_ACTIVE_PARALLEL)           ENVFILE_PARALLEL="$val" ;;
            LLAMA_ACTIVE_FLASH_ATTN)         ENVFILE_FLASH_ATTN="$val" ;;
            LLAMA_ACTIVE_BATCH_SIZE)         ENVFILE_BATCH_SIZE="$val" ;;
            LLAMA_ACTIVE_UBATCH_SIZE)        ENVFILE_UBATCH_SIZE="$val" ;;
            LLAMA_ACTIVE_CACHE_TYPE_K)       ENVFILE_CACHE_TYPE_K="$val" ;;
            LLAMA_ACTIVE_CACHE_TYPE_V)       ENVFILE_CACHE_TYPE_V="$val" ;;
            LLAMA_ACTIVE_REASONING_BUDGET)   ENVFILE_REASONING_BUDGET="$val" ;;
            LLAMA_ACTIVE_REASONING_FORMAT)   ENVFILE_REASONING_FORMAT="$val" ;;
            LLAMA_ACTIVE_REASONING_PRESERVE) ENVFILE_REASONING_PRESERVE="$val" ;;
            LLAMA_ACTIVE_TEMP)               ENVFILE_TEMP="$val" ;;
            LLAMA_ACTIVE_TOP_P)              ENVFILE_TOP_P="$val" ;;
            LLAMA_ACTIVE_MIN_P)              ENVFILE_MIN_P="$val" ;;
            LLAMA_ACTIVE_TOP_K)              ENVFILE_TOP_K="$val" ;;
            LLAMA_ACTIVE_REPEAT_PENALTY)     ENVFILE_REPEAT_PENALTY="$val" ;;
            LLAMA_ACTIVE_SLEEP_IDLE)         ENVFILE_SLEEP_IDLE="$val" ;;
            LLAMA_ACTIVE_API_KEY)            ENVFILE_API_KEY="$val" ;;
            LLAMA_ACTIVE_EXTRA_ARGS)         ENVFILE_EXTRA_ARGS="$val" ;;
        esac
    done < "$ROUTER_ENV_FILE"
}

write_router_env() {
    local preset_active="0"
    if [[ -f "$MODELS_INI_FILE" ]] && [[ -s "$MODELS_INI_FILE" ]]; then
        preset_active="1"
    fi
    local tmp_file
    tmp_file="${ROUTER_ENV_FILE}.tmp.$$"
    (
        umask 077
        cat > "$tmp_file" <<EOF
LLAMA_ACTIVE_URL="http://${HOST}:${PORT}/v1"
LLAMA_ACTIVE_HOST="${HOST}"
LLAMA_ACTIVE_PORT="${PORT}"
LLAMA_ACTIVE_BACKEND="${ACTIVE_BACKEND}"
LLAMA_ACTIVE_REQUESTED_BACKEND="${REQUESTED_BACKEND}"
LLAMA_ACTIVE_DEVICE="${ACTIVE_DEVICE}"
LLAMA_ACTIVE_GPU_LAYERS="${GPU_LAYERS}"
LLAMA_ACTIVE_VK_DISABLE_COOPMAT="${VK_DISABLE_COOPMAT}"
LLAMA_ACTIVE_VK_DISABLE_INT_DOT="${VK_DISABLE_INT_DOT}"
LLAMA_ACTIVE_VK_DISABLE_F16="${VK_DISABLE_F16}"
LLAMA_ACTIVE_CTX="${CTX}"
LLAMA_ACTIVE_THREADS="${THREADS}"
LLAMA_ACTIVE_MODELS_MAX="${MODELS_MAX}"
LLAMA_ACTIVE_NO_AUTOLOAD="${NO_AUTOLOAD}"
LLAMA_ACTIVE_NO_METRICS="${NO_METRICS}"
LLAMA_ACTIVE_NO_UI="${NO_UI}"
LLAMA_ACTIVE_PRESET_ACTIVE="${preset_active}"
LLAMA_ACTIVE_PARALLEL="${PARALLEL}"
LLAMA_ACTIVE_FLASH_ATTN="${FLASH_ATTN}"
LLAMA_ACTIVE_BATCH_SIZE="${BATCH_SIZE}"
LLAMA_ACTIVE_UBATCH_SIZE="${UBATCH_SIZE}"
LLAMA_ACTIVE_CACHE_TYPE_K="${CACHE_TYPE_K}"
LLAMA_ACTIVE_CACHE_TYPE_V="${CACHE_TYPE_V}"
LLAMA_ACTIVE_REASONING_BUDGET="${REASONING_BUDGET}"
LLAMA_ACTIVE_REASONING_FORMAT="${REASONING_FORMAT}"
LLAMA_ACTIVE_REASONING_PRESERVE="${REASONING_PRESERVE}"
LLAMA_ACTIVE_TEMP="${TEMP}"
LLAMA_ACTIVE_TOP_P="${TOP_P}"
LLAMA_ACTIVE_MIN_P="${MIN_P}"
LLAMA_ACTIVE_TOP_K="${TOP_K}"
LLAMA_ACTIVE_REPEAT_PENALTY="${REPEAT_PENALTY}"
LLAMA_ACTIVE_SLEEP_IDLE="${SLEEP_IDLE}"
LLAMA_ACTIVE_API_KEY="${API_KEY}"
LLAMA_ACTIVE_EXTRA_ARGS="${EXTRA_ARGS}"
EOF
    )
    chmod 600 "$tmp_file" 2>/dev/null || true
    mv -f "$tmp_file" "$ROUTER_ENV_FILE"
    chmod 600 "$ROUTER_ENV_FILE" 2>/dev/null || true
}

# Resolve effective settings:
#   mode="server" -> CLI > ENV > built-in defaults
#   mode="client" -> CLI > ENV > router.env > built-in defaults
resolve_effective_config() {
    local mode="${1:-client}"
    read_router_env

    if [[ "$mode" == "client" ]]; then
        HOST="${CLI_HOST:-${ENV_HOST:-${ENVFILE_HOST:-$DEFAULT_HOST}}}"
        PORT="${CLI_PORT:-${ENV_PORT:-${ENVFILE_PORT:-$DEFAULT_PORT}}}"
        CTX="${CLI_CTX:-${ENV_CTX:-${ENVFILE_CTX:-$DEFAULT_CTX}}}"
        THREADS="${CLI_THREADS:-${ENV_THREADS:-${ENVFILE_THREADS:-$DEFAULT_THREADS}}}"
        MODELS_MAX="${CLI_MODELS_MAX:-${ENV_MODELS_MAX:-${ENVFILE_MODELS_MAX:-$DEFAULT_MODELS_MAX}}}"
        REQUESTED_BACKEND="${CLI_BACKEND:-${ENV_BACKEND:-${ENVFILE_REQUESTED_BACKEND:-$DEFAULT_BACKEND}}}"
        local explicit_backend="${CLI_BACKEND:-${ENV_BACKEND:-}}"
        if [[ "$explicit_backend" == "cpu" ]] || [[ "$explicit_backend" == "vulkan" ]] || [[ "$explicit_backend" == "opencl" ]]; then
            ACTIVE_BACKEND="$explicit_backend"
        else
            ACTIVE_BACKEND="${ENVFILE_BACKEND:-cpu}"
        fi
        ACTIVE_DEVICE="${ENVFILE_DEVICE:-none}"
        GPU_LAYERS="${CLI_GPU_LAYERS:-${ENV_GPU_LAYERS:-${ENVFILE_GPU_LAYERS:-$DEFAULT_GPU_LAYERS}}}"
        VK_DISABLE_COOPMAT="$(normalize_bool "${CLI_VK_DISABLE_COOPMAT:-${ENV_VK_DISABLE_COOPMAT:-${ENVFILE_VK_DISABLE_COOPMAT:-$DEFAULT_VK_DISABLE_COOPMAT}}}")"
        VK_DISABLE_INT_DOT="$(normalize_bool "${CLI_VK_DISABLE_INT_DOT:-${ENV_VK_DISABLE_INT_DOT:-${ENVFILE_VK_DISABLE_INT_DOT:-$DEFAULT_VK_DISABLE_INT_DOT}}}")"
        VK_DISABLE_F16="$(normalize_bool "${CLI_VK_DISABLE_F16:-${ENV_VK_DISABLE_F16:-${ENVFILE_VK_DISABLE_F16:-$DEFAULT_VK_DISABLE_F16}}}")"
        NO_AUTOLOAD="$(normalize_bool "${CLI_NO_AUTOLOAD:-${ENV_NO_AUTOLOAD:-${ENVFILE_NO_AUTOLOAD:-$DEFAULT_NO_AUTOLOAD}}}")"
        NO_METRICS="$(normalize_bool "${CLI_NO_METRICS:-${ENV_NO_METRICS:-${ENVFILE_NO_METRICS:-$DEFAULT_NO_METRICS}}}")"
        NO_UI="$(normalize_bool "${CLI_NO_UI:-${ENV_NO_UI:-${ENVFILE_NO_UI:-$DEFAULT_NO_UI}}}")"
        PARALLEL="${CLI_PARALLEL:-${ENV_PARALLEL:-${ENVFILE_PARALLEL:-$DEFAULT_PARALLEL}}}"
        FLASH_ATTN="${CLI_FLASH_ATTN:-${ENV_FLASH_ATTN:-${ENVFILE_FLASH_ATTN:-$DEFAULT_FLASH_ATTN}}}"
        BATCH_SIZE="${CLI_BATCH_SIZE:-${ENV_BATCH_SIZE:-${ENVFILE_BATCH_SIZE:-$DEFAULT_BATCH_SIZE}}}"
        UBATCH_SIZE="${CLI_UBATCH_SIZE:-${ENV_UBATCH_SIZE:-${ENVFILE_UBATCH_SIZE:-$DEFAULT_UBATCH_SIZE}}}"
        CACHE_TYPE_K="${CLI_CACHE_TYPE_K:-${ENV_CACHE_TYPE_K:-${ENVFILE_CACHE_TYPE_K:-$DEFAULT_CACHE_TYPE_K}}}"
        CACHE_TYPE_V="${CLI_CACHE_TYPE_V:-${ENV_CACHE_TYPE_V:-${ENVFILE_CACHE_TYPE_V:-$DEFAULT_CACHE_TYPE_V}}}"
        REASONING_BUDGET="${CLI_REASONING_BUDGET:-${ENV_REASONING_BUDGET:-${ENVFILE_REASONING_BUDGET:-$DEFAULT_REASONING_BUDGET}}}"
        REASONING_FORMAT="${CLI_REASONING_FORMAT:-${ENV_REASONING_FORMAT:-${ENVFILE_REASONING_FORMAT:-$DEFAULT_REASONING_FORMAT}}}"
        REASONING_PRESERVE="${CLI_REASONING_PRESERVE:-${ENV_REASONING_PRESERVE:-${ENVFILE_REASONING_PRESERVE:-$DEFAULT_REASONING_PRESERVE}}}"
        TEMP="${CLI_TEMP:-${ENV_TEMP:-${ENVFILE_TEMP:-$DEFAULT_TEMP}}}"
        TOP_P="${CLI_TOP_P:-${ENV_TOP_P:-${ENVFILE_TOP_P:-$DEFAULT_TOP_P}}}"
        MIN_P="${CLI_MIN_P:-${ENV_MIN_P:-${ENVFILE_MIN_P:-$DEFAULT_MIN_P}}}"
        TOP_K="${CLI_TOP_K:-${ENV_TOP_K:-${ENVFILE_TOP_K:-$DEFAULT_TOP_K}}}"
        REPEAT_PENALTY="${CLI_REPEAT_PENALTY:-${ENV_REPEAT_PENALTY:-${ENVFILE_REPEAT_PENALTY:-$DEFAULT_REPEAT_PENALTY}}}"
        SLEEP_IDLE="${CLI_SLEEP_IDLE:-${ENV_SLEEP_IDLE:-${ENVFILE_SLEEP_IDLE:-$DEFAULT_SLEEP_IDLE}}}"
        API_KEY="${CLI_API_KEY:-${ENV_API_KEY:-${ENVFILE_API_KEY:-$DEFAULT_API_KEY}}}"
        EXTRA_ARGS="${CLI_EXTRA_ARGS:-${ENV_EXTRA_ARGS:-${ENVFILE_EXTRA_ARGS:-$DEFAULT_EXTRA_ARGS}}}"
    else
        HOST="${CLI_HOST:-${ENV_HOST:-$DEFAULT_HOST}}"
        PORT="${CLI_PORT:-${ENV_PORT:-$DEFAULT_PORT}}"
        CTX="${CLI_CTX:-${ENV_CTX:-$DEFAULT_CTX}}"
        THREADS="${CLI_THREADS:-${ENV_THREADS:-$DEFAULT_THREADS}}"
        MODELS_MAX="${CLI_MODELS_MAX:-${ENV_MODELS_MAX:-$DEFAULT_MODELS_MAX}}"
        REQUESTED_BACKEND="${CLI_BACKEND:-${ENV_BACKEND:-$DEFAULT_BACKEND}}"
        GPU_LAYERS="${CLI_GPU_LAYERS:-${ENV_GPU_LAYERS:-$DEFAULT_GPU_LAYERS}}"
        VK_DISABLE_COOPMAT="$(normalize_bool "${CLI_VK_DISABLE_COOPMAT:-${ENV_VK_DISABLE_COOPMAT:-$DEFAULT_VK_DISABLE_COOPMAT}}")"
        VK_DISABLE_INT_DOT="$(normalize_bool "${CLI_VK_DISABLE_INT_DOT:-${ENV_VK_DISABLE_INT_DOT:-$DEFAULT_VK_DISABLE_INT_DOT}}")"
        VK_DISABLE_F16="$(normalize_bool "${CLI_VK_DISABLE_F16:-${ENV_VK_DISABLE_F16:-$DEFAULT_VK_DISABLE_F16}}")"
        NO_AUTOLOAD="$(normalize_bool "${CLI_NO_AUTOLOAD:-${ENV_NO_AUTOLOAD:-$DEFAULT_NO_AUTOLOAD}}")"
        NO_METRICS="$(normalize_bool "${CLI_NO_METRICS:-${ENV_NO_METRICS:-$DEFAULT_NO_METRICS}}")"
        NO_UI="$(normalize_bool "${CLI_NO_UI:-${ENV_NO_UI:-$DEFAULT_NO_UI}}")"
        PARALLEL="${CLI_PARALLEL:-${ENV_PARALLEL:-$DEFAULT_PARALLEL}}"
        FLASH_ATTN="${CLI_FLASH_ATTN:-${ENV_FLASH_ATTN:-$DEFAULT_FLASH_ATTN}}"
        BATCH_SIZE="${CLI_BATCH_SIZE:-${ENV_BATCH_SIZE:-$DEFAULT_BATCH_SIZE}}"
        UBATCH_SIZE="${CLI_UBATCH_SIZE:-${ENV_UBATCH_SIZE:-$DEFAULT_UBATCH_SIZE}}"
        CACHE_TYPE_K="${CLI_CACHE_TYPE_K:-${ENV_CACHE_TYPE_K:-$DEFAULT_CACHE_TYPE_K}}"
        CACHE_TYPE_V="${CLI_CACHE_TYPE_V:-${ENV_CACHE_TYPE_V:-$DEFAULT_CACHE_TYPE_V}}"
        REASONING_BUDGET="${CLI_REASONING_BUDGET:-${ENV_REASONING_BUDGET:-$DEFAULT_REASONING_BUDGET}}"
        REASONING_FORMAT="${CLI_REASONING_FORMAT:-${ENV_REASONING_FORMAT:-$DEFAULT_REASONING_FORMAT}}"
        REASONING_PRESERVE="${CLI_REASONING_PRESERVE:-${ENV_REASONING_PRESERVE:-$DEFAULT_REASONING_PRESERVE}}"
        TEMP="${CLI_TEMP:-${ENV_TEMP:-$DEFAULT_TEMP}}"
        TOP_P="${CLI_TOP_P:-${ENV_TOP_P:-$DEFAULT_TOP_P}}"
        MIN_P="${CLI_MIN_P:-${ENV_MIN_P:-$DEFAULT_MIN_P}}"
        TOP_K="${CLI_TOP_K:-${ENV_TOP_K:-$DEFAULT_TOP_K}}"
        REPEAT_PENALTY="${CLI_REPEAT_PENALTY:-${ENV_REPEAT_PENALTY:-$DEFAULT_REPEAT_PENALTY}}"
        SLEEP_IDLE="${CLI_SLEEP_IDLE:-${ENV_SLEEP_IDLE:-$DEFAULT_SLEEP_IDLE}}"
        API_KEY="${CLI_API_KEY:-${ENV_API_KEY:-$DEFAULT_API_KEY}}"
        EXTRA_ARGS="${CLI_EXTRA_ARGS:-${ENV_EXTRA_ARGS:-$DEFAULT_EXTRA_ARGS}}"
    fi
    if [[ -n "$REASONING_PRESERVE" ]]; then
        REASONING_PRESERVE="$(normalize_bool "$REASONING_PRESERVE")"
    fi
    FOREGROUND="$(normalize_bool "${CLI_FOREGROUND:-${ENV_FOREGROUND:-$DEFAULT_FOREGROUND}}")"
    PI_TARGET="${CLI_PI_TARGET:-${ENV_PI_TARGET:-$DEFAULT_PI_TARGET}}"
    PROFILE="${CLI_PROFILE:-${ENV_PROFILE:-$DEFAULT_PROFILE}}"

    validate_runtime_options
}

# ------------------------------------------------------------------------------
# Platform Verification, Isolation Layout & Termux Dependencies
# ------------------------------------------------------------------------------
is_inside_proot() {
    local krel=""
    krel="$(uname -r 2>/dev/null || true)"
    if [[ "$krel" == *PRoot* ]] || [[ "$krel" == *proot* ]]; then
        return 0
    fi
    if [[ -z "${TERMUX_VERSION:-}" ]] && [[ -z "${TERMUX_APP__APP_VERSION_NAME:-}" ]] \
        && [[ -f /etc/os-release ]] && grep -qiE 'ubuntu|debian' /etc/os-release 2>/dev/null; then
        return 0
    fi
    return 1
}

verify_termux_platform() {
    local arch
    arch="$(uname -m)"

    if is_inside_proot; then
        local script_abs
        script_abs="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)/$(basename "${BASH_SOURCE[0]:-$0}")"
        log_error "Detected PRoot Linux container ($(uname -r)), not native Termux."
        log_error "Native Termux (Bionic) is required for 'pkg install llama-cpp', Adreno OpenCL GPU offloading, and 'termux-wake-lock'."
        log_error "Exit PRoot ('exit') or open a native Termux tab and run:"
        log_error "  bash ${script_abs}"
        log_error "(Once running on 127.0.0.1:${PORT}, PRoot agents can connect to http://127.0.0.1:${PORT}/v1.)"
        exit 1
    fi

    if [[ -z "${PREFIX:-}" ]] || [[ ! -d "${PREFIX:-}" ]]; then
        log_error "This script must run inside native Termux (\$PREFIX is not set or does not exist)."
        exit 1
    fi
    if [[ "$PREFIX" != *"com.termux"* ]] && [[ -z "${TERMUX_VERSION:-}" ]] && ! command -v pkg >/dev/null 2>&1; then
        log_error "Termux environment not detected (PREFIX='$PREFIX')."
        exit 1
    fi
    if [[ "$arch" != "aarch64" ]] && [[ "$arch" != "arm64" ]]; then
        log_error "Unsupported architecture '$arch'. This script requires aarch64 Termux."
        exit 1
    fi
}

init_workdir() {
    mkdir -p "$MODELS_DIR" "$CACHE_DIR" "$MMPROJ_DIR" "$LIB_DIR" "$LOGS_DIR" "$RUN_DIR" "$CONFIG_DIR" "$PROFILES_DIR" "$BIN_DIR"
}

write_example_models_ini() {
    if [[ -f "$MODELS_INI_EXAMPLE" ]] && [[ -s "$MODELS_INI_EXAMPLE" ]]; then
        return 0
    fi
    cat > "$MODELS_INI_EXAMPLE" <<'EOF'
[*]
ctx-size = 16384
parallel = 1
batch-size = 1024
ubatch-size = 512
flash-attn = auto
cache-type-k = f16
cache-type-v = f16
reasoning-budget = 1024
reasoning-format = auto
reasoning-preserve = true
temp = 0.6
top-p = 0.95
min-p = 0.05
top-k = 40
repeat-penalty = 1.05
sleep-idle-seconds = -1
stop-timeout = 10
jinja = true

[gemma-4-E2B-it-Q4_0.gguf]
# Copy to models.ini or use `llm-server profile` / `llm-server presets-init`.
# Keep [*] as the first section; do NOT add a top-level `version = 1` line.
# load-on-startup = true
# temp = 0.2
# reasoning-budget = 1024
EOF
}

termux_pkg_installed() {
    local pkg_name="$1"
    pkg list-installed 2>/dev/null | grep -q "^${pkg_name}/"
}

ensure_termux_packages() {
    local pkgs=("$@")
    local missing=()
    local p

    for p in "${pkgs[@]}"; do
        if ! termux_pkg_installed "$p"; then
            missing+=("$p")
        fi
    done

    if (( ${#missing[@]} == 0 )); then
        log_info "Required Termux packages already installed: ${pkgs[*]}"
        return 0
    fi

    if [[ "$PKG_UPDATED" == "0" ]]; then
        log_info "Updating Termux package index..."
        pkg update -y
        PKG_UPDATED="1"
    fi

    log_info "Installing missing Termux packages: ${missing[*]}"
    pkg install -y "${missing[@]}"
}

copy_opencl_vendor_libs() {
    local src_libs=(
        "/vendor/lib64/libOpenCL.so"
        "/vendor/lib64/libOpenCL_adreno.so"
    )
    local src base copied=0

    for src in "${src_libs[@]}"; do
        if [[ -r "$src" ]]; then
            base="$(basename "$src")"
            cp -f "$src" "$LIB_DIR/$base"
            chmod 644 "$LIB_DIR/$base" || true
            copied=$((copied + 1))
            log_info "Copied $src -> $LIB_DIR/$base"
        fi
    done

    if (( copied == 0 )); then
        log_warn "No readable Adreno OpenCL vendor libraries found under /vendor/lib64."
    fi
}

build_ld_library_path() {
    local mode="${1:-runtime}"
    local base_path="$PREFIX/lib"
    if [[ "$ACTIVE_BACKEND" == "opencl" && "$mode" == "runtime" ]] || [[ "$mode" == "probe_opencl" ]]; then
        base_path="$LIB_DIR:$PREFIX/lib"
    fi
    if [[ -n "${LD_LIBRARY_PATH:-}" ]]; then
        echo "${base_path}:${LD_LIBRARY_PATH}"
    else
        echo "${base_path}"
    fi
}

parse_detected_device_id() {
    local kind="$1"
    local text="$2"
    printf '%s\n' "$text" | awk -v k="$kind" '
        /Available devices:/ { in_list=1; next }
        in_list {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (line == "" || line ~ /^\(none\)/) next
            tok = line
            sub(/[[:space:]:].*$/, "", tok)
            if (k == "vulkan") {
                if (tok ~ /^Vulkan[0-9]+$/ || line ~ /Vulkan/) { print tok; exit 0 }
            } else if (k == "opencl") {
                if ((tok ~ /^(OpenCL|GPU)[0-9]*$/ || line ~ /(OpenCL|Adreno|QUALCOMM|Mali)/) && line !~ /(CPU|Vulkan)/) {
                    print tok; exit 0
                }
            }
        }
        END { exit 1 }
    '
}

filter_opencl_noise() {
    grep -vE 'ggml_opencl: platform IDs not available' || true
}

build_backend_env_overrides() {
    local mode="${1:-runtime}"
    local vk_no_cm="${2:-$VK_DISABLE_COOPMAT}"
    local vk_no_idot="${3:-$VK_DISABLE_INT_DOT}"
    local vk_no_f16="${4:-$VK_DISABLE_F16}"
    local env_kv=()
    local ld_path
    ld_path="$(build_ld_library_path "$mode")"
    env_kv+=("LLAMA_CACHE=${CACHE_DIR}" "LD_LIBRARY_PATH=${ld_path}")
    if [[ "$vk_no_cm" == "1" ]]; then
        env_kv+=("GGML_VK_DISABLE_COOPMAT=1")
    fi
    if [[ "$vk_no_idot" == "1" ]]; then
        env_kv+=("GGML_VK_DISABLE_INTEGER_DOT_PRODUCT=1")
    fi
    if [[ "$vk_no_f16" == "1" ]]; then
        env_kv+=("GGML_VK_DISABLE_F16=1")
    fi
    printf '%s\n' "${env_kv[@]}"
}

cmd_devices() {
    resolve_effective_config client
    verify_termux_platform
    init_workdir
    if ! command -v llama-server >/dev/null 2>&1; then
        log_error "llama-server not installed. Run './${SCRIPT_NAME} setup' first."
        exit 1
    fi
    local ld_path
    ld_path="$(build_ld_library_path probe_vulkan)"
    ui_header "Vulkan / Default Probe"
    LLAMA_CACHE="$CACHE_DIR" LD_LIBRARY_PATH="$ld_path" llama-server --list-devices 2>&1 | filter_opencl_noise
    if [[ -r /vendor/lib64/libOpenCL.so ]]; then
        copy_opencl_vendor_libs
        local cl_ld
        cl_ld="$(build_ld_library_path probe_opencl)"
        ui_header "OpenCL Probe"
        local cl_out
        cl_out="$(LLAMA_CACHE="$CACHE_DIR" LD_LIBRARY_PATH="$cl_ld" llama-server --list-devices 2>&1 || true)"
        printf '%s\n' "$cl_out" | filter_opencl_noise
    fi
}

probe_vulkan_gpu() {
    local ld_path probe_out dev_id=""
    ld_path="$(build_ld_library_path probe_vulkan)"

    probe_out="$(
        LLAMA_CACHE="$CACHE_DIR" \
        LD_LIBRARY_PATH="$ld_path" \
        llama-server --list-devices 2>&1 || true
    )"

    if printf '%s\n' "$probe_out" | grep -qE 'CANNOT LINK EXECUTABLE|not found: needed by'; then
        log_error "llama-server failed to start during Vulkan GPU probe:"
        printf '%s\n' "$probe_out" >&2
        log_error "Sync Termux packages with: pkg update && pkg upgrade -y"
        exit 1
    fi

    dev_id="$(parse_detected_device_id "vulkan" "$probe_out" || true)"
    if [[ -n "$dev_id" ]]; then
        DETECTED_VULKAN_DEV="$dev_id"
        return 0
    fi
    DETECTED_VULKAN_DEV=""
    return 1
}

probe_opencl_gpu() {
    local ld_path probe_out dev_id=""
    ld_path="$(build_ld_library_path probe_opencl)"

    probe_out="$(
        LLAMA_CACHE="$CACHE_DIR" \
        LD_LIBRARY_PATH="$ld_path" \
        llama-server --list-devices 2>&1 || true
    )"

    if printf '%s\n' "$probe_out" | grep -qE 'CANNOT LINK EXECUTABLE|not found: needed by'; then
        log_error "llama-server failed to start during OpenCL GPU probe:"
        printf '%s\n' "$probe_out" >&2
        log_error "Sync Termux packages with: pkg update && pkg upgrade -y"
        exit 1
    fi

    dev_id="$(parse_detected_device_id "opencl" "$probe_out" || true)"
    if [[ -n "$dev_id" ]]; then
        DETECTED_OPENCL_DEV="$dev_id"
        return 0
    fi
    DETECTED_OPENCL_DEV=""
    return 1
}

required_backend_packages() {
    local req="${1:-$REQUESTED_BACKEND}"
    local pkgs=()
    case "$req" in
        auto)
            pkgs+=("llama-cpp-backend-vulkan" "vulkan-loader-android" "llama-cpp-backend-opencl" "opencl-vendor-driver")
            ;;
        vulkan)
            pkgs+=("llama-cpp-backend-vulkan" "vulkan-loader-android")
            ;;
        opencl)
            pkgs+=("llama-cpp-backend-opencl" "opencl-vendor-driver")
            ;;
    esac
    printf '%s\n' ${pkgs[@]+"${pkgs[@]}"}
}

effective_gpu_layers_value() {
    local backend="${1:-$ACTIVE_BACKEND}"
    local ngl="${2:-$GPU_LAYERS}"
    if [[ -n "$ngl" ]]; then
        echo "$ngl"
        return 0
    fi
    if [[ "$backend" == "vulkan" || "$backend" == "opencl" ]]; then
        echo "99"
    else
        echo "0"
    fi
}

verify_llama_server_binary() {
    local ld_path ver_out ver_rc=0
    ld_path="$(build_ld_library_path runtime)"

    ver_out="$(
        LLAMA_CACHE="$CACHE_DIR" \
        LD_LIBRARY_PATH="$ld_path" \
        llama-server --version 2>&1
    )" || ver_rc=$?

    if (( ver_rc == 0 )) && ! printf '%s\n' "$ver_out" | grep -qE 'CANNOT LINK EXECUTABLE|not found: needed by|cannot open shared object file|symbol lookup error'; then
        return 0
    fi

    log_warn "llama-server failed dynamic-library check (likely Termux partial upgrade, e.g. outdated OpenSSL):"
    printf '%s\n' "$ver_out" >&2

    if [[ "$PKG_UPDATED" == "0" ]]; then
        log_info "Updating Termux package index..."
        pkg update -y
        PKG_UPDATED="1"
    fi

    local sync_pkgs=("openssl" "llama-cpp" "curl" "jq")
    local bp
    while IFS= read -r bp; do
        [[ -n "$bp" ]] && sync_pkgs+=("$bp")
    done < <(required_backend_packages "$REQUESTED_BACKEND")

    log_info "Upgrading runtime dependencies: ${sync_pkgs[*]}..."
    pkg install -y "${sync_pkgs[@]}"

    ver_rc=0
    ver_out="$(
        LLAMA_CACHE="$CACHE_DIR" \
        LD_LIBRARY_PATH="$ld_path" \
        llama-server --version 2>&1
    )" || ver_rc=$?

    if (( ver_rc == 0 )) && ! printf '%s\n' "$ver_out" | grep -qE 'CANNOT LINK EXECUTABLE|not found: needed by|cannot open shared object file|symbol lookup error'; then
        log_success "llama-server shared-library dependencies repaired."
        return 0
    fi

    if [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
        local do_upg=""
        read -r -p "llama-server still fails to link. Run full 'pkg upgrade -y' to sync Termux libraries? [Y/n]: " do_upg || true
        do_upg="${do_upg:-y}"
        if [[ "${do_upg,,}" =~ ^(y|yes)$ ]]; then
            pkg upgrade -y
            ver_rc=0
            ver_out="$(
                LLAMA_CACHE="$CACHE_DIR" \
                LD_LIBRARY_PATH="$ld_path" \
                llama-server --version 2>&1
            )" || ver_rc=$?
            if (( ver_rc == 0 )) && ! printf '%s\n' "$ver_out" | grep -qE 'CANNOT LINK EXECUTABLE|not found: needed by|cannot open shared object file|symbol lookup error'; then
                log_success "llama-server verified after Termux upgrade."
                return 0
            fi
        fi
    fi

    log_error "llama-server still cannot execute:"
    printf '%s\n' "$ver_out" >&2
    log_error "Run 'pkg update && pkg upgrade -y' (or 'termux-change-repo' then upgrade) to resolve mismatched Termux libraries."
    exit 1
}

resolve_backend_and_prepare_gpu() {
    local ngl_val
    if [[ "$REQUESTED_BACKEND" == "cpu" ]]; then
        ACTIVE_BACKEND="cpu"
        ACTIVE_DEVICE="none"
        log_info "Backend pinned to CPU (device=none, -ngl 0)."
        return 0
    fi

    if [[ "$REQUESTED_BACKEND" == "vulkan" ]]; then
        if probe_vulkan_gpu; then
            ACTIVE_BACKEND="vulkan"
            ACTIVE_DEVICE="$DETECTED_VULKAN_DEV"
            ngl_val="$(effective_gpu_layers_value "vulkan" "$GPU_LAYERS")"
            log_success "Vulkan GPU detected: ${ACTIVE_DEVICE} (-ngl ${ngl_val}${VK_DISABLE_COOPMAT:+, coopmat=$([[ "$VK_DISABLE_COOPMAT" == "1" ]] && echo off || echo on)})."
            return 0
        fi
        log_error "Vulkan backend explicitly requested, but no Vulkan GPU was detected."
        log_error "Check 'llama-cpp-backend-vulkan' & 'vulkan-loader-android', or retry with '--backend cpu'."
        exit 1
    fi

    if [[ "$REQUESTED_BACKEND" == "opencl" ]]; then
        copy_opencl_vendor_libs
        if probe_opencl_gpu; then
            ACTIVE_BACKEND="opencl"
            ACTIVE_DEVICE="$DETECTED_OPENCL_DEV"
            ngl_val="$(effective_gpu_layers_value "opencl" "$GPU_LAYERS")"
            log_success "OpenCL GPU detected: ${ACTIVE_DEVICE} (-ngl ${ngl_val})."
            return 0
        fi
        log_error "OpenCL backend explicitly requested, but no OpenCL GPU was detected."
        log_error "Check 'opencl-vendor-driver', /vendor/lib64/libOpenCL*.so permissions, or retry with '--backend vulkan' or '--backend cpu'."
        exit 1
    fi

    # auto mode: probe vulkan -> opencl -> cpu
    if probe_vulkan_gpu; then
        ACTIVE_BACKEND="vulkan"
        ACTIVE_DEVICE="$DETECTED_VULKAN_DEV"
        ngl_val="$(effective_gpu_layers_value "vulkan" "$GPU_LAYERS")"
        log_success "Auto-selected Vulkan GPU: ${ACTIVE_DEVICE} (-ngl ${ngl_val}${VK_DISABLE_COOPMAT:+, coopmat=$([[ "$VK_DISABLE_COOPMAT" == "1" ]] && echo off || echo on)})."
        return 0
    fi

    log_info "No Vulkan GPU detected; probing OpenCL fallback..."
    copy_opencl_vendor_libs
    if probe_opencl_gpu; then
        ACTIVE_BACKEND="opencl"
        ACTIVE_DEVICE="$DETECTED_OPENCL_DEV"
        ngl_val="$(effective_gpu_layers_value "opencl" "$GPU_LAYERS")"
        log_success "Auto-selected OpenCL GPU: ${ACTIVE_DEVICE} (-ngl ${ngl_val})."
        return 0
    fi

    ACTIVE_BACKEND="cpu"
    ACTIVE_DEVICE="none"
    log_warn "No Vulkan or OpenCL GPU detected in --backend auto mode; falling back cleanly to CPU (-ngl 0)."
}

run_setup_wizard() {
    if [[ "$SETUP_WIZARD_RAN" == "1" ]]; then
        return 0
    fi
    SETUP_WIZARD_RAN="1"

    log_step "Interactive Setup Wizard"

    local workdir_input=""
    read -r -p "Isolated workdir [${LLAMA_WORKDIR}]: " workdir_input || true
    if [[ -n "$workdir_input" ]]; then
        set_workdir_paths "$workdir_input"
    fi

    if [[ -z "$CLI_BACKEND" ]] && [[ -z "$ENV_BACKEND" ]]; then
        ui_header "Compute Backend"
        ui_menu_item "1" "auto [default]" "Vulkan -> OpenCL -> CPU (installs both GPU backends)"
        ui_menu_item "2" "vulkan" "Android/Adreno Vulkan GPU (vulkan-loader-android)"
        ui_menu_item "3" "opencl" "Adreno OpenCL GPU (legacy/fallback)"
        ui_menu_item "4" "cpu" "CPU only (-ngl 0)"
        printf '\n'
        local b_choice=""
        while true; do
            read -r -p "Select backend [1]: " b_choice || true
            b_choice="${b_choice:-1}"
            case "$b_choice" in
                1|auto)   REQUESTED_BACKEND="auto"; break ;;
                2|vulkan) REQUESTED_BACKEND="vulkan"; break ;;
                3|opencl) REQUESTED_BACKEND="opencl"; break ;;
                4|cpu)    REQUESTED_BACKEND="cpu"; break ;;
                *)        printf 'Please enter 1, 2, 3, or 4.\n' >&2 ;;
            esac
        done
    fi

    load_hf_token
    if [[ -n "${HF_TOKEN:-}" ]]; then
        local tk_action=""
        read -r -p "Hugging Face token already configured. [k]eep (default) / [u]pdate / [c]lear: " tk_action || true
        case "${tk_action,,}" in
            u|update)
                prompt_hf_token_input "Enter Hugging Face read-only API token (hf_..., blank to keep): " || true
                ;;
            c|clear)
                HF_TOKEN=""
                rm -f "$HF_TOKEN_FILE"
                log_info "Cleared stored Hugging Face token."
                ;;
            *) ;;
        esac
    else
        local add_tk=""
        read -r -p "Configure optional Hugging Face read-only token for gated/restricted models? [y/N]: " add_tk || true
        if [[ "${add_tk,,}" =~ ^(y|yes)$ ]]; then
            prompt_hf_token_input "Enter Hugging Face read-only API token (hf_...): " || true
        fi
    fi
}

cmd_setup() {
    verify_termux_platform

    if [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
        run_setup_wizard
    fi

    log_step "Initializing Isolated llama.cpp Workspace"
    init_workdir
    write_example_models_ini
    load_hf_token

    local base_pkgs=("llama-cpp" "curl" "jq")
    local bp
    while IFS= read -r bp; do
        [[ -n "$bp" ]] && base_pkgs+=("$bp")
    done < <(required_backend_packages "$REQUESTED_BACKEND")

    ensure_termux_packages "${base_pkgs[@]}"
    verify_llama_server_binary
    resolve_backend_and_prepare_gpu
    install_global_cli_launcher 0

    log_success "Workspace ready at: $LLAMA_WORKDIR (backend: $ACTIVE_BACKEND, device: $ACTIVE_DEVICE)"
}

ensure_runtime_prereqs() {
    verify_termux_platform
    init_workdir
    write_example_models_ini

    local missing_cmds=()
    local cmd
    for cmd in llama-server curl jq; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing_cmds+=("$cmd")
        fi
    done

    if (( ${#missing_cmds[@]} > 0 )); then
        log_info "Missing runtime tools (${missing_cmds[*]}); running setup..."
        cmd_setup
        return 0
    fi

    local missing_backend_pkgs=() bp
    while IFS= read -r bp; do
        if [[ -n "$bp" ]] && ! termux_pkg_installed "$bp"; then
            missing_backend_pkgs+=("$bp")
        fi
    done < <(required_backend_packages "$REQUESTED_BACKEND")
    if (( ${#missing_backend_pkgs[@]} > 0 )); then
        ensure_termux_packages "${missing_backend_pkgs[@]}"
    fi

    verify_llama_server_binary
    resolve_backend_and_prepare_gpu
}

# ------------------------------------------------------------------------------
# Router Process State & HTTP Helpers
# ------------------------------------------------------------------------------
get_pid() {
    if [[ -f "$PID_FILE" ]]; then
        local pid
        pid="$(tr -d '[:space:]' < "$PID_FILE" 2>/dev/null || true)"
        if [[ "$pid" =~ ^[0-9]+$ ]]; then
            echo "$pid"
            return 0
        fi
    fi
    return 1
}

is_pid_alive() {
    local pid="$1"
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

is_llama_pid() {
    local pid="$1"
    is_pid_alive "$pid" || return 1
    if [[ -r "/proc/${pid}/cmdline" ]]; then
        tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null | grep -q "llama-server" && return 0
        return 1
    fi
    return 0
}

is_router_running() {
    local pid
    if pid="$(get_pid)" && is_llama_pid "$pid"; then
        return 0
    fi
    return 1
}

port_is_listening() {
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://${HOST}:${PORT}/health" || true)"
    [[ "$code" != "000" && -n "$code" ]]
}

base_url() {
    echo "http://${HOST}:${PORT}/v1"
}

root_url() {
    echo "http://${HOST}:${PORT}"
}

api_curl_auth_args() {
    if [[ -n "${API_KEY:-}" ]]; then
        printf '%s\n' "-H" "Authorization: Bearer ${API_KEY}"
    fi
}

api_get() {
    local path="$1"
    local auth_args=() line
    while IFS= read -r line; do
        auth_args+=("$line")
    done < <(api_curl_auth_args)
    curl -fsS --max-time 10 ${auth_args[@]+"${auth_args[@]}"} "http://${HOST}:${PORT}${path}"
}

api_post_json() {
    local path="$1"
    local payload="$2"
    local timeout="${3:-120}"
    local auth_args=() line
    while IFS= read -r line; do
        auth_args+=("$line")
    done < <(api_curl_auth_args)
    curl -sS --max-time "$timeout" \
        -X POST \
        -H "Content-Type: application/json" \
        ${auth_args[@]+"${auth_args[@]}"} \
        -d "$payload" \
        -w $'\n%{http_code}' \
        "http://${HOST}:${PORT}${path}"
}

acquire_wake_lock() {
    if command -v termux-wake-lock >/dev/null 2>&1; then
        termux-wake-lock 2>/dev/null || true
    fi
}

release_wake_lock() {
    if command -v termux-wake-unlock >/dev/null 2>&1; then
        termux-wake-unlock 2>/dev/null || true
    fi
}

list_local_gguf_files() {
    [[ -d "$MODELS_DIR" ]] || return 0
    find "$MODELS_DIR" -maxdepth 3 -type f -name '*.gguf' ! -name '*.part' | sort
}

list_partial_downloads() {
    [[ -d "$MODELS_DIR" ]] || return 0
    find "$MODELS_DIR" -maxdepth 3 -type f -name '*.part' | sort
}

count_local_gguf_files() {
    list_local_gguf_files | wc -l | tr -d '[:space:]'
}

resolve_local_gguf_for_id() {
    local model_id="$1"
    local candidate

    if [[ -f "$MODELS_DIR/$model_id" ]]; then
        echo "$MODELS_DIR/$model_id"
        return 0
    fi
    if [[ -f "$MODELS_DIR/${model_id}.gguf" ]]; then
        echo "$MODELS_DIR/${model_id}.gguf"
        return 0
    fi

    local base="${model_id##*/}"
    while IFS= read -r candidate; do
        [[ -z "$candidate" ]] && continue
        local cbase
        cbase="$(basename "$candidate")"
        if [[ "$cbase" == "$base" ]] || [[ "$cbase" == "${base}.gguf" ]]; then
            echo "$candidate"
            return 0
        fi
    done < <(list_local_gguf_files)

    return 1
}

build_offline_models_json() {
    local f rel
    local rels=()
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        rel="${f#"$MODELS_DIR"/}"
        rels+=("$rel")
    done < <(list_local_gguf_files)

    if (( ${#rels[@]} > 0 )); then
        printf '%s\n' "${rels[@]}" | jq -Rsc '{data: (split("\n") | map(select(length > 0) | {id: .}))}'
    else
        printf '{"data":[]}\n'
    fi
}

generate_pi_snippet() {
    local skip_autosync="${1:-0}"
    if ! command -v jq >/dev/null 2>&1; then
        return 0
    fi

    local models_json=""
    if is_router_running; then
        models_json="$(api_get "/v1/models" 2>/dev/null || true)"
        if [[ -z "$models_json" ]] || ! jq -e '.data' >/dev/null 2>&1 <<<"$models_json"; then
            models_json="$(api_get "/models" 2>/dev/null || true)"
        fi
    fi

    if [[ -z "$models_json" ]] || ! jq -e '.data' >/dev/null 2>&1 <<<"$models_json"; then
        if is_router_running; then
            log_warn "Could not query /v1/models to update $PI_SNIPPET_FILE."
            return 0
        fi
        models_json="$(build_offline_models_json)"
    fi

    init_workdir
    local tmp_snippet="${PI_SNIPPET_FILE}.tmp.$$"
    local v1_url pi_api_key
    v1_url="$(base_url)"
    pi_api_key="${API_KEY:-none}"

    jq --arg base_url "$v1_url" --arg api_key "$pi_api_key" --argjson ctx "$CTX" '
      {
        providers: {
          "llama-local": {
            baseUrl: $base_url,
            apiKey: $api_key,
            api: "openai-completions",
            models: [
              (.data // [] | .[] | {
                id: .id,
                name: .id,
                api: "openai-completions",
                reasoning: false,
                input: ["text"],
                cost: {
                  input: 0,
                  output: 0,
                  cacheRead: 0,
                  cacheWrite: 0
                },
                contextWindow: $ctx,
                maxTokens: (if $ctx > 4096 then 4096 else ($ctx / 2 | floor) end)
              })
            ]
          }
        }
      }
    ' <<<"$models_json" > "$tmp_snippet"

    mv -f "$tmp_snippet" "$PI_SNIPPET_FILE"
    log_info "Updated Pi config snippet: $PI_SNIPPET_FILE"

    if [[ "$skip_autosync" != "1" ]]; then
        auto_sync_pi_targets
    fi
}

reload_router_models() {
    if ! is_router_running; then
        generate_pi_snippet
        return 0
    fi
    log_info "Reloading models in live router (GET /models?reload=1)..."
    if ! api_get "/models?reload=1" >/dev/null; then
        log_warn "GET /models?reload=1 failed; router may require a restart to detect changes."
        return 1
    fi
    generate_pi_snippet
}

# ------------------------------------------------------------------------------
# Zero-Python Hugging Face GGUF Downloader & Auth Recovery
# ------------------------------------------------------------------------------
load_hf_token() {
    if [[ -n "$CLI_HF_TOKEN_FILE" ]]; then
        if [[ ! -r "$CLI_HF_TOKEN_FILE" ]]; then
            log_error "Hugging Face token file is not readable: $CLI_HF_TOKEN_FILE"
            exit 1
        fi
        HF_TOKEN="$(head -n 1 "$CLI_HF_TOKEN_FILE" | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        return 0
    fi

    if [[ -n "${HF_TOKEN:-}" ]]; then
        return 0
    fi

    if [[ -r "$HF_TOKEN_FILE" ]] && [[ -s "$HF_TOKEN_FILE" ]]; then
        HF_TOKEN="$(head -n 1 "$HF_TOKEN_FILE" | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    fi
}

save_hf_token() {
    local token="$1"
    [[ -n "$token" ]] || return 0
    init_workdir
    local tmp_tk="${HF_TOKEN_FILE}.tmp.$$"
    (
        umask 077
        printf '%s\n' "$token" > "$tmp_tk"
    )
    chmod 600 "$tmp_tk" 2>/dev/null || true
    mv -f "$tmp_tk" "$HF_TOKEN_FILE"
    chmod 600 "$HF_TOKEN_FILE" 2>/dev/null || true
    log_success "Saved Hugging Face token inside isolated config: $HF_TOKEN_FILE (mode 600)"
}

prompt_hf_token_input() {
    local prompt_label="${1:-Enter Hugging Face read-only API token (hf_...): }"
    local new_token=""
    read -r -s -p "$prompt_label" new_token || true
    printf '\n' >&2
    new_token="$(printf '%s' "$new_token" | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [[ -z "$new_token" ]]; then
        return 1
    fi
    HF_TOKEN="$new_token"

    local save_reply=""
    read -r -p "Save token inside isolated \$LLAMA_WORKDIR/config/hf_token (chmod 600) for future downloads? [Y/n]: " save_reply || true
    save_reply="${save_reply:-y}"
    if [[ "${save_reply,,}" =~ ^(y|yes)$ ]]; then
        save_hf_token "$HF_TOKEN" >&2
    fi
    return 0
}

# Returns 0 if user wants to retry (optionally with a newly supplied HF_TOKEN), 1 to abort.
prompt_hf_token_for_retry() {
    local repo="$1"
    local http_code="${2:-}"
    local curl_rc="${3:-0}"
    local api_err="${4:-}"

    if [[ -n "$api_err" ]]; then
        log_error "Hugging Face message: $api_err"
    fi

    if [[ "$http_code" == "401" || "$http_code" == "403" || "$http_code" == "404" ]]; then
        case "$http_code" in
            401)
                log_warn "Hugging Face returned HTTP 401 (Unauthorized) for '${repo}'."
                ;;
            403)
                log_warn "Hugging Face returned HTTP 403 (Forbidden/Gated) for '${repo}'."
                log_warn "Ensure your Hugging Face account accepted the model terms at: ${HF_ENDPOINT}/${repo}"
                ;;
            404)
                log_warn "Hugging Face returned HTTP 404 for '${repo}' (private/gated repo or invalid path)."
                ;;
        esac

        if [[ ! -t 0 ]]; then
            log_error "Set HF_TOKEN=<readonly-token> or run interactively to enter an API token."
            return 1
        fi

        if prompt_hf_token_input "Enter a Hugging Face read-only API token (hf_...) to retry (or press Enter to abort): "; then
            return 0
        fi
        return 1
    fi

    log_warn "Hugging Face request failed (curl exit ${curl_rc}${http_code:+, HTTP $http_code})."
    if [[ ! -t 0 ]]; then
        return 1
    fi

    local action=""
    while true; do
        read -r -p "Choose action: [r]etry (default) / enter [t]oken & retry / [a]bort: " action || true
        action="${action:-r}"
        case "${action,,}" in
            r|retry)
                return 0
                ;;
            t|token)
                if prompt_hf_token_input "Enter Hugging Face read-only API token (hf_...): "; then
                    return 0
                fi
                ;;
            a|abort|q|quit)
                return 1
                ;;
            *)
                printf 'Please enter r, t, or a.\n' >&2
                ;;
        esac
    done
}

hf_curl_auth_args() {
    if [[ -n "${HF_TOKEN:-}" ]]; then
        printf '%s\n' "-H" "Authorization: Bearer ${HF_TOKEN}"
    fi
}

fetch_hf_tree_json() {
    local repo="$1"
    local api_url="${HF_ENDPOINT}/api/models/${repo}/tree/main?recursive=true"
    LAST_HF_TREE_JSON=""

    while true; do
        local auth_args=()
        local line
        while IFS= read -r line; do
            auth_args+=("$line")
        done < <(hf_curl_auth_args)

        log_info "Querying Hugging Face model tree for '${repo}'..."
        local resp="" curl_rc=0 http_code=""
        resp="$(curl -sS -L --max-time 30 ${auth_args[@]+"${auth_args[@]}"} -w $'\n%{http_code}' "$api_url")" || curl_rc=$?

        if (( curl_rc == 0 )); then
            http_code="${resp##*$'\n'}"
            LAST_HF_TREE_JSON="${resp%$'\n'*}"
        fi

        if (( curl_rc == 0 )) && [[ "$http_code" == "200" ]]; then
            return 0
        fi

        local hf_err=""
        if [[ -n "$LAST_HF_TREE_JSON" ]] && command -v jq >/dev/null 2>&1; then
            hf_err="$(jq -r '.error // ""' 2>/dev/null <<<"$LAST_HF_TREE_JSON" || true)"
        fi

        if prompt_hf_token_for_retry "$repo" "$http_code" "$curl_rc" "$hf_err"; then
            continue
        fi

        log_error "Failed to query Hugging Face API: $api_url"
        return 1
    done
}

select_hf_file_from_tree() {
    local repo="$1"
    local quant="$2"
    SELECTED_HF_PATH=""

    fetch_hf_tree_json "$repo" || exit 1
    local tree_json="$LAST_HF_TREE_JSON"

    local allow_mmproj="0"
    if [[ "${quant,,}" == *"mmproj"* ]]; then
        allow_mmproj="1"
    fi

    local all_ggufs=()
    local line_entry
    while IFS= read -r line_entry; do
        [[ -n "$line_entry" ]] && all_ggufs+=("$line_entry")
    done < <(
        jq -r --arg allow_mmproj "$allow_mmproj" '
            [
                .[]?
                | select(.type == "file")
                | select(.path | ascii_downcase | endswith(".gguf"))
                | select($allow_mmproj == "1" or (.path | ascii_downcase | contains("mmproj") | not))
                | "\(.path)\t\(.size // 0)"
            ] | .[]
        ' <<<"$tree_json"
    )

    if (( ${#all_ggufs[@]} == 0 )); then
        log_error "No matching .gguf files found in '${repo}'."
        exit 1
    fi

    # 1) Prefer token-bounded quant match (e.g., -Q4_0.gguf, _Q4_0-, etc.), then loose substring match
    local q_lower="${quant,,}"
    local q_escaped
    q_escaped="$(printf '%s' "$q_lower" | sed 's/[][(){}.+*?^$|\\]/\\&/g')"
    local exact_matches=()
    local loose_matches=()
    local path size base b_lower

    for line_entry in "${all_ggufs[@]}"; do
        path="${line_entry%%$'\t'*}"
        base="$(basename "$path")"
        b_lower="${base,,}"
        if [[ "$b_lower" =~ (^|[-_./])${q_escaped}([-_./]|$) ]]; then
            exact_matches+=("$line_entry")
        elif [[ "$b_lower" == *"$q_lower"* ]]; then
            loose_matches+=("$line_entry")
        fi
    done

    local candidates=()
    if (( ${#exact_matches[@]} > 0 )); then
        candidates=("${exact_matches[@]}")
    elif (( ${#loose_matches[@]} > 0 )); then
        candidates=("${loose_matches[@]}")
    fi

    if (( ${#candidates[@]} == 1 )); then
        SELECTED_HF_PATH="${candidates[0]%%$'\t'*}"
        return 0
    fi

    local display_list=()
    if (( ${#candidates[@]} > 1 )); then
        display_list=("${candidates[@]}")
        log_warn "Multiple .gguf files matched quant '${quant}' in '${repo}'."
    else
        display_list=("${all_ggufs[@]}")
        log_warn "No .gguf file matched quant '${quant}' in '${repo}'."
    fi

    if [[ ! -t 0 ]]; then
        log_error "Available non-mmproj .gguf files in '${repo}':"
        for line_entry in "${display_list[@]}"; do
            path="${line_entry%%$'\t'*}"
            size="${line_entry#*$'\t'}"
            printf '  - %s (%s)\n' "$path" "$(format_bytes "$size")" >&2
        done
        log_error "Re-run with --file <exact.gguf> or a more specific --quant."
        exit 1
    fi

    printf '\nAvailable GGUF files in %s:\n' "$repo" >&2
    local idx=1
    for line_entry in "${display_list[@]}"; do
        path="${line_entry%%$'\t'*}"
        size="${line_entry#*$'\t'}"
        printf '  %2d) %s (%s)\n' "$idx" "$path" "$(format_bytes "$size")" >&2
        idx=$((idx + 1))
    done

    local choice=""
    while true; do
        read -r -p "Select file number [1-${#display_list[@]}]: " choice || true
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#display_list[@]} )); then
            SELECTED_HF_PATH="${display_list[$((choice - 1))]%%$'\t'*}"
            return 0
        fi
        printf 'Invalid selection. Enter a number between 1 and %d.\n' "${#display_list[@]}" >&2
    done
}

download_hf_file_to() {
    local repo="$1"
    local selected_path="$2"
    local target_path="$3"
    local label="${4:-file}"

    local part_path="${target_path}.part"
    local download_url="${HF_ENDPOINT}/${repo}/resolve/main/${selected_path}"

    if [[ -f "$target_path" ]] && [[ -s "$target_path" ]]; then
        log_success "${label} already downloaded (skipping): $target_path"
        return 0
    fi

    mkdir -p "$(dirname "$target_path")"
    log_info "Downloading: $download_url"
    log_info "Target path: $target_path"

    local range_retried="0"
    while true; do
        local auth_args=()
        local line
        while IFS= read -r line; do
            auth_args+=("$line")
        done < <(hf_curl_auth_args)

        local hdr_file="${part_path}.headers.$$"
        local curl_rc=0
        curl -fL -C - --progress-bar -D "$hdr_file" ${auth_args[@]+"${auth_args[@]}"} -o "$part_path" "$download_url" || curl_rc=$?

        local last_http_code=""
        if [[ -f "$hdr_file" ]]; then
            last_http_code="$(awk '/^HTTP\/[0-9.]*[[:space:]]+[0-9]{3}/ { code=$2 } END { gsub(/\r/, "", code); print code }' "$hdr_file" 2>/dev/null || true)"
            rm -f "$hdr_file"
        fi

        if (( curl_rc == 0 )); then
            break
        fi

        # Recover automatically from stale range offsets (HTTP 416)
        if [[ "$last_http_code" == "416" ]] && [[ "$range_retried" == "0" ]]; then
            log_warn "Received HTTP 416 (stale partial download); restarting download cleanly..."
            rm -f "$part_path"
            range_retried="1"
            continue
        fi

        if [[ "$last_http_code" == "401" || "$last_http_code" == "403" || "$last_http_code" == "404" ]]; then
            local part_size=""
            part_size="$(file_size_bytes "$part_path")"
            if [[ -z "$part_size" ]] || (( part_size < 1024 )); then
                rm -f "$part_path"
            fi
        fi

        if prompt_hf_token_for_retry "$repo" "$last_http_code" "$curl_rc" ""; then
            continue
        fi

        if [[ -f "$part_path" ]] && [[ -s "$part_path" ]]; then
            log_error "Download failed. Partial file preserved for resume at: $part_path"
        else
            rm -f "$part_path"
            log_error "Download failed."
        fi
        return 1
    done

    if [[ ! -s "$part_path" ]]; then
        log_error "Downloaded file is empty: $part_path"
        rm -f "$part_path"
        return 1
    fi

    mv -f "$part_path" "$target_path"
    log_success "Downloaded ${label}: $target_path ($(format_bytes "$(file_size_bytes "$target_path")"))"
    return 0
}

pick_best_mmproj_from_tree() {
    local tree_json="$1"
    local preferred="${2:-}"
    [[ -n "$tree_json" ]] || return 1

    local rows=()
    local r
    while IFS= read -r r; do
        [[ -n "$r" ]] && rows+=("$r")
    done < <(
        jq -r '
            [
                .[]?
                | select(.type == "file")
                | select(.path | ascii_downcase | endswith(".gguf"))
                | select(.path | ascii_downcase | contains("mmproj"))
                | "\(.path)\t\(.size // 0)"
            ] | .[]
        ' <<<"$tree_json" 2>/dev/null || true
    )

    (( ${#rows[@]} > 0 )) || return 1

    if [[ -n "$preferred" ]]; then
        for r in "${rows[@]}"; do
            local p="${r%%$'\t'*}"
            if [[ "$p" == "$preferred" ]] || [[ "$(basename "$p")" == "$preferred" ]]; then
                printf '%s\n' "$r"
                return 0
            fi
        done
        return 1
    fi

    # Preference order: F16 > BF16 > Q8_0 > any non-F32 > first available
    # Use token boundaries so "bf16" does not match "f16".
    local pat
    for pat in "f16" "bf16" "q8_0"; do
        for r in "${rows[@]}"; do
            local p_lower
            p_lower="$(basename "${r%%$'\t'*}")"
            p_lower="${p_lower,,}"
            if [[ "$p_lower" =~ (^|[^a-z0-9])${pat}([^a-z0-9]|$) ]]; then
                printf '%s\n' "$r"
                return 0
            fi
        done
    done
    for r in "${rows[@]}"; do
        local p_lower
        p_lower="$(basename "${r%%$'\t'*}")"
        p_lower="${p_lower,,}"
        if [[ "$p_lower" != *"f32"* ]]; then
            printf '%s\n' "$r"
            return 0
        fi
    done
    printf '%s\n' "${rows[0]}"
    return 0
}

maybe_link_mmproj_for_pull() {
    local repo="$1"
    local model_target_path="$2"
    local model_base
    model_base="$(basename "$model_target_path")"
    local model_stem="${model_base%.gguf}"

    # Skip if the user explicitly pulled an mmproj file itself
    if [[ "${model_base,,}" == *"mmproj"* ]]; then
        return 0
    fi
    if [[ "$SUB_MMPROJ_MODE" == "no" ]]; then
        return 0
    fi

    if [[ -z "$LAST_HF_TREE_JSON" ]]; then
        fetch_hf_tree_json "$repo" || return 0
    fi

    local entry=""
    entry="$(pick_best_mmproj_from_tree "$LAST_HF_TREE_JSON" "$SUB_MMPROJ_FILE" || true)"
    if [[ -z "$entry" ]]; then
        if [[ -n "$SUB_MMPROJ_FILE" ]]; then
            log_warn "Requested mmproj file '${SUB_MMPROJ_FILE}' not found in '${repo}'."
        fi
        return 0
    fi

    local mm_remote mm_size
    mm_remote="${entry%%$'\t'*}"
    mm_size="${entry#*$'\t'}"

    local should_dl="0"
    if [[ "$SUB_MMPROJ_MODE" == "yes" ]]; then
        should_dl="1"
    elif [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
        local model_sz mm_sz_str total_note=""
        model_sz="$(file_size_bytes "$model_target_path")"
        mm_sz_str="$(format_bytes "$mm_size")"
        if [[ "$model_sz" =~ ^[0-9]+$ ]] && [[ "$mm_size" =~ ^[0-9]+$ ]]; then
            total_note=" (model+vision weights: ~$(format_bytes "$((model_sz + mm_size))"))"
        fi
        if confirm_action "Vision projector detected: $(basename "$mm_remote") (${mm_sz_str})${total_note}. Enable vision support?"; then
            should_dl="1"
        fi
    fi

    [[ "$should_dl" == "1" ]] || return 0

    local mm_dest="${MMPROJ_DIR}/${model_stem}-mmproj.gguf"
    download_hf_file_to "$repo" "$mm_remote" "$mm_dest" "vision projector" || return 1
    set_models_ini_key "$model_stem" "mmproj" "$mm_dest"
    log_success "Linked vision projector in $MODELS_INI_FILE under [${model_stem}]."
    return 0
}

LAST_DOWNLOADED_MODEL_PATH=""

download_hf_model() {
    local repo="$1"
    local exact_file="$2"
    local quant="$3"
    local custom_name="$4"
    LAST_DOWNLOADED_MODEL_PATH=""
    LAST_HF_TREE_JSON=""

    if [[ -z "$repo" ]] || [[ "$repo" != */* ]]; then
        log_error "Invalid or missing --repo '$repo' (expected '<owner>/<repo>')."
        exit 1
    fi

    load_hf_token

    local selected_path=""
    if [[ -n "$exact_file" ]]; then
        selected_path="$exact_file"
    else
        select_hf_file_from_tree "$repo" "${quant:-$DEFAULT_HF_QUANT}"
        selected_path="$SELECTED_HF_PATH"
    fi

    local target_name="${custom_name:-$(basename "$selected_path")}"
    if [[ "$target_name" == *"/"* ]] || [[ "$target_name" == *".."* ]]; then
        log_error "Invalid --name '$target_name': must be a plain filename inside $MODELS_DIR."
        exit 1
    fi
    if [[ "$target_name" != *.gguf ]]; then
        target_name="${target_name}.gguf"
    fi

    local target_path="$MODELS_DIR/$target_name"
    download_hf_file_to "$repo" "$selected_path" "$target_path" "model" || exit 1
    LAST_DOWNLOADED_MODEL_PATH="$target_path"
}

cmd_pull() {
    resolve_effective_config client
    ensure_runtime_prereqs
    load_hf_token

    if [[ -z "$SUB_REPO" ]]; then
        if [[ -t 0 ]]; then
            printf '\nHugging Face repo (e.g. unsloth/Qwen3-4B-GGUF)\n'
            if ! read -r -p "Repo (blank/0=cancel): " SUB_REPO; then
                printf '\n'
                return 0
            fi
            if [[ -z "$SUB_REPO" ]] || [[ "${SUB_REPO,,}" == "0" ]] || [[ "${SUB_REPO,,}" == "q" ]] || [[ "${SUB_REPO,,}" == "back" ]]; then
                log_info "Cancelled model download."
                return 0
            fi
            if [[ -z "$SUB_FILE" ]] && [[ -z "$SUB_QUANT" ]]; then
                read -r -p "Quantization [${DEFAULT_HF_QUANT}]: " SUB_QUANT || true
                SUB_QUANT="${SUB_QUANT:-$DEFAULT_HF_QUANT}"
            fi
        else
            log_error "Missing required flag: --repo <hf-repo>"
            exit 1
        fi
    fi

    download_hf_model "$SUB_REPO" "$SUB_FILE" "$SUB_QUANT" "$SUB_NAME"
    if [[ -n "$LAST_DOWNLOADED_MODEL_PATH" ]]; then
        maybe_link_mmproj_for_pull "$SUB_REPO" "$LAST_DOWNLOADED_MODEL_PATH" || true
    fi

    if is_router_running; then
        reload_router_models || true
    else
        generate_pi_snippet
    fi

    # On first interactive pull before any target was synced, offer syncing if Pi is detected
    if [[ "$SUB_SYNC_PI" != "1" ]] && [[ ! -s "$PI_SYNC_TARGETS_FILE" ]] && [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
        local lbl path has_unsynced="0" labels=()
        while IFS=$'\t' read -r lbl path; do
            [[ -n "$path" ]] || continue
            if [[ ! -f "$path" ]] || ! jq -e '.providers["llama-local"]' >/dev/null 2>&1 "$path"; then
                has_unsynced="1"
                labels+=("$lbl")
            fi
        done < <(detect_pi_targets)

        if [[ "$has_unsynced" == "1" ]]; then
            local join_lbl
            join_lbl="$(IFS=', '; printf '%s' "${labels[*]}")"
            local sync_now=""
            read -r -p "Detected Pi (${join_lbl}). Sync model list to Pi models.json now (and auto-sync future pulls)? [Y/n]: " sync_now || true
            sync_now="${sync_now:-y}"
            if [[ "${sync_now,,}" =~ ^(y|yes)$ ]]; then
                local prev_yes="$SUB_YES"
                SUB_YES="1"
                cmd_sync_pi
                SUB_YES="$prev_yes"
            fi
        fi
    fi
}

# ------------------------------------------------------------------------------
# Model Inspection & Dynamic Router Control
# ------------------------------------------------------------------------------
print_models_table() {
    local models_json=""
    local id status size_bytes size_str local_file
    local w id_w
    w="$(ui_rule_width)"
    id_w=$(( w - 21 ))
    (( id_w < 14 )) && id_w=14

    printf '%-*s %-9s %9s\n' "$id_w" "MODEL ID" "STATUS" "SIZE"
    printf '%-*s %-9s %9s\n' "$id_w" "$(repeat_dash "$id_w")" "---------" "---------"

    if is_router_running; then
        models_json="$(api_get "/models" 2>/dev/null || true)"
        if [[ -n "$models_json" ]] && jq -e '.data' >/dev/null 2>&1 <<<"$models_json"; then
            local count
            count="$(jq '.data | length' <<<"$models_json")"
            if (( count == 0 )); then
                printf '%s\n' "(no models in $MODELS_DIR)"
                return 0
            fi
            while IFS=$'\t' read -r id status; do
                local_file="$(resolve_local_gguf_for_id "$id" || true)"
                if [[ -n "$local_file" ]]; then
                    size_bytes="$(file_size_bytes "$local_file")"
                    size_str="$(format_bytes "$size_bytes")"
                else
                    size_str="-"
                fi
                printf '%-*s %-9s %9s\n' "$id_w" "$(truncate_to_width "$id" "$id_w")" "$(truncate_to_width "$status" 9)" "$size_str"
            done < <(jq -r '.data[] | "\(.id)\t\(.status.value // .status // "unknown")"' <<<"$models_json")
            return 0
        fi
    fi

    local files=()
    while IFS= read -r local_file; do
        [[ -n "$local_file" ]] && files+=("$local_file")
    done < <(list_local_gguf_files)

    if (( ${#files[@]} == 0 )); then
        printf '%s\n' "(no .gguf models in $MODELS_DIR)"
        return 0
    fi

    for local_file in "${files[@]}"; do
        id="${local_file#"$MODELS_DIR"/}"
        size_bytes="$(file_size_bytes "$local_file")"
        size_str="$(format_bytes "$size_bytes")"
        printf '%-*s %-9s %9s\n' "$id_w" "$(truncate_to_width "$id" "$id_w")" "stopped" "$size_str"
    done
}

cmd_models() {
    resolve_effective_config client
    if ! command -v jq >/dev/null 2>&1; then
        log_error "'jq' is required. Run './${SCRIPT_NAME} setup' first."
        exit 1
    fi
    print_models_table
}

require_running_router() {
    if ! is_router_running; then
        log_error "llama-server router is not running. Start it with './${SCRIPT_NAME} up' or './${SCRIPT_NAME} start'."
        exit 1
    fi
}

# Resolves exact ID, unique partial match, or interactive menu from live /models
# When allow_back=1 and user enters 0/b/q, returns 2.
resolve_live_model_id() {
    local query="${1:-}"
    local allow_back="${2:-0}"
    local models_json
    models_json="$(api_get "/models")"

    local ids=()
    local statuses=()
    local id status
    while IFS=$'\t' read -r id status; do
        [[ -n "$id" ]] || continue
        ids+=("$id")
        statuses+=("$status")
    done < <(jq -r '.data[]? | "\(.id)\t\(.status.value // .status // "unknown")"' <<<"$models_json")

    if (( ${#ids[@]} == 0 )); then
        log_error "No models discovered by the router in $MODELS_DIR."
        exit 1
    fi

    if [[ -z "$query" ]]; then
        if [[ ! -t 0 ]]; then
            log_error "Model ID argument is required in non-interactive mode."
            exit 1
        fi
        {
            ui_header "Discovered Models"
            local i w max_id
            w="$(ui_rule_width)"
            max_id=$(( w - 18 ))
            (( max_id < 16 )) && max_id=16
            for (( i = 0; i < ${#ids[@]}; i++ )); do
                printf '  %2d) %-*s [%s]\n' "$((i + 1))" "$max_id" "$(truncate_to_width "${ids[$i]}" "$max_id")" "${statuses[$i]}"
            done
            if [[ "$allow_back" == "1" ]]; then
                printf '   0) Back / Cancel\n'
            fi
            ui_footer
        } >&2
        local choice=""
        local range="1-${#ids[@]}"
        [[ "$allow_back" == "1" ]] && range="0-${#ids[@]}"
        while true; do
            if ! read -r -p "Model [${range}]: " choice; then
                printf '\n' >&2
                return 2
            fi
            if [[ "$allow_back" == "1" ]] && [[ "${choice,,}" =~ ^(0|b|back|q|quit)$ ]]; then
                return 2
            fi
            if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#ids[@]} )); then
                echo "${ids[$((choice - 1))]}"
                return 0
            fi
            printf 'Enter %s.\n' "$range" >&2
        done
    fi

    # 1) Exact match
    for id in "${ids[@]}"; do
        if [[ "$id" == "$query" ]]; then
            echo "$id"
            return 0
        fi
    done

    # 2) Case-insensitive unique substring match
    local q_lower="${query,,}"
    local matches=()
    for id in "${ids[@]}"; do
        if [[ "${id,,}" == *"$q_lower"* ]]; then
            matches+=("$id")
        fi
    done

    if (( ${#matches[@]} == 1 )); then
        echo "${matches[0]}"
        return 0
    elif (( ${#matches[@]} > 1 )); then
        log_error "Ambiguous model pattern '$query' matched multiple models:"
        printf '  - %s\n' "${matches[@]}" >&2
        exit 1
    fi

    log_error "No discovered model matched '$query'. Available models:"
    printf '  - %s\n' "${ids[@]}" >&2
    exit 1
}

wait_for_model_loaded() {
    local target_id="$1"
    local attempts=180
    local i status
    for (( i = 0; i < attempts; i++ )); do
        status="$(api_get "/models" | jq -r --arg id "$target_id" '.data[]? | select(.id == $id) | (.status.value // .status // "")' 2>/dev/null || true)"
        if [[ "$status" == "loaded" ]]; then
            return 0
        fi
        if [[ "$status" == "unloaded" ]]; then
            return 1
        fi
        sleep 0.5
    done
    return 2
}

cmd_load() {
    resolve_effective_config client
    require_running_router

    local query="${POSITIONAL_ARGS[0]:-}"
    local model_id="" rc=0
    if [[ -z "$query" ]] && [[ -t 0 ]]; then
        model_id="$(resolve_live_model_id "" 1)" || rc=$?
        if (( rc != 0 )) || [[ -z "$model_id" ]]; then
            return 0
        fi
    else
        model_id="$(resolve_live_model_id "$query" 0)"
    fi

    local target_model="$model_id"
    local chosen_profile="$PROFILE"
    local mm_changed="0"
    local did_restart="0"
    local did_reload="0"

    if [[ -n "$chosen_profile" ]]; then
        if ! profile_exists "$chosen_profile"; then
            log_error "Unknown profile '$chosen_profile'. Run './${SCRIPT_NAME} profile list' to view profiles."
            exit 1
        fi
    elif [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
        local cur_prof
        cur_prof="$(get_section_profile_tag "$target_model")"
        while true; do
            ui_header "Model Profile" "$(truncate_to_width "$target_model" 36) (cur: ${cur_prof:-default})"
            ui_menu_item "1" "Keep current / server [default]"
            ui_menu_item "2" "Choose & apply profile"
            ui_menu_item "3" "Compose custom profile & apply"
            ui_menu_item "0" "Back / Cancel load"
            ui_footer
            local p_opt=""
            if ! read -r -p "Option [0-3, def 1]: " p_opt; then
                printf '\n'
                return 0
            fi
            p_opt="${p_opt:-1}"
            case "${p_opt,,}" in
                1) break ;;
                2)
                    local prc=0
                    chosen_profile="$(prompt_select_profile "Profile for '$(truncate_to_width "$target_model" 20)'" 1)" || prc=$?
                    if (( prc != 0 )) || [[ -z "$chosen_profile" ]]; then
                        continue
                    fi
                    break
                    ;;
                3)
                    local crc=0
                    run_profile_composer "" "" "0" || crc=$?
                    if (( crc != 0 )) || [[ -z "$COMPOSER_RESULT_PROFILE" ]]; then
                        continue
                    fi
                    chosen_profile="$COMPOSER_RESULT_PROFILE"
                    break
                    ;;
                0|b|back|q|quit)
                    return 0
                    ;;
                *)
                    log_warn "Enter 0..3."
                    ;;
            esac
        done
    fi

    if [[ -n "$chosen_profile" ]]; then
        apply_profile_to_target "$chosen_profile" "$target_model"

        local live_status=""
        live_status="$(api_get "/models" | jq -r --arg id "$target_model" '.data[]? | select(.id == $id) | (.status.value // .status // "")' 2>/dev/null || true)"

        read_router_env
        if profile_requires_router_restart "$chosen_profile"; then
            if [[ "$ENVFILE_PRESET_ACTIVE" != "1" ]]; then
                log_warn "Running router was started before models.ini existed (without --models-preset)."
            else
                log_warn "Profile '${chosen_profile}' changes router-wide backend/GPU settings (active: ${ENVFILE_REQUESTED_BACKEND}/${ENVFILE_GPU_LAYERS:-auto}/no-cm=${ENVFILE_VK_DISABLE_COOPMAT:-0})."
            fi
            local do_restart="0"
            if [[ "$SUB_YES" == "1" ]]; then
                do_restart="1"
            elif [[ -t 0 ]]; then
                local r_ans=""
                read -r -p "Restart router now to apply '${chosen_profile}'? [Y/n]: " r_ans || true
                r_ans="${r_ans:-y}"
                [[ "${r_ans,,}" =~ ^(y|yes)$ ]] && do_restart="1"
            fi
            if [[ "$do_restart" == "1" ]]; then
                stop_router 1
                ensure_runtime_prereqs
                start_router
            else
                log_warn "Profile saved to $MODELS_INI_FILE (backend/GPU changes apply on next restart)."
            fi
        else
            if [[ "$live_status" == "loaded" || "$live_status" == "loading" ]]; then
                log_info "Unloading '${target_model}' so updated profile takes effect..."
                local upayload
                upayload="$(jq -nc --arg m "$target_model" '{model: $m}')"
                api_post_json "/models/unload" "$upayload" 30 >/dev/null || true
            fi
            reload_router_models || true
            did_reload="1"
        fi
        [[ "${do_restart:-0}" == "1" ]] && did_restart="1"
    fi

    # Optional per-load vision (mmproj) toggle when a projector exists locally
    local mm_info=""
    mm_info="$(resolve_available_mmproj_for_model "$target_model" || true)"
    if [[ -n "$mm_info" ]]; then
        local mm_state="${mm_info%%$'\t'*}"
        local mm_path="${mm_info#*$'\t'}"
        local mm_sz=""
        mm_sz="$(format_bytes "$(file_size_bytes "$mm_path")")"
        local want_vision=""
        if [[ "$SUB_MMPROJ_MODE" == "yes" ]]; then
            want_vision="1"
        elif [[ "$SUB_MMPROJ_MODE" == "no" ]]; then
            want_vision="0"
        elif [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
            local v_ans="" v_def="n" v_hint="[y/N]"
            if [[ "$mm_state" == "active" ]]; then
                v_def="y"
                v_hint="[Y/n]"
            fi
            read -r -p "Load vision projector (${mm_sz}) for '${target_model}'? ${v_hint}: " v_ans || true
            v_ans="${v_ans:-$v_def}"
            if [[ "${v_ans,,}" =~ ^(y|yes)$ ]]; then
                want_vision="1"
            else
                want_vision="0"
            fi
        else
            [[ "$mm_state" == "active" ]] && want_vision="1" || want_vision="0"
        fi

        if [[ "$want_vision" == "1" ]] && [[ "$mm_state" != "active" ]]; then
            set_models_ini_key "$target_model" "mmproj" "$mm_path"
            remove_models_ini_meta_comment "$target_model" "mmproj" || true
            mm_changed="1"
            log_info "Enabled vision for '${target_model}' (${mm_sz})."
        elif [[ "$want_vision" == "0" ]] && [[ "$mm_state" == "active" ]]; then
            set_models_ini_meta_comment "$target_model" "mmproj" "$mm_path"
            remove_models_ini_key "$target_model" "mmproj" || true
            mm_changed="1"
            log_info "Disabled vision for '${target_model}' (text-only load; projector kept at $(pretty_path "$mm_path"))."
        fi

        if [[ "$mm_changed" == "1" ]] && [[ "$did_restart" != "1" ]]; then
            read_router_env
            if [[ "$ENVFILE_PRESET_ACTIVE" != "1" ]]; then
                log_warn "Running router was started without --models-preset; restart required to apply vision change."
                local v_restart="0"
                if [[ "$SUB_YES" == "1" ]]; then
                    v_restart="1"
                elif [[ -t 0 ]]; then
                    local vr_ans=""
                    read -r -p "Restart router now to apply vision setting? [Y/n]: " vr_ans || true
                    vr_ans="${vr_ans:-y}"
                    [[ "${vr_ans,,}" =~ ^(y|yes)$ ]] && v_restart="1"
                fi
                if [[ "$v_restart" == "1" ]]; then
                    stop_router 1
                    ensure_runtime_prereqs
                    start_router
                fi
            else
                local cur_st=""
                cur_st="$(api_get "/models" | jq -r --arg id "$target_model" '.data[]? | select(.id == $id) | (.status.value // .status // "")' 2>/dev/null || true)"
                if [[ "$cur_st" == "loaded" || "$cur_st" == "loading" ]]; then
                    log_info "Unloading '${target_model}' so updated vision setting takes effect..."
                    local v_upayload
                    v_upayload="$(jq -nc --arg m "$target_model" '{model: $m}')"
                    api_post_json "/models/unload" "$v_upayload" 30 >/dev/null || true
                fi
                reload_router_models || true
            fi
        fi
    elif [[ "$SUB_MMPROJ_MODE" == "yes" ]]; then
        log_warn "No local vision projector found for '${target_model}'. Run './${SCRIPT_NAME} vision enable ${target_model}' first."
    fi

    log_info "Loading model '${model_id}' via POST /models/load (models-max=${MODELS_MAX})..."
    local payload resp http_code body
    payload="$(jq -nc --arg m "$model_id" '{model: $m}')"
    resp="$(api_post_json "/models/load" "$payload" 180)"
    http_code="${resp##*$'\n'}"
    body="${resp%$'\n'*}"

    if [[ ! "$http_code" =~ ^2[0-9]{2}$ ]]; then
        log_error "POST /models/load failed (HTTP $http_code): $body"
        exit 1
    fi

    local wait_rc=0
    wait_for_model_loaded "$model_id" || wait_rc=$?
    if (( wait_rc == 0 )); then
        log_success "Model '${model_id}' is now loaded."
    elif (( wait_rc == 2 )); then
        log_warn "Model '${model_id}' load requested; check './${SCRIPT_NAME} models' or './${SCRIPT_NAME} logs' if still loading."
    else
        log_error "Model '${model_id}' transitioned back to unloaded. Check './${SCRIPT_NAME} logs'."
        exit 1
    fi
}

cmd_unload() {
    resolve_effective_config client
    require_running_router

    if [[ "$SUB_UNLOAD_ALL" == "1" ]]; then
        local loaded_ids=()
        local id
        while IFS= read -r id; do
            [[ -n "$id" ]] && loaded_ids+=("$id")
        done < <(api_get "/models" | jq -r '.data[]? | select((.status.value // .status) == "loaded" or (.status.value // .status) == "loading") | .id')

        if (( ${#loaded_ids[@]} == 0 )); then
            log_info "No models are currently loaded."
            return 0
        fi

        local payload resp http_code body
        for id in "${loaded_ids[@]}"; do
            payload="$(jq -nc --arg m "$id" '{model: $m}')"
            resp="$(api_post_json "/models/unload" "$payload" 30)"
            http_code="${resp##*$'\n'}"
            body="${resp%$'\n'*}"
            if [[ "$http_code" =~ ^2[0-9]{2}$ ]]; then
                log_success "Unloaded model '${id}'."
            else
                log_error "Failed to unload '${id}' (HTTP $http_code): $body"
                exit 1
            fi
        done
        return 0
    fi

    local query="${POSITIONAL_ARGS[0]:-}"
    local model_id
    model_id="$(resolve_live_model_id "$query")"

    local payload resp http_code body
    payload="$(jq -nc --arg m "$model_id" '{model: $m}')"
    resp="$(api_post_json "/models/unload" "$payload" 30)"
    http_code="${resp##*$'\n'}"
    body="${resp%$'\n'*}"

    if [[ ! "$http_code" =~ ^2[0-9]{2}$ ]]; then
        log_error "POST /models/unload failed (HTTP $http_code): $body"
        exit 1
    fi
    log_success "Unloaded model '${model_id}'."
}

cmd_remove() {
    resolve_effective_config client
    init_workdir

    local query="${POSITIONAL_ARGS[0]:-}"
    local live_id=""
    local live_status=""
    local target_file=""
    local models_json=""
    local router_up="0"
    if is_router_running; then
        router_up="1"
        models_json="$(api_get "/models" 2>/dev/null || true)"
    fi

    if [[ -z "$query" ]]; then
        if [[ ! -t 0 ]]; then
            log_error "Missing required argument: ./${SCRIPT_NAME} remove <model-id>"
            exit 1
        fi

        local pick_types=()
        local pick_paths=()
        local pick_ids=()
        local pick_statuses=()
        local f rel sz st matched_id

        while IFS= read -r f; do
            [[ -n "$f" ]] || continue
            rel="${f#"$MODELS_DIR"/}"
            matched_id=""
            st=""
            if [[ "$router_up" == "1" ]] && [[ -n "$models_json" ]]; then
                matched_id="$(jq -r --arg stem "${rel%.gguf}" --arg base "$(basename "${rel%.gguf}")" '
                    .data[]? | select(.id == $stem or .id == $base) | .id
                ' <<<"$models_json" 2>/dev/null | head -n1 || true)"
                if [[ -n "$matched_id" ]]; then
                    st="$(jq -r --arg id "$matched_id" '
                        .data[]? | select(.id == $id) | (.status.value // .status // "")
                    ' <<<"$models_json" 2>/dev/null | head -n1 || true)"
                fi
            fi
            pick_types+=("gguf")
            pick_paths+=("$f")
            pick_ids+=("${matched_id:-${rel%.gguf}}")
            pick_statuses+=("${st:-}")
        done < <(list_local_gguf_files)

        while IFS= read -r f; do
            [[ -n "$f" ]] || continue
            pick_types+=("part")
            pick_paths+=("$f")
            pick_ids+=("${f#"$MODELS_DIR"/}")
            pick_statuses+=("partial")
        done < <(list_partial_downloads)

        if (( ${#pick_paths[@]} == 0 )); then
            log_info "No downloaded models or partial downloads found in $MODELS_DIR."
            return 0
        fi

        ui_header "Remove Model / Cleanup" "$(pretty_path "$MODELS_DIR")"
        local idx
        for (( idx = 0; idx < ${#pick_paths[@]}; idx++ )); do
            rel="${pick_paths[$idx]#"$MODELS_DIR"/}"
            sz="$(format_bytes "$(file_size_bytes "${pick_paths[$idx]}")")"
            local note="$sz"
            if [[ -n "${pick_statuses[$idx]}" ]]; then
                note="${sz} · ${pick_statuses[$idx]}"
            fi
            ui_menu_item "$((idx + 1))" "$rel" "$note"
        done
        ui_menu_item "0" "Cancel"
        ui_footer

        local pick=""
        while true; do
            read -r -p "Select item to delete [0-${#pick_paths[@]}, def 0]: " pick || true
            pick="${pick:-0}"
            if [[ "$pick" == "0" || "${pick,,}" == "q" || "${pick,,}" == "b" || "${pick,,}" == "back" ]]; then
                log_info "Removal cancelled."
                return 0
            fi
            if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= ${#pick_paths[@]} )); then
                break
            fi
            printf 'Please enter a number between 0 and %d.\n' "${#pick_paths[@]}" >&2
        done

        local sel_idx=$(( pick - 1 ))
        target_file="${pick_paths[$sel_idx]}"
        if [[ "${pick_types[$sel_idx]}" == "part" ]]; then
            local abs_models_p abs_part
            abs_models_p="$(cd "$MODELS_DIR" && pwd -P)"
            abs_part="$(cd "$(dirname "$target_file")" && pwd -P)/$(basename "$target_file")"
            if [[ "$abs_part" != "${abs_models_p}/"* ]]; then
                log_error "Refusing to delete file outside $MODELS_DIR: $abs_part"
                exit 1
            fi
            local part_sz
            part_sz="$(format_bytes "$(file_size_bytes "$abs_part")")"
            if ! confirm_action "Delete partial download '${abs_part}' (${part_sz})?"; then
                log_info "Removal cancelled."
                return 0
            fi
            rm -f "$abs_part"
            log_success "Removed partial download: $abs_part"
            return 0
        fi

        if [[ "$router_up" == "1" ]]; then
            live_id="${pick_ids[$sel_idx]}"
            live_status="${pick_statuses[$sel_idx]}"
        fi
    elif [[ "$router_up" == "1" ]]; then
        live_id="$(resolve_live_model_id "$query")"
        live_status="$(jq -r --arg id "$live_id" '.data[]? | select(.id == $id) | (.status.value // .status // "")' <<<"$models_json")"

        # Try extracting exact model path from preset or args first, then fallback to models/ filename
        local inferred_path
        inferred_path="$(jq -r --arg id "$live_id" '
            .data[]? | select(.id == $id) | .status.preset // ""
        ' <<<"$models_json" | sed -n 's/^[[:space:]]*model[[:space:]]*=[[:space:]]*//p' | head -n1 | sed 's/[[:space:]]*$//' | tr -d '"' | tr -d "'")"
        if [[ -z "$inferred_path" ]]; then
            inferred_path="$(jq -r --arg id "$live_id" '
                (.data[]? | select(.id == $id) | .status.args // []) as $args
                | [range(0; ($args | length) - 1) | select($args[.] == "-m" or $args[.] == "--model") | $args[. + 1]][0] // ""
            ' <<<"$models_json")"
        fi
        if [[ -n "$inferred_path" ]] && [[ -f "$inferred_path" ]]; then
            target_file="$inferred_path"
        else
            target_file="$(resolve_local_gguf_for_id "$live_id" || true)"
        fi
    else
        # Offline resolution against $MODELS_DIR
        local files=()
        local f
        while IFS= read -r f; do
            [[ -n "$f" ]] && files+=("$f")
        done < <(list_local_gguf_files)

        local matches=()
        local q_lower="${query,,}"
        for f in "${files[@]}"; do
            local rel="${f#"$MODELS_DIR"/}"
            if [[ "$rel" == "$query" ]] || [[ "${rel%.gguf}" == "$query" ]]; then
                matches=("$f")
                break
            elif [[ "${rel,,}" == *"$q_lower"* ]]; then
                matches+=("$f")
            fi
        done

        if (( ${#matches[@]} == 0 )); then
            # Allow removing a partial download directly by name/substring too
            local pmatches=()
            while IFS= read -r f; do
                [[ -n "$f" ]] || continue
                local prel="${f#"$MODELS_DIR"/}"
                if [[ "$prel" == "$query" ]] || [[ "${prel%.part}" == "$query" ]]; then
                    pmatches=("$f")
                    break
                elif [[ "${prel,,}" == *"$q_lower"* ]]; then
                    pmatches+=("$f")
                fi
            done < <(list_partial_downloads)

            if (( ${#pmatches[@]} == 1 )); then
                local abs_models_pm abs_pm
                abs_models_pm="$(cd "$MODELS_DIR" && pwd -P)"
                abs_pm="$(cd "$(dirname "${pmatches[0]}")" && pwd -P)/$(basename "${pmatches[0]}")"
                if [[ "$abs_pm" != "${abs_models_pm}/"* ]]; then
                    log_error "Refusing to delete file outside $MODELS_DIR: $abs_pm"
                    exit 1
                fi
                local pm_sz
                pm_sz="$(format_bytes "$(file_size_bytes "$abs_pm")")"
                if ! confirm_action "Delete partial download '${abs_pm}' (${pm_sz})?"; then
                    log_info "Removal cancelled."
                    return 0
                fi
                rm -f "$abs_pm"
                log_success "Removed partial download: $abs_pm"
                return 0
            elif (( ${#pmatches[@]} > 1 )); then
                log_error "Ambiguous pattern '$query' matched multiple partial downloads:"
                printf '  - %s\n' "${pmatches[@]}" >&2
                exit 1
            fi

            log_error "No local GGUF file matched '$query' in $MODELS_DIR."
            exit 1
        elif (( ${#matches[@]} > 1 )); then
            log_error "Ambiguous pattern '$query' matched multiple local files:"
            printf '  - %s\n' "${matches[@]}" >&2
            exit 1
        fi
        target_file="${matches[0]}"
    fi

    if [[ -z "$target_file" ]] || [[ ! -f "$target_file" ]]; then
        log_error "Could not locate local .gguf file for '${live_id:-$query}' inside $MODELS_DIR."
        exit 1
    fi

    local abs_models abs_target
    abs_models="$(cd "$MODELS_DIR" && pwd -P)"
    abs_target="$(cd "$(dirname "$target_file")" && pwd -P)/$(basename "$target_file")"
    if [[ "$abs_target" != "${abs_models}/"* ]]; then
        log_error "Refusing to delete file outside $MODELS_DIR: $abs_target"
        exit 1
    fi

    local size_str
    size_str="$(format_bytes "$(file_size_bytes "$abs_target")")"
    if ! confirm_action "Delete '${abs_target}' (${size_str})?"; then
        log_info "Removal cancelled."
        return 0
    fi

    if [[ "$router_up" == "1" ]] && [[ -n "$live_id" ]] && [[ "$live_status" == "loaded" || "$live_status" == "loading" ]]; then
        log_info "Unloading '${live_id}' before removal..."
        local payload resp http_code
        payload="$(jq -nc --arg m "$live_id" '{model: $m}')"
        resp="$(api_post_json "/models/unload" "$payload" 30)"
        http_code="${resp##*$'\n'}"
        if [[ ! "$http_code" =~ ^2[0-9]{2}$ ]]; then
            log_warn "Unload returned HTTP $http_code; continuing removal."
        fi
    fi

    rm -f "$abs_target"
    log_success "Removed model file: $abs_target"

    # Clean up matching leftover .part download if present
    local matching_part="${abs_target}.part"
    if [[ -f "$matching_part" ]]; then
        local part_bytes_str
        part_bytes_str="$(format_bytes "$(file_size_bytes "$matching_part")")"
        if confirm_action "Also delete matching partial download '${matching_part}' (${part_bytes_str})?"; then
            rm -f "$matching_part"
            log_success "Removed partial download: $matching_part"
        fi
    fi

    # Clean up linked mmproj vision projector (if any) and stale models.ini section
    local rel_stem base_stem cand
    rel_stem="${abs_target#"$abs_models"/}"
    rel_stem="${rel_stem%.gguf}"
    base_stem="$(basename "$rel_stem")"

    local linked_mmproj=""
    for cand in "${live_id:-}" "$rel_stem" "$base_stem"; do
        [[ -n "$cand" && "$cand" != "*" ]] || continue
        linked_mmproj="$(get_models_ini_key "$cand" "mmproj" 2>/dev/null || true)"
        [[ -n "$linked_mmproj" ]] && break
        linked_mmproj="$(get_models_ini_meta_comment "$cand" "mmproj" 2>/dev/null || true)"
        [[ -n "$linked_mmproj" ]] && break
    done
    if [[ -z "$linked_mmproj" ]] && [[ -f "${MMPROJ_DIR}/${base_stem}-mmproj.gguf" ]]; then
        linked_mmproj="${MMPROJ_DIR}/${base_stem}-mmproj.gguf"
    fi
    if [[ -n "$linked_mmproj" ]] && [[ -f "$linked_mmproj" ]]; then
        local abs_mm_dir abs_mm
        abs_mm_dir="$(mkdir -p "$MMPROJ_DIR" && cd "$MMPROJ_DIR" && pwd -P)"
        abs_mm="$(cd "$(dirname "$linked_mmproj")" && pwd -P)/$(basename "$linked_mmproj")"
        if [[ "$abs_mm" == "${abs_mm_dir}/"* ]]; then
            local mm_sz_s
            mm_sz_s="$(format_bytes "$(file_size_bytes "$abs_mm")")"
            if confirm_action "Also delete linked vision projector '${abs_mm}' (${mm_sz_s})?"; then
                rm -f "$abs_mm" "${abs_mm}.part"
                log_success "Removed vision projector: $abs_mm"
            fi
        fi
    fi

    if [[ -f "$MODELS_INI_FILE" ]] && [[ -s "$MODELS_INI_FILE" ]]; then
        local seen_secs=()
        for cand in "${live_id:-}" "$rel_stem" "$base_stem"; do
            [[ -n "$cand" && "$cand" != "*" ]] || continue
            local dup="0" s
            for s in ${seen_secs[@]+"${seen_secs[@]}"}; do
                [[ "$s" == "$cand" ]] && dup="1"
            done
            [[ "$dup" == "1" ]] && continue
            seen_secs+=("$cand")
            if grep -qxF "[${cand}]" "$MODELS_INI_FILE" 2>/dev/null; then
                if confirm_action "Also remove stale [${cand}] preset from $(pretty_path "$MODELS_INI_FILE")?"; then
                    if remove_models_ini_section "$cand"; then
                        log_success "Removed [${cand}] section from $MODELS_INI_FILE"
                    fi
                fi
            fi
        done
    fi

    if [[ "$router_up" == "1" ]]; then
        reload_router_models || true
    else
        generate_pi_snippet
    fi
}

cmd_rescan() {
    resolve_effective_config client
    require_running_router
    reload_router_models
    log_success "Router rescan complete."
}

cmd_test_tools() {
    resolve_effective_config client
    require_running_router

    local query="${POSITIONAL_ARGS[0]:-}"
    local target_model=""

    if [[ -n "$query" ]]; then
        target_model="$(resolve_live_model_id "$query")"
    else
        local models_json
        models_json="$(api_get "/models")"
        target_model="$(jq -r '
            ([.data[]? | select((.status.value // .status) == "loaded") | .id][0])
            // (.data[0].id // "")
        ' <<<"$models_json")"
        if [[ -z "$target_model" ]]; then
            log_error "No discovered models available to test. Pull a model first with './${SCRIPT_NAME} pull'."
            exit 1
        fi
    fi

    log_info "Testing OpenAI tool calling against model '${target_model}'..."
    local payload resp http_code body
    payload="$(jq -nc --arg m "$target_model" '{
        model: $m,
        messages: [
            {role: "user", content: "Check the weather in Tokyo in celsius using the get_weather tool."}
        ],
        tools: [
            {
                type: "function",
                function: {
                    name: "get_weather",
                    description: "Get the current weather for a city.",
                    parameters: {
                        type: "object",
                        properties: {
                            location: {type: "string", description: "City name"},
                            unit: {type: "string", enum: ["celsius", "fahrenheit"]}
                        },
                        required: ["location"]
                    }
                }
            }
        ],
        tool_choice: "auto",
        max_tokens: 128,
        temperature: 0
    }')"

    local curl_rc=0
    resp="$(api_post_json "/v1/chat/completions" "$payload" 180)" || curl_rc=$?

    if (( curl_rc != 0 )); then
        log_error "Request to /v1/chat/completions failed (curl exit $curl_rc)."
        if [[ "$ACTIVE_BACKEND" == "vulkan" ]]; then
            log_warn "Active backend is Vulkan (${ACTIVE_DEVICE}). On Adreno, try: ./${SCRIPT_NAME} restart --backend vulkan --ubatch-size 128 --vk-disable-int-dot (or --vk-disable-f16, or --backend cpu)."
        elif [[ "$ACTIVE_BACKEND" == "opencl" ]]; then
            log_warn "Active backend is OpenCL${REQUESTED_BACKEND:+ (requested: $REQUESTED_BACKEND)}. Retry with: ./${SCRIPT_NAME} restart --backend cpu"
        fi
        exit 1
    fi

    http_code="${resp##*$'\n'}"
    body="${resp%$'\n'*}"

    if [[ "$http_code" != "200" ]]; then
        log_error "Tool-calling test failed with HTTP $http_code: $body"
        if [[ "$ACTIVE_BACKEND" == "vulkan" ]]; then
            log_warn "Active backend is Vulkan (${ACTIVE_DEVICE}). On Adreno, try: ./${SCRIPT_NAME} restart --backend vulkan --ubatch-size 128 --vk-disable-int-dot (or --vk-disable-f16)."
        elif [[ "$ACTIVE_BACKEND" == "opencl" ]]; then
            log_warn "Active backend is OpenCL${REQUESTED_BACKEND:+ (requested: $REQUESTED_BACKEND)}. Retry with: ./${SCRIPT_NAME} restart --backend cpu"
        fi
        exit 1
    fi

    if ! jq -e '.choices[0].message' >/dev/null 2>&1 <<<"$body"; then
        log_error "Unexpected JSON response (missing choices[0].message): $body"
        if [[ "$ACTIVE_BACKEND" == "vulkan" ]]; then
            log_warn "Active backend is Vulkan (${ACTIVE_DEVICE}). On Adreno, try: ./${SCRIPT_NAME} restart --backend vulkan --ubatch-size 128 --vk-disable-int-dot (or --vk-disable-f16)."
        elif [[ "$ACTIVE_BACKEND" == "opencl" ]]; then
            log_warn "Active backend is OpenCL${REQUESTED_BACKEND:+ (requested: $REQUESTED_BACKEND)}. Retry with: ./${SCRIPT_NAME} restart --backend cpu"
        fi
        exit 1
    fi

    local tool_calls_count finish_reason
    tool_calls_count="$(jq -r '.choices[0].message.tool_calls // [] | length' <<<"$body")"
    finish_reason="$(jq -r '.choices[0].finish_reason // "unknown"' <<<"$body")"
    log_success "HTTP 200 OK from '${target_model}' (finish_reason=${finish_reason}, tool_calls=${tool_calls_count})."
}

# ------------------------------------------------------------------------------
# Profiles, models.ini Presets & Wizard Profile Composer
# ------------------------------------------------------------------------------
declare -A PROF_MAP=()
COMPOSER_RESULT_PROFILE=""

PROFILE_KEYS_ORDER=(
    backend
    gpu-layers
    vk-disable-coopmat
    vk-disable-int-dot
    vk-disable-f16
    ctx-size
    parallel
    batch-size
    ubatch-size
    reasoning-budget
    reasoning-format
    reasoning-preserve
    temp
    top-p
    min-p
    top-k
    repeat-penalty
    flash-attn
    cache-type-k
    cache-type-v
    sleep-idle-seconds
    load-on-startup
    stop-timeout
    jinja
)

# Router-wide script-managed keys stored in config/profiles/*.ini but NOT emitted
# as raw keys into config/models.ini (where llama-server expects child CLI flags).
is_script_only_profile_key() {
    case "$1" in
        backend|gpu-layers|vk-disable-coopmat|vk-disable-int-dot|vk-disable-f16) return 0 ;;
        *) return 1 ;;
    esac
}

list_builtin_profiles() {
    printf '%s\n' "mobile-balanced" "mobile-coding" "fast-chat" "deep-thinking"
}

is_builtin_profile() {
    case "$1" in
        mobile-balanced|mobile-coding|fast-chat|deep-thinking) return 0 ;;
        *) return 1 ;;
    esac
}

builtin_profile_desc() {
    case "$1" in
        mobile-balanced) echo "Balanced daily mobile baseline (temp 0.6, budget 1024)" ;;
        mobile-coding)   echo "Code & tools: low temp 0.2, budget 1024, ctx 16384" ;;
        fast-chat)       echo "Fast chat: thinking off (0), ctx 8192, 300s idle" ;;
        deep-thinking)   echo "Deep thinking: budget 4096, trace kept, ctx 16384" ;;
        *)               echo "Custom saved profile" ;;
    esac
}

emit_builtin_profile() {
    local name="$1"
    # Shared baseline mobile-balanced defaults
    cat <<'EOF'
backend = auto
gpu-layers = auto
vk-disable-coopmat = false
vk-disable-int-dot = false
vk-disable-f16 = false
ctx-size = 16384
parallel = 1
batch-size = 1024
ubatch-size = 512
reasoning-budget = 1024
reasoning-format = auto
reasoning-preserve = true
temp = 0.6
top-p = 0.95
min-p = 0.05
top-k = 40
repeat-penalty = 1.05
flash-attn = auto
cache-type-k = f16
cache-type-v = f16
sleep-idle-seconds = -1
load-on-startup = false
stop-timeout = 10
jinja = true
EOF
    case "$name" in
        mobile-coding)
            cat <<'EOF'
temp = 0.2
reasoning-budget = 1024
repeat-penalty = 1.05
EOF
            ;;
        fast-chat)
            cat <<'EOF'
ctx-size = 8192
reasoning-budget = 0
reasoning-preserve = false
temp = 0.7
sleep-idle-seconds = 300
EOF
            ;;
        deep-thinking)
            cat <<'EOF'
reasoning-budget = 4096
reasoning-preserve = true
temp = 0.6
repeat-penalty = 1.0
EOF
            ;;
        scratch)
            cat <<'EOF'
backend = auto
gpu-layers = auto
vk-disable-coopmat = false
vk-disable-int-dot = false
vk-disable-f16 = false
ctx-size = 16384
parallel = 1
batch-size = 2048
ubatch-size = 512
reasoning-budget = -1
reasoning-format = auto
reasoning-preserve = true
temp = 0.8
top-p = 0.95
min-p = 0.05
top-k = 40
repeat-penalty = 1.0
flash-attn = auto
cache-type-k = f16
cache-type-v = f16
sleep-idle-seconds = -1
load-on-startup = false
stop-timeout = 10
jinja = true
EOF
            ;;
    esac
}

list_custom_profiles() {
    [[ -d "$PROFILES_DIR" ]] || return 0
    local f
    for f in "$PROFILES_DIR/"*.ini; do
        [[ -f "$f" ]] || continue
        basename "$f" .ini
    done | sort
}

profile_exists() {
    local name="$1"
    [[ -n "$name" ]] || return 1
    is_builtin_profile "$name" && return 0
    [[ -f "$PROFILES_DIR/${name}.ini" ]]
}

normalize_ini_bool() {
    local b
    b="$(normalize_bool "$1")"
    if [[ "$b" == "1" ]]; then
        echo "true"
    else
        echo "false"
    fi
}

load_profile_into_map() {
    local name="$1"
    PROF_MAP=()

    # Seed baseline first
    local line key val
    while IFS='=' read -r key val; do
        key="${key//[[:space:]]/}"
        val="$(printf '%s' "$val" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [[ -n "$key" ]] && PROF_MAP["$key"]="$val"
    done < <(emit_builtin_profile "mobile-balanced")

    if [[ "$name" == "scratch" ]]; then
        while IFS='=' read -r key val; do
            key="${key//[[:space:]]/}"
            val="$(printf '%s' "$val" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            [[ -n "$key" ]] && PROF_MAP["$key"]="$val"
        done < <(emit_builtin_profile "scratch")
        return 0
    fi

    if is_builtin_profile "$name"; then
        while IFS='=' read -r key val; do
            key="${key//[[:space:]]/}"
            val="$(printf '%s' "$val" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            [[ -n "$key" ]] && PROF_MAP["$key"]="$val"
        done < <(emit_builtin_profile "$name")
        return 0
    fi

    local pfile="$PROFILES_DIR/${name}.ini"
    if [[ ! -f "$pfile" ]]; then
        log_error "Profile not found: '$name'"
        return 1
    fi

    while IFS= read -r line; do
        line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [[ -z "$line" || "$line" == \#* || "$line" == \;* || "$line" == \[* ]] && continue
        [[ "$line" == *"="* ]] || continue
        key="${line%%=*}"
        val="${line#*=}"
        key="${key//[[:space:]]/}"
        val="$(printf '%s' "$val" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [[ -n "$key" ]] && PROF_MAP["$key"]="$val"
    done < "$pfile"
}

save_profile_map_to_file() {
    local name="$1"
    init_workdir
    local pfile="$PROFILES_DIR/${name}.ini"
    local tmp_p="${pfile}.tmp.$$"
    {
        printf '# llama-termux profile: %s\n' "$name"
        local k
        for k in "${PROFILE_KEYS_ORDER[@]}"; do
            if [[ -n "${PROF_MAP[$k]+x}" ]]; then
                printf '%s = %s\n' "$k" "${PROF_MAP[$k]}"
            fi
        done
    } > "$tmp_p"
    mv -f "$tmp_p" "$pfile"
    log_success "Saved profile '${name}' at: $pfile"
}

get_models_ini_key() {
    local section="$1"
    local key="$2"
    [[ -f "$MODELS_INI_FILE" ]] || return 0
    awk -v target="[${section}]" -v want="$key" '
        BEGIN { in_sec=0 }
        {
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                in_sec = (line == target);
                next;
            }
            if (!in_sec || line == "" || substr(line, 1, 1) == "#") next;
            eq = index(line, "=");
            if (eq > 0) {
                k = substr(line, 1, eq - 1);
                v = substr(line, eq + 1);
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", k);
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v);
                if (k == want) {
                    print v;
                    exit;
                }
            }
        }
    ' "$MODELS_INI_FILE" 2>/dev/null || true
}

set_models_ini_key() {
    local section_name="$1"
    local key="$2"
    local val="$3"
    init_workdir

    local tmp_ini="${MODELS_INI_FILE}.key.$$"
    if [[ ! -f "$MODELS_INI_FILE" ]] || [[ ! -s "$MODELS_INI_FILE" ]]; then
        {
            printf '[*]\n'
            printf 'ctx-size = %s\n' "$CTX"
            printf 'jinja = true\n'
            if [[ "$section_name" != "*" ]]; then
                printf '\n[%s]\n' "$section_name"
            fi
            printf '%s = %s\n' "$key" "$val"
        } > "$tmp_ini"
        mv -f "$tmp_ini" "$MODELS_INI_FILE"
        return 0
    fi

    awk -v target="[${section_name}]" -v want="$key" -v newval="$val" '
        BEGIN { in_sec=0; found_sec=0; replaced=0 }
        {
            raw=$0;
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                if (in_sec && !replaced) {
                    print want " = " newval;
                    replaced=1;
                }
                in_sec = (line == target);
                if (in_sec) found_sec=1;
                print raw;
                next;
            }
            if (in_sec && line != "" && substr(line, 1, 1) != "#") {
                eq = index(line, "=");
                if (eq > 0) {
                    k = substr(line, 1, eq - 1);
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", k);
                    if (k == want) {
                        print want " = " newval;
                        replaced=1;
                        next;
                    }
                }
            }
            print raw;
        }
        END {
            if (in_sec && !replaced) {
                print want " = " newval;
            } else if (!found_sec) {
                print "";
                print target;
                print want " = " newval;
            }
        }
    ' "$MODELS_INI_FILE" | awk 'NF { blank=0; print; next } { if (!blank) print; blank=1 }' > "$tmp_ini"
    mv -f "$tmp_ini" "$MODELS_INI_FILE"
}

remove_models_ini_key() {
    local section_name="$1"
    local key="$2"
    [[ -f "$MODELS_INI_FILE" && -s "$MODELS_INI_FILE" ]] || return 1

    local tmp_ini="${MODELS_INI_FILE}.rmkey.$$"
    awk -v target="[${section_name}]" -v want="$key" '
        BEGIN { in_sec=0 }
        {
            raw=$0;
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                in_sec = (line == target);
                print raw;
                next;
            }
            if (in_sec && line != "" && substr(line, 1, 1) != "#") {
                eq = index(line, "=");
                if (eq > 0) {
                    k = substr(line, 1, eq - 1);
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", k);
                    if (k == want) next;
                }
            }
            print raw;
        }
    ' "$MODELS_INI_FILE" > "$tmp_ini"
    mv -f "$tmp_ini" "$MODELS_INI_FILE"
    return 0
}

get_models_ini_meta_comment() {
    local section="$1"
    local tag="$2"
    [[ -f "$MODELS_INI_FILE" ]] || return 0
    awk -v target="[${section}]" -v want="@${tag}:" '
        BEGIN { in_sec=0 }
        {
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                in_sec = (line == target);
                next;
            }
            if (!in_sec || substr(line, 1, 1) != "#") next;
            sub(/^#[[:space:]]*/, "", line);
            if (index(line, want) == 1) {
                val = substr(line, length(want) + 1);
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", val);
                print val;
                exit;
            }
        }
    ' "$MODELS_INI_FILE" 2>/dev/null || true
}

set_models_ini_meta_comment() {
    local section_name="$1"
    local tag="$2"
    local val="$3"
    init_workdir

    local comment_line="# @${tag}: ${val}"
    local tmp_ini="${MODELS_INI_FILE}.meta.$$"
    if [[ ! -f "$MODELS_INI_FILE" ]] || [[ ! -s "$MODELS_INI_FILE" ]]; then
        {
            printf '[*]\n'
            printf 'ctx-size = %s\n' "$CTX"
            printf 'jinja = true\n'
            if [[ "$section_name" != "*" ]]; then
                printf '\n[%s]\n' "$section_name"
            fi
            printf '%s\n' "$comment_line"
        } > "$tmp_ini"
        mv -f "$tmp_ini" "$MODELS_INI_FILE"
        return 0
    fi

    awk -v target="[${section_name}]" -v want="@${tag}:" -v newline="$comment_line" '
        BEGIN { in_sec=0; found_sec=0; replaced=0 }
        {
            raw=$0;
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                if (in_sec && !replaced) {
                    print newline;
                    replaced=1;
                }
                in_sec = (line == target);
                if (in_sec) found_sec=1;
                print raw;
                next;
            }
            if (in_sec && substr(line, 1, 1) == "#") {
                tmp=line;
                sub(/^#[[:space:]]*/, "", tmp);
                if (index(tmp, want) == 1) {
                    print newline;
                    replaced=1;
                    next;
                }
            }
            print raw;
        }
        END {
            if (in_sec && !replaced) {
                print newline;
            } else if (!found_sec) {
                print "";
                print target;
                print newline;
            }
        }
    ' "$MODELS_INI_FILE" | awk 'NF { blank=0; print; next } { if (!blank) print; blank=1 }' > "$tmp_ini"
    mv -f "$tmp_ini" "$MODELS_INI_FILE"
}

remove_models_ini_meta_comment() {
    local section_name="$1"
    local tag="$2"
    [[ -f "$MODELS_INI_FILE" && -s "$MODELS_INI_FILE" ]] || return 1

    local tmp_ini="${MODELS_INI_FILE}.rmmeta.$$"
    awk -v target="[${section_name}]" -v want="@${tag}:" '
        BEGIN { in_sec=0 }
        {
            raw=$0;
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                in_sec = (line == target);
                print raw;
                next;
            }
            if (in_sec && substr(line, 1, 1) == "#") {
                tmp=line;
                sub(/^#[[:space:]]*/, "", tmp);
                if (index(tmp, want) == 1) next;
            }
            print raw;
        }
    ' "$MODELS_INI_FILE" > "$tmp_ini"
    mv -f "$tmp_ini" "$MODELS_INI_FILE"
    return 0
}

# Prints "<active|saved>\t<abs-path>" when a local projector exists for model_stem
resolve_available_mmproj_for_model() {
    local model_stem="$1"
    local base_stem
    base_stem="$(basename "${model_stem%.gguf}")"
    local stem_clean="${model_stem%.gguf}"
    local cand p

    for cand in "$stem_clean" "$base_stem"; do
        [[ -n "$cand" && "$cand" != "*" ]] || continue
        p="$(get_models_ini_key "$cand" "mmproj")"
        if [[ -n "$p" ]] && [[ -f "$p" ]]; then
            printf 'active\t%s\n' "$p"
            return 0
        fi
    done

    for cand in "$stem_clean" "$base_stem"; do
        [[ -n "$cand" && "$cand" != "*" ]] || continue
        p="$(get_models_ini_meta_comment "$cand" "mmproj")"
        if [[ -n "$p" ]] && [[ -f "$p" ]]; then
            printf 'saved\t%s\n' "$p"
            return 0
        fi
    done

    for cand in "$base_stem"; do
        p="${MMPROJ_DIR}/${cand}-mmproj.gguf"
        if [[ -f "$p" ]]; then
            printf 'saved\t%s\n' "$p"
            return 0
        fi
    done

    return 1
}

get_section_profile_tag() {
    local section="$1"
    [[ -f "$MODELS_INI_FILE" ]] || return 0
    awk -v target="[${section}]" '
        BEGIN { in_sec=0 }
        {
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                in_sec = (line == target);
                next;
            }
            if (in_sec && line ~ /^#[[:space:]]*@profile:[[:space:]]*/) {
                sub(/^#[[:space:]]*@profile:[[:space:]]*/, "", line);
                print line;
                exit;
            }
        }
    ' "$MODELS_INI_FILE" 2>/dev/null || true
}

upsert_models_ini_section() {
    local section_name="$1"
    local profile_name="$2"

    load_profile_into_map "$profile_name" || return 1
    init_workdir

    # Enforce Adreno OpenCL f16 KV cache rule
    if [[ "$ACTIVE_BACKEND" == "opencl" ]]; then
        if [[ "${PROF_MAP[cache-type-k]:-f16}" != "f16" ]]; then
            log_warn "OpenCL active: enforcing cache-type-k=f16 in models.ini (was '${PROF_MAP[cache-type-k]}')."
            PROF_MAP["cache-type-k"]="f16"
        fi
        if [[ "${PROF_MAP[cache-type-v]:-f16}" != "f16" ]]; then
            log_warn "OpenCL active: enforcing cache-type-v=f16 in models.ini (was '${PROF_MAP[cache-type-v]}')."
            PROF_MAP["cache-type-v"]="f16"
        fi
    fi

    # Preserve explicit --ctx / LLAMA_CTX when writing server-wide [*] defaults
    if [[ "$section_name" == "*" ]] && [[ -n "${CLI_CTX:-$ENV_CTX}" ]]; then
        PROF_MAP["ctx-size"]="$CTX"
    fi

    # Preserve existing vision/mmproj keys and saved @mmproj metadata when updating a per-model section
    local preserved_kv=()
    local saved_mmproj_meta=""
    if [[ "$section_name" != "*" ]]; then
        local pk pv
        for pk in mmproj mmproj-offload image-min-tokens image-max-tokens; do
            pv="$(get_models_ini_key "$section_name" "$pk")"
            if [[ -n "$pv" ]]; then
                preserved_kv+=("${pk} = ${pv}")
            fi
        done
        saved_mmproj_meta="$(get_models_ini_meta_comment "$section_name" "mmproj")"
    fi

    local new_sec_file="${MODELS_INI_FILE}.sec.$$"
    {
        printf '[%s]\n' "$section_name"
        printf '# @profile: %s\n' "$profile_name"
        if [[ -n "$saved_mmproj_meta" ]]; then
            printf '# @mmproj: %s\n' "$saved_mmproj_meta"
        fi
        if [[ -n "${PROF_MAP[backend]:-}" ]]; then
            printf '# @backend: %s\n' "${PROF_MAP[backend]}"
        fi
        if [[ -n "${PROF_MAP[gpu-layers]:-}" ]]; then
            printf '# @gpu-layers: %s\n' "${PROF_MAP[gpu-layers]}"
        fi
        if [[ -n "${PROF_MAP[vk-disable-coopmat]:-}" ]]; then
            printf '# @vk-disable-coopmat: %s\n' "${PROF_MAP[vk-disable-coopmat]}"
        fi
        if [[ -n "${PROF_MAP[vk-disable-int-dot]:-}" ]]; then
            printf '# @vk-disable-int-dot: %s\n' "${PROF_MAP[vk-disable-int-dot]}"
        fi
        if [[ -n "${PROF_MAP[vk-disable-f16]:-}" ]]; then
            printf '# @vk-disable-f16: %s\n' "${PROF_MAP[vk-disable-f16]}"
        fi
        local k
        for k in "${PROFILE_KEYS_ORDER[@]}"; do
            # Keep router-wide script-only keys out of llama-server --models-preset INI
            if is_script_only_profile_key "$k"; then
                continue
            fi
            # Never put load-on-startup in [*] (would preload every model in models/ at once)
            if [[ "$section_name" == "*" ]] && [[ "$k" == "load-on-startup" ]]; then
                continue
            fi
            if [[ "$section_name" != "*" ]] && [[ "$k" == "load-on-startup" ]] && [[ "${PROF_MAP[$k]:-false}" != "true" ]]; then
                continue
            fi
            if [[ -n "${PROF_MAP[$k]+x}" ]]; then
                printf '%s = %s\n' "$k" "${PROF_MAP[$k]}"
            fi
        done
        local pkv
        for pkv in ${preserved_kv[@]+"${preserved_kv[@]}"}; do
            printf '%s\n' "$pkv"
        done
        printf '\n'
    } > "$new_sec_file"

    local tmp_ini="${MODELS_INI_FILE}.tmp.$$"

    if [[ ! -f "$MODELS_INI_FILE" ]] || [[ ! -s "$MODELS_INI_FILE" ]]; then
        if [[ "$section_name" == "*" ]]; then
            mv -f "$new_sec_file" "$MODELS_INI_FILE"
        else
            {
                printf '[*]\n'
                printf 'ctx-size = %s\n' "$CTX"
                printf 'jinja = true\n\n'
                cat "$new_sec_file"
            } > "$tmp_ini"
            rm -f "$new_sec_file"
            mv -f "$tmp_ini" "$MODELS_INI_FILE"
        fi
        return 0
    fi

    local rest_file="${MODELS_INI_FILE}.rest.$$"
    awk -v target="[${section_name}]" '
        BEGIN { skip=0 }
        {
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                if (line == target) {
                    skip=1;
                    next;
                } else {
                    skip=0;
                }
            }
            if (!skip) print $0;
        }
    ' "$MODELS_INI_FILE" > "$rest_file"

    if [[ "$section_name" == "*" ]]; then
        {
            cat "$new_sec_file"
            cat "$rest_file"
        } | awk 'NF { blank=0; print; next } { if (!blank) print; blank=1 }' > "$tmp_ini"
    else
        local has_star="0"
        grep -qxF '[*]' "$rest_file" 2>/dev/null && has_star="1"
        {
            if [[ "$has_star" != "1" ]]; then
                printf '[*]\n'
                printf 'ctx-size = %s\n' "$CTX"
                printf 'jinja = true\n\n'
            fi
            cat "$rest_file"
            printf '\n'
            cat "$new_sec_file"
        } | awk 'NF { blank=0; print; next } { if (!blank) print; blank=1 }' > "$tmp_ini"
    fi

    rm -f "$new_sec_file" "$rest_file"
    mv -f "$tmp_ini" "$MODELS_INI_FILE"
}

remove_models_ini_section() {
    local section_name="$1"
    [[ -n "$section_name" && "$section_name" != "*" ]] || return 1
    [[ -f "$MODELS_INI_FILE" && -s "$MODELS_INI_FILE" ]] || return 1

    local tmp_ini="${MODELS_INI_FILE}.rm.$$"
    local removed_flag="${MODELS_INI_FILE}.rmflag.$$"
    rm -f "$removed_flag"

    awk -v target="[${section_name}]" -v flag="$removed_flag" '
        BEGIN { skip=0; found=0 }
        {
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                if (line == target) {
                    skip=1;
                    found=1;
                    next;
                } else {
                    skip=0;
                }
            }
            if (!skip) print $0;
        }
        END { if (found) print "1" > flag }
    ' "$MODELS_INI_FILE" | awk 'NF { blank=0; print; next } { if (!blank) print; blank=1 }' > "$tmp_ini"

    if [[ -f "$removed_flag" ]]; then
        rm -f "$removed_flag"
        mv -f "$tmp_ini" "$MODELS_INI_FILE"
        return 0
    fi
    rm -f "$tmp_ini" "$removed_flag"
    return 1
}

apply_models_ini_star_runtime_overrides() {
    [[ -f "$MODELS_INI_FILE" && -s "$MODELS_INI_FILE" ]] || return 0

    local key val
    while IFS=$'\t' read -r key val; do
        [[ -n "$key" ]] || continue
        case "$key" in
            backend)
                if [[ -z "${CLI_BACKEND:-$ENV_BACKEND}" ]] && validate_backend_value "$val"; then
                    REQUESTED_BACKEND="$val"
                fi
                ;;
            gpu-layers)
                if [[ -z "${CLI_GPU_LAYERS:-$ENV_GPU_LAYERS}" ]]; then
                    if [[ "$val" == "auto" ]]; then
                        GPU_LAYERS=""
                    elif validate_gpu_layers "$val"; then
                        GPU_LAYERS="$val"
                    fi
                fi
                ;;
            vk-disable-coopmat)
                if [[ -z "${CLI_VK_DISABLE_COOPMAT:-$ENV_VK_DISABLE_COOPMAT}" ]]; then
                    VK_DISABLE_COOPMAT="$(normalize_bool "$val")"
                fi
                ;;
            vk-disable-int-dot)
                if [[ -z "${CLI_VK_DISABLE_INT_DOT:-$ENV_VK_DISABLE_INT_DOT}" ]]; then
                    VK_DISABLE_INT_DOT="$(normalize_bool "$val")"
                fi
                ;;
            vk-disable-f16)
                if [[ -z "${CLI_VK_DISABLE_F16:-$ENV_VK_DISABLE_F16}" ]]; then
                    VK_DISABLE_F16="$(normalize_bool "$val")"
                fi
                ;;
        esac
    done < <(awk '
        BEGIN { in_sec=0 }
        {
            line=$0;
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line);
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                in_sec = (line == "[*]");
                next;
            }
            if (in_sec && line ~ /^#[[:space:]]*@(backend|gpu-layers|vk-disable-coopmat|vk-disable-int-dot|vk-disable-f16):[[:space:]]*/) {
                sub(/^#[[:space:]]*@/, "", line);
                idx = index(line, ":");
                k = substr(line, 1, idx - 1);
                v = substr(line, idx + 1);
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v);
                if (v != "") print k "\t" v;
            }
        }
    ' "$MODELS_INI_FILE" 2>/dev/null || true)

    validate_runtime_options
}

apply_profile_runtime_overrides() {
    local profile_name="$1"
    load_profile_into_map "$profile_name" || return 1

    if [[ -z "${CLI_BACKEND:-$ENV_BACKEND}" ]] && [[ -n "${PROF_MAP[backend]:-}" ]]; then
        if validate_backend_value "${PROF_MAP[backend]}"; then
            REQUESTED_BACKEND="${PROF_MAP[backend]}"
        fi
    fi
    if [[ -z "${CLI_GPU_LAYERS:-$ENV_GPU_LAYERS}" ]] && [[ -n "${PROF_MAP[gpu-layers]+x}" ]]; then
        local p_ngl="${PROF_MAP[gpu-layers]}"
        if [[ "$p_ngl" == "auto" ]]; then
            GPU_LAYERS=""
        elif validate_gpu_layers "$p_ngl"; then
            GPU_LAYERS="$p_ngl"
        fi
    fi
    if [[ -z "${CLI_VK_DISABLE_COOPMAT:-$ENV_VK_DISABLE_COOPMAT}" ]] && [[ -n "${PROF_MAP[vk-disable-coopmat]+x}" ]]; then
        VK_DISABLE_COOPMAT="$(normalize_bool "${PROF_MAP[vk-disable-coopmat]}")"
    fi
    if [[ -z "${CLI_VK_DISABLE_INT_DOT:-$ENV_VK_DISABLE_INT_DOT}" ]] && [[ -n "${PROF_MAP[vk-disable-int-dot]+x}" ]]; then
        VK_DISABLE_INT_DOT="$(normalize_bool "${PROF_MAP[vk-disable-int-dot]}")"
    fi
    if [[ -z "${CLI_VK_DISABLE_F16:-$ENV_VK_DISABLE_F16}" ]] && [[ -n "${PROF_MAP[vk-disable-f16]+x}" ]]; then
        VK_DISABLE_F16="$(normalize_bool "${PROF_MAP[vk-disable-f16]}")"
    fi
    validate_runtime_options
}

profile_requires_router_restart() {
    local profile_name="$1"
    read_router_env
    load_profile_into_map "$profile_name" || return 1

    if [[ "$ENVFILE_PRESET_ACTIVE" != "1" ]]; then
        return 0
    fi

    local p_backend="${PROF_MAP[backend]:-auto}"
    local p_ngl="${PROF_MAP[gpu-layers]:-auto}"
    local p_no_cm p_no_id p_no_f16
    p_no_cm="$(normalize_bool "${PROF_MAP[vk-disable-coopmat]:-false}")"
    p_no_id="$(normalize_bool "${PROF_MAP[vk-disable-int-dot]:-false}")"
    p_no_f16="$(normalize_bool "${PROF_MAP[vk-disable-f16]:-false}")"

    local desired_backend="${CLI_BACKEND:-${ENV_BACKEND:-$p_backend}}"
    local desired_ngl="${CLI_GPU_LAYERS:-${ENV_GPU_LAYERS:-$p_ngl}}"
    [[ "$desired_ngl" == "auto" ]] && desired_ngl=""
    local desired_no_cm desired_no_id desired_no_f16
    desired_no_cm="$(normalize_bool "${CLI_VK_DISABLE_COOPMAT:-${ENV_VK_DISABLE_COOPMAT:-$p_no_cm}}")"
    desired_no_id="$(normalize_bool "${CLI_VK_DISABLE_INT_DOT:-${ENV_VK_DISABLE_INT_DOT:-$p_no_id}}")"
    desired_no_f16="$(normalize_bool "${CLI_VK_DISABLE_F16:-${ENV_VK_DISABLE_F16:-$p_no_f16}}")"

    if [[ -n "$desired_backend" ]] && [[ "$desired_backend" != "$ENVFILE_REQUESTED_BACKEND" ]]; then
        return 0
    fi
    if [[ "$desired_ngl" != "$ENVFILE_GPU_LAYERS" ]]; then
        return 0
    fi
    if [[ "$desired_no_cm" != "${ENVFILE_VK_DISABLE_COOPMAT:-0}" ]]; then
        return 0
    fi
    if [[ "$desired_no_id" != "${ENVFILE_VK_DISABLE_INT_DOT:-0}" ]]; then
        return 0
    fi
    if [[ "$desired_no_f16" != "${ENVFILE_VK_DISABLE_F16:-0}" ]]; then
        return 0
    fi
    return 1
}

apply_profile_to_target() {
    local profile_name="$1"
    local target="${2:-*}"

    if ! profile_exists "$profile_name"; then
        log_error "Unknown profile '$profile_name'."
        exit 1
    fi

    upsert_models_ini_section "$target" "$profile_name"
    apply_profile_runtime_overrides "$profile_name"

    if [[ "$target" == "*" ]] && [[ -z "${CLI_CTX:-$ENV_CTX}" ]]; then
        if is_positive_int "${PROF_MAP[ctx-size]:-}"; then
            CTX="${PROF_MAP[ctx-size]}"
        fi
    fi

    if [[ "$target" == "*" ]]; then
        log_success "Applied profile '${profile_name}' as server-wide [*] default in $MODELS_INI_FILE"
    else
        log_success "Applied profile '${profile_name}' to [${target}] in $MODELS_INI_FILE"
    fi
}

print_profile_preview() {
    local title="${1:-Profile Settings}"
    local w
    w="$(ui_rule_width)"
    ui_header "$title"
    local k val
    for k in "${PROFILE_KEYS_ORDER[@]}"; do
        val="${PROF_MAP[$k]:-}"
        if (( w >= 38 )); then
            printf '  %-19s = %s\n' "$k" "$val"
        else
            printf '  %s\n    = %s\n' "$k" "$val"
        fi
    done
    ui_footer
}

prompt_select_profile() {
    local title="${1:-Select Profile}"
    local allow_back="${2:-0}"
    local names=()
    local descs=()
    local p

    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        names+=("$p")
        descs+=("$(builtin_profile_desc "$p")")
    done < <(list_builtin_profiles)

    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        names+=("$p")
        descs+=("Custom saved profile")
    done < <(list_custom_profiles)

    if [[ ! -t 0 ]]; then
        log_error "Interactive profile selection requires a terminal."
        return 1
    fi

    {
        ui_header "$title"
        local i
        for (( i = 0; i < ${#names[@]}; i++ )); do
            ui_menu_item "$((i + 1))" "${names[$i]}" "${descs[$i]}"
        done
        if [[ "$allow_back" == "1" ]]; then
            ui_menu_item "0" "Back / Cancel"
        fi
        ui_footer
    } >&2

    local choice=""
    local range="1-${#names[@]}"
    [[ "$allow_back" == "1" ]] && range="0-${#names[@]}"
    while true; do
        if ! read -r -p "Profile [${range}, def 1]: " choice; then
            printf '\n' >&2
            return 2
        fi
        choice="${choice:-1}"
        if [[ "$allow_back" == "1" ]] && [[ "${choice,,}" =~ ^(0|b|back|q|quit)$ ]]; then
            return 2
        fi
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#names[@]} )); then
            echo "${names[$((choice - 1))]}"
            return 0
        fi
        printf 'Enter %s.\n' "$range" >&2
    done
}

# Interactive single-field prompt for Profile Composer.
# Sets COMPOSER_DONE=1 on 'done' or COMPOSER_SKIP_GROUP=1 on 'skip'/'back'.
composer_prompt_field() {
    local key="$1"
    local title="$2"
    local desc="$3"
    local validator="$4"
    local hint="$5"
    local step_tag="${6:-}"
    local cur="${PROF_MAP[$key]:-}"
    local w
    w="$(ui_rule_width)"

    if [[ -n "$step_tag" ]]; then
        printf '\n%b[%s] %s%b\n' "${CYAN}${BOLD}" "$step_tag" "$title" "$NC"
    else
        printf '\n%b%s%b\n' "${CYAN}${BOLD}" "$title" "$NC"
    fi
    wrap_text "  " "Key: ${key} | Current: ${cur}" "$w" "$DIM"
    wrap_text "  " "$desc" "$w"
    if [[ -n "$hint" ]]; then
        printf '  %bOptions:%b\n' "$BOLD" "$NC"
        wrap_text "    " "$hint" "$w" "$DIM"
    fi
    wrap_text "  " "Enter=keep, 'skip'=menu, 'done'=save" "$w" "$DIM"

    local ans=""
    while true; do
        read -r -p "  Value [${cur}]: " ans || true
        if [[ -z "$ans" ]]; then
            return 0
        fi
        case "${ans,,}" in
            done)
                COMPOSER_DONE="1"
                return 0
                ;;
            skip|back|menu)
                COMPOSER_SKIP_GROUP="1"
                return 0
                ;;
        esac
        case "$validator" in
            pos_int)
                if is_positive_int "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: positive integer needed (e.g. 16384)." "$w" "$YELLOW" >&2
                ;;
            nonneg_int)
                if is_nonneg_int "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: expected 0 or positive integer." "$w" "$YELLOW" >&2
                ;;
            nonneg_float)
                if is_nonneg_float "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: expected number >= 0 (e.g. 0.6)." "$w" "$YELLOW" >&2
                ;;
            int_ge_neg1)
                if is_int_ge_neg1 "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: expected -1, 0, or positive integer." "$w" "$YELLOW" >&2
                ;;
            parallel)
                if [[ "$ans" == "-1" ]] || is_positive_int "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: expected -1 (auto) or integer >= 1." "$w" "$YELLOW" >&2
                ;;
            bool)
                case "${ans,,}" in
                    1|true|yes|y|on|0|false|no|n|off)
                        PROF_MAP["$key"]="$(normalize_ini_bool "$ans")"; return 0
                        ;;
                esac
                wrap_text "  " "Invalid: expected true or false." "$w" "$YELLOW" >&2
                ;;
            reasoning_fmt)
                if validate_reasoning_format "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: use auto, none, deepseek, or deepseek-legacy." "$w" "$YELLOW" >&2
                ;;
            flash_attn)
                if validate_flash_attn "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: expected auto, on, or off." "$w" "$YELLOW" >&2
                ;;
            kv_type)
                if validate_kv_cache_type "$ans"; then
                    if [[ "$ACTIVE_BACKEND" == "opencl" ]] && [[ "$ans" != "f16" ]]; then
                        log_warn "OpenCL active: f16 enforced on OpenCL; kept in profile for CPU/Vulkan."
                    fi
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: f32, f16, bf16, f8_e4m3, q8_0, q4_0, q4_1, iq4_nl, q5_0, q5_1." "$w" "$YELLOW" >&2
                ;;
            backend)
                if validate_backend_value "$ans"; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: expected auto, vulkan, opencl, or cpu." "$w" "$YELLOW" >&2
                ;;
            gpu_layers)
                if validate_gpu_layers "$ans" && [[ -n "$ans" ]]; then
                    PROF_MAP["$key"]="$ans"; return 0
                fi
                wrap_text "  " "Invalid: expected auto, all, 0, or positive integer." "$w" "$YELLOW" >&2
                ;;
        esac
    done
}

composer_edit_group() {
    local grp="$1"
    COMPOSER_DONE="0"
    COMPOSER_SKIP_GROUP="0"
    case "$grp" in
        1)
            ui_header "Group 1/5: Context & Batching"
            composer_prompt_field "ctx-size" "Context Window Size" \
                "Total token context (prompt, KV cache, and reply). Larger values need more RAM." \
                "pos_int" "8192-16384 mobile sweet spot; 32768+ for high-RAM devices." "1/4"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "parallel" "Parallel Slots (-np)" \
                "Concurrent request slots. Context size is shared across active slots." \
                "parallel" "1 gives single agent full ctx; -1 = auto." "2/4"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "batch-size" "Logical Batch Size (-b)" \
                "Max prompt tokens per batch. Lowering cuts peak RAM spikes during prompt eval." \
                "pos_int" "512 or 1024 recommended on mobile (default 2048)." "3/4"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "ubatch-size" "Micro-Batch Size (-ub)" \
                "Max physical tokens evaluated together per forward pass." \
                "pos_int" "256 or 512 recommended on mobile." "4/4"
            ;;
        2)
            ui_header "Group 2/5: Reasoning / Thinking"
            composer_prompt_field "reasoning-budget" "Reasoning Token Budget" \
                "Caps thinking tokens on reasoning models (Qwen3, DeepSeek-R1, Gemma 4)." \
                "int_ge_neg1" "-1 = unlimited, 0 = off (fastest), 512-2048 = capped." "1/3"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "reasoning-format" "Reasoning Tag Format" \
                "How thought blocks are formatted in OpenAI responses." \
                "reasoning_fmt" "auto (default), none (in content), deepseek (reasoning_content), deepseek-legacy." "2/3"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "reasoning-preserve" "Preserve Thinking History" \
                "Keep prior thinking traces across multi-turn chats for better KV cache reuse." \
                "bool" "true (multi-turn coherence) or false (saves context)." "3/3"
            ;;
        3)
            ui_header "Group 3/5: Sampling & Style"
            composer_prompt_field "temp" "Temperature" \
                "Controls output randomness vs determinism." \
                "nonneg_float" "0.1-0.3 coding/tools | 0.6 balanced | 0.7-0.9 creative." "1/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "top-p" "Top-p (Nucleus)" \
                "Samples only from smallest token set reaching top-p probability." \
                "nonneg_float" "0.90-0.95 recommended (1.0 disables)." "2/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "min-p" "Min-p Threshold" \
                "Drops low-probability tail tokens below min-p * best_token_prob." \
                "nonneg_float" "0.05 recommended (0.0 disables)." "3/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "top-k" "Top-k Limit" \
                "Restricts next-token candidates to top K logits." \
                "nonneg_int" "40 recommended (0 disables)." "4/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "repeat-penalty" "Repetition Penalty" \
                "Gently penalizes recently generated tokens to avoid loops." \
                "nonneg_float" "1.0 = off | 1.05-1.10 = light penalty." "5/5"
            ;;
        4)
            ui_header "Group 4/5: Memory & Lifecycle"
            composer_prompt_field "flash-attn" "Flash Attention (-fa)" \
                "Fused attention kernel that reduces memory use on long contexts." \
                "flash_attn" "auto (recommended), on, or off." "1/6"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "cache-type-k" "KV Cache Key (-ctk)" \
                "Storage precision for Key cache. Quantized types cut RAM usage." \
                "kv_type" "f16 (required on OpenCL) | q8_0 or q4_0 on CPU/Vulkan." "2/6"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "cache-type-v" "KV Cache Value (-ctv)" \
                "Storage precision for Value cache." \
                "kv_type" "f16 (required on OpenCL) | q8_0 or q4_0 on CPU/Vulkan." "3/6"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "sleep-idle-seconds" "Idle Sleep Timeout (s)" \
                "Auto-sleep idle model after N seconds to reclaim phone RAM." \
                "int_ge_neg1" "-1 = off | 300 = 5 min." "4/6"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "load-on-startup" "Preload on Startup" \
                "Load immediately at router boot (ignored in global [*] section)." \
                "bool" "false = lazy autoload (recommended) | true = preload." "5/6"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "stop-timeout" "Unload Timeout (s)" \
                "Grace period before SIGKILL when unloading a child model." \
                "nonneg_int" "10 recommended." "6/6"
            ;;
        5)
            ui_header "Group 5/5: Backend & GPU"
            composer_prompt_field "backend" "Compute Backend (router-wide)" \
                "Which compute backend llama-server uses. Switching restarts the router." \
                "backend" "auto (Vulkan->OpenCL->CPU), vulkan, opencl, or cpu." "1/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "gpu-layers" "GPU Layers (-ngl)" \
                "Number of transformer layers offloaded to GPU (used on vulkan/opencl)." \
                "gpu_layers" "auto (99 on GPU / 0 on CPU), all, 0, or integer (e.g. 16)." "2/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "vk-disable-int-dot" "Disable Vulkan Int-Dot" \
                "Sets GGML_VK_DISABLE_INTEGER_DOT_PRODUCT=1 (fixes Adreno 829 gibberish)." \
                "bool" "false (default) or true (try if DeviceLost or garbled output)." "3/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "vk-disable-f16" "Disable Vulkan FP16" \
                "Sets GGML_VK_DISABLE_F16=1 (optional SPIR-V workaround; test per model)." \
                "bool" "false (default) or true." "4/5"
            [[ "$COMPOSER_DONE" == "1" || "$COMPOSER_SKIP_GROUP" == "1" ]] && return 0
            composer_prompt_field "vk-disable-coopmat" "Disable Vulkan Coopmat" \
                "Sets GGML_VK_DISABLE_COOPMAT=1 to work around SPIR-V/shader bugs." \
                "bool" "false (default) or true." "5/5"
            ;;
    esac
}

run_profile_composer() {
    local initial_name="${1:-}"
    local base_profile="${2:-$SUB_FROM_PROFILE}"
    local offer_apply="${3:-1}"

    COMPOSER_RESULT_PROFILE=""

    if [[ ! -t 0 ]]; then
        log_error "Interactive Profile Composer requires a terminal."
        exit 1
    fi

    init_workdir

    if [[ -z "$base_profile" ]]; then
        while true; do
            ui_header "llama.cpp Profile Composer" "Build a reusable preset for models.ini."
            ui_menu_item "1" "mobile-balanced [default]" "Optimized daily mobile baseline"
            ui_menu_item "2" "Clone Existing Profile" "Copy & customize an existing preset"
            ui_menu_item "3" "Start Fresh" "Minimal upstream baseline defaults"
            ui_menu_item "0" "Back / Cancel"
            ui_footer
            local b_opt=""
            if ! read -r -p "Base [0-3, def 1]: " b_opt; then
                printf '\n'
                return 2
            fi
            b_opt="${b_opt:-1}"
            case "${b_opt,,}" in
                1)
                    base_profile="mobile-balanced"
                    break
                    ;;
                2)
                    local brc=0
                    base_profile="$(prompt_select_profile "Clone Source Profile" 1)" || brc=$?
                    if (( brc != 0 )) || [[ -z "$base_profile" ]]; then
                        base_profile=""
                        continue
                    fi
                    break
                    ;;
                3)
                    base_profile="scratch"
                    break
                    ;;
                0|b|back|q|quit)
                    return 2
                    ;;
                *)
                    log_warn "Invalid selection: '$b_opt' (enter 0..3)."
                    ;;
            esac
        done
    elif [[ "$base_profile" != "scratch" ]] && ! profile_exists "$base_profile"; then
        log_error "Base profile not found: '$base_profile'"
        exit 1
    fi

    load_profile_into_map "$base_profile"

    local prof_name="$initial_name"
    while true; do
        if [[ -z "$prof_name" ]]; then
            printf '\nNew profile name (e.g. my-code)\n'
            if ! read -r -p "Name (0=cancel): " prof_name; then
                printf '\n'
                return 2
            fi
            if [[ "${prof_name,,}" =~ ^(0|q|quit|cancel)$ ]]; then
                return 2
            fi
        fi
        if ! validate_profile_name "$prof_name"; then
            log_error "Invalid profile name '$prof_name' (use letters, digits, ., _, -)."
            prof_name=""
            continue
        fi
        if is_builtin_profile "$prof_name"; then
            log_error "'$prof_name' is built-in; choose a custom name."
            prof_name=""
            continue
        fi
        if [[ -f "$PROFILES_DIR/${prof_name}.ini" ]]; then
            local ow=""
            read -r -p "Overwrite '${prof_name}'? [y/N]: " ow || true
            if [[ ! "${ow,,}" =~ ^(y|yes)$ ]]; then
                prof_name=""
                continue
            fi
        fi
        break
    done

    COMPOSER_DONE="0"
    COMPOSER_SKIP_GROUP="0"
    while true; do
        ui_header "Composing: ${prof_name}" "Base: ${base_profile}"
        ui_menu_item "1" "Context & Batching" \
            "ctx=${PROF_MAP[ctx-size]} np=${PROF_MAP[parallel]} b=${PROF_MAP[batch-size]}/${PROF_MAP[ubatch-size]}"
        ui_menu_item "2" "Reasoning / Thinking" \
            "budget=${PROF_MAP[reasoning-budget]} fmt=${PROF_MAP[reasoning-format]} keep=${PROF_MAP[reasoning-preserve]}"
        ui_menu_item "3" "Sampling & Style" \
            "temp=${PROF_MAP[temp]} top-p=${PROF_MAP[top-p]} k=${PROF_MAP[top-k]} rep=${PROF_MAP[repeat-penalty]}"
        ui_menu_item "4" "Memory & Lifecycle" \
            "fa=${PROF_MAP[flash-attn]} kv=${PROF_MAP[cache-type-k]}/${PROF_MAP[cache-type-v]} idle=${PROF_MAP[sleep-idle-seconds]}s"
        ui_menu_item "5" "Backend & GPU" \
            "be=${PROF_MAP[backend]:-auto} ngl=${PROF_MAP[gpu-layers]:-auto} no-id=${PROF_MAP[vk-disable-int-dot]:-false} no-f16=${PROF_MAP[vk-disable-f16]:-false}"
        printf '\n'
        ui_menu_item "a" "Walk all 5 groups"
        ui_menu_item "v" "Preview full INI settings"
        ui_menu_item "d" "Done & save [default]"
        ui_menu_item "q" "Cancel"
        ui_footer

        local gchoice=""
        read -r -p "Action [1-5/a/v/d/q, def d]: " gchoice || true
        gchoice="${gchoice:-d}"
        case "${gchoice,,}" in
            1|2|3|4|5)
                composer_edit_group "$gchoice"
                [[ "$COMPOSER_DONE" == "1" ]] && break
                ;;
            a|all)
                local g
                for g in 1 2 3 4 5; do
                    composer_edit_group "$g"
                    [[ "$COMPOSER_DONE" == "1" ]] && break
                done
                break
                ;;
            v|view|preview)
                print_profile_preview "Preview: ${prof_name}"
                if [[ -t 0 ]]; then
                    read -r -p "Press Enter to return..." _ || true
                fi
                ;;
            d|done)
                break
                ;;
            q|quit|cancel)
                log_info "Profile composer cancelled."
                return 2
                ;;
            *)
                printf 'Invalid choice.\n' >&2
                ;;
        esac
    done

    save_profile_map_to_file "$prof_name"
    COMPOSER_RESULT_PROFILE="$prof_name"

    if [[ "$offer_apply" == "1" ]]; then
        ui_header "Apply: ${prof_name}"
        ui_menu_item "1" "Global [*] default" "Applies to all models without overrides"
        ui_menu_item "2" "Specific model [<id>]" "Write a per-model override section"
        ui_menu_item "3" "Save only [default]" "Keep template without editing models.ini"
        ui_footer
        local achoice=""
        read -r -p "Option [3]: " achoice || true
        achoice="${achoice:-3}"
        case "$achoice" in
            1)
                apply_profile_to_target "$prof_name" "*"
                is_router_running && reload_router_models || true
                ;;
            2)
                local target_m=""
                if is_router_running; then
                    target_m="$(resolve_live_model_id "")"
                else
                    local local_ggufs=() f w max_m
                    w="$(ui_rule_width)"
                    max_m=$(( w - 7 ))
                    (( max_m < 18 )) && max_m=18
                    while IFS= read -r f; do
                        [[ -n "$f" ]] && local_ggufs+=("${f#"$MODELS_DIR"/}")
                    done < <(list_local_gguf_files)
                    if (( ${#local_ggufs[@]} == 0 )); then
                        log_warn "No models in $MODELS_DIR; applying to [*]."
                        target_m="*"
                    else
                        ui_header "Local Models"
                        local idx=1
                        for f in "${local_ggufs[@]}"; do
                            printf '  %2d) %s\n' "$idx" "$(truncate_to_width "$f" "$max_m")"
                            idx=$((idx + 1))
                        done
                        local mpick=""
                        read -r -p "Model [1-${#local_ggufs[@]}]: " mpick || true
                        if [[ "$mpick" =~ ^[0-9]+$ ]] && (( mpick >= 1 && mpick <= ${#local_ggufs[@]} )); then
                            target_m="${local_ggufs[$((mpick - 1))]}"
                        else
                            log_warn "Invalid model choice; saved template only."
                            return 0
                        fi
                    fi
                fi
                apply_profile_to_target "$prof_name" "$target_m"
                is_router_running && reload_router_models || true
                ;;
            *) ;;
        esac
    fi
}

run_profile_subcommand() {
    local sub="$1"
    local interactive_menu="${2:-0}"

    case "$sub" in
        list|ls)
            local star_prof
            star_prof="$(get_section_profile_tag "*")"
            ui_header "Built-in Profiles"
            local p label
            while IFS= read -r p; do
                label="$p"
                [[ "$p" == "$star_prof" ]] && label="$p [active *]"
                ui_menu_item "-" "$label" "$(builtin_profile_desc "$p")"
            done < <(list_builtin_profiles)

            ui_header "Custom Profiles" "$(pretty_path "$PROFILES_DIR")"
            local custom_any="0"
            while IFS= read -r p; do
                [[ -n "$p" ]] || continue
                custom_any="1"
                label="$p"
                [[ "$p" == "$star_prof" ]] && label="$p [active *]"
                ui_menu_item "-" "$label"
            done < <(list_custom_profiles)
            [[ "$custom_any" == "0" ]] && wrap_text "  " "(none yet - run: ${SCRIPT_NAME} profile create)"

            if [[ -f "$MODELS_INI_FILE" ]] && [[ -s "$MODELS_INI_FILE" ]]; then
                ui_header "Active models.ini Sections" "$(pretty_path "$MODELS_INI_FILE")"
                local sec stag w
                w="$(ui_rule_width)"
                while IFS= read -r sec; do
                    sec="${sec#[}"; sec="${sec%]}"
                    stag="$(get_section_profile_tag "$sec")"
                    wrap_text "  " "[${sec}] -> ${stag:-manual/custom}" "$w"
                done < <(grep -E '^\[[^]]+\][[:space:]]*$' "$MODELS_INI_FILE" 2>/dev/null || true)
            fi
            ;;
        show)
            local pname="${POSITIONAL_ARGS[1]:-}"
            if [[ -z "$pname" ]]; then
                local prc=0
                pname="$(prompt_select_profile "Inspect Profile" "$interactive_menu")" || prc=$?
                if (( prc != 0 )) || [[ -z "$pname" ]]; then
                    return 2
                fi
            fi
            if ! profile_exists "$pname"; then
                log_error "Profile not found: '$pname'"
                exit 1
            fi
            load_profile_into_map "$pname"
            print_profile_preview "Profile: ${pname}"
            ;;
        create|new|compose)
            local pname="${POSITIONAL_ARGS[1]:-}"
            local crc=0
            run_profile_composer "$pname" "$SUB_FROM_PROFILE" "1" || crc=$?
            (( crc == 2 )) && return 2
            return "$crc"
            ;;
        apply|use)
            local pname="${POSITIONAL_ARGS[1]:-}"
            if [[ -z "$pname" ]]; then
                local prc=0
                pname="$(prompt_select_profile "Select Profile to Apply" "$interactive_menu")" || prc=$?
                if (( prc != 0 )) || [[ -z "$pname" ]]; then
                    return 2
                fi
            fi
            local target="*"
            if [[ -n "$SUB_TARGET_MODEL" ]]; then
                if [[ "$SUB_TARGET_MODEL" == "*" ]]; then
                    target="*"
                elif is_router_running; then
                    target="$(resolve_live_model_id "$SUB_TARGET_MODEL")"
                else
                    local local_ggufs=() f rel
                    while IFS= read -r f; do
                        [[ -n "$f" ]] && local_ggufs+=("${f#"$MODELS_DIR"/}")
                    done < <(list_local_gguf_files)
                    local exact_match="" q_lower="${SUB_TARGET_MODEL,,}" sub_matches=()
                    for rel in "${local_ggufs[@]}"; do
                        local bname="${rel##*/}"
                        if [[ "$rel" == "$SUB_TARGET_MODEL" ]] || [[ "$rel" == "${SUB_TARGET_MODEL}.gguf" ]] || \
                           [[ "$bname" == "$SUB_TARGET_MODEL" ]] || [[ "$bname" == "${SUB_TARGET_MODEL}.gguf" ]]; then
                            exact_match="$rel"
                            break
                        fi
                        if [[ "${rel,,}" == *"$q_lower"* ]]; then
                            sub_matches+=("$rel")
                        fi
                    done
                    if [[ -n "$exact_match" ]]; then
                        target="$exact_match"
                    elif (( ${#sub_matches[@]} == 1 )); then
                        target="${sub_matches[0]}"
                    elif (( ${#sub_matches[@]} > 1 )); then
                        log_error "Ambiguous model pattern '$SUB_TARGET_MODEL' matched multiple local models:"
                        printf '  - %s\n' "${sub_matches[@]}" >&2
                        exit 1
                    else
                        if (( ${#local_ggufs[@]} > 0 )); then
                            log_warn "No local GGUF matched '$SUB_TARGET_MODEL'; writing section [$SUB_TARGET_MODEL] anyway."
                        fi
                        target="$SUB_TARGET_MODEL"
                    fi
                fi
            elif [[ "$SUB_GLOBAL_PROFILE" == "1" ]]; then
                target="*"
            elif [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
                ui_header "Apply Target: ${pname}"
                ui_menu_item "1" "Global [*] default [def]"
                ui_menu_item "2" "Specific model [<id>]"
                ui_menu_item "0" "Back / Cancel"
                ui_footer
                local ap=""
                if ! read -r -p "Target [0-2, def 1]: " ap; then
                    printf '\n'
                    return 2
                fi
                ap="${ap:-1}"
                case "${ap,,}" in
                    0|b|back|q|quit) return 2 ;;
                    1) target="*" ;;
                    2)
                        if is_router_running; then
                            local mrc=0
                            target="$(resolve_live_model_id "" 1)" || mrc=$?
                            if (( mrc != 0 )) || [[ -z "$target" ]]; then
                                return 2
                            fi
                        else
                            local f w max_m
                            local local_ggufs=()
                            while IFS= read -r f; do
                                [[ -n "$f" ]] && local_ggufs+=("${f#"$MODELS_DIR"/}")
                            done < <(list_local_gguf_files)
                            if (( ${#local_ggufs[@]} == 0 )); then
                                log_warn "No local GGUF models in $MODELS_DIR; applying to [*] instead."
                                target="*"
                            else
                                w="$(ui_rule_width)"
                                max_m=$(( w - 7 ))
                                (( max_m < 18 )) && max_m=18
                                ui_header "Select Local Model"
                                local idx=1
                                for f in "${local_ggufs[@]}"; do
                                    printf '  %2d) %s\n' "$idx" "$(truncate_to_width "$f" "$max_m")"
                                    idx=$((idx + 1))
                                done
                                printf '   0) Back / Cancel\n'
                                ui_footer
                                local mp=""
                                while true; do
                                    if ! read -r -p "Model [0-${#local_ggufs[@]}]: " mp; then
                                        printf '\n'
                                        return 2
                                    fi
                                    if [[ "${mp,,}" =~ ^(0|b|back|q|quit)$ ]]; then
                                        return 2
                                    fi
                                    if [[ "$mp" =~ ^[0-9]+$ ]] && (( mp >= 1 && mp <= ${#local_ggufs[@]} )); then
                                        target="${local_ggufs[$((mp - 1))]}"
                                        break
                                    fi
                                    printf 'Enter 0..%d.\n' "${#local_ggufs[@]}" >&2
                                done
                            fi
                        fi
                        ;;
                    *)
                        log_warn "Invalid target '$ap'; cancelled."
                        return 2
                        ;;
                esac
            fi
            apply_profile_to_target "$pname" "$target"
            if is_router_running; then
                read_router_env
                if profile_requires_router_restart "$pname"; then
                    if [[ "$ENVFILE_PRESET_ACTIVE" != "1" ]]; then
                        log_info "Router was started without --models-preset."
                    else
                        log_warn "Profile '${pname}' changes router-wide backend/GPU settings."
                    fi
                    if [[ "$SUB_YES" == "1" ]] || { [[ -t 0 ]] && confirm_action "Restart router now to apply '${pname}'?"; }; then
                        stop_router 1
                        ensure_runtime_prereqs
                        start_router
                    else
                        log_info "Run './${SCRIPT_NAME} restart' to apply backend/GPU changes."
                    fi
                else
                    reload_router_models || true
                    log_info "Note: reload applies to newly loaded models (unload/load active model to refresh it)."
                fi
            fi
            ;;
        delete|rm)
            local pname="${POSITIONAL_ARGS[1]:-}"
            if [[ -z "$pname" ]]; then
                if [[ -t 0 ]]; then
                    local custom_profs=() cp
                    while IFS= read -r cp; do
                        [[ -n "$cp" ]] && custom_profs+=("$cp")
                    done < <(list_custom_profiles)
                    if (( ${#custom_profs[@]} == 0 )); then
                        log_info "No custom profiles found in $PROFILES_DIR."
                        return 0
                    fi
                    ui_header "Delete Custom Profile"
                    local idx=1
                    for cp in "${custom_profs[@]}"; do
                        ui_menu_item "$idx" "$cp"
                        idx=$((idx + 1))
                    done
                    ui_menu_item "0" "Back / Cancel"
                    ui_footer
                    local dp=""
                    while true; do
                        if ! read -r -p "Delete [0-${#custom_profs[@]}]: " dp; then
                            printf '\n'
                            return 2
                        fi
                        if [[ "${dp,,}" =~ ^(0|b|back|q|quit)$ ]]; then
                            return 2
                        fi
                        if [[ "$dp" =~ ^[0-9]+$ ]] && (( dp >= 1 && dp <= ${#custom_profs[@]} )); then
                            pname="${custom_profs[$((dp - 1))]}"
                            break
                        fi
                        printf 'Enter 0..%d.\n' "${#custom_profs[@]}" >&2
                    done
                else
                    log_error "Missing profile name: ./${SCRIPT_NAME} profile delete <name>"
                    exit 1
                fi
            fi
            if is_builtin_profile "$pname"; then
                log_error "Cannot delete built-in profile '$pname'."
                exit 1
            fi
            local pfile="$PROFILES_DIR/${pname}.ini"
            if [[ ! -f "$pfile" ]]; then
                log_error "Custom profile not found: '$pname'"
                exit 1
            fi
            if confirm_action "Delete saved profile '${pname}' (${pfile})?"; then
                rm -f "$pfile"
                log_success "Deleted profile: $pname"
            else
                log_info "Cancelled profile delete."
            fi
            ;;
        *)
            log_error "Unknown profile action '$sub' (expected: list, show, create, apply, delete)."
            exit 1
            ;;
    esac
}

cmd_profile() {
    local caller="${1:-}"
    resolve_effective_config client
    init_workdir

    local sub="${POSITIONAL_ARGS[0]:-}"
    if [[ -n "$sub" ]]; then
        local rc=0
        run_profile_subcommand "$sub" "0" || rc=$?
        (( rc == 2 )) && return 0
        return "$rc"
    fi

    if [[ ! -t 0 ]]; then
        run_profile_subcommand "list" "0"
        return 0
    fi

    local back_label="Exit"
    [[ "$caller" == "wizard" ]] && back_label="Back to main wizard"
    local first_pass="1"

    while true; do
        ui_header "Model Profiles Manager"
        ui_menu_item "1" "List profiles (list)"
        ui_menu_item "2" "Compose new profile (create)"
        ui_menu_item "3" "Inspect profile (show)"
        ui_menu_item "4" "Apply profile (apply)"
        ui_menu_item "5" "Delete custom profile (delete)"
        ui_menu_item "0" "$back_label"
        ui_footer

        local def_mc="0"
        [[ "$first_pass" == "1" ]] && def_mc="1"
        local mc=""
        if ! read -r -p "Action [0-5, def ${def_mc}]: " mc; then
            printf '\n'
            return 0
        fi
        mc="${mc:-$def_mc}"
        first_pass="0"

        case "${mc,,}" in
            1) sub="list" ;;
            2) sub="create" ;;
            3) sub="show" ;;
            4) sub="apply" ;;
            5) sub="delete" ;;
            0|b|back|q|quit|exit) return 0 ;;
            *)
                log_warn "Invalid option '$mc' (enter 0..5)."
                continue
                ;;
        esac

        local rc=0
        set +e
        (
            set -euo pipefail
            run_profile_subcommand "$sub" "1"
        )
        rc=$?
        set -e
        POSITIONAL_ARGS=()
        if (( rc != 2 )); then
            ui_pause "Press Enter for Profiles menu..."
        fi
    done
}

cmd_presets_init() {
    resolve_effective_config client
    init_workdir

    if [[ -f "$MODELS_INI_FILE" ]] && [[ -s "$MODELS_INI_FILE" ]]; then
        if ! confirm_action "Overwrite existing ${MODELS_INI_FILE}?"; then
            log_info "Aborted presets-init."
            return 0
        fi
    fi

    local base_prof="${PROFILE:-mobile-balanced}"
    if ! profile_exists "$base_prof"; then
        log_error "Unknown profile '$base_prof'."
        exit 1
    fi

    rm -f "$MODELS_INI_FILE"
    apply_profile_to_target "$base_prof" "*"

    local f rel
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        rel="${f#"$MODELS_DIR"/}"
        {
            printf '\n[%s]\n' "$rel"
            printf '# Override per-model settings below (or run: ./%s profile apply <name> --model "%s")\n' "$SCRIPT_NAME" "$rel"
            printf '# temp = 0.2\n'
            printf '# reasoning-budget = 1024\n'
        } >> "$MODELS_INI_FILE"
    done < <(list_local_gguf_files)

    log_success "Generated router presets at: $MODELS_INI_FILE (base: ${base_prof})"
    log_info "Restart the router ('./${SCRIPT_NAME} restart') to apply preset changes."
}

termux_has_pi_installed() {
    if is_inside_proot; then
        return 1
    fi
    local p=""
    p="$(command -v pi 2>/dev/null || true)"
    if [[ -n "$p" ]] && [[ "$p" != *"proot-distro"* ]]; then
        return 0
    fi
    for p in \
        "${PREFIX:-/data/data/com.termux/files/usr}/bin/pi" \
        "$HOME/.local/bin/pi" \
        "$HOME/.npm-global/bin/pi" \
        "${PREFIX:-/data/data/com.termux/files/usr}/lib/node_modules/@earendil-works/pi-coding-agent"; do
        if [[ -e "$p" ]]; then
            return 0
        fi
    done
    if [[ -n "${PI_CODING_AGENT_DIR:-}" ]]; then
        return 0
    fi
    return 1
}

proot_rootfs_has_pi() {
    local rootfs="$1"
    local p=""
    for p in \
        "$rootfs/usr/local/bin/pi" \
        "$rootfs/usr/bin/pi" \
        "$rootfs/root/.local/bin/pi" \
        "$rootfs/root/.npm-global/bin/pi" \
        "$rootfs/usr/local/lib/node_modules/@earendil-works/pi-coding-agent" \
        "$rootfs/usr/lib/node_modules/@earendil-works/pi-coding-agent" \
        "$rootfs/root/.pi/agent"; do
        if [[ -e "$p" ]]; then
            return 0
        fi
    done

    local match=""
    for match in \
        "$rootfs/root/.nvm/versions/node/"*/bin/pi \
        "$rootfs/home/"*/.local/bin/pi \
        "$rootfs/home/"*/.npm-global/bin/pi \
        "$rootfs/home/"*/.nvm/versions/node/*/bin/pi \
        "$rootfs/home/"*/.pi/agent; do
        if [[ -e "$match" ]]; then
            return 0
        fi
    done
    return 1
}

list_proot_containers() {
    local prefix_dir="${PREFIX:-/data/data/com.termux/files/usr}"
    local pd_base="$prefix_dir/var/lib/proot-distro"
    local rootfs distro seen=""

    if [[ -d "$pd_base/containers" ]]; then
        for rootfs in "$pd_base/containers/"*/rootfs; do
            [[ -d "$rootfs" ]] || continue
            distro="$(basename "$(dirname "$rootfs")")"
            case " $seen " in *" $distro "*) continue ;; esac
            seen="$seen $distro"
            printf '%s\t%s\n' "$distro" "$rootfs"
        done
    fi

    if [[ -d "$pd_base/installed-rootfs" ]]; then
        for rootfs in "$pd_base/installed-rootfs/"*; do
            [[ -d "$rootfs" ]] || continue
            distro="$(basename "$rootfs")"
            case " $seen " in *" $distro "*) continue ;; esac
            seen="$seen $distro"
            printf '%s\t%s\n' "$distro" "$rootfs"
        done
    fi
}

resolve_proot_pi_agent_dir() {
    local distro="$1"
    local rootfs="$2"
    local probed_has_pi="0"
    local probed_dir=""

    if command -v proot-distro >/dev/null 2>&1; then
        local probe_cmd=(proot-distro login "$distro" -- bash -s)
        if command -v timeout >/dev/null 2>&1; then
            probe_cmd=(timeout 5 proot-distro login "$distro" -- bash -s)
        fi
        local probe_out=""
        probe_out="$("${probe_cmd[@]}" <<'PROOT_PI_PROBE' 2>/dev/null || true
[ -f /etc/profile ] && . /etc/profile >/dev/null 2>&1 || true
[ -f "$HOME/.profile" ] && . "$HOME/.profile" >/dev/null 2>&1 || true
[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc" >/dev/null 2>&1 || true
CLEAN_PATH=""
IFS=: read -ra _pdirs <<< "$PATH"
for _d in "${_pdirs[@]}"; do
    case "$_d" in
        /data/data/com.termux/*|"") ;;
        *) CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$_d" ;;
    esac
done
export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/usr/local/bin:/usr/bin:/bin${CLEAN_PATH:+:$CLEAN_PATH}"
if command -v pi >/dev/null 2>&1; then
    echo "__PI_BIN__=$(command -v pi)"
fi
echo "__PI_AGENT_DIR__=${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
PROOT_PI_PROBE
        )"
        if printf '%s\n' "$probe_out" | grep -q '^__PI_BIN__='; then
            probed_has_pi="1"
        fi
        probed_dir="$(printf '%s\n' "$probe_out" | sed -n 's/^__PI_AGENT_DIR__=//p' | head -n 1 | tr -d '\r')"
    fi

    local has_pi="0"
    if [[ "$probed_has_pi" == "1" ]] || proot_rootfs_has_pi "$rootfs"; then
        has_pi="1"
    fi

    local host_agent_dir=""
    if [[ -n "$probed_dir" ]] && [[ "$probed_dir" == /* ]]; then
        host_agent_dir="${rootfs%/}${probed_dir}"
    elif [[ -d "$rootfs/root/.pi/agent" ]]; then
        host_agent_dir="$rootfs/root/.pi/agent"
    else
        local home_pi=""
        for home_pi in "$rootfs/home/"*/.pi/agent; do
            if [[ -d "$home_pi" ]]; then
                host_agent_dir="$home_pi"
                break
            fi
        done
        if [[ -z "$host_agent_dir" ]]; then
            local home_bin=""
            for home_bin in "$rootfs/home/"*/.local/bin/pi "$rootfs/home/"*/.npm-global/bin/pi "$rootfs/home/"*/.nvm/versions/node/*/bin/pi; do
                if [[ -x "$home_bin" ]]; then
                    local user_home=""
                    user_home="$(printf '%s' "$home_bin" | sed -E 's#/(\.local/bin/pi|\.npm-global/bin/pi|\.nvm/versions/node/[^/]+/bin/pi)$##')"
                    host_agent_dir="$user_home/.pi/agent"
                    break
                fi
            done
        fi
        host_agent_dir="${host_agent_dir:-$rootfs/root/.pi/agent}"
    fi

    printf '%s\t%s\n' "$has_pi" "$host_agent_dir"
}

detect_pi_targets() {
    local emitted=""
    local termux_models="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json"
    if termux_has_pi_installed; then
        printf 'Native Termux\t%s\n' "$termux_models"
        emitted="$termux_models"
    fi

    local distro rootfs res has_pi agent_dir models_path
    while IFS=$'\t' read -r distro rootfs; do
        [[ -n "$distro" && -n "$rootfs" ]] || continue
        res="$(resolve_proot_pi_agent_dir "$distro" "$rootfs")"
        has_pi="${res%%$'\t'*}"
        agent_dir="${res#*$'\t'}"
        if [[ "$has_pi" == "1" ]]; then
            models_path="${agent_dir%/}/models.json"
            if [[ "$emitted" != *"$models_path"* ]]; then
                printf 'PRoot (%s)\t%s\n' "$distro" "$models_path"
                emitted="${emitted} ${models_path}"
            fi
        fi
    done < <(list_proot_containers)
}

infer_pi_target_label() {
    local path="$1"
    if [[ "$path" =~ /proot-distro/containers/([^/]+)/rootfs/ ]]; then
        printf 'PRoot (%s)' "${BASH_REMATCH[1]}"
    elif [[ "$path" =~ /proot-distro/installed-rootfs/([^/]+)/ ]]; then
        printf 'PRoot (%s)' "${BASH_REMATCH[1]}"
    elif [[ "$path" == "${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json" ]]; then
        printf 'Native Termux'
    else
        printf 'Pi'
    fi
}

record_pi_sync_target() {
    local target="$1"
    [[ -n "$target" ]] || return 0
    init_workdir
    if [[ -f "$PI_SYNC_TARGETS_FILE" ]] && grep -Fxq "$target" "$PI_SYNC_TARGETS_FILE" 2>/dev/null; then
        return 0
    fi
    printf '%s\n' "$target" >> "$PI_SYNC_TARGETS_FILE"
}

merge_snippet_into_pi_models_json() {
    local label="$1"
    local pi_models="$2"
    local backup_mode="${3:-manual}"
    local pi_dir
    pi_dir="$(dirname "$pi_models")"

    mkdir -p "$pi_dir"
    if [[ -f "$pi_models" ]] && [[ -s "$pi_models" ]]; then
        if ! jq empty "$pi_models" >/dev/null 2>&1; then
            log_error "Existing $pi_models is not valid JSON; skipping overwrite."
            return 1
        fi
        if [[ "$backup_mode" == "manual" ]]; then
            local backup="${pi_models}.bak.$(date +%Y%m%d%H%M%S)"
            cp -f "$pi_models" "$backup"
            log_info "Backed up existing Pi models.json to: $backup"
        elif [[ ! -e "${pi_models}.bak" ]]; then
            cp -f "$pi_models" "${pi_models}.bak"
        fi

        local tmp_pi="${pi_models}.tmp.$$"
        jq -s '
            .[0] as $existing |
            .[1] as $snippet |
            $existing
            | .providers = ((.providers // {}) + ($snippet.providers // {}))
        ' "$pi_models" "$PI_SNIPPET_FILE" > "$tmp_pi"
        mv -f "$tmp_pi" "$pi_models"
    else
        cp -f "$PI_SNIPPET_FILE" "$pi_models"
    fi

    record_pi_sync_target "$pi_models"
    if [[ "$backup_mode" == "auto" ]]; then
        log_success "Auto-synced Pi models.json (${label}): ${pi_models}"
    else
        log_success "Synced 'llama-local' provider (${label}) into: ${pi_models}"
    fi
}

auto_sync_pi_targets() {
    [[ -f "$PI_SNIPPET_FILE" && -s "$PI_SNIPPET_FILE" ]] || return 0
    command -v jq >/dev/null 2>&1 || return 0

    local targets=()
    local labels=()
    local lbl path

    if [[ -f "$PI_SYNC_TARGETS_FILE" ]]; then
        while IFS= read -r path; do
            [[ -n "$path" ]] || continue
            local parent_check
            parent_check="$(dirname "$(dirname "$(dirname "$path")")")"
            if [[ -d "$(dirname "$path")" ]] || [[ -d "$parent_check" ]]; then
                targets+=("$path")
                labels+=("$(infer_pi_target_label "$path")")
            fi
        done < "$PI_SYNC_TARGETS_FILE"
    fi

    # Also auto-refresh any detected Pi installation that already contains "llama-local"
    while IFS=$'\t' read -r lbl path; do
        [[ -n "$path" ]] || continue
        if [[ -f "$path" ]] && jq -e '.providers["llama-local"]' >/dev/null 2>&1 "$path"; then
            local already="0" existing
            for existing in ${targets[@]+"${targets[@]}"}; do
                [[ "$existing" == "$path" ]] && { already="1"; break; }
            done
            if [[ "$already" == "0" ]]; then
                targets+=("$path")
                labels+=("$lbl")
            fi
        fi
    done < <(detect_pi_targets)

    if (( ${#targets[@]} == 0 )); then
        if [[ "$SUB_SYNC_PI" == "1" ]]; then
            local prev_yes="$SUB_YES"
            SUB_YES="1"
            cmd_sync_pi
            SUB_YES="$prev_yes"
        fi
        return 0
    fi

    local i
    for (( i = 0; i < ${#targets[@]}; i++ )); do
        merge_snippet_into_pi_models_json "${labels[$i]}" "${targets[$i]}" "auto" || true
    done
}

cmd_sync_pi() {
    resolve_effective_config client
    init_workdir

    generate_pi_snippet 1

    if [[ ! -f "$PI_SNIPPET_FILE" ]] || [[ ! -s "$PI_SNIPPET_FILE" ]]; then
        log_error "No Pi snippet found at $PI_SNIPPET_FILE."
        exit 1
    fi

    local cand_labels=()
    local cand_paths=()
    local lbl path

    case "$PI_TARGET" in
        termux)
            cand_labels+=("Native Termux")
            cand_paths+=("${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json")
            ;;
        proot)
            while IFS=$'\t' read -r lbl path; do
                [[ "$lbl" == PRoot* ]] || continue
                cand_labels+=("$lbl")
                cand_paths+=("$path")
            done < <(detect_pi_targets)
            if (( ${#cand_paths[@]} == 0 )); then
                local distro rootfs res agent_dir
                while IFS=$'\t' read -r distro rootfs; do
                    [[ -n "$distro" && -n "$rootfs" ]] || continue
                    res="$(resolve_proot_pi_agent_dir "$distro" "$rootfs")"
                    agent_dir="${res#*$'\t'}"
                    cand_labels+=("PRoot ($distro)")
                    cand_paths+=("${agent_dir%/}/models.json")
                    [[ "$distro" == ubuntu* ]] && break
                done < <(list_proot_containers)
            fi
            if (( ${#cand_paths[@]} == 0 )); then
                log_error "No PRoot container found under proot-distro."
                exit 1
            fi
            ;;
        auto|all)
            while IFS=$'\t' read -r lbl path; do
                [[ -n "$path" ]] || continue
                cand_labels+=("$lbl")
                cand_paths+=("$path")
            done < <(detect_pi_targets)
            if (( ${#cand_paths[@]} == 0 )); then
                log_warn "No Pi installation detected in Native Termux or PRoot containers."
                cand_labels+=("Native Termux")
                cand_paths+=("${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json")
            fi
            ;;
    esac

    local chosen_labels=()
    local chosen_paths=()

    if (( ${#cand_paths[@]} > 1 )) && [[ "$PI_TARGET" == "auto" ]] && [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
        printf '\nDetected multiple Pi environments:\n'
        printf '  1) All detected targets [default]\n'
        local idx
        for (( idx = 0; idx < ${#cand_paths[@]}; idx++ )); do
            printf '  %d) %s (%s)\n' "$((idx + 2))" "${cand_labels[$idx]}" "${cand_paths[$idx]}"
        done
        local choice=""
        local max_choice=$(( ${#cand_paths[@]} + 1 ))
        while true; do
            read -r -p "Select Pi target [1-${max_choice}, default 1]: " choice || true
            choice="${choice:-1}"
            if [[ "$choice" == "1" ]]; then
                chosen_labels=("${cand_labels[@]}")
                chosen_paths=("${cand_paths[@]}")
                break
            elif [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 2 && choice <= max_choice )); then
                local pick=$((choice - 2))
                chosen_labels=("${cand_labels[$pick]}")
                chosen_paths=("${cand_paths[$pick]}")
                break
            fi
            printf 'Invalid selection. Enter 1..%d.\n' "$max_choice" >&2
        done
    else
        chosen_labels=("${cand_labels[@]}")
        chosen_paths=("${cand_paths[@]}")
    fi

    local target_summary=""
    local i
    for (( i = 0; i < ${#chosen_paths[@]}; i++ )); do
        target_summary="${target_summary}${target_summary:+, }${chosen_labels[$i]} -> ${chosen_paths[$i]}"
    done

    if ! confirm_action "Update Pi provider 'llama-local' (${target_summary})?"; then
        log_info "Cancelled sync-pi."
        return 0
    fi

    for (( i = 0; i < ${#chosen_paths[@]}; i++ )); do
        merge_snippet_into_pi_models_json "${chosen_labels[$i]}" "${chosen_paths[$i]}" "manual"
    done
}

global_cli_wrapper_path() {
    printf '%s/bin/%s' "${PREFIX:-/data/data/com.termux/files/usr}" "$GLOBAL_CLI_NAME"
}

is_managed_global_cli_wrapper() {
    local wrapper_path="$1"
    [[ -f "$wrapper_path" ]] && grep -q 'llama-termux\.sh' "$wrapper_path" 2>/dev/null
}

install_global_cli_launcher() {
    local explicit_install="${1:-0}"
    local wrapper_path
    wrapper_path="$(global_cli_wrapper_path)"
    local wrapper_dir
    wrapper_dir="$(dirname "$wrapper_path")"

    if [[ ! -d "$wrapper_dir" ]]; then
        mkdir -p "$wrapper_dir" 2>/dev/null || {
            log_warn "Cannot create $wrapper_dir; skipping global '${GLOBAL_CLI_NAME}' launcher."
            return 0
        }
    fi
    if [[ ! -w "$wrapper_dir" ]]; then
        log_warn "Directory $wrapper_dir is not writable; skipping global '${GLOBAL_CLI_NAME}' launcher."
        return 0
    fi

    init_workdir

    if [[ "$SCRIPT_SELF_PATH" != "$INSTALLED_SCRIPT" ]] && [[ -f "$SCRIPT_SELF_PATH" ]]; then
        if [[ -f "$INSTALLED_SCRIPT" ]]; then
            if cmp -s "$SCRIPT_SELF_PATH" "$INSTALLED_SCRIPT"; then
                log_info "Isolated launcher $INSTALLED_SCRIPT is already up to date."
            elif [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
                local upd=""
                read -r -p "Existing $INSTALLED_SCRIPT differs from this version. Update it? [Y/n]: " upd || true
                upd="${upd:-y}"
                if [[ "${upd,,}" =~ ^(y|yes)$ ]]; then
                    local tmp_s="${INSTALLED_SCRIPT}.tmp.$$"
                    cp -f "$SCRIPT_SELF_PATH" "$tmp_s"
                    chmod 755 "$tmp_s"
                    mv -f "$tmp_s" "$INSTALLED_SCRIPT"
                    log_success "Updated isolated launcher: $INSTALLED_SCRIPT"
                else
                    log_info "Keeping existing $INSTALLED_SCRIPT untouched."
                fi
            elif [[ "$SUB_YES" == "1" ]]; then
                local tmp_s="${INSTALLED_SCRIPT}.tmp.$$"
                cp -f "$SCRIPT_SELF_PATH" "$tmp_s"
                chmod 755 "$tmp_s"
                mv -f "$tmp_s" "$INSTALLED_SCRIPT"
                log_success "Updated isolated launcher: $INSTALLED_SCRIPT"
            else
                log_info "Keeping existing $INSTALLED_SCRIPT untouched (pass -y to overwrite)."
            fi
        else
            if [[ "$explicit_install" == "0" ]] && [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
                local inst=""
                read -r -p "Install global '${GLOBAL_CLI_NAME}' command (${wrapper_path} -> ${INSTALLED_SCRIPT})? [Y/n]: " inst || true
                inst="${inst:-y}"
                if [[ ! "${inst,,}" =~ ^(y|yes)$ ]]; then
                    log_info "Skipped global '${GLOBAL_CLI_NAME}' installation."
                    return 0
                fi
            fi
            local tmp_s="${INSTALLED_SCRIPT}.tmp.$$"
            cp -f "$SCRIPT_SELF_PATH" "$tmp_s"
            chmod 755 "$tmp_s"
            mv -f "$tmp_s" "$INSTALLED_SCRIPT"
            log_success "Installed isolated launcher: $INSTALLED_SCRIPT"
        fi
    fi

    if [[ -e "$wrapper_path" ]] && ! is_managed_global_cli_wrapper "$wrapper_path"; then
        log_warn "Existing $wrapper_path was not created by ${SCRIPT_NAME}; refusing to overwrite without confirmation."
        if ! confirm_action "Overwrite existing ${wrapper_path} with global '${GLOBAL_CLI_NAME}' launcher?"; then
            log_info "Skipped updating ${wrapper_path}."
            return 0
        fi
    fi

    local quoted_wd quoted_script tmp_w
    printf -v quoted_wd '%q' "$LLAMA_WORKDIR"
    printf -v quoted_script '%q' "$INSTALLED_SCRIPT"
    tmp_w="${wrapper_path}.tmp.$$"
    cat > "$tmp_w" <<EOF
#!/data/data/com.termux/files/usr/bin/env bash
if [ -z "\${LLAMA_WORKDIR:-}" ]; then
    export LLAMA_WORKDIR=${quoted_wd}
fi
if [ -x "\$LLAMA_WORKDIR/bin/llama-termux.sh" ]; then
    exec "\$LLAMA_WORKDIR/bin/llama-termux.sh" "\$@"
fi
exec ${quoted_script} "\$@"
EOF
    chmod 755 "$tmp_w"

    if [[ -f "$wrapper_path" ]] && cmp -s "$tmp_w" "$wrapper_path"; then
        rm -f "$tmp_w"
        log_info "Global command '${GLOBAL_CLI_NAME}' is already up to date (${wrapper_path})."
    else
        mv -f "$tmp_w" "$wrapper_path"
        log_success "Global command installed: '${GLOBAL_CLI_NAME}' (${wrapper_path} -> ${INSTALLED_SCRIPT})"
    fi
}

cmd_install_cli() {
    resolve_effective_config client
    verify_termux_platform
    install_global_cli_launcher 1
}

cmd_uninstall_cli() {
    resolve_effective_config client
    local wrapper_path
    wrapper_path="$(global_cli_wrapper_path)"

    if ! confirm_action "Remove global '${GLOBAL_CLI_NAME}' command (${wrapper_path} and ${INSTALLED_SCRIPT})?"; then
        log_info "Cancelled uninstall-cli."
        return 0
    fi

    if is_managed_global_cli_wrapper "$wrapper_path"; then
        rm -f "$wrapper_path"
        log_success "Removed global wrapper: $wrapper_path"
    elif [[ -e "$wrapper_path" ]]; then
        log_warn "Left unmanaged file untouched: $wrapper_path"
    else
        log_info "Global wrapper not present: $wrapper_path"
    fi

    if [[ -f "$INSTALLED_SCRIPT" ]]; then
        rm -f "$INSTALLED_SCRIPT"
        log_success "Removed isolated launcher: $INSTALLED_SCRIPT"
    fi
}

# ------------------------------------------------------------------------------
# Server Lifecycle & Startup Banner
# ------------------------------------------------------------------------------
print_banner() {
    local v1_url r_url cli_cmd="./${SCRIPT_NAME}"
    v1_url="$(base_url)"
    r_url="$(root_url)"

    local resolved_cli
    resolved_cli="$(command -v "$GLOBAL_CLI_NAME" 2>/dev/null || true)"
    if [[ -n "$resolved_cli" ]] && is_managed_global_cli_wrapper "$resolved_cli"; then
        cli_cmd="$GLOBAL_CLI_NAME"
    fi

    ui_header "llama.cpp Router Ready"
    ui_kv "OpenAI URL" "$v1_url"
    ui_kv "Router UI" "$r_url"
    ui_kv "Runtime" "${ACTIVE_BACKEND} | ctx ${CTX} | max ${MODELS_MAX}"
    ui_kv "Workdir" "$(pretty_path "$LLAMA_WORKDIR")"
    printf '\n%bDiscovered Models:%b\n' "$BOLD" "$NC"
    print_models_table
    printf '\n%bPi Coding Agent Setup:%b\n' "$BOLD" "$NC"
    wrap_text "  " "1) /login llama.cpp -> ${r_url} -> /llama -> /model"
    wrap_text "  " "2) Snippet: $(pretty_path "$PI_SNIPPET_FILE")"
    wrap_text "  " "   Sync: ${cli_cmd} sync-pi"
    printf '\n%bQuick Commands:%b\n' "$BOLD" "$NC"
    wrap_text "  " "${cli_cmd} pull | models | load | unload | stats | stop"
    ui_footer
    printf '\n'
}

wait_for_router_health() {
    local pid="$1"
    local max_checks=90
    local i code

    for (( i = 0; i < max_checks; i++ )); do
        if ! is_pid_alive "$pid"; then
            log_error "llama-server exited prematurely during startup. Last 30 log lines:"
            tail -n 30 "$LOG_FILE" >&2 || true
            if tail -n 30 "$LOG_FILE" 2>/dev/null | grep -qE 'CANNOT LINK EXECUTABLE|not found: needed by'; then
                log_error "Termux shared-library mismatch detected. Run: pkg update && pkg upgrade -y"
            fi
            return 1
        fi

        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://${HOST}:${PORT}/health" || true)"
        if [[ "$code" == "200" ]]; then
            return 0
        fi
        sleep 0.5
    done

    log_error "Timed out waiting for http://${HOST}:${PORT}/health. Last 30 log lines:"
    tail -n 30 "$LOG_FILE" >&2 || true
    return 1
}

enforce_opencl_kv_safety() {
    if [[ "$ACTIVE_BACKEND" == "opencl" ]]; then
        if [[ -n "$CACHE_TYPE_K" ]] && [[ "$CACHE_TYPE_K" != "f16" ]]; then
            log_warn "OpenCL backend active: enforcing cache-type-k=f16 (overriding '$CACHE_TYPE_K' for Adreno OpenCL stability)."
            CACHE_TYPE_K="f16"
        fi
        if [[ -n "$CACHE_TYPE_V" ]] && [[ "$CACHE_TYPE_V" != "f16" ]]; then
            log_warn "OpenCL backend active: enforcing cache-type-v=f16 (overriding '$CACHE_TYPE_V' for Adreno OpenCL stability)."
            CACHE_TYPE_V="f16"
        fi
    fi
}

build_server_args() {
    enforce_opencl_kv_safety

    SERVER_ARGS=(
        --models-dir "$MODELS_DIR"
        --models-max "$MODELS_MAX"
        --jinja
        --host "$HOST"
        --port "$PORT"
        -c "$CTX"
        -t "$THREADS"
    )

    local eff_ngl
    eff_ngl="$(effective_gpu_layers_value "$ACTIVE_BACKEND" "$GPU_LAYERS")"
    SERVER_ARGS+=(-ngl "$eff_ngl")
    if [[ -n "$ACTIVE_DEVICE" ]]; then
        SERVER_ARGS+=(--device "$ACTIVE_DEVICE")
    fi

    if [[ "$NO_AUTOLOAD" == "1" ]]; then
        SERVER_ARGS+=(--no-models-autoload)
    fi

    if [[ "$NO_METRICS" != "1" ]]; then
        SERVER_ARGS+=(--metrics)
    fi

    if [[ "$NO_UI" == "1" ]]; then
        SERVER_ARGS+=(--no-webui)
    elif [[ -f "$WEBUI_CONFIG_FILE" ]] && [[ -s "$WEBUI_CONFIG_FILE" ]]; then
        SERVER_ARGS+=(--ui-config-file "$WEBUI_CONFIG_FILE")
    fi

    [[ -n "$PARALLEL" ]]          && SERVER_ARGS+=(--parallel "$PARALLEL")
    [[ -n "$FLASH_ATTN" ]]        && SERVER_ARGS+=(--flash-attn "$FLASH_ATTN")
    [[ -n "$BATCH_SIZE" ]]        && SERVER_ARGS+=(--batch-size "$BATCH_SIZE")
    [[ -n "$UBATCH_SIZE" ]]       && SERVER_ARGS+=(--ubatch-size "$UBATCH_SIZE")
    [[ -n "$CACHE_TYPE_K" ]]      && SERVER_ARGS+=(--cache-type-k "$CACHE_TYPE_K")
    [[ -n "$CACHE_TYPE_V" ]]      && SERVER_ARGS+=(--cache-type-v "$CACHE_TYPE_V")
    [[ -n "$REASONING_BUDGET" ]]  && SERVER_ARGS+=(--reasoning-budget "$REASONING_BUDGET")
    [[ -n "$REASONING_FORMAT" ]]  && SERVER_ARGS+=(--reasoning-format "$REASONING_FORMAT")
    if [[ "$REASONING_PRESERVE" == "1" ]]; then
        SERVER_ARGS+=(--reasoning-preserve)
    elif [[ "$REASONING_PRESERVE" == "0" ]]; then
        SERVER_ARGS+=(--no-reasoning-preserve)
    fi
    [[ -n "$TEMP" ]]              && SERVER_ARGS+=(--temp "$TEMP")
    [[ -n "$TOP_P" ]]             && SERVER_ARGS+=(--top-p "$TOP_P")
    [[ -n "$MIN_P" ]]             && SERVER_ARGS+=(--min-p "$MIN_P")
    [[ -n "$TOP_K" ]]             && SERVER_ARGS+=(--top-k "$TOP_K")
    [[ -n "$REPEAT_PENALTY" ]]    && SERVER_ARGS+=(--repeat-penalty "$REPEAT_PENALTY")
    [[ -n "$SLEEP_IDLE" ]]        && SERVER_ARGS+=(--sleep-idle-seconds "$SLEEP_IDLE")
    [[ -n "$API_KEY" ]]           && SERVER_ARGS+=(--api-key "$API_KEY")

    if [[ -n "$EXTRA_ARGS" ]]; then
        local extra_tokens=()
        read -ra extra_tokens <<<"$EXTRA_ARGS"
        local tok
        for tok in ${extra_tokens[@]+"${extra_tokens[@]}"}; do
            SERVER_ARGS+=("$tok")
        done
    fi

    if [[ -f "$MODELS_INI_FILE" ]] && [[ -s "$MODELS_INI_FILE" ]]; then
        SERVER_ARGS+=(--models-preset "$MODELS_INI_FILE")
    fi
}

cleanup_foreground() {
    if [[ -n "$TAIL_PID" ]] && is_pid_alive "$TAIL_PID"; then
        kill "$TAIL_PID" 2>/dev/null || true
    fi
    if [[ -n "$LLAMA_CHILD_PID" ]] && is_pid_alive "$LLAMA_CHILD_PID"; then
        log_info "Stopping foreground llama-server (PID $LLAMA_CHILD_PID)..."
        kill -TERM "$LLAMA_CHILD_PID" 2>/dev/null || true
        wait "$LLAMA_CHILD_PID" 2>/dev/null || true
    fi
    rm -f "$PID_FILE"
}

start_router() {
    if is_router_running; then
        local existing_pid
        existing_pid="$(get_pid)"
        log_error "Router is already running (PID $existing_pid). Use 'stop' or 'restart'."
        exit 1
    fi

    rm -f "$PID_FILE"

    if port_is_listening; then
        log_error "Port ${HOST}:${PORT} is already in use by another process."
        exit 1
    fi

    local ngl_desc eff_ngl env_kv=()
    eff_ngl="$(effective_gpu_layers_value "$ACTIVE_BACKEND" "$GPU_LAYERS")"
    while IFS= read -r _ek; do
        [[ -n "$_ek" ]] && env_kv+=("$_ek")
    done < <(build_backend_env_overrides runtime "$VK_DISABLE_COOPMAT" "$VK_DISABLE_INT_DOT" "$VK_DISABLE_F16")

    case "$ACTIVE_BACKEND" in
        vulkan)
            local vk_flags=()
            [[ "$VK_DISABLE_INT_DOT" == "1" ]] && vk_flags+=("no-id")
            [[ "$VK_DISABLE_F16" == "1" ]] && vk_flags+=("no-f16")
            [[ "$VK_DISABLE_COOPMAT" == "1" ]] && vk_flags+=("no-cm")
            if (( ${#vk_flags[@]} > 0 )); then
                ngl_desc="${eff_ngl} (Vulkan: $(IFS=,; echo "${vk_flags[*]}"))"
            else
                ngl_desc="${eff_ngl} (Vulkan)"
            fi
            ;;
        opencl)
            ngl_desc="${eff_ngl} (OpenCL)"
            ;;
        *)
            ngl_desc="${eff_ngl} (CPU)"
            ;;
    esac

    build_server_args
    acquire_wake_lock
    write_router_env

    : >> "$LOG_FILE"
    log_info "Starting llama-server router on ${HOST}:${PORT} (backend=$ACTIVE_BACKEND, device=${ACTIVE_DEVICE:-none}, ngl=$ngl_desc, ctx=$CTX, models-max=$MODELS_MAX)..."

    if [[ "$FOREGROUND" == "1" ]]; then
        env "${env_kv[@]}" \
            llama-server "${SERVER_ARGS[@]}" >>"$LOG_FILE" 2>&1 &
        LLAMA_CHILD_PID=$!
        echo "$LLAMA_CHILD_PID" > "$PID_FILE"

        trap cleanup_foreground INT TERM EXIT

        if ! wait_for_router_health "$LLAMA_CHILD_PID"; then
            exit 1
        fi

        generate_pi_snippet
        print_banner

        tail -n 20 -f "$LOG_FILE" &
        TAIL_PID=$!
        wait "$LLAMA_CHILD_PID" || true
        return 0
    fi

    nohup env "${env_kv[@]}" \
        llama-server "${SERVER_ARGS[@]}" >>"$LOG_FILE" 2>&1 </dev/null &
    local pid=$!
    echo "$pid" > "$PID_FILE"

    if ! wait_for_router_health "$pid"; then
        if is_pid_alive "$pid"; then
            kill -TERM "$pid" 2>/dev/null || true
            sleep 1
            is_pid_alive "$pid" && kill -KILL "$pid" 2>/dev/null || true
        fi
        rm -f "$PID_FILE"
        exit 1
    fi

    generate_pi_snippet
    log_success "Router started (PID $pid)."
}

stop_router() {
    local quiet_if_stopped="${1:-0}"

    if ! is_router_running; then
        rm -f "$PID_FILE"
        if [[ "$quiet_if_stopped" == "0" ]]; then
            log_info "Router is not running."
        fi
        return 0
    fi

    local pid
    pid="$(get_pid)"
    log_info "Stopping llama-server router (PID $pid)..."
    kill -TERM "$pid" 2>/dev/null || true

    local i
    for (( i = 0; i < 30; i++ )); do
        if ! is_pid_alive "$pid"; then
            break
        fi
        sleep 0.25
    done

    if is_pid_alive "$pid"; then
        log_warn "Router did not exit on SIGTERM; sending SIGKILL..."
        kill -KILL "$pid" 2>/dev/null || true
        sleep 0.5
    fi

    rm -f "$PID_FILE"
    log_success "Router stopped (Termux wake-lock preserved for other sessions)."
}

has_conflicting_explicit_flags() {
    read_router_env
    if [[ -n "${CLI_HOST:-$ENV_HOST}" ]] && [[ "${CLI_HOST:-$ENV_HOST}" != "$ENVFILE_HOST" ]]; then
        return 0
    fi
    if [[ -n "${CLI_PORT:-$ENV_PORT}" ]] && [[ "${CLI_PORT:-$ENV_PORT}" != "$ENVFILE_PORT" ]]; then
        return 0
    fi
    if [[ -n "${CLI_CTX:-$ENV_CTX}" ]] && [[ "${CLI_CTX:-$ENV_CTX}" != "$ENVFILE_CTX" ]]; then
        return 0
    fi
    if [[ -n "${CLI_THREADS:-$ENV_THREADS}" ]] && [[ "${CLI_THREADS:-$ENV_THREADS}" != "$ENVFILE_THREADS" ]]; then
        return 0
    fi
    if [[ -n "${CLI_MODELS_MAX:-$ENV_MODELS_MAX}" ]] && [[ "${CLI_MODELS_MAX:-$ENV_MODELS_MAX}" != "$ENVFILE_MODELS_MAX" ]]; then
        return 0
    fi
    if [[ -n "${CLI_BACKEND:-$ENV_BACKEND}" ]] && [[ "${CLI_BACKEND:-$ENV_BACKEND}" != "$ENVFILE_REQUESTED_BACKEND" ]]; then
        return 0
    fi
    if [[ -n "${CLI_GPU_LAYERS:-$ENV_GPU_LAYERS}" ]]; then
        local desired_ngl="${CLI_GPU_LAYERS:-$ENV_GPU_LAYERS}"
        [[ "$desired_ngl" == "auto" ]] && desired_ngl=""
        if [[ "$desired_ngl" != "$ENVFILE_GPU_LAYERS" ]]; then
            return 0
        fi
    fi
    if [[ -n "${CLI_VK_DISABLE_COOPMAT:-$ENV_VK_DISABLE_COOPMAT}" ]]; then
        local desired_no_cm
        desired_no_cm="$(normalize_bool "${CLI_VK_DISABLE_COOPMAT:-$ENV_VK_DISABLE_COOPMAT}")"
        if [[ "$desired_no_cm" != "${ENVFILE_VK_DISABLE_COOPMAT:-0}" ]]; then
            return 0
        fi
    fi
    if [[ -n "${CLI_VK_DISABLE_INT_DOT:-$ENV_VK_DISABLE_INT_DOT}" ]]; then
        local desired_no_id
        desired_no_id="$(normalize_bool "${CLI_VK_DISABLE_INT_DOT:-$ENV_VK_DISABLE_INT_DOT}")"
        if [[ "$desired_no_id" != "${ENVFILE_VK_DISABLE_INT_DOT:-0}" ]]; then
            return 0
        fi
    fi
    if [[ -n "${CLI_VK_DISABLE_F16:-$ENV_VK_DISABLE_F16}" ]]; then
        local desired_no_f16
        desired_no_f16="$(normalize_bool "${CLI_VK_DISABLE_F16:-$ENV_VK_DISABLE_F16}")"
        if [[ "$desired_no_f16" != "${ENVFILE_VK_DISABLE_F16:-0}" ]]; then
            return 0
        fi
    fi
    if [[ -n "${CLI_NO_AUTOLOAD:-$ENV_NO_AUTOLOAD}" ]]; then
        local desired_no_autoload
        desired_no_autoload="$(normalize_bool "${CLI_NO_AUTOLOAD:-$ENV_NO_AUTOLOAD}")"
        if [[ "$desired_no_autoload" != "$ENVFILE_NO_AUTOLOAD" ]]; then
            return 0
        fi
    fi
    if [[ -n "${CLI_NO_METRICS:-$ENV_NO_METRICS}" ]]; then
        local desired_no_metrics
        desired_no_metrics="$(normalize_bool "${CLI_NO_METRICS:-$ENV_NO_METRICS}")"
        if [[ "$desired_no_metrics" != "$ENVFILE_NO_METRICS" ]]; then
            return 0
        fi
    fi
    if [[ -n "${CLI_PROFILE:-$ENV_PROFILE}" ]]; then
        return 0
    fi
    local k_cli k_env
    for k_cli in \
        "CLI_PARALLEL:ENV_PARALLEL:ENVFILE_PARALLEL" \
        "CLI_FLASH_ATTN:ENV_FLASH_ATTN:ENVFILE_FLASH_ATTN" \
        "CLI_BATCH_SIZE:ENV_BATCH_SIZE:ENVFILE_BATCH_SIZE" \
        "CLI_UBATCH_SIZE:ENV_UBATCH_SIZE:ENVFILE_UBATCH_SIZE" \
        "CLI_CACHE_TYPE_K:ENV_CACHE_TYPE_K:ENVFILE_CACHE_TYPE_K" \
        "CLI_CACHE_TYPE_V:ENV_CACHE_TYPE_V:ENVFILE_CACHE_TYPE_V" \
        "CLI_REASONING_BUDGET:ENV_REASONING_BUDGET:ENVFILE_REASONING_BUDGET" \
        "CLI_REASONING_FORMAT:ENV_REASONING_FORMAT:ENVFILE_REASONING_FORMAT" \
        "CLI_REASONING_PRESERVE:ENV_REASONING_PRESERVE:ENVFILE_REASONING_PRESERVE" \
        "CLI_TEMP:ENV_TEMP:ENVFILE_TEMP" \
        "CLI_TOP_P:ENV_TOP_P:ENVFILE_TOP_P" \
        "CLI_MIN_P:ENV_MIN_P:ENVFILE_MIN_P" \
        "CLI_TOP_K:ENV_TOP_K:ENVFILE_TOP_K" \
        "CLI_REPEAT_PENALTY:ENV_REPEAT_PENALTY:ENVFILE_REPEAT_PENALTY" \
        "CLI_SLEEP_IDLE:ENV_SLEEP_IDLE:ENVFILE_SLEEP_IDLE" \
        "CLI_API_KEY:ENV_API_KEY:ENVFILE_API_KEY" \
        "CLI_EXTRA_ARGS:ENV_EXTRA_ARGS:ENVFILE_EXTRA_ARGS"; do
        local cvar="${k_cli%%:*}"
        local rest="${k_cli#*:}"
        local evar="${rest%%:*}"
        local fvar="${rest#*:}"
        local desired="${!cvar:-${!evar}}"
        if [[ -n "$desired" ]] && [[ "$desired" != "${!fvar}" ]]; then
            return 0
        fi
    done
    return 1
}

run_up_wizard_prompts() {
    if [[ ! -t 0 ]] || [[ "$SUB_YES" == "1" ]]; then
        return 0
    fi

    if ! is_router_running; then
        if [[ -z "$PROFILE" ]]; then
            local cur_star="mobile-balanced (default optimized)"
            local existing_star
            existing_star="$(get_section_profile_tag "*")"
            if [[ -n "$existing_star" ]]; then
                cur_star="${existing_star} (active in models.ini)"
            elif [[ -f "$MODELS_INI_FILE" ]] && [[ -s "$MODELS_INI_FILE" ]]; then
                cur_star="existing models.ini"
            fi
            while true; do
                ui_header "Inference Profile" "Current: ${cur_star}"
                ui_menu_item "1" "Keep / default [default]" "Use current or mobile-balanced"
                ui_menu_item "2" "Choose saved/built-in" "mobile-coding, fast-chat, etc."
                ui_menu_item "3" "Compose custom profile" "Interactive 4-group wizard"
                ui_footer
                local pchoice=""
                read -r -p "Profile option [1]: " pchoice || true
                pchoice="${pchoice:-1}"
                case "$pchoice" in
                    1|"")
                        if [[ ! -f "$MODELS_INI_FILE" ]] || [[ ! -s "$MODELS_INI_FILE" ]]; then
                            PROFILE="mobile-balanced"
                        fi
                        break
                        ;;
                    2)
                        local prc=0
                        PROFILE="$(prompt_select_profile "Select Server Profile" 1)" || prc=$?
                        if (( prc != 0 )) || [[ -z "$PROFILE" ]]; then
                            continue
                        fi
                        break
                        ;;
                    3)
                        local crc=0
                        run_profile_composer "" "" "0" || crc=$?
                        if (( crc != 0 )) || [[ -z "$COMPOSER_RESULT_PROFILE" ]]; then
                            continue
                        fi
                        PROFILE="$COMPOSER_RESULT_PROFILE"
                        break
                        ;;
                    *)
                        log_warn "Unrecognized option '$pchoice'; using default."
                        break
                        ;;
                esac
            done
        fi

        ui_header "Runtime Summary"
        ui_kv "Endpoint" "${HOST}:${PORT}"
        ui_kv "Engine" "ctx=${CTX} threads=${THREADS} max=${MODELS_MAX}"
        local custom_rt=""
        read -r -p "Customize runtime values? [y/N]: " custom_rt || true
        if [[ "${custom_rt,,}" =~ ^(y|yes)$ ]]; then
            local val=""
            read -r -p "  Host [${HOST}]: " val || true
            [[ -n "$val" ]] && HOST="$val"
            read -r -p "  Port [${PORT}]: " val || true
            [[ -n "$val" ]] && PORT="$val"
            read -r -p "  Context (-c) [${CTX}]: " val || true
            [[ -n "$val" ]] && CTX="$val"
            read -r -p "  Threads (-t) [${THREADS}]: " val || true
            [[ -n "$val" ]] && THREADS="$val"
            read -r -p "  Models max [${MODELS_MAX}]: " val || true
            [[ -n "$val" ]] && MODELS_MAX="$val"
            read -r -p "  Think budget [-1/0/N]: " val || true
            [[ -n "$val" ]] && REASONING_BUDGET="$val"
            read -r -p "  Temp [${TEMP:-profile}]: " val || true
            [[ -n "$val" ]] && TEMP="$val"
            read -r -p "  Idle sleep (s) [${SLEEP_IDLE:-profile}]: " val || true
            [[ -n "$val" ]] && SLEEP_IDLE="$val"
            validate_runtime_options
        fi
    fi

    if [[ -z "$SUB_REPO" ]]; then
        local existing_count
        existing_count="$(count_local_gguf_files)"
        if (( existing_count > 0 )); then
            printf '\nFound %s local GGUF model(s) in %s:\n' "$existing_count" "$MODELS_DIR"
            local f
            while IFS= read -r f; do
                [[ -n "$f" ]] && printf '  - %s (%s)\n' "$(basename "$f")" "$(format_bytes "$(file_size_bytes "$f")")"
            done < <(list_local_gguf_files)
            local pull_more=""
            read -r -p "Download another model from Hugging Face? [y/N]: " pull_more || true
            if [[ "${pull_more,,}" =~ ^(y|yes)$ ]]; then
                read -r -p "Hugging Face repo (e.g. unsloth/Qwen3-4B-GGUF): " SUB_REPO || true
                if [[ -n "$SUB_REPO" ]]; then
                    read -r -p "Quantization filter [${DEFAULT_HF_QUANT}]: " SUB_QUANT || true
                    SUB_QUANT="${SUB_QUANT:-$DEFAULT_HF_QUANT}"
                fi
            fi
        else
            printf '\nNo GGUF models found in %s.\n' "$MODELS_DIR"
            local repo_in=""
            read -r -p "Hugging Face repo to download [${DEFAULT_HF_REPO}]: " repo_in || true
            SUB_REPO="${repo_in:-$DEFAULT_HF_REPO}"
            local quant_in=""
            read -r -p "Quantization filter [${DEFAULT_HF_QUANT}]: " quant_in || true
            SUB_QUANT="${quant_in:-$DEFAULT_HF_QUANT}"
        fi
    fi
}

cmd_up() {
    resolve_effective_config server

    if is_router_running && has_conflicting_explicit_flags; then
        log_warn "Router is already running with different settings (${ENVFILE_HOST}:${ENVFILE_PORT}, backend=${ENVFILE_REQUESTED_BACKEND}, ctx=${ENVFILE_CTX}, models-max=${ENVFILE_MODELS_MAX})."
        log_error "Run './${SCRIPT_NAME} restart [new-options]' to apply updated runtime flags."
        exit 1
    fi

    cmd_setup
    run_up_wizard_prompts

    local pulled_new="0"
    if [[ -n "$SUB_REPO" ]]; then
        download_hf_model "$SUB_REPO" "$SUB_FILE" "$SUB_QUANT" "$SUB_NAME"
        pulled_new="1"
    elif [[ "$(count_local_gguf_files)" == "0" ]]; then
        log_info "No .gguf models found in $MODELS_DIR; downloading default model ($DEFAULT_HF_REPO $DEFAULT_HF_QUANT)..."
        download_hf_model "$DEFAULT_HF_REPO" "" "$DEFAULT_HF_QUANT" ""
        pulled_new="1"
    else
        log_info "Existing GGUF models detected in $MODELS_DIR; skipping default download."
    fi

    if is_router_running; then
        resolve_effective_config client
        log_info "Router is already running (PID $(get_pid)); refreshing state idempotently..."
        if [[ "$pulled_new" == "1" ]]; then
            reload_router_models || true
        else
            generate_pi_snippet
        fi
        print_banner
        return 0
    fi

    if [[ -n "$PROFILE" ]]; then
        apply_profile_to_target "$PROFILE" "*"
        ensure_runtime_prereqs
    else
        apply_models_ini_star_runtime_overrides
        ensure_runtime_prereqs
    fi

    start_router
    if [[ "$FOREGROUND" != "1" ]]; then
        print_banner
    fi
}

cmd_start() {
    resolve_effective_config server
    if [[ -n "$PROFILE" ]]; then
        apply_profile_runtime_overrides "$PROFILE"
    else
        apply_models_ini_star_runtime_overrides
    fi
    ensure_runtime_prereqs
    if [[ -n "$PROFILE" ]]; then
        apply_profile_to_target "$PROFILE" "*"
    fi
    start_router
    if [[ "$FOREGROUND" != "1" ]]; then
        print_banner
    fi
}

cmd_stop() {
    resolve_effective_config client
    stop_router 0
    if [[ "$SUB_RELEASE_WAKELOCK" == "1" ]]; then
        release_wake_lock
        log_success "Termux wake-lock released."
    fi
}

cmd_restart() {
    resolve_effective_config client
    if [[ -n "$PROFILE" ]]; then
        apply_profile_runtime_overrides "$PROFILE"
    else
        apply_models_ini_star_runtime_overrides
    fi
    stop_router 1
    ensure_runtime_prereqs
    if [[ -n "$PROFILE" ]]; then
        apply_profile_to_target "$PROFILE" "*"
    fi
    start_router
    if [[ "$FOREGROUND" != "1" ]]; then
        print_banner
    fi
}

cmd_status() {
    resolve_effective_config client
    if is_router_running; then
        local pid
        pid="$(get_pid)"
        printf 'Status     : RUNNING (PID %s)\n' "$pid"
        printf 'Base URL   : %s\n' "$(base_url)"
        printf 'Router UI  : %s\n' "$(root_url)"
        printf 'Backend    : %s (requested: %s, device: %s)\n' "$ACTIVE_BACKEND" "$REQUESTED_BACKEND" "${ACTIVE_DEVICE:-none}"
        printf 'GPU Layers : %s%s\n' "$(effective_gpu_layers_value "$ACTIVE_BACKEND" "$GPU_LAYERS")" "$([[ "$ACTIVE_BACKEND" == "vulkan" && "$VK_DISABLE_COOPMAT" == "1" ]] && echo ' (coopmat disabled)' || echo '')"
        printf 'Context    : %s\n' "$CTX"
        printf 'Models Max : %s\n' "$MODELS_MAX"
        local preset_label="off"
        if [[ "$ENVFILE_PRESET_ACTIVE" == "1" ]]; then
            local active_prof=""
            active_prof="$(get_section_profile_tag "*")"
            if [[ -n "$active_prof" ]]; then
                preset_label="on ($MODELS_INI_FILE, [*]=$active_prof)"
            else
                preset_label="on ($MODELS_INI_FILE)"
            fi
        fi
        printf 'Presets    : %s\n' "$preset_label"
        printf 'Workdir    : %s\n' "$LLAMA_WORKDIR"
        if command -v jq >/dev/null 2>&1; then
            printf '\n'
            print_models_table
        fi
    else
        printf 'Status     : STOPPED\n'
        printf 'Workdir    : %s\n' "$LLAMA_WORKDIR"
        if [[ -s "$MODELS_INI_FILE" ]]; then
            local stopped_prof=""
            stopped_prof="$(get_section_profile_tag "*")"
            if [[ -n "$stopped_prof" ]]; then
                printf 'Presets    : %s ([*]=%s)\n' "$MODELS_INI_FILE" "$stopped_prof"
            else
                printf 'Presets    : %s\n' "$MODELS_INI_FILE"
            fi
        fi
        if [[ -d "$MODELS_DIR" ]]; then
            printf 'Local GGUF : %s\n' "$(count_local_gguf_files)"
        fi
        return 1
    fi
}

cmd_logs() {
    resolve_effective_config client
    if [[ ! -f "$LOG_FILE" ]]; then
        log_error "Log file does not exist yet: $LOG_FILE"
        exit 1
    fi
    if [[ "$SUB_FOLLOW" == "1" ]]; then
        tail -n "$SUB_LOG_LINES" -f "$LOG_FILE"
    else
        tail -n "$SUB_LOG_LINES" "$LOG_FILE"
    fi
}

cmd_url() {
    resolve_effective_config client
    base_url
}

infer_hf_repo_for_model() {
    local stem="$1"
    local base_name="$stem"
    base_name="$(basename "$base_name")"
    base_name="${base_name%.gguf}"
    # Strip common trailing GGUF quantization tags (e.g. -Q4_0, -Q4_K_M, -UD-Q4_K_XL, -IQ4_XS)
    local stripped
    stripped="$(sed -E 's/[-_](UD[-_])?(IQ[0-9]_[A-Z0-9]+|Q[0-9]+(_[A-Z0-9]+)*|BF16|F16|FP16|F32)$//I' <<<"$base_name")"
    if [[ -n "$stripped" ]] && [[ "$stripped" != "$base_name" ]]; then
        printf 'unsloth/%s-GGUF\n' "$stripped"
    fi
}

cmd_vision() {
    resolve_effective_config client
    init_workdir

    local sub="${POSITIONAL_ARGS[0]:-status}"
    local query="${POSITIONAL_ARGS[1]:-}"
    case "$sub" in
        status|list|ls|enable|on|disable|off) ;;
        *)
            # Convenience: allow `vision <model-id>` to mean status or show usage cleanly
            log_error "Unknown vision action '$sub' (expected: status, enable, disable)."
            exit 1
            ;;
    esac

    local files=() f
    while IFS= read -r f; do
        [[ -n "$f" ]] && files+=("$f")
    done < <(list_local_gguf_files)

    if [[ "$sub" == "status" || "$sub" == "list" || "$sub" == "ls" ]]; then
        ui_header "Vision / Multimodal Status" "$(pretty_path "$MMPROJ_DIR")"
        if (( ${#files[@]} == 0 )); then
            printf '  (no .gguf models in %s)\n' "$(pretty_path "$MODELS_DIR")"
            return 0
        fi
        local rel stem mm_info mm_state mm_path mm_sz raw_mm
        for f in "${files[@]}"; do
            rel="${f#"$MODELS_DIR"/}"
            stem="${rel%.gguf}"
            raw_mm="$(get_models_ini_key "$stem" "mmproj")"
            if [[ -z "$raw_mm" ]]; then
                raw_mm="$(get_models_ini_key "$(basename "$stem")" "mmproj")"
            fi
            mm_info="$(resolve_available_mmproj_for_model "$stem" || true)"
            if [[ -n "$mm_info" ]]; then
                mm_state="${mm_info%%$'\t'*}"
                mm_path="${mm_info#*$'\t'}"
                mm_sz="$(format_bytes "$(file_size_bytes "$mm_path")")"
                if [[ "$mm_state" == "active" ]]; then
                    printf '  %bON%b  %s\n      %b%s (%s)%b\n' "$GREEN" "$NC" "$stem" "$DIM" "$(pretty_path "$mm_path")" "$mm_sz" "$NC"
                else
                    printf '  %bOFF%b %s %b(projector cached)%b\n      %b%s (%s)%b\n' "$YELLOW" "$NC" "$stem" "$DIM" "$NC" "$DIM" "$(pretty_path "$mm_path")" "$mm_sz" "$NC"
                fi
            elif [[ -n "$raw_mm" ]]; then
                printf '  %bBROKEN%b  %s\n      %bmissing: %s%b\n' "$YELLOW" "$NC" "$stem" "$DIM" "$(pretty_path "$raw_mm")" "$NC"
            else
                printf '  %bOFF%b %s\n' "$DIM" "$NC" "$stem"
            fi
        done
        ui_footer
        return 0
    fi

    if (( ${#files[@]} == 0 )); then
        log_error "No .gguf models found in $MODELS_DIR."
        exit 1
    fi

    local target_file=""
    if [[ -n "$query" ]]; then
        local matches=() q_lower="${query,,}"
        for f in "${files[@]}"; do
            local rel="${f#"$MODELS_DIR"/}"
            if [[ "$rel" == "$query" ]] || [[ "${rel%.gguf}" == "$query" ]] || [[ "$(basename "${rel%.gguf}")" == "$query" ]]; then
                matches=("$f")
                break
            elif [[ "${rel,,}" == *"$q_lower"* ]]; then
                matches+=("$f")
            fi
        done
        if (( ${#matches[@]} == 0 )); then
            log_error "No local model matched '$query' in $MODELS_DIR."
            exit 1
        elif (( ${#matches[@]} > 1 )); then
            log_error "Ambiguous pattern '$query' matched multiple models."
            exit 1
        fi
        target_file="${matches[0]}"
    else
        if [[ ! -t 0 ]]; then
            log_error "Missing <model-id>: ./${SCRIPT_NAME} vision ${sub} <model-id>"
            exit 1
        fi
        ui_header "Select Model (vision ${sub})"
        local idx
        for (( idx = 0; idx < ${#files[@]}; idx++ )); do
            local rel="${files[$idx]#"$MODELS_DIR"/}"
            local stem="${rel%.gguf}"
            local mm_i state="OFF"
            mm_i="$(resolve_available_mmproj_for_model "$stem" || true)"
            if [[ "$mm_i" == active$'\t'* ]]; then
                state="ON"
            elif [[ "$mm_i" == saved$'\t'* ]]; then
                state="OFF (cached)"
            fi
            ui_menu_item "$((idx + 1))" "$stem" "vision: ${state}"
        done
        ui_menu_item "0" "Cancel"
        ui_footer
        local pick=""
        while true; do
            read -r -p "Model [0-${#files[@]}, def 0]: " pick || true
            pick="${pick:-0}"
            if [[ "$pick" == "0" || "${pick,,}" == "q" || "${pick,,}" == "b" || "${pick,,}" == "back" ]]; then
                return 0
            fi
            if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= ${#files[@]} )); then
                target_file="${files[$((pick - 1))]}"
                break
            fi
            printf 'Enter a number between 0 and %d.\n' "${#files[@]}" >&2
        done
    fi

    local model_stem
    model_stem="$(basename "${target_file%.gguf}")"

    if [[ "$sub" == "disable" || "$sub" == "off" ]]; then
        local cur_mm deleted_mm="0"
        cur_mm="$(get_models_ini_key "$model_stem" "mmproj")"
        [[ -z "$cur_mm" ]] && cur_mm="$(get_models_ini_meta_comment "$model_stem" "mmproj")"
        remove_models_ini_key "$model_stem" "mmproj" || true
        log_success "Disabled vision for [${model_stem}] in $MODELS_INI_FILE."
        if [[ -n "$cur_mm" ]] && [[ -f "$cur_mm" ]]; then
            local abs_mm_dir abs_mm
            abs_mm_dir="$(cd "$MMPROJ_DIR" && pwd -P)"
            abs_mm="$(cd "$(dirname "$cur_mm")" && pwd -P)/$(basename "$cur_mm")"
            if [[ "$abs_mm" == "${abs_mm_dir}/"* ]]; then
                local mm_sz_s
                mm_sz_s="$(format_bytes "$(file_size_bytes "$abs_mm")")"
                if confirm_action "Also delete projector file '${abs_mm}' (${mm_sz_s}) to free space?"; then
                    rm -f "$abs_mm" "${abs_mm}.part"
                    remove_models_ini_meta_comment "$model_stem" "mmproj" || true
                    deleted_mm="1"
                    log_success "Removed projector: $abs_mm"
                fi
            fi
            if [[ "$deleted_mm" != "1" ]]; then
                set_models_ini_meta_comment "$model_stem" "mmproj" "$cur_mm"
                log_info "Projector kept on disk; re-enable anytime with 'vision enable ${model_stem}' or 'load ${model_stem} --mmproj'."
            fi
        else
            remove_models_ini_meta_comment "$model_stem" "mmproj" || true
        fi
        if is_router_running; then
            reload_router_models || true
        fi
        return 0
    fi

    # Fast path: re-enable an already-downloaded projector without hitting Hugging Face
    if [[ -z "$SUB_MMPROJ_FILE" ]] && [[ -z "$SUB_REPO" ]]; then
        local cached_info=""
        cached_info="$(resolve_available_mmproj_for_model "$model_stem" || true)"
        if [[ -n "$cached_info" ]]; then
            local cached_state="${cached_info%%$'\t'*}"
            local cached_path="${cached_info#*$'\t'}"
            if [[ "$cached_state" == "active" ]]; then
                log_success "Vision is already enabled for [${model_stem}] -> $(pretty_path "$cached_path")"
                return 0
            fi
            set_models_ini_key "$model_stem" "mmproj" "$cached_path"
            remove_models_ini_meta_comment "$model_stem" "mmproj" || true
            log_success "Re-enabled vision for [${model_stem}] using cached projector: $(pretty_path "$cached_path")"
            if is_router_running; then
                if [[ "$ENVFILE_PRESET_ACTIVE" == "1" ]]; then
                    reload_router_models || true
                    log_info "Reload the model in Llama Chat (or run: llm-server load ${model_stem}) to activate image uploads."
                else
                    log_warn "Running router was started without --models-preset. Run './${SCRIPT_NAME} restart' to activate vision."
                fi
            fi
            return 0
        fi
    fi

    # Enable vision: download mmproj into $MMPROJ_DIR and link in models.ini
    load_hf_token
    local repo="$SUB_REPO"
    local inferred_repo=""
    inferred_repo="$(infer_hf_repo_for_model "$model_stem" || true)"
    if [[ -z "$repo" ]]; then
        if [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
            read -r -p "Hugging Face repo for '${model_stem}' [${inferred_repo}]: " repo || true
            repo="${repo:-$inferred_repo}"
        else
            repo="$inferred_repo"
        fi
    fi
    if [[ -z "$repo" ]] || [[ "$repo" != */* ]]; then
        log_error "Missing or invalid Hugging Face repo. Pass --repo <owner>/<repo>."
        exit 1
    fi

    fetch_hf_tree_json "$repo" || exit 1
    local entry=""
    entry="$(pick_best_mmproj_from_tree "$LAST_HF_TREE_JSON" "$SUB_MMPROJ_FILE" || true)"
    if [[ -z "$entry" ]]; then
        log_error "No matching mmproj .gguf projector found in '${repo}'."
        exit 1
    fi

    local mm_remote mm_size model_sz mm_sz_str total_note=""
    mm_remote="${entry%%$'\t'*}"
    mm_size="${entry#*$'\t'}"
    model_sz="$(file_size_bytes "$target_file")"
    mm_sz_str="$(format_bytes "$mm_size")"
    if [[ "$model_sz" =~ ^[0-9]+$ ]] && [[ "$mm_size" =~ ^[0-9]+$ ]]; then
        total_note=" (combined weights: ~$(format_bytes "$((model_sz + mm_size))"))"
    fi
    if ! confirm_action "Download $(basename "$mm_remote") (${mm_sz_str})${total_note} and enable vision for '${model_stem}'?"; then
        log_info "Cancelled vision setup."
        return 0
    fi

    local mm_dest="${MMPROJ_DIR}/${model_stem}-mmproj.gguf"
    download_hf_file_to "$repo" "$mm_remote" "$mm_dest" "vision projector" || exit 1
    set_models_ini_key "$model_stem" "mmproj" "$mm_dest"
    remove_models_ini_meta_comment "$model_stem" "mmproj" || true
    log_success "Enabled vision for [${model_stem}] -> $mm_dest"

    if is_router_running; then
        if [[ "$ENVFILE_PRESET_ACTIVE" == "1" ]]; then
            reload_router_models || true
            log_info "Reload the model in Llama Chat (or run: llm-server load ${model_stem}) to activate image uploads."
        else
            log_warn "Running router was started without --models-preset. Run './${SCRIPT_NAME} restart' to activate vision."
        fi
    else
        log_info "Start the router ('./${SCRIPT_NAME} start' or 'pocketcode chat -y') to use vision in Llama Chat."
    fi
}

cmd_chat() {
    resolve_effective_config client

    if ! is_router_running && ! port_is_listening; then
        if [[ "$SUB_YES" == "1" ]]; then
            log_info "Router is not running; starting it now..."
            cmd_start
            resolve_effective_config client
        elif [[ -t 0 ]]; then
            if confirm_action "Router is not running. Start it now?"; then
                cmd_start
                resolve_effective_config client
            else
                log_info "Cancelled. Start the router later with: ./${SCRIPT_NAME} start"
                return 0
            fi
        else
            log_error "Router is not running. Start it with './${SCRIPT_NAME} start' (or re-run 'chat -y')."
            exit 1
        fi
    fi

    if [[ "$NO_UI" == "1" ]]; then
        log_warn "Router is running with --no-ui (LLAMA_NO_UI=1); built-in Llama Chat is disabled."
        log_info "Restart without --no-ui to enable it: ./${SCRIPT_NAME} restart --ui"
        exit 1
    fi

    local ui_host="$HOST"
    if [[ "$ui_host" == "0.0.0.0" || "$ui_host" == "::" ]]; then
        ui_host="127.0.0.1"
    fi
    local ui_url="http://${ui_host}:${PORT}"

    printf 'Chat UI    : %s\n' "$ui_url"
    if [[ -n "$API_KEY" ]]; then
        log_info "API key auth is enabled (LLAMA_API_KEY is set). Enter your key in Llama Chat Settings after the page opens."
    fi

    if command -v termux-open-url >/dev/null 2>&1; then
        if termux-open-url "$ui_url" >/dev/null 2>&1; then
            log_success "Opened Llama Chat in your browser."
        else
            log_warn "Could not launch browser automatically. Open this URL manually: ${ui_url}"
        fi
    else
        log_info "Open this URL in your browser: ${ui_url}"
    fi
}

# ------------------------------------------------------------------------------
# Realtime Model, Context, Token & Process Resource Telemetry (`stats`)
# ------------------------------------------------------------------------------
now_ms() {
    local d sec nsec
    d="$(date '+%s %N' 2>/dev/null || date +%s)"
    sec="${d%% *}"
    nsec="${d#* }"
    if [[ "$nsec" != "$sec" ]] && [[ "$nsec" =~ ^[0-9]{3,} ]]; then
        printf '%s%s\n' "$sec" "${nsec:0:3}"
    else
        echo "$(( sec * 1000 ))"
    fi
}

format_int_commas() {
    local n="${1:-0}"
    if [[ ! "$n" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; then
        echo "$n"
        return
    fi
    awk -v val="$n" 'BEGIN {
        v = sprintf("%.0f", val);
        len = length(v);
        out = "";
        c = 0;
        for (i = len; i >= 1; i--) {
            ch = substr(v, i, 1);
            if (ch == "-") { out = ch out; break; }
            if (c > 0 && c % 3 == 0) out = "," out;
            out = ch out;
            c++;
        }
        print out;
    }'
}

read_system_mem_summary() {
    if [[ ! -r /proc/meminfo ]]; then
        echo "unavailable"
        return 0
    fi
    awk '
        /^MemTotal:/     { total=$2 }
        /^MemAvailable:/ { avail=$2 }
        END {
            if (total > 0) {
                used = total - avail;
                pct = (used * 100.0) / total;
                printf "%.2f GiB / %.2f GiB (%.1f%%)", used / 1048576.0, total / 1048576.0, pct;
            } else {
                print "unavailable";
            }
        }
    ' /proc/meminfo 2>/dev/null || echo "unavailable"
}

read_total_cpu_jiffies() {
    if [[ ! -r /proc/stat ]]; then
        echo "-"
        return 0
    fi
    local _lbl u n s id io irq sirq st g gn _rest
    if IFS=' ' read -r _lbl u n s id io irq sirq st g gn _rest </proc/stat 2>/dev/null; then
        echo "$(( ${u:-0} + ${n:-0} + ${s:-0} + ${id:-0} + ${io:-0} + ${irq:-0} + ${sirq:-0} + ${st:-0} + ${g:-0} + ${gn:-0} ))"
    else
        echo "-"
    fi
}

# Prints header line: META\t<total_cpu_jiffies>\t<ts_ms>\t<nproc>\t<clk_tck>
# Followed by per-process lines: PROC\t<pid>\t<ppid>\t<role>\t<proc_jiffies>\t<rss_kb>\t<threads>
sample_proc_tree_snapshot() {
    local root_pid="$1"
    local total_jiffies ts_ms cpu_cores clk_tck
    total_jiffies="$(read_total_cpu_jiffies)"
    ts_ms="$(now_ms)"
    cpu_cores="$(nproc 2>/dev/null || echo 1)"
    [[ "$cpu_cores" =~ ^[1-9][0-9]*$ ]] || cpu_cores="1"
    clk_tck="$(getconf CLK_TCK 2>/dev/null || echo 100)"
    [[ "$clk_tck" =~ ^[1-9][0-9]*$ ]] || clk_tck="100"

    printf 'META\t%s\t%s\t%s\t%s\n' "$total_jiffies" "$ts_ms" "$cpu_cores" "$clk_tck"

    local p stat_line after _st ppid _f3 _f4 _f5 _f6 _f7 _f8 _f9 _f10 _f11 ut st _rest pid jiffies
    local all_rows=()
    for p in /proc/[0-9]*; do
        [[ -r "$p/stat" ]] || continue
        stat_line=""
        IFS= read -r stat_line < "$p/stat" 2>/dev/null || continue
        [[ -n "$stat_line" ]] || continue
        pid="${p#/proc/}"
        after="${stat_line##*) }"
        IFS=' ' read -r _st ppid _f3 _f4 _f5 _f6 _f7 _f8 _f9 _f10 _f11 ut st _rest <<<"$after" || continue
        [[ "$ppid" =~ ^[0-9]+$ ]] || continue
        [[ "$ut" =~ ^[0-9]+$ ]] || ut="0"
        [[ "$st" =~ ^[0-9]+$ ]] || st="0"
        all_rows+=("${pid}"$'\t'"${ppid}"$'\t'"$(( ut + st ))")
    done

    # BFS from root_pid to find router + spawned worker processes
    local tree_pids=("$root_pid")
    local changed="1"
    while [[ "$changed" == "1" ]]; do
        changed="0"
        local row
        for row in ${all_rows[@]+"${all_rows[@]}"}; do
            IFS=$'\t' read -r pid ppid jiffies <<<"$row"
            local is_parent_in="0" tp
            for tp in "${tree_pids[@]}"; do
                if [[ "$ppid" == "$tp" ]]; then
                    is_parent_in="1"
                    break
                fi
            done
            if [[ "$is_parent_in" == "1" ]]; then
                local already="0"
                for tp in "${tree_pids[@]}"; do
                    if [[ "$pid" == "$tp" ]]; then
                        already="1"
                        break
                    fi
                done
                if [[ "$already" == "0" ]]; then
                    tree_pids+=("$pid")
                    changed="1"
                fi
            fi
        done
    done

    local row
    for row in ${all_rows[@]+"${all_rows[@]}"}; do
        IFS=$'\t' read -r pid ppid jiffies <<<"$row"
        local in_tree="0" tp
        for tp in "${tree_pids[@]}"; do
            if [[ "$pid" == "$tp" ]]; then
                in_tree="1"
                break
            fi
        done
        [[ "$in_tree" == "1" ]] || continue

        local role="worker"
        [[ "$pid" == "$root_pid" ]] && role="router"

        local rss_kb="0" threads="1"
        if [[ -r "/proc/${pid}/status" ]]; then
            local sk sv _srest
            while IFS=$':\t ' read -r sk sv _srest; do
                case "$sk" in
                    VmRSS)   [[ "$sv" =~ ^[0-9]+$ ]] && rss_kb="$sv" ;;
                    Threads) [[ "$sv" =~ ^[0-9]+$ ]] && threads="$sv" ;;
                esac
            done < "/proc/${pid}/status" 2>/dev/null || true
        fi
        printf 'PROC\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$ppid" "$role" "$jiffies" "$rss_kb" "$threads"
    done
}

parse_prom_metrics() {
    awk '
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        {
            name = $1;
            sub(/\{.*$/, "", name);
            val = $NF;
            if (name == "llamacpp:prompt_tokens_total")       prompt_tot = val;
            else if (name == "llamacpp:tokens_predicted_total" || name == "llamacpp:predicted_tokens_total") pred_tot = val;
            else if (name == "llamacpp:prompt_tokens_seconds")   prompt_tps = val;
            else if (name == "llamacpp:predicted_tokens_seconds" || name == "llamacpp:tokens_predicted_seconds") pred_tps = val;
            else if (name == "llamacpp:kv_cache_usage_ratio")    kv_ratio = val;
            else if (name == "llamacpp:kv_cache_tokens")         kv_tokens = val;
            else if (name == "llamacpp:requests_processing")     reqs_proc = val;
            else if (name == "llamacpp:requests_deferred")       reqs_def = val;
        }
        END {
            printf "%.0f\t%.0f\t%s\t%s\t%s\t%s\t%.0f\t%.0f\n",
                (prompt_tot != "" ? prompt_tot + 0 : 0),
                (pred_tot   != "" ? pred_tot + 0   : 0),
                (prompt_tps != "" ? prompt_tps     : "0"),
                (pred_tps   != "" ? pred_tps       : "0"),
                (kv_ratio   != "" ? kv_ratio       : "-"),
                (kv_tokens  != "" ? sprintf("%.0f", kv_tokens + 0) : "-"),
                (reqs_proc  != "" ? reqs_proc + 0  : 0),
                (reqs_def   != "" ? reqs_def + 0   : 0);
        }
    '
}

render_stats_snapshot() {
    local router_pid="$1"
    local snap1="$2"
    local snap2="$3"

    # Extract META1 & META2
    local m1_total m1_ts m1_cores m1_tck
    local m2_total m2_ts m2_cores m2_tck
    IFS=$'\t' read -r _ m1_total m1_ts m1_cores m1_tck < <(printf '%s\n' "$snap1" | grep '^META' | head -n1)
    IFS=$'\t' read -r _ m2_total m2_ts m2_cores m2_tck < <(printf '%s\n' "$snap2" | grep '^META' | head -n1)

    local dt_ms=$(( m2_ts - m1_ts ))
    (( dt_ms <= 0 )) && dt_ms=1
    local d_sys_total=""
    if [[ "$m1_total" != "-" ]] && [[ "$m2_total" != "-" ]] && [[ -n "$m1_total" ]] && [[ -n "$m2_total" ]] && (( m2_total > m1_total )); then
        d_sys_total=$(( m2_total - m1_total ))
    fi

    # Build lookup of jiffies in snap1
    declare -A prev_proc_jiff
    local kind pid ppid role jiff rss_kb thr
    while IFS=$'\t' read -r kind pid ppid role jiff rss_kb thr; do
        [[ "$kind" == "PROC" ]] || continue
        prev_proc_jiff["$pid"]="$jiff"
    done <<<"$snap1"

    local total_rss_kb=0
    local total_cpu_pct="0.0"
    local proc_lines=()
    while IFS=$'\t' read -r kind pid ppid role jiff rss_kb thr; do
        [[ "$kind" == "PROC" ]] || continue
        total_rss_kb=$(( total_rss_kb + rss_kb ))
        local p_prev="${prev_proc_jiff[$pid]:-$jiff}"
        local d_proc=$(( jiff - p_prev ))
        (( d_proc < 0 )) && d_proc=0

        local cpu_pct
        if [[ -n "$d_sys_total" ]]; then
            cpu_pct="$(awk -v dp="$d_proc" -v dt="$d_sys_total" -v c="$m2_cores" 'BEGIN { printf "%.1f", (dp * 100.0 * c) / dt }')"
        else
            cpu_pct="$(awk -v dp="$d_proc" -v ms="$dt_ms" -v hz="$m2_tck" 'BEGIN { printf "%.1f", (dp * 100000.0) / (ms * hz) }')"
        fi
        total_cpu_pct="$(awk -v a="$total_cpu_pct" -v b="$cpu_pct" 'BEGIN { printf "%.1f", a + b }')"
        proc_lines+=("$(printf '  %-6s %-6s %5s%%  %-9s %st' "$role" "$pid" "$cpu_pct" "$(format_bytes "$(( rss_kb * 1024 ))")" "$thr")")
    done <<<"$snap2"

    local total_rss_str sys_mem_str
    total_rss_str="$(format_bytes "$(( total_rss_kb * 1024 ))")"
    sys_mem_str="$(read_system_mem_summary)"

    # Query router models
    local models_json=""
    models_json="$(api_get "/models" 2>/dev/null || true)"
    local loaded_ids=()
    local loading_ids=()
    local total_models=0
    if [[ -n "$models_json" ]] && jq -e '.data' >/dev/null 2>&1 <<<"$models_json"; then
        total_models="$(jq '.data | length' <<<"$models_json")"
        local mid mstatus
        while IFS=$'\t' read -r mid mstatus; do
            [[ -n "$mid" ]] || continue
            if [[ "$mstatus" == "loaded" ]]; then
                loaded_ids+=("$mid")
            elif [[ "$mstatus" == "loading" ]]; then
                loading_ids+=("$mid")
            fi
        done < <(jq -r '.data[]? | "\(.id)\t\(.status.value // .status // "unknown")"' <<<"$models_json")
    fi

    # Collect per-model telemetry into buffer BEFORE writing to screen (zero flicker)
    local cols rule_w watch_tty="0"
    cols="$(term_width)"
    rule_w="$cols"
    (( rule_w > 54 )) && rule_w=54
    [[ "$SUB_WATCH" == "1" ]] && [[ -t 1 ]] && watch_tty="1"

    local clr_eol="" clr_below="" term_home=""
    if [[ "$watch_tty" == "1" ]]; then
        clr_eol=$'\033[K'
        clr_below=$'\033[J'
        term_home=$'\033[H'
    fi

    local frame=""
    local _nl=$'\n'
    local title_txt="-- llama.cpp Stats ($(date +'%H:%M:%S')) "
    local tail_len=$(( rule_w - ${#title_txt} ))
    (( tail_len < 2 )) && tail_len=2
    local header_rule="${title_txt}$(repeat_dash "$tail_len")"
    local footer_rule
    footer_rule="$(repeat_dash "$rule_w")"

    frame+="${CYAN}${BOLD}${header_rule}${NC}${clr_eol}${_nl}"
    frame+="$(printf '%-7s: %bRUNNING%b (PID %s) %s' "Router" "$GREEN" "$NC" "$router_pid" "$ACTIVE_BACKEND")${clr_eol}${_nl}"
    frame+="$(printf '%-7s: %s' "URL" "$(truncate_to_width "$(base_url)" "$(( cols - 9 ))")")${clr_eol}${_nl}"
    frame+="$(printf '%-7s: %s%% (%sc) | RSS %s' "CPU/RAM" "$total_cpu_pct" "$m2_cores" "$total_rss_str")${clr_eol}${_nl}"
    frame+="$(printf '%-7s: %s' "Device" "$sys_mem_str")${clr_eol}${_nl}"
    frame+="$(printf '%-7s: -c %s | max %s | models %s' "Config" "$CTX" "$MODELS_MAX" "$total_models")${clr_eol}${_nl}"

    if (( ${#proc_lines[@]} > 0 )); then
        frame+="${BOLD}Procs  :${NC}${clr_eol}${_nl}"
        local pl
        for pl in "${proc_lines[@]}"; do
            frame+="$(truncate_to_width "$pl" "$cols")${clr_eol}${_nl}"
        done
    fi

    if (( ${#loading_ids[@]} > 0 )); then
        frame+="${clr_eol}${_nl}"
        frame+="${YELLOW}Loading:${NC} $(truncate_to_width "${loading_ids[*]}" "$(( cols - 9 ))")${clr_eol}${_nl}"
    fi

    local warnings=()
    if (( ${#loaded_ids[@]} == 0 )); then
        frame+="${clr_eol}${_nl}"
        frame+="${BOLD}Model  :${NC} (none loaded - idle)${clr_eol}${_nl}"
    else
        local id
        for id in "${loaded_ids[@]}"; do
            local enc_id local_file disk_sz="-"
            enc_id="$(jq -rn --arg m "$id" '$m|@uri')"
            local_file="$(resolve_local_gguf_for_id "$id" || true)"
            if [[ -n "$local_file" ]]; then
                disk_sz="$(format_bytes "$(file_size_bytes "$local_file")")"
            fi

            local slots_json="" slots_total="0" slots_busy="0" slot_ctx="$CTX" total_slot_ctx="$CTX" active_decoded="0"
            slots_json="$(api_get "/slots?model=${enc_id}" 2>/dev/null || true)"
            if [[ -n "$slots_json" ]] && jq -e 'type == "array"' >/dev/null 2>&1 <<<"$slots_json"; then
                IFS=$'\t' read -r slots_total slots_busy slot_ctx total_slot_ctx active_decoded < <(
                    jq -r '
                        [
                            length,
                            ([.[]? | select(.is_processing == true)] | length),
                            (.[0]?.n_ctx // 0),
                            ([.[]?.n_ctx // 0] | add // 0),
                            ([.[]? | select(.is_processing == true) | (.next_token[0]?.n_decoded // .n_decoded // 0)] | add // 0)
                        ] | @tsv
                    ' <<<"$slots_json"
                )
                (( slot_ctx <= 0 )) && slot_ctx="$CTX"
                (( total_slot_ctx <= 0 )) && total_slot_ctx="$CTX"
            fi

            local m_resp="" m_code="" m_body=""
            local m_auth_args=() m_line
            while IFS= read -r m_line; do
                m_auth_args+=("$m_line")
            done < <(api_curl_auth_args)
            m_resp="$(curl -sS --max-time 3 ${m_auth_args[@]+"${m_auth_args[@]}"} -w $'\n%{http_code}' "http://${HOST}:${PORT}/metrics?model=${enc_id}" 2>/dev/null || true)"
            m_code="${m_resp##*$'\n'}"
            m_body="${m_resp%$'\n'*}"

            local state_label="IDLE"
            (( slots_busy > 0 )) && state_label="${GREEN}PROCESSING${NC}"

            frame+="${clr_eol}${_nl}"

            if [[ "$m_code" == "200" ]] && [[ -n "$m_body" ]]; then
                local p_tot g_tot p_tps g_tps kv_ratio kv_tok r_proc r_def
                IFS=$'\t' read -r p_tot g_tot p_tps g_tps kv_ratio kv_tok r_proc r_def < <(parse_prom_metrics <<<"$m_body")

                if (( r_proc > 0 )) || (( slots_busy > 0 )); then
                    state_label="${GREEN}PROCESSING${NC}"
                fi

                local kv_display="n_ctx $(format_int_commas "$slot_ctx") | KV n/a"
                if [[ "$kv_ratio" != "-" ]] && [[ -n "$kv_ratio" ]]; then
                    local kv_pct kv_used_est
                    kv_pct="$(awk -v r="$kv_ratio" 'BEGIN { printf "%.1f", r * 100.0 }')"
                    if [[ "$kv_tok" != "-" ]] && [[ -n "$kv_tok" ]]; then
                        kv_used_est="$kv_tok"
                    else
                        kv_used_est="$(awk -v r="$kv_ratio" -v c="$total_slot_ctx" 'BEGIN { printf "%.0f", r * c }')"
                    fi
                    kv_display="$(format_int_commas "$kv_used_est") / $(format_int_commas "$total_slot_ctx") (${kv_pct}% KV)"
                fi

                local live_in_tps="0.0" live_out_tps="0.0"
                local now_metric_ms
                now_metric_ms="$(now_ms)"
                if [[ -n "${STATS_PREV_TS[$id]+x}" ]]; then
                    local m_dt_ms=$(( now_metric_ms - STATS_PREV_TS[$id] ))
                    if (( m_dt_ms > 0 )); then
                        live_in_tps="$(awk -v cur="$p_tot" -v prev="${STATS_PREV_IN[$id]}" -v ms="$m_dt_ms" 'BEGIN { d=cur-prev; if (d<0) d=0; printf "%.1f", (d*1000.0)/ms }')"
                        live_out_tps="$(awk -v cur="$g_tot" -v prev="${STATS_PREV_OUT[$id]}" -v ms="$m_dt_ms" 'BEGIN { d=cur-prev; if (d<0) d=0; printf "%.1f", (d*1000.0)/ms }')"
                    fi
                fi
                STATS_PREV_IN["$id"]="$p_tot"
                STATS_PREV_OUT["$id"]="$g_tot"
                STATS_PREV_TS["$id"]="$now_metric_ms"

                local last_in_fmt last_out_fmt
                last_in_fmt="$(awk -v v="$p_tps" 'BEGIN { printf "%.1f", v+0 }')"
                last_out_fmt="$(awk -v v="$g_tps" 'BEGIN { printf "%.1f", v+0 }')"

                local slot_line="${slots_busy}/${slots_total} busy | queued ${r_def}"
                (( active_decoded > 0 )) && slot_line+=" | now $(format_int_commas "$active_decoded")"

                frame+="${BOLD}Model  :${NC} $(truncate_to_width "$id" "$(( cols - 9 ))")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %b | disk %s' "State" "$state_label" "$disk_sz")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %s' "Slots" "$slot_line")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %s' "Context" "$kv_display")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: in %s | out %s' "Tokens" "$(format_int_commas "$p_tot")" "$(format_int_commas "$g_tot")")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %s / %s tok/s (in/out)' "Speed" "$live_in_tps" "$live_out_tps")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %s / %s tok/s (in/out)' "LastReq" "$last_in_fmt" "$last_out_fmt")${clr_eol}${_nl}"
            elif [[ "$m_code" == "501" ]]; then
                frame+="${BOLD}Model  :${NC} $(truncate_to_width "$id" "$(( cols - 9 ))")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %b | disk %s' "State" "$state_label" "$disk_sz")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %s/%s busy' "Slots" "$slots_busy" "$slots_total")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: n_ctx %s' "Context" "$(format_int_commas "$slot_ctx")")${clr_eol}${_nl}"
                warnings+=("Router started without --metrics (HTTP 501). Run '${SCRIPT_NAME} restart'.")
            else
                frame+="${BOLD}Model  :${NC} $(truncate_to_width "$id" "$(( cols - 9 ))")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %b | disk %s' "State" "$state_label" "$disk_sz")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: %s/%s busy' "Slots" "$slots_busy" "$slots_total")${clr_eol}${_nl}"
                frame+="$(printf '%-7s: n_ctx %s' "Context" "$(format_int_commas "$slot_ctx")")${clr_eol}${_nl}"
                warnings+=("Metrics endpoint returned HTTP ${m_code:-err} for '${id}'.")
            fi
        done
    fi

    frame+="${CYAN}${BOLD}${footer_rule}${NC}${clr_eol}${_nl}"
    if [[ "$SUB_WATCH" == "1" ]]; then
        frame+="$(printf 'Watch %ss | Ctrl-C to exit' "$SUB_INTERVAL")${clr_eol}${_nl}"
    fi

    # Flush entire frame in one write so static labels never flicker
    printf '%s%s%s' "$term_home" "$frame" "$clr_below"

    local w
    for w in ${warnings[@]+"${warnings[@]}"}; do
        log_warn "$w"
    done
}

cmd_stats() {
    resolve_effective_config client
    require_running_router

    declare -gA STATS_PREV_IN=()
    declare -gA STATS_PREV_OUT=()
    declare -gA STATS_PREV_TS=()

    local stats_stop=0
    local watch_tty="0"
    [[ "$SUB_WATCH" == "1" ]] && [[ -t 1 ]] && watch_tty="1"

    cleanup_stats_watch() {
        if [[ "$watch_tty" == "1" ]]; then
            printf '\033[?25h\033[?1049l'
        fi
    }

    trap 'stats_stop=1' INT TERM
    trap 'cleanup_stats_watch' EXIT

    if [[ "$watch_tty" == "1" ]]; then
        printf '\033[?1049h\033[?25l'
    fi

    local router_pid snap1 snap2
    router_pid="$(get_pid)"

    # Prime metric counters before sampling interval so even one-shot `stats` shows live deltas if generating
    local models_json
    models_json="$(api_get "/models" 2>/dev/null || true)"
    if [[ -n "$models_json" ]] && jq -e '.data' >/dev/null 2>&1 <<<"$models_json"; then
        local lid enc_id m_resp m_code m_body p_tot g_tot _rest
        local m_auth_args=() m_line
        while IFS= read -r m_line; do
            m_auth_args+=("$m_line")
        done < <(api_curl_auth_args)
        while IFS= read -r lid; do
            [[ -n "$lid" ]] || continue
            enc_id="$(jq -rn --arg m "$lid" '$m|@uri')"
            m_resp="$(curl -sS --max-time 2 ${m_auth_args[@]+"${m_auth_args[@]}"} -w $'\n%{http_code}' "http://${HOST}:${PORT}/metrics?model=${enc_id}" 2>/dev/null || true)"
            m_code="${m_resp##*$'\n'}"
            m_body="${m_resp%$'\n'*}"
            if [[ "$m_code" == "200" ]] && [[ -n "$m_body" ]]; then
                IFS=$'\t' read -r p_tot g_tot _rest < <(parse_prom_metrics <<<"$m_body")
                STATS_PREV_IN["$lid"]="$p_tot"
                STATS_PREV_OUT["$lid"]="$g_tot"
                STATS_PREV_TS["$lid"]="$(now_ms)"
            fi
        done < <(jq -r '.data[]? | select((.status.value // .status) == "loaded") | .id' <<<"$models_json")
    fi

    snap1="$(sample_proc_tree_snapshot "$router_pid")"
    sleep 0.35
    if (( stats_stop != 0 )); then
        trap - INT TERM EXIT
        cleanup_stats_watch
        return 0
    fi

    snap2="$(sample_proc_tree_snapshot "$router_pid")"
    render_stats_snapshot "$router_pid" "$snap1" "$snap2"
    snap1="$snap2"

    if [[ "$SUB_WATCH" != "1" ]]; then
        trap - INT TERM EXIT
        return 0
    fi

    while (( stats_stop == 0 )); do
        sleep "$SUB_INTERVAL" &
        local sleep_pid=$!
        wait "$sleep_pid" 2>/dev/null || true
        kill "$sleep_pid" 2>/dev/null || true
        if (( stats_stop != 0 )); then
            break
        fi
        if ! is_router_running; then
            trap - INT TERM EXIT
            cleanup_stats_watch
            log_warn "Router stopped."
            return 1
        fi
        router_pid="$(get_pid)"
        snap2="$(sample_proc_tree_snapshot "$router_pid")"
        render_stats_snapshot "$router_pid" "$snap1" "$snap2"
        snap1="$snap2"
    done
    trap - INT TERM EXIT
    cleanup_stats_watch
    return 0
}

# ------------------------------------------------------------------------------
# Backend Benchmarking Utility (llama-bench + Real Smoke Check)
# ------------------------------------------------------------------------------
pick_free_smoke_port() {
    local cand=$(( PORT + 17 ))
    (( cand > 65000 )) && cand=18080
    local i
    for (( i = 0; i < 20; i++ )); do
        if ! (echo >/dev/tcp/127.0.0.1/"$cand") >/dev/null 2>&1; then
            echo "$cand"
            return 0
        fi
        cand=$((cand + 1))
    done
    echo "18099"
}

run_bench_smoke_check() {
    local model_path="$1"
    local backend="$2"
    local device="$3"
    local ngl="$4"
    local fa="$5"
    local ctk="$6"
    local ctv="$7"
    local bs="$8"
    local ub="$9"
    local no_cm="${10}"
    local no_idot="${11}"
    local no_f16="${12}"

    local smoke_port smoke_log smoke_pid=""
    smoke_port="$(pick_free_smoke_port)"
    smoke_log="$(mktemp 2>/dev/null || echo "${TMPDIR:-/tmp}/.llama-smoke.$$.log")"

    local env_mode="runtime"
    [[ "$backend" == "opencl" ]] && env_mode="probe_opencl"
    local env_kv=() _ek
    while IFS= read -r _ek; do
        [[ -n "$_ek" ]] && env_kv+=("$_ek")
    done < <(build_backend_env_overrides "$env_mode" "$no_cm" "$no_idot" "$no_f16")

    local sargs=(
        --model "$model_path"
        --alias "bench-smoke"
        --host "127.0.0.1"
        --port "$smoke_port"
        --jinja
        -c 2048
        -t "$THREADS"
        -b "$bs"
        -ub "$ub"
        -ngl "$ngl"
        --device "$device"
        -fa "$fa"
        -ctk "$ctk"
        -ctv "$ctv"
        --no-webui
    )

    env "${env_kv[@]}" llama-server "${sargs[@]}" >"$smoke_log" 2>&1 </dev/null &
    smoke_pid=$!

    local i code="" healthy="0"
    for (( i = 0; i < 180; i++ )); do
        if ! is_pid_alive "$smoke_pid"; then
            break
        fi
        code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:${smoke_port}/health" 2>/dev/null || true)"
        if [[ "$code" == "200" ]]; then
            healthy="1"
            break
        fi
        sleep 0.5
    done

    local result="FAIL"
    local reason="server_exit_or_timeout"

    if [[ "$healthy" == "1" ]]; then
        local payload resp http_code body
        payload="$(jq -nc '{
            model: "bench-smoke",
            messages: [
                {role: "user", content: "Check the weather in Tokyo in celsius using the get_weather tool."}
            ],
            tools: [
                {
                    type: "function",
                    function: {
                        name: "get_weather",
                        description: "Get current weather for a city.",
                        parameters: {
                            type: "object",
                            properties: {
                                location: {type: "string"},
                                unit: {type: "string", enum: ["celsius", "fahrenheit"]}
                            },
                            required: ["location"]
                        }
                    }
                }
            ],
            tool_choice: "auto",
            max_tokens: 256,
            temperature: 0
        }')"

        resp="$(curl -sS --max-time 120 -H "Content-Type: application/json" -d "$payload" \
            -w $'\n%{http_code}' "http://127.0.0.1:${smoke_port}/v1/chat/completions" 2>/dev/null || true)"
        http_code="${resp##*$'\n'}"
        body="${resp%$'\n'*}"

        if [[ "$http_code" == "200" ]] && jq -e '.choices[0].message' >/dev/null 2>&1 <<<"$body"; then
            local tc_cnt tc_ok
            tc_cnt="$(jq -r '.choices[0].message.tool_calls // [] | length' <<<"$body" 2>/dev/null || echo 0)"
            tc_ok="$(jq -r '
                (.choices[0].message.tool_calls // [])
                | any(.function.name == "get_weather" and ((.function.arguments // "") | ascii_downcase | contains("tokyo")))
            ' <<<"$body" 2>/dev/null || echo "false")"
            if [[ "$tc_ok" == "true" ]]; then
                result="PASS"
                reason="tool_calls=${tc_cnt}"
            else
                # Fallback coherence check: reject gibberish (e.g. Vulkan int-dot corruption)
                local sanity_payload sanity_resp sanity_code sanity_body sanity_txt
                sanity_payload="$(jq -nc '{
                    model: "bench-smoke",
                    messages: [
                        {role: "user", content: "What is the capital of France? Reply with one word."}
                    ],
                    max_tokens: 64,
                    temperature: 0
                }')"
                sanity_resp="$(curl -sS --max-time 60 -H "Content-Type: application/json" -d "$sanity_payload" \
                    -w $'\n%{http_code}' "http://127.0.0.1:${smoke_port}/v1/chat/completions" 2>/dev/null || true)"
                sanity_code="${sanity_resp##*$'\n'}"
                sanity_body="${sanity_resp%$'\n'*}"
                if [[ "$sanity_code" == "200" ]] && jq -e '.choices[0].message' >/dev/null 2>&1 <<<"$sanity_body"; then
                    sanity_txt="$(jq -r '((.choices[0].message.content // "") + " " + (.choices[0].message.reasoning_content // ""))' <<<"$sanity_body" 2>/dev/null || true)"
                    if [[ "${sanity_txt,,}" == *"paris"* ]] && ! LC_ALL=C grep -q $'[\x01-\x08\x0b\x0c\x0e-\x1f]' <<<"$sanity_txt"; then
                        result="PASS"
                        reason="coherence_ok"
                    else
                        result="FAIL"
                        reason="garbled_or_incoherent"
                    fi
                else
                    result="FAIL"
                    reason="sanity_http_${sanity_code:-err}"
                fi
            fi
        else
            result="FAIL"
            reason="http_${http_code:-err}"
        fi
    else
        if grep -qiE 'DeviceLost|Segmentation fault|SIGSEGV|out of memory|OOM|failed to allocate|VK_ERROR' "$smoke_log" 2>/dev/null; then
            reason="gpu_crash_or_oom"
        fi
    fi

    if [[ -n "$smoke_pid" ]] && is_pid_alive "$smoke_pid"; then
        kill -TERM "$smoke_pid" 2>/dev/null || true
        for (( i = 0; i < 16; i++ )); do
            is_pid_alive "$smoke_pid" || break
            sleep 0.25
        done
        if is_pid_alive "$smoke_pid"; then
            kill -KILL "$smoke_pid" 2>/dev/null || true
        fi
        wait "$smoke_pid" 2>/dev/null || true
    fi
    rm -f "$smoke_log"
    printf '%s\t%s\n' "$result" "$reason"
}

apply_bench_config_to_prof_map() {
    local backend="$1"
    local ngl="$2"
    local fa="$3"
    local ctk="$4"
    local ctv="$5"
    local bs="$6"
    local ub="$7"
    local no_cm="$8"
    local no_idot="$9"
    local no_f16="${10}"

    PROF_MAP["backend"]="$backend"
    if [[ "$backend" == "cpu" ]]; then
        PROF_MAP["gpu-layers"]="0"
        PROF_MAP["vk-disable-coopmat"]="false"
        PROF_MAP["vk-disable-int-dot"]="false"
        PROF_MAP["vk-disable-f16"]="false"
    else
        PROF_MAP["gpu-layers"]="$ngl"
        PROF_MAP["vk-disable-coopmat"]="$([[ "$no_cm" == "1" ]] && echo true || echo false)"
        PROF_MAP["vk-disable-int-dot"]="$([[ "$no_idot" == "1" ]] && echo true || echo false)"
        PROF_MAP["vk-disable-f16"]="$([[ "$no_f16" == "1" ]] && echo true || echo false)"
    fi
    PROF_MAP["batch-size"]="$bs"
    PROF_MAP["ubatch-size"]="$ub"
    PROF_MAP["flash-attn"]="$fa"
    PROF_MAP["cache-type-k"]="$ctk"
    PROF_MAP["cache-type-v"]="$ctv"
}

apply_bench_selection_menu() {
    local results_json="$1"
    local count="$2"
    local default_idx="${3:-1}"
    local bench_had_router="${4:-0}"

    if [[ ! -t 0 ]] || [[ "$SUB_YES" == "1" ]]; then
        return 0
    fi

    local pick=""
    while true; do
        printf '\n'
        read -r -p "Select result to save/apply [1-${count}, 0=skip, def ${default_idx}]: " pick || true
        pick="${pick:-$default_idx}"
        if [[ "${pick,,}" =~ ^(0|q|quit|s|skip)$ ]]; then
            return 0
        fi
        if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= count )); then
            break
        fi
        printf 'Enter 0..%d.\n' "$count" >&2
    done

    local row_json
    row_json="$(jq -c --argjson idx "$((pick - 1))" '.[$idx]' <<<"$results_json")"
    local sel_label sel_backend sel_ngl sel_fa sel_ctk sel_ctv sel_bs sel_ub sel_nocm sel_noid sel_nof16 sel_smoke
    sel_label="$(jq -r '.label' <<<"$row_json")"
    sel_backend="$(jq -r '.backend' <<<"$row_json")"
    sel_ngl="$(jq -r '.ngl' <<<"$row_json")"
    sel_fa="$(jq -r '.fa' <<<"$row_json")"
    sel_ctk="$(jq -r '.ctk' <<<"$row_json")"
    sel_ctv="$(jq -r '.ctv' <<<"$row_json")"
    sel_bs="$(jq -r '.bs // "1024"' <<<"$row_json")"
    sel_ub="$(jq -r '.ub // "512"' <<<"$row_json")"
    sel_nocm="$(jq -r '.no_cm // "0"' <<<"$row_json")"
    sel_noid="$(jq -r '.no_idot // "0"' <<<"$row_json")"
    sel_nof16="$(jq -r '.no_f16 // "0"' <<<"$row_json")"
    sel_smoke="$(jq -r '.smoke' <<<"$row_json")"

    if [[ "$sel_smoke" == "FAIL" ]]; then
        log_warn "Selected config '${sel_label}' FAILED the smoke check."
        confirm_action "Continue saving/applying it anyway?" || return 0
    fi

    while true; do
        ui_header "Use Result #${pick}: ${sel_label}"
        ui_menu_item "1" "Save as new custom profile" "Create config/profiles/<name>.ini"
        ui_menu_item "2" "Update existing profile" "Browse saved profiles (or clone built-in)"
        ui_menu_item "3" "Apply to [*] & restart router" "Writes benchmark profile & restarts"
        ui_menu_item "0" "Cancel / keep report only"
        ui_footer
        local act=""
        read -r -p "Action [0-3, def 1]: " act || true
        act="${act:-1}"

        case "$act" in
            0|q|quit|b|back)
                return 0
                ;;
            1)
                local suggested_name="bench-${sel_backend}"
                [[ "$sel_noid" == "1" ]] && suggested_name="${suggested_name}-noid"
                [[ "$sel_nof16" == "1" ]] && suggested_name="${suggested_name}-nof16"
                [[ "$sel_nocm" == "1" ]] && suggested_name="${suggested_name}-nocm"
                local new_name=""
                while true; do
                    read -r -p "New profile name [${suggested_name}]: " new_name || true
                    new_name="${new_name:-$suggested_name}"
                    if ! validate_profile_name "$new_name"; then
                        log_error "Invalid name '$new_name' (use letters, digits, ., _, -)."
                        continue
                    fi
                    if is_builtin_profile "$new_name"; then
                        log_error "'$new_name' is built-in; choose a custom name."
                        continue
                    fi
                    if [[ -f "$PROFILES_DIR/${new_name}.ini" ]]; then
                        confirm_action "Overwrite existing profile '${new_name}'?" || continue
                    fi
                    break
                done
                load_profile_into_map "mobile-balanced"
                apply_bench_config_to_prof_map "$sel_backend" "$sel_ngl" "$sel_fa" "$sel_ctk" "$sel_ctv" "$sel_bs" "$sel_ub" "$sel_nocm" "$sel_noid" "$sel_nof16"
                save_profile_map_to_file "$new_name"
                if confirm_action "Apply '${new_name}' to [*] in models.ini now?"; then
                    apply_profile_to_target "$new_name" "*"
                    if confirm_action "Start/restart router now with '${new_name}'?"; then
                        stop_router 1
                        ensure_runtime_prereqs
                        start_router
                        print_banner
                        BENCH_RESTARTED_ROUTER="1"
                    fi
                fi
                return 0
                ;;
            2)
                local prc=0 target_prof=""
                target_prof="$(prompt_select_profile "Select Profile to Update" 1)" || prc=$?
                if (( prc != 0 )) || [[ -z "$target_prof" ]]; then
                    continue
                fi
                local save_name="$target_prof"
                if is_builtin_profile "$target_prof"; then
                    log_info "Built-in profile '${target_prof}' is read-only; cloning into a new custom profile."
                    local clone_def="${target_prof}-${sel_backend}"
                    while true; do
                        read -r -p "Cloned profile name [${clone_def}]: " save_name || true
                        save_name="${save_name:-$clone_def}"
                        if ! validate_profile_name "$save_name" || is_builtin_profile "$save_name"; then
                            log_error "Choose a valid non-built-in profile name."
                            continue
                        fi
                        if [[ -f "$PROFILES_DIR/${save_name}.ini" ]]; then
                            confirm_action "Overwrite existing profile '${save_name}'?" || continue
                        fi
                        break
                    done
                fi
                load_profile_into_map "$target_prof"
                apply_bench_config_to_prof_map "$sel_backend" "$sel_ngl" "$sel_fa" "$sel_ctk" "$sel_ctv" "$sel_bs" "$sel_ub" "$sel_nocm" "$sel_noid" "$sel_nof16"
                save_profile_map_to_file "$save_name"
                if confirm_action "Apply '${save_name}' to [*] in models.ini now?"; then
                    apply_profile_to_target "$save_name" "*"
                    if confirm_action "Start/restart router now with '${save_name}'?"; then
                        stop_router 1
                        ensure_runtime_prereqs
                        start_router
                        print_banner
                        BENCH_RESTARTED_ROUTER="1"
                    fi
                fi
                return 0
                ;;
            3)
                local prof_tag="bench-${sel_backend}"
                [[ "$sel_noid" == "1" ]] && prof_tag="${prof_tag}-noid"
                [[ "$sel_nof16" == "1" ]] && prof_tag="${prof_tag}-nof16"
                [[ "$sel_nocm" == "1" ]] && prof_tag="${prof_tag}-nocm"
                local base_cur
                base_cur="$(get_section_profile_tag "*")"
                if [[ -n "$base_cur" ]] && profile_exists "$base_cur"; then
                    load_profile_into_map "$base_cur"
                else
                    load_profile_into_map "mobile-balanced"
                fi
                apply_bench_config_to_prof_map "$sel_backend" "$sel_ngl" "$sel_fa" "$sel_ctk" "$sel_ctv" "$sel_bs" "$sel_ub" "$sel_nocm" "$sel_noid" "$sel_nof16"
                save_profile_map_to_file "$prof_tag"
                apply_profile_to_target "$prof_tag" "*"
                stop_router 1
                ensure_runtime_prereqs
                start_router
                print_banner
                BENCH_RESTARTED_ROUTER="1"
                return 0
                ;;
            *)
                log_warn "Enter 0..3."
                ;;
        esac
    done
}

cmd_bench() {
    resolve_effective_config client
    verify_termux_platform
    init_workdir

    if ! command -v llama-bench >/dev/null 2>&1 || ! command -v llama-server >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
        log_info "Missing required tools; running package check..."
        local need_pkgs=("llama-cpp" "curl" "jq" "llama-cpp-backend-vulkan" "vulkan-loader-android" "llama-cpp-backend-opencl" "opencl-vendor-driver")
        ensure_termux_packages "${need_pkgs[@]}"
    else
        local missing_bp=() bp
        while IFS= read -r bp; do
            if [[ -n "$bp" ]] && ! termux_pkg_installed "$bp"; then
                missing_bp+=("$bp")
            fi
        done < <(required_backend_packages "auto")
        if (( ${#missing_bp[@]} > 0 )); then
            ensure_termux_packages "${missing_bp[@]}"
        fi
    fi

    verify_llama_server_binary

    local local_ggufs=() f
    while IFS= read -r f; do
        [[ -n "$f" ]] && local_ggufs+=("$f")
    done < <(list_local_gguf_files)

    if (( ${#local_ggufs[@]} == 0 )); then
        log_error "No .gguf models found in $MODELS_DIR. Pull a model first with './${SCRIPT_NAME} pull'."
        exit 1
    fi

    local model_path="" model_rel=""
    if [[ -n "$SUB_TARGET_MODEL" ]]; then
        local q_lower="${SUB_TARGET_MODEL,,}" exact="" matches=() rel bname
        for f in "${local_ggufs[@]}"; do
            rel="${f#"$MODELS_DIR"/}"
            bname="${rel##*/}"
            if [[ "$rel" == "$SUB_TARGET_MODEL" ]] || [[ "$rel" == "${SUB_TARGET_MODEL}.gguf" ]] || \
               [[ "$bname" == "$SUB_TARGET_MODEL" ]] || [[ "$bname" == "${SUB_TARGET_MODEL}.gguf" ]]; then
                exact="$f"; break
            fi
            [[ "${rel,,}" == *"$q_lower"* ]] && matches+=("$f")
        done
        if [[ -n "$exact" ]]; then
            model_path="$exact"
        elif (( ${#matches[@]} == 1 )); then
            model_path="${matches[0]}"
        elif (( ${#matches[@]} > 1 )); then
            log_error "Ambiguous --model '$SUB_TARGET_MODEL'."
            exit 1
        else
            log_error "No local model matched --model '$SUB_TARGET_MODEL'."
            exit 1
        fi
    elif (( ${#local_ggufs[@]} == 1 )) || [[ ! -t 0 ]] || [[ "$SUB_YES" == "1" ]]; then
        model_path="${local_ggufs[0]}"
    else
        local w max_m idx=1 mpick
        w="$(ui_rule_width)"
        max_m=$(( w - 7 ))
        (( max_m < 18 )) && max_m=18
        ui_header "Benchmark Model"
        for f in "${local_ggufs[@]}"; do
            rel="${f#"$MODELS_DIR"/}"
            printf '  %2d) %s\n' "$idx" "$(truncate_to_width "$rel" "$max_m")"
            idx=$((idx + 1))
        done
        printf '   0) Back / Cancel\n'
        ui_footer
        while true; do
            read -r -p "Model [0-${#local_ggufs[@]}, def 1]: " mpick || true
            mpick="${mpick:-1}"
            if [[ "${mpick,,}" =~ ^(0|b|back|q|quit)$ ]]; then
                return 0
            fi
            if [[ "$mpick" =~ ^[0-9]+$ ]] && (( mpick >= 1 && mpick <= ${#local_ggufs[@]} )); then
                model_path="${local_ggufs[$((mpick - 1))]}"
                break
            fi
            printf 'Enter 0..%d.\n' "${#local_ggufs[@]}" >&2
        done
    fi
    model_rel="${model_path#"$MODELS_DIR"/}"

    local mode="$SUB_BENCH_MODE"
    if [[ -z "$mode" ]]; then
        if [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
            ui_header "Benchmark Mode" "$(truncate_to_width "$model_rel" 40)"
            ui_menu_item "1" "Quick [default]" "Compare CPU & Vulkan (ub=128, default/no-id) + OpenCL"
            ui_menu_item "2" "Deep" "Also sweep no-f16, no-cm, no-fa, q8_0, -ngl 16"
            ui_menu_item "0" "Back / Cancel"
            ui_footer
            local mopt=""
            read -r -p "Mode [0-2, def 1]: " mopt || true
            mopt="${mopt:-1}"
            case "${mopt,,}" in
                0|b|back|q|quit) return 0 ;;
                2|deep) mode="deep" ;;
                *) mode="quick" ;;
            esac
        else
            mode="quick"
        fi
    fi

    local bench_had_router="0"
    BENCH_RESTARTED_ROUTER="0"
    if is_router_running; then
        bench_had_router="1"
        log_warn "Router is currently running; stopping it avoids OOM during benchmarking."
        if ! confirm_action "Stop router now to run benchmark?"; then
            log_info "Benchmark cancelled."
            return 0
        fi
        stop_router 1
    fi

    ui_header "Probing Backends"
    local has_vk="0" has_cl="0"
    if probe_vulkan_gpu; then
        has_vk="1"
        log_success "Vulkan available: ${DETECTED_VULKAN_DEV}"
    else
        log_info "Vulkan: not detected"
    fi
    copy_opencl_vendor_libs
    if probe_opencl_gpu; then
        has_cl="1"
        log_success "OpenCL available: ${DETECTED_OPENCL_DEV}"
    else
        log_info "OpenCL: not detected (skipped)"
    fi
    log_info "CPU: always available (threads=${THREADS})"

    local cur_fa="${FLASH_ATTN:-auto}"
    local cur_ctk="${CACHE_TYPE_K:-f16}"
    local cur_ctv="${CACHE_TYPE_V:-f16}"

    # Matrix entries: label|backend|device|ngl|fa|ctk|ctv|bs|ub|no_cm|no_idot|no_f16
    local specs=()
    local seen_keys=""
    add_bench_spec() {
        local lbl="$1" be="$2" dev="$3" ngl="$4" fa="$5" ctk="$6" ctv="$7" bs="$8" ub="$9" ncm="${10}" nid="${11}" nf16="${12}"
        local sig="${be}|${dev}|${ngl}|${fa}|${ctk}|${ctv}|${bs}|${ub}|${ncm}|${nid}|${nf16}"
        if [[ "$seen_keys" == *";${sig};"* ]]; then
            return 0
        fi
        seen_keys="${seen_keys};${sig};"
        specs+=("${lbl}|${be}|${dev}|${ngl}|${fa}|${ctk}|${ctv}|${bs}|${ub}|${ncm}|${nid}|${nf16}")
    }

    if [[ "$mode" == "quick" ]]; then
        add_bench_spec "cpu" "cpu" "none" "0" "$cur_fa" "$cur_ctk" "$cur_ctv" "1024" "512" "0" "0" "0"
        if [[ "$has_vk" == "1" ]]; then
            # ub=128 prevents Android Adreno kgsl watchdog ErrorDeviceLost on long submits
            add_bench_spec "vk-ub128" "vulkan" "$DETECTED_VULKAN_DEV" "99" "$cur_fa" "$cur_ctk" "$cur_ctv" "256" "128" "0" "0" "0"
            add_bench_spec "vk-noid" "vulkan" "$DETECTED_VULKAN_DEV" "99" "$cur_fa" "$cur_ctk" "$cur_ctv" "256" "128" "0" "1" "0"
            add_bench_spec "vk-nof16" "vulkan" "$DETECTED_VULKAN_DEV" "99" "$cur_fa" "$cur_ctk" "$cur_ctv" "256" "128" "0" "0" "1"
        fi
        if [[ "$has_cl" == "1" ]]; then
            add_bench_spec "cl-99" "opencl" "$DETECTED_OPENCL_DEV" "99" "$cur_fa" "f16" "f16" "512" "256" "0" "0" "0"
        fi
    else
        add_bench_spec "cpu-f16" "cpu" "none" "0" "on" "f16" "f16" "1024" "512" "0" "0" "0"
        add_bench_spec "cpu-q8" "cpu" "none" "0" "on" "q8_0" "q8_0" "1024" "512" "0" "0" "0"
        if [[ "$has_vk" == "1" ]]; then
            add_bench_spec "vk-def" "vulkan" "$DETECTED_VULKAN_DEV" "99" "on" "f16" "f16" "256" "128" "0" "0" "0"
            add_bench_spec "vk-noid" "vulkan" "$DETECTED_VULKAN_DEV" "99" "on" "f16" "f16" "256" "128" "0" "1" "0"
            add_bench_spec "vk-nof16" "vulkan" "$DETECTED_VULKAN_DEV" "99" "on" "f16" "f16" "256" "128" "0" "0" "1"
            add_bench_spec "vk-noid-fa0" "vulkan" "$DETECTED_VULKAN_DEV" "99" "off" "f16" "f16" "256" "128" "0" "1" "0"
            add_bench_spec "vk-nf16-fa0" "vulkan" "$DETECTED_VULKAN_DEV" "99" "off" "f16" "f16" "256" "128" "0" "0" "1"
            add_bench_spec "vk-noid-q8" "vulkan" "$DETECTED_VULKAN_DEV" "99" "on" "q8_0" "q8_0" "256" "128" "0" "1" "0"
            add_bench_spec "vk-noid-16" "vulkan" "$DETECTED_VULKAN_DEV" "16" "on" "f16" "f16" "256" "128" "0" "1" "0"
            add_bench_spec "vk-nocm" "vulkan" "$DETECTED_VULKAN_DEV" "99" "on" "f16" "f16" "256" "128" "1" "1" "0"
        fi
        if [[ "$has_cl" == "1" ]]; then
            add_bench_spec "cl-99-f16" "opencl" "$DETECTED_OPENCL_DEV" "99" "on" "f16" "f16" "512" "256" "0" "0" "0"
            add_bench_spec "cl-16-f16" "opencl" "$DETECTED_OPENCL_DEV" "16" "on" "f16" "f16" "512" "256" "0" "0" "0"
        fi
    fi

    ui_header "Running llama-bench (${mode})" "model=${model_rel} | p=${SUB_BENCH_PROMPT} n=${SUB_BENCH_GEN} r=${SUB_BENCH_REPS} t=${THREADS}"

    local raw_results_file
    raw_results_file="$(mktemp 2>/dev/null || echo "${TMPDIR:-/tmp}/.llama-bench.$$.jsonl")"
    : > "$raw_results_file"

    local spec lbl be dev ngl fa ctk ctv bs ub ncm nid nf16 idx=0 total="${#specs[@]}"
    for spec in "${specs[@]}"; do
        idx=$((idx + 1))
        IFS='|' read -r lbl be dev ngl fa ctk ctv bs ub ncm nid nf16 <<<"$spec"
        log_info "[${idx}/${total}] Benchmarking ${lbl} (dev=${dev}, ngl=${ngl}, ub=${ub}, fa=${fa}, kv=${ctk}/${ctv}, no_id=${nid}, no_f16=${nf16}, no_cm=${ncm})..."

        local env_mode="runtime"
        [[ "$be" == "opencl" ]] && env_mode="probe_opencl"
        local env_kv=() _ek
        while IFS= read -r _ek; do
            [[ -n "$_ek" ]] && env_kv+=("$_ek")
        done < <(build_backend_env_overrides "$env_mode" "$ncm" "$nid" "$nf16")

        local bargs=(
            -m "$model_path"
            -o json
            -r "$SUB_BENCH_REPS"
            -p "$SUB_BENCH_PROMPT"
            -n "$SUB_BENCH_GEN"
            -b "$bs"
            -ub "$ub"
            -t "$THREADS"
            -ngl "$ngl"
            -dev "$dev"
            -fa "$fa"
            -ctk "$ctk"
            -ctv "$ctv"
        )

        local b_out="" b_err="" b_rc=0
        b_err="$(mktemp 2>/dev/null || echo "${TMPDIR:-/tmp}/.llama-berr.$$")"
        if command -v timeout >/dev/null 2>&1; then
            b_out="$(timeout 240 env "${env_kv[@]}" llama-bench "${bargs[@]}" 2>"$b_err")" || b_rc=$?
        else
            b_out="$(env "${env_kv[@]}" llama-bench "${bargs[@]}" 2>"$b_err")" || b_rc=$?
        fi

        local pp_ts="0" tg_ts="0" status="FAIL" err_msg=""
        if (( b_rc == 0 )) && [[ -n "$b_out" ]] && jq -e 'type == "array"' >/dev/null 2>&1 <<<"$b_out"; then
            pp_ts="$(jq -r '([.[] | select((.n_prompt // 0) > 0 and (.n_gen // 0) == 0) | .avg_ts] | first) // 0' <<<"$b_out")"
            tg_ts="$(jq -r '([.[] | select((.n_gen // 0) > 0 and (.n_prompt // 0) == 0) | .avg_ts] | first) // 0' <<<"$b_out")"
            status="OK"
            log_success "  -> pp=${pp_ts} t/s | tg=${tg_ts} t/s"
        else
            err_msg="$(filter_opencl_noise <"$b_err" | tail -n 2 | tr '\n' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            log_warn "  -> FAILED (exit ${b_rc}): ${err_msg:-no json output}"
        fi
        rm -f "$b_err"

        jq -nc \
            --arg label "$lbl" \
            --arg backend "$be" \
            --arg device "$dev" \
            --arg ngl "$ngl" \
            --arg fa "$fa" \
            --arg ctk "$ctk" \
            --arg ctv "$ctv" \
            --arg bs "$bs" \
            --arg ub "$ub" \
            --arg no_cm "$ncm" \
            --arg no_idot "$nid" \
            --arg no_f16 "$nf16" \
            --arg status "$status" \
            --arg err "$err_msg" \
            --argjson pp "$pp_ts" \
            --argjson tg "$tg_ts" \
            '{label:$label, backend:$backend, device:$device, ngl:$ngl, fa:$fa, ctk:$ctk, ctv:$ctv, bs:$bs, ub:$ub, no_cm:$no_cm, no_idot:$no_idot, no_f16:$no_f16, status:$status, err:$err, pp_ts:$pp, tg_ts:$tg, smoke:"SKIP", smoke_reason:""}' \
            >> "$raw_results_file"
    done

    local results_json
    results_json="$(jq -s '.' "$raw_results_file")"
    rm -f "$raw_results_file"

    # Real chat/tool-calling smoke check on best passing candidate per backend (plus best no-idot/no-f16 Vulkan winner)
    local smoke_indices=()
    while IFS= read -r _sidx; do
        [[ -n "$_sidx" ]] && smoke_indices+=("$_sidx")
    done < <(jq -r '
        to_entries
        | map(select(.value.status == "OK"))
        | (
            (group_by(.value.backend) | map(sort_by(-(.value.pp_ts + .value.tg_ts)) | first | .key))
            + (map(select(.value.backend == "vulkan" and .value.no_idot == "1")) | sort_by(-(.value.pp_ts + .value.tg_ts)) | first | if . then [.key] else [] end)
            + (map(select(.value.backend == "vulkan" and .value.no_f16 == "1")) | sort_by(-(.value.pp_ts + .value.tg_ts)) | first | if . then [.key] else [] end)
          )
        | unique
        | .[0:4]
        | .[]
    ' <<<"$results_json")

    if (( ${#smoke_indices[@]} > 0 )); then
        ui_header "Smoke Testing Top Candidates" "Real chat/tool-calling check via llama-server"
        local si srow slbl sbe sdev sngl sfa sctk sctv sbs sub sncm snid snf16 sres sstat srsn
        for si in "${smoke_indices[@]}"; do
            srow="$(jq -c --argjson i "$si" '.[$i]' <<<"$results_json")"
            slbl="$(jq -r '.label' <<<"$srow")"
            sbe="$(jq -r '.backend' <<<"$srow")"
            sdev="$(jq -r '.device' <<<"$srow")"
            sngl="$(jq -r '.ngl' <<<"$srow")"
            sfa="$(jq -r '.fa' <<<"$srow")"
            sctk="$(jq -r '.ctk' <<<"$srow")"
            sctv="$(jq -r '.ctv' <<<"$srow")"
            sbs="$(jq -r '.bs' <<<"$srow")"
            sub="$(jq -r '.ub' <<<"$srow")"
            sncm="$(jq -r '.no_cm' <<<"$srow")"
            snid="$(jq -r '.no_idot' <<<"$srow")"
            snf16="$(jq -r '.no_f16' <<<"$srow")"
            log_info "Smoke testing ${slbl}..."
            sres="$(run_bench_smoke_check "$model_path" "$sbe" "$sdev" "$sngl" "$sfa" "$sctk" "$sctv" "$sbs" "$sub" "$sncm" "$snid" "$snf16")"
            sstat="${sres%%$'\t'*}"
            srsn="${sres#*$'\t'}"
            if [[ "$sstat" == "PASS" ]]; then
                log_success "  -> PASS (${srsn})"
            else
                log_warn "  -> FAIL (${srsn})"
            fi
            results_json="$(jq -c --argjson i "$si" --arg st "$sstat" --arg rs "$srsn" \
                '.[$i].smoke = $st | .[$i].smoke_reason = $rs' <<<"$results_json")"
        done
    fi

    # Score and rank results (prefer smoke PASS rows, fall back to bench OK with warning)
    local ranked_json
    ranked_json="$(jq -c '
        (if any(.[]; .smoke == "PASS") then
            map(select(.smoke == "PASS"))
         else
            map(select(.status == "OK"))
         end) as $pool
        | (($pool | map(.pp_ts) | max) // 1) as $max_pp
        | (($pool | map(.tg_ts) | max) // 1) as $max_tg
        | (if $max_pp <= 0 then 1 else $max_pp end) as $mpp
        | (if $max_tg <= 0 then 1 else $max_tg end) as $mtg
        | map(
            . + {
                score_bal: (if .status == "OK" then (0.50 * (.pp_ts / $mpp) + 0.50 * (.tg_ts / $mtg)) else -1 end),
                score_cod: (if .status == "OK" then (0.70 * (.pp_ts / $mpp) + 0.30 * (.tg_ts / $mtg)) else -1 end),
                score_cht: (if .status == "OK" then (0.25 * (.pp_ts / $mpp) + 0.75 * (.tg_ts / $mtg)) else -1 end),
                tags: []
            }
        )
        | (if any(.[]; .smoke == "PASS") then
            ([to_entries[] | select(.value.smoke == "PASS")] )
           else
            ([to_entries[] | select(.value.status == "OK")] )
           end) as $elig
        | (if ($elig | length) > 0 then ($elig | max_by(.value.score_bal).key) else -1 end) as $w_bal
        | (if ($elig | length) > 0 then ($elig | max_by(.value.score_cod).key) else -1 end) as $w_cod
        | (if ($elig | length) > 0 then ($elig | max_by(.value.score_cht).key) else -1 end) as $w_cht
        | to_entries
        | map(
            .value
            + {
                tags: (
                    (if .key == $w_bal then ["BAL"] else [] end)
                    + (if .key == $w_cod then ["COD"] else [] end)
                    + (if .key == $w_cht then ["CHT"] else [] end)
                )
            }
        )
        | sort_by(
            (if .smoke == "PASS" then 0 elif .smoke == "SKIP" and .status == "OK" then 1 elif .status == "OK" then 2 else 3 end),
            -.score_bal
        )
    ' <<<"$results_json")"

    local any_pass
    any_pass="$(jq -r 'any(.[]; .smoke == "PASS")' <<<"$ranked_json")"
    if [[ "$any_pass" != "true" ]]; then
        log_warn "No candidate passed the real chat/tool-calling smoke check! Review results carefully."
    fi

    local ts report_file
    ts="$(date +%Y%m%d-%H%M%S)"
    report_file="$LOGS_DIR/bench-${ts}.json"
    jq -n \
        --arg timestamp "$ts" \
        --arg model "$model_rel" \
        --arg mode "$mode" \
        --argjson threads "$THREADS" \
        --argjson n_prompt "$SUB_BENCH_PROMPT" \
        --argjson n_gen "$SUB_BENCH_GEN" \
        --argjson reps "$SUB_BENCH_REPS" \
        --argjson results "$ranked_json" \
        '{timestamp:$timestamp, model:$model, mode:$mode, threads:$threads, n_prompt:$n_prompt, n_gen:$n_gen, reps:$reps, results:$results}' \
        > "$report_file"

    local w
    w="$(ui_rule_width)"
    ui_header "Benchmark Results (${mode})" "$(truncate_to_width "$model_rel" 40)"
    printf '  %-2s %-11s %7s %7s %-4s %s\n' "#" "config" "pp t/s" "tg t/s" "chk" "win"
    ui_footer

    local count r_i rl rpp rtg rchk rtags
    count="$(jq 'length' <<<"$ranked_json")"
    for (( r_i = 0; r_i < count; r_i++ )); do
        rl="$(jq -r --argjson i "$r_i" '.[$i].label' <<<"$ranked_json")"
        rpp="$(jq -r --argjson i "$r_i" 'if .[$i].status == "OK" then (.[$i].pp_ts * 10 | round / 10 | tostring) else "-" end' <<<"$ranked_json")"
        rtg="$(jq -r --argjson i "$r_i" 'if .[$i].status == "OK" then (.[$i].tg_ts * 10 | round / 10 | tostring) else "-" end' <<<"$ranked_json")"
        rchk="$(jq -r --argjson i "$r_i" 'if .[$i].status != "OK" then "ERR" else .[$i].smoke end' <<<"$ranked_json")"
        rtags="$(jq -r --argjson i "$r_i" '.[$i].tags | join(",")' <<<"$ranked_json")"
        printf '  %-2d %-11s %7s %7s %-4s %s\n' "$((r_i + 1))" "$(truncate_to_width "$rl" 11)" "$rpp" "$rtg" "$rchk" "$rtags"
    done
    ui_footer
    wrap_text "  " "BAL=Balanced  COD=Coding(pp)  CHT=Chat(tg)" "$w" "$DIM"
    wrap_text "  " "Report: $(pretty_path "$report_file")" "$w" "$DIM"

    apply_bench_selection_menu "$ranked_json" "$count" "1" "$bench_had_router"

    if [[ "$bench_had_router" == "1" ]] && [[ "$BENCH_RESTARTED_ROUTER" != "1" ]] && [[ -t 0 ]] && [[ "$SUB_YES" != "1" ]]; then
        if confirm_action "Restart router now with previous settings?"; then
            resolve_effective_config client
            ensure_runtime_prereqs
            start_router
            print_banner
        fi
    fi
}

run_wizard_subshell_action() {
    local choice="$1"
    local wiz_wd_file="$2"
    local wiz_int="0"
    trap 'wiz_int=1' INT
    local rc=0
    set +e
    (
        set -euo pipefail
        case "$choice" in
            1)
                cmd_up
                printf '%s\n' "$LLAMA_WORKDIR" > "$wiz_wd_file"
                ;;
            2)
                resolve_effective_config server
                cmd_setup
                printf '%s\n' "$LLAMA_WORKDIR" > "$wiz_wd_file"
                ;;
            3) cmd_pull ;;
            4) cmd_models; cmd_load ;;
            5) SUB_UNLOAD_ALL="1"; cmd_unload ;;
            6) cmd_test_tools ;;
            7) cmd_stop ;;
            8) usage ;;
            9) cmd_sync_pi ;;
            10) SUB_WATCH="1"; cmd_stats ;;
            12) cmd_bench ;;
            13) cmd_chat ;;
            14) cmd_remove ;;
            15) cmd_vision ;;
        esac
    )
    rc=$?
    set -e
    trap - INT
    if [[ -s "$wiz_wd_file" ]]; then
        local updated_wd=""
        updated_wd="$(head -n1 "$wiz_wd_file" 2>/dev/null || true)"
        if [[ -n "$updated_wd" ]] && [[ "$updated_wd" != "$LLAMA_WORKDIR" ]]; then
            set_workdir_paths "$updated_wd"
        fi
        : > "$wiz_wd_file"
    fi
    return "$rc"
}

cmd_wizard() {
    if [[ ! -t 0 ]]; then
        usage
        return 0
    fi

    local wiz_wd_file=""
    wiz_wd_file="$(mktemp 2>/dev/null || echo "${TMPDIR:-/tmp}/.llama-wiz-wd.$$")"
    local first_pass="1"

    while true; do
        resolve_effective_config client

        ui_header "llama.cpp Termux Wizard"
        if is_inside_proot; then
            log_warn "In PRoot Linux; setup/start need native Termux."
        fi
        if is_router_running; then
            printf '  Router : %bRUNNING%b (%s)\n' "$GREEN" "$NC" "$ACTIVE_BACKEND"
            ui_kv "URL" "$(base_url)"
        else
            printf '  Router : %bSTOPPED%b\n' "$YELLOW" "$NC"
        fi
        ui_kv "Workdir" "$(pretty_path "$LLAMA_WORKDIR")"
        printf '\n'
        ui_menu_item "1" "Setup & Start Router (up)"
        ui_menu_item "2" "Setup Dependencies Only (setup)"
        ui_menu_item "3" "Download Model (pull)"
        ui_menu_item "4" "List & Load Model (load)"
        ui_menu_item "5" "Unload All Models (unload --all)"
        ui_menu_item "6" "Test Tool Calling (test-tools)"
        ui_menu_item "7" "Stop Router (stop)"
        ui_menu_item "8" "CLI Help (--help)"
        ui_menu_item "9" "Sync Pi Config (sync-pi)"
        ui_menu_item "10" "Realtime Stats (stats --watch)"
        ui_menu_item "11" "Profiles & Composer (profile)"
        ui_menu_item "12" "Benchmark Backends (bench)"
        ui_menu_item "13" "Open Chat UI in Browser (chat)"
        ui_menu_item "14" "Remove Model / Cleanup (remove)"
        ui_menu_item "15" "Vision / mmproj Setup (vision)"
        ui_menu_item "0" "Exit"
        ui_footer

        local def_act="0"
        if [[ "$first_pass" == "1" ]] && ! is_router_running; then
            def_act="1"
        fi

        local choice=""
        if ! read -r -p "Action [0-15, def ${def_act}]: " choice; then
            printf '\n'
            rm -f "$wiz_wd_file"
            return 0
        fi
        choice="${choice:-$def_act}"
        first_pass="0"

        case "${choice,,}" in
            0|q|quit|exit|b|back)
                rm -f "$wiz_wd_file"
                return 0
                ;;
            11)
                cmd_profile "wizard"
                ;;
            1|2|3|4|5|6|7|8|9|10|12|13|14|15)
                local wrc=0
                run_wizard_subshell_action "$choice" "$wiz_wd_file" || wrc=$?
                if [[ "$choice" != "10" ]]; then
                    ui_pause "Press Enter for main menu..."
                fi
                ;;
            *)
                log_warn "Invalid wizard option: '$choice' (enter 0..15)."
                ;;
        esac
    done
}

# ------------------------------------------------------------------------------
# Main Dispatcher
# ------------------------------------------------------------------------------
main() {
    parse_cli_args "$@"

    case "$COMMAND" in
        wizard)             cmd_wizard ;;
        up)                 cmd_up ;;
        setup)              resolve_effective_config server; cmd_setup ;;
        pull|download)      cmd_pull ;;
        models|list)        cmd_models ;;
        load|use|switch)    cmd_load ;;
        unload)             cmd_unload ;;
        remove|rm)          cmd_remove ;;
        rescan)             cmd_rescan ;;
        start)              cmd_start ;;
        stop)               cmd_stop ;;
        restart)            cmd_restart ;;
        status)             cmd_status ;;
        logs)               cmd_logs ;;
        url)                cmd_url ;;
        chat|ui|open)       cmd_chat ;;
        stats|monitor|top)  cmd_stats ;;
        test-tools)         cmd_test_tools ;;
        bench|benchmark)    cmd_bench ;;
        devices)            cmd_devices ;;
        presets-init)       cmd_presets_init ;;
        profile|profiles)   cmd_profile ;;
        vision|mmproj)      cmd_vision ;;
        sync-pi)            cmd_sync_pi ;;
        install-cli)        cmd_install_cli ;;
        uninstall-cli)      cmd_uninstall_cli ;;
        *)
            log_error "Unknown command: '$COMMAND'"
            echo "Run './${SCRIPT_NAME} --help' for usage." >&2
            exit 1
            ;;
    esac
}

main "$@"

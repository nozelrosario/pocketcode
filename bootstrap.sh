#!/data/data/com.termux/files/usr/bin/env bash

# Re-exec under bash if invoked via POSIX sh/dash (e.g. `sh bootstrap.sh`)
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
# PocketCode Bootstrap Launcher
# Thin entry point for Termux-based AI-assisted Android development workspace.
# Runs cleanly on Android /sdcard (noexec) when invoked via `bash bootstrap.sh`.
# ==============================================================================

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd -P || pwd)"
SCRIPTS_DIR="${ROOT_DIR}/scripts"

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
    BOLD=$'\033[1m'
    CYAN=$'\033[0;36m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'
    RED=$'\033[0;31m'
    DIM=$'\033[2m'
    NC=$'\033[0m'
else
    BOLD=''
    CYAN=''
    GREEN=''
    YELLOW=''
    RED=''
    DIM=''
    NC=''
fi

require_script() {
    local path="$1"
    if [[ ! -f "$path" ]]; then
        printf '%b[ERROR]%b Missing script: %s\n' "$RED" "$NC" "$path" >&2
        exit 1
    fi
}

print_usage() {
    cat <<EOF
${BOLD}PocketCode${NC} — Your phone is a dev box.

${BOLD}USAGE:${NC}
  bash bootstrap.sh                 Open interactive launcher menu
  bash bootstrap.sh <command> [args]

${BOLD}COMMANDS:${NC}
  env | setup [args...]     Run workspace & AI harness installer (setup-dev.sh)
  git | profile [args...]   Add isolated Git, SSH & gh CLI profile (add-git-profile.sh)
  llm | server [args...]    Launch local llama.cpp router manager (llama-termux.sh)
  chat | ui [args...]       Open built-in Llama Chat UI in your phone browser
  dev | start [dir]         Start AcodeX (axs) and open PRoot Ubuntu (dev-start.sh)
  status                    Quick read-only check of installed host tools
  help | -h | --help        Show this help message

${BOLD}EXAMPLES:${NC}
  bash bootstrap.sh env
  bash bootstrap.sh git work
  bash bootstrap.sh llm up
  bash bootstrap.sh chat
  bash bootstrap.sh dev /sdcard/Projects/work
  bash bootstrap.sh status
EOF
}

check_cmd() {
    local label="$1"
    local bin="$2"
    if command -v "$bin" >/dev/null 2>&1; then
        printf '  %-16s %bINSTALLED%b\n' "$label" "$GREEN" "$NC"
    else
        printf '  %-16s %bmissing%b\n' "$label" "$YELLOW" "$NC"
    fi
}

show_status() {
    printf '\n%b-- PocketCode Host Status ----------------%b\n' "${CYAN}${BOLD}" "$NC"
    check_cmd "git" "git"
    check_cmd "gh" "gh"
    check_cmd "curl" "curl"
    check_cmd "jq" "jq"
    check_cmd "node" "node"
    check_cmd "proot-distro" "proot-distro"
    check_cmd "axs (AcodeX)" "axs"
    check_cmd "agy" "agy"
    check_cmd "claude" "claude"
    check_cmd "pi" "pi"
    check_cmd "llama-server" "llama-server"
    check_cmd "llm-server" "llm-server"
    if [[ -f "${HOME}/dev-start.sh" ]]; then
        printf '  %-16s %bINSTALLED%b\n' "~/dev-start.sh" "$GREEN" "$NC"
    else
        printf '  %-16s %bmissing%b\n' "~/dev-start.sh" "$YELLOW" "$NC"
    fi
    printf '%b------------------------------------------%b\n' "$CYAN" "$NC"
    printf '%bNote:%b Run `bash bootstrap.sh env` to audit both Termux and PRoot Ubuntu.\n' "$DIM" "$NC"
}

run_interactive_menu() {
    while true; do
        printf '\n%b-- PocketCode ----------------------------%b\n' "${CYAN}${BOLD}" "$NC"
        printf '%bYour phone is a dev box.%b\n\n' "$DIM" "$NC"
        printf '  %b1)%b Workspace & AI Harnesses  %b(env)%b\n' "$BOLD" "$NC" "$DIM" "$NC"
        printf '     %bTermux base, PRoot Ubuntu, agy/claude/pi, AcodeX%b\n' "$DIM" "$NC"
        printf '  %b2)%b Git & GitHub CLI Profile  %b(git)%b\n' "$BOLD" "$NC" "$DIM" "$NC"
        printf '     %bScoped workspace, SSH key, includeIf & gh router%b\n' "$DIM" "$NC"
        printf '  %b3)%b Local LLM Router Server   %b(llm)%b\n' "$BOLD" "$NC" "$DIM" "$NC"
        printf '     %bOffline llama.cpp server, Vulkan/OpenCL & bench%b\n' "$DIM" "$NC"
        printf '  %b4)%b Launch Dev Session        %b(dev)%b\n' "$BOLD" "$NC" "$DIM" "$NC"
        printf '     %bStart AcodeX (axs) and enter PRoot Ubuntu%b\n' "$DIM" "$NC"
        printf '  %b5)%b Open Local Chat UI        %b(chat)%b\n' "$BOLD" "$NC" "$DIM" "$NC"
        printf '     %bOpen llama-server Llama Chat in phone browser%b\n' "$DIM" "$NC"
        printf '  %b6)%b Host Tool Status          %b(status)%b\n' "$BOLD" "$NC" "$DIM" "$NC"
        printf '  %b0)%b Exit\n' "$BOLD" "$NC"
        printf '%b------------------------------------------%b\n' "$CYAN" "$NC"

        local choice=""
        if ! read -r -p "Select [0-6]: " choice; then
            printf '\n'
            exit 0
        fi

        case "$choice" in
            1|env|setup)
                require_script "${SCRIPTS_DIR}/setup-dev.sh"
                bash "${SCRIPTS_DIR}/setup-dev.sh" || printf '%b[WARN]%b setup-dev.sh exited with status %s\n' "$YELLOW" "$NC" "$?" >&2
                ;;
            2|git|profile)
                require_script "${SCRIPTS_DIR}/add-git-profile.sh"
                bash "${SCRIPTS_DIR}/add-git-profile.sh" || printf '%b[WARN]%b add-git-profile.sh exited with status %s\n' "$YELLOW" "$NC" "$?" >&2
                ;;
            3|llm|server)
                require_script "${SCRIPTS_DIR}/llama-termux.sh"
                bash "${SCRIPTS_DIR}/llama-termux.sh" || printf '%b[WARN]%b llama-termux.sh exited with status %s\n' "$YELLOW" "$NC" "$?" >&2
                ;;
            4|dev|start)
                require_script "${SCRIPTS_DIR}/dev-start.sh"
                bash "${SCRIPTS_DIR}/dev-start.sh" || printf '%b[WARN]%b dev-start.sh exited with status %s\n' "$YELLOW" "$NC" "$?" >&2
                ;;
            5|chat|ui)
                require_script "${SCRIPTS_DIR}/llama-termux.sh"
                bash "${SCRIPTS_DIR}/llama-termux.sh" chat || printf '%b[WARN]%b llama-termux.sh chat exited with status %s\n' "$YELLOW" "$NC" "$?" >&2
                ;;
            6|status)
                show_status
                ;;
            0|q|quit|exit)
                exit 0
                ;;
            *)
                printf '%bPlease enter a number between 0 and 6.%b\n' "$YELLOW" "$NC"
                ;;
        esac
    done
}

main() {
    if [[ $# -eq 0 ]]; then
        if [[ -t 0 ]]; then
            run_interactive_menu
        else
            print_usage
        fi
        exit 0
    fi

    local cmd="$1"
    shift

    case "$cmd" in
        env|setup)
            require_script "${SCRIPTS_DIR}/setup-dev.sh"
            exec bash "${SCRIPTS_DIR}/setup-dev.sh" "$@"
            ;;
        git|profile)
            require_script "${SCRIPTS_DIR}/add-git-profile.sh"
            exec bash "${SCRIPTS_DIR}/add-git-profile.sh" "$@"
            ;;
        llm|server)
            require_script "${SCRIPTS_DIR}/llama-termux.sh"
            exec bash "${SCRIPTS_DIR}/llama-termux.sh" "$@"
            ;;
        chat|ui)
            require_script "${SCRIPTS_DIR}/llama-termux.sh"
            exec bash "${SCRIPTS_DIR}/llama-termux.sh" chat "$@"
            ;;
        dev|start)
            require_script "${SCRIPTS_DIR}/dev-start.sh"
            exec bash "${SCRIPTS_DIR}/dev-start.sh" "$@"
            ;;
        status)
            show_status
            ;;
        help|-h|--help)
            print_usage
            ;;
        *)
            printf '%b[ERROR]%b Unknown command: %s\n\n' "$RED" "$NC" "$cmd" >&2
            print_usage >&2
            exit 1
            ;;
    esac
}

main "$@"

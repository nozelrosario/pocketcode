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

GLOBAL_CLI_NAME="pocketcode"
GLOBAL_CLI_MARKER="# Managed by PocketCode (install-cli)"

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
  install-cli [-y|--yes]    Install global '${GLOBAL_CLI_NAME}' command to run from anywhere
  uninstall-cli [-y|--yes]  Remove global '${GLOBAL_CLI_NAME}' command
  help | -h | --help        Show this help message

${BOLD}EXAMPLES:${NC}
  bash bootstrap.sh install-cli
  bash bootstrap.sh env
  bash bootstrap.sh git work
  bash bootstrap.sh llm up
  bash bootstrap.sh chat
  bash bootstrap.sh dev /sdcard/Projects/work
  bash bootstrap.sh status
EOF
}

resolve_cli_bin_path() {
    if [[ -n "${PREFIX:-}" ]] && [[ -d "${PREFIX}/bin" ]] && [[ -w "${PREFIX}/bin" ]]; then
        printf '%s/bin/%s\n' "${PREFIX%/}" "$GLOBAL_CLI_NAME"
    elif [[ -d "/usr/local/bin" ]] && [[ -w "/usr/local/bin" ]]; then
        printf '/usr/local/bin/%s\n' "$GLOBAL_CLI_NAME"
    else
        printf '%s/.local/bin/%s\n' "$HOME" "$GLOBAL_CLI_NAME"
    fi
}

is_managed_cli_wrapper() {
    local path="$1"
    [[ -f "$path" ]] && grep -Fq "$GLOBAL_CLI_MARKER" "$path" 2>/dev/null
}

confirm_prompt() {
    local question="$1"
    local assume_yes="$2"
    if [[ "$assume_yes" == "1" ]]; then
        return 0
    fi
    if [[ ! -t 0 ]]; then
        printf '%b[ERROR]%b Confirmation required in non-interactive mode. Re-run with -y / --yes.\n' "$RED" "$NC" >&2
        exit 1
    fi
    local reply=""
    read -r -p "${question} [Y/n]: " reply || true
    reply="${reply:-y}"
    [[ "$reply" =~ ^[Yy]$ ]]
}

parse_cli_yes_flag() {
    local yes="0"
    local arg
    for arg in "$@"; do
        case "$arg" in
            -y|--yes) yes="1" ;;
            *)
                printf '%b[ERROR]%b Unknown flag: %s\n' "$RED" "$NC" "$arg" >&2
                exit 1
                ;;
        esac
    done
    printf '%s\n' "$yes"
}

install_cli() {
    local assume_yes
    assume_yes="$(parse_cli_yes_flag "$@")"

    local target_bootstrap="${ROOT_DIR}/bootstrap.sh"
    require_script "$target_bootstrap"

    local wrapper_path
    wrapper_path="$(resolve_cli_bin_path)"
    local wrapper_dir
    wrapper_dir="$(dirname "$wrapper_path")"

    if [[ -e "$wrapper_path" ]] && ! is_managed_cli_wrapper "$wrapper_path"; then
        printf '%b[ERROR]%b Refusing to overwrite non-PocketCode file: %s\n' "$RED" "$NC" "$wrapper_path" >&2
        exit 1
    fi

    local quoted_target
    printf -v quoted_target '%q' "$target_bootstrap"
    local tmp_wrapper=""
    mkdir -p "$wrapper_dir"
    tmp_wrapper="$(mktemp "${wrapper_dir}/.${GLOBAL_CLI_NAME}.XXXXXX")"
    cat > "$tmp_wrapper" <<EOF
#!/usr/bin/env bash
${GLOBAL_CLI_MARKER}
TARGET=${quoted_target}
if [[ ! -f "\$TARGET" ]]; then
    echo "[ERROR] PocketCode bootstrap.sh not found at: \$TARGET" >&2
    echo "Re-run 'bash bootstrap.sh install-cli' from your PocketCode directory." >&2
    exit 1
fi
exec bash "\$TARGET" "\$@"
EOF
    chmod 755 "$tmp_wrapper"

    if [[ -f "$wrapper_path" ]] && cmp -s "$tmp_wrapper" "$wrapper_path"; then
        rm -f "$tmp_wrapper"
        printf '%b[OK]%b Global '\''%s'\'' command is already up to date: %s\n' "$GREEN" "$NC" "$GLOBAL_CLI_NAME" "$wrapper_path"
        return 0
    fi

    if ! confirm_prompt "Install global '${GLOBAL_CLI_NAME}' command at ${wrapper_path} -> ${target_bootstrap}?" "$assume_yes"; then
        rm -f "$tmp_wrapper"
        printf '%b[INFO]%b Cancelled global '\''%s'\'' installation.\n' "$CYAN" "$NC" "$GLOBAL_CLI_NAME"
        return 0
    fi

    mv -f "$tmp_wrapper" "$wrapper_path"
    chmod 755 "$wrapper_path"
    printf '%b[OK]%b Installed global '\''%s'\'' command: %s -> %s\n' "$GREEN" "$NC" "$GLOBAL_CLI_NAME" "$wrapper_path" "$target_bootstrap"

    if [[ ":${PATH}:" != *":${wrapper_dir}:"* ]]; then
        printf '%b[WARN]%b %s is not in your PATH yet. Add this to ~/.bashrc:\n' "$YELLOW" "$NC" "$wrapper_dir" >&2
        printf '  export PATH="%s:$PATH"\n' "$wrapper_dir" >&2
    fi
}

uninstall_cli() {
    local assume_yes
    assume_yes="$(parse_cli_yes_flag "$@")"

    local wrapper_path
    wrapper_path="$(resolve_cli_bin_path)"

    if [[ ! -e "$wrapper_path" ]]; then
        printf '%b[INFO]%b Global '\''%s'\'' command is not installed at %s.\n' "$CYAN" "$NC" "$GLOBAL_CLI_NAME" "$wrapper_path"
        return 0
    fi

    if ! is_managed_cli_wrapper "$wrapper_path"; then
        printf '%b[ERROR]%b Refusing to remove non-PocketCode file: %s\n' "$RED" "$NC" "$wrapper_path" >&2
        exit 1
    fi

    if ! confirm_prompt "Remove global '${GLOBAL_CLI_NAME}' command at ${wrapper_path}?" "$assume_yes"; then
        printf '%b[INFO]%b Cancelled removal.\n' "$CYAN" "$NC" "$GLOBAL_CLI_NAME"
        return 0
    fi

    rm -f "$wrapper_path"
    printf '%b[OK]%b Removed global '\''%s'\'' command: %s\n' "$GREEN" "$NC" "$GLOBAL_CLI_NAME" "$wrapper_path"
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
    check_cmd "pocketcode" "pocketcode"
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
        printf '  %b7)%b Install Global CLI        %b(install-cli)%b\n' "$BOLD" "$NC" "$DIM" "$NC"
        printf '     %bRun '\''pocketcode'\'' from anywhere in Termux%b\n' "$DIM" "$NC"
        printf '  %b0)%b Exit\n' "$BOLD" "$NC"
        printf '%b------------------------------------------%b\n' "$CYAN" "$NC"

        local choice=""
        if ! read -r -p "Select [0-7]: " choice; then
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
            7|install-cli)
                install_cli || printf '%b[WARN]%b install-cli exited with status %s\n' "$YELLOW" "$NC" "$?" >&2
                ;;
            0|q|quit|exit)
                exit 0
                ;;
            *)
                printf '%bPlease enter a number between 0 and 7.%b\n' "$YELLOW" "$NC"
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
        install-cli)
            install_cli "$@"
            ;;
        uninstall-cli)
            uninstall_cli "$@"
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

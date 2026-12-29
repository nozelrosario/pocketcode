#!/bin/bash

# Self-extracting wrapper: deploys the installer to ~/setup-dev.sh safely
# without blindly overwriting an existing customized copy.
TMP_SETUP=$(mktemp)
cat << 'EOF' > "$TMP_SETUP"
#!/bin/bash

# ==============================================================================
# Interactive Termux & PRoot Ubuntu Multi-Harness Development Environment Setup
# Supports: Antigravity CLI (agy), Claude CLI (claude), Pi Coding Agent (pi)
# Safe to run repeatedly: detects existing setups across Termux & PRoot Ubuntu
# and skips by default.
# ==============================================================================

set -e
set -o pipefail

# Color definitions for clear, readable logging
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Logging functions
log_info()    { echo -e "${BLUE}[INFO]${NC} $(date +'%T') - $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date +'%T') - $1"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $(date +'%T') - $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $(date +'%T') - $1"; }
log_step()    { echo -e "\n${CYAN}==================================================${NC}\n${CYAN}${BOLD} $1${NC}\n${CYAN}==================================================${NC}"; }

# Minimum Node.js version required by @earendil-works/pi-coding-agent
PI_MIN_NODE_VERSION="22.19.0"
PI_NPM_PACKAGE="@earendil-works/pi-coding-agent"
CLAUDE_NPM_PACKAGE="@anthropic-ai/claude-code"
PROOT_DISTRO_NAME="ubuntu"

# Runtime flags
INTERACTIVE=0
if [ -t 0 ]; then
    INTERACTIVE=1
fi

INSIDE_PROOT=0

# Selection state
SEL_AGY=0
SEL_CLAUDE=0
SEL_PI=0
AGY_TARGET="proot"   # proot | termux | both
PI_TARGET="termux"   # termux | proot | both
NEED_PROOT=0

# ==============================================================================
# Helper Functions
# ==============================================================================

# Compare two semantic versions: returns 0 if actual >= required
version_gte() {
    local actual="${1#v}"
    local required="${2#v}"
    local a_maj a_min a_pat r_maj r_min r_pat
    IFS=. read -r a_maj a_min a_pat <<< "$actual"
    IFS=. read -r r_maj r_min r_pat <<< "$required"
    a_maj="${a_maj%%[^0-9]*}"; a_min="${a_min%%[^0-9]*}"; a_pat="${a_pat%%[^0-9]*}"
    r_maj="${r_maj%%[^0-9]*}"; r_min="${r_min%%[^0-9]*}"; r_pat="${r_pat%%[^0-9]*}"
    a_maj=${a_maj:-0}; a_min=${a_min:-0}; a_pat=${a_pat:-0}
    r_maj=${r_maj:-0}; r_min=${r_min:-0}; r_pat=${r_pat:-0}
    if (( a_maj != r_maj )); then
        (( a_maj > r_maj ))
    elif (( a_min != r_min )); then
        (( a_min > r_min ))
    else
        (( a_pat >= r_pat ))
    fi
}

# Prompt yes/no safely; respects non-interactive stdin by returning default
prompt_yes_no() {
    local question="$1"
    local default="${2:-n}" # y or n
    local hint="[y/N]"
    if [ "$default" = "y" ]; then
        hint="[Y/n]"
    fi

    if [ "$INTERACTIVE" -eq 0 ]; then
        [ "$default" = "y" ]
        return
    fi

    local reply=""
    read -r -p "$question $hint: " reply || true
    reply="${reply:-$default}"
    [[ "$reply" =~ ^[Yy]$ ]]
}

# Prompt action for an already-installed harness: outputs skip | update | overwrite
prompt_existing_action() {
    local label="$1"
    local details="$2"

    echo -e "\n${YELLOW}[EXISTING]${NC} ${BOLD}${label}${NC} is already installed (${details})." >&2
    if [ "$INTERACTIVE" -eq 0 ]; then
        echo -e "${BLUE}[INFO]${NC} Non-interactive shell: skipping existing ${label}." >&2
        echo "skip"
        return
    fi

    local choice=""
    while true; do
        read -r -p "Choose action for ${label}: [s]kip (default) / [u]pdate / [o]verwrite: " choice || true
        choice=$(echo "${choice:-s}" | tr '[:upper:]' '[:lower:]')
        case "$choice" in
            s|skip)
                echo "skip"
                return
                ;;
            u|update)
                echo "update"
                return
                ;;
            o|overwrite|reinstall)
                echo "overwrite"
                return
                ;;
            *)
                echo -e "${RED}Please enter s, u, or o.${NC}" >&2
                ;;
        esac
    done
}

# Detect if the script was accidentally invoked from inside a PRoot container
detect_inside_proot() {
    INSIDE_PROOT=0
    local krel=""
    krel=$(uname -r 2>/dev/null || true)
    if [[ "$krel" == *PRoot* ]] || [[ "$krel" == *proot* ]]; then
        INSIDE_PROOT=1
    elif [ -z "${TERMUX_VERSION:-}" ] && [ -z "${TERMUX_APP__APP_VERSION_NAME:-}" ] && [ -f /etc/os-release ] && grep -qiE 'ubuntu|debian' /etc/os-release 2>/dev/null; then
        INSIDE_PROOT=1
    fi
}

# Check whether Termux package is installed
termux_pkg_installed() {
    local pkg_name="$1"
    pkg list-installed 2>/dev/null | grep -q "^${pkg_name}/"
}

# Check whether Ubuntu PRoot container is installed (supports both modern Python
# proot-distro `containers/<name>/rootfs` and legacy `installed-rootfs/<name>`)
is_proot_ubuntu_installed() {
    local prefix_dir="${PREFIX:-/data/data/com.termux/files/usr}"
    local base_dir="$prefix_dir/var/lib/proot-distro"

    # 1. Direct container directory check (modern + legacy proot-distro layouts)
    if [ -d "$base_dir/containers/ubuntu/rootfs" ] || [ -d "$base_dir/installed-rootfs/ubuntu" ]; then
        PROOT_DISTRO_NAME="ubuntu"
        return 0
    fi

    if [ -d "$base_dir/containers" ]; then
        local first_ubuntu=""
        first_ubuntu=$(find "$base_dir/containers" -maxdepth 1 -mindepth 1 -type d -name 'ubuntu*' 2>/dev/null | head -n 1 || true)
        if [ -n "$first_ubuntu" ] && [ -d "$first_ubuntu/rootfs" ]; then
            PROOT_DISTRO_NAME=$(basename "$first_ubuntu")
            return 0
        fi
    fi

    # 2. Query proot-distro list --quiet (modern Python proot-distro)
    if command -v proot-distro &>/dev/null; then
        local quiet_list=""
        quiet_list=$(proot-distro list --quiet 2>/dev/null || true)
        if [ -n "$quiet_list" ]; then
            if echo "$quiet_list" | grep -Fxq "ubuntu"; then
                PROOT_DISTRO_NAME="ubuntu"
                return 0
            fi
            local alt_ubuntu=""
            alt_ubuntu=$(echo "$quiet_list" | grep -Ei '^ubuntu(:|-|$)' | head -n 1 || true)
            if [ -n "$alt_ubuntu" ]; then
                PROOT_DISTRO_NAME="$alt_ubuntu"
                return 0
            fi
        fi

        # 3. Fallback: ANSI-stripped `proot-distro list`
        # Modern format: "Installed containers:\n\n  * ubuntu"
        # Legacy format: "ubuntu (installed)"
        local plain_list=""
        plain_list=$(proot-distro list 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)
        if echo "$plain_list" | grep -qiE '(^[[:space:]]*\*[[:space:]]*ubuntu\b|ubuntu[[:space:]]*\(installed\))'; then
            PROOT_DISTRO_NAME="ubuntu"
            return 0
        fi
    fi

    return 1
}

# Find a binary cleanly in Native Termux (PATH + common local user dirs)
find_termux_bin() {
    local bin_name="$1"
    if command -v "$bin_name" &>/dev/null; then
        command -v "$bin_name"
        return 0
    fi
    local candidate=""
    for candidate in \
        "$HOME/.local/bin/$bin_name" \
        "$HOME/.antigravity/bin/$bin_name" \
        "$HOME/.gemini/antigravity-cli/bin/$bin_name"; do
        if [ -x "$candidate" ]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

# Run a command script inside PRoot Ubuntu (or directly if already inside PRoot)
run_in_proot() {
    if [ "$INSIDE_PROOT" -eq 1 ]; then
        bash -s -- "$@"
    else
        proot-distro login "$PROOT_DISTRO_NAME" -- bash -s -- "$@"
    fi
}

# Read-only detection of existing tools & harnesses across Termux & PRoot Ubuntu
detect_environment() {
    detect_inside_proot

    # Native Termux base info (or host info if invoked inside PRoot)
    TERMUX_NODE_VER=""
    TERMUX_NODE_OK=0
    if command -v node &>/dev/null; then
        TERMUX_NODE_VER=$(node -v 2>/dev/null | tr -d '\r' | head -n 1 || echo "")
        if [ -n "$TERMUX_NODE_VER" ] && version_gte "$TERMUX_NODE_VER" "$PI_MIN_NODE_VERSION"; then
            TERMUX_NODE_OK=1
        fi
    fi

    TERMUX_FD_STATUS="MISSING"
    command -v fd &>/dev/null && TERMUX_FD_STATUS="INSTALLED"
    TERMUX_RG_STATUS="MISSING"
    command -v rg &>/dev/null && TERMUX_RG_STATUS="INSTALLED"
    TERMUX_API_STATUS="MISSING"
    if [ "$INSIDE_PROOT" -eq 0 ]; then
        termux_pkg_installed "termux-api" && TERMUX_API_STATUS="INSTALLED"
    fi

    # AcodeX detection (supports both newer `axs` binary and legacy `acodex-server`)
    ACODEX_INSTALLED=0
    if command -v axs &>/dev/null || command -v acodex-server &>/dev/null; then
        ACODEX_INSTALLED=1
    elif [ -f "$HOME/.bashrc" ] && grep -qE "acodex-server|\baxs\b" "$HOME/.bashrc" 2>/dev/null; then
        ACODEX_INSTALLED=1
    fi

    # Native Termux harnesses
    AGY_TERMUX_INSTALLED=0
    AGY_TERMUX_PATH=""
    AGY_TERMUX_VER=""
    if [ "$INSIDE_PROOT" -eq 0 ]; then
        if AGY_TERMUX_PATH=$(find_termux_bin "agy"); then
            AGY_TERMUX_INSTALLED=1
            AGY_TERMUX_VER=$("$AGY_TERMUX_PATH" --version 2>/dev/null | tr -d '\r' | head -n 1 || echo "detected")
            [ -z "$AGY_TERMUX_VER" ] && AGY_TERMUX_VER="detected"
            if ! command -v agy &>/dev/null; then
                AGY_TERMUX_PATH="$AGY_TERMUX_PATH (not in PATH)"
            fi
        fi
    fi

    CLAUDE_TERMUX_INSTALLED=0
    CLAUDE_TERMUX_PATH=""
    CLAUDE_TERMUX_VER=""
    if [ "$INSIDE_PROOT" -eq 0 ]; then
        if CLAUDE_TERMUX_PATH=$(find_termux_bin "claude"); then
            CLAUDE_TERMUX_INSTALLED=1
            CLAUDE_TERMUX_VER=$("$CLAUDE_TERMUX_PATH" --version 2>/dev/null | tr -d '\r' | head -n 1 || echo "detected")
            [ -z "$CLAUDE_TERMUX_VER" ] && CLAUDE_TERMUX_VER="detected"
        fi
    fi

    PI_TERMUX_INSTALLED=0
    PI_TERMUX_PATH=""
    PI_TERMUX_VER=""
    if [ "$INSIDE_PROOT" -eq 0 ]; then
        if PI_TERMUX_PATH=$(find_termux_bin "pi"); then
            PI_TERMUX_INSTALLED=1
            PI_TERMUX_VER=$("$PI_TERMUX_PATH" --version 2>/dev/null | tr -d '\r' | head -n 1 || echo "detected")
            [ -z "$PI_TERMUX_VER" ] && PI_TERMUX_VER="detected"
        fi
    fi

    # PRoot Ubuntu & containerized tools
    PROOT_UBUNTU_INSTALLED=0
    AGY_PROOT_INSTALLED=0
    AGY_PROOT_PATH=""
    AGY_PROOT_VER=""
    CLAUDE_PROOT_INSTALLED=0
    CLAUDE_PROOT_PATH=""
    CLAUDE_PROOT_VER=""
    PI_PROOT_INSTALLED=0
    PI_PROOT_PATH=""
    PI_PROOT_VER=""
    PROOT_NODE_VER=""
    PROOT_NODE_OK=0
    PROOT_FD_STATUS="MISSING"
    PROOT_RG_STATUS="MISSING"

    local probe_out=""
    if [ "$INSIDE_PROOT" -eq 1 ] || is_proot_ubuntu_installed; then
        PROOT_UBUNTU_INSTALLED=1
        probe_out=$(run_in_proot << 'PROBE_EOF' 2>/dev/null || true
# Load container login/interactive environment (nvm, ~/.local/bin, etc.)
[ -f /etc/profile ] && . /etc/profile >/dev/null 2>&1 || true
[ -f "$HOME/.profile" ] && . "$HOME/.profile" >/dev/null 2>&1 || true
[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc" >/dev/null 2>&1 || true

# Strip host Termux paths appended by proot-distro so Termux tools are not
# misreported as installed inside PRoot Ubuntu.
CLEAN_PATH=""
IFS=: read -ra _pdirs <<< "$PATH"
for _d in "${_pdirs[@]}"; do
    case "$_d" in
        /data/data/com.termux/*) ;;
        "") ;;
        *) CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$_d" ;;
    esac
done
export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:$HOME/.gemini/antigravity-cli/bin:/usr/local/bin:/usr/bin:/bin${CLEAN_PATH:+:$CLEAN_PATH}"

if command -v node &>/dev/null; then
    echo "NODE_VER=$(node -v 2>/dev/null | tr -d '\r' | head -n 1 || echo '')"
fi
if command -v fd &>/dev/null || command -v fdfind &>/dev/null; then
    echo "PROOT_FD=INSTALLED"
fi
if command -v rg &>/dev/null; then
    echo "PROOT_RG=INSTALLED"
fi

resolve_bin() {
    local b="$1"
    if command -v "$b" &>/dev/null; then
        command -v "$b"
        return 0
    fi
    local c=""
    for c in "$HOME/.local/bin/$b" "$HOME/.antigravity/bin/$b" "$HOME/.gemini/antigravity-cli/bin/$b"; do
        if [ -x "$c" ]; then
            echo "$c"
            return 0
        fi
    done
    return 1
}

if p=$(resolve_bin agy); then
    v=$("$p" --version 2>/dev/null | tr -d '\r' | head -n 1 || echo '')
    echo "AGY_PATH=$p"
    echo "AGY_VER=${v:-detected}"
fi
if p=$(resolve_bin claude); then
    v=$("$p" --version 2>/dev/null | tr -d '\r' | head -n 1 || echo '')
    echo "CLAUDE_PATH=$p"
    echo "CLAUDE_VER=${v:-detected}"
fi
if p=$(resolve_bin pi); then
    v=$("$p" --version 2>/dev/null | tr -d '\r' | head -n 1 || echo '')
    echo "PI_PATH=$p"
    echo "PI_VER=${v:-detected}"
fi
PROBE_EOF
        )
    fi

    while IFS='=' read -r k v; do
        case "$k" in
            NODE_VER)
                PROOT_NODE_VER="$v"
                if [ -n "$v" ] && version_gte "$v" "$PI_MIN_NODE_VERSION"; then
                    PROOT_NODE_OK=1
                fi
                ;;
            PROOT_FD)    PROOT_FD_STATUS="$v" ;;
            PROOT_RG)    PROOT_RG_STATUS="$v" ;;
            AGY_PATH)    AGY_PROOT_INSTALLED=1; AGY_PROOT_PATH="$v" ;;
            AGY_VER)     AGY_PROOT_VER="$v" ;;
            CLAUDE_PATH) CLAUDE_PROOT_INSTALLED=1; CLAUDE_PROOT_PATH="$v" ;;
            CLAUDE_VER)  CLAUDE_PROOT_VER="$v" ;;
            PI_PATH)     PI_PROOT_INSTALLED=1; PI_PROOT_PATH="$v" ;;
            PI_VER)      PI_PROOT_VER="$v" ;;
        esac
    done <<< "$probe_out"

    # Backward-compatible aggregate flags
    AGY_INSTALLED=0
    if [ "$AGY_PROOT_INSTALLED" -eq 1 ] || [ "$AGY_TERMUX_INSTALLED" -eq 1 ]; then
        AGY_INSTALLED=1
    fi
    CLAUDE_INSTALLED=0
    if [ "$CLAUDE_PROOT_INSTALLED" -eq 1 ] || [ "$CLAUDE_TERMUX_INSTALLED" -eq 1 ]; then
        CLAUDE_INSTALLED=1
    fi
}

print_harness_rows() {
    local num="$1"
    local label="$2"
    local default_env="$3"
    local t_inst="$4"
    local t_ver="$5"
    local t_path="$6"
    local p_inst="$7"
    local p_ver="$8"
    local p_path="$9"

    if [ "$t_inst" -eq 1 ] && [ "$p_inst" -eq 1 ]; then
        printf "  %-4s %-24s %-15s ${GREEN}%-24s${NC} %s\n" "$num" "$label" "Native Termux" "INSTALLED ($t_ver)" "$t_path"
        printf "  %-4s %-24s %-15s ${GREEN}%-24s${NC} %s\n" "  " "$label" "PRoot Ubuntu" "INSTALLED ($p_ver)" "$p_path"
    elif [ "$p_inst" -eq 1 ]; then
        printf "  %-4s %-24s %-15s ${GREEN}%-24s${NC} %s\n" "$num" "$label" "PRoot Ubuntu" "INSTALLED ($p_ver)" "$p_path"
    elif [ "$t_inst" -eq 1 ]; then
        printf "  %-4s %-24s %-15s ${GREEN}%-24s${NC} %s\n" "$num" "$label" "Native Termux" "INSTALLED ($t_ver)" "$t_path"
    elif [ "$default_env" = "PRoot Ubuntu" ] && [ "$PROOT_UBUNTU_INSTALLED" -eq 0 ]; then
        printf "  %-4s %-24s %-15s ${YELLOW}%-24s${NC} %s\n" "$num" "$label" "$default_env" "PRoot NOT INSTALLED" "-"
    else
        printf "  %-4s %-24s %-15s ${YELLOW}%-24s${NC} %s\n" "$num" "$label" "$default_env" "NOT INSTALLED" "-"
    fi
}

print_status_table() {
    echo ""
    echo -e "${CYAN}${BOLD}================ Detected Harness & Environment Status ================${NC}"
    printf "  ${BOLD}%-4s %-24s %-15s %-24s %s${NC}\n" "#" "Harness" "Environment" "Status" "Location"
    echo -e "  --------------------------------------------------------------------------"

    print_harness_rows "1)" "Antigravity CLI (agy)" "PRoot Ubuntu" \
        "$AGY_TERMUX_INSTALLED" "$AGY_TERMUX_VER" "$AGY_TERMUX_PATH" \
        "$AGY_PROOT_INSTALLED" "$AGY_PROOT_VER" "$AGY_PROOT_PATH"

    print_harness_rows "2)" "Claude CLI (claude)" "PRoot Ubuntu" \
        "$CLAUDE_TERMUX_INSTALLED" "$CLAUDE_TERMUX_VER" "$CLAUDE_TERMUX_PATH" \
        "$CLAUDE_PROOT_INSTALLED" "$CLAUDE_PROOT_VER" "$CLAUDE_PROOT_PATH"

    print_harness_rows "3)" "Pi Coding Agent (pi)" "Termux / PRoot" \
        "$PI_TERMUX_INSTALLED" "$PI_TERMUX_VER" "$PI_TERMUX_PATH" \
        "$PI_PROOT_INSTALLED" "$PI_PROOT_VER" "$PI_PROOT_PATH"

    echo -e "  --------------------------------------------------------------------------"

    if [ "$INSIDE_PROOT" -eq 1 ]; then
        echo -e "  Execution Env  : ${YELLOW}Inside PRoot Ubuntu container${NC}"
    else
        local node_note="${YELLOW}NOT INSTALLED${NC}"
        if [ -n "$TERMUX_NODE_VER" ]; then
            if [ "$TERMUX_NODE_OK" -eq 1 ]; then
                node_note="${GREEN}${TERMUX_NODE_VER} (OK for Pi)${NC}"
            else
                node_note="${YELLOW}${TERMUX_NODE_VER} (Pi needs >= v${PI_MIN_NODE_VERSION})${NC}"
            fi
        fi
        echo -e "  Termux Node.js : $node_note"
        echo -e "  Termux Tools   : fd=${TERMUX_FD_STATUS}, rg=${TERMUX_RG_STATUS}, termux-api=${TERMUX_API_STATUS}"
    fi

    if [ "$PROOT_UBUNTU_INSTALLED" -eq 1 ]; then
        local pnode_note="${YELLOW}NOT INSTALLED${NC}"
        if [ -n "$PROOT_NODE_VER" ]; then
            if [ "$PROOT_NODE_OK" -eq 1 ]; then
                pnode_note="${GREEN}${PROOT_NODE_VER} (OK for Pi)${NC}"
            else
                pnode_note="${YELLOW}${PROOT_NODE_VER} (Pi needs >= v${PI_MIN_NODE_VERSION})${NC}"
            fi
        fi
        echo -e "  PRoot Ubuntu   : ${GREEN}INSTALLED (${PROOT_DISTRO_NAME})${NC} | Node.js: $pnode_note | fd=${PROOT_FD_STATUS}, rg=${PROOT_RG_STATUS}"
    else
        echo -e "  PRoot Ubuntu   : ${YELLOW}NOT INSTALLED${NC}"
    fi

    if [ "$INSIDE_PROOT" -eq 0 ]; then
        local acodex_note="${YELLOW}NOT INSTALLED${NC}"
        [ "$ACODEX_INSTALLED" -eq 1 ] && acodex_note="${GREEN}INSTALLED${NC}"
        local launcher_note="${YELLOW}NOT INSTALLED${NC}"
        [ -f "$HOME/dev-start.sh" ] && launcher_note="${GREEN}INSTALLED ($HOME/dev-start.sh)${NC}"

        echo -e "  AcodeX Server  : $acodex_note"
        echo -e "  Dev Launcher   : $launcher_note"
    fi
    echo -e "${CYAN}${BOLD}==========================================================================${NC}\n"
}

select_harnesses() {
    if [ "$INTERACTIVE" -eq 0 ]; then
        # Safe non-interactive default: select all harnesses (existing ones are skipped)
        SEL_AGY=1
        SEL_CLAUDE=1
        SEL_PI=1
        AGY_TARGET="proot"
        PI_TARGET="termux"
        NEED_PROOT=1
        log_info "Non-interactive shell: selecting all harnesses (existing installs will be skipped)."
        return
    fi

    echo -e "${BOLD}Which coding agent harness(es) would you like to install or manage?${NC}"
    echo "  Enter numbers separated by commas/spaces (e.g., 1,3), 'all' (default), or 'none':"
    echo "    1) Antigravity CLI (agy)      [PRoot Ubuntu (recommended) or Native Termux]"
    echo "    2) Claude CLI (claude)        [PRoot Ubuntu]"
    echo "    3) Pi Coding Agent (pi)       [Native Termux (recommended) or PRoot Ubuntu]"
    echo "  all) All three harnesses"
    echo " none) Skip harnesses (only run base checks, launcher & API key audit)"
    echo ""

    local input=""
    read -r -p "Selection [all]: " input || true
    input=$(echo "${input:-all}" | tr '[:upper:]' '[:lower:]' | tr ',' ' ')

    SEL_AGY=0
    SEL_CLAUDE=0
    SEL_PI=0

    for token in $input; do
        case "$token" in
            all)
                SEL_AGY=1; SEL_CLAUDE=1; SEL_PI=1
                ;;
            none|skip|0)
                SEL_AGY=0; SEL_CLAUDE=0; SEL_PI=0
                ;;
            1|agy|antigravity)
                SEL_AGY=1
                ;;
            2|claude)
                SEL_CLAUDE=1
                ;;
            3|pi)
                SEL_PI=1
                ;;
            *)
                log_warn "Ignoring unrecognized selection: '$token'"
                ;;
        esac
    done

    if [ "$SEL_AGY" -eq 1 ]; then
        local default_agy="1"
        if [ "$AGY_PROOT_INSTALLED" -eq 1 ] && [ "$AGY_TERMUX_INSTALLED" -eq 1 ]; then
            default_agy="3"
        elif [ "$AGY_TERMUX_INSTALLED" -eq 1 ] && [ "$AGY_PROOT_INSTALLED" -eq 0 ]; then
            default_agy="2"
        fi

        if [ "$INSIDE_PROOT" -eq 1 ]; then
            AGY_TARGET="proot"
        else
            echo ""
            echo -e "${BOLD}Where should Antigravity CLI (agy) be installed/managed?${NC}"
            echo "  1) PRoot Ubuntu (Recommended — glibc ELF binary, runs cleanly inside 'dev')"
            echo "  2) Native Termux (Only if using glibc-runner / custom Termux setup)"
            echo "  3) Both PRoot Ubuntu and Native Termux"
            local agy_choice=""
            read -r -p "agy target [${default_agy}]: " agy_choice || true
            agy_choice="${agy_choice:-$default_agy}"
            case "$agy_choice" in
                2|termux) AGY_TARGET="termux" ;;
                3|both)   AGY_TARGET="both" ;;
                *)        AGY_TARGET="proot" ;;
            esac
        fi
    fi

    if [ "$SEL_PI" -eq 1 ]; then
        local default_pi="1"
        if [ "$PI_TERMUX_INSTALLED" -eq 1 ] && [ "$PI_PROOT_INSTALLED" -eq 1 ]; then
            default_pi="3"
        elif [ "$PI_PROOT_INSTALLED" -eq 1 ] && [ "$PI_TERMUX_INSTALLED" -eq 0 ]; then
            default_pi="2"
        fi

        if [ "$INSIDE_PROOT" -eq 1 ]; then
            PI_TARGET="proot"
        else
            echo ""
            echo -e "${BOLD}Where should Pi Coding Agent (pi) be installed/managed?${NC}"
            echo "  1) Native Termux (Recommended — fast, direct termux-api clipboard & storage)"
            echo "  2) PRoot Ubuntu (Alongside Claude CLI and agy)"
            echo "  3) Both Native Termux and PRoot Ubuntu"
            local pi_choice=""
            read -r -p "Pi target [${default_pi}]: " pi_choice || true
            pi_choice="${pi_choice:-$default_pi}"
            case "$pi_choice" in
                2|proot|ubuntu) PI_TARGET="proot" ;;
                3|both)         PI_TARGET="both" ;;
                *)              PI_TARGET="termux" ;;
            esac
        fi
    fi

    if [ "$SEL_CLAUDE" -eq 1 ] \
        || { [ "$SEL_AGY" -eq 1 ] && [ "$AGY_TARGET" != "termux" ]; } \
        || { [ "$SEL_PI" -eq 1 ] && [ "$PI_TARGET" != "termux" ]; }; then
        NEED_PROOT=1
    fi

    log_info "Selected -> agy: $([ "$SEL_AGY" -eq 1 ] && echo "yes ($AGY_TARGET)" || echo no), claude: $([ "$SEL_CLAUDE" -eq 1 ] && echo yes || echo no), pi: $([ "$SEL_PI" -eq 1 ] && echo "yes ($PI_TARGET)" || echo no)"
}

# ==============================================================================
# Installation & Configuration Routines
# ==============================================================================

setup_termux_base() {
    if [ "$INSIDE_PROOT" -eq 1 ]; then
        log_warn "Detected execution inside PRoot Ubuntu; skipping native Termux pkg/storage setup."
        return 0
    fi

    log_step "Termux Base Environment Detection & Setup"

    # 1. Storage Permission Detection
    if [ -d "$HOME/storage/shared" ]; then
        log_success "Android shared storage link already exists."
    else
        log_info "Requesting Android storage permissions..."
        termux-setup-storage || true
        sleep 2
    fi

    # 2. Required Termux Package Audit (selective)
    local required_pkgs=(git gh termux-api curl)
    if [ "$NEED_PROOT" -eq 1 ] || [ "$PROOT_UBUNTU_INSTALLED" -eq 1 ]; then
        required_pkgs+=(proot-distro)
    fi
    # Ensure nodejs-lts only if Node is missing and Pi is NOT targeting Termux
    if ! command -v node &>/dev/null; then
        if ! { [ "$SEL_PI" -eq 1 ] && { [ "$PI_TARGET" = "termux" ] || [ "$PI_TARGET" = "both" ]; }; }; then
            required_pkgs+=(nodejs-lts)
        fi
    fi

    local missing_pkgs=()
    log_info "Checking required Termux packages..."
    for p in "${required_pkgs[@]}"; do
        if termux_pkg_installed "$p"; then
            log_info " - Package '$p': INSTALLED"
        else
            log_warn " - Package '$p': MISSING"
            missing_pkgs+=("$p")
        fi
    done

    if [ ${#missing_pkgs[@]} -gt 0 ]; then
        log_info "Updating package indexes and installing missing dependencies: ${missing_pkgs[*]}..."
        pkg update -y
        pkg install -y "${missing_pkgs[@]}"
        log_success "Missing Termux packages installed."
    else
        log_success "All required Termux packages are already present."
    fi

    # 3. CPU Wake Lock Acquisition
    if termux-wake-lock 2>/dev/null; then
        log_success "Termux wake-lock acquired."
    else
        log_warn "Could not acquire wake-lock (non-critical)."
    fi

    # 4. Workspace Directory Check
    local workspace="$HOME/storage/shared/Projects"
    if [ -d "$workspace" ]; then
        log_success "Workspace directory exists at: $workspace"
    else
        log_info "Creating workspace directory at: $workspace"
        mkdir -p "$workspace"
    fi
}

ensure_proot_ubuntu() {
    if [ "$INSIDE_PROOT" -eq 1 ]; then
        PROOT_UBUNTU_INSTALLED=1
        return 0
    fi

    if is_proot_ubuntu_installed; then
        log_success "Ubuntu PRoot container '${PROOT_DISTRO_NAME}' is already provisioned."
        PROOT_UBUNTU_INSTALLED=1
        return 0
    fi

    if ! command -v proot-distro &>/dev/null; then
        log_info "Installing proot-distro..."
        pkg update -y
        pkg install -y proot-distro
    fi

    log_info "Provisioning Ubuntu PRoot container (this may take several minutes)..."
    proot-distro install ubuntu
    PROOT_DISTRO_NAME="ubuntu"
    PROOT_UBUNTU_INSTALLED=1
    log_success "Ubuntu PRoot container installed."
}

# (run_in_proot is defined above detect_environment)

ensure_termux_node_for_pi() {
    if command -v node &>/dev/null; then
        local current_ver
        current_ver=$(node -v 2>/dev/null | tr -d '\r' | head -n 1 || echo "")
        if [ -n "$current_ver" ] && version_gte "$current_ver" "$PI_MIN_NODE_VERSION"; then
            log_success "Termux Node.js ${current_ver} meets Pi requirement (>= v${PI_MIN_NODE_VERSION})."
            return 0
        fi
        log_warn "Detected Termux Node.js ${current_ver:-unknown}, but Pi requires >= v${PI_MIN_NODE_VERSION}."
        if prompt_yes_no "Install/upgrade Termux 'nodejs' package to get a newer Node.js (may replace 'nodejs-lts')?" "y"; then
            pkg update -y
            pkg install -y nodejs
        else
            log_warn "Skipping Pi installation in Termux because Node.js is below v${PI_MIN_NODE_VERSION}."
            return 1
        fi
    else
        log_info "Node.js is not installed in Termux. Installing 'nodejs' (Pi requires >= v${PI_MIN_NODE_VERSION})..."
        pkg update -y
        pkg install -y nodejs
    fi

    local new_ver
    new_ver=$(node -v 2>/dev/null | tr -d '\r' | head -n 1 || echo "")
    if [ -n "$new_ver" ] && version_gte "$new_ver" "$PI_MIN_NODE_VERSION"; then
        log_success "Termux Node.js ${new_ver} is ready for Pi."
        return 0
    fi

    log_warn "Termux Node.js version (${new_ver:-unknown}) is still below v${PI_MIN_NODE_VERSION}. Proceeding with caution — Pi may require updating Termux repos or using PRoot Ubuntu."
    return 0
}

write_pi_agents_md_termux() {
    local action="${1:-install}"
    local agent_dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
    local agents_file="$agent_dir/AGENTS.md"
    mkdir -p "$agent_dir"

    if [ -f "$agents_file" ]; then
        if [ "$action" = "skip" ]; then
            log_info "Keeping existing Pi AGENTS.md untouched at: $agents_file"
            return 0
        fi
        log_info "Existing Pi AGENTS.md detected at: $agents_file"
        if ! prompt_yes_no "Overwrite existing $agents_file with the Termux environment template?" "n"; then
            log_info "Keeping existing $agents_file untouched."
            return 0
        fi
    else
        if ! prompt_yes_no "Create a Termux-aware AGENTS.md at $agents_file?" "y"; then
            log_info "Skipped creating $agents_file."
            return 0
        fi
    fi

    cat << 'AGENTS_EOF' > "$agents_file"
# Agent Environment: Termux on Android

## Environment Paths
- **OS**: Android (Termux terminal emulator, Bionic libc)
- **Home**: `/data/data/com.termux/files/home`
- **Prefix**: `/data/data/com.termux/files/usr`
- **Shared Storage**: `/storage/emulated/0` (also `/sdcard/Projects`, `~/storage/shared`)

## Android / Termux Guidelines
- Prefer Termux packages (`pkg install <pkg>`) over glibc binaries or `apt`.
- Avoid native Node.js compilation (`node-gyp`) unless required; prefer `--ignore-scripts` when installing npm CLIs.
- Note: Android shared storage (`/sdcard/...`) has restricted ownership/permissions; Git `safe.directory` may be needed.
- Image clipboard paste (`Ctrl+V`) is not natively supported inside the Termux terminal.

## Useful Termux Commands
- Open URLs: `termux-open-url "https://example.com"`
- Open files: `termux-open <path>`
- Clipboard: `termux-clipboard-set "text"` / `termux-clipboard-get` (requires Termux:API app)
- Device info: `termux-battery-status`
AGENTS_EOF
    log_success "Wrote Termux-aware Pi context to: $agents_file"
}

setup_agy_proot() {
    log_step "Harness 1/3: Antigravity CLI (agy) [PRoot Ubuntu]"
    ensure_proot_ubuntu

    local action="install"
    if [ "$AGY_PROOT_INSTALLED" -eq 1 ]; then
        action=$(prompt_existing_action "Antigravity CLI (PRoot Ubuntu)" "$AGY_PROOT_VER at $AGY_PROOT_PATH")
    fi

    if [ "$action" = "skip" ]; then
        log_success "Skipped Antigravity CLI (PRoot Ubuntu). Existing setup left untouched."
        return 0
    fi

    log_info "Running official Antigravity CLI installer (${action}) inside Ubuntu PRoot..."
    run_in_proot << 'PROOT_AGY_EOF'
set -e
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

if ! command -v curl &>/dev/null; then
    echo "[PRoot] Installing curl & ca-certificates..."
    apt-get update
    apt-get install -y curl ca-certificates
fi

curl -fsSL https://antigravity.google/cli/install.sh | bash

if [ -x "$HOME/.local/bin/agy" ] && ! grep -q '\.local/bin' "$HOME/.bashrc" 2>/dev/null; then
    echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
fi

if command -v agy &>/dev/null; then
    echo "[PRoot] Antigravity CLI version: $(agy --version 2>/dev/null | tr -d '\r' | head -n 1 || echo 'installed')"
else
    echo "[PRoot] Installed agy; restart shell or check ~/.local/bin."
fi
PROOT_AGY_EOF

    AGY_PROOT_INSTALLED=1
    log_success "Antigravity CLI (${action}) completed inside Ubuntu PRoot."
}

setup_agy_termux() {
    log_step "Harness 1/3: Antigravity CLI (agy) [Native Termux]"

    local action="install"
    if [ "$AGY_TERMUX_INSTALLED" -eq 1 ]; then
        action=$(prompt_existing_action "Antigravity CLI (Native Termux)" "$AGY_TERMUX_VER at $AGY_TERMUX_PATH")
    fi

    if [ "$action" = "skip" ]; then
        log_success "Skipped Antigravity CLI (Native Termux). Existing setup left untouched."
        return 0
    fi

    log_info "Running official Antigravity CLI installer in Termux (${action})..."
    curl -fsSL https://antigravity.google/cli/install.sh | bash

    # Ensure ~/.local/bin is in PATH if agy was installed there
    if [ -f "$HOME/.local/bin/agy" ] && [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
        export PATH="$HOME/.local/bin:$PATH"
        if ! grep -q 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc" 2>/dev/null; then
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
        fi
    fi

    if command -v agy &>/dev/null; then
        AGY_TERMUX_INSTALLED=1
        AGY_TERMUX_PATH=$(command -v agy)
        AGY_TERMUX_VER=$(agy --version 2>/dev/null | tr -d '\r' | head -n 1 || echo "detected")
        log_success "Antigravity CLI (Termux) ready (${AGY_TERMUX_VER})."
    else
        log_warn "Installed agy in Termux, but note that agy releases typically target glibc Linux (PRoot Ubuntu)."
    fi
}

setup_claude() {
    log_step "Harness 2/3: Claude CLI (claude) [PRoot Ubuntu]"
    ensure_proot_ubuntu

    local action="install"
    if [ "$CLAUDE_PROOT_INSTALLED" -eq 1 ]; then
        action=$(prompt_existing_action "Claude CLI (PRoot Ubuntu)" "$CLAUDE_PROOT_VER at $CLAUDE_PROOT_PATH")
    fi

    if [ "$action" = "skip" ]; then
        log_success "Skipped Claude CLI (claude). Existing setup left untouched."
        return 0
    fi

    log_info "Running Claude CLI (${action}) inside Ubuntu PRoot..."
    run_in_proot "$action" "$CLAUDE_NPM_PACKAGE" "$CLAUDE_PROOT_PATH" << 'PROOT_CLAUDE_EOF'
set -e
[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc" >/dev/null 2>&1 || true
CLEAN_PATH=""
IFS=: read -ra _pdirs <<< "$PATH"
for _d in "${_pdirs[@]}"; do
    case "$_d" in
        /data/data/com.termux/*) ;;
        "") ;;
        *) CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$_d" ;;
    esac
done
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin${CLEAN_PATH:+:$CLEAN_PATH}"

ACTION="$1"
PKG="$2"
DETECTED_PATH="$3"

ensure_claude_deps() {
    local missing_apt=()
    local cmd_pkg cmd pkg
    for cmd_pkg in "node:nodejs" "npm:npm" "git:git" "curl:curl"; do
        cmd="${cmd_pkg%%:*}"
        pkg="${cmd_pkg##*:}"
        if ! command -v "$cmd" &>/dev/null; then
            missing_apt+=("$pkg")
        fi
    done
    if [ ${#missing_apt[@]} -gt 0 ]; then
        echo "[PRoot] Installing missing container packages: ${missing_apt[*]}..."
        apt-get update
        apt-get install -y "${missing_apt[@]}"
    fi
}

is_native_claude=0
if [ -n "$DETECTED_PATH" ] && [ -e "$DETECTED_PATH" ]; then
    real_claude=$(readlink -f "$DETECTED_PATH" 2>/dev/null || echo "$DETECTED_PATH")
    if [[ "$real_claude" == *"/.local/share/claude/"* ]] || [[ "$DETECTED_PATH" == *"/.local/bin/claude" ]]; then
        if ! npm list -g --depth=0 "$PKG" >/dev/null 2>&1; then
            is_native_claude=1
        fi
    fi
fi

proot_safe_npm_install() {
    local tmp_cache rc=0
    tmp_cache=$(mktemp -d)
    UV_THREADPOOL_SIZE=1 npm install -g --no-audit --no-fund --maxsockets=1 --cache "$tmp_cache" "$@" || rc=$?
    rm -rf "$tmp_cache"
    return "$rc"
}

case "$ACTION" in
    install)
        ensure_claude_deps
        echo "[PRoot] Installing ${PKG} globally (PRoot-safe single-thread npm cache)..."
        proot_safe_npm_install "${PKG}"
        ;;
    update)
        if [ "$is_native_claude" -eq 1 ]; then
            echo "[PRoot] Updating native Claude CLI via 'claude update'..."
            "$DETECTED_PATH" update
        else
            ensure_claude_deps
            echo "[PRoot] Updating ${PKG} to latest..."
            proot_safe_npm_install "${PKG}@latest"
        fi
        ;;
    overwrite)
        if [ "$is_native_claude" -eq 1 ]; then
            echo "[PRoot] Reinstalling native Claude CLI via official installer..."
            curl -fsSL https://claude.ai/install.sh | bash
        else
            ensure_claude_deps
            echo "[PRoot] Reinstalling ${PKG} (force overwrite)..."
            proot_safe_npm_install --force "${PKG}@latest"
        fi
        ;;
esac

echo "[PRoot] Claude CLI version: $(claude --version 2>/dev/null | tr -d '\r' | head -n 1 || echo 'installed')"
PROOT_CLAUDE_EOF

    CLAUDE_PROOT_INSTALLED=1
    log_success "Claude CLI (${action}) completed inside Ubuntu PRoot."
}

setup_pi_termux() {
    log_step "Harness 3/3: Pi Coding Agent (pi) [Native Termux]"

    if ! ensure_termux_node_for_pi; then
        return 0
    fi

    # Install optional recommended search helpers (fd & ripgrep)
    local missing_helpers=()
    if ! command -v fd &>/dev/null; then
        missing_helpers+=(fd)
    fi
    if ! command -v rg &>/dev/null; then
        missing_helpers+=(ripgrep)
    fi
    if [ ${#missing_helpers[@]} -gt 0 ]; then
        log_info "Installing recommended Pi search helpers in Termux: ${missing_helpers[*]}..."
        pkg install -y "${missing_helpers[@]}"
        log_success "Installed search helpers: ${missing_helpers[*]}."
    else
        log_success "Recommended Pi search helpers (fd, rg) are already installed."
    fi

    local action="install"
    if [ "$PI_TERMUX_INSTALLED" -eq 1 ]; then
        action=$(prompt_existing_action "Pi Coding Agent (Native Termux)" "$PI_TERMUX_VER at $PI_TERMUX_PATH")
    fi

    case "$action" in
        skip)
            log_success "Skipped Pi binary install in Termux. Existing installation left untouched."
            ;;
        install)
            log_info "Installing ${PI_NPM_PACKAGE} globally in Termux (--ignore-scripts for Android compatibility)..."
            npm install -g --ignore-scripts "${PI_NPM_PACKAGE}"
            ;;
        update)
            log_info "Updating Pi in Termux..."
            if npm list -g --depth=0 "${PI_NPM_PACKAGE}" >/dev/null 2>&1; then
                npm install -g --ignore-scripts "${PI_NPM_PACKAGE}@latest"
            elif command -v pi &>/dev/null; then
                log_info "Pi does not appear to be npm-managed; running 'pi update'..."
                pi update
            fi
            ;;
        overwrite)
            log_info "Reinstalling ${PI_NPM_PACKAGE} in Termux (--ignore-scripts --force)..."
            npm install -g --ignore-scripts --force "${PI_NPM_PACKAGE}@latest"
            ;;
    esac

    if command -v pi &>/dev/null; then
        PI_TERMUX_INSTALLED=1
        PI_TERMUX_PATH=$(command -v pi)
        PI_TERMUX_VER=$(pi --version 2>/dev/null | tr -d '\r' | head -n 1 || echo "detected")
        log_success "Pi Coding Agent (Termux) ready (${PI_TERMUX_VER})."
    else
        log_warn "Pi command was not immediately found in PATH. Check 'npm prefix -g' and restart your shell."
    fi

    # Ensure config dir and offer Termux-aware AGENTS.md (never silently overwrites)
    write_pi_agents_md_termux "$action"
}

setup_pi_proot() {
    log_step "Harness 3/3: Pi Coding Agent (pi) [PRoot Ubuntu]"
    ensure_proot_ubuntu

    local action="install"
    if [ "$PI_PROOT_INSTALLED" -eq 1 ]; then
        action=$(prompt_existing_action "Pi Coding Agent (PRoot Ubuntu)" "$PI_PROOT_VER at $PI_PROOT_PATH")
    fi

    if [ "$action" != "skip" ]; then
        local proot_node_ready=0
        if [ -n "$PROOT_NODE_VER" ] && [ "$PROOT_NODE_OK" -eq 1 ]; then
            proot_node_ready=1
            log_success "PRoot Ubuntu Node.js ${PROOT_NODE_VER} meets Pi requirement (>= v${PI_MIN_NODE_VERSION})."
        else
            log_warn "PRoot Ubuntu Node.js is ${PROOT_NODE_VER:-not installed}; Pi requires >= v${PI_MIN_NODE_VERSION}."
            if prompt_yes_no "Install/upgrade Node.js 22.x LTS inside PRoot Ubuntu via NodeSource?" "y"; then
                run_in_proot << 'PROOT_NODE_EOF'
set -e
export PATH="/usr/local/bin:/usr/bin:/bin:$HOME/.local/bin:$PATH"
apt-get update
apt-get install -y ca-certificates curl gnupg
curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
apt-get install -y nodejs
echo "[PRoot] Node.js version: $(node -v)"
PROOT_NODE_EOF
                proot_node_ready=1
            else
                log_warn "Skipping Pi installation in PRoot Ubuntu because Node.js is below v${PI_MIN_NODE_VERSION}."
                return 0
            fi
        fi

        if [ "$proot_node_ready" -eq 1 ]; then
            log_info "Running Pi (${action}) and helper setup inside Ubuntu PRoot..."
            run_in_proot "$action" "$PI_NPM_PACKAGE" << 'PROOT_PI_EOF'
set -e
[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc" >/dev/null 2>&1 || true
CLEAN_PATH=""
IFS=: read -ra _pdirs <<< "$PATH"
for _d in "${_pdirs[@]}"; do
    case "$_d" in
        /data/data/com.termux/*) ;;
        "") ;;
        *) CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$_d" ;;
    esac
done
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin${CLEAN_PATH:+:$CLEAN_PATH}"

ACTION="$1"
PKG="$2"

missing_apt=()
for cmd_pkg in "git:git" "curl:curl" "rg:ripgrep"; do
    cmd="${cmd_pkg%%:*}"
    pkg="${cmd_pkg##*:}"
    if ! command -v "$cmd" &>/dev/null; then
        missing_apt+=("$pkg")
    fi
done
if ! command -v fd &>/dev/null && ! command -v fdfind &>/dev/null; then
    missing_apt+=(fd-find)
fi

if [ ${#missing_apt[@]} -gt 0 ]; then
    echo "[PRoot] Installing missing packages/helpers: ${missing_apt[*]}..."
    apt-get update
    apt-get install -y "${missing_apt[@]}"
fi

# On Debian/Ubuntu, fd-find installs `fdfind`; expose `fd` safely if absent
if ! command -v fd &>/dev/null && command -v fdfind &>/dev/null; then
    mkdir -p /usr/local/bin
    ln -s "$(command -v fdfind)" /usr/local/bin/fd
    echo "[PRoot] Linked /usr/local/bin/fd -> $(command -v fdfind)"
fi

proot_safe_npm_install() {
    # Run npm with UV_THREADPOOL_SIZE=1, --maxsockets=1, and an isolated temp
    # cache to avoid cacache unlink/chmod ENOENT races under PRoot --link2symlink.
    local tmp_cache rc=0
    tmp_cache=$(mktemp -d)
    UV_THREADPOOL_SIZE=1 npm install -g --no-audit --no-fund --maxsockets=1 --cache "$tmp_cache" "$@" || rc=$?
    rm -rf "$tmp_cache"
    return "$rc"
}

case "$ACTION" in
    install)
        echo "[PRoot] Installing ${PKG} globally (--ignore-scripts, PRoot-safe single-thread npm cache)..."
        proot_safe_npm_install --ignore-scripts "${PKG}"
        ;;
    update)
        if npm list -g --depth=0 "${PKG}" >/dev/null 2>&1; then
            echo "[PRoot] Updating ${PKG} to latest (--ignore-scripts)..."
            proot_safe_npm_install --ignore-scripts "${PKG}@latest"
        elif command -v pi &>/dev/null; then
            echo "[PRoot] Running 'pi update'..."
            UV_THREADPOOL_SIZE=1 pi update
        fi
        ;;
    overwrite)
        echo "[PRoot] Reinstalling ${PKG} (--ignore-scripts --force)..."
        proot_safe_npm_install --ignore-scripts --force "${PKG}@latest"
        ;;
esac

echo "[PRoot] Pi version: $(pi --version 2>/dev/null | tr -d '\r' | head -n 1 || echo 'installed')"
PROOT_PI_EOF
            PI_PROOT_INSTALLED=1
            log_success "Pi Coding Agent (${action}) completed inside Ubuntu PRoot."
        fi
    else
        log_success "Skipped Pi binary install in PRoot Ubuntu. Existing installation left untouched."
    fi

    # Offer PRoot-on-Android AGENTS.md scaffold without overwriting existing config
    local proot_has_agents="no"
    proot_has_agents=$(run_in_proot << 'PROOT_CHECK_AGENTS' 2>/dev/null || echo "no"
f="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/AGENTS.md"
[ -f "$f" ] && echo "yes" || echo "no"
PROOT_CHECK_AGENTS
    )

    local write_agents=0
    if [ "$proot_has_agents" = "yes" ]; then
        if [ "$action" = "skip" ]; then
            log_info "Keeping existing Pi AGENTS.md untouched inside PRoot Ubuntu."
        else
            log_info "Existing Pi AGENTS.md detected inside PRoot Ubuntu."
            if prompt_yes_no "Overwrite existing AGENTS.md inside PRoot Ubuntu?" "n"; then
                write_agents=1
            fi
        fi
    else
        if prompt_yes_no "Create an Android/PRoot-aware AGENTS.md inside PRoot Ubuntu?" "y"; then
            write_agents=1
        fi
    fi

    if [ "$write_agents" -eq 1 ]; then
        run_in_proot << 'PROOT_AGENTS_EOF'
set -e
AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
mkdir -p "$AGENT_DIR"
cat << 'AGENTS_EOF' > "$AGENT_DIR/AGENTS.md"
# Agent Environment: PRoot Ubuntu on Android (Termux)

## Environment Notes
- **Runtime**: Ubuntu running inside PRoot on Android/Termux.
- **Projects Path**: `/sdcard/Projects` (shared Android storage).
- **Permissions**: Android shared storage may show differing UIDs/permissions; `git config --global --add safe.directory "*"` may be required.
- **Package Installs**: Prefer `--ignore-scripts` for npm global CLIs to avoid native compilation overhead/failures under PRoot.
- **Clipboard / Host Integration**: Host Termux tools (`termux-clipboard-*`, `termux-open*`) live outside the container unless explicitly exposed.
AGENTS_EOF
echo "[PRoot] Wrote $AGENT_DIR/AGENTS.md"
PROOT_AGENTS_EOF
        log_success "Wrote PRoot-aware Pi AGENTS.md."
    fi
}

setup_acodex_and_launcher() {
    if [ "$INSIDE_PROOT" -eq 1 ]; then
        log_info "Skipping AcodeX server and ~/dev-start.sh setup while inside PRoot Ubuntu."
        return 0
    fi

    log_step "AcodeX Terminal Server & Dev Launcher"

    # 1. AcodeX Terminal Server
    if [ "$ACODEX_INSTALLED" -eq 1 ]; then
        log_success "AcodeX Terminal Server is already installed."
        if prompt_yes_no "Reinstall AcodeX Terminal Server?" "n"; then
            log_info "Reinstalling AcodeX Terminal Server..."
            curl -sL https://raw.githubusercontent.com/bajrangCoder/acode-plugin-acodex/main/installServer.sh | bash
            log_success "AcodeX Server reinstallation complete."
        fi
    else
        if prompt_yes_no "Install AcodeX Terminal Server (for Acode editor integration)?" "y"; then
            log_info "Downloading and running AcodeX Terminal Server installer..."
            curl -sL https://raw.githubusercontent.com/bajrangCoder/acode-plugin-acodex/main/installServer.sh | bash
            log_success "AcodeX Server installation complete."
        else
            log_info "Skipped AcodeX Terminal Server installation."
        fi
    fi

    # 2. Launcher Script (~/dev-start.sh) — synced with scripts/dev-start.sh
    local tmp_launcher
    tmp_launcher=$(mktemp)
    cat << 'LAUNCHER' > "$tmp_launcher"
#!/data/data/com.termux/files/usr/bin/bash

ACODEX_PORT=8767
TARGET_DIR="${1:-/sdcard/Projects}"

# 1. Ensure Termux CPU wake-lock at the workspace level and start axs if needed
termux-wake-lock 2>/dev/null || true
if ! pidof axs >/dev/null 2>&1; then
    printf "[+] Starting axs backend on port %s in background...\n" "$ACODEX_PORT"
    nohup axs -p "$ACODEX_PORT" > ~/.acodex.log 2>&1 &
    sleep 0.5
else
    printf "[!] axs backend is already active on port %s\n" "$ACODEX_PORT"
fi

# 2. Launch PRoot Ubuntu directly into /sdcard/Projects
printf "[+] Launching PRoot Ubuntu environment at: %s\n" "$TARGET_DIR"
proot-distro login ubuntu -- bash -c "mkdir -p '$TARGET_DIR' && cd '$TARGET_DIR' && exec bash -l"
LAUNCHER
    chmod +x "$tmp_launcher"

    if [ -f "$HOME/dev-start.sh" ]; then
        if cmp -s "$tmp_launcher" "$HOME/dev-start.sh"; then
            log_success "Launcher script ~/dev-start.sh is already up to date."
            rm -f "$tmp_launcher"
        else
            log_warn "An existing ~/dev-start.sh differs from the repository template."
            if prompt_yes_no "Overwrite ~/dev-start.sh with the latest version?" "n"; then
                mv "$tmp_launcher" "$HOME/dev-start.sh"
                chmod +x "$HOME/dev-start.sh"
                log_success "Updated ~/dev-start.sh."
            else
                rm -f "$tmp_launcher"
                log_info "Kept existing ~/dev-start.sh untouched."
            fi
        fi
    else
        mv "$tmp_launcher" "$HOME/dev-start.sh"
        chmod +x "$HOME/dev-start.sh"
        log_success "Created launcher script at ~/dev-start.sh."
    fi

    if [ -f "$HOME/setup-dev.sh" ]; then
        chmod +x "$HOME/setup-dev.sh"
    fi

    # 3. Idempotent .bashrc Alias Configuration
    local alias_line='alias dev="~/dev-start.sh"'
    if grep -Fxq "$alias_line" "$HOME/.bashrc" 2>/dev/null; then
        log_success "Alias 'dev' is already configured in ~/.bashrc."
    else
        log_info "Adding 'dev' alias to ~/.bashrc..."
        echo "$alias_line" >> "$HOME/.bashrc"
        log_success "Alias added."
    fi
}

audit_api_keys() {
    log_step "API Key & Authentication Audit"

    # Native Termux keys (when running on Termux host)
    if [ "$INSIDE_PROOT" -eq 0 ]; then
        if [ -n "${GEMINI_API_KEY:-}" ] || grep -q "GEMINI_API_KEY" "$HOME/.bashrc" 2>/dev/null; then
            log_success "[Termux] GEMINI_API_KEY reference detected."
        elif [ "$AGY_TERMUX_INSTALLED" -eq 1 ] || [ "$PI_TERMUX_INSTALLED" -eq 1 ]; then
            log_warn "[Termux] GEMINI_API_KEY is not configured. Run 'agy' for browser auth or export GEMINI_API_KEY in ~/.bashrc."
        fi

        if [ "$PI_TERMUX_INSTALLED" -eq 1 ]; then
            local pi_termux_dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
            if [ -f "$pi_termux_dir/auth.json" ]; then
                log_success "[Termux] Pi auth.json detected at: $pi_termux_dir/auth.json"
            else
                log_info "[Termux] No Pi auth.json found yet. Run 'pi' and use '/login' (or 'pi auth login <provider>')."
            fi
            if [ -n "${ANTHROPIC_API_KEY:-}" ] || grep -q "ANTHROPIC_API_KEY" "$HOME/.bashrc" 2>/dev/null; then
                log_success "[Termux] ANTHROPIC_API_KEY reference detected (Pi Anthropic)."
            fi
            if [ -n "${OPENAI_API_KEY:-}" ] || grep -q "OPENAI_API_KEY" "$HOME/.bashrc" 2>/dev/null; then
                log_success "[Termux] OPENAI_API_KEY reference detected (Pi OpenAI)."
            fi
        fi
    fi

    # PRoot Ubuntu keys (only audit if provisioned)
    if [ "$PROOT_UBUNTU_INSTALLED" -eq 1 ]; then
        local proot_audit=""
        proot_audit=$(run_in_proot << 'PROOT_AUDIT_EOF' 2>/dev/null || true
has_key() {
    local k="$1"
    if [ -n "${!k:-}" ] || grep -q "$k" "$HOME/.bashrc" 2>/dev/null; then
        echo "yes"
    else
        echo "no"
    fi
}
echo "ANTHROPIC=$(has_key ANTHROPIC_API_KEY)"
echo "GEMINI=$(has_key GEMINI_API_KEY)"
echo "OPENAI=$(has_key OPENAI_API_KEY)"
PI_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
if [ -f "$PI_DIR/auth.json" ]; then
    echo "PI_AUTH=yes"
else
    echo "PI_AUTH=no"
fi
PROOT_AUDIT_EOF
        )
        local p_anth="no" p_gem="no" p_oai="no" p_auth="no"
        while IFS='=' read -r k v; do
            case "$k" in
                ANTHROPIC) p_anth="$v" ;;
                GEMINI)    p_gem="$v" ;;
                OPENAI)    p_oai="$v" ;;
                PI_AUTH)   p_auth="$v" ;;
            esac
        done <<< "$proot_audit"

        if [ "$p_anth" = "yes" ]; then
            log_success "[PRoot] ANTHROPIC_API_KEY reference detected."
        else
            log_warn "[PRoot] ANTHROPIC_API_KEY is not configured inside Ubuntu PRoot."
            log_info "Add it via: proot-distro login ${PROOT_DISTRO_NAME} -- bash -c \"echo 'export ANTHROPIC_API_KEY=\\\"your_key\\\"' >> ~/.bashrc\""
        fi

        if [ "$AGY_PROOT_INSTALLED" -eq 1 ]; then
            if [ "$p_gem" = "yes" ]; then
                log_success "[PRoot] GEMINI_API_KEY reference detected (agy / Pi Gemini)."
            else
                log_info "[PRoot] No GEMINI_API_KEY in ~/.bashrc (run 'agy' inside PRoot for interactive auth if needed)."
            fi
        fi

        if [ "$PI_PROOT_INSTALLED" -eq 1 ]; then
            if [ "$p_auth" = "yes" ]; then
                log_success "[PRoot] Pi auth.json detected inside Ubuntu PRoot."
            else
                log_info "[PRoot] No Pi auth.json found yet inside PRoot. Run 'pi' inside PRoot and use '/login'."
            fi
            if [ "$p_gem" = "yes" ] && [ "$AGY_PROOT_INSTALLED" -eq 0 ]; then
                log_success "[PRoot] GEMINI_API_KEY reference detected (Pi Gemini)."
            fi
            if [ "$p_oai" = "yes" ]; then
                log_success "[PRoot] OPENAI_API_KEY reference detected (Pi OpenAI)."
            fi
        fi
    fi
}

# ==============================================================================
# Main Flow
# ==============================================================================

log_step "Interactive Multi-Harness Setup (agy / claude / pi)"

detect_environment
if [ "$INSIDE_PROOT" -eq 1 ]; then
    log_warn "You appear to be running inside PRoot Ubuntu. Running from Native Termux is recommended so both Termux and PRoot Ubuntu can be managed cleanly."
fi
print_status_table
select_harnesses

setup_termux_base

if [ "$SEL_AGY" -eq 1 ]; then
    case "$AGY_TARGET" in
        proot)
            setup_agy_proot
            ;;
        termux)
            setup_agy_termux
            ;;
        both)
            setup_agy_proot
            setup_agy_termux
            ;;
    esac
fi

if [ "$SEL_CLAUDE" -eq 1 ]; then
    setup_claude
fi

if [ "$SEL_PI" -eq 1 ]; then
    case "$PI_TARGET" in
        termux)
            setup_pi_termux
            ;;
        proot)
            setup_pi_proot
            ;;
        both)
            setup_pi_termux
            setup_pi_proot
            ;;
    esac
fi

setup_acodex_and_launcher

# Refresh status for accurate summary & key audit
detect_environment
audit_api_keys
print_status_table

log_step "Setup Verification Complete!"
log_info "Run 'source ~/.bashrc' to reload PATH and aliases."
if [ "$INSIDE_PROOT" -eq 0 ]; then
    log_info "Use 'dev' or 'dev <folder-name>' to launch PRoot Ubuntu + AcodeX."
fi
if [ "$AGY_PROOT_INSTALLED" -eq 1 ]; then
    log_info "Run 'agy' inside PRoot Ubuntu ('dev') to use Antigravity CLI."
fi
if [ "$AGY_TERMUX_INSTALLED" -eq 1 ]; then
    log_info "Run 'agy' in Termux to use Antigravity CLI."
fi
if [ "$PI_TERMUX_INSTALLED" -eq 1 ]; then
    log_info "Run 'pi' in Termux to use Pi Coding Agent (and '/login' to authenticate)."
fi
if [ "$CLAUDE_PROOT_INSTALLED" -eq 1 ]; then
    log_info "Run 'claude' inside PRoot Ubuntu ('dev') to use Claude CLI."
fi
if [ "$PI_PROOT_INSTALLED" -eq 1 ]; then
    log_info "Run 'pi' inside PRoot Ubuntu ('dev') to use Pi Coding Agent."
fi
EOF

chmod +x "$TMP_SETUP"

if [ -f "$HOME/setup-dev.sh" ]; then
    if cmp -s "$TMP_SETUP" "$HOME/setup-dev.sh"; then
        echo "[INFO] ~/setup-dev.sh is already up to date."
        rm -f "$TMP_SETUP"
        exec "$HOME/setup-dev.sh" "$@"
    elif [ -t 0 ]; then
        read -r -p "Existing ~/setup-dev.sh differs from this version. Overwrite it? [y/N]: " _OVERWRITE_SETUP || true
        if [[ "$_OVERWRITE_SETUP" =~ ^[Yy]$ ]]; then
            mv "$TMP_SETUP" "$HOME/setup-dev.sh"
            chmod +x "$HOME/setup-dev.sh"
            exec "$HOME/setup-dev.sh" "$@"
        else
            echo "[INFO] Keeping existing ~/setup-dev.sh untouched. Running updated version from temp file..."
            trap 'rm -f "$TMP_SETUP"' EXIT
            "$TMP_SETUP" "$@"
            EXIT_CODE=$?
            rm -f "$TMP_SETUP"
            exit "$EXIT_CODE"
        fi
    else
        echo "[INFO] Non-interactive shell: keeping existing ~/setup-dev.sh untouched and running updated version..."
        "$TMP_SETUP" "$@"
        EXIT_CODE=$?
        rm -f "$TMP_SETUP"
        exit "$EXIT_CODE"
    fi
else
    mv "$TMP_SETUP" "$HOME/setup-dev.sh"
    chmod +x "$HOME/setup-dev.sh"
    exec "$HOME/setup-dev.sh" "$@"
fi

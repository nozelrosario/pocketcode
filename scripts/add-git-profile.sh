#!/usr/bin/env bash

# Determine destination path (PRoot Ubuntu vs Native Termux)
if [ -n "$PREFIX" ] && [ -d "$PREFIX/bin" ]; then
    TARGET_BIN="$PREFIX/bin/add-git-profile"
elif [ -w "/usr/local/bin" ] || [ "$EUID" -eq 0 ]; then
    TARGET_BIN="/usr/local/bin/add-git-profile"
else
    mkdir -p "$HOME/.local/bin"
    TARGET_BIN="$HOME/.local/bin/add-git-profile"
fi

cat << 'EOF' > "$TARGET_BIN"
#!/bin/bash
set -e

BOLD='\033[1m'
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

print_banner() {
    echo -e "${CYAN}${BOLD}"
    echo "============================================================"
    echo "    Git & GitHub CLI Multi-Profile Setup Wizard             "
    echo "============================================================"
    echo -e "${NC}"
}

print_step() {
    echo -e "\n${BLUE}${BOLD}[Step $1] $2${NC}"
    echo -e "${BLUE}------------------------------------------------------------${NC}"
}

log_success() { echo -e "${GREEN}[✔] SUCCESS:${NC} $1"; }
log_info()    { echo -e "${CYAN}[i] INFO:${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[!] WARNING:${NC} $1"; }
log_error()   { echo -e "${RED}[✖] ERROR:${NC} $1"; }

# --- 1. Base Storage Directory Resolution ---
if [ -d "/projects" ]; then
    BASE_DIR="/projects"
elif [ -d "/sdcard/Projects" ]; then
    BASE_DIR="/sdcard/Projects"
elif [ -d "/storage/self/primary/Projects" ]; then
    BASE_DIR="/storage/self/primary/Projects"
elif [ -d "$HOME/storage/shared/Projects" ]; then
    BASE_DIR="$HOME/storage/shared/Projects"
else
    BASE_DIR="/sdcard/Projects"
fi

mkdir -p "$BASE_DIR"

print_banner

# --- Step 1: Profile & Directory Setup ---
print_step "1/7" "Profile & Directory Configuration"

PROFILE_NAME="$1"
while [ -z "$PROFILE_NAME" ]; do
    echo -e "${BOLD}Enter profile/folder name (e.g., 'personal', 'work'):${NC}"
    read -r -p "> " PROFILE_NAME
    PROFILE_NAME=$(echo "$PROFILE_NAME" | tr '[:upper:]' '[:lower:]' | tr ' ' '-')
done

TARGET_DIR="$BASE_DIR/$PROFILE_NAME"
GITCONFIG_PROFILE="$HOME/.gitconfig-$PROFILE_NAME"
SSH_KEY_PATH="$HOME/.ssh/id_ed25519_$PROFILE_NAME"
GH_CONFIG_DIR_PROFILE="$HOME/.config/gh-$PROFILE_NAME"

log_info "Profile Name       : ${BOLD}$PROFILE_NAME${NC}"
log_info "Workspace Path     : ${BOLD}$TARGET_DIR${NC}"
log_info "Profile Config     : ${BOLD}$GITCONFIG_PROFILE${NC}"
log_info "SSH Key Path       : ${BOLD}$SSH_KEY_PATH${NC}"
log_info "GitHub CLI Config  : ${BOLD}$GH_CONFIG_DIR_PROFILE${NC}"

if [ -d "$TARGET_DIR" ]; then
    log_info "Directory '$TARGET_DIR' already exists."
else
    mkdir -p "$TARGET_DIR"
    log_success "Created folder at $TARGET_DIR"
fi

# --- Step 2: Author Details ---
print_step "2/7" "Author Identity Configuration"

DEFAULT_NAME=$(git config --global user.name 2>/dev/null || echo "")
echo -e "${BOLD}Enter Git Author Name for '$PROFILE_NAME':${NC}"
[ -n "$DEFAULT_NAME" ] && echo -e "${CYAN}(Press Enter to default to: '$DEFAULT_NAME')${NC}"
read -r -p "> " GIT_NAME
GIT_NAME="${GIT_NAME:-$DEFAULT_NAME}"

while [ -z "$GIT_NAME" ]; do
    echo -e "${RED}Name cannot be empty. Enter Author Name:${NC}"
    read -r -p "> " GIT_NAME
done

echo -e "\n${BOLD}Enter Git Author Email for '$PROFILE_NAME':${NC}"
read -r -p "> " GIT_EMAIL

while [ -z "$GIT_EMAIL" ] || [[ ! "$GIT_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; do
    echo -e "${RED}Please enter a valid email address (e.g., user@example.com):${NC}"
    read -r -p "> " GIT_EMAIL
done

log_success "Author identity set to: $GIT_NAME <$GIT_EMAIL>"

# --- Step 3: SSH Key Management ---
print_step "3/7" "SSH Key Management"

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"

if [ -f "$SSH_KEY_PATH" ]; then
    log_warn "An SSH key already exists at: $SSH_KEY_PATH"
    read -r -p "Do you want to overwrite it? (y/N): " OVERWRITE_KEY
    if [[ "$OVERWRITE_KEY" =~ ^[Yy]$ ]]; then
        rm -f "$SSH_KEY_PATH" "$SSH_KEY_PATH.pub"
        ssh-keygen -t ed25519 -C "$GIT_EMAIL" -f "$SSH_KEY_PATH" -N ""
        chmod 600 "$SSH_KEY_PATH"
        log_success "Generated new SSH key."
    else
        log_info "Using existing SSH key."
    fi
else
    log_info "Generating Ed25519 SSH keypair..."
    ssh-keygen -t ed25519 -C "$GIT_EMAIL" -f "$SSH_KEY_PATH" -N ""
    chmod 600 "$SSH_KEY_PATH"
    log_success "SSH key generated."
fi

# --- Step 4: GitHub Key Registration ---
print_step "4/7" "GitHub Key Registration"

PUBLIC_KEY_CONTENT=$(cat "$SSH_KEY_PATH.pub")

echo -e "\n${YELLOW}${BOLD}>>> COPY YOUR PUBLIC SSH KEY BELOW <<<${NC}"
echo -e "${CYAN}------------------------------------------------------------${NC}"
echo -e "$PUBLIC_KEY_CONTENT"
echo -e "${CYAN}------------------------------------------------------------${NC}"

echo -e "\n${BOLD}Instructions to add to GitHub:${NC}"
echo " 1. Sign into GitHub for: ${BOLD}$GIT_EMAIL${NC}"
echo " 2. Navigate to: ${BOLD}Settings -> SSH and GPG keys -> New SSH Key${NC}"
echo " 3. Title: ${BOLD}Termux ($PROFILE_NAME)${NC}"
echo " 4. Key Type: ${BOLD}Authentication Key${NC}"
echo " 5. Paste the key above and save."

echo -e "\n${YELLOW}Press [ENTER] once you have added the key to GitHub...${NC}"
read -r

log_info "Testing SSH connection to GitHub..."
set +e
SSH_OUTPUT=$(ssh -T -i "$SSH_KEY_PATH" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new git@github.com 2>&1)
set -e

if echo "$SSH_OUTPUT" | grep -qi "successfully authenticated"; then
    log_success "GitHub SSH handshake successful!"
    echo -e "${GREEN}$SSH_OUTPUT${NC}"
else
    log_warn "GitHub handshake output:"
    echo -e "${YELLOW}$SSH_OUTPUT${NC}"
    log_warn "If this key is new, verify GitHub settings before pushing commits."
fi

# --- Step 5: Profile-Specific Git Config ---
print_step "5/7" "Writing Scoped Git Config"

cat << INNER_CONF > "$GITCONFIG_PROFILE"
[user]
    name = $GIT_NAME
    email = $GIT_EMAIL

[core]
    sshCommand = ssh -i $SSH_KEY_PATH -o IdentitiesOnly=yes
INNER_CONF

log_success "Saved profile configuration to: $GITCONFIG_PROFILE"

# --- Step 6: Global Git Config & Safe Directory Bypass ---
print_step "6/7" "Updating Global ~/.gitconfig"

GLOBAL_GITCONFIG="$HOME/.gitconfig"

if [ ! -f "$GLOBAL_GITCONFIG" ]; then
    cat << INNER_BASE > "$GLOBAL_GITCONFIG"
[init]
    defaultBranch = main
INNER_BASE
fi

# Ensure safe.directory bypass exists for PRoot Android storage
if ! git config --global --get-all safe.directory | grep -Fxq "*" 2>/dev/null; then
    git config --global --add safe.directory "*"
    log_success "Added safe.directory wildcard to resolve Android UID ownership mismatch."
fi

# Link profile using robust wildcard pattern
INCLUDE_PATTERN="gitdir:**/$PROFILE_NAME/**"

if grep -Fq "$INCLUDE_PATTERN" "$GLOBAL_GITCONFIG" 2>/dev/null; then
    log_info "Global ~/.gitconfig already has active includeIf rule for '$PROFILE_NAME'."
else
    cat << INNER_INC >> "$GLOBAL_GITCONFIG"

[includeIf "$INCLUDE_PATTERN"]
    path = $GITCONFIG_PROFILE
INNER_INC
    log_success "Linked conditional include in ~/.gitconfig."
fi

# --- Step 7: GitHub CLI (gh) Multi-Account Setup ---
print_step "7/7" "GitHub CLI (gh) Multi-Account Configuration"

# 1. Setup isolated profile config directory
mkdir -p "$GH_CONFIG_DIR_PROFILE"
log_success "Created isolated GitHub CLI profile directory at: $GH_CONFIG_DIR_PROFILE"

# 2. Deploy/Update Universal Dynamic GitHub CLI Wrapper
mkdir -p "$HOME/.local/bin"
cat << 'INNER_GH_WRAPPER' > "$HOME/.local/bin/gh"
#!/usr/bin/env bash
# GitHub CLI (gh) Multi-Account Routing Wrapper
# Automatically selects the correct GH_CONFIG_DIR based on:
# 1. Explicit GH_CONFIG_DIR already set in environment
# 2. Command-line repository arguments (-R owner/repo, --repo owner/repo, etc.)
# 3. Git remote URL of the current repository
# 4. Current working directory path matching profile configs

if [ -z "$GH_CONFIG_DIR" ]; then
    matched=0

    # 1. Check command line arguments for repo references matching available gh configs
    for arg in "$@"; do
        clean_arg="${arg#*:}"
        owner="${clean_arg%%/*}"
        owner="${owner#-R=}"
        owner="${owner#--repo=}"
        owner=$(echo "$owner" | tr '[:upper:]' '[:lower:]' | tr ' ' '-')

        if [ -n "$owner" ] && [ -d "$HOME/.config/gh-$owner" ]; then
            export GH_CONFIG_DIR="$HOME/.config/gh-$owner"
            matched=1
            break
        fi

        for cfg in "$HOME/.config"/gh-*; do
            if [ -d "$cfg" ]; then
                pname="${cfg#$HOME/.config/gh-}"
                if [ -n "$pname" ] && [[ "$arg" =~ $pname ]]; then
                    export GH_CONFIG_DIR="$cfg"
                    matched=1
                    break 2
                fi
            fi
        done
    done

    # 2. Check Git remote origin URL if inside a git repository
    if [ "$matched" -eq 0 ]; then
        origin_url=$(git config --get remote.origin.url 2>/dev/null || true)
        if [ -n "$origin_url" ]; then
            for cfg in "$HOME/.config"/gh-*; do
                if [ -d "$cfg" ]; then
                    pname="${cfg#$HOME/.config/gh-}"
                    if [ -n "$pname" ] && [[ "$origin_url" =~ $pname ]]; then
                        export GH_CONFIG_DIR="$cfg"
                        matched=1
                        break
                    fi
                fi
            done
        fi
    fi

    # 3. Check current working directory path against known profiles
    if [ "$matched" -eq 0 ]; then
        for cfg in "$HOME/.config"/gh-*; do
            if [ -d "$cfg" ]; then
                pname="${cfg#$HOME/.config/gh-}"
                if [ -n "$pname" ] && [[ "$PWD" == *"/$pname"* || "$PWD" == *"/$pname" ]]; then
                    export GH_CONFIG_DIR="$cfg"
                    matched=1
                    break
                fi
            fi
        done
    fi
fi

# Find the real gh binary
REAL_GH=""
IFS=: read -ra PATH_DIRS <<< "$PATH"
for dir in "${PATH_DIRS[@]}"; do
    if [ "$dir" != "$HOME/.local/bin" ] && [ "$dir" != "/root/.local/bin" ] && [ -x "$dir/gh" ]; then
        REAL_GH="$dir/gh"
        break
    fi
done

if [ -z "$REAL_GH" ] || [ ! -x "$REAL_GH" ]; then
    if [ -x "/data/data/com.termux/files/usr/bin/gh" ]; then
        REAL_GH="/data/data/com.termux/files/usr/bin/gh"
    elif [ -x "/usr/bin/gh" ]; then
        REAL_GH="/usr/bin/gh"
    elif [ -x "/usr/local/bin/gh" ] && [ "/usr/local/bin/gh" != "$0" ]; then
        REAL_GH="/usr/local/bin/gh"
    fi
fi

if [ -n "$REAL_GH" ] && [ -x "$REAL_GH" ] && [ "$REAL_GH" != "$0" ]; then
    exec "$REAL_GH" "$@"
else
    echo "Error: Real gh binary not found. Please ensure GitHub CLI is installed." >&2
    exit 1
fi
INNER_GH_WRAPPER
chmod +x "$HOME/.local/bin/gh"
log_success "Updated dynamic gh router at: $HOME/.local/bin/gh"

# 3. Initialize git_protocol: ssh for this profile
GH_CONFIG_DIR="$GH_CONFIG_DIR_PROFILE" "$HOME/.local/bin/gh" config set git_protocol ssh 2>/dev/null || true

# 4. Ensure ~/.bashrc PATH and ~/.bash_aliases integration
if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]] || ! grep -q 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc" 2>/dev/null; then
    if ! grep -q 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc" 2>/dev/null; then
        echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
    fi
fi

touch "$HOME/.bash_aliases"
if ! grep -q '\.bash_aliases' "$HOME/.bashrc" 2>/dev/null; then
    cat << 'INNER_BASHRC' >> "$HOME/.bashrc"

if [ -f ~/.bash_aliases ]; then
    . ~/.bash_aliases
fi
INNER_BASHRC
fi

ALIAS_LINE="alias gh-$PROFILE_NAME='GH_CONFIG_DIR=\"\$HOME/.config/gh-$PROFILE_NAME\" gh'"
if ! grep -Fq "gh-$PROFILE_NAME" "$HOME/.bash_aliases" 2>/dev/null; then
    echo "$ALIAS_LINE" >> "$HOME/.bash_aliases"
    log_success "Added alias 'gh-$PROFILE_NAME' to ~/.bash_aliases"
fi

# 5. Optional interactive GitHub CLI login
echo -e "\n${BOLD}Would you like to authenticate GitHub CLI for '$PROFILE_NAME' now? (y/N):${NC}"
read -r -p "> " DO_GH_LOGIN
if [[ "$DO_GH_LOGIN" =~ ^[Yy]$ ]]; then
    log_info "Launching 'gh auth login' for profile '$PROFILE_NAME'..."
    GH_CONFIG_DIR="$GH_CONFIG_DIR_PROFILE" "$HOME/.local/bin/gh" auth login --git-protocol ssh || true
    echo ""
    log_info "Current auth status for '$PROFILE_NAME':"
    GH_CONFIG_DIR="$GH_CONFIG_DIR_PROFILE" "$HOME/.local/bin/gh" auth status || true
else
    log_info "Skipped immediate login."
    log_info "To authenticate later, simply navigate to '$TARGET_DIR' and run: gh auth login"
fi

# --- Summary ---
echo -e "\n${GREEN}${BOLD}============================================================${NC}"
echo -e "${GREEN}${BOLD}          Profile Setup Completed Successfully!             ${NC}"
echo -e "${GREEN}${BOLD}============================================================${NC}"

echo -e "\n${BOLD}Profile Summary:${NC}"
echo " • Folder Path      : $TARGET_DIR"
echo " • Author Identity  : $GIT_NAME <$GIT_EMAIL>"
echo " • SSH Identity     : $SSH_KEY_PATH"
echo " • Git Config       : $GITCONFIG_PROFILE"
echo " • GitHub CLI Config: $GH_CONFIG_DIR_PROFILE"
echo " • GitHub CLI Alias : gh-$PROFILE_NAME"

echo -e "\n${BOLD}How to use this profile:${NC}"
echo -e " 1. Navigate to your workspace : ${CYAN}cd $TARGET_DIR${NC}"
echo -e " 2. Clone a repository        : ${CYAN}git clone git@github.com:username/repo.git${NC}"
echo -e " 3. Git Operations            : Commits & pushes automatically use ${BOLD}$PROFILE_NAME${NC} identity."
echo -e " 4. GitHub CLI Operations     : Running ${CYAN}gh issue list${NC}, ${CYAN}gh pr list${NC}, etc. inside"
echo -e "                               $TARGET_DIR automatically uses the ${BOLD}$PROFILE_NAME${NC} account."
echo -e " 5. Global Shortcut           : Run ${CYAN}gh-$PROFILE_NAME <command>${NC} from anywhere."
EOF

chmod +x "$TARGET_BIN"
echo "Installed updated wizard to $TARGET_BIN"

# If executed directly (not sourced), run the wizard
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    exec "$TARGET_BIN" "$@"
fi

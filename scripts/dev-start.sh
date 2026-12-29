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

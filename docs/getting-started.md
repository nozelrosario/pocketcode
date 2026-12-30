# Getting Started

This guide takes you from a fresh Android phone to a working coding workspace with **Git**, **Acode + AcodeX**, **AI coding harnesses**, and an optional **offline local LLM server**.

---

## Prerequisites

- An Android phone (arm64 / `aarch64` recommended for local LLMs).
- **Termux** installed from [F-Droid](https://f-droid.org/packages/com.termux/) or [GitHub Releases](https://github.com/termux/termux-app/releases). Do **not** use the outdated Google Play Store version.
- **Termux:API** companion app *(optional, recommended)* — enables Android clipboard integration (`termux-clipboard-get` / `termux-clipboard-set`) for Pi.
- **Acode** editor *(optional, recommended)* — pairs with the AcodeX terminal server (`axs` on port `8767`) launched by `dev`.

---

## Step 1: Download PocketCode

Put PocketCode in Android's shared `Projects` folder so Termux, PRoot Ubuntu, and Acode can all access the same directory. First grant storage access (accept the Android permission popup before creating the folder):

```bash
termux-setup-storage
```

### Option A: `curl` + `tar` *(Recommended — no Git or extra installs needed)*

Base Termux already ships with `curl`, `tar`, and `gzip`, so this works cleanly on a brand-new install:

```bash
mkdir -p ~/storage/shared/Projects/pocketcode
cd ~/storage/shared/Projects/pocketcode
curl -fsSL https://github.com/nozelrosario/pocketcode/archive/refs/heads/main.tar.gz \
  | tar -xz --no-same-owner --no-same-permissions --strip-components=1
```

> `--no-same-owner --no-same-permissions` avoids ownership/mode warnings on Android `/sdcard` (FUSE), and `--strip-components=1` extracts directly into `pocketcode/`. Unlike `curl | bash`, piping to `tar` only extracts files—nothing executes until you run `bash bootstrap.sh`.

### Option B: Download ZIP *(Browser or `curl` + `unzip`)*

You can tap **Code → Download ZIP** on GitHub in your browser, or download and extract from Termux (install `unzip` only if missing):

```bash
pkg install unzip -y
mkdir -p ~/storage/shared/Projects
cd ~/storage/shared/Projects
curl -fsSL https://github.com/nozelrosario/pocketcode/archive/refs/heads/main.zip -o pocketcode.zip
unzip -o pocketcode.zip
rm pocketcode.zip
mv pocketcode-main pocketcode
cd pocketcode
```

### Option C: `git clone` *(If you already have Git installed)*

If Git is already set up on your phone, cloning makes future updates via `git pull` straightforward:

```bash
mkdir -p ~/storage/shared/Projects
cd ~/storage/shared/Projects
git clone https://github.com/nozelrosario/pocketcode.git
cd pocketcode
```

> **Why `bash bootstrap.sh` instead of `./bootstrap.sh`?** Android mounts `/sdcard` with `noexec`. Running scripts through `bash` avoids `Permission denied` errors cleanly.

---

## Step 2: Open the Launcher (or Run Directly)

Launch the interactive menu:

```bash
bash bootstrap.sh
```

Or run any step directly:

```bash
bash bootstrap.sh install-cli # Optional: install global `pocketcode` command (or `uninstall-cli`)
bash bootstrap.sh env         # 1. Termux base, PRoot Ubuntu, AI harnesses & AcodeX
bash bootstrap.sh git work    # 2. Isolated Git, SSH key & GitHub CLI profile
bash bootstrap.sh llm up      # 3. Optional offline llama.cpp router server
bash bootstrap.sh chat        # 4. Open built-in Llama Chat UI in phone browser
bash bootstrap.sh dev         # 5. Launch AcodeX + PRoot Ubuntu workspace
bash bootstrap.sh status      # Quick read-only check of host tools
```

> Once `install-cli` runs, you can call `pocketcode env`, `pocketcode chat`, `pocketcode llm ...`, etc. from any directory (just like `dev`, `add-git-profile`, `gh-<profile>`, and `llm-server`).

---

## Step 3: Set Up Your Dev Workspace & AI Harnesses

Run:

```bash
bash bootstrap.sh env
```

What `scripts/setup-dev.sh` does (and why it's safe to re-run):

1. **Audits first:** Scans both **Native Termux** and **PRoot Ubuntu** and prints a live status table showing installed versions and locations.
2. **Lets you pick harnesses:** Choose `1` (`agy`), `2` (`claude`), `3` (`pi`), a combo like `1,3`, `all` (default), or `none` (base setup, launcher, and auth audit only).
3. **Skips existing installs by default:** Already-installed tools prompt `[s]kip` (default) / `[u]pdate` / `[o]verwrite`. Existing `auth.json`, `AGENTS.md`, `~/dev-start.sh`, and `~/setup-dev.sh` files are never silently overwritten.
4. **Installs only missing deps:** Sets up shared storage, CPU wake-lock, missing Termux packages (`git`, `gh`, `termux-api`, `curl`, plus `proot-distro` / `nodejs` as needed), and PRoot Ubuntu only when a selected harness needs it.
5. **Sets up AcodeX & `dev`:** Offers to install AcodeX (`axs`), deploys `~/dev-start.sh` (synced with [scripts/dev-start.sh](../scripts/dev-start.sh)), and adds `alias dev="~/dev-start.sh"` to `~/.bashrc`.
6. **Audits API keys safely:** Reports whether `GEMINI_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, and Pi's `auth.json` exist without printing secret values.

Reload your shell when finished:

```bash
source ~/.bashrc
```

---

## Step 4: Configure Your First Git & GitHub Profile

```bash
bash bootstrap.sh git personal
```

Follow the wizard to enter your author name/email, generate a dedicated Ed25519 SSH key, add it to GitHub, wire up directory-scoped `includeIf` in `~/.gitconfig`, and optionally log into `gh`.

See [Git & GitHub Profiles](git-and-github-profiles.md) for running multiple accounts (`personal`, `work`, client orgs) on the same phone.

---

## Step 5: Launch Your Workspace (`dev`)

From anywhere in Termux:

```bash
dev
```

Or jump directly into a profile folder:

```bash
dev /sdcard/Projects/personal
```

This acquires Termux wake-lock, starts `axs` on port `8767` (if not already running), and drops you into PRoot Ubuntu at your target directory. In Acode, connect the terminal plugin to port `8767` to share the same session.

---

## Step 6: Set Up Offline Local LLM Fallback *(Optional)*

When Wi-Fi disappears or a cloud API hits an outage, run a local model right on your phone:

```bash
bash bootstrap.sh llm up
```

This sets up `$LLAMA_WORKDIR` (default `~/llama-local`), installs `llama-cpp` plus Vulkan/OpenCL packages, installs the global `llm-server` command, downloads a default GGUF model if `models/` is empty, and starts the router at `http://127.0.0.1:8080/v1`.

To test your local model in your phone browser right away (using `llama-server`'s built-in Llama Chat UI—no extra web app needed):

```bash
bash bootstrap.sh chat
```

See [Local LLM Server](local-llm.md) for benchmarking, profiles, and syncing local models to Pi.

---

## Next Steps

- [AI Harnesses](ai-harnesses.md) — Compare `agy`, `claude`, and `pi`, plus auth setup.
- [Git & GitHub Profiles](git-and-github-profiles.md) — Multi-account workflows.
- [Local LLM Server](local-llm.md) — Offline coding & GPU tuning.
- [Troubleshooting & Security](troubleshooting-and-security.md) — Common fixes and audited third-party installers.

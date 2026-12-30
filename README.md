# PocketCode

**Your phone is a dev box.**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: Android / Termux](https://img.shields.io/badge/Platform-Android%20%7C%20Termux-3DDC84.svg)](docs/getting-started.md)
[![Shell: Bash](https://img.shields.io/badge/Shell-Bash-4EAA25.svg)](bootstrap.sh)
[![CI](https://github.com/nozelrosario/pocketcode/actions/workflows/ci.yml/badge.svg)](https://github.com/nozelrosario/pocketcode/actions/workflows/ci.yml)

Every developer who has tried coding on an Android phone knows the saga: install Termux, fight storage permissions, realize half your CLI tools want glibc instead of Bionic, juggle two GitHub accounts, wire up Acode's terminal server, install an AI coding agent—and then lose Wi-Fi or hit an API outage halfway through a bug fix.

**PocketCode** packages that entire journey into four small, standalone, re-runnable Bash scripts behind one thin launcher (`bootstrap.sh`). Start from bare Termux and go straight to writing, versioning, and shipping code—with **Git**, **Acode + AcodeX**, **AI coding harnesses**, and an **offline local `llama.cpp` server** ready when cloud APIs aren't.

---

## Architecture

```mermaid
flowchart TB
    User["Android Phone (Termux from F-Droid / GitHub)"]
    Boot["bootstrap.sh<br/>(interactive menu + env | git | llm | dev | status)"]

    subgraph Native["Native Termux (Bionic libc)"]
        PiT["Pi Coding Agent (pi)"]
        Axs["AcodeX Server (axs :8767)"]
        GitW["Multi-Profile Git + gh Router"]
        LLM["llama-server Router (:8080)<br/>Vulkan / OpenCL / CPU + Llama Chat UI"]
    end

    subgraph PRoot["PRoot Ubuntu (glibc)"]
        Agy["Antigravity CLI (agy)"]
        Claude["Claude CLI (claude)"]
        PiP["Pi Coding Agent (optional)"]
    end

    Acode["Acode Editor"]
    Storage["/sdcard/Projects/&lt;profile&gt;/"]

    User --> Boot
    Boot --> Native
    Boot --> PRoot
    Acode <-->|"Terminal bridge"| Axs
    Native <--> Storage
    PRoot <--> Storage
    PiT -.->|"Offline fallback"| LLM
    PiP -.->|"Offline fallback"| LLM
    Agy -.->|"127.0.0.1:8080"| LLM
```

---

## Quick Start

> **Before you start:** Install **Termux** from [F-Droid](https://f-droid.org/packages/com.termux/) or [GitHub Releases](https://github.com/termux/termux-app/releases)—avoid the outdated Google Play Store build.

**Option 1 — `curl` + `tar` (recommended on fresh Termux, no Git required):**

```bash
termux-setup-storage
# Grant the Android storage permission popup before running the next line
mkdir -p ~/storage/shared/Projects/pocketcode
cd ~/storage/shared/Projects/pocketcode
curl -fsSL https://github.com/nozelrosario/pocketcode/archive/refs/heads/main.tar.gz \
  | tar -xz --no-same-owner --no-same-permissions --strip-components=1
bash bootstrap.sh
```

> On Android `/sdcard`, the filesystem is mounted `noexec`, so invoke scripts with `bash bootstrap.sh ...` (or `bash scripts/<name>.sh`). Piping `curl` to `tar` only extracts files—nothing runs until you execute `bash bootstrap.sh`.

- **Prefer ZIP?** Use **Code → Download ZIP** on GitHub or extract via `curl` + `unzip` — see [Getting Started](docs/getting-started.md#step-1-download-pocketcode).
- **Already have Git?** Run `git clone https://github.com/nozelrosario/pocketcode.git` inside `~/storage/shared/Projects` so you can pull updates with `git pull`.

Or jump straight to any module:

```bash
bash bootstrap.sh install-cli           # Optional: install global 'pocketcode' command
bash bootstrap.sh env                   # Set up Termux, PRoot Ubuntu, AI harnesses & AcodeX
bash bootstrap.sh git work              # Create an isolated Git, SSH & gh profile named 'work'
bash bootstrap.sh llm up                # Set up isolated llama.cpp router & download a model
bash bootstrap.sh chat                  # Open built-in Llama Chat UI in your phone browser
bash bootstrap.sh dev                   # Start AcodeX (axs) and open PRoot Ubuntu
bash bootstrap.sh status                # Quick read-only check of installed host tools
```

---

## What's Inside

| Module | Script | What It Solves | Guide |
| :--- | :--- | :--- | :--- |
| **Launcher** | [bootstrap.sh](bootstrap.sh) | Thin interactive menu, CLI router (`env`, `git`, `llm`, `chat`, `dev`, `status`), and optional global `pocketcode` command (`install-cli` / `uninstall-cli`). | [Getting Started](docs/getting-started.md) |
| **Dev Workspace & AI Harnesses** | [scripts/setup-dev.sh](scripts/setup-dev.sh) | Idempotent installer & live status audit for Termux base deps, PRoot Ubuntu, **Antigravity CLI (`agy`)**, **Claude CLI (`claude`)**, **Pi (`pi`)**, **AcodeX (`axs`)**, and `~/dev-start.sh`. | [AI Harnesses](docs/ai-harnesses.md) |
| **Dev Session Launcher** | [scripts/dev-start.sh](scripts/dev-start.sh) | Keeps Termux CPU wake-lock alive, starts `axs` on port `8767`, and drops you straight into PRoot Ubuntu at `/sdcard/Projects`. | [Getting Started](docs/getting-started.md) |
| **Multi-Profile Git & `gh`** | [scripts/add-git-profile.sh](scripts/add-git-profile.sh) | Scoped project folders, per-profile Ed25519 SSH keys, `includeIf` Git configs, and automatic directory/remote routing for `gh`. | [Git & GitHub Profiles](docs/git-and-github-profiles.md) |
| **Local LLM Router (Offline Fallback)** | [scripts/llama-termux.sh](scripts/llama-termux.sh) | Self-contained `llama.cpp` router (`--models-dir`, `--models-max 1`, `--jinja`), built-in Llama Chat browser UI (`chat`), optional vision (`mmproj`) with per-load `--mmproj` / `--no-mmproj` toggle, Vulkan/OpenCL/CPU fallback, HF downloader, realtime `stats`, Profile Composer, `bench`, and Pi sync. | [Local LLM Server](docs/local-llm.md) |

Every script stays **standalone**—you can run `bash scripts/llama-termux.sh up` or `bash scripts/add-git-profile.sh personal` on its own without touching the rest of the toolkit.

---

## The Fresh-Phone Workflow (End to End)

1. **Bootstrap once:** `bash bootstrap.sh env` detects what is already installed across both Termux and PRoot Ubuntu, lets you pick `agy`, `claude`, and/or `pi`, skips existing setups by default, and sets up the `dev` alias.
2. **Separate your identities:** `bash bootstrap.sh git personal` (and `work`) creates `/sdcard/Projects/<profile>`, generates a dedicated Ed25519 SSH key, configures Git `includeIf`, and wires up `gh` auto-routing plus a `gh-<profile>` shortcut.
3. **Open your workspace:** Run `dev` (or `dev /sdcard/Projects/work`) to start the AcodeX backend (`axs` on `:8767`) and enter PRoot Ubuntu ready to code alongside Acode.
4. **Stay coding offline:** Run `bash bootstrap.sh llm up` to deploy a local `llama-server` router (plus the global `llm-server` command), run `bash bootstrap.sh chat` to test models right in your phone browser via the built-in Llama Chat UI, benchmark Vulkan vs CPU, and sync local models straight into Pi.

---

## Reference Device (Local LLM)

Verified on one reference device so far (**Android 17 / SM8845 / Adreno (TM) 829**, Vulkan `1.4.295`, 15.35 GiB visible): **CPU with `q8_0` KV cache** delivered the fastest coherent output (`21.5 t/s` decode on `gemma-4-E2B-it-Q4_0`, `13.3 t/s` on `Qwen3.5-4B-Q4_0`), while Adreno Vulkan requires `--vk-disable-int-dot` (`GGML_VK_DISABLE_INTEGER_DOT_PRODUCT=1`) to avoid corrupted tokens.

See full numbers, flags, and driver notes in [docs/local-llm.md](docs/local-llm.md#reference-device-benchmarks), and please open a [Device Benchmark report](.github/ISSUE_TEMPLATE/device_benchmark.md) if you test PocketCode on your phone!

---

## Documentation

- [Getting Started](docs/getting-started.md) — Zero-to-coding walkthrough on a fresh Android phone.
- [AI Harnesses](docs/ai-harnesses.md) — `agy`, `claude`, and `pi` setup, Termux vs PRoot, and authentication.
- [Git & GitHub Profiles](docs/git-and-github-profiles.md) — Multi-account Git, SSH keys, and dynamic `gh` routing.
- [Local LLM Server](docs/local-llm.md) — Offline `llama.cpp` router, profiles, benchmarking, Pi sync, and reference device table.
- [Troubleshooting & Security](docs/troubleshooting-and-security.md) — PRoot npm fixes, `libssl` repair, wake-lock behavior, third-party installers, and hardening details.

---

## Trust & Security Notes

- **No hardcoded credentials:** Scripts never embed API keys or tokens. Runtime secrets (`hf_token`, `router.env`) are written with `umask 077` / `chmod 600` inside `$LLAMA_WORKDIR`, and `setup-dev.sh` audits key presence without printing values.
- **Third-party installers:** Depending on which components you opt into, `setup-dev.sh` invokes official upstream `curl | bash` installers (Antigravity CLI, Claude CLI native reinstall, NodeSource 22.x in PRoot, and AcodeX). Inspect the exact URLs and options in [docs/troubleshooting-and-security.md](docs/troubleshooting-and-security.md#third-party-installers-audited-list) before running.
- **Android shared storage & Git:** `add-git-profile.sh` configures global `safe.directory "*"` to avoid Android UID ownership errors on `/sdcard/Projects`. Review the tradeoff in [docs/troubleshooting-and-security.md](docs/troubleshooting-and-security.md#git-safedirectory-wildcard).

---

## Contributing & License

PRs, bug reports, and phone benchmarks are welcome—see [CONTRIBUTING.md](CONTRIBUTING.md).

Released under the [MIT License](LICENSE).

# Troubleshooting & Security

Common Android/Termux gotchas plus a transparent breakdown of every external installer, local permission, and security tradeoff in PocketCode.

---

## Common Troubleshooting

### `Permission denied` when running `./bootstrap.sh`
Android mounts shared storage (`/sdcard/...`) with `noexec`. Always invoke scripts via `bash`:
```bash
bash bootstrap.sh
bash scripts/setup-dev.sh
```
Both `bootstrap.sh` and `scripts/llama-termux.sh` also auto-re-exec into `bash` if invoked with `sh`.

### Termux Play Store vs F-Droid / GitHub
The Google Play Store build of Termux is deprecated and breaks package installs (`pkg update`). Always install Termux from [F-Droid](https://f-droid.org/packages/com.termux/) or [GitHub Releases](https://github.com/termux/termux-app/releases).

### `ENOENT: syscall rename ... _cacache` during `npm install` in PRoot
Under PRoot's `--link2symlink`, concurrent npm/cacache operations can race and fail. `scripts/setup-dev.sh` already avoids this by running PRoot npm installs with:
- `UV_THREADPOOL_SIZE=1`
- `--maxsockets=1`
- An isolated temporary `--cache` directory

### `llama-server` fails with `libssl` or shared-library mismatch
Termux occasionally upgrades `openssl` or shared dependencies out of sync with `llama-cpp`. `scripts/llama-termux.sh` detects broken `llama-server` library loads and prompts/repairs the mismatched Termux packages automatically during setup/start.

### Running `llama-termux.sh` inside PRoot Ubuntu
`llama-termux.sh` detects PRoot Linux and guides you back to native Termux, where `pkg install llama-cpp`, Vulkan/OpenCL GPU loaders, and `termux-wake-lock` actually work. Once started on `127.0.0.1:8080` in native Termux, agents inside PRoot Ubuntu can connect directly over localhost (`http://127.0.0.1:8080/v1`).

### Android kills background processes / `dev` or `llm-server` sleeps
Both `dev-start.sh` and `llama-termux.sh` acquire `termux-wake-lock`. Stopping the LLM server (`llm-server stop`) intentionally **preserves** the wake-lock so other active Termux tabs keep running; pass `--release-wake-lock` if you want to release it explicitly.

### Adreno GPU `vk::Queue::submit: ErrorDeviceLost`
Default `ubatch-size=512` can trip Android Adreno's `kgsl` watchdog. Restart with `--ubatch-size 128 --batch-size 256` (or let `llm-server bench` pick stable per-model flags).

### Garbled tokens (`<think>` loops, `101010...`, symbol junk) on Adreno Vulkan
On Adreno 829 (`SM8845`), Vulkan integer dot product shaders can corrupt model outputs (even when `--vk-disable-f16` is set). Pass `--vk-disable-int-dot` (`GGML_VK_DISABLE_INTEGER_DOT_PRODUCT=1`) or switch to `--backend cpu` with `q8_0` KV cache (`-fa on -ctk q8_0 -ctv q8_0`). Saved `# @backend` / `# @vk-disable-*` metadata in `config/models.ini` `[*]` now persists across `start`, `restart`, and `up`.

### Llama Chat says a vision model doesn't support images
`llama.cpp` loads vision encoders from a separate `mmproj-*.gguf` projector file—text weights alone disable image uploads in Llama Chat. Enable vision for an existing model with:
```bash
llm-server vision enable Qwen3.5-4B-Q4_0 --repo unsloth/Qwen3.5-4B-GGUF
```
Or pass `--mmproj` when running `llm-server pull`. To save RAM on text-only sessions without deleting the projector, run `llm-server load <model-id> --no-mmproj` (or answer `n` when prompted during `load`). See [Vision and Multimodal Models](local-llm.md#vision-and-multimodal-models-mmproj) for full details and RAM guidance.

### Vulkan package conflict
Do **not** install `vulkan-loader-generic` or `mesa-vulkan-icd-freedreno` alongside `vulkan-loader-android`.

---

## Security & Trust Model

### Runtime Secrets & Permissions
- **No secrets in repo:** PocketCode ships zero hardcoded keys, tokens, emails, or personal profiles.
- **Hugging Face token (`$LLAMA_WORKDIR/config/hf_token`):** Saved only if you opt in, using `umask 077` and `chmod 600`.
- **Router runtime state (`$LLAMA_WORKDIR/run/router.env`):** Written with `umask 077` and `chmod 600` so an optional `LLAMA_API_KEY` stays readable only by your user.
- **SSH keys (`~/.ssh/id_ed25519_<profile>`):** Directory created with `chmod 700`; private keys with `chmod 600`.
- **API key audit:** `scripts/setup-dev.sh` only reports whether `GEMINI_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, and Pi's `auth.json` exist—never their values.
- **Loopback default:** `llama-server` binds to `127.0.0.1:8080` by default. If you bind to a LAN interface (`--host 0.0.0.0`), also set `--api-key <key>` (or `LLAMA_API_KEY`).

### Third-Party Installers (Audited List)

Depending on which optional components you select, [scripts/setup-dev.sh](../scripts/setup-dev.sh) invokes these upstream `curl | bash` installers. Inspect them first if you prefer to verify every line before running:

| Component | URL | When Invoked |
| :--- | :--- | :--- |
| Antigravity CLI (`agy`) | `https://antigravity.google/cli/install.sh` | When you choose to install/update/overwrite `agy` |
| Claude CLI native reinstall | `https://claude.ai/install.sh` | Only when you select `[o]verwrite` on an existing native Claude CLI install |
| Node.js 22.x LTS (PRoot Ubuntu) | `https://deb.nodesource.com/setup_22.x` | Only when PRoot Node.js is below `22.19.0` and you confirm the upgrade prompt |
| AcodeX Terminal Server (`axs`) | `https://raw.githubusercontent.com/bajrangCoder/acode-plugin-acodex/main/installServer.sh` | Only when you confirm installing or reinstalling AcodeX |

### Git `safe.directory` Wildcard

[scripts/add-git-profile.sh](../scripts/add-git-profile.sh) adds:

```bash
git config --global --add safe.directory "*"
```

Android shared storage (`/sdcard/Projects`) exposes different UIDs/ownership between Termux and PRoot Ubuntu, causing Git to block commands with `dubious ownership`. While `safe.directory "*"` solves this cleanly for single-user phones, it disables Git's ownership protection globally across all directories—if you share a multi-user Linux machine, remove the wildcard and allowlist specific repos instead:

```bash
git config --global --unset-all safe.directory '*'
git config --global --add safe.directory /sdcard/Projects/personal/my-repo
```

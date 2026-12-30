# Local LLM Server (`llama-termux.sh`)

When you're offline on a flight, on spotty mobile data, or hitting a cloud API outage, PocketCode can run **`llama.cpp` (`llama-server`) in router mode** right inside native Termux (`aarch64`). Everything—models, cache, OpenCL libs, logs, PID state, and configs—stays isolated inside `$LLAMA_WORKDIR` (default: `~/llama-local`).

---

## Directory Layout

```text
$LLAMA_WORKDIR/                 # Default: ~/llama-local
├── bin/llama-termux.sh         # Deployed copy invoked by global `llm-server`
├── models/                     # Downloaded .gguf files served via --models-dir
├── cache/                      # Exported as LLAMA_CACHE on every invocation
├── mmproj/                     # Multimodal vision projectors (kept outside models/)
├── lib/                        # Isolated copies of /vendor/lib64/libOpenCL*.so (OpenCL mode)
├── logs/llama-server.log       # Router & child model output
├── run/
│   ├── router.pid              # Active router PID
│   └── router.env              # Active runtime config (written with umask 077, chmod 600)
└── config/
    ├── profiles/               # Saved custom profiles (*.ini)
    ├── models.ini.example      # Example presets (starts with [*], no version = 1)
    ├── models.ini              # Optional active presets (--models-preset when non-empty)
    ├── hf_token                # Optional saved HF read-only token (chmod 600)
    ├── webui.json              # Optional Llama Chat defaults (--ui-config-file if present)
    └── pi-models-snippet.json  # Auto-generated Pi Coding Agent provider snippet
```

---

## Quick Start

> **Important:** Run `llama-termux.sh` in **native Termux**, not inside PRoot Ubuntu, so it can install Termux's `llama-cpp` packages, access Vulkan/OpenCL GPU loaders, and manage `termux-wake-lock`.

```bash
# Via PocketCode bootstrapper (interactive wizard with no extra args)
bash bootstrap.sh llm

# Guided setup, install global `llm-server` CLI, pull default model, start router
bash bootstrap.sh llm up    # add -y for non-interactive defaults

# After setup, call `llm-server` directly from anywhere in Termux:
llm-server pull --repo unsloth/Qwen3-4B-GGUF --quant Q4_K_M
llm-server models
llm-server load qwen3
llm-server bench --mode quick
llm-server test-tools
```

---

## Commands

| Command | Description |
| :--- | :--- |
| `wizard` *(or no args)* | Launches the interactive mobile-friendly wizard menu. |
| `up [--repo ...] [--profile <name>]` | Runs guided setup (skip prompts with `-y`), ensures a model exists (defaults to `unsloth/gemma-4-E2B-it-GGUF` `Q4_0` only when `models/` is empty), optionally applies a profile, starts the router, and updates `pi-models-snippet.json`. |
| `setup [--backend auto\|vulkan\|opencl\|cpu]` | Configures `$LLAMA_WORKDIR`, backend, and optional `HF_TOKEN`; installs Termux packages (`llama-cpp`, `curl`, `jq`, plus `llama-cpp-backend-vulkan`, `vulkan-loader-android`, `llama-cpp-backend-opencl`, and `opencl-vendor-driver` for `auto`); probes Vulkan → OpenCL GPU visibility. |
| `pull \| download [--repo <repo>] [--mmproj \| --no-mmproj]` | Zero-Python resumable Hugging Face GGUF downloader via `curl` + `jq` (`--file <exact.gguf>` or `--quant <quant>`, defaults to `Q4_0`). Detects vision projectors (`mmproj-*.gguf`), prompts interactively (or downloads automatically with `--mmproj`), links them in `config/models.ini`, and reloads the live router. |
| `models \| list` | Shows Model ID, live status (`loaded`, `loading`, `unloaded`, `stopped`), and disk size. |
| `load \| use \| switch [<id>] [--profile <name>] [--mmproj \| --no-mmproj]` | Pre-loads/switches a model via `POST /models/load`. Optionally applies a built-in/custom profile to `[<id>]` in `models.ini`, and—when a local vision projector exists—prompts (or uses `--mmproj` / `--no-mmproj`) to load with vision or text-only, reloading cleanly. |
| `unload [<id> \| --all]` | Unloads one model or all loaded models via `POST /models/unload` to free RAM immediately. |
| `remove \| rm [<id>] [-y\|--yes]` | Shows an interactive picker if `<id>` is omitted (including partial `*.part` downloads). Unloads if loaded, confirms deletion, deletes the `.gguf` (plus matching `.part`, linked `mmproj` projector, and stale `[<id>]` section in `config/models.ini`), reloads router, and refreshes Pi snippet. Also available as wizard option `14`. |
| `rescan` | Calls `GET /models?reload=1` and regenerates `pi-models-snippet.json`. |
| `start \| stop [--release-wake-lock] \| restart \| status \| logs \| url` | Lifecycle management. `stop` preserves Termux's wake-lock for other active tabs unless `--release-wake-lock` is passed; `url` prints `http://<host>:<port>/v1`. |
| `chat \| ui \| open [-y\|--yes]` | Opens `llama-server`'s built-in **Llama Chat** web UI in your phone browser (`termux-open-url`, with fallback URL output). Prompts to start the router if stopped (or auto-starts with `-y`). |
| `stats \| monitor \| top [--watch\|-w]` | Live CPU%, RSS RAM, device memory, loaded model, context/KV cache usage, slot activity, and token totals + tok/s (`--interval <sec>`, default `2`). |
| `test-tools [<id>]` | Sends a dummy OpenAI `tools` request to `/v1/chat/completions` and verifies HTTP `200`. |
| `bench \| benchmark [--model <id>] [--mode quick\|deep]` | Runs `llama-bench -o json` across CPU, Vulkan (`ub=128` default / `no-idot` / `no-f16`), and OpenCL (`--mode deep` also sweeps `-ngl 16`, `no-cm`, `-fa off`, and KV `q8_0`); smoke-tests winners with real chat/tool calling; saves JSON report in `logs/`; offers to save/update/apply a profile. |
| `devices \| --list-devices` | Lists detected Vulkan/OpenCL GPU devices via `llama-server --list-devices`. |
| `presets-init [--profile <name>] [-y\|--yes]` | Generates `config/models.ini` from downloaded `.gguf` files starting directly with `[*]` (defaults to `mobile-balanced`). |
| `profile [list\|show\|create\|apply\|delete]` | Manages built-in (`mobile-balanced`, `mobile-coding`, `fast-chat`, `deep-thinking`) and custom profiles in `config/profiles/*.ini` (preserves linked `mmproj` vision settings). |
| `vision [status\|enable\|disable] [<id>]` | Shows vision status for local models, downloads & links a matching `mmproj-*.gguf` projector (stored in `$LLAMA_WORKDIR/mmproj/`), or disables/removes vision to reclaim RAM/disk. Also available as wizard option `15`. |
| `sync-pi [--pi-target ...]` | Auto-detects `pi` (Native Termux and/or PRoot Ubuntu) and merges `pi-models-snippet.json` (`llama-local`) into `models.json`. Remembered targets auto-sync on future `pull`/`up`/`remove`/`rescan`. |
| `install-cli [-y\|--yes]` / `uninstall-cli [-y\|--yes]` | Installs or removes `$PREFIX/bin/llm-server` → `$LLAMA_WORKDIR/bin/llama-termux.sh`. |

---

## Key Options & Environment Variables

| Flag | Env Override | Default | Description |
| :--- | :--- | :--- | :--- |
| `--host` / `--port` | `LLAMA_HOST` / `LLAMA_PORT` | `127.0.0.1` / `8080` | Bind address and listen port |
| `--ctx` | `LLAMA_CTX` | `16384` | Context length (`-c`, pinned to avoid `--fit` OOM) |
| `--threads` | `LLAMA_THREADS` | `4` | CPU threads (`-t`) |
| `--models-max` | `LLAMA_MODELS_MAX` | `1` | Max concurrent loaded models (LRU eviction) |
| `--backend` | `LLAMA_BACKEND` | `auto` | `auto` (`vulkan` → `opencl` → `cpu`), `vulkan`, `opencl`, or `cpu` |
| `--gpu-layers, -ngl` | `LLAMA_GPU_LAYERS` | *(auto)* | Offloaded layers: `auto`, `all`, `0`, or `<N>` |
| `--vk-disable-coopmat` | `LLAMA_VK_DISABLE_COOPMAT` | `0` | Export `GGML_VK_DISABLE_COOPMAT=1` (`--no-vk-disable-coopmat` resets) |
| `--vk-disable-int-dot` | `LLAMA_VK_DISABLE_INT_DOT` | `0` | Export `GGML_VK_DISABLE_INTEGER_DOT_PRODUCT=1` (`--no-vk-disable-int-dot` resets) |
| `--vk-disable-f16` | `LLAMA_VK_DISABLE_F16` | `0` | Export `GGML_VK_DISABLE_F16=1` (`--no-vk-disable-f16` resets) |
| `--profile <name>` | `LLAMA_PROFILE` | — | Apply a built-in or custom profile |
| `--flash-attn, -fa <mode>` | `LLAMA_FLASH_ATTN` | — | `auto`, `on`, or `off` |
| `--batch-size, -b` / `--ubatch-size, -ub` | `LLAMA_BATCH_SIZE` / `LLAMA_UBATCH_SIZE` | — | Logical batch and physical micro-batch sizes |
| `--cache-type-k` / `--cache-type-v` | `LLAMA_CACHE_TYPE_K` / `LLAMA_CACHE_TYPE_V` | — | KV cache types (OpenCL enforces `f16`; `cpu`/`vulkan` allow `q8_0`, etc.) |
| `--reasoning-budget` / `--reasoning-format` | `LLAMA_REASONING_BUDGET` / `LLAMA_REASONING_FORMAT` | — | Thinking budget (`-1`, `0`, `N>0`) and parser (`auto`, `none`, `deepseek`, `deepseek-legacy`) |
| `--reasoning-preserve` / `--no-reasoning-preserve` | `LLAMA_REASONING_PRESERVE` | — | Keep (`1`) or strip (`0`) prior thinking traces |
| `--temp`, `--top-p`, `--min-p`, `--top-k`, `--repeat-penalty` | `LLAMA_TEMP`, etc. | — | Sampling controls |
| `--sleep-idle-seconds <n>` | `LLAMA_SLEEP_IDLE_SECONDS` | — | Auto-unload idle model after `<n>` seconds (`-1` = off) |
| `--api-key <key>` | `LLAMA_API_KEY` | — | Protect router HTTP endpoints with Bearer auth |
| `--extra-args "<flags>"` | `LLAMA_EXTRA_ARGS` | — | Extra raw flags passed to `llama-server` |
| `--no-autoload` / `--no-metrics` | `LLAMA_NO_AUTOLOAD` / `LLAMA_NO_METRICS` | `0` | Manual model loading / disable `/metrics` |
| `--no-ui, --no-webui` / `--ui, --webui` | `LLAMA_NO_UI` | `0` | Disable (`1`) or explicitly enable (`0`) the built-in Llama Chat browser UI |
| `--foreground` | `LLAMA_FOREGROUND` | `0` | Attach router to terminal |
| `--hf-token-file <path>` | `HF_TOKEN` / `HF_ENDPOINT` | `$LLAMA_WORKDIR/config/hf_token` | Hugging Face auth and endpoint override |
| `--mmproj` / `--no-mmproj` | — | *(prompt)* | Auto-download (`--mmproj`) or skip (`--no-mmproj`) a repo's projector during `pull`, or force vision ON / text-only OFF during `load` |
| `--mmproj-file <name>` | — | *(auto: F16 > BF16)* | Choose a specific `mmproj-*.gguf` file during `pull` or `vision enable` |
| `-y, --yes` | — | `0` | Skip interactive prompts |
| — | `LLAMA_WORKDIR` | `$HOME/llama-local` | Isolated root directory |

---

## Profiles & Wizard Profile Composer

Run `llm-server profile create` (or wizard option `11`) to build reusable profiles across 5 mobile-wrapped sections: **Context & Batching**, **Reasoning / Thinking**, **Sampling & Style**, **Memory & Lifecycle**, and **Backend & GPU**.

- **Built-in profiles:** `mobile-balanced` *(default)*, `mobile-coding`, `fast-chat`, `deep-thinking`.
- **Router-wide backend keys:** `backend`, `gpu-layers`, `vk-disable-coopmat`, `vk-disable-int-dot`, and `vk-disable-f16` are saved in `config/profiles/*.ini` and emitted only as comments (`# @backend:`, etc.) in `config/models.ini`. Applying a profile that changes them cleanly restarts the router.
- **OpenCL KV safety:** When OpenCL is active, `cache-type-k` and `cache-type-v` are automatically enforced to `f16`.

---

## Reference Device Benchmarks

Measured on a real unrooted Android device using `llm-server bench --mode deep` (`p=256 n=64`, `r=2`, `t=4`) and verified for coherent text output. **Help grow this table!** Run `llm-server bench` on your phone and submit a [Device Benchmark report](../.github/ISSUE_TEMPLATE/device_benchmark.md) or PR.

| Device / SoC | GPU / Driver | Android | Model | CPU `q8_0` (`pp` / `tg`) | Coherent Vulkan (`pp` / `tg`) | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| SM8845 | Adreno (TM) 829 (Vulkan `1.4.295`, 15.35 GiB visible) | Android 17 | `Qwen3.5-4B-Q4_0` | **`25.3` / `13.3` t/s** *(BAL/COD/CHT winner)* | `11.7` / `12.5` t/s (`--vk-disable-int-dot -ub 128 -fa off`) | Vulkan default and `--vk-disable-f16` alone produced gibberish (`átosi!`, `<think>` loops); `--vk-disable-int-dot` fixed output |
| SM8845 | Adreno (TM) 829 (Vulkan `1.4.295`, 15.35 GiB visible) | Android 17 | `gemma-4-E2B-it-Q4_0` | **`73.7` / `21.5` t/s** *(fastest decode + tool calls)* | `67.2` / `17.2` t/s (`--vk-disable-int-dot -ub 128 -fa off`) | Vulkan default and `--vk-disable-f16` alone produced gibberish (`ya $\pi$`, `101010...`); `--vk-disable-int-dot` fixed output |

### Android / Adreno Driver Notes

- **Vulkan integer dot product corruption:** On Adreno 829 (`SM8845`), default Vulkan and `--vk-disable-f16` alone can return corrupted tokens (repeated `<think>`, `101010...`, random symbols). Always pass **`--vk-disable-int-dot`** (`GGML_VK_DISABLE_INTEGER_DOT_PRODUCT=1`) on Vulkan—or use **`--backend cpu`** with `q8_0` KV cache (`-fa on -ctk q8_0 -ctv q8_0`), which was both faster and 100% coherent on this reference device.
- **Persistent GPU flags:** `llama-termux.sh` now reloads `# @backend`, `# @gpu-layers`, and `# @vk-disable-*` metadata from `config/models.ini` `[*]` on plain `start`, `restart`, and `up` (CLI/ENV/`--profile` flags still take precedence).
- **Vulkan (`vulkan-loader-android` + `llama-cpp-backend-vulkan`)** uses `/system/lib64/libvulkan.so` and Android's `sphal` linker namespace—no root needed, no `/vendor/lib64/*.so` copying.
- **Watchdog resets (`ErrorDeviceLost`):** Default `ubatch-size=512` can trip Adreno's `kgsl` watchdog on long submits. Prefer `--ubatch-size 128 --batch-size 256` (applied automatically by `bench`).
- **OpenCL (`opencl-vendor-driver`)** may print `ggml_opencl: platform IDs not available.` on Android 17 because Bionic blocks `dlopen` of `/vendor/lib64/libOpenCL_adreno.so` from the default namespace.
- **Package conflict:** Do **not** install `vulkan-loader-generic` or `mesa-vulkan-icd-freedreno` alongside `vulkan-loader-android`.

---

## Browser Chat UI (Llama Chat)

`llama-server` already bundles **Llama Chat** (no Streamlit, Python wheels, or extra server process needed), served right from the router at `http://127.0.0.1:8080`.

```bash
bash bootstrap.sh chat       # or: llm-server chat  (aliases: ui, open)
```

- **Auto-start prompt:** If the router isn't running yet, `chat` offers to start it and waits for `/health` before opening your browser (pass `-y` to start non-interactively).
- **Model testing:** Switch between downloaded `.gguf` models, chat with streaming output, and verify reasoning/tool responses directly on your phone.
- **API key protection:** If `LLAMA_API_KEY` is configured, `chat` prints a reminder (**never the key itself**) to paste your key into Llama Chat Settings after the page opens.
- **Optional UI defaults:** If `$LLAMA_WORKDIR/config/webui.json` exists and is non-empty, `llama-termux.sh` passes `--ui-config-file` automatically.
- **Headless API-only mode:** Start with `--no-ui` (or `LLAMA_NO_UI=1`) to pass `--no-webui` and disable the browser UI.

---

## Vision and Multimodal Models (`mmproj`)

In `llama.cpp`, vision-capable models (such as **Qwen3.5** and **Gemma 4**) ship their vision encoder as a **separate projector file** (`mmproj-*.gguf`). Without it, Llama Chat reports that the model does not support images.

### Quick Commands

```bash
# Check vision status for all downloaded models (ON / OFF (projector cached) / OFF)
llm-server vision

# Download & link the F16 projector for an existing model (e.g. Qwen3.5 or Gemma 4)
llm-server vision enable Qwen3.5-4B-Q4_0 --repo unsloth/Qwen3.5-4B-GGUF

# Or pull a new model with vision enabled in one step
llm-server pull --repo unsloth/Qwen3.5-4B-GGUF --quant Q4_0 --mmproj

# Toggle vision per load (zero re-downloading!)
llm-server load Qwen3.5-4B-Q4_0 --no-mmproj   # text-only (saves projector RAM)
llm-server load Qwen3.5-4B-Q4_0 --mmproj      # with vision / image upload

# Disable vision (keep projector cached for later, or confirm deletion to free disk)
llm-server vision disable Qwen3.5-4B-Q4_0
```

### Controlling Vision Per Load (RAM Saving)

Whenever a model has a projector on disk (either active as `mmproj = ...` or cached via `# @mmproj: ...` / `$LLAMA_WORKDIR/mmproj/<model-id>-mmproj.gguf`), **`load`** (including wizard option `4`) gives you direct control:

- **Interactive prompt:** After choosing the model profile, `load` asks:
  - `Load vision projector (641.27 MiB) for 'Qwen3.5-4B-Q4_0'? [Y/n]:` when vision is currently **ON**.
  - `Load vision projector (641.27 MiB) for 'Qwen3.5-4B-Q4_0'? [y/N]:` when vision is currently **OFF (cached)**.
- **CLI flags:** Pass `--no-mmproj` to force a text-only load or `--mmproj` to force vision on without interactive prompts.
- **No re-downloading:** Turning vision off moves the path from `mmproj = <path>` to a `# @mmproj: <path>` comment inside `[<model-id>]` in `config/models.ini`. Turning it back on restores `mmproj = <path>` instantly (including custom paths outside `$LLAMA_WORKDIR/mmproj/`).
- **Clean reload:** When the mode changes, `llama-termux.sh` unloads the model if currently active, runs `GET /models?reload=1` (or prompts to restart if the router wasn't started with `--models-preset`), and then loads the model in the requested mode.

### Vision Mode Comparison

| Action | Vision in Llama Chat | Projector on Disk | Extra RAM Used | Re-download Later? |
| :--- | :--- | :--- | :--- | :--- |
| `llm-server load <id> --mmproj` *(or answer `y`)* | Enabled | Kept | Yes (`~641 MiB` Qwen3.5 / `~940 MiB` Gemma 4) | No |
| `llm-server load <id> --no-mmproj` *(or answer `n`)* | Disabled | Kept (`# @mmproj:`) | **No** (text-only) | **No** |
| `llm-server vision disable <id>` *(keep file)* | Disabled | Kept (`# @mmproj:`) | **No** (text-only) | **No** |
| `llm-server vision disable <id>` *(delete file)* | Disabled | Deleted | **No** | Yes |

### Storage, Profiles, and Tuning Notes

- **Isolated storage:** Projectors live in `$LLAMA_WORKDIR/mmproj/<model-id>-mmproj.gguf` (never inside `models/`), so router mode won't list them as standalone chat models.
- **Profile-safe linking:** Both active `mmproj = ...` and cached `# @mmproj: ...` metadata (plus optional `mmproj-offload`, `image-min-tokens`, and `image-max-tokens` keys) are preserved whenever you apply or switch profiles.
- **Projector precision:** Defaults to `mmproj-F16.gguf` (preferred over `BF16` via token-bounded matching, and much smaller than `F32`). Override with `--mmproj-file <name>` if needed.
- **Image token tuning:** `llama.cpp` caps dynamic image resolution by default (e.g., `2116` max tokens on Qwen3.5). You can add `image-min-tokens = 1024` or adjust `image-max-tokens` under `[<model-id>]` in `config/models.ini` for grounding/OCR tasks at the cost of extra memory; PocketCode preserves those keys across profile updates.
- **Mobile RAM note:** The projector loads alongside model weights (`Qwen3.5-4B-Q4_0` `~2.5 GiB` + `mmproj-F16.gguf` `~641 MiB` ≈ `3.1 GiB` before KV cache; `gemma-4-E2B-it-Q4_0` `~2.9 GiB` + `mmproj-F16.gguf` `~940 MiB` ≈ `3.8 GiB`). Keep `--models-max 1` and pass `--no-mmproj` when you only need text/coding.
- **Cleanup on remove:** `llm-server remove <id>` also offers to delete any active or cached projector linked to that model.

---

## Using with Pi Coding Agent

1. **Native router flow:** Inside Pi, run `/login llama.cpp`, enter `http://127.0.0.1:8080`, and switch models with `/llama` and `/model`.
2. **Auto-synced custom provider:** Run `llm-server sync-pi` (or `bash bootstrap.sh llm sync-pi`) to auto-detect whether `pi` lives in Native Termux or PRoot Ubuntu and merge `pi-models-snippet.json` (`llama-local`) into `models.json`. Remembered targets auto-update on future `pull`/`up`/`remove`/`rescan` runs.

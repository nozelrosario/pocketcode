# AI Harnesses

`scripts/setup-dev.sh` supports three AI coding agents across **Native Termux** (Bionic libc) and **PRoot Ubuntu** (glibc). You can install any combination, update them later, or skip existing installs safely.

---

## Which Environment Should Each Harness Use?

| Harness | Recommended Env | Options | Why |
| :--- | :--- | :--- | :--- |
| **Antigravity CLI (`agy`)** | **PRoot Ubuntu** | PRoot, Termux, Both | `agy` ships as a Linux glibc binary, so it runs cleanly inside PRoot Ubuntu (`dev`). Native Termux works only with custom glibc setups. |
| **Claude CLI (`claude`)** | **PRoot Ubuntu** | PRoot | Installed via npm (`@anthropic-ai/claude-code`) with PRoot-safe single-threaded caching. Updates also detect existing native binary installs (`~/.local/share/claude/` / `~/.local/bin/claude`) and run `claude update`. |
| **Pi Coding Agent (`pi`)** | **Native Termux** | Termux, PRoot, Both | Fast startup directly on Termux with native `termux-api` clipboard access and direct access to local `llm-server` (`127.0.0.1:8080`). |

---

## Termux & Android Compatibility Details (Pi)

- **Install flag (`--ignore-scripts`):** Installed globally via `npm install -g --ignore-scripts @earendil-works/pi-coding-agent` so npm skips native `node-gyp` compilation that commonly fails on Android Bionic libc and PRoot.
- **Node.js `>= 22.19.0`:** `setup-dev.sh` checks Node.js in both environments and prompts before upgrading (`nodejs` in Termux, or NodeSource 22.x LTS in PRoot Ubuntu).
- **Search helpers:** Installs `fd` and `ripgrep` (`rg`) when missing. On PRoot Ubuntu, `fdfind` is symlinked to `/usr/local/bin/fd` if `fd` is absent.
- **PRoot npm race workaround:** Inside PRoot Ubuntu (`--link2symlink`), npm installs run with `UV_THREADPOOL_SIZE=1`, `--maxsockets=1`, and an isolated temp `--cache` directory to avoid `ENOENT: syscall rename ... _cacache` errors.
- **Environment-aware `AGENTS.md`:** Optionally scaffolds `${PI_CODING_AGENT_DIR:-~/.pi/agent}/AGENTS.md` with Android/Termux or PRoot Ubuntu paths and helper commands—never overwrites an existing file without confirmation.
- **Clipboard:** Works via `termux-clipboard-get` / `termux-clipboard-set` once `termux-api` and the **Termux:API** app are installed. Note that image clipboard paste (`Ctrl+V`) is not natively supported in Termux.

---

## Authentication & Environment Variables

`setup-dev.sh` audits key references at the end of a run without printing secret values. Configure only the providers you use:

### Antigravity CLI (`agy`)
Log into PRoot Ubuntu (`dev`) and authenticate interactively:
```bash
agy
```
Or, for Gemini API key mode, add to `~/.bashrc` in that environment:
```bash
export GEMINI_API_KEY="your_actual_gemini_api_key_here"
```

### Claude CLI (`claude`)
Inside PRoot Ubuntu (`dev`), add to `~/.bashrc`:
```bash
export ANTHROPIC_API_KEY="your_actual_anthropic_api_key_here"
```

### Pi Coding Agent (`pi`)
Start Pi and authenticate interactively (saved to `${PI_CODING_AGENT_DIR:-~/.pi/agent}/auth.json`):
```bash
pi
# Inside Pi:
/login
```
Or export provider keys in `~/.bashrc` (Termux or PRoot, matching where Pi is installed):
```bash
export ANTHROPIC_API_KEY="your_actual_anthropic_api_key_here"
export GEMINI_API_KEY="your_actual_gemini_api_key_here"
export OPENAI_API_KEY="your_actual_openai_api_key_here"
```

To wire Pi to your offline local `llama.cpp` server instead, see [Using with Pi Coding Agent](local-llm.md#using-with-pi-coding-agent).

For full Pi documentation, see [earendil-works/pi (`packages/coding-agent`)](https://github.com/earendil-works/pi/tree/main/packages/coding-agent).

Reload your shell after editing `~/.bashrc`:
```bash
source ~/.bashrc
```

---

## Re-running `setup-dev.sh` Safely

Running `bash bootstrap.sh env` again is safe:
- Already-installed harnesses default to **`[s]kip`**.
- Choose **`[u]pdate`** to upgrade in place or **`[o]verwrite`** to force reinstall.
- If `~/setup-dev.sh` or `~/dev-start.sh` already exists and differs from the repo copy, you are prompted before overwriting.
- Supports both modern `proot-distro` (`containers/<name>/rootfs` / `list --quiet`) and legacy (`installed-rootfs/<name>`) layouts.

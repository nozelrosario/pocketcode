# Contributing to PocketCode

Thanks for helping make mobile development less painful. Fixes, documentation improvements, and real-device LLM benchmarks are all welcome.

## Ways to Contribute

- **Share phone benchmark results:** Run `llm-server bench` and open a [Device Benchmark report](.github/ISSUE_TEMPLATE/device_benchmark.md) (or submit a PR adding a row to the Reference Devices table in [docs/local-llm.md](docs/local-llm.md)).
- **Improve scripts & Termux compatibility:** Android updates, Termux package bumps, and PRoot quirks shift frequently—reproducible fixes with before/after output are gold.
- **Polish guides:** If you hit a snag setting up a fresh phone, updating [docs/getting-started.md](docs/getting-started.md) or [docs/troubleshooting-and-security.md](docs/troubleshooting-and-security.md) saves the next developer hours.

## Local Checks Before Opening a PR

1. Syntax-check all shell scripts:
   ```bash
   bash -n bootstrap.sh scripts/*.sh
   ```
2. Run `shellcheck` if installed (CI checks `--severity=error`):
   ```bash
   shellcheck --severity=error bootstrap.sh scripts/*.sh
   ```
3. Double-check that your diff contains **no** personal emails, SSH keys, tokens, API keys, or local paths/usernames.
4. Keep scripts safe to re-run (idempotent) and runnable via `bash <script>` on Android `/sdcard` (`noexec`).

## Pull Request Guidelines

- Keep PRs focused on one logical change.
- Test on Termux (and PRoot Ubuntu if touching `setup-dev.sh` or `dev-start.sh`), and note your Android version, Termux source (F-Droid/GitHub), and device SoC when relevant.
- Never silently overwrite user config files (`auth.json`, `AGENTS.md`, `~/dev-start.sh`, `~/setup-dev.sh`, `models.json`).

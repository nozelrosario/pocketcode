# Git & GitHub Profiles

If you keep personal projects, work repos, and client work on the same phone, `scripts/add-git-profile.sh` keeps their Git identity, SSH keys, and GitHub CLI (`gh`) sessions completely isolated—automatically switching based on which folder you're in.

---

## Creating a Profile

```bash
bash bootstrap.sh git personal
# or run the script directly:
bash scripts/add-git-profile.sh work
```

> `add-git-profile.sh` also installs itself as `add-git-profile` in `$PREFIX/bin` (Termux), `/usr/local/bin` (PRoot root), or `~/.local/bin`, so you can run `add-git-profile <name>` later from anywhere.

---

## What the 7-Step Wizard Sets Up

1. **Scoped Workspace Directory:** Creates `/sdcard/Projects/<profile>` (also checks `/projects`, `/storage/self/primary/Projects`, and `~/storage/shared/Projects`).
2. **Author Identity:** Prompts for Git author name (defaults to your global `user.name`) and validates the email format.
3. **Dedicated Ed25519 SSH Keypair:** Generates `~/.ssh/id_ed25519_<profile>` with `chmod 700 ~/.ssh` and `chmod 600` on the private key. Prompts before overwriting an existing key.
4. **GitHub Key Registration & Test:** Displays the `.pub` key, prints GitHub instructions, and runs `ssh -T -i <key> -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new git@github.com` to verify the handshake.
5. **Profile Git Config:** Writes `~/.gitconfig-<profile>` with your `user.name`, `user.email`, and `core.sshCommand = ssh -i ~/.ssh/id_ed25519_<profile> -o IdentitiesOnly=yes`.
6. **Global `~/.gitconfig` Integration:** Adds `safe.directory "*"` (for Android shared-storage UID mismatches) and links your profile via conditional include:
   ```ini
   [includeIf "gitdir:**/work/**"]
       path = ~/.gitconfig-work
   ```
7. **GitHub CLI (`gh`) Multi-Account Routing:**
   - Creates `~/.config/gh-<profile>` and sets `git_protocol ssh`.
   - Installs a dynamic wrapper at `~/.local/bin/gh` that picks `GH_CONFIG_DIR` in this priority order:
     1. Existing `GH_CONFIG_DIR` environment variable
     2. Repo flags/arguments (e.g., `-R owner/repo`, `--repo owner/repo`)
     3. Current repo's `remote.origin.url`
     4. Current working directory (`$PWD`)
   - Adds `~/.local/bin` to `PATH` in `~/.bashrc` and appends a `gh-<profile>` alias to `~/.bash_aliases`.
   - Offers to run `gh auth login --git-protocol ssh` immediately.

---

## Everyday Workflow

```bash
# Move into your work profile folder
cd /sdcard/Projects/work

# Clone a repo — uses your work SSH key automatically
git clone git@github.com:your-work-org/your-repo.git
cd your-repo

# Authenticate GitHub CLI once for this profile (if skipped during setup)
gh auth login

# Both Git and gh now automatically use your 'work' identity
git commit -m "fix: handle mobile layout"
gh issue list
gh pr list

# Call any profile from anywhere using its alias
gh-work issue list -R your-work-org/your-repo
```

---

## Tip: Keep Your Personal Email Out of Public Repos

If you contribute to public repositories and want to keep your personal email private, use your GitHub noreply address when prompted by the wizard (or set it per repo with `git config user.email "<id>+<username>@users.noreply.github.com"`).

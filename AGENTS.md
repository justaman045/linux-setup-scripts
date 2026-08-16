# AGENTS.md

Standalone bash scripts for personal Linux setup: Fedora provisioning (`fedora-setup.sh`), portable Podman managers for n8n (`n8n.sh`) and Hermes (`hermes.sh`), and a distro-agnostic theme pack installer (`theme-install.sh`) with its bundled `themes-and-icons.tar.xz`. No build system, no tests, no CI. Nothing is imported or shared between the scripts; each must remain self-contained.

The directory is a git repo but has zero commits (all files untracked) — don't rely on git history.

`hermes.sh` and `theme-install.sh` are untested, AI-generated additions (as warned in `README.md`); `fedora-setup.sh` and `n8n.sh` are the hand-maintained, known-good ones.

## Environment

- Working directory contains spaces: always quote paths (e.g. `"./fedora-setup.sh"`).
- Scripts are Bash, not POSIX `sh` — they use `declare -a`, `mapfile`, `[[ ]]`, arrays. Run with `bash script.sh` or directly; never `sh`.
- No shellcheck/linter available locally. `./n8n.sh help` / `./hermes.sh help` (or no args) lists subcommands; don't guess flags.

## fedora-setup.sh

Fedora-only system provisioning. High-level gotchas:

- Refuses to run as root (prints an error if run via `sudo`) and requires an interactive TTY (whiptail selection with plain-prompt fallback). It will exit immediately under `sudo` or in non-interactive sessions — do not try to "fix" this.
- Validates the distro via `rpm -E %fedora`; any non-numeric result aborts.
- Component selection is tag-driven via parallel `TAGS`/`LABELS`/`DEFAULTS` arrays (fedora-setup.sh:25-57). Adding a component means adding to all three arrays **and** to `ORDER` (fedora-setup.sh:714) **and** writing an `install_<tag>()` function — selected components are dispatched dynamically via `install_${comp}` (fedora-setup.sh:718).
- A dependency auto-enable loop (fedora-setup.sh:129-148) pulls in rpmfusion/flatpak when components require them (cuda→nvidia→rpmfusion); extend it if a new component has hard prerequisites.
- Runs `sudo dnf` internally (update, rpmfusion, nvidia, virt, etc.); editing this script must not drop the `|| true` guards on intentional best-effort steps (nvidia-powerd, flatpak, bloat removal).
- The `update` step appends idempotent `dnf.conf` options — the `grep -q` guard prevents duplicate keys on re-runs; preserve it.
- `install_zsh` overwrites `~/.zshrc` after a timestamped backup; the heredoc is quoted (`<<'EOF'`) so `$`/backticks are literal — keep it quoted.

## n8n.sh

Portable n8n + Podman manager; all state lives in the directory containing the script (resolved via `readlink -f BASH_SOURCE`, not `$PWD`).

- Never call `podman` directly in this script. Every invocation must go through `podman_local()` (n8n.sh:248), which pins storage to `.podman/` with `--root --runroot --tmpdir`. Bypassing it hits the default Podman store and diverges from the install.
- On first run it creates `.env` (chmod 600) with a random `N8N_ENCRYPTION_KEY`. Config comes from `.env`; if you change defaults also touch `create_env_file`.
- Container recreation is version-gated: `create_container` labels the container with `com.openai.n8n.config-version` and only recreates when it differs from `CONTAINER_CONFIG_VERSION` (n8n.sh:64, 339-349). When changing the `podman_local create` invocation, bump this version.
- Data volume uses `--userns=keep-id:uid=1000,gid=1000` with `:Z,U`; do NOT chmod/chown `data/` — the comment at n8n.sh:152 explains the EACCES history. Only `backups/`, `logs/`, `.podman/` get chmod 700.
- `backup`/`restore` are `tar.gz` archives of the `data/` dir; restore requires the container stopped and makes a `pre_restore_*` safety backup first.
- Destructive subcommands (`reset-data`, `destroy`) require typing `DELETE`; `backup` prompts to stop n8n for a consistent SQLite snapshot. Don't remove these guards.
- Subcommands dispatch in `main` via a `case` (n8n.sh:1273). New subcommands: add a `<verb>_n8n()` function (e.g. `backup_n8n`) and a `case` branch; user-facing text goes in `show_help`.

## hermes.sh

Untested, AI-generated copy of `n8n.sh` adapted for the Hermes agent. Shares the n8n.sh rules (never call `podman` directly — go through `podman_local()` at hermes.sh:224; `.env` config; version-gated recreate via `com.openai.hermes.config-version`; `<verb>_hermes()` functions + `case` dispatch in `main` at hermes.sh:1254; `DELETE` guards on `reset-data`/`destroy`; stop-for-consistent-backup prompt).

Key differences from n8n.sh — keep these in mind when editing:

- Container invocation (hermes.sh:330-341) mirrors the embedded runner in `fedora-setup.sh` `install_hermes`: `gateway run`, `-v data:/opt/data:Z`, `--shm-size=2g`, `--cap-add=SYS_ADMIN`, host `HERMES_PORT` → container `8642`. No `--userns` — the Hermes container runs as root in-container.
- Because data is written as root, `data/` is chmod 777 (with `podman unshare` fallback) — the opposite of n8n's no-chmod rule. `reset_data`/`destroy`/`restore` keep the `rm -rf` → `podman unshare rm -rf` fallback; don't drop it.
- `health`/`wait_for_hermes` treat any HTTP response from `http://127.0.0.1:$HERMES_PORT/` as "up" (no `/healthz` verified); adjust if testing shows the gateway behaves differently.

## theme-install.sh

Distro-agnostic installer for the bundled `themes-and-icons.tar.xz`. No root, no dnf — just `tar` into `$HOME`.

- The tar must stay next to the script (resolved via `readlink -f BASH_SOURCE`); it finds `themes-and-icons.tar.xz` in its own directory.
- Extracts into `~/.icons` and `~/.themes` (tar top-level dirs); backs up existing `~/.icons`/`~/.themes` to timestamped `.backup.<ts>` copies first — mirror the `install_zsh` backup pattern, don't overwrite silently.
- Pack contents: `.icons/` = `McMojave-cursors` + `BigSur-black`/`BigSur-black-dark`, `.themes/` = `Colloid-*` Dracula variants. The dynamic "Installed:" listing reads the tar directly, so it stays correct if the pack changes.
- Syntax-validated and extraction-tested only; untested end-to-end.

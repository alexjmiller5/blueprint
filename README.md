# blueprint

Declarative Mac configuration backup. You describe the files, preference
domains, and scripts that make up your machine's configuration in
`settings.yaml`; blueprint snapshots them into per-module directories,
auto-commits the changes, and (optionally) pushes them to a remote. It can
also run the other direction and restore a machine from those snapshots.

Under the hood it generates one macOS LaunchAgent per module that watches the
configured paths (`WatchPaths`) or runs on a timer (`StartInterval`), so
backups happen automatically the moment a config file changes.

> ## ⚠️ The repo blueprint manages must stay PRIVATE
>
> A blueprint repo is a **live backup of machine state**: shell history
> helpers, SSH config, app databases, browser preferences, TCC permission
> dumps, login items — some of it inevitably sensitive. This repository (the
> tool) is safe to publish; the repository you point the tool at is not.
> Run blueprint in a **private** repo, keep `git_push: false` until that
> remote is private, and never reuse this public repo as your backup target.
> The included `.gitignore` blocks the payload directories (`backup/`,
> `state/`, `workspace/`, `profiles/`) precisely so machine state can never
> land here by accident.

## How it works

```
settings.yaml          blueprint.py                 modules/<name>/
┌─────────────┐        ┌──────────────────┐         ┌──────────────┐
│ watch paths │──────► │ --load-agents:   │         │ backup/      │  ← snapshots
│ copy items  │        │   LaunchAgents   │──dump──►│ profiles/    │  ← per-profile
│ app_name    │        │ --dump/--restore │         │ *.sh / *.py  │  ← module scripts
│ scripts     │        │ auto git commit  │         └──────────────┘
└─────────────┘        └──────────────────┘
```

A module can use any combination of four mechanisms:

1. **`copy`** — explicit file/dir sync (rsync for dirs, copy for files) into
   `modules/<name>/backup/`. Items marked `profile: true` are additionally
   synced to `modules/<name>/profiles/<active_profile>/` and restored from
   there, letting one repo serve multiple machine personalities.
2. **`app_name`** — resolves the app's bundle ID and exports/imports its
   preference domain as an XML plist (`defaults export` / `defaults import`).
3. **`script` / `restore_script`** — a custom script in the module directory
   (or `scripts/`), run with bash or python3 by extension.
4. **`watch` / `interval`** — what triggers the generated LaunchAgent:
   file-change watching (throttled) or a fixed interval in seconds.

## Install

### From source

Requires macOS, [uv](https://docs.astral.sh/uv/), and git.

```bash
git clone <your-private-fork-url> blueprint
cd blueprint
uv sync
uv run blueprint.py --help
```

`blueprint.py` also carries PEP 723 inline metadata, so `uv run blueprint.py`
works even without the project venv.

Some module scripts have extra dependencies: `jq` (openclaw), `duti` + `yq`
(file associations), `psutil` (chrome restore), the 1Password CLI `op`
(openclaw).

### Git push setup (optional)

Only needed with `git_push: true`. Create a dedicated deploy key so the
background agents can push without touching your personal SSH identity:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/blueprint_deploy_key -C "blueprint-automation" -N ""
cat ~/.ssh/blueprint_deploy_key.pub | pbcopy
```

Then in your **private** blueprint repo on GitHub: Settings → Deploy keys →
Add deploy key → paste → check **Allow write access**.

## Usage

`uv run blueprint.py [MODULES] [FLAGS]`

| Flag | Description |
| :--- | :--- |
| `--dump` | **Backup**: syncs System → Repo, then auto-commits (and pushes if `git_push: true`). |
| `--restore` | **Restore**: syncs Repo → System. Overwrites local files! |
| `--load-agents` | Generates and loads LaunchAgents for background watching. |
| `--unload-agents` | Unloads and deletes all blueprint agents from the system. |
| `--all` | Targets all enabled modules in `settings.yaml`. |
| `--no-git` | Skips the auto-commit/push step. |
| `--set-profile MODULE PROFILE` | Switches a module to another profile and restores its files. |

Examples:

```bash
uv run blueprint.py --all --dump              # back up everything
uv run blueprint.py zsh vscode --restore      # restore selected modules
uv run blueprint.py --all --load-agents       # (re)install the watchers
uv run blueprint.py raycast --dump --no-git   # one-off dump, no commit
```

## Configuration reference (`settings.yaml`)

```yaml
defaults:
  throttle: 30              # min seconds between watch-triggered runs
  git_push: false           # auto-push after --dump (needs deploy key)
  backup_dir: "backup"      # snapshot dir name inside each module
  active_profile: "personal"  # default profile for profile: true items
  label_prefix: "local.blueprint"  # reverse-DNS prefix for LaunchAgent labels

modules:
  zsh:
    enabled: true
    watch:                  # paths that trigger an auto-backup on change
      - "~/.zshrc"
    copy:                   # explicit file/dir sync
      - { src: "~/.zshrc" }
      - src: "~/.config/zsh/profile.zsh"
        profile: true       # per-profile item (see --set-profile)

  dock:
    enabled: true
    app_name: "Dock"        # plist export/import via bundle id

  macos_login_items:
    enabled: true
    interval: 3600          # timer-based instead of watch-based
    script: "dump.sh"       # custom dump script
    restore_script: "restore.sh"
```

Per-module keys `throttle` and `active_profile` override the defaults.
Set `label_prefix` to your own reverse-DNS string (e.g.
`com.example.blueprint`); agents are labeled `<label_prefix>.<module>` and log
to `/tmp/<label>.out.log` / `/tmp/<label>.err.log`.

## Bundled modules

Modules that ship with scripts (everything else is pure `copy`/`app_name`
config in `settings.yaml`):

- **homebrew** — `brew bundle` restore from a Brewfile snapshot.
- **vscode** — settings, keybindings, tasks, snippets, extension list.
- **chrome** — per-profile toolbar layout and extension inventory
  (`dump.py`), pinned-state restore (`restore.py`, needs `psutil`).
- **chrome_pwas / manual_apps / macos_login_items** — Markdown/text
  inventories of installed PWAs, non-brew apps, and login items.
- **raycast** — rsync snapshot of Raycast data with caches, telemetry, and
  the encrypted DB excluded.
- **ssh** — snapshots `~/.ssh/config` with every IP address redacted to
  `<REDACTED_IP>`.
- **macos_permissions** — TCC (privacy permissions) database dumped to a
  readable CSV.
- **macos_system_settings / macos_file_associations** — restore-only scripts
  applying `defaults write` settings and `duti` file associations.
- **openclaw** — example of the **secret-map pattern**: `secret-map.json`
  lists jq paths of secrets inside config files; `push.sh` replaces each
  secret with its `op://` 1Password reference before the file enters the
  repo (and greps the result for known token patterns as a tripwire), and
  `restore.sh` resolves the references back via `op read` on the target
  machine. Nothing secret is ever committed — only pointers.

## Helpful commands

```bash
# Tail logs for one agent (label_prefix "local.blueprint")
tail -f /tmp/local.blueprint.zsh.out.log

# Tail logs for all blueprint agents
tail -f /tmp/local.blueprint.*.log

# List all non-Apple launch agents
launchctl list | grep -v "com.apple"
```

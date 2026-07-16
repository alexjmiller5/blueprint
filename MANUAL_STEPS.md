# Manual Setup Steps

Steps that can't (yet) be automated when rebuilding a machine from a
blueprint repo. Adapt to taste — this is a checklist template.

## Restore the modules you'd like to use

- Choose one profile in `settings.yaml` via `defaults.active_profile` before
  running `--restore` (only modules with `profile: true` copy items care).

## System Settings

- Set macOS clipboard history retention: Spotlight settings → Clipboard
  History → 7 days.

## 1Password CLI

- Sign in to the 1Password CLI (required by the openclaw module's restore):

```bash
op signin
```

## 1Password settings

- Manually verify 1Password app settings match the backed-up
  `settings.json` — checksums can prevent the settings from syncing from a
  copied file, so a restore script may not be possible.

## Disable SIP (only if you use yabai)

- See the yabai wiki for the full, current instructions.
- Reboot into recovery mode, open Terminal from the Utilities menu.
- Run `csrutil enable --without fs --without debug --without nvram`, reboot.
- Run `sudo nvram boot-args=-arm64e_preview_abi`, reboot.
- Verify with `csrutil status`.
- Then start the service: `yabai --start-service`.

## Chrome PWAs

- Manually set each PWA to open supported links in Chrome instead of the PWA
  (in each PWA's own settings).

## Extensions without exportable settings

- Some browser extensions can't export their settings. Screenshot or write
  down their configuration and keep it alongside this file.

## Hammerspoon

- Run `hs.ipc.cliInstall("/opt/homebrew")` in the Hammerspoon console to
  install the `hs` command line tool (path assumes a Homebrew install).

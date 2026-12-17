<p align="center"><img src="Resources/logo.png" width="160" alt="claude-profiles logo"></p>

# claude-profiles

Run several Claude desktop accounts side by side on macOS — without paying for a full copy
of the app and its 12 GB VM image per account.

> Unofficial. Not affiliated with or endorsed by Anthropic. Use at your own risk.

## Why

The usual way to run more than one Claude desktop account is to copy `Claude.app` once per
account and start each copy with its own `--user-data-dir`. That works, but every copy costs
about 645 MB, and each account then downloads its own sandbox VM image (about 12 GB).
Four accounts cost roughly 50 GB.

claude-profiles builds the same per-account apps using APFS clones, so the copies share
their data on disk until something changes:

| | Full copies | claude-profiles |
|---|---|---|
| App per profile | ~645 MB | ~0 MB (clone, only the outer app is re-signed) |
| VM image per profile | ~12 GB | ~0 MB (clone of the main app's image) |
| Create a profile | minutes | ~3 seconds |

## Features

- **Profile apps** — `Claude-<profile>.app` in `/Applications`, each with its own bundle ID,
  Dock icon, login and data folder. They start on their own; claude-profiles does not need
  to be running.
- **Shared VM image** — a new profile's VM files are cloned from the main `Claude.app`'s
  image. Existing profiles can be switched to the shared image too.
- **Terminal commands for Claude Code** — one `claude-<profile>` command per profile, each with
  its own `CLAUDE_CONFIG_DIR`, so every account has its own Claude Code login and settings.
  Also available on Linux and Windows (see below).
- **Updates** — after `Claude.app` updates, rebuild the profile apps in one click.
- **Adopts existing profiles** — uses the common layout
  (`~/.claude-profiles/<profile>/…` and `/Applications/Claude-<profile>.app`), so profiles
  made by other launchers show up and can be converted.
- **App and CLI** — the same binary opens a window, or runs commands in a terminal.

## Claude Code profiles on macOS, Linux and Windows

The desktop app part above is macOS only. The Claude Code part also works on its own, on any
OS, with `claude-profile` — a single dependency-free script that gives every account its own
Claude Code login and settings (`CLAUDE_CONFIG_DIR`).

| OS | Shells | Install |
|---|---|---|
| macOS, Linux, WSL | zsh, bash, fish, sh | `sh cli/install.sh` |
| Windows | PowerShell 5.1+ and PowerShell 7 | `powershell -ExecutionPolicy Bypass -File cli\install.ps1` |

```text
claude-profile add work          create a profile
claude-work                      run Claude Code as that profile (sign in once)
claude-profile list              list profiles; * marks the one active in this shell
claude-profile run work -p "…"   run once without the shell command
claude-profile remove work       delete that profile's Claude Code login and settings
```

Profiles live in `~/.claude-profiles/<profile>/claude-code` — the same place the macOS app
uses — so profiles created by either tool show up in both. New profiles appear as
`claude-<profile>` commands in new terminal windows.

On Windows, if PowerShell refuses to run scripts, allow local scripts once with
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

## Requirements (macOS app)

- macOS 14 or later, on an APFS disk (the default)
- `Claude.app` installed in `/Applications`
- Xcode Command Line Tools to build (`xcode-select --install`)

## Install (macOS app)

```bash
git clone https://github.com/DevLab-Technologies/claude-profiles.git
cd claude-profiles
./build.sh --install
```

This installs `/Applications/claude-profiles.app` and links the command-line tool to
`~/.local/bin/claude-profiles`.

## Use

Open **claude-profiles** from Applications, or use the terminal:

```text
claude-profiles list                          profiles, app type and VM sharing state
claude-profiles create "Work"                 create Claude-work.app and the alias claude-work
claude-profiles rebuild <profile>|--all       rebuild apps after Claude.app updates
claude-profiles share-vm <profile>|--all      share the main VM image with a profile
claude-profiles share-vm <profile> --reset-disk
                                              also replace the profile's VM disk (see below)
claude-profiles remove <profile> [--delete-data]
                                              move the app (and its data) to the Trash
claude-profiles aliases --install             add the aliases to ~/.zshrc
```

After `aliases --install`, open a new terminal and run `claude-<profile>`. Sign in once per
alias.

## How it works

**Profile apps.** `Claude.app` is cloned with `clonefile(2)`. In the clone, the bundle ID
becomes `com.anthropic.claudefordesktop-<profile>`, the display name becomes the profile
name, and the main executable is replaced by a small launcher
([`profile-launcher.c`](Sources/profile-launcher.c)) that starts the original executable
with `--user-data-dir=~/.claude-profiles/<profile>/Library/Application Support/Claude`.
Only the outer app and its main executable are re-signed (ad hoc, with the entitlements in
[`profile.entitlements`](Resources/profile.entitlements)). Frameworks and helpers keep their
original signatures, so their files stay shared with `Claude.app`.

**VM image.** The sandbox VM lives in `vm_bundles/claudevm.bundle` inside each data folder.
The kernel, initrd and compressed image are identical for one VM version, so they are
replaced with clones of the main app's files when they match byte for byte. Per-machine
files (machine ID, MAC address, IP, session disk, EFI variables) are never shared.

The 10 GB disk (`rootfs.img`) is written by the VM while it runs, so each profile's disk
slowly differs from the main one. It is shared only when it is still identical, or when you
choose **Reset VM disk** / `--reset-disk`, which replaces it with a clone of the main disk
and discards changes made inside that profile's VM. Clones stay shared until a block is
written, so savings shrink as each VM writes.

`du` counts cloned files at full size. Use free space (`df -h /`) to see the real effect.

## Things to know

- A profile has to be quit before it is rebuilt, removed or has its VM shared.
- Replaced and removed apps go to the Trash. Empty it to get the space back.
- Re-signing changes the app's code signature, so macOS may ask once for keychain access
  ("Claude Safe Storage") after a rebuild. Choose **Always Allow**.
- Ad-hoc signed apps cannot use features tied to Anthropic's developer team ID, such as some
  keychain-backed sign-in options.
- When `Claude.app` updates, existing profile apps keep the old version until rebuilt.
- A seeded VM image is only used if the app accepts it; otherwise the profile downloads its
  own copy, as it would without this tool.

## Uninstall

```bash
rm -rf /Applications/claude-profiles.app ~/.local/bin/claude-profiles
```

Profile apps and their data are left in place. Remove the `claude-profiles` line from
`~/.zshrc` if you installed the aliases.

## License

[MIT](LICENSE)

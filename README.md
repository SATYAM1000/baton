# Baton

Switch between Claude Code accounts without logging out, and pick up any
session from any account.

- **Separate logins.** Each account keeps its own login in the macOS keychain.
- **One shared history.** Sessions, settings, skills, plugins, hooks and commands
  live once in `~/.claude`; every account links to them. Start a session on
  `work`, resume it on `personal`.
- **Menu bar app + CLI.** The app shows every account's login status and expiry;
  the `baton` command does the same from a terminal.
- **Nothing leaves your Mac.** No server, no telemetry. Baton never reads your
  Claude logins; Claude Code keeps them in the keychain. (`baton sync` copies
  MCP server configs, which may hold API keys, between your own accounts'
  private `0600` files.)

## Install

With Homebrew (also puts `baton` on your PATH, and opens without a security prompt):

```sh
brew install --cask SATYAM1000/tap/baton
```

Or download [`Baton.dmg`](https://github.com/SATYAM1000/baton/releases/latest/download/Baton.dmg)
and drag Baton to Applications. Baton is not yet signed with an Apple Developer
ID, so macOS blocks the first launch: open it once, then choose **Open Anyway**
in System Settings → Privacy & Security.

Then **Settings → Command line tool → Install**, which makes plain `claude`
follow the active account. Or, from a clone, without the app:

```sh
bin/baton install      # copies baton + a claude shim to ~/.baton/bin, adds it to PATH
```

Website: <https://satyam1000.github.io/baton/>

## Use

```sh
baton                     # list accounts and their login status
baton add work            # add an account and log in
baton use work            # new sessions use work
baton use                 # move to the next account
baton run personal -r     # one session on personal, resume picker
claude                    # (after install) claude on the active account
BATON_ACCOUNT=work claude # one run on work
baton pass                # hit a limit? continue this folder's last session on the next account
baton pass personal       # …or on a named one
baton usage --enable      # start tracking each account's usage (once)
baton usage               # accounts with their 5-hour and weekly usage
baton sync                # copy MCP servers from main to every account
baton remove work         # log out, move the folder to the Trash
baton doctor              # check the setup
```

## How it works

| Account | Folder | How claude is started |
| --- | --- | --- |
| `main` | `~/.claude` | `CLAUDE_CONFIG_DIR` unset (Claude Code's default) |
| `<name>` | `~/.claude-acc<name>` | `CLAUDE_CONFIG_DIR=~/.claude-acc<name>` |

Claude Code stores one keychain login per config folder, so logins stay apart.
On each launch Baton links these from the account into `~/.claude` (once; any
existing copies are merged in and backed up to `.pre-share-backup-*`):

- folders: `projects file-history plans todos skills plugins agents commands hooks`
- files: `history.jsonl settings.json settings.local.json CLAUDE.md keybindings.json`

Not shared, by design: each account's `.claude.json` (login identity, MCP servers,
per-project trust). `baton sync` copies MCP servers across: it adds only, never
overwrites or removes.

The active account is in `~/.claude-active`. Inside a running session
`BATON_ACCOUNT` is set to that session's account, so a `claude` it starts stays
on the same account even if you switch the active one meanwhile.

### Usage

Claude Code has no command that reports an account's usage; it only tells its
status line command. `baton usage --enable` (or **Settings → Show usage**) makes
Baton that command in `~/.claude/settings.json`. Baton saves the numbers to
`.baton-usage.json` in the account's folder, then runs your own status line
exactly as before. `baton usage --disable` puts your entry back.

So usage is "as of that account's last session", not live: use on claude.ai or
another machine shows up only after the next session here. A window whose reset
time has passed counts as empty. `baton pass` skips accounts known to be full.

## Develop

```sh
tests/run.sh                        # CLI tests: throwaway HOME, fake claude
ARCHS=arm64 scripts/build-app.sh    # dist/Baton.app, ad-hoc signed
open dist/Baton.app
```

Release (needs an Apple Developer ID):

```sh
SIGN_IDENTITY="Developer ID Application: … (TEAMID)" scripts/build-app.sh
SIGN_IDENTITY="…" NOTARY_PROFILE=baton scripts/make-dmg.sh
```

Without a Developer ID both scripts still work; the app is then ad-hoc signed.
Publish `dist/Baton-<version>.dmg` on the GitHub release as `Baton.dmg`, then
update `version` and `sha256` in the cask (github.com/SATYAM1000/homebrew-tap).

Requirements: macOS 13+. The CLI needs only bash 3.2 and `osascript`, both
built into macOS.

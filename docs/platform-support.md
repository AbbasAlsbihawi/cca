# Platform support

[← Back to README](../README.md)

## Status

| Area | macOS | Windows |
|---|---|---|
| CLI: `add`, `login`, `use`, `bind`, `unbind`, `run`, `list`, `remove` | Supported | Supported |
| Backup and restore | Supported | Supported |
| Daily autobackup | Supported (launchd) | Supported (Task Scheduler) |
| Claude app copy per account (`cca app`, `cca open`) | Supported | Supported |
| CCA desktop app | Supported (Apple silicon and Intel) | Supported (x64) |
| CCA desktop app self-update | Supported | Supported |
| Claude in Chrome per account (`cca chrome`) | Supported | Not available |
| Restart after Claude app updates (`cca update`, `cca autoupdate`) | Supported | Not available |
| Terminal sign-in for MCP servers (`cca signin`) and the waiting list in `cca` | Supported | Supported |
| Sign-in link router (`cca router`) | Supported | Not available: the Claude app on Windows reads a `claude://` link only when it starts, so a link cannot reach a copy that is already open ([anthropics/claude-code#31476](https://github.com/anthropics/claude-code/issues/31476)) |
| `cca import` (old name of `restore`) | Supported | Not available |
| Codex CLI profiles (`cca codex`) | Beta | Beta: not yet checked with the real Codex CLI |
| Codex profiles in the CCA desktop app | Beta | Beta: not yet checked on Windows |
| Linux | Not supported | — |

What the statuses mean:

- **Supported:** implemented, covered by the automated tests where they reach, and used on real installs: on macOS by the maintainer, on Windows by contributors (see below).
- **Beta:** implemented and covered by both test suites with a stub `codex`, but new. On macOS it was checked by hand with the Codex CLI that comes with the ChatGPT app (0.166) and two real accounts in Keychain mode: each profile signed in to its own account and showed it masked, two profiles ran at the same time without mixing sessions, a bound folder picked its profile through the wrapper, `remove` deleted only that profile's Keychain entry, and Codex's own `~/.codex` stayed unchanged. Device code sign-in (`--device-auth`) did not complete in that check. On Windows nothing has been run against the real Codex CLI yet, and its Credential Manager store (`--store keyring`) is unverified.
- **Not available:** not implemented on that platform.

## Evidence

The [test workflow](../.github/workflows/test.yml) runs on every push and pull request:

| Job | Runner | What it checks |
|---|---|---|
| `test` | macOS | `zsh -n cca.zsh`; the zsh test suite (`tests/run.sh`), which runs real `cca` commands in a throwaway home folder with a stub `claude` and a stub `codex`; a parse check of every `.ps1` file under PowerShell 7; `node --check` on every desktop app source file |
| `windows-powershell` | Windows | a parse check of every `.ps1` file under Windows PowerShell 5.1; the PowerShell test suite (`tests/run.ps1`), which runs real `cca` commands and the desktop app's PowerShell shim in a throwaway home folder with a stub `claude` and a stub `codex` |

Neither suite signs in to a real Claude or Codex account, starts the real Codex CLI, or starts the real Claude desktop app. The desktop app's own window, menus and updater have no automated tests; they are checked by hand.

Real-install use on Windows: the Windows port itself ([#1](https://github.com/AbbasAlsbihawi/cca/pull/1)) and later Windows fixes to `cca add`, account colours and the login check ([#7](https://github.com/AbbasAlsbihawi/cca/pull/7)) and to the Windows desktop app ([#12](https://github.com/AbbasAlsbihawi/cca/pull/12)) came from contributors who run CCA on Windows.

## Differences between macOS and Windows

| | macOS | Windows |
|---|---|---|
| Shell | zsh | Windows PowerShell 5.1 or PowerShell 7 |
| Shared files | symlinks | symlinks; falls back to junctions (folders) and hard links (files). Turn on Developer Mode for full symlink support. |
| `cca app` launcher | `~/Applications/Claude <Name>.app` | Start menu shortcut `Claude <Name>` |
| Finding the Claude desktop app | `/Applications/Claude.app` | usual install folders under `%LOCALAPPDATA%` or an installed app package; `CCA_CLAUDE_EXE` overrides |
| Removed accounts go to | the Trash | the Recycle Bin |
| Backups | APFS clones | plain copies |
| `cca list` sign-in check | reads `.claude.json` (with jq, or a simpler pattern without it) | reads `.claude.json` and asks `claude auth status` |
| CCA desktop app and the CLI | carries its own `cca.zsh` and updates an unchanged released copy; `install.sh` adds the `cca` command to Terminal | carries its own `cca.ps1` |
| `cca codex add` default login store | the Keychain (`keyring`) | `auth.json` in the profile folder (`file`) |
| `cca codex run` without a profile name | `cca codex run -- <args>` | `cca codex run '--' <args>`: PowerShell drops an unquoted `--` |
| `cca codex remove` while Codex runs | refuses when `lsof` shows a process using the profile folder | asks when any `codex` process runs |

## Known gaps

- Linux is not supported: the script relies on macOS paths and tools.
- The desktop features depend on undocumented Claude desktop app behaviour.
- `cca codex` covers the Codex CLI only, in the terminal and in the CCA desktop app. The ChatGPT desktop app and the Codex IDE extensions keep their own account.
- On Windows, `cca codex` has not been checked with the real Codex CLI yet (see Beta above).
- `cca codex login --device-auth` passes Codex's beta device code sign-in through unchanged; on macOS it did not complete. Sign the browser out of OpenAI and use the normal sign-in instead.

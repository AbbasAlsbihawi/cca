# Architecture

[← Back to README](../README.md)

CCA is a shell script (`cca.zsh` on macOS, `cca.ps1` on Windows) plus an optional Electron app that runs it. It has no server and no background service of its own, apart from the optional scheduled jobs you turn on.

## Accounts are configuration folders

Claude Code keeps its login, settings and conversations in a configuration folder, and reads the folder's location from the `CLAUDE_CONFIG_DIR` environment variable. CCA gives each account its own folder:

```text
~/.claude                         default account (named in ~/.claude-accounts/default-name)
~/.claude-accounts/
├── profiles/
│   ├── personal/                 CLAUDE_CONFIG_DIR for "personal"
│   └── acme/                     CLAUDE_CONFIG_DIR for "acme"
├── desktop/
│   ├── personal/                 Claude desktop app data for "personal"
│   └── acme/
├── bindings                      folder → account
├── default-name                  the default account's name
└── backups/                      snapshots
```

Because each folder has its own login, every account stays signed in. On macOS, Claude Code stores each folder's login in its own keychain entry.

## How `claude` picks an account

Loading CCA defines a `claude` function in your shell. When you run `claude`:

1. If `CLAUDECODE` is set (you are inside a Claude Code session), it runs the real `claude` unchanged, so a nested session keeps the parent's account.
2. Otherwise it resolves the account, first match wins:
   1. the account set with `cca use` in this terminal
   2. the closest folder at or above the current folder that is bound with `cca bind`
   3. the default account
3. It prints `claude account: <name> (<reason>)` to the terminal (unless `CCA_QUIET` is set).
4. It runs the real `claude` with `CLAUDE_CONFIG_DIR` set to the account's folder, or with `CLAUDE_CONFIG_DIR` removed for the default account.

`cca run <name>` skips step 2 and uses the named account.

The function exists only in shells that load CCA. Programs that start the `claude` binary directly do not go through it.

## Bindings

`~/.claude-accounts/bindings` has one line per bound folder: the absolute folder path, a tab, and the account name. On macOS, paths are resolved to their real location (symlinks followed) when you bind. When bound folders are nested, the longest matching path wins, so a client folder inside your work folder can use a different account.

Bindings store names, which is why the default account should be named before you bind anything: renaming it later leaves old bindings pointing at a name that no longer exists, and `claude` then stops with "account '…' does not exist".

## Shared files

These items in `~/.claude` are shared with every account, if they exist:

- `settings.json`
- `CLAUDE.md`
- `skills`
- `plugins`
- `agents`
- `commands`
- `output-styles`
- `keybindings.json`

CCA links each one into every account's folder: a symlink on macOS; a symlink, junction (folders) or hard link (files) on Windows. A plugin or skill installed from one account is therefore available in all of them.

The links are checked each time an account starts (`claude`, `cca run`, `cca open`, `cca add`): a missing link is added, so a file you add to `~/.claude` later reaches every account. **A file an account has of its own is kept and never replaced.**

To give one account its own copy, replace the link with a regular file. For example, on macOS:

```sh
cd ~/.claude-accounts/profiles/acme
ls -l settings.json                       # should show: settings.json -> /Users/you/.claude/settings.json
rm settings.json                          # removes the link only, not your real settings
cp ~/.claude/settings.json settings.json  # now acme has its own copy to edit
```

For a shared folder such as `skills`, remove the link without a trailing slash (`rm skills`). If you later delete the account's own copy, CCA links the shared one again on the next start.

Remember that `settings.json` can hold hooks, permissions and environment variables. While it is shared, those apply to every account.

## What stays separate

Everything Claude Code writes to an account's configuration folder stays with that account, including:

- the login
- conversation transcripts (`projects/`) and memory
- MCP servers added with `claude mcp add` (kept in the account's `.claude.json`)
- connector (MCP) sign-ins

In the Claude desktop app, each copy also keeps its own Chat tab skills and connectors set up on claude.ai, and its own desktop extensions.

## MCP servers for new accounts

When CCA creates an account, it copies the `mcpServers` (and `theme`) from the default account's `~/.claude.json` into the new account's `.claude.json`. If Claude Code wrote the account's `.claude.json` first, without an `mcpServers` key, CCA adds the key on the next `cca login` or `cca open`. An account that already has `mcpServers` keeps what it has. On macOS this needs jq; on Windows PowerShell does it.

The copy includes everything in those server definitions, including any API keys written into them. On macOS the new file is readable only by you.

## Desktop copies

`cca open <name>` starts the installed Claude desktop app with:

- `--user-data-dir=~/.claude-accounts/desktop/<name>`, so Electron keeps that copy's sign-in, settings and data apart
- `CLAUDE_CONFIG_DIR=~/.claude-accounts/profiles/<name>`, so its Code tab uses the account's configuration folder

Before starting it, CCA looks through the running processes for a Claude app started with that `--user-data-dir`. If one is running, it brings that window to the front instead of starting a second copy. The default account's copy is the one started without `--user-data-dir`.

On macOS, `cca app` builds a small AppleScript launcher in `~/Applications` that runs `cca open <name>`. It copies the Claude icon into it, optionally tints the icon with Core Image, and marks the launcher with `Contents/Resources/cca-account` so CCA only ever replaces or removes launchers it made. On Windows, `cca app` makes a Start menu shortcut that runs `cca open <name>` in a hidden PowerShell window.

## The CCA desktop app

The Electron app never reimplements CCA. For each action it runs the CLI as a child process with an argument list, never a shell command string:

- macOS: `zsh -f -c 'source "$CCA_HOME/cca.zsh" && cca "$@"'` with the arguments
- Windows: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File cca-shim.ps1` with the arguments; the shim loads `cca.ps1` and runs one command

It reads `cca list --json` to draw the window. Commands that need the user (`cca add`, `cca login`, MCP sign-in) open in a real terminal window.

## Backups

See [backup-restore.md](backup-restore.md).

## Codex CLI profiles (beta)

The OpenAI Codex CLI keeps its login, configuration and sessions in one home folder, `~/.codex`, and reads another location from the `CODEX_HOME` environment variable. `cca codex` uses the same idea as the Claude side: one home folder per profile.

```text
~/.codex                          Codex's own default; CCA never reads or changes it
~/.claude-accounts/codex/         made by the first `cca codex add` (or `wrapper on`)
├── homes/
│   ├── work/                     CODEX_HOME for "work"
│   └── personal/                 CODEX_HOME for "personal"
├── bindings                      folder → Codex profile (separate from Claude's)
├── default-name                  the Codex default profile
├── wrapper                       present while the codex wrapper is on
└── .login.lock                   present while a `cca codex login` runs
```

- **Codex owns each home folder.** `cca codex add` writes only `config.toml`, with the line that picks the login store. Codex writes everything else there: the login (an `auth.json`, or a Keychain or Credential Manager entry kept for that folder), sessions, logs and caches. CCA learns the sign-in state from the exit code of `codex login status` and the masked account from Codex's app-server; it never opens those files.
- **Which profile runs.** The order is in the [CLI reference](cli-reference.md#how-codex-picks-a-profile). Unlike the Claude wrapper, which replaces an exported `CLAUDE_CONFIG_DIR`, the Codex wrapper leaves an exported `CODEX_HOME` alone, so a `codex` started inside a Codex session stays on that session's profile.
- **One environment per call.** Each codex that CCA starts gets the profile's `CODEX_HOME` (or none) and loses the variables that would bypass the profile's login. zsh does this per call with `env -u`; PowerShell sets the process variables around the call and puts them back. Nothing is exported into your shell. In PowerShell, the checks CCA makes on its own (`login status`, the sign-out before `remove`, the account lookup) run as separate processes, so they never change `$LASTEXITCODE`.
- **Bindings.** The Codex bindings file has the same format and uses the same matching code as Claude's bindings file (`_cca_bound` in `cca.zsh`, `Get-CcaBound` in `cca.ps1`).
- **Socket path guard.** Codex opens a socket at `<home>/ipc/ipc.sock`, and macOS limits socket paths to 104 bytes, so `cca codex add` refuses a profile whose socket path would pass 100 bytes.
- **Real paths.** On macOS the profile path is resolved to its real location (symlinks followed) when it is used, because Codex keys a Keychain login to the real path. A signed-in home folder is never moved: `remove` signs the profile out before it moves the folder to the Trash.
- **Sign-ins one at a time.** Every browser sign-in uses the same local callback port, so `cca codex login` holds `.login.lock` while it runs. A lock left by a shell that is gone is taken over.
- **The wrapper is opt-in.** The `codex` function is defined only while `~/.claude-accounts/codex/wrapper` exists, so the installed `codex` stays untouched for anyone who does not turn it on.
- **Kept out of the rest of CCA.** `cca backup` does not copy Codex profiles, `cca list --json` and the CCA desktop app do not show them, and a CCA version without `cca codex` ignores the `codex` folder.

## File layout

### macOS

| Path | What it is |
|---|---|
| `~/.claude-accounts/cca.zsh` | The script, copied there by `install.sh` or by the desktop app |
| `~/.claude-accounts/cca.zsh.app-sha256` | The SHA-256 of the copy the desktop app wrote last |
| `~/.claude-accounts/cca.zsh.bak-<version>` | A released copy the desktop app replaced |
| `~/.claude-accounts/default-name` | The default account's name |
| `~/.claude-accounts/bindings` | Folder bindings |
| `~/.claude-accounts/profiles/<name>/` | Each account's configuration folder |
| `~/.claude-accounts/desktop/<name>/` | Each Claude app copy's data folder |
| `~/.claude-accounts/chrome-profiles` | The Chrome profile linked to each account |
| `~/.claude-accounts/chrome-profiles-seen` | Chrome's profile list as CCA last read it, for the desktop app |
| `~/.claude-accounts/backups/` | Backup snapshots, `backup.log` and `autobackup.log` |
| `~/.claude-accounts/app-state` | The Claude version and open copies `cca update` saw last |
| `~/.claude-accounts/autoupdate.log` | The autoupdate log |
| `~/.claude-accounts/codex/homes/<name>/` | Each Codex profile's home folder (`CODEX_HOME`) |
| `~/.claude-accounts/codex/bindings`, `default-name` | Codex folder bindings and the Codex default |
| `~/.claude-accounts/codex/wrapper`, `.login.lock` | Present while the `codex` wrapper is on, and while a `cca codex login` runs |
| `~/Applications/Claude <Name>.app` | Launchers made by `cca app` |
| `~/Library/LaunchAgents/dev.cca.backup.plist` | The daily backup job, while autobackup is on |
| `~/Library/LaunchAgents/dev.cca.update.plist` | The autoupdate job, while autoupdate is on |
| `~/.zshrc` | One line that loads `cca.zsh` |

### Windows

| Path | What it is |
|---|---|
| `~\.claude-accounts\cca.ps1` | The script |
| `~\.claude-accounts\default-name`, `bindings` | Same as on macOS |
| `~\.claude-accounts\profiles\<name>\` | Each account's configuration folder |
| `~\.claude-accounts\desktop\<name>\` | Each Claude app copy's data folder |
| `~\.claude-accounts\colors\<name>.txt`, `icons\<name>.ico` | Each account's colour and tinted icon |
| `~\.claude-accounts\backups\` | Backup snapshots and `backup.log` |
| `~\.claude-accounts\codex\` | Codex profiles, as on macOS |
| Start menu `Programs\cca\Claude <Name>.lnk` | Launchers made by `cca app` |
| Task Scheduler task `cca-backup` | The daily backup job, while autobackup is on |
| PowerShell profile(s) | One line that loads `cca.ps1` |

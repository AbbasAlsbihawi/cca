# CLI reference

[← Back to README](../README.md)

Every command below works on macOS (`cca.zsh`) and Windows (`cca.ps1`) unless it says otherwise. Run `cca help` for the built-in summary.

- [How `claude` picks an account](#how-claude-picks-an-account)
- [Account names](#account-names)
- [Accounts](#accounts): `cca`, `list`, `add`, `login`, `remove`
- [Choosing an account](#choosing-an-account): `use`, `bind`, `unbind`, `run`
- [Claude desktop app](#claude-desktop-app): `app`, `open`, `update`, `autoupdate`
- [Claude in Chrome](#claude-in-chrome): `chrome`
- [Backups](#backups): `backup`, `restore`, `autobackup`, `import`
- [Codex CLI profiles (beta)](#codex-cli-profiles-beta): `codex list`, `add`, `login`, `status`, `use`, `bind`, `unbind`, `default`, `run`, `logout`, `remove`, `wrapper`
- [Version](#version): `version`
- [Environment variables](#environment-variables)

## How `claude` picks an account

CCA replaces the `claude` command in your shell with a small function. Each time you run `claude`, the first match wins:

1. `cca use <name>` in this terminal
2. a folder bound with `cca bind`: the closest bound folder at or above the current folder
3. the default account (`~/.claude`)

The function then runs the real `claude` with that account's configuration folder. It prints a dim line such as `claude account: personal (folder /Users/you/code/personal)` first; set `CCA_QUIET=1` to hide it.

Inside a Claude Code session (when `CLAUDECODE` is set), `claude` keeps the account of that session.

The wrapper exists only in shells that load CCA: interactive zsh on macOS, and PowerShell with the profile line on Windows. A program that starts the `claude` binary directly does not see `cca use` or folder bindings. Use `cca run <name>` there, or set `CLAUDE_CONFIG_DIR` yourself.

## Account names

Names use lowercase letters, digits, `-` and `_`, and start with a letter or digit: `work`, `personal`, `client-acme`, `acme_2`. The default account's name is the content of `~/.claude-accounts/default-name`, or `default` when that file does not exist.

## Accounts

### `cca` (or `cca status`)

Shows the account used in the current folder and why, every account with its email and organization, and every bound folder. The account used here is marked with `*`.

```text
Here: personal  (folder /Users/you/projects/side-project)

Accounts:
  work           you@company.example  (Company)
* personal       you@example.com

Folders:
  /Users/you/projects/side-project -> personal
```

### `cca list [--json]` (or `cca ls`)

Lists the accounts with their emails. An account that is not signed in shows `not logged in`. On macOS, emails are read with jq; without jq, CCA reads them with a simpler pattern, and a login it cannot read shows as `login unknown (install jq)`. On Windows, `cca list` also asks Claude Code (`claude auth status`) whether each account is really signed in.

`--json` prints one JSON object for scripts and the desktop app: a `version` number, the default account name, the available icon colours, whether autobackup and autoupdate are on, the backup snapshots, the Chrome profiles (macOS) and, for each account, its name, email, organization, sign-in state, colour, launcher, linked Chrome profile, whether its Claude app copy is running, and its bound folders. `loggedIn` is `true`, `false`, or `null` when CCA cannot tell. The `version` field changes if the format does.

### `cca add <name> [options]`

Creates an account and starts the sign-in in your browser.

```sh
cca add personal
cca add personal --email you@example.com   # fill in the email on the sign-in page
cca add acme --sso                         # force the SSO sign-in flow
```

Options are passed to `claude auth login`, so any option your Claude Code version accepts works. `--email` and `--sso` are the common ones.

`cca add` creates `~/.claude-accounts/profiles/<name>`, links the [shared files](architecture.md#shared-files) into it, copies the default account's MCP servers and theme into it (macOS needs jq), and signs in. It fails if the account already exists; use `cca login` for that.

If the browser is already signed in to another Claude account, switch accounts there or use a private window.

### `cca login <name> [options]`

Signs an existing account in again, for example when the login expired or the wrong account was used. It takes the same options as `cca add`. While [autobackup](#cca-autobackup-onoffstatus) is on, it takes a backup first.

### `cca remove <name>` (or `cca rm`)

Logs the account out, drops its folder bindings and Chrome profile link, and moves its configuration folder, desktop data and launcher to the Trash (the Recycle Bin on Windows), so it can be undone. While autobackup is on, it takes a backup first.

Quit that account's Claude app copy first; `cca remove` refuses while it is open. For the default account, only the login and the launcher go; `~/.claude` and its settings stay.

## Choosing an account

### `cca use <name>`

Uses an account in this terminal only, until you close it or stop:

```sh
cca use personal    # this terminal now uses personal
cca use             # show what this terminal uses
cca use -           # stop; follow folder bindings again (cca use off does the same)
```

`cca use` wins over folder bindings.

### `cca bind <name> [folder]`

Makes a folder and all its subfolders use an account. The folder defaults to the current one.

```sh
cca bind personal                    # the current folder
cca bind acme ~/clients/acme         # another folder
```

Binding a folder again replaces its old binding. When folders are nested, the closest bound folder wins. Bindings are saved in `~/.claude-accounts/bindings`.

### `cca unbind [folder]`

Removes the binding on exactly this folder (default: the current one). If the folder only inherits a binding from a parent, `cca unbind` says which folder to unbind instead.

### `cca run <name> [claude arguments]`

Runs `claude` once with an account, whatever the bindings say. Everything after the name goes to `claude`:

```sh
cca run personal
cca run acme --continue
```

`cca run` also works where the `claude` wrapper is not loaded, which makes it the way to use a specific account from scripts.

### `cca signin <name>` (macOS and Windows)

Opens `claude` in the terminal with an account, after listing the MCP servers that last asked that account to sign in. Type `/mcp`, pick the server and sign in, then `/exit`. A terminal sign-in returns to `localhost`, so it cannot land in another account's Claude app copy. Chats already open in the app see the new sign-in in a new chat. It refuses to run outside a terminal.

`cca` on its own also lists, per account, the MCP servers waiting for a sign-in, as Claude last saw them.

## Claude desktop app

See [desktop.md](desktop.md) for how these fit together.

### `cca app <name> [color]`

Makes a launcher that opens the Claude desktop app for one account:

- **macOS:** `~/Applications/Claude <Name>.app`, with the Claude icon. Drag it to the Dock.
- **Windows:** a Start menu shortcut, `Claude <Name>`.

Colours: `red`, `orange`, `yellow`, `green`, `teal`, `blue`, `purple`, `pink`, `gray`.

```sh
cca app personal            # plain Claude icon
cca app personal purple     # tinted icon
cca app personal            # later: keeps the saved colour
```

An unknown colour is an error and changes nothing. If the icon cannot be tinted, you get a warning and the plain icon. On macOS, `cca app` refuses to replace an app with the same name that it did not make. If the account does not exist yet, `cca app` creates its folder without signing in.

### `cca open <name>`

Opens the Claude desktop app for an account, or brings its window to the front if it is already open. It never starts a second copy on the same data folder. For the default account it opens the normal Claude app.

On macOS, bringing a window forward uses System Events; allow it once when macOS asks.

### `cca update` (macOS)

Quits every open Claude app copy, as Cmd+Q does, and opens it again, so each one runs the version installed in `/Applications/Claude.app`. If work is running, Claude may ask before quitting. This command restarts Claude app copies; it does **not** update CCA itself (see [Installation](installation.md#update-the-cli)).

### `cca autoupdate on|off|status` (macOS)

`on` adds a launchd job that runs once a minute and whenever `/Applications` changes. After the Claude app updates, it restarts every copy that was open, reopens copies that closed for the update, and closes the default copy that the Claude updater opened in their place. The log is `~/.claude-accounts/autoupdate.log`. `off` removes the job; `status` shows whether it is on and the installed Claude version.

### `cca router on|off|status` (macOS)

macOS only. On Windows, `cca router` fails with a message that points to `cca signin <name>`: the Claude app on Windows reads a `claude://` link only when it starts, so a link cannot reach a copy that is already open ([anthropics/claude-code#31476](https://github.com/anthropics/claude-code/issues/31476)).

macOS hands every `claude://` link to one running copy of Claude.app, the one it picks. With a copy open per account, an MCP sign-in started in one copy can come back to another and stay stuck on "Complete sign-in in your browser".

- `on` makes `~/Applications/Claude Link Router.app` the opener of `claude://` links. Each link goes to the copy you used last (the one in front of the other copies); when no copy is visible it asks which account. If `cca.zsh` cannot be loaded, the link goes to Claude.app as before. Every Claude copy claims `claude://` links again when it starts, so `on` also adds a launchd job (`dev.cca.router`) that gives them back to the router when macOS's link settings change, and every 2 minutes.
- `off` removes the job, makes Claude.app the opener again, and moves the router app to the Trash. If macOS does not give the links back to Claude, the router is kept and `off` says so.
- `status` shows which app opens `claude://` links and the last links routed.

The log is `~/.claude-accounts/router.log` (mode 600). It keeps only the start of each link, such as `claude://claude.ai/mcp-auth-callback`, never the sign-in code. `cca signin` does the same job without changing anything.

## Claude in Chrome

### `cca chrome [<name> [<profile>|--unlink]]` (macOS)

The Claude in Chrome extension signs in once per Chrome profile, so each account can have a profile of its own.

```sh
cca chrome                    # list Chrome's profiles and the accounts linked to each
cca chrome acme Work          # link acme to the profile Chrome shows as "Work"
cca chrome acme "Profile 3"   # or use the profile's folder name
cca chrome acme               # open Chrome in acme's profile
cca chrome acme --unlink      # drop the link
```

Needs jq and Google Chrome in `/Applications`. Details: [desktop.md](desktop.md#claude-in-chrome-per-account).

## Backups

See [backup-restore.md](backup-restore.md) for what is saved and how restore decides what to copy.

### `cca backup [--quiet|list]`

```sh
cca backup            # take a snapshot now
cca backup --quiet    # the same, without the summary line
cca backup list       # snapshot names, newest first
```

### `cca restore <name> [snapshot] [-n|--dry-run] [--account <uuid>]`

Brings an account's conversations back from the newest snapshot that has the account, or from the snapshot you name. It never overwrites a file. Quit that account's Claude app copy first.

```sh
cca restore personal
cca restore personal 2026-05-01_130000
cca restore personal --dry-run            # show what would be copied; change nothing
cca restore personal --account <uuid>     # say which Claude account its sessions belong to
```

The options work the same on macOS and Windows and can come in any order. `--account` needs a value; a value that is not a plain account ID is ignored.

### `cca autobackup on|off|status`

A daily backup at 13:00. A missed run happens at the next wake (macOS) or the next start (Windows). macOS uses a launchd job (`~/Library/LaunchAgents/dev.cca.backup.plist`); Windows uses a Task Scheduler task named `cca-backup`.

### `cca import` (macOS)

The older name of `cca restore`. On Windows it prints that it is not available; use `cca restore`.

## Codex CLI profiles (beta)

`cca codex` keeps several OpenAI Codex CLI accounts apart, the way CCA does for Claude accounts. Each profile is a Codex home folder of its own (`CODEX_HOME`), in `~/.claude-accounts/codex/homes/<name>`. Codex signs in, keeps the login and signs out by itself; CCA never opens Codex's login files, the macOS Keychain, the Windows Credential Manager or `~/.codex`.

It covers the Codex CLI only: the ChatGPT desktop app and the Codex IDE extensions keep their own account. It is beta on both platforms; see [Platform support](platform-support.md).

```sh
cca codex add work              # create the profile (no sign-in yet)
cca codex login work            # sign in with Codex's own login
cca codex bind work ~/work      # codex in ~/work and its subfolders uses "work"
cca codex wrapper on            # make plain `codex` follow profiles (off by default)
```

### How `codex` picks a profile

With the wrapper on, and for `cca codex run` without a name, the first match wins:

1. `CODEX_HOME` already set in the environment: CCA leaves it alone and codex runs exactly as you started it. A `codex` started inside a Codex session stays on that session's profile this way.
2. `cca codex use <name>` in this terminal
3. a folder bound with `cca codex bind`: the closest bound folder at or above the current folder
4. the Codex default (`cca codex default <name>`)
5. none: codex runs with `CODEX_HOME` unset, so it uses its own `~/.codex`

The wrapper prints a dim line such as `codex profile: work (folder /Users/you/work)` first; set `CCA_QUIET=1` to hide it. Codex bindings and the Codex default are separate from Claude's: binding a folder for Claude does not change which Codex profile runs there, and the other way round.

A Codex tool shell sets `CODEX_THREAD_ID`. When `codex` runs in one that did not pass `CODEX_HOME` on, CCA warns that the running session's profile is unknown, then follows the order above.

Every codex that CCA starts for a profile runs without these variables, because they would bypass or move the profile's own login and state: `CODEX_SQLITE_HOME`, `CODEX_API_KEY`, `CODEX_ACCESS_TOKEN`, `OPENAI_FEDERATION_RULE_ID`, `OPENAI_IDENTITY_TOKEN_FILE` and `OPENAI_WORKLOAD_IDENTITY_CONTEXT`. `OPENAI_API_KEY` and other `OPENAI_*` variables pass through, and `cca codex status` names them. Nothing is exported into your shell.

### Profile names

The same rules as [account names](#account-names), with at most 32 characters. `cca codex add` also refuses a profile whose folder would be too deep for Codex: the path `<profile folder>/ipc/ipc.sock` has to stay within 100 bytes, because macOS limits socket paths to 104. The message says how long a name can be in that folder. When even a one-letter name would not fit, it says to set `CCA_HOME` to a shorter folder instead.

### `cca codex [list] [--json]` (or `cca codex ls`)

Lists the profiles with their login store and sign-in state, the folders bound to each, the Codex default and whether the wrapper is on. The profile used here is marked with `*`. The sign-in state comes from the exit code of `codex login status`; without codex it shows `login unknown (codex not found)`.

```text
* work           keyring  signed in  /Users/you/work
  personal       keyring  signed out
Default: work. Wrapper: off.
```

`--json` prints one JSON object for scripts: `version` (1), `root`, `codexFound`, `default`, `wrapper`, and `profiles`, each with `name`, `home`, `store`, `loggedIn` (`true`, `false`, or `null` when codex is not found), `isDefault` and `folders`. It holds no email and no token. `cca list --json` is unchanged and does not list Codex profiles.

### `cca codex add <name> [--store keyring|file|auto]`

Creates the profile folder with a `config.toml` that holds one line, `cli_auth_credentials_store = "<store>"`; Codex owns the rest of the folder. It does not sign in, and it fails if the profile exists. On macOS the folder is readable only by you.

- `keyring`: the macOS Keychain or the Windows Credential Manager. The default on macOS.
- `file`: `auth.json` in the profile folder. The default on Windows, until the Credential Manager has been checked with Codex there.
- `auto`: Codex decides.

### `cca codex login <name> [--device-auth]`

Runs `codex login` for the profile, then prints the account it signed in, masked:

```text
Codex profile 'work' is signed in as: y***@company.example (plus)
If that is the wrong account: cca codex logout work, then sign in again.
```

The browser tab Codex opens uses the account that browser is signed in to, so check the masked address. For a second account, sign that browser out of OpenAI first, then sign in with the other account. Only one `cca codex login` runs at a time, because every browser sign-in uses the same local callback port. It refuses to run inside a Codex sandbox.

`--device-auth` passes Codex's device code sign-in through: you enter a one-time code on a web page instead of returning to a local callback. Codex marks it beta, and it must be turned on for the account in ChatGPT, under Settings → Security → "Enable Codex Device Code Authorization". In the macOS check with Codex CLI 0.166 it never completed, even with that setting on, and timed out after 15 minutes.

### `cca codex status [<name>] [--json]`

Shows the profile used here (or the one you name) and why, its folder, its login store, and its sign-in state with the masked account. The account comes from Codex's own app-server (`account/read`, without a token refresh); if Codex does not answer within 10 seconds, the account shows as not named. `status` also lists the folders every profile reads alike (`~/.agents/skills`, and `/etc/codex` on macOS) and the `OPENAI_*` variables in this terminal that Codex will see, since Codex may use a key instead of the profile's sign-in.

A profile that `cca codex use`, a binding or the default still names after its folder was deleted shows as missing, not as signed out. For `~/.codex` and for a `CODEX_HOME` you set yourself, `status` only says which one applies and does not start Codex: even `codex login status` writes into the folder it checks.

`--json` prints `version`, `name`, `reason`, `home`, `homeMissing`, `store`, `loggedIn`, `account` (masked, or `null`), `codexFound`, `sharedRoots` and `env`.

### `cca codex use <name>`

```sh
cca codex use work      # this terminal now uses work
cca codex use           # show what this terminal uses
cca codex use --clear   # stop (cca codex use - and cca codex use off do the same)
```

### `cca codex bind <name> [folder]` and `cca codex unbind [folder]`

The same rules as [`cca bind`](#cca-bind-name-folder) and [`cca unbind`](#cca-unbind-folder), in a file of their own: `~/.claude-accounts/codex/bindings`.

### `cca codex default [<name>|--clear]`

Shows, sets or clears the profile used outside bound folders (`~/.claude-accounts/codex/default-name`). With no default, codex uses its own `~/.codex` there.

### `cca codex run [<name>] [-- codex arguments]`

Runs codex once with a profile, whether or not the wrapper is on. Without a name, it uses the profile that applies here.

```sh
cca codex run work -- exec "summarize this repository"
cca codex run -- --version        # the profile used here (zsh)
cca codex run '--' --version      # the same in PowerShell
```

PowerShell drops an unquoted `--` before CCA sees it, so there the `--` that stands for "no name" has to be quoted. After a name, `--` is optional.

### `cca codex logout <name>`

Runs `codex logout` for the profile.

### `cca codex remove <name>` (or `cca codex rm`)

Signs the profile out with Codex, which deletes its `auth.json` or its Keychain or Credential Manager entry. Then it checks that the profile is signed out, moves its folder to the Trash (the Recycle Bin on Windows), and drops its bindings and the Codex default if it was the default. Nothing is deleted outright.

It refuses while Codex is using the folder: on macOS it checks with `lsof`; on Windows, where that cannot be told, it asks when any `codex` process runs. It also refuses when codex is not found (it could not sign out first) and inside a Codex sandbox.

Before you delete `~/.claude-accounts/codex` by hand, sign every profile out (`cca codex logout <name>`); otherwise a login kept in the Keychain or the Credential Manager stays behind.

### `cca codex wrapper on|off|status`

`on` makes plain `codex` a shell function that picks the profile, in this shell and in new terminals. It warns when `codex` is already an alias or a function of yours. `off` removes it; terminals that are already open keep it until they restart. The wrapper is off by default, so `codex` stays the installed program for anyone who did not ask for it.

### Exit codes

`0` on success and `1` for a usage or validation error. `127` means codex was not found, the code a shell uses for a missing command, so a script can tell it from Codex's own exit code `2` for bad arguments. `cca codex run`, `login`, `logout` and the wrapper pass Codex's own exit code through.

## Version

### `cca version` (or `cca --version`)

Prints the installed version, for example `cca 0.1.12`. It works without jq, without a network connection and outside the repository. The version comes from `desktop/package.json`; see [Development](development.md#releasing).

## Environment variables

| Variable | Platform | Purpose |
|---|---|---|
| `CCA_QUIET` | both | Set to any value to hide the `claude account: ...` line. |
| `CCA_BACKUP_KEEP` | both | How many snapshots to keep (default 30). |
| `CCA_ACCOUNT` | both | The account `cca use` sets. When it is in the environment before the shell starts, that shell uses the account, unless `cca use` picks another; the desktop app's *New Terminal* works this way. On Windows, `cca.ps1` takes it over when it loads and removes it from the environment; the desktop app's terminal loads `cca.ps1` itself when the PowerShell profile does not. A name that is not an account makes `claude` stop with an error. |
| `CCA_CLAUDE_EXE` | Windows | Path to the Claude desktop app's `Claude.exe`, when it is not in a usual install folder. |
| `CCA_HOME` | both | Where CCA keeps its data (default `~/.claude-accounts`). |
| `CCA_CODEX_ACCOUNT` | both | The Codex profile `cca codex use` sets for this terminal. When it is in the environment, that profile is used, as with `cca codex use`. |
| `CCA_CODEX_BIN` | both | Path to the codex program, when it is not the `codex` on `PATH`. |

Mainly for tests and unusual setups:

| Variable | Platform | Default |
|---|---|---|
| `CCA_CLAUDE_APP` | macOS | `/Applications/Claude.app` |
| `CCA_MAIN_DIR` | both | `~/.claude` |
| `CCA_MAIN_JSON` | both | `~/.claude.json` |
| `CCA_MAIN_APP_DATA` | both | `~/Library/Application Support/Claude` (macOS), `%APPDATA%\Claude` (Windows) |
| `CCA_LAUNCH_AGENTS` | macOS | `~/Library/LaunchAgents` |
| `CCA_CHROME_APP` | macOS | `/Applications/Google Chrome.app` |
| `CCA_CHROME_DATA` | macOS | `~/Library/Application Support/Google/Chrome` |
| `CCA_LAUNCHERS` | Windows | the Start menu `Programs\cca` folder |
| `CCA_TRASH` | both | unset: removals go to the Trash or Recycle Bin; set: to this folder instead |

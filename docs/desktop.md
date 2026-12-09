# Desktop

[← Back to README](../README.md)

CCA works with the Claude desktop app in two separate ways:

1. **[A Claude app copy per account](#claude-app-copy-per-account).** The CLI starts the official Claude desktop app once per account, each with its own data folder, so every account stays signed in to the app at the same time.
2. **[The CCA desktop app](#the-cca-desktop-app).** CCA's own desktop app, which runs the CLI for you with buttons.

> The desktop features rely on undocumented behaviour of the Claude desktop app (its `--user-data-dir` option and its use of `CLAUDE_CONFIG_DIR`). They may break after a Claude app update.

## Claude app copy per account

```sh
cca app personal            # make a launcher
cca app personal purple     # with a purple icon
cca open personal           # open it from the terminal
```

On macOS, `cca app personal` makes `~/Applications/Claude Personal.app`. Drag it to the Dock. Clicking it opens that account's copy of the Claude app, or brings it to the front; it never starts a second copy on the same data. On Windows it makes a Start menu shortcut, `Claude Personal` (see [Windows notes](#windows-notes)).

Each copy runs the one installed Claude app with:

- its own data folder: `~/.claude-accounts/desktop/<name>`
- the account's configuration folder for its Code tab: `~/.claude-accounts/profiles/<name>`

The default account's copy is the normal Claude app, with its usual data folder.

macOS asks once whether the launcher may control System Events. Allow it: the launcher uses it to bring the right window forward.

### First sign-in

The sign-in link returns to the app through `claude://`. If two copies are open, the link can reach the wrong one. So for the first sign-in of a new copy:

1. Quit every Claude window (Cmd+Q).
2. Open only the new copy, and sign in.
3. Reopen the others.

### Connectors (MCP servers)

Connectors sign in the same way, and each account keeps its own connector sign-ins. To sign one in while other copies stay open, use the terminal, which returns to `localhost` instead of `claude://`:

```sh
cca run personal
```

Then type `/mcp`, pick the server and sign in. The account's Claude app uses it from its next conversation. In the CCA desktop app, **MCP servers → Sign In…** does the same: it opens a terminal with Claude on that account at its `/mcp` list.

### What each copy keeps separate

- Chat tab: skills and connectors set up on claude.ai, and desktop extensions, are per copy.
- Code tab: uses the account's configuration folder, so it shares `settings.json`, `CLAUDE.md`, skills and plugins with the other accounts (see [Shared files](architecture.md#shared-files)) and keeps its own sessions and MCP sign-ins.
- Chats in the Chat tab are stored by Anthropic for the signed-in account, not by CCA.

## Claude app updates (macOS)

Every copy runs the one `/Applications/Claude.app`, which updates itself. Copies that are open during an update keep the old version until they restart, and the Claude updater reopens only the default account's copy, even when another copy installed the update.

```sh
cca update            # restart every open copy once, now
cca autoupdate on     # do it automatically after each Claude app update
```

`cca autoupdate on` adds a launchd job that checks once a minute and whenever `/Applications` changes. After an update it:

- quits each copy that was open, as Cmd+Q does, and opens it again on the new version. If work is running, Claude may ask first.
- reopens the copy that closed to install the update, and closes the default copy that the updater opened in its place.

macOS may ask once for permission to control Claude. Allow it, or the copies cannot be restarted. The log is `~/.claude-accounts/autoupdate.log`. `cca autoupdate off` turns it off.

These commands restart the Claude app. They do not update CCA; see [Installation](installation.md#update-the-cli).

## Claude in Chrome per account

*macOS only.* The Claude in Chrome extension signs in once per Chrome profile, and a profile holds one Claude account at a time. So give each account a Chrome profile of its own:

```sh
cca chrome                  # list Chrome's profiles and the accounts linked to them
cca chrome acme Work        # link an account to a profile: the name Chrome shows, or its folder ("Profile 3")
cca chrome acme             # open Chrome in that profile
cca chrome acme --unlink    # drop the link
```

Sign in to the extension once in each profile, with the account linked to it. After that, `cca chrome <name>` opens Chrome with the extension already on that account. Removing an account drops its link too.

- Links are kept in `~/.claude-accounts/chrome-profiles` and saved with each backup.
- CCA only reads Chrome's list of profiles. It changes nothing in Chrome or in the extension.
- If the linked profile no longer exists, `cca chrome <name>` refuses instead of opening an empty new profile.
- Needs jq and Google Chrome in `/Applications`.

macOS lets Terminal read Chrome's profile list but not the desktop app. So each time CCA reads it (`install.sh`, `cca chrome`), it keeps a copy in `~/.claude-accounts/chrome-profiles-seen`, and the CCA desktop app uses that copy. After you add a Chrome profile, run `cca chrome` once in Terminal so the app sees it.

## The CCA desktop app

On macOS:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/screenshots/desktop-dark.png">
  <img src="../assets/screenshots/desktop.png" alt="CCA desktop app running on macOS">
</picture>

On Windows 11:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/screenshots/desktop-windows-dark.png">
  <img src="../assets/screenshots/desktop-windows.png" alt="CCA desktop app running on Windows 11">
</picture>

### Install

Download it from [GitHub Releases](https://github.com/AbbasAlsbihawi/cca/releases/latest):

| Platform | File |
|---|---|
| macOS, Apple silicon | `CCA-<version>-arm64-mac.dmg` |
| macOS, Intel | `CCA-<version>-x64-mac.dmg` |
| Windows, x64 | `CCA-Setup-<version>.exe` |

Releases before 0.2.0 called the app "Claude Accounts" and named their files `ClaudeAccounts-…`. An older copy updates itself to CCA. On a Mac it keeps the folder name `Claude Accounts.app`, and on Windows the program file stays `Claude Accounts.exe` for now. On Windows the "Claude Accounts" shortcuts become one "CCA" shortcut each. Your accounts and settings in `~/.claude-accounts` are not affected.

Neither build is signed with a paid developer certificate, so macOS and Windows warn the first time you open it. The steps are under [First launch](#first-launch).

On macOS, the app carries its own copy of `cca.zsh` and keeps `~/.claude-accounts/cca.zsh` current each time it starts:

- When there is none, it puts its copy there.
- When the installed copy is older and is one the app wrote, or an unchanged copy of a CCA release, it replaces it. It first keeps a released copy as `cca.zsh.bak-<version>`.
- It never replaces a newer copy, a link, or a copy you changed. When such a copy is older than the app's, the General page says so; run `./install.sh` to update it.

When the app installed or updated the file, the General page says so under CCA. The app does not change `~/.zshrc`: run `./install.sh` once for the `cca` command in Terminal, and so the app can see your Chrome profiles.

On Windows, the app puts its own copy of `cca.ps1` in `~\.claude-accounts` when none is there, and its terminal for an account loads it. Run `.\install.ps1` as well if you want the `cca` command in every PowerShell window.

### First launch

Download CCA only from the project's [GitHub Releases](https://github.com/AbbasAlsbihawi/cca/releases/latest) page. The warnings below appear because the builds are not signed. Allowing the app is a security exception that you approve yourself; it does not mean Apple or Microsoft checked it.

**macOS**

1. Open the `.dmg` and drag **CCA** into **Applications** in Finder. Always start it from Applications: a copy that runs from the disk image, or from a folder it cannot write to, cannot update itself.
2. Open CCA. macOS says it cannot verify the app and does not open it. Close the warning with **Done**.
3. Open **System Settings → Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to the line about CCA. Apple shows this button for about an hour after the blocked attempt; if it is gone, open CCA again first.
4. Enter your login password. CCA opens.

You do this once. Later launches open normally, and so do updates that CCA installs itself.

**Windows**

1. Run `CCA-Setup-<version>.exe`. Microsoft Defender SmartScreen usually says "Windows protected your PC" and shows *Unknown publisher*. Click **More info**, then **Run anyway**. Whether SmartScreen appears depends on your Windows settings and on the file's reputation, so you may not see it.

   ![SmartScreen says Windows protected your PC, with a More info link and a Don't run button.](../assets/screenshots/first-launch/windows-1-smartscreen.png)

   ![After More info, SmartScreen shows CCA-Setup-0.2.0.exe from Unknown publisher, with a Run anyway button.](../assets/screenshots/first-launch/windows-2-run-anyway.png)

2. On **Choose Installation Options**, keep **Only for me** (the default). It installs in your user folder and normally does not need administrator approval.
   **Anyone who uses this computer** installs in `C:\Program Files`. Windows then asks for administrator approval (a UAC prompt) when you install, and again for every update.

   ![CCA Setup, Choose Installation Options, with Only for me selected.](../assets/screenshots/first-launch/windows-3-install-options.png)

3. Click **Finish** with **Run CCA** checked.

Installing over an older "Claude Accounts" works the same way: the installer finds the existing copy and upgrades it in place.

### What it does

The window is laid out like macOS System Settings: your accounts are in the sidebar, and each one has its own page. For each account you can:

- open its Claude app copy, or make the launcher (**Make App**, **Remake App**)
- pick a colour for its icon
- open a terminal that uses the account
- log in again (**Log In Again…**)
- sign in to its MCP servers, in a terminal (**MCP servers → Sign In…**)
- pick its Chrome profile and open Chrome there (macOS)
- bind and unbind folders
- restore conversations, with a preview first
- remove the account, after a confirmation

Add an account with **+** under the list; the sign-in runs in a terminal window. The **General** page at the bottom of the sidebar (*Settings…*, ⌘, on macOS) holds everything that applies to all accounts:

- take a backup now, turn the daily backup on or off, and see the latest backup
- see the app's version and update status, with a progress bar while an update downloads; **Check Now** checks right away
- on macOS: turn Claude app autoupdate on or off, and **Restart Claude…**, which quits and reopens every open copy as `cca update` does. A restart also gives an account the default account's MCP servers if it has none yet.

If a command fails, a banner says so. **Show Activity** lists every command the window ran, with its output.

Closing the window keeps the app running in the menu bar (macOS) or the tray (Windows). That menu lists your accounts (click one to open its Claude app), per-account actions (*Open*, *New Terminal*, *Make app*), *Backup now*, *Open window* and *Quit*. Codex profiles are not in this menu.

### Codex profiles (beta)

When the `cca` CLI has `cca codex` (0.3.0 or later; the Windows app carries its own), the sidebar has a **Codex** section under your Claude accounts. It lists your [Codex CLI profiles](cli-reference.md#codex-cli-profiles-beta), and each profile has a page where you can:

- see whether it is signed in, and its account, masked (for example `a***@example.com (plus)`)
- sign in, or sign in again, in a terminal (**Sign In…**). The browser tab uses the ChatGPT account that browser is signed in to, so for another account sign that browser out first, or open the link Codex prints in a private window.
- make it the Codex default, or stop using it as the default
- open a terminal in which plain `codex` uses the profile, even with the `codex` wrapper off (**Open Terminal**). The terminal sets `CODEX_HOME` and drops the same variables `cca codex run` drops.
- bind and unbind folders
- remove it, after a confirmation. It is signed out first, and its folder goes to the Trash (the Recycle Bin on Windows).

Add a profile with **+** under the list, then **Codex Profile…**. The **General** page has a **Codex** group with the switch for the `codex` wrapper (**Plain codex uses the right profile**) and whether the Codex CLI was found.

- Each read of the profiles runs `codex login status` once per profile. So the window reads them when it gains focus, after each Codex action, and every 60 seconds while it has focus; never while it is hidden. It asks for the masked account only while that profile's page is open.
- On macOS, an app opened from Finder does not see a `codex` installed through nvm, volta or a custom npm folder. When the list says Codex was not found, CCA asks your login shell once (`zsh -l -i -c 'whence -p codex'`, at most 5 seconds) and passes what it finds to `cca` as `CCA_CODEX_BIN`. **Check Again** on the General page asks again.
- With a `cca` older than 0.3.0 on macOS, the Codex section stays hidden and the General page says to update cca.
- On Windows the section is labelled Beta until it has been checked there. Removing a profile is refused while any `codex` process runs; quit Codex first.
- The app never opens Codex's login files, the Keychain, the Credential Manager or `~/.codex`.

An example on Windows 11, with example accounts: add an account, open an account's page, and open a terminal that uses it.

![The Add Account sheet, with the name client and the email alex@client.example.](../assets/screenshots/walkthrough/windows-1-add-account.png)

![The page of the account acme, with Open Terminal and its bound folder.](../assets/screenshots/walkthrough/windows-2-account-detail.png)

![The terminal from Open Terminal says it now uses acme, and claude reports the account acme.](../assets/screenshots/walkthrough/windows-3-terminal.png)

### Updates

The app checks GitHub Releases for a newer version about 15 seconds after it starts, and then every 4 hours. **Check Now** on the General page, or *Check for Updates…* in the app menu, checks right away.

- **macOS:** the app downloads the release zip for its architecture and replaces its own bundle. When the new release uses the same Electron version, it downloads a small update-only zip (about 1 MB) instead of the full app. A cut-off download picks up where it stopped, up to five tries.
  When the update is ready, CCA asks: **Install and restart** quits CCA, replaces it and opens it again; after **Later**, CCA asks again the next time it starts, or when you click **Check Now**. An upgraded copy keeps the folder name `Claude Accounts.app`.
  If CCA says it is running from a disk image, or that it cannot update itself in a folder that is not writable, quit it, drag it into Applications with Finder, open it from there, and click **Check Now**.
- **Windows:** the app uses electron-updater. When an update has downloaded, CCA asks:
  - **Restart now** closes CCA and runs the installer. It shows a progress page and a Finish page; click **Finish** with **Run CCA** checked to start the new version.
  - **Later** installs the update silently the next time you quit CCA. CCA does not start again by itself; open it from the Start menu.
  - An update keeps the install type you chose (only for you, or everyone). If CCA is installed for everyone, Windows asks for administrator approval on each update. If nobody approves it, the update is skipped and the current version keeps working.

A check that fails because of the connection runs again 10 minutes later.

### How it talks to the CLI

The app runs the `cca` CLI for every action, so the terminal and the app always agree. On macOS it runs `~/.claude-accounts/cca.zsh` with zsh; on Windows it runs `cca.ps1` through a small PowerShell script. Arguments are passed as an argument list, never as a shell command string. The app reads `cca list --json` to draw its window. Commands that need input, such as `cca add` and `cca login`, open in a real terminal window.

For Codex profiles it reads `cca codex list --json` and `cca codex status <name> --json`, and runs only `cca codex add`, `bind`, `unbind`, `default`, `wrapper on|off` and `remove`, each with its arguments checked first. `cca codex login` opens in a terminal window.

## Windows notes

- `cca app <name> [color]` makes a Start menu shortcut in `Programs\cca`. With a colour, the shortcut gets a tinted Claude icon, and the CCA desktop app shows the colour as a dot next to the account. Windows may still show the plain Claude icon on a running window in the taskbar.
- `cca open <name>` starts the Claude desktop app with its own `--user-data-dir`. CCA looks for the app in the usual install folders under `%LOCALAPPDATA%` and in installed app packages. If it is elsewhere, set `CCA_CLAUDE_EXE` to its `Claude.exe`.
- `cca chrome`, `cca update` and `cca autoupdate` are not available on Windows.

## Limitations

- Depends on undocumented Claude desktop app behaviour; a Claude app update can break it.
- First sign-in of each copy needs the other copies closed (the `claude://` link).
- The desktop builds are unsigned, so the operating system warns on first launch ([steps](#first-launch)).

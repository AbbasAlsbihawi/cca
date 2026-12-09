# Changelog

All notable changes to CCA are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow the tags in this repository.

Each entry is taken from the Git tags, the GitHub release notes and the merged pull requests. Dates are the GitHub release dates (UTC). One version number, 0.1.7, was never tagged or released; see [0.1.7](#017---not-released).

## [Unreleased]

## [0.5.0] - 2026-12-10

### Added

- macOS desktop app: it carries its own `cca.zsh` and keeps `~/.claude-accounts/cca.zsh` current. It installs it when there is none, and after an app update it replaces an older copy that it wrote, or that is an unchanged copy of a CCA release (keeping that one as `cca.zsh.bak-<version>`). It never replaces a newer copy, a link or a copy you changed. The General page says what it did. `install.sh` is still needed for the `cca` command in Terminal.

### Changed

- `cca codex add`: when a profile's folder would be too deep for Codex, the message now says the longest name that fits there. When even a one-letter name would not fit, it says to set `CCA_HOME` to a shorter folder, instead of asking for a shorter name.

## [0.4.0] - 2026-12-05

### Added

- Desktop app (macOS, and Windows as beta): a **Codex** section in the sidebar lists the `cca codex` profiles. Each profile's page shows its sign-in state and its account (masked), signs it in in a terminal, makes it the Codex default, binds folders, opens a terminal in which plain `codex` uses it, and removes it after a confirmation. **+** under the sidebar adds a Claude account or a Codex profile. The General page turns the `codex` wrapper on or off and says whether the Codex CLI was found.
- The window reads `cca codex list --json` when it gains focus, after each Codex action and every 60 seconds while it has focus, never on the 5-second Claude timer, because each read runs `codex login status` once per profile. It asks for the masked account only while a profile's page is open.
- macOS: when the Codex CLI is not on the app's PATH (an app opened from Finder does not see nvm or a custom npm folder), the app asks the login shell once where `codex` is and passes it to `cca` as `CCA_CODEX_BIN`. With a `cca` older than 0.3.0, the Codex section stays hidden and the General page says to update cca.

### Changed

- Tests: unit tests for the Codex parts of the desktop app (which commands the window may run, the profile terminal, the sign-in watch, the read timer). CI now runs every file in `desktop/test`.

## [0.3.0] - 2026-12-04

### Added

- macOS and Windows (beta): `cca codex` keeps several OpenAI Codex CLI accounts apart, with one Codex home folder (`CODEX_HOME`) per profile in `~/.claude-accounts/codex/homes/<name>`. The commands are `list [--json]`, `add [--store keyring|file|auto]`, `login [--device-auth]`, `status [--json]`, `use`, `bind`, `unbind`, `default`, `run`, `logout`, `remove` and `wrapper on|off|status`. Which profile `codex` uses: a `CODEX_HOME` already set, then `cca codex use`, then a folder binding, then the Codex default, then Codex's own `~/.codex`.
- Codex signs in, keeps the login and signs out by itself. CCA never opens Codex's login files, the Keychain, the Windows Credential Manager or `~/.codex`; it reads the sign-in state from the exit code of `codex login status` and shows the account only masked, as Codex's app-server reports it. `cca codex login` runs one sign-in at a time and prints which account it got.
- Every codex that CCA starts for a profile runs without the variables that would bypass the profile's login (`CODEX_API_KEY`, `CODEX_ACCESS_TOKEN`, `CODEX_SQLITE_HOME` and the OpenAI workload identity variables). `OPENAI_API_KEY` passes through, and `cca codex status` names it.
- The `codex` wrapper is off until `cca codex wrapper on`. `cca codex remove` signs a profile out before moving its folder to the Trash or Recycle Bin. Exit code 127 means codex was not found.
- Codex profiles stay out of backups, `cca list --json` and the CCA desktop app. The ChatGPT desktop app and the Codex IDE extensions are not covered. Windows is beta until it has been checked with the real Codex CLI.

### Changed

- Tests: both suites cover `cca codex` with a stub `codex` and drop every inherited `CODEX_*` and `OPENAI_*` variable before the first test. The codex tests keep their home in a short throwaway folder (under `/tmp`, or at the drive root on Windows), because `cca codex add` refuses socket paths over 100 bytes.

### Fixed

- macOS: the Add Account sheet now checks the account name as Windows does (lowercase letters, digits, `-` and `_`) and shows the rule, so a name like "Max App" no longer opens Terminal only to be refused by `cca add`.

## [0.2.1] - 2026-11-18

### Added

- macOS: `cca router on|off|status`, an opt-in fix for MCP sign-ins that land in the wrong Claude app copy. A small app becomes the opener of `claude://` links and hands each one to the copy used last, or asks which account; a launchd job (`dev.cca.router`) gives the links back to it when a Claude copy claims them on start. `off` undoes all of it. The log never keeps sign-in codes.
- macOS and Windows: `cca signin <name>` signs in an account's MCP servers from the terminal, and `cca` lists the MCP servers waiting for a sign-in in each account.
- Windows: `cca router` is macOS only and says so; the Claude app on Windows reads a `claude://` link only when it starts, so a router cannot hand it to an open copy.
- `uninstall.sh` removes the sign-in router and its job and gives `claude://` links back to Claude.
- Screenshots of the desktop app on macOS, light and dark, in the README and the desktop app docs.

## [0.2.0] - 2026-11-16

Published on 2026-11-16, first as a pre-release for Windows x64; the macOS files were added and it became the latest release later the same day.

### Added

- `cca version` and `cca --version` on macOS and Windows. The version comes from `desktop/package.json`; `npm version` writes it into `cca.zsh` and `cca.ps1`, and CI fails if they differ.
- Windows: `cca restore` takes `--dry-run` (`-n`) and `--account <uuid>`, as on macOS. A dry run creates, copies and moves nothing.
- Documentation for the public launch: a new README, guides under `docs/`, a contribution guide (`CONTRIBUTING.md`), a security policy (`SECURITY.md`), issue forms, a pull request template and this changelog.
- Desktop app docs: first-launch steps for the unsigned builds (macOS *Open Anyway*, Windows SmartScreen), and what each update prompt does.
- Images in the README and the desktop app docs (`assets/`): the icon in the README header, a terminal demo, the desktop app on Windows 11, its first launch on Windows and an account walkthrough, plus a social preview image. All of them show example data only. macOS screenshots are not included yet.

### Changed

- The desktop app is now called CCA: `CCA.app` on macOS, and the display name CCA on Windows, where the program file stays `Claude Accounts.exe` for now. Release files are named `CCA-…`. The app keeps its identifier (`dev.cca.accounts`) and its data folder, so copies of 0.1.x update to it; an updated Mac keeps the folder name `Claude Accounts.app`.
- `uninstall.sh` removes the desktop app under either name. `publish.sh` can publish full zips only (`NO_UPDATE_ZIP=1`).
- The project is presented as CCA, a multi-account manager for Claude Code and the Claude desktop app. The repository and the `cca` command keep their names.
- The desktop app's package description matches the CCA name.
- CI: unit tests for the desktop app: the updater's release file choice (including the rules of the installed 0.1.12 updater), the data folder, and the Windows installer's update mode.
- CI: the workflow token is read-only; CI also syntax-checks `install.sh` and `uninstall.sh` and checks the CLI versions against `desktop/package.json`.
- Tests: both suites start from a clean environment, keep every file inside the temporary folder, and stub LaunchServices, the process list, `open` and `launchctl`; `uninstall.sh` is now tested in a throwaway folder.
- The app icon is new original artwork: three account cards on teal. The old icon was built from an Apple SF Symbol, which Apple does not allow in app icons.

### Fixed

- Windows: the desktop app's terminal for an account (**Open Terminal**, and *New Terminal* in the tray menu) now uses that account. It loads `cca.ps1` itself; before, without `install.ps1` the window did not load CCA, and `claude` there used the default account.
- Windows: an update started with **Restart now** no longer shows the installer's *Choose Installation Options* page. It keeps the existing install (only for you, or for everyone); before, it could move a per-user copy to `C:\Program Files` behind an administrator prompt.
- macOS: `uninstall.sh` also removes the autoupdate job; before, it kept running every minute after an uninstall.
- Windows: the desktop app's *New Terminal* opens PowerShell on the chosen account. `cca.ps1` now takes `CCA_ACCOUNT` from the environment unless `cca use` picked another account.
- macOS: without jq, `cca list` and `cca list --json` read account emails with a simpler pattern, and show a login they cannot read as unknown instead of "not logged in".
- `cca help` calls the desktop app "the desktop app", not "the Mac app".
- `cca restore --account` without a value is an error instead of being ignored (macOS).

## [0.1.12] - 2026-11-05

### Changed

- `cca login` and `cca remove` take a backup first only while autobackup is on, so `cca autobackup off` stops every automatic snapshot ([#19](https://github.com/AbbasAlsbihawi/cca/pull/19)).

### Fixed

- `cca chrome` works from the desktop app, where macOS blocks access to Chrome's folder: CCA keeps a copy of Chrome's profile list each time it reads it from Terminal ([#18](https://github.com/AbbasAlsbihawi/cca/pull/18)).

## [0.1.11] - 2026-11-03

### Added

- Desktop app: **Check Now** for updates ([#17](https://github.com/AbbasAlsbihawi/cca/pull/17)).

### Fixed

- Desktop app: an interrupted update download is retried ([#17](https://github.com/AbbasAlsbihawi/cca/pull/17)).
- `cca`: after CCA is updated, a new command works on the first call in an open terminal ([#17](https://github.com/AbbasAlsbihawi/cca/pull/17)).

## [0.1.10] - 2026-11-03

### Added

- `cca chrome`: a Chrome profile per account, for Claude in Chrome (macOS) ([#14](https://github.com/AbbasAlsbihawi/cca/pull/14)).

### Changed

- Desktop app (macOS): updates download only the app code when the Electron version is unchanged ([#16](https://github.com/AbbasAlsbihawi/cca/pull/16)).
- Desktop app (macOS): the build keeps only the English language files ([#15](https://github.com/AbbasAlsbihawi/cca/pull/15)).

## [0.1.9] - 2026-11-03

### Changed

- Desktop app: a window laid out like macOS System Settings ([#13](https://github.com/AbbasAlsbihawi/cca/pull/13)).

## [0.1.8] - 2026-11-02

### Added

- Desktop app: progress while an update downloads ([#11](https://github.com/AbbasAlsbihawi/cca/pull/11)). This change was prepared as 0.1.7.
- Windows desktop app: installs its own copy of `cca.ps1`, and reports a failed load ([#12](https://github.com/AbbasAlsbihawi/cca/pull/12), by [mustafaa960](https://github.com/mustafaa960)).

## 0.1.7 - Not released

The version number 0.1.7 was set in [#11](https://github.com/AbbasAlsbihawi/cca/pull/11), but no tag or GitHub release was made for it. Its changes shipped in 0.1.8.

## [0.1.6] - 2026-11-02

### Added

- Desktop app: sign in to an account's MCP servers, and restart Claude app copies ([#10](https://github.com/AbbasAlsbihawi/cca/pull/10)).

## [0.1.5] - 2026-11-01

### Added

- Connector (MCP) sign-ins per account; restarting Claude app copies after a Claude app update (`cca update`, `cca autoupdate`); shared links kept current as files are added to `~/.claude` ([#8](https://github.com/AbbasAlsbihawi/cca/pull/8)).
- Desktop app: an Autoupdate switch next to Autobackup (macOS) ([#9](https://github.com/AbbasAlsbihawi/cca/pull/9)).

## [0.1.4] - 2026-10-25

### Added

- Windows: account colours, with a saved colour and a tinted launcher icon ([#7](https://github.com/AbbasAlsbihawi/cca/pull/7), by [AhmedAbasss](https://github.com/AhmedAbasss)).
- Tests: which exit code wins, with a stub `claude` ([#6](https://github.com/AbbasAlsbihawi/cca/pull/6)).

### Fixed

- Windows: Add and Log in again; a failed start is reported; account names are checked; the login check asks Claude Code for the real state; a signed-out `claude`'s exit code no longer becomes CCA's ([#7](https://github.com/AbbasAlsbihawi/cca/pull/7), by [AhmedAbasss](https://github.com/AhmedAbasss)).

## [0.1.3] - 2026-10-23

### Fixed

- macOS: the desktop app is signed ad-hoc. Before this, macOS treated downloaded copies of 0.1.0 to 0.1.2 as damaged.

## [0.1.2] - 2026-10-23

### Added

- CI: every `.ps1` file is parsed under PowerShell 7 and Windows PowerShell 5.1 ([#4](https://github.com/AbbasAlsbihawi/cca/pull/4)).
- Tests: `cca.ps1`'s commands run on Windows in CI, not just parsed ([#5](https://github.com/AbbasAlsbihawi/cca/pull/5)).

### Changed

- Desktop app: the updater's state is shown as a sentence.

## [0.1.1] - 2026-10-23

### Fixed

- PowerShell: a failed `cca` command exits non-zero ([#3](https://github.com/AbbasAlsbihawi/cca/pull/3)).
- Desktop app: a missing latest release is no longer reported as a GitHub outage.

## [0.1.0] - 2026-10-23

First release.

### Added

- `cca`: switch Claude accounts in Claude Code and the Claude desktop app, with folder bindings, per-terminal accounts and a Claude app launcher per account with an optional icon colour.
- `cca remove`, and automatic reload of CCA in open terminals after an update.
- Backups: `cca backup`, `cca restore` (which absorbed the earlier `cca import`) and a daily autobackup.
- Windows PowerShell port: `cca.ps1`, `install.ps1` and `uninstall.ps1` ([#1](https://github.com/AbbasAlsbihawi/cca/pull/1), by [AhmedAbasss](https://github.com/AhmedAbasss)).
- Claude Accounts: one desktop app for macOS and Windows, with automatic updates ([#2](https://github.com/AbbasAlsbihawi/cca/pull/2)).

[Unreleased]: https://github.com/AbbasAlsbihawi/cca/compare/v0.5.0...HEAD
[0.5.0]: https://github.com/AbbasAlsbihawi/cca/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/AbbasAlsbihawi/cca/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/AbbasAlsbihawi/cca/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/AbbasAlsbihawi/cca/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.12...v0.2.0
[0.1.12]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.11...v0.1.12
[0.1.11]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.10...v0.1.11
[0.1.10]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.9...v0.1.10
[0.1.9]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.8...v0.1.9
[0.1.8]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.6...v0.1.8
[0.1.6]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/AbbasAlsbihawi/cca/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/AbbasAlsbihawi/cca/releases/tag/v0.1.0

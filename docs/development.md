# Development

[← Back to README](../README.md)

How to contribute, coding guidelines and pull request rules: [CONTRIBUTING.md](../CONTRIBUTING.md).

## Repository layout

| Path | What it is |
|---|---|
| `cca.zsh` | The macOS CLI |
| `cca.ps1` | The Windows CLI (Windows PowerShell 5.1 and PowerShell 7) |
| `install.sh`, `uninstall.sh` | macOS installer and uninstaller |
| `install.ps1`, `uninstall.ps1` | Windows installer and uninstaller |
| `tests/run.sh` | zsh test suite |
| `tests/run.ps1` | PowerShell test suite (Windows only) |
| `tests/parse-ps1.ps1` | Parse check of every `.ps1` file |
| `desktop/` | The CCA desktop app (Electron) |
| `.github/workflows/test.yml` | CI |

## Tests

```sh
zsh tests/run.sh
```

The zsh suite restarts itself in a clean environment (only `PATH`, `TMPDIR` and the locale come through), runs every test in a throwaway folder inside `TMPDIR` with a stub `claude`, and puts safety stubs for `ps`, `open` and `launchctl` first on the `PATH`, so it never touches your real accounts, processes or launchd jobs. It stops before running anything if a path would still point outside the throwaway folder. The PowerShell suite drops every inherited `CCA_*` variable and `CLAUDE_CONFIG_DIR` before its first test. Both suites also drop every `CODEX_*` and `OPENAI_*` variable and test `cca codex` with a stub `codex`; no test starts the real Codex CLI. Those tests keep their home folder in a short throwaway folder under `/tmp` (at the drive root on Windows), because `cca codex add` refuses socket paths over 100 bytes, and remove it when they finish.

On Windows:

```powershell
powershell -NoProfile -File tests\run.ps1
.\tests\parse-ps1.ps1
```

Keep `cca.ps1` and the PowerShell tests to Windows PowerShell 5.1 syntax.

CI runs both suites on every push and pull request; see [Platform support → Evidence](platform-support.md#evidence).

## Desktop app

The app needs Node.js 22 (see `.nvmrc`).

```sh
cd desktop
npm install
npm start        # or: npm run dev
```

On macOS the app runs `$CCA_HOME/cca.zsh` (`~/.claude-accounts/cca.zsh` by default). A packaged app installs or updates that file at start (see [the desktop app](desktop.md#install)); a run from source does so only when `CCA_HOME` is set, and then with the repo's `cca.zsh`. So install the CLI first, or try the app against a throwaway home: `CCA_HOME=/tmp/cca-try npm start`.

## Releasing

For maintainers. Releases are built and published from a local machine; there is no CI release job.

```sh
cd desktop && npm install
npm version patch --no-git-tag-version
npm run dist:all
npm run release
```

`desktop/package.json` holds the one CCA version. `npm version` runs `scripts/sync-version.js` as its `version` script, which writes the same version into `cca.zsh` and `cca.ps1`, so `cca --version` always matches the release. CI runs `node desktop/scripts/sync-version.js --check` and fails if they differ; `npm run sync:version` fixes a mismatch by hand.

The macOS app replaces an installed `cca.zsh` only when it is byte for byte a released copy, and `desktop/main/cli-releases.json` lists them: each release version with the SHA-256 of its `cca.zsh`. After you publish a release, add it:

```sh
git show v0.5.0:cca.zsh | shasum -a 256
```

A unit test (`desktop/test/cli-install.test.js`) fails once `desktop/package.json` moves past a released version that is not in the list.

To publish a version whose installer has not been tried on its own platform yet, add `-- --prerelease`. GitHub then marks the release as not production ready; the tag and the assets are the same.

Both platforms are unsigned (macOS builds are ad-hoc signed). The Windows artifacts are cross-built from macOS.

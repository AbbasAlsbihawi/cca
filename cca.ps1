# cca for Windows (PowerShell 5.1 or 7) - switch Claude Code between accounts.
#
# Each account has its own config folder (CLAUDE_CONFIG_DIR), so each keeps
# its own login. The default folder ~\.claude stays as one account; the others
# live in ~\.claude-accounts\profiles\<name>. settings.json, CLAUDE.md, skills
# and plugins are shared with ~\.claude (symlink, junction or hard link).
#
# Which account `claude` uses, first match wins:
#   1. `cca use <name>` in this terminal
#   2. a folder bound with `cca bind <name>` (that folder or a parent)
#   3. the default account (~\.claude)
#
# Load from your PowerShell profile:  . "$HOME\.claude-accounts\cca.ps1"

function Get-CcaEnv([string]$name, [string]$default) {
    $v = [Environment]::GetEnvironmentVariable($name)
    if ($v) { $v } else { $default }
}

$script:CCA_HOME     = Get-CcaEnv 'CCA_HOME' (Join-Path $HOME '.claude-accounts')
$script:CCA_MAIN_DIR = Get-CcaEnv 'CCA_MAIN_DIR' (Join-Path $HOME '.claude')
$script:CCA_MAIN_JSON = Get-CcaEnv 'CCA_MAIN_JSON' (Join-Path $HOME '.claude.json')
$script:CCA_MAIN_APP_DATA = Get-CcaEnv 'CCA_MAIN_APP_DATA' (Join-Path $env:APPDATA 'Claude')
$script:CCA_SHARED = @('settings.json', 'CLAUDE.md', 'skills', 'plugins', 'agents', 'commands', 'output-styles', 'keybindings.json')
$script:CCA_SCRIPT = $MyInvocation.MyCommand.Path

# The CCA version. desktop/package.json is the source: `npm version` in desktop\
# rewrites this line (scripts/sync-version.js), and CI fails if it differs.
$script:CCA_VERSION = '0.5.0'

# The desktop app's New Terminal starts PowerShell with CCA_ACCOUNT in the
# environment, which cca.zsh reads directly on macOS. Take it as this terminal's
# `cca use` choice unless one is already set, then drop it from the environment:
# the PowerShell variable stays the only copy, so `cca use -` clears it and
# programs started from this terminal do not inherit it. A name that is not an
# account is kept, so `claude` stops with an error instead of picking another.
if ($env:CCA_ACCOUNT) {
    if (-not $global:CCA_ACCOUNT) { $global:CCA_ACCOUNT = $env:CCA_ACCOUNT }
    Remove-Item Env:\CCA_ACCOUNT -ErrorAction SilentlyContinue
}

function Write-CcaErr([string]$msg) { [Console]::Error.WriteLine("cca: $msg") }

# Set by a command that failed; `cca` and `claude` turn it into $LASTEXITCODE on the
# way out. A PowerShell function returns its output stream, so a status cannot be
# returned without printing it, and `exit` would close the shell that dot-sourced
# this file. Write-CcaErr on its own stays a warning, the way cca.zsh prints some
# errors without returning 1.
$script:CCA_FAILED = $false

function Set-CcaFailed { $script:CCA_FAILED = $true }

# An error that fails the command: cca.zsh's `_cca_err "..."; return 1`.
function Write-CcaFail([string]$msg) { Write-CcaErr $msg; $script:CCA_FAILED = $true }

function Write-CcaFile([string]$path, [string]$text) {
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
}

function Test-CcaValid([string]$name) { $name -cmatch '^[a-z0-9][a-z0-9_-]*$' }

function Get-CcaFullPath([string]$p) { [IO.Path]::GetFullPath($p).TrimEnd('\', '/') }

function Get-CcaDefaultName {
    $f = Join-Path $script:CCA_HOME 'default-name'
    $n = $null
    if (Test-Path -LiteralPath $f) { $n = (Get-Content -LiteralPath $f -Raw).Trim() }
    if ($n) { $n } else { 'default' }
}

function Test-CcaExists([string]$name) {
    (Test-CcaValid $name) -and ($name -ceq (Get-CcaDefaultName) -or (Test-Path -LiteralPath (Join-Path $script:CCA_HOME "profiles\$name") -PathType Container))
}

# Returns the account's config folder; $null for the default account.
function Get-CcaDir([string]$name) {
    if ($name -ceq (Get-CcaDefaultName)) { return $null }
    Join-Path $script:CCA_HOME "profiles\$name"
}

function Get-CcaProfiles {
    Get-CcaDefaultName
    $p = Join-Path $script:CCA_HOME 'profiles'
    if (Test-Path -LiteralPath $p) {
        Get-ChildItem -LiteralPath $p -Directory | Sort-Object Name | ForEach-Object { $_.Name }
    }
}

# $file is the bindings file (default: Claude's; `cca codex` passes its own).
function Get-CcaBindings([string]$file = (Join-Path $script:CCA_HOME 'bindings')) {
    $f = $file
    if (Test-Path -LiteralPath $f) {
        foreach ($line in (Get-Content -LiteralPath $f)) {
            if (-not $line) { continue }
            $i = $line.IndexOf("`t")
            if ($i -lt 1) { continue }
            [pscustomobject]@{ Path = $line.Substring(0, $i); Name = $line.Substring($i + 1) }
        }
    }
}

function Save-CcaBindings($items, [string]$file = (Join-Path $script:CCA_HOME 'bindings')) {
    $text = ''
    foreach ($b in @($items)) { $text += "$($b.Path)`t$($b.Name)`n" }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
    Write-CcaFile $file $text
}

# The closest bound folder at or above $dir in bindings file $file (default:
# Claude's), or $null.
function Get-CcaBound([string]$dir, [string]$file = (Join-Path $script:CCA_HOME 'bindings')) {
    $dir = Get-CcaFullPath $dir
    $best = $null
    # '\' on Windows, as before; '/' where pwsh runs on macOS.
    $sep = [IO.Path]::DirectorySeparatorChar
    foreach ($b in (Get-CcaBindings $file)) {
        $p = Get-CcaFullPath $b.Path
        if ($dir -ieq $p -or $dir.StartsWith($p + $sep, [StringComparison]::OrdinalIgnoreCase)) {
            if (-not $best -or $p.Length -gt (Get-CcaFullPath $best.Path).Length) { $best = $b }
        }
    }
    $best
}

# The account `claude` uses in this folder: @{ Name; Why }.
function Resolve-CcaAccount {
    if ($global:CCA_ACCOUNT) {
        return [pscustomobject]@{ Name = $global:CCA_ACCOUNT; Why = 'set in this terminal' }
    }
    $hit = Get-CcaBound (Get-Location).ProviderPath
    if ($hit) { return [pscustomobject]@{ Name = $hit.Name; Why = "folder $($hit.Path)" } }
    [pscustomobject]@{ Name = (Get-CcaDefaultName); Why = 'default' }
}

# Runs a script block with the account's CLAUDE_CONFIG_DIR set, then puts the variable back.
function Invoke-CcaAs([string]$name, [scriptblock]$block) {
    if (-not (Test-CcaExists $name)) { Write-CcaFail "no account '$name'. See: cca list"; return }
    $old = [Environment]::GetEnvironmentVariable('CLAUDE_CONFIG_DIR')
    $dir = Get-CcaDir $name
    if ($dir) { Sync-CcaShared $dir }
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $dir)
    try { & $block } finally { [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $old) }
}

function Get-CcaClaudeExe {
    $c = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $c) { Write-CcaFail "the 'claude' command was not found. Install Claude Code first."; return $null }
    $c.Source
}

function Invoke-CcaClaude([string]$name, $claudeArgs) {
    $exe = Get-CcaClaudeExe
    if (-not $exe) { return }
    $block = { & $exe @claudeArgs }.GetNewClosure()
    Invoke-CcaAs $name $block
}

# Makes $link point at $target: symlink, else junction (folders), else hard link (files).
function New-CcaLink([string]$link, [string]$target) {
    $isDir = Test-Path -LiteralPath $target -PathType Container
    try { New-Item -ItemType SymbolicLink -Path $link -Target $target -ErrorAction Stop | Out-Null; return $true } catch {}
    try {
        if ($isDir) { New-Item -ItemType Junction -Path $link -Target $target -ErrorAction Stop | Out-Null }
        else { New-Item -ItemType HardLink -Path $link -Target $target -ErrorAction Stop | Out-Null }
        return $true
    } catch { return $false }
}

# Links what the default account shares into an account's folder. It runs before
# each start, so a file added to .claude later reaches every account.
function Sync-CcaShared([string]$dir) {
    foreach ($item in $script:CCA_SHARED) {
        $src = Join-Path $script:CCA_MAIN_DIR $item
        $dst = Join-Path $dir $item
        if ((Test-Path -LiteralPath $src) -and -not (Test-Path -LiteralPath $dst) -and -not (Get-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue)) {
            if (-not (New-CcaLink $dst $src)) {
                Write-CcaErr "could not share $item (turn on Developer Mode in Windows settings to allow symlinks)"
            }
        }
    }
}

# If Claude wrote the account's .claude.json first, it has no mcpServers yet: add them.
# The key goes in as text, so the rest of the file stays exactly as Claude wrote it.
function Add-CcaMcpServers([string]$dst) {
    $tmp = "$dst.cca-tmp"
    try {
        $text = Get-Content -LiteralPath $dst -Raw
        $cur = $text | ConvertFrom-Json
        if ($cur -isnot [Management.Automation.PSCustomObject] -or $cur.PSObject.Properties['mcpServers']) { return }
        $j = Get-Content -LiteralPath $script:CCA_MAIN_JSON -Raw | ConvertFrom-Json
        $servers = if ($j.mcpServers) { $j.mcpServers | ConvertTo-Json -Depth 20 -Compress } else { '{}' }
        $sep = if (@($cur.PSObject.Properties).Count) { ',' } else { '' }
        $new = ([regex]'^\s*\{').Replace($text, "{`"mcpServers`":$servers$sep", 1)
        $null = $new | ConvertFrom-Json
        Write-CcaFile $tmp $new
        Move-Item -LiteralPath $tmp -Destination $dst -Force
    } catch { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

# A new account starts with the same MCP servers and theme as the default one.
function Initialize-CcaConfig([string]$dir) {
    $dst = Join-Path $dir '.claude.json'
    if (-not (Test-Path -LiteralPath $script:CCA_MAIN_JSON)) { return }
    if (Test-Path -LiteralPath $dst) { Add-CcaMcpServers $dst; return }
    try {
        $j = Get-Content -LiteralPath $script:CCA_MAIN_JSON -Raw | ConvertFrom-Json
        $o = [ordered]@{ mcpServers = $(if ($j.mcpServers) { $j.mcpServers } else { @{} }) }
        if ($j.theme) { $o.theme = $j.theme }
        Write-CcaFile $dst ($o | ConvertTo-Json -Depth 20)
    } catch { Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue }
}

function New-CcaAccount([string]$name) {
    $dir = Join-Path $script:CCA_HOME "profiles\$name"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { Write-CcaFail "could not make $dir"; return }
    Sync-CcaShared $dir
    Initialize-CcaConfig $dir
}

function Invoke-CcaAdd($a) {
    $name = if ($a.Count) { $a[0] } else { '' }
    if (-not (Test-CcaValid $name)) {
        Write-CcaFail 'usage: cca add <name> [--email you@example.com] [--sso]  (name: a-z, 0-9, - and _)'
        return
    }
    if (Test-CcaExists $name) {
        Write-CcaFail "account '$name' already exists. To log in again: cca login $name"
        return
    }
    New-CcaAccount $name
    if ($script:CCA_FAILED) { return }
    Write-Host "Created account '$name'."
    Invoke-CcaLogin (@($name) + @($a | Select-Object -Skip 1))
}

function Invoke-CcaLogin($a) {
    $name = if ($a.Count) { $a[0] } else { '' }
    if (-not (Test-CcaExists $name)) {
        Write-CcaFail 'usage: cca login <name> [--email you@example.com] [--sso]'
        Write-CcaErr ("accounts: " + ((Get-CcaProfiles) -join ', '))
        return
    }
    $dir = Get-CcaDir $name
    if ($dir) { Initialize-CcaConfig $dir }
    # The safety backup must not fail the login; cca.zsh throws its status away too.
    $failed = $script:CCA_FAILED
    if (Test-CcaAutobackup) { try { Invoke-CcaBackup @('--quiet') | Out-Null } catch {} }
    $script:CCA_FAILED = $failed
    Write-Host "Signing in '$name'. If the browser is signed in to another Claude account, switch it there first."
    Invoke-CcaClaude $name (@('auth', 'login') + @($a | Select-Object -Skip 1))
}

function Invoke-CcaUse($a) {
    $name = if ($a.Count) { $a[0] } else { '' }
    switch -CaseSensitive ($name) {
        '' {
            if ($global:CCA_ACCOUNT) { Write-Host "This terminal uses: $($global:CCA_ACCOUNT)  (cca use - to stop)" }
            else { Write-Host 'This terminal follows folder bindings. Set one with: cca use <name>' }
        }
        { $_ -eq '-' -or $_ -eq 'off' } {
            Remove-Variable -Name CCA_ACCOUNT -Scope Global -ErrorAction SilentlyContinue
            Remove-Item Env:\CCA_ACCOUNT -ErrorAction SilentlyContinue
            Write-Host 'This terminal follows folder bindings again.'
        }
        default {
            if (-not (Test-CcaExists $name)) { Write-CcaFail "no account '$name'. See: cca list"; return }
            $global:CCA_ACCOUNT = $name
            Write-Host "This terminal now uses: $name"
        }
    }
}

function Invoke-CcaBind($a) {
    $name = if ($a.Count) { $a[0] } else { '' }
    if (-not $name) { Write-CcaFail 'usage: cca bind <name> [folder]'; return }
    if (-not (Test-CcaExists $name)) { Write-CcaFail "no account '$name'. See: cca list"; return }
    $dir = if ($a.Count -gt 1) { $a[1] } else { (Get-Location).ProviderPath }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { Write-CcaFail "not a folder: $dir"; return }
    $dir = Get-CcaFullPath (Resolve-Path -LiteralPath $dir).ProviderPath
    $keep = @(Get-CcaBindings | Where-Object { (Get-CcaFullPath $_.Path) -ine $dir })
    $keep += [pscustomobject]@{ Path = $dir; Name = $name }
    Save-CcaBindings $keep
    Write-Host "$dir and its subfolders now use: $name"
}

function Invoke-CcaUnbind($a) {
    $arg = if ($a.Count) { $a[0] } else { (Get-Location).ProviderPath }
    $dir = Get-CcaFullPath $arg
    $all = @(Get-CcaBindings)
    $mine = @($all | Where-Object { (Get-CcaFullPath $_.Path) -ieq $dir })
    if ($mine.Count) {
        Save-CcaBindings @($all | Where-Object { (Get-CcaFullPath $_.Path) -ine $dir })
        Write-Host "Removed the binding on $dir"
        return
    }
    $hit = Get-CcaBound $dir
    if ($hit) { Write-CcaFail "$dir has no binding of its own; it follows $($hit.Path) ($($hit.Name))" }
    else { Write-CcaFail "no binding on $dir" }
}

function Invoke-CcaRun($a) {
    if (-not $a.Count) { Write-CcaFail 'usage: cca run <name> [claude args...]'; return }
    Invoke-CcaClaude $a[0] @($a | Select-Object -Skip 1)
}

# The connectors (MCP servers) that last asked an account to sign in, one short
# name each ("plugin:figma:figma" -> "figma"). Claude keeps this list in the
# account's mcp-needs-auth-cache.json and drops a name once it signs in. Keys are
# read in sorted order, like jq's keys; a missing or unreadable file gives nothing.
function Get-CcaNeedsSignin([string]$name) {
    if (-not (Test-CcaExists $name)) { return }
    $dir = Get-CcaDir $name
    if (-not $dir) { $dir = $script:CCA_MAIN_DIR }
    $f = Join-Path $dir 'mcp-needs-auth-cache.json'
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { return }
    $o = $null
    try { $o = Get-Content -LiteralPath $f -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { return }
    if (-not ($o -is [Management.Automation.PSCustomObject])) { return }
    $keys = [string[]]@($o.PSObject.Properties | ForEach-Object { [string]$_.Name })
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    $seen = @{}
    foreach ($k in $keys) {
        $n = $k -replace '\p{Cc}', ''
        if (-not $n) { continue }
        $n = $n.Substring($n.LastIndexOf(':') + 1)
        if ($n -and -not $seen.ContainsKey($n)) { $seen[$n] = $true; $n }
    }
}

# Signs in an account's connectors from the terminal. In the Claude app the
# browser sign-in comes back to whichever app copy Windows picks, so with more
# than one copy open it can land in another account and fail. Claude in a
# terminal gets the sign-in back directly, under the right account.
function Invoke-CcaSignin($a) {
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    if (-not $name -or -not (Test-CcaExists $name)) {
        Write-CcaFail ("usage: cca signin <name>. Accounts: " + ((Get-CcaProfiles) -join ', '))
        return
    }
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Write-CcaFail "run it in a terminal window: cca signin $name"
        return
    }
    $waiting = @(Get-CcaNeedsSignin $name)
    if ($waiting.Count) { Write-Host "'$name' connectors waiting for sign-in: $($waiting -join ', ')" }
    else { Write-Host "'$name' has no connector waiting for sign-in (as Claude last saw it)." }
    Write-Host 'In Claude: type /mcp, pick the connector, sign in, and check the account on the browser page.'
    Write-Host 'When it shows connected, type /exit. Chats already open in the app see it in a new chat.'
    Invoke-CcaClaude $name @()
}

# The claude:// link router is macOS only: on Windows a claude:// link opened
# while a Claude copy runs does not reach that copy (the app reads the link only
# when it starts), so no router could hand it to the right one.
function Invoke-CcaRouter {
    [Console]::Error.WriteLine('cca router: macOS only. On Windows, sign connectors in from a terminal: cca signin <name>')
    Set-CcaFailed
}

# Asks Claude Code itself whether this account is signed in. A new config folder can
# carry another account's email in .claude.json before any login, so the email alone
# proves nothing. Returns $true or $false, or $null when claude cannot tell
# (not installed, or an old version without `auth status`).
function Test-CcaLoggedIn([string]$name) {
    $c = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $c) { return $null }
    $old = [Environment]::GetEnvironmentVariable('CLAUDE_CONFIG_DIR')
    $oldPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', (Get-CcaDir $name))
    # `claude auth status` exits 1 when signed out; that must not become cca's own exit code.
    $oldExit = $global:LASTEXITCODE
    try {
        $out = & $c.Source auth status 2>$null | Out-String
        $j = $out | ConvertFrom-Json
        if ($null -eq $j.loggedIn) { return $null }
        return [bool]$j.loggedIn
    } catch { return $null }
    finally {
        [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $old)
        $ErrorActionPreference = $oldPref
        $global:LASTEXITCODE = $oldExit
    }
}

# The email and organisation of a signed-in account, or $null when it is not signed in.
function Get-CcaEmail([string]$name) {
    $dir = Get-CcaDir $name
    $json = if ($dir) { Join-Path $dir '.claude.json' } else { $script:CCA_MAIN_JSON }
    if (Test-Path -LiteralPath $json) {
        try {
            $o = (Get-Content -LiteralPath $json -Raw | ConvertFrom-Json).oauthAccount
            if ($o.emailAddress) {
                if ((Test-CcaLoggedIn $name) -eq $false) { return $null }
                return [pscustomobject]@{ Email = $o.emailAddress; Org = $o.organizationName }
            }
        } catch {}
    }
    $null
}

function Show-CcaList {
    $here = (Resolve-CcaAccount).Name
    foreach ($name in (Get-CcaProfiles)) {
        $e = Get-CcaEmail $name
        $mark = if ($name -ceq $here) { '*' } else { ' ' }
        $who = if ($e) { $e.Email + $(if ($e.Org) { "  ($($e.Org))" } else { '' }) } else { 'not logged in' }
        '{0} {1,-14} {2}' -f $mark, $name, $who
    }
}

# Everything `cca list --json` reports, as one JSON object (same shape as cca.zsh).
# `color` is the account's saved colour (or null) and `colors` the ones cca app can tint with.
function Show-CcaListJson {
    $default = Get-CcaDefaultName
    $binds = @(Get-CcaBindings)
    $accts = @()
    foreach ($name in (Get-CcaProfiles)) {
        $e = Get-CcaEmail $name
        $email = if ($e) { [string]$e.Email } else { $null }
        $org = if ($e -and $e.Org) { [string]$e.Org } else { $null }
        $app = Get-CcaLauncherPath $name
        if (-not (Test-Path -LiteralPath $app)) { $app = $null }
        $running = $false
        try { if ($null -ne (Get-CcaAppPid $name 2>$null)) { $running = $true } } catch {}
        $folders = @($binds | Where-Object { $_.Name -ceq $name } | ForEach-Object { [string]$_.Path })
        $accts += [ordered]@{
            name = [string]$name; isDefault = ($name -ceq $default)
            email = $email; org = $org; loggedIn = [bool]$email
            color = (Get-CcaColor $name); app = $app
            running = $running; folders = $folders
        }
    }
    $auto = $false
    try { $auto = [bool](Get-ScheduledTask -TaskName 'cca-backup' -ErrorAction SilentlyContinue) } catch {}
    $doc = [ordered]@{
        version = 1; default = [string]$default; colors = @($script:CCA_COLORS)
        autobackup = $auto; snapshots = @(Get-CcaSnapshots | ForEach-Object { [string]$_ }); accounts = $accts
    }
    $json = ConvertTo-Json -InputObject $doc -Depth 6 -Compress
    # Plain ASCII on stdout whatever the console code page is.
    [regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

function Show-CcaStatus {
    $r = Resolve-CcaAccount
    Write-Host "Here: $($r.Name)  ($($r.Why))"
    Write-Host ''
    Write-Host 'Accounts:'
    Show-CcaList
    $b = @(Get-CcaBindings)
    if ($b.Count) {
        Write-Host ''
        Write-Host 'Folders:'
        foreach ($x in $b) { Write-Host "  $($x.Path) -> $($x.Name)" }
    }
    $lines = @()
    foreach ($name in (Get-CcaProfiles)) {
        $waiting = @(Get-CcaNeedsSignin $name)
        if ($waiting.Count) { $lines += "  ${name}: $($waiting -join ', ')" }
    }
    if ($lines.Count) {
        Write-Host ''
        Write-Host 'Connectors waiting for sign-in (as Claude last saw them):'
        foreach ($l in $lines) { Write-Host $l }
        Write-Host '  Sign in from the terminal: cca signin <name>'
    }
}

# ---- Claude desktop app -------------------------------------------------

function Get-CcaClaudeApp {
    $override = [Environment]::GetEnvironmentVariable('CCA_CLAUDE_EXE')
    if ($override) { return $override }
    $cands = @(
        (Join-Path $env:LOCALAPPDATA 'AnthropicClaude\claude.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Claude\Claude.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\claude-desktop\Claude.exe')
    )
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { return $c } }
    $pkg = Get-AppxPackage -Name '*Claude*' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($pkg) {
        $c = Join-Path $pkg.InstallLocation 'app\Claude.exe'
        if (Test-Path -LiteralPath $c) { return $c }
    }
    $null
}

function Get-CcaAppData([string]$name) {
    if ($name -ceq (Get-CcaDefaultName)) { return $null }
    Join-Path $script:CCA_HOME "desktop\$name"
}

# The process id of the Claude app already open for an account, or $null.
function Get-CcaAppPid([string]$name) {
    $exe = Get-CcaClaudeApp
    if (-not $exe) { return $null }
    $data = Get-CcaAppData $name
    $procs = Get-CimInstance Win32_Process -Filter "Name = 'claude.exe'" -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
        $cl = [string]$p.CommandLine
        if ($cl -notlike '*--type=*' -and $p.ExecutablePath -ieq $exe) {
            if (-not $data) { if ($cl -notlike '*--user-data-dir=*') { return [int]$p.ProcessId } }
            elseif ($cl -like "*--user-data-dir=*$data*") { return [int]$p.ProcessId }
        }
    }
    $null
}

function Set-CcaFront([int]$procId) {
    try {
        Add-Type -Namespace Cca -Name Win -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
'@ -ErrorAction SilentlyContinue
        $h = (Get-Process -Id $procId -ErrorAction Stop).MainWindowHandle
        if ($h -eq [IntPtr]::Zero) { return $false }
        [Cca.Win]::ShowWindow($h, 9) | Out-Null
        [Cca.Win]::SetForegroundWindow($h)
    } catch { $false }
}

function Invoke-CcaOpen($a) {
    $name = if ($a.Count) { $a[0] } else { '' }
    if (-not (Test-CcaExists $name)) { Write-CcaFail ('usage: cca open <name>. Accounts: ' + ((Get-CcaProfiles) -join ', ')); return }
    $exe = Get-CcaClaudeApp
    if (-not $exe) { Write-CcaFail 'could not find the Claude desktop app. Set CCA_CLAUDE_EXE to its Claude.exe path.'; return }
    $procId = Get-CcaAppPid $name
    if ($procId) {
        if (-not (Set-CcaFront $procId)) { Write-CcaErr "'$name' is open but could not be brought to the front." }
        return
    }
    $data = Get-CcaAppData $name
    if (-not $data) { Start-Process -FilePath $exe; return }
    New-Item -ItemType Directory -Force -Path $data | Out-Null
    if (-not (Test-Path -LiteralPath $data -PathType Container)) { Write-CcaFail "could not make $data"; return }
    Sync-CcaShared (Join-Path $script:CCA_HOME "profiles\$name")
    Initialize-CcaConfig (Join-Path $script:CCA_HOME "profiles\$name")
    $old =[Environment]::GetEnvironmentVariable('CLAUDE_CONFIG_DIR')
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', (Join-Path $script:CCA_HOME "profiles\$name"))
    try { Start-Process -FilePath $exe -ArgumentList "--user-data-dir=`"$data`"" }
    finally { [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $old) }
}

function Get-CcaLauncherPath([string]$name) {
    $dir = Get-CcaEnv 'CCA_LAUNCHERS' (Join-Path ([Environment]::GetFolderPath('Programs')) 'cca')
    $title = (Get-Culture).TextInfo.ToTitleCase($name)
    Join-Path $dir "Claude $title.lnk"
}

# ---- account colours ----------------------------------------------------
# The colour is kept in ~\.claude-accounts\colors\<name>.txt, so the desktop app can show
# it as a dot whether or not a launcher exists. `cca app` also tints the launcher icon.

$script:CCA_COLORS = @('red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink', 'gray')
$script:CCA_HUES = @{ red = 0; orange = 30; yellow = 50; green = 140; teal = 178; blue = 215; purple = 275; pink = 330 }

function Get-CcaColor([string]$name) {
    $f = Join-Path $script:CCA_HOME "colors\$name.txt"
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    $c = (Get-Content -LiteralPath $f -Raw).Trim()
    if ($script:CCA_COLORS -contains $c) { $c } else { $null }
}

function Save-CcaColor([string]$name, [string]$color) {
    $dir = Join-Path $script:CCA_HOME 'colors'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Write-CcaFile (Join-Path $dir "$name.txt") "$color`n"
}

# Compiled on first use, not when the profile loads: it takes about a second.
function Initialize-CcaTint {
    if ('CcaTint' -as [type]) { return }
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

public static class CcaTint {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern uint PrivateExtractIcons(string file, int index, int cx, int cy, IntPtr[] icons, uint[] ids, uint count, uint flags);
    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr h);

    // The first icon of an exe at about `size` pixels, as a 32-bit bitmap; null if there is none.
    public static Bitmap Load(string exe, int size) {
        IntPtr[] h = new IntPtr[1];
        uint[] id = new uint[1];
        uint n = PrivateExtractIcons(exe, 0, size, size, h, id, 1, 0);
        if (n == 0 || n == 0xFFFFFFFF || h[0] == IntPtr.Zero) return null;
        try {
            using (Icon ic = Icon.FromHandle(h[0])) {
                Bitmap src = ic.ToBitmap();
                Bitmap dst = new Bitmap(src.Width, src.Height, PixelFormat.Format32bppArgb);
                using (Graphics g = Graphics.FromImage(dst)) { g.DrawImage(src, 0, 0, src.Width, src.Height); }
                return dst;
            }
        } finally { DestroyIcon(h[0]); }
    }

    static void ToHsv(double r, double g, double b, out double h, out double s, out double v) {
        double max = Math.Max(r, Math.Max(g, b)), min = Math.Min(r, Math.Min(g, b)), d = max - min;
        v = max;
        s = max <= 0 ? 0 : d / max;
        if (d <= 0) { h = 0; return; }
        if (max == r) h = 60 * (((g - b) / d) % 6);
        else if (max == g) h = 60 * ((b - r) / d + 2);
        else h = 60 * ((r - g) / d + 4);
        if (h < 0) h += 360;
    }

    static void FromHsv(double h, double s, double v, out double r, out double g, out double b) {
        double c = v * s, x = c * (1 - Math.Abs((h / 60) % 2 - 1)), m = v - c;
        double rr = 0, gg = 0, bb = 0;
        if (h < 60) { rr = c; gg = x; }
        else if (h < 120) { rr = x; gg = c; }
        else if (h < 180) { gg = c; bb = x; }
        else if (h < 240) { gg = x; bb = c; }
        else if (h < 300) { rr = x; bb = c; }
        else { rr = c; bb = x; }
        r = rr + m; g = gg + m; b = bb + m;
    }

    // Turns the icon's main colour into `targetHue`; with gray, drops the colour instead.
    // The near-white spark and any grey pixels keep their look.
    public static void Recolor(Bitmap bmp, double targetHue, bool gray) {
        Rectangle rect = new Rectangle(0, 0, bmp.Width, bmp.Height);
        BitmapData data = bmp.LockBits(rect, ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
        int len = Math.Abs(data.Stride) * bmp.Height;
        byte[] px = new byte[len];
        Marshal.Copy(data.Scan0, px, 0, len);
        double sx = 0, sy = 0;
        for (int i = 0; i < len; i += 4) {
            if (px[i + 3] < 200) continue;
            double h, s, v;
            ToHsv(px[i + 2] / 255.0, px[i + 1] / 255.0, px[i] / 255.0, out h, out s, out v);
            if (s < 0.35 || v < 0.3) continue;
            sx += Math.Cos(h * Math.PI / 180) * s; sy += Math.Sin(h * Math.PI / 180) * s;
        }
        double tile = (sx == 0 && sy == 0) ? 20 : Math.Atan2(sy, sx) * 180 / Math.PI;
        double delta = targetHue - tile;
        for (int i = 0; i < len; i += 4) {
            if (px[i + 3] == 0) continue;
            double h, s, v, r, g, b;
            ToHsv(px[i + 2] / 255.0, px[i + 1] / 255.0, px[i] / 255.0, out h, out s, out v);
            if (gray) { s = 0; }
            else if (s > 0.08) { h = ((h + delta) % 360 + 360) % 360; }
            else continue;
            FromHsv(h, s, v, out r, out g, out b);
            px[i + 2] = (byte)Math.Round(r * 255); px[i + 1] = (byte)Math.Round(g * 255); px[i] = (byte)Math.Round(b * 255);
        }
        Marshal.Copy(px, 0, data.Scan0, len);
        bmp.UnlockBits(data);
    }

    static byte[] Png(Bitmap src, int size) {
        using (Bitmap b = new Bitmap(size, size, PixelFormat.Format32bppArgb)) {
            using (Graphics g = Graphics.FromImage(b)) {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.SmoothingMode = SmoothingMode.HighQuality;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(src, 0, 0, size, size);
            }
            using (MemoryStream ms = new MemoryStream()) { b.Save(ms, ImageFormat.Png); return ms.ToArray(); }
        }
    }

    // Writes an .ico with 256, 48, 32 and 16 pixel PNG frames.
    public static void WriteIco(Bitmap master, string path) {
        int[] sizes = new int[] { 256, 48, 32, 16 };
        byte[][] frames = new byte[sizes.Length][];
        for (int i = 0; i < sizes.Length; i++) frames[i] = Png(master, sizes[i]);
        using (FileStream fs = new FileStream(path, FileMode.Create))
        using (BinaryWriter w = new BinaryWriter(fs)) {
            w.Write((short)0); w.Write((short)1); w.Write((short)sizes.Length);
            int offset = 6 + 16 * sizes.Length;
            for (int i = 0; i < sizes.Length; i++) {
                w.Write((byte)(sizes[i] == 256 ? 0 : sizes[i])); w.Write((byte)(sizes[i] == 256 ? 0 : sizes[i]));
                w.Write((byte)0); w.Write((byte)0); w.Write((short)1); w.Write((short)32);
                w.Write(frames[i].Length); w.Write(offset);
                offset += frames[i].Length;
            }
            for (int i = 0; i < sizes.Length; i++) w.Write(frames[i]);
        }
    }
}
'@
}

# Makes ~\.claude-accounts\icons\<name>.ico: the Claude icon in the account's colour.
# Returns the path, or $null (and says why) when it cannot, so the launcher keeps the plain icon.
function New-CcaIcon([string]$exe, [string]$name, [string]$color) {
    $bmp = $null
    try {
        Initialize-CcaTint
        $bmp = [CcaTint]::Load($exe, 256)
        if (-not $bmp) { Write-CcaErr "could not read the icon of $exe; kept the plain icon"; return $null }
        if ($color -eq 'gray') { [CcaTint]::Recolor($bmp, 0, $true) }
        else { [CcaTint]::Recolor($bmp, [double]$script:CCA_HUES[$color], $false) }
        $dir = Join-Path $script:CCA_HOME 'icons'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $ico = Join-Path $dir "$name.ico"
        [CcaTint]::WriteIco($bmp, $ico)
        return $ico
    } catch {
        Write-CcaErr "could not tint the icon $color, kept the plain icon ($($_.Exception.Message))"
        return $null
    } finally {
        if ($bmp) { $bmp.Dispose() }
    }
}

# Makes a Start Menu shortcut "Claude <Name>" that runs `cca open <name>`.
function Invoke-CcaApp($a) {
    $name = if ($a.Count) { $a[0] } else { '' }
    if (-not (Test-CcaValid $name)) { Write-CcaFail 'usage: cca app <name> [color]'; return }
    $color = if ($a.Count -gt 1) { [string]$a[1] } else { '' }
    if ($color -and $script:CCA_COLORS -cnotcontains $color) {
        Write-CcaFail "unknown color '$color'. Colors: $($script:CCA_COLORS -join ', ')"
        return
    }
    $exe = Get-CcaClaudeApp
    if (-not $exe) { Write-CcaFail 'could not find the Claude desktop app. Set CCA_CLAUDE_EXE to its Claude.exe path.'; return }
    if (-not (Test-CcaExists $name)) { New-CcaAccount $name; if ($script:CCA_FAILED) { return } }
    $lnk = Get-CcaLauncherPath $name
    New-Item -ItemType Directory -Force -Path (Split-Path $lnk) | Out-Null
    $sh = New-Object -ComObject WScript.Shell
    $s = $sh.CreateShortcut($lnk)
    $s.TargetPath = (Get-Process -Id $PID).Path
    $s.Arguments = "-NoProfile -WindowStyle Hidden -Command `". '$($script:CCA_HOME)\cca.ps1'; cca open $name`""
    # No colour given: keep the one saved for this account.
    if ($color) { Save-CcaColor $name $color } else { $color = Get-CcaColor $name }
    $icon = $null
    if ($color) { $icon = New-CcaIcon $exe $name $color }
    $s.IconLocation = if ($icon) { "$icon,0" } else { "$exe,0" }
    $s.Description = "cca:$name"
    $s.WindowStyle = 7
    $s.Save()
    Write-Host "Made: $lnk (find it in the Start menu; right-click > Pin to taskbar)"
    $default = Get-CcaDefaultName
    if ($name -cne $default -and -not (Test-Path -LiteralPath (Join-Path $script:CCA_HOME "desktop\$name"))) {
        $t = (Get-Culture).TextInfo.ToTitleCase($name)
        Write-Host "First sign-in: quit every Claude window, open 'Claude $t', sign in, then reopen the others."
        Write-Host "Connectors (MCP servers) need the same, or sign them in from the terminal: cca signin $name."
    }
}

# ---- remove, backup, restore -------------------------------------------

# Moves a file or folder to the Recycle Bin, so a removal can be undone.
function Move-CcaToTrash([string]$path) {
    $trash = [Environment]::GetEnvironmentVariable('CCA_TRASH')
    if ($trash) {
        New-Item -ItemType Directory -Force -Path $trash | Out-Null
        Move-Item -LiteralPath $path -Destination (Join-Path $trash ((Split-Path $path -Leaf) + '.' + [DateTimeOffset]::Now.ToUnixTimeSeconds() + '.' + (Get-Random)))
        return
    }
    Add-Type -AssemblyName Microsoft.VisualBasic
    $fio = [Microsoft.VisualBasic.FileIO.FileSystem]
    if (Test-Path -LiteralPath $path -PathType Container) {
        $fio::DeleteDirectory($path, 'OnlyErrorDialogs', 'SendToRecycleBin')
    } else {
        $fio::DeleteFile($path, 'OnlyErrorDialogs', 'SendToRecycleBin')
    }
}

function Invoke-CcaRemove($a) {
    $name = if ($a.Count) { $a[0] } else { '' }
    if (-not (Test-CcaExists $name)) { Write-CcaFail ('usage: cca remove <name>. Accounts: ' + ((Get-CcaProfiles) -join ', ')); return }
    $default = Get-CcaDefaultName
    if ($name -cne $default) {
        $procId = Get-CcaAppPid $name
        if ($procId) { Write-CcaFail "the Claude app for '$name' is open (PID $procId). Quit it first."; return }
    }
    # Neither the safety backup nor a logout that fails (already logged out) fails
    # the removal; cca.zsh throws both statuses away as well.
    $failed = $script:CCA_FAILED
    if (Test-CcaAutobackup) { try { Invoke-CcaBackup @('--quiet') | Out-Null } catch {} }
    $dir = Get-CcaDir $name
    $data = Get-CcaAppData $name
    try { Invoke-CcaClaude $name @('auth', 'logout') *> $null } catch {}
    $script:CCA_FAILED = $failed
    $global:LASTEXITCODE = 0
    Save-CcaBindings @(Get-CcaBindings | Where-Object { $_.Name -cne $name })
    $lnk = Get-CcaLauncherPath $name
    if (Test-Path -LiteralPath $lnk) { Move-CcaToTrash $lnk }
    foreach ($f in @((Join-Path $script:CCA_HOME "colors\$name.txt"), (Join-Path $script:CCA_HOME "icons\$name.ico"))) {
        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    }
    if ($data -and (Test-Path -LiteralPath $data)) { Move-CcaToTrash $data }
    if ($dir -and (Test-Path -LiteralPath $dir)) { Move-CcaToTrash $dir }
    if ($global:CCA_ACCOUNT -ceq $name) { Remove-Variable -Name CCA_ACCOUNT -Scope Global -ErrorAction SilentlyContinue }
    if ($name -ceq $default) { Write-Host "Logged out '$name' and moved its launcher to the Recycle Bin. ~\.claude and its settings stay." }
    else { Write-Host "Removed '$name': logged out and moved its folders and launcher to the Recycle Bin." }
}

function Get-CcaAccountUuid([string]$name) {
    $json = Join-Path $script:CCA_HOME "profiles\$name\.claude.json"
    if (Test-Path -LiteralPath $json) {
        try {
            $id = (Get-Content -LiteralPath $json -Raw | ConvertFrom-Json).oauthAccount.accountUuid
            if ($id) { return [string]$id }
        } catch {}
    }
    $d = Join-Path $script:CCA_HOME "desktop\$name\claude-code-sessions"
    if (Test-Path -LiteralPath $d) {
        $dirs = @(Get-ChildItem -LiteralPath $d -Directory)
        if ($dirs.Count -eq 1) { return $dirs[0].Name }
    }
    $null
}

# The two folders of an account that cca protects: @{ Projects; Sessions }.
function Get-CcaDataDirs([string]$name) {
    if ($name -ceq (Get-CcaDefaultName)) {
        [pscustomobject]@{ Projects = (Join-Path $script:CCA_MAIN_DIR 'projects'); Sessions = (Join-Path $script:CCA_MAIN_APP_DATA 'claude-code-sessions') }
    } else {
        [pscustomobject]@{ Projects = (Join-Path $script:CCA_HOME "profiles\$name\projects"); Sessions = (Join-Path $script:CCA_HOME "desktop\$name\claude-code-sessions") }
    }
}

# Snapshot names, newest first.
function Get-CcaSnapshots {
    $r = Join-Path $script:CCA_HOME 'backups'
    if (Test-Path -LiteralPath $r) {
        Get-ChildItem -LiteralPath $r -Directory |
            Where-Object { $_.Name -match '^\d{4}-\d{2}-\d{2}_\d{6}(-\d+)?$' } |
            Sort-Object Name -Descending | ForEach-Object { $_.Name }
    }
}

# Copies the files under $from that are missing under $to. $c counts what was copied.
function Copy-CcaMissing([string]$from, [string]$to, [string]$kind, $c) {
    if (-not (Test-Path -LiteralPath $from -PathType Container)) { return }
    $root = (Get-Item -LiteralPath $from).FullName.TrimEnd('\')
    foreach ($f in (Get-ChildItem -LiteralPath $from -Recurse -File -Force)) {
        $rel = $f.FullName.Substring($root.Length + 1)
        $dst = Join-Path $to $rel
        if (Test-Path -LiteralPath $dst) { $c.old++; continue }
        if ($c.dry) {
            # A dry run copies nothing; it remembers the new session files, so
            # their 'deleted' marks can be counted too.
            if ($f.Name -like 'local_*.json') { [void]$c.would.Add($dst) }
        } else {
            try {
                New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
                Copy-Item -LiteralPath $f.FullName -Destination $dst
            } catch { Write-CcaErr "could not copy $($f.FullName)"; $c.bad++; continue }
        }
        if ($kind -eq 'sess' -and $f.Name -like 'local_*.json') { $c.sess++ }
        if ($kind -eq 'tr' -and $rel -match '^[^\\]+\\[^\\]+\.jsonl$') { $c.tr++ }
    }
}

# True when the daily autobackup task exists. Login and remove back up first
# only then, so 'cca autobackup off' stops every automatic snapshot.
function Test-CcaAutobackup {
    try { return [bool](Get-ScheduledTask -TaskName 'cca-backup' -ErrorAction SilentlyContinue) } catch { return $false }
}

function Invoke-CcaBackup($a) {
    $arg = if ($a.Count) { $a[0] } else { '' }
    if ($arg -eq 'list') { Get-CcaSnapshots; return }
    if ($arg -and $arg -ne '--quiet') { Write-CcaFail 'usage: cca backup [--quiet]  or  cca backup list'; return }
    $quiet = $arg -eq '--quiet'
    $keep = 30
    $envKeep = [Environment]::GetEnvironmentVariable('CCA_BACKUP_KEEP')
    if ($envKeep -match '^\d+$' -and [int]$envKeep -ge 1) { $keep = [int]$envKeep }
    $root = Join-Path $script:CCA_HOME 'backups'
    $lock = Join-Path $root '.lock'
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { Write-CcaFail "could not make $root"; return }
    # One run at a time; a lock older than an hour is left over from a crash.
    try { New-Item -ItemType Directory -Path $lock -ErrorAction Stop | Out-Null }
    catch {
        if ((Get-Item -LiteralPath $lock -ErrorAction SilentlyContinue).LastWriteTime -lt (Get-Date).AddMinutes(-60)) {
            Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
        }
        try { New-Item -ItemType Directory -Path $lock -ErrorAction Stop | Out-Null }
        catch { Write-CcaFail 'another backup is running'; return }
    }
    try {
        $stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
        $snap = Join-Path $root $stamp
        $n = 1
        while (Test-Path -LiteralPath $snap) { $n++; $snap = Join-Path $root "$stamp-$n" }
        New-Item -ItemType Directory -Path $snap | Out-Null
        if (-not (Test-Path -LiteralPath $snap -PathType Container)) { Write-CcaFail "could not make $snap"; return }
        $accts = 0; $dirs = 0; $bad = 0
        foreach ($name in (Get-CcaProfiles)) {
            $d = Get-CcaDataDirs $name
            $got = 0
            foreach ($src in @($d.Projects, $d.Sessions)) {
                if (-not (Test-Path -LiteralPath $src -PathType Container)) { continue }
                try {
                    $dest = Join-Path $snap "$name\$(Split-Path $src -Leaf)"
                    New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
                    Copy-Item -LiteralPath $src -Destination $dest -Recurse -ErrorAction Stop
                    $dirs++; $got = 1
                } catch { Write-CcaErr "could not copy $src"; $bad++ }
            }
            $accts += $got
        }
        New-Item -ItemType Directory -Force -Path (Join-Path $snap 'cca') | Out-Null
        foreach ($f in 'bindings', 'default-name') {
            $p = Join-Path $script:CCA_HOME $f
            if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination (Join-Path $snap "cca\$f") }
        }
        $snaps = @(Get-CcaSnapshots)
        $old = @()
        # A snapshot with a failed folder must not push out the good older ones.
        if ($snaps.Count -gt $keep -and $bad -eq 0) { $old = @($snaps | Select-Object -Skip $keep) }
        foreach ($o in $old) { Remove-Item -LiteralPath (Join-Path $root $o) -Recurse -Force }
        $leaf = Split-Path $snap -Leaf
        Add-Content -LiteralPath (Join-Path $root 'backup.log') -Value ("{0} {1} accounts={2} folders={3} failed={4} pruned={5}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $leaf, $accts, $dirs, $bad, $old.Count)
        if (-not $quiet) { Write-Host "Backup ${leaf}: $accts accounts, $dirs folders. Keeping the newest $keep." }
        # cca.zsh ends _cca_backup with `(( bad == 0 ))`: a folder it could not copy fails the backup.
        if ($bad) { Set-CcaFailed }
    } finally {
        Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-CcaRestore($a) {
    $usage = 'usage: cca restore <name> [snapshot] [--dry-run] [--account <uuid>]'
    $dry = $false
    $acct = ''
    $pos = @()
    for ($i = 0; $i -lt $a.Count; $i++) {
        $arg = [string]$a[$i]
        if ($arg -ceq '-n' -or $arg -ceq '--dry-run') { $dry = $true }
        elseif ($arg -ceq '--account') {
            if ($i + 1 -ge $a.Count -or -not [string]$a[$i + 1]) { Write-CcaFail "${usage}: --account needs a value"; return }
            $i++
            $acct = [string]$a[$i]
        }
        else { $pos += $arg }
    }
    $name = if ($pos.Count) { $pos[0] } else { '' }
    $snapname = if ($pos.Count -gt 1) { $pos[1] } else { '' }
    if (-not (Test-CcaExists $name) -or $pos.Count -gt 2) { Write-CcaFail ("$usage. Accounts: " + ((Get-CcaProfiles) -join ', ')); return }
    $procId = Get-CcaAppPid $name
    if ($procId) { Write-CcaFail "the Claude app for '$name' is open (PID $procId). Quit it first."; return }
    $d = Get-CcaDataDirs $name
    $root = Join-Path $script:CCA_HOME 'backups'
    if ($snapname) {
        if ($snapname -notmatch '^\d{4}-\d{2}-\d{2}_\d{6}(-\d+)?$' -or -not (Test-Path -LiteralPath (Join-Path $root "$snapname\$name"))) {
            Write-CcaFail "snapshot '$snapname' has nothing for '$name'. See: cca backup list"
            return
        }
    } else {
        foreach ($s in (Get-CcaSnapshots)) {
            if (Test-Path -LiteralPath (Join-Path $root "$s\$name")) { $snapname = $s; break }
        }
    }
    $src = $null
    if ($name -cne (Get-CcaDefaultName)) {
        if (-not $acct) { $acct = Get-CcaAccountUuid $name }
        if ($acct -cmatch '^[0-9A-Za-z-]+$') {
            $cand = Join-Path $script:CCA_MAIN_APP_DATA "claude-code-sessions\$acct"
            if (Test-Path -LiteralPath $cand) { $src = $cand }
        }
    }
    if (-not $snapname -and -not $src) {
        Write-CcaFail "no backup has '$name', and the main Claude app has none of its sessions. See: cca backup list"
        return
    }
    $c = @{ sess = 0; tr = 0; bad = 0; old = 0; dry = $dry; would = New-Object System.Collections.ArrayList }
    $tomb = 0
    if ($snapname) {
        Copy-CcaMissing (Join-Path $root "$snapname\$name\projects") $d.Projects 'tr' $c
        Copy-CcaMissing (Join-Path $root "$snapname\$name\claude-code-sessions") $d.Sessions 'sess' $c
    }
    if ($src) {
        $desk = Join-Path $script:CCA_HOME "desktop\$name"
        if (-not $dry) {
            New-Item -ItemType Directory -Force -Path $desk | Out-Null
            if (-not (Test-Path -LiteralPath $desk -PathType Container)) { Write-CcaFail "could not make $desk"; return }
        }
        Copy-CcaMissing $src (Join-Path $d.Sessions $acct) 'sess' $c
        # The transcripts those sessions point to.
        $from = Join-Path $script:CCA_MAIN_DIR 'projects'
        foreach ($f in (Get-ChildItem -LiteralPath $src -Recurse -File -Filter 'local_*.json' -Force)) {
            try { $id = (Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json).cliSessionId } catch { continue }
            if ($id -notmatch '^[A-Za-z0-9_-]+$') { continue }
            foreach ($t in (Get-ChildItem -Path (Join-Path $from "*\$id.jsonl") -ErrorAction SilentlyContinue)) {
                $slug = $t.Directory.Name
                $dst = Join-Path $d.Projects "$slug\$id.jsonl"
                if (Test-Path -LiteralPath $dst) { $c.old++ }
                else {
                    if (-not $dry) {
                        New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
                        Copy-Item -LiteralPath $t.FullName -Destination $dst
                    }
                    $c.tr++
                }
                $sub = Join-Path $t.Directory.FullName $id
                if (Test-Path -LiteralPath $sub -PathType Container) { Copy-CcaMissing $sub (Join-Path $d.Projects "$slug\$id") 'none' $c }
            }
        }
    }
    # A session that was logged out of has a 'deleted' mark next to it, which hides it.
    # (A dry run also looks at the sessions that would be copied.)
    $sessFiles = @()
    if (Test-Path -LiteralPath $d.Sessions) {
        $sessFiles = @(Get-ChildItem -LiteralPath $d.Sessions -Recurse -File -Filter 'local_*.json' -Force | ForEach-Object { $_.FullName })
    }
    foreach ($p in ($sessFiles + @($c.would))) {
        $leaf = Split-Path $p -Leaf
        $id = $leaf.Substring('local_'.Length, $leaf.Length - 'local_'.Length - '.json'.Length)
        $mark = Join-Path (Split-Path $p) "deleted_$id"
        if (Test-Path -LiteralPath $mark -PathType Leaf) {
            if ($dry) { $tomb++; continue }
            try { Move-CcaToTrash $mark; $tomb++ } catch { $c.bad++ }
        }
    }
    $from = if ($snapname) { $snapname } else { 'the main Claude app' }
    if ($snapname -and $src) { $from += ' and the main Claude app' }
    if ($dry) {
        Write-Host "Would restore '$name' from ${from}: $($c.sess) sessions, $($c.tr) transcripts, $tomb deleted marks to move to the Recycle Bin. Nothing was changed."
    } else {
        Write-Host "Restored '$name' from ${from}: $($c.sess) sessions, $($c.tr) transcripts, $tomb deleted marks moved to the Recycle Bin. Nothing was overwritten."
    }
    if ($c.old) { Write-Host "Already there, left as is: $($c.old) files." }
    # cca.zsh ends _cca_restore with `(( bad == 0 ))`.
    if ($c.bad) { Set-CcaFailed }
}

# A daily backup at 13:00 as a Task Scheduler job.
function Invoke-CcaAutobackup($a) {
    $arg = if ($a.Count) { $a[0] } else { '' }
    $task = 'cca-backup'
    switch ($arg) {
        'on' {
            $ps = (Get-Process -Id $PID).Path
            $cmd = ". '$($script:CCA_HOME)\cca.ps1'; cca backup --quiet"
            $action = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -WindowStyle Hidden -Command `"$cmd`""
            $trigger = New-ScheduledTaskTrigger -Daily -At '13:00'
            $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable
            try {
                Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -Force -ErrorAction Stop | Out-Null
            } catch { Write-CcaFail "Task Scheduler could not create the job: $($_.Exception.Message)"; return }
            Write-Host 'Autobackup on: every day at 13:00 (a missed run happens at the next start).'
        }
        'off' {
            Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
            Write-Host 'Autobackup off.'
        }
        'status' {
            $on = [bool](Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)
            $newest = @(Get-CcaSnapshots) | Select-Object -First 1
            Write-Host ("Autobackup: {0}. Newest backup: {1}" -f $(if ($on) { 'on' } else { 'off' }), $(if ($newest) { $newest } else { 'none' }))
        }
        default { Write-CcaFail 'usage: cca autobackup on|off|status' }
    }
}

# ---- Codex CLI profiles (beta) -----------------------------------------
# `cca codex ...` keeps several OpenAI Codex CLI accounts apart the way Codex
# supports it: one CODEX_HOME folder per profile, in
# ~\.claude-accounts\codex\homes\<name>. Codex signs in, stores the login and
# signs out on its own (codex login, login status, logout). CCA never opens
# auth.json, the Credential Manager, the Keychain or ~\.codex.
# Which profile the `codex` wrapper uses, first match wins:
#   1. CODEX_HOME already set (left as it is)
#   2. `cca codex use <name>` in this terminal
#   3. a folder bound with `cca codex bind <name>` (that folder or a parent)
#   4. the Codex default (`cca codex default <name>`)
#   5. none: Codex runs with its own ~\.codex
# The wrapper exists only after `cca codex wrapper on`, so a `codex` of your own
# stays untouched. Same behaviour as cca.zsh. Windows stays beta until it is
# checked with the real Codex there.

# Variables that would bypass or move a profile's own login and state. They are
# removed for every codex that cca starts.
$script:CCA_CODEX_SCRUB = @('CODEX_SQLITE_HOME', 'CODEX_API_KEY', 'CODEX_ACCESS_TOKEN',
    'OPENAI_FEDERATION_RULE_ID', 'OPENAI_IDENTITY_TOKEN_FILE', 'OPENAI_WORKLOAD_IDENTITY_CONTEXT')

function Test-CcaWindows { [Environment]::OSVersion.Platform -eq 'Win32NT' }

# Sets an environment variable of this process, or removes it for $null or ''.
# [Environment]::SetEnvironmentVariable(name, $null) leaves an empty variable
# under PowerShell 7, so a removal goes through the Env: drive.
function Set-CcaEnvVar([string]$name, $value) {
    if ($null -eq $value -or [string]$value -eq '') { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
    else { [Environment]::SetEnvironmentVariable($name, [string]$value) }
}

# Get-CcaFullPath, except that a root folder (C:\ or /) keeps its separator.
function Get-CcaCodexFullPath([string]$p) {
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path (Get-Location).ProviderPath $p }
    $f = [IO.Path]::GetFullPath($p)
    $t = $f.TrimEnd('\', '/')
    if (-not $t -or $t.EndsWith(':')) { $f } else { $t }
}

function Get-CcaCodexRoot { Join-Path (Get-CcaFullPath $script:CCA_HOME) 'codex' }

function Get-CcaCodexBindFile { Join-Path (Get-CcaCodexRoot) 'bindings' }

function Test-CcaCodexValid([string]$name) { (Test-CcaValid $name) -and $name.Length -le 32 }

function Get-CcaCodexHome([string]$name) { Join-Path (Join-Path (Get-CcaCodexRoot) 'homes') $name }

function Test-CcaCodexExists([string]$name) {
    (Test-CcaCodexValid $name) -and (Test-Path -LiteralPath (Get-CcaCodexHome $name) -PathType Container)
}

# Profile names, in the same order on every system.
function Get-CcaCodexNames {
    $d = Join-Path (Get-CcaCodexRoot) 'homes'
    if (-not (Test-Path -LiteralPath $d -PathType Container)) { return }
    [string[]]$n = @(Get-ChildItem -LiteralPath $d -Directory | ForEach-Object { $_.Name })
    [Array]::Sort($n, [StringComparer]::Ordinal)
    $n
}

# The Codex default profile, or $null.
function Get-CcaCodexDefault {
    $f = Join-Path (Get-CcaCodexRoot) 'default-name'
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { return $null }
    $n = Get-Content -LiteralPath $f -Raw
    if ($n) { $n = $n.Trim() }
    if ($n) { $n } else { $null }
}

# The codex program: $env:CCA_CODEX_BIN, else `codex` on PATH as a program
# (codex.exe, or npm's codex.cmd; never npm's codex.ps1 or a function, so the
# wrapper cannot call itself). $null when there is none.
function Get-CcaCodexBin {
    $b = [Environment]::GetEnvironmentVariable('CCA_CODEX_BIN')
    if ($b) {
        if (Test-Path -LiteralPath $b -PathType Leaf) { return $b }
        return $null
    }
    $c = Get-Command codex -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { $c.Source } else { $null }
}

# codex not found: exit code 127, the shell's code for a missing command, so a
# script can tell it from codex's own exit code 2 for bad arguments (WP0).
function Write-CcaCodexNoBin {
    Write-CcaErr 'codex not found. Install the Codex CLI, or set CCA_CODEX_BIN to its path.'
    $global:LASTEXITCODE = 127
}

function Write-CcaCodexHint {
    $n = @(Get-CcaCodexNames)
    if ($n.Count) { Write-CcaErr ('Codex profiles: ' + ($n -join ', ')) }
    else { Write-CcaErr 'no Codex profiles yet. Create one: cca codex add <name>' }
}

# Runs $block with CODEX_HOME set for profile $name ('' = none: CODEX_HOME
# removed) and the variables in CCA_CODEX_SCRUB removed, then puts every one back.
function Invoke-CcaCodexEnv([string]$name, [scriptblock]$block) {
    $vars = @('CODEX_HOME') + $script:CCA_CODEX_SCRUB
    $old = @{}
    foreach ($v in $vars) { $old[$v] = [Environment]::GetEnvironmentVariable($v) }
    try {
        foreach ($v in $script:CCA_CODEX_SCRUB) { Set-CcaEnvVar $v $null }
        if ($name) { Set-CcaEnvVar 'CODEX_HOME' (Get-CcaCodexHome $name) } else { Set-CcaEnvVar 'CODEX_HOME' $null }
        & $block
    } finally {
        foreach ($v in $vars) { Set-CcaEnvVar $v $old[$v] }
    }
}

# Runs codex in this terminal with profile $name ('' = none), so its output,
# input and exit code are codex's own.
function Invoke-CcaCodexExec([string]$name, $codexArgs) {
    if ($null -eq $codexArgs) { $codexArgs = @() }
    $bin = Get-CcaCodexBin
    if (-not $bin) { Write-CcaCodexNoBin; return }
    $block = { & $bin @codexArgs }.GetNewClosure()
    Invoke-CcaCodexEnv $name $block
}

# Starts codex for profile $name as a process of its own, with no window, its
# input and output redirected and the same environment rules as above. Nothing
# in this terminal changes, $LASTEXITCODE included. Returns the process or $null.
function Start-CcaCodexProc([string]$name, [string]$argLine) {
    $bin = Get-CcaCodexBin
    if (-not $bin) { return $null }
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $bin
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($v in $script:CCA_CODEX_SCRUB) { [void]$psi.EnvironmentVariables.Remove($v) }
    $psi.EnvironmentVariables['CODEX_HOME'] = Get-CcaCodexHome $name
    try { [Diagnostics.Process]::Start($psi) } catch { $null }
}

# Runs `codex <argLine>` for profile $name without output and returns its exit
# code, or $null when it could not run or took longer than $ms.
function Invoke-CcaCodexQuiet([string]$name, [string]$argLine, [int]$ms = 60000) {
    $p = Start-CcaCodexProc $name $argLine
    if (-not $p) { return $null }
    try {
        $p.StandardInput.Close()
        $p.BeginOutputReadLine()
        $p.BeginErrorReadLine()
        if (-not $p.WaitForExit($ms)) {
            try { $p.Kill() } catch {}
            return $null
        }
        $p.WaitForExit()
        return $p.ExitCode
    } catch {
        return $null
    } finally {
        $p.Dispose()
    }
}

# $true, $false, or $null when codex is not found, from the exit code of
# `codex login status` (0 = signed in; WP0). A missing home folder also makes
# Codex exit 1, so it is checked first and counts as signed out.
function Test-CcaCodexLogged([string]$name) {
    if (-not (Test-Path -LiteralPath (Get-CcaCodexHome $name) -PathType Container)) { return $false }
    if (-not (Get-CcaCodexBin)) { return $null }
    $rc = Invoke-CcaCodexQuiet $name 'login status'
    if ($null -eq $rc) { return $null }
    $rc -eq 0
}

# Reads app-server lines until the reply to request $id, or until $end.
# Returns that line, or $null.
function Read-CcaCodexReply($p, [datetime]$end, [int]$id) {
    while ($true) {
        $ms = [int](($end - (Get-Date)).TotalMilliseconds)
        if ($ms -le 0) { return $null }
        $t = $p.StandardOutput.ReadLineAsync()
        if (-not $t.Wait($ms)) { return $null }
        $line = $t.Result
        if ($null -eq $line) { return $null }
        if ($line -match ('"id"\s*:\s*' + $id + '[^0-9]')) { return $line }
    }
}

# Profile $name's signed-in account as "a***@example.com (plan)", asked from
# Codex's own app-server (account/read without a token refresh). $null when it
# cannot tell within 10 seconds. The full address is never returned.
function Get-CcaCodexIdentity([string]$name) {
    $p = Start-CcaCodexProc $name 'app-server'
    if (-not $p) { return $null }
    $end = (Get-Date).AddSeconds(10)
    $line = $null
    try {
        $p.BeginErrorReadLine()
        $in = $p.StandardInput
        $in.WriteLine('{"method":"initialize","id":0,"params":{"clientInfo":{"name":"cca","title":"CCA","version":"' + $script:CCA_VERSION + '"}}}')
        $in.Flush()
        if (Read-CcaCodexReply $p $end 0) {
            $in.WriteLine('{"method":"initialized","params":{}}')
            $in.WriteLine('{"method":"account/read","id":1,"params":{"refreshToken":false}}')
            $in.Flush()
            $line = Read-CcaCodexReply $p $end 1
        }
    } catch {
        $line = $null
    } finally {
        # Codex stops when its input closes; the kill is for one that does not.
        try { $p.StandardInput.Close() } catch {}
        try { if (-not $p.WaitForExit(2000)) { $p.Kill() } } catch {}
        $p.Dispose()
    }
    if (-not $line) { return $null }
    $email = $null
    $plan = $null
    if ($line -match '"email"\s*:\s*"([^"]*)"') { $email = $Matches[1] }
    if ($line -match '"planType"\s*:\s*"([^"]*)"') { $plan = $Matches[1] }
    if (-not $email -and $line -match '"type"\s*:\s*"apiKey"') { return 'an API key' }
    $i = if ($email) { $email.IndexOf('@') } else { -1 }
    if ($i -lt 1 -or $i -ge $email.Length - 1) { return $null }
    $masked = $email.Substring(0, 1) + '***@' + $email.Substring($i + 1)
    if ($plan) { "$masked ($plan)" } else { $masked }
}

# Takes the sign-in lock: one `cca codex login` at a time, because every browser
# sign-in uses the same callback port. A lock whose PowerShell is gone, or that
# this one left behind, is taken over. Returns $true when taken.
function Enter-CcaCodexLock {
    $lock = Join-Path (Get-CcaCodexRoot) '.login.lock'
    try {
        $fs = [IO.File]::Open($lock, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
        $b = [Text.Encoding]::ASCII.GetBytes([string]$PID)
        $fs.Write($b, 0, $b.Length)
        $fs.Close()
        return $true
    } catch {}
    $old = $null
    try { $old = ([string](Get-Content -LiteralPath $lock -Raw)).Trim() } catch {}
    if ($old -match '^\d{1,9}$' -and [int]$old -ne $PID -and (Get-Process -Id ([int]$old) -ErrorAction SilentlyContinue)) {
        Write-CcaFail "another 'cca codex login' is running (PID $old). Finish it first."
        return $false
    }
    Write-CcaFile $lock ([string]$PID)
    $true
}

# Prints the store CCA wrote into profile $name's config.toml.
function Get-CcaCodexStore([string]$name) {
    $f = Join-Path (Get-CcaCodexHome $name) 'config.toml'
    if (Test-Path -LiteralPath $f -PathType Leaf) {
        foreach ($line in (Get-Content -LiteralPath $f)) {
            if ($line -cmatch '^\s*cli_auth_credentials_store\s*=\s*"(file|keyring|auto|ephemeral)"') { return $Matches[1] }
        }
    }
    'unknown'
}

# The folders bound to profile $name.
function Get-CcaCodexFolders([string]$name) {
    Get-CcaBindings (Get-CcaCodexBindFile) | Where-Object { $_.Name -ceq $name } | ForEach-Object { [string]$_.Path }
}

# The profile `codex` uses here: @{ Name; Why }. Name is '' for none (Codex's
# own ~\.codex) and '-env-' when CODEX_HOME is already set ('-env-' is not a
# valid profile name, so it cannot clash).
function Resolve-CcaCodexProfile {
    if ($env:CODEX_HOME) { return [pscustomobject]@{ Name = '-env-'; Why = 'CODEX_HOME from the environment' } }
    $use = $global:CCA_CODEX_ACCOUNT
    if (-not $use) { $use = $env:CCA_CODEX_ACCOUNT }
    if ($use) { return [pscustomobject]@{ Name = [string]$use; Why = 'set in this terminal' } }
    $hit = Get-CcaBound (Get-Location).ProviderPath (Get-CcaCodexBindFile)
    if ($hit) { return [pscustomobject]@{ Name = $hit.Name; Why = "folder $($hit.Path)" } }
    $d = Get-CcaCodexDefault
    if ($d) { return [pscustomobject]@{ Name = $d; Why = 'default' } }
    [pscustomobject]@{ Name = ''; Why = "Codex's own ~\.codex" }
}

# One line of JSON, plain ASCII whatever the console code page is.
function ConvertTo-CcaCodexJson($doc) {
    $json = ConvertTo-Json -InputObject $doc -Depth 6 -Compress
    [regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

# Makes folders private to this user where pwsh runs on macOS. On Windows the
# folders under the user profile already are.
function Set-CcaCodexPrivate([string[]]$paths, [string]$mode = '700') {
    if (Test-CcaWindows) { return }
    & chmod $mode @paths
}

function Invoke-CcaCodexAdd($a) {
    $a = @($a)
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    $usage = 'usage: cca codex add <name> [--store keyring|file|auto]'
    if (-not (Test-CcaCodexValid $name) -or $a.Count -gt 3) { Write-CcaFail "$usage  (name: a-z, 0-9, - and _, at most 32)"; return }
    # The default store: a file on Windows until the Credential Manager is checked
    # with Codex there; the Keychain on macOS (decision D2).
    $store = if (Test-CcaWindows) { 'file' } else { 'keyring' }
    if ($a.Count -gt 1) {
        if ($a.Count -eq 3 -and $a[1] -ceq '--store' -and $a[2] -cin 'keyring', 'file', 'auto') { $store = [string]$a[2] }
        else { Write-CcaFail $usage; return }
    }
    if (Test-CcaCodexExists $name) { Write-CcaFail "Codex profile '$name' already exists. To sign in again: cca codex login $name"; return }
    $dir = Get-CcaCodexHome $name
    $sock = Join-Path (Join-Path $dir 'ipc') 'ipc.sock'
    # Bytes, not characters: the socket path limit is 104 bytes on macOS (Phase 0 R6).
    $sockBytes = [Text.Encoding]::UTF8.GetByteCount($sock)
    if ($sockBytes -gt 100) {
        # Names are ASCII, so a name of $max characters is the longest that fits. Below
        # one character the name is not the problem: CCA_HOME is too long.
        $max = 100 - $sockBytes + $name.Length
        if ($max -ge 1) {
            Write-CcaFail "the folder for '$name' is too deep for Codex ($dir): its socket path would pass the system limit. Use a name of at most $max characters."
        } else {
            Write-CcaFail "the folder for '$name' is too deep for Codex ($dir): its socket path would pass the system limit even with a one-letter name, because CCA_HOME is long. Set CCA_HOME to a shorter folder."
        }
        return
    }
    try {
        New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop | Out-Null
        $root = Get-CcaCodexRoot
        Set-CcaCodexPrivate @((Get-CcaFullPath $script:CCA_HOME), $root, (Join-Path $root 'homes'), $dir)
        $cfg = Join-Path $dir 'config.toml'
        Write-CcaFile $cfg "cli_auth_credentials_store = `"$store`"`n"
        Set-CcaCodexPrivate @($cfg) '600'
    } catch {
        Write-CcaFail "could not create $dir"
        return
    }
    Write-Host "Created Codex profile '$name' (login stored in: $store)."
    Write-Host "Sign in: cca codex login $name"
}

function Invoke-CcaCodexLogin($a) {
    $a = @($a)
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    $usage = 'usage: cca codex login <name> [--device-auth]'
    if (-not (Test-CcaCodexExists $name)) { Write-CcaFail $usage; Write-CcaCodexHint; return }
    $extra = @()
    if ($a.Count -eq 2 -and $a[1] -ceq '--device-auth') { $extra = @('--device-auth') }
    elseif ($a.Count -ne 1) { Write-CcaFail $usage; return }
    if ($env:CODEX_SANDBOX) { Write-CcaFail 'this terminal runs inside a Codex sandbox. Sign in from a normal terminal.'; return }
    if (-not (Get-CcaCodexBin)) { Write-CcaCodexNoBin; return }
    if (-not (Enter-CcaCodexLock)) { return }
    $rc = 0
    try {
        Write-Host "Signing in Codex profile '$name'. The browser tab Codex opens uses the account that browser is signed in to."
        Write-Host "For a second account, sign that browser out of OpenAI first, then sign in with the other account."
        Invoke-CcaCodexExec $name (@('login') + $extra)
        $rc = $global:LASTEXITCODE
    } finally {
        # Also after Ctrl-C.
        Remove-Item -LiteralPath (Join-Path (Get-CcaCodexRoot) '.login.lock') -Force -ErrorAction SilentlyContinue
    }
    if ($rc -ne 0) { return }
    $id = Get-CcaCodexIdentity $name
    if (-not $id) { $id = 'an account Codex did not name' }
    Write-Host "Codex profile '$name' is signed in as: $id"
    Write-Host "If that is the wrong account: cca codex logout $name, then sign in again."
}

function Show-CcaCodexList($a) {
    $a = @($a)
    $def = Get-CcaCodexDefault
    $names = @(Get-CcaCodexNames)
    $wrap = Test-Path -LiteralPath (Join-Path (Get-CcaCodexRoot) 'wrapper')
    $found = [bool](Get-CcaCodexBin)
    if ($a.Count -eq 1 -and $a[0] -ceq '--json') {
        $profs = @()
        foreach ($n in $names) {
            $profs += [ordered]@{
                name = $n; home = (Get-CcaCodexHome $n); store = (Get-CcaCodexStore $n)
                loggedIn = (Test-CcaCodexLogged $n); isDefault = ($n -ceq $def)
                folders = @(Get-CcaCodexFolders $n)
            }
        }
        $doc = [ordered]@{
            version = 1; root = (Get-CcaCodexRoot); codexFound = $found
            default = $def; wrapper = $wrap; profiles = $profs
        }
        ConvertTo-CcaCodexJson $doc
        return
    }
    if ($a.Count) { Write-CcaFail 'usage: cca codex list [--json]'; return }
    if (-not $names.Count) { 'No Codex profiles yet. Create one: cca codex add <name>'; return }
    $here = (Resolve-CcaCodexProfile).Name
    foreach ($n in $names) {
        $l = Test-CcaCodexLogged $n
        $state = if ($l -eq $true) { 'signed in' } elseif ($l -eq $false) { 'signed out' } else { 'login unknown (codex not found)' }
        $mark = if ($n -ceq $here) { '*' } else { ' ' }
        $f = @(Get-CcaCodexFolders $n)
        $tail = if ($f.Count) { '  ' + ($f -join ', ') } else { '' }
        '{0} {1,-14} {2,-8} {3}{4}' -f $mark, $n, (Get-CcaCodexStore $n), $state, $tail
    }
    $d = if ($def) { $def } else { "none (Codex's own ~\.codex)" }
    $w = if ($wrap) { 'on' } else { 'off' }
    "Default: $d. Wrapper: $w."
}

function Show-CcaCodexStatus($a) {
    $name = $null
    $json = $false
    foreach ($x in @($a)) {
        if ($x -ceq '--json') { $json = $true }
        elseif (-not $name) { $name = [string]$x }
        else { Write-CcaFail 'usage: cca codex status [<name>] [--json]'; return }
    }
    if ($name) {
        if (-not (Test-CcaCodexExists $name)) { Write-CcaFail "no Codex profile '$name'. See: cca codex list"; return }
        $why = 'named in the command'
    } else {
        $r = Resolve-CcaCodexProfile
        $name = $r.Name
        $why = $r.Why
    }
    $found = [bool](Get-CcaCodexBin)
    # Read by every profile alike (Phase 0 R3). Not yet checked on Windows.
    $cands = @(Join-Path (Join-Path $HOME '.agents') 'skills')
    if (-not (Test-CcaWindows)) { $cands += '/etc/codex' }
    $roots = @($cands | Where-Object { Test-Path -LiteralPath $_ })
    [string[]]$envs = @(Get-ChildItem Env: | Where-Object { $_.Name -like 'OPENAI_*' -and $script:CCA_CODEX_SCRUB -notcontains $_.Name } | ForEach-Object { $_.Name })
    [Array]::Sort($envs, [StringComparer]::Ordinal)
    $dir = $null
    $store = $null
    $logged = $null
    $id = $null
    $missing = $false
    # Only CCA's own profiles are checked. ~\.codex and a CODEX_HOME set by hand
    # are left alone: even `codex login status` writes into the folder it checks.
    if ($name -and $name -cne '-env-') {
        $dir = Get-CcaCodexHome $name
        if (Test-CcaCodexExists $name) {
            $store = Get-CcaCodexStore $name
            $logged = Test-CcaCodexLogged $name
            if ($logged -eq $true) { $id = Get-CcaCodexIdentity $name }
        } else {
            # `cca codex use`, a binding or the default names a profile whose folder
            # is gone (or a name that cannot be a profile). That is not "signed out",
            # and codex is not started for it.
            $missing = $true
        }
    } elseif ($name -ceq '-env-') {
        $dir = $env:CODEX_HOME
    }
    if ($json) {
        $jn = if ($name -and $name -cne '-env-') { $name } else { $null }
        $doc = [ordered]@{
            version = 1; name = $jn; reason = $why; home = $dir; homeMissing = $missing
            store = $store; loggedIn = $logged; account = $id; codexFound = $found
            sharedRoots = @($roots); env = @($envs)
        }
        ConvertTo-CcaCodexJson $doc
        return
    }
    if ($name -ceq '-env-') {
        Write-Host "Codex profile: none of CCA's. CODEX_HOME is set in this terminal: $dir (CCA leaves it alone)"
    } elseif (-not $name) {
        Write-Host "Codex profile: none. Codex uses its own ~\.codex (CCA does not look at it)."
    } else {
        Write-Host "Codex profile: $name  ($why)"
        Write-Host "  Folder:  $dir"
        if ($missing) {
            Write-Host "  Its folder is missing, so codex cannot run with it. Make it again: cca codex add $name"
        } else {
            Write-Host "  Login stored in: $store"
            if ($logged -eq $true) {
                $who = if ($id) { $id } else { 'an account Codex did not name' }
                Write-Host "  Signed in as: $who"
            } elseif ($logged -eq $false) {
                Write-Host "  Signed out. Sign in: cca codex login $name"
            } else {
                Write-Host '  Sign-in state unknown: codex not found'
            }
        }
    }
    if (-not $found) { Write-Host 'codex not found. Install the Codex CLI, or set CCA_CODEX_BIN to its path.' }
    if ($roots.Count) { Write-Host "Shared by every Codex profile: $($roots -join ', ')" }
    if ($envs.Count) { Write-Host "Set in this terminal and passed to Codex: $($envs -join ', '). Codex may use a key instead of the profile's sign-in." }
}

function Invoke-CcaCodexUse($a) {
    $a = @($a)
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    if ($name -ceq '') {
        $cur = $global:CCA_CODEX_ACCOUNT
        if (-not $cur) { $cur = $env:CCA_CODEX_ACCOUNT }
        if ($cur) { Write-Host "This terminal uses Codex profile: $cur  (cca codex use --clear to stop)" }
        else { Write-Host 'This terminal follows Codex folder bindings and the Codex default. Set one with: cca codex use <name>' }
        return
    }
    if ($name -cin '--clear', '-', 'off') {
        Remove-Variable -Name CCA_CODEX_ACCOUNT -Scope Global -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath Env:CCA_CODEX_ACCOUNT -ErrorAction SilentlyContinue
        Write-Host 'This terminal follows Codex folder bindings and the Codex default again.'
        return
    }
    if (-not (Test-CcaCodexExists $name)) { Write-CcaFail "no Codex profile '$name'. See: cca codex list"; return }
    $global:CCA_CODEX_ACCOUNT = $name
    Write-Host "This terminal now uses Codex profile: $name"
}

function Invoke-CcaCodexBind($a) {
    $a = @($a)
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    if (-not $name) { Write-CcaFail 'usage: cca codex bind <name> [folder]'; return }
    if (-not (Test-CcaCodexExists $name)) { Write-CcaFail "no Codex profile '$name'. See: cca codex list"; return }
    $dir = if ($a.Count -gt 1) { [string]$a[1] } else { (Get-Location).ProviderPath }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { Write-CcaFail "not a folder: $dir"; return }
    $dir = Get-CcaCodexFullPath (Resolve-Path -LiteralPath $dir).ProviderPath
    $f = Get-CcaCodexBindFile
    $keep = @(Get-CcaBindings $f | Where-Object { (Get-CcaFullPath $_.Path) -ine $dir })
    $keep += [pscustomobject]@{ Path = $dir; Name = $name }
    Save-CcaBindings $keep $f
    Write-Host "$dir and its subfolders now use Codex profile: $name"
}

function Invoke-CcaCodexUnbind($a) {
    $a = @($a)
    $arg = if ($a.Count) { [string]$a[0] } else { (Get-Location).ProviderPath }
    $dir = Get-CcaCodexFullPath $arg
    $f = Get-CcaCodexBindFile
    $all = @(Get-CcaBindings $f)
    $mine = @($all | Where-Object { (Get-CcaFullPath $_.Path) -ieq $dir })
    if ($mine.Count) {
        Save-CcaBindings @($all | Where-Object { (Get-CcaFullPath $_.Path) -ine $dir }) $f
        Write-Host "Removed the Codex binding on $dir"
        return
    }
    $hit = Get-CcaBound $dir $f
    if ($hit) { Write-CcaFail "$dir has no Codex binding of its own; it follows $($hit.Path) ($($hit.Name))" }
    else { Write-CcaFail "no Codex binding on $dir" }
}

function Invoke-CcaCodexDefault($a) {
    $a = @($a)
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    $f = Join-Path (Get-CcaCodexRoot) 'default-name'
    if ($name -ceq '') {
        $d = Get-CcaCodexDefault
        if ($d) { Write-Host "Codex default profile: $d" }
        else { Write-Host 'No Codex default: outside bound folders, codex uses its own ~\.codex.' }
        return
    }
    if ($name -ceq '--clear') {
        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
        Write-Host 'No Codex default now: outside bound folders, codex uses its own ~\.codex.'
        return
    }
    if (-not (Test-CcaCodexExists $name)) { Write-CcaFail "no Codex profile '$name'. See: cca codex list"; return }
    Write-CcaFile $f "$name`n"
    Write-Host "Codex default profile: $name"
}

# Runs codex with the profile used here: the `codex` wrapper, and
# `cca codex run` without a name.
function Invoke-CcaCodexWrap($codexArgs) {
    if ($null -eq $codexArgs) { $codexArgs = @() }
    $r = Resolve-CcaCodexProfile
    $quiet = $env:CCA_QUIET -or [Console]::IsErrorRedirected
    if ($r.Name -ceq '-env-') {
        if (-not $quiet) { [Console]::Error.WriteLine("$([char]27)[2mcodex: using CODEX_HOME from the environment$([char]27)[0m") }
        $bin = Get-CcaCodexBin
        if (-not $bin) { Write-CcaCodexNoBin; return }
        & $bin @codexArgs
        return
    }
    $shown = if ($r.Name) { $r.Name } else { 'none' }
    # A Codex tool shell sets CODEX_THREAD_ID (WP0). Without CODEX_HOME passed on,
    # the parent session's profile cannot be known.
    if ($env:CODEX_THREAD_ID) { Write-CcaErr "warning: this runs inside a Codex session that did not pass CODEX_HOME on, so its profile is unknown; using $shown ($($r.Why))." }
    if ($r.Name -and -not (Test-CcaCodexExists $r.Name)) {
        Write-CcaFail "Codex profile '$($r.Name)' ($($r.Why)) does not exist. See: cca codex list"
        return
    }
    if (-not $quiet) { [Console]::Error.WriteLine("$([char]27)[2mcodex profile: $shown ($($r.Why))$([char]27)[0m") }
    Invoke-CcaCodexExec $r.Name $codexArgs
}

# PowerShell drops an unquoted -- before a function sees it, so `cca codex run
# -- x` reaches cca as `run x`. A quoted '--' still means "no name".
function Invoke-CcaCodexRun($a) {
    $a = @($a)
    if (-not $a.Count -or $a[0] -ceq '--') { Invoke-CcaCodexWrap @($a | Select-Object -Skip 1); return }
    $name = [string]$a[0]
    $rest = @($a | Select-Object -Skip 1)
    if ($rest.Count -and $rest[0] -ceq '--') { $rest = @($rest | Select-Object -Skip 1) }
    if (-not (Test-CcaCodexExists $name)) {
        Write-CcaFail "no Codex profile '$name'. See: cca codex list"
        Write-CcaErr "To run the profile used here with arguments: cca codex run '--' <args> (PowerShell drops an unquoted --)."
        return
    }
    Invoke-CcaCodexExec $name $rest
}

function Invoke-CcaCodexLogout($a) {
    $a = @($a)
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    if (-not (Test-CcaCodexExists $name) -or $a.Count -ne 1) { Write-CcaFail 'usage: cca codex logout <name>'; Write-CcaCodexHint; return }
    if ($env:CODEX_SANDBOX) { Write-CcaFail 'this terminal runs inside a Codex sandbox. Sign out from a normal terminal.'; return }
    Invoke-CcaCodexExec $name @('logout')
}

# Removes a profile: signs it out with Codex (which deletes its auth.json, or its
# Credential Manager or Keychain item), moves its folder to the Recycle Bin and
# drops its bindings and default.
function Invoke-CcaCodexRemove($a) {
    $a = @($a)
    $name = if ($a.Count) { [string]$a[0] } else { '' }
    if (-not (Test-CcaCodexExists $name) -or $a.Count -ne 1) { Write-CcaFail 'usage: cca codex remove <name>'; Write-CcaCodexHint; return }
    if ($env:CODEX_SANDBOX) { Write-CcaFail 'this terminal runs inside a Codex sandbox. Remove the profile from a normal terminal.'; return }
    if (-not (Get-CcaCodexBin)) {
        Write-CcaErr "codex not found, so '$name' cannot be signed out first. Install the Codex CLI (or set CCA_CODEX_BIN), then try again."
        $global:LASTEXITCODE = 127
        return
    }
    $dir = Get-CcaCodexHome $name
    if (Test-CcaWindows) {
        # Windows cannot tell which folder a process uses: ask when any codex runs.
        $pids = @(Get-Process -Name codex -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
        if ($pids.Count) {
            if ([Console]::IsInputRedirected) { Write-CcaFail "Codex is running (PID $($pids -join ', ')). Quit it first, then try again."; return }
            $ans = Read-Host "Codex is running (PID $($pids -join ', ')). If it uses profile '$name', quit it first. Remove '$name' anyway? [y/N]"
            if ($ans -notmatch '^(y|yes)$') { Write-CcaFail "'$name' was not removed."; return }
        }
    } elseif (Get-Command lsof -CommandType Application -ErrorAction SilentlyContinue) {
        $pids = @(& lsof -t +D $dir 2>$null | Where-Object { $_ })
        $global:LASTEXITCODE = 0
        if ($pids.Count) { Write-CcaFail "Codex is using profile '$name' (PID $($pids -join ', ')). Quit it first."; return }
    }
    [void](Invoke-CcaCodexQuiet $name 'logout')
    if ((Test-CcaCodexLogged $name) -ne $false) {
        Write-CcaFail "could not sign out '$name', so it was not removed. Try: cca codex logout $name"
        return
    }
    $eap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Stop'
        Move-CcaToTrash $dir
    } catch {
        Write-CcaFail "could not move $dir to the Recycle Bin: $($_.Exception.Message)"
        return
    } finally {
        $ErrorActionPreference = $eap
    }
    $f = Get-CcaCodexBindFile
    if (Test-Path -LiteralPath $f) { Save-CcaBindings @(Get-CcaBindings $f | Where-Object { $_.Name -cne $name }) $f }
    if ((Get-CcaCodexDefault) -ceq $name) { Remove-Item -LiteralPath (Join-Path (Get-CcaCodexRoot) 'default-name') -Force -ErrorAction SilentlyContinue }
    if ($global:CCA_CODEX_ACCOUNT -ceq $name) { Remove-Variable -Name CCA_CODEX_ACCOUNT -Scope Global -ErrorAction SilentlyContinue }
    Write-Host "Removed Codex profile '$name': signed out and moved its folder to the Recycle Bin."
}

# Defines the `codex` wrapper in this session.
function Enable-CcaCodexWrapper {
    function global:codex {
        $script:CCA_FAILED = $false
        $global:LASTEXITCODE = 0
        try { Invoke-CcaCodexWrap $args }
        finally { if ($script:CCA_FAILED) { $global:LASTEXITCODE = 1 } }
    }
    $global:CCA_CODEX_WRAPPED = $true
}

function Disable-CcaCodexWrapper {
    if (-not $global:CCA_CODEX_WRAPPED) { return }
    Remove-Item -LiteralPath Function:codex -ErrorAction SilentlyContinue
    Remove-Variable -Name CCA_CODEX_WRAPPED -Scope Global -ErrorAction SilentlyContinue
}

function Invoke-CcaCodexWrapper($a) {
    $a = @($a)
    $act = if ($a.Count) { [string]$a[0] } else { 'status' }
    $root = Get-CcaCodexRoot
    $f = Join-Path $root 'wrapper'
    if ($act -ceq 'on') {
        if (Get-Alias -Name codex -ErrorAction SilentlyContinue) { Write-CcaErr "warning: 'codex' is an alias in this session. The alias wins over the wrapper until you remove it." }
        if ((Get-Command codex -CommandType Function -ErrorAction SilentlyContinue) -and -not $global:CCA_CODEX_WRAPPED) {
            Write-CcaErr "warning: 'codex' was a function of yours. The wrapper replaces it in sessions that load cca."
        }
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        Set-CcaCodexPrivate @((Get-CcaFullPath $script:CCA_HOME), $root)
        Write-CcaFile $f ''
        Enable-CcaCodexWrapper
        Write-Host "The codex wrapper is on: 'codex' now uses the Codex profile that applies (cca codex use > folder > default), here and in new terminals."
    } elseif ($act -ceq 'off') {
        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
        Disable-CcaCodexWrapper
        Write-Host "The codex wrapper is off: 'codex' runs as installed. Terminals that are already open keep the wrapper until they restart."
    } elseif ($act -ceq 'status') {
        if (Test-Path -LiteralPath $f) { Write-Host 'The codex wrapper is on.' }
        else { Write-Host 'The codex wrapper is off (cca codex wrapper on to use it).' }
    } else {
        Write-CcaFail 'usage: cca codex wrapper on|off|status'
    }
}

function Show-CcaCodexHelp {
    @'
cca codex - keep several OpenAI Codex CLI accounts apart (beta)

  cca codex [list] [--json]           Codex profiles with sign-in state, default and folders
  cca codex add <name> [--store keyring|file|auto]
                                      create a profile (its own CODEX_HOME folder); does not sign in
  cca codex login <name> [--device-auth]
                                      sign a profile in with Codex's own login
  cca codex status [<name>] [--json]  the profile used here, its account (masked) and shared folders
  cca codex use <name>                use a profile in this terminal   (--clear to stop)
  cca codex bind <name> [folder]      use a profile in a folder and its subfolders
  cca codex unbind [folder]           remove a Codex folder binding
  cca codex default [<name>|--clear]  the profile used everywhere else   (--clear: Codex's own ~\.codex)
  cca codex run [<name>] [args]       run codex once with a profile
                                      (no name: the one used here; quote the dashes: cca codex run '--' args)
  cca codex logout <name>             sign a profile out
  cca codex remove <name>             sign a profile out and move its folder to the Recycle Bin
  cca codex wrapper on|off|status     make plain 'codex' use the profile that applies (off by default)

Order: CODEX_HOME already set > cca codex use > folder binding > Codex default > ~\.codex.
CCA never opens Codex's login files, the Credential Manager or ~\.codex. The ChatGPT desktop app is not covered.
'@ | Write-Host
}

function Invoke-CcaCodex($a) {
    $a = @($a)
    $sub = if ($a.Count) { [string]$a[0] } else { 'list' }
    $rest = @($a | Select-Object -Skip 1)
    if ($sub -cin 'list', 'ls') { Show-CcaCodexList $rest }
    elseif ($sub -ceq 'add') { Invoke-CcaCodexAdd $rest }
    elseif ($sub -ceq 'login') { Invoke-CcaCodexLogin $rest }
    elseif ($sub -ceq 'status') { Show-CcaCodexStatus $rest }
    elseif ($sub -ceq 'use') { Invoke-CcaCodexUse $rest }
    elseif ($sub -ceq 'bind') { Invoke-CcaCodexBind $rest }
    elseif ($sub -ceq 'unbind') { Invoke-CcaCodexUnbind $rest }
    elseif ($sub -ceq 'default') { Invoke-CcaCodexDefault $rest }
    elseif ($sub -ceq 'run') { Invoke-CcaCodexRun $rest }
    elseif ($sub -ceq 'logout') { Invoke-CcaCodexLogout $rest }
    elseif ($sub -cin 'remove', 'rm') { Invoke-CcaCodexRemove $rest }
    elseif ($sub -ceq 'wrapper') { Invoke-CcaCodexWrapper $rest }
    elseif ($sub -cin 'help', '-h', '--help') { Show-CcaCodexHelp }
    else { Write-CcaFail "unknown codex command '$sub'"; Show-CcaCodexHelp }
}

function Show-CcaVersion {
    if ($script:CCA_VERSION -notmatch '^\d+\.\d+\.\d+') { Write-CcaFail "this copy of cca has no valid version ('$($script:CCA_VERSION)')"; return }
    Write-Output "cca $($script:CCA_VERSION)"
}

function Show-CcaHelp {
    @'
cca - switch Claude Code between accounts (Windows)

  cca                        show the account used here, all accounts and bound folders
  cca add <name> [opts]      create an account and log in   (opts: --email you@x.com, --sso)
  cca login <name> [opts]    log in again (expired, or the wrong account)
  cca use <name>             use an account in this terminal   (cca use - to stop)
  cca bind <name> [folder]   always use an account in a folder and its subfolders
  cca unbind [folder]        remove a folder binding
  cca run <name> [args]      run claude once with an account
  cca signin <name>          sign in an account's connectors (MCP servers) from the terminal;
                             use it when a sign-in inside the app lands in another account
  cca router                 macOS only (claude:// links cannot reach an open copy on Windows)
  cca list [--json]          list accounts with their emails (--json: for scripts and the desktop app)
  cca app <name> [color]     make a 'Claude <Name>' Start menu shortcut for the desktop app
                             (colors: red orange yellow green teal blue purple pink gray)
  cca open <name>            open the Claude desktop app for an account (or bring it to the front)
  cca remove <name>          log out an account; move its folders and launcher to the Recycle Bin
  cca backup [--quiet|list]  save every account's conversations (keeps the newest 30)
  cca restore <name> [snap] [-n] [--account <uuid>]
                             bring an account's conversations back (never overwrites; -n: dry run)
  cca autobackup on|off|status   a daily backup at 13:00
  cca codex ...              keep several OpenAI Codex CLI accounts apart (beta): cca codex help
  cca version                show the installed CCA version (also: cca --version)

Order: cca use > folder binding > default account (~\.claude).
Set CCA_QUIET=1 to hide the line 'claude' prints about the account.
'@ | Write-Host
}

function cca {
    $cmd = if ($args.Count) { [string]$args[0] } else { 'status' }
    $rest = @($args | Select-Object -Skip 1)
    # $LASTEXITCODE is the status callers read, desktop/main/cca-shim.ps1 among them
    # (it exits with it). Starting at 0 keeps a stale code from an earlier command
    # out; a native command a cca command runs (claude) leaves its own code here.
    $script:CCA_FAILED = $false
    $global:LASTEXITCODE = 0
    switch ($cmd) {
        'status'  { Show-CcaStatus }
        { $_ -in 'list', 'ls' } { if ($rest.Count -and $rest[0] -ceq '--json') { Show-CcaListJson } else { Show-CcaList } }
        'add'     { Invoke-CcaAdd $rest }
        'login'   { Invoke-CcaLogin $rest }
        'use'     { Invoke-CcaUse $rest }
        'bind'    { Invoke-CcaBind $rest }
        'unbind'  { Invoke-CcaUnbind $rest }
        'run'     { Invoke-CcaRun $rest }
        'signin'  { Invoke-CcaSignin $rest }
        'router'  { Invoke-CcaRouter }
        'app'     { Invoke-CcaApp $rest }
        'open'    { Invoke-CcaOpen $rest }
        { $_ -in 'remove', 'rm' } { Invoke-CcaRemove $rest }
        'import'  { Write-CcaFail "'import' is not available on Windows yet. Use: cca restore <name>" }
        'backup'  { Invoke-CcaBackup $rest }
        'restore' { Invoke-CcaRestore $rest }
        'autobackup' { Invoke-CcaAutobackup $rest }
        'codex'   { Invoke-CcaCodex $rest }
        { $_ -in 'version', '--version' } { Show-CcaVersion }
        { $_ -in 'help', '-h', '--help' } { Show-CcaHelp }
        default   { Write-CcaFail "unknown command '$cmd'"; Show-CcaHelp }
    }
    if ($script:CCA_FAILED) { $global:LASTEXITCODE = 1 }
}

# Wraps `claude` so it runs with the account chosen for this folder or terminal.
function claude {
    $script:CCA_FAILED = $false
    $global:LASTEXITCODE = 0
    # try/finally so the early returns below set the status too.
    try {
        $exe = Get-CcaClaudeExe
        if (-not $exe) { return }
        # Inside Claude Code, keep the account the parent session runs on.
        if ($env:CLAUDECODE) { & $exe @args; return }
        $r = Resolve-CcaAccount
        if (-not (Test-CcaExists $r.Name)) {
            Write-CcaFail "account '$($r.Name)' ($($r.Why)) does not exist. See: cca list"
            return
        }
        if (-not $env:CCA_QUIET -and -not [Console]::IsErrorRedirected) {
            [Console]::Error.WriteLine("$([char]27)[2mclaude account: $($r.Name) ($($r.Why))$([char]27)[0m")
        }
        $claudeArgs = $args
        $block = { & $exe @claudeArgs }.GetNewClosure()
        Invoke-CcaAs $r.Name $block
    } finally {
        if ($script:CCA_FAILED) { $global:LASTEXITCODE = 1 }
    }
}

# The `codex` wrapper exists only while ~\.claude-accounts\codex\wrapper does
# (`cca codex wrapper on`, decision D6); after `wrapper off` a reload drops it.
if (Test-Path -LiteralPath (Join-Path (Join-Path $script:CCA_HOME 'codex') 'wrapper')) { Enable-CcaCodexWrapper }
else { Disable-CcaCodexWrapper }

Register-ArgumentCompleter -CommandName cca -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    $words = @($commandAst.CommandElements | ForEach-Object { $_.ToString() })
    $pos = $words.Count - $(if ($wordToComplete) { 1 } else { 0 })
    $cmds = 'status', 'list', 'add', 'login', 'use', 'bind', 'unbind', 'run', 'signin', 'router', 'app', 'open', 'remove', 'backup', 'restore', 'autobackup', 'codex', 'version', 'help'
    $pick = if ($pos -le 1) { $cmds }
        elseif ($pos -eq 2 -and $words[1] -eq 'codex') { 'list', 'add', 'login', 'status', 'use', 'bind', 'unbind', 'default', 'run', 'logout', 'remove', 'wrapper', 'help' }
        elseif ($pos -eq 3 -and $words[1] -eq 'codex' -and $words[2] -in 'login', 'status', 'use', 'bind', 'default', 'run', 'logout', 'remove', 'rm') { Get-CcaCodexNames }
        elseif ($pos -eq 3 -and $words[1] -eq 'codex' -and $words[2] -in 'list', 'ls') { '--json' }
        elseif ($pos -eq 3 -and $words[1] -eq 'codex' -and $words[2] -eq 'wrapper') { 'on', 'off', 'status' }
        elseif ($pos -eq 2 -and $words[1] -in 'login', 'use', 'bind', 'run', 'signin', 'app', 'open', 'remove', 'restore') { Get-CcaProfiles }
        elseif ($pos -eq 2 -and $words[1] -in 'list', 'ls') { '--json' }
        elseif ($pos -eq 2 -and $words[1] -eq 'backup') { 'list', '--quiet' }
        elseif ($pos -eq 2 -and $words[1] -eq 'autobackup') { 'on', 'off', 'status' }
        elseif ($pos -eq 3 -and $words[1] -eq 'restore') { @(Get-CcaSnapshots) + '--dry-run', '--account' }
        elseif ($pos -ge 4 -and $words[1] -eq 'restore') { '--dry-run', '--account' }
    $pick | Where-Object { $_ -like "$wordToComplete*" } | ForEach-Object { [Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_) }
}

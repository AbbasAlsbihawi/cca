# Behavioural tests for cca.ps1: runs real cca commands in a throwaway CCA_HOME
# and checks what they exit with and what they print. The counterpart of
# tests/run.sh, which covers the zsh side.
#
# Needs no Claude install and no account: every command here either fails on
# purpose, works without one, or runs against a stub `claude` the suite writes. Windows only, because cca.ps1 reaches for the
# Claude app and Task Scheduler. CI runs it on windows-latest under Windows
# PowerShell 5.1, the version cca.ps1 targets.
#
# Usage: powershell -NoProfile -File tests\run.ps1
# Keep this file to 5.1 syntax (no ??, ?. or ternaries) and plain ASCII.

# This suite runs commands that fail on purpose, and Windows PowerShell 5.1
# turns a native command's stderr into a NativeCommandError record. GitHub runs
# a `shell: powershell` step with $ErrorActionPreference = 'stop', so the first
# cca command that reported an error killed the whole run 88 assertions in, with
# no FAIL line and no count to show for it. `2>$null` hides such a record but
# does not stop 5.1 raising it, so the preference is the only lever. PowerShell
# 7 does not promote native stderr this way, which is why this bites on the 5.1
# runner and never locally. Assigning here shadows the caller's value for this
# script alone, so the step's own 'stop' is back the moment the script ends.
$ErrorActionPreference = 'Continue'

# Nothing from the real session may reach cca.ps1: drop every inherited CCA_*
# variable and CLAUDE_CONFIG_DIR before the first test. newbox sets the ones a
# test needs.
Get-ChildItem Env: | Where-Object { $_.Name -like 'CCA_*' } | ForEach-Object { Remove-Item -LiteralPath "Env:\$($_.Name)" }
Remove-Item Env:\CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue
Remove-Variable -Name CCA_ACCOUNT -Scope Global -ErrorAction SilentlyContinue
# The same for Codex: no CODEX_HOME, key or token of the real session may reach
# `cca codex` or the stub codex.
Get-ChildItem Env: | Where-Object { $_.Name -like 'CODEX_*' -or $_.Name -like 'OPENAI_*' } | ForEach-Object { Remove-Item -LiteralPath "Env:\$($_.Name)" }
Remove-Variable -Name CCA_CODEX_ACCOUNT -Scope Global -ErrorAction SilentlyContinue

$repo = Split-Path -Parent $PSScriptRoot
$cca = Join-Path $repo 'cca.ps1'
$shim = Join-Path (Join-Path (Join-Path $repo 'desktop') 'main') 'cca-shim.ps1'
$pshost = (Get-Process -Id $PID).Path
$script:pass = 0
$script:fail = 0
$script:boxes = @()
$script:doc = $null

function ok($name) { "ok - $name"; $script:pass++ }
function bad($name, $want, $got) { "FAIL - ${name}: expected $want got $got"; $script:fail++ }
function eq($name, $want, $got) {
    if ($got -eq $want) { ok $name } else { bad $name "'$want'" "'$got'" }
}
function has($name, $needle, $text) {
    if ($text -and $text.Contains($needle)) { ok $name } else { bad $name "text containing '$needle'" "'$text'" }
}
function keys($label, $obj, $wanted) {
    $have = @($obj.PSObject.Properties.Name)
    foreach ($k in $wanted) {
        if ($have -contains $k) { ok "$label has $k" } else { bad "$label has $k" 'the key' 'missing' }
    }
}

# A throwaway home for one group of tests. Every CCA_* path is redirected, so a
# test never touches a real profile, the real Recycle Bin or the Start menu.
# cca.ps1 reads these once, when it is sourced, so the caller sources it again.
function newbox {
    $t = Join-Path ([IO.Path]::GetTempPath()) ('cca-test-' + [Guid]::NewGuid().ToString('N'))
    $env:CCA_HOME = Join-Path $t 'accounts'
    $env:CCA_MAIN_DIR = Join-Path $t 'claude'
    $env:CCA_MAIN_JSON = Join-Path $t 'claude.json'
    $env:CCA_MAIN_APP_DATA = Join-Path $t 'appdata'
    $env:CCA_TRASH = Join-Path $t 'trash'
    $env:CCA_LAUNCHERS = Join-Path $t 'launchers'
    New-Item -ItemType Directory -Force -Path $env:CCA_HOME, $env:CCA_MAIN_DIR | Out-Null
    Remove-Variable -Name CCA_ACCOUNT -Scope Global -ErrorAction SilentlyContinue
    Remove-Item Env:\CCA_ACCOUNT -ErrorAction SilentlyContinue
    $script:boxes += $t
    $t
}

# Runs a cca command in this session, the way a user who sourced cca.ps1 in
# their profile does, and checks the exit status it leaves behind.
function code($name, $want, $block) {
    & $block 6>$null | Out-Null
    eq $name $want $LASTEXITCODE
}

# Runs one command through desktop/main/cca-shim.ps1 in a child host, the only
# path the desktop app ever uses, and the suite's only native invocation: the
# one place the NativeCommandError trap above can show up. The catch turns a
# surprise into a FAIL line instead of a dead run.
# Returns @{ Code; Out } with stdout only.
function shim($argv) {
    try {
        $out = & $pshost -NoProfile -File $shim @argv 2>$null
        return @{ Code = $LASTEXITCODE; Out = @($out) }
    } catch {
        return @{ Code = "threw: $($_.Exception.Message)"; Out = @() }
    }
}

# Puts a stub `claude` on PATH that prints what it was handed and exits with
# $env:CCA_STUB_EXIT, so the tests below can watch whose exit code survives.
# tests/run.sh stubs claude the same way on the zsh side.
function stubclaude($dir) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    # Windows resolves claude.cmd through PATHEXT; a developer running this on
    # macOS needs an executable file with no extension instead.
    Set-Content -LiteralPath (Join-Path $dir 'claude.cmd') -Encoding ASCII -Value @(
        '@echo off',
        'if "%CCA_STUB_EXIT%"=="" set CCA_STUB_EXIT=0',
        'echo CFG=%CLAUDE_CONFIG_DIR%',
        'echo ARGS=%*',
        'exit /b %CCA_STUB_EXIT%')
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') {
        $sh = Join-Path $dir 'claude'
        Set-Content -LiteralPath $sh -Encoding ASCII -Value @(
            '#!/bin/sh',
            'echo "CFG=$CLAUDE_CONFIG_DIR"',
            'echo "ARGS=$*"',
            'exit ${CCA_STUB_EXIT:-0}')
        & chmod +x $sh
    }
    $env:PATH = $dir + [IO.Path]::PathSeparator + $env:PATH
}

# Every assertion the desktop app's reading of `cca list --json` rests on.
# Leaves the parsed document in $script:doc.
function checkjson($label, $lines) {
    $script:doc = $null
    $text = (@($lines) -join "`n").Trim()
    eq "$label - one line on stdout" 1 @($lines).Count
    if (-not ($text.StartsWith('{') -and $text.EndsWith('}'))) {
        bad "$label - stdout is JSON and nothing else" 'text from { to }' "'$text'"
        return
    }
    ok "$label - stdout is JSON and nothing else"
    $parsed = $null
    try { $parsed = $text | ConvertFrom-Json } catch {
        bad "$label - parses as JSON" 'a document' $_.Exception.Message
        return
    }
    ok "$label - parses as JSON"
    keys "$label -" $parsed 'version', 'default', 'colors', 'autobackup', 'snapshots', 'accounts'
    # ConvertTo-Json turns a one-element array into a bare object, and the
    # renderer does accounts.map(), so these stay arrays whatever the count.
    foreach ($k in 'colors', 'snapshots', 'accounts') {
        has "$label - $k is a JSON array" ('"' + $k + '":[') $text
    }
    if ($parsed.accounts -is [array]) { ok "$label - accounts parses as an array" }
    else { bad "$label - accounts parses as an array" 'an array' $parsed.accounts.GetType().Name }
    keys "$label - account" (@($parsed.accounts)[0]) 'name', 'isDefault', 'email', 'org', 'loggedIn', 'color', 'app', 'running', 'folders'
    $script:doc = $parsed
}

"PowerShell $($PSVersionTable.PSVersion)"

# ---- exit codes, in one session ----------------------------------------
$box = newbox
. $cca

code 'cca help exits 0' 0 { cca help }
code 'cca (no args) exits 0' 0 { cca }
code 'cca list on an empty home exits 0' 0 { cca list }
code 'cca list --json exits 0' 0 { cca list --json }
code 'cca use with no name exits 0' 0 { cca use }
code 'cca backup exits 0' 0 { cca backup }
code 'cca backup list exits 0' 0 { cca backup list }
code 'cca autobackup status exits 0' 0 { cca autobackup status }
code 'cca bind exits 0' 0 { cca bind default $box }
code 'cca unbind exits 0' 0 { cca unbind $box }

code 'an unknown command exits non-zero' 1 { cca wat }
code 'cca import (not ported) exits non-zero' 1 { cca import foo }
code 'cca remove on an unknown account exits non-zero' 1 { cca remove nosuchacct }
code 'cca restore on an unknown account exits non-zero' 1 { cca restore nosuchacct }
code 'cca restore with no backup exits non-zero' 1 { cca restore default }
code 'cca restore on an unknown snapshot exits non-zero' 1 { cca restore default 9999-99-99_999999 }
code 'cca bind with no name exits non-zero' 1 { cca bind }
code 'cca bind on an unknown account exits non-zero' 1 { cca bind nosuchacct }
code 'cca bind on a missing folder exits non-zero' 1 { cca bind default (Join-Path $box 'nope') }
code 'cca use on an unknown account exits non-zero' 1 { cca use nosuchacct }
code 'cca unbind on an unbound folder exits non-zero' 1 { cca unbind $box }
code 'cca add with an invalid name exits non-zero' 1 { cca add 'Bad Name' }
code 'cca add on an existing account exits non-zero' 1 { cca add default }
code 'cca login on an unknown account exits non-zero' 1 { cca login nosuchacct }
code 'cca run with no name exits non-zero' 1 { cca run }
code 'cca autobackup with a bad argument exits non-zero' 1 { cca autobackup bogus }

# A failure must not stick to the next command in the same session.
code 'a failure first' 1 { cca wat }
code 'then a success is 0 again' 0 { cca list }

# ---- cca list --json, one account (a fresh home has the default) -------
$box = newbox
. $cca

checkjson 'json, one account' (cca list --json)
if ($script:doc) {
    eq 'json, one account - version is 1' 1 $script:doc.version
    eq 'json, one account - one account' 1 @($script:doc.accounts).Count
    eq 'json, one account - it is the default' $true @($script:doc.accounts)[0].isDefault
    eq 'json, one account - not logged in' $false @($script:doc.accounts)[0].loggedIn
    eq 'json, one account - default names it' @($script:doc.accounts)[0].name $script:doc.default
}

# ---- cca list --json, two accounts and one snapshot --------------------
$box = newbox
. $cca
New-Item -ItemType Directory -Force -Path (Join-Path (Join-Path $env:CCA_HOME 'profiles') 'extra') | Out-Null
cca backup 6>$null | Out-Null

checkjson 'json, two accounts' (cca list --json)
if ($script:doc) {
    eq 'json, two accounts - two accounts' 2 @($script:doc.accounts).Count
    eq 'json, two accounts - one snapshot' 1 @($script:doc.snapshots).Count
    has 'json, two accounts - the new account is listed' 'extra' (@($script:doc.accounts).name -join ',')
}

# ---- through desktop/main/cca-shim.ps1, the app's own path -------------
$box = newbox
Copy-Item -LiteralPath $cca -Destination (Join-Path $env:CCA_HOME 'cca.ps1')

$r = shim @('help')
eq 'shim: cca help exits 0' 0 $r.Code
$r = shim @('list')
eq 'shim: cca list exits 0' 0 $r.Code
$r = shim @('wat')
eq 'shim: an unknown command exits non-zero' 1 $r.Code
$r = shim @('remove', 'nosuchacct')
eq 'shim: cca remove on an unknown account exits non-zero' 1 $r.Code
$r = shim @('restore', 'nosuchacct')
eq 'shim: cca restore on an unknown account exits non-zero' 1 $r.Code
$r = shim @('list', '--json')
eq 'shim: cca list --json exits 0' 0 $r.Code
checkjson 'shim json' $r.Out

# The desktop app runs before anyone has installed cca: this used to exit 0 with
# empty stdout, which the app showed as "Unexpected end of JSON input".
$box = newbox
$r = shim @('list', '--json')
eq 'shim: a missing cca.ps1 exits non-zero' 1 $r.Code
eq 'shim: a missing cca.ps1 prints nothing to stdout' 0 @($r.Out).Count

# ---- whose exit code wins, against a stub claude ------------------------
# `cca run` hands back the exit code of the tool it ran, while the logout that
# `cca remove` runs on its way out has its code thrown away. Both are on
# purpose, and neither could be reached without a claude to run.
$box = newbox
. $cca
$oldpath = $env:PATH
stubclaude (Join-Path $box 'bin')
Copy-Item -LiteralPath $cca -Destination (Join-Path $env:CCA_HOME 'cca.ps1')
# Make the account where cca.ps1 itself looks for it, whatever it joins with.
$extra = Get-CcaDir 'extra'
New-Item -ItemType Directory -Force -Path $extra | Out-Null

$env:CCA_STUB_EXIT = '3'
code 'cca run hands back the exit code of the tool' 3 { cca run extra a b }
code 'and that code does not stick to the next command' 0 { cca list }
$env:CCA_STUB_EXIT = '0'
code 'cca run is 0 when the tool succeeds' 0 { cca run extra a b }

$seen = (cca run extra a b 6>$null) -join "`n"
has 'cca run points CLAUDE_CONFIG_DIR at the account' "CFG=$extra" $seen
has 'cca run passes the arguments through' 'ARGS=a b' $seen

# A file added to the main folder after the account was made reaches it on the next start.
New-Item -ItemType Directory -Force -Path (Join-Path $env:CCA_MAIN_DIR 'agents') | Out-Null
cca run extra 6>$null | Out-Null
if (Get-Item -LiteralPath (Join-Path $extra 'agents') -Force -ErrorAction SilentlyContinue) { ok 'cca run links a shared folder added later' }
else { bad 'cca run links a shared folder added later' 'a link' 'missing' }

$env:CCA_STUB_EXIT = '3'
$r = shim @('run', 'extra', 'x')
eq 'shim: cca run hands back the exit code of the tool' 3 $r.Code

code 'cca remove ignores a logout that fails' 0 { cca remove extra }
if (Test-Path -LiteralPath $extra) { bad 'cca remove moved the account out' 'the folder gone' 'still there' }
else { ok 'cca remove moved the account out' }

$env:PATH = $oldpath
Remove-Item Env:\CCA_STUB_EXIT -ErrorAction SilentlyContinue

# ---- the signed-in check, against a stub whose `auth status` answers ----
# A signed-out claude exits 1 from `auth status`; that must not leak out as
# cca's own exit code, and the email left in .claude.json must not count as a login.
$box = newbox
. $cca
$oldpath = $env:PATH
$bin = Join-Path $box 'bin'
New-Item -ItemType Directory -Force -Path $bin | Out-Null
Set-Content -LiteralPath (Join-Path $bin 'claude.cmd') -Encoding ASCII -Value @(
    '@echo off',
    'if "%1 %2"=="auth status" goto status',
    'echo ARGS=%*',
    'exit /b 0',
    ':status',
    'if "%CCA_STUB_AUTH%"=="in" goto signedin',
    'echo {"loggedIn":false}',
    'exit /b 1',
    ':signedin',
    'echo {"loggedIn":true}',
    'exit /b 0')
$env:PATH = $bin + [IO.Path]::PathSeparator + $env:PATH
Set-Content -LiteralPath $env:CCA_MAIN_JSON -Encoding ASCII -Value '{"oauthAccount":{"emailAddress":"me@example.com","organizationName":"Org"}}'
Copy-Item -LiteralPath $cca -Destination (Join-Path $env:CCA_HOME 'cca.ps1')

Remove-Item Env:\CCA_STUB_AUTH -ErrorAction SilentlyContinue
$r = shim @('list', '--json')
eq 'signed out: shim cca list --json exits 0' 0 $r.Code
checkjson 'signed out: json' $r.Out
if ($script:doc) {
    eq 'signed out: a leftover email is not a login' $false @($script:doc.accounts)[0].loggedIn
    eq 'signed out: no email is shown' $null @($script:doc.accounts)[0].email
}
$env:CCA_STUB_AUTH = 'in'
checkjson 'signed in: json' (cca list --json)
if ($script:doc) {
    eq 'signed in: loggedIn' $true @($script:doc.accounts)[0].loggedIn
    eq 'signed in: the email is shown' 'me@example.com' @($script:doc.accounts)[0].email
}
Remove-Item Env:\CCA_STUB_AUTH -ErrorAction SilentlyContinue
$env:PATH = $oldpath

# ---- account colours -----------------------------------------------------
# Uses powershell.exe as the "Claude app", since any exe has an icon to tint.
$box = newbox
. $cca
$env:CCA_CLAUDE_EXE = $pshost
Copy-Item -LiteralPath $cca -Destination (Join-Path $env:CCA_HOME 'cca.ps1')

checkjson 'colours: json before' (cca list --json)
if ($script:doc) {
    eq 'colours: nine to pick from' 9 @($script:doc.colors).Count
    eq 'colours: none chosen yet' $null @($script:doc.accounts)[0].color
}
code 'colours: cca app with a colour exits 0' 0 { cca app default blue }
checkjson 'colours: json after' (cca list --json)
if ($script:doc) { eq 'colours: the colour is remembered' 'blue' @($script:doc.accounts)[0].color }
if (Test-Path -LiteralPath (Join-Path $env:CCA_HOME 'icons\default.ico')) { ok 'colours: a tinted icon was written' }
else { bad 'colours: a tinted icon was written' 'icons\default.ico' 'missing' }
code 'colours: an unknown colour exits 1' 1 { cca app default plaid }
code 'colours: cca app with no colour keeps the saved one' 0 { cca app default }
checkjson 'colours: json kept' (cca list --json)
if ($script:doc) { eq 'colours: still blue' 'blue' @($script:doc.accounts)[0].color }
code 'colours: cca remove exits 0' 0 { cca remove default }
if (Test-Path -LiteralPath (Join-Path $env:CCA_HOME 'colors\default.txt')) { bad 'colours: remove forgets the colour' 'gone' 'still there' }
else { ok 'colours: remove forgets the colour' }
Remove-Item Env:\CCA_CLAUDE_EXE -ErrorAction SilentlyContinue

# The desktop app's New Terminal starts PowerShell with CCA_ACCOUNT in the
# environment. cca.ps1 takes it as the terminal's `cca use` choice unless one is
# already set, removes it from the environment, and lets a name that is not an
# account fail instead of picking another one.
function like($name, $pattern, $text) {
    if ($text -like $pattern) { ok $name } else { bad $name "text like '$pattern'" "'$text'" }
}
$box = newbox
foreach ($n in 'personal', 'other') {
    New-Item -ItemType Directory -Force -Path (Join-Path $env:CCA_HOME "profiles\$n") | Out-Null
}
stubclaude (Join-Path $box 'bin')
$env:CCA_QUIET = '1'

. $cca
$out = (claude 2>$null) -join ' '
if ($out -like '*profiles*') { bad 'account env: none set uses the default' 'the default account' "'$out'" }
else { ok 'account env: none set uses the default' }

$env:CCA_ACCOUNT = 'personal'
. $cca
like 'account env: a valid name picks that account' '*profiles?personal*' ((claude 2>$null) -join ' ')
eq 'account env: removed from the environment' $null $env:CCA_ACCOUNT
eq 'account env: becomes the cca use choice' 'personal' $global:CCA_ACCOUNT

code 'account env: cca use switches away' 0 { cca use other }
like 'account env: the switch is used' '*profiles?other*' ((claude 2>$null) -join ' ')

$env:CCA_ACCOUNT = 'personal'
. $cca
like 'account env: an explicit cca use choice wins' '*profiles?other*' ((claude 2>$null) -join ' ')

code 'account env: cca use - exits 0' 0 { cca use - }
eq 'account env: cca use - clears the choice' $null $global:CCA_ACCOUNT
$out = (claude 2>$null) -join ' '
if ($out -like '*profiles*') { bad 'account env: after cca use - the default is used' 'the default account' "'$out'" }
else { ok 'account env: after cca use - the default is used' }

$env:CCA_ACCOUNT = 'nosuch'
. $cca
code 'account env: an unknown name makes claude fail' 1 { claude }
$out = (claude 2>$null) -join ' '
if ($out -like '*CFG=*') { bad 'account env: an unknown name runs nothing' 'no claude run' "'$out'" }
else { ok 'account env: an unknown name runs nothing' }
cca use - 6>$null | Out-Null

# A fresh PowerShell process, the way New Terminal starts one.
$env:CCA_ACCOUNT = 'personal'
$child = & $pshost -NoProfile -Command ". '$cca'; claude" 2>$null
Remove-Item Env:\CCA_ACCOUNT -ErrorAction SilentlyContinue
like 'account env: a new PowerShell process uses it' '*profiles?personal*' (@($child) -join ' ')

$box = newbox
. $cca
eq 'account env: a new box starts with no choice' $null $global:CCA_ACCOUNT
Remove-Item Env:\CCA_QUIET -ErrorAction SilentlyContinue

# cca version prints the version from desktop/package.json.
$box = newbox
. $cca
$pv = (Get-Content -LiteralPath (Join-Path (Join-Path $repo 'desktop') 'package.json') -Raw | ConvertFrom-Json).version
eq 'version: cca --version' "cca $pv" ((cca --version) -join '')
eq 'version: cca version' "cca $pv" ((cca version) -join '')
code 'version: exits 0' 0 { cca version }

# cca restore: --dry-run changes nothing, --account picks the Claude account
# whose sessions in the main app are brought over, as on macOS.
function tree($p) {
    if (-not (Test-Path -LiteralPath $p)) { return '' }
    (@(Get-ChildItem -LiteralPath $p -Recurse -Force | ForEach-Object { $_.FullName }) | Sort-Object) -join '|'
}
$box = newbox
foreach ($n in 'personal', 'other', 'third') {
    New-Item -ItemType Directory -Force -Path (Join-Path $env:CCA_HOME "profiles\$n") | Out-Null
}
. $cca
$snap = '2026-01-02_030405'
$sb = Join-Path $env:CCA_HOME "backups\$snap\personal"
New-Item -ItemType Directory -Force -Path (Join-Path $sb 'projects\slug'), (Join-Path $sb 'claude-code-sessions\acct1') | Out-Null
Set-Content -LiteralPath (Join-Path $sb 'projects\slug\s1.jsonl') -Value 'transcript'
Set-Content -LiteralPath (Join-Path $sb 'claude-code-sessions\acct1\local_a.json') -Value '{}'
$s1 = Join-Path $env:CCA_HOME 'profiles\personal\projects\slug\s1.jsonl'

$before = tree $env:CCA_HOME
$out = (cca restore personal --dry-run 6>&1) -join ' '
like 'restore -n: says what it would do' '*Would restore*1 sessions*Nothing was changed*' $out
eq 'restore -n: changes nothing' $before (tree $env:CCA_HOME)
eq 'restore -n: a second dry run says the same' $out ((cca restore personal -n 6>&1) -join ' ')
code 'restore: a real run exits 0' 0 { cca restore personal }
if (Test-Path -LiteralPath $s1) { ok 'restore: copies the transcript' } else { bad 'restore: copies the transcript' $s1 'missing' }
like 'restore -n: files already there are not counted again' '*0 sessions, 0 transcripts*Already there, left as is: 2 files*' ((cca restore personal -n 6>&1) -join ' ')
Set-Content -LiteralPath $s1 -Value 'changed'
cca restore personal 6>$null | Out-Null
eq 'restore: an existing file is never overwritten' 'changed' ((Get-Content -LiteralPath $s1) -join '')

$main = Join-Path $env:CCA_MAIN_APP_DATA 'claude-code-sessions\uuid-123'
New-Item -ItemType Directory -Force -Path $main | Out-Null
Set-Content -LiteralPath (Join-Path $main 'local_m.json') -Value '{"cliSessionId":"sid1"}'
$before = tree $env:CCA_HOME
$out = (cca restore other --account uuid-123 -n 6>&1) -join ' '
like 'restore --account -n: finds that Claude account''s sessions' '*Would restore*the main Claude app: 1 sessions*' $out
eq 'restore --account -n: changes nothing' $before (tree $env:CCA_HOME)
eq 'restore -n --account: either order' $out ((cca restore other -n --account uuid-123 6>&1) -join ' ')
code 'restore --account: a missing value fails' 1 { cca restore other --account }
code 'restore --account: an unsafe value is not used' 1 { cca restore other --account '..\..\x' }
code 'restore: an unknown snapshot fails' 1 { cca restore personal 1999-01-01_000000 }
code 'restore: an unsafe snapshot name fails' 1 { cca restore personal '..\..\x' }
code 'restore: an extra name fails' 1 { cca restore personal $snap extra }
code 'restore --account: a real run exits 0' 0 { cca restore other --account uuid-123 }
$sd = Join-Path $env:CCA_HOME 'desktop\other\claude-code-sessions\uuid-123'
if (Test-Path -LiteralPath (Join-Path $sd 'local_m.json')) { ok 'restore --account: copies the session' } else { bad 'restore --account: copies the session' 'local_m.json' 'missing' }
Set-Content -LiteralPath (Join-Path $sd 'deleted_m') -Value ''
like 'restore -n: counts a deleted mark' '*1 deleted marks to move*' ((cca restore other --account uuid-123 -n 6>&1) -join ' ')
if (Test-Path -LiteralPath (Join-Path $sd 'deleted_m')) { ok 'restore -n: leaves the deleted mark' } else { bad 'restore -n: leaves the deleted mark' 'kept' 'moved' }
cca restore other --account uuid-123 6>$null | Out-Null
if (Test-Path -LiteralPath (Join-Path $sd 'deleted_m')) { bad 'restore: moves the deleted mark to the trash' 'moved' 'kept' } else { ok 'restore: moves the deleted mark to the trash' }

$tb = Join-Path $env:CCA_HOME "backups\$snap\third"
New-Item -ItemType Directory -Force -Path $tb | Out-Null
Set-Content -LiteralPath (Join-Path $tb 'projects') -Value 'not a folder'
code 'restore: a malformed snapshot does not fail' 0 { cca restore third -n }

# Runs cca in a child host with stdin redirected and returns stdout and stderr
# as text: cca writes errors straight to the console's stderr, which a command
# in this session cannot capture.
function child($cmdline) {
    $o = @('' | & $pshost -NoProfile -Command ". '$cca'; $cmdline; exit `$LASTEXITCODE" 2>&1 | ForEach-Object { [string]$_ })
    @{ Code = $LASTEXITCODE; Out = ($o -join ' ') }
}

# cca signin and the connectors waiting for sign-in, as on macOS. The router
# is macOS only: on Windows a claude:// link cannot reach an open Claude copy.
$box = newbox
New-Item -ItemType Directory -Force -Path (Join-Path $env:CCA_HOME 'profiles\personal') | Out-Null
stubclaude (Join-Path $box 'bin')
. $cca
Set-Content -LiteralPath (Join-Path (Get-CcaDir 'personal') 'mcp-needs-auth-cache.json') -Encoding ASCII -Value '{"plugin:figma:figma":{"timestamp":1},"plugin:x:figma":{"timestamp":2},"higgsfield":{"timestamp":3}}'
$out = (cca 6>&1) -join "`n"
has 'signin: status lists the waiting connectors' 'Connectors waiting for sign-in (as Claude last saw them):' $out
# Sorted by the full key, as jq's keys gives them to cca.zsh.
has 'signin: status names each connector once' '  personal: higgsfield, figma' $out
eq 'signin: figma is listed once' 1 ([regex]::Matches($out, 'figma').Count)
has 'signin: status shows the signin hint' '  Sign in from the terminal: cca signin <name>' $out
if ($out.Contains('default:')) { bad 'signin: an account with no cache is not listed' 'no default line' "'$out'" }
else { ok 'signin: an account with no cache is not listed' }

code 'signin: no name exits 1' 1 { cca signin }
has 'signin: no name prints the usage' 'usage: cca signin <name>' (child 'cca signin').Out
code 'signin: an unknown account exits 1' 1 { cca signin nosuchacct }

$r = child 'cca signin personal'
eq 'signin: redirected input exits 1' 1 $r.Code
has 'signin: redirected input asks for a terminal' 'run it in a terminal window: cca signin personal' $r.Out
if ($r.Out -like '*CFG=*') { bad 'signin: redirected input does not start claude' 'no claude run' $r.Out }
else { ok 'signin: redirected input does not start claude' }

code 'router: cca router on exits 1' 1 { cca router on }
$r = child 'cca router on'
eq 'router: exits 1 in a new host too' 1 $r.Code
has 'router: macOS only' 'cca router: macOS only. On Windows, sign connectors in from a terminal: cca signin <name>' $r.Out

Set-Content -LiteralPath (Join-Path (Get-CcaDir 'personal') 'mcp-needs-auth-cache.json') -Encoding ASCII -Value '{not json'
code 'signin: a bad cache does not fail the status' 0 { cca }
$out = (cca 6>&1 2>&1) -join "`n"
if ($out.Contains('waiting for sign-in')) { bad 'signin: a bad cache prints nothing' 'no waiting section' "'$out'" }
else { ok 'signin: a bad cache prints nothing' }
eq 'signin: a bad cache gives no names' 0 @(Get-CcaNeedsSignin 'personal').Count

# ---- cca codex: Codex CLI profiles, one CODEX_HOME per profile ----------
# A stub codex stands in for the real one, which no test may start. It logs
# every call to $cxlog and takes its behaviour from files in $cxctl:
# login-fail and logout-noop (exist = on), app (error | apikey | exit | die |
# hang). It never writes to stderr, which Windows PowerShell 5.1 would turn
# into error records. tests/run.sh covers the same cases for cca.zsh.

# `cca codex add` refuses a profile whose socket path (<home>\ipc\ipc.sock) is
# longer than 100 bytes, and paths under the temp folder are often longer than
# that, so CCA_HOME goes to a short folder at the drive root (/tmp elsewhere).
function shortbox {
    $root = if ([Environment]::OSVersion.Platform -eq 'Win32NT') { [IO.Path]::GetPathRoot([IO.Path]::GetTempPath()) } else { '/tmp' }
    $s = Join-Path $root ('ccx' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    try { New-Item -ItemType Directory -Path $s -ErrorAction Stop | Out-Null }
    catch {
        $s = Join-Path ([IO.Path]::GetTempPath()) ('ccx' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Force -Path $s | Out-Null
    }
    $script:boxes += $s
    $s
}

# Puts a stub codex first on PATH: codex.cmd for Windows, and a shell script of
# the same behaviour where pwsh runs elsewhere.
function stubcodex($dir, $ctl) {
    New-Item -ItemType Directory -Force -Path $dir, $ctl | Out-Null
    $log = Join-Path $ctl 'log'
    Set-Content -LiteralPath (Join-Path $dir 'codex.cmd') -Encoding ASCII -Value @(
        '@echo off',
        'setlocal',
        ('set "C=' + $ctl + '"'),
        'if defined CODEX_HOME (set "H=%CODEX_HOME%") else (set "H=UNSET")',
        '>>"%C%\log" echo HOME=%H% ARGS=%*',
        'if "%~1 %~2"=="login status" goto status',
        'if "%~1"=="login" goto login',
        'if "%~1"=="logout" goto logout',
        'if "%~1"=="app-server" goto appserver',
        'if "%~1"=="bad" exit /b 2',
        'if defined CODEX_SQLITE_HOME (set "S=%CODEX_SQLITE_HOME%") else (set "S=UNSET")',
        'if defined CODEX_API_KEY (set "K=%CODEX_API_KEY%") else (set "K=UNSET")',
        'if defined CODEX_ACCESS_TOKEN (set "TK=%CODEX_ACCESS_TOKEN%") else (set "TK=UNSET")',
        'if defined OPENAI_FEDERATION_RULE_ID (set "F=%OPENAI_FEDERATION_RULE_ID%") else (set "F=UNSET")',
        'if defined OPENAI_IDENTITY_TOKEN_FILE (set "I=%OPENAI_IDENTITY_TOKEN_FILE%") else (set "I=UNSET")',
        'if defined OPENAI_WORKLOAD_IDENTITY_CONTEXT (set "W=%OPENAI_WORKLOAD_IDENTITY_CONTEXT%") else (set "W=UNSET")',
        'if defined OPENAI_API_KEY (set "O=%OPENAI_API_KEY%") else (set "O=UNSET")',
        'echo HOME=%H% SQLITE=%S% KEY=%K% TOKEN=%TK% FED=%F% IDF=%I% WIC=%W% OAK=%O% ARGS=%*',
        'exit /b 0',
        ':status',
        'if exist "%CODEX_HOME%\.signed" exit /b 0',
        'exit /b 1',
        ':login',
        'if exist "%C%\login-fail" exit /b 7',
        'type nul > "%CODEX_HOME%\.signed"',
        'echo LOGIN ARGS=%*',
        'exit /b 0',
        ':logout',
        'if not exist "%C%\logout-noop" del /q "%CODEX_HOME%\.signed" 2>nul',
        'exit /b 0',
        ':appserver',
        'set "M="',
        'if exist "%C%\app" set /p M=<"%C%\app"',
        'if "%M%"=="hang" goto hang',
        'if "%M%"=="exit" exit /b 3',
        'set "L="',
        'set /p L=',
        'if not defined L exit /b 0',
        'if "%M%"=="die" exit /b 3',
        'echo {"id":0,"result":{"userAgent":"stub"}}',
        # `set /p` may take more than one line from a pipe, so the second read
        # answers account/read whatever line it got.
        'set "L="',
        'set /p L=',
        'if not defined L exit /b 0',
        'if "%M%"=="error" goto reperr',
        'if "%M%"=="apikey" goto repkey',
        'echo {"id":1,"result":{"account":{"type":"chatgpt","email":"someone@example.com","planType":"plus"},"requiresOpenaiAuth":true}}',
        'goto drain',
        ':reperr',
        'echo {"id":1,"error":{"code":-32600,"message":"no"}}',
        'goto drain',
        ':repkey',
        'echo {"id":1,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}',
        ':drain',
        'set "L="',
        'set /p L=',
        'if defined L goto drain',
        'exit /b 0',
        ':hang',
        'ping -n 31 127.0.0.1 >nul',
        'exit /b 0')
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') {
        $sh = Join-Path $dir 'codex'
        Set-Content -LiteralPath $sh -Encoding ASCII -Value (@(
            '#!/bin/sh',
            ("C='" + $ctl + "'")) + @'
echo "HOME=${CODEX_HOME-UNSET} ARGS=$*" >> "$C/log"
case "$1 $2" in
  "login status") [ -e "$CODEX_HOME/.signed" ] && exit 0; exit 1 ;;
  "login "*) [ -e "$C/login-fail" ] && exit 7; : > "$CODEX_HOME/.signed"; echo "LOGIN ARGS=$*"; exit 0 ;;
  "logout "*) [ -e "$C/logout-noop" ] || rm -f "$CODEX_HOME/.signed"; exit 0 ;;
  "app-server "*)
    mode=$(cat "$C/app" 2>/dev/null)
    [ "$mode" = hang ] && exec sleep 30
    [ "$mode" = exit ] && exit 3
    read -r line || exit 0
    [ "$mode" = die ] && exit 3
    echo '{"id":0,"result":{"userAgent":"stub"}}'
    read -r line || exit 0
    case $mode in
      error)  echo '{"id":1,"error":{"code":-32600,"message":"no"}}' ;;
      apikey) echo '{"id":1,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}' ;;
      *)      echo '{"id":1,"result":{"account":{"type":"chatgpt","email":"someone@example.com","planType":"plus"},"requiresOpenaiAuth":true}}' ;;
    esac
    while read -r line; do :; done ;;
  "bad "*) exit 2 ;;
  *) echo "HOME=${CODEX_HOME-UNSET} SQLITE=${CODEX_SQLITE_HOME-UNSET} KEY=${CODEX_API_KEY-UNSET} TOKEN=${CODEX_ACCESS_TOKEN-UNSET} FED=${OPENAI_FEDERATION_RULE_ID-UNSET} IDF=${OPENAI_IDENTITY_TOKEN_FILE-UNSET} WIC=${OPENAI_WORKLOAD_IDENTITY_CONTEXT-UNSET} OAK=${OPENAI_API_KEY-UNSET} ARGS=$*" ;;
esac
'@.Split("`n"))
        & chmod +x $sh
    }
    $env:PATH = $dir + [IO.Path]::PathSeparator + $env:PATH
}

# Runs a block in this session and returns everything it printed (Write-Host
# included) as one string; $script:cxrc is the exit code it left.
function cx($block) {
    $o = @(& $block 6>&1 | ForEach-Object { [string]$_ })
    $script:cxrc = $LASTEXITCODE
    $o -join "`n"
}
function cxlog { if (Test-Path -LiteralPath $cxlog) { (Get-Content -LiteralPath $cxlog) -join "`n" } else { '' } }
function cxclear { Remove-Item -LiteralPath $cxlog -ErrorAction SilentlyContinue }
function cxnames($dir) { (@(Get-ChildItem -LiteralPath $dir -Force | ForEach-Object { $_.Name } | Sort-Object) -join ' ') }
function cxsock($name) { Join-Path (Join-Path (Get-CcaCodexHome $name) 'ipc') 'ipc.sock' }
# Names and contents of everything in CCA_HOME except codex\.
function cxclaude {
    $a = $env:CCA_HOME
    $skip = Join-Path $a 'codex'
    @(Get-ChildItem -LiteralPath $a -Recurse -Force | Where-Object { -not $_.FullName.StartsWith($skip) } | Sort-Object FullName | ForEach-Object {
        $h = if ($_.PSIsContainer) { 'dir' } else { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
        $_.FullName.Substring($a.Length) + ' ' + $h
    }) -join "`n"
}

$box = newbox
$cxs = shortbox
$env:CCA_HOME = Join-Path $cxs 'a'
New-Item -ItemType Directory -Force -Path (Join-Path (Join-Path $env:CCA_HOME 'profiles') 'personal') | Out-Null
$cxwork = Join-Path $box 'work'
$cxproj = Join-Path $cxwork 'proj'
$cxsub = Join-Path $cxproj 'sub'
New-Item -ItemType Directory -Force -Path $cxsub | Out-Null
[IO.File]::WriteAllText((Join-Path $env:CCA_HOME 'bindings'), "$cxwork`tpersonal`n")
[IO.File]::WriteAllText((Join-Path $env:CCA_HOME 'default-name'), "work`n")
$cxctl = Join-Path $cxs 'cxctl'
$cxlog = Join-Path $cxctl 'log'
stubcodex (Join-Path $cxs 'bin') $cxctl
$cxbin = (Get-Command codex -CommandType Application | Select-Object -First 1).Source
. $cca
$cxwin = [Environment]::OSVersion.Platform -eq 'Win32NT'
$cxstore = if ($cxwin) { 'file' } else { 'keyring' }
$cxgone = 'SQLITE=UNSET KEY=UNSET TOKEN=UNSET FED=UNSET IDF=UNSET WIC=UNSET'
$cxelse = Join-Path $cxs 'elsewhere'
eq 'codex: the stub is the codex cca finds' $cxbin (Get-CcaCodexBin)
if ((Get-CcaCodexRoot).StartsWith($cxs)) { ok 'codex: profiles go to the throwaway folder' } else { bad 'codex: profiles go to the throwaway folder' $cxs (Get-CcaCodexRoot) }
$cxt0 = cxclaude
$cxj0 = (cca list --json) -join "`n"
Push-Location $cxs

# Nothing yet: nothing is created and no codex is started.
$cxo = cx { cca codex }
eq 'codex: no profiles exits 0' 0 $script:cxrc
has 'codex: no profiles yet' 'No Codex profiles yet. Create one: cca codex add <name>' $cxo
has 'codex list --json: no profiles' '"profiles":[]' ((cca codex list --json) -join '')
eq 'codex wrapper: off at first, codex is the installed program' 'Application' ([string]@(Get-Command codex)[0].CommandType)
if (-not (Test-Path -LiteralPath (Get-CcaCodexRoot)) -and -not (Test-Path -LiteralPath $cxlog)) { ok 'codex: listing creates nothing and starts no codex' }
else { bad 'codex: listing creates nothing and starts no codex' 'no codex folder, no call' (cxlog) }

# add (A1)
$cxo = cx { cca codex add work }
eq 'codex add exits 0' 0 $script:cxrc
has 'codex add: says where the login is kept' "Created Codex profile 'work' (login stored in: $cxstore)." $cxo
has 'codex add: says how to sign in' 'Sign in: cca codex login work' $cxo
$cxw = Get-CcaCodexHome 'work'
$cxp = Get-CcaCodexHome 'personal'
$cx3 = Get-CcaCodexHome 'third'
eq 'codex add: the home holds only config.toml' 'config.toml' (cxnames $cxw)
eq 'codex add: config.toml is the store line' "cli_auth_credentials_store = `"$cxstore`"" ([IO.File]::ReadAllText((Join-Path $cxw 'config.toml'))).TrimEnd()
eq 'codex add: the codex folder holds only homes' 'homes' (cxnames (Get-CcaCodexRoot))
eq 'codex add: Claude data unchanged' $cxt0 (cxclaude)
if (-not (Test-Path -LiteralPath $cxlog)) { ok 'codex add: does not start codex' } else { bad 'codex add: does not start codex' 'no call' (cxlog) }
cx { cca codex add personal --store file } | Out-Null
eq 'codex add --store file exits 0' 0 $script:cxrc
eq 'codex add --store file: store line' 'cli_auth_credentials_store = "file"' ([IO.File]::ReadAllText((Join-Path $cxp 'config.toml'))).TrimEnd()
cx { cca codex add third --store auto } | Out-Null
eq 'codex add --store auto: store line' 'cli_auth_credentials_store = "auto"' ([IO.File]::ReadAllText((Join-Path $cx3 'config.toml'))).TrimEnd()

# add: an existing profile (A3)
[IO.File]::WriteAllText((Join-Path $cxw 'note'), 'kept')
cx { cca codex add work --store auto } | Out-Null
eq 'codex add: an existing profile exits 1' 1 $script:cxrc
has 'codex add: says the profile exists' "Codex profile 'work' already exists" (child 'cca codex add work').Out
eq 'codex add: the existing profile is untouched' "cli_auth_credentials_store = `"$cxstore`" kept" (([IO.File]::ReadAllText((Join-Path $cxw 'config.toml'))).TrimEnd() + ' ' + [IO.File]::ReadAllText((Join-Path $cxw 'note')))
Remove-Item -LiteralPath (Join-Path $cxw 'note')

# add: names, options and the socket path guard (A2)
foreach ($cxn in @('Work', '-x', 'a b', ('a' * 33))) {
    cx { cca codex add $cxn } | Out-Null
    eq "codex add: name '$cxn' exits 1" 1 $script:cxrc
}
has 'codex add: a bad name prints the usage' 'usage: cca codex add' (child 'cca codex add Work').Out
foreach ($cxb in @({ cca codex add }, { cca codex add x --store vault }, { cca codex add x --store }, { cca codex add x file }, { cca codex add x --store file extra })) {
    cx $cxb | Out-Null
    eq "codex add: '$cxb' exits 1" 1 $script:cxrc
}
eq 'codex add: only the valid names got a folder' 'personal third work' ((Get-CcaCodexNames) -join ' ')
$cxn = 'a' * 32
if ([Text.Encoding]::UTF8.GetByteCount((cxsock $cxn)) -le 100) {
    cx { cca codex add $cxn } | Out-Null
    eq 'codex add: a 32-character name is accepted' 0 $script:cxrc
    Remove-Item -LiteralPath (Get-CcaCodexHome $cxn) -Recurse -Force -ErrorAction SilentlyContinue
} else { 'skip - codex add: a 32-character name (no short folder for this test)' }
$cxhome = $env:CCA_HOME
$cxdeep = Join-Path $cxs ('d' * 60)
$env:CCA_HOME = Join-Path $cxdeep 'a'; . $cca
cx { cca codex add deep } | Out-Null
eq 'codex add: a folder too deep for the socket exits 1' 1 $script:cxrc
$cxo = (child 'cca codex add deep').Out
has 'codex add: a long CCA_HOME asks for a shorter CCA_HOME' 'Set CCA_HOME to a shorter folder' $cxo
if ($cxo -and -not $cxo.Contains('Use a name of at most')) { ok 'codex add: a long CCA_HOME does not ask for a shorter name' } else { bad 'codex add: a long CCA_HOME does not ask for a shorter name' 'no name advice' "'$cxo'" }
if (-not (Test-Path -LiteralPath $cxdeep)) { ok 'codex add: too deep creates nothing' } else { bad 'codex add: too deep creates nothing' 'no folder' 'folder made' }
# In a CCA_HOME of 60 characters a 14-character name fits (60 + 26 + 14 = 100
# bytes) and a 32-character one does not: the message names the longest that fits.
$cxk = 59 - $cxs.Length
if ($cxk -ge 1) {
    $cxmid = Join-Path $cxs ('m' * $cxk)
    $env:CCA_HOME = $cxmid; . $cca
    cx { cca codex add ('a' * 32) } | Out-Null
    eq 'codex add: a name too long for this folder exits 1' 1 $script:cxrc
    has 'codex add: says the longest name that fits' 'Use a name of at most 14 characters.' (child ('cca codex add ' + ('a' * 32))).Out
    cx { cca codex add ('b' * 15) } | Out-Null
    eq 'codex add: one character more than that exits 1' 1 $script:cxrc
    cx { cca codex add ('b' * 14) } | Out-Null
    eq 'codex add: a name of that length is accepted' 0 $script:cxrc
    Remove-Item -LiteralPath $cxmid -Recurse -Force -ErrorAction SilentlyContinue
} else { 'skip - codex add: the longest name that fits (no short folder for this test)' }
# The limit is in bytes: 100 characters here, but more bytes, since each e-acute is two.
$env:CCA_HOME = Join-Path (Join-Path $cxs 'X') 'a'; . $cca
$cxn = 101 - (cxsock 'x').Length
if ($cxn -ge 1) {
    $cxu = ([string][char]0xE9) * $cxn
    $env:CCA_HOME = Join-Path (Join-Path $cxs $cxu) 'a'; . $cca
    eq 'codex add: this socket path is 100 characters long' 100 (cxsock 'x').Length
    cx { cca codex add x } | Out-Null
    eq 'codex add: the socket limit counts bytes, not characters' 1 $script:cxrc
    if (-not (Test-Path -LiteralPath (Join-Path $cxs $cxu))) { ok 'codex add: too many bytes creates nothing' } else { bad 'codex add: too many bytes creates nothing' 'no folder' 'folder made' }
} else { 'skip - codex add: the socket limit in bytes (no short folder for this test)' }
$env:CCA_HOME = $cxhome; . $cca

# list and list --json (A8)
$cxo = cx { cca codex list }
eq 'codex list: exits 0 with profiles signed out' 0 $script:cxrc
has 'codex list: a profile row' ('  ' + 'work'.PadRight(14) + ' ' + $cxstore.PadRight(8) + ' signed out') $cxo
has 'codex list: the store of each profile' ('  ' + 'personal'.PadRight(14) + ' file     signed out') $cxo
has 'codex list: footer without a default' "Default: none (Codex's own ~\.codex). Wrapper: off." $cxo
eq 'codex ls matches list' $cxo (cx { cca codex ls })
cx { cca codex list extra } | Out-Null
eq 'codex list: an extra argument exits 1' 1 $script:cxrc
New-Item -ItemType File -Force -Path (Join-Path $cxw '.signed') | Out-Null
$cxjs = (cca codex list --json) -join "`n"
eq 'codex list --json exits 0' 0 $LASTEXITCODE
eq 'codex list --json: one line' 1 @((cca codex list --json)).Count
has 'codex json: starts with version and root' '{"version":1,"root":"' $cxjs
has 'codex json: then codexFound, default, wrapper, profiles' '"codexFound":true,"default":null,"wrapper":false,"profiles":[{"name":"personal","home":"' $cxjs
has 'codex json: empty folders are an array' '"folders":[]' $cxjs
$cxj = $cxjs | ConvertFrom-Json
eq 'codex json: version' 1 $cxj.version
eq 'codex json: root' (Get-CcaCodexRoot) $cxj.root
eq 'codex json: profiles in name order' 'personal third work' (@($cxj.profiles | ForEach-Object { $_.name }) -join ' ')
eq 'codex json: stores' "file auto $cxstore" (@($cxj.profiles | ForEach-Object { $_.store }) -join ' ')
eq 'codex json: loggedIn follows the exit code of codex login status' 'False False True' (@($cxj.profiles | ForEach-Object { [string]$_.loggedIn }) -join ' ')
eq 'codex json: home' $cxw $cxj.profiles[2].home
has 'codex list: signed in' ('  ' + 'work'.PadRight(14) + ' ' + $cxstore.PadRight(8) + ' signed in') (cx { cca codex list })
[IO.File]::WriteAllText((Join-Path $cx3 'config.toml'), "# my own settings`n")
eq 'codex json: store unknown when the line is gone' 'unknown' (((cca codex list --json) -join '' | ConvertFrom-Json).profiles[1].store)
[IO.File]::WriteAllText((Join-Path $cx3 'config.toml'), "cli_auth_credentials_store = `"auto`"`n")

# codex not installed: exit 127, and the lists say so (A8)
$cxpath = $env:PATH
$env:PATH = if ($cxwin) { "$env:SystemRoot\System32;$env:SystemRoot" } else { '/usr/bin:/bin' }
$cxj = (cca codex list --json) -join '' | ConvertFrom-Json
eq 'codex json: codexFound false without codex' $false $cxj.codexFound
eq 'codex json: loggedIn null without codex' 'True True True' (@($cxj.profiles | ForEach-Object { [string]($null -eq $_.loggedIn) }) -join ' ')
has 'codex list: login unknown without codex' 'login unknown (codex not found)' (cx { cca codex list })
foreach ($cxb in @({ cca codex run work x }, { cca codex run '--' x }, { cca codex login work }, { cca codex logout work }, { cca codex remove work })) {
    cx $cxb | Out-Null
    eq "codex missing: '$cxb' exits 127" 127 $script:cxrc
}
if (Test-Path -LiteralPath (Join-Path $cxw '.signed')) { ok 'codex missing: remove keeps the profile' } else { bad 'codex missing: remove keeps the profile' 'kept' 'gone' }
$cxo = cx { cca codex status work }
eq 'codex status without codex exits 0' 0 $script:cxrc
has 'codex status: says the sign-in state is unknown' 'Sign-in state unknown: codex not found' $cxo
$env:CCA_CODEX_BIN = $cxbin
has 'codex: CCA_CODEX_BIN names the program' "HOME=$cxw " (cx { cca codex run work x })
$env:CCA_CODEX_BIN = Join-Path $cxs 'nope'
cx { cca codex run work x } | Out-Null
eq 'codex: a CCA_CODEX_BIN that is not there exits 127' 127 $script:cxrc
$env:CCA_CODEX_BIN = $cxs
cx { cca codex run work x } | Out-Null
eq 'codex: a CCA_CODEX_BIN that is a folder exits 127' 127 $script:cxrc
Remove-Item -LiteralPath Env:CCA_CODEX_BIN
$env:PATH = $cxpath

# run: the profile's CODEX_HOME and a scrubbed environment (A4)
$cxscrub = @('CODEX_SQLITE_HOME', 'CODEX_API_KEY', 'CODEX_ACCESS_TOKEN', 'OPENAI_FEDERATION_RULE_ID', 'OPENAI_IDENTITY_TOKEN_FILE', 'OPENAI_WORKLOAD_IDENTITY_CONTEXT')
foreach ($cxv in $cxscrub) { [Environment]::SetEnvironmentVariable($cxv, 'v') }
$env:OPENAI_API_KEY = 'o'
$cxo = cx { cca codex run work x }
eq 'codex run exits 0' 0 $script:cxrc
has 'codex run: home set, login variables removed, OPENAI_API_KEY kept' "HOME=$cxw $cxgone OAK=o ARGS=x" $cxo
eq 'codex run: the variables are back afterwards' 'v|v|' "$env:CODEX_API_KEY|$env:OPENAI_WORKLOAD_IDENTITY_CONTEXT|$env:CODEX_HOME"
$env:CODEX_HOME = $cxelse
has 'codex run: a name beats a CODEX_HOME already set' "HOME=$cxw " (cx { cca codex run work x })
has 'codex run: with CODEX_HOME already set and no name, codex runs unchanged' "HOME=$cxelse SQLITE=v KEY=v TOKEN=v FED=v IDF=v WIC=v OAK=o ARGS=x" (cx { cca codex run '--' x })
foreach ($cxv in $cxscrub + @('OPENAI_API_KEY', 'CODEX_HOME')) { Remove-Item -LiteralPath "Env:$cxv" -ErrorAction SilentlyContinue }
cx { cca codex run nope x } | Out-Null
eq 'codex run: an unknown profile exits 1' 1 $script:cxrc
cx { cca codex run work bad } | Out-Null
eq 'codex run: the exit code of codex comes back' 2 $script:cxrc
# PowerShell drops an unquoted --, so x is taken as a profile name.
cx { cca codex run -- x } | Out-Null
eq 'codex run: an unquoted -- leaves x as the name' 1 $script:cxrc
has "codex run: the error says to quote the dashes" "cca codex run '--' <args>" (child 'cca codex run -- x').Out

# which profile runs: CODEX_HOME > use > closest binding > default > none (A5)
has 'codex: no profile -> CODEX_HOME unset' "HOME=UNSET $cxgone OAK=UNSET ARGS=x" (cx { cca codex run '--' x })
has 'codex run without arguments: the profile used here' 'HOME=UNSET' (cx { cca codex run })
cx { cca codex default work } | Out-Null
eq 'codex default exits 0' 0 $script:cxrc
eq 'codex default: written to codex\default-name' 'work' ([IO.File]::ReadAllText((Join-Path (Get-CcaCodexRoot) 'default-name'))).Trim()
has 'codex: the default applies' "HOME=$cxw " (cx { cca codex run '--' x })
$cxo = cx { cca codex bind personal $cxproj }
eq 'codex bind exits 0' 0 $script:cxrc
has 'codex bind: message' "$cxproj and its subfolders now use Codex profile: personal" $cxo
Push-Location $cxsub
has 'codex: a bound folder beats the default' "HOME=$cxp " (cx { cca codex run '--' x })
cx { cca codex bind third $cxsub } | Out-Null
has 'codex: the closest binding wins' "HOME=$cx3 " (cx { cca codex run '--' x })
eq 'codex: Claude follows its own binding in a Codex-bound folder' 'personal' (Resolve-CcaAccount).Name
Pop-Location
Push-Location $cxproj
has 'codex: the outer binding still applies beside it' "HOME=$cxp " (cx { cca codex run '--' x })
cx { cca codex use work } | Out-Null
has 'codex: use beats a binding' "HOME=$cxw " (cx { cca codex run '--' x })
eq 'codex use: shows the profile' 'This terminal uses Codex profile: work  (cca codex use --clear to stop)' (cx { cca codex use })
$env:CODEX_HOME = $cxelse
has 'codex: a CODEX_HOME already set beats use' "HOME=$cxelse " (cx { cca codex run '--' x })
Remove-Item -LiteralPath Env:CODEX_HOME
cx { cca codex use --clear } | Out-Null
has 'codex: use --clear goes back to the binding' "HOME=$cxp " (cx { cca codex run '--' x })
Pop-Location
Push-Location $cxwork
has 'codex: Codex ignores a Claude binding' "HOME=$cxw " (cx { cca codex run '--' x })
Pop-Location
$cxr = child "`$env:CODEX_THREAD_ID = 't'; Set-Location '$cxs'; cca codex run '--' x"
has 'codex: inside a Codex session without CODEX_HOME it warns' 'its profile is unknown; using work (default)' $cxr.Out
has 'codex: and still runs' "HOME=$cxw " $cxr.Out

# use
has 'codex use: shows that none is set' 'follows Codex folder bindings and the Codex default' (cx { cca codex use })
$env:CCA_CODEX_ACCOUNT = 'personal'
has 'codex use: CCA_CODEX_ACCOUNT from the environment picks the profile' "HOME=$cxp " (cx { cca codex run '--' x })
Remove-Item -LiteralPath Env:CCA_CODEX_ACCOUNT
cx { cca codex use nope } | Out-Null
eq 'codex use: an unknown profile exits 1' 1 $script:cxrc
has 'codex use: says the profile is unknown' "no Codex profile 'nope'" (child 'cca codex use nope').Out

# bind, unbind and default write only codex\bindings and codex\default-name (A7)
$cxbf = Join-Path (Get-CcaCodexRoot) 'bindings'
eq 'codex bind: lines in codex\bindings' "$cxproj`tpersonal`n$cxsub`tthird`n" ([IO.File]::ReadAllText($cxbf))
cx { cca codex bind work $cxproj } | Out-Null
eq 'codex bind: binding a folder again replaces its line' "$cxsub`tthird`n$cxproj`twork`n" ([IO.File]::ReadAllText($cxbf))
cx { cca codex bind personal $cxproj } | Out-Null
Push-Location $cxproj
$cxo = cx { cca codex list }
Pop-Location
has 'codex list: * on the profile used here, with its folders' ('* ' + 'personal'.PadRight(14) + ' file     signed out  ' + $cxproj) $cxo
has 'codex list: footer names the default' 'Default: work. Wrapper: off.' $cxo
$cxj = (cca codex list --json) -join '' | ConvertFrom-Json
eq 'codex json: default' 'work' $cxj.default
eq 'codex json: isDefault' 'False False True' (@($cxj.profiles | ForEach-Object { [string]$_.isDefault }) -join ' ')
eq 'codex json: folders' $cxproj (@($cxj.profiles[0].folders) -join ',')
$cxr = child "cca codex unbind '$(Join-Path $cxsub 'deeper')'"
eq 'codex unbind: a child of a bound folder exits 1' 1 $cxr.Code
has 'codex unbind: names the folder it follows' "it follows $cxsub (third)" $cxr.Out
Push-Location $cxsub
$cxo = cx { cca codex unbind }
Pop-Location
eq 'codex unbind: the current folder exits 0' 0 $script:cxrc
has 'codex unbind: message' "Removed the Codex binding on $cxsub" $cxo
eq 'codex unbind: only that line is gone' "$cxproj`tpersonal`n" ([IO.File]::ReadAllText($cxbf))
cx { cca codex unbind $cxs } | Out-Null
eq 'codex unbind: an unbound folder exits 1' 1 $script:cxrc
foreach ($cxb in @({ cca codex bind }, { cca codex bind nope }, { cca codex bind work (Join-Path $cxs 'nope') }, { cca codex default nope })) {
    cx $cxb | Out-Null
    eq "codex: '$cxb' exits 1" 1 $script:cxrc
}
eq 'codex default: shows the default' 'Codex default profile: work' (cx { cca codex default })
eq 'codex: the codex folder holds only its own files' 'bindings default-name homes' (cxnames (Get-CcaCodexRoot))
eq 'codex bind, unbind, default: Claude data unchanged' $cxt0 (cxclaude)

# login: codex's own sign-in, one at a time (A9)
$cxlock = Join-Path (Get-CcaCodexRoot) '.login.lock'
Remove-Item -LiteralPath (Join-Path $cxw '.signed') -ErrorAction SilentlyContinue
cxclear
$cxo = cx { cca codex login work }
eq 'codex login exits 0' 0 $script:cxrc
eq "codex login: runs codex login in the profile's home, then asks who signed in" "HOME=$cxw ARGS=login`nHOME=$cxw ARGS=app-server" (cxlog)
has 'codex login: prints the account, masked' "Codex profile 'work' is signed in as: s***@example.com (plus)" $cxo
if ($cxo.Contains('someone@')) { bad 'codex login: never the full address' 'no full address' $cxo } else { ok 'codex login: never the full address' }
if (-not (Test-Path -LiteralPath $cxlock)) { ok 'codex login: lock removed after a sign-in' } else { bad 'codex login: lock removed after a sign-in' 'no lock' 'lock left' }
cxclear
cx { cca codex login work --device-auth } | Out-Null
eq 'codex login --device-auth exits 0' 0 $script:cxrc
eq 'codex login --device-auth: passed to codex' "HOME=$cxw ARGS=login --device-auth" @((cxlog) -split "`n")[0]
cxclear
foreach ($cxb in @({ cca codex login }, { cca codex login nope }, { cca codex login work --bogus }, { cca codex login work --device-auth extra })) {
    cx $cxb | Out-Null
    eq "codex login: '$cxb' exits 1" 1 $script:cxrc
}
$env:CODEX_SANDBOX = 'seatbelt'
cx { cca codex login work } | Out-Null
eq 'codex login: inside a Codex sandbox exits 1' 1 $script:cxrc
Remove-Item -LiteralPath Env:CODEX_SANDBOX
if (-not (Test-Path -LiteralPath $cxlog) -and -not (Test-Path -LiteralPath $cxlock)) { ok 'codex login: a refused sign-in starts no codex and takes no lock' }
else { bad 'codex login: a refused sign-in starts no codex and takes no lock' 'no call, no lock' (cxlog) }
$cxsp = Start-Process -FilePath $pshost -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 60' -PassThru -NoNewWindow
[IO.File]::WriteAllText($cxlock, [string]$cxsp.Id)
cx { cca codex login work } | Out-Null
eq 'codex login: exits 1 while another sign-in holds the lock' 1 $script:cxrc
has 'codex login: names the other sign-in' "another 'cca codex login' is running (PID $($cxsp.Id))" (child 'cca codex login work').Out
eq "codex login: leaves the other sign-in's lock alone" ([string]$cxsp.Id) ([IO.File]::ReadAllText($cxlock)).Trim()
if (-not (Test-Path -LiteralPath $cxlog)) { ok 'codex login: starts no codex while locked' } else { bad 'codex login: starts no codex while locked' 'no call' (cxlog) }
Stop-Process -Id $cxsp.Id -Force -ErrorAction SilentlyContinue
$cxsp.WaitForExit(10000) | Out-Null
cx { cca codex login work } | Out-Null
eq 'codex login: takes over a lock whose PowerShell is gone' 0 $script:cxrc
[IO.File]::WriteAllText($cxlock, 'garbage')
cx { cca codex login work } | Out-Null
eq 'codex login: takes over a lock without a PID' 0 $script:cxrc
[IO.File]::WriteAllText($cxlock, [string]$PID)
cx { cca codex login work } | Out-Null
eq 'codex login: takes over a lock this PowerShell left' 0 $script:cxrc
New-Item -ItemType File -Force -Path (Join-Path $cxctl 'login-fail') | Out-Null
$cxo = cx { cca codex login work }
eq 'codex login: the exit code of a failed sign-in comes back' 7 $script:cxrc
if ($cxo.Contains('is signed in as')) { bad 'codex login: a failed sign-in names no account' 'no account' $cxo } else { ok 'codex login: a failed sign-in names no account' }
if (-not (Test-Path -LiteralPath $cxlock)) { ok 'codex login: lock removed after a failed sign-in' } else { bad 'codex login: lock removed after a failed sign-in' 'no lock' 'lock left' }
Remove-Item -LiteralPath (Join-Path $cxctl 'login-fail')

# status: sign-in state and a masked account from codex's own app-server (A10)
cxclear
$cxo = cx { cca codex status work }
eq 'codex status exits 0' 0 $script:cxrc
has 'codex status: profile and reason' 'Codex profile: work  (named in the command)' $cxo
has 'codex status: folder' "  Folder:  $cxw" $cxo
has 'codex status: store' "  Login stored in: $cxstore" $cxo
has 'codex status: masked account' '  Signed in as: s***@example.com (plus)' $cxo
eq 'codex status: asks codex for the state, then for the account' "HOME=$cxw ARGS=login status`nHOME=$cxw ARGS=app-server" (cxlog)
$cxjs = (cca codex status work --json) -join ''
if ($cxjs.Contains('someone@')) { bad 'codex status json: never the full address' 'no full address' $cxjs } else { ok 'codex status json: never the full address' }
$cxj = $cxjs | ConvertFrom-Json
eq 'codex status json: name, reason, home, store' "work|named in the command|$cxw|$cxstore" "$($cxj.name)|$($cxj.reason)|$($cxj.home)|$($cxj.store)"
eq 'codex status json: loggedIn, account, codexFound, homeMissing' 'True|s***@example.com (plus)|True|False' "$($cxj.loggedIn)|$($cxj.account)|$($cxj.codexFound)|$($cxj.homeMissing)"
foreach ($cxm in @('error', 'exit', 'die')) {
    [IO.File]::WriteAllText((Join-Path $cxctl 'app'), $cxm)
    $cxo = cx { cca codex status work }
    eq "codex status: exits 0 when the app-server answers '$cxm'" 0 $script:cxrc
    has "codex status: account not named when the app-server answers '$cxm'" '  Signed in as: an account Codex did not name' $cxo
}
eq 'codex status json: account null when codex names none' $true ($null -eq ((cca codex status work --json) -join '' | ConvertFrom-Json).account)
[IO.File]::WriteAllText((Join-Path $cxctl 'app'), 'apikey')
has 'codex status: an API key login is named as such' '  Signed in as: an API key' (cx { cca codex status work })
[IO.File]::WriteAllText((Join-Path $cxctl 'app'), 'hang')
$cxt = Get-Date
$cxo = cx { cca codex status work }
$cxsecs = ((Get-Date) - $cxt).TotalSeconds
if ($script:cxrc -eq 0 -and $cxsecs -le 25) { ok 'codex status: gives up on a silent app-server' } else { bad 'codex status: gives up on a silent app-server' 'exit 0 within 25 s' "exit $script:cxrc after $cxsecs s" }
has 'codex status: account not named after the timeout' '  Signed in as: an account Codex did not name' $cxo
Remove-Item -LiteralPath (Join-Path $cxctl 'app')
cxclear
has 'codex status: signed out' '  Signed out. Sign in: cca codex login personal' (cx { cca codex status personal })
eq 'codex status: no account lookup for a signed-out profile' "HOME=$cxp ARGS=login status" (cxlog)
Push-Location $cxproj
has 'codex status: the profile used here and why' "Codex profile: personal  (folder $cxproj)" (cx { cca codex status })
Pop-Location
$env:OPENAI_API_KEY = 'o'; $env:OPENAI_BASE_URL = 'u'; $env:OPENAI_FEDERATION_RULE_ID = 'f'
has 'codex status: names the OPENAI_ variables codex will see' 'Set in this terminal and passed to Codex: OPENAI_API_KEY, OPENAI_BASE_URL. Codex may use a key' (cx { cca codex status work })
eq 'codex status json: env lists the OPENAI_ variables cca does not remove' 'OPENAI_API_KEY,OPENAI_BASE_URL' (@(((cca codex status work --json) -join '' | ConvertFrom-Json).env) -join ',')
foreach ($cxv in @('OPENAI_API_KEY', 'OPENAI_BASE_URL', 'OPENAI_FEDERATION_RULE_ID')) { Remove-Item -LiteralPath "Env:$cxv" }
has 'codex status json: env empty' '"env":[]' ((cca codex status work --json) -join '')
has 'codex status json: sharedRoots is a list' '"sharedRoots":[' ((cca codex status work --json) -join '')
cxclear
$env:CODEX_HOME = $cxelse
has 'codex status: a CODEX_HOME of your own is named' "CODEX_HOME is set in this terminal: $cxelse (CCA leaves it alone)" (cx { cca codex status })
$cxj = (cca codex status --json) -join '' | ConvertFrom-Json
eq 'codex status json: a CODEX_HOME of your own' "True|$cxelse|True" "$($null -eq $cxj.name)|$($cxj.home)|$($null -eq $cxj.loggedIn)"
Remove-Item -LiteralPath Env:CODEX_HOME
cx { cca codex default --clear } | Out-Null
if (-not (Test-Path -LiteralPath (Join-Path (Get-CcaCodexRoot) 'default-name'))) { ok 'codex default --clear removes the file' } else { bad 'codex default --clear removes the file' 'no file' 'file left' }
has 'codex default: says there is none' 'No Codex default' (cx { cca codex default })
has 'codex status: no profile' "Codex profile: none. Codex uses its own ~\.codex (CCA does not look at it)." (cx { cca codex status })
eq 'codex status json: no profile' 'True|True|True' (& { $j = (cca codex status --json) -join '' | ConvertFrom-Json; "$($null -eq $j.name)|$($null -eq $j.home)|$($null -eq $j.loggedIn)" })
if (-not (Test-Path -LiteralPath $cxlog)) { ok "codex status: starts no codex for ~\.codex or a CODEX_HOME of your own" } else { bad "codex status: starts no codex for ~\.codex or a CODEX_HOME of your own" 'no call' (cxlog) }
foreach ($cxb in @({ cca codex status nope }, { cca codex status work personal })) {
    cx $cxb | Out-Null
    eq "codex status: '$cxb' exits 1" 1 $script:cxrc
}

# A profile the default, a binding or `use` still names after its folder was
# deleted by hand: reported as missing, not as signed out (A8).
cx { cca codex add gone; cca codex default gone } | Out-Null
Remove-Item -LiteralPath (Get-CcaCodexHome 'gone') -Recurse -Force
cxclear
$cxo = cx { cca codex status }
eq 'codex status: a missing profile folder exits 0' 0 $script:cxrc
has 'codex status: a missing profile folder is reported' 'Its folder is missing' $cxo
if ($cxo.Contains('Signed out')) { bad 'codex status: a missing folder is not called signed out' 'no Signed out' $cxo } else { ok 'codex status: a missing folder is not called signed out' }
$cxj = (cca codex status --json) -join '' | ConvertFrom-Json
eq 'codex status json: a missing folder' 'gone|True|True|True' "$($cxj.name)|$($cxj.homeMissing)|$($null -eq $cxj.loggedIn)|$($null -eq $cxj.store)"
$global:CCA_CODEX_ACCOUNT = '..'
has 'codex status: a name that is no profile name is reported as missing' 'Its folder is missing' (cx { cca codex status })
Remove-Variable -Name CCA_CODEX_ACCOUNT -Scope Global
if (-not (Test-Path -LiteralPath $cxlog)) { ok 'codex status: starts no codex for a missing folder' } else { bad 'codex status: starts no codex for a missing folder' 'no call' (cxlog) }
cx { cca codex run '--' x } | Out-Null
eq 'codex run: a profile whose folder is gone exits 1' 1 $script:cxrc
has 'codex run: says the profile does not exist' "Codex profile 'gone' (default) does not exist" (child "Set-Location '$cxs'; cca codex run '--' x").Out
if (-not (Test-Path -LiteralPath $cxlog)) { ok 'codex run: starts no codex for a missing folder' } else { bad 'codex run: starts no codex for a missing folder' 'no call' (cxlog) }
cx { cca codex default work } | Out-Null

# wrapper: plain `codex` follows the profile only after `cca codex wrapper on` (A6)
has 'codex wrapper status: off' 'The codex wrapper is off' (cx { cca codex wrapper status })
$cxo = cx { cca codex wrapper on }
eq 'codex wrapper on exits 0' 0 $script:cxrc
has 'codex wrapper on: message' 'The codex wrapper is on' $cxo
eq 'codex wrapper on: codex is a function in this session' 'Function' ([string]@(Get-Command codex)[0].CommandType)
if (Test-Path -LiteralPath (Join-Path (Get-CcaCodexRoot) 'wrapper')) { ok 'codex wrapper on: marker file written' } else { bad 'codex wrapper on: marker file written' 'codex\wrapper' 'missing' }
# `has`, not `eq`: where pwsh runs on macOS, loading cca.ps1 also prints errors
# about the Windows folders it looks up.
has 'codex wrapper: codex is a function in a new session' 'Function' (child '(Get-Command codex).CommandType').Out
$cxo = cx { codex x y }
eq 'codex wrapper: exits 0' 0 $script:cxrc
has 'codex wrapper: runs the profile used here, scrubbed' "HOME=$cxw $cxgone OAK=UNSET ARGS=x y" $cxo
cx { codex bad } | Out-Null
eq 'codex wrapper: the exit code of codex comes back' 2 $script:cxrc
$env:CODEX_HOME = $cxelse
has 'codex wrapper: leaves a CODEX_HOME already set alone' "HOME=$cxelse " (cx { codex x })
Remove-Item -LiteralPath Env:CODEX_HOME
has 'codex list: footer shows the wrapper' 'Default: work. Wrapper: on.' (cx { cca codex list })
eq 'codex json: wrapper true' $true ((cca codex list --json) -join '' | ConvertFrom-Json).wrapper
$cxo = cx { cca codex wrapper off }
has 'codex wrapper off: message' 'The codex wrapper is off' $cxo
eq 'codex wrapper off: codex is the program again' 'Application' ([string]@(Get-Command codex)[0].CommandType)
if (-not (Test-Path -LiteralPath (Join-Path (Get-CcaCodexRoot) 'wrapper'))) { ok 'codex wrapper off: marker file removed' } else { bad 'codex wrapper off: marker file removed' 'gone' 'still there' }
$cxr = child '(Get-Command codex).CommandType'
if ($cxr.Out.Contains('Application') -and -not $cxr.Out.Contains('Function')) { ok 'codex wrapper off: a new session has no wrapper' }
else { bad 'codex wrapper off: a new session has no wrapper' 'Application' $cxr.Out }
cx { cca codex wrapper nope } | Out-Null
eq 'codex wrapper: an unknown action exits 1' 1 $script:cxrc

# logout
cxclear
cx { cca codex logout work } | Out-Null
eq 'codex logout exits 0' 0 $script:cxrc
eq "codex logout: runs codex logout in the profile's home" "HOME=$cxw ARGS=logout" (cxlog)
has 'codex logout: the profile is signed out' ('work'.PadRight(14) + ' ' + $cxstore.PadRight(8) + ' signed out') (cx { cca codex list })
cxclear
foreach ($cxb in @({ cca codex logout }, { cca codex logout nope }, { cca codex logout work extra })) {
    cx $cxb | Out-Null
    eq "codex: '$cxb' exits 1" 1 $script:cxrc
}
$env:CODEX_SANDBOX = 'seatbelt'
cx { cca codex logout work } | Out-Null
eq 'codex logout: inside a Codex sandbox exits 1' 1 $script:cxrc
cx { cca codex remove work } | Out-Null
eq 'codex remove: inside a Codex sandbox exits 1' 1 $script:cxrc
Remove-Item -LiteralPath Env:CODEX_SANDBOX
if (-not (Test-Path -LiteralPath $cxlog) -and (Test-Path -LiteralPath $cxw)) { ok 'codex: a refused logout or remove starts no codex' } else { bad 'codex: a refused logout or remove starts no codex' 'no call' (cxlog) }

# A decoy login file: its content must never show in anything cca prints (A12)
$cxcan = 'canary-' + [Guid]::NewGuid().ToString('N')
[IO.File]::WriteAllText((Join-Path $cxw 'auth.json'), "{`"OPENAI_API_KEY`":`"$cxcan`",`"tokens`":{`"access_token`":`"$cxcan`"}}")
[IO.File]::WriteAllText((Join-Path $cxp 'auth.json'), "{`"OPENAI_API_KEY`":`"$cxcan`"}")
New-Item -ItemType File -Force -Path (Join-Path $cxw '.signed') | Out-Null
Push-Location $cxproj
$cxo = cx {
    cca codex; cca codex list --json; cca codex status; cca codex status --json
    cca codex status work; cca codex status work --json; cca codex run work x
    cca codex login work; cca codex logout work; cca codex use work; cca codex use --clear
    cca codex default; cca codex wrapper status; cca codex help; cca; cca list; cca list --json
}
Pop-Location
$cxo += (child "cca codex add work; cca codex bind work '$(Join-Path $cxs 'nope')'; cca codex nosuch; cca codex status nope; cca codex logout nope").Out
if ($cxo.Contains($cxcan)) { bad 'codex: a decoy auth.json never shows in what cca prints' 'no canary' 'canary printed' } else { ok 'codex: a decoy auth.json never shows in what cca prints' }

# remove: sign out with codex, then the Recycle Bin; nothing is deleted outright (A11)
# On Windows, `remove` asks before it goes on while any codex process runs, so
# on a machine where Codex is open these tests would wait for an answer.
if ($cxwin -and @(Get-Process -Name codex -ErrorAction SilentlyContinue).Count) {
    'skip - codex remove (a codex process runs on this machine)'
} else {
New-Item -ItemType File -Force -Path (Join-Path $cxp '.signed') | Out-Null
New-Item -ItemType File -Force -Path (Join-Path $cxctl 'logout-noop') | Out-Null
cx { cca codex remove personal } | Out-Null
eq 'codex remove: exits 1 when codex could not sign out' 1 $script:cxrc
if (Test-Path -LiteralPath $cxp) { ok 'codex remove: a profile that is still signed in stays' } else { bad 'codex remove: a profile that is still signed in stays' 'kept' 'gone' }
Remove-Item -LiteralPath (Join-Path $cxctl 'logout-noop')
cx { cca codex bind third $cxsub; cca codex default personal } | Out-Null
cxclear
$cxo = cx { cca codex remove personal }
eq 'codex remove exits 0' 0 $script:cxrc
has 'codex remove: message' "Removed Codex profile 'personal': signed out and moved its folder to the Recycle Bin." $cxo
eq 'codex remove: signs out with codex first, then checks' "HOME=$cxp ARGS=logout`nHOME=$cxp ARGS=login status" (cxlog)
if (-not (Test-Path -LiteralPath $cxp)) { ok 'codex remove: the folder is gone' } else { bad 'codex remove: the folder is gone' 'gone' 'still there' }
$cxtr = @(Get-ChildItem -LiteralPath $env:CCA_TRASH -Filter 'personal.*')
eq 'codex remove: one item in the Recycle Bin' 1 $cxtr.Count
if ($cxtr.Count) { eq 'codex remove: the folder went to the Recycle Bin whole' 'auth.json config.toml' (cxnames $cxtr[0].FullName) }
eq 'codex remove: only its bindings dropped' "$cxsub`tthird`n" ([IO.File]::ReadAllText($cxbf))
if (-not (Test-Path -LiteralPath (Join-Path (Get-CcaCodexRoot) 'default-name'))) { ok 'codex remove: its default dropped' } else { bad 'codex remove: its default dropped' 'no default' 'default left' }
if ((Test-Path -LiteralPath $cxw) -and (Test-Path -LiteralPath $cx3)) { ok 'codex remove: other profiles untouched' } else { bad 'codex remove: other profiles untouched' 'kept' 'gone' }
has 'codex rm matches remove' "Removed Codex profile 'third'" (cx { cca codex rm third })
foreach ($cxb in @({ cca codex remove }, { cca codex remove nope }, { cca codex remove work extra })) {
    cx $cxb | Out-Null
    eq "codex remove: '$cxb' exits 1" 1 $script:cxrc
}
}

# help, unknown commands and completion
has 'help lists cca codex' 'cca codex ...' (cx { cca help })
$cxo = cx { cca codex help }
has 'codex help: lists the commands' 'cca codex wrapper on|off|status' $cxo
has 'codex help: states the order' 'Order: CODEX_HOME already set > cca codex use > folder binding > Codex default > ~\.codex.' $cxo
cx { cca codex nosuch } | Out-Null
eq 'codex: an unknown command exits 1' 1 $script:cxrc
has 'codex: an unknown command says so' "unknown codex command 'nosuch'" (child 'cca codex nosuch').Out
function cxtab($line) { @((TabExpansion2 -inputScript $line -cursorColumn $line.Length).CompletionMatches | ForEach-Object { $_.CompletionText }) -join ' ' }
eq 'completion: cca co offers codex' 'codex' (cxtab 'cca co')
eq 'completion: cca codex offers its commands' 'list add login status use bind unbind default run logout remove wrapper help' (cxtab 'cca codex ')
eq 'completion: cca codex use offers Codex profiles' 'work' (cxtab 'cca codex use ')
eq 'completion: cca codex wrapper offers its actions' 'on off status' (cxtab 'cca codex wrapper ')
eq 'completion: cca use still offers Claude accounts' 'work personal' (cxtab 'cca use ')

# After every codex command: Claude's side is as before (A7, A13).
eq 'codex: Claude data unchanged by every codex command' $cxt0 (cxclaude)
eq 'codex: cca list --json unchanged by every codex command' $cxj0 ((cca list --json) -join "`n")
eq 'codex: the codex folder holds only its own files at the end' '' (@((cxnames (Get-CcaCodexRoot)).Split(' ') | Where-Object { $_ -notin 'bindings', 'default-name', 'homes' }) -join ' ')
# Backups leave Codex profiles out, so no login file is ever copied (decision D4).
cx { cca backup } | Out-Null
eq 'codex: cca backup still exits 0' 0 $script:cxrc
$cxbk = @(Get-ChildItem -LiteralPath (Join-Path $env:CCA_HOME 'backups') -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'auth.json' -or $_.Name -eq 'codex' })
eq 'codex: cca backup leaves Codex profiles out' 0 $cxbk.Count
Pop-Location

foreach ($b in $script:boxes) { Remove-Item -LiteralPath $b -Recurse -Force -ErrorAction SilentlyContinue }

"$script:pass passed, $script:fail failed"
if ($script:fail) { exit 1 }
exit 0

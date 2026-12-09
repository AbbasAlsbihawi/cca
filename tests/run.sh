#!/usr/bin/env zsh
# Test suite for cca.zsh. Runs everything in a throwaway HOME; touches nothing real.
# Usage: zsh tests/run.sh

# Run in a clean environment: only PATH, TMPDIR and the locale come through, so
# nothing from the real session (CCA_*, CLAUDE_CONFIG_DIR, HOME, tokens) can
# reach cca. HOME is pointed at a throwaway folder below.
if [[ -z $CCA_TESTS_CLEAN ]]; then
  exec env -i CCA_TESTS_CLEAN=1 PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" \
    ${LANG:+LANG="$LANG"} ${LC_ALL:+LC_ALL="$LC_ALL"} HOME=/var/empty \
    zsh -f "${${(%):-%x}:A}" "$@"
fi

REPO=${${(%):-%x}:A:h:h}
# cca keeps any CCA_* it inherits, and Claude Code exports CCA_HOME. Drop them
# all, so cca falls back to the throwaway HOME below and not the real accounts.
unset -m 'CCA_*'
# The same for Codex: no CODEX_HOME, key or token of the real session may reach
# `cca codex` or the stub codex.
unset -m 'CODEX_*'
unset -m 'OPENAI_*'
unset CLAUDE_CONFIG_DIR
# Inside TMPDIR (macOS mktemp -d alone ignores it), so every file a test writes
# stays in the temporary folder the caller chose.
T=$(mktemp -d "${${TMPDIR:-/tmp}%/}/cca-tests.XXXXXX") || exit 1
T=${T:A}
[[ $T == /?* && -d $T ]] || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
export HOME=$T/outer
mkdir -p $HOME
H=$T/home
A=$H/.claude-accounts
integer pass=0 fail=0

ok()   { print -r -- "ok - $1"; pass+=1 }
bad()  { print -r -- "FAIL - $1: expected $2 got $3"; fail+=1 }
skip() { print -r -- "skip - $1" }
eq()   { [[ $3 == "$2" ]] && ok $1 || bad $1 "'$2'" "'$3'" }
has()  { [[ $3 == *"$2"* ]] && ok $1 || bad $1 "output containing '$2'" "'$3'" }
hasnt(){ [[ $3 != *"$2"* ]] && ok $1 || bad $1 "output without '$2'" "'$3'" }
yes()  { (( $2 == 0 )) && ok $1 || bad $1 "exit 0" "exit $2" }
no()   { (( $2 != 0 )) && ok $1 || bad $1 "non-zero exit" "exit $2" }

# Fresh fake HOME with a stub claude.
mk_home() {
  rm -rf $H $T/bin $T/work
  mkdir -p $H/.claude/skills $H/.claude/plugins $A $T/bin $T/work
  : > $H/.claude/settings.json
  : > $H/.claude/CLAUDE.md
  print -r -- '{"mcpServers":{"x":{"command":"echo"}},"theme":"dark","oauthAccount":{"emailAddress":"main@co.com","organizationName":"Co"}}' > $H/.claude.json
  print -r -- work > $A/default-name
  cp $REPO/cca.zsh $A/cca.zsh
  print -r -- '#!/bin/sh
echo "CFG=${CLAUDE_CONFIG_DIR-UNSET} ARGS=$*"' > $T/bin/claude
  chmod +x $T/bin/claude
  # Safety nets: a test that forgets a stub still cannot see real Claude
  # processes, open a real app or change a real launchd job.
  print -r -- '#!/bin/sh' > $T/bin/ps
  print -r -- "#!/bin/sh
echo \"open \$*\" >> '$T/open.log'" > $T/bin/open
  print -r -- "#!/bin/sh
echo \"launchctl \$*\" >> '$T/launchctl-path.log'" > $T/bin/launchctl
  chmod +x $T/bin/ps $T/bin/open $T/bin/launchctl
}
prof() { mkdir -p $A/profiles/$1 }

# run '<zsh code>' : runs it after sourcing cca.zsh, outside Claude Code, in the fake HOME.
# Stubs every test starts with; a test can define its own after them.
SAFE='_cca_lsregister() { print -r -- "LSREGISTER $*" >> $T/lsregister.log }
_cca_front() { print -r -- "FRONT $1" >> $T/front.log }
_cca_quit_pid() { print -r -- "QUIT $1" >> $T/quit.log }
_cca_set_link_opener() { print -r -- "SETOPENER $1" >> $T/setopener.log }
_cca_link_opener() { : }
_cca_send_url() { print -r -- "SEND $1" >> $T/send-safe.log }
_cca_route_ask() { : }'
run() {
  env -u CLAUDECODE HOME=$H CCA_TRASH=$T/trash PATH=$T/bin:$PATH REPO=$REPO T=$T zsh -f -c 'source "$REPO/cca.zsh"; '"$SAFE"$'\n'"$1" 2>&1
}

mode() { stat -f %Lp $1 }

# Stop before any test if cca would still reach a folder outside the throwaway HOME.
mk_home
for out in "${(@f)$(run 'print -rl -- $CCA_HOME $CCA_MAIN_DIR $CCA_MAIN_JSON $CCA_MAIN_APP_DATA $CCA_LAUNCH_AGENTS $CCA_CHROME_DATA $CCA_TRASH')}"; do
  [[ $out == $H/* || $out == $T/trash ]] || { print -ru2 -- "tests: cca would use $out, outside the throwaway HOME; stopping"; exit 1 }
done

# 1. syntax and sourcing
mk_home
zsh -n $REPO/cca.zsh; yes "zsh -n cca.zsh" $?
out=$(env HOME=$H zsh -f -c 'source "$1" && echo ok' _ $REPO/cca.zsh 2>&1)
eq "sources without compinit" ok "$out"
out=$(run ':')
eq "sourcing prints nothing" "" "$out"

# 2. cca add
mk_home
out=$(run 'cca add personal --email a@b.c'); rc=$?
P=$A/profiles/personal
yes "add personal exits 0" $rc
eq "profile dir mode 700" 700 "$(mode $P)"
for i in settings.json CLAUDE.md skills plugins; do
  [[ -L $P/$i && $(readlink $P/$i) == $H/.claude/$i ]] && ok "symlink $i" || bad "symlink $i" "link to $H/.claude/$i" "$(ls -l $P/$i 2>&1)"
done
eq "only shared items that exist are linked" ".claude.json CLAUDE.md plugins settings.json skills" "$(ls -A $P | tr '\n' ' ' | sed 's/ $//')"
eq "seeded config keeps mcpServers+theme" '["mcpServers","theme"]' "$(jq -c 'keys' $P/.claude.json 2>&1)"
eq "seeded config has no oauthAccount" null "$(jq -c '.oauthAccount' $P/.claude.json 2>&1)"
eq ".claude.json mode 600" 600 "$(mode $P/.claude.json)"
has "login ran with email and profile dir" "CFG=$P ARGS=auth login --email a@b.c" "$out"

# 3. no binding
mk_home
eq "no binding -> default" "CFG=UNSET ARGS=-p hi" "$(run 'claude -p hi')"
eq "no binding unsets exported CLAUDE_CONFIG_DIR" "CFG=UNSET ARGS=-p hi" "$(run 'export CLAUDE_CONFIG_DIR=/x; claude -p hi')"

# 4. bindings
mk_home; prof personal
mkdir -p $T/work/p/sub/deep $T/work/p2 "$T/work/my dir/x"
PD=$A/profiles/personal
run 'cca bind personal $T/work/p' >/dev/null
eq "subfolder of bound folder -> profile" "CFG=$PD ARGS=x" "$(run 'cd $T/work/p/sub; claude x')"
run 'cca bind work $T/work/p/sub/deep' >/dev/null
eq "nested binding wins" "CFG=UNSET ARGS=x" "$(run 'cd $T/work/p/sub/deep; claude x')"
eq "outer binding still applies beside nested" "CFG=$PD ARGS=x" "$(run 'cd $T/work/p/sub; claude x')"
eq "sibling folder with same prefix -> UNSET" "CFG=UNSET ARGS=x" "$(run 'cd $T/work/p2; claude x')"
run 'cca bind personal "$T/work/my dir"' >/dev/null
eq "folder with a space binds and resolves" "CFG=$PD ARGS=x" "$(run 'cd "$T/work/my dir/x"; claude x')"

# 5. cca use
mk_home; prof personal; mkdir -p $T/work/p
run 'cca bind personal $T/work/p' >/dev/null
eq "use work beats binding" "CFG=UNSET ARGS=x" "$(run 'cd $T/work/p; cca use work >/dev/null; claude x')"
eq "use - restores binding" "CFG=$A/profiles/personal ARGS=x" "$(run 'cd $T/work/p; cca use work >/dev/null; cca use - >/dev/null; claude x')"

# 6. unbind
mk_home; prof personal; mkdir -p $T/work/p/sub $T/work/free
run 'cca bind personal $T/work/p' >/dev/null
out=$(run 'cca unbind $T/work/p'); rc=$?
yes "unbind bound folder exits 0" $rc
eq "unbind removes the binding" "CFG=UNSET ARGS=x" "$(run 'cd $T/work/p; claude x')"
out=$(run 'cca unbind $T/work/free'); rc=$?
no "unbind unbound folder fails" $rc
has "unbind unbound folder says so" "cca:" "$out"
run 'cca bind personal $T/work/p' >/dev/null
out=$(run 'cca unbind $T/work/p/sub'); rc=$?
no "unbind child of bound folder fails" $rc
has "unbind child message names parent" "$T/work/p" "$out"

# 7. errors
mk_home; prof personal
for c in 'cca add personal' "cca add 'Bad!'" 'cca add' 'cca use nope' 'cca use ../x' \
         'cca bind nope' 'cca run' 'cca foo' 'cca open nope'; do
  out=$(run "$c"); rc=$?
  no "error exit: $c" $rc
  has "error message: $c" "cca:" "$out"
done

# 8. list / status
mk_home
run '_cca_create personal' >/dev/null
mkdir -p $T/work/p
run 'cca bind personal $T/work/p' >/dev/null
out=$(run 'cca list')
[[ $out == *$'\n'* && $out =~ '(^|'$'\n'')\* work +main@co\.com' ]] && ok "list: * on default, work email" || bad "list: * on default, work email" "'* work ... main@co.com'" "'$out'"
has "list: org shown" "(Co)" "$out"
[[ $out =~ '(^|'$'\n'')  personal +not logged in' ]] && ok "list: personal not logged in" || bad "list: personal not logged in" "'  personal ... not logged in'" "'$out'"
out=$(run 'cca use personal >/dev/null; cca list')
[[ $out =~ '(^|'$'\n'')\* personal ' && $out =~ '(^|'$'\n'')  work ' ]] && ok "list: * follows cca use" || bad "list: * follows cca use" "'* personal'" "'$out'"
out=$(run 'cd $T/work/p; cca')
has "status: here line" "Here: personal" "$out"
has "status: lists accounts" "main@co.com" "$out"
has "status: lists bound folder" "$T/work/p -> personal" "$out"
eq "ls alias matches list" "$(run 'cca list')" "$(run 'cca ls')"

# 9. run
mk_home; prof personal
eq "cca run uses profile" "CFG=$A/profiles/personal ARGS=--version" "$(run 'cca run personal --version')"
# A file added to ~/.claude after the account was made reaches it on the next start.
mk_home; prof personal
P=$A/profiles/personal
mkdir $H/.claude/agents
print -r -- mine > $P/CLAUDE.md
run 'cca run personal' >/dev/null
eq "run links a shared folder added later" $H/.claude/agents "$(readlink $P/agents)"
eq "run links the other shared items" $H/.claude/settings.json "$(readlink $P/settings.json)"
eq "run keeps the account's own CLAUDE.md" mine "$(<$P/CLAUDE.md)"
mk_home; prof personal
run 'cca use personal; claude x' >/dev/null
eq "claude links shared items" $H/.claude/skills "$(readlink $A/profiles/personal/skills)"

# 10. inside Claude Code
mk_home
eq "CLAUDECODE passes through parent config" "CFG=/parent ARGS=x" "$(run 'export CLAUDECODE=1 CLAUDE_CONFIG_DIR=/parent; claude x')"

# 11. missing helpers
mk_home
out=$(run "unfunction -m '_cca_*'; cca list")
has "cca list re-sources helpers" "main@co.com" "$out"
eq "claude re-sources helpers" "CFG=UNSET ARGS=y" "$(run "unfunction -m '_cca_*'; claude y")"

# 12. cca open
mk_home; prof personal; prof other
STUBS='ps() { print -r -- " 111 /Applications/Claude.app/Contents/MacOS/Claude"; print -r -- " 222 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=$CCA_HOME/desktop/personal"; }
_cca_front() { echo FRONT $1; }
open() { echo OPEN "$@"; }'
eq "open default -> front its pid" "FRONT 111" "$(run "$STUBS"$'\n''cca open work')"
eq "open personal -> front its pid" "FRONT 222" "$(run "$STUBS"$'\n''cca open personal')"
eq "open not running account launches app" \
  "OPEN -n -a /Applications/Claude.app --env CLAUDE_CONFIG_DIR=$A/profiles/other --args --user-data-dir=$A/desktop/other" \
  "$(run "$STUBS"$'\n''cca open other')"
eq "open links shared items" $H/.claude/settings.json "$(readlink $A/profiles/other/settings.json)"
eq "open default when not running" "OPEN -n -a /Applications/Claude.app" \
  "$(run "$STUBS"$'\n''ps() { :; }'$'\n''cca open work')"

# 13. cca app
if ! command -v osacompile >/dev/null; then
  skip "cca app (osacompile missing)"
else
  mk_home
  F=$T/FakeClaude.app
  mkdir -p $F/Contents/Resources
  plutil -create xml1 $F/Contents/Info.plist
  plutil -insert CFBundleIconFile -string AppIcon $F/Contents/Info.plist
  cp /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericApplicationIcon.icns $F/Contents/Resources/AppIcon.icns
  D="$H/Applications/Claude Personal.app"
  out=$(run 'export CCA_CLAUDE_APP=$T/FakeClaude.app; cca app personal'); rc=$?
  yes "app personal exits 0" $rc
  [[ -d $D ]] && ok "launcher app exists" || bad "launcher app exists" "$D" "missing: $out"
  has "app registers the launcher (LaunchServices stubbed)" "LSREGISTER -f $D" "$(<$T/lsregister.log 2>&1)"
  eq "marker names the account" personal "$(cat $D/Contents/Resources/cca-account 2>&1)"
  cmp -s $F/Contents/Resources/AppIcon.icns $D/Contents/Resources/applet.icns && ok "applet.icns is the Claude icon" || bad "applet.icns is the Claude icon" identical differs
  cv=$(codesign --verify $D 2>&1); yes "codesign --verify passes ($cv)" $?
  has "script runs cca open personal" "cca open personal" "$(osadecompile $D/Contents/Resources/Scripts/main.scpt 2>&1)"
  touch $D/stale
  out=$(run 'export CCA_CLAUDE_APP=$T/FakeClaude.app; cca app personal'); rc=$?
  yes "second app run exits 0" $rc
  [[ -d $D && ! -e $D/stale ]] && ok "second run replaces the app" || bad "second run replaces the app" "fresh app" "stale file kept or app missing"
  out=$(run 'export CCA_CLAUDE_APP=$T/FakeClaude.app; cca app personal purple'); rc=$?
  yes "app personal purple exits 0" $rc
  eq "cca-color saved" purple "$(cat $D/Contents/Resources/cca-color 2>&1)"
  cmp -s $F/Contents/Resources/AppIcon.icns $D/Contents/Resources/applet.icns && bad "purple icon is tinted" differs identical || ok "purple icon is tinted"
  sum1=$(cksum < $D/Contents/Resources/applet.icns)
  out=$(run 'export CCA_CLAUDE_APP=$T/FakeClaude.app; cca app personal'); rc=$?
  yes "app without color exits 0" $rc
  eq "color kept when none given" purple "$(cat $D/Contents/Resources/cca-color 2>&1)"
  eq "tinted icon kept when none given" "$sum1" "$(cksum < $D/Contents/Resources/applet.icns)"
  touch $D/stale
  out=$(run 'export CCA_CLAUDE_APP=$T/FakeClaude.app; cca app personal nocolor'); rc=$?
  no "unknown color is refused" $rc
  has "unknown color lists colors" "purple" "$out"
  [[ -e $D/stale ]] && eq "unknown color leaves launcher unchanged" purple "$(cat $D/Contents/Resources/cca-color 2>&1)" || bad "unknown color leaves launcher unchanged" "stale kept" "launcher rebuilt"
  rm -f $D/stale
  mkdir -p "$H/Applications/Claude Other.app/Contents/Resources"
  out=$(run 'export CCA_CLAUDE_APP=$T/FakeClaude.app; cca app other'); rc=$?
  no "foreign app is refused" $rc
  [[ ! -e $A/profiles/other ]] && ok "foreign app: no profile created" || bad "foreign app: no profile created" "no profiles/other" "profile exists"
fi

print
# 14. reload after an update
mk_home
cp $REPO/cca.zsh $T/cca-copy.zsh
out=$(env -u CLAUDECODE HOME=$H PATH=$T/bin:$PATH T=$T zsh -f -c '
  source $T/cca-copy.zsh
  print -r -- "_cca_help() { print -r -- RELOADED }" >> $T/cca-copy.zsh
  touch -t 203001010000 $T/cca-copy.zsh
  cca help' 2>&1)
eq "cca reloads itself after the file changes" RELOADED "$out"
out=$(run 'cca help' | head -1)
has "unchanged file: normal help" "cca — switch" "$out"
# A command the update added works on the first call, not only on the second.
cp $REPO/cca.zsh $T/cca-copy.zsh
out=$(env -u CLAUDECODE HOME=$H PATH=$T/bin:$PATH T=$T zsh -f -c '
  source $T/cca-copy.zsh
  perl -pi -e "s/^(\s+help\|-h\|--help\))/    newverb) print -r -- NEWVERB; return 3 ;;\n\$1/" $T/cca-copy.zsh
  touch -t 203001010000 $T/cca-copy.zsh
  cca newverb; print -r -- "rc=$?"' 2>&1)
eq "a new command works on the first call after an update" "NEWVERB"$'\n'"rc=3" "$out"
# A file that never loads its helpers is sourced again once, then the call goes on.
cp $REPO/cca.zsh $T/cca-copy.zsh
out=$(env -u CLAUDECODE HOME=$H PATH=$T/bin:$PATH T=$T zsh -f -c '
  source $T/cca-copy.zsh
  print -r -- "unfunction _cca_status" >> $T/cca-copy.zsh
  touch -t 203001010000 $T/cca-copy.zsh
  cca help | head -1' 2>&1)
has "a broken update does not reload in a loop" "cca — switch" "$out"

# 15. cca remove
mk_home
print -r -- "#!/bin/sh
echo \"CFG=\${CLAUDE_CONFIG_DIR-UNSET} ARGS=\$*\" >> $T/claude.log" > $T/bin/claude
prof personal; prof other
mkdir -p $A/desktop/personal $T/work/p $T/work/o
for n in Personal Work; do
  mkdir -p "$H/Applications/Claude $n.app/Contents/Resources"
  print -r -- ${(L)n} > "$H/Applications/Claude $n.app/Contents/Resources/cca-account"
done
print -r -- "$T/work/p"$'\t'"personal"$'\n'"$T/work/o"$'\t'"other" > $A/bindings
print -r -- "personal"$'\t'"Profile 3"$'\n'"other"$'\t'"Default" > $A/chrome-profiles
rm -f $T/claude.log
out=$(run 'ps() { :; }; CCA_TRASH=$T/trash cca remove personal')
has "remove: message" "Removed 'personal'" "$out"
has "remove: logs out the account" "CFG=$A/profiles/personal ARGS=auth logout" "$(<$T/claude.log)"
[[ ! -e $A/profiles/personal && ! -e $A/desktop/personal && ! -e "$H/Applications/Claude Personal.app" ]] \
  && ok "remove: folders and launcher gone" || bad "remove: folders and launcher gone" "gone" "still there"
eq "remove: 3 items in the Trash" 3 "$(ls $T/trash | wc -l | tr -d ' ')"
eq "remove: only its bindings dropped" "$T/work/o"$'\t'"other" "$(<$A/bindings)"
eq "remove: only its Chrome link dropped" "other"$'\t'"Default" "$(<$A/chrome-profiles)"
[[ -d $A/profiles/other ]] && ok "remove: other accounts untouched" || bad "remove: other accounts untouched" "kept" "gone"
rm -f $T/claude.log
out=$(run 'ps() { :; }; CCA_TRASH=$T/trash cca remove work')
has "remove default: logs out ~/.claude" "CFG=UNSET ARGS=auth logout" "$(<$T/claude.log)"
[[ ! -e "$H/Applications/Claude Work.app" && -d $H/.claude ]] \
  && ok "remove default: launcher gone, ~/.claude kept" || bad "remove default: launcher gone, ~/.claude kept" "yes" "no"
out=$(run 'ps() { print -r -- " 9 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=$CCA_HOME/desktop/other"; }; CCA_TRASH=$T/trash cca remove other'); rc=$?
no "remove: refuses while its app is open" $rc
[[ -d $A/profiles/other ]] && ok "remove: nothing moved when refused" || bad "remove: nothing moved when refused" "kept" "gone"
out=$(run 'cca remove nope'); no "remove: unknown account" $?

# 16. cca restore from the main app (and the older name, cca import)
mk_home
U=11111111-2222-3333-4444-555555555555 O=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
C1=99999999-0000-0000-0000-000000000001 C2=99999999-0000-0000-0000-000000000002
MS="$H/Library/Application Support/Claude/claude-code-sessions/$U/$O"
mkdir -p $MS $H/.claude/projects/-w-p/$C1/subagents
print -r -- "{\"sessionId\":\"local_1\",\"cliSessionId\":\"$C1\"}" > $MS/local_1.json
print -r -- $'{\n  "sessionId": "local_2",\n  "cliSessionId": "'$C2$'"\n}' > $MS/local_2.json
print -r -- x > $MS/archived-sessions.idx
print -r -- t1 > $H/.claude/projects/-w-p/$C1.jsonl
print -r -- s > $H/.claude/projects/-w-p/$C1/subagents/a.jsonl
prof personal
print -r -- "{\"oauthAccount\":{\"accountUuid\":\"$U\"}}" > $A/profiles/personal/.claude.json
out=$(run 'ps() { :; }; cca restore personal --dry-run')
has "restore dry run: counts" "Would restore 'personal' from the main Claude app: 2 sessions, 1 transcripts, 0 deleted marks" "$out"
[[ ! -e $A/desktop/personal && ! -e $A/profiles/personal/projects ]] && ok "restore dry run: copies nothing" || bad "restore dry run: copies nothing" "no folder" "folder made"
out=$(run 'ps() { :; }; cca restore personal')
has "restore from main app: copies" "Restored 'personal' from the main Claude app: 2 sessions, 1 transcripts" "$out"
has "restore from main app: reports missing transcripts" "1 sessions have no transcript" "$out"
D=$A/desktop/personal/claude-code-sessions/$U/$O
[[ -f $D/local_1.json && -f $D/local_2.json && -f $D/archived-sessions.idx ]] \
  && ok "restore from main app: session files copied" || bad "restore from main app: session files copied" "3 files" "$(ls $D 2>&1)"
[[ -f $A/profiles/personal/projects/-w-p/$C1.jsonl && -f $A/profiles/personal/projects/-w-p/$C1/subagents/a.jsonl ]] \
  && ok "restore from main app: transcript and subagents copied" || bad "restore from main app: transcript and subagents copied" "copied" "missing"
eq "restore from main app: main app unchanged" 3 "$(ls $MS | wc -l | tr -d ' ')"
print -r -- mine > $D/local_1.json
out=$(run 'ps() { :; }; cca restore personal')
has "restore again: nothing new" "0 sessions, 0 transcripts" "$out"
eq "restore: never overwrites" mine "$(<$D/local_1.json)"
out=$(run 'ps() { :; }; cca import personal --dry-run')
has "import still works as an older name" "Would restore 'personal'" "$out"
out=$(run 'cca restore work'); no "restore: default account has no main-app import" $?
out=$(run 'ps() { print -r -- " 9 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=$CCA_HOME/desktop/personal"; }; cca restore personal'); no "restore: refuses while its app is open" $?
prof other
out=$(run 'ps() { :; }; cca restore other' 2>&1); rc=$?
no "restore: unknown account uuid refused" $rc
has "restore: lists accounts in the main app" "$U  2 sessions" "$out"
out=$(run "ps() { :; }; cca restore other --account $U --dry-run")
has "restore --account" "Would restore 'other' from the main Claude app" "$out"
[[ ! -e $A/desktop/other ]] && ok "restore --account dry run: copies nothing" || bad "restore --account dry run: copies nothing" "no folder" "folder made"

# 17. backups
mk_home
U=11111111-2222-3333-4444-555555555555 O=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
W=22222222-2222-3333-4444-555555555555
C1=99999999-0000-0000-0000-000000000001 C2=99999999-0000-0000-0000-000000000002
MAD="$H/Library/Application Support/Claude"
LA=$H/Library/LaunchAgents
BK=$A/backups
# default account (work): main app sessions + ~/.claude transcripts; personal: its own copy
mkdir -p "$MAD/claude-code-sessions/$W/$O" $H/.claude/projects/-w-a
print -r -- '{"sessionId":"local_w1"}' > "$MAD/claude-code-sessions/$W/$O/local_w1.json"
print -r -- w1 > $H/.claude/projects/-w-a/w1.jsonl
prof personal
mkdir -p $A/desktop/personal/claude-code-sessions/$U/$O $A/profiles/personal/projects/-p-b
print -r -- '{"sessionId":"local_p1","cliSessionId":"p1"}' > $A/desktop/personal/claude-code-sessions/$U/$O/local_p1.json
print -r -- p1 > $A/profiles/personal/projects/-p-b/p1.jsonl
print -r -- "{\"oauthAccount\":{\"accountUuid\":\"$U\"}}" > $A/profiles/personal/.claude.json
print -r -- "$T/work"$'\t'personal > $A/bindings
CTX='export CCA_MAIN_APP_DATA="$HOME/Library/Application Support/Claude" CCA_LAUNCH_AGENTS=$HOME/Library/LaunchAgents CCA_TRASH=$T/trash
ps() { :; }
launchctl() { print -r -- "LAUNCHCTL $*" >> $T/launchctl.log; }'
out=$(run "$CTX"$'\n''cca backup'); rc=$?
yes "backup exits 0" $rc
has "backup prints a summary" "2 accounts, 4 folders" "$out"
SN=$(ls $BK | grep -E '^[0-9]{4}-' | head -1)
eq "backup: snapshot dir mode 700" 700 "$(mode $BK/$SN)"
[[ -f $BK/$SN/work/projects/-w/a/w1.jsonl || -f $BK/$SN/work/projects/-w-a/w1.jsonl ]] && [[ -f $BK/$SN/work/claude-code-sessions/$W/$O/local_w1.json ]] \
  && ok "backup: default account files" || bad "backup: default account files" "projects + sessions" "$(find $BK/$SN -type f 2>&1)"
[[ -f $BK/$SN/personal/projects/-p-b/p1.jsonl && -f $BK/$SN/personal/claude-code-sessions/$U/$O/local_p1.json ]] \
  && ok "backup: profile files" || bad "backup: profile files" "projects + sessions" "$(find $BK/$SN -type f 2>&1)"
eq "backup: bindings and default-name saved" "bindings default-name" "$(ls $BK/$SN/cca | tr '\n' ' ' | sed 's/ $//')"
[[ -d $BK/.lock ]] && bad "backup: lock released" "no .lock" ".lock left" || ok "backup: lock released"
[[ -s $BK/backup.log ]] && ok "backup: log line written" || bad "backup: log line written" "backup.log" "missing"
out=$(run "$CTX"$'\n''cca backup --quiet'); eq "backup --quiet prints nothing" "" "$out"
mkdir $BK/.lock
out=$(run "$CTX"$'\n''cca backup'); no "backup refuses while locked" $?
touch -t 200001010000 $BK/.lock
out=$(run "$CTX"$'\n''cca backup --quiet'); yes "backup ignores a stale lock" $?
rm -rf $BK
for i in 1 2 3; do run "$CTX"$'\n''CCA_BACKUP_KEEP=2 cca backup --quiet; sleep 1' >/dev/null; done
eq "backup keeps only the newest 2" 2 "$(ls $BK | grep -cE '^[0-9]{4}-')"
eq "backup list: newest first" "$(ls $BK | grep -E '^[0-9]{4}-' | sort -r)" "$(run 'cca backup list')"
out=$(run 'cca backup nope'); no "backup: bad argument refused" $?

# 18. restore
rm -rf $BK $T/trash
SD=$A/desktop/personal/claude-code-sessions/$U/$O
PP=$A/profiles/personal/projects/-p-b
print -r -- '{"sessionId":"local_p2"}' > $SD/local_p2.json
run "$CTX"$'\n''cca backup --quiet' >/dev/null
# lose one session and transcript; change another session (must not be overwritten)
rm -f $SD/local_p1.json $PP/p1.jsonl
print -r -- changed > $SD/local_p2.json
print -r -- gone > $SD/local_p9.json
print -r -- 'xxxxxxxxxxxxx' > $SD/deleted_p9
print -r -- 'xxxxxxxxxxxxx' > $SD/deleted_nomatch
out=$(run "$CTX"$'\n''cca restore personal'); rc=$?
yes "restore exits 0" $rc
has "restore: counts" "1 sessions, 1 transcripts, 1 deleted marks" "$out"
[[ -f $SD/local_p1.json && -f $PP/p1.jsonl ]] && ok "restore: missing session and transcript copied" || bad "restore: missing session and transcript copied" "both back" "missing"
eq "restore: existing changed file not overwritten" changed "$(<$SD/local_p2.json)"
[[ ! -e $SD/deleted_p9 && -e $SD/deleted_nomatch ]] && ok "restore: matching tombstone gone, unmatched kept" || bad "restore: matching tombstone gone, unmatched kept" "p9 gone, nomatch kept" "$(ls $SD)"
eq "restore: tombstone is in the Trash" 1 "$(ls $T/trash | wc -l | tr -d ' ')"
rm -f $SD/local_p1.json
out=$(run "$CTX"$'\n''cca restore personal 1999-01-01_000000'); no "restore: unknown snapshot refused" $?
out=$(run "$CTX"$'\n''cca restore nope'); no "restore: unknown account refused" $?
[[ ! -e $SD/local_p1.json ]] && ok "restore: refused calls change nothing" || bad "restore: refused calls change nothing" "nothing copied" "copied"
SNAP1=$(ls $BK | grep -E '^[0-9]{4}-' | sort | head -1)
rm -f $PP/p1.jsonl; print -r -- xxxxxxxxxxxxx > $SD/deleted_p9; print -r -- gone > $SD/local_p9.json
out=$(run "$CTX"$'\n''cca restore personal --dry-run'); yes "restore dry run exits 0" $?
has "restore dry run: reports session, transcript, tombstone" "1 sessions, 1 transcripts, 1 deleted marks to move" "$out"
[[ ! -e $SD/local_p1.json && -e $SD/deleted_p9 ]] && ok "restore dry run: changes nothing" || bad "restore dry run: changes nothing" "nothing" "changed"
out=$(run "$CTX"$'\n'"cca restore personal $SNAP1"); yes "restore: named snapshot works" $?
[[ -f $SD/local_p1.json ]] && ok "restore: named snapshot brought the session back" || bad "restore: named snapshot brought the session back" "copied" "missing"
rm -f $SD/local_p1.json
out=$(run "$CTX"$'\n''ps() { print -r -- " 9 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=$CCA_HOME/desktop/personal"; }; cca restore personal'); rc=$?
no "restore: refuses while its app is open" $rc
[[ ! -e $SD/local_p1.json ]] && ok "restore: open app, nothing copied" || bad "restore: open app, nothing copied" "nothing" "copied"
out=$(run "$CTX"$'\n''ps() { print -r -- " 8 /Applications/Claude.app/Contents/MacOS/Claude"; }; cca restore work'); no "restore: default refused while the main app is open" $?

# restore from the main app by accountUuid, no snapshot needed
rm -rf $BK $A/desktop/personal $A/profiles/personal/projects
mkdir -p "$MAD/claude-code-sessions/$U/$O" $H/.claude/projects/-w-p/$C1/subagents
print -r -- "{\"sessionId\":\"local_m1\",\"cliSessionId\":\"$C1\"}" > "$MAD/claude-code-sessions/$U/$O/local_m1.json"
print -r -- t1 > $H/.claude/projects/-w-p/$C1.jsonl
print -r -- s > $H/.claude/projects/-w-p/$C1/subagents/a.jsonl
out=$(run "$CTX"$'\n''cca restore personal'); rc=$?
yes "restore from main app exits 0" $rc
has "restore from main app: counts" "1 sessions, 1 transcripts, 0 deleted marks" "$out"
[[ -f $A/desktop/personal/claude-code-sessions/$U/$O/local_m1.json && -f $A/profiles/personal/projects/-w-p/$C1.jsonl && -f $A/profiles/personal/projects/-w-p/$C1/subagents/a.jsonl ]] \
  && ok "restore from main app: session, transcript, subagents copied" || bad "restore from main app: session, transcript, subagents copied" "copied" "$(find $A/desktop $A/profiles/personal -type f 2>&1)"
eq "restore from main app: main app untouched" 1 "$(ls "$MAD/claude-code-sessions/$U/$O" | wc -l | tr -d ' ')"

# 19. autobackup
rm -rf $LA $T/launchctl.log
out=$(run "$CTX"$'\n''cca autobackup on'); rc=$?
yes "autobackup on exits 0" $rc
PL=$LA/dev.cca.backup.plist
[[ -f $PL ]] && ok "autobackup on: plist written" || bad "autobackup on: plist written" "$PL" "missing"
has "autobackup plist: runs the backup" "source $A/cca.zsh &amp;&amp; cca backup --quiet" "$(<$PL)"
has "autobackup plist: 13:00" "<key>Hour</key><integer>13</integer>" "$(<$PL)"
has "autobackup plist: log file" "$A/backups/autobackup.log" "$(<$PL)"
plutil -lint $PL >/dev/null 2>&1; yes "autobackup plist is valid" $?
has "autobackup on: bootstrap called" "LAUNCHCTL bootstrap gui/$(id -u) $PL" "$(<$T/launchctl.log)"
has "autobackup status: on" "Autobackup: on" "$(run "$CTX"$'\n''cca autobackup status')"
out=$(run "$CTX"$'\n''cca autobackup off'); rc=$?
yes "autobackup off exits 0" $rc
[[ ! -e $PL ]] && ok "autobackup off: plist removed" || bad "autobackup off: plist removed" "gone" "still there"
has "autobackup off: bootout called" "LAUNCHCTL bootout gui/$(id -u) $PL" "$(<$T/launchctl.log)"
has "autobackup status: off" "Autobackup: off" "$(run "$CTX"$'\n''cca autobackup status')"
out=$(run "$CTX"$'\n''cca autobackup maybe'); no "autobackup: bad argument refused" $?

# 19b. update and autoupdate
rm -rf $LA $T/launchctl.log
out=$(run "$CTX"$'\n''cca autoupdate on'); rc=$?
yes "autoupdate on exits 0" $rc
PL=$LA/dev.cca.update.plist
[[ -f $PL ]] && ok "autoupdate on: plist written" || bad "autoupdate on: plist written" "$PL" "missing"
has "autoupdate plist: runs update --auto" "source $A/cca.zsh &amp;&amp; cca update --auto" "$(<$PL)"
has "autoupdate plist: watches the folder of Claude.app" "<array><string>/Applications</string></array>" "$(<$PL)"
has "autoupdate plist: every minute" "<key>StartInterval</key><integer>60</integer>" "$(<$PL)"
plutil -lint $PL >/dev/null 2>&1; yes "autoupdate plist is valid" $?
has "autoupdate on: bootstrap called" "LAUNCHCTL bootstrap gui/$(id -u) $PL" "$(<$T/launchctl.log)"
has "autoupdate status: on" "Autoupdate: on" "$(run "$CTX"$'\n''cca autoupdate status')"
out=$(run "$CTX"$'\n''cca autoupdate off'); rc=$?
yes "autoupdate off exits 0" $rc
[[ ! -e $PL ]] && ok "autoupdate off: plist removed" || bad "autoupdate off: plist removed" "gone" "still there"
out=$(run "$CTX"$'\n''cca autoupdate maybe'); no "autoupdate: bad argument refused" $?
# The app version, the open copies, quitting and opening are stubbed.
UP="$CTX"'
_cca_app_version() { cat $T/ver }
_cca_instances() { cat $T/now }
_cca_quit_pid() { print -r -- "QUIT $1" }
_cca_open() { print -r -- "OPEN $1" }'
rm -f $A/app-state
print -r -- 1 > $T/ver; print -r -- $'personal\t11' > $T/now
eq "update --auto: first run only records" "" "$(run "$UP"$'\n''cca update --auto')"
eq "update --auto: records the version and open copies" $'1\npersonal\t11' "$(<$A/app-state)"
eq "update --auto: same version does nothing" "" "$(run "$UP"$'\n''cca update --auto')"
print -r -- 2 > $T/ver; print -r -- $'work\t99' > $T/now
eq "update --auto: swaps the updater's default copy for the copy that closed" \
  $'QUIT 99\nClosed the \'work\' copy the updater opened\nOPEN personal\nOpened \'personal\' on Claude 2' \
  "$(run "$UP"$'\n''cca update --auto')"
print -rl -- 2 $'work\t12' $'personal\t11' > $A/app-state
print -r -- 3 > $T/ver; print -rl -- $'work\t12' $'personal\t11' > $T/now
eq "update --auto: restarts the copies open before the update" \
  $'QUIT 12\nQUIT 11\nOPEN work\nOpened \'work\' on Claude 3\nOPEN personal\nOpened \'personal\' on Claude 3' \
  "$(run "$UP"$'\n''cca update --auto')"
print -r -- $'personal\t11' > $T/now
eq "update: restarts every open copy" $'QUIT 11\nOPEN personal\nOpened \'personal\' on Claude 3' "$(run "$UP"$'\n''cca update')"
eq "update: a copy that does not quit is not reopened" "cca: 'personal' did not quit, so it still runs the old version" \
  "$(run "$UP"$'\n''_cca_quit_pid() { return 1 }; cca update')"

# 20. remove and login back up first, only while autobackup is on
rm -rf $LA $BK
prof extra
out=$(run "$CTX"$'\n''cca login extra')
eq "login with autobackup off takes no backup" 0 "$(ls $BK 2>/dev/null | grep -cE '^[0-9]{4}-')"
prof gone
out=$(run "$CTX"$'\n''cca remove gone')
eq "remove with autobackup off takes no backup" 0 "$(ls $BK 2>/dev/null | grep -cE '^[0-9]{4}-')"
run "$CTX"$'\n''cca autobackup on' >/dev/null
out=$(run "$CTX"$'\n''cca remove personal')
eq "remove triggers a backup" 1 "$(ls $BK | grep -cE '^[0-9]{4}-')"
rm -rf $BK
out=$(run "$CTX"$'\n''cca login extra')
eq "login triggers a backup" 1 "$(ls $BK | grep -cE '^[0-9]{4}-')"
run "$CTX"$'\n''cca autobackup off' >/dev/null

# 21. cca list --json
mk_home; prof personal; prof other
LA=$H/Library/LaunchAgents
JR=$H/Applications/Claude\ Personal.app/Contents/Resources
mkdir -p $JR
print -r -- personal > $JR/cca-account
print -r -- purple > $JR/cca-color
mkdir -p "$H/Applications/Claude Other.app/Contents/Resources"   # not made by cca: no marker
print -r -- nocolor > "$H/Applications/Claude Other.app/Contents/Resources/cca-color"
ODD=$T/work/'we"ird \ عx'
mkdir -p $ODD $T/work/plain
export ODD
jq -n --arg e 'q"u\ote@x.com' '{oauthAccount:{emailAddress:$e,organizationName:"Org"}}' > $A/profiles/personal/.claude.json
run 'cca bind personal "$ODD"; cca bind personal $T/work/plain' >/dev/null
mkdir -p $A/backups/2026-01-01_000000 $A/backups/2026-03-05_101010 $A/backups/2026-03-05_101010-2
JSTUBS='ps() { print -r -- " 111 /Applications/Claude.app/Contents/MacOS/Claude"; print -r -- " 222 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=$CCA_HOME/desktop/personal"; }'
jrun() { env -u CLAUDECODE HOME=$H CCA_TRASH=$T/trash PATH=$T/bin:$PATH REPO=$REPO T=$T zsh -f -c 'source "$REPO/cca.zsh"; '"$SAFE"$'\n'"$JSTUBS"$'\n'"$1" 2>$T/jerr; }
J=$(jrun 'cca list --json'); rc=$?
yes "list --json exits 0" $rc
eq "list --json: nothing on stderr" "" "$(<$T/jerr)"
print -r -- $J | jq -e . >/dev/null 2>&1; yes "list --json: output parses" $?
eq "list --json: one line" 1 "$(print -r -- $J | wc -l | tr -d ' ')"
jf() { print -r -- $J | jq -r "$1" }
eq "json: version" 1 "$(jf .version)"
eq "json: default" work "$(jf .default)"
eq "json: colors" "red orange yellow green teal blue purple pink gray" "$(jf '.colors | join(" ")')"
eq "json: accounts in profile order" "work other personal" "$(jf '[.accounts[].name] | join(" ")')"
eq "json: isDefault" "true false false" "$(jf '[.accounts[].isDefault] | join(" ")')"
eq "json: default email" main@co.com "$(jf '.accounts[0].email')"
eq "json: default org" Co "$(jf '.accounts[0].org')"
eq "json: null email when not logged in" null "$(jf '.accounts[1].email | tojson')"
eq "json: loggedIn" "true false true" "$(jf '[.accounts[].loggedIn] | join(" ")')"
eq "json: email with quote and backslash round-trips" 'q"u\ote@x.com' "$(jf '.accounts[2].email')"
eq "json: color" "null null purple" "$(jf '[.accounts[].color | tojson] | map(sub("\""; ""; "g")) | join(" ")')"
eq "json: app path only for a cca launcher" "null null $H/Applications/Claude Personal.app" "$(jf '[.accounts[].app | tojson] | map(sub("\""; ""; "g")) | join(" ")')"
eq "json: running" "true false true" "$(jf '[.accounts[].running] | join(" ")')"
eq "json: folders keep the odd path and bindings order" "$ODD"$'\n'"$T/work/plain" "$(jf '.accounts[2].folders[]')"
eq "json: folders empty array" "[]" "$(jf '.accounts[0].folders | tojson')"
eq "json: snapshots newest first" "2026-03-05_101010-2 2026-03-05_101010 2026-01-01_000000" "$(jf '.snapshots | join(" ")')"
eq "json: autobackup off" false "$(jf .autobackup)"
mkdir -p $LA; touch $LA/dev.cca.backup.plist
eq "json: autobackup on when the plist exists" true "$(jrun 'cca list --json' | jq -r .autobackup)"
rm -f $LA/dev.cca.backup.plist
eq "json: autobackup off again" false "$(jrun 'cca list --json' | jq -r .autobackup)"
eq "json: autoupdate off" false "$(jf .autoupdate)"
touch $LA/dev.cca.update.plist
eq "json: autoupdate on when the plist exists" true "$(jrun 'cca list --json' | jq -r .autoupdate)"
rm -f $LA/dev.cca.update.plist
eq "ls --json matches list --json" "$J" "$(jrun 'cca ls --json')"
eq "list stays plain without --json" \
  "$(printf '%s %-14s %s\n' '*' work 'main@co.com  (Co)' ' ' other 'not logged in' ' ' personal 'q"u\ote@x.com  (Org)')" \
  "$(jrun 'cca list')"
eq "json: _cca_jstr escapes" \
  "$(print -rl -- '"a\tb\u0001\"\\"' '"x\r\ny\u001f"' '"عx"' null)" \
  "$(run "$(cat <<'EOF'
_cca_jstr $'a\tb\x01"\\'
_cca_jstr $'x\r\ny\x1f'
_cca_jstr 'عx'
_cca_jstr ''
EOF
)")"
out=$(run 'cca list --json | jq -e . >/dev/null; echo $?; cca use personal >/dev/null; print -r -- $CCA_ACCOUNT')
eq "cca use sets CCA_ACCOUNT" $'0\npersonal' "$out"
eq "CCA_ACCOUNT picks the account (the app's New Terminal)" "CFG=$A/profiles/personal ARGS=x" "$(run '( export CCA_ACCOUNT=personal; claude x )')"
unset ODD

# 22. cca chrome
mk_home; prof personal; prof other
CD="$H/Library/Application Support/Google/Chrome"
mkdir -p "$CD" $T/Chrome.app
print -r -- '{"profile":{"info_cache":{"Profile 3":{"name":"Work"},"Default":{"name":"Person 1"}}}}' > "$CD/Local State"
CSTUBS='CCA_CHROME_APP=$T/Chrome.app; open() { echo OPEN "$@"; }'
crun() { run "$CSTUBS"$'\n'"$1"; }
out=$(crun 'cca chrome')
eq "chrome: lists the profiles, sorted by folder" "$(printf '%-12s %-20s %s\n' Default 'Person 1' '' 'Profile 3' Work '')" "$out"
out=$(crun 'cca chrome personal'); rc=$?
no "chrome: no link yet fails" $rc
has "chrome: says how to link" "cca chrome personal <profile>" "$out"
out=$(crun 'cca chrome personal work')
has "chrome: links by the name Chrome shows, any case" "Linked 'personal' to the Chrome profile 'Work'" "$out"
eq "chrome: link saved as the folder" "personal"$'\t'"Profile 3" "$(<$A/chrome-profiles)"
eq "chrome: opens Chrome in the linked profile" "OPEN -na $T/Chrome.app --args --profile-directory=Profile 3" "$(crun 'cca chrome personal')"
crun 'cca chrome other Default' >/dev/null
crun 'cca chrome personal "Profile 3"' >/dev/null
eq "chrome: one line per account, relinking replaces" "other"$'\t'"Default"$'\n'"personal"$'\t'"Profile 3" "$(<$A/chrome-profiles)"
has "chrome: the list shows linked accounts" "-> personal" "$(crun 'cca chrome')"
out=$(crun 'cca chrome other nope'); rc=$?
no "chrome: unknown profile fails" $rc
has "chrome: unknown profile message" "no Chrome profile 'nope'" "$out"
eq "chrome: a failed link keeps the old one" "other"$'\t'"Default"$'\n'"personal"$'\t'"Profile 3" "$(<$A/chrome-profiles)"
out=$(crun 'cca chrome ghost Default'); rc=$?
no "chrome: unknown account fails" $rc
J=$(jrun 'cca list --json')
eq "json: chromeProfiles" '[{"dir":"Default","name":"Person 1"},{"dir":"Profile 3","name":"Work"}]' "$(print -r -- $J | jq -c .chromeProfiles)"
eq "json: an account's chrome profile" "Profile 3" "$(print -r -- $J | jq -r '.accounts[] | select(.name=="personal") | .chrome')"
eq "json: no link is null" null "$(print -r -- $J | jq -r '.accounts[] | select(.name=="work") | .chrome')"
crun 'cca chrome personal --unlink' >/dev/null
eq "chrome: --unlink drops only that link" "other"$'\t'"Default" "$(<$A/chrome-profiles)"
print -r -- '{"profile":{"info_cache":{"Profile 3":{"name":"Work"}}}}' > "$CD/Local State"
out=$(crun 'cca chrome other'); rc=$?
no "chrome: a profile Chrome no longer has is not opened" $rc
has "chrome: says the profile is gone" "is gone" "$out"
out=$(crun 'CCA_CHROME_APP=$T/none.app; cca chrome other Work >/dev/null; cca chrome other'); rc=$?
no "chrome: no Chrome app fails" $rc
has "chrome: says Chrome is missing" "Google Chrome is not at" "$out"
rm -f "$CD/Local State"
out=$(crun 'cca chrome'); rc=$?
no "chrome: no Local State fails" $rc
eq "json: chromeProfiles empty without Chrome" '[]' "$(jrun 'cca list --json' | jq -c .chromeProfiles)"
# macOS does not let the desktop app read Chrome's folder: cca uses the profiles it last read.
print -r -- '{"profile":{"info_cache":{"Profile 3":{"name":"Work"},"Default":{"name":"Person 1"}}}}' > "$CD/Local State"
rm -f $A/chrome-profiles-seen
crun 'cca chrome personal Work' >/dev/null
eq "chrome: a read keeps the profiles" "Default"$'\t'"Person 1"$'\n'"Profile 3"$'\t'"Work" "$(<$A/chrome-profiles-seen 2>&1)"
chmod 000 "$CD/Local State"
eq "json: unreadable Local State uses the kept profiles" '[{"dir":"Default","name":"Person 1"},{"dir":"Profile 3","name":"Work"}]' "$(jrun 'cca list --json' | jq -c .chromeProfiles)"
eq "chrome: unreadable Local State still opens" "OPEN -na $T/Chrome.app --args --profile-directory=Profile 3" "$(crun 'cca chrome personal')"
rm -f $A/chrome-profiles-seen
eq "json: unreadable and nothing kept: no profiles" '[]' "$(jrun 'cca list --json' | jq -c .chromeProfiles)"
eq "chrome: unreadable and nothing kept: a linked profile still opens" "OPEN -na $T/Chrome.app --args --profile-directory=Profile 3" "$(crun 'cca chrome personal')"
out=$(crun 'cca chrome other Work'); rc=$?
no "chrome: unreadable: linking fails" $rc
has "chrome: unreadable: says to run it in Terminal" "run cca chrome once in Terminal" "$out"
crun 'cca chrome personal --unlink' >/dev/null; yes "chrome: unreadable: unlinking works" $?
eq "chrome: unreadable: only that link is dropped" "other"$'\t'"Profile 3" "$(<$A/chrome-profiles)"
chmod 644 "$CD/Local State"
print -r -- '{"profile":{"info_cache":{"Default":{"name":"Person 1"}}}}' > "$CD/Local State"
crun 'cca chrome' >/dev/null
eq "chrome: a new read replaces the kept profiles" "Default"$'\t'"Person 1" "$(<$A/chrome-profiles-seen 2>&1)"
unset CD CSTUBS

# 23. no jq: emails are read with a pattern; data that cannot be read is
# "unknown", never "not logged in"
mk_home
NOJQ='path=($T/bin); '
eq "list shows the email with jq" 1 "$(run 'cca list' | grep -c main@co.com)"
prof personal; prof esc; prof none; prof nul; prof bad; prof empty
print -r -- $'{\n  "theme": "dark",\n  "oauthAccount" :  {\n    "accountUuid": "u-1",\n    "emailAddress"  :   "p@x.com",\n    "accessToken": "sk-test-secret"\n  }\n}' > $A/profiles/personal/.claude.json
print -r -- '{"oauthAccount":{"emailAddress":"q\"u@x.com","organizationName":"A \\ B"}}' > $A/profiles/esc/.claude.json
print -r -- '{"theme":"dark","mcpServers":{}}' > $A/profiles/none/.claude.json
print -r -- '{"oauthAccount":null}' > $A/profiles/nul/.claude.json
print -r -- '{"oauthAccount":{"emailAddress":"n@x.com","extra":{"a":1}}}' > $A/profiles/bad/.claude.json
out=$(run "$NOJQ"'cca list')
has "no jq: default email and organization" "main@co.com  (Co)" "$out"
has "no jq: pretty-printed file with extra spaces" "personal       p@x.com" "$out"
has "no jq: escaped characters" 'esc            q"u@x.com  (A \ B)' "$out"
has "no jq: no oauthAccount is not logged in" "none           not logged in" "$out"
has "no jq: a null oauthAccount is not logged in" "nul            not logged in" "$out"
has "no jq: no .claude.json is not logged in" "empty          not logged in" "$out"
has "no jq: unreadable oauthAccount is unknown" "bad            login unknown (install jq)" "$out"
hasnt "no jq: tokens never printed" "sk-test-secret" "$out"
J=$(run "$NOJQ"'cca list --json')
eq "no jq json: email read" "p@x.com" "$(print -r -- $J | jq -r '.accounts[] | select(.name=="personal") | .email')"
eq "no jq json: signed in is true" true "$(print -r -- $J | jq -r '.accounts[] | select(.name=="personal") | .loggedIn')"
eq "no jq json: not signed in is false" false "$(print -r -- $J | jq -r '.accounts[] | select(.name=="none") | .loggedIn')"
eq "no jq json: unknown is null" null "$(print -r -- $J | jq -r '.accounts[] | select(.name=="bad") | .loggedIn')"
hasnt "no jq json: tokens never printed" "sk-test-secret" "$J"
eq "with jq json: same email" "p@x.com" "$(run 'cca list --json' | jq -r '.accounts[] | select(.name=="personal") | .email')"
hasnt "help does not call the desktop app the Mac app" "Mac app" "$(run 'cca help')"

# 24. uninstall.sh, in a throwaway home with a stub launchctl and a throwaway
# Applications folder. It is never run against the real /Applications or launchd.
U=$T/uninstall
mk_uninst() {
  rm -rf $U
  mkdir -p $U/bin $U/home/Library/LaunchAgents $U/home/.claude-accounts/profiles/keep $U/Applications \
    "$U/Applications/Claude Accounts.app/Contents" "$U/home/Applications/Claude Work.app/Contents/Resources" \
    "$U/home/Applications/Other.app/Contents"
  print -r -- "#!/bin/sh
echo \"launchctl \$*\" >> '$U/launchctl.log'
[ ! -e '$U/fail' ]" > $U/bin/launchctl
  chmod +x $U/bin/launchctl
  print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.cca.accounts</string></dict></plist>' > "$U/Applications/Claude Accounts.app/Contents/Info.plist"
  print -r -- work > "$U/home/Applications/Claude Work.app/Contents/Resources/cca-account"
  : > $U/home/Library/LaunchAgents/com.example.other.plist
  : > $U/home/.claude-accounts/cca.zsh
  print -r -- $'export A=1\n# Claude Code accounts (cca)\n[[ -r ~/.claude-accounts/cca.zsh ]] && source ~/.claude-accounts/cca.zsh' > $U/home/.zshrc
}
jobs_on() { local j; for j in "$@"; do : > $U/home/Library/LaunchAgents/dev.cca.$j.plist; done }
uninst() { env -i HOME=$U/home TMPDIR="$TMPDIR" PATH=$U/bin:/usr/bin:/bin CCA_TEST_APPLICATIONS=$U/Applications "$@" sh $REPO/uninstall.sh > $U/out 2>&1 }
LA=$U/home/Library/LaunchAgents
if [[ $U != $T/* || $T != /?* ]]; then
  bad "uninstall tests run in the throwaway folder" "$T/..." "$U"
else
  mk_uninst; jobs_on backup update
  uninst; yes "uninstall: both jobs: exits 0" $?
  [[ ! -e $LA/dev.cca.backup.plist && ! -e $LA/dev.cca.update.plist ]] && ok "uninstall: both jobs removed" || bad "uninstall: both jobs removed" "no plists" "$(ls $LA)"
  has "uninstall: backup job booted out" "launchctl bootout gui/$(id -u) $LA/dev.cca.backup.plist" "$(<$U/launchctl.log)"
  has "uninstall: autoupdate job booted out" "launchctl bootout gui/$(id -u) $LA/dev.cca.update.plist" "$(<$U/launchctl.log)"
  has "uninstall: says the autoupdate job went" "Removed the autoupdate job" "$(<$U/out)"
  [[ -e $LA/com.example.other.plist ]] && ok "uninstall: unrelated job kept" || bad "uninstall: unrelated job kept" kept removed
  [[ ! -e "$U/Applications/Claude Accounts.app" ]] && ok "uninstall: desktop app removed" || bad "uninstall: desktop app removed" removed kept
  [[ ! -e "$U/home/Applications/Claude Work.app" && -e "$U/home/Applications/Other.app" ]] && ok "uninstall: only cca launchers removed" || bad "uninstall: only cca launchers removed" "Work gone, Other kept" "$(ls $U/home/Applications)"
  [[ ! -e $U/home/.claude-accounts/cca.zsh && -d $U/home/.claude-accounts/profiles/keep ]] && ok "uninstall: script removed, data kept" || bad "uninstall: script removed, data kept" "cca.zsh gone, profiles kept" "$(ls -R $U/home/.claude-accounts)"
  eq "uninstall: .zshrc cleaned" "export A=1" "$(<$U/home/.zshrc)"
  mk_uninst; jobs_on router
  mkdir -p "$U/home/Applications/Claude Link Router.app/Contents/Resources"
  print -r -- /x/cca.zsh > "$U/home/Applications/Claude Link Router.app/Contents/Resources/cca-router"
  uninst; yes "uninstall: sign-in router: exits 0" $?
  [[ ! -e $LA/dev.cca.router.plist ]] && ok "uninstall: router job removed" || bad "uninstall: router job removed" removed kept
  has "uninstall: router job booted out" "launchctl bootout gui/$(id -u) $LA/dev.cca.router.plist" "$(<$U/launchctl.log)"
  [[ ! -e "$U/home/Applications/Claude Link Router.app" ]] && ok "uninstall: router app removed" || bad "uninstall: router app removed" removed kept
  has "uninstall: says the router went" "Removed the sign-in router" "$(<$U/out)"
  mk_uninst; jobs_on backup
  uninst; yes "uninstall: backup only: exits 0" $?
  [[ ! -e $LA/dev.cca.backup.plist ]] && ok "uninstall: backup only: removed" || bad "uninstall: backup only: removed" removed kept
  eq "uninstall: backup only: one bootout" 1 "$(grep -c bootout $U/launchctl.log)"
  mk_uninst; jobs_on update
  uninst; yes "uninstall: autoupdate only: exits 0" $?
  [[ ! -e $LA/dev.cca.update.plist ]] && ok "uninstall: autoupdate only: removed" || bad "uninstall: autoupdate only: removed" removed kept
  mk_uninst
  uninst; yes "uninstall: no jobs: exits 0" $?
  [[ ! -e $U/launchctl.log ]] && ok "uninstall: no jobs: launchctl not called" || bad "uninstall: no jobs: launchctl not called" "no calls" "$(<$U/launchctl.log)"
  mk_uninst; jobs_on backup update; : > $U/fail
  uninst; yes "uninstall: launchctl fails: still exits 0" $?
  [[ ! -e $LA/dev.cca.backup.plist && ! -e $LA/dev.cca.update.plist ]] && ok "uninstall: launchctl fails: plists still removed" || bad "uninstall: launchctl fails: plists still removed" removed "$(ls $LA)"
  rm -f $U/fail
  uninst; yes "uninstall: second run exits 0" $?
  mk_uninst; print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.other</string></dict></plist>' > "$U/Applications/Claude Accounts.app/Contents/Info.plist"
  uninst
  [[ -e "$U/Applications/Claude Accounts.app" ]] && ok "uninstall: another app with the same name is kept" || bad "uninstall: another app with the same name is kept" kept removed
  mk_uninst; mkdir -p "$U/Applications/CCA.app/Contents" "$U/home/Applications/CCA.app/Contents"
  cp "$U/Applications/Claude Accounts.app/Contents/Info.plist" "$U/Applications/CCA.app/Contents/Info.plist"
  print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.cca</string></dict></plist>' > "$U/home/Applications/CCA.app/Contents/Info.plist"
  uninst; yes "uninstall: both app names: exits 0" $?
  [[ ! -e "$U/Applications/CCA.app" && ! -e "$U/Applications/Claude Accounts.app" ]] && ok "uninstall: removes CCA.app and Claude Accounts.app" || bad "uninstall: removes CCA.app and Claude Accounts.app" "both gone" "$(ls $U/Applications)"
  [[ -e "$U/home/Applications/CCA.app" ]] && ok "uninstall: a foreign CCA.app is kept" || bad "uninstall: a foreign CCA.app is kept" kept removed
  mk_uninst; jobs_on backup
  uninst CCA_TEST_APPLICATIONS=/; no "uninstall: test folder / refused" $?
  has "uninstall: refusal says why" "must be a folder inside" "$(<$U/out)"
  [[ -e $LA/dev.cca.backup.plist ]] && ok "uninstall: refused run changes nothing" || bad "uninstall: refused run changes nothing" "plist kept" removed
  uninst CCA_TEST_APPLICATIONS=$REPO; no "uninstall: test folder outside the temp folder refused" $?
  uninst CCA_TEST_APPLICATIONS=$U/missing; no "uninstall: missing test folder refused" $?
fi
unset U LA NOJQ J

# 25. cca version from one version source; restore option values
mk_home
PV=$(jq -r .version $REPO/desktop/package.json)
eq "version: cca --version" "cca $PV" "$(run 'cca --version')"
eq "version: cca version" "cca $PV" "$(run 'cca version')"
eq "version: works without jq" "cca $PV" "$(run 'path=($T/bin); cca --version')"
eq "version: works outside the repository" "cca $PV" "$(run 'cd /; cca version')"
out=$(run 'CCA_VERSION=bad; cca version'); rc=$?
no "version: an invalid version fails" $rc
has "version: says the version is invalid" "no valid version" "$out"
has "help lists cca version" "cca version" "$(run 'cca help')"
if command -v node >/dev/null; then
  node $REPO/desktop/scripts/sync-version.js --check >/dev/null 2>&1; yes "version: the CLIs match desktop/package.json" $?
  VR=$T/vrepo; mkdir -p $VR/desktop/scripts
  cp $REPO/cca.zsh $REPO/cca.ps1 $VR/; cp $REPO/desktop/package.json $VR/desktop/; cp $REPO/desktop/scripts/sync-version.js $VR/desktop/scripts/
  sed -i '' 's/"version": "[^"]*"/"version": "9.8.7"/' $VR/desktop/package.json
  node $VR/desktop/scripts/sync-version.js --check >/dev/null 2>&1; no "version: a mismatch fails the check" $?
  eq "version: the check changes nothing" "$(grep '^typeset -g CCA_VERSION' $REPO/cca.zsh)" "$(grep '^typeset -g CCA_VERSION' $VR/cca.zsh)"
  node $VR/desktop/scripts/sync-version.js >/dev/null 2>&1; yes "version: sync rewrites the lines" $?
  eq "version: zsh line synced" "typeset -g CCA_VERSION=9.8.7" "$(grep '^typeset -g CCA_VERSION' $VR/cca.zsh)"
  eq "version: ps1 line synced" "\$script:CCA_VERSION = '9.8.7'" "$(grep 'CCA_VERSION = ' $VR/cca.ps1)"
  node $VR/desktop/scripts/sync-version.js --check >/dev/null 2>&1; yes "version: the check passes after a sync" $?
  print -r -- '{"version":"not-a-version"}' > $VR/desktop/package.json
  node $VR/desktop/scripts/sync-version.js --check >/dev/null 2>&1; no "version: an invalid package version fails" $?
  unset VR
else
  skip "version sync (node missing)"
fi
prof personal
out=$(run 'cca restore personal --account'); rc=$?
no "restore: --account without a value fails" $rc
has "restore: says --account needs a value" "--account needs a value" "$out"
unset PV

# 26. sign-in from the terminal, and the claude:// link router
mk_home
prof personal
print -r -- '{"plugin:figma:figma":{"timestamp":1},"plugin:x:figma":{"timestamp":2},"higgsfield":{"timestamp":3}}' > $A/profiles/personal/mcp-needs-auth-cache.json
out=$(run 'cca')
has "status: lists connectors waiting for sign-in, once each" "personal: higgsfield, figma" "$out"
has "status: says how to sign in" "cca signin <name>" "$out"
out=$(run 'cca signin'); rc=$?
no "signin without a name fails" $rc
has "signin: usage" "usage: cca signin <name>" "$out"
out=$(run 'cca signin personal </dev/null'); rc=$?
no "signin outside a terminal fails" $rc
has "signin: asks for a terminal" "run it in a terminal window" "$out"
hasnt "signin outside a terminal: claude not started" "ARGS=" "$out"

LA=$H/Library/LaunchAgents
PL=$LA/dev.cca.router.plist
RT='export CCA_LAUNCH_AGENTS=$HOME/Library/LaunchAgents CCA_ROUTER_APP=$T/apps/Router.app CCA_CLAUDE_APP=$T/Claude.app
mkdir -p $CCA_CLAUDE_APP
launchctl() { print -r -- "LAUNCHCTL $*" >> $T/launchctl.log; }
_cca_router_build() { mkdir -p $CCA_ROUTER_APP/Contents/Resources && print -r -- $CCA_SCRIPT > $CCA_ROUTER_APP/Contents/Resources/cca-router; print -r -- BUILD >> $T/build.log; }
_cca_set_link_opener() { print -r -- "SETOPENER $1" >> $T/opener.log; if [[ $1 == local.cca.claude-link-router ]]; then print -r -- $CCA_ROUTER_APP > $T/opener; else print -r -- $CCA_CLAUDE_APP > $T/opener; fi; }
_cca_link_opener() { cat $T/opener 2>/dev/null; }'
rm -rf $T/opener $T/opener.log $T/launchctl.log $T/build.log $T/apps
out=$(run "$RT"$'\n''cca router on'); rc=$?
yes "router on exits 0" $rc
has "router on: says it is on" "On: claude:// links now go to the Claude copy you used last" "$out"
eq "router on: builds the router app" BUILD "$(<$T/build.log)"
has "router on: makes the router the opener" "SETOPENER local.cca.claude-link-router" "$(<$T/opener.log)"
[[ -f $PL ]] && ok "router on: keep-on job written" || bad "router on: keep-on job written" "$PL" "missing"
plutil -lint $PL >/dev/null 2>&1; yes "router job plist is valid" $?
has "router job: runs the guard" "source $A/cca.zsh &amp;&amp; _cca_router_guard" "$(<$PL)"
has "router job: watches the link settings" "Library/Preferences/com.apple.LaunchServices</string>" "$(<$PL)"
has "router on: job loaded" "LAUNCHCTL bootstrap gui/$(id -u) $PL" "$(<$T/launchctl.log)"
has "router on: app registered" "LSREGISTER -f $T/apps/Router.app" "$(<$T/lsregister.log)"
out=$(run "$RT"$'\n''cca router status')
has "router status: on" "Router: on" "$out"
has "router status: job loaded" "Keep-on job: loaded" "$out"
out=$(run "$RT"$'\n''cca router off'); rc=$?
yes "router off exits 0" $rc
has "router off: gives the links back to Claude" "SETOPENER com.anthropic.claudefordesktop" "$(<$T/opener.log)"
[[ ! -e $PL ]] && ok "router off: job removed" || bad "router off: job removed" "gone" "still there"
has "router off: job unloaded" "LAUNCHCTL bootout gui/$(id -u) $PL" "$(<$T/launchctl.log)"
[[ ! -e $T/apps/Router.app && -n $(ls $T/trash 2>/dev/null | grep Router.app) ]] \
  && ok "router off: app moved to the Trash" || bad "router off: app moved to the Trash" "in trash" "$(ls $T/apps $T/trash 2>&1)"
has "router off: says where links go" "Off: claude:// links open with: $T/Claude.app" "$out"
# macOS keeps the router as the opener: the app must stay.
rm -rf $T/opener.log; out=$(run "$RT"$'\n''cca router on')
out=$(run "$RT"$'\n''_cca_set_link_opener() { print -r -- "SETOPENER $1" >> $T/opener.log; }'$'\n''cca router off'); rc=$?
no "router off: fails when macOS keeps the router" $rc
[[ -e $T/apps/Router.app ]] && ok "router off: app kept when the links did not move" || bad "router off: app kept when the links did not move" "kept" "gone"
out=$(run "$RT"$'\n''cca router nope'); rc=$?
no "router: unknown action fails" $rc

# Which copy gets a link
PK='_cca_instances() { printf "opencode\t222\npersonal\t111\n"; }'
eq "route: the copy in front gets the link" "111 personal the copy used last" "$(run "$PK"$'\n''_cca_front_pids() { print 999; print 111; print 222; }'$'\n''_cca_route_pick | tr "\t" " "')"
eq "route: order decides" "222 opencode the copy used last" "$(run "$PK"$'\n''_cca_front_pids() { print 222; print 111; }'$'\n''_cca_route_pick | tr "\t" " "')"
eq "route: one copy open" "111 personal the only copy open" "$(run '_cca_instances() { printf "personal\t111\n"; }'$'\n''_cca_route_pick | tr "\t" " "')"
eq "route: several open, none visible -> ask" 2 "$(run "$PK"$'\n''_cca_front_pids() { print 999; }'$'\n''_cca_route_pick >/dev/null; print $?')"
eq "route: no copy open" 1 "$(run '_cca_instances() { :; }'$'\n''_cca_route_pick >/dev/null; print $?')"

# Routing a link: delivered, logged without its code, refused when not claude://
rm -f $A/router.log $T/send.log $T/open.log
out=$(run "$PK"$'\n''_cca_front_pids() { print 111; }'$'\n''_cca_send_url() { print -r -- "SEND $1 $2" >> $T/send.log; }'$'\n''cca route "claude://claude.ai/mcp-auth-callback?code=SECRET1&state=s"'); rc=$?
yes "route exits 0" $rc
eq "route: link handed to the copy in front" "SEND 111 claude://claude.ai/mcp-auth-callback?code=SECRET1&state=s" "$(<$T/send.log)"
has "route: logged" "personal	sent to the copy used last	claude://claude.ai/mcp-auth-callback" "$(<$A/router.log)"
hasnt "route: log keeps no code" "SECRET1" "$(<$A/router.log)"
eq "route: log is private" 600 "$(mode $A/router.log)"
out=$(run "$PK"$'\n''_cca_front_pids() { print 111; }'$'\n''_cca_send_url() { return 1; }'$'\n''cca route "claude://claude.ai/x?code=S2"')
has "route: not delivered -> Claude opens it" "open -a /Applications/Claude.app claude://claude.ai/x?code=S2" "$(<$T/open.log)"
rm -f $T/open.log
out=$(run 'cca route "https://example.com/x"'); rc=$?
no "route: refuses a link that is not claude://" $rc
run 'u=$(printf "claude://h/p\nFAKE"); _cca_route_log - x "$u"; _cca_route_log - x "claude:SECRET3/x?y=1"' >/dev/null
eq "route log: a newline cannot write its own line" 0 "$(grep -c '^FAKE' $A/router.log)"
hasnt "route log: a link without a host is not logged" "SECRET3" "$(<$A/router.log)"

# The guard gives the links back only when a Claude copy took them
rm -f $T/opener.log
run "$RT"$'\n''mkdir -p $CCA_ROUTER_APP/Contents/Resources; print -r -- $CCA_SCRIPT > $CCA_ROUTER_APP/Contents/Resources/cca-router; print -r -- $CCA_CLAUDE_APP > $T/opener'$'\n''_cca_router_guard' >/dev/null
has "guard: takes the links back from Claude" "SETOPENER local.cca.claude-link-router" "$(<$T/opener.log)"
rm -f $T/opener.log
run "$RT"$'\n''_cca_router_guard' >/dev/null
[[ ! -s $T/opener.log ]] && ok "guard: nothing to do when the router has them" || bad "guard: nothing to do when the router has them" "no call" "$(<$T/opener.log)"

# The router app itself (real osacompile, built in the throwaway folder, never registered)
if (( $+commands[osacompile] )) && (( $+commands[codesign] )); then
  out=$(run 'CCA_ROUTER_APP=$T/build/Router.app _cca_router_build'); rc=$?
  yes "router build exits 0" $rc
  P=$T/build/Router.app/Contents/Info.plist
  eq "router app: bundle id" local.cca.claude-link-router "$(plutil -extract CFBundleIdentifier raw -o - $P 2>&1)"
  eq "router app: opens claude:// links" claude "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw -o - $P 2>&1)"
  eq "router app: no Dock icon" true "$(plutil -extract LSUIElement raw -o - $P 2>&1)"
  eq "router app: knows its cca.zsh" "$REPO/cca.zsh" "$(<$T/build/Router.app/Contents/Resources/cca-router)"
  has "router app: falls back to Claude when cca.zsh cannot load" "else open -a" "$(osadecompile $T/build/Router.app/Contents/Resources/Scripts/main.scpt 2>&1)"
  [[ ! -s $T/lsregister.log || $(<$T/lsregister.log) != *build/Router.app* ]] && ok "router build: not registered" || bad "router build: not registered" "no lsregister" "$(<$T/lsregister.log)"
else
  skip "router app build (osacompile or codesign missing)"
fi

# 27. cca codex: Codex CLI profiles, one CODEX_HOME per profile. A stub codex
# stands in for the real one, which no test may start.
# `cca codex add` refuses a profile whose socket path (<home>/ipc/ipc.sock) is
# longer than 100 bytes. Under the suite's TMPDIR every home is longer than
# that, so these tests keep their HOME in a short folder under /tmp; the stub,
# its log, the Trash and the bound folders stay in $T.
CX=$(mktemp -d /tmp/ccx.XXXXXX) || exit 1
CX=${CX:A}
[[ $CX == (/private|)/tmp/ccx.?* && -d $CX ]] || exit 1
trap 'rm -rf "$T" "$CX"' EXIT INT TERM
H0=$H A0=$A
H=$CX/h A=$H/.claude-accounts
CC=$T/cxctl CL=$T/cxctl/log
CW=$A/codex/homes/work CP=$A/codex/homes/personal C3=$A/codex/homes/third

# Fresh fake HOME (mk_home) plus the stub codex and a stub lsof. Files in $CC
# steer the stubs: login-fail, login-int and logout-noop (exist = on), app
# (error | apikey | exit | die | hang) and lsof (the PIDs lsof prints). The stub
# codex logs every call to $CL.
cx_home() {
  mk_home
  rm -rf $CC $T/trash
  mkdir -p $CC $T/work/proj/sub
  cat > $T/bin/codex <<'EOF'
#!/bin/sh
C=${0%/*}/../cxctl
echo "HOME=${CODEX_HOME-UNSET} ARGS=$*" >> "$C/log"
case "$1 $2" in
  "login status")
    [ -e "$CODEX_HOME/.signed" ] && { echo "Logged in using ChatGPT" >&2; exit 0; }
    echo "Not logged in" >&2; exit 1 ;;
  "login "*)
    [ -e "$C/login-int" ] && { kill -INT $PPID; sleep 1; exit 130; }
    [ -e "$C/login-fail" ] && exit 7
    : > "$CODEX_HOME/.signed"; echo "LOGIN ARGS=$*"; exit 0 ;;
  "logout "*)
    [ -e "$C/logout-noop" ] || rm -f "$CODEX_HOME/.signed"
    exit 0 ;;
  "app-server "*)
    mode=$(cat "$C/app" 2>/dev/null)
    [ "$mode" = hang ] && exec sleep 30
    [ "$mode" = exit ] && exit 3
    while read -r line; do
      [ "$mode" = die ] && exit 3
      case $line in
        *'"id":0'*) echo '{"id":0,"result":{"userAgent":"stub"}}' ;;
        *'"id":1'*)
          case $mode in
            error)  echo '{"id":1,"error":{"code":-32600,"message":"no"}}' ;;
            apikey) echo '{"id":1,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}' ;;
            *)      echo '{"id":1,"result":{"account":{"type":"chatgpt","email":"someone@example.com","planType":"plus"},"requiresOpenaiAuth":true}}' ;;
          esac ;;
      esac
    done ;;
  "bad "*) exit 2 ;;
  *) echo "HOME=${CODEX_HOME-UNSET} SQLITE=${CODEX_SQLITE_HOME-UNSET} KEY=${CODEX_API_KEY-UNSET} TOKEN=${CODEX_ACCESS_TOKEN-UNSET} FED=${OPENAI_FEDERATION_RULE_ID-UNSET} IDF=${OPENAI_IDENTITY_TOKEN_FILE-UNSET} WIC=${OPENAI_WORKLOAD_IDENTITY_CONTEXT-UNSET} OAK=${OPENAI_API_KEY-UNSET} ARGS=$*" ;;
esac
EOF
  print -r -- '#!/bin/sh
cat "${0%/*}/../cxctl/lsof" 2>/dev/null
exit 0' > $T/bin/lsof
  chmod +x $T/bin/codex $T/bin/lsof
}
cxlog() { cat $CL 2>/dev/null }
# Names, modes and contents of everything in ~/.claude-accounts except codex/.
cx_claude() { ( cd $A && find . -mindepth 1 -path ./codex -prune -o -print | sort | while read -r f; do print -r -- "$f $(mode $f) $([[ -f $f ]] && cksum < $f)"; done ) }
# Like run, with stderr kept apart in $T/cxerr.
erun() { env -u CLAUDECODE HOME=$H CCA_TRASH=$T/trash PATH=$T/bin:$PATH REPO=$REPO T=$T zsh -f -c 'source "$REPO/cca.zsh"; '"$SAFE"$'\n'"$1" 2>$T/cxerr }
# Like run, in an interactive shell: Ctrl-C stops the command, not the shell.
irun() { env -u CLAUDECODE HOME=$H CCA_TRASH=$T/trash PATH=$T/bin:$PATH REPO=$REPO T=$T zsh -f -i -c 'source "$REPO/cca.zsh"; '"$1" </dev/null 2>&1 }
# Like run, on a terminal: the wrapper prints its "which profile" line only there.
pty() { script -q /dev/null env -u CLAUDECODE HOME=$H CCA_TRASH=$T/trash PATH=$T/bin:$PATH REPO=$REPO T=$T zsh -f -c 'source "$REPO/cca.zsh"; '"$1" </dev/null 2>&1 }
# Without codex: only the system folders, where no codex is installed.
NOCX='path=(/usr/bin /bin /usr/sbin /sbin); '
# Every variable cca removes for codex, and OPENAI_API_KEY, which it keeps.
SCRUB='export CODEX_SQLITE_HOME=s CODEX_API_KEY=k CODEX_ACCESS_TOKEN=t OPENAI_FEDERATION_RULE_ID=f OPENAI_IDENTITY_TOKEN_FILE=i OPENAI_WORKLOAD_IDENTITY_CONTEXT=w OPENAI_API_KEY=o; '
GONE="SQLITE=UNSET KEY=UNSET TOKEN=UNSET FED=UNSET IDF=UNSET WIC=UNSET"

cx_home; prof personal
print -r -- "$T/work"$'\t'personal > $A/bindings
# A ~/.codex of the user's own: cca codex must never touch it.
mkdir -p $H/.codex; print -r -- own > $H/.codex/auth.json
OWN0=$(ls -lTR $H/.codex)
# Stop before any codex test if cca would use a folder outside the throwaway
# ones, or a codex that is not the stub.
for out in "${(@f)$(run 'print -rl -- $CCA_HOME $CCA_TRASH "$(_cca_codex_home x)" "$(_cca_codex_bin)"')}"; do
  [[ $out == $H/* || $out == $T/* ]] || { print -ru2 -- "tests: cca codex would use $out, outside the throwaway folders; stopping"; exit 1 }
done
# `cca list --json` as v0.2.1 printed it for this fixture, before `cca codex`
# existed: it must stay the same byte for byte (A13).
GOLD='{"version":1,"chromeProfiles":[],"default":"work","colors":["red","orange","yellow","green","teal","blue","purple","pink","gray"],"autobackup":false,"autoupdate":false,"snapshots":[],"accounts":[{"name":"work","isDefault":true,"email":"main@co.com","org":"Co","loggedIn":true,"color":null,"app":null,"chrome":null,"running":false,"folders":[]},{"name":"personal","isDefault":false,"email":null,"org":null,"loggedIn":false,"color":null,"app":null,"chrome":null,"running":false,"folders":["'$T/work'"]}]}'
eq "codex: cca list --json matches the v0.2.1 line" "$GOLD" "$(run 'cca list --json')"
CT0=$(cx_claude)

# No profile yet: nothing is created and no codex is started.
has "codex: no profiles yet" "No Codex profiles yet. Create one: cca codex add <name>" "$(run 'cca codex')"
eq "codex list --json: no profiles" "{\"version\":1,\"root\":\"$A/codex\",\"codexFound\":true,\"default\":null,\"wrapper\":false,\"profiles\":[]}" "$(run 'cca codex list --json')"
eq "codex wrapper: off at first, codex is the installed command" "codex: command" "$(run 'whence -w codex')"
[[ ! -e $A/codex && ! -s $CL ]] && ok "codex: listing creates nothing and starts no codex" || bad "codex: listing creates nothing and starts no codex" "no codex/ folder, no call" "$(ls -A $A/codex 2>&1) $(cxlog)"

# add (A1)
out=$(run 'cca codex add work'); rc=$?
yes "codex add exits 0" $rc
has "codex add: says where the login is kept" "Created Codex profile 'work' (login stored in: keyring)." "$out"
has "codex add: says how to sign in" "Sign in: cca codex login work" "$out"
eq "codex add: folder modes 700" "700 700 700" "$(mode $A/codex) $(mode $A/codex/homes) $(mode $CW)"
eq "codex add: the home holds only config.toml" config.toml "$(ls -A $CW)"
eq "codex add: config.toml is the store line" 'cli_auth_credentials_store = "keyring"' "$(<$CW/config.toml)"
eq "codex add: config.toml mode 600" 600 "$(mode $CW/config.toml)"
eq "codex add: codex/ holds only homes/" homes "$(ls -A $A/codex)"
eq "codex add: Claude data unchanged" "$CT0" "$(cx_claude)"
[[ ! -s $CL ]] && ok "codex add: does not start codex" || bad "codex add: does not start codex" "no call" "$(cxlog)"
eq "codex list --json: one profile" "{\"version\":1,\"root\":\"$A/codex\",\"codexFound\":true,\"default\":null,\"wrapper\":false,\"profiles\":[{\"name\":\"work\",\"home\":\"$CW\",\"store\":\"keyring\",\"loggedIn\":false,\"isDefault\":false,\"folders\":[]}]}" "$(run 'cca codex list --json')"
out=$(run 'cca codex add personal --store file'); yes "codex add --store file exits 0" $?
eq "codex add --store file: store line" 'cli_auth_credentials_store = "file"' "$(<$CP/config.toml)"
run 'cca codex add third --store auto' >/dev/null
eq "codex add --store auto: store line" 'cli_auth_credentials_store = "auto"' "$(<$C3/config.toml)"

# add: an existing profile (A3)
print -r -- kept > $CW/note
out=$(run 'cca codex add work --store file'); rc=$?
eq "codex add: an existing profile exits 1" 1 $rc
has "codex add: says the profile exists" "Codex profile 'work' already exists" "$out"
eq "codex add: the existing profile is untouched" 'cli_auth_credentials_store = "keyring" kept' "$(<$CW/config.toml) $(<$CW/note)"
rm -f $CW/note

# add: names, options and the socket path guard (A2)
N32=${(l:32::a:)}
for n in Work -x 'a b' ../x '' ${N32}a; do
  out=$(run "cca codex add '$n'"); rc=$?
  eq "codex add: name '$n' exits 1" 1 $rc
  has "codex add: name '$n' prints the usage" "usage: cca codex add" "$out"
done
for c in 'cca codex add' 'cca codex add x --store vault' 'cca codex add x --store' 'cca codex add x file' 'cca codex add x --store file extra'; do
  out=$(run "$c"); rc=$?
  eq "codex add: '$c' exits 1" 1 $rc
done
out=$(run "cca codex add $N32"); yes "codex add: a 32-character name is accepted" $?
eq "codex add: only the valid names got a folder" "$N32 personal third work" "$(ls $A/codex/homes | tr '\n' ' ' | sed 's/ $//')"
rm -rf $A/codex/homes/$N32
DEEP=$H/${(l:60::d:)}
out=$(run "CCA_HOME=$DEEP/.claude-accounts; cca codex add deep"); rc=$?
eq "codex add: a folder too deep for the socket exits 1" 1 $rc
has "codex add: says the folder is too deep" "too deep for Codex" "$out"
has "codex add: a long CCA_HOME asks for a shorter CCA_HOME" "Set CCA_HOME to a shorter folder" "$out"
hasnt "codex add: a long CCA_HOME does not ask for a shorter name" "Use a name of at most" "$out"
[[ ! -e $DEEP ]] && ok "codex add: too deep creates nothing" || bad "codex add: too deep creates nothing" "no folder" "$(ls -AR $DEEP 2>&1)"
# In a CCA_HOME of 60 characters a 14-character name fits (60 + 26 + 14 = 100
# bytes) and a 32-character one does not: the message names the longest that fits.
integer k=$(( 59 - ${#H} ))
if (( k >= 1 )); then
  MID=$H/${(l:k::m:)}
  out=$(run "CCA_HOME=$MID; cca codex add $N32"); rc=$?
  eq "codex add: a name too long for this folder exits 1" 1 $rc
  has "codex add: says the longest name that fits" "Use a name of at most 14 characters." "$out"
  out=$(run "CCA_HOME=$MID; cca codex add ${(l:15::b:)}"); rc=$?
  eq "codex add: one character more than that exits 1" 1 $rc
  out=$(run "CCA_HOME=$MID; cca codex add ${(l:14::b:)}"); yes "codex add: a name of that length is accepted" $?
  rm -rf $MID
else
  skip "codex add: the longest name that fits (no short folder for this test)"
fi
# The limit is in bytes: this path is 90 characters long and 110 bytes.
U=; repeat 20 U+=é
out=$(run "LC_ALL=en_US.UTF-8; CCA_HOME=$H/$U/.claude-accounts; cca codex add x"); rc=$?
eq "codex add: the socket limit counts bytes, not characters" 1 $rc
[[ ! -e $H/$U ]] && ok "codex add: too many bytes creates nothing" || bad "codex add: too many bytes creates nothing" "no folder" "folder made"

# list and list --json (A8)
out=$(run 'cd /; cca codex list')
has "codex list: a profile row" "  work           keyring  signed out" "$out"
has "codex list: the store of each profile" "  personal       file     signed out" "$out"
has "codex list: footer without a default" "Default: none (Codex's own ~/.codex). Wrapper: off." "$out"
eq "codex ls matches list" "$out" "$(run 'cd /; cca codex ls')"
out=$(run 'cca codex list extra'); eq "codex list: an extra argument exits 1" 1 $?
: > $CW/.signed
J=$(run 'cca codex list --json'); rc=$?
yes "codex list --json exits 0" $rc
print -r -- $J | jq -e . >/dev/null 2>&1; yes "codex list --json: output parses" $?
eq "codex list --json: one line" 1 "$(print -r -- $J | wc -l | tr -d ' ')"
eq "codex json: top-level keys" "codexFound default profiles root version wrapper" "$(jf 'keys | join(" ")')"
eq "codex json: profile keys" "folders home isDefault loggedIn name store" "$(jf '.profiles[0] | keys | join(" ")')"
eq "codex json: profiles in name order" "personal third work" "$(jf '[.profiles[].name] | join(" ")')"
eq "codex json: stores" "file auto keyring" "$(jf '[.profiles[].store] | join(" ")')"
eq "codex json: loggedIn follows the exit code of codex login status" "false false true" "$(jf '[.profiles[].loggedIn] | join(" ")')"
eq "codex json: home" $CW "$(jf '.profiles[2].home')"
has "codex list: signed in" "  work           keyring  signed in" "$(run 'cd /; cca codex list')"
print -r -- '# my own settings' > $C3/config.toml
eq "codex json: store unknown when the line is gone" unknown "$(run 'cca codex list --json' | jq -r '.profiles[1].store')"
print -r -- 'cli_auth_credentials_store = "auto"' > $C3/config.toml

# codex not installed: exit 127, and the lists say so (A8)
J=$(run "$NOCX"'cca codex list --json'); rc=$?
yes "codex list --json without codex exits 0" $rc
eq "codex json: codexFound false without codex" false "$(jf .codexFound)"
eq "codex json: loggedIn null without codex" "null null null" "$(jf '[.profiles[].loggedIn | tojson] | join(" ")')"
has "codex list: login unknown without codex" "  work           keyring  login unknown (codex not found)" "$(run "$NOCX"'cd /; cca codex list')"
for c in 'cca codex run work -- x' 'cca codex run -- x' 'cca codex login work' 'cca codex logout work' 'cca codex remove work'; do
  out=$(run "$NOCX$c"); rc=$?
  eq "codex missing: '$c' exits 127" 127 $rc
  has "codex missing: '$c' says so" "codex not found" "$out"
done
[[ -e $CW/.signed ]] && ok "codex missing: remove keeps the profile" || bad "codex missing: remove keeps the profile" "kept" "gone"
out=$(run "$NOCX"'cca codex status work'); rc=$?
yes "codex status without codex exits 0" $rc
has "codex status: says the sign-in state is unknown" "Sign-in state unknown: codex not found" "$out"
J=$(run "$NOCX"'cca codex status work --json')
eq "codex status json without codex" "false null" "$(jf '[.codexFound, .loggedIn] | map(tojson) | join(" ")')"
eq "codex: CCA_CODEX_BIN names the program" "HOME=$CW" "${$(run "$NOCX"'CCA_CODEX_BIN=$T/bin/codex cca codex run work -- x')%% *}"
out=$(run 'CCA_CODEX_BIN=$T/nope cca codex run work -- x'); eq "codex: a CCA_CODEX_BIN that is not there exits 127" 127 $?
out=$(run 'CCA_CODEX_BIN=$T/bin cca codex run work -- x'); eq "codex: a CCA_CODEX_BIN that is a folder exits 127" 127 $?

# run: the profile's CODEX_HOME and a scrubbed environment (A4)
eq "codex run: home set, login variables removed, OPENAI_API_KEY kept" "HOME=$CW $GONE OAK=o ARGS=--version" "$(run "$SCRUB"'cca codex run work -- --version')"
eq "codex run: nothing changes in the calling shell" "UNSET k" "$(run "$SCRUB"'cca codex run work -- x >/dev/null; print -r -- ${CODEX_HOME-UNSET} $CODEX_API_KEY')"
eq "codex run: arguments pass through, -- is optional" "ARGS=exec -c a b" "ARGS=${$(run 'cca codex run work exec -c "a b"')#* ARGS=}"
run 'cca codex run work -- bad' >/dev/null; eq "codex run: the exit code of codex comes back" 2 $?
out=$(run 'cca codex run nope -- x'); rc=$?
eq "codex run: an unknown profile exits 1" 1 $rc
has "codex run: says the profile is unknown" "no Codex profile 'nope'" "$out"
eq "codex run: a name beats an exported CODEX_HOME" "HOME=$CW" "${$(run 'export CODEX_HOME=$T/elsewhere; cca codex run work -- x')%% *}"

# which profile runs: CODEX_HOME > use > closest binding > default > none (A5)
eq "codex: no profile -> CODEX_HOME unset, variables still removed" "HOME=UNSET $GONE OAK=o ARGS=x" "$(run "$SCRUB"'cd /; cca codex run -- x')"
out=$(run 'cca codex default work'); yes "codex default exits 0" $?
eq "codex default: written to codex/default-name" work "$(<$A/codex/default-name)"
eq "codex: the default applies" "HOME=$CW" "${$(run 'cd /; cca codex run -- x')%% *}"
out=$(run 'cca codex bind personal $T/work/proj'); yes "codex bind exits 0" $?
has "codex bind: message" "$T/work/proj and its subfolders now use Codex profile: personal" "$out"
eq "codex: a bound folder beats the default" "HOME=$CP" "${$(run 'cd $T/work/proj/sub; cca codex run -- x')%% *}"
run 'cca codex bind third $T/work/proj/sub' >/dev/null
eq "codex: the closest binding wins" "HOME=$C3" "${$(run 'cd $T/work/proj/sub; cca codex run -- x')%% *}"
eq "codex: the outer binding still applies beside it" "HOME=$CP" "${$(run 'cd $T/work/proj; cca codex run -- x')%% *}"
eq "codex: use beats a binding" "HOME=$CW" "${$(run 'cd $T/work/proj; cca codex use work >/dev/null; cca codex run -- x')%% *}"
eq "codex: use --clear goes back to the binding" "HOME=$CP" "${$(run 'cd $T/work/proj; cca codex use work >/dev/null; cca codex use --clear >/dev/null; cca codex run -- x')%% *}"
eq "codex: an exported CODEX_HOME beats use, and codex runs unchanged" "HOME=$T/elsewhere SQLITE=s KEY=k TOKEN=t FED=f IDF=i WIC=w OAK=o ARGS=x" "$(run "$SCRUB"'export CODEX_HOME=$T/elsewhere; cd $T/work/proj; cca codex use work >/dev/null; cca codex run -- x')"
eq "codex: a CODEX_HOME that is not exported is ignored" "HOME=$CP" "${$(run 'CODEX_HOME=$T/elsewhere; cd $T/work/proj; cca codex run -- x')%% *}"
out=$(run 'export CODEX_THREAD_ID=t; cd /; cca codex run -- x')
has "codex: inside a Codex session without CODEX_HOME it warns" "its profile is unknown; using work (default)" "$out"
has "codex: and still runs" "HOME=$CW" "$out"
# Claude and Codex keep their own bindings and defaults, also under the same names.
eq "codex: Claude follows its own binding in a Codex-bound folder" personal "${$(run 'cd $T/work/proj/sub; _cca_resolve')%%$'\t'*}"
eq "codex: Codex ignores a Claude binding" "HOME=$CW" "${$(run 'cd $T/work; cca codex run -- x')%% *}"

# use
eq "codex use: shows the profile" "This terminal uses Codex profile: work  (cca codex use --clear to stop)" "$(run 'cca codex use work >/dev/null; cca codex use')"
has "codex use: shows that none is set" "follows Codex folder bindings and the Codex default" "$(run 'cca codex use')"
eq "codex use: kept in this shell, not exported" scalar "$(run 'cca codex use work >/dev/null; print -r -- ${(t)CCA_CODEX_ACCOUNT}')"
eq "codex use: CCA_CODEX_ACCOUNT from the environment picks the profile" "HOME=$CP" "${$(run '( export CCA_CODEX_ACCOUNT=personal; cd /; cca codex run -- x )')%% *}"
out=$(run 'cca codex use nope'); rc=$?
eq "codex use: an unknown profile exits 1" 1 $rc
has "codex use: says the profile is unknown" "no Codex profile 'nope'" "$out"

# bind, unbind and default write only codex/bindings and codex/default-name (A7)
eq "codex bind: lines in codex/bindings" "$T/work/proj"$'\t'"personal"$'\n'"$T/work/proj/sub"$'\t'"third" "$(<$A/codex/bindings)"
run 'cca codex bind work $T/work/proj' >/dev/null
eq "codex bind: binding a folder again replaces its line" "$T/work/proj/sub"$'\t'"third"$'\n'"$T/work/proj"$'\t'"work" "$(<$A/codex/bindings)"
run 'cca codex bind personal $T/work/proj' >/dev/null
out=$(run 'cd $T/work/proj; cca codex list')
has "codex list: * on the profile used here, with its folders" "* personal       file     signed out  $T/work/proj" "$out"
has "codex list: footer names the default" "Default: work. Wrapper: off." "$out"
J=$(run 'cca codex list --json')
eq "codex json: default" work "$(jf .default)"
eq "codex json: isDefault" "false false true" "$(jf '[.profiles[].isDefault] | join(" ")')"
eq "codex json: folders" "$T/work/proj" "$(jf '.profiles[0].folders[]')"
eq "codex json: folders empty array" "[]" "$(jf '.profiles[2].folders | tojson')"
out=$(run 'cca codex unbind $T/work/proj/sub/deeper'); rc=$?
eq "codex unbind: a child of a bound folder exits 1" 1 $rc
has "codex unbind: names the folder it follows" "it follows $T/work/proj/sub (third)" "$out"
out=$(run 'cd $T/work/proj/sub; cca codex unbind'); rc=$?
yes "codex unbind: the current folder exits 0" $rc
has "codex unbind: message" "Removed the Codex binding on $T/work/proj/sub" "$out"
eq "codex unbind: only that line is gone" "$T/work/proj"$'\t'"personal" "$(<$A/codex/bindings)"
out=$(run 'cca codex unbind /'); rc=$?
eq "codex unbind: an unbound folder exits 1" 1 $rc
has "codex unbind: says there is no binding" "no Codex binding on /" "$out"
for c in 'cca codex bind' 'cca codex bind nope' 'cca codex bind work $T/nope' 'cca codex default nope'; do
  out=$(run "$c"); rc=$?
  eq "codex: '$c' exits 1" 1 $rc
  has "codex: '$c' prints an error" "cca:" "$out"
done
eq "codex default: shows the default" "Codex default profile: work" "$(run 'cca codex default')"
eq "codex: codex/ holds only its own files" "bindings default-name homes" "$(ls -A $A/codex | tr '\n' ' ' | sed 's/ $//')"
eq "codex bind, unbind, default: Claude data unchanged" "$CT0" "$(cx_claude)"

# login: codex's own sign-in, one at a time (A9)
rm -f $CL $CW/.signed
out=$(run 'cca codex login work'); rc=$?
yes "codex login exits 0" $rc
eq "codex login: runs codex login in the profile's home, then asks who signed in" "HOME=$CW ARGS=login"$'\n'"HOME=$CW ARGS=app-server" "$(cxlog)"
has "codex login: prints the account, masked" "Codex profile 'work' is signed in as: s***@example.com (plus)" "$out"
hasnt "codex login: never the full address" "someone@" "$out"
[[ ! -e $A/codex/.login.lock ]] && ok "codex login: lock removed after a sign-in" || bad "codex login: lock removed after a sign-in" "no lock" "lock left"
rm -f $CL
out=$(run 'cca codex login work --device-auth'); yes "codex login --device-auth exits 0" $?
eq "codex login --device-auth: passed to codex" "HOME=$CW ARGS=login --device-auth" "$(cxlog | head -1)"
rm -f $CL
for c in 'cca codex login' 'cca codex login nope' 'cca codex login work --bogus' 'cca codex login work --device-auth extra' 'export CODEX_SANDBOX=seatbelt; cca codex login work'; do
  out=$(run "$c"); rc=$?
  eq "codex login: '$c' exits 1" 1 $rc
done
[[ ! -s $CL && ! -e $A/codex/.login.lock ]] && ok "codex login: a refused sign-in starts no codex and takes no lock" || bad "codex login: a refused sign-in starts no codex and takes no lock" "no call, no lock" "$(cxlog) $(ls -A $A/codex)"
sleep 30 &
sp=$!
print -r -- $sp > $A/codex/.login.lock
out=$(run 'cca codex login work'); rc=$?
eq "codex login: exits 1 while another sign-in holds the lock" 1 $rc
has "codex login: names the other sign-in" "another 'cca codex login' is running (shell PID $sp)" "$out"
eq "codex login: leaves the other sign-in's lock alone" $sp "$(<$A/codex/.login.lock)"
[[ ! -s $CL ]] && ok "codex login: starts no codex while locked" || bad "codex login: starts no codex while locked" "no call" "$(cxlog)"
kill $sp 2>/dev/null; wait $sp 2>/dev/null
out=$(run 'cca codex login work'); yes "codex login: takes over a lock whose shell is gone" $?
print -r -- garbage > $A/codex/.login.lock
out=$(run 'cca codex login work'); yes "codex login: takes over a lock without a PID" $?
: > $CC/login-fail
out=$(run 'cca codex login work'); rc=$?
eq "codex login: the exit code of a failed sign-in comes back" 7 $rc
hasnt "codex login: a failed sign-in names no account" "is signed in as" "$out"
[[ ! -e $A/codex/.login.lock ]] && ok "codex login: lock removed after a failed sign-in" || bad "codex login: lock removed after a failed sign-in" "no lock" "lock left"
rm -f $CC/login-fail
: > $CC/login-int
out=$(irun 'cca codex login work')
hasnt "codex login: Ctrl-C names no account" "is signed in as" "$out"
[[ ! -e $A/codex/.login.lock ]] && ok "codex login: lock removed after Ctrl-C" || bad "codex login: lock removed after Ctrl-C" "no lock" "lock left"
rm -f $CC/login-int $A/codex/.login.lock

# status: sign-in state and a masked account from codex's own app-server (A10)
rm -f $CL
out=$(erun 'cca codex status work'); rc=$?
yes "codex status exits 0" $rc
has "codex status: profile and reason" "Codex profile: work  (named in the command)" "$out"
has "codex status: folder" "  Folder:  $CW" "$out"
has "codex status: store" "  Login stored in: keyring" "$out"
has "codex status: masked account" "  Signed in as: s***@example.com (plus)" "$out"
hasnt "codex status: never the full address" "someone@" "$out"
eq "codex status: nothing on stderr" "" "$(<$T/cxerr)"
eq "codex status: asks codex for the state, then for the account" "HOME=$CW ARGS=login status"$'\n'"HOME=$CW ARGS=app-server" "$(cxlog)"
J=$(run 'cca codex status work --json')
print -r -- $J | jq -e . >/dev/null 2>&1; yes "codex status --json: output parses" $?
eq "codex status json: name, reason, home, store" "work|named in the command|$CW|keyring" "$(jf '[.name, .reason, .home, .store] | join("|")')"
eq "codex status json: loggedIn, account, codexFound" "true|s***@example.com (plus)|true" "$(jf '[.loggedIn, .account, .codexFound] | map(tostring) | join("|")')"
hasnt "codex status json: never the full address" "someone@" "$J"
for m in error exit die; do
  print -r -- $m > $CC/app
  out=$(erun 'cca codex status work'); rc=$?
  yes "codex status: exits 0 when the app-server answers '$m'" $rc
  has "codex status: account not named when the app-server answers '$m'" "  Signed in as: an account Codex did not name" "$out"
  eq "codex status: nothing on stderr when the app-server answers '$m'" "" "$(<$T/cxerr)"
done
eq "codex status json: account null when codex names none" null "$(run 'cca codex status work --json' | jq '.account')"
print -r -- apikey > $CC/app
has "codex status: an API key login is named as such" "  Signed in as: an API key" "$(run 'cca codex status work')"
print -r -- hang > $CC/app
integer t0=$SECONDS
out=$(erun 'cca codex status work'); rc=$?
(( rc == 0 && SECONDS - t0 <= 20 )) && ok "codex status: gives up on a silent app-server" || bad "codex status: gives up on a silent app-server" "exit 0 within 20 s" "exit $rc after $(( SECONDS - t0 )) s"
has "codex status: account not named after the timeout" "  Signed in as: an account Codex did not name" "$out"
eq "codex status: nothing on stderr after the timeout" "" "$(<$T/cxerr)"
rm -f $CC/app $CL
out=$(run 'cca codex status personal')
has "codex status: signed out" "  Signed out. Sign in: cca codex login personal" "$out"
eq "codex status: no account lookup for a signed-out profile" "HOME=$CP ARGS=login status" "$(cxlog)"
out=$(run 'cd $T/work/proj; cca codex status')
has "codex status: the profile used here and why" "Codex profile: personal  (folder $T/work/proj)" "$out"
out=$(run 'export OPENAI_API_KEY=o OPENAI_BASE_URL=u OPENAI_FEDERATION_RULE_ID=f; OPENAI_LOCAL=l; cca codex status work')
has "codex status: names the OPENAI_ variables codex will see" "Set in this terminal and passed to Codex: OPENAI_API_KEY, OPENAI_BASE_URL. Codex may use a key" "$out"
eq "codex status json: env lists exported, unscrubbed OPENAI_ variables" '["OPENAI_API_KEY","OPENAI_BASE_URL"]' "$(run 'export OPENAI_API_KEY=o OPENAI_BASE_URL=u OPENAI_FEDERATION_RULE_ID=f; OPENAI_LOCAL=l; cca codex status work --json' | jq -c .env)"
eq "codex status json: env empty" '[]' "$(run 'cca codex status work --json' | jq -c .env)"
eq "codex status json: no shared skills folder yet" false "$(run 'cca codex status work --json' | jq --arg p $H/.agents/skills '.sharedRoots | index($p) != null')"
mkdir -p $H/.agents/skills
has "codex status: names the folders every profile shares" "Shared by every Codex profile: $H/.agents/skills" "$(run 'cca codex status work')"
eq "codex status json: sharedRoots" true "$(run 'cca codex status work --json' | jq --arg p $H/.agents/skills '.sharedRoots | index($p) != null')"
rm -rf $H/.agents
rm -f $CL
out=$(run 'export CODEX_HOME=$T/elsewhere; cca codex status')
has "codex status: a CODEX_HOME of your own is named" "CODEX_HOME is set in this terminal: $T/elsewhere (CCA leaves it alone)" "$out"
J=$(run 'export CODEX_HOME=$T/elsewhere; cca codex status --json')
eq "codex status json: a CODEX_HOME of your own" "null|$T/elsewhere|null" "$(jf '[.name, .home, .loggedIn] | map(tostring) | join("|")')"
run 'cca codex default --clear' >/dev/null
[[ ! -e $A/codex/default-name ]] && ok "codex default --clear removes the file" || bad "codex default --clear removes the file" "no file" "file left"
has "codex default: says there is none" "No Codex default" "$(run 'cca codex default')"
out=$(run 'cd /; cca codex status')
has "codex status: no profile" "Codex profile: none. Codex uses its own ~/.codex (CCA does not look at it)." "$out"
eq "codex status json: no profile" "null|null|null" "$(run 'cd /; cca codex status --json' | jq -r '[.name, .home, .loggedIn] | map(tostring) | join("|")')"
[[ ! -s $CL ]] && ok "codex status: starts no codex for ~/.codex or a CODEX_HOME of your own" || bad "codex status: starts no codex for ~/.codex or a CODEX_HOME of your own" "no call" "$(cxlog)"
for c in 'cca codex status nope' 'cca codex status work personal'; do
  out=$(run "$c"); rc=$?
  eq "codex status: '$c' exits 1" 1 $rc
done

# A profile that the default, a binding or `use` still names after its folder
# was deleted by hand: reported as missing, not as signed out (A8).
run 'cca codex add gone; cca codex default gone' >/dev/null
rm -rf $A/codex/homes/gone; rm -f $CL
out=$(run 'cd /; cca codex status'); rc=$?
yes "codex status: a missing profile folder exits 0" $rc
has "codex status: a missing profile folder is reported" "Its folder is missing" "$out"
hasnt "codex status: a missing folder is not called signed out" "Signed out" "$out"
J=$(run 'cd /; cca codex status --json')
eq "codex status json: a missing folder" "gone|true|null|null" "$(jf '[.name, .homeMissing, .loggedIn, .store] | map(tostring) | join("|")')"
[[ ! -s $CL ]] && ok "codex status: starts no codex for a missing folder" || bad "codex status: starts no codex for a missing folder" "no call" "$(cxlog)"
eq "codex status json: homeMissing false for a profile that is there" false "$(run 'cca codex status work --json' | jq .homeMissing)"
# A name that cannot be a profile (here: the folder above the homes) is treated the same.
rm -f $CL
out=$(run 'export CCA_CODEX_ACCOUNT=..; cca codex status')
has "codex status: a name that is no profile name is reported as missing" "Its folder is missing" "$out"
[[ ! -s $CL ]] && ok "codex status: starts no codex for a name that is no profile name" || bad "codex status: starts no codex for a name that is no profile name" "no call" "$(cxlog)"
rm -f $CL
out=$(run 'cd /; cca codex run -- x'); rc=$?
eq "codex run: a profile whose folder is gone exits 1" 1 $rc
has "codex run: says the profile does not exist" "Codex profile 'gone' (default) does not exist" "$out"
[[ ! -s $CL ]] && ok "codex run: starts no codex for a missing folder" || bad "codex run: starts no codex for a missing folder" "no call" "$(cxlog)"
run 'cca codex default work' >/dev/null

# wrapper: plain `codex` follows the profile only after `cca codex wrapper on` (A6)
has "codex wrapper status: off" "The codex wrapper is off" "$(run 'cca codex wrapper status')"
out=$(run 'cca codex wrapper on; whence -w codex'); rc=$?
yes "codex wrapper on exits 0" $rc
has "codex wrapper on: message" "The codex wrapper is on" "$out"
has "codex wrapper on: codex is a function in this shell" "codex: function" "$out"
[[ -e $A/codex/wrapper ]] && ok "codex wrapper on: marker file written" || bad "codex wrapper on: marker file written" "codex/wrapper" "missing"
eq "codex wrapper: codex is a function in a new shell" "codex: function" "$(run 'whence -w codex')"
eq "codex wrapper: runs the profile used here" "HOME=$CP $GONE OAK=o ARGS=x y" "$(run "$SCRUB"'cd $T/work/proj; codex x y')"
eq "codex wrapper: the default elsewhere" "HOME=$CW" "${$(run 'cd /; codex x')%% *}"
eq "codex wrapper: leaves an exported CODEX_HOME alone" "HOME=$T/elsewhere" "${$(run 'export CODEX_HOME=$T/elsewhere; codex x')%% *}"
run 'codex bad' >/dev/null; eq "codex wrapper: the exit code of codex comes back" 2 $?
eq "codex wrapper: loads its helpers again when they are gone" "HOME=$CW" "${$(run "unfunction -m '_cca_*'; cd /; codex x")%% *}"
eq "codex wrapper: nothing but codex's output off a terminal" "HOME=$CW $GONE OAK=UNSET ARGS=x" "$(run 'cd /; codex x')"
has "codex list: footer shows the wrapper" "Default: work. Wrapper: on." "$(run 'cca codex list')"
eq "codex json: wrapper true" true "$(run 'cca codex list --json' | jq .wrapper)"
if (( $+commands[script] )); then
  out=$(pty 'cd /; codex x')
  has "codex wrapper: says which profile and why on a terminal" "codex profile: work (default)" "$out"
  has "codex wrapper: then runs codex" "HOME=$CW" "$out"
  hasnt "codex wrapper: CCA_QUIET hides that line" "codex profile:" "$(pty 'cd /; CCA_QUIET=1 codex x')"
  has "codex wrapper: says when CODEX_HOME comes from the environment" "codex: using CODEX_HOME from the environment" "$(pty 'export CODEX_HOME=$T/elsewhere; codex x')"
else
  skip "codex wrapper line on a terminal (script missing)"
fi
has "codex wrapper on: warns about an alias named codex" "'codex' is an alias" "$(run 'alias codex=true; cca codex wrapper on')"
has "codex wrapper on: warns about a codex function of your own" "'codex' was a shell function of yours" "$(run 'unfunction codex; unset _CCA_CODEX_WRAPPED; codex() { : }; cca codex wrapper on')"
out=$(run 'cca codex wrapper off; whence -w codex'); rc=$?
has "codex wrapper off: message" "The codex wrapper is off" "$out"
has "codex wrapper off: codex is the command again" "codex: command" "$out"
[[ ! -e $A/codex/wrapper ]] && ok "codex wrapper off: marker file removed" || bad "codex wrapper off: marker file removed" "gone" "still there"
eq "codex wrapper off: a new shell has no wrapper" "codex: command" "$(run 'whence -w codex')"
out=$(run 'cca codex wrapper nope'); eq "codex wrapper: an unknown action exits 1" 1 $?

# logout
rm -f $CL
out=$(run 'cca codex logout work'); rc=$?
yes "codex logout exits 0" $rc
eq "codex logout: runs codex logout in the profile's home" "HOME=$CW ARGS=logout" "$(cxlog)"
has "codex logout: the profile is signed out" " work           keyring  signed out" "$(run 'cca codex list')"
rm -f $CL
for c in 'cca codex logout' 'cca codex logout nope' 'cca codex logout work extra' 'export CODEX_SANDBOX=seatbelt; cca codex logout work' 'export CODEX_SANDBOX=seatbelt; cca codex remove work'; do
  out=$(run "$c"); rc=$?
  eq "codex: '$c' exits 1" 1 $rc
done
[[ ! -s $CL && -d $CW ]] && ok "codex: a refused logout or remove starts no codex" || bad "codex: a refused logout or remove starts no codex" "no call" "$(cxlog)"

# A decoy login file: its content must never show in anything cca prints (A12)
CAN=canary-$RANDOM-$RANDOM-$RANDOM
print -r -- "{\"OPENAI_API_KEY\":\"$CAN\",\"tokens\":{\"access_token\":\"$CAN\"}}" > $CW/auth.json
print -r -- "{\"OPENAI_API_KEY\":\"$CAN\"}" > $CP/auth.json
: > $CW/.signed
out=$(run 'cd $T/work/proj
cca codex; cca codex list --json; cca codex status; cca codex status --json
cca codex status work; cca codex status work --json; cca codex run work -- x
cca codex login work; cca codex logout work; cca codex add work; cca codex bind work $T/nope
cca codex use work; cca codex default; cca codex wrapper status; cca codex nosuch; cca codex help
cca; cca list; cca list --json')
hasnt "codex: a decoy auth.json never shows in what cca prints" $CAN "$out"

# remove: sign out with codex, then the Trash; nothing is deleted outright (A11)
print -r -- 4242 > $CC/lsof; rm -f $CL
out=$(run 'cca codex remove personal'); rc=$?
eq "codex remove: exits 1 while codex has the folder open" 1 $rc
has "codex remove: names the process" "Codex is using profile 'personal' (PID 4242)" "$out"
[[ -d $CP && ! -s $CL ]] && ok "codex remove: nothing done while codex has the folder open" || bad "codex remove: nothing done while codex has the folder open" "kept, no call" "$(cxlog)"
rm -f $CC/lsof
: > $CP/.signed; : > $CC/logout-noop
out=$(run 'cca codex remove personal'); rc=$?
eq "codex remove: exits 1 when codex could not sign out" 1 $rc
has "codex remove: says it was not removed" "could not sign out 'personal', so it was not removed" "$out"
[[ -d $CP ]] && ok "codex remove: a profile that is still signed in stays" || bad "codex remove: a profile that is still signed in stays" "kept" "gone"
rm -f $CC/logout-noop $CL
run 'cca codex bind third $T/work/proj/sub; cca codex default personal' >/dev/null
out=$(run 'cca codex remove personal'); rc=$?
yes "codex remove exits 0" $rc
has "codex remove: message" "Removed Codex profile 'personal': signed out and moved its folder to the Trash." "$out"
hasnt "codex remove: the decoy auth.json stays out of the output" $CAN "$out"
eq "codex remove: signs out with codex first, then checks" "HOME=$CP ARGS=logout"$'\n'"HOME=$CP ARGS=login status" "$(cxlog)"
[[ ! -e $CP ]] && ok "codex remove: the folder is gone" || bad "codex remove: the folder is gone" "gone" "still there"
eq "codex remove: one item in the Trash" 1 "$(ls $T/trash | grep -c '^personal\.')"
eq "codex remove: the folder went to the Trash whole" "auth.json config.toml" "$(ls -A $T/trash/personal.* | tr '\n' ' ' | sed 's/ $//')"
eq "codex remove: only its bindings dropped" "$T/work/proj/sub"$'\t'"third" "$(<$A/codex/bindings)"
[[ ! -e $A/codex/default-name ]] && ok "codex remove: its default dropped" || bad "codex remove: its default dropped" "no default" "$(<$A/codex/default-name)"
[[ -d $CW && -d $C3 ]] && ok "codex remove: other profiles untouched" || bad "codex remove: other profiles untouched" "kept" "gone"
eq "codex rm matches remove" "Removed Codex profile 'third': signed out and moved its folder to the Trash." "$(run 'cca codex rm third')"
for c in 'cca codex remove' 'cca codex remove nope' 'cca codex remove work extra'; do
  out=$(run "$c"); rc=$?
  eq "codex remove: '$c' exits 1" 1 $rc
done

# help, unknown commands and completion
has "help lists cca codex" "cca codex ..." "$(run 'cca help')"
out=$(run 'cca codex help')
has "codex help: lists the commands" "cca codex wrapper on|off|status" "$out"
has "codex help: states the order" "Order: CODEX_HOME already set > cca codex use > folder binding > Codex default > ~/.codex." "$out"
out=$(run 'cca codex nosuch'); rc=$?
eq "codex: an unknown command exits 1" 1 $rc
has "codex: an unknown command says so" "unknown codex command 'nosuch'" "$out"
COMP='compadd() { if [[ $1 == -a ]]; then print -r -- ${(P)2}; else [[ $1 == -- ]] && shift; print -r -- "$@"; fi }
_files() { print -r -- FILES "$@" }'
has "completion: cca offers codex" " codex " "$(run "$COMP"$'\n''words=(cca ""); CURRENT=2; _cca_complete')"
eq "completion: cca codex offers its commands" "list add login status use bind unbind default run logout remove wrapper help" "$(run "$COMP"$'\n''words=(cca codex ""); CURRENT=3; _cca_complete')"
eq "completion: cca codex use offers Codex profiles" work "$(run "$COMP"$'\n''words=(cca codex use ""); CURRENT=4; _cca_complete')"
eq "completion: cca codex wrapper offers its actions" "on off status" "$(run "$COMP"$'\n''words=(cca codex wrapper ""); CURRENT=4; _cca_complete')"
eq "completion: cca codex bind offers folders after the name" "FILES -/" "$(run "$COMP"$'\n''words=(cca codex bind work ""); CURRENT=5; _cca_complete')"
eq "completion: cca use still offers Claude accounts" "work personal" "$(run "$COMP"$'\n''words=(cca use ""); CURRENT=3; _cca_complete')"

# After every codex command: Claude's side and the user's own ~/.codex are as before (A7, A13)
eq "codex: Claude data unchanged by every codex command" "$CT0" "$(cx_claude)"
eq "codex: cca list --json still matches the v0.2.1 line" "$GOLD" "$(run 'cca list --json')"
eq "codex: ~/.codex untouched" "$OWN0" "$(ls -lTR $H/.codex)"
eq "codex: codex/ holds only its own files at the end" "bindings homes" "$(ls -A $A/codex | tr '\n' ' ' | sed 's/ $//')"
# Backups leave Codex profiles out, so no login file is ever copied (decision D4).
out=$(run 'export CCA_MAIN_APP_DATA="$HOME/Library/Application Support/Claude" CCA_LAUNCH_AGENTS=$HOME/Library/LaunchAgents; ps() { :; }; cca backup'); yes "codex: cca backup still exits 0" $?
[[ -z $(find $A/backups -name auth.json -o -name codex 2>/dev/null) ]] && ! grep -rqs -- $CAN $A/backups \
  && ok "codex: cca backup leaves Codex profiles out" || bad "codex: cca backup leaves Codex profiles out" "no codex/ in the snapshot" "$(find $A/backups -name auth.json -o -name codex 2>&1)"
H=$H0 A=$A0
# CX stays set: the exit trap removes that folder.
unset H0 A0 CC CL CW CP C3 NOCX SCRUB GONE GOLD CT0 OWN0 CAN COMP N32 DEEP U J sp t0

# A test that reached a safety stub forgot its own stub; say so.
for f in open launchctl-path front quit setopener send-safe; do
  [[ -s $T/$f.log ]] && print -r -- "note - a test reached the $f safety stub: $(head -1 $T/$f.log)"
done

print -r -- "$pass passed, $fail failed"
(( fail == 0 ))

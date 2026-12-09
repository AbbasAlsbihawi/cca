# cca — switch Claude Code between accounts.
#
# Each account has its own config folder (CLAUDE_CONFIG_DIR), so each keeps
# its own login. The default folder ~/.claude stays as one account; the others
# live in ~/.claude-accounts/profiles/<name>. settings.json, CLAUDE.md, skills
# and plugins are shared with ~/.claude through symlinks.
#
# Which account `claude` uses, first match wins:
#   1. `cca use <name>` in this terminal
#   2. a folder bound with `cca bind <name>` (that folder or a parent)
#   3. the default account (~/.claude)
#
# The Claude desktop app works the same way: `cca app <name> [color]` makes a
# "Claude <Name>" launcher that opens the app with its own data folder
# (--user-data-dir), so each account stays signed in to the app at once.
#
# Load from ~/.zshrc:  source ~/.claude-accounts/cca.zsh

: ${CCA_HOME:=$HOME/.claude-accounts}
: ${CCA_CLAUDE_APP:=/Applications/Claude.app}
: ${CCA_MAIN_DIR:=$HOME/.claude}
: ${CCA_MAIN_JSON:=$HOME/.claude.json}
: ${CCA_MAIN_APP_DATA:="$HOME/Library/Application Support/Claude"}
: ${CCA_LAUNCH_AGENTS:=$HOME/Library/LaunchAgents}
: ${CCA_CHROME_APP:="/Applications/Google Chrome.app"}
: ${CCA_CHROME_DATA:="$HOME/Library/Application Support/Google/Chrome"}
typeset -ga CCA_SHARED=(settings.json CLAUDE.md skills plugins agents commands output-styles keybindings.json)

# The CCA version. desktop/package.json is the source: `npm version` in desktop/
# rewrites this line (scripts/sync-version.js), and CI fails if it differs.
typeset -g CCA_VERSION=0.5.0

# Remember which file this shell loaded and when it changed, so `cca` can
# reload itself after an update instead of running old code.
typeset -g CCA_SCRIPT=${${(%):-%x}:A}
zmodload -F zsh/stat b:zstat 2>/dev/null
typeset -g CCA_LOADED=$(zstat +mtime -- $CCA_SCRIPT 2>/dev/null)

_cca_err() { print -ru2 -- "cca: $*" }

_cca_valid() { [[ $1 =~ '^[a-z0-9][a-z0-9_-]*$' ]] }

_cca_default_name() {
  local n
  [[ -r $CCA_HOME/default-name ]] && n=$(<$CCA_HOME/default-name)
  print -r -- ${n:-default}
}

_cca_exists() {
  _cca_valid "$1" && [[ $1 == "$(_cca_default_name)" || -d $CCA_HOME/profiles/$1 ]]
}

# Prints the account's config folder; prints nothing for the default account.
_cca_dir() {
  _cca_exists "$1" || return 1
  [[ $1 == "$(_cca_default_name)" ]] || print -r -- $CCA_HOME/profiles/$1
}

_cca_profiles() {
  emulate -L zsh
  local d
  _cca_default_name
  for d in $CCA_HOME/profiles/*(N/); do print -r -- ${d:t}; done
}

# Prints "name<TAB>folder" for the closest bound folder at or above $1.
# $2 is the bindings file (default: Claude's; `cca codex` passes its own).
_cca_bound() {
  emulate -L zsh
  local dir=${1:A} f=${2:-$CCA_HOME/bindings} p n best bestp
  [[ -r $f ]] || return 1
  while IFS=$'\t' read -r p n; do
    [[ -n $p && ( $dir == "$p" || $dir == "$p"/* ) ]] || continue
    (( ${#p} > ${#bestp} )) && { best=$n; bestp=$p }
  done < $f
  [[ -n $best ]] && print -r -- "$best"$'\t'"$bestp"
}

# Prints "name<TAB>reason" for the account `claude` uses in this folder.
_cca_resolve() {
  emulate -L zsh
  local hit
  if [[ -n $CCA_ACCOUNT ]]; then
    print -r -- "$CCA_ACCOUNT"$'\t'"set in this terminal"
  elif hit=$(_cca_bound $PWD); then
    print -r -- "${hit%%$'\t'*}"$'\t'"folder ${hit#*$'\t'}"
  else
    print -r -- "$(_cca_default_name)"$'\t'"default"
  fi
}

# Runs a command with the account's config folder.
_cca_exec() {
  local dir
  dir=$(_cca_dir "$1") || { _cca_err "no account '$1'. See: cca list"; return 1 }
  shift
  if [[ -n $dir ]]; then
    _cca_link_shared $dir
    env CLAUDE_CONFIG_DIR=$dir "$@"
  else
    env -u CLAUDE_CONFIG_DIR "$@"
  fi
}

# Links what the default account shares (CCA_SHARED) into an account's folder.
# It runs before each start, so a file added to ~/.claude later reaches every
# account. A file the account has of its own is kept.
_cca_link_shared() {
  emulate -L zsh
  local item
  for item in $CCA_SHARED; do
    [[ -e $CCA_MAIN_DIR/$item && ! -e $1/$item && ! -L $1/$item ]] && ln -s $CCA_MAIN_DIR/$item $1/$item
  done
  return 0
}

# A new account starts with the same MCP servers and theme as the default one.
# If Claude wrote the account's .claude.json first, it has no mcpServers yet:
# add them then. An account that has the key keeps what it has.
_cca_seed_config() {
  local f=$1/.claude.json
  [[ -r $CCA_MAIN_JSON ]] || return 0
  (( $+commands[jq] )) || return 0
  if [[ ! -e $f ]]; then
    ( umask 077
      jq '{mcpServers: (.mcpServers // {})} + (if .theme then {theme: .theme} else {} end)' \
        $CCA_MAIN_JSON > $f ) || rm -f $f
    return 0
  fi
  jq -e 'type == "object" and (has("mcpServers") | not)' $f >/dev/null 2>&1 || return 0
  ( umask 077
    jq --slurpfile main $CCA_MAIN_JSON '. + {mcpServers: ($main[0].mcpServers // {})}' $f > $f.cca-tmp ) \
    && mv -f $f.cca-tmp $f || rm -f $f.cca-tmp
  return 0
}

# Makes the config folder for a new account, without logging in.
_cca_create() {
  emulate -L zsh
  local dir=$CCA_HOME/profiles/$1
  mkdir -p $dir && chmod 700 $CCA_HOME $CCA_HOME/profiles $dir || return 1
  _cca_link_shared $dir
  _cca_seed_config $dir
}

_cca_add() {
  emulate -L zsh
  local name=$1
  if ! _cca_valid "$name"; then
    _cca_err "usage: cca add <name> [--email you@example.com] [--sso]  (name: a-z, 0-9, - and _)"
    return 1
  fi
  if _cca_exists $name; then
    _cca_err "account '$name' already exists. To log in again: cca login $name"
    return 1
  fi
  shift
  _cca_create $name || return 1
  print -r -- "Created account '$name'."
  _cca_login $name "$@"
}

_cca_login() {
  emulate -L zsh
  local name=$1
  if ! _cca_exists "$name"; then
    _cca_err "usage: cca login <name> [--email you@example.com] [--sso]"
    _cca_err "accounts: ${(j:, :)${(f)"$(_cca_profiles)"}}"
    return 1
  fi
  shift
  local dir=$(_cca_dir $name)
  [[ -n $dir ]] && _cca_seed_config $dir
  _cca_autobackup_on && { _cca_backup --quiet >/dev/null 2>&1 || : }
  print -r -- "Signing in '$name'. If the browser is signed in to another Claude account, switch it there first."
  _cca_exec $name claude auth login "$@"
}

_cca_use() {
  emulate -L zsh
  case $1 in
    '')
      if [[ -n $CCA_ACCOUNT ]]; then
        print -r -- "This terminal uses: $CCA_ACCOUNT  (cca use - to stop)"
      else
        print -r -- "This terminal follows folder bindings. Set one with: cca use <name>"
      fi ;;
    -|off)
      unset CCA_ACCOUNT
      print -r -- "This terminal follows folder bindings again." ;;
    *)
      _cca_exists "$1" || { _cca_err "no account '$1'. See: cca list"; return 1 }
      typeset -g CCA_ACCOUNT=$1
      print -r -- "This terminal now uses: $1" ;;
  esac
}

# Removes the binding on exactly folder $1 (in bindings file $2, default
# Claude's). Returns 1 if there was none.
_cca_drop_binding() {
  emulate -L zsh
  local f=${2:-$CCA_HOME/bindings} line found=0
  local -a keep
  [[ -r $f ]] || return 1
  for line in "${(@f)$(<$f)}"; do
    [[ -z $line ]] && continue
    if [[ ${line%%$'\t'*} == "$1" ]]; then found=1; else keep+=($line); fi
  done
  (( found )) || return 1
  if (( $#keep )); then print -rl -- $keep > $f; else : > $f; fi
}

_cca_bind() {
  emulate -L zsh
  local name=$1 dir=${2:-$PWD}
  [[ -n $name ]] || { _cca_err "usage: cca bind <name> [folder]"; return 1 }
  _cca_exists "$name" || { _cca_err "no account '$name'. See: cca list"; return 1 }
  [[ -d $dir ]] || { _cca_err "not a folder: $dir"; return 1 }
  dir=${dir:A}
  mkdir -p $CCA_HOME
  _cca_drop_binding $dir
  print -r -- "$dir"$'\t'"$name" >> $CCA_HOME/bindings
  print -r -- "$dir and its subfolders now use: $name"
}

_cca_unbind() {
  emulate -L zsh
  local dir=${${1:-$PWD}:A} hit
  if _cca_drop_binding $dir; then
    print -r -- "Removed the binding on $dir"
  elif hit=$(_cca_bound $dir); then
    _cca_err "$dir has no binding of its own; it follows ${hit#*$'\t'} (${hit%%$'\t'*})"
    return 1
  else
    _cca_err "no binding on $dir"
    return 1
  fi
}

_cca_run() {
  emulate -L zsh
  local name=$1
  [[ -n $name ]] || { _cca_err "usage: cca run <name> [claude args...]"; return 1 }
  shift
  _cca_exec $name claude "$@"
}

# Prints the connectors (MCP servers) that last asked an account to sign in, one
# short name per line ("plugin:figma:figma" -> "figma"). Claude keeps this list
# in the account's mcp-needs-auth-cache.json and drops a name once it signs in.
_cca_needs_signin() {
  emulate -L zsh
  local dir n
  local -a names
  dir=$(_cca_dir "$1") || return 1
  local f=${dir:-$CCA_MAIN_DIR}/mcp-needs-auth-cache.json
  [[ -r $f ]] && (( $+commands[jq] )) || return 0
  for n in ${(f)"$(jq -r 'keys[]' $f 2>/dev/null)"}; do
    n=${n//[[:cntrl:]]/}
    [[ -n $n ]] && names+=(${n##*:})
  done
  (( $#names )) && print -rl -- ${(u)names}
  return 0
}

# Signs in an account's connectors from the terminal. In the Claude app the
# browser sign-in returns to whichever app copy macOS picks, so with more than
# one copy open it can land in another account and fail. Claude in a terminal
# gets the sign-in back directly, under the right account.
_cca_signin() {
  emulate -L zsh
  local name=$1
  if [[ -z $name ]] || ! _cca_exists "$name"; then
    _cca_err "usage: cca signin <name>. Accounts: ${(j:, :)${(f)"$(_cca_profiles)"}}"
    return 1
  fi
  if [[ ! -t 0 || ! -t 1 ]]; then
    _cca_err "run it in a terminal window: cca signin $name"
    return 1
  fi
  local -a waiting=(${(f)"$(_cca_needs_signin $name)"})
  if (( $#waiting )); then
    print -r -- "'$name' connectors waiting for sign-in: ${(j:, :)waiting}"
  else
    print -r -- "'$name' has no connector waiting for sign-in (as Claude last saw it)."
  fi
  print -r -- "In Claude: type /mcp, pick the connector, sign in, and check the account on the browser page."
  print -r -- "When it shows connected, type /exit. Chats already open in the app see it in a new chat."
  _cca_exec $name claude
}

# Prints the Claude app data folder for an account; nothing for the default account.
_cca_app_data() {
  _cca_exists "$1" || return 1
  [[ $1 == "$(_cca_default_name)" ]] || print -r -- $CCA_HOME/desktop/$1
}

# Prints the PID of the Claude app already open for an account.
_cca_app_pid() {
  emulate -L zsh
  local data line pid args bin=$CCA_CLAUDE_APP/Contents/MacOS/Claude
  data=$(_cca_app_data "$1") || return 1
  for line in "${(@f)$(ps -axww -o pid=,args=)}"; do
    read -r pid args <<< $line
    [[ $args == "$bin" || $args == "$bin "* ]] || continue
    if [[ -z $data ]]; then
      [[ $args == *--user-data-dir=* ]] && continue
    else
      [[ "$args " == *" --user-data-dir=$data "* ]] || continue
    fi
    print -r -- $pid
    return 0
  done
  return 1
}

_cca_front() {
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $1) to true" >/dev/null 2>&1
}

# Opens the Claude app for an account, or brings it to the front if it is open.
# Never starts a second copy on the same data folder.
_cca_open() {
  emulate -L zsh
  local name=$1 pid data
  if ! _cca_exists "$name"; then
    _cca_err "usage: cca open <name>. Accounts: ${(j:, :)${(f)"$(_cca_profiles)"}}"
    return 1
  fi
  if pid=$(_cca_app_pid $name); then
    _cca_front $pid || _cca_err "could not bring '$name' to the front. Allow it in System Settings > Privacy & Security > Automation."
    return
  fi
  data=$(_cca_app_data $name)
  if [[ -z $data ]]; then
    open -n -a $CCA_CLAUDE_APP
  else
    mkdir -p $data && chmod 700 $CCA_HOME/desktop $data || return 1
    _cca_link_shared $CCA_HOME/profiles/$name
    _cca_seed_config $CCA_HOME/profiles/$name
    open -n -a $CCA_CLAUDE_APP --env CLAUDE_CONFIG_DIR=$CCA_HOME/profiles/$name --args --user-data-dir=$data
  fi
}

# Claude in Chrome signs in once per Chrome profile, so each account can have a
# profile of its own: `cca chrome <name> <profile>` links them in
# $CCA_HOME/chrome-profiles ("name<TAB>profile folder"), and `cca chrome <name>`
# opens Chrome in that profile.

# Prints "folder<TAB>name" for each Chrome profile, from Chrome's Local State.
# macOS lets Terminal read that file but not the desktop app, so each read is
# kept in $CCA_HOME/chrome-profiles-seen and used where the file cannot be read.
_cca_chrome_profiles() {
  emulate -L zsh
  local st="$CCA_CHROME_DATA/Local State" seen=$CCA_HOME/chrome-profiles-seen out
  if [[ -e $st && ! -r $st ]]; then
    [[ -r $seen ]] && print -r -- "$(<$seen)"
    return 0
  fi
  [[ -r $st ]] && (( $+commands[jq] )) || return 0
  out=$(jq -r '.profile.info_cache // {} | to_entries | sort_by(.key)[] | "\(.key)\t\(.value.name // .key)"' $st 2>/dev/null) || return 0
  if [[ -d $CCA_HOME ]] && [[ ! -r $seen || $out != "$(<$seen)" ]]; then
    print -r -- $out > $seen.$$ && mv -f $seen.$$ $seen
  fi
  [[ -n $out ]] && print -r -- $out
  return 0
}

# True when Chrome's Local State is there but cannot be read (the desktop app).
_cca_chrome_unreadable() { [[ -e "$CCA_CHROME_DATA/Local State" && ! -r "$CCA_CHROME_DATA/Local State" ]] }

# Prints the Chrome profile folder linked to an account.
_cca_chrome_linked() {
  local f=$CCA_HOME/chrome-profiles n p
  [[ -r $f ]] || return 1
  while IFS=$'\t' read -r n p || [[ -n $n ]]; do
    [[ $n == "$1" && -n $p ]] && { print -r -- $p; return 0 }
  done < $f
  return 1
}

# Links an account to a Chrome profile folder; an empty folder drops the link.
_cca_chrome_set() {
  emulate -L zsh
  local f=$CCA_HOME/chrome-profiles line
  local -a keep
  if [[ -r $f ]]; then
    for line in "${(@f)$(<$f)}"; do
      [[ -z $line || ${line%%$'\t'*} == "$1" ]] || keep+=($line)
    done
  fi
  [[ -n $2 ]] && keep+=("$1"$'\t'"$2")
  if (( $#keep )); then print -rl -- $keep > $f; else : > $f; fi
}

_cca_chrome() {
  emulate -L zsh
  local name=$1 want=$2 line dir pname n
  local -a profs found accts
  profs=(${(f)"$(_cca_chrome_profiles)"})
  # Listing and linking need the profiles. Opening a linked profile and unlinking
  # do not, so they still work where Chrome's folder cannot be read.
  if (( ! $#profs )) && { [[ -z $name || ( -n $want && $want != --unlink ) ]] || ! _cca_chrome_unreadable }; then
    if _cca_chrome_unreadable; then _cca_err "cannot read Chrome's profiles from here; run cca chrome once in Terminal"
    elif (( ! $+commands[jq] )); then _cca_err "cca chrome needs jq (brew install jq)"
    else _cca_err "no Chrome profiles found in $CCA_CHROME_DATA. Open Google Chrome once first."
    fi
    return 1
  fi
  # No account: list the profiles and the accounts linked to each.
  if [[ -z $name ]]; then
    for line in $profs; do
      dir=${line%%$'\t'*} pname=${line#*$'\t'} accts=()
      for n in ${(f)"$(_cca_profiles)"}; do
        [[ $(_cca_chrome_linked $n) == "$dir" ]] && accts+=$n
      done
      printf '%-12s %-20s %s\n' $dir $pname "${accts:+-> ${(j:, :)accts}}"
    done
    return 0
  fi
  if ! _cca_exists "$name"; then
    _cca_err "usage: cca chrome [<name> [<profile>|--unlink]]. Accounts: ${(j:, :)${(f)"$(_cca_profiles)"}}"
    return 1
  fi
  if [[ $want == --unlink ]]; then
    _cca_chrome_set $name '' && print -r -- "'$name' has no Chrome profile now."
    return
  fi
  # A profile: its folder name ("Profile 3"), or the name Chrome shows ("Work").
  if [[ -n $want ]]; then
    for line in $profs; do [[ ${line%%$'\t'*} == "$want" ]] && found=($line); done
    if (( ! $#found )); then
      for line in $profs; do [[ ${(L)${line#*$'\t'}} == ${(L)want} ]] && found+=($line); done
    fi
    if (( $#found != 1 )); then
      (( $#found )) && _cca_err "more than one Chrome profile is called '$want'; use its folder name. See: cca chrome" \
        || _cca_err "no Chrome profile '$want'. See: cca chrome"
      return 1
    fi
    mkdir -p $CCA_HOME && _cca_chrome_set $name ${found[1]%%$'\t'*} || return 1
    print -r -- "Linked '$name' to the Chrome profile '${found[1]#*$'\t'}'. Open it: cca chrome $name"
    return 0
  fi
  if ! dir=$(_cca_chrome_linked $name); then
    _cca_err "'$name' has no Chrome profile yet. Link one: cca chrome $name <profile>  (see: cca chrome)"
    return 1
  fi
  # A folder Chrome no longer knows would open as a new, empty profile. Without
  # the profiles (Chrome's folder unreadable, nothing kept) the link is trusted.
  found=()
  for line in $profs; do [[ ${line%%$'\t'*} == "$dir" ]] && found=($line); done
  if (( $#profs && ! $#found )); then
    _cca_err "the Chrome profile '$dir' linked to '$name' is gone. Link another: cca chrome $name <profile>"
    return 1
  fi
  if [[ ! -d $CCA_CHROME_APP ]]; then
    _cca_err "Google Chrome is not at $CCA_CHROME_APP"
    return 1
  fi
  # -n starts Chrome's launcher even when Chrome is open; it hands the profile to the running Chrome.
  open -na $CCA_CHROME_APP --args --profile-directory=$dir
}

# Colours `cca app` can tint the launcher icon with.
typeset -ga _CCA_COLORS=(red orange yellow green teal blue purple pink gray)

# Recolours an .icns: _cca_tint <src.icns> <dest.icns> <color>. Returns non-zero on any failure.
_cca_tint() {
  emulate -L zsh
  local src=$1 dest=$2 color=$3 tmp
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/cca-tint.XXXXXX") || return 1
  {
    iconutil -c iconset -o $tmp/in.iconset $src >/dev/null 2>&1 || return 1
    osascript -l JavaScript - $tmp/in.iconset $color >/dev/null 2>&1 <<'JS' || return 1
ObjC.import('Cocoa');
ObjC.import('CoreImage');
function run(argv) {
  var dir = argv[0], color = argv[1];
  var hues = {red: 0, orange: 30, yellow: 50, green: 140, teal: 178, blue: 215, purple: 275, pink: 330};
  var fm = $.NSFileManager.defaultManager;
  var names = ObjC.deepUnwrap(fm.contentsOfDirectoryAtPathError(dir, $()));
  var files = names.filter(function (n) { return /\.png$/.test(n); });
  if (!files.length) throw new Error('no png');
  var widths = {}, big = files[0];
  files.forEach(function (n) {
    widths[n] = $.NSBitmapImageRep.imageRepWithContentsOfFile(dir + '/' + n).pixelsWide;
    if (widths[n] > widths[big]) big = n;
  });
  // Measure the hue of the plain tile area of the largest icon.
  var rep = $.NSBitmapImageRep.imageRepWithContentsOfFile(dir + '/' + big);
  var c = rep.colorAtXY(Math.floor(rep.pixelsWide * 0.5), Math.floor(rep.pixelsHigh * 0.12))
             .colorUsingColorSpace($.NSColorSpace.sRGBColorSpace);
  var tile = c.hueComponent * 360;
  var sat = 1.3, bright = 0;
  if (color === 'gray') sat = 0;
  if (color === 'orange') { sat = 2.0; bright = 0.08; }
  function tint(img, angle) {
    var f = $.CIFilter.filterWithName('CIHueAdjust');
    f.setValueForKey(img, 'inputImage');
    f.setValueForKey(angle, 'inputAngle');
    var g = $.CIFilter.filterWithName('CIColorControls');
    g.setValueForKey(f.valueForKey('outputImage'), 'inputImage');
    g.setValueForKey(sat, 'inputSaturation');
    g.setValueForKey(bright, 'inputBrightness');
    return g.valueForKey('outputImage');
  }
  // CIHueAdjust turns the colour in YIQ space, not HSV: positive angles raise the hue,
  // but the result drifts. Adjust the angle on the tile colour until its hue hits the target.
  var angle = 0;
  if (color !== 'gray') {
    var px = Math.floor(rep.pixelsWide * 0.5), py = Math.floor(rep.pixelsHigh * 0.88);
    var probe = $.CIImage.imageWithContentsOfURL($.NSURL.fileURLWithPath(dir + '/' + big))
                  .imageByCroppingToRect($.CGRectMake(px, py, 1, 1));
    angle = (hues[color] - tile) * Math.PI / 180;
    var best = angle, bestErr = 999;
    for (var i = 0; i < 12; i++) {
      var pr = $.NSBitmapImageRep.alloc.initWithCIImage(tint(probe, angle));
      var h = pr.colorAtXY(0, 0).colorUsingColorSpace($.NSColorSpace.sRGBColorSpace).hueComponent * 360;
      var d = hues[color] - h;
      if (d > 180) d -= 360;
      if (d < -180) d += 360;
      if (Math.abs(d) < bestErr) { bestErr = Math.abs(d); best = angle; }
      if (bestErr < 1) break;
      angle += d * Math.PI / 180 / (1 + i / 3);
    }
    angle = best;
  }
  files.forEach(function (n) {
    var img = $.CIImage.imageWithContentsOfURL($.NSURL.fileURLWithPath(dir + '/' + n));
    var out = $.NSBitmapImageRep.alloc.initWithCIImage(tint(img, angle));
    var png = out.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));
    if (!png.writeToFileAtomically(dir + '/' + n, true)) throw new Error('write failed');
  });
  return '';
}
JS
    iconutil -c icns -o $dest $tmp/in.iconset >/dev/null 2>&1 || return 1
  } always {
    rm -rf $tmp
  }
}

# Prints the path of the launcher app for an account.
_cca_launcher() {
  print -r -- "$HOME/Applications/Claude ${(C)1}.app"
}

# LaunchServices registration, in one place so tests can replace it.
_cca_lsregister() {
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister "$@"
}

# Makes "~/Applications/Claude <Name>.app", a launcher for `cca open <name>`.
_cca_app() {
  emulate -L zsh
  local name=$1 color=$2
  if ! _cca_valid "$name"; then
    _cca_err "usage: cca app <name> [color]. Colors: ${(j:, :)_CCA_COLORS}"
    return 1
  fi
  if [[ -n $color && ${_CCA_COLORS[(Ie)$color]} -eq 0 ]]; then
    _cca_err "unknown color '$color'. Colors: ${(j:, :)_CCA_COLORS}"
    return 1
  fi
  local dest=$(_cca_launcher $name)
  local res=$dest/Contents/Resources out
  local icon=$(defaults read $CCA_CLAUDE_APP/Contents/Info CFBundleIconFile 2>/dev/null)
  if [[ -e $dest && ! -e $res/cca-account ]]; then
    _cca_err "$dest exists and was not made by cca, so it was left alone"
    return 1
  fi
  # No colour given: keep the one saved in the existing launcher.
  [[ -z $color && -r $res/cca-color ]] && color=$(<$res/cca-color)
  [[ ${_CCA_COLORS[(Ie)$color]} -eq 0 ]] && color=
  _cca_exists $name || _cca_create $name || return 1
  rm -rf $dest
  mkdir -p $HOME/Applications
  out=$(osacompile -o $dest -e "do shell script \"/bin/zsh -f -c 'source $CCA_HOME/cca.zsh && cca open $name'\"" 2>&1) \
    || { _cca_err "osacompile failed: $out"; return 1 }
  # Show the Claude icon instead of the script icon.
  if [[ -n $icon ]]; then
    cp $CCA_CLAUDE_APP/Contents/Resources/${icon%.icns}.icns $res/applet.icns
    if [[ -n $color ]]; then
      if _cca_tint $CCA_CLAUDE_APP/Contents/Resources/${icon%.icns}.icns $res/applet.tmp.icns $color; then
        mv -f $res/applet.tmp.icns $res/applet.icns
      else
        rm -f $res/applet.tmp.icns
        print -u2 -r -- "cca: could not tint the icon $color, kept the plain icon"
        color=
      fi
    fi
    rm -f $res/Assets.car
    plutil -remove CFBundleIconName $dest/Contents/Info.plist 2>/dev/null
  fi
  print -r -- $name > $res/cca-account
  [[ -n $color ]] && print -r -- $color > $res/cca-color
  codesign --force --sign - $dest 2>/dev/null
  touch $dest
  # Make Finder and the Dock show the new icon now, not a cached one.
  _cca_lsregister -f $dest 2>/dev/null
  print -r -- "Made: $dest"
  if [[ $name != "$(_cca_default_name)" && ! -d $CCA_HOME/desktop/$name ]]; then
    print -r -- "First sign-in: quit every Claude window (Cmd+Q), open 'Claude ${(C)name}', sign in, then reopen the others."
    print -r -- "Connectors (MCP servers) need the same, or sign them in from the terminal: cca signin $name."
  fi
}

# Moves a file or folder to the Trash, so a removal can be undone.
_cca_trash() {
  if [[ -n $CCA_TRASH ]]; then
    mkdir -p $CCA_TRASH && mv $1 $CCA_TRASH/${1:t}.$(date +%s).$RANDOM
  elif [[ -x /usr/bin/trash ]]; then
    /usr/bin/trash $1
  else
    mv $1 $HOME/.Trash/${1:t}.$(date +%s).$RANDOM
  fi
}

# Drops every folder binding that points to account $1 (in bindings file $2,
# default Claude's).
_cca_drop_account_bindings() {
  emulate -L zsh
  local f=${2:-$CCA_HOME/bindings} line
  local -a keep
  [[ -r $f ]] || return 0
  for line in "${(@f)$(<$f)}"; do
    [[ -z $line || ${line#*$'\t'} == "$1" ]] || keep+=($line)
  done
  if (( $#keep )); then print -rl -- $keep > $f; else : > $f; fi
}

# Removes an account: logs it out, drops its folder bindings and moves its
# config folder, Claude app data and launcher to the Trash. The default
# account keeps ~/.claude; only its login and launcher go.
_cca_remove() {
  emulate -L zsh
  local name=$1 dir data pid default=$(_cca_default_name)
  local app=$(_cca_launcher $name)
  if ! _cca_exists "$name"; then
    _cca_err "usage: cca remove <name>. Accounts: ${(j:, :)${(f)"$(_cca_profiles)"}}"
    return 1
  fi
  if [[ $name != "$default" ]] && pid=$(_cca_app_pid $name); then
    _cca_err "the Claude app for '$name' is open (PID $pid). Quit it first (Cmd+Q)."
    return 1
  fi
  _cca_autobackup_on && { _cca_backup --quiet >/dev/null 2>&1 || : }
  dir=$(_cca_dir $name)
  data=$(_cca_app_data $name)
  _cca_exec $name claude auth logout >/dev/null 2>&1
  _cca_drop_account_bindings $name
  [[ -r $CCA_HOME/chrome-profiles ]] && _cca_chrome_set $name ''
  [[ -e $app/Contents/Resources/cca-account ]] && _cca_trash $app
  [[ -n $data && -d $data ]] && _cca_trash $data
  [[ -n $dir && -d $dir ]] && _cca_trash $dir
  [[ $CCA_ACCOUNT == "$name" ]] && unset CCA_ACCOUNT
  if [[ $name == "$default" ]]; then
    print -r -- "Logged out '$name' and moved its launcher to the Trash. ~/.claude and its settings stay."
  else
    print -r -- "Removed '$name': logged out and moved its folders and launcher to the Trash."
  fi
}

# Prints the Claude account UUID of a cca account: from its terminal login,
# or from the one account its Claude app copy has signed in with.
_cca_account_uuid() {
  emulate -L zsh
  local json=$CCA_HOME/profiles/$1/.claude.json id
  local -a dirs
  if [[ -r $json ]]; then
    if (( $+commands[jq] )); then
      id=$(jq -r '.oauthAccount.accountUuid // empty' $json 2>/dev/null)
    elif [[ $(<$json) =~ '"accountUuid"[[:space:]]*:[[:space:]]*"([0-9a-f-]+)"' ]]; then
      id=$match[1]
    fi
  fi
  if [[ -z $id ]]; then
    dirs=($CCA_HOME/desktop/$1/claude-code-sessions/*(N/:t))
    (( $#dirs == 1 )) && id=$dirs[1]
  fi
  [[ -n $id ]] && print -r -- $id
}

# Prints "transcripts<TAB>session lists": the two folders of an account that cca protects.
_cca_data_dirs() {
  emulate -L zsh
  _cca_exists "$1" || return 1
  if [[ $1 == "$(_cca_default_name)" ]]; then
    print -r -- $CCA_MAIN_DIR/projects$'\t'$CCA_MAIN_APP_DATA/claude-code-sessions
  else
    print -r -- $CCA_HOME/profiles/$1/projects$'\t'$CCA_HOME/desktop/$1/claude-code-sessions
  fi
}

# Prints the backup snapshot names, newest first.
_cca_snapshots() {
  emulate -L zsh
  setopt local_options extended_glob null_glob
  local d
  for d in $CCA_HOME/backups/[0-9](#c4)-[0-9](#c2)-[0-9](#c2)_[0-9](#c6)(-<->)#(/On); do
    print -r -- ${d:t}
  done
}

# Copies a folder with APFS clones (instant, no extra space); plain copy if cloning fails.
_cca_clone() {
  cp -Rcp $1 $2 2>/dev/null || { rm -rf "${2:?}"; cp -Rp $1 $2 }
}

# Prints one top-level string field of a JSON file.
_cca_json_field() {
  if (( $+commands[jq] )); then
    jq -r --arg k $2 '.[$k] // empty | strings' $1 2>/dev/null
  else
    python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print(v if isinstance(v,str) else "")' $1 $2 2>/dev/null
  fi
}

# Copies file $1 to $2 only if $2 is missing. Returns 1 if it was there ($n_old counts those); counts a failed copy in $bad.
# With $dry set it copies nothing and collects the new session files in $would.
_cca_put() {
  if [[ -e $2 || -L $2 ]]; then n_old+=1; return 1; fi
  if [[ -n $dry ]]; then [[ ${2:t} == local_*.json ]] && would+=$2; return 0; fi
  mkdir -p ${2:h} && { cp -cp $1 $2 2>/dev/null || cp -p $1 $2 } && return 0
  _cca_err "could not copy $1"
  bad+=1
  return 1
}

# Copies the files under $1 that are missing under $2. Kind sess counts session
# files (to $n_sess), tr counts transcripts (to $n_tr). The caller declares the counters.
_cca_fill() {
  emulate -L zsh
  setopt local_options null_glob
  local f rel
  for f in $1/**/*(.DN); do
    rel=${f#$1/}
    [[ ${rel:t} == .DS_Store ]] && continue
    _cca_put $f $2/$rel || continue
    case $3 in
      sess) [[ ${rel:t} == local_*.json ]] && n_sess+=1 ;;
      tr)   [[ $rel == */*.jsonl && $rel != */*/* ]] && n_tr+=1 ;;
    esac
  done
  return 0
}

# True when the daily autobackup is on. `cca login` and `cca remove` back up
# first only then, so `cca autobackup off` stops every automatic snapshot.
_cca_autobackup_on() {
  [[ -f $CCA_LAUNCH_AGENTS/dev.cca.backup.plist ]]
}

# Snapshots every account's transcripts and desktop session lists, plus bindings
# and the default name, into ~/.claude-accounts/backups/<time>. Keeps the newest
# $CCA_BACKUP_KEEP (30). `cca backup list` shows them.
_cca_backup() {
  emulate -L zsh
  setopt local_options extended_glob null_glob
  local quiet name d proj sess src snap stamp keep=${CCA_BACKUP_KEEP:-30}
  local root=$CCA_HOME/backups lock=$CCA_HOME/backups/.lock
  integer n=1 accts=0 dirs=0 bad=0 got
  local -a snaps old
  case $1 in
    list)    _cca_snapshots; return 0 ;;
    --quiet) quiet=1 ;;
    '')      ;;
    *)       _cca_err "usage: cca backup [--quiet]  or  cca backup list"; return 1 ;;
  esac
  [[ $keep == <-> ]] && (( keep >= 1 )) || keep=30
  mkdir -p $root && chmod 700 $CCA_HOME $root || return 1
  # One run at a time; a lock older than an hour is left over from a crash.
  if ! mkdir $lock 2>/dev/null; then
    [[ -n $(find $lock -maxdepth 0 -mmin +60 2>/dev/null) ]] && rmdir $lock 2>/dev/null
    mkdir $lock 2>/dev/null || { _cca_err "another backup is running"; return 1 }
  fi
  {
    stamp=$(date +%Y-%m-%d_%H%M%S) snap=$root/$stamp
    while [[ -e $snap ]]; do n+=1; snap=$root/$stamp-$n; done
    mkdir -m 700 $snap || { _cca_err "could not make $snap"; return 1 }
    for name in ${(f)"$(_cca_profiles)"}; do
      d=$(_cca_data_dirs $name) proj=${d%%$'\t'*} sess=${d#*$'\t'} got=0
      for src in $proj $sess; do
        [[ -d $src ]] || continue
        mkdir -p $snap/$name && _cca_clone $src $snap/$name/${src:t} || { _cca_err "could not copy $src"; bad+=1; continue }
        dirs+=1 got=1
      done
      accts+=got
    done
    mkdir -p $snap/cca
    for src in bindings default-name chrome-profiles; do
      [[ -f $CCA_HOME/$src ]] && cp -p $CCA_HOME/$src $snap/cca/$src
    done
    snaps=(${(f)"$(_cca_snapshots)"})
    # A snapshot with a failed folder must not push out the good older ones.
    (( $#snaps > keep && bad == 0 )) && old=($snaps[$((keep + 1)),-1])
    for d in $old; do rm -rf "${root:?}/${d:?}"; done
    print -r -- "$(date '+%Y-%m-%d %H:%M:%S') ${snap:t} accounts=$accts folders=$dirs failed=$bad pruned=$#old" >> $root/backup.log
    [[ -n $quiet ]] || print -r -- "Backup ${snap:t}: $accts accounts, $dirs folders. Keeping the newest $keep."
    (( bad == 0 ))
  } always {
    rmdir $lock 2>/dev/null
  }
}

# Brings back an account's conversations: copies what is missing from a backup
# and, for a desktop copy, from the main Claude app. Never overwrites. Then moves
# the 'deleted' marks of sessions that are back to the Trash, so they show again.
# -n/--dry-run only reports. --account <uuid> overrides the account found by login.
# (`cca import` is the older name of this command.)
_cca_restore() {
  emulate -L zsh
  setopt local_options null_glob
  local name snapname pid d s proj sess src acct f id t slug tomb from dry
  local root=$CCA_HOME/backups
  local -a would pos
  integer n_sess=0 n_tr=0 n_tomb=0 n_old=0 t_none=0 bad=0
  while (( $# )); do
    case $1 in
      -n|--dry-run) dry=1 ;;
      --account)
        if [[ -z $2 ]]; then
          _cca_err "usage: cca restore <name> [snapshot] [--dry-run] [--account <uuid>]: --account needs a value"
          return 1
        fi
        acct=$2; shift ;;
      *)            pos+=$1 ;;
    esac
    shift
  done
  name=$pos[1] snapname=$pos[2]
  if ! _cca_exists "$name" || (( $#pos > 2 )); then
    _cca_err "usage: cca restore <name> [snapshot] [--dry-run] [--account <uuid>]. Accounts: ${(j:, :)${(f)"$(_cca_profiles)"}}"
    return 1
  fi
  if pid=$(_cca_app_pid $name); then
    _cca_err "the Claude app for '$name' is open (PID $pid). Quit it first (Cmd+Q)."
    return 1
  fi
  d=$(_cca_data_dirs $name) proj=${d%%$'\t'*} sess=${d#*$'\t'}
  if [[ -n $snapname ]]; then
    [[ $snapname =~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}(-[0-9]+)?$' && -d $root/$snapname/$name ]] || {
      _cca_err "snapshot '$snapname' has nothing for '$name'. See: cca backup list"
      return 1
    }
  else
    for s in ${(f)"$(_cca_snapshots)"}; do
      [[ -d $root/$s/$name ]] && { snapname=$s; break }
    done
  fi
  if [[ $name != "$(_cca_default_name)" ]]; then
    [[ -n $acct ]] || acct=$(_cca_account_uuid $name)
    [[ $acct =~ '^[0-9A-Za-z-]+$' && -d $CCA_MAIN_APP_DATA/claude-code-sessions/$acct ]] && src=$CCA_MAIN_APP_DATA/claude-code-sessions/$acct
  fi
  if [[ -z $snapname && -z $src ]]; then
    if [[ $name == "$(_cca_default_name)" ]]; then
      _cca_err "no backup has '$name'. See: cca backup list"
      return 1
    fi
    _cca_err "no backup has '$name', and can't tell which sessions in the main Claude app belong to it."
    _cca_err "Log it in once (cca login $name), or pass --account <uuid>. Accounts there:"
    for f in $CCA_MAIN_APP_DATA/claude-code-sessions/*(/N); do
      would=($f/**/local_*.json(.N))
      _cca_err "  ${f:t}  $#would sessions"
    done
    return 1
  fi
  would=()
  if [[ -n $snapname ]]; then
    _cca_fill $root/$snapname/$name/projects $proj tr
    _cca_fill $root/$snapname/$name/claude-code-sessions $sess sess
  fi
  if [[ -n $src ]]; then
    if [[ -z $dry ]]; then
      mkdir -p $CCA_HOME/desktop/$name && chmod 700 $CCA_HOME/desktop $CCA_HOME/desktop/$name || return 1
    fi
    _cca_fill $src $sess/$acct sess
    # The transcripts those sessions point to (and their subagent folders).
    from=$CCA_MAIN_DIR/projects
    for f in $src/**/local_*.json(.N); do
      id=$(_cca_json_field $f cliSessionId)
      [[ $id =~ '^[A-Za-z0-9_-]+$' ]] || continue
      if [[ -z $(print -rl -- $from/*/$id.jsonl(N)) ]]; then t_none+=1; continue; fi
      for t in $from/*/$id.jsonl(N); do
        slug=${t:h:t}
        _cca_put $t $proj/$slug/$id.jsonl && n_tr+=1
        [[ -d ${t:r} ]] && _cca_fill ${t:r} $proj/$slug/$id none
      done
    done
  fi
  # A session that was logged out of has a 'deleted' mark next to it, which hides it.
  # (A dry run also looks at the sessions that would be copied.)
  for f in $sess/**/local_*.json(.N) $would; do
    id=${${f:t}#local_} id=${id%.json}
    tomb=${f:h}/deleted_$id
    [[ -f $tomb ]] || continue
    if [[ -n $dry ]]; then n_tomb+=1; continue; fi
    _cca_trash $tomb && n_tomb+=1 || bad+=1
  done
  local from_what="${snapname:-the main Claude app}${snapname:+${src:+ and the main Claude app}}"
  if [[ -n $dry ]]; then
    print -r -- "Would restore '$name' from $from_what: $n_sess sessions, $n_tr transcripts, $n_tomb deleted marks to move to the Trash. Nothing was changed."
  else
    print -r -- "Restored '$name' from $from_what: $n_sess sessions, $n_tr transcripts, $n_tomb deleted marks moved to the Trash. Nothing was overwritten."
  fi
  (( n_old )) && print -r -- "Already there, left as is: $n_old files."
  (( t_none )) && print -r -- "$t_none sessions have no transcript on this Mac; they will list but not open."
  (( bad == 0 ))
}

# launchctl, in one place so tests can replace it.
_cca_launchctl() { launchctl "$@" }

# Turns the daily backup (13:00, a launchd job) on or off.
_cca_autobackup() {
  emulate -L zsh
  local plist=$CCA_LAUNCH_AGENTS/dev.cca.backup.plist home=${CCA_HOME:A} cmd newest
  case $1 in
    on)
      mkdir -p $CCA_LAUNCH_AGENTS $home/backups && chmod 700 $home $home/backups || return 1
      cmd="source ${(q)home}/cca.zsh && cca backup --quiet"
      cmd=${cmd//&/&amp;} cmd=${cmd//</&lt;} home=${home//&/&amp;} home=${home//</&lt;}
      print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.cca.backup</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string><string>-f</string><string>-c</string>
    <string>'$cmd'</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict><key>CCA_HOME</key><string>'$home'</string></dict>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>13</integer><key>Minute</key><integer>0</integer></dict>
  <key>StandardOutPath</key><string>'$home'/backups/autobackup.log</string>
  <key>StandardErrorPath</key><string>'$home'/backups/autobackup.log</string>
</dict>
</plist>' > $plist || return 1
      _cca_launchctl bootout gui/$UID $plist >/dev/null 2>&1
      _cca_launchctl bootstrap gui/$UID $plist || { _cca_err "launchctl could not load $plist"; return 1 }
      print -r -- "Autobackup on: every day at 13:00 (a missed run happens at the next wake)." ;;
    off)
      _cca_launchctl bootout gui/$UID $plist >/dev/null 2>&1
      rm -f $plist
      print -r -- "Autobackup off." ;;
    status)
      local -a snaps=(${(f)"$(_cca_snapshots)"})
      newest=$snaps[1]
      print -r -- "Autobackup: $([[ -f $plist ]] && print on || print off). Newest backup: ${newest:-none}" ;;
    *)
      _cca_err "usage: cca autobackup on|off|status"
      return 1 ;;
  esac
}

# Prints "name<TAB>pid" for each account whose Claude app copy is open.
_cca_instances() {
  emulate -L zsh
  local name pid
  for name in ${(f)"$(_cca_profiles)"}; do
    pid=$(_cca_app_pid $name) && print -r -- "$name"$'\t'"$pid"
  done
  return 0
}

# Asks one copy of the Claude app to quit, as Cmd+Q does, and waits up to $2
# seconds (default 60). Fails if it is still open, e.g. the quit was cancelled.
_cca_quit_pid() {
  emulate -L zsh
  local pid=$1 i
  osascript -l JavaScript - $pid >/dev/null 2>&1 <<'JS'
ObjC.import('AppKit');
function run(argv) {
  var app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0]));
  if (!app.isNil()) app.terminate;
}
JS
  for (( i = 0; i < ${2:-60}; i++ )); do
    kill -0 $pid 2>/dev/null || return 0
    sleep 1
  done
  ! kill -0 $pid 2>/dev/null
}

_cca_app_version() {
  plutil -extract CFBundleVersion raw -o - $CCA_CLAUDE_APP/Contents/Info.plist 2>/dev/null
}

# Every copy runs the one Claude.app, which updates itself in place. Copies
# open during an update keep the old version until they restart, and the
# updater reopens only the default account, even when another copy installed
# the update. `cca update` quits and reopens every open copy. `--auto` (the
# autoupdate job) records which copies are open; once the version changes it
# restarts the copies open before, reopens the ones that closed for the
# update, and closes the default copy the updater opened in their place.
_cca_update() {
  emulate -L zsh
  local state=$CCA_HOME/app-state ver old line name default=$(_cca_default_name)
  local -a now before restart reopen
  ver=$(_cca_app_version) || { _cca_err "could not read the version of $CCA_CLAUDE_APP"; return 1 }
  now=(${(f)"$(_cca_instances)"})
  if [[ $1 != --auto ]]; then
    restart=($now)
  elif [[ -r $state ]]; then
    before=(${(f)"$(<$state)"})
    old=$before[1]
    before=($before[2,-1])
  fi
  if [[ -n $old && $old != "$ver" ]]; then
    for line in $before; do
      if (( ${now[(Ie)$line]} )); then
        restart+=($line)
      elif [[ -z ${(M)now:#${line%%$'\t'*}$'\t'*} ]]; then
        reopen+=(${line%%$'\t'*})
      fi
    done
    line=${(M)now:#$default$'\t'*}
    if (( $#reopen )) && [[ -n $line && -z ${(M)before:#$default$'\t'*} ]]; then
      _cca_quit_pid ${line#*$'\t'} && print -r -- "Closed the '$default' copy the updater opened"
    fi
  fi
  for line in $restart; do
    name=${line%%$'\t'*}
    if _cca_quit_pid ${line#*$'\t'}; then
      reopen+=($name)
    else
      _cca_err "'$name' did not quit, so it still runs the old version"
    fi
  done
  for name in ${(u)reopen}; do
    _cca_exists $name && _cca_open $name && print -r -- "Opened '$name' on Claude $ver"
  done
  ( umask 077; { print -r -- $ver; _cca_instances } > $state )
}

# Turns the autoupdate job (launchd) on or off. It runs `cca update --auto`
# every minute and whenever the folder holding Claude.app changes.
_cca_autoupdate() {
  emulate -L zsh
  local plist=$CCA_LAUNCH_AGENTS/dev.cca.update.plist home=${CCA_HOME:A} app=${CCA_CLAUDE_APP:A} cmd watch
  case $1 in
    on)
      mkdir -p $CCA_LAUNCH_AGENTS $home && chmod 700 $home || return 1
      watch=${app:h}
      cmd="source ${(q)home}/cca.zsh && cca update --auto"
      cmd=${cmd//&/&amp;} cmd=${cmd//</&lt;} home=${home//&/&amp;} home=${home//</&lt;}
      app=${app//&/&amp;} app=${app//</&lt;} watch=${watch//&/&amp;} watch=${watch//</&lt;}
      print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.cca.update</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string><string>-f</string><string>-c</string>
    <string>'$cmd'</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>CCA_HOME</key><string>'$home'</string>
    <key>CCA_CLAUDE_APP</key><string>'$app'</string>
  </dict>
  <key>WatchPaths</key>
  <array><string>'$watch'</string></array>
  <key>StartInterval</key><integer>60</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>'$home'/autoupdate.log</string>
  <key>StandardErrorPath</key><string>'$home'/autoupdate.log</string>
</dict>
</plist>' > $plist || return 1
      _cca_launchctl bootout gui/$UID $plist >/dev/null 2>&1
      _cca_launchctl bootstrap gui/$UID $plist || { _cca_err "launchctl could not load $plist"; return 1 }
      print -r -- "Autoupdate on: after the Claude app updates, the open copies restart on the new version." ;;
    off)
      _cca_launchctl bootout gui/$UID $plist >/dev/null 2>&1
      rm -f $plist
      print -r -- "Autoupdate off." ;;
    status)
      print -r -- "Autoupdate: $([[ -f $plist ]] && print on || print off). Claude app: $(_cca_app_version || print unknown)" ;;
    *)
      _cca_err "usage: cca autoupdate on|off|status"
      return 1 ;;
  esac
}

# Prints one field of the oauthAccount in a .claude.json: _cca_oauth <file> <field>.
# Prints nothing when the account is not logged in. Without jq it reads the flat
# oauthAccount object with a pattern, as _cca_account_uuid does. If the file has
# an oauthAccount that cannot be read that way, it returns 2, so callers say the
# login is unknown instead of "not logged in".
_cca_oauth() {
  emulate -L zsh
  local json body v
  [[ -r $1 ]] || return 0
  if (( $+commands[jq] )); then
    jq -r --arg f $2 '.oauthAccount[$f] // empty' $1 2>/dev/null
    return 0
  fi
  json=$(<$1)
  [[ $json == *'"oauthAccount"'* ]] || return 0
  [[ $json =~ '"oauthAccount"[[:space:]]*:[[:space:]]*null' ]] && return 0
  [[ $json =~ '"oauthAccount"[[:space:]]*:[[:space:]]*\{([^{}]*)\}' ]] || return 2
  body=$match[1]
  [[ $body =~ '"'$2'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"' ]] || return 0
  v=$match[1]
  v=${v//\\\"/\"} v=${v//\\\//\/} v=${v//\\\\/\\}
  print -r -- $v
}

# Prints $1 as a JSON string (quoted and escaped); an empty value prints null.
_cca_jstr() {
  emulate -L zsh
  local s=$1 c hex
  integer i
  [[ -n $s ]] || { print -r -- null; return 0 }
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  for (( i = 1; i < 32; i++ )); do
    (( i == 9 || i == 10 || i == 13 )) && continue
    c=${(#)i}
    [[ $s == *"$c"* ]] || continue
    printf -v hex '\\u%04x' $i
    s=${s//"$c"/$hex}
  done
  print -r -- "\"$s\""
}

# Prints a JSON array of strings: _cca_jarr <strings...>.
_cca_jarr() {
  emulate -L zsh
  local -a parts
  local s
  for s in "$@"; do parts+=$(_cca_jstr $s); done
  print -r -- "[${(j:,:)parts}]"
}

# Prints everything `cca list --json` reports, as one JSON object.
_cca_list_json() {
  emulate -L zsh
  local name dir json email org app res color p n sep accts chrome line csep logged
  integer unk
  local default=$(_cca_default_name 2>/dev/null)
  local -a folders
  for name in ${(f)"$(_cca_profiles 2>/dev/null)"}; do
    dir=$(_cca_dir $name 2>/dev/null)
    json=${dir:+$dir/.claude.json}
    json=${json:-$CCA_MAIN_JSON}
    email=$(_cca_oauth $json emailAddress 2>/dev/null); unk=$?
    org=$(_cca_oauth $json organizationName 2>/dev/null)
    if [[ -n $email ]]; then logged=true; elif (( unk == 2 )); then logged=null; else logged=false; fi
    app=$(_cca_launcher $name) res=$app/Contents/Resources color=
    [[ -e $res/cca-account ]] || app=
    [[ -r $res/cca-color ]] && color=$(<$res/cca-color)
    [[ ${_CCA_COLORS[(Ie)$color]} -eq 0 ]] && color=
    folders=()
    if [[ -r $CCA_HOME/bindings ]]; then
      while IFS=$'\t' read -r p n || [[ -n $p ]]; do
        [[ -n $p && $n == "$name" ]] && folders+=$p
      done < $CCA_HOME/bindings
    fi
    accts+="$sep{\"name\":$(_cca_jstr $name),\"isDefault\":$([[ $name == "$default" ]] && print true || print false)"
    accts+=",\"email\":$(_cca_jstr $email),\"org\":$(_cca_jstr $org),\"loggedIn\":$logged"
    accts+=",\"color\":$(_cca_jstr $color),\"app\":$(_cca_jstr $app),\"chrome\":$(_cca_jstr "$(_cca_chrome_linked $name 2>/dev/null)")"
    accts+=",\"running\":$(_cca_app_pid $name >/dev/null 2>&1 && print true || print false),\"folders\":$(_cca_jarr $folders)}"
    sep=,
  done
  # Chrome profiles as [{"dir":..,"name":..}]; empty when Chrome or jq is missing.
  for line in ${(f)"$(_cca_chrome_profiles 2>/dev/null)"}; do
    chrome+="$csep{\"dir\":$(_cca_jstr ${line%%$'\t'*}),\"name\":$(_cca_jstr ${line#*$'\t'})}"
    csep=,
  done
  print -r -- "{\"version\":1,\"chromeProfiles\":[$chrome],\"default\":$(_cca_jstr $default),\"colors\":$(_cca_jarr $_CCA_COLORS),\"autobackup\":$([[ -f $CCA_LAUNCH_AGENTS/dev.cca.backup.plist ]] && print true || print false),\"autoupdate\":$([[ -f $CCA_LAUNCH_AGENTS/dev.cca.update.plist ]] && print true || print false),\"snapshots\":$(_cca_jarr ${(f)"$(_cca_snapshots 2>/dev/null)"}),\"accounts\":[$accts]}"
}

_cca_list() {
  emulate -L zsh
  [[ $1 == --json ]] && { _cca_list_json; return }
  local r=$(_cca_resolve) name dir json email org mark
  integer unk
  local here=${r%%$'\t'*}
  for name in ${(f)"$(_cca_profiles)"}; do
    dir=$(_cca_dir $name)
    json=${dir:+$dir/.claude.json}
    json=${json:-$CCA_MAIN_JSON}
    email=$(_cca_oauth $json emailAddress); unk=$?
    org=$(_cca_oauth $json organizationName)
    [[ -z $email ]] && { (( unk == 2 )) && email='login unknown (install jq)' || email='not logged in' }
    mark=' '
    [[ $name == "$here" ]] && mark='*'
    printf '%s %-14s %s\n' $mark $name "$email${org:+  ($org)}"
  done
}

# --- Claude link router -------------------------------------------------------
# macOS gives every claude:// link (a connector sign-in coming back from the
# browser, an "open in the app" link) to one running copy of Claude.app, the one
# it picks. With a copy open per account, a sign-in started in one copy can land
# in another and fail. `cca router on` makes "Claude Link Router" the opener of
# claude:// links: it passes each link to the copy you used last (the one in
# front of the other copies) and asks when it cannot tell. `cca router off`
# gives the links back to Claude.app and moves the router to the Trash.
# Each Claude copy claims claude:// links again when it starts, so `on` also
# loads a launchd job (dev.cca.router) that gives them back to the router.
# A sign-in code travels in the link, so the log keeps only its start.

: ${CCA_ROUTER_APP:="$HOME/Applications/Claude Link Router.app"}
typeset -g CCA_ROUTER_ID=local.cca.claude-link-router
typeset -g CCA_CLAUDE_ID=com.anthropic.claudefordesktop

# Prints the pids of the visible apps, front to back.
_cca_front_pids() {
  emulate -L zsh
  local asn
  for asn in ${(f)"$(lsappinfo visibleProcessList 2>/dev/null | grep -oE 'ASN:0x[0-9a-fA-F]+-0x[0-9a-fA-F]+')"}; do
    lsappinfo info -only pid $asn 2>/dev/null | grep -oE 'pid = [0-9]+' | grep -oE '[0-9]+'
  done
  return 0
}

# Picks the copy a link goes to and prints "pid<TAB>account<TAB>why".
# Returns 1 when no copy is open, 2 when several are open and none is visible.
_cca_route_pick() {
  emulate -L zsh
  local line pid
  local -a copies=(${(f)"$(_cca_instances)"})
  local -A account
  (( $#copies )) || return 1
  for line in $copies; do account[${line#*$'\t'}]=${line%%$'\t'*}; done
  if (( $#copies == 1 )); then
    pid=${copies[1]#*$'\t'}
    print -r -- "$pid"$'\t'"$account[$pid]"$'\t'"the only copy open"
    return 0
  fi
  for pid in ${(f)"$(_cca_front_pids)"}; do
    if [[ -n ${account[$pid]} ]]; then
      print -r -- "$pid"$'\t'"$account[$pid]"$'\t'"the copy used last"
      return 0
    fi
  done
  return 2
}

# Asks which account's copy should open the link. Prints the account, or nothing.
_cca_route_ask() {
  emulate -L zsh
  local -a names=(${${(f)"$(_cca_instances)"}%%$'\t'*})
  (( $#names )) || return 1
  osascript - $names 2>/dev/null <<'AS'
on run argv
	activate
	set picked to choose from list argv with title "Claude Link Router" with prompt "Which Claude account should open this link?" OK button name "Open" cancel button name "Cancel"
	if picked is false then return ""
	return item 1 of picked
end run
AS
}

# Hands a URL to one process the way macOS does (a "get URL" Apple Event), then
# brings that process to the front.
_cca_send_url() {
  osascript -l JavaScript - "$1" "$2" >/dev/null 2>&1 <<'JS'
ObjC.import('AppKit');
function run(argv) {
  var pid = Number(argv[0]), GURL = 0x4755524C, DIRECT = 0x2D2D2D2D;
  var target = $.NSAppleEventDescriptor.descriptorWithProcessIdentifier(pid);
  var ev = $.NSAppleEventDescriptor.appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID(GURL, GURL, target, -1, 0);
  ev.setParamDescriptorForKeyword($.NSAppleEventDescriptor.descriptorWithString(argv[1]), DIRECT);
  var err = Ref();
  // Wait up to 8 s for the copy to confirm it took the link; it may interact.
  var reply = ev.sendEventWithOptionsTimeoutError(0x23, 8, err);
  if (reply.isNil() || (err[0] && !err[0].isNil())) throw new Error('not delivered');
  var app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(pid);
  if (!app.isNil()) app.activateWithOptions(2);
}
JS
}

# Adds a line to the router log: time, account, what happened, and only the
# start of the link (claude://host/first-part), never its code.
_cca_route_log() {
  emulate -L zsh
  local f=$CCA_HOME/router.log u=${3%%[?#]*} rest host part
  if [[ $u == claude://* ]]; then
    rest=${u#claude://}
    host=${rest%%/*} part=
    [[ $rest == */* ]] && part=${${rest#*/}%%/*}
    # Plain characters only, so a crafted link cannot write a line of its own.
    host=${host//[^A-Za-z0-9._-]/} part=${part//[^A-Za-z0-9._-]/}
    u="claude://$host${part:+/$part}"
  else
    u="claude:(no host)"
  fi
  (
    umask 077
    print -r -- "$(date '+%Y-%m-%d %H:%M:%S')"$'\t'"$1"$'\t'"$2"$'\t'"$u" >> $f
    if (( $(wc -l < $f) > 400 )); then
      tail -n 200 $f > $f.cca-tmp && mv -f $f.cca-tmp $f
    fi
  ) 2>/dev/null
  return 0
}

# Passes a claude:// link to the right Claude copy. The router app runs this.
_cca_route() {
  emulate -L zsh
  local url=$1 pick pid name why rc
  if [[ $url != claude:* ]]; then
    _cca_err "usage: cca route <claude:// link>"
    return 1
  fi
  pick=$(_cca_route_pick); rc=$?
  if (( rc == 1 )); then
    _cca_route_log - "no copy open: opened Claude" $url
    open -a $CCA_CLAUDE_APP $url
    return
  elif (( rc == 2 )); then
    name=$(_cca_route_ask)
    if [[ -z $name ]] || ! pid=$(_cca_app_pid $name); then
      _cca_route_log - "no copy chosen: link dropped" $url
      return 1
    fi
    why="the copy you chose"
  else
    pid=${pick%%$'\t'*}; name=${${pick#*$'\t'}%%$'\t'*}; why=${pick##*$'\t'}
  fi
  if _cca_send_url $pid $url; then
    _cca_route_log $name "sent to $why" $url
  else
    _cca_route_log $name "could not reach $why: opened Claude instead" $url
    open -a $CCA_CLAUDE_APP $url
  fi
}

# Prints the path of the app that opens claude:// links now.
_cca_link_opener() {
  osascript -l JavaScript -e 'ObjC.import("AppKit"); var u = $.NSWorkspace.sharedWorkspace.URLForApplicationToOpenURL($.NSURL.URLWithString("claude://x")); u.isNil() ? "" : ObjC.unwrap(u.path)' 2>/dev/null
}

# Makes the app with bundle id $1 the opener of claude:// links.
_cca_set_link_opener() {
  osascript -l JavaScript - "$1" >/dev/null 2>&1 <<'JS'
ObjC.import('CoreServices');
function run(argv) {
  var st = $.LSSetDefaultHandlerForURLScheme($('claude'), $(argv[0]));
  if (st !== 0) throw new Error('LaunchServices ' + st);
}
JS
}

# Makes the router app. It does not make it the opener: `cca router on` does.
_cca_router_build() {
  emulate -L zsh
  local dest=$CCA_ROUTER_APP out icon tmp
  local res=$dest/Contents/Resources plist=$dest/Contents/Info.plist
  if [[ -e $dest && ! -e $res/cca-router ]]; then
    _cca_err "$dest exists and was not made by cca, so it was left alone"
    return 1
  fi
  if [[ -z $CCA_SCRIPT || $CCA_SCRIPT == *[\"\\]* ]]; then
    _cca_err "cannot build the router from this cca file path: $CCA_SCRIPT"
    return 1
  fi
  if [[ $CCA_CLAUDE_APP == *[\"\\]* ]]; then
    _cca_err "cannot build the router with this Claude path: $CCA_CLAUDE_APP"
    return 1
  fi
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/cca-router.XXXXXX") || return 1
  # If cca.zsh cannot be loaded (moved, broken), the link goes to Claude as
  # before. The shell part always succeeds, so no error dialog shows.
  print -r -- "on open location theURL
	do shell script \"/bin/zsh -f -c 'if source \\\"\$1\\\" 2>/dev/null; then _cca_route \\\"\$3\\\"; else open -a \\\"\$2\\\" \\\"\$3\\\"; fi; true' cca-route \" & quoted form of \"$CCA_SCRIPT\" & \" \" & quoted form of \"$CCA_CLAUDE_APP\" & \" \" & quoted form of theURL
end open location

on run
	activate
	display dialog \"Claude Link Router passes claude:// links to the Claude copy you used last. Turn it off with: cca router off\" buttons {\"OK\"} default button 1 with title \"Claude Link Router\"
end run" > $tmp/router.applescript
  [[ -e $dest ]] && rm -rf $dest
  mkdir -p ${dest:h}
  out=$(osacompile -o $dest $tmp/router.applescript 2>&1)
  local ok=$?
  rm -rf $tmp
  (( ok == 0 )) || { _cca_err "osacompile failed: $out"; return 1 }
  plutil -replace CFBundleIdentifier -string $CCA_ROUTER_ID $plist &&
    plutil -replace CFBundleURLTypes -json '[{"CFBundleURLName":"Claude links","CFBundleURLSchemes":["claude"]}]' $plist &&
    plutil -replace LSUIElement -bool YES $plist &&
    plutil -replace NSAppleEventsUsageDescription -string 'Claude Link Router passes claude:// links to the copy of Claude you used last.' $plist \
    || { _cca_err "could not set up $plist"; return 1 }
  icon=$(defaults read $CCA_CLAUDE_APP/Contents/Info CFBundleIconFile 2>/dev/null)
  if [[ -n $icon ]] && cp $CCA_CLAUDE_APP/Contents/Resources/${icon%.icns}.icns $res/applet.icns 2>/dev/null; then
    rm -f $res/Assets.car
    plutil -remove CFBundleIconName $plist 2>/dev/null
  fi
  # The marker holds the cca.zsh path built in, so a moved cca.zsh is noticed.
  print -r -- $CCA_SCRIPT > $res/cca-router
  codesign --force --sign - $dest 2>/dev/null || { _cca_err "could not sign $dest"; return 1 }
  print -r -- "Made: $dest"
}

# True when the router app exists, was made by cca, and calls this cca.zsh.
_cca_router_current() {
  [[ -r $CCA_ROUTER_APP/Contents/Resources/cca-router &&
     $(<$CCA_ROUTER_APP/Contents/Resources/cca-router) == "$CCA_SCRIPT" ]]
}

# Gives claude:// links back to the router if a Claude copy took them (each copy
# claims them when it starts). The dev.cca.router launchd job runs this.
_cca_router_guard() {
  emulate -L zsh
  [[ -e $CCA_ROUTER_APP/Contents/Resources/cca-router ]] || return 0
  local cur=$(_cca_link_opener)
  [[ -n $cur && ${cur:A} != ${CCA_ROUTER_APP:A} ]] || return 0
  _cca_set_link_opener $CCA_ROUTER_ID && _cca_route_log - "took the links back from ${cur:t}" claude://
}

# Loads (on) or removes (off) the launchd job that runs _cca_router_guard when
# macOS's link settings change, and every 2 minutes.
_cca_router_job() {
  emulate -L zsh
  local plist=$CCA_LAUNCH_AGENTS/dev.cca.router.plist home=${CCA_HOME:A} cmd watch
  local app=${CCA_ROUTER_APP:A} claude=${CCA_CLAUDE_APP:A}
  if [[ $1 == off ]]; then
    _cca_launchctl bootout gui/$UID $plist >/dev/null 2>&1
    rm -f $plist
    return 0
  fi
  mkdir -p $CCA_LAUNCH_AGENTS $home && chmod 700 $home || return 1
  watch=$HOME/Library/Preferences/com.apple.LaunchServices
  cmd="source ${(q)home}/cca.zsh && _cca_router_guard"
  cmd=${cmd//&/&amp;} cmd=${cmd//</&lt;} home=${home//&/&amp;} home=${home//</&lt;}
  app=${app//&/&amp;} app=${app//</&lt;} claude=${claude//&/&amp;} claude=${claude//</&lt;}
  watch=${watch//&/&amp;} watch=${watch//</&lt;}
  print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.cca.router</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string><string>-f</string><string>-c</string>
    <string>'$cmd'</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>CCA_HOME</key><string>'$home'</string>
    <key>CCA_ROUTER_APP</key><string>'$app'</string>
    <key>CCA_CLAUDE_APP</key><string>'$claude'</string>
  </dict>
  <key>WatchPaths</key>
  <array><string>'$watch'</string></array>
  <key>StartInterval</key><integer>120</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>/dev/null</string>
</dict>
</plist>' > $plist || return 1
  _cca_launchctl bootout gui/$UID $plist >/dev/null 2>&1
  _cca_launchctl bootstrap gui/$UID $plist || { _cca_err "launchctl could not load $plist"; return 1 }
}

_cca_router() {
  emulate -L zsh
  local cur
  case ${1:-status} in
    on)
      [[ -d $CCA_CLAUDE_APP ]] || { _cca_err "Claude is not at $CCA_CLAUDE_APP"; return 1 }
      if ! _cca_router_current; then
        _cca_router_build || return 1
      fi
      _cca_lsregister -f $CCA_ROUTER_APP 2>/dev/null
      _cca_set_link_opener $CCA_ROUTER_ID
      cur=$(_cca_link_opener)
      if [[ -z $cur || ${cur:A} != ${CCA_ROUTER_APP:A} ]]; then
        _cca_err "macOS still opens claude:// links with: ${cur:-nothing}. Undo the rest: cca router off"
        return 1
      fi
      _cca_router_job on || { _cca_err "the router is on, but the job that keeps it on did not load"; return 1 }
      print -r -- "On: claude:// links now go to the Claude copy you used last."
      print -r -- "A background job (dev.cca.router) takes them back each time a Claude copy claims them."
      print -r -- "Undo: cca router off" ;;
    off)
      _cca_router_job off
      _cca_set_link_opener $CCA_CLAUDE_ID
      cur=$(_cca_link_opener)
      if [[ -n $cur && ${cur:A} == ${CCA_ROUTER_APP:A} ]]; then
        _cca_err "macOS did not give claude:// links back to Claude, so the router was kept. Try again: cca router off"
        return 1
      fi
      if [[ -e $CCA_ROUTER_APP/Contents/Resources/cca-router ]]; then
        _cca_lsregister -u $CCA_ROUTER_APP 2>/dev/null
        _cca_trash $CCA_ROUTER_APP && print -r -- "Moved $CCA_ROUTER_APP to the Trash."
      fi
      cur=$(_cca_link_opener)
      print -r -- "Off: claude:// links open with: ${cur:-nothing}" ;;
    build)
      _cca_router_build ;;
    status)
      cur=$(_cca_link_opener)
      if [[ -n $cur && ${cur:A} == ${CCA_ROUTER_APP:A} ]]; then
        print -r -- "Router: on. claude:// links go to the Claude copy you used last."
      else
        print -r -- "Router: off. claude:// links open with: ${cur:-nothing}"
      fi
      [[ -f $CCA_LAUNCH_AGENTS/dev.cca.router.plist ]] && print -r -- "Keep-on job: loaded (dev.cca.router)"
      if [[ -e $CCA_ROUTER_APP/Contents/Resources/cca-router ]] && ! _cca_router_current; then
        print -r -- "Note: the router app calls another cca.zsh. Rebuild it: cca router on"
      fi
      if [[ -s $CCA_HOME/router.log ]]; then
        print
        print -r -- "Last links:"
        tail -n 5 $CCA_HOME/router.log | sed 's/^/  /'
      fi ;;
    *)
      _cca_err "usage: cca router on|off|status"
      return 1 ;;
  esac
}

# --- Codex CLI profiles (beta) --------------------------------------------------
# `cca codex …` keeps several OpenAI Codex CLI accounts apart the way Codex
# supports it: one CODEX_HOME folder per profile, in
# ~/.claude-accounts/codex/homes/<name>. Codex signs in, stores the login and
# signs out on its own (codex login, login status, logout). CCA never opens
# auth.json, the Keychain or ~/.codex.
# Which profile the `codex` wrapper uses, first match wins:
#   1. CODEX_HOME already exported (left as it is)
#   2. `cca codex use <name>` in this terminal
#   3. a folder bound with `cca codex bind <name>` (that folder or a parent)
#   4. the Codex default (`cca codex default <name>`)
#   5. none: Codex runs with its own ~/.codex
# The wrapper exists only after `cca codex wrapper on`, so a `codex` of your own
# stays untouched.

# Variables that would bypass or move a profile's own login and state. They are
# removed for every codex that cca starts.
typeset -ga _CCA_CODEX_SCRUB=(CODEX_SQLITE_HOME CODEX_API_KEY CODEX_ACCESS_TOKEN
  OPENAI_FEDERATION_RULE_ID OPENAI_IDENTITY_TOKEN_FILE OPENAI_WORKLOAD_IDENTITY_CONTEXT)

_cca_codex_valid() { _cca_valid "$1" && (( ${#1} <= 32 )) }

# Prints profile $1's CODEX_HOME with symlinks resolved: Codex keys a Keychain
# login to the real path.
_cca_codex_home() { print -r -- ${CCA_HOME:A}/codex/homes/$1 }

_cca_codex_exists() { _cca_codex_valid "$1" && [[ -d $(_cca_codex_home $1) ]] }

_cca_codex_names() {
  emulate -L zsh
  local d
  for d in $CCA_HOME/codex/homes/*(N/); do print -r -- ${d:t}; done
}

# Prints the Codex default profile; returns 1 when there is none.
_cca_codex_default() {
  local n
  [[ -r $CCA_HOME/codex/default-name ]] && n=$(<$CCA_HOME/codex/default-name)
  [[ -n $n ]] && print -r -- $n
}

# Prints the codex program: $CCA_CODEX_BIN, else `codex` on PATH (never a shell
# function, so the wrapper cannot call itself). Returns 1 when there is none.
_cca_codex_bin() {
  emulate -L zsh
  local b
  if [[ -n $CCA_CODEX_BIN ]]; then
    [[ -x $CCA_CODEX_BIN && ! -d $CCA_CODEX_BIN ]] || return 1
    print -r -- $CCA_CODEX_BIN
    return 0
  fi
  b=$(whence -p codex) || return 1
  print -r -- $b
}

_cca_codex_nobin() {
  _cca_err "codex not found. Install the Codex CLI, or set CCA_CODEX_BIN to its path."
  return 127
}

_cca_codex_hint() {
  local -a names=(${(f)"$(_cca_codex_names)"})
  if (( $#names )); then _cca_err "Codex profiles: ${(j:, :)names}"; else _cca_err "no Codex profiles yet. Create one: cca codex add <name>"; fi
}

# Runs codex with profile $1 ('' = none: CODEX_HOME unset) and without the
# variables in _CCA_CODEX_SCRUB. Nothing is exported into this shell.
_cca_codex_exec() {
  emulate -L zsh
  local name=$1 bin v
  local -a drop
  shift
  bin=$(_cca_codex_bin) || { _cca_codex_nobin; return 127 }
  for v in $_CCA_CODEX_SCRUB; do drop+=(-u $v); done
  if [[ -n $name ]]; then
    env $drop CODEX_HOME=$(_cca_codex_home $name) $bin "$@"
  else
    env $drop -u CODEX_HOME $bin "$@"
  fi
}

# Prints "name<TAB>reason" for the profile `codex` uses here. The name is empty
# for none (Codex's own ~/.codex) and "-env-" when CODEX_HOME is already
# exported ("-env-" is not a valid profile name, so it cannot clash).
_cca_codex_resolve() {
  emulate -L zsh
  local hit n
  if [[ -n $CODEX_HOME && ${(t)CODEX_HOME} == *export* ]]; then
    print -r -- "-env-"$'\t'"CODEX_HOME from the environment"
  elif [[ -n $CCA_CODEX_ACCOUNT ]]; then
    print -r -- "$CCA_CODEX_ACCOUNT"$'\t'"set in this terminal"
  elif hit=$(_cca_bound $PWD $CCA_HOME/codex/bindings); then
    print -r -- "${hit%%$'\t'*}"$'\t'"folder ${hit#*$'\t'}"
  elif n=$(_cca_codex_default); then
    print -r -- "$n"$'\t'"default"
  else
    print -r -- $'\t'"Codex's own ~/.codex"
  fi
}

# Prints the credential store CCA wrote into profile $1's config.toml.
_cca_codex_store() {
  emulate -L zsh
  local f=$(_cca_codex_home $1)/config.toml line
  if [[ -r $f ]]; then
    for line in "${(@f)$(<$f)}"; do
      [[ $line =~ '^[[:space:]]*cli_auth_credentials_store[[:space:]]*=[[:space:]]*"(file|keyring|auto|ephemeral)"' ]] \
        && { print -r -- $match[1]; return 0 }
    done
  fi
  print -r -- unknown
}

# Prints true, false or null (codex not found) for profile $1, from the exit
# code of `codex login status` (0 = signed in; WP0). A missing home folder also
# makes Codex exit 1, so it is checked first and counts as signed out.
_cca_codex_logged() {
  emulate -L zsh
  [[ -d $(_cca_codex_home $1) ]] || { print -r -- false; return 0 }
  _cca_codex_bin >/dev/null || { print -r -- null; return 0 }
  if _cca_codex_exec $1 login status </dev/null >/dev/null 2>&1; then print -r -- true; else print -r -- false; fi
}

# Prints the folders bound to profile $1, one per line.
_cca_codex_folders() {
  emulate -L zsh
  local f=$CCA_HOME/codex/bindings p n
  [[ -r $f ]] || return 0
  while IFS=$'\t' read -r p n || [[ -n $p ]]; do
    [[ -n $p && $n == "$1" ]] && print -r -- $p
  done < $f
}

# Prints profile $1's signed-in account as "a***@example.com (plan)", asked
# from Codex's own app-server (account/read without a token refresh). Prints
# nothing when it cannot tell within 10 seconds. The full address is never
# printed. Call it in a subshell, $(...): the coprocess closes with it.
_cca_codex_identity() {
  emulate -L zsh
  local bin v line email plan
  local -a drop
  integer pid end=$(( SECONDS + 10 ))
  bin=$(_cca_codex_bin) || return 1
  for v in $_CCA_CODEX_SCRUB; do drop+=(-u $v); done
  coproc env $drop CODEX_HOME=$(_cca_codex_home $1) $bin app-server 2>/dev/null
  pid=$!
  # stderr is dropped for the whole exchange: when the app-server stops early,
  # zsh would print "no coprocess" for every later write and read.
  {
    print -rp -- '{"method":"initialize","id":0,"params":{"clientInfo":{"name":"cca","title":"CCA","version":"'$CCA_VERSION'"}}}'
    while (( SECONDS < end )) && read -t $(( end - SECONDS )) -rp line; do
      [[ $line =~ '"id"[[:space:]]*:[[:space:]]*0[^0-9]' ]] && break
    done
    print -rp -- '{"method":"initialized","params":{}}'
    print -rp -- '{"method":"account/read","id":1,"params":{"refreshToken":false}}'
    while (( SECONDS < end )) && read -t $(( end - SECONDS )) -rp line; do
      [[ $line =~ '"id"[[:space:]]*:[[:space:]]*1[^0-9]' ]] || continue
      [[ $line =~ '"email"[[:space:]]*:[[:space:]]*"([^"]*)"' ]] && email=$match[1]
      [[ $line =~ '"planType"[[:space:]]*:[[:space:]]*"([^"]*)"' ]] && plan=$match[1]
      [[ -z $email && $line =~ '"type"[[:space:]]*:[[:space:]]*"apiKey"' ]] && email=apikey
      break
    done
  } 2>/dev/null
  kill $pid 2>/dev/null
  if [[ $email == apikey ]]; then
    print -r -- "an API key"
  elif [[ $email == ?*@?* ]]; then
    print -r -- "${email[1]}***@${email#*@}${plan:+ ($plan)}"
  fi
  return 0
}

# Takes the sign-in lock: one `cca codex login` at a time, because every
# browser sign-in uses the same callback port. A lock whose shell is gone, or
# that this shell left behind, is taken over.
_cca_codex_lock() {
  emulate -L zsh
  local lock=$CCA_HOME/codex/.login.lock pid
  ( setopt noclobber; print -r -- $$ > $lock ) 2>/dev/null && return 0
  [[ -r $lock ]] && pid=$(<$lock)
  if [[ $pid == <-> && $pid != $$ ]] && kill -0 $pid 2>/dev/null; then
    _cca_err "another 'cca codex login' is running (shell PID $pid). Finish it first."
    return 1
  fi
  print -r -- $$ > $lock
}

_cca_codex_add() {
  emulate -L zsh
  local name=$1 store=keyring home sock
  if ! _cca_codex_valid "$name" || (( $# > 3 )); then
    _cca_err "usage: cca codex add <name> [--store keyring|file|auto]  (name: a-z, 0-9, - and _, at most 32)"
    return 1
  fi
  shift
  case "$1:$2" in
    :) ;;
    --store:keyring|--store:file|--store:auto) store=$2 ;;
    *) _cca_err "usage: cca codex add <name> [--store keyring|file|auto]"; return 1 ;;
  esac
  if _cca_codex_exists $name; then
    _cca_err "Codex profile '$name' already exists. To sign in again: cca codex login $name"
    return 1
  fi
  home=$(_cca_codex_home $name)
  sock=$home/ipc/ipc.sock
  # Count bytes, not characters: the macOS socket path limit is 104 bytes.
  setopt nomultibyte
  if (( ${#sock} > 100 )); then
    # Names are ASCII, so a name of $max characters is the longest that fits. Below
    # one character the name is not the problem: CCA_HOME is too long.
    local -i max=$(( 100 - ${#sock} + ${#name} ))
    if (( max >= 1 )); then
      _cca_err "the folder for '$name' is too deep for Codex ($home): its socket path would pass the macOS limit. Use a name of at most $max characters."
    else
      _cca_err "the folder for '$name' is too deep for Codex ($home): its socket path would pass the macOS limit even with a one-letter name, because CCA_HOME is long. Set CCA_HOME to a shorter folder."
    fi
    return 1
  fi
  setopt multibyte
  mkdir -p $home && chmod 700 $CCA_HOME $CCA_HOME/codex $CCA_HOME/codex/homes $home || return 1
  ( umask 077; print -r -- "cli_auth_credentials_store = \"$store\"" > $home/config.toml ) || return 1
  print -r -- "Created Codex profile '$name' (login stored in: $store)."
  print -r -- "Sign in: cca codex login $name"
}

_cca_codex_login() {
  emulate -L zsh
  local name=$1 id
  integer rc
  local -a extra
  if ! _cca_codex_exists "$name"; then
    _cca_err "usage: cca codex login <name> [--device-auth]"
    _cca_codex_hint
    return 1
  fi
  shift
  case $1 in
    '') (( $# <= 1 )) || { _cca_err "usage: cca codex login <name> [--device-auth]"; return 1 } ;;
    --device-auth) (( $# == 1 )) && extra=(--device-auth) || { _cca_err "usage: cca codex login <name> [--device-auth]"; return 1 } ;;
    *) _cca_err "usage: cca codex login <name> [--device-auth]"; return 1 ;;
  esac
  if [[ -n $CODEX_SANDBOX ]]; then
    _cca_err "this terminal runs inside a Codex sandbox. Sign in from a normal terminal."
    return 1
  fi
  _cca_codex_bin >/dev/null || { _cca_codex_nobin; return 127 }
  _cca_codex_lock || return 1
  {
    print -r -- "Signing in Codex profile '$name'. The browser tab Codex opens uses the account that browser is signed in to."
    print -r -- "For a second account, sign that browser out of OpenAI first, then sign in with the other account."
    _cca_codex_exec $name login $extra
    rc=$?
  } always {
    rm -f $CCA_HOME/codex/.login.lock
  }
  (( rc == 0 )) || return $rc
  id=$(_cca_codex_identity $name)
  print -r -- "Codex profile '$name' is signed in as: ${id:-an account Codex did not name}"
  print -r -- "If that is the wrong account: cca codex logout $name, then sign in again."
}

_cca_codex_list() {
  emulate -L zsh
  local name def here mark state found=true wrap=false profs sep
  local -a names folders
  def=$(_cca_codex_default)
  names=(${(f)"$(_cca_codex_names)"})
  [[ -e $CCA_HOME/codex/wrapper ]] && wrap=true
  _cca_codex_bin >/dev/null || found=false
  if [[ $1 == --json && $# == 1 ]]; then
    for name in $names; do
      folders=(${(f)"$(_cca_codex_folders $name)"})
      profs+="$sep{\"name\":$(_cca_jstr $name),\"home\":$(_cca_jstr "$(_cca_codex_home $name)"),\"store\":$(_cca_jstr "$(_cca_codex_store $name)")"
      profs+=",\"loggedIn\":$(_cca_codex_logged $name),\"isDefault\":$([[ $name == "$def" ]] && print true || print false),\"folders\":$(_cca_jarr $folders)}"
      sep=,
    done
    print -r -- "{\"version\":1,\"root\":$(_cca_jstr "${CCA_HOME:A}/codex"),\"codexFound\":$found,\"default\":$(_cca_jstr $def),\"wrapper\":$wrap,\"profiles\":[$profs]}"
    return 0
  fi
  (( $# )) && { _cca_err "usage: cca codex list [--json]"; return 1 }
  if (( ! $#names )); then
    print -r -- "No Codex profiles yet. Create one: cca codex add <name>"
    return 0
  fi
  here=$(_cca_codex_resolve)
  here=${here%%$'\t'*}
  for name in $names; do
    case $(_cca_codex_logged $name) in
      true)  state='signed in' ;;
      false) state='signed out' ;;
      *)     state='login unknown (codex not found)' ;;
    esac
    mark=' '
    [[ $name == "$here" ]] && mark='*'
    folders=(${(f)"$(_cca_codex_folders $name)"})
    printf '%s %-14s %-8s %s%s\n' $mark $name "$(_cca_codex_store $name)" $state "${${(j:, :)folders}:+  ${(j:, :)folders}}"
  done
  print -r -- "Default: ${def:-none (Codex's own ~/.codex)}. Wrapper: ${${wrap/true/on}/false/off}."
}

_cca_codex_status() {
  emulate -L zsh
  local arg name why r home store logged=null id found=true missing=false v
  integer json=0
  local -a roots envs
  for arg in "$@"; do
    if [[ $arg == --json ]]; then json=1
    elif [[ -z $name ]]; then name=$arg
    else _cca_err "usage: cca codex status [<name>] [--json]"; return 1
    fi
  done
  if [[ -n $name ]]; then
    _cca_codex_exists "$name" || { _cca_err "no Codex profile '$name'. See: cca codex list"; return 1 }
    why="named in the command"
  else
    r=$(_cca_codex_resolve)
    name=${r%%$'\t'*} why=${r#*$'\t'}
  fi
  _cca_codex_bin >/dev/null || found=false
  for v in $HOME/.agents/skills /etc/codex; do [[ -e $v ]] && roots+=$v; done
  for v in ${(k)parameters[(I)OPENAI_*]}; do
    [[ ${parameters[$v]} == *export* ]] && (( ! ${_CCA_CODEX_SCRUB[(Ie)$v]} )) && envs+=$v
  done
  envs=(${(o)envs})
  # Only CCA's own profiles are checked. ~/.codex and a CODEX_HOME set by hand
  # are left alone: even `codex login status` writes into the folder it checks.
  if [[ -n $name && $name != -env- ]]; then
    home=$(_cca_codex_home $name)
    if _cca_codex_exists "$name"; then
      store=$(_cca_codex_store $name)
      logged=$(_cca_codex_logged $name)
      [[ $logged == true ]] && id=$(_cca_codex_identity $name)
    else
      # `cca codex use`, a binding or the default names a profile whose folder
      # is gone (or a name that cannot be a profile). That is not "signed out",
      # and codex is not started for it.
      missing=true
    fi
  elif [[ $name == -env- ]]; then
    home=$CODEX_HOME
  fi
  if (( json )); then
    print -r -- "{\"version\":1,\"name\":$(_cca_jstr ${name:#-env-}),\"reason\":$(_cca_jstr $why),\"home\":$(_cca_jstr $home),\"homeMissing\":$missing,\"store\":$(_cca_jstr $store),\"loggedIn\":$logged,\"account\":$(_cca_jstr $id),\"codexFound\":$found,\"sharedRoots\":$(_cca_jarr $roots),\"env\":$(_cca_jarr $envs)}"
    return 0
  fi
  if [[ $name == -env- ]]; then
    print -r -- "Codex profile: none of CCA's. CODEX_HOME is set in this terminal: $home (CCA leaves it alone)"
  elif [[ -z $name ]]; then
    print -r -- "Codex profile: none. Codex uses its own ~/.codex (CCA does not look at it)."
  else
    print -r -- "Codex profile: $name  ($why)"
    print -r -- "  Folder:  $home"
    if [[ $missing == true ]]; then
      print -r -- "  Its folder is missing, so codex cannot run with it. Make it again: cca codex add $name"
    else
      print -r -- "  Login stored in: $store"
      case $logged in
        true)  print -r -- "  Signed in as: ${id:-an account Codex did not name}" ;;
        false) print -r -- "  Signed out. Sign in: cca codex login $name" ;;
        *)     print -r -- "  Sign-in state unknown: codex not found" ;;
      esac
    fi
  fi
  [[ $found == false ]] && print -r -- "codex not found. Install the Codex CLI, or set CCA_CODEX_BIN to its path."
  (( $#roots )) && print -r -- "Shared by every Codex profile: ${(j:, :)roots}"
  (( $#envs )) && print -r -- "Set in this terminal and passed to Codex: ${(j:, :)envs}. Codex may use a key instead of the profile's sign-in."
  return 0
}

_cca_codex_use() {
  emulate -L zsh
  case $1 in
    '')
      if [[ -n $CCA_CODEX_ACCOUNT ]]; then
        print -r -- "This terminal uses Codex profile: $CCA_CODEX_ACCOUNT  (cca codex use --clear to stop)"
      else
        print -r -- "This terminal follows Codex folder bindings and the Codex default. Set one with: cca codex use <name>"
      fi ;;
    --clear|-|off)
      unset CCA_CODEX_ACCOUNT
      print -r -- "This terminal follows Codex folder bindings and the Codex default again." ;;
    *)
      _cca_codex_exists "$1" || { _cca_err "no Codex profile '$1'. See: cca codex list"; return 1 }
      typeset -g CCA_CODEX_ACCOUNT=$1
      print -r -- "This terminal now uses Codex profile: $1" ;;
  esac
}

_cca_codex_bind() {
  emulate -L zsh
  local name=$1 dir=${2:-$PWD} f=$CCA_HOME/codex/bindings
  [[ -n $name ]] || { _cca_err "usage: cca codex bind <name> [folder]"; return 1 }
  _cca_codex_exists "$name" || { _cca_err "no Codex profile '$name'. See: cca codex list"; return 1 }
  [[ -d $dir ]] || { _cca_err "not a folder: $dir"; return 1 }
  dir=${dir:A}
  _cca_drop_binding $dir $f
  print -r -- "$dir"$'\t'"$name" >> $f
  print -r -- "$dir and its subfolders now use Codex profile: $name"
}

_cca_codex_unbind() {
  emulate -L zsh
  local dir=${${1:-$PWD}:A} f=$CCA_HOME/codex/bindings hit
  if _cca_drop_binding $dir $f; then
    print -r -- "Removed the Codex binding on $dir"
  elif hit=$(_cca_bound $dir $f); then
    _cca_err "$dir has no Codex binding of its own; it follows ${hit#*$'\t'} (${hit%%$'\t'*})"
    return 1
  else
    _cca_err "no Codex binding on $dir"
    return 1
  fi
}

_cca_codex_default_cmd() {
  emulate -L zsh
  local n
  case $1 in
    '')
      if n=$(_cca_codex_default); then print -r -- "Codex default profile: $n"
      else print -r -- "No Codex default: outside bound folders, codex uses its own ~/.codex."; fi ;;
    --clear)
      rm -f $CCA_HOME/codex/default-name
      print -r -- "No Codex default now: outside bound folders, codex uses its own ~/.codex." ;;
    *)
      _cca_codex_exists "$1" || { _cca_err "no Codex profile '$1'. See: cca codex list"; return 1 }
      print -r -- $1 > $CCA_HOME/codex/default-name
      print -r -- "Codex default profile: $1" ;;
  esac
}

# Runs codex with the profile used here: the `codex` wrapper, and
# `cca codex run` without a name.
_cca_codex_wrap() {
  emulate -L zsh
  local r=$(_cca_codex_resolve) bin
  local name=${r%%$'\t'*} why=${r#*$'\t'}
  if [[ $name == -env- ]]; then
    [[ -t 2 && -z $CCA_QUIET ]] && print -ru2 -- $'\e[2m'"codex: using CODEX_HOME from the environment"$'\e[0m'
    bin=$(_cca_codex_bin) || { _cca_codex_nobin; return 127 }
    $bin "$@"
    return
  fi
  # A Codex tool shell sets CODEX_THREAD_ID (WP0). Without CODEX_HOME passed on,
  # the parent session's profile cannot be known.
  [[ -n $CODEX_THREAD_ID ]] && _cca_err "warning: this runs inside a Codex session that did not pass CODEX_HOME on, so its profile is unknown; using ${name:-none} ($why)."
  if [[ -n $name ]] && ! _cca_codex_exists "$name"; then
    _cca_err "Codex profile '$name' ($why) does not exist. See: cca codex list"
    return 1
  fi
  [[ -t 2 && -z $CCA_QUIET ]] && print -ru2 -- $'\e[2m'"codex profile: ${name:-none} ($why)"$'\e[0m'
  _cca_codex_exec "$name" "$@"
}

_cca_codex_run() {
  emulate -L zsh
  local name
  if [[ -z $1 || $1 == -- ]]; then
    (( $# )) && shift
    _cca_codex_wrap "$@"
    return
  fi
  name=$1
  shift
  [[ $1 == -- ]] && shift
  _cca_codex_exists "$name" || { _cca_err "no Codex profile '$name'. See: cca codex list"; return 1 }
  _cca_codex_exec $name "$@"
}

_cca_codex_logout() {
  emulate -L zsh
  local name=$1
  if ! _cca_codex_exists "$name" || (( $# != 1 )); then
    _cca_err "usage: cca codex logout <name>"
    _cca_codex_hint
    return 1
  fi
  if [[ -n $CODEX_SANDBOX ]]; then
    _cca_err "this terminal runs inside a Codex sandbox. Sign out from a normal terminal."
    return 1
  fi
  _cca_codex_exec $name logout
}

# Removes a profile: signs it out with Codex (which deletes its auth.json or
# Keychain item), moves its folder to the Trash and drops its bindings and default.
_cca_codex_remove() {
  emulate -L zsh
  local name=$1 home
  local -a pids
  if ! _cca_codex_exists "$name" || (( $# != 1 )); then
    _cca_err "usage: cca codex remove <name>"
    _cca_codex_hint
    return 1
  fi
  if [[ -n $CODEX_SANDBOX ]]; then
    _cca_err "this terminal runs inside a Codex sandbox. Remove the profile from a normal terminal."
    return 1
  fi
  if ! _cca_codex_bin >/dev/null; then
    _cca_err "codex not found, so '$name' cannot be signed out first. Install the Codex CLI (or set CCA_CODEX_BIN), then try again."
    return 127
  fi
  home=$(_cca_codex_home $name)
  (( $+commands[lsof] )) && pids=(${(f)"$(lsof -t +D $home 2>/dev/null)"})
  if (( $#pids )); then
    _cca_err "Codex is using profile '$name' (PID ${(j:, :)pids}). Quit it first."
    return 1
  fi
  _cca_codex_exec $name logout </dev/null >/dev/null 2>&1
  if _cca_codex_exec $name login status </dev/null >/dev/null 2>&1; then
    _cca_err "could not sign out '$name', so it was not removed. Try: cca codex logout $name"
    return 1
  fi
  _cca_trash $home || { _cca_err "could not move $home to the Trash"; return 1 }
  _cca_drop_account_bindings $name $CCA_HOME/codex/bindings
  [[ $(_cca_codex_default) == "$name" ]] && rm -f $CCA_HOME/codex/default-name
  [[ $CCA_CODEX_ACCOUNT == "$name" ]] && unset CCA_CODEX_ACCOUNT
  print -r -- "Removed Codex profile '$name': signed out and moved its folder to the Trash."
}

# Defines the `codex` wrapper in this shell.
_cca_codex_wrapper_define() {
  codex() {
    (( $+functions[_cca_codex_wrap] )) || source ${CCA_HOME:-$HOME/.claude-accounts}/cca.zsh
    _cca_codex_wrap "$@"
  }
  typeset -g _CCA_CODEX_WRAPPED=1
}

_cca_codex_wrapper() {
  emulate -L zsh
  local f=$CCA_HOME/codex/wrapper
  case $1 in
    on)
      (( $+aliases[codex] )) && _cca_err "warning: 'codex' is an alias in this shell. The alias wins over the wrapper until you remove it."
      (( $+functions[codex] )) && [[ -z $_CCA_CODEX_WRAPPED ]] && _cca_err "warning: 'codex' was a shell function of yours. The wrapper replaces it in shells that load cca."
      mkdir -p $CCA_HOME/codex && chmod 700 $CCA_HOME $CCA_HOME/codex && : > $f || return 1
      _cca_codex_wrapper_define
      print -r -- "The codex wrapper is on: 'codex' now uses the Codex profile that applies (cca codex use > folder > default), here and in new terminals." ;;
    off)
      rm -f $f
      if [[ -n $_CCA_CODEX_WRAPPED ]]; then
        unfunction codex 2>/dev/null
        unset _CCA_CODEX_WRAPPED
      fi
      print -r -- "The codex wrapper is off: 'codex' runs as installed. Terminals that are already open keep the wrapper until they restart." ;;
    status|'')
      if [[ -e $f ]]; then print -r -- "The codex wrapper is on."; else print -r -- "The codex wrapper is off (cca codex wrapper on to use it)."; fi ;;
    *)
      _cca_err "usage: cca codex wrapper on|off|status"
      return 1 ;;
  esac
}

_cca_codex_help() {
  print -r -- "cca codex — keep several OpenAI Codex CLI accounts apart (beta)

  cca codex [list] [--json]           Codex profiles with sign-in state, default and folders
  cca codex add <name> [--store keyring|file|auto]
                                      create a profile (its own CODEX_HOME folder); does not sign in
  cca codex login <name> [--device-auth]
                                      sign a profile in with Codex's own login
  cca codex status [<name>] [--json]  the profile used here, its account (masked) and shared folders
  cca codex use <name>                use a profile in this terminal   (--clear to stop)
  cca codex bind <name> [folder]      use a profile in a folder and its subfolders
  cca codex unbind [folder]           remove a Codex folder binding
  cca codex default [<name>|--clear]  the profile used everywhere else   (--clear: Codex's own ~/.codex)
  cca codex run [<name>] [-- args]    run codex once with a profile (no name: the one used here)
  cca codex logout <name>             sign a profile out
  cca codex remove <name>             sign a profile out and move its folder to the Trash
  cca codex wrapper on|off|status     make plain 'codex' use the profile that applies (off by default)

Order: CODEX_HOME already set > cca codex use > folder binding > Codex default > ~/.codex.
CCA never opens Codex's login files, the Keychain or ~/.codex. The ChatGPT desktop app is not covered."
}

_cca_codex() {
  emulate -L zsh
  local sub=${1:-list}
  (( $# )) && shift
  case $sub in
    list|ls)        _cca_codex_list "$@" ;;
    add)            _cca_codex_add "$@" ;;
    login)          _cca_codex_login "$@" ;;
    status)         _cca_codex_status "$@" ;;
    use)            _cca_codex_use "$@" ;;
    bind)           _cca_codex_bind "$@" ;;
    unbind)         _cca_codex_unbind "$@" ;;
    default)        _cca_codex_default_cmd "$@" ;;
    run)            _cca_codex_run "$@" ;;
    logout)         _cca_codex_logout "$@" ;;
    remove|rm)      _cca_codex_remove "$@" ;;
    wrapper)        _cca_codex_wrapper "$@" ;;
    help|-h|--help) _cca_codex_help ;;
    *)              _cca_err "unknown codex command '$sub'"; _cca_codex_help >&2; return 1 ;;
  esac
}

_cca_status() {
  emulate -L zsh
  local r=$(_cca_resolve) line name
  local -a waiting lines
  print -r -- "Here: ${r%%$'\t'*}  (${r#*$'\t'})"
  print
  print -r -- "Accounts:"
  _cca_list
  if [[ -s $CCA_HOME/bindings ]]; then
    print
    print -r -- "Folders:"
    for line in "${(@f)$(<$CCA_HOME/bindings)}"; do
      [[ -n $line ]] && print -r -- "  ${line%%$'\t'*} -> ${line#*$'\t'}"
    done
  fi
  for name in ${(f)"$(_cca_profiles)"}; do
    waiting=(${(f)"$(_cca_needs_signin $name)"})
    (( $#waiting )) && lines+=("  $name: ${(j:, :)waiting}")
  done
  if (( $#lines )); then
    print
    print -r -- "Connectors waiting for sign-in (as Claude last saw them):"
    print -rl -- $lines
    print -r -- "  Sign in from the terminal: cca signin <name>"
  fi
}

_cca_version() {
  if [[ $CCA_VERSION != <->.<->.<->* ]]; then
    _cca_err "this copy of cca has no valid version ('$CCA_VERSION')"
    return 1
  fi
  print -r -- "cca $CCA_VERSION"
}

_cca_help() {
  print -r -- "cca — switch Claude Code between accounts

  cca                        show the account used here, all accounts and bound folders
  cca add <name> [opts]      create an account and log in   (opts: --email you@x.com, --sso)
  cca login <name> [opts]    log in again (expired, or the wrong account)
  cca use <name>             use an account in this terminal   (cca use - to stop)
  cca bind <name> [folder]   always use an account in a folder and its subfolders
  cca unbind [folder]        remove a folder binding
  cca run <name> [args]      run claude once with an account
  cca signin <name>          sign in an account's connectors (MCP servers) from the terminal;
                             use it when a sign-in inside the app lands in another account
  cca router on|off|status   send claude:// links (sign-ins coming back from the browser) to the
                             Claude copy you used last, not to any open copy (off: undo)
  cca list [--json]          list accounts with their emails (--json: for scripts and the desktop app)
  cca app <name> [color]     make a 'Claude <Name>' app in ~/Applications for that account
                             (colors: red orange yellow green teal blue purple pink gray)
  cca open <name>            open the Claude app for an account (or bring it to the front)
  cca chrome [<name> [<profile>|--unlink]]
                             open Chrome in the profile linked to an account; with a profile, link it
                             (cca chrome alone lists Chrome's profiles)
  cca remove <name>         log out an account; move its folders and launcher to the Trash
  cca backup [--quiet|list]  save every account's conversations (keeps the newest 30)
  cca restore <name> [snap] [-n] [--account <uuid>]
                             bring an account's conversations back (never overwrites; -n: dry run)
  cca autobackup on|off|status   a daily backup at 13:00
  cca update                 quit and reopen every open Claude app copy, so each runs the installed version
  cca autoupdate on|off|status   do that by itself after the Claude app updates
  cca codex ...              keep several OpenAI Codex CLI accounts apart (beta): cca codex help
  cca version                show the installed CCA version (also: cca --version)

Order: cca use > folder binding > default account (~/.claude).
Set CCA_QUIET=1 to hide the line 'claude' prints about the account."
}

cca() {
  # Reload when the file changed since this shell loaded it (an update), or
  # when Claude Code's shell snapshot kept cca but dropped the _cca_* helpers.
  local src=${CCA_SCRIPT:-${CCA_HOME:-$HOME/.claude-accounts}/cca.zsh}
  local -a mtime
  zmodload -F zsh/stat b:zstat 2>/dev/null
  zstat -A mtime +mtime -- $src 2>/dev/null
  if (( ! $+functions[_cca_status] )) || [[ $mtime[1] != $CCA_LOADED ]]; then
    source $src
    # This call still runs the old body, which may not know a new command:
    # hand it to the new cca, once (the local is seen by that call).
    if (( ! $+_cca_reloaded )); then
      local _cca_reloaded=1
      cca "$@"
      return
    fi
  fi
  emulate -L zsh
  local cmd=${1:-status}
  (( $# )) && shift
  case $cmd in
    status)         _cca_status ;;
    list|ls)        _cca_list "$@" ;;
    add)            _cca_add "$@" ;;
    login)          _cca_login "$@" ;;
    use)            _cca_use "$@" ;;
    bind)           _cca_bind "$@" ;;
    unbind)         _cca_unbind "$@" ;;
    run)            _cca_run "$@" ;;
    signin)         _cca_signin "$@" ;;
    router)         _cca_router "$@" ;;
    route)          _cca_route "$@" ;;
    app)            _cca_app "$@" ;;
    open)           _cca_open "$@" ;;
    chrome)         _cca_chrome "$@" ;;
    remove|rm)      _cca_remove "$@" ;;
    import)         _cca_restore "$@" ;;
    backup)         _cca_backup "$@" ;;
    restore)        _cca_restore "$@" ;;
    autobackup)     _cca_autobackup "$@" ;;
    update)         _cca_update "$@" ;;
    autoupdate)     _cca_autoupdate "$@" ;;
    codex)          _cca_codex "$@" ;;
    version|--version) _cca_version ;;
    help|-h|--help) _cca_help ;;
    *)              _cca_err "unknown command '$cmd'"; _cca_help; return 1 ;;
  esac
}

claude() {
  # Inside Claude Code, keep the account the parent session runs on.
  if [[ -n $CLAUDECODE ]]; then
    command claude "$@"
    return
  fi
  (( $+functions[_cca_resolve] )) || source ${CCA_HOME:-$HOME/.claude-accounts}/cca.zsh
  emulate -L zsh
  local r=$(_cca_resolve)
  local name=${r%%$'\t'*} why=${r#*$'\t'}
  if ! _cca_exists "$name"; then
    _cca_err "account '$name' ($why) does not exist. See: cca list"
    return 1
  fi
  [[ -t 2 && -z $CCA_QUIET ]] && print -ru2 -- $'\e[2m'"claude account: $name ($why)"$'\e[0m'
  _cca_exec $name claude "$@"
}

# The `codex` wrapper exists only while ~/.claude-accounts/codex/wrapper does
# (`cca codex wrapper on`, decision D6); after `wrapper off` a reload drops it.
if [[ -e $CCA_HOME/codex/wrapper ]]; then
  _cca_codex_wrapper_define
elif [[ -n $_CCA_CODEX_WRAPPED ]]; then
  unfunction codex 2>/dev/null
  unset _CCA_CODEX_WRAPPED
fi

_cca_complete() {
  local -a cmds=(status list add login use bind unbind run signin router app open chrome remove backup restore autobackup update autoupdate codex version help)
  local -a csub=(list add login status use bind unbind default run logout remove wrapper help)
  if (( CURRENT == 2 )); then
    compadd -a cmds
  elif (( CURRENT == 3 )) && [[ $words[2] == codex ]]; then
    compadd -a csub
  elif (( CURRENT == 4 )) && [[ $words[2] == codex ]]; then
    case $words[3] in
      login|status|use|bind|default|run|logout|remove|rm) compadd -- ${(f)"$(_cca_codex_names)"} ;;
      list|ls)  compadd -- --json ;;
      wrapper)  compadd -- on off status ;;
      unbind)   _files -/ ;;
    esac
  elif (( CURRENT == 5 )) && [[ $words[2] == codex && $words[3] == bind ]]; then
    _files -/
  elif (( CURRENT == 3 )); then
    case $words[2] in
      login|use|bind|run|signin|app|open|chrome|remove|restore) compadd -- ${(f)"$(_cca_profiles)"} ;;
      list|ls)            compadd -- --json ;;
      router)             compadd -- on off status build ;;
      backup)             compadd -- list --quiet ;;
      autobackup|autoupdate) compadd -- on off status ;;
      unbind)             _files -/ ;;
    esac
  elif (( CURRENT == 4 )) && [[ $words[2] == bind ]]; then
    _files -/
  elif (( CURRENT == 4 )) && [[ $words[2] == chrome ]]; then
    compadd -- --unlink ${${(f)"$(_cca_chrome_profiles)"}%%$'\t'*}
  elif (( CURRENT >= 4 )) && [[ $words[2] == restore ]]; then
    (( CURRENT == 4 )) && compadd -- ${(f)"$(_cca_snapshots)"}
    compadd -- --dry-run --account
  fi
}
# `if` so sourcing still succeeds without completion (the app launchers run zsh -f).
if (( $+functions[compdef] )); then compdef _cca_complete cca; fi

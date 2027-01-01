#!/bin/bash
# Tests Scripts/agent-hooks.sh against temporary copies only: every path it could touch is
# overridden, and HOME points into the temp directory too. Run by Scripts/verify.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
export NOTCHED_CLAUDE_SETTINGS="$T/claude/settings.json"
export NOTCHED_CODEX_HOOKS="$T/codex/hooks.json"
export NOTCHED_CURSOR_HOOKS="$T/cursor/hooks.json"
export NOTCHED_ANTIGRAVITY_HOOKS="$T/gemini/config/hooks.json"
export NOTCHED_T3_ANTIGRAVITY_DIR="$T/t3-antigravity"
export NOTCHED_SUPPORT_DIR="$T/support"
export NOTCHED_APP="$T/Notched.app"
export NOTCHED_CODEX=""
unset CODEX_HOME
mkdir -p "$HOME" "$NOTCHED_APP/Contents/Helpers"
# Stands in for the helper, and for what Codex does when the helper asks it: one line for the trust.
cat >"$NOTCHED_APP/Contents/Helpers/notched-agent" <<SH
#!/bin/sh
if [ "\$1" != codex ]; then echo "\$@" >> "$T/helper-calls"; exit 0; fi
printf '%s\n' "\$2" "\$3" "\$4" > "$T/codex-asked"
[ "\$3" = "$T/codex-program" ] || exit 1
touch "\$CODEX_HOME/config.toml"
if [ "\$2" = approve ]; then
  grep -q trusted "\$CODEX_HOME/config.toml" || echo '# trusted' >> "\$CODEX_HOME/config.toml"
  echo approved
else
  sed -i '' '/trusted/d' "\$CODEX_HOME/config.toml"
  echo forgot
fi
SH
chmod 755 "$NOTCHED_APP/Contents/Helpers/notched-agent"

HOOKS=Scripts/agent-hooks.sh
passed=0
ok() { echo "ok   $1"; passed=$((passed + 1)); }
fail() { echo "FAIL $1"; exit 1; }
print() { $HOOKS print "$1" | grep -v '^#'; }
events() { jq -r '.hooks | keys_unsorted | join(",")' "$1"; }
ours() { jq '[.hooks[][] | select(any(.hooks[]; .command | contains("Notched/bin/notched-agent")))] | length' "$1"; }
backups() { ls "$1".notched-backup-* 2>/dev/null | wc -l | tr -d ' '; }

# No agent folder exists yet.
if $HOOKS install >/dev/null 2>&1; then fail "install with no agent folder fails"; fi
[[ ! -e $T/claude && ! -e $T/codex ]] || fail "and creates nothing"
ok "install finds no agent and changes nothing"
$HOOKS uninstall >/dev/null || fail "uninstall with no agent folder has nothing to do"
ok "uninstall with no agent folder is fine"
[[ -z $($HOOKS list) ]] || fail "list prints nothing when no agent is found"
ok "list prints nothing with no agent"

# Claude Code
C=$NOTCHED_CLAUDE_SETTINGS
$HOOKS install claude >/dev/null
[[ $(ours "$C") == 11 ]] || fail "install into a missing settings file adds 11 hook entries, got $(ours "$C")"
[[ $(events "$C") == "UserPromptSubmit,PreToolUse,PermissionRequest,PostToolUse,PostToolUseFailure,Notification,SubagentStart,SubagentStop,Stop,StopFailure,SessionEnd" ]] \
  || fail "the events are the snippet's, got $(events "$C")"
[[ $(jq '.hooks.PermissionRequest[0].hooks[0].timeout' "$C") == 120 \
   && $(jq '.hooks.PreToolUse[0].hooks[0].timeout' "$C") == 120 ]] \
  || fail "Claude PermissionRequest and PreToolUse keep a 120 s timeout for inline replies"
ok "install creates settings.json with one entry per event"
[[ -x $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "the helper is copied to the stable path"
ok "install copies the helper to the stable path"
[[ $(jq -S . "$C") == "$(print claude | jq -S .)" ]] || fail "print matches what install writes"
ok "print shows exactly what install writes"

before=$(shasum "$C")
[[ $($HOOKS install claude) == *"unchanged"* ]] || fail "a second install reports no change"
[[ $(shasum "$C") == "$before" && $(ours "$C") == 11 && $(backups "$C") == 0 ]] \
  || fail "a second install leaves the file byte-identical, with no backup"
ok "install is idempotent"

rm -f "$C"
cat >"$C" <<'JSON'
{
  "model": "opus",
  "permissions": { "allow": ["Bash(ls:*)"] },
  "hooks": {
    "Stop": [{ "hooks": [{ "type": "command", "command": "say done" }] }],
    "PreToolUse": [{ "matcher": "Bash", "hooks": [{ "type": "command", "command": "./guard.sh" }] }]
  },
  "enabledPlugins": { "pstack@open-pstack": true }
}
JSON
original=$(jq . "$C")
$HOOKS install claude >/dev/null
[[ $(ours "$C") == 11 ]] || fail "install beside other hooks adds 11 entries"
[[ $(jq -r '.hooks.Stop[0].hooks[0].command' "$C") == "say done" \
   && $(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$C") == "./guard.sh" ]] \
  || fail "the user's own hooks stay first"
[[ $(jq -r 'keys_unsorted | join(",")' "$C") == "model,permissions,hooks,enabledPlugins" \
   && $(jq -c .permissions "$C") == '{"allow":["Bash(ls:*)"]}' ]] \
  || fail "every other key is kept, in order"
[[ $(backups "$C") == 1 ]] || fail "changing an existing file saves one backup"
ok "install keeps the user's hooks and settings, and backs the file up"
$HOOKS install claude >/dev/null
[[ $(ours "$C") == 11 && $(backups "$C") == 1 ]] || fail "reinstalling beside other hooks changes nothing"
ok "install beside other hooks is idempotent"

$HOOKS uninstall claude >/dev/null
[[ $(jq . "$C") == "$original" ]] || fail "uninstall restores the original settings exactly"
[[ ! -e $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "uninstall removes the helper once nothing uses it"
ok "uninstall removes exactly our entries and the helper"
[[ $($HOOKS uninstall claude) == *"unchanged"* ]] || fail "a second uninstall changes nothing"
ok "uninstall is idempotent"

rm -f "$C"
$HOOKS uninstall claude >/dev/null
[[ ! -e $C ]] || fail "uninstall never creates a settings file"
ok "uninstall with no settings file creates none"

echo '{ not json' >"$C"
if $HOOKS install claude >/dev/null 2>&1; then fail "install refuses a settings file that is not JSON"; fi
[[ $(cat "$C") == '{ not json' ]] || fail "a broken settings file is left untouched"
ok "install leaves a broken settings file alone and fails"
rm -f "$C"

# Codex: the same nesting as Claude Code, in its own file.
X=$NOTCHED_CODEX_HOOKS
mkdir -p "$T/codex"
cat >"$X" <<'JSON'
{ "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "notify-send done" }] }] } }
JSON
original=$(jq . "$X")
out=$($HOOKS install codex)
[[ $(ours "$X") == 9 ]] || fail "install adds 9 Codex hook entries, got $(ours "$X")"
[[ $(events "$X") == "Stop,UserPromptSubmit,PreToolUse,PermissionRequest,PostToolUse,SubagentStart,SubagentStop,Interrupt,SessionEnd" ]] \
  || fail "the Codex events are the snippet's, got $(events "$X")"
[[ $(jq -r '.hooks.Stop[0].hooks[0].command' "$X") == "notify-send done" ]] || fail "the user's Codex hook stays first"
[[ $(jq '.hooks.SessionEnd[0].hooks[0].timeout' "$X") == 3 ]] || fail "SessionEnd stays within Codex's 3 s cap"
[[ $(jq '.hooks.PermissionRequest[0].hooks[0].timeout' "$X") == 120 ]] || fail "Codex PermissionRequest keeps a 120 s timeout for inline replies"
[[ $out == *"/hooks"* && $out != *approved* ]] || fail "without Codex's program, install tells the user to trust the hooks"
[[ ! -e $T/codex/config.toml ]] || fail "and makes no config.toml"
ok "install merges the Codex hooks, and says how to trust them when it cannot ask Codex"
[[ $($HOOKS install codex) == *"unchanged"* ]] || fail "a second Codex install changes nothing"
$HOOKS uninstall codex >/dev/null
[[ $(jq . "$X") == "$original" ]] || fail "uninstall restores the Codex file exactly"
ok "Codex install is idempotent and uninstall restores the file"

# Codex's trust, which the helper asks Codex itself for. The program that does not answer comes first.
G="$T/codex/config.toml"
printf 'model = "x"\n' >"$G"
export NOTCHED_CODEX="$T/codex-broken"$'\n'"$T/codex-program"
out=$($HOOKS install codex)
[[ $out == *"approved the hooks in Codex"* && $out != *"/hooks,"* ]] || fail "install has Codex trust the hooks, got: $out"
[[ $(cat "$T/codex-asked") == "approve"$'\n'"$T/codex-program"$'\n'"$(print codex | jq -r '.hooks.Stop[0].hooks[0].command')" ]] \
  || fail "it names exactly the command it installed, got: $(cat "$T/codex-asked")"
[[ $out == *"updated $G"* && $(cat "$G".notched-backup-*) == 'model = "x"' ]] || fail "config.toml is backed up and reported, got: $out"
ok "install has Codex trust the hooks, with a backup of its settings"
[[ $($HOOKS install codex) != *"updated"* && $(backups "$G") == 1 ]] || fail "a second install changes nothing and leaves no backup"
ok "trusting them again changes nothing"
rm -f "$T/codex-asked"
$HOOKS install cursor >/dev/null; $HOOKS uninstall cursor >/dev/null
[[ ! -e $T/codex-asked ]] || fail "Codex is only asked about its own hooks"
$HOOKS uninstall codex >/dev/null
[[ $(cat "$G") == 'model = "x"' && $(jq . "$X") == "$original" ]] || fail "uninstall takes the trust back, got: $(cat "$G")"
rm -f "$T/codex-asked"
$HOOKS uninstall codex >/dev/null
[[ ! -e $T/codex-asked ]] || fail "with no hooks there is nothing to take back"
ok "uninstall has Codex forget the hooks"
export NOTCHED_CODEX=""
rm -f "$G"*

# Cursor: commands listed directly under each event, with a version.
U=$NOTCHED_CURSOR_HOOKS
mkdir -p "$T/cursor"
cat >"$U" <<'JSON'
{ "version": 1, "hooks": { "afterFileEdit": [{ "command": "./format.sh" }], "stop": [{ "command": "./audit.sh" }] } }
JSON
original=$(jq . "$U")
$HOOKS install cursor >/dev/null
[[ $(jq '[.hooks[][] | select(.command | contains("Notched/bin/notched-agent"))] | length' "$U") == 8 ]] \
  || fail "install adds 8 Cursor hook entries"
[[ $(jq -r '.hooks.stop[0].command' "$U") == "./audit.sh" && $(jq -r '.hooks.afterFileEdit[0].command' "$U") == "./format.sh" ]] \
  || fail "the user's Cursor hooks are kept, first"
[[ $(jq .version "$U") == 1 ]] || fail "the Cursor file keeps version 1"
ok "install merges the Cursor hooks beside the user's"
[[ $($HOOKS install cursor) == *"unchanged"* ]] || fail "a second Cursor install changes nothing"
$HOOKS uninstall cursor >/dev/null
[[ $(jq . "$U") == "$original" ]] || fail "uninstall restores the Cursor file exactly"
ok "Cursor install is idempotent and uninstall restores the file"

# Antigravity: one named bundle beside the user's.
A=$NOTCHED_ANTIGRAVITY_HOOKS
mkdir -p "$T/gemini/config"
cat >"$A" <<'JSON'
{ "quota-guard": { "PreToolUse": [{ "matcher": "run_command", "hooks": [{ "type": "command", "command": "/x/guard.sh" }] }] } }
JSON
original=$(jq . "$A")
$HOOKS install antigravity >/dev/null
[[ $(jq -r 'keys_unsorted | join(",")' "$A") == "quota-guard,notched" ]] || fail "install adds one notched bundle after the user's"
[[ $(jq -r '.notched | keys_unsorted | join(",")' "$A") == "PreInvocation,PostToolUse,Stop" ]] \
  || fail "the bundle has PreInvocation, PostToolUse and Stop, and no PreToolUse"
ok "install adds the Antigravity bundle and leaves PreToolUse alone"
[[ $($HOOKS install antigravity) == *"unchanged"* ]] || fail "a second Antigravity install changes nothing"
$HOOKS uninstall antigravity >/dev/null
[[ $(jq . "$A") == "$original" ]] || fail "uninstall restores the Antigravity file exactly"
ok "Antigravity install is idempotent and uninstall restores the file"

# Antigravity in T3 Code: each provider folder gets its own config/hooks.json too.
T3A="$NOTCHED_T3_ANTIGRAVITY_DIR/inst-1/config/hooks.json"
T3B="$NOTCHED_T3_ANTIGRAVITY_DIR/inst-2/config/hooks.json"
mkdir -p "$(dirname "$T3A")" "$NOTCHED_T3_ANTIGRAVITY_DIR/inst-2"
cat >"$T3A" <<'JSON'
{ "local-lint": { "Stop": [{ "type": "command", "command": "/x/lint.sh" }] } }
JSON
t3_original=$(jq . "$T3A")
$HOOKS install antigravity >/dev/null
[[ $(jq -r 'keys_unsorted | join(",")' "$A") == "quota-guard,notched" \
   && $(jq -r 'keys_unsorted | join(",")' "$T3A") == "local-lint,notched" \
   && $(jq -r 'keys_unsorted | join(",")' "$T3B") == "notched" ]] \
  || fail "install writes Antigravity hooks to ~/.gemini and each T3 provider folder"
[[ $($HOOKS print antigravity | grep -c '^# antigravity: ') == 3 && $(print antigravity | jq -r 'keys | join(",")') == "notched" ]] \
  || fail "print names every Antigravity hooks file and emits one JSON snippet"
[[ $($HOOKS install antigravity | grep -v '^unchanged:' | grep -v '^installed ' || true) == "" ]] \
  || fail "reinstalling with T3 provider folders changes nothing"
$HOOKS uninstall antigravity >/dev/null
[[ $(jq . "$A") == "$original" && $(jq . "$T3A") == "$t3_original" && $(jq -c . "$T3B") == "{}" ]] \
  || fail "uninstall strips notched from ~/.gemini and every T3 provider folder"
[[ ! -e $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "uninstall removes the helper when T3 folders are clean too"

# T3 Code Antigravity without ~/.gemini: never creates ~/.gemini.
mv "$T/gemini" "$T/gemini.aside"
rm -f "$T3B"
$HOOKS install >/dev/null
[[ ! -e $T/gemini && $(jq -r 'keys_unsorted | join(",")' "$T3A") == "local-lint,notched" \
   && $(jq -r 'keys_unsorted | join(",")' "$T3B") == "notched" ]] \
  || fail "T3-only Antigravity install finds the T3 folders without creating ~/.gemini"
$HOOKS uninstall >/dev/null
rm -rf "$NOTCHED_T3_ANTIGRAVITY_DIR"
mv "$T/gemini.aside" "$T/gemini"
ok "Antigravity hooks cover T3 Code's --gemini-dir provider folders"

# What the app reads for its dialog.
mkdir -p "$NOTCHED_T3_ANTIGRAVITY_DIR/inst-1" "$T/claude"
$HOOKS install codex >/dev/null
before=$(find "$T" -type f | sort | xargs -I{} shasum {})
[[ $($HOOKS list) == "claude	off	$C
codex	on	$X
cursor	off	$U
antigravity	off	$A
antigravity	off	$T3A" ]] || fail "list names each agent's files and whether they have our hooks, got: $($HOOKS list)"
[[ $($HOOKS list codex) == "codex	on	$X" ]] || fail "list takes agent names"
[[ $(find "$T" -type f | sort | xargs -I{} shasum {}) == "$before" ]] || fail "list changes nothing"
$HOOKS uninstall codex >/dev/null
rm -rf "$NOTCHED_T3_ANTIGRAVITY_DIR"
ok "list names every hooks file and changes nothing"

# With no agent named, every agent whose folder exists, and nothing else.
rm -rf "$T/cursor" "$T/claude"
out=$($HOOKS install)
[[ $out == *"$X"* && $out == *"$A"* && ! -e $T/cursor && ! -e $T/claude ]] \
  || fail "install with no agent named covers the agents whose folders exist, got: $out"
ok "install with no agent named finds the installed agents"
$HOOKS uninstall codex >/dev/null
[[ -x $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "the helper stays while Antigravity still uses it"
$HOOKS uninstall >/dev/null
[[ ! -e $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "the helper goes with the last agent"
ok "the helper stays until no agent uses it"

# Files edited by hand lose nothing.
C=$NOTCHED_CLAUDE_SETTINGS
mkdir -p "$T/claude" "$T/codex"
rm -f "$C"* "$X"*
$HOOKS install claude >/dev/null
jq '.hooks.Stop[0].hooks += [{type: "command", command: "say mine"}] | .hooks.PreCompact = []' "$C" >"$T/edited"
cp "$T/edited" "$C"
$HOOKS install claude >/dev/null
[[ $(ours "$C") == 11 && $(jq -c '[.hooks.Stop[].hooks[].command | select(. == "say mine")]' "$C") == '["say mine"]' ]] \
  || fail "install keeps a hook added by hand to one of our groups"
$HOOKS uninstall claude >/dev/null
[[ $(jq -c . "$C") == '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say mine"}]}],"PreCompact":[]}}' ]] \
  || fail "uninstall keeps what was added by hand, got $(jq -c . "$C")"
$HOOKS install antigravity >/dev/null
jq '.notched.enabled = false | .notched.Stop += [{type: "command", command: "say mine"}]' "$A" >"$T/edited"
cp "$T/edited" "$A"
$HOOKS install antigravity >/dev/null
[[ $(jq -c '[.notched.enabled, (.notched.Stop | length)]' "$A") == '[false,2]' ]] || fail "install keeps edits to the notched bundle"
$HOOKS uninstall antigravity >/dev/null
[[ $(jq -c .notched "$A") == '{"Stop":[{"type":"command","command":"say mine"}],"enabled":false}' ]] \
  || fail "uninstall keeps edits to the notched bundle, got $(jq -c .notched "$A")"
ok "hooks added by hand among ours are kept"

printf '{ "model": "opus" }\n"rest": 1 }\n' >"$X"
rm -f "$C"*
echo '{}' >"$C"
before=$(cat "$X" "$C")
if out=$($HOOKS install claude codex 2>&1); then fail "install refuses a file with text after its JSON"; fi
[[ $(cat "$X" "$C") == "$before" && $(backups "$C") == 0 && ! -e $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] \
  || fail "one file that cannot be read leaves every file and the helper alone"
[[ $out == *"$X"* ]] || fail "and the error names the file, got: $out"
ok "nothing is written unless every file can be read"

# Two changes within one second, as Add Hooks and then Remove Hooks can be. `date` stands still here.
mkdir -p "$T/clock"
printf '#!/bin/sh\necho 20260101-000000\n' >"$T/clock/date"
chmod 755 "$T/clock/date"
rm -f "$C"*
printf '{"model":"opus"}' >"$C"
PATH="$T/clock:$PATH" $HOOKS install claude >/dev/null
PATH="$T/clock:$PATH" $HOOKS uninstall claude >/dev/null
PATH="$T/clock:$PATH" $HOOKS install claude >/dev/null
[[ $(backups "$C") == 3 && $(cat "$C.notched-backup-20260101-000000") == '{"model":"opus"}' ]] \
  || fail "a backup is never overwritten, got $(ls "$T/claude")"
ok "changes within one second each keep their own backup"

# Settings can hold tokens, and people paste terminal output.
rm -f "$C"*
printf '{"env":{"API_TOKEN":"fake-secret"},"model":"opus"}' >"$C"
out=$($HOOKS install claude 2>&1; $HOOKS uninstall claude 2>&1)
[[ $out == *"updated $C"* && $out != *fake-secret* && $out != *API_TOKEN* ]] || fail "nothing from the settings is printed, got: $out"
ok "install and uninstall print no part of the settings"

# The helper's records hold excerpts of prompts, so they go when it goes.
records="$NOTCHED_SUPPORT_DIR/agents"
mkdir -p "$records/claude-folder.json"
rm -f "$X"
$HOOKS install claude codex >/dev/null
touch "$records/claude-1a2b-3c.json" "$records/codex-9.json" "$records/.cursor-7.json.412.tmp" "$records/notes.json" "$records/claude-1 copy.json"
$HOOKS uninstall claude >/dev/null
[[ -e $records/claude-1a2b-3c.json ]] || fail "records stay while Codex still uses the helper"
out=$($HOOKS uninstall codex)
[[ $(ls -A "$records") == $'claude-1 copy.json\nclaude-folder.json\nnotes.json' ]] \
  || fail "the records go with the helper, and nothing else does, got: $(ls -A "$records")"
[[ $out == *"cleared the session records in $records"* ]] || fail "and uninstall says so, got: $out"
[[ $($HOOKS uninstall) != *cleared* ]] || fail "with no records there is nothing to say"
rm -rf "$records"
ok "the session records are deleted with the helper"

mkdir -p "$T/dotfiles"
echo '{ "model": "opus" }' >"$T/dotfiles/claude.json"
chmod 644 "$T/dotfiles/claude.json"
rm -f "$C"
ln -s ../dotfiles/claude.json "$C"
$HOOKS install claude >/dev/null
[[ -L $C && $(ours "$T/dotfiles/claude.json") == 11 ]] || fail "a linked settings file stays a link"
[[ $(/usr/bin/stat -f %Lp "$T/dotfiles/claude.json") == 644 ]] || fail "and the file keeps its mode"
$HOOKS uninstall claude >/dev/null
[[ $(jq -c . "$T/dotfiles/claude.json") == '{"model":"opus"}' ]] || fail "uninstall works through the link"
rm -f "$C"*
ln -s ../dotfiles/gone.json "$C"
if $HOOKS install claude >/dev/null 2>&1; then fail "a link to a missing file is refused"; fi
[[ -L $C ]] || fail "and left alone"
rm -f "$C" "$X"
ok "a linked file stays a link and keeps its mode"

# A path in someone else's command is not proof that Notched installed it.
mkdir -p "$T/cursor"
custom='test -x "$HOME/Library/Application Support/Notched/bin/notched-agent" && echo installed'
jq -n --arg c "$custom" '{hooks:{Stop:[{hooks:[{type:"command",command:$c}]}]}}' >"$C"
jq -n --arg c "$custom" '{version:1,hooks:{stop:[{command:$c}]}}' >"$U"
jq -n --arg c "$custom" '{notched:{Stop:[{type:"command",command:$c}]}}' >"$A"
before=$(cat "$C" "$U" "$A")
[[ $($HOOKS list claude cursor antigravity) != *$'\ton\t'* ]] || fail "list mistakes a custom command for our hook"
$HOOKS install claude cursor antigravity >/dev/null
[[ $(jq -r '.hooks.Stop[0].hooks[0].command' "$C") == "$custom" ]] || fail "install dropped the custom hook"
$HOOKS uninstall claude cursor antigravity >/dev/null
[[ $(cat "$C" "$U" "$A") == "$before" && ! -e $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] \
  || fail "custom commands survive and do not keep our helper installed"
ok "a custom command can mention the helper without becoming ours"

# Model a failed copy even when tests run as root. Earlier files must stay intact too.
mkdir -p "$T/no-backup"
cat >"$T/no-backup/cp" <<'SH'
#!/bin/bash
if [[ $2 == "$FAIL_COPY" ]]; then exit 1; fi
exec /bin/cp "$@"
SH
chmod +x "$T/no-backup/cp"
echo '{}' >"$X"
echo 'model = "x"' >"$G"
export NOTCHED_CODEX="$T/codex-program"
refuse_without_backup() {
  local action=$1 file=$2 before output
  before=$(shasum "$C" "$X" "$G")
  rm -f "$T/codex-asked"
  if output=$(PATH="$T/no-backup:$PATH" FAIL_COPY="$file" $HOOKS "$action" claude codex 2>&1); then
    fail "$action succeeded after a backup failed"
  fi
  [[ $output == *"Could not back up $file"* && $output != *"saved $file."* && $output != *"updated "* ]] \
    || fail "$action misreported a failed backup: $output"
  [[ ! -e $T/codex-asked && $(shasum "$C" "$X" "$G") == "$before" ]] || fail "$action changed a file without all backups"
}
refuse_without_backup install "$X"
refuse_without_backup install "$G"
[[ ! -e $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "failed backups must not install a helper"
$HOOKS install claude codex >/dev/null
refuse_without_backup uninstall "$X"
refuse_without_backup uninstall "$G"
[[ -x $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "failed backups must not remove the helper"
$HOOKS uninstall claude codex >/dev/null
export NOTCHED_CODEX=""
rm -f "$X" "$G"
ok "install and removal wait for every hook and Codex trust backup"

# A downloaded app's files carry com.apple.quarantine, and macOS can block a quarantined helper that
# an agent runs. The fake helper here is only copied while it has the flag, never run.
mkdir -p "$T/claude"
xattr -w com.apple.quarantine "0081;00000000;Safari;" "$NOTCHED_APP/Contents/Helpers/notched-agent"
$HOOKS install claude >/dev/null
[[ $(xattr "$NOTCHED_SUPPORT_DIR/bin/notched-agent") != *com.apple.quarantine* ]] \
  || fail "the installed helper carries the app's quarantine flag"
[[ -x $NOTCHED_SUPPORT_DIR/bin/notched-agent ]] || fail "the installed helper can be run"
cmp -s "$NOTCHED_APP/Contents/Helpers/notched-agent" "$NOTCHED_SUPPORT_DIR/bin/notched-agent" || fail "the installed helper is the app's"
xattr -d com.apple.quarantine "$NOTCHED_APP/Contents/Helpers/notched-agent"
$HOOKS uninstall claude >/dev/null
ok "the installed helper does not carry the app's quarantine flag"

# The hook commands, run the way each agent runs them (through sh).
run() { sh -c "$1" </dev/null 2>&1; }
claude=$(print claude | jq -r '.hooks.Stop[0].hooks[0].command')
codex=$(print codex | jq -r '.hooks.Stop[0].hooks[0].command')
agy=$(print antigravity | jq -r '.notched.Stop[0].command')
[[ -z $(run "$claude") ]] || fail "without the helper the Claude Code hook exits 0 silently"
[[ $(run "$codex") == "{}" && $(run "$agy") == "{}" ]] || fail "without the helper Codex and Antigravity hooks still print {}"
ok "without the helper every hook is a no-op"
mkdir -p "$HOME/Library/Application Support/Notched/bin"
cp "$NOTCHED_APP/Contents/Helpers/notched-agent" "$HOME/Library/Application Support/Notched/bin/"
run "$claude" >/dev/null; run "$codex" >/dev/null; run "$agy" >/dev/null
[[ $(cat "$T/helper-calls") == $'hook claude\nhook codex\nhook antigravity Stop' ]] \
  || fail "each hook runs the helper with its agent (and Antigravity's event), got: $(cat "$T/helper-calls")"
ok "each hook runs the helper with its agent's name"

echo "agent-hooks: $passed checks passed"

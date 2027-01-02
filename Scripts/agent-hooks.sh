#!/bin/bash
# Installs or removes the hooks that show coding agents in the notch: Claude Code, Codex, Cursor
# and Antigravity. Each agent reads hooks from its own file in your home folder, so they work the
# same in a terminal, in the agent's own app (ChatGPT, Cursor, Antigravity) and in T3 Code.
#
# Notched.app ships this script too and runs it for "Set Up Coding Agents…" in its right-click menu.
#
# Usage: Scripts/agent-hooks.sh list|print|install|uninstall [claude|codex|cursor|antigravity ...]
#   With no agent named, every agent whose config folder exists (~/.claude, ~/.codex, ~/.cursor, ~/.gemini).
#   list        prints one line per hooks file: the agent, "on" or "off", and the file, with tabs
#               between them; changes nothing. The app reads it.
#   print       prints each agent's hooks; changes nothing
#   install     copies the notched-agent helper to a stable path, merges the hooks into each agent's
#               file, and has Codex trust them. Running it again changes nothing.
#   uninstall   removes exactly the entries that run Notched/bin/notched-agent. Once no agent's file
#               uses the helper, it goes too, with the session records it wrote. Codex forgets that
#               it trusted them.
#
# Before changing a file it saves a copy beside it (<file>.notched-backup-<time>). Every other key
# and every other hook is kept. jq rewrites the file with two-space indentation. If one of the files
# cannot be read as JSON, none is changed.
#
# Overrides, for tests (the real files are never touched when these are set):
#   NOTCHED_CLAUDE_SETTINGS     (default ~/.claude/settings.json)
#   NOTCHED_CODEX_HOOKS         (default $CODEX_HOME/hooks.json, or ~/.codex/hooks.json)
#   NOTCHED_CURSOR_HOOKS        (default ~/.cursor/hooks.json)
#   NOTCHED_ANTIGRAVITY_HOOKS   (default ~/.gemini/config/hooks.json)
#   NOTCHED_T3_ANTIGRAVITY_DIR  (default ~/.t3/userdata/providers/antigravity)
#   NOTCHED_SUPPORT_DIR         helper's home (default ~/Library/Application Support/Notched)
#   NOTCHED_CODEX               the codex program to ask, or empty for none
#   NOTCHED_APP                 the app to copy the helper from (default /Applications/Notched.app)
set -euo pipefail

SUPPORT=${NOTCHED_SUPPORT_DIR:-$HOME/Library/Application Support/Notched}
APP=${NOTCHED_APP:-/Applications/Notched.app}
T3_ANTIGRAVITY=${NOTCHED_T3_ANTIGRAVITY_DIR:-$HOME/.t3/userdata/providers/antigravity}
JQ=$(command -v jq || echo /usr/bin/jq)
AGENTS=(claude codex cursor antigravity)

# Match the exact commands in the generated snippet, including the event for Antigravity. The guard
# makes every hook a no-op once the helper is deleted, and `exit 0` means a hook never fails.
# Codex and Antigravity read a hook's stdout as its answer, so without the helper they still get {}.
command_for() { # agent [event]
  local h='h="$HOME/Library/Application Support/Notched/bin/notched-agent"' args="hook $1${2:+ $2}"
  case $1 in
    codex|antigravity) echo "$h; if [ -x \"\$h\" ]; then \"\$h\" $args; else echo '{}'; fi; exit 0" ;;
    *) echo "$h; [ -x \"\$h\" ] && \"\$h\" $args; exit 0" ;;
  esac
}

# Every hooks file an agent reads. T3 Code runs `agy acp` with its own `--gemini-dir` per provider
# instance, so Antigravity hooks go there too whenever a provider folder exists.
files_for() {
  case $1 in
    claude) echo "${NOTCHED_CLAUDE_SETTINGS:-$HOME/.claude/settings.json}" ;;
    codex) echo "${NOTCHED_CODEX_HOOKS:-${CODEX_HOME:-$HOME/.codex}/hooks.json}" ;;
    cursor) echo "${NOTCHED_CURSOR_HOOKS:-$HOME/.cursor/hooks.json}" ;;
    antigravity)
      local main="${NOTCHED_ANTIGRAVITY_HOOKS:-$HOME/.gemini/config/hooks.json}"
      local home; home=$(dirname "$(dirname "$main")")
      local d found=0
      if [[ -d $home ]]; then
        echo "$main"
        found=1
      fi
      for d in "$T3_ANTIGRAVITY"/*/; do
        if [[ -d $d ]]; then
          echo "${d%/}/config/hooks.json"
          found=1
        fi
      done
      if [[ $found -eq 0 ]]; then echo "$main"; fi
      ;;
  esac
}

# Whether the agent's config folder exists on this Mac.
has_home() {
  case $1 in
    claude|codex|cursor) [[ -d $(dirname "$(files_for "$1")") ]] ;;
    antigravity)
      local main="${NOTCHED_ANTIGRAVITY_HOOKS:-$HOME/.gemini/config/hooks.json}"
      if [[ -d $(dirname "$(dirname "$main")") ]]; then return 0; fi
      local d
      for d in "$T3_ANTIGRAVITY"/*/; do
        if [[ -d $d ]]; then return 0; fi
      done
      return 1
      ;;
  esac
}

snippet() {
  case $1 in
    claude)
      "$JQ" -n --arg c "$(command_for claude)" '
        def entry(t): {type: "command", command: $c, timeout: t};
        def any_tool(t): [{matcher: "*", hooks: [entry(t)]}];
        def always: [{hooks: [entry(5)]}];
        {hooks: {
          UserPromptSubmit: always, PreToolUse: any_tool(120), PermissionRequest: any_tool(120),
          PostToolUse: any_tool(5), PostToolUseFailure: any_tool(5), Notification: always,
          SubagentStart: always, SubagentStop: always, Stop: always, StopFailure: always, SessionEnd: always
        }}' ;;
    codex)
      # Codex caps a SessionEnd hook at 3 s.
      "$JQ" -n --arg c "$(command_for codex)" '
        def entry(t): {type: "command", command: $c, timeout: t};
        def any_tool(t): [{matcher: "*", hooks: [entry(t)]}];
        def always: [{hooks: [entry(5)]}];
        {hooks: {
          UserPromptSubmit: always, PreToolUse: any_tool(5), PermissionRequest: any_tool(120),
          PostToolUse: any_tool(5), SubagentStart: always, SubagentStop: always, Stop: always, Interrupt: [{hooks: [entry(3)]}],
          SessionEnd: [{hooks: [entry(3)]}]
        }}' ;;
    cursor)
      "$JQ" -n --arg c "$(command_for cursor)" '
        def always: [{command: $c, timeout: 5}];
        {version: 1, hooks: {
          beforeSubmitPrompt: always, preToolUse: always, postToolUse: always,
          postToolUseFailure: always, subagentStart: always, subagentStop: always,
          stop: always, sessionEnd: always
        }}' ;;
    antigravity)
      # No PreToolUse: Antigravity reads its stdout as a permission decision.
      "$JQ" -n --arg pre "$(command_for antigravity PreInvocation)" \
               --arg post "$(command_for antigravity PostToolUse)" \
               --arg stop "$(command_for antigravity Stop)" '
        def entry(c): {type: "command", command: c, timeout: 5};
        {notched: {
          PreInvocation: [entry($pre)],
          PostToolUse: [{matcher: "*", hooks: [entry($post)]}],
          Stop: [entry($stop)]
        }}' ;;
  esac
}

# Without our entries. Cursor lists a command directly under its event, the others also nest commands
# in matcher groups, and Antigravity keeps ours in one named bundle. Only what this empties is
# dropped, so a hook added by hand stays, even inside one of our groups.
STRIP='
  (if $agent == "antigravity" then "notched" else "hooks" end) as $key
  | def clean($event):
      ($ours[$key][$event][0] | .command // .hooks[0].command) as $command
      | def ours: $command != null and (.command? // null) == $command;
        map(if ours then empty
            elif (.hooks? // null | type) == "array" and any(.hooks[]; ours) then
              .hooks |= map(select(ours | not)) | select(.hooks != [])
            else . end);
    .[$key] as $before
    | if ($before | type) == "object" then
        .[$key] |= with_entries(.key as $event | .value as $was
          | if ($was | type) == "array" and $ours[$key][$event] != null then
              .value |= clean($event) | select(.value != [] or $was == [])
            else . end)
        | if .[$key] == {} and $before != {} then
            del(.[$key]) | if $agent == "cursor" and . == {version: 1} then {} else . end
          else . end
      else . end'
ADD='
  (if $agent == "cursor" then {version: 1} + . else . end)
  | .[$key] = reduce ($ours[$key] | to_entries[]) as $e (.[$key] // {}; .[$e.key] = ((.[$e.key] // []) + $e.value))'

# The file as one JSON object; {} when it is missing or blank.
current() {
  if [[ ! -e $1 ]]; then echo '{}'; return; fi
  "$JQ" -s 'if length == 0 then {}
            elif length == 1 and (.[0] | type) == "object" then .[0]
            else error("not one JSON object") end' "$1"
}

# Copies the file beside itself and prints the copy's name.
back_up() {
  local stamp backup n=1
  stamp="$1.notched-backup-$(date +%Y%m%d-%H%M%S)"
  backup=$stamp
  # a second change within the second must not replace the first one's backup
  while [[ -e $backup || -L $backup ]]; do n=$((n + 1)); backup="$stamp-$n"; done
  if ! cp -p "$1" "$backup"; then
    echo "Could not back up $1. No settings were changed." >&2
    return 1
  fi
  echo "$backup"
}

# Replaces the file with $2 when they differ, after all backups have succeeded.
write_file() {
  local file=$1 next=$2 target=$1 mode=600
  if [[ ! -f $next ]]; then echo "unchanged: $file"; return; fi
  mkdir -p "$(dirname "$file")"
  if [[ -f $file ]]; then
    # a link into a dotfiles folder stays a link
    target=$(readlink -f "$file")
    mode=$(/usr/bin/stat -f %Lp "$target")
  fi
  chmod "$mode" "$next"
  mv "$next" "$target"
  echo "updated $file"
}

# Works out every file's next contents before anything is written, so one file that cannot be read
# stops the run with nothing changed. Sets `files`, whose new contents are $work/0, $work/1, …
plan() { # the jq filter
  local agent file
  files=()
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  for agent in ${chosen[@]+"${chosen[@]}"}; do
    while IFS= read -r file; do
      if [[ -L $file && ! -e $file ]]; then
        echo "$file is a link to a file that does not exist" >&2
        exit 1
      fi
      { current "$file" | "$JQ" --arg agent "$agent" --argjson ours "$(snippet "$agent")" "$1"; } \
        >"$work/${#files[@]}" 2>"$work/error" || {
          echo "$file cannot be changed: $(tail -1 "$work/error")" >&2
          exit 1
        }
      if cmp -s <(current "$file") "$work/${#files[@]}"; then rm "$work/${#files[@]}"; fi
      files+=("$file")
    done < <(files_for "$agent")
  done
}

# A later file (including Codex trust) can fail even if the first is writable.
# Finish the copies before replacing the helper or changing any agent settings.
prepare_backups() {
  local i file backup
  for ((i = 0; i < ${#files[@]}; i++)); do
    file=${files[i]}
    if [[ -f $work/$i && -f $file ]]; then
      backup=$(back_up "$file") || return 1
      echo "saved $backup"
    fi
  done
  config_backup=""
  change_trust=0
  if [[ " ${chosen[*]-} " == *" codex "* ]] &&
     { [[ $action == install ]] || { [[ -x $SUPPORT/bin/notched-agent ]] && has_ours codex "$(files_for codex)"; }; }; then
    change_trust=1
    config="$(dirname "$(files_for codex)")/config.toml"
    if [[ -f $config ]]; then config_backup=$(back_up "$config") || return 1; fi
  fi
}

write_plan() {
  local i
  for ((i = 0; i < ${#files[@]}; i++)); do write_file "${files[i]}" "$work/$i"; done
}

# Codex's own program, wherever it may be: an app is not told the PATH that a terminal has.
codex_programs() {
  local program
  if [[ -n ${NOTCHED_CODEX+set} ]]; then echo "$NOTCHED_CODEX"; return; fi
  command -v codex || true
  for program in /opt/homebrew/bin/codex /usr/local/bin/codex "$HOME"/{.local,.bun,.volta,.npm-global}/bin/codex \
    "$HOME"/.nvm/versions/node/*/bin/codex /Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex; do
    if [[ -x $program ]]; then echo "$program"; fi
  done
}

# Codex skips a hook until the user has trusted it. With `approve`, the helper has Codex trust the
# hooks that run our exact command and no others; with `forget` it takes that back. Codex writes its
# config.toml itself. Fails if no Codex on this Mac could do it.
codex_trust() { # approve|forget helper
  local program answer backup=$config_backup done=1
  if [[ -n ${NOTCHED_CODEX_HOOKS:-} ]]; then export CODEX_HOME; CODEX_HOME=$(dirname "$NOTCHED_CODEX_HOOKS"); fi
  while IFS= read -r program; do
    if [[ -z $program ]]; then continue; fi
    # the npm package is a script for the node beside it
    answer=$(PATH="$(dirname "$program"):$PATH" "$2" codex "$1" "$program" "$(command_for codex)" 2>/dev/null </dev/null) || continue
    if [[ $answer == approved || $answer == forgot ]]; then done=0; break; fi
  done < <(codex_programs)
  if [[ -n $backup ]] && cmp -s "$config" "$backup"; then
    rm -f "$backup"
  elif [[ -f $config ]]; then
    if [[ -n $backup ]]; then echo "saved $backup"; fi
    echo "updated $config"
  fi
  return $done
}

# Deletes the files the helper wrote, `<agent>-<session>.json` and any it had not finished, and
# nothing else in the folder. They hold excerpts of prompts and commands.
clear_records() {
  local found
  if [[ ! -d $SUPPORT/agents ]]; then return; fi
  found=$(/usr/bin/find -E "$SUPPORT/agents" -maxdepth 1 -type f \
    -regex '.*/\.?(claude|codex|cursor|antigravity)-[A-Za-z0-9_-]+\.json(\.[0-9]+\.tmp)?' -print -delete)
  if [[ -n $found ]]; then echo "cleared the session records in $SUPPORT/agents"; fi
}

# Listing and removal must agree, even for a command that only mentions the helper.
has_ours() { # agent file
  [[ -f $2 ]] && "$JQ" -e --arg agent "$1" --argjson ours "$(snippet "$1")" \
    '. as $original | '"$STRIP"' | . != $original' "$2" >/dev/null 2>&1
}

action=${1:-}
shift || true
if [[ $# -gt 0 ]]; then
  for agent in "$@"; do
    [[ " ${AGENTS[*]} " == *" $agent "* ]] || { echo "unknown agent: $agent (expected: ${AGENTS[*]})" >&2; exit 2; }
  done
  chosen=("$@")
else
  chosen=()
  for agent in "${AGENTS[@]}"; do
    if has_home "$agent"; then chosen+=("$agent"); fi
  done
fi

case $action in
  list)
    for agent in ${chosen[@]+"${chosen[@]}"}; do
      while IFS= read -r file; do
        if has_ours "$agent" "$file"; then state=on; else state=off; fi
        printf '%s\t%s\t%s\n' "$agent" "$state" "$file"
      done < <(files_for "$agent")
    done
    ;;
  print)
    for agent in ${chosen[@]+"${chosen[@]}"}; do
      while IFS= read -r file; do echo "# $agent: $file"; done < <(files_for "$agent")
      snippet "$agent"
    done
    ;;
  install)
    helper="$APP/Contents/Helpers/notched-agent"
    [[ -x $helper ]] || { echo "no helper at $helper; install Notched first (Scripts/verify.sh)" >&2; exit 1; }
    [[ ${#chosen[@]} -gt 0 ]] || { echo "no agent found: none of ~/.claude, ~/.codex, ~/.cursor, ~/.gemini exists" >&2; exit 1; }
    plan "$STRIP | $ADD"
    prepare_backups
    mkdir -p "$SUPPORT/bin"
    # not cp: it copies a downloaded app's quarantine flag too, even with -X
    cat "$helper" >"$SUPPORT/bin/.notched-agent.new"
    chmod 755 "$SUPPORT/bin/.notched-agent.new"
    mv "$SUPPORT/bin/.notched-agent.new" "$SUPPORT/bin/notched-agent"
    echo "installed $SUPPORT/bin/notched-agent"
    write_plan
    if [[ $change_trust -eq 1 ]]; then
      if codex_trust approve "$helper"; then
        echo "approved the hooks in Codex"
      else
        echo "Codex runs a new hook only after you trust it: start codex, type /hooks, and trust the Notched entries."
      fi
    fi
    ;;
  uninstall)
    plan "$STRIP"
    prepare_backups
    # while Codex still lists the hooks. What it keeps otherwise trusts only that same command
    if [[ $change_trust -eq 1 ]]; then codex_trust forget "$SUPPORT/bin/notched-agent" || true; fi
    write_plan
    still_used=0
    for agent in "${AGENTS[@]}"; do
      while IFS= read -r file; do
        if has_ours "$agent" "$file"; then still_used=1; fi
      done < <(files_for "$agent")
    done
    if [[ $still_used -eq 0 ]]; then
      rm -f "$SUPPORT/bin/notched-agent"
      echo "removed $SUPPORT/bin/notched-agent"
      clear_records
    fi
    ;;
  *)
    echo "usage: $0 list|print|install|uninstall [${AGENTS[*]// /|}]" >&2
    exit 2
    ;;
esac

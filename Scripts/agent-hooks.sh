#!/bin/bash
# Installs or removes the hooks that show coding agents in the notch: Claude Code, Codex, Cursor
# and Antigravity. Each agent reads hooks from its own file in your home folder, so they work the
# same in a terminal, in the agent's own app (ChatGPT, Cursor, Antigravity) and in T3 Code.
#
# Usage: Scripts/agent-hooks.sh print|install|uninstall [claude|codex|cursor|antigravity ...]
#   With no agent named, every agent whose config folder exists (~/.claude, ~/.codex, ~/.cursor, ~/.gemini).
#   print       prints each agent's hooks; changes nothing
#   install     copies the notched-agent helper to a stable path, then merges the hooks into each
#               agent's file. Running it again changes nothing.
#   uninstall   removes exactly the entries that run Notched/bin/notched-agent, and the helper once
#               no agent's file uses it.
#
# Before changing a file it saves a copy beside it (<file>.notched-backup-<time>). Every other key
# and every other hook is kept. jq rewrites the file with two-space indentation.
#
# Overrides, for tests (the real files are never touched when these are set):
#   NOTCHED_CLAUDE_SETTINGS     (default ~/.claude/settings.json)
#   NOTCHED_CODEX_HOOKS         (default $CODEX_HOME/hooks.json, or ~/.codex/hooks.json)
#   NOTCHED_CURSOR_HOOKS        (default ~/.cursor/hooks.json)
#   NOTCHED_ANTIGRAVITY_HOOKS   (default ~/.gemini/config/hooks.json)
#   NOTCHED_T3_ANTIGRAVITY_DIR  (default ~/.t3/userdata/providers/antigravity)
#   NOTCHED_SUPPORT_DIR         helper's home (default ~/Library/Application Support/Notched)
#   NOTCHED_APP                 the app to copy the helper from (default /Applications/Notched.app)
set -euo pipefail

SUPPORT=${NOTCHED_SUPPORT_DIR:-$HOME/Library/Application Support/Notched}
APP=${NOTCHED_APP:-/Applications/Notched.app}
T3_ANTIGRAVITY=${NOTCHED_T3_ANTIGRAVITY_DIR:-$HOME/.t3/userdata/providers/antigravity}
JQ=$(command -v jq || echo /usr/bin/jq)
AGENTS=(claude codex cursor antigravity)

# The command path is the marker: install and uninstall recognise our entries by it. The guard
# makes every hook a no-op once the helper is deleted, and `exit 0` means a hook never fails.
# Codex and Antigravity read a hook's stdout as its answer, so without the helper they still get {}.
MARKER='Notched/bin/notched-agent'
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
        def entry: {type: "command", command: $c, timeout: 5};
        def any_tool: [{matcher: "*", hooks: [entry]}];
        def always: [{hooks: [entry]}];
        {hooks: {
          UserPromptSubmit: always, PreToolUse: any_tool, PermissionRequest: any_tool,
          PostToolUse: any_tool, PostToolUseFailure: any_tool, Notification: always,
          SubagentStart: always, SubagentStop: always, Stop: always, StopFailure: always, SessionEnd: always
        }}' ;;
    codex)
      # Codex caps a SessionEnd hook at 3 s.
      "$JQ" -n --arg c "$(command_for codex)" '
        def entry(t): {type: "command", command: $c, timeout: t};
        def any_tool: [{matcher: "*", hooks: [entry(5)]}];
        def always: [{hooks: [entry(5)]}];
        {hooks: {
          UserPromptSubmit: always, PreToolUse: any_tool, PermissionRequest: any_tool,
          PostToolUse: any_tool, SubagentStart: always, SubagentStop: always, Stop: always, Interrupt: [{hooks: [entry(3)]}],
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

# The file without our entries. Claude Code and Codex nest commands in matcher groups, Cursor lists
# them directly, and Antigravity keeps ours under one named bundle. Empty events, and an empty hooks
# object, are dropped.
strip_filter() {
  case $1 in
    claude|codex) echo '
      def ours: any(.hooks[]?; (.command? // "") | contains($marker));
      if has("hooks") then
        .hooks |= (with_entries(.value |= map(select(ours | not))) | with_entries(select(.value | length > 0)))
        | if .hooks == {} then del(.hooks) else . end
      else . end' ;;
    cursor) echo '
      if has("hooks") then
        .hooks |= (with_entries(.value |= map(select((.command? // "") | contains($marker) | not)))
                   | with_entries(select(.value | length > 0)))
        | if .hooks == {} then del(.hooks) else . end
      else . end
      | if . == {version: 1} then {} else . end' ;;
    antigravity) echo 'del(.notched)' ;;
  esac
}

add_filter() {
  case $1 in
    claude|codex) echo '.hooks = reduce ($ours.hooks | to_entries[]) as $e (.hooks // {}; .[$e.key] = ((.[$e.key] // []) + $e.value))' ;;
    cursor) echo '{version: (.version // 1)} + . | .hooks = reduce ($ours.hooks | to_entries[]) as $e (.hooks // {}; .[$e.key] = ((.[$e.key] // []) + $e.value))' ;;
    antigravity) echo '. + $ours' ;;
  esac
}

current() {
  if [[ -s $1 ]]; then "$JQ" . "$1"; else echo '{}'; fi
}

# Writes stdin to the file only when it differs, saving a backup first.
write_file() {
  local file=$1 next; next=$(mktemp)
  cat >"$next"
  if { [[ -f $file ]] && cmp -s <("$JQ" . "$file") "$next"; } \
     || { [[ ! -f $file ]] && [[ $("$JQ" -c . "$next") == '{}' ]]; }; then
    rm -f "$next"; echo "unchanged: $file"; return
  fi
  mkdir -p "$(dirname "$file")"
  if [[ -f $file ]]; then
    local backup; backup="$file.notched-backup-$(date +%Y%m%d-%H%M%S)"
    cp -p "$file" "$backup"
    echo "saved $backup"
    diff -u "$backup" "$next" || true
  fi
  chmod 600 "$next"
  mv "$next" "$file"
  echo "updated $file"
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
  print)
    for agent in "${chosen[@]}"; do
      while IFS= read -r file; do echo "# $agent: $file"; done < <(files_for "$agent")
      snippet "$agent"
    done
    ;;
  install)
    helper="$APP/Contents/Helpers/notched-agent"
    [[ -x $helper ]] || { echo "no helper at $helper; install Notched first (Scripts/verify.sh)" >&2; exit 1; }
    [[ ${#chosen[@]} -gt 0 ]] || { echo "no agent found: none of ~/.claude, ~/.codex, ~/.cursor, ~/.gemini exists" >&2; exit 1; }
    mkdir -p "$SUPPORT/bin"
    # not cp: it copies a downloaded app's quarantine flag too, even with -X
    cat "$helper" >"$SUPPORT/bin/.notched-agent.new"
    chmod 755 "$SUPPORT/bin/.notched-agent.new"
    mv "$SUPPORT/bin/.notched-agent.new" "$SUPPORT/bin/notched-agent"
    echo "installed $SUPPORT/bin/notched-agent"
    for agent in "${chosen[@]}"; do
      while IFS= read -r file; do
        current "$file" | "$JQ" --arg marker "$MARKER" --argjson ours "$(snippet "$agent")" \
          "$(strip_filter "$agent") | $(add_filter "$agent")" | write_file "$file"
      done < <(files_for "$agent")
    done
    if [[ " ${chosen[*]} " == *" codex "* ]]; then
      echo "Codex runs a new hook only after you trust it: start codex, type /hooks, and trust the Notched entries."
    fi
    ;;
  uninstall)
    for agent in "${chosen[@]}"; do
      while IFS= read -r file; do
        current "$file" | "$JQ" --arg marker "$MARKER" "$(strip_filter "$agent")" | write_file "$file"
      done < <(files_for "$agent")
    done
    still_used=0
    for agent in "${AGENTS[@]}"; do
      while IFS= read -r file; do
        [[ -f $file ]] && grep -q "$MARKER" "$file" && still_used=1
      done < <(files_for "$agent")
    done
    if [[ $still_used -eq 0 ]]; then
      rm -f "$SUPPORT/bin/notched-agent"
      echo "removed $SUPPORT/bin/notched-agent"
    fi
    ;;
  *)
    echo "usage: $0 print|install|uninstall [${AGENTS[*]// /|}]" >&2
    exit 2
    ;;
esac

#!/bin/bash
# Runs one short real turn, with one subagent, in each installed agent (claude, codex, agy, cursor-agent) with the hooks
# that Scripts/agent-hooks.sh would install, pointed at the built helper and a temporary inbox, and
# checks the records each agent's hooks leave behind. It spends a few model tokens per agent.
#
# It never touches the user's hook files or trust settings: Claude Code gets the hooks through
# --settings, Codex through a temporary CODEX_HOME that links to the existing login, and Antigravity
# and Cursor through hooks in a temporary project. An agent that is missing or not logged in is
# reported as skip.
#
# Usage: Scripts/agent-hooks-live.sh [path to notched-agent]   (default: the Debug build)
set -uo pipefail
cd "$(dirname "$0")/.."

HELPER=${1:-$PWD/.build/xcode/Build/Products/Debug/Notched.app/Contents/Helpers/notched-agent}
[[ -x $HELPER ]] || { echo "no helper at $HELPER; run Scripts/verify.sh first" >&2; exit 1; }
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
PROMPT="Use one subagent to run the shell command: echo hi . Wait for it to finish, then reply with the single word OK."
passed=0 failed=0 skipped=0
ok() { echo "ok   $1"; passed=$((passed + 1)); }
bad() { echo "FAIL $1"; failed=$((failed + 1)); }
skip() { echo "skip $1"; skipped=$((skipped + 1)); }

# The installer's hooks for one agent, each command swapped for the built helper and this run's inbox.
hooks_for() { # agent inbox
  Scripts/agent-hooks.sh print "$1" | grep -v '^#' | jq --arg helper "$HELPER" --arg inbox "$2" '
    walk(if type == "object" and has("command") then
      .command = ("NOTCHED_AGENT_INBOX=\($inbox | @sh) \($helper | @sh) " + (.command | capture("(?<a>hook [a-z]+( [A-Za-z]+)?)").a))
    else . end)'
}

project() { # agent
  local p="$T/$1/project"; mkdir -p "$p" "$T/$1/inbox"; git -C "$p" init -q; echo "$p"
}

# The session's record, checked for agent, status and folder, and its subagents' records.
check() { # agent project label
  local inbox="$T/$1/inbox" sessions subagents
  sessions=$(jq -r 'select(.parent == null) | input_filename' "$inbox"/"$1"-*.json 2>/dev/null)
  if [[ $(echo "$sessions" | grep -c .) -ne 1 ]]; then bad "$3: expected one $1 session, found: $(ls "$inbox")"; return; fi
  local status cwd tool id
  status=$(jq -r .status "$sessions"); cwd=$(jq -r .cwd "$sessions"); tool=$(jq -r .tool "$sessions")
  id=$(jq -r .session "$sessions")
  [[ $tool == "$1" && $status == done && $cwd == "$2" ]] \
    && ok "$3: the turn ends as done, for $(basename "$cwd"), pid $(jq -r .pid "$sessions")" \
    || bad "$3: got tool=$tool status=$status cwd=$cwd"
  subagents=$(jq -r --arg id "$id" 'select(.parent == $id) | .status' "$inbox"/"$1"-*.json)
  [[ -n $subagents && -z $(echo "$subagents" | grep -v '^done$') ]] \
    && ok "$3: its subagent is filed under the session, and ends as done" \
    || bad "$3: expected finished subagents of $id, got: ${subagents:-none}"
}

if command -v claude >/dev/null; then
  p=$(project claude)
  hooks_for claude "$T/claude/inbox" >"$T/claude/settings.json"
  (cd "$p" && env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION \
     -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN \
     timeout 180 claude -p "$PROMPT" --settings "$T/claude/settings.json" --model haiku --allowedTools "Bash(echo:*)" Agent \
     </dev/null >"$T/claude/out" 2>&1) || bad "claude exited non-zero: $(tail -c 300 "$T/claude/out")"
  check claude "$p" "Claude Code"
else skip "Claude Code: claude is not installed"; fi

if command -v codex >/dev/null && [[ -f ${CODEX_HOME:-$HOME/.codex}/auth.json ]]; then
  p=$(project codex)
  mkdir -p "$T/codex/home"
  ln -s "${CODEX_HOME:-$HOME/.codex}/auth.json" "$T/codex/home/auth.json"
  hooks_for codex "$T/codex/inbox" >"$T/codex/home/hooks.json"
  # trusted as the installer does it, in place of --dangerously-bypass-hook-trust
  command=$(jq -r '.hooks.Stop[0].hooks[0].command' "$T/codex/home/hooks.json")
  [[ $(CODEX_HOME="$T/codex/home" "$HELPER" codex approve "$(command -v codex)" "$command" 2>&1) == approved ]] \
    && ok "Codex: it trusts the hooks when the helper asks" || bad "Codex: the helper could not have the hooks trusted"
  (cd "$p" && CODEX_HOME="$T/codex/home" timeout 180 codex exec --skip-git-repo-check \
     -s read-only "$PROMPT" </dev/null >"$T/codex/out" 2>&1) || bad "codex exited non-zero: $(tail -c 300 "$T/codex/out")"
  check codex "$p" "Codex"
  grep -q "hook: Stop Completed" "$T/codex/out" && ok "Codex: the Stop hook completed (the {} reply was accepted)" \
    || bad "Codex: the Stop hook did not complete: $(grep 'hook:' "$T/codex/out" | tail -3)"
else skip "Codex: codex is not installed or not logged in"; fi

if command -v agy >/dev/null; then
  p=$(project antigravity)
  mkdir -p "$p/.agents"
  hooks_for antigravity "$T/antigravity/inbox" >"$p/.agents/hooks.json"
  (cd "$p" && timeout 180 agy -p "$PROMPT" </dev/null >"$T/antigravity/out" 2>&1) \
    || bad "agy exited non-zero: $(tail -c 300 "$T/antigravity/out")"
  check antigravity "$p" "Antigravity"
else skip "Antigravity: agy is not installed"; fi

CURSOR=$(command -v cursor-agent || echo "$HOME/.local/bin/cursor-agent")
if [[ -x $CURSOR ]] && ! "$CURSOR" status 2>&1 | grep -qi "not logged in"; then
  p=$(project cursor)
  mkdir -p "$p/.cursor"
  hooks_for cursor "$T/cursor/inbox" >"$p/.cursor/hooks.json"
  (cd "$p" && timeout 180 "$CURSOR" -p --output-format text "$PROMPT" </dev/null >"$T/cursor/out" 2>&1) \
    || bad "cursor-agent exited non-zero: $(tail -c 300 "$T/cursor/out")"
  check cursor "$p" "Cursor"
else skip "Cursor: cursor-agent is not installed or not logged in (cursor-agent login)"; fi

echo "RESULT pass=$passed fail=$failed skip=$skipped"
[[ $failed -eq 0 ]]

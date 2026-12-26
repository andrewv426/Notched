#!/bin/bash
# Searches every order of events around T3 Code's chats and agents with the shipped agent code, and checks
# what the Agents page lists after each one (Packages/NotchedKit/Tests/NotchedCoreTests/LineageModelTests.swift).
# Under a minute, optimized; it builds in its own folder and leaves the debug build alone.
#   --mutants   also break the code in the ways listed below, and fail unless the search notices each one
set -euo pipefail
cd "$(dirname "$0")/.."

export NOTCHED_LINEAGE_MODEL=full
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# Runs the search of the package at $1 and leaves its output in $2. One that hangs is stopped.
search() {
  local options=(-c release -Xswiftc -enable-testing --package-path "$1" --scratch-path "$1/.build/lineage")
  swift build --build-tests "${options[@]}" >"$2" 2>&1 || return 2
  perl -e 'alarm 120; exec @ARGV' swift test --skip-build "${options[@]}" --filter LineageModel >"$2" 2>&1
}

if ! search Packages/NotchedKit "$WORK/log"; then
  sed -n '/recorded an issue/,/^[✘✔◇]/p' "$WORK/log" | grep -v "^[✘✔◇]" | grep . || grep "error:" "$WORK/log" || tail -5 "$WORK/log"
  echo "lineage: FAILED"; exit 1
fi
grep "lineage model:" "$WORK/log"
echo "lineage: every situation holds"
[[ ${1:-} == --mutants ]] || exit 0

# name ~ file ~ the code ~ what it becomes. The code must occur exactly once, so no mutant goes stale unseen.
cat >"$WORK/mutants" <<'MUTANTS'
hooks alone, as before T3 Code's rows were read~T3Lineage~public func merged(into heard: [AgentSession], wallNow: Double, now: Instant) -> [AgentSession] {~public func merged(into heard: [AgentSession], wallNow: Double, now: Instant) -> [AgentSession] { if wallNow > 0 { return heard }
a finished agent leaves with its process~T3Lineage~where speakers[thread.id] == nil {~where speakers[thread.id] == nil && !thread.status.isFinished {
a chat is named after its shell's folder~T3Lineage~s.project = top.project ?? s.project~_ = top.project
an agent the chat moved on from still speaks~T3Lineage~, thread.sessions.last == session.id else~ else
T3 Code's later report is ignored~T3Lineage~guard own.since > session.lastHeard,~guard own.since < session.lastHeard,
clearing takes agents off the list~AgentBoard~($0.owner != nil || notice($0) != .cleared)~notice($0) != .cleared
a cleared chat hides its agents at work~AgentBoard~(notice(s) != .cleared || subagents(of: s).contains { !$0.status.isFinished })~notice(s) != .cleared
a finished chat is not listed~T3Lineage~if let speaker = speakers[top.id] {~if let speaker = speakers[top.id], !speaker.status.isFinished {
MUTANTS

mutant() {
  local name file code broken why dir="$WORK/$1"
  IFS='~' read -r name file code broken < <(sed -n "$1p" "$WORK/mutants")
  mkdir -p "$dir"
  cp -R Packages/NotchedKit/{Package.swift,Sources,Tests} "$dir/"
  CODE="$code" BROKEN="$broken" perl -0pi -e '
    $n = () = /\Q$ENV{CODE}\E/g; $n == 1 or die "occurs $n times: $ENV{CODE}\n"; s/\Q$ENV{CODE}\E/$ENV{BROKEN}/' \
    "$dir/Sources/NotchedCore/Agents/$file.swift" || return 1
  if search "$dir" "$dir/log"; then echo "MISSED  $name"; return 1; fi
  why=$(grep -m1 -B1 "^ *1\. " "$dir/log" | head -1) || { echo "BROKEN  $name: $(grep -m1 error "$dir/log")"; return 1; }
  echo "caught  $name: ${why#↳ }"
}

# three at a time, so the Mac stays usable
export -f mutant search; export WORK
seq "$(wc -l <"$WORK/mutants")" | xargs -P 3 -I{} bash -c 'mutant {}' || { echo "lineage: the search misses a break"; exit 1; }
echo "lineage: every break is noticed"

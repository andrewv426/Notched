---
name: verify-agent-lineage
description: Check that the Agents page lists every T3 Code chat once, under its project's name, with every agent it started. Use when a change touches T3Lineage, T3Store, AgentBoard, AgentRecord.isGarbage, HookMapping or AgentInbox.scan, when T3 Code updates, or when an agent is missing, doubled or misnamed in the notch.
---

# Verify the agent lineage

**Property.** Whatever order things happen in, a T3 Code chat with an agent at work is listed as exactly one row, named by its project, with every agent T3 Code lists under it listed once below it. A chat whose agent is still there stays listed after its turn, and one that is over and gone leaves.

**Harm when it breaks.** The user cannot find their chat or its agents in the notch. It went wrong three times (PR #27) while every unit test passed, because each test held one order of events that someone had thought of.

## Does my change need this?

Yes if this prints anything:

```bash
git diff --stat $(sed -n 's/^Sync commit: `\([^`]*\)`.*/\1/p' .claude/skills/verify-agent-lineage/SKILL.md) -- \
  Packages/NotchedKit/Sources/NotchedCore/Agents App/Agents/AgentInbox.swift
```

| Covered code | What the search does with it |
|---|---|
| `T3Lineage.merged` | runs it at every scan |
| `AgentBoard.replace`, `dismiss`, `activate`, `clearFinished`, `visible`, `groups` | runs them; the properties read the page from here |
| `HookInput.parse`, `HookMapping.writes` | runs them on real Claude Code hook payloads |
| `AgentRecord.isGarbage`, `AgentSession.init` | runs them at every scan |
| `AgentInbox.scan` | **modelled** by `World.scan()`: collect garbage, merge, replace the board |
| T3 Code's rows and the process table | **modelled** by `World.lineage` and `World.Agent.running` |

`T3Store`'s SQL is not in the search. `T3StoreReading` in `T3LineageTests.swift` checks it on a small database.

Sync commit: `d7044b5`. The search described the code at this commit. Move it forward only after you have compared `World` with the code at the new commit and the script passes.

## Run it

```bash
Scripts/verify-lineage.sh             # every situation, under a minute
Scripts/verify-lineage.sh --mutants   # also breaks the code in eight ways; each must be noticed. Two minutes
```

It needs only the Swift toolchain. `swift test` runs a two-thread part of it every time. No verifier runs on Swift, so this is an exhaustive search over the shipped functions in `Packages/NotchedKit/Tests/NotchedCoreTests/LineageModelTests.swift`, not a model in another language.

## Read a failure

A violation is one sentence and the shortest list of steps that leads to it:

```
the chat is called FlotionKit
  1. T3 Code starts turn 1 of chat
  2. the agent of chat starts
  3. chat reports its prompt
  4. chat moves to another folder and asks for permission
```

Decide which side is wrong before you change either:

- **A real bug** if each step can happen on a Mac. Step through `T3Lineage.merged` with those rows and records, fix the code, and add the case to `T3LineageTests.swift`.
- **A modelling error** if a step cannot happen, or if the property asks for something no source on the Mac knows. Fix `World.steps()` or `World.violation()` and say in the PR which fact made it wrong. Never drop a property to get a pass.
- `the world shrank` means a step stopped happening, so a pass would be empty. Look at the conditions in `World.steps()`.

With `--mutants`, `MISSED` means the search no longer notices that break. `occurs 0 times` means the code moved: update the line in the script's table.

## Change it with the code

- A new thing that can happen (a hook, a user action): add a step to `World.steps()`.
- A new field that changes what is listed: add it to `World.key`, or situations that differ only in it count as one.
- A new rule for the page: state it in `World.violation()` from the world, never by calling `merged`, and add a mutant that breaks it.

## What a pass does not say

- **Bounds.** A chat, an agent it starts and an agent that one starts; two turns of the chat, one of each agent. With clicks, clears and lagging reads: the chat and one agent. Permission prompts are left out of the world that has both those and a switch of agents.
- **Assumption.** T3 Code files an agent's session id before that agent's first hook runs. This held in every session looked at on T3 Code 0.1.18.
- **Outside.** The SQL, the timing of file watches and the 5-second re-read, SwiftUI, subagents Antigravity starts itself, and any later T3 Code schema. After a T3 Code update, open a chat that has agents and compare the notch with T3 Code's Lineage panel.

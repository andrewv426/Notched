# Coding agents

Notched learns what each agent is doing from the agent's own hooks. Each agent reads its hooks from a file in your home folder, so they work wherever the agent runs: in a terminal, in its own app, or in T3 Code.

| Agent | Where it runs | Hooks file |
|---|---|---|
| Claude Code | `claude`, T3 Code | `~/.claude/settings.json` |
| Codex | `codex`, the ChatGPT app, T3 Code | `~/.codex/hooks.json` |
| Cursor | the Cursor editor, `cursor-agent`, T3 Code | `~/.cursor/hooks.json` |
| Antigravity | the Antigravity editor, `agy`, T3 Code | `~/.gemini/config/hooks.json`, `~/.t3/userdata/providers/antigravity/*/config/hooks.json` |

## Adding the hooks

### From the menu

Right-click the open notch and choose `Set Up Coding Agents…`, then `Add Hooks`. `Remove Hooks` in the same dialog takes them out again and deletes the saved session records.

On first launch you can also choose **Connect** during the tour. Both options ask Codex’s app server to trust only the exact Notched hook commands in your user settings. Codex records this in `~/.codex/config.toml`. If automatic setup is unavailable, start `codex`, type `/hooks` and trust the Notched entries. Restart agents that were already running.

### From a terminal

The same script is in the app, at `/Applications/Notched.app/Contents/Resources/agent-hooks.sh`, and in this repository:

```bash
Scripts/agent-hooks.sh print       # show the hooks; changes nothing
Scripts/agent-hooks.sh install     # copy the helper and add the hooks for every agent you have
Scripts/agent-hooks.sh uninstall   # remove exactly those hooks; with the last one, the helper and its records
```

- Name agents to limit it, as in `Scripts/agent-hooks.sh install codex cursor`. With none named, it covers every agent whose folder exists (`~/.claude`, `~/.codex`, `~/.cursor`, `~/.gemini`).
- `install` needs Notched in `/Applications`. It copies the helper from there to `~/Library/Application Support/Notched/bin/notched-agent`.
- Set `CODEX_HOME` and the script uses that folder's `hooks.json`. An app does not see variables set in your shell, so with a custom `CODEX_HOME`, run the script from a terminal.

### What changes in your files

- Setup matches the generated command for each agent and event. Custom commands that mention the helper path are preserved.
- A file that changes is first copied beside itself as `<file>.notched-backup-<time>`, with `-2` and so on added if that name is taken. Hook files are written as JSON with two-space indentation. Backups can contain sensitive settings.
- If a hook file cannot be parsed or a required backup fails, setup stops before changing settings.
- Running `install` twice changes nothing.
- Each hook has a time limit of 5 seconds or less and always exits 0. If the helper is missing, the hook does nothing.
- When Notched starts, it replaces an installed helper that differs from its own copy. It never installs one from scratch.

If you installed the hooks before subagents were listed, run `install` again with the new app, and follow any prompt about Codex trust. Until then subagents show as before.

### Without the app

The hooks run a copy of the helper in Notched's data folder, so they keep writing records after you delete the app, and a record whose agent never reports an end stays. Remove the hooks and the helper from a copy of this repository:

```bash
git clone https://github.com/andrewv426/Notched.git
Notched/Scripts/agent-hooks.sh uninstall
```

Then delete `~/Library/Application Support/Notched`. If you delete only that folder, the hooks stay in your files but do nothing.

## What each agent can show

| Agent | Working | Needs permission | Has a question | Done | Failed |
|---|---|---|---|---|---|
| Claude Code | yes | yes | yes, also a plan to review | yes | yes |
| Codex | yes | yes | no | yes | no |
| Cursor | yes | no | no | yes | yes |
| Antigravity | yes | no | no | yes | yes |

- Codex has no hook for a failed turn. One shows as failed only when T3 Code reports it.
- Cursor has no hook for a permission prompt, so a Cursor agent waiting on you reads as working.
- Antigravity has no hook for a permission prompt or for the session ending, so a closed session leaves when its process exits.

## Rows

A row shows the agent's mark, the project (the repository, also from inside a worktree), the Git branch when available, and what the agent says it is doing, asking or has done. Click it to bring that agent's app forward.

Claude Code and Codex report the last message of a turn, so a finished row opens with the outcome. Cursor and Antigravity do not, so theirs shows your prompt.

Where the agent waits for an answer, the row takes it:

- **Permission:** Allow, or Deny with an optional note on what to do instead. Claude Code and Codex.
- **Plan:** Approve, or Revise with what to change. Claude Code.
- **Question:** Reply shows the whole question and its choices. Click one, or write your own. Several questions come one after another and are sent together. Claude Code.

An agent waits up to two minutes for Notched, then asks in its own app.

Opening the notch clears nothing:

- A finished turn stays until you clear it: the × on its row, Clear on the Completed group, or a click on the row.
- The × on a waiting agent stops it pulsing in the closed notch, but keeps its row until it moves on.
- A session whose agent is gone (its process exited, or the agent ended the session) leaves at once, whatever its status.
- A session with no recorded process leaves after six hours without a report.

## Subagents

A session with subagents shows how many it has beside a branch icon, orange when one needs you. Click the count to unfold them. One that needs you shows even while they are folded.

They come from what each agent's hooks report:

| Agent | Shows | Named by |
|---|---|---|
| Claude Code | working, needs permission, done | its type, then its task once the launch is reported |
| Codex | working, needs permission, done | no name |
| Antigravity | working, done | no name |
| Cursor | working, done, failed | its task, else its type |

- Cursor's row follows its hook schema and has not been run against a signed-in Cursor.
- A subagent stopped with Esc may send no stop event, and then reads as working until its session ends.

## T3 Code

Agent hooks work in T3 Code without database access. To group delegated work under the chat that started it, right-click the open notch, choose **Show T3 Code Threads** and confirm. This is off by default, even after Connect. Turning it off clears the thread details and stops further reads. Removing hooks and turning off thread access are separate actions.

- A chat lists every agent it started, by title, as T3 Code's Lineage panel does, finished ones included.
- When enabled, Notched opens `~/.t3/userdata/statev2.sqlite` read-only while T3 Code runs. Notched reads chat titles, project folders, agent session IDs, statuses and times, and `server-runtime.json` beside the database to see whether T3 Code runs. An active delegation can appear even when no hook is installed.
- Subagents that Antigravity starts itself are left to its hooks.
- If a T3 Code update changes the database, agents are listed from their hooks alone.

## What a record holds

Each hook runs `notched-agent`, which writes one JSON file per session and per subagent to `~/Library/Application Support/Notched/agents`. The folder has mode 0700 and each file 0600.

| Field | Holds |
|---|---|
| `v` | the format's version |
| `tool`, `session`, `parent` | the agent, its session ID, and the parent session of a subagent |
| `cwd` | the full path of the folder the agent works in |
| `project`, `branch` | the repository and branch when the helper can read them |
| `status`, `since`, `updated`, `ended` | the status, when it began, the last report, and whether the session ended |
| `toolName` | the tool it last used, such as `Bash` |
| `pid`, `pidStart`, `host` | the agent's process, when it started, and the bundle ID of the app it runs in |
| `promptPreview` | the start of your last prompt |
| `toolDetail` | the start of a command, or a file's name without its folder |
| `name` | a subagent's type or task |
| `brief` | what a command is for, a plan's title and opening, the question, or the opening of the last message of a finished turn |
| `questions` | the questions an agent asks, with their suggested answers |
| `replyToken` | set while an agent waits for an answer from Notched |

`promptPreview`, `toolDetail` and `name` hold at most 120 characters each, and `brief` 160, or 400 for a question. An answer's explanation holds 200. The helper is given the agent's whole hook event and drops the rest of it.

Before it saves them, the helper replaces what looks like a password or a key with `…`: the value in `API_TOKEN=abc`, `--password abc`, `"password": "abc"`, `Authorization: Bearer abc`, `curl -u me:abc` and `postgres://me:abc@host`, and keys with a well-known start such as `ghp_`. Other forms are saved as they are, such as `mysql -pabc` or a password in a sentence.

The helper deletes a session's record when the agent reports that the session ended. Notched deletes the rest, but only while it runs: a record whose agent's process has exited, and one with no process ID after six hours without a report. What was left while Notched was closed goes the next time it starts.

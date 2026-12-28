<img src="docs/icon.png" width="96" alt="The Notched icon: a dial whose twelve o'clock is the MacBook notch">

# Notched

A macOS app that turns the MacBook notch into a focus timer and shows which coding agents are working and which need you.

<!-- VIDEO GOES HERE: the launch video, above the picture. -->

<img src="docs/images/timer.png" width="600" alt="The open notch: a 15 minute focus timer with a tape of minutes to drag">

## What it does

- **Timer.** Click the notch, drag to set 1 to 180 minutes, press play. The closed notch shows the time left.
- **Coding agents.** Claude Code, Codex, Cursor and Antigravity sessions, with project, branch and latest step. Click one to bring its app forward.
- **Music.** See and control what plays in Spotify, Music or a browser tab.
- **Your Mac.** CPU, memory, power, storage and network, and the apps using them.

On a screen without a notch it is a small pill. The [guide](docs/guide.md) covers every page.

| Agents | Status |
|---|---|
| <img src="docs/images/agents.png" width="400" alt="The Agents page: two sessions need you, one is working"> | <img src="docs/images/status.png" width="400" alt="The Status page, with a chart of recent network traffic"> |

## Install

You need macOS 26 or later on Apple silicon.

1. Download `Notched-0.1.0.dmg` and `Notched-0.1.0.dmg.sha256` from [Releases](https://github.com/andrewv426/Notched/releases) and check that the download is intact:

   ```bash
   cd ~/Downloads && shasum -a 256 -c Notched-0.1.0.dmg.sha256
   ```

2. Open the disk image and drag Notched to Applications.
3. Open Notched. macOS blocks it the first time. Close the message without moving the app to the Trash.
4. In System Settings > Privacy & Security, scroll down, click **Open Anyway** and confirm with your password. The button stays for about an hour.

Notched is not notarized, meaning Apple has not checked it for malware, because that needs a paid developer membership this project does not have. Read [Apple's advice](https://support.apple.com/en-us/102445) first, or [build it from source](#build-from-source) if you prefer not to trust a download.

To start Notched with your Mac, right-click the open notch and choose `Open at Login`. It is grey until Notched is in Applications.

## Set up coding agents

1. Right-click the open notch and choose `Set Up Coding Agents…`. It lists the agents it found and the files it will change.
2. Click `Add Hooks`.
3. For Codex, start `codex`, type `/hooks`, and trust the Notched entries. Codex ignores them until you do.

| Agent | File that gets the hooks |
|---|---|
| Claude Code | `~/.claude/settings.json` |
| Codex | `~/.codex/hooks.json` |
| Cursor | `~/.cursor/hooks.json` |
| Antigravity | `~/.gemini/config/hooks.json` and `~/.t3/userdata/providers/antigravity/*/config/hooks.json` |

Your other settings stay, and each file is backed up before it changes. To read the hooks first:

```bash
bash /Applications/Notched.app/Contents/Resources/agent-hooks.sh print
```

[Coding agents](docs/coding-agents.md) lists what each agent can and cannot report.

## Privacy and security

**Network.** Notched makes no internet connections: no account, analytics or update check. Its one socket is local, to the separate player [yt-rust](https://github.com/andrewv426/yt-rust), and is used only after you press its save button. yt-rust then talks to YouTube.

**What it reads and keeps only in memory**

- What is playing, through a bundled script run by `/usr/bin/perl`, because macOS tells only Apple's own programs.
- The Mac's load figures, and running processes while the Status page shows.
- The pointer's position and clicks, but never the keyboard.
- T3 Code's database, opened read-only while T3 Code runs, with or without the hooks: chat titles, project folders, and which agent started which.

**What the hooks do.** Each one hands the agent's event, which can include your full prompt and the tool's input, to a small helper. The helper saves a short record, drops the rest, and never approves or blocks anything.

**What it stores.** One record per session or subagent, in `~/Library/Application Support/Notched/agents`, readable only by your user account. [It holds](docs/coding-agents.md#what-a-record-holds) the session's folder, status, times and process, and up to three excerpts of at most 120 characters: your last prompt, the latest command or file name, and a subagent's task. The helper replaces common forms of passwords and keys with `…`, but it cannot know every one, so an excerpt can still hold a secret.

The helper deletes a session's record when the agent reports that the session ended. While Notched runs, it also deletes the record of any agent whose process is gone, or after six quiet hours if it has no process ID. Clearing a row does not delete its record.

**Permission questions.** macOS may ask whether Notched can access a protected folder such as Documents when an agent works there, because Notched reads the project's Git branch. If you decline, the row shows the folder's name and no branch. macOS can ask again after an update: without a developer signature, each version counts as a new app. Notched does not use Accessibility, Screen Recording or Automation.

**No sandbox.** Notched can reach the same files you can. Its code sets these limits, not macOS.

## Uninstall

1. Right-click the open notch, choose `Set Up Coding Agents…`, then `Remove Hooks`, which also deletes the saved records. Do this first: the hooks keep writing records without the app. [Already deleted it?](docs/coding-agents.md#without-the-app)
2. In the same menu, turn off `Open at Login`, then choose `Quit Notched`.
3. Move Notched from Applications to the Trash.
4. Delete its data:

   ```bash
   rm -r ~/Library/"Application Support"/Notched
   ```

5. Find the backups of your hook files, and delete the ones you do not want:

   ```bash
   find ~/.claude ~/.codex ~/.cursor ~/.gemini ~/.t3 -name '*.notched-backup-*' 2>/dev/null
   ```

## Build from source

You need Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
git clone https://github.com/andrewv426/Notched.git
cd Notched
./Scripts/package.sh
```

This installs the app in `/Applications`, replacing any copy there. macOS does not block an app built on the same Mac. [Development](docs/development.md) covers tests and the code layout.

## How it works

One Swift value holds the whole state, every input is an event, and one function decides what changes. Hooks write files that Notched watches, so an agent never waits for it. [Architecture](docs/architecture.md) explains why.

## Credits and license

[MIT](LICENSE). Music comes through [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) by Jonas van den Berg and contributors, under the [BSD 3-Clause License](Vendor/MediaRemoteAdapter/LICENSE).

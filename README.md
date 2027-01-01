<img src="docs/icon.png" width="80" alt="Notched app icon">

# Notched

See when your coding agents finish or need you, right in your MacBook’s notch.

Start a task in Claude Code, switch to a code review, and keep working. When the notch lights up, click it to see which project needs you. Click a row to bring the agent’s app forward and respond there.

**[Download for macOS](https://github.com/andrewv426/Notched/releases)**

Free and open source for Apple silicon Macs running macOS 26 or later.

<img src="docs/images/agents.png" width="490" alt="A Claude Code task waiting for permission and two tasks still running">

Notched also works without a notch. It appears at the top of your display. Click to open it, move away to close it, or right-click the open panel for settings.

## Install

1. Download `Notched-0.1.0.dmg` from [GitHub Releases](https://github.com/andrewv426/Notched/releases). If no build is listed yet, you can [build from source](#build-from-source).
2. Open the disk image, drag **Notched** into **Applications**, then open it from there.
3. This build is ad-hoc signed and **not notarized by Apple**. If macOS says it cannot verify the developer, dismiss the warning. Only if you trust the download, go to **System Settings → Privacy & Security** and choose **Open Anyway** for Notched. [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445) explains the warning.

<details>
<summary>Check the download before opening it</summary>

Save the matching `.sha256` file from the same release alongside the disk image. If both are in Downloads, run

```bash
cd ~/Downloads
shasum -a 256 -c Notched-0.1.0.dmg.sha256
```

Expect `Notched-0.1.0.dmg: OK`. If the check fails, discard the download.

</details>

## Connect your agents

On first launch, the tour offers to connect **Claude Code, Codex, Cursor and Antigravity**. Choose **Details** to see which files will change. Choose **Connect** to add hooks for the detected agents, or **Not now** to skip. Starting at login is a separate choice.

- Restart agents that were already open. Notched asks Codex to trust its own hooks automatically. Only if setup asks you to, open Codex, type `/hooks` and trust the Notched entries.
- To change your setup later, right-click the open notch and choose **Set Up Coding Agents…** or replay the tour with **Show Welcome**.
- **Show T3 Code Threads** is off by default. Enable it separately in the same menu to group delegated tasks by thread. You can turn it off at any time.
- Expand the count beside a session to see its subagents. Support for permission requests and subagents [varies by agent](docs/coding-agents.md#what-each-agent-can-show).

## Timer, music and Mac status

| Focus | Status |
|---|---|
| <img src="docs/images/timer.png" width="420" alt="A 15-minute focus timer with a draggable scale"> | <img src="docs/images/status.png" width="420" alt="A chart of recent network activity"> |

Drag the scale to set a focus timer. The countdown stays visible when the notch closes. You can also skip tracks in Spotify or Apple Music and check CPU, memory, power, disk space and network activity. The [guide](docs/guide.md) covers the controls and shortcuts.

## Privacy

Notched runs locally without an account, analytics or an update service. It reads playback information, system counters and pointer events to update the panel. The optional [yt-rust](docs/guide.md#save-to-a-playlist) integration sends playlist requests to a local player, which contacts YouTube.

**Agent hooks** save [one local record per session or subagent](docs/coding-agents.md#what-a-record-holds) in `~/Library/Application Support/Notched/agents`. Records can include project paths and up to 120 characters each of a prompt, command and subagent task. Common secrets are masked, but sensitive text can still appear in the notch or on disk. The helper running with the agent looks up the Git branch. The Notched app does not open the project folder for that lookup.

**T3 Code** access is optional and read-only. When enabled, Notched can show thread titles, project names and activity while T3 Code runs, even without hooks. Turning it off clears those details and leaves independent hook records alone.

Notched is not sandboxed. It does not require Accessibility, Screen Recording or Automation permissions. [Review the settings files, backups and retention rules](docs/coding-agents.md) before connecting agents.

## Uninstall

1. Right-click the open notch, choose **Set Up Coding Agents…** and select **Remove Hooks**. Removing the last hooks deletes the helper and its session records. Do this before deleting the app, since hooks can keep running without it. [Already deleted Notched?](docs/coding-agents.md#without-the-app)
2. Turn off **Show T3 Code Threads** and **Open at Login** if enabled, then choose **Quit Notched**.
3. Move Notched to the Trash. Review any remaining files in `~/Library/Application Support/Notched` and the `.notched-backup-*` copies beside your agent settings before deleting them.

## Build from source

For development, install Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
git clone https://github.com/andrewv426/Notched.git
cd Notched
./Scripts/package.sh --no-install
open .build/Notched-0.1.0.dmg
```

See [Development](docs/development.md) for the tests and source layout, and [Architecture](docs/architecture.md) for the event and rendering model.

## License

[MIT](LICENSE). Notched includes [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) under [BSD 3-Clause](Vendor/MediaRemoteAdapter/LICENSE) and [Lobe Icons](https://github.com/lobehub/lobe-icons) under [MIT](Vendor/AgentLogos/LICENSE). The agent logos belong to their respective owners.

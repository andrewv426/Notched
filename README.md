<p align="center">
  <img src="docs/icon.png" width="128" alt="">
</p>
<h1 align="center">Notched</h1>
<p align="center">
  Your coding agent works. You do something else.<br>
  The notch on your Mac shows when it finishes or needs you.
</p>
<p align="center">
  <strong><a href="https://github.com/andrewv426/Notched/releases/latest">Download for macOS</a></strong><br>
  <sub>Free and open source for Apple silicon Macs running macOS 26 or later</sub>
</p>

## How it works

Say you ask Claude Code to fix a bug in `checkout-api`. That takes a few minutes, so you switch to a code review.

While you read, an orange key appears in the notch.

<p align="center">
  <img src="docs/images/closed.png" width="484" alt="The notch shows a spinner and 2 on the left, an orange key and 1 on the right">
</p>

The orange 1 means one agent needs your permission. The white 2 means two others are still working. Click the notch to see who is asking.

<p align="center">
  <img src="docs/images/agents.png" width="440" alt="Claude Code is waiting to run npm run test:webhooks in checkout-api. Two other tasks are still running.">
</p>

Claude wants to run the webhook tests. Click **Open** to bring the app running Claude to the front. You approve or decline the command there. Notched can't approve the command for you.

If you want to finish the review first, move the pointer away. The notch closes and the request stays in the list.

When Claude is done, its row moves to **Completed**. Click the row to go back to the same app and read the result.

Claude Code and Codex can show permission requests. Cursor and Antigravity don't report them, so a waiting agent there looks like it is still working. [See what each agent can show](docs/coding-agents.md#what-each-agent-can-show).

## Install Notched

1. Download and open [Notched-0.1.0.dmg](https://github.com/andrewv426/Notched/releases/download/v0.1.0/Notched-0.1.0.dmg).
2. Drag **Notched** into **Applications** and open it from there.
3. Follow the tour at the top of the screen. On a display without a notch, look for a small black pill.

**If macOS can't verify the developer**, dismiss the warning. This build is ad hoc signed and Apple hasn't notarized it. If you trust the download, open **System Settings → Privacy & Security** and click **Open Anyway** for Notched. [Apple explains the warning](https://support.apple.com/en-us/102445).

<details>
<summary>Check the download before opening it</summary>

Save the [checksum file](https://github.com/andrewv426/Notched/releases/download/v0.1.0/Notched-0.1.0.dmg.sha256) beside the disk image in Downloads. Run these commands in Terminal.

```bash
cd ~/Downloads
shasum -a 256 -c Notched-0.1.0.dmg.sha256
```

You should see `Notched-0.1.0.dmg: OK`. If the check fails, discard the download.

</details>

## Connect your agents

The tour looks for Claude Code, Codex, Cursor and Antigravity on your Mac. Choose **Details** to see which settings files would change.

- **Connect** adds hooks to every agent it finds. A hook is a command the agent runs when its status changes. Here it runs a small helper that saves the new status to a file on your Mac. Notched reads that file.
- **Not now** skips this step. To connect later, right-click the open notch and choose **Set Up Coding Agents…**.

Setup [backs up each settings file](docs/coding-agents.md#what-changes-in-your-files) before changing it. It also asks Codex to trust the Notched hooks. If the tour says to finish that in Codex, type `/hooks` there and trust the Notched entries.

Restart any agents that were already open.

If an agent hands work to subagents, a count appears beside its name. Click the count to [see them](docs/coding-agents.md#subagents).

## Timer, music and system stats

You can use these without connecting an agent.

<p align="center">
  <img src="docs/images/timer-tape.gif" width="520" alt="The scale pauses briefly at 25 as you drag the timer from 20 to 30 minutes">
</p>

- **Timer.** Drag the scale to set the minutes. The countdown stays visible when the notch closes. [More about the timer](docs/guide.md#the-timer).
- **Music.** Pause or skip what is playing in Spotify, Apple Music or a browser tab. [More about music](docs/guide.md#music).
- **Status.** See which apps use the most CPU, memory or power. [More about status](docs/guide.md#status).

## Privacy

Notched runs on your Mac with no account, analytics or update service.

**Agent hooks** save one [file per session or subagent](docs/coding-agents.md#what-a-record-holds). It can include project paths and up to 120 characters each of a prompt, command and subagent task. The helper masks common secrets, but sensitive text can still appear on disk or in the notch.

**[Show T3 Code Threads](docs/coding-agents.md#t3-code)** is off by default. If enabled, Notched can read local thread titles, project paths and activity while T3 Code runs, even without hooks.

<details>
<summary>Local files and macOS permissions</summary>

Session files live in `~/Library/Application Support/Notched/agents`. The helper looks up the Git branch using the agent's existing access to the project folder.

Notched runs outside the macOS sandbox. It reads playback details, system stats and pointer events without requiring Accessibility, Screen Recording or Automation permissions.

If you [save a song to a playlist](docs/guide.md#save-to-a-playlist) with yt-rust, that player contacts YouTube.

</details>

## Uninstall

**Remove hooks before deleting Notched.** Agents can keep writing session files after the app is gone.

1. Right-click the open notch. Choose **Set Up Coding Agents…** and click **Remove Hooks**.
2. Turn off **Show T3 Code Threads** and **Open at Login** if enabled. Choose **Quit Notched**.
3. Move Notched to the Trash. Review any remaining [settings backups](docs/coding-agents.md#what-changes-in-your-files) and files in `~/Library/Application Support/Notched` before deleting them.

[Already deleted the app? Remove the hooks from Terminal.](docs/coding-agents.md#without-the-app)

## Build from source

Install Xcode 26 first. The commands below use Homebrew to install [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
git clone https://github.com/andrewv426/Notched.git
cd Notched
./Scripts/package.sh --no-install
open .build/Notched-0.1.0.dmg
```

See the [development guide](docs/development.md) for tests and the [architecture guide](docs/architecture.md) for how agent events reach the notch.

## License

[MIT](LICENSE). Notched includes [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) under [BSD 3-Clause](Vendor/MediaRemoteAdapter/LICENSE) and [Lobe Icons](https://github.com/lobehub/lobe-icons) under [MIT](Vendor/AgentLogos/LICENSE). The agent logos belong to their respective owners.

<img src="docs/icon.png" width="96" alt="The Notched icon: a dial whose twelve o'clock is the MacBook notch">

# Notched

A timer that lives in your MacBook's notch.

- **Click the notch** and it opens into a timer. Pick Focus or Break, set the length, then press play. Move the pointer away and the notch closes by itself.
- **Set the length** by dragging the tape of minutes, or scrolling over it, anywhere from 1 to 180. The tape catches lightly at every fifth minute, and that number grows as it passes the middle. Or click a preset: 25, 50 or 90 for a focus, 5, 10 or 15 for a break.
- **Glance while it runs.** Closed, the notch grows thin wings: a small dial filling up on the left, the time left on the right.
- **The ruler.** An open run is a row of notches, about one a minute, with a taller one on round minutes. The orange notch is now.
- **Pomodoro.** A break follows each focus, a fifth as long (10 minutes after a 50, 5 after a 25) unless you set your own. When a phase ends, the next one is already selected, so starting it is one click.
- **Done.** Silent: the dial turns orange and pulses until you open the notch.
- **Coding agents.** The notch counts working sessions and sessions that need review. The Agents panel groups Claude Code, Codex, Cursor and Antigravity sessions under Needs you, Working and Completed. Rows show the agent's logo, the project (the repository, also from inside a worktree), the Git branch when available, and a short activity detail. A session with subagents shows how many it has beside a branch icon, orange when one needs you; click the count to unfold them. One that needs you shows even while they are folded. Click a row to bring that agent's app forward.
- **Music.** While something plays (Spotify, Music, a browser tab), the closed notch shows artwork and a moving waveform. When the timer and agents both have something to show, music is available from its tab in the expanded notch. The music page offers playback, seeking and volume controls. Paused music stays in the wings for 5 seconds when there is room for music.
- **Save to a playlist (yt-rust).** While [yt-rust](https://github.com/andrewv426/yt-rust) plays, the music page has a save button beside the player's name. It lists your YouTube playlists; pick one and yt-rust adds the song. yt-rust does the saving with its own Google sign-in, so Notched holds no credential. Other players, including YouTube Music in a browser, do not get the button: their now-playing report has no video id.
- **Your Mac.** The Status page shows CPU, memory, power, storage and network. Pick one for its last five minutes and its details, such as load per kind of core, swap, battery health, or the watts the whole Mac draws. A figure turns orange only when it needs you: the Mac runs hot, memory is critically short, the battery is at 10% or less, or the disk has under 5% free. Choose **By app** to see which apps are using it, largest first, with helper processes counted under their app and macOS's own as one row.
- Without a notch (an external display, a closed lid), it lives in a small pill at the top centre of the screen.
- Sleep does not pause the timer: 25 minutes means 25 real minutes.

The first launch opens the notch on a short tour. Its last steps offer to connect the coding agents found on your Mac and to open Notched at login; both stay off until you choose them. Right-click the open notch and choose `Show Welcome` to see it again.

Right-click the open notch to stop playback or quit.

Notched reads what is playing through [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter), vendored in `Vendor/MediaRemoteAdapter`. macOS 15.4 and later answer the private MediaRemote framework only for Apple's own programs, so the adapter runs inside `/usr/bin/perl`. Nothing asks for a permission. If a macOS update closes that path, music disappears from the notch and the timer works as before.

The Status page also needs no permission. It reads the kernel's own counters: every second while the page shows, every five seconds otherwise. The watts come from the system management controller, which Apple does not document; a Mac without that sensor shows its battery there, and one without a battery either has no Power figure.

The by-app list is read every five seconds, only while the Status page shows, so it is ready when you open it. Some of it is narrower than the figure above it: power by app is processor energy for your own processes, not the screen, GPU or radios, and storage by app is the size of the app itself, not its documents or caches. CPU leaves out the kernel and processes that have just quit.

## Show coding agents

Notched learns what each agent is doing from the agent's own hooks. Each agent reads its hooks from a file in your home folder, so they work wherever the agent runs: in a terminal, in its own app, or in T3 Code.

| Agent | Where it runs | Hooks file |
|---|---|---|
| Claude Code | `claude`, T3 Code | `~/.claude/settings.json` |
| Codex | `codex`, the ChatGPT app, T3 Code | `~/.codex/hooks.json` |
| Cursor | the Cursor editor, `cursor-agent`, T3 Code | `~/.cursor/hooks.json` |
| Antigravity | the Antigravity editor, `agy`, T3 Code | `~/.gemini/config/hooks.json`, `~/.t3/userdata/providers/antigravity/*/config/hooks.json` |

Install Notched first, then:

```bash
Scripts/agent-hooks.sh print       # show the hooks; changes nothing
Scripts/agent-hooks.sh install     # copy the helper to ~/Library/Application Support/Notched/bin and add the hooks for every agent you have
Scripts/agent-hooks.sh uninstall   # remove exactly those hooks, and the helper
```

Name agents to limit it, as in `Scripts/agent-hooks.sh install codex cursor`. With none named, it covers every agent whose folder exists (`~/.claude`, `~/.codex`, `~/.cursor`, `~/.gemini`).

Codex runs a new hook only once it is trusted. Installing has Codex trust Notched's hooks, and no others, through its own app server, which records that in `~/.codex/config.toml`. If a Codex on this Mac cannot do that, the script says so: start `codex`, type `/hooks`, and trust the Notched entries.

What each agent can show:

- Claude Code and Codex: working, needs permission, done, failed. Claude Code also shows when it asks a question or has a plan to review.
- Cursor: working, done, failed. Cursor has no hook for a permission prompt, so a Cursor agent waiting on you reads as working.
- Antigravity: working, done, failed. It has no hook for a permission prompt or for the session ending, so a closed session leaves when its process exits.

Subagents are listed under the session that started them, from what each agent's hooks report:

- Claude Code and Codex: working, needs permission, done. Claude Code names one by its type, and by its task once the launch is reported; Codex gives no name.
- Antigravity: working, done. No name.
- Cursor: working, done, failed, named by its task. This follows Cursor's hook schema and has not been run against a signed-in Cursor.
- T3 Code: every agent a chat started, by its title, as T3 Code's Lineage panel lists them, finished ones included. Notched reads this from T3 Code's own database (`~/.t3/userdata/statev2.sqlite`), read-only, and only while T3 Code runs. Subagents that Antigravity starts itself are left to its hooks. If a T3 Code update changes the database, agents are listed from their hooks alone.

A subagent stopped with Esc may send no stop event, and then reads as working until its session ends. If you installed the hooks before subagents were listed, run `Scripts/agent-hooks.sh install` again with the new app. Until then subagents show as before.

`install` saves a backup of each file before changing it, and running it twice changes nothing. `Scripts/agent-hooks-live.sh` runs one short real turn in each installed agent with temporary hooks and checks what each one reported. Each hook runs `notched-agent`, which writes one local file per session and per subagent to `~/Library/Application Support/Notched/agents`. The file includes the latest status and short excerpts of prompt or tool text when supplied by the hook.

Opening the notch clears nothing. A finished turn stays until you clear it: the × on its row, Clear on the Completed group, or clicking the row to bring its app forward. The × on a waiting agent stops it pulsing in the closed notch but keeps its row until it moves on. A session whose agent is gone (its process exited, or the agent ended the session) leaves at once, whatever its status. A session with no recorded process leaves after six hours without a report.

## Requirements

macOS 26 or later on Apple Silicon, Xcode 26, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

## Build and run

```bash
./Scripts/verify.sh
```

```bash
open .build/xcode/Build/Products/Debug/Notched.app
```

`verify.sh` generates the Xcode project, builds everything, runs the tests and makes the disk image. To work in Xcode, run `xcodegen generate` and open `Notched.xcodeproj`.

## Install

Every `./Scripts/verify.sh` run also builds a Release app, wraps it in `.build/Notched-<version>.dmg`, and installs it from that image into `/Applications`, so you can launch Notched from Spotlight. If a copy from `/Applications` is running, it is quit first and relaunched after. `--no-dmg` skips the image and the install; `Scripts/package.sh --no-install` builds the image only. The app is ad-hoc signed and not notarized, so it launches on the Mac that built it. On another Mac, Gatekeeper blocks a downloaded copy until it is allowed in System Settings › Privacy & Security.

## Layout

```
App/                        the macOS app
  Notch/                    controller, panel, pages, and the shared look (Style, Glyph, Notches)
  Agents/                   the agent inbox watcher, the focuser and the agents' logos
  Media/                    the now-playing source, the Mac's volume, artwork, the command sink
  System/                   reads the Mac's load, memory, power, storage and traffic
  AppIcon.icon              the app icon; open it in Icon Composer
Agent/                      notched-agent, the hook helper (embedded in Notched.app/Contents/Helpers)
Shared/                     process-table lookups used by the app and the helper
  Debug/                    the in-app self-test (Debug builds only)
Packages/NotchedKit/
  Sources/NotchedCore/      every rule: countdown, phases, opening, agents, music, the Mac's status, layout geometry
  Tests/                    unit tests
Vendor/MediaRemoteAdapter/  mediaremote-adapter at a pinned commit (Scripts/vendor-mediaremote-adapter.sh)
Vendor/AgentLogos/          where the logos come from, and their license
Scripts/                    verify.sh, verify-lineage.sh, selftest.sh, vm-selftest.sh, agent-hooks.sh, agent-hooks-live.sh, fixture-player/
docs/architecture.md        how the pieces fit, and why
```

## Testing

| Command | Runs |
|---|---|
| `./Scripts/verify.sh` | Package build, all tests, the hooks script test (temporary files only), app build, disk image |
| `./Scripts/verify.sh --ui` | The above, plus the in-app self-test in the background |
| `Scripts/vm-selftest.sh` | `verify.sh` inside the Tart VM, then the self-test in the foreground there, on a real screen, then the live media check: the real adapter against a fixture player, which must receive every playback command, and the VM's volume |

The self-test drives the real panel with synthetic pointer, drag, scroll and now-playing events, waits on the real deadline alarm, and renders the panel to PNG files in `.build/selftest/`. In the background it uses an off-screen synthetic notch, never reads or controls a real player or the volume, and shows made-up figures on the Status page. One check reads this Mac's own figures and tests that they are plausible. The live media check refuses to run anywhere but a virtual Mac.

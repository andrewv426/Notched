# Architecture

## Problem

A notch timer has two parts that each look simple. One is a countdown. The other is a window that sits over the menu bar without blocking it, opens on a click, and closes when the pointer leaves. The hard parts come from time and from inputs arriving from many places: closing waits out a grace period so an overshoot does not collapse it; Pomodoro phases must advance exactly once when a run ends; the deadline has to survive sleep and a stalled main thread; a Pause click can race the completion alarm; pointer input comes from two `NSEvent` monitors, and screen changes and wake from notifications. If each source owns a `Timer` and a flag, the rules end up spread across callbacks nobody can test.

The notch also shows what music is playing and controls it. The player is another app, and since macOS 15.4 the private MediaRemote framework answers only Apple's own binaries, so reading it takes a helper process. Commands can silently fail, and the player's reports arrive late and repeat.

The notch also shows coding agents. They are other processes that Notched does not own: they start before it, outlive it, crash and get killed. So every agent input has to converge on "this is each session's status now", never on "an event happened".

The notch also shows how the Mac is doing. The kernel hands out counters that only grow, some 32 bits wide, so a figure such as CPU load exists only between two readings, and sleep puts hours between them.

Constraints: Swift 6 strict concurrency; an agent app (`LSUIElement`); the notch rect comes from `NSScreen.safeAreaInsets` and the auxiliary top areas, with a fallback for screens without one; the panel must not take menu-bar clicks while closed; and the deployment target is macOS 26 so the app runs in the `flotion-test` VM.

## Usage (caller's view)

Every caller looks like one of these three:

```swift
// 1. A view: the only way UI changes anything.
PillButton(title: "Pause") { send(.timer(.pause)) }

// 2. The shell: every input becomes an event; every output is a projection.
controller.send(.pointerMoved(NSEvent.mouseLocation, dragging: false))

// 3. A test: behaviour as data, no window, no sleeping.
var s = NotchState(geometry: g, now: t0)
s.reduce(.timer(.start), at: t0)                                // a 50-minute focus
s.reduce(.tick, at: t0.advanced(by: .seconds(50 * 60)))
#expect(s.selection == .rest)                                  // the 10-minute break is next
```

## Shape

```mermaid
flowchart LR
  V[Views] --> C[NotchController.send]
  M[Mouse monitors] -- ".pointerMoved / .pointerDown" --> C
  N[Screen change / wake] -- ".screensChanged / .tick" --> C
  C -- "reduce(event, at: now)" --> S[(NotchState)]
  S -- "capturesPointer" --> PW[panel.ignoresMouseEvents]
  S -- "geometry.canvas" --> PF[panel frame]
  S -- "nextDeadline" --> DA[DeadlineAlarm]
  DA -- ".tick" --> C
  H["Claude Code / Codex / Cursor / Antigravity hook"] -- "notched-agent: atomic rename" --> IB[(Agent inbox: one JSON file per session)]
  IB -- "AgentInbox: directory, process exit, wake" --> C2[".agents(snapshot)"]
  T3[(T3 Code's database)] -- "T3Store: opt-in, read-only" --> C2
  C2 --> C
  S -- "agents.focusRequest" --> FO[Focuser]
  MR["perl + MediaRemoteAdapter.framework: stream"] -- "JSON lines" --> AS[AdapterSource]
  AS -- ".nowPlaying" --> C
  CA[CoreAudio listeners] -- ".outputVolume" --> C
  S -- "media.request" --> MS[MediaSink]
  MS -- "perl … send / seek" --> MR2[the player]
  MS -- "set volume" --> CA
  UR["AppUsageReader: ps, top, nettop, kernel, Spotlight"] --> US[AppUsageSampler]
  US -- ".usage(reading)" --> C
  S -- "usageRequest" --> US
  SR["SystemReader: kernel, IOKit, disk"] --> SS[SystemSampler]
  SS -- ".system(reading)" --> C
  S -- "statusPace" --> SS
  V -- "right-click menu" --> SU[SetupMenu]
  S -- "welcome.request" --> SU
  SU -- ".welcome(.hooksAdded)" --> C
  SU -- "agent-hooks.sh list / install / uninstall" --> HF[(Each agent's hooks file)]
  SU -- "register / unregister" --> LI[macOS login items]
  S -. "observed" .-> V
```

**One value, one mutator.** `NotchState` (in `NotchedCore`, no AppKit) holds `countdown`, `surface` and `geometry`. `reduce(event, at: now)` is the only way to change it. The mutators on the parts are `internal`, so the app target has no second route.

**Time is timestamps, never counters.** `Countdown.running` stores a `ContinuousClock` deadline; remaining time is derived. `Surface` stores which side of the shape the pointer is on and since when, so the leave grace period is a comparison. The domain holds no timers: `nextDeadline` is the earliest instant anything changes on its own, and the shell keeps one wake-up armed for it.

**Every event settles.** After applying an event, `reduce` settles the countdown and the surface against `now`. A run that went from running to finished inside this call moves the selection to the next phase (focus → its break → the same focus), so the advance happens exactly once however often the finish is settled again. Then one cross-cutting rule: opening the notch acknowledges Done, which stops the pulse. There is no sound and no notification. So a late or duplicate alarm, or an extra `.tick` on wake, changes nothing, and a Pause after the deadline cannot bring a finished timer back.

**Projections, not effects.** The reducer returns no effect values. After each change, the controller matches AppKit to five projections, and each step does nothing if AppKit already matches. Replaying an event or reconciling twice converges.

**A fixed canvas.** The panel's frame is the union of every layout's rect and changes only when screens change. SwiftUI springs the black shape inside it. Click-through is `ignoresMouseEvents = !capturesPointer`, and one rect per layout answers both "is the pointer on the notch?" and "does the window take this click?".

**Endless animations are layers.** The working dial, the music bars and the ring round what waits for you never stop while they show, so they are Core Animation layers (`LoopView` in `Notches.swift`) that the window server plays. As SwiftUI animations they redrew the whole notch from this app for every frame, which only the tour does, for the seconds its waveform or its rings move. Nothing in the closed notch uses `Canvas` either: one on screen keeps about 115 MB of GPU memory.

**The panel is never key.** It never takes keystrokes from the app in front. Lengths are set with the pointer: `DurationDial` takes drags and scroll events in one AppKit view, because SwiftUI has no scroll-wheel gesture, and sends `.setLength`. `TapeDetent` in the package decides the light detent a finger meets at every fifth minute and how large a five is drawn; wheel clicks and accessibility steps skip the detent. A drag that began on the open notch holds it open even when it leaves the shape.

**One meter, one accent.** `Palette` uses white on black. Orange marks the current minute or a task that needs you. The open panel shows a row of ticks (`Notches`). The closed notch arranges them around a dial (`Dial`). `Ruler` in the package decides what a notch stands for, so the scale is tested headless. Icons are drawn by `Glyph` on one grid with one pen. The dial redraws when a notch lights, not on every frame. Under Reduce Motion, page slides, ripples and the finished ring stop, but the working dial and the music bars keep going: they say something is happening, and a still one looks stuck.

**Interface depth.** The shell sees `NotchState` (its read-only parts and projections), `NotchEvent` and `reduce`. Hidden behind that: the transition table, settle-first ordering, which phase follows which, the grace period, rounding, layout sizes and the notch-rect math.

**Agents are a level, not a stream.** A hook runs `notched-agent <agent>`, which reads that agent's payload into one agent-neutral `HookEvent` (`HookInput.parse`: Claude Code and Codex share snake_case keys, Cursor names the folder in `workspace_roots`, Antigravity uses camelCase and `toolCall.name`), maps it to the session's next record (`HookMapping`, pure and table-tested) and renames one file per session into the inbox. The app re-reads the whole directory on each change, on each agent process exit and on wake, checks each recorded pid and its start time against the process table, and sends the snapshot as one `.agents` event. The helper also names the Git repository and branch in the record (`GitPlace`). It runs as part of the agent's own app, which macOS already lets into the project, so Notched never opens a project's folder and macOS never asks the user to allow it for one in Documents. A session missing from the snapshot is gone. `AgentBoard` keeps the snapshot and a mark per session: seen, or cleared. A mark belongs to one status, identified by the wall-clock time it began, so a new status needs attention again. Opening the notch or the Agents page marks nothing. Only the user does: a row's ×, Clear on the Completed group, or clicking the row clears a finished turn and marks a needs-input status seen, which keeps it listed but off the wings. A subagent is a record of its own with the `parent` its hooks reported (Claude Code and Codex: `agent_id` under the parent's `session_id`; Antigravity: `rootConversationId`; Cursor: `parent_conversation_id`), so parallel subagents never rewrite one file. It is born from its start event, so a hooks file without that event behaves as before. An agent that a T3 Code chat started is a separate process whose hooks name no parent, and T3 Code stops it when its turn ends, so hooks alone lose it. Only after the user enables **Show T3 Code Threads** and confirms access, `T3Store` reads T3 Code's threads, runs and delegations off the main thread at each scan, for the sessions in the inbox and any delegated agent at work, and `T3Lineage.merged` (pure) puts the two together: a live agent's hooks speak for its thread unless T3 Code has heard since, and T3 Code speaks for the rest. While T3 Code may know something no hook will report, the inbox asks again every 5 seconds. `Scripts/verify-lineage.sh` searches every order of these events. The board lists a subagent only under its parent: it keeps a finished parent turn at work while it runs, counts in no wing of its own unless it asks for the user, and leaves with its parent. A session whose process exited or that ended leaves whatever its status, and its file is collected; a session with no pid leaves after six hours of silence. Nothing else expires. Turns that finished before Notched launched count as cleared.

**Closed notch.** `NotchState.wings` includes each visible activity. The timer and agent counts share compact wings when both are present, with music accessible from the expanded notch. Music gets its own section when it is alone or shares the bar with one other activity. `NotchGeometry.activitySections` gives drawing and hit-testing the same section bounds. Each section opens its own page. A click on the camera area uses the first activity by priority. Timer completion comes first, followed by unseen agent attention, an active timer, music, and busy agents.

**Music is a report plus an expectation.** `AdapterSource` runs the vendored adapter's `stream` in `/usr/bin/perl`, parses each JSON line with `AdapterStream` (pure, in the package, diff lines merged into the last full payload), converts the adapter's wall-clock timestamp to an instant, and sends `.nowPlaying`. `Media` keeps the last report; the position is derived from an anchor (position, instant, rate), like the countdown's deadline. A refresh that predicts the same position within 0.5 s changes nothing, so the adapter's periodic updates never reach SwiftUI. A report of nothing playing waits 1.5 s before it counts, which bridges the gap between tracks. A command from a view is resolved in the domain (play/pause becomes play or pause against what is known, a seek is clamped, a live stream cannot seek), shown at once as an expectation, and issued as `media.request` with a new id. `MediaSink` sends each id once: a short-lived `perl … send N` or `seek µs`, or the volume through CoreAudio. The expectation ends when a report agrees or after 2 s, so a command the player ignores reverts by itself. The volume is the Mac's output volume, not the player's: MediaRemote has no per-app volume.

**The Mac's status is raw readings, turned into rates in the package.** `SystemReader` is an actor that copies out counters and levels and decides nothing. `SystemStatus` keeps the last reading and works out load and traffic from the difference, with wrapping arithmetic because the counters wrap. Two readings more than 30 s apart give no rate, so sleep leaves a gap in the chart instead of an average over the night. History is 60 slots of 5 s per metric, each the mean of its readings, so a chart looks the same whether the page was open or not. Power's watts and the battery's charge keep separate histories, so a Mac without the watt sensor charts charge without mixing units. `statusPace` sets how often the shell reads: every 5 s for the charts, every second with the details while the page shows. Whatever a Mac lacks reads as nil and is not shown.

**Saving goes through yt-rust.** MediaRemote reports a title and an artist, not a YouTube video id, and the Google token lives in yt-rust's Keychain item. So Notched does not call YouTube: yt-rust listens on `~/Library/Application Support/yt-rust/control.sock` (mode 0600), answers `library` with the song it plays (by video id) and the playlists the account can edit, and performs `add` with its own session. `PlaylistSave` (in the package) is the picker's state machine: open asks for the library, a choice issues an add for the video id yt-rust named, and replies match by request id, so a late reply to an abandoned request changes nothing. `YtRustLink` sends each `saving.request` once, off the main thread, through `YtRustSocket`; the protocol (`YtRustWire`, one JSON line each way) and the blocking client live in the package so `swift test` drives them against a real socket. A reply that does not parse is a failure, never a success.

**By app, read ahead.** A second click on a figure, or By app, shows who is using it. `usageRequest` is the picked metric while the Status page shows and nil otherwise, so the view opens on figures, and leaving the page or the notch stops the reading. `SystemStatus` keeps the last board of each metric, so coming back to one shows its last rows until the next reading replaces them. `AppUsageReader` gets each category where macOS gives it to an ordinary app: processor time from `ps`, footprints from `proc_pid_rusage` and `top`, processor energy from `proc_pid_rusage`, traffic per connection from `nettop`, and app sizes from Spotlight. The three tools are setuid or entitled, so they see root's processes; energy covers only the user's own. A process counts toward the outermost app bundle its program is in, or else the app macOS holds responsible for it. macOS's own daemons and agents are one row, so the list reads as apps. `AppUsageBoard` (in the package) turns two readings into ranked rows. Readings come every 5 s, and once for storage; a rate's second reading comes after 1 s. `top` takes about 0.7 s of CPU a run, so it runs at most once a minute and only for other users' processes; the user's own are read fresh every time. Not available without a new permission or root: power drawn by the screen, GPU or radios, and app data on disk.

**The tour is one value that holds the notch open.** `Welcome` stands in for the pages while it is there. `Surface.hold()` keeps the notch open without the pointer, and closing the notch is what ends the tour, so there is no way to have one without the other. Its two buttons are two events (`.next`, `.skip`), and Connect turns into `welcome.request`, which `SetupMenu` carries out as `MediaSink` does a media command. Only the view knows that the steps share one row of marks: each mark has a place in every step, so the ruler becomes the waveform and then a ring round each agent. It shows once. The `welcomed` flag is set when the tour ends. The separate `showT3Threads` preference defaults to false. Disabling it cancels pending reads and polling, clears cached thread data and immediately rebuilds the list from hook records alone.

**Hook setup and login** are available in the right-click menu and the tour. They change things outside the notch and none of its pages depends on them, so what they do is not kept in `NotchState`. `SetupMenu` (in `App/Setup`) carries out what the user picks, and `HookSetup` and `LoginItem` (in the package) decide what is offered and what every dialog says.

- `Set Up Coding Agents…` runs the app's own copy of `Scripts/agent-hooks.sh`, with `NOTCHED_APP` set to the running app, so a downloaded copy and a checkout change files with the same code. `list` prints the agents found, their files, and whether each has the hooks. The dialog names them, and only `Add Hooks` or `Remove Hooks` runs `install` or `uninstall`, for exactly those agents. The script works out every file before it writes the first one, so one broken file leaves all of them as they were. Codex runs a hook only once it is trusted, so the script has the helper ask Codex itself (`codex app-server`: `hooks/list`, then `config/batchWrite`) to trust the hooks that run exactly the installed command (`CodexTrust`). Hashing the hooks and editing `config.toml` here instead would break with any change in how Codex does it. A Codex that is missing, too old or managed leaves its own `/hooks` step, which the dialog then explains. It writes the helper's bytes fresh instead of with `cp`, which would carry a download's quarantine flag along. When no hooks are left, the helper goes, and the session records it wrote go with it. The app's environment has no variable set only in a shell, such as `CODEX_HOME`, so the dialog names each file it would change.
- `Open at Login` is `SMAppService.mainApp`. Only macOS stores the setting. The hosting view asks for it each time the menu opens, because it can change in System Settings and SwiftUI would otherwise show the menu it built last. If macOS wants the user's approval, a dialog leads to System Settings. A copy on a read-only volume, or run from the place macOS moves a downloaded app to (App Translocation), would not be there at the next login, so its item is greyed out and says to move Notched to Applications.
- Dialogs are plain `NSAlert`s. They open from a run loop block, not from a task: a modal loop inside a task holds the main queue, and the timer's alarm with it.

Deliberately not done: multiple timers, persistence of timers across relaunch, a settings window.

## Synthesis decision

Three candidates were designed in parallel (Claude Opus 5.5, GPT-6.2 Sol, Gemini 4 Neon) and judged against a rubric by GPT-6.2 Sol, which agreed on the base.

- **Base: candidate 1 (Opus).** One value, one reducer, level-triggered projections; pointer state that changes only on a crossing; a canvas derived from `NotchLayout.allCases`.
- **From candidate 3 (Gemini):** drag suppression (a drag over the closed notch does not open it or take the mouse), and notch-rect detection as pure, tested math (`NotchGeometry(screenFrame:topInset:auxiliaryTopLeft:auxiliaryTopRight:)`).
- **From candidate 2 (GPT):** handing the keyboard back by ordering the panel out and back instead of calling `resignKey()`.
- **From the cross-judge:** a timer that finishes while the notch is already open still rings (only *opening* the notch acknowledges, not *being* open); one public mutator instead of `reduce` plus `reducing`; and the shell re-samples the pointer when the layout changes under a still cursor, so the canvas never keeps taking clicks after Esc.
- **Rejected:** candidate 2's trigger strip below the notch (the user asked to hover the notch itself) and its resized window; candidate 3's effect-returning reducer and pointer position in observed state (every mouse move re-rendered SwiftUI).
- **Redesign (Pomodoro):** click to open instead of hover (a dwell kept opening it on the way to the menu bar), Focus 50/25 with matching breaks and Custom minutes, silent completion, and a smaller panel whose content fades in after the shape springs open.
- **Redesign (dial):** Custom and typed minutes gave way to a tape of minutes to drag or scroll, with presets. The panel no longer becomes key for anything, which removed the editing mode and the keyboard handback.
- **Agents:** an inbox of files instead of a socket, HTTP or a URL scheme, because a file waits on disk while Notched is not running and is the status, not an event about it. Four agents through their own hooks (Claude Code, Codex, Cursor, Antigravity), each in its own file in the home folder, so the same hooks fire in a terminal, in the agent's app and in T3 Code, which runs the real CLIs. T3 Code's database does not replace the hooks, since it would cover only T3 Code; it adds the one thing they cannot say, which agent a chat started. Reading that from the delegated prompt and `T3CODE_THREAD_ID` was tried and dropped: it missed agents that had finished, chats that were stopped, and Codex, which runs every thread in one process. Codex and Antigravity read a hook's stdout as an answer, so the helper prints `{}` for them; Antigravity's `PreToolUse` is not used because its output is a permission decision. No sound. Clicking a row activates the agent's already running app by bundle id (Terminal, T3 Code, ChatGPT, Cursor, Antigravity); T3 Code has no thread deep link to open.
- **Music:** the vendored [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD-3, tag v0.9.0) in `/usr/bin/perl`, because an unentitled process gets no now-playing info from MediaRemote on macOS 15.4 and later (probed on macOS 27: nil in-process, full info through perl), it covers browser tabs, and it needs no permission. AppleScript to Music and Spotify was rejected for v1: it misses browsers and needs an Automation prompt per app. Stop is in the right-click menu; the page has previous, play/pause and next.
- **Replies:** each answer is a word in its row, and an answer that needs text is written on a line under it. Pills and a boxed field were tried first and crowded the row. The panel is key only while a reply is written. An answered row stays in its place, off the wings, until its agent moves on: if it left at once, the next row's Allow would slide under the pointer.
- **Look:** black and white with a single accent instead of a colour per phase and status, because five colours in a 32-point strip competed with each other. The Agents page is as tall as its list when it opens and then only grows, since a row cleared under the pointer would otherwise shrink the panel away from it and start the leave grace period. The tabs keep one order and place, where the chips before them reshuffled on each switch.
- **Status:** always the last tab and never in the closed notch, which stays for things that are happening. Watts come from the controller's `PSTR` key, because the battery's own telemetry updates only every 40 s or so and `powermetrics` needs root. Left out: temperatures (the sensor keys differ by chip; macOS's own thermal state stands in) and disk throughput (mounted disk images count twice).
- **Late constraints:** the ArcX layout (XcodeGen app + `NotchedKit` package, `Scripts/`, the Debug self-test) and testing in the Tart VM.

## Tradeoffs accepted

- We accept one `@Observable` property holding the whole state, which re-renders the root view on any change, in exchange for one owner and a trivial `next != state` check. Changes happen on crossings and dial steps, not every frame.
- We accept a transparent panel permanently over about 410×180 pt at the top of the screen, click-through whenever the pointer is off the shape, in exchange for animation that never fights a window resize.
- We accept that the glance wings cover menu-bar space beside the notch while a timer runs.
- We accept that sleep does not pause the timer; if it ends during sleep, it rings on wake.

## Alternatives considered

- **Resize the panel per layout.** Hides less: the window frame and the SwiftUI shape become two animations that must stay in step, and hover still needs the global monitor while closed.
- **An observable object per concern** (a timer model with its own `Timer`, a hover controller with delayed tasks). The cross-cutting rules (opening silences the alert, a drag holds the panel open, pause after the deadline) would live in callbacks between objects, and nothing could be tested without a window.
- **A reducer that returns effects.** Every effect becomes edge-triggered, so duplicates and losses need bookkeeping. Projecting level-triggered state gives idempotence for free.

## Open questions and risks

- Music depends on `/usr/bin/perl` being allowed to load an ad-hoc signed framework and to read MediaRemote. If a macOS update closes that, the stream reports nothing and music silently disappears; the timer and agents are unaffected. A fallback through AppleScript (Music and Spotify only, behind a click) is the follow-up.

- Do menu-bar items beside the physical notch still get every click under the transparent canvas at `.statusBar` level? Verified in the VM only for the fallback pill; needs a check on a notched MacBook.
- Should an idle notch on an external display show the pill, or nothing until a timer runs?
- Should Done ever clear itself, or stay until dismissed (as now)?

## Next implementation step

Use it on the notched MacBook for a day; check menu-bar clicks beside the notch and full-screen Spaces first.

# Guide

What each part of the notch shows, and where its figures come from.

## Opening and closing

Click the notch to open it. Move the pointer away and it closes by itself. Right-click the open notch for the menu.

Without a notch (an external display, a closed lid), Notched lives in a small pill at the top centre of the screen.

## The timer

<img src="images/timer-tape.gif" width="600" alt="The tape of minutes sliding from 20 to 30, catching on 25 while its number grows">

- **Length.** Drag the tape of minutes, or scroll over it, from 1 to 180. It catches lightly at every fifth minute, and that number grows as it passes the middle. Or click a preset: 25, 50 or 90 for a focus, 5, 10 or 15 for a break.
- **The ruler.** An open run is a row of notches, about one a minute, with a taller one on round minutes. The orange notch is now.
- **Breaks.** A break follows each focus, a fifth as long (10 minutes after a 50, 5 after a 25) unless you set your own. When a phase ends, the next one is already selected, so starting it is one click.
- **Done.** The end is silent: the dial turns orange and pulses until you open the notch.
- **Sleep** does not pause the timer. 25 minutes means 25 real minutes.

## The closed notch

<img src="images/closed.png" width="484" alt="The closed notch: two agents working on the left, and one that needs you in orange on the right">

- **Timer.** A small dial fills up on the left, and the time left shows on the right.
- **Agents.** It counts the sessions that are working and the ones that need review.
- **Music.** Artwork and a moving waveform. When the timer and agents both have something to show, music moves to its tab in the open notch. Paused music stays for 5 seconds when there is room.

## Agents

The page groups sessions under Needs you, Working and Completed. [Coding agents](coding-agents.md) covers setup, what each agent reports, and when a row leaves.

## Music

The page shows what is playing in Spotify, Music, a browser tab or another player, with playback, seeking and volume. The volume is the Mac's output volume, not the player's. To stop playback, right-click the open notch.

Notched reads this through [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter), vendored in `Vendor/MediaRemoteAdapter`. macOS 15.4 and later answer the private MediaRemote framework only for Apple's own programs, so the adapter runs inside `/usr/bin/perl`. It needs no permission. If a macOS update closes that path, music disappears from the notch and the timer works as before.

### Save to a playlist

While [yt-rust](https://github.com/andrewv426/yt-rust) plays, the music page has a save button beside the player's name. It lists your YouTube playlists. Pick one and yt-rust adds the song.

yt-rust does the saving with its own Google sign-in, so Notched holds no credential. Other players, including YouTube Music in a browser, do not get the button, because their now-playing report has no video ID.

## Status

The page shows CPU, memory, power, storage and network. Pick one for its last five minutes and its details, such as load per kind of core, swap, battery health, or the watts the whole Mac draws.

A figure turns orange only when it needs you:

- the Mac runs hot
- memory is critically short
- the battery is at 10% or less and not plugged in
- the disk has under 5% free

### How the figures are read

The page needs no permission. It reads the kernel's own counters: every second while the page shows, every five seconds otherwise.

The watts come from the system management controller, which Apple does not document. A Mac without that sensor shows its battery there. One without a battery either has no Power figure.

### By app

Choose **By app** to see which apps use the picked figure, largest first. Helper processes count under their app, and macOS's own processes are one row.

The list is read every five seconds, only while the Status page shows, so it is ready when you open it. Some of it is narrower than the figure above it:

| List | Read from | What it leaves out |
|---|---|---|
| CPU | `ps` | the kernel, and processes that have just quit |
| Memory | the kernel for your own processes, `top` for the others | nothing, but the others' figures can be a minute old |
| Power | the kernel's count of processor energy, for your own processes | the screen, GPU and radios, and other users' processes |
| Storage | Spotlight's size of each app | documents, data and caches |
| Network | `nettop` | connections that closed between two readings |

`nettop` lists each process's open connections. Notched uses them only to work out rates, and keeps them in memory.

# Notched

A timer that lives in your MacBook's notch.

- **Click the notch** and it opens into a timer. Pick Focus 50, Focus 25, Break or Custom, then press play. For Custom, type minutes (45 → 45:00) and press Return. Move the pointer away and the notch closes by itself.
- **Glance while it runs.** Closed, the notch grows thin wings: a progress ring on the left, the time left on the right.
- **Pomodoro.** A break follows each focus: 10 minutes after a 50, 5 after a 25. When a phase ends, the next one is already selected, so starting it is one click.
- **Done.** Silent: a dot pulses in the wings until you open the notch.
- **Music.** While something plays (Spotify, Music, a browser tab), the closed notch shows the artwork on the left and a moving waveform on the right. Click it for the music page: title, artist and the app it plays in, previous, play/pause and next, a bar to click or drag to seek, and a slider for the Mac's volume. A running or paused timer keeps the wings; music then sits behind the chips in the open notch's top strip. Paused music stays in the wings for 5 seconds.
- **Save to a playlist (yt-rust).** While [yt-rust](https://github.com/andrewv426/yt-rust) plays, the music page has a save button. It lists your YouTube playlists; pick one and yt-rust adds the song. yt-rust does the saving with its own Google sign-in, so Notched holds no credential. Other players, including YouTube Music in a browser, do not get the button: their now-playing report has no video id.
- Without a notch (an external display, a closed lid), it lives in a small pill at the top centre of the screen.
- Sleep does not pause the timer: 25 minutes means 25 real minutes.

Right-click the open notch to stop playback or quit.

Notched reads what is playing through [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter), vendored in `Vendor/MediaRemoteAdapter`. macOS 15.4 and later answer the private MediaRemote framework only for Apple's own programs, so the adapter runs inside `/usr/bin/perl`. Nothing asks for a permission. If a macOS update closes that path, music disappears from the notch and the timer works as before.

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
  Notch/                    controller, panel, views
  Media/                    the now-playing source, the Mac's volume, artwork, the command sink
  Debug/                    the in-app self-test (Debug builds only)
Packages/NotchedKit/
  Sources/NotchedCore/      every rule: countdown, phases, opening, typing, music, layout geometry
  Tests/                    unit tests
Vendor/MediaRemoteAdapter/  mediaremote-adapter at a pinned commit (Scripts/vendor-mediaremote-adapter.sh)
Scripts/                    verify.sh, selftest.sh, vm-selftest.sh, fixture-player/
docs/architecture.md        how the pieces fit, and why
```

## Testing

| Command | Runs |
|---|---|
| `./Scripts/verify.sh` | Package build, all tests, app build, disk image |
| `./Scripts/verify.sh --ui` | The above, plus the in-app self-test in the background |
| `Scripts/vm-selftest.sh` | `verify.sh` inside the Tart VM, then the self-test in the foreground there, so the keyboard-focus checks run too, then the live media check: the real adapter against a fixture player, which must receive every playback command, and the VM's volume |

The self-test drives the real panel with synthetic pointer events, key presses and now-playing events, waits on the real deadline alarm, and renders the panel to PNG files in `.build/selftest/`. In the background it uses an off-screen synthetic notch, never takes the keyboard, and never reads or controls a real player or the volume. The live media check refuses to run anywhere but a virtual Mac.

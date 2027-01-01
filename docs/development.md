# Development

How to build, run and test Notched. Read [architecture.md](architecture.md) for the design and [CONTRIBUTING.md](../CONTRIBUTING.md) for commit, PR and placement rules.

## Requirements

macOS 26 or later on Apple silicon, Xcode 26, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

## Build and run

```bash
./Scripts/verify.sh --no-dmg
```

```bash
open .build/xcode/Build/Products/Debug/Notched.app
```

`verify.sh` generates the Xcode project, builds everything and runs the tests. To work in Xcode, run `xcodegen generate` and open `Notched.xcodeproj`.

## Package and install

| Command | Does |
|---|---|
| `Scripts/package.sh` | Builds a Release app, wraps it in `.build/Notched-<version>.dmg`, and installs it from that image into `/Applications`, so you can open it from Spotlight |
| `Scripts/package.sh --no-install` | Builds the image only |
| `./Scripts/verify.sh` | Runs the checks, then `Scripts/package.sh` |
| `./Scripts/verify.sh --no-dmg` | Runs the checks only |

If a copy from `/Applications` is running, an install quits it first and starts it again after.

The app is ad-hoc signed and not notarized, so it opens on the Mac that built it. On another Mac, Gatekeeper blocks a downloaded copy until it is allowed in System Settings > Privacy & Security.

## Testing

| Command | Runs |
|---|---|
| `./Scripts/verify.sh` | Package build, all tests, the hooks script test (temporary files only), app build, disk image and install |
| `./Scripts/verify.sh --ui` | The above, plus the in-app self-test in the background |
| `Scripts/verify-lineage.sh` | A search of every order of T3 Code agent events |
| `Scripts/agent-hooks-live.sh` | One short real turn in each installed agent, with temporary hooks, checking what each one reported. It costs a few tokens |
| `Scripts/vm-selftest.sh` | `verify.sh` inside a Tart VM, then the self-test in the foreground there, on a real screen, then the live media check: the real adapter against a fixture player, which must receive every playback command, and the VM's volume |

The self-test drives the real panel with synthetic pointer, drag, scroll and now-playing events, waits on the real deadline alarm, and renders the panel to PNG files in `.build/selftest/`. In the background it uses an off-screen synthetic notch, never reads or controls a real player or the volume, and shows made-up figures on the Status page. One check reads this Mac's own figures and tests that they are plausible. The live media check refuses to run anywhere but a virtual Mac.

## Layout

```
App/                        the macOS app
  Notch/                    controller, panel, pages, and the shared look (Style, Glyph, Notches)
  Agents/                   the agent inbox watcher and the focuser
  Media/                    the now-playing source, the Mac's volume, artwork, the command sink
  Setup/                    the right-click menu's setup items: agent hooks and Open at Login
  System/                   reads the Mac's load, memory, power, storage and traffic
  Debug/                    the in-app self-test (Debug builds only)
  AppIcon.icon              the app icon; open it in Icon Composer
Agent/                      notched-agent, the hook helper (embedded in Notched.app/Contents/Helpers)
Shared/                     process-table lookups used by the app and the helper
Packages/NotchedKit/
  Sources/NotchedCore/      every rule: countdown, phases, opening, agents, music, the Mac's status, layout geometry
  Tests/                    unit tests
Vendor/AgentLogos/          agent icon sources and license
Vendor/MediaRemoteAdapter/  mediaremote-adapter at a pinned commit (Scripts/vendor-mediaremote-adapter.sh)
Scripts/                    build, test, packaging and hook scripts; each one explains itself at the top
docs/                       this folder
```

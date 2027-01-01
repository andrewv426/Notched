# Contributing

## Before you commit

```bash
./Scripts/verify.sh          # package build, all tests, app build, disk image, install into /Applications (--no-dmg skips both, and the release check)
./Scripts/verify.sh --ui     # also the in-app self-test (in the background)
Scripts/vm-selftest.sh       # the self-test in the foreground in the Tart VM
```

Warnings are errors in every target.

## Commits

```
type(scope): summary in the imperative, 72 characters at most
```

| Type | Use it for |
|---|---|
| `feat` | A capability a user can now see |
| `bug` | A fix for behaviour that was wrong |
| `perf` | Faster or lighter with the same behaviour |
| `refactor` | Restructuring with no behaviour change |
| `test` | Tests, fixtures or the verify gate only |
| `docs` | Documentation and templates only |
| `build` | Project config, dependencies, build scripts |
| `chore` | Anything else that does not touch shipped code |

Scopes are optional: `core`, `panel`, `app`.

Keep one logical change per commit, and make each commit build on its own. Turn on the commit message template once per clone:

```bash
git config commit.template .gitmessage
```

## Pull requests

The title follows the commit format. Fill in the description from [the template](.github/pull_request_template.md): what changes, why, a table of changed files, visuals for UI changes (the self-test writes PNGs to `.build/selftest/`), and how it was checked, including what was not tested.

## Releases

A release is a disk image on GitHub Releases: Apple silicon only, ad-hoc signed and not notarized. Never sign it with a certificate, because a certificate names its owner.

1. Raise `MARKETING_VERSION` in `project.yml` in its own PR and merge it.
2. On an up-to-date `main` with no local changes, run `Scripts/release.sh`. It builds from scratch, runs `Scripts/release-check.sh` on the image and writes the `.sha256` beside it. The check refuses a build that other processes can attach to, that is not hardened, that has a second architecture or a certificate, or that contains a name, path or email address from your Mac.
3. Run `Scripts/release.sh --draft`. It builds again and puts the image, the checksum and short notes in a draft release. It never publishes.
4. Download the image from the draft with a browser, on a Mac or account that has never run Notched. Open it through System Settings › Privacy & Security › Open Anyway, and check that the timer and music work.
5. Publish the draft on GitHub, which creates the tag.

`Scripts/release.sh --rehearsal` tries all of this from any branch. Its image goes to `.build/rehearsal/` and is never uploaded.

## Where things go

| Change | Place | Test it in |
|---|---|---|
| Timer, phases, open/close, durations, agent status, music, wing priority, layout sizes, anything a rule decides | `Packages/NotchedKit/Sources/NotchedCore` | `NotchedCoreTests` |
| Reading the agent inbox, bringing an agent's app forward | `App/Agents/` | `App/Debug/SelfTest.swift` |
| T3 Code's chats and the agents they started | `Packages/NotchedKit/Sources/NotchedCore/Agents/` (`T3Store`, `T3Lineage`) | `NotchedCoreTests`, `Scripts/verify-lineage.sh` |
| Now-playing rules, the adapter's line format | `Packages/NotchedKit/Sources/NotchedCore/Media/` | `NotchedCoreTests` |
| Running the adapter, CoreAudio volume, artwork | `App/Media/` | `Scripts/vm-selftest.sh` (live media check) |
| yt-rust's control protocol and socket client | `Packages/NotchedKit/Sources/NotchedCore/Media/` (`YtRustWire`, `YtRustSocket`) | `NotchedCoreTests` |
| Rates, history, units and warnings on the Status page | `Packages/NotchedKit/Sources/NotchedCore/System/` | `NotchedCoreTests` |
| Reading the kernel, IOKit and the disk | `App/System/` | `App/Debug/SelfTest.swift` |
| The vendored adapter | `Vendor/MediaRemoteAdapter/`, only through `Scripts/vendor-mediaremote-adapter.sh` | `Scripts/vm-selftest.sh` |
| Each agent's hook payload and events | `Packages/NotchedKit/Sources/NotchedCore/Agents/HookMapping.swift` | `NotchedCoreTests` |
| The setup items of the right-click menu and what their dialogs say | `App/Setup/`, `Packages/NotchedKit/Sources/NotchedCore/Setup/` | `NotchedCoreTests`, `App/Debug/SelfTest.swift` |
| The hook helper and the hooks installer | `Agent/main.swift`, `Scripts/agent-hooks.sh` | `App/Debug/SelfTest.swift`, `Scripts/agent-hooks-test.sh` |
| The panel, mouse monitors, screen and wake observers | `App/Notch/NotchController.swift`, `NotchPanel.swift` | `App/Debug/SelfTest.swift` |
| A colour, an animation, an icon, the notch meter | `App/Notch/Style.swift`, `Glyph.swift`, `Notches.swift` | `App/Debug/SelfTest.swift` snapshots |
| A page of the open notch | `App/Notch/TimerPage.swift`, `MusicViews.swift`, `AgentPage.swift`, `StatusPage.swift` | `App/Debug/SelfTest.swift` snapshots |
| The closed notch | `App/Notch/NotchView.swift` | `App/Debug/SelfTest.swift` snapshots |
| What a build must not contain before it is given to anyone | `Scripts/release-check.sh` | `Scripts/release-check-test.sh` |

Rules belong in the package, where they run headless in milliseconds. `App/` turns input into `NotchEvent`s and matches AppKit to `NotchState`'s projections; it makes no decisions. If you are about to write an `if` about timer or opening behaviour in `App/`, it belongs in `NotchState.reduce`.

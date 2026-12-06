# Triage labels

This file maps canonical triage roles to the label strings of `jdrly/swg-on-mac`, and lists the
type and area labels next to them.

## Triage state (exactly one on an open issue)

| Label in mattpocock/skills | Label in our tracker | Meaning                                          |
| -------------------------- | -------------------- | ------------------------------------------------ |
| `needs-triage`             | `needs-triage`       | The maintainer needs to evaluate this issue      |
| `needs-info`               | `needs-info`         | Waiting on the reporter for more information     |
| `ready-for-agent`          | `ready-for-agent`    | Fully specified, ready for an AFK agent          |
| `ready-for-human`          | `ready-for-human`    | Needs a human: a decision, hardware or the game  |
| `wontfix`                  | `wontfix`            | Will not be actioned                             |

An issue is `ready-for-agent` only when its verification can be done without a person at the Mac;
anything that needs a server played, a real GPU run or a maintainer's decision is
`ready-for-human`.

## Type (exactly one)

| Label           | Meaning                                                  |
| --------------- | -------------------------------------------------------- |
| `bug`           | Something doesn't work as documented                     |
| `enhancement`   | New or better behaviour                                  |
| `documentation` | Only the docs change                                     |
| `performance`   | Frame rate, stutter, pacing                              |

## Area (one or more)

| Label            | Meaning                                                                  |
| ---------------- | ------------------------------------------------------------------------ |
| `area:app`       | Native SwiftUI app, main window, Settings, server management             |
| `area:servers`   | Server instance profiles, launcher compatibility, installer flows        |
| `area:engine`    | Wine engine, Wine Mac driver patches, `ntdll`, Game Mode, prefix setup   |
| `area:d9mt`      | Direct3D 9 to Metal driver (`jdrly/d9mt`) and pin                        |
| `area:mullion`   | Direct3D 12 to Metal driver (`jdrly/mullion`) and pin                    |
| `area:logs`      | Collect Logs, Debug Logging, session reports                             |
| `area:release`   | Build, signing, notarization, Sparkle updates, CI, release notes         |

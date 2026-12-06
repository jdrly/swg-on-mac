# SWG on Mac agent guidance

SWG on Mac is a universal native macOS app for playing Star Wars Galaxies community servers on
Apple Silicon Macs. It builds on [`jdrly/swgl-on-mac`](https://github.com/jdrly/swgl-on-mac)'s SWG
Wine/macOS foundation, adopts its own native SwiftUI app modeled after
[`jdrly/swtor-on-mac`](https://github.com/jdrly/swtor-on-mac) so players are not locked into a
single server, and ships both **d9mt** (Direct3D 9 to Metal) and **Mullion** (Direct3D 10, 11 and
12 to Metal) so servers running either DirectX 9 or DirectX 12 clients work out of the box.

Work one prepared issue at a time, within its scope and acceptance criteria, and take the next
one only after this one meets the Definition of Done in [`CONTRIBUTING.md`](CONTRIBUTING.md).

The documentation is the source of truth and should answer scope and design questions:
[`CONTEXT.md`](CONTEXT.md), the decisions in [`docs/adr/index.md`](docs/adr/index.md),
[`docs/TEST-SERVERS.md`](docs/TEST-SERVERS.md) and the [README](README.md). Look the answer up
there before asking or choosing an approach of your own.

## Reference repositories

- `jdrly/swgl-on-mac` (GitHub): SWG-specific foundation (Wine setup, `d3dx9_31.dll`, `winemac`
  mouse-look/input patches, Game Mode bundle, log redaction, SWG Legends quirks).
- `../swtor-on-mac` (`jdrly/swtor-on-mac`): native SwiftUI app architecture (`src/native/`),
  `som.sh` `@phase`/`@step` command protocol, per-renderer settings, sandbox testing, Sparkle
  updates, and bundled/signed Mullion ([ADR 0009](../swtor-on-mac/docs/adr/0009-dx12-in-releases-and-bundled-mullion.md)).
- `../d9mt` (`jdrly/d9mt`): Direct3D 9 to Metal graphics driver.
- `../mullion` (`jdrly/mullion`): Direct3D 10, 11 and 12 to Metal graphics driver.

## Working rules

- Never change, redistribute or commit any SWG server's launcher, installer, game client, game
  assets, account credentials or signing material. Local test installers live strictly inside the
  gitignored `work/` directory (see `work/test-servers/`).
- macOS runtime scripts run under macOS's `/bin/bash` 3.2: no bash 4 features.
- Test install/setup/wrapper logic in a sandbox, never against a real install, and never start a
  game or a Wine window on the maintainer's Mac while they may be playing.
- Work on a branch and open a pull request into `main`. Never push directly to `main`, tag, or
  create releases, issues or labels without the maintainer's approval.

## Agent skills

### Issue tracker

GitHub issues in `jdrly/swg-on-mac`. See [`docs/agents/issue-tracker.md`](docs/agents/issue-tracker.md).

### Triage labels

Vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`, plus
type and `area:` labels. See [`docs/agents/triage-labels.md`](docs/agents/triage-labels.md).

### Domain docs

Single context: root `CONTEXT.md` plus `docs/adr/`. See [`docs/agents/domain.md`](docs/agents/domain.md).

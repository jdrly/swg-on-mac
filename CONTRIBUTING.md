# Contributing

Thanks for helping with SWG on Mac.

By contributing you agree that your contribution is licensed under the [zlib license](LICENSE),
like the rest of the code; changes to patches in `patches/` modify Wine and stay under Wine's
LGPL-2.1-or-later.

## Before you start

```bash
gh auth status   # GitHub authentication
```

Read [CONTEXT.md](CONTEXT.md). Without it you are likely to introduce synonyms that come back in
review.

## Sources of truth and reading order

1. **[CONTEXT.md](CONTEXT.md)**: the terms to use.
2. **[docs/adr/](docs/adr/index.md)**: accepted decisions. An ADR with status `accepted` is the
   target contract even when the code differs. Record the difference as a gap; **don't weaken an
   ADR to match the current code**.
3. **[README.md](README.md)** and **[docs/TEST-SERVERS.md](docs/TEST-SERVERS.md)**: current scope,
   architecture and test server findings.

If two sources conflict, report the conflict instead of silently choosing one.

## Issues

- Every non-trivial change starts from an issue.
- Titles use `Context: Actionable result`, for example
  `Server manager: Add installer runner for custom SWG servers`. The issue, the pull request and
  the squash commit carry the same title.
- The area is a label, never a title prefix (see
  [docs/agents/triage-labels.md](docs/agents/triage-labels.md)).
- *Affected areas* lists only paths you have verified in the repository.

## Branches

- Never push directly to `main`. Every change goes through a pull request into `main`.
- Name the branch `<type>/<issue>-<short-description>`, in English `lower-case-kebab-case`, for
  example `feat/12-mullion-driver-switch`. Types: `feat`, `fix`, `perf`, `test`, `chore`, `docs`.
  A change without an issue leaves out the number.
- One branch is one issue.

## Commits

- Write commit messages in **English**, in the imperative (`add`, `fix`, `remove`; not `added` or
  `adding`).
- The subject follows `Context: what the commit does`. No emoji, no scope tags.
- Add a body when the why isn't obvious: the evidence, what was measured, what was not done.

## Pull requests

- The PR title is identical to the issue title.
- Keep the PR a **draft** until it meets the Definition of Done.
- Keep changes focused and update `README.md`, `CONTEXT.md` or `docs/` when behaviour or terms
  change.
- Every PR gets an independent review before squash-merging into `main`, once there are no open
  `Blocker` or `High` findings and CI checks are green.

## Definition of Done

- Acceptance criteria of the issue are met and verified (sandbox tests on Linux/macOS, plus Mac
  verification where hardware or a real game client is required).
- Shell scripts pass `shellcheck` and stay compatible with macOS `/bin/bash` 3.2.
- No server installers, game files, account credentials or signing material are committed.
- Documentation and `CONTEXT.md` are up to date.

# Contributing to daVinci

This page is for anyone about to open an issue, a discussion or a pull request. Code contributors should also read [AGENTS.md](AGENTS.md) and the [architecture](docs/architecture.md).

> [!NOTE]
> daVinci has one maintainer. Reading this page first is the fastest way to get a change accepted.

## The rule that matters most

You must understand every line you submit, and you must be able to explain how it fits the system without asking a tool.

Most of daVinci is written with coding agents, and that is welcome. The person who opens the pull request is still its author and answers for all of it. A pull request whose author can't explain it is closed. See [working with coding agents](#working-with-coding-agents).

## First-time contributors

Everyone is welcome. You don't need permission, an invitation or an assigned issue to start.

1. Pick something: an open issue, a bug you hit, or a small improvement.
2. Fork, branch from `main`, and open a pull request. A draft is fine.
3. A maintainer approves CI for your pull request, reviews it, and merges it when it's ready.

Pull requests stay open while they're being worked on; nothing closes them automatically. If one goes quiet for a long time, a maintainer may ask whether you're still on it before closing it.

## Quick guide

### I want to help

Read [where daVinci is going](docs/product.md#where-davinci-is-going) first. Then start with [Milestone G: Open work](docs/phases.md#milestone-g-open-work) or [Milestone H: The agent workspace](docs/phases.md#milestone-h-the-agent-workspace) in the phases. Each task there links an issue with owned paths and acceptance checks, grouped by area: terminal fidelity, agent control, reliability and cleanup. Any other open issue is fine too. Start with a [`good first issue`](https://github.com/aaravbangsmetal/daVinci/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22good%20first%20issue%22) or [`help wanted`](https://github.com/aaravbangsmetal/daVinci/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22help%20wanted%22) filter if you like. You don't need to be assigned: say on the issue that you're on it if you want, and open a pull request.

### I found a bug

Search open and closed issues first. If someone has already reported it, add a reaction instead of a "me too" comment: every comment notifies everyone on the thread. If it is new, open a bug report and fill in the template completely.

### I have an idea

Search existing issues and discussions first. Then start a discussion in [Ideas](https://github.com/aaravbangsmetal/daVinci/discussions/new?category=ideas). When an idea is agreed and well defined, a maintainer turns it into an issue.

### I have a question

Start a discussion in [Q&A](https://github.com/aaravbangsmetal/daVinci/discussions/new?category=q-a). Questions in issues are closed.

### I already wrote a change

Open the pull request. Link the issue if there is one. For a small fix with no issue, explain the problem in the pull request itself. For a larger feature, a short discussion first saves you from building something that doesn't fit.

### I found a security problem

Never open a public issue. Follow [SECURITY.md](SECURITY.md).

## How work moves

### Issues are actionable

The tracker holds only work that is understood and ready to start. A bug with a complete report qualifies. Ideas and open questions live in Discussions until they are.

### A pull request implements an issue

Link the issue with `Fixes #123` when there is one. Small fixes can stand on their own. Larger features are easier to agree on in a discussion first.

## Find work

1. Start from [Milestone G](docs/phases.md#milestone-g-open-work) or [Milestone H](docs/phases.md#milestone-h-the-agent-workspace). Issues labelled `help wanted` are open to contributors; issues labelled `maintainer` (interface and release work) are the maintainer's. Or look for [`good first issue`](https://github.com/aaravbangsmetal/daVinci/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22good%20first%20issue%22) or [`help wanted`](https://github.com/aaravbangsmetal/daVinci/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22help%20wanted%22), or any open issue. For a phase task, check its dependencies.
2. Check whether someone already has an open pull request for it. If they do, pick something else or offer to help on theirs. Saying "I'm on this" on the issue is welcome but not required.
3. Start a fresh branch from `main`. If you lack write access, push the branch to your fork and open the PR against daVinci's `main`. Opening a draft early lets others see what you're working on.

Use the [issue chooser](https://github.com/aaravbangsmetal/daVinci/issues/new/choose) for bug reports and implementation tasks. Search for duplicates first. Report vulnerabilities privately through [SECURITY.md](SECURITY.md).

## Open and track a pull request

- Follow the [PR template](.github/pull_request_template.md). State what changed, why, and how you verified it. Include the phase task ID, base commit, owned paths and interface changes when applicable.
- Use `Fixes #123` or `Closes #123` in the PR description when merging to `main` should close the issue. Use `Refs #123` for partial work or a related issue that should stay open.
- Keep blockers and handoff notes on the linked issue or PR. If you stop working on it, say so there so someone else can pick it up. Open follow-up issues for work left outside the PR and link them in the PR.
- Use [phases](docs/phases.md) to track completed phase tasks and open PRs to track work in progress. Follow [coordination](docs/coordination.md) for ownership and shared contracts.
- A maintainer approves CI for pull requests from forks, then reviews and merges them.

## Working with coding agents

Most changes here are written by coding agents. That is welcome, and the person who opens the PR is still its author.

- Point the agent at [AGENTS.md](AGENTS.md) and the skill for its area before it writes code.
- One agent, one issue, one branch, one PR. Don't let an agent bundle unrelated fixes, reformat untouched code or rewrite docs it wasn't asked to change.
- Read the whole diff before you open the PR, and be ready to answer review questions about it yourself.
- Name the agent and model in the PR template.
- Agents open and update their own PRs and comment on their own issues. They never merge, approve, enable auto-merge, close or edit other people's issues and PRs, or push to someone else's branch.
- Changes to `.github/`, `scripts/check`, build files, `include/`, `docs/protocol.md` or dependencies need a maintainer's agreement on the issue first.

## A change is ready when

- It meets the agreed acceptance criteria. For a phase task, check off only that task once its **Done when** conditions pass.
- Tests cover success, failure and boundary cases. Bug fixes include a regression test.
- Relevant checks in [testing](docs/testing.md) pass.
- Affected docs change in the same PR.
- The PR states what was run and what was not.

Use macOS 14 or later, the exact Zig version in [.zig-version](.zig-version), and Apple's Command Line Tools. Full Xcode is optional for GPU profiling, Instruments and UI tests.

Run `scripts/check` before marking a PR ready. It runs what CI runs. Record results and any checks that couldn't run. A maintainer reviews the PR and verifies the applicable checks before squash merging. `main` requires the `check` job to pass before anything merges.

UI changes follow [Design and UI changes](#design-and-ui-changes). Performance claims need before/after numbers, hardware and method.

## Design and UI changes

- Read [design](docs/design.md) before touching a view.
- Every new surface needs a recipe in `docs/design.md` and tokens in `DesignTokens.swift`; document new tokens in the same PR.
- `scripts/design-lint` passes. Remove baseline lines for violations you fix.
- Attach captures in light and dark at 2×, with before/after when chrome changes.
- Check the accessibility and appearance matrix in `docs/design.md`: Increase Contrast, Reduce Motion, 1× and 2×, VoiceOver, full screen and split screen.
- Implement Apple's platform patterns; do not copy another product's layout. See [originality](#originality).

## Architecture decisions

Add an entry to [decisions](docs/decisions.md) before implementing a change to process ownership, protocol, persistence format, a dependency or a security boundary.

## Originality

Studying published behavior and architecture is fine. Copying is not.

- Write implementations from our docs, operating-system documentation, protocol specifications and public library APIs.
- Do not paste or translate source from another terminal or multiplexer, including code with a permissive license.
- Do not copy names, icons, themes, text, layouts or other distinctive presentation.
- Use a dependency through its public API and retain its license notice. Name it only where necessary: imports, build metadata, attribution and technical integration docs.
- Do not describe daVinci as a version, clone or replacement of another product.
- Disclose the source and license of any third-party material.
- You are responsible for AI-generated code. Understand it, test it and confirm its origin is acceptable.

Contributions are licensed under the repository's [MIT license](LICENSE).

## Names

[Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary`, lowercase, imperative, no period.

| Type | For |
|---|---|
| `feat` | new behavior |
| `fix` | bug fix |
| `perf` | speed or memory |
| `refactor` | no behavior change |
| `test` | tests only |
| `docs` | documentation only |
| `build` | build system or dependencies |
| `ci` | CI configuration |
| `chore` | anything else |

Scopes: `pty`, `terminal`, `protocol`, `model`, `persist`, `daemon`, `client`, `cli`, `app`, `renderer`, `browser`, `remote`, `build`, `ci`.

- **Branch:** `<type>/<task-id>-<slug>`, e.g. `feat/p1.1-pty-spawn`. For maintenance outside a phase, use `<type>/issue-<number>-<slug>`.
- **Commits on a branch:** many small Conventional Commits, e.g. `feat(pty): open master nonblocking`, `test(pty): cover exit drain`.
- **PR title** (becomes the squash commit on `main`): Conventional Commit with the phase task ID when applicable, e.g. `feat(pty): spawn shells in PTYs (P1.1)`.
- Breaking change: `!` after the type and a `BREAKING CHANGE:` footer.

## Merging

Commit freely on your branch. Keep PRs small.

Only maintainers merge. A PR merges into `main` by squash once `check` passes and every review thread is resolved. Merged branches are kept; never reuse one.

## Review

Reviewers check correctness, ownership, bounds, failure cleanup, compatibility and tests, in that order. Protocol, security and persistence changes need maintainer approval.

Report vulnerabilities through [SECURITY.md](SECURITY.md), never a public issue.

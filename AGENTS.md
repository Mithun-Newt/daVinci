# Agent guide

daVinci is the workspace where people and their agents work, on the Mac: a macOS-only multiplexer for terminals, browser panes and, next, files and other machines' screens. The daemon and CLI are Zig; the app is Swift, AppKit, Metal and WebKit for browser panes. This is not a Node project. Where it's going: [product](docs/product.md#where-davinci-is-going) and [D105](docs/decisions.md).

## Before editing

1. Read [architecture](docs/architecture.md), then the doc for your area. For any UI change, read [design](docs/design.md).
2. Take one task from [phases](docs/phases.md#start-here), from Milestone G (open work) or H (the agent workspace), or use the tracking issue for maintainer-approved work outside a phase. Issues labelled `maintainer` are interface work for the maintainer. Follow [coordination](docs/coordination.md).
3. Load the matching skill:

| Task | Skill |
|---|---|
| PTYs, event loop, sessions, persistence | `.agents/skills/daemon-core/SKILL.md` |
| libghostty-vt, snapshots, mirroring | `.agents/skills/terminal-engine/SKILL.md` |
| App, input, rendering, browser panes | `.agents/skills/macos-client/SKILL.md` |
| Any wire or C ABI change | `.agents/skills/protocol-change/SKILL.md` |
| Before handing work off | `.agents/skills/verify-change/SKILL.md` |

## Rules that must not be broken

1. Only `davincid` owns PTYs and child processes.
2. Output, resize and reset share one ordered sequence per pane.
3. Only the daemon's terminal replies to program queries. Mirrors never write replies or perform side effects.
4. The daemon never waits for a client. Every queue is bounded; an overrun client resynchronizes.
5. Keep draining a PTY even when nobody is attached. Drain it before treating child exit as final.
6. Use libghostty-vt's public C API only. No `ghostty.h`, internal modules or forks.
7. The daemon links no AppKit, WebKit, scripting runtime, plugin host or network listener.
8. Terminal output, web pages, snapshots and socket input are untrusted.
9. Never log terminal contents, input, environment values or tokens.
10. Do not copy code, assets, text or distinctive UI from other terminal or multiplexer projects. See [CONTRIBUTING](CONTRIBUTING.md#originality).
11. The daemon encodes keys, mouse, paste and focus. Clients send events.
12. A remote daemon is untrusted and SSH is its only transport. Keep the protocol transport-neutral.
13. On attach: apply size, snapshot, subscribe, in one loop turn.
14. Chrome uses AppKit/SwiftUI controls and the tokens in [design](docs/design.md). Do not hand-draw a control, material, shadow or border; do not invent a font size, radius, spacing or colour. A UI change without light/dark captures and a passing `scripts/design-lint` is not ready.

## Working rules

- One task per branch. Stay inside its owned paths. Name branches, commits and PRs as in [CONTRIBUTING](CONTRIBUTING.md#names); flip only that task's checkbox, only when its **Done when** passes.
- Search for an existing issue or open one using the appropriate template. When opening a PR, fill out the [PR template](.github/pull_request_template.md), link the issue, and report local check results before marking the PR ready. Record blockers and follow-ups on the issue or PR.
- `docs/protocol.md`, `include/` and build files are shared contracts. Change them in a separate PR first.
- Every new surface ships with its agent path (MCP tool, CLI command, endpoint method) in the same change, and works without a mouse ([D105](docs/decisions.md)).
- Don't add a dependency without a decision entry and a license notice.
- A comment explains why. Names explain what.
- Report what you ran and its result. Never claim an unrun test passed.
- `docs/evidence.md` separates measurements from assumptions. Keep it that way.
- daVinci is built for agents too. A new user-facing action, setting or piece of state gets its agent path (registry entry, schema key or state field) in the same PR. See [agents](docs/agents.md).
- Before starting, check for an open PR on the same issue or task and pick other work if there is one. Follow [CONTRIBUTING](CONTRIBUTING.md#working-with-coding-agents).
- Never merge, approve, enable auto-merge, or close or edit an issue or PR you didn't open. Maintainers merge.

## Commands

Requires Zig 0.17.1 (`.zig-version`) and Command Line Tools. Targets macOS 14 or later.

- `zig build`: build `davincid`, `davinci` and `libdavinci_client.a` into `zig-out/`.
- `zig build test`: run unit tests for every module.
- `zig build fmt-check`: fail on unformatted `src/`, `build.zig` or `build.zig.zon`; `zig fmt src build.zig build.zig.zon` fixes them.
- `zig build -Dtarget=x86_64-macos`: Intel cross-build.
- `scripts/design-lint`: fail on a UI pattern banned by [design](docs/design.md) that is not in `scripts/design-lint.baseline`; `--update-baseline` rewrites the baseline after a fix.
- `scripts/design-shot`: light/dark captures of the dev build. Not yet added; the work that adds it updates this line.
- `scripts/check`: everything CI runs (`.github/workflows/check.yml`): format, build, test, design lint, then fail if `davincid` links AppKit, WebKit, Cocoa, the Swift runtime, or any library outside `/usr/lib`. Run it before handing work off.

- `scripts/dev`: build both languages, bundle and launch `zig-out/dev/daVinci Dev.app`, and rebuild on save (`--once`, `--no-launch`).

The module graph in `build.zig` enforces the dependency rules in [architecture](docs/architecture.md); a forbidden `@import` fails with "no module named". Do not invent commands.

## Style

- Zig: `zig fmt`; explicit allocators; `errdefer` for partial setup; no `catch unreachable` on I/O or parsed data.
- Swift: UI on `@MainActor`; no blocking I/O on the main thread; no force unwrap of external data.
- Filenames: `kebab-case.zig`; Swift files match their main type.
- Product name: `daVinci`. Binaries: `davincid`, `davinci`. Environment prefix: `DAVINCI_`.
- Commits: short and imperative.

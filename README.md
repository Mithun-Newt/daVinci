# daVinci

The workspace where you and your agents work, on the Mac. A native macOS multiplexer built for agents as much as for people: terminals, browser panes, and soon files and other machines' screens, in tabs and splits.

Your programs run in a background daemon, so they keep running when a window closes or the app quits. A native app shows them. The `davinci` CLI and `davinci mcp` let scripts and agents (Claude Code, Codex, opencode, any MCP client) do anything a person can.

> **Status: public alpha, open for contributors.** [v0.1.0](https://github.com/aaravbangsmetal/daVinci/releases/tag/v0.1.0) is an unsigned developer preview; building from source with the [getting-started guide](docs/getting-started.md) is the supported path. SSH/remote is experimental. See the [phases](docs/phases.md) and [launch notes](docs/launch.md).

## Where it's going

- **Agent-first.** Agents run in panes and drive daVinci through MCP. Every new surface ships with its agent path.
- **More than terminals.** Files, browser, screen and preview panes, all splitting, moving and undoing the same way.
- **Keyboard first.** Arrows, Return, Space and typing work in every pane; the mouse is optional.
- **Any machine.** Macs, Linux servers, cloud VMs, containers and VMs over SSH, plus a companion app for iPhone and iPad.
- **Mac only.** The app is built for macOS and nothing else. Fork it for your own purposes.

The plan is [Milestone G: Open work](docs/phases.md#milestone-g-open-work) and [Milestone H: The agent workspace](docs/phases.md#milestone-h-the-agent-workspace). Every task links an issue you can pick up. The reasoning is in [product](docs/product.md) and [D105](docs/decisions.md).

## How it works

```text
daVinci.app ──┐                      ┌── PTY ── zsh
              ├── Unix socket ── davincid ── PTY ── editor
davinci CLI ──┘                      └── PTY ── build
```

- `davincid` (Zig) owns PTYs, sessions and the authoritative terminal state.
- `daVinci.app` (Swift, AppKit, Metal) keeps a synchronized copy of each visible terminal and draws it. It also hosts browser panes using WebKit.
- Windows can live on another Mac, over SSH.
- `davinci` (Zig) exposes the same API to people, scripts and agents. `davinci mcp` serves it to any MCP client.

Terminal emulation is provided by [libghostty-vt](https://lib.ghostty.org/), an MIT-licensed library.

## What survives

| Event | Running terminal programs | Layout and saved history |
|---|---|---|
| Window closed, app quit or app crash | Survive | Survive |
| Mac sleeps | Pause, then continue | Survive |
| Daemon crash, logout or reboot | End | Restored with new shells |

Browser panes restore their URL; live page state ends with the app. These are design requirements, not shipped features.

## Documentation

| Read | For |
|---|---|
| [Getting started](docs/getting-started.md) | Build from source and run a first session |
| [CLI reference](docs/cli.md) | Every command, option, JSON field and exit code |
| [Troubleshooting](docs/troubleshooting.md) | Build, daemon and session problems |
| [Privacy](docs/privacy.md) | What is stored, what leaves the Mac and what we collect |
| [Product](docs/product.md) | Where daVinci is going, its scope, and what we will not build |
| [Agents](docs/agents.md) | How agents drive daVinci: the CLI, `davinci mcp`, the skill and consent |
| [Architecture](docs/architecture.md) | Components, ownership, invariants |
| [Protocol](docs/protocol.md) | Daemon/client contract |
| [Remote](docs/remote.md) | Using another Mac over SSH |
| [macOS](docs/macos.md) | App, rendering, lifecycle, permissions |
| [Release](docs/release.md) | Universal bundle, signing, notarization and install |
| [Testing](docs/testing.md) | Required tests and performance budgets |
| [Compatibility](docs/compatibility.md) | Exercised programs, platforms and every known gap |
| [Evidence](docs/evidence.md) | What we measured, and what is unproven |
| [Decisions](docs/decisions.md) | Why the design is this way |
| [Phases](docs/phases.md) | What is done, and the [open work](docs/phases.md#milestone-g-open-work) to pick up |
| [Coordination](docs/coordination.md) | Running many contributors or agents at once |

Contributing: [CONTRIBUTING.md](CONTRIBUTING.md), starting from [the open work](docs/phases.md#start-here). Coding agents: [AGENTS.md](AGENTS.md). Security: [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Dependency licenses: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

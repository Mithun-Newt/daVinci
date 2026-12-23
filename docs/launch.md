# Public alpha and launch notes

daVinci is published as an open-source public alpha, not as a supported product. The goal is for people to read it, build it, try it, break it, file issues, fork it and send patches.

## What "public" means for this project

- The repository and documentation are public.
- Source builds are the supported path: Zig 0.17.1 and the macOS 14 SDK, see [getting started](getting-started.md).
- GitHub releases carry unsigned developer previews (the first is [v0.1.0](https://github.com/aaravbangsmetal/daVinci/releases/tag/v0.1.0)), and any updater is based on GitHub releases. There is no signed or notarized binary, no app store listing and no website download today.
- The protocol and configuration format are pre-1.0 and may change. Version pins and migration notes are in the repository.

## Honest known gaps

- **The app is young.** Core terminal rendering, input, tabs, splits, selection, copy/paste, find, settings, window chrome, browser panes and agent control work; polish and day-to-day ergonomics are ongoing. Files, screen and preview panes are planned in [Milestone H](phases.md#milestone-h-the-agent-workspace).
- **SSH and remote machines are experimental.** The transport, remote install, file transfer and machine windows are implemented and tested in-process, but there has been no real two-Mac proof run. Reports from people with a second Mac are especially valuable.
- **Dogfooding is the community's job right now.** There is no internal two-week, five-developer pilot. Every "I went back to another terminal because..." report is a valid issue.
- **No signing, notarization or auto-update verification.** Do not assume the app will pass Gatekeeper from a release asset; build from source.
- **No telemetry.** Nothing phones home. Diagnostics are local and user-reviewed.

## How the last roadmap items are read here

- **P11.6 dogfood:** the project is dogfooded by its users in public; issues are triaged as they arrive.
- **P17.8 remote proof:** the automated disconnect proof is merged; a real two-Mac report is requested from contributors rather than blocking the public alpha.
- **P16.3 beta:** measured as a source-buildable, documented public repository with an issue path and a release checklist.
- **P16.4 first public release:** measured as the repository and source builds being public with release notes, not as a signed product launch.

## Contributing where it helps most

1. Pick a task from [the open work](phases.md#start-here); every one links an issue with its paths and checks.
2. Build from source on a clean machine and report anything that fails.
3. Try the app for a day and file the first thing that makes you go back to another terminal.
4. Run your coding agent inside daVinci and file every time it can't do something through `davinci mcp`.
5. Remote/SSH feedback from a second Mac or a Linux server is the highest-value report right now.
6. Review pull requests; every task has a PR with recorded evidence.

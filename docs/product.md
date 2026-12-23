# Product

## Purpose

The workspace where you and your agents work, on the Mac. A multiplexer built for agents as much as for people: terminals, files, a browser and the screens of other machines in one window. Every surface persists, works from the keyboard, and can be driven by an agent. Free software, built by developers for developers.

> **Your work is always there, and the tool is never in your way.**

## Where daVinci is going

Decided in [D105](decisions.md); the work is [Milestone H](phases.md#milestone-h-the-agent-workspace).

- **Agent-first multiplexer.** Agents are first-class users, not an add-on. Anything a person can do, an agent can do through `davinci mcp`, the CLI or the app endpoint. Agents run in panes, in their own worktrees, and you see and review what they do.
- **More than terminals.** A pane is a terminal, a browser, a files pane, a screen or a preview. Each kind splits, moves, zooms, closes and undoes the same way.
  - **Files:** a themed, keyboard-first file browser for this Mac and every connected machine. It is not an editor and not a Finder clone.
  - **Browser:** a real WebKit browser you can use, not only for localhost. No custom engine.
  - **Screens:** the desktop of another Mac or a VM, through its own screen sharing, tunnelled over the SSH connection.
- **Keyboard first.** Every pane kind moves with the arrows, opens with Return, previews with Space and filters by typing. The mouse is optional everywhere.
- **Your machines, anywhere.** Macs, Linux servers, cloud VMs, containers and local VMs are all machines. daVinci keeps no cloud account: it uses the provider tools you already have.
- **Mac only.** The app is built only for macOS. The daemon also runs headless on Linux, so cloud machines work. A companion app for iPhone and iPad controls your Macs; it is a client, never a standalone terminal. Anyone can fork daVinci for their own purposes.

## Principles

1. **Nothing to learn on day one.** Launch gives a shell; no prefix key, setup or required config.
2. **Nothing gets lost.** Persistence is how the app works, not a feature to operate.
3. **You never wait.** Typing, switching and opening stay instant under load.
4. **One idea, everywhere.** Every pane splits, moves, zooms, closes and undoes the same way.
5. **Anything by hand can be scripted or asked for.** The app, the CLI and agents share one set of actions. See [agents](agents.md).
6. **It never lies.** If something cannot be restored, say so.
7. **Every mistake is cheap.** Prefer undo to confirmation.

The complexity belongs in the daemon. New features must pass the product bar in [phases](phases.md).

## Core features

- Persistent terminal sessions: detach and reattach without stopping programs.
- Windows, tabs, and horizontal/vertical splits; resize, move, zoom and rename.
- Scrollback, search, selection, themes and configurable shortcuts.
- Multiple windows viewing the same session.
- A CLI for creating, listing, attaching to and controlling sessions.
- Browser panes beside terminals, in the same tabs and splits.
- Remote machines: control terminals and transfer files on many other Macs over SSH. See [remote](remote.md).
- Agent-native: agents read the app's state and use every action and setting a person can, through the CLI and an MCP server. See [agents](agents.md).

## Browser panes

A pane is either `terminal` or `browser`. **Split → Browser** creates a web pane with address field, back, forward, reload, find, downloads and developer inspection. Loopback links open beside the terminal; other links open in the default browser.

Normal panes share a persistent daVinci website profile; a private pane uses a nonpersistent one. URLs and layout restore, but forms, scripts and page memory may not survive app exit. V1 excludes bookmark sync, importing another browser's data, extensions and automated page control. Agent control of browser panes is planned in P19.10, under consent.

## Required experience

| Situation | Expected result |
|---|---|
| Quit or crash the app | Programs continue; reopening restores every pane |
| Reattach during heavy output | Screen appears quickly; live output remains ordered; history fills in |
| Two windows show one pane | Both mirror it; the view you last typed, clicked or pasted in sets the size; focus alone does not |
| Resize a full-screen program | One coherent redraw; no mixed-size stream |
| Huge output | Input in other panes remains responsive; memory is bounded |
| Large paste | No truncation; bounded, cancellable queue |
| Program exits | Final output and status remain visible until closed |
| Display sleeps or pane is hidden | No hidden GPU drawing; program continues |
| App quits with a browser pane | URL and layout restore; the live page ends |
| Browser page crashes | Only that pane shows an error and Reload |
| Daemon stops | App says sessions ended, then restores layout with new shells |
| Network drops on a remote window | Last screen stays, marked Reconnecting; programs continue there; typed keys are never replayed |
| Version mismatch | Clear update choice; never a corrupt screen or silent session kill |

## Scope

**V1:** local macOS sessions, tabs, splits, scrollback, search, selection, undo close, shell integration, remote Macs over SSH, IME, themes, shortcuts, CLI, saved layouts, browser panes.

**Next:** the agent workspace (Milestone H): files, browser, screen and preview panes, Linux and cloud machines, review of agents' changes, and the iPhone and iPad app.

**Later:** daemon live-upgrade, extensions as separate processes.

**Not planned:** the app on other desktop platforms, our own terminal emulation engine, a custom browser engine or web-rendered terminal, a built-in model provider, a cloud account, telemetry by default, a code editor or a general IDE.

## Defaults

- Closing a pane is instant; ⌘Z restores it, still running, for 30 seconds.
- The red button hides a window; its programs keep running and it stays listed in the Window menu.
- Quitting the app detaches; stopping all sessions is a separate, named action.
- Keyboard-first, with every core action available in menus, accessibility and the CLI.
- Existing macOS conventions win over custom controls.

# Architecture

## Shape

```text
 daVinci.app (Swift)                            davincid (Zig)
┌───────────────────────────┐             ┌──────────────────────────────┐
│ AppKit UI                 │  Unix       │ protocol server               │
│ CoreText+Metal / WebKit   │  socket     │ window tree + persistence     │
│ DavinciClient (Zig C ABI) ├────────────▶│ pane: PTY + authoritative VT  │
│ └─ mirror VT per view     │◀────────────┤ kqueue event loop             │
└───────────────────────────┘ snapshot +  └──────────────────────────────┘
 davinci CLI ───────────────── live events
```

The daemon sends a snapshot at sequence **N**, followed by every event after **N**. Both sides use the same libghostty-vt build and apply the same ordered events.

## Ownership

| State | Owner |
|---|---|
| Child process, PTY, size, exit status | daemon |
| Authoritative grid, modes, scrollback | daemon |
| Window/tab/split tree, labels, browser URL/profile reference | daemon |
| Mirror terminal | client core, rebuilt at any time |
| Live web page, cookies, navigation history, downloads | app/WebKit |
| Viewport, selection, find state, fonts | app view |
| Window position, app preferences | app |

IDs are random 128-bit values and never reused. UI position and PID are not IDs.

A glyph's face is the primary face, then the user fallback list, then CoreText's cascade, then an installed face that covers that cluster, then LastResort. The installed face is looked up per cluster from the font registry, with no family or codepoint named in code; the CoreText renderer and the shaped catalog use the same rule. A private-use glyph from a face other than the terminal's own is drawn with that face's line box fitted to the cell's height and scaled down to fit its cells. A glyph whose ink fills its own face's line box (its advance and its descent-to-ascent height) is mapped onto the cell box, whatever the face, so cell-joining glyphs meet the cells around them. Every character, including box-drawing and block characters, is drawn from the face that lookup chose; the renderer keeps no shape table for a codepoint range. Underline and strikeout rectangles come from the face's own CoreText underline metrics and its OS/2 strikeout metrics.

```text
window → tab → split tree → pane
pane → terminal(PTY) | browser(URL, profile reference)
```

## Planned source tree

```text
src/daemon/          process entry, event loop, client queues
src/pty/             PTY and child lifecycle
src/model/           window tree and actions
src/persist/         versioned atomic storage
src/terminal/        only Zig wrapper around libghostty-vt
src/protocol/        encode, decode and limits
src/client/          connection + mirror; exports include/davinci_client.h
src/cli/             davinci command
macos/Sources/       App, TerminalView, BrowserPane, Renderer, Input, Workspace
tests/{unit,integration,fuzz,bench}/
```

Dependencies point inward: `daemon → pty/model/persist/terminal/protocol`; `persist → model; client → terminal/protocol`; `cli → protocol`; app → C client ABI. `pty`, `model`, `terminal` and `protocol` do not import one another.

`build.zig` generates one `version_options` module from the top-level `VERSION` file and imports it into `client` and `cli`, so the release identity compiled into `davinci version`, the C client library and the app bundle has a single source.

## Daemon loop

One thread owns pane and model state in v1. It uses `kqueue` for PTYs, sockets, process exits, signals and timers.

Each PTY turn:

1. Read nonblocking until `EAGAIN` or a 64 KiB fairness limit.
2. Feed the authoritative terminal.
3. Queue terminal replies to that PTY.
4. Assign a sequence number and queue the event for attached clients.
5. Apply bounded side-effect events such as title, bell and notification.

Scheduling rotates panes. Blocking disk writes and expensive user-requested exports run on a worker using immutable copies. Do not add per-pane threads without a benchmark and decision entry.

### Input

PTY masters are nonblocking. Preserve partial writes, wait for writability and bound pending input. A paste is cancellable. Terminal query replies and user input go through one per-pane FIFO.

### Slow clients

PTY draining never depends on a client. Live queues have a byte limit. On overflow, discard that pane subscription's live queue, send `RESYNC`, then establish a new snapshot boundary. Output is windowed by client acknowledgements so slow links stay interactive; a client that falls behind gets a screen-only snapshot. One broken client cannot grow daemon memory without limit.

### Child exit

On `NOTE_EXIT`, drain the PTY to EOF or no-data, then reap and publish `EXIT` after its last output. A descendant may keep the PTY open after the shell exits; keep the pane readable until PTY EOF or explicit close. macOS can discard undrained output shortly after exit; see [evidence](evidence.md).

### Login shell

A default pane starts `/usr/bin/login` as the same user (`-flp -l`) so macOS prints its login record, writes utmpx and reads `.hushlogin`. `-p` keeps the pane's environment and `-l` keeps the working directory. `login` forks the shell and exits 0, so a supervisor process (the daemon's direct child) starts `login`, and a wrapper waits for the shell and returns its status through a private FIFO. The supervisor still starts in its own session with the PTY as its controlling terminal, so termination, draining and exit reporting are unchanged. When `/usr/bin/login` is unavailable, the pane starts the shell directly.

### Pane environment

A pane starts from an allowlist, never from the daemon's whole environment.
Anything that started the daemon, including an agent, a terminal or a
development shell, stays with the daemon. `login -p` then preserves the
allowlisted vector into the shell.

| Source | Variables |
|---|---|
| daVinci sets | `TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=daVinci`, `DAVINCI_PANE`, `DAVINCI_SOCKET` |
| daVinci sets for a bundled zsh pane | `ZDOTDIR` points to `Contents/Resources/shell/zsh`; its wrappers source the user's startup files and restore the user's `ZDOTDIR` |
| the account record (`getpwuid`), never the environment | `HOME`, `USER`, `LOGNAME`, `SHELL` |
| a fixed value | `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, launchd's default user path. The login shell's own startup (`/etc/zprofile` runs `path_helper`, then the user's rc files) builds the rest, as it does for every login shell on macOS |
| the daemon's environment, only when present and well-formed | `LANG`, `LC_ALL`, every `LC_*`, `TZ`; `TMPDIR` and `SSH_AUTH_SOCK` only when absolute |
| fallback when none of `LANG`, `LC_ALL`, `LC_CTYPE` arrived | `LANG=en_US.UTF-8`, because a UTF-8 locale is required for correct character width and input |

Everything else is dropped. The CLI auto-start (`davincid bridge`) and the app
start the daemon with the same allowlist plus `DAVINCI_SOCKET`, so a daemon
started from a shell cannot pass that shell's config, keys, session ids,
`PATH`, `NODE_OPTIONS`, `DYLD_*` or nested-terminal markers to a pane. A user
adds a variable in their own shell rc files, as on any Mac.

## Mirroring invariants

- `OUTPUT`, `RESIZE`, `RESET` and `EXIT` share a contiguous per-pane `u64` sequence.
- A resize enters that sequence at the point applied to the authoritative terminal. Update the kernel PTY size in the same loop turn. Resizes cannot retroactively reorder bytes already queued in the kernel.
- Enable parser continuation tracking before the first byte on both sides. Retain it when restoring.
- Snapshot and subscription start in one loop turn. No event may fall between them.
- The app may draw at snapshot `READY`, then restore history while applying live events. A resize before history finishes loses history: keep drawing, then request a fresh snapshot when resizing settles. On attach, apply the view's size before taking the snapshot.
- Mirrors have no PTY-reply callback and ignore clipboard, notification and other effects.
- Image file, temporary-file and shared-memory media stay disabled because replicas could read different data. Direct image data remains subject to limits.
- Snapshot bytes are not canonical. Compare state only after decode and re-encode; do not hash raw snapshots.
- Client-local theme affects drawing only. The active view's declared colors drive query replies.

## Size and input

Many clients may view a pane. The view that last sent a key, click or paste sets its size; focus alone does not. Other views letterbox. Live resizes coalesce, and the last always applies. Input is ordered by daemon arrival. The daemon encodes keys, mouse, paste and focus with authoritative modes, so a lagging mirror cannot send a wrong sequence. Limits are in [phases](phases.md#fixed-limits).

## Persistence

State lives in `~/Library/Application Support/daVinci/`. Store versioned layout, directory, labels, browser URLs and bounded history. Never store private-pane URLs, cookies or page content. Write a temporary file, sync it, rename it and sync the directory. Corrupt state is moved aside and reported. See the [saved layout contract](persistence.md) for the on-disk schema and recovery behavior. History is saved as styled text without modes and replayed into a fresh terminal, so old modes never reach a new program.

Default authoritative scrollback: 10 MB per pane, configurable, with a global budget. Evict oldest history before affecting live screens. Saved history can contain secrets and can be disabled globally or per window.

## Failure boundaries

| Failure | Response |
|---|---|
| App/client exits | Remove subscriptions; size stays until another view becomes active |
| Bad client frame | Close that connection |
| Sequence gap | Client discards mirror and reattaches |
| One pane fails to spawn | Return a structured pane error |
| Disk full | Keep live sessions; show persistence failure |
| Daemon crash | Children may hang up; next start restores layout with new shells |

Keep the daemon small because it is the availability boundary. Extensions and SSH transport run outside the daemon.

## Remote

The app may hold connections to several daemons: one local and others through SSH. Each machine's daemon owns its own windows; IDs are scoped by machine. The protocol is transport-neutral. See [remote](remote.md).

## Agents

Agents and Ask daVinci use the same actions as the person. Design: [agents](agents.md).

```text
 agent (any MCP client) ── stdio ── davinci mcp ─┬─ daemon socket ── window model, panes, text
                                                 └─ app.sock ─────── actions, settings, UI state
 Ask (app) ◀── app.sock ── davinci brain (pane program) ── stdio ── codex app-server (person's own)
 Ask (app) ── HTTPS or loopback ── API-key or local model
```

| State | Owner |
|---|---|
| Action catalog, app endpoint, Ask panel, microphone, on-device speech, element table, capture, events, companion | app |
| The brain relay and its Codex child, as an ordinary pane program | daemon, as for any pane |
| Grants for the current agent session | the endpoint that enforces them |

- **The app endpoint** is the app's own Unix socket (`app.sock`, beside the daemon's), not a relay through the daemon. The daemon never waits for a client, and a remote daemon can't reach local app actions ([D90](decisions.md)).
- **The brain relay** is a pane program, so the daemon still owns every child process and never sees the brain's traffic ([D89](decisions.md)).

## Browser boundary

Only the app links WebKit. The daemon never loads a page. A web view belongs to one window at a time; other windows show **Open here** to move it. Browser panes do not use the terminal snapshot or input stream.

## Where the architecture is going

[D105](decisions.md) and [Milestone H](phases.md#milestone-h-the-agent-workspace) extend this design without changing its rules.

- **Pane kinds.** `files`, `screen` and `preview` join `terminal` and `browser` in the daemon's layout model. The daemon stores each pane's restorable state (a path, a machine and display, a file) and nothing it would have to render. Drawing and live connections stay in the app, as for browser panes today (Rule 7).
- **Screens.** The app speaks RFB to another machine's own screen sharing through an `ssh -L` forward on that machine's existing connection. Nothing listens on the network, and frames are untrusted input (Rules 8 and 12).
- **Linux daemon.** A platform layer separates kqueue, PTY and process code from the macOS APIs, so `davincid` also builds headless for Linux. The protocol is already transport- and platform-neutral.
- **iPhone and iPad.** `src/client` builds for iOS behind the same platform layer, with an in-process SSH transport. The iOS app is a client; daemons still run only on Macs and Linux machines.
- **Agents.** Every pane kind adds its own `pane.read` and `pane.act` methods to the app endpoint and its tools to `davinci mcp`. The parity check enforces this.

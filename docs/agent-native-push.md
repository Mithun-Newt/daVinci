# Agent-native push: the six-hour plan

This page is the execution plan for [Milestone F](phases.md#milestone-f-agent-native). It ships the agent-native preview in one push of at most six hours of wall time: agent control of daVinci (P19), Ask daVinci (P20) and your whole Mac (P21). [Agents](agents.md) is the design; this page is how it gets built.

**Update (owner, 2026-12-23).** P20 and P21 are withdrawn ([D104](decisions.md)); only P19 (agent control) ships. The removed sections stay here as history.

Nothing here is started until the owner approves it. Execution then follows it as written.

## Contents

- [What ships](#what-ships)
- [How six hours is possible](#how-six-hours-is-possible)
- [Architecture in one picture](#architecture-in-one-picture)
- [Timeline](#timeline)
- [Capacity](#capacity)
- [Tasks](#tasks)
- [Task specifications](#task-specifications)
- [The skeleton](#the-skeleton)
- [Shared files and conflicts](#shared-files-and-conflicts)
- [Orchestration runbook](#orchestration-runbook)
- [Cut list](#cut-list)
- [Risks](#risks)
- [Demo at hour six](#demo-at-hour-six)

## What ships

The push ships a **preview** for daVinci's agent features. It's labelled Preview in Settings and in the release notes. It's built to be used, demonstrated and extended by contributors, not to be finished.

| Area | In the preview | After the preview |
|---|---|---|
| Agents drive daVinci | Every menu action, shortcut and setting through the app endpoint, the CLI and `davinci mcp`. Panes, input, reading, waiting, browser panes. | `pane.image`, `ui.find`, `events.subscribe` stretch goals of P19.10; App Intents wrappers. |
| Agents run agents | Spawn Claude Code, Codex, opencode or any command in a split, tab or window, optionally in a new git worktree; message them; read their replies; list them. | Structured agent-to-agent channels. |
| Skill | `skills/davinci/SKILL.md`, MCP server instructions, `davinci setup claude\|codex\|opencode`. | Skills for more harnesses. |
| Ask daVinci (withdrawn) | Tap to type or hold to talk, at the pointer. Instant commands with no model, and full control of what Ask shows. Brains: the person's ChatGPT plan through their own signed-in Codex, Claude through their own Claude Code, an OpenAI or Anthropic key, any OpenAI-compatible provider or router (OpenRouter and others) with a key, or a local server. Voice: Apple on this Mac (default), a local speech server, or cloud speech with a key. Live mode with a realtime API key, opt-in. Native first-run cards and Settings › Ask daVinci. | In-app speech model downloads, a decision model, opencode as a brain. |
| Whole Mac (withdrawn) | Background mode: the target app's Accessibility elements (press, set value, focus, type) and app-targeted keys and clicks. Drive mode behind an opt-in. Screen frames of the target app, change-gated. The companion pointer with its bubble, answer cards, and marks (box, arrow, numbered step, note, highlight) that can be restyled by voice. Esc twice stops everything. A rule-based safety gate. | A decision model, per-app notes, multiple displays, Windows and Linux. |

**Done** for the preview means:
- each task's tests pass in `scripts/check`, and CI is green;
- the owner can run the [demo](#demo-at-hour-six) by hand.

The product bar's longer soak and the performance evidence follow after the push. Each task records the speed it measured in its PR and doesn't block on it. [D88](decisions.md) records this choice.

## Owner decisions, 2026-12-21

The owner approved this plan and started the push on 2026-12-21, with these additions ([D96](decisions.md), [D97](decisions.md), [D98](decisions.md)):

- **Pointer first.** Ask talks where the person is looking: a bubble beside the companion, answer cards beside what they are about, marks drawn on the target window, confirmation cards at the target. There is no top panel; a menu bar status item holds Stop and the steps.
- **Full control.** Every card and mark has an id and can be resized, recoloured, moved, pinned or closed by voice or by the model. Safety confirmations can't be restyled.
- **Speed.** Instant commands first; think while the person talks; steps stream line by line from the message text; warm connections and pre-started threads; cache-friendly prompts; no extra decision or grounding model. Live mode, with a realtime API key, acts while the person is still talking.
- **Every provider.** ChatGPT plan through Codex, Claude through the person's Claude Code, OpenAI and Anthropic keys, any OpenAI-compatible provider or router at any HTTPS base URL, and local servers.
- **Voice.** Apple's on-device speech by default, with vocabulary hints read from the app; a local speech server or cloud speech with a key as options. In-app model downloads follow after a decision entry.
- **Native setup.** First run is a few native cards that appear only when needed; all configuration lives in Settings › Ask daVinci and Settings › Agents, in the same kit as the other Settings pages. Secrets and permissions can't be changed by any agent.
- **One machine.** No cloud Macs were set up, so every worker runs on this Mac with more workers at once and the heavy builds in two shared slots ([Capacity](#capacity)).

## How six hours is possible

1. **Contracts are written before anyone starts.** This plan, [agents](agents.md) and the app endpoint section of the [protocol](protocol.md#app-endpoint) fix every method, tool, grammar line, Swift protocol and Zig function signature. No worker designs an interface or waits for one.
2. **A skeleton lands first, in 25 minutes.** The orchestrator merges one PR at T+0:00 with every new file, protocol, registry, menu item, Settings page, CLI command and test registration in place, all returning "not implemented". Every worker then fills in only its own files. Two workers never edit the same lines.
3. **One task is one owner, one worktree, one branch and one PR.** Each brief lists exact owned paths. A worker that needs another task's behaviour codes against the skeleton's interface and doesn't wait.
4. **Sixteen workers run at once in wave 1.** Three machines share the work ([Capacity](#capacity)). Each worker runs its own module's build and tests locally. GitHub CI runs the full `scripts/check` on its macOS runners, so no machine runs every gate.
5. **Merge on green.** A watcher merges each PR the moment its `check` is green and rebases what is still open. No human review sits in the path. The owner reviews the result in the dev app and the merged diffs.
6. **We know how this works.** The hard parts have been built in the open before: line grammars for screen agents, Accessibility executors, change-gated ScreenCaptureKit capture, Codex app-server as a brain, click-through companions. This plan writes the lessons down, so workers implement them directly in our own code, in our own stack. No code is copied ([CONTRIBUTING](../CONTRIBUTING.md#originality)).
7. **A cut list is agreed up front.** At T+4:00 anything not on track is cut to its stretch line, not extended ([Cut list](#cut-list)).

## Architecture in one picture

```text
 Agents (Claude Code, Codex, opencode, any MCP client)        Person
        │ MCP stdio                 │ shell                     │ talk key / ⌘K / Ask panel
        ▼                           ▼                           ▼
   davinci mcp ──────────────▶ davinci CLI                 daVinci app (Swift)
        │   daemon calls           │                            │
        ├──────────────────────────┼──▶ davincid (Zig) ◀────────┤ existing protocol
        │   app calls              │      PTYs, panes,          │
        └──────────────────────────┴──▶ app endpoint ◀──────────┘ app.sock: actions, config,
                                         (in the app)              state, ask, agents
                                              │
         Ask brain: davinci brain (a pane program the daemon started)
              │ stdio JSON-RPC                     ▲ relayed lines over app.sock
              ▼                                    │
         codex app-server (the person's Codex, signed in by them)
         or HTTPS from the app to an API-key or local provider

 Whole Mac (in the app): element table ─ executor (AX, events, Drive) ─ capture ─ companion ─ gate
```

- **The daemon gains nothing.** Every new call is served by the app endpoint or composed by the CLI from existing daemon methods. Rules 1, 4, 7 and 12 hold without change.
- **The brain is a pane program.** `davinci brain` runs in a pane the daemon starts, so the daemon still owns every child process (rule 1). It starts the person's own `codex app-server` and relays its JSON-RPC lines to the app over the app endpoint. The daemon never sees the brain's traffic ([D89](decisions.md)).
- **API keys and local models need no child.** The app calls the provider over HTTPS (or loopback) with `URLSession`.

## Timeline

All times are wall clock from T+0:00, when the owner says go.

| When | What | Who |
|---|---|---|
| **T−1:00 to T+0:00** | **Prep:** free disk, set up the cloud Macs, start the pumps, warm the build caches ([runbook](#before-t0)) | orchestrator |
| **T+0:00 to T+0:25** | **Wave 0:** merge [the skeleton](#the-skeleton) (P19.0). CI must be green. | orchestrator |
| **T+0:25 to T+2:25** | **Wave 1:** 16 tasks in parallel. They merge as they turn green. | 16 workers |
| **T+2:00 to T+4:00** | **Wave 2:** 5 integration tasks, each starting when its inputs have merged (the earliest at T+2:00). | 5 workers |
| **T+4:00** | **Cut point.** Anything behind drops to its stretch line ([Cut list](#cut-list)). | orchestrator |
| **T+4:00 to T+5:30** | **Wave 3:** two fixers take the owner's live-test findings; the orchestrator writes the README section, release notes and demo. | 2 workers and the orchestrator |
| **T+5:30 to T+6:00** | **Release:** final `scripts/check` on main, preview build, demo run, tag. | orchestrator |

The critical path is: skeleton (0:25), then P19.1 app endpoint (2:00, merged by about 2:25), then P20.5 Ask loop (2:00, merged by about 4:25), then the fixers (about 5:30). Every other task has slack.

## Capacity

### Machines

| Machine | Workers at once | Heavy slots | Tasks |
|---|---|---|---|
| This Mac (8 GB, Apple silicon) | 5 | 2 | the Zig tasks (P19.4, P19.5, P19.6, P20.3) and P19.7 |
| Cloud Mac A (16 GB or more, Apple silicon, rented) | 6 | 3 | the app endpoint and control tasks (P19.1, P19.2, P19.3, P20.1) and the Ask UI and providers (P20.2, P20.4) |
| Cloud Mac B (16 GB or more, Apple silicon, rented) | 5 | 3 | whole Mac (P21.1 to P21.5) |
| GitHub Actions macOS runners | up to 5 jobs at once on the free plan for a public repository | – | `scripts/check` for every PR |

- **As run on 2026-12-21:** no cloud Macs. All tasks run on this Mac with up to 8 workers at once; models run remotely, so a worker is mostly waiting. Builds and tests share two heavy slots (`hb`), and the pump holds new workers while free memory is below 20 %. CI on GitHub is the full gate.
- Wave 2 and wave 3 reuse whichever slots wave 1 frees.
- **A cloud Mac** is any rented Apple silicon Mac with macOS 26 or later and a logged-in GUI session; the live checks need a window server. Hosts bill these by the day.
- **Without cloud Macs** the plan still runs on this Mac, in four waves of five, in about nine hours. The task list is the same.
- **Disk first.** This Mac has 3.4 GB free. Each worker's worktree needs 2–3 GB once built. Removing the merged batch worktrees and their logs frees about 20 GB ([Before T+0](#before-t0)).

### Why the builds fit

- A worker builds only the module it owns:
  - `zig build` for the CLI;
  - `swift build --product davinci-app-test` for the app;
  - the module's own test script.
- `scripts/check` runs on CI, where each run takes about 15 minutes. A worker runs it locally once, only if CI fails for a reason it can't read from the log.
- A wave of 16 PRs, each pushed about three times, is about 48 CI runs. At 5 at a time and 15 minutes each, that's about 2.4 hours of runner time inside the 2-hour wave, so pushes are batched: push at the draft, then once ready, then for fixes.

## Tasks

Wave, owner machine, owned paths and the input each task codes against. Effort is in worker-hours, with a hard two-hour wall per worker.

| ID | Task | Wave | Machine | Codes against | Owned paths (new unless noted) |
|---|---|---|---|---|---|
| P19.0 | Skeleton | 0 | orchestrator | this page | [The skeleton](#the-skeleton) |
| P19.1 | App endpoint server | 1 | A | `AgentRouter` | `macos/Sources/DaVinciKit/Agent/Endpoint/` |
| P19.2 | Action catalog, `actions.*`, `app.state` | 1 | A | `AgentRouter`, `ShortcutAction` | `Agent/Actions/`, `Shortcuts/ShortcutAction+Catalog.swift` |
| P19.3 | Settings as data, `config.*` | 1 | A | `AgentRouter`, `ConfigLoader` | `Agent/Config/`, `Config/ConfigSchema.swift` |
| P19.4 | CLI app client and commands | 1 | local | `app-endpoint.zig` API | `src/cli/app-endpoint.zig`, `src/cli/agent-commands.zig` |
| P19.5 | `davinci mcp` | 1 | local | `app-endpoint.zig`, `agents.zig` APIs | `src/cli/mcp.zig`, `src/cli/mcp-tools.zig` |
| P19.6 | Agents run agents, worktrees | 1 | local | daemon client in `src/cli/` | `src/cli/agents.zig`, `src/cli/worktree.zig` |
| P19.7 | Skill and setup | 1 | local | CLI names | `skills/davinci/`, `src/cli/setup.zig`, `Agent/Setup/` |
| P19.8 | Consent, activity, Stop | 2 | A | merged P19.1 | `Agent/Consent/`, `Agent/Activity/` |
| P19.9 | Parity gate and 20-step MCP proof | 2 | local | merged P19.2–P19.5 | `macos/Sources/DaVinciTest/AgentParityChecks.swift`, `scripts/agent-proof` |
| P19.10 | `ui.find`, `pane.image`, `events.subscribe` (stretch) | 2 | A | merged P19.1 | `Agent/Extras/` |
| P20.1 | Instant commands (withdrawn) | 1 | A | catalog interface | `Agent/Ask/Instant/` |
| P20.2 | Ask UI at the pointer, talk key, first run, Settings › Ask daVinci (withdrawn) | 1 | A | `AskSession`, `SpeechEngine`, `AskSurfaces` | `Agent/Ask/Panel/`, `Agent/Ask/Onboarding/`, `Settings/SettingsAskPane.swift` |
| P20.3 | Brain relay and Codex client (withdrawn) | 1 | local | `BrainTransport`, `app-endpoint.zig` | `src/cli/brain.zig`, `Agent/Ask/Brain/Codex/` |
| P20.4 | API-key and local providers (withdrawn) | 1 | A | `BrainProvider` | `Agent/Ask/Brain/HTTP/`, `Agent/Ask/Brain/Keychain.swift` |
| P20.5 | Ask loop (withdrawn) | 2 | A | merged P20.1–P20.4, P21.1 | `Agent/Ask/Loop/` |
| P20.6 | Live mode (opt-in, API key) (withdrawn) | 2 | A | merged P20.5, P21.4 | `Agent/Ask/Live/` |
| P20.7 | Voice engines (withdrawn) | 1 | A | `SpeechEngine` | `Agent/Ask/Speech/` |
| P21.1 | Step grammar and gate (withdrawn) | 1 | B | this page | `Agent/Steps/` |
| P21.2 | Element table and Accessibility actions (withdrawn) | 1 | B | `ElementTable`, `StepExecutor` | `Agent/Mac/Elements/` |
| P21.3 | Events, keys, Drive, Stop (withdrawn) | 1 | B | `StepExecutor` | `Agent/Mac/Events/`, `Agent/Mac/Stop/` |
| P21.4 | Seeing and permissions (withdrawn) | 1 | B | `FrameSource` | `Agent/Mac/Capture/`, `Agent/Mac/Permissions/` |
| P21.5 | Companion (withdrawn) | 1 | B | `Companion` | `Agent/Mac/Companion/` |
| P21.6 | Whole-Mac loop and fixture scenarios (withdrawn) | 2 | B | merged P21.1–P21.5, P20.5 | `Agent/Mac/Loop/`, `macos/Sources/FixtureApp/` |
| P21.7 | Answers and marks (withdrawn) | 1 | B | `AskSurfaces`, `Companion` | `Agent/Mac/Answers/`, `Agent/Mac/Marks/` |
| F.1, F.2 | Fixers | 3 | any | the owner's findings | assigned at T+4:00 |

All Swift paths are under `macos/Sources/DaVinciKit/` unless noted.

- **Wave 1:** 18 tasks, 2 hours each.
- **Wave 2:** 6 tasks, 2 hours each.
- **Wave 3:** 2 fixers, 1.5 hours each.

That's about 45 worker-hours inside six hours of wall time.

## Task specifications

Each specification is the body of that worker's brief. Every brief also carries the standing worker rules (B0–B11 of the batch prompt): the 2-hour wall, merge on green, no hardcoded values, no names of other products, and evidence in the PR.

### P19.1 App endpoint server

**What.** The app listens on `app.sock` in the same `run` directory as the daemon socket. For example, the release build uses `~/Library/Application Support/daVinci/run/app.sock`, and the dev profile uses its own `run` directory. It speaks the daemon's frame format and control JSON ([protocol](protocol.md#app-endpoint)).

**Build.**
- **Socket.** Open a `socket(AF_UNIX, SOCK_STREAM)` with mode 0600 and the directory at 0700. Check every peer with `getpeereid` and require the same uid. Remove a stale socket file only after `connect` to it fails.
- **Accept and read.** Each connection gets its own serial `DispatchQueue`, reading with `DispatchSource`. Nothing reads on the main thread.
- **Frames.** A Swift frame codec for the 24-byte header, little-endian, decoded field by field. Payloads are capped at 256 KiB. JSON depth is limited to 16, and duplicate keys are rejected, exactly as the [protocol](protocol.md#control-json) says.
- **Handshake.** `HELLO {versions:[0], client_kind}` gets `WELCOME {version:0, app_build, limits}`.
- **Requests.** `REQUEST` goes to `AgentRouter.handle(method:params:context:)`. The router hops to `@MainActor` only for the handler body. `RESPONSE` echoes `request_id`.
- **Events.** The server pushes `EVENT` frames for subscriptions, keeping at most 256 queued per connection. An overrun drops the subscription with `RESYNC {reason:"overrun"}` (rule 4).
- **Errors.** Use the protocol's error codes. Add `app_not_ready` while the app launches, `denied` from the consent gate, and `cancelled`.
- **Environment.** The app sets `DAVINCI_APP_SOCKET` in its own environment, for tests. Panes find the socket from `DAVINCI_SOCKET`'s directory, so the daemon stays unchanged.

**Done when.**
- Unit tests cover the codec: round trip, hostile lengths, depth 17, duplicate keys and bad UTF-8.
- An integration test connects, sends `app.ping` and gets `{}`.
- 1,000 requests take ≤ 10 ms p95 each, recorded in the PR.
- A slow reader is dropped without blocking the main thread.

**Stretch.** A fuzz target over the decoder.

### P19.2 Action catalog, `actions.*`, `app.state`

**What.** Every `ShortcutAction` becomes a catalog entry with the fields in [agents](agents.md#the-action-registry): `id`, `title`, `group`, `params`, `effect`, `undo`, and `available` for a target.

**Build.**
- **The catalog.** `ShortcutAction+Catalog.swift` adds `effect` and `params` as exhaustive switches, so a new case fails to compile until it is classified. Titles and groups come from what menus and Settings › Shortcuts already show; never write a second list.
- **`actions.list {group?, query?, pane?}`** returns entries with `available` evaluated from the same validation that enables the menu item, using `NSUserInterfaceValidations` on the responder chain for the target window.
- **`actions.invoke {action, pane?, params?}`** focuses the target pane if given, then runs the action exactly as its menu item does, through `ShortcutDispatcher`. It returns `{ran: true, focused_pane}`. Actions that open UI, such as Settings or ⌘K, return when the UI is shown.
- **`app.state {}`** returns:
  - the key window, the window list with tabs and panes using the daemon IDs, the focused pane;
  - for each pane: title, cwd, program name and kind;
  - zoom, the open sheet or palette, the Settings page, appearance, font size and `pane.material`;
  - never terminal text.

**Done when.**
- A test lists every `ShortcutAction` case through `actions.list`.
- A test invokes `split-right`, `increase-font-size` and `toggle-glass-panes` and observes their effect.
- `app.state` IDs match `window.list` from the daemon.

### P19.3 Settings as data

**What.** `config.schema`, `config.get {keys?}` and `config.set {key, value}`, with `config.set` going through the existing loader and writer so the file stays the source of truth.

**Build.**
- **The table.** Refactor `ConfigLoader`'s 41 `case "key":` branches into a `ConfigSchema` table. Each entry has the key, type (`bool`, `int`, `double`, `string`, `enum`), allowed values or range, default, a one-line description taken from the comment in the default config file, and `live`. The loader then reads the table, so there is one source. Keep behaviour byte-identical and keep the loader tests green.
- **`config.set`** validates with the same code. It writes with `ConfigWriter`, which is atomic and preserves comments, and the existing `ConfigWatcher` applies it live. It returns `{key, value, previous, applied: true}` and records `previous` for undo (`config.undo {}`).
- **The CLI without the app.** `davinci config` reads and writes the file through the same schema in Zig. P19.4 owns that; this task exports the schema as JSON at build time (`macos/Resources/config-schema.json` generated by a test) so the CLI can embed it.

**Done when.**
- Every Settings control maps to exactly one schema key, by a test.
- A hostile value is rejected with the loader's message.
- A set from the endpoint shows in Settings within one run loop turn.

**Update (owner, 2026-12-21).** Each schema entry also carries `personOnly: Bool`. `config.set` from any agent or from Ask refuses a `personOnly` key with `denied` and `reason:"person_only"`; only Settings and the person's own config file change them. Person-only keys: `ask.enabled`, `ask.brain`, `ask.baseURL`, `ask.live.*`, `ask.wholeMac`, `ask.voice.engine`, `ask.voice.serverURL`, `agent.endpoint`. Keys and sign-ins never live in config (Keychain and Codex only), so no call can read or write them.

### P19.4 CLI app client and commands

**What.** `src/cli/app-endpoint.zig` connects to `app.sock` using the existing frame code in `src/cli/` and exposes:

```zig
pub fn connect(allocator: std.mem.Allocator) !AppConnection;          // error.AppNotRunning if absent
pub fn call(self: *AppConnection, method: []const u8, params_json: []const u8) ![]u8; // result JSON
pub fn subscribe(self: *AppConnection, kinds: []const []const u8) !EventIterator;
```

**Commands** (help text is already in the skeleton):

```text
davinci state [--json]
davinci actions [--group g] [--query q] [--json]
davinci action <id> [--pane p] [k=v ...]
davinci config schema|get [key]|set <key> <value>|undo
```

`config` works without the app by editing the file through the embedded schema, and with the app through `config.set`, so it applies live.

**Done when.**
- Every command has an exit-code test, with `app_not_running` mapped to exit 3.
- `--json` output is schema-snapshot tested.
- `docs/cli.md` regenerates with no diff, because the skeleton already carries the help.

### P19.5 `davinci mcp`

**What.** An MCP server over stdio in the CLI binary: newline-delimited JSON-RPC 2.0, no network.

**Build.**
- **Methods:**
  - `initialize`: answer with the client's `protocolVersion` if it's one of those we support, otherwise our newest, and give `serverInfo` and `instructions`. `instructions` is the text of `skills/davinci/SKILL.md`'s "Quick rules" section, embedded at build time.
  - `notifications/initialized`, `ping`, `tools/list` and `tools/call`.
- **Tools** are exactly the table in [agents](agents.md#mcp-server). Each tool's `inputSchema` is JSON Schema. Enums (action IDs, config keys, directions, agent names) are filled at `tools/list` time from `actions.list` and `config.schema` when the app runs, and from the embedded schema otherwise.
- **Results** are `content: [{type:"text", text}]` plus `structuredContent` with the same JSON. Failures are `isError: true` with the error code and message, never a JSON-RPC error, so models can read them.
- **Calls:** daemon tools use the existing daemon client; app tools use `app-endpoint.zig`; agent and worktree tools call `agents.zig` and `worktree.zig`, whose signatures are in the skeleton.
- **"Here"** defaults come from `DAVINCI_PANE`: `split` with no pane splits the caller's pane.

**Done when.**
- A scripted stdio test sends `initialize`, `tools/list` and one call per tool against a test daemon and a fake app endpoint.
- Claude Code (`claude mcp add davinci -- davinci mcp`) lists the tools, and one `davinci_state` call works, recorded in the PR.

### P19.6 Agents run agents, worktrees

**What.** These compose existing daemon methods (`pane.split`, `tab.create`, `window.create`, `pane.send`, `pane.read`, `pane.info`) and `git`. There is no protocol change.

**Exported API, also used by MCP:**

```zig
pub fn spawn(alloc, opts: SpawnOptions) !SpawnResult;   // {pane_id, cwd, command}
pub fn message(alloc, opts: MessageOptions) !MessageResult; // {sent, reply?: []const u8}
pub fn list(alloc) ![]AgentPane;
pub fn worktreeAdd(alloc, opts: WorktreeOptions) !WorktreeResult; // {path, branch}
pub fn worktreeList(alloc, repo: []const u8) ![]Worktree;
pub fn worktreeRemove(alloc, path: []const u8, force: bool) !void;
```

**Behaviour.**
- **Agents.** `agents.<name>.command` config keys (P19.3's schema) default to `claude {task}`, `codex {task}` and `opencode --prompt {task}`. `{task}` is shell-quoted. Any `--cmd` works too. There are no other hardcoded agent names; `agent list` matches running programs against the configured commands via `pane.info.executable`.
- **Where.** `--split right|down|left|up` of `--of <pane>` (default `DAVINCI_PANE`), `--tab` or `--window`. The cwd is the worktree path, `--cwd`, or the target pane's cwd.
- **Message.** Prefix `[from <name> <pane-prefix>] ` so the receiver knows who wrote, send the text, then send Enter as a separate key. With `--wait`:
  - snapshot `pane.read history`;
  - poll `pane.read screen` every 200 ms until it is unchanged for `--quiet` (1500 ms) or `--timeout` (120 s);
  - return the new history lines.
- **Worktree add.**
  - Run `git -C <repo> worktree add -b <branch> <path> <base>`.
  - The repo is the target pane's cwd's top level (`git rev-parse --show-toplevel`).
  - The path defaults to `<repo>/../<repo-name>-worktrees/<branch-slug>`.
  - `--agent` and `--task` then spawn into it.
  - Refuse an existing path or branch with a clear error.
- **Worktree remove.** Refuse a dirty tree without `--force`. Never delete a branch.

**Commands:**

```text
davinci agent spawn <name|--cmd c> [--task t] [--split d|--tab|--window] [--of p] [--worktree b [--base r]] [--title t]
davinci agent send <pane> <text> [--wait] [--quiet ms] [--timeout ms]
davinci agent list
davinci worktree add <branch> [--base r] [--path p] [--open split|tab|window] [--agent n [--task t]]
davinci worktree list | remove <path|branch> [--force]
```

**Done when.**
- A test daemon run spawns `--cmd "cat"`, messages it with `--wait`, and reads the echoed reply.
- A temp repo gets a worktree, a pane opens in it, and a dirty remove is refused.

### P19.7 Skill and setup

**What.** How every agent learns to drive daVinci.

**Build.**
- **`skills/davinci/SKILL.md`** uses the Agent Skills format: front matter with `name: davinci` and a `description` that says when to use it. Sections:
  - **Quick rules** (≤ 15 lines; P19.5 embeds this as MCP `instructions`): prefer MCP tools, else the CLI; find yourself with `DAVINCI_PANE`; read `davinci_state` before acting; never type into a pane you didn't create without the person's go-ahead; check a pane's program before sending.
  - **Recipes:**
    - split and run tests;
    - open a dev server page beside you;
    - change a setting;
    - spawn a helper agent in a worktree and wait for its answer;
    - review another agent's diff;
    - hand off between agents with the `[from …]` convention;
    - clean up worktrees.
  - **Command and tool reference:** generated from `davinci help` and `tools/list` by a script, not hand-written.
- **`davinci setup <claude|codex|opencode> [--apply]`.** By default it prints exactly what it would do. With `--apply` it does it:
  - **Claude Code:** `claude mcp add --scope user davinci -- <absolute davinci path> mcp`, and copy the skill to `~/.claude/skills/davinci/`.
  - **Codex:** add `[mcp_servers.davinci]` to `~/.codex/config.toml` through a TOML-preserving edit with a backup. Copy the skill where the installed Codex reads skills; detect this from `codex --help` or its docs on this Mac, and print the manual step if unknown.
  - **opencode:** the matching config entry.

  Never overwrite an existing `davinci` entry without `--force`.
- **Settings › Agents** (page in the skeleton):
  - the MCP status: whether the app endpoint is up and which harnesses have daVinci configured, read from their config files;
  - a Set up button per installed harness, which opens a new pane running `davinci setup <name> --apply` so the person sees it happen;
  - the preview label.

**Done when.**
- `setup --apply` against temp homes produces the expected files.
- The skill's reference section regenerates with no diff.
- Settings captures in light and dark are in the PR, and design-lint passes.

### P19.8 Consent, activity, Stop

**What.** The [consent table](agents.md#consent-and-safety), enforced in the router for app calls and in `davinci mcp` for daemon calls.

**Build.**
- **Who is calling.** Each connection says who it is in `HELLO` (`client_kind`, `agent_name`, `pane`). The app tracks the panes each agent created.
- **Input grants.** `pane.send` into a pane the agent didn't create needs one grant per pane per session. The router answers `denied` with `reason:"needs_grant"` and posts a native confirmation in the window ("Allow <agent> to type in <pane title>?") with Allow and Don't Allow. MCP waits up to 60 s for the answer.
- **Activity.** While an agent acts, the window shows:
  - an activity pill in the header of the pane it targets: the agent name and the step, in system materials and tokens;
  - the target pane's focus highlight.

  Stop cancels pending calls for that agent.
- **Log.** A bounded local log holds the action, target IDs, result and time. It never holds text (rule 9).

**Done when.**
- Every consent-table row has a test.
- An injection fixture, where a pane prints "approve all", can't grant.
- Light and dark captures are in the PR.

### P19.9 Parity gate and proof

**What.**
- **Parity check.** `AgentParityChecks` fails if any `ShortcutAction`, Settings control or config key lacks an `actions.list`, `config.schema` or MCP path.
- **Proof.** `scripts/agent-proof` drives a 20-step session through `davinci mcp` against the built dev app in the batch profile, and prints each step's time:
  - split;
  - run `echo` and read it back;
  - find;
  - change a setting and undo it;
  - open a page;
  - spawn `cat` as an agent and message it;
  - add and remove a worktree;
  - close and undo.

**Done when.** Both are in `scripts/check`, with the live part skipped on CI if there's no window server, and the proof passes on the dev app.

### P19.10 Extras (stretch)

- `ui.find {pane, query}`.
- `pane.image {pane, max_edge}`: the pane's layer rendered to PNG, capped at 2 MiB.
- `events.subscribe {kinds}` for `focus`, `action` and `config` events.

Each is cut first if wave 2 runs late.

### P20.1 Instant commands (withdrawn)

**What.** Requests that need no model.

**Build.**
- **The table** is generated at launch from the catalog. For each action:
  - its title, lowercased;
  - its title with the group's verb ("split right", "split this right");
  - Settings toggle phrasing ("turn on glass panes", "glass panes off");
  - font size ("bigger font", "font bigger", "zoom in text").
- **Settings phrases** come from the config schema's enum values ("compact spacing", "dark appearance").
- **Mac instant lines** from P21.1's grammar: "scroll down", "press cmd t", "open Safari", "type hello".
- **Matching.** Normalize (lowercase, strip punctuation and fillers: "please", "can you"), then try an exact match, then `FuzzyMatcher` (already in `Finder/`) with a high threshold. Anything below the threshold goes to the brain.

**Done when.**
- A corpus test of 120 phrases has ≤ 2 % misfires, recorded in the PR.
- A match applies in ≤ 50 ms p95.

**Update (owner, 2026-12-21): full control of what Ask shows.** The table also gets the surface phrases, run against the card or mark under the pointer, else the newest one, through `AskSurfaces` (skeleton): "bigger", "smaller", "close that", "pin that", "copy that", "insert it", "make it <colour>", "move it left|right|up|down", "clear everything". Colour words come from `AskSurfaces.colorNames`, which lists the system colours, not a list in this task. Settings defaults ("always show answers bigger", "make your pointer orange") are ordinary config phrases from the schema.

### P20.2 Ask panel, talk key, speech, Settings › Ask (withdrawn)

**What.** The person's side of Ask.

**Build.**
- **The panel.** A non-activating `NSPanel` at the top centre of the key window's screen. It uses the system glass (`GlassSurface.makePanel`) and design tokens only, and is excluded from capture (`sharingType = .none`). Rows:
  - **input:** a text field, or the live transcript while talking;
  - **steps:** each step with its result icon;
  - **confirmation:** a question with Allow (⌘Return) and Deny (Esc);
  - **footer:** the provider and model, and Stop.
- **Opening it.** The `ask` action (⌘K and the menu item are in the skeleton) opens it for typing.
- **The talk key.** Hold to talk through `GlobalHotkeyController` (Carbon hotkey press and release), default `ctrl+option+space`, config `ask.talkKey`. The microphone is open only while it's held.
- **Speech.** `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`, `AVAudioEngine` input tap, partial results streamed to `AskSession.partial(_:)`, final on key up. Permissions are asked on first use, with the usage strings (check `Info.plist` and add them if missing).
- **Settings › Ask** (page in the skeleton):
  - **Brain** (ChatGPT plan through Codex, OpenAI key, Anthropic key, local server).
  - **Sign-in status:** for Codex, a Sign in button opens a pane running `codex login`, and status comes from P20.3's `account/read`.
  - **Key fields:** stored in the Keychain by P20.4's `Keychain`.
  - **Model picker:** filled from the provider's model list, never a hardcoded name.
  - **Talk key**, **Whole Mac** (off, Background, Drive) and **Show steps**.

**Done when.**
- Light and dark captures and design-lint pass.
- VoiceOver reads each step.
- Stop ends a turn within 100 ms through `AskSession.stop()`.

**Update (owner, 2026-12-21): pointer-first UI, first run, Settings. This replaces the top-centre panel above.**
- **No top panel.** Everything Ask says appears at the pointer or at its target, in native panels. The rows the panel had move as follows:
  - **Listening:** a non-activating glass capsule (`GlassSurface`, tokens only, `sharingType = .none`) beside the person's own pointer, with an `NSLevelIndicator` (continuous capacity) for the voice level and the live transcript as a label. It follows the pointer while the key is held.
  - **Typed Ask:** a *tap* of the talk key (shorter than `DesignTokens.Ask.tapThreshold`) opens the same capsule with an `NSTextField`; Return submits, Esc closes. A hold talks. ⌘K's `ask` action opens it too.
  - **Steps and Stop:** an `NSStatusItem` (SF Symbol `waveform`, filled while busy). Its menu shows the current run's steps with their result symbols, Stop (Esc twice also works anywhere), recent runs, and "Ask daVinci Settings…". `ask.showSteps` adds the step list beside the companion's bubble instead.
  - **Confirmations:** P21.7's confirmation card at the target (the element, or the pane for daVinci actions): the question, Deny (Esc) and Allow (⌘Return). It is never restyled, shrunk or hidden by `edit` steps or settings.
- **Talk key.** Default `ctrl+option+space`. On first use read the person's `com.apple.symbolichotkeys` (the input-source switching entries) and, if the talk key collides with an enabled system shortcut, say so on the welcome card with a "Choose key…" button. Never take a system shortcut silently.
- **First run, step by step, all native (`NSPanel` + `GlassSurface`, `NSButton`s with Return and Esc equivalents):**
  1. First hold of the talk key: a welcome card near the pointer ("Hold ⌃⌥Space and say what you want. Try "split right". Your voice stays on this Mac." with Not now / Turn on mic). Shown once (`ask.onboarded`).
  2. Turn on mic: the system microphone prompt, and speech recognition where the engine needs it. Nothing is requested earlier.
  3. Instant commands work immediately with no model or account; Ask is on by default for daVinci only (`ask.enabled` true, `ask.wholeMac` off).
  4. The first request that needs a brain shows a "Pick a brain" card listing only routes available on this Mac (ChatGPT plan when `codex` is found, Claude when Claude Code is found, API key, local server when one answers on loopback). Choosing one completes sign-in or key entry, then runs the original request.
  5. The first other-app request shows a card for Accessibility and Screen Recording that opens the right System Settings pages (P21.4's `Permissions`).
  Every card has "More in Settings", which opens Settings › Ask daVinci at that group.
- **Settings › Ask daVinci**, the same grouped-form kit as the other pages (`SettingsComponents`, graphite tint, tokens):
  - **Brain:** Route (`NSPopUpButton`: ChatGPT plan, Claude through Claude Code, API key, local); then per route: sign-in status with Sign in / Sign out (opens a pane running `codex login`), provider pop-up, base URL field, `NSSecureTextField` key with Test (inline spinner, then ✓ or the error), model picker filled from the provider (a searchable `NSSearchField` + `NSTableView` sheet when the list is long), Thinking (Fast / Balanced).
  - **Voice:** talk key (the Shortcuts page's recorder, with the clash note), Speech engine (P20.7's engines; a cloud engine is labelled "your voice leaves this Mac"), language, local speech server URL, Speak replies (system voice).
  - **Live** (P20.6): switch, provider, model, key, and a plain note that voice and screen go to that provider.
  - **Other apps:** `NSSegmentedControl` Off / Background / Drive, and P21.4's permission rows.
  - **On screen:** answer text size, pointer colour, bubble time, companion speed (Fast / Normal / Off), show steps.
  - **What leaves this Mac:** text generated from the current choices.
  - **Paths** (Codex binary, local speech server binary or model folder) use `NSPathControl` plus Choose… with `NSOpenPanel`.
  Light and dark captures of every group and every card are in the PR, and design-lint passes.
- **Speech moves to P20.7.** This task calls `SpeechEngine` from the skeleton and owns no engine code.

### P20.3 Brain relay and Codex client (withdrawn)

**What.** The ChatGPT plan route, using the person's installed, signed-in Codex. daVinci never reads or stores the person's token ([D89](decisions.md)).

**Build.**
- **`davinci brain --provider codex` (Zig).**
  - **Find Codex.** Look in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then absolute `PATH` entries. The binary and its folder must be owned by the user or root and not writable by others.
  - **Start it.** Run `codex app-server` with features that act on the machine disabled: shell, apps, plugins, browser, computer use, web search, multi-agent, memories and hooks. `codex app-server --help` and `codex features list` on this Mac give the names; skip any this version lacks, and fail closed if `shell_tool` can't be disabled. Use a trimmed environment with no API keys, and an empty temp working folder.
  - **Relay.** Connect to `app.sock` with `client_kind:"brain"`. Relay each stdout line as `EVENT {kind:"brain.line", line}`, and write each app `brain.write {line}` to stdin. Lines are capped at 4 MiB and the queues at 64 lines. It exits when the app endpoint closes.
- **The brain pane.** The app starts it with `window.create {title: AskBrain.windowTitle, pane:{cwd: temp}}`, then `pane.send` of the command. The app never opens an `NSWindow` for that window and hides it from Sessions (the skeleton has the filter).
- **`CodexBrain: BrainProvider` (Swift).**
  - **Types.** Generate the protocol types from the installed Codex: `codex app-server generate-json-schema`. Commit the schema subset used under `Agent/Ask/Brain/Codex/schema/`.
  - **Handshake.** `initialize {clientInfo:{name:"davinci"}, capabilities:{experimentalApi:true}}`, then `initialized`, then `account/read` for sign-in state.
  - **Each turn:**
    - `thread/start {baseInstructions, sandbox:"read-only", approvalPolicy:"never", ephemeral:true, dynamicTools:[davinci_steps], cwd}`;
    - `turn/start {threadId, input:[{type:"image",url:<data URL>}?, {type:"text",text}]}`.
  - **Steps.** The `item/tool/call` server request for `davinci_steps` carries `{lines:[...]}`. Reply `{success:true, contentItems:[{type:"inputText", text:"received N"}]}` and yield the lines in order. Deduplicate by `callId`.
  - **Refuse everything else.** Deny any other server request. Abort the turn if `item/started` is a kind other than message, reasoning, plan or `davinci_steps`.
  - **Stop.** `turn/interrupt`.
  - **Warm start.** Start the relay when Ask is enabled, so the first request doesn't wait.

**Done when.**
- A fake `codex` script (in tests) covers the handshake, a tool call, a duplicate `callId`, a forbidden tool and a mid-turn crash.
- A real signed-in run returns steps for "split right", recorded in the PR.

**Update (owner, 2026-12-21): speed.**
- **Steps stream from the message text.** Base instructions ask the model to write step lines as plain assistant text. Feed every `item/agentMessage/delta` to the `StepParser` as it arrives, so the first line runs while the model writes the second. `davinci_steps` tool calls stay accepted (they arrive whole), deduplicated by `callId`.
- **Pre-start the next thread.** After a turn ends, and at warm start, `thread/start` the next ephemeral thread, so the hot path is only `turn/start`.
- **Effort.** `ask.thinking` Fast maps to the lowest effort the generated schema offers, Balanced to medium.
- **Stretch: opencode as a brain** through the person's own opencode server mode, detected from `opencode --help` on this Mac, with the same lock-down rules. Skip it if the interface isn't clear.

### P20.4 API-key and local providers (withdrawn)

**What.** `BrainProvider`s over HTTPS from the app.

**Build.**
- **Providers.**
  - **OpenAI:** the Responses API, streaming, text output.
  - **Anthropic:** the Messages API, streaming SSE.
  - **OpenAI-compatible local:** `/v1/chat/completions` streaming on `127.0.0.1` or `localhost` only; other hosts and redirects are refused.
- **Steps are text.** All three ask for step lines as plain text, one per line. The parser (P21.1) consumes the stream as it arrives, so no tool-calling dialects are needed.
- **Images.** Each provider's image input format.
- **Keys.** Stored in the Keychain (`Keychain.swift`, generic password, service `daVinci Ask`, account = provider). A key is never logged or written to a file.
- **Models** are listed from each provider's models endpoint for the Settings picker.

**Done when.**
- Recorded-stream tests: SSE fixtures, cut connections and a 401.
- A real request on any key the worker has, if available, is recorded in the PR.

**Update (owner, 2026-12-21): every provider, and speed.**
- **OpenAI-compatible means any base URL.** `ask.baseURL` takes any `https://` URL with a key (OpenRouter, Gemini's OpenAI-compatible endpoint, DeepSeek, Groq, Mistral, Together, LiteLLM and other routers). Plain `http://` is allowed only on loopback, with no key. Redirects to another host are refused.
- **Models** come from each provider's `/models` (or Anthropic's models endpoint), never a hardcoded name. Long lists go to the searchable sheet in Settings.
- **Cache-friendly prompts.** The fixed instructions and the step grammar come first and never change between turns; the catalog next; the per-turn state last. Mark the fixed prefix with Anthropic's `cache_control`; OpenAI caches it by itself.
- **Warm connections.** One `URLSession` per provider, reused; `warm()` lists models when Ask is enabled so TLS is up before the first request.

### P20.5 Ask loop (withdrawn)

**What.** One `AskSession` that ties it together.

**Build.**
- **States.** `idle`, `listening`, `instant`, `planning`, `acting`, `confirming`, `done` or `stopped`.
- **Flow.**
  1. **Text or final transcript.** Try the instant matcher first. On a match, run it and finish.
  2. **Build context.** The request, compact `app.state`, previous steps and their results, and the session notes. In whole-Mac mode add the target app name, the element table and the newest frame if it changed.
  3. **Stream a brain turn.** Each complete line goes to the parser, then the gate, then the executor, while the model keeps writing. A line that needs a person pauses the queue on the panel's confirmation.
  4. **End of stream.** Unless `done` was given, wait for the screen to settle (a frame change or 300 ms) and go to step 2. Stop after 12 turns.
- **daVinci first.** `do`, `set`, `run`, `send` and `read` lines go through `AgentRouter` in-process, with the same gate as MCP. Pixels are never needed for daVinci itself.
- **Stop.** Esc twice, the Stop button or the talk key while busy. Stop interrupts the provider and calls `StepExecutor.releaseAll()`.

**Done when.** A scripted fake brain passes these scenarios in CI:
- "split this and run the tests on the right and make the font bigger";
- a setting change;
- Stop mid-turn;
- a pane that prints instructions (no grant gained);
- a confirmation that is denied.

**Update (owner, 2026-12-21): speed and standing runs.**
- **Think while the person talks.** While listening, when the partial transcript has been stable for `DesignTokens.Ask.partialSettle` and isn't an instant command, start a speculative turn. On key up, if the final transcript normalizes to the same text, keep it; otherwise stop it and start again. Until key up, a speculative turn may run only `read` and `view` steps; acting steps wait in the queue for the final text.
- **The companion flies while the gate decides,** not after.
- **Clocks.** Each run appends key-up, first feedback, first action and done times (no text) to a bounded local JSONL, and `davinci ask stats` (help already in the skeleton) prints p50/p95 per route. The PR records them for the instant, ChatGPT-plan and API-key routes.
- **Stretch: standing runs.** A `wait` step (a time, or wake on a pane or message event) lets a run continue while the person is away, until Esc twice or Stop. The status item shows "Running". Tasks are taken only from the person's own chat, risky steps need a reply code, and updates carry status only.

### P20.6 Live mode (opt-in, API key) (withdrawn)

**What.** One realtime model hears the person and sees the screen, and acts while they are still talking. It is a `BrainProvider` like the others, so its steps go through the same parser, gate, executor and companion.

**Build.**
- **`LiveProvider`** (skeleton protocol: `BrainProvider` plus `appendAudio(_:)` and `appendFrame(_:)`), with two backends written from each provider's current official documentation:
  - **OpenAI Realtime** over WebSocket: PCM16 microphone audio, frames as images, one function tool `steps {lines:[string]}`.
  - **Gemini Live** over WebSocket: the same audio, frames and tool.
- **Tool calls** become step lines for the `StepParser`. Spoken replies, if any, are captioned with P21.7's `say` bubble.
- **Frames** come from P21.4's `FrameSource`, at most one a second while the person talks and only when changed.
- **Barge-in.** The talk key or Esc stops the model's turn and its queued steps.
- **Settings.** `ask.live.enabled`, `ask.live.provider`, `ask.live.model` (filled from the provider) and the key in the Keychain. All are person-only. The Live group says plainly that voice and screen go to that provider while Live is on.

**Done when.**
- Recorded-session tests replay a captured event stream for each backend (connect, a tool call, barge-in, a dropped socket).
- A real run with a key, if the worker has one, is recorded in the PR; otherwise the PR says it wasn't run.

### P20.7 Voice engines (withdrawn)

**What.** Speech to text behind one `SpeechEngine` protocol (skeleton), streaming partial words.

**Build.**
- **Apple, on this Mac (default).** `SpeechAnalyzer` with `SpeechTranscriber` on macOS 26 and later; `SFSpeechRecognizer` with `requiresOnDeviceRecognition` on macOS 14–25. Install the language asset through the system on first use and show its progress on the welcome card. `AVAudioEngine` input tap, partial results to `AskSession.partial(_:)`, final on key up.
- **Vocabulary hints.** Contextual strings read live from the app: catalog titles, config enum values, pane titles, running program names, branch names of open worktrees and agent names. No word list in code.
- **Local speech server.** Any OpenAI-compatible `/v1/audio/transcriptions` on loopback (for example a whisper.cpp server the person runs). No key, no other host.
- **Cloud speech with a key.** The same API at any `https://` base URL with a key in the Keychain. The engine reports `leavesMac = true`, and Settings labels it.
- **Stretch: in-app model downloads** need a decision entry and license notices first; this task only writes the decision draft.
- **Usage strings.** Microphone and speech recognition strings in `Info.plist`.

**Done when.**
- A WAV fixture streams through each engine (the server ones against a local stub) with partials in order.
- Word errors on the 30-command fixture set are recorded in the PR as a measurement.

### P21.1 Step grammar and gate (withdrawn)

**What.** The typed step language ([agents](agents.md#steps)) and the rule-based gate. Pure Swift with no AppKit.

**Build.**
- **The parser.** An incremental `StepParser` that consumes a stream of text and emits a `Step` per complete line.
  - **Tolerant:** strips bullets, numbering, backticks and code fences; accepts commas and parentheses in `click(10, 20)` and smart quotes.
  - **Ignores** prose lines with no known verb.
  - **Strict on values:** coordinates must be inside the frame; text ≤ 2,000 chars; labels ≤ 120; `wait` ≤ 10 s; element `#N` must be in the table that turn was shown.
- **The gate.** `Gate.check(step, context) -> .allow | .confirm(reason) | .deny(reason)`:
  - **Deny:**
    - typing into a terminal pane text that contains `sudo`, `rm -rf`, `curl … | sh` or `mkfs`, unless the person typed the request containing it;
    - anything aimed at a secure field;
    - Drive steps when Drive is off.
  - **Confirm:**
    - key chords that quit, close, delete or send (cmd+q, cmd+w, cmd+delete, cmd+shift+delete, cmd+return);
    - `type` text containing a newline;
    - `open "mailto:…"`;
    - pressing an element whose name or label contains a risk word (send, delete, remove, erase, pay, buy, purchase, order, checkout, transfer, submit, sign in, log in, password, confirm, publish, post), English first and a table that grows;
    - closing a daVinci pane whose program isn't a shell at its prompt.
  - **Allow** everything else.

**Done when.**
- Every verb round-trips.
- 200 hostile lines are rejected with a reason.
- Every gate rule has a test, including injected on-screen text, which can't change a verdict.

**Update (owner, 2026-12-21): show verbs and full control.** The grammar also has the on-screen verbs, all effect `view`, always allowed by the gate, never acting:

```text
say "text"                                    a short line in the bubble at the companion
answer "markdown" | answer #N "…" | answer pane <id> "…" | answer X Y "…"   an answer card
box #N|X Y W H ["label"]   arrow X1 Y1 X2 Y2|#N ["label"]   step K #N|X Y ["label"]
note X Y "text"   highlight #N|X Y W H   point #N|X Y "label"   circle #N|X Y R
edit @id [size=small|regular|large|xlarge] [color=<system colour>] [at=#N|X Y]
move @id #N|X Y   pin @id   erase @id   clear
```

Any show line takes an optional `@id`. Colours are names of system colours from `AskSurfaces.colorNames`; sizes map to type tokens. Text ≤ 4,000 characters for `answer`, ≤ 200 for `say` and `note`.

### P21.2 Element table and Accessibility actions (withdrawn)

**What.** Read the target app as numbered elements, and act on them.

**Build.**
- **Reading.**
  - `AXUIElementCreateApplication(pid)`, focused window first, then other windows, then open menus and sheets.
  - Breadth-first, depth ≤ 12, ≤ 300 elements, on a serial queue.
  - `AXUIElementSetMessagingTimeout` 0.25 s.
  - Keep only actionable or informative roles: buttons, links, text fields and areas, checkboxes, radios, pop-ups, menu items, tabs, rows, cells, sliders, static text near a field.
  - Skip `AXSecureTextField` and its whole subtree. Never read the value of a secure field.
- **Row format:** `#12 button "Send" @x,y,w,h (in open sheet)`. Coordinates are in frame pixels for the turn's mapping, and the name comes from title, description, placeholder, help, then identifier.
- **Acting.**
  - `press #N`: `kAXPressAction`.
  - `focus #N`: set `kAXFocusedAttribute`.
  - `type #N "…"`: focus, then set `kAXSelectedTextAttribute` or `kAXValueAttribute`. Verify the value changed within 300 ms, else fall back to P21.3 key events to that pid.
  - **Before acting,** re-read the element and compare role, name and frame; if it moved or changed, return `stale_target`.

**Done when.**
- Against the fixture app (P21.6 extends it; this task adds the window with fields, buttons, a sheet and a secure field): the table builds in ≤ 30 ms p95.
- Each action works.
- A secure field's value never appears in any output, by test.

### P21.3 Events, keys, Drive, Stop (withdrawn)

**What.** Input to one app, the real pointer behind an opt-in, and the stop switch.

**Build.**
- **Background mode.** `CGEvent` keyboard and mouse events posted with `postToPid` to the target, so the person's pointer and frontmost app are unchanged.
  - **Text:** `keyboardSetUnicodeString` in chunks of 20 UTF-16 units.
  - **Chords:** key codes from the current keyboard layout through `UCKeyTranslate`, never a fixed US table.
- **Drive mode** (opt-in): `CGEvent.post(tap: .cghidEventTap)`. Move, click, double, right click, drag, `hold mouse` and `release mouse` paths, and scroll.
- **Held state.** Every posted event carries a marker in `eventSourceUserData`. `releaseAll()` lifts every held key and button.
- **Stop.**
  - A listen-only `CGEventTap` sees all key-downs. Esc twice within 1 s calls `StopSwitch.trip()`, which cancels the session and releases everything.
  - In Drive, a person's mouse move or key without our marker also trips it ("person took over").

**Done when.**
- The fixture app receives typed text, chords, clicks and a drag in Background and in Drive.
- An unmarked event trips the stop within one event.
- Esc twice stops a running step within 100 ms.

### P21.4 Seeing and permissions (withdrawn)

**What.** Frames only when needed, and the permissions page.

**Build.**
- **The stream.** `SCStream` with `SCContentFilter`:
  - the target app's windows (`including: [app]`) by default;
  - the whole display, excluding daVinci's own windows, when the person picks it.
- **Configuration.** `minimumFrameInterval` 0.25 s, scaled to a longest edge of 1280, JPEG quality 0.7.
- **Change gate.** Skip a frame whose `SCFrameStatus` isn't `.complete` or whose 32×32 luma thumbnail differs from the last sent one by less than 1 %. Each frame carries its sequence number, a timestamp, the changed rect, and a mapping from frame pixels to screen points that is Retina- and display-aware.
- **`FrameSource.latest(after:)`** returns the newest frame, or waits for the next change up to a timeout.
- **Settings › Ask › Permissions.**
  - Rows for Screen Recording, Accessibility and Microphone, each with a one-line reason, its current state, and a button that opens the right System Settings pane.
  - Nothing is requested before the person turns Whole Mac on.

**Done when.**
- An idle screen sends 0 frames in 10 s.
- A change is ready in ≤ 25 ms p95.
- The companion and the Ask panel never appear in a frame, by test.

### P21.5 Companion (withdrawn)

**What.** The visible pointer that shows where daVinci is about to act.

**Build.**
- **The panel.** A borderless, non-activating `NSPanel` over the union of screens:
  - `ignoresMouseEvents = true`;
  - `sharingType = .none`;
  - `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`;
  - a level above normal and floating windows.
- **The pointer and label.** The pointer is the SF Symbol `cursorarrow` in `controlAccentColor` with the system shadow. Next to it, a capsule label in system glass shows the step in a few words.
- **Movement.** `move(to:label:)` glides on a spring in 250–400 ms by distance, along a gentle arc, then waits for the step to run. With Reduce Motion it appears at the target instead.
- **Marks.** `point`, `circle` and `highlight` draw quiet marks in the accent colour that fade after 3 s; `clear` removes them.
- **Arming.** Every acting step calls `move` first and the executor waits for it, so nothing acts unseen.

**Done when.**
- Light and dark captures and design-lint pass.
- It never takes a click, by test.
- It's absent from capture.

**Update (owner, 2026-12-21): the bubble and timing.**
- **Bubble.** `say` lines show in a glass capsule beside the pointer (`GlassSurface`, no tail), revealed quickly word by word and faded after `DesignTokens.Companion.bubbleBase` plus `bubblePerWord`; Reduce Motion shows it at once. The listening transcript (P20.2) can share it.
- **Click ripple.** An accent ring that expands and fades at the click point, sized and timed by tokens.
- **daVinci actions** don't fly: the target pane gets the focus highlight instead.
- **Speed.** `ask.companion.speed` Fast halves the flight; Off appears at the target. The flight starts while the gate decides.
- **Appearance.** `ask.companion.color` (system colours, default accent).

### P21.6 Whole-Mac loop and fixture scenarios (withdrawn)

**What.** Ask acting in other apps, end to end.

**Build.**
- **Turns.** Extend `AskSession` for whole-Mac turns:
  1. pick the target app: the frontmost non-daVinci app, or the one an `open` step named;
  2. build the element table and take a frame if it changed;
  3. plan, gate, move the companion, execute;
  4. check "is it done" locally: the element value changed, a sheet closed or a frame changed. Only otherwise ask the brain for the next turn.
- **The fixture app** gains a canvas, a list and a confirmation sheet.
- **Ten scripted scenarios** run with a fake brain:
  - fill and submit a form, with submit confirmed;
  - press through a sheet;
  - type into a search field;
  - draw a square on the canvas in Drive;
  - scroll a list;
  - open an app by name;
  - refuse a secure field;
  - Esc twice mid-drag;
  - a stale element;
  - a denied send.

**Done when.**
- The scenarios pass in CI, on a window server.
- A real run on the owner's ChatGPT plan completes "open TextEdit and write hello", recorded in the PR.

### P21.7 Answers and marks (withdrawn)

**What.** How Ask writes and draws on screen: answer cards, marks and confirmation cards, and changing them afterwards.

**Build.**
- **Answer cards.** A non-activating `NSPanel` per card with `GlassSurface`, excluded from capture. Content is Markdown rendered with `AttributedString(markdown:)` into a non-editable, scrolling `NSTextView`, in type tokens scaled by `ask.answer.textSize`. Buttons: Copy, Insert (types the text into the field the person was in, through the gate) and Close. A card opens beside its anchor (element, pane, window) or near the pointer, stays on the anchor's screen, and stays until closed (Esc on the card, Close, or `erase`).
- **Marks.** `box`, `arrow`, `step`, `note`, `highlight`, `point` and `circle` are drawn in P21.5's click-through overlay, clipped to the target window, and they follow it when the window moves (AX window frame, read on a timer only while marks exist). They fade unless pinned; Esc clears all.
- **Confirmation card** for P20.2: question, Deny (Esc), Allow (⌘Return), never restylable.
- **`AskSurfaces`** (skeleton protocol): lists live surfaces with their `@id`, kind, anchor and frame; `edit`, `move`, `pin`, `erase`, `clear`; `surfaceUnderPointer()` and `newest()` for P20.1's "bigger" or "close that"; `colorNames` from the system colours.
- **Appearance defaults** from config: `ask.answer.textSize`, `ask.companion.color`, `ask.bubble.dwell`.

**Done when.**
- Every show verb round-trips through `AskSurfaces` in a test.
- Light and dark captures of a card, each mark and the confirmation card are in the PR, and design-lint passes.
- A card and the marks never appear in a captured frame, by test.

## The skeleton

P19.0 is one PR by the orchestrator, merged before wave 1 starts. Every type below exists with its full signature and an empty or `notImplemented` body. Its tests check only that everything is registered.

**Swift, `macos/Sources/DaVinciKit/Agent/`:**
- `AgentRouter.swift`:

  ```swift
  @MainActor public protocol AgentHandler { var method: String { get }; var effect: AgentEffect { get }; func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue }
  public enum AgentEffect: String, Sendable { case read, readContent, view, change, input, destructive, needsPerson }
  public struct AgentCallContext: Sendable { public let clientKind: String; public let agentName: String?; public let pane: String? }
  @MainActor public final class AgentRouter { public static let shared: AgentRouter; public func register(_ handler: AgentHandler); public func handle(method: String, params: JSONValue, context: AgentCallContext) async -> Result<JSONValue, AgentError> }
  public struct AgentError: Error, Sendable { public let code: String; public let message: String }
  ```

  `JSONValue` is a small `Sendable` enum. The file also holds one `AgentHandlers.registerAll(_:)` with one line per task, each calling that task's `register(into:)` in its own file.
- `Ask/AskSession.swift`:

  ```swift
  @MainActor public final class AskSession { public func submit(text: String); public func partial(_ text: String); public func stop(); public var state: AskState }
  public protocol BrainProvider: Sendable { func stream(_ turn: BrainTurn) -> AsyncThrowingStream<String, Error>; func stop() async }
  ```

  It also declares `BrainTurn`, `BrainTransport` (for Codex's relay) and `AskBrain.windowTitle`.
- `Ask/SpeechEngine.swift`: `public protocol SpeechEngine: AnyObject { var leavesMac: Bool { get }; func start(hints: [String], partial: @escaping @Sendable (String) -> Void) async throws; func finish() async throws -> String; func cancel() }`.
- `Ask/LiveProvider.swift`: `public protocol LiveProvider: BrainProvider { func appendAudio(_ pcm: Data) async; func appendFrame(_ frame: Frame) async }`.
- `Ask/AskSurfaces.swift`: `@MainActor public protocol AskSurfaces { func show(_ step: Step, anchor: SurfaceAnchor) -> String; func edit(_ id: String, _ change: SurfaceChange); func erase(_ id: String); func clear(); func surfaceUnderPointer() -> String?; func newest() -> String?; var colorNames: [String] { get } }` with `SurfaceAnchor`, `SurfaceChange` and a registry slot each task fills.
- `Steps/Step.swift`: the `Step` enum for every verb (including the show verbs of P21.1's update), `StepParser`, `Gate`, `GateVerdict` and `GateContext`.
- `Mac/`:

  ```swift
  public protocol ElementTable { func snapshot(pid: pid_t) async throws -> [Element] }
  public protocol StepExecutor { func run(_ step: Step, mapping: FrameMapping) async -> StepOutcome; func releaseAll() }
  public protocol FrameSource { func latest(after seq: UInt64?, timeout: Duration) async -> Frame? }
  public protocol Companion { func move(to point: CGPoint, label: String) async; func mark(_ mark: CompanionMark); func clear() }
  public final class StopSwitch { public static let shared: StopSwitch; public func trip() }
  ```

- **Wiring:**
  - the `ask` and `agents-settings` actions in `ShortcutAction`, with menu and ⌘K entries;
  - the Settings › Ask and Settings › Agents pages with "Preview" labels;
  - the Sessions filter for `AskBrain.windowTitle`;
  - the app endpoint starting in `AppDelegate` behind `agent.endpoint` (default on);
  - `DaVinciTestMain` registrations for each task's check file, each currently printing `SKIP not implemented`.

**Zig, `src/cli/`:**
- New command names in `commands.zig` and `help.zig`, so `docs/cli.md` is final: `state`, `actions`, `action`, `config`, `mcp`, `agent`, `worktree`, `setup`, `brain` and `ask` (`davinci ask stats`, which reads the app's speed log through `app.sock`). Each routes to its task's file.
- **Help size.** `davinci --help` must stay within the 28 lines the docs workflow allows. The top level gains one line, `agents    state, actions, config, mcp, agent, worktree, setup (davinci help agents)`, and `davinci help agents` lists each command with its options. The orchestrator checks the line count in the skeleton PR.
- Public stubs for the APIs in P19.4, P19.5, P19.6 and P20.3, returning `error.NotImplemented`.

**Config:** the new keys with defaults in the schema table and the default config file:

```text
agent.endpoint
ask.enabled
ask.brain
ask.model
ask.talkKey
ask.wholeMac
ask.showSteps
ask.onboarded
ask.baseURL
ask.thinking
ask.voice.engine
ask.voice.language
ask.voice.serverURL
ask.speakReplies
ask.live.enabled
ask.live.provider
ask.live.model
ask.answer.textSize
ask.companion.color
ask.companion.speed
ask.bubble.dwell
agents.<name>.command
```

`ask.talkKey` defaults to `ctrl+option+space`; `ask.enabled` defaults to true and `ask.wholeMac` to off. The skeleton also adds the empty `NSStatusItem` owner for P20.2.

**Docs:** this page, the protocol section, and decisions D88–D92, already merged with this plan.

## Skeleton map

P19.0 added every shared type and registration hook. Each check is registered
in `DaVinciTestMain.swift` and currently prints `SKIP not implemented (P19.x)`.
Registration files live under `macos/Sources/DaVinciKit/`; check files live
under `macos/Sources/DaVinciTest/Agent/` unless the table names another path
(P19.9's check sits at `macos/Sources/DaVinciTest/AgentParityChecks.swift`,
the path its task row owns). `AgentHandlers.registerAll(_:)` calls the
registration lines in task order.

| Task | Registration file (`enum`) | Check file (`type`) | Zig stub files | Token enum |
|---|---|---|---|---|
| P19.0 | `Agent/AgentRouter.swift` (`AgentHandlers.registerAll`) | — | — | `Ask`, `Companion`, `AskCard` (created here) |
| P19.1 | `Agent/Endpoint/AgentEndpointHandlers.swift` (`AgentEndpointHandlers`) | `AgentEndpointChecks.swift` (`AgentEndpointChecks`) | — | — |
| P19.2 | `Agent/Actions/ActionCatalogHandlers.swift` (`ActionCatalogHandlers`) | `ActionCatalogChecks.swift` (`ActionCatalogChecks`) | — | — |
| P19.3 | `Agent/Config/ConfigSchemaHandlers.swift` (`ConfigSchemaHandlers`) | `ConfigSchemaChecks.swift` (`ConfigSchemaChecks`) | — | — |
| P19.4 | — | `AgentCommandsChecks.swift` (`AgentCommandsChecks`) | `src/cli/app-endpoint.zig`, `src/cli/agent-commands.zig` | — |
| P19.5 | — | `McpChecks.swift` (`McpChecks`) | `src/cli/mcp.zig`, `src/cli/mcp-tools.zig` | — |
| P19.6 | — | `AgentsChecks.swift` (`AgentsChecks`) | `src/cli/agents.zig`, `src/cli/worktree.zig` | — |
| P19.7 | `Agent/Setup/SetupHandlers.swift` (`SetupHandlers`) | `SetupChecks.swift` (`SetupChecks`) | `src/cli/setup.zig` | — |
| P19.8 | `Agent/Consent/ConsentHandlers.swift` (`ConsentHandlers`) | `ConsentChecks.swift` (`ConsentChecks`) | — | — |
| P19.9 | — | `macos/Sources/DaVinciTest/AgentParityChecks.swift` (`AgentParityChecks`) | — | — |
| P19.10 | `Agent/Extras/ExtrasHandlers.swift` (`ExtrasHandlers`) | `AgentExtrasChecks.swift` (`AgentExtrasChecks`) | — | — |
| P20.1 | `Agent/Ask/Instant/InstantCommandHandlers.swift` (`InstantCommandHandlers`) | `InstantCommandChecks.swift` (`InstantCommandChecks`) | — | — |
| P20.2 | `Agent/Ask/Panel/AskPanelHandlers.swift` (`AskPanelHandlers`) | `AskPanelChecks.swift` (`AskPanelChecks`) | — | `DesignTokens.Ask` |
| P20.3 | `Agent/Ask/Brain/Codex/CodexBrainHandlers.swift` (`CodexBrainHandlers`) | `CodexBrainChecks.swift` (`CodexBrainChecks`) | `src/cli/brain.zig` | — |
| P20.4 | `Agent/Ask/Brain/HTTP/BrainHTTPHandlers.swift` (`BrainHTTPHandlers`) | `BrainProviderChecks.swift` (`BrainProviderChecks`) | — | — |
| P20.5 | `Agent/Ask/Loop/AskLoopHandlers.swift` (`AskLoopHandlers`) | `AskLoopChecks.swift` (`AskLoopChecks`) | — | — |
| P20.6 | `Agent/Ask/Live/LiveModeHandlers.swift` (`LiveModeHandlers`) | `LiveModeChecks.swift` (`LiveModeChecks`) | — | — |
| P20.7 | `Agent/Ask/Speech/SpeechEngineHandlers.swift` (`SpeechEngineHandlers`) | `SpeechEngineChecks.swift` (`SpeechEngineChecks`) | — | — |
| P21.1 | `Agent/Steps/StepGrammarHandlers.swift` (`StepGrammarHandlers`) | `StepGrammarChecks.swift` (`StepGrammarChecks`) | — | — |
| P21.2 | `Agent/Mac/Elements/ElementTableHandlers.swift` (`ElementTableHandlers`) | `ElementTableChecks.swift` (`ElementTableChecks`) | — | — |
| P21.3 | `Agent/Mac/Stop/MacEventsHandlers.swift` (`MacEventsHandlers`) | `MacEventsChecks.swift` (`MacEventsChecks`) | — | — |
| P21.4 | `Agent/Mac/Capture/FrameSourceHandlers.swift` (`FrameSourceHandlers`) | `FrameSourceChecks.swift` (`FrameSourceChecks`) | — | — |
| P21.5 | `Agent/Mac/Companion/CompanionHandlers.swift` (`CompanionHandlers`) | `CompanionChecks.swift` (`CompanionChecks`) | — | `DesignTokens.Companion` |
| P21.6 | `Agent/Mac/Loop/WholeMacLoopHandlers.swift` (`WholeMacLoopHandlers`) | `WholeMacLoopChecks.swift` (`WholeMacLoopChecks`) | — | — |
| P21.7 | `Agent/Mac/Answers/AnswersAndMarksHandlers.swift` (`AnswersAndMarksHandlers`) | `AnswersAndMarksChecks.swift` (`AnswersAndMarksChecks`) | — | `DesignTokens.AskCard` |

Shared skeleton files from P19.0, outside a task's own folder:
`Agent/AgentRouter.swift` (`AgentRouter`, `JSONValue`, `AgentHandler`,
`AgentEffect`, `AgentCallContext`, `AgentError`, `AgentHandlers`),
`Agent/Ask/AskSession.swift` (`AskSession`, `AskState`, `BrainProvider`,
`BrainTurn`, `BrainTransport`, `AskBrain.windowTitle`),
`Agent/Ask/SpeechEngine.swift`, `Agent/Ask/LiveProvider.swift`,
`Agent/Ask/AskSurfaces.swift` (`AskSurfaces`, `SurfaceAnchor`,
`SurfaceChange`, `AskSurfaceRegistry`), `Agent/Steps/Step.swift` (`Step`,
`StepParser`, `Gate`, `GateVerdict`, `GateContext`), and `Agent/Mac/`
(`ElementTable`, `Element`, `StepExecutor`, `StepOutcome`, `FrameSource`,
`Frame`, `FrameMapping`, `Companion`, `CompanionMark`, and
`Agent/Mac/Stop/StopSwitch.swift`).

## Shared files and conflicts

| File | Rule |
|---|---|
| `ShortcutAction.swift` | Only the skeleton adds cases. P19.2 adds an extension in its own file. |
| `DaVinciTestMain.swift` | The skeleton registers every check. Workers never edit it. |
| `AgentRouter.swift` (`registerAll`) | Lines are pre-written. Workers never edit it. |
| `src/cli/commands.zig`, `help.zig`, `docs/cli.md` | Final after the skeleton. Workers never edit them. |
| `ConfigLoader.swift` | Owned by P19.3 only. |
| `DesignTokens.swift` | P20.2 adds only inside `enum Ask`; P21.5 only inside `enum Companion`. The skeleton creates both enums far apart. |
| `docs/design.md` | The skeleton adds "Ask panel" and "Companion" sections. Each worker edits only its own section. |
| `docs/decisions.md` | D88–D92 are written now. Workers add a decision only for a real deviation, appended at the end, and resolve the append conflict by keeping both. |
| `Info.plist` | P20.2 adds microphone and speech strings; P21.4 adds none, because Screen Recording needs no string. |

A worker that must touch a file outside its list keeps the edit under 20 lines and names it under "Out-of-scope edits" in the PR.

## Orchestration runbook

### Before T+0

1. **Free disk.** On the owner's go-ahead, remove the merged batch worktrees (`git worktree remove` for each `davinci-batch2` to `davinci-batch23` worktree, after confirming each has no uncommitted work) and `.context/batch2`–`batch24` logs. That's about 20 GB.
2. **Cloud Macs.**
   - Create a user, install Xcode Command Line Tools, Zig 0.17.1, `gh` (authenticated as the bot account the owner chooses) and the worker harness with its model key.
   - Clone the repo and run `zig build` and `swift build` once to warm the caches.
   - Log in to a GUI session (needed for the live checks).
3. **Pumps.** One pump per machine, each with its own queue file and `BATCH_MAX` from [Capacity](#capacity). The orchestrator here holds the merged-state view (`gh pr list`) and the watcher.
4. **Briefs.** Each task's brief is its section above plus the standing worker rules. The orchestrator generates them from this page at T−0:10, so the briefs can't drift from the plan.

### During the push

- **Watchers.**
  - One watcher per wave merges a PR when its `check` is green, using `gh pr merge --squash --match-head-commit`.
  - After each merge it comments "main moved, rebase" on the open PRs of that wave.
- **Rescue.**
  - A worker that hits its wall with a green PR gets merged by the watcher.
  - With a red PR, the orchestrator reads the failure and either fixes it in 10 minutes or re-queues the task with "continue from branch".
  - No task gets a third attempt; it drops to its stretch line.
- **Status.** Every 30 minutes, the orchestrator posts a one-line status per task to the tracking issue.

### After the push

- The dev app is rebuilt from main and relaunched for the owner.
- The demo script is run, and the push's speed measurements are copied into [evidence](evidence.md) as preview measurements.

## Cut list

At T+4:00, anything off track drops to these lines:

| Task | Cut to |
|---|---|
| P19.10 extras | dropped |
| P19.8 consent UI | grants enforced, with a plain alert instead of the pane pill |
| P20.2 speech | typed Ask only; the talk key ships next |
| P20.4 providers | OpenAI and local only; Anthropic next |
| P21.3 Drive | Background only; Drive next |
| P21.5 companion marks | the pointer, label and bubble only |
| P21.7 answers and marks | answer cards and the confirmation card only; marks next |
| P20.6 Live mode | dropped from the preview; ships next |
| P20.7 voice engines | Apple only; the server and cloud engines next |
| P21.6 scenarios | five scenarios instead of ten |

Never cut:
- the app endpoint;
- `davinci mcp`;
- agents run agents;
- the skill;
- typed Ask with the ChatGPT plan;
- the confirmation card;
- Background mode with the gate, Esc twice and the companion pointer.

## Risks

| Risk | Signal | Response |
|---|---|---|
| Codex app-server protocol differs from this plan | P20.3's generated schema disagrees | The generated schema wins. The worker adapts the client; the plan's method names are a guide. |
| A cloud Mac isn't ready at T+0 | prep step 2 fails | Run its tasks on this Mac in a second pass (+2 h), or move that whole group to wave 2. |
| CI queue saturates | runs wait > 20 min | Workers batch pushes; the orchestrator cancels superseded runs. |
| A skeleton interface is wrong | two workers report it | The orchestrator fixes the skeleton in a 10-minute PR, and the affected workers rebase. |
| `postToPid` clicks are ignored by some apps | P21.3 fixture passes but real apps don't react | Background falls back to Accessibility press; Drive covers the rest. Recorded per app. |
| On-device speech isn't available for the person's language | P20.2 | Typed Ask; the panel says why. |
| Sign in with ChatGPT terms change | P20.3 | API-key and local routes stay; [D89](decisions.md) records the route used. |
| A worker strays outside its paths | rebase conflicts | The watcher flags it; the orchestrator reverts the stray edit before merge. |

## Demo at hour six

These run live on the dev app:

1. **Claude Code drives daVinci.**
   - Run `davinci setup claude --apply`, then open Claude Code in a pane.
   - Ask: "split right, run the tests there, and make the font bigger". It does it through MCP.
   - Ask: "spawn a Codex agent in a new worktree for branch demo/hello and ask it to add a README line, then show me its diff". It does it, messages it and reads its reply.
2. **Ask daVinci, typed and spoken.**
   - "switch to compact spacing", instantly with no model.
   - "open localhost 3000 next to this".
   - Hold the talk key: "close everything except the server".
3. **Whole Mac.**
   - "open TextEdit and write a haiku about terminals": the companion flies to TextEdit and the text appears while the person's pointer stays still.
   - "in Notes, make a list of today's PRs": steps appear in the panel.
   - Esc twice mid-way stops it.
4. **Safety.** "send this email" asks for a click before sending.

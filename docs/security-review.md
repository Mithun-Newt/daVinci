# Security review

P15.4 reviews the tree against [SECURITY](../SECURITY.md). Its first pass
covered the local app, daemon, protocol, persistence and browser-boundary code
at `21133c5`, when no remote implementation was on `main`. P17.7 now extends
the review to the remote-daemon input surface that has landed: the client
frame, payload, handshake, control, compression, snapshot and live-effect
paths, plus the app-side remote host, loopback, file-drop and profile inputs.
The SFTP download and hostile-server file paths belong to P17.9, which landed
separately with its own checks; this pass does not re-review them.

No high-severity issue was found in the code that ships today. Four lower
findings are recorded below; the two containing `latent` apply to browser code
that is built but not yet reachable from the shipping app.

## Method

1. Read `SECURITY.md`, [architecture](architecture.md), [remote](remote.md),
   [protocol](protocol.md), [testing](testing.md) and the P12/P14/P15/P17 task
   text.
2. Trace every `SECURITY.md` requirement to the code that enforces it and to
   the test that would fail if the enforcement disappeared.
3. Run the local checks in the final section, including the seeded protocol
   and mirror fuzzers.
4. Record what is present, what is latent, and what is not in this tree yet.
   A requirement is not marked verified because a doc says so; the code path
   must exist on `main`, and a later task must name the check it still owes.
5. For P17.7, drive every client decoder and effect with seeded hostile bytes,
   including allocation failures, and map each trust boundary to the test that
   fails when its guard disappears.

Severity means impact if the code path is reachable: **High** loses the
user's data, crosses a trust boundary or grants native capability to a page
or remote peer; **Medium** weakens a boundary but needs another gap to matter;
**Low** is defense in depth or a missing test. `latent` means the code is not
wired into the shipping app yet.

## Trust boundaries

| Input | Trust | Boundary on `main` |
|---|---|---|
| Programs and their output | Untrusted | PTY bytes are parsed by the authoritative terminal; mirrors have no reply sink |
| Web pages | Untrusted | WebKit runs out of process; the P12.3 isolation pieces exist, but the P12.1 page is not wired to the app (SR-1) |
| Remote daemons | Untrusted | Bounded frame/JSON/gzip decoders, snapshot budgets, client-write allowlist and inert mirrors (P17.7; see [remote threat model](#p177-remote-threat-model)) |
| Local socket frames and snapshots | Untrusted until validated | Bounded frame decoder, handshake deadlines, per-peer queues, snapshot validation |
| Same-UID processes | Can act as the user | Accepted by `SECURITY.md`; not a sandbox |
| Agent requests (planned, [agents](agents.md)) | Same-UID; the gate stops model mistakes and injection, not malware | Effect classes, per-session grants and confirmations only a person can give, enforced at the app endpoint and `davinci mcp` |
| Other local users | Must be denied | Runtime path checks and `getpeereid` at accept |

The daemon has no network listener. Every `socket`/`bind`/`listen` call in
`src/daemon/` and `src/cli/` uses `AF_UNIX`; the only bind is the private
runtime socket, and its test helper is in the bridge.

## Requirement review

| Requirement | Enforcement | Evidence | Result |
|---|---|---|---|
| Web pages have no native bridge and cannot control terminals | Empty `WKUserContentController`; no handler names; no user scripts; automatic windows off | `BrowserIsolation.makeConfiguration`, `BrowserNativeMessageBoundary`; hostile-page checks in `BrowserIsolationChecks` | Pass for the isolation configuration; see SR-1 for the unwired page |
| Certificate errors and permissions are never silently accepted | Server-trust challenges use WebKit default handling; media requests start denied and are granted per origin and session; external schemes need a user click | `BrowserPage.didReceive challenge`, `BrowserIsolationUIDelegate`, `BrowserExternalSchemeGate`; `BrowserIsolationChecks` | Pass, with SR-1/SR-4 latent wiring gaps |
| Private browser URLs and data are never persisted | Nonpersistent store for private panes; browser URL capture is opt-in per pane; private URL becomes `null` | `BrowserDataStoreFactory`, `persist/snapshot.zig` `SaveBrowserUrl`, `decode-test` private-URL test | Pass in the persistence path; see SR-1 |
| Runtime and state directories are `0700`, sockets and files `0600` | Runtime, history and log directories are owned and private; lock, socket, state, history, log, status and handoff files are checked or created `0600` | `daemon/socket.zig`, `persist/store.zig`, `persist/history.zig`, `daemon/log.zig`, `daemon/lifecycle.zig`, `daemon/handoff.zig`; mode assertions in their tests | Pass |
| Verify every peer's user ID with `getpeereid` | Accept closes any peer whose effective UID differs | `socket.Listener.accept`; test "listener creates a private runtime, accepts an owned peer and unlinks on close" | Pass |
| Reject symlinked or foreign-owned runtime paths | Home components, product directories, lock, socket and stale-socket replacement are checked for owner, mode, type and link count; `NOFOLLOW` is used throughout | `socket.openHome`, `ensureOwnedDir`, `acquireLock`, `removeStaleSocket`; tests "an unsafe runtime mode is rejected" and "the lock admits one listener and a stale socket is replaced" | Pass |
| No network listener; remote uses the system SSH client only | Daemon and CLI create only `AF_UNIX` sockets; the app launches `/usr/bin/ssh` with an argument vector | Source audit of `socket`, `bind`, `listen`, `NWListener`, `TCP` and `UDP`; `docs/remote.md`; `RemoteChecks` host and forward checks; `tests/many-machines` | Pass |
| Validate every length before allocation; bound nesting, sessions, queues, snapshots and images | Header length is checked before allocation; control JSON has size and depth limits; model, client, snapshot and handoff decoders validate counts and lengths; queues and images are bounded | `protocol/decoder.zig`, `protocol/frame.zig`, `protocol/limits.zig`, `protocol/control-json.zig`, `client/session.zig`, `daemon/handoff.zig`, `terminal/root.zig`; seeded protocol and mirror fuzzers | Pass; corpus published in [tests/fuzz/corpus](../tests/fuzz/corpus/README.md) |
| Clipboard reads are denied by default | The terminal registers no clipboard-read callback, so legacy and Kitty reads are denied | `terminal/effect-callbacks.zig` (`GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ` is null); test "only authority emits callbacks and mirror state agrees at every stream split" | Pass |
| Multiline or control-character paste is confirmed or bracketed | Risk assessment previews raw newlines and controls; bracketed paste leaves interpretation to the program; the daemon owns the final wrapping decision | `Interaction/PasteSafety.swift`, `Interaction/Paste.swift`; paste checks in `InteractionChecks` | Pass |
| Links open only after user action and only for approved schemes | HTTP, HTTPS and mailto are approved; control and bidi characters are rejected; file links open only through the user's link action | `TerminalView/Links.swift` `LinkResolver` and `WorkspaceLinkOpener`; link checks in `InteractionChecks` | Pass |
| Terminal image file, temporary-file and shared-memory loading is disabled | All three Kitty image media are set to null; only bounded direct image data remains | `terminal/root.zig` authority setup; test "direct image storage evicts the older image at the per-screen limit" | Pass |
| Never restore an arbitrary command automatically | Saved panes store kind, title, directory and an optional browser URL only; a new shell is started. The live handoff journal carries descriptors and opaque pane bytes, never a command, and is fully verified before adoption | `persist/snapshot.zig`, `persist/decode.zig`, `daemon/handoff.zig`; `decode-test` round-trip and migration tests, `handoff-test` corruption and flood tests | Pass |
| App updates are user-controlled and signature-verified | The feed is Ed25519-signed before any field is trusted; the artifact must be HTTPS, match its declared size and SHA-256, carry the same bundle identity and team signature, and is replaced atomically with rollback. The updater never calls the daemon or session API | `Updates/UpdateFeed.swift`, `Updates/UpdateArtifact.swift`, `Updates/UpdateInstaller.swift`, `Updates/UpdateController.swift`; `UpdatesChecks` | Pass |
| Logs contain IDs and error codes, never terminal content, input, environment or tokens | The logger exposes only integer and boolean fields and a restricted event-name alphabet; no string-value API exists | `daemon/log.zig`; tests "records are JSON lines with no string values" and "unsafe event and field names are not copied into the line" | Pass |
| Automation access can type as the user and is not a sandbox | Accepted product boundary; no token is treated as isolation | `SECURITY.md` trust model, `docs/remote.md` | Accepted risk |

## Findings

| ID | Severity | Status | Summary |
|---|---|---|---|
| SR-1 | Medium, latent | Open | The P12.1 `WebKitBrowserPage` does not use the P12.3 isolation configuration, delegates or permission store |
| SR-2 | Medium | Partly resolved | P17.7 closes the hostile-daemon input half; P17.9 covers SFTP download and hostile-server file writes in its own task |
| SR-3 | Low | Open | Persistence decode has adversarial tests but no seeded random fuzz target in the published harness set |
| SR-4 | Low, latent | Open | The P12.1 page's server-trust challenge uses default handling and does not consult the loopback trust decision |

### SR-1: browser isolation is not adopted by the browser page

`BrowserIsolation.makeConfiguration` builds the only configuration a pane
should use, and the hostile-page checks load a page through
`BrowserIsolationUIDelegate` and `BrowserIsolationNavigationDelegate`. The
production `WebKitBrowserPage`, however, defaults to a plain
`WKWebViewConfiguration()` and installs its own delegates
(`macos/Sources/BrowserPane/BrowserPage.swift`). That configuration uses
WebKit's default website data store, and its navigation decision only chooses
download versus allow, so `file:`, `javascript:` and `data:` are not rejected
by `BrowserIsolationPolicy`. `BrowserPane` is currently linked only by the
test executable, not by `DaVinciKit` or the app, so no hostile page is
reachable from the shipping shell today. This is why the finding is latent
rather than high.

Before browser panes are wired into the app, the pane must be built from the
isolation configuration and delegates, or those primitives must move into the
`BrowserPane` target so it can use them. The hostile-page check should then
run against the real page, not only against a hand-built `WKWebView`.

### SR-2: remote implementation security is owned by P17.7 and P17.9

`SECURITY.md` treats remote daemons, their snapshots and received file names
as untrusted. `docs/remote.md` states the required outcomes: a remote cannot
open local URLs or files, run local commands, read the clipboard, reach
another machine's daemon, or stop a host key change.

P17.7 closes the daemon-input half. The client accepts only bounded frames and
control JSON, caps compressed and restored snapshots at local limits, treats
live output as mirror bytes with no effect sink, and allows the connection to
write only HELLO, its own pane-attach REQUEST and OUTPUT_ACK. The seeded
harness in `src/client/hostile-test.zig` drives those paths, including
allocation failures, and the app-side hostile values are checked in
`RemoteChecks`. The file half belongs to P17.9, whose own task records the
checks that downloads and names chosen by a hostile server never leave a
partial file under the final name or write outside the chosen folder. Reopen
this review if either task finds a high-severity gap.

### SR-3: no seeded persistence-decode fuzz target

`persist/decode-test.zig` covers malformed envelopes, oversized input, token
counts and allocation failure, but it does not mutate accepted layouts with a
seeded random generator the way the protocol and mirror suites do
(`docs/testing.md` asks for persistence decode fuzzing). The protocol and
mirror corpora are published in `tests/fuzz/corpus/`; persistence has no
equivalent target. This is a test gap, not a known decoder defect.

### SR-4: loopback certificate consent is not on the page path

`BrowserLoadingPolicy` defines `BrowserCertificateTrust` with a
session-only, loopback-only consent decision. The production page's
`didReceive challenge` returns `performDefaultHandling` for every non-HTTP-auth
challenge, so the consent helper is not consulted. Default handling still
fails closed and never silently accepts a bad certificate, but the intended
explicit loopback flow is inert until the page is wired to the app. This
shares SR-1's fix.

## P17.7 remote threat model

A remote daemon is untrusted input. Its only documented local results are a
bounded mirror, a resynchronization request, a normalized exit status and the
events in `connection.Event`: connect, attach, mirror-ready, gap, exit,
disconnect and close. It cannot open a URL or file, run a process, read or
write the clipboard, notify outside the pane's active window, or reach another
machine's daemon.

| Input | Allowed local result | Enforced by |
|---|---|---|
| Frame header: type, length, flags, reserved | One frame no larger than the fixed limit, or a protocol close | `tests/fuzz/protocol.zig` seeded fuzz and `corpus/remote/*.hex`; `connection.consume` closes on any decoder error |
| WELCOME control JSON | A connection event and limits that can only lower local ceilings | `exerciseWelcome`; `Session.applyAdvertisedLimits` |
| Attach RESPONSE JSON | Opaque stream/epoch plus a clamped output window | `exerciseResponse`; `attach.readResponse`; `connection.handleResponse` |
| Gzip snapshot payload | Plain bytes no larger than the declared snapshot ceiling | `a compressed snapshot cannot expand past the bound the client grants`; `exerciseCompression` |
| Snapshot begin/chunk/end | A fresh mirror inside snapshot, working and chunk limits, or a gap and reattach | `hostile snapshots never install a mirror outside the restore bounds`; `a corrupt snapshot releases every allocation on every failure path` |
| Live OUTPUT, RESIZE, RESET, EXIT, RESYNC | Ordered mirror mutation, a gap and reattach, or a normalized exit | `hostile daemon frame streams stay inside the client decoder bounds`; session tests |
| EVENT and INPUT_ACK | Ignored; no client event is synthesized | `a remote EVENT frame cannot trigger a local client event` |
| Terminal effects: bell, title, cwd, clipboard, notification, hyperlink, image | Mirror state only; no reply, effect or clipboard sink exists on a mirror | `the same effect stream is inert when it reaches a remote mirror`; compile-time check that `terminal.Mirror` has no queued-effect API |
| Client-to-daemon writes | Only HELLO, a pane-attach REQUEST and OUTPUT_ACK | `expectOnlyClientControlWrites` on every hostile connection case |
| App remote host | One SSH argument, option-like and control-character names refused | `RemoteChecks` host and forward checks |
| Remote loopback URL | Only HTTP(S) loopback; local scheme, lookalike host and non-loopback host refused | `RemoteChecks` loopback, forward and coordinator checks |
| File-drop directory and name | Absolute directory, no `.`/`..`, control-free one-component name, remote path only | `RemoteChecks` file-drop and upload checks |
| Remote browser profile map | Opaque UUIDs keyed by machine; corrupt, unknown-version and invalid entries ignored | `RemoteChecks` profile checks |
| SSH host key | A changed key stops the connection; the app has no bypass | System `ssh` host checking, recorded in [remote](remote.md); the two-Mac proof is P17.8 |

The hostile loops run 2,048 connection streams, 1,024 snapshot restores (some
under a failing allocator), 4,096 decoder/compression cases and the published
remote corpus. Seeds are fixed constants in the test file, so a failure
reproduces without recording a session.

## Fuzz corpus

[tests/fuzz/corpus](../tests/fuzz/corpus/README.md) publishes ten protocol
frame streams, ten remote-daemon streams and nine synthetic terminal scripts
as hexadecimal text. Every byte is generated from the documented frame layout
or a synthetic escape sequence; no recording, clipboard contents, environment
value or private path is included. Two tests replay the corpus on every
`zig build test`: `published protocol corpus stays within the decoder
invariants` and `published terminal corpus survives a snapshot restore`.

## Verification

Run on the reviewed tree:

| Command | Result |
|---|---|
| `scripts/check` | all six steps passed (format, build, test, forbidden symbols, link check, package tests) |
| `zig build fuzz-protocol -Dfuzz-protocol-seconds=5` | passed, 32,768 iterations in 5 s, seed `0x444156494e434931` |
| `git diff --check` | no whitespace errors |

App checks are not part of `scripts/check`; the Swift test executable was not
run for this documentation-and-corpus change. The PR records the same commands
against the pushed head.

### P17.7 remote pass

Run on the pushed P17.7 head:

| Command | Result |
|---|---|
| `zig build test` | all modules passed; client 67 tests including the hostile loops and the remote corpus |
| `swift run --package-path macos davinci-app-test` | app checks passed; no `FAIL:` line, including the new hostile host, loopback, file-drop and profile cases |
| `scripts/check` | recorded in the P17.7 PR against the pushed head |
| `git diff --check` | no whitespace errors |

## Remote acceptance checklist

P17.7 enforces the daemon-input items. P17.9 covers the SFTP items in its own
task; this pass does not claim them.

- [x] Every client decoder rejects a hostile daemon's malformed frame, length,
  sequence, snapshot and effect without allocating past its bound.
- [x] No remote input can open a local URL or file, run a local process, read
  the clipboard, notify without the pane's active window, or reach another
  machine.
- [ ] SFTP names are sanitized to the chosen folder; interrupted transfers never
  leave a partial file under the final name; nothing opens automatically.
- [x] A changed host key stops the connection with no bypass.

# Local protocol v0

Draft contract. It becomes v1 when two independently tested endpoints implement it. The protocol runs over any reliable byte stream; remote use carries it through SSH. Locally it is one user-only `AF_UNIX` stream at `~/Library/Application Support/daVinci/run/davincid.sock`. Reject a path that does not fit macOS's 104-byte address field.

## Frame

Little-endian, fixed 24-byte header:

| Offset | Type | Field |
|---:|---|---|
| 0 | `u32` | payload length |
| 4 | `u8` | type |
| 5 | `u8` | flags, zero except for `SNAPSHOT_BEGIN` bit 0 (prefix-only) and bit 1 (gzip-compressed chunks) |
| 6 | `u16` | reserved, zero |
| 8 | `u64` | stream ID, zero for control |
| 16 | `u64` | sequence, or zero |

Default maximum payload is 1 MiB. Decode field by field; never cast a packed struct from the wire. Unknown types, unsupported flag bits, nonzero reserved fields and invalid lengths close the connection.

## Types

| ID | Name | Direction | Payload |
|---:|---|---|---|
| 1 | `HELLO` | C→D | JSON: versions, client kind, engine build ID |
| 2 | `WELCOME` | D→C | JSON: selected version, daemon ID, limits, engine build ID |
| 3 | `REQUEST` | C→D | JSON: request ID, method, parameters |
| 4 | `RESPONSE` | D→C | JSON: request ID, result or structured error |
| 5 | `EVENT` | D→C | JSON model event; own sequence |
| 16 | `SNAPSHOT_BEGIN` | D→C | size, snapshot byte length, pane epoch |
| 17 | `SNAPSHOT_CHUNK` | D→C | snapshot bytes |
| 18 | `SNAPSHOT_END` | D→C | empty |
| 19 | `OUTPUT` | D→C | raw bytes |
| 20 | `RESIZE` | D→C | columns, rows, cell pixel width and height |
| 21 | `RESET` | D→C | reset reason |
| 22 | `EXIT` | D→C | normalized exit code or signal |
| 23 | `RESYNC` | D→C | reason; current subscription ends |
| 25 | `INPUT_ACK` | D→C | last accepted input number |
| 32 | `INPUT` | C→D | committed text or raw bytes |
| 33–37 | `KEY`, `MOUSE`, `PASTE`, `FOCUS`, `VIEW_SIZE` | C→D | see P3.2 in [phases](phases.md) |
| 38 | `OUTPUT_ACK` | C→D | exactly 16 bytes: `u64 highest_sequence_applied, u64 total_output_bytes_consumed` |

Integers inside binary payloads follow the same explicit little-endian rules. Payload tables are in P3.2 of [phases](phases.md).

## Attach

```text
C → REQUEST pane.attach(pane_id, view_size)
D → RESPONSE(stream_id, epoch)
D → SNAPSHOT_BEGIN(sequence=N, epoch)
D → SNAPSHOT_CHUNK... → SNAPSHOT_END
D → OUTPUT/RESIZE(sequence=N+1...) 
```

Live events may be interleaved after `SNAPSHOT_BEGIN`, but apply only after the snapshot reaches its renderable point. The client buffers within a limit, checks contiguous sequences and reattaches on overflow or a gap. Epoch changes whenever pane history is reset or sequence continuity is lost.

Control work has priority over snapshot chunks; chunks from panes rotate fairly. `INPUT` has no automatic retry, so reconnecting cannot type a command twice.

### Flow control

A client opts in per attach by sending the optional `subscription` object. Its `initial_window_bytes` is a decimal `u32` in 65,536–4,194,304 inclusive and defaults to 4,194,304. Local attaches use the same option and large default. Invalid option types and out-of-range windows return `invalid_params`. If the daemon cannot grant a valid requested window under its limits, it returns `limit_exceeded`. A successful opt-in echoes the requested or default window as `output_window_bytes`. An older daemon can ignore the new option and omit the echo. An absent echo means legacy attach: no acknowledgments, no window enforcement, and no prefix-only flag. An older client omits `subscription` and selects legacy attach. Engine mismatch still forbids attach.

`screen_only` defaults to false. When true on an accepted opt-in, the daemon sends only the snapshot prefix through READY, sets bit 0 of the `SNAPSHOT_BEGIN` header flags, and declares the prefix byte length in that frame. `SNAPSHOT_END` still terminates the transfer. A client can request a prefix-only snapshot after falling behind. To fetch history on demand, the client requests a fresh attach with `screen_only: false` and rebuilds from that full snapshot's boundary. History is never appended across unrelated snapshot boundaries.

`compression` defaults to false. When true on an accepted opt-in, the daemon may gzip each snapshot transfer independently and set bit 1 of that transfer's `SNAPSHOT_BEGIN`. The declared `length` is always the decompressed snapshot length, not the number of chunk bytes on the wire. A transfer that would not shrink is sent uncompressed with bit 1 clear, so the flag, never the capability, decides whether to decompress. The client bounds compressed chunk bytes by the snapshot ceiling plus a small container allowance, then decompresses into the declared length before restoring; corrupt data or expansion past that bound fails the snapshot. The daemon compresses at most once and never compresses live output. Older daemons ignore the option and send an uncompressed transfer.

Every successful attach consumes a new connection-local stream ID, even if the pane and epoch are unchanged. The daemon assigns opted-in streams consecutive odd IDs starting at 1 and legacy streams consecutive even IDs starting at 2. Advance each class only when publishing a successful attach, without skipping IDs. A daemon can classify an inactive ID using parity and the highest ID assigned in that class, with no retained records for ended streams. Never wrap or reuse an ID. If its class is exhausted, reject the next attach with `limit_exceeded`.

`OUTPUT_ACK` uses the subscription's nonzero stream ID and a zero header sequence. Its first payload field is the highest contiguous pane sequence applied, starting at the snapshot sequence after the renderable prefix is applied. Its second field counts only live `OUTPUT` payload bytes applied through that sequence, starting at zero. Snapshot bytes, frame headers, and other events consume no output credit. An acknowledgment can advance the sequence without advancing the byte count. The daemon keeps unacknowledged output payload bytes within the granted window. Split authoritative output into events of at most 64 KiB before sequencing so every event fits the minimum grant. Queue limits still apply independently. Bound acknowledgment bookkeeping per subscription and connection even when events consume zero output credit. If the bookkeeping cap prevents sending the next event, apply the existing bounded queue and resynchronization rules without delaying PTY draining.

The receiver treats an exact duplicate of the latest acknowledgment as a no-op. While the stream is active, regression, an unsent sequence, or a byte total inconsistent with the sent prefix is a protocol violation and closes the connection. Ignore an acknowledgment for an ended opted-in stream because it may have crossed `RESYNC` in flight. An acknowledgment for a never-assigned or legacy stream is invalid. A new subscription starts with fresh credit and counters. Do not retry acknowledgments across connections. Credit uses checked accounting and ends with resynchronization before a counter can wrap.

## Compatibility

- Control API versions are negotiated.
- Terminal attachment requires equal engine build IDs. Snapshot format is not covered by the engine's ABI promise.
- On mismatch, the CLI may manage sessions and request plain text, but must not decode the snapshot.
- App updates ship a matching daemon. Ask before restarting a daemon with live sessions.
- V1 additions use new types or optional JSON fields. Never change an existing field's meaning.

## Handshake

The first client frame is `HELLO` and the first daemon frame is `WELCOME`.
Both use zero flags, stream ID and sequence and the control JSON rules below.
The bootstrap frame header and these two payload schemas are independent of the
selected control API version.

```text
HELLO   {min_version: u32, max_version: u32, client_kind: ClientKind, engine_build_id: EngineId}
WELCOME {version: u32, daemon_id: id, engine_build_id: EngineId, limits: Limits}
```

- The version interval is inclusive and ordered. The daemon selects the highest
  version in the intersection of the offer and its supported range. The only
  currently implemented control version is 0.
- `ClientKind` is `"app"` or `"cli"`. It describes the client and confers no
  permissions. An SSH bridge carries the original client's bytes.
- `EngineId` is a case-sensitive opaque build identifier of 1–128 decoded
  ASCII bytes from `A–Z a–z 0–9 . _ : + -`. Each endpoint supplies its actual
  engine build identifier from its own build. Compare the full decoded strings
  for equality. `daemon_id` uses the same nonzero 128-bit lowercase hex encoding
  as the control API.
- Every listed field is required. Ignore unknown JSON fields under the shared
  grammar. Close the connection on an invalid handshake, a missing common
  version, an unsupported or unoffered selection, a repeated handshake frame,
  or an expired deadline. These failures send no protocol error frame. A retry
  starts with a fresh connection and does not replay application operations.
- The client sends `HELLO` before waiting for `WELCOME` and waits to receive a
  valid `WELCOME` before sending application frames. The daemon sends the
  complete `WELCOME` before dispatching application frames. Unexpected frames
  observed during either side's handshake close the connection.
- After a successful handshake, a build mismatch allows connection-level
  control, including plain-text `pane.read`. The daemon returns `unsupported`
  for `pane.attach` before changing size or allocating a subscription. A
  mismatched connection carries no terminal stream frames in either direction,
  and the client rejects them before mirror decode. The daemon authenticates
  its local peer independently of the handshake.

### Advertised limits

`Limits` has the following required positive integer fields. Byte counts are
in bytes. The daemon may lower ceilings except the fixed v0 JSON depth. Treat
all advertised values as untrusted and retain independent local resource
ceilings when allocating or restoring data.

| Field | Type | Ceiling or meaning |
|---|---|---|
| `frame_payload_bytes` | `u32` | 1 MiB, applies to both directions after `WELCOME` |
| `clients` | `u32` | 64 concurrent clients |
| `windows` | `u32` | 64 windows |
| `tabs` | `u32` | 512 tabs |
| `panes` | `u32` | 256 panes |
| `control_json_depth` | `u32` | Fixed at 16 objects or arrays, counting the root as one |
| `queued_bytes_per_stream` | `u32` | 4 MiB of live output per subscription |
| `queued_bytes_per_client` | `u32` | 16 MiB of live output per client |
| `input_bytes_per_pane` | `u32` | 16 MiB of pending user input per pane |
| `snapshot_bytes` | `u64` | Daemon's configured ceiling for the complete encoded snapshot |
| `snapshot_chunk_bytes` | `u32` | 64 KiB per snapshot chunk |
| `image_bytes_per_pane` | `u32` | 64 MiB of direct image data per pane |

The stream queue must fit in the client queue. A snapshot chunk must fit in
the frame and snapshot ceilings. Handshake frames always use the bootstrap
frame and JSON limits. After negotiation, application frames use the lower of
the advertised frame ceiling and their type-specific ceiling.

### Receive deadlines

Each endpoint gives the handshake 2 seconds of monotonic elapsed time from
when the transport is ready for protocol bytes, including a silent peer and
any partial writes of the local handshake frame. The daemon begins after
transport peer verification. Progress never extends the handshake deadline.

A separate 10-second receive deadline runs from the first byte of each frame
until the complete frame is available. Neither a partial header nor additional
payload bytes restart it. When both deadlines are active the earlier wins.
At or after expiry, close even when bytes are readable in the same turn.
After negotiation an idle connection between frames has no receive deadline.

EOF is terminal for the connection. Discard any partial frame and uncommitted
negotiation state. Deadlines are local and never appear on the wire.

## Control JSON

The task that produces each `EVENT` defines its payload. The request and response schemas below apply after v0 is negotiated. `REQUEST` and `RESPONSE` frames use zero for the header stream ID and sequence. Their payloads have no separate version field.

```text
REQUEST          {request_id: u64, method: string, params: object}
RESPONSE success {request_id: u64, result: object}
RESPONSE error   {request_id: u64, error: {code: string, message: string, retryable?: bool}}
```

The response echoes the request ID and contains exactly one of `result` and `error`. A client matches it against an outstanding ID on that connection and validates a success result against the corresponding method. Responses may complete out of request order. A request ID is unique among outstanding requests on its connection. Zero is valid. IDs correlate replies and confer no replay or deduplication guarantee across calls or connections. After an ambiguous disconnect, never automatically repeat input, model mutations or shutdown.

Each JSON frame (`HELLO`, `WELCOME`, `REQUEST`, `RESPONSE`, `EVENT`) carries a single UTF-8 JSON object. Reject payload lengths over 256 KiB in the frame header before buffering the payload. Limit JSON nesting to 16 objects or arrays, counting the root as one. Reject malformed Unicode and duplicate decoded member names in every object, including ignored fields. Field names use `snake_case` and are case-sensitive. Decoders ignore unknown fields after validating their JSON. Omit optional fields when absent. Known fields accept only their declared types. Use `{}` when there are no fields to send. Unsigned integers are JSON decimal integer tokens in range for their type, with no sign, fraction, exponent or string conversion.

### Initial methods

In the table, `?` marks an optional field and `[T]` denotes an array of `T`. `id` is a nonzero 128-bit ID encoded as exactly 32 lowercase hex digits. Send full IDs on the wire. The CLI resolves prefixes before sending. Model IDs are scoped to their daemon. `daemon_id` identifies the running instance and equals the daemon ID reported in `WELCOME`. `revision` and `expected_revision` are `u64`.

| Method | `params` | Success `result` |
|---|---|---|
| `server.status` | `{}` | `{daemon_id: id, revision}` |
| `theme.set` | `{foreground: Rgb, background: Rgb, cursor: Rgb, palette: [Rgb; 16..256], scheme: ColorScheme}` | `{}` |
| `window.list` | `{offset?: u32}` | `{revision, windows: [WindowSummary], next_offset?: u32}` |
| `window.create` | `{title?: string, tab_title?: string, pane?: NewPane}` | `{window_id: id, tab_id: id, pane_id: id, revision}` |
| `window.rename` | `{window_id: id, title: string}` | `{revision}` |
| `window.close` | `{window_id: id, expected_revision}` | `{revision}` |
| `tab.create` | `{window_id: id, index?: u32, title?: string, pane?: NewPane}` | `{tab_id: id, pane_id: id, revision}` |
| `tab.close` | `{tab_id: id, expected_revision}` | `{revision}` |
| `tab.move` | `{tab_id: id, window_id: id, index: u32, expected_revision}` | `{revision}` |
| `pane.create` | `{window_id: id, pane?: NewPane}` | `{tab_id: id, pane_id: id, revision}` |
| `pane.split` | `{pane_id: id, direction: Direction, new_pane?: NewPane}` | `{pane_id: id, revision}` |
| `pane.close` | `{pane_id: id, expected_revision}` | `{revision}` |
| `pane.focus` | `{pane_id: id}` | `{revision}` |
| `pane.undo` | `{closed_id?: id}` | `{restored_id: id, kind: CloseKind, revision}` |
| `pane.resize` | `{pane_id: id, view_size: ViewSize}` | `{}` |
| `pane.read` | `{pane_id: id, source: ReadSource, limit_bytes?: u32}` | `{text: string, truncated: bool}` |
| `pane.info` | `{pane_id: id}` | `{name?: string, executable?: string, cwd?: string, title?: string, progress?: {state: string, percent?: integer}, bell_count?: u64, exit?: ExitStatus}` |
| `pane.send` | `{pane_id: id, text?: string, key?: Key}` | `{}` |
| `pane.wait` | `{pane_id: id, kind: WaitKind, text?: string, timeout_ms: u32}` | `{matched: bool, exit?: ExitStatus}` |
| `pane.attach` | `{pane_id: id, view_size: ViewSize, subscription?: SubscriptionOptions}` | `{stream_id: u64, epoch: u32, output_window_bytes?: u32}` |
| `pane.detach` | `{stream_id: u64}` | `{}` |
| `browser.navigate` | `{pane_id: id, url: string}` | `{revision}` |
| `server.stop` | `{daemon_id: id, expected_revision}` | `{}` |

| Type | Shape |
|---|---|
| `Rgb` | `"#rrggbb"`: `#` followed by exactly six hexadecimal digits, case-insensitive |
| `ColorScheme` | `"light"` or `"dark"` |
| `WindowSummary` | `{window_id: id, title: string, tabs: [TabSummary]}` |
| `TabSummary` | `{tab_id: id, panes: [PaneSummary]}` |
| `PaneSummary` | `{pane_id: id, kind: PaneKind}` |
| `PaneKind` | `"terminal"` or `"browser"` |
| `NewPane` | `{kind?: PaneKind, cwd?: string, url?: string}` |
| `Direction` | `"left"`, `"right"`, `"up"` or `"down"` |
| `CloseKind` | `"window"`, `"tab"` or `"pane"` |
| `ViewSize` | `{cols: u16, rows: u16, cell_w: u16, cell_h: u16}` |
| `SubscriptionOptions` | `{initial_window_bytes?: u32, screen_only?: bool}` |
| `ReadSource` | `"screen"` or `"history"` |
| `Key` | `{action: u8, flags: u8, mods: u16, consumed_mods: u16, key: u32, unshifted: u32, text?: string}` |
| `WaitKind` | `"exit"`, `"text"` or `"prompt"` |
| `ExitStatus` | `{kind: "exit" or "signal", code: i32}` |

`ExitStatus.code` is a decimal integer token in the signed 32-bit range, with no fraction or exponent. It carries the normalized code from `EXIT`. All limits on decoded text count UTF-8 bytes. Titles, paths and URLs are bounded by the [fixed limits](phases.md#fixed-limits) (1 KiB, 4 KiB and 8 KiB respectively). Paths and URLs reject embedded NUL. Omitted titles are empty. An omitted `NewPane` or `kind` selects a terminal. Omitted `cwd` leaves directory selection to the daemon. `url` is required for browser panes and forbidden for terminal panes.

- `window.list` lists current windows in model order, tabs in tab order, and panes in first-child-before-second-child split traversal order. This gives ID discovery without encoding the recursive split tree. There are at most 64 windows, 512 tabs and 256 panes per page. Each listed window contains at least one tab, and each listed tab contains at least one pane. The daemon starts at the zero-based `offset` (default 0) and returns as many complete windows as fit in the control payload. At or beyond the end, it returns `windows: []`. It includes `next_offset` only when more windows remain, and its value is `offset` plus the number of windows returned. Each page's revision is the revision read to construct that page. Clients validating a traversal restart at zero if that revision changes between pages.
- `window.create` creates a window with one tab and pane. `tab.create` inserts at `index` (default append). `pane.create` is the append-only `tab.create` shortcut with the default tab title. `tab.move` uses a zero-based index in the destination after removing the tab from its source and closes the source window if its last tab moved away. `pane.split` returns the new pane's ID.
- `pane.focus` selects the pane's tab in its window and focuses the pane. It carries no revision precondition because it is not destructive; a success returns the advanced revision.
- `pane.undo` restores the closing record for `closed_id` or the most recent remaining record when omitted. The ID and `kind` in the result identify the restored window, tab or pane. P4.3 defines retention and restoration, including when an original parent is gone.
- `pane.resize` requests a terminal size subject to the daemon's size policy. `ViewSize` uses 2–2,000 columns and 1–1,000 rows. A zero `cell_w` or `cell_h` means that pixel dimension is unknown.
- `pane.read` returns bounded plain text from the requested source. When `limit_bytes` is present, it caps the decoded text length. Every response must also fit the encoded control payload limit. Clip on UTF-8 character boundaries and set `truncated` if bytes from the selected source were omitted. A client with the pending parameters can check the result against its request limit.
- `pane.info` reports what runs in a terminal pane, for titles. `name` is the foreground process group leader's name, `executable` its absolute executable path and `cwd` its absolute working directory, each read from the OS when the request arrives. `title` is the latest title set with OSC 0 or 2 while the current foreground process group was in the foreground. The daemon records the foreground process group of the PTY when it applies the title; when the foreground group changes and the new group sets no title, `title` is omitted. So a shell's title returns when a program exits, and a program's title never sticks to the prompt after it exits. `progress` is the program's progress report from OSC 9;4. Its `state` is one of `normal`, `error`, `indeterminate` or `paused`; `percent` is 0–100 and is present when the program supplied one. It is reported only while the process group that set it is in the foreground. It is cleared by `OSC 9;4;0`, by a full reset, or when that group leaves the foreground. Every field is optional: a field the daemon cannot read, such as a leader that exited or changed during the lookup, is omitted rather than guessed. Names and titles are bounded like titles, and paths like paths. All fields are untrusted program-controlled data; clients display them as text and never execute or log them. A browser pane returns `unsupported`. An older daemon returns `unsupported` for the method, and a client then falls back to the tab title.
- On daemons that report pane activity, `bell_count` starts at zero and saturates at the unsigned 64-bit limit. It counts BEL effects delivered by the authoritative terminal's bounded effect queue, independent of foreground program ownership and terminal resets. A client can use its first sample as a baseline and coalesce any positive change into one attention notification per poll. `exit` is absent until the pane's direct child is reaped and the daemon has drained its output. The normalized status then stays readable for the lifetime of that pane. A repeated poll does not represent another exit. Missing fields on older peers mean that no corresponding activity is reported. These fields are observations only and must never elicit terminal replies or be logged.
- `pane.send` requires exactly one of `text` (committed literal text) and `key` (a key event). `Key` uses the P3.2 `KEY` event fields, with no padding or explicit text length. Absent key text is empty. Key text is at most 65,535 bytes. The v0 schema checks numeric widths without assigning action values, key codes or flag bits. P5.7 owns semantic validation before encoding against authoritative terminal modes. Success means the input was accepted for queuing, subject to the input budget and ordering rules.
- `pane.wait` requires nonempty `text` for a literal text match and forbids `text` for `exit` and `prompt`. `timeout_ms` bounds an asynchronous wait. Zero checks once. Expiry returns `matched: false` with no `exit`. A matched `exit` wait returns `exit`, and all other waits omit it. The client checks this against its pending wait kind.
- `pane.attach` creates a terminal subscription and uses the ordering in [Attach](#attach). Its `stream_id` is nonzero and scoped to the connection. `pane.detach` ends the subscription named by that connection's `stream_id`. Equal engine build IDs are required for attach. Plain-text read remains available on mismatch.
- `browser.navigate` updates the model's saved URL. It does not load a page in the daemon. `server.stop` targets the daemon identified by `server.status`. Success accepts the clean shutdown described in P5.8.
- `theme.set` declares the viewer's terminal colours to the daemon. It is daemon-wide, not per pane or per connection: the last writer wins. The daemon applies it to every live pane at once and stores it, so every pane created later, including a restored pane, starts with it before its child runs. Colours carry no alpha and use sRGB components. `palette` carries 16–256 entries for palette indices `0..palette.len - 1`; the engine keeps its conventional values for any omitted indices up to 255. Lengths below 16 or above 256, and invalid colours, are rejected with `invalid_params` and nothing is applied. A client that cannot set a theme still gets a working terminal with the engine's defaults; an older daemon accepts only 16 entries and answers `invalid_params` to longer palettes or `unknown_method` when it lacks `theme.set`, which clients tolerate or avoid by staying at 16 entries. The daemon's terminal answers program colour queries (`OSC 4`, `OSC 10`–`12`) from this theme and reports `CSI ? 996 n` from `scheme`; when a program enabled mode 2031 and `scheme` changes, the daemon sends the matching report on the pane's ordered output path.

### Revisions

The required revision precondition applies to `window.close`, `tab.close`, `tab.move`, `pane.close` and `server.stop`. Before applying one of these requests, the daemon compares `expected_revision` to the current model revision and returns `revision_conflict` on mismatch. Check the revision and execute the operation in the same model-owning turn. A stale request has no effect. The daemon also checks that the target exists and that `server.stop` names the daemon receiving it.

Successful model mutations return the revision after the applied action. The model advances once per applied action, even when that action emits no event. Reads return the revision they observed where listed. Terminal input, terminal size and connection subscription operations carry no model revision. On conflict, refresh the model and reconsider the operation before submitting a new request.

### Errors

| Code | Meaning |
|---|---|
| `invalid_request` | The envelope is structurally valid but violates a request rule, for example an empty method string. |
| `unknown_method` | The method name is well-formed but unrecognized. |
| `invalid_params` | The known method's parameters violate its schema or a method constraint. |
| `not_found` | A target or closing record does not exist in the relevant daemon or connection. |
| `revision_conflict` | The expected model revision is stale. |
| `limit_exceeded` | A valid operation would exceed a runtime capacity or resource budget. |
| `unsupported` | The method is recognized but unavailable, for example attach with a mismatched engine. |
| `internal` | The daemon could not complete the operation because of an internal failure. |

Malformed JSON, duplicate keys, exceeded JSON size or depth, and missing or wrongly typed envelope fields fail decoding and never reach method execution. Close the connection on such violations, a duplicate outstanding request ID, an invalid response (including one with both `result` and `error`), or an unmatched response ID. A structurally valid request with an empty method receives `invalid_request`. Match nonempty method names case-sensitively. Unknown methods receive `unknown_method`. A known method with invalid parameters receives `invalid_params` without running the operation.

Error `code` is nonempty. Clients classify unrecognized codes as unknown errors, preserve the code, and treat the operation as failed. `message` is safe display text and clients never parse it for behavior. Sanitize errors before transport and omit raw terminal contents, input, environment values and tokens from diagnostics. `retryable` defaults to `false` when absent. It is a hint, with no replay guarantee. Treat all peer-provided fields as untrusted, including unknown fields and error text.

For example, this `pane.close` request can receive either response below, depending on the current revision and the target's presence. A successful close in this example advances the revision from 7 to 8.

```json
{"request_id":0,"method":"pane.close","params":{"pane_id":"00000000000000000000000000000001","expected_revision":7}}
```

```json
{"request_id":0,"result":{"revision":8}}
```

```json
{"request_id":0,"error":{"code":"revision_conflict","message":"The layout changed."}}
```

## App endpoint

The app serves the calls only it can answer on a second socket, `app.sock`, in the same `run` directory as the daemon socket ([agents](agents.md#the-app-endpoint), [D90](decisions.md)). It exists only while the app runs. It uses this page's frame header and the `HELLO`, `WELCOME`, `REQUEST`, `RESPONSE`, `EVENT` and `RESYNC` frames with the same control JSON rules, limits and error codes. Other frame types close the connection.

- **Peers.** The socket is mode 0600 in a 0700 directory, and every peer must have the app's uid (`getpeereid`).
- **Handshake.** `HELLO {versions: [0], client_kind: "cli" | "mcp" | "brain" | "test", agent_name?: string, pane?: id}` gets `WELCOME {version: 0, app_build: string, limits: {frame_payload_bytes, control_json_depth, queued_events}}`. `agent_name` and `pane` name the calling agent for consent and the activity display.
- **Events.** Subscriptions queue at most `queued_events` (256) events per connection. An overrun sends `RESYNC {reason: "overrun"}` and ends the subscription (rule 4).
- **More error codes:**
  - `app_not_ready`: the app is still launching;
  - `denied`: the consent gate refused, with `reason`, for example `needs_grant` or `needs_person`;
  - `cancelled`: Stop ended the call.

  A client that can't connect reports `app_not_running`.

### App methods

| Method | Params | Result | Effect |
|---|---|---|---|
| `app.ping` | `{}` | `{}` | read |
| `app.state` | `{}` | `{key_window?: id, windows: [AppWindowState], focused_pane?: id, appearance: "light" \| "dark", font_size: number, open_ui?: string}` | read |
| `actions.list` | `{group?: string, query?: string, pane?: id}` | `{actions: [ActionEntry]}` | read |
| `actions.invoke` | `{action: string, pane?: id, params?: object}` | `{ran: bool, focused_pane?: id}` | the action's own effect |
| `config.schema` | `{}` | `{keys: [ConfigKey]}` | read |
| `config.get` | `{keys?: [string]}` | `{values: object}` | read |
| `config.set` | `{key: string, value: JSON}` | `{key, value, previous, applied: bool}` | change |
| `config.undo` | `{}` | `{key, value}` | change |
| `ask.submit` | `{text: string}` | `{session: u64}` | as its steps |
| `ask.stop` | `{}` | `{}` | view |
| `brain.write` | `{line: string}` | `{}` | from a `brain` client only |
| `ui.find` | `{pane: id, query: string}` | `{matches: u32, current?: u32}` | read of content |
| `pane.image` | `{pane: id, max_edge?: u32}` | `{png_base64: string, width: u32, height: u32}` | read of content |
| `events.subscribe` | `{kinds: [string]}` | `{subscription: u64}` | read |

The rows from `ui.find` down are stretch goals (P19.10) and answer `unknown_method` until built.

| Event (`EVENT.kind`) | Data |
|---|---|
| `brain.line` | `{line: string}`, sent to the app by the relay |
| `brain.closed` | `{reason: string}` |
| `focus` | `{pane: id}` |
| `action` | `{action: string, pane?: id, by?: string}` |
| `config` | `{key: string}` |

| Type | Shape |
|---|---|
| `AppWindowState` | `{window_id: id, title: string, tabs: [{tab_id: id, title: string, panes: [AppPaneState]}], zoomed_pane?: id}` |
| `AppPaneState` | `{pane_id: id, kind: PaneKind, title: string, cwd?: string, program?: string, focused: bool}` |
| `ActionEntry` | `{id: string, title: string, group: string, effect: string, params: [{name, type, required}], available: bool, shortcut?: string}` |
| `ConfigKey` | `{key: string, type: "bool" \| "int" \| "double" \| "string" \| "enum", values?: [string], min?: number, max?: number, default: JSON, live: bool, description: string}` |

## Limits

See [advertised limits](#advertised-limits) for the values in `WELCOME`. Check addition and multiplication before allocation.

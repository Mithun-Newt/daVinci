# Testing

## Required layers

| Layer | Must prove |
|---|---|
| Unit | Split tree, IDs, limits, queue accounting, protocol codec, migrations |
| PTY integration | spawn, controlling TTY, resize, signals, partial I/O, descendants, exit/drain |
| Engine differential | snapshot at every boundary class; live tail; ordered resize; history restore; images; modes |
| Protocol | malformed/partial frames, reconnect, gap, slow client, mismatch, golden vectors |
| Failure | kill app/client, disk full, permission failure, daemon termination, stale socket/lock |
| Browser | navigation, permissions, popup/auth/TLS errors, crash, private data, downloads, two windows, restore |
| Remote | delay, loss, bandwidth, disconnect at any byte, host-key change, hostile daemon, version mismatch, guest account, sleep |
| App | keyboard layouts, IME, paste, selection, mouse, VoiceOver, display/scale changes |
| Visual | Unicode width, ligatures, emoji, box drawing, theme, cursor, selection, light/dark |
| Endurance | 24 hours, 100 panes, output flood, repeated attach, sleep/wake |

Fuzz protocol decode, persistence decode and event/snapshot sequences. Use generated terminal data; never commit a real terminal recording containing private data. Expected mirror state is canonicalized by decode and re-encode. The published synthetic corpus is in [tests/fuzz/corpus](../tests/fuzz/corpus/README.md); `zig build test` replays it.

## Pre-release budgets

Targets on an 8 GB M2, release build, 120×40 panes. P0.6 published the harness
and P15.1 turned the recorded results into gates: `scripts/check` runs
[`tests/budgets`](../tests/budgets/README.md) on every change. A target without
a harness yet is listed here and remains a release-checklist measurement.

| Measure | Target |
|---|---:|
| Daemon input queue to PTY, p99 under normal load | < 1 ms |
| PTY output receipt to client queue, p99 | < 5 ms |
| Local attach to first frame, 10 MB history, p95 | < 100 ms |
| Key to mirror update with nine flooding panes, p99 | < 5 ms |
| Cold app launch to first frame, p95 | < 400 ms |
| Visible output at 60 Hz, p99 frame work | < 8 ms |
| Ten idle panes, app + daemon CPU | < 0.5% average of one core |
| Hidden app GPU work | no recurring frames |
| Slow client | memory stays below configured limit; other panes pass budgets |

Also report energy impact, wakeups, physical footprint and process count. Set a footprint budget after a real ten-pane baseline. Do not weaken a target in the same PR that misses it.

The CI profile gives the median frame work a 2× allowance and the p99 a
6× allowance for scheduling spikes on a shared hosted runner; the release
profile uses the target for both. The wider median allowance follows issue
#354: the same commit passed on its pull request and then measured 12.2–13.5 ms
p50 and 40.6–41.6 ms p99 on the hosted runners. The release profile is still
strict. Idle pacing's immediate-present path and the per-run sample counts are
structural and are never scaled. Every pacing case must present at least 500
frames, so the nearest-rank p99 is one of the six or seven worst frames and a
single scheduler stall does not decide the gate. The gate also runs the
harness three times and checks the median of each case's p99, so one loaded
run cannot decide the result either (issue #390). The recorded ten-page
memory budget is 640 MiB; energy, CPU and memory stay release-checklist runs
because CI has no battery and no reproducible ten-pane session. The exact
commands, report formats and baseline-change rules are in
[budgets](../tests/budgets/README.md).

## Protocol model

Generate sequences of output, resize, input, attach, disconnect, slow-read, exit and reset. Check:

- no output or terminal side effect appears twice;
- no client advances across a sequence gap;
- only one terminal answers a query;
- every accepted input byte is written once in order or the operation is reported incomplete;
- bounded queues stay bounded;
- final output precedes exit.

## Visual verification

For a UI change:

1. `scripts/design-lint` passes. `scripts/check` runs it.
2. `davinci-app-test --design` passes. `scripts/check` runs it as
   `design-render`.
3. Launch the dev build and check light and dark, Increase Contrast, Reduce Motion, 1× and 2×, VoiceOver role, label, value and focus order, full screen and split screen.
4. Attach the `scripts/design-shot` PNGs, light and dark at 2×, with
   before/after when chrome changes. They are the evidence a UI PR carries.

### Design render mode

`macos/.build/debug/davinci-app-test --design [--out <dir>]` creates the shared
`NSApplication` and renders the real views offscreen at 2× into sRGB bitmaps,
in dark and light. Each view is hosted in a borderless window that is never
ordered on screen, so no Screen Recording permission is needed. PNGs go to
`--out`, default `.context/design-shots/current/`:

| File | View |
|---|---|
| `tabstrip-900-*.png`, `tabstrip-1470-*.png` | `TabStripView`, 900×52 and 1470×52, two tabs on the `frame` band |
| `pane-focused-*.png`, `pane-unfocused-*.png` | `WorkspacePaneCardView`, 600×400 |
| `palette-*.png` | the command palette's content view, taken from a panel that is never shown |

It asserts, printing `ok:` or `FAIL:` and exiting 1 on any failure:

- the title-bar band has at least 400 pixels that are not `frame` (tabs drew);
- the selected tab fill is 28 ± 1 pt tall;
- the pane's outer edge pixel is darker than the pane fill, and in dark no
  edge pixel is brighter than `#3A3A3A`;
- the unfocused pane body is `paneDimmed` ± 2 per channel;
- no chrome pixel is a saturated colour, except the selected program mark;
- a 0 pt tab strip fails the first two checks, naming a pixel and coordinate.

`--broken-strip` runs the strip assertions against a 0 pt strip to show a
failure. A failure names the device pixel as `px (x, y)` from the top left of
the PNG and its colour, so open the PNG to see it. The pane card is internal
to `Workspace`, so the test uses `@testable import`; that works in the debug
build `swift build` makes, which is what `scripts/check` runs.

### Design shots

`scripts/design-shot` builds the test binary, runs the design mode and sorts
the PNGs into `.context/design-shots/<branch>/light`, `/dark` and
`/fullscreen` (the 1470 pt strips), then prints their paths. It exits 1 if a
render check failed, after copying the PNGs. `--capture` also runs
`screencapture`, but only when Screen Recording is granted; it is never
required.

### Live window checks

`scripts/design-ax [--appearance dark|light] [--click] [--only a,b,c]
[--keep-open] [--allow-dev-profile]` launches the dev bundle the current
worktree built with `isolated scripts/dev --no-launch` and checks the live
window through the Accessibility tree. Offscreen renders cannot see the title
bar, the window buttons or glass because WindowServer composites them, so this
is the only check for those surfaces.

It writes the appearance into `$DAVINCI_STATE_DIR/config.toml`, launches only
the bundle at `zig-out/dev/$DAVINCI_DEV_APP_NAME.app`, and on exit terminates
that app and daemons started from the same bundle. It never quits, signals or
types into another process. A cold profile opens with one pane, so the header
checks always have a pane to measure. Real
mouse events are posted only with `--click`, only after the element at the
point is verified to belong to the app, and the pointer is put back
afterwards.

It refuses with exit 4 when `DAVINCI_DEV_BUNDLE_ID` is unset or names the
default or release bundle (unless `--allow-dev-profile` is given), when
`DAVINCI_STATE_DIR` is unset or is the default dev state directory, or when an
app with that bundle identifier is already running. Use `isolated` so the
bundle and state are unique to the worker.

Accessibility permission (System Settings › Privacy & Security ›
Accessibility) is required. Without it the tool prints
`SKIP ax.trusted: accessibility permission not granted to this process` and
exits 3. It exits 0 when no check fails and 1 when one does, printing one
`PASS`, `FAIL` or `SKIP` line per check. It is not part of `scripts/check`
because CI has no Accessibility permission.

### SDK gate

`scripts/sdk-check` prints the SDK from `vtool -show-build` of
`zig-out/dev/daVinci Dev.app`, or of `davinci-app-test` when no dev app has
been built. Below SDK 26 (decision D34) it prints a `warning:` and exits 0;
with `DAVINCI_REQUIRE_SDK26=1` it exits 1. `scripts/check` runs it last.

## Handoff

Report toolchain, commands, pass/fail, unrun checks and platform. A build alone is not app verification; launch and exercise it.

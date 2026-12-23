# macOS app

The Swift app shell, built with SwiftPM in Swift 6 mode. It links the Zig
client library through the `CDavinci` C target.

## Build and test

Run the Zig build first; it installs `zig-out/lib/libdavinci_client.a`, which
the Swift package links.

```sh
zig build
swift build --package-path macos
swift run --package-path macos davinci-app-test
```

`davinci-app-test` is the XCTest replacement for now: it checks the C link, the
menu bar structure and the shell window.

## Configuration

`Sources/DaVinciKit/Config` reads one commented text file from
`~/Library/Application Support/daVinci/config.toml` (or
`$DAVINCI_STATE_DIR/config.toml` for a development state directory). The app
creates it on first launch; every setting is optional, so deleting the file
restores the defaults. Edits reload without a relaunch, including an atomic
replace or a delete. A line that cannot be used is reported with its line
number and the last good values stay in effect.

## Themes

`TerminalTheme` in `Sources/TerminalView` ships two original palettes,
**Daylight** and **Midnight**. The app follows the system's effective
appearance; a pinned `appearance` in `config.toml` is followed too, because the
theme controller observes the application rather than the raw system setting.
Both palettes meet a WCAG 2.1 contrast ratio of at least 4.5:1 for every ANSI
colour against its background and at least 7:1 for body text. The terminal
authority sets the same values as its engine defaults, answers `OSC 10/11/12`
and `CSI ? 996 n` from them, and sends exactly one `CSI ? 997 ; n n` report
when the scheme changes and the program selected mode 2031. A repeated
appearance notification is ignored, so a switch is one palette change and one
repaint.

## Settings window

`Sources/DaVinciKit/Settings` is the **Settings…** window (Command-comma). It
edits the same `config.toml` as a text editor, with sections for appearance,
the terminal font, history privacy and shortcut bindings.

`ConfigWriter` does not rewrite the whole file from the parsed values. It
re-reads the current file, replaces only the `key = value` lines the user
changed and copies every other line, comment and ordering choice unchanged.
The merged text must parse before it is written, so a broken hand edit is
reported instead of being repaired over. The write is a same-directory
temporary file, `fsync`, rename and directory `fsync` with mode `0600`. The
window also follows the file watcher: a hand edit updates the fields the user
has not changed, and a later UI save keeps the rest of that hand edit.

The controls are deliberately thin. Shortcut text accepts `cmd+shift+d` or
`none`; a malformed chord or a conflict names the action and leaves the old
binding in place. The history switch is `history.save`, and a private window
never writes history regardless of it.

## App chrome

`Sources/DaVinciKit/Chrome` holds the menus, first run, About panel, app icon
fallback and window restoration.

- `MainMenuBuilder` builds App, File, Edit, View, Window and Help. Custom items
  carry a `MenuCommand` in `representedObject`, so `MenuValidation` is the one
  place that decides enabled and checked states. Workspace commands leave as
  `davinci.shortcut.action` or `davinci.menu.command` notifications; the chrome
  never reaches into a pane. Edit keeps the responder-chain actions, so Copy and
  Paste are enabled only when the focused view offers them.
- Every launch, first or not, attaches directly: a cold profile opens with one
  shell pane, never a welcome screen.
- `TerminalFailure` names daemon-down, version-mismatch and remote-unreachable
  states. `TerminalWindowSession` shows the same overlay for each and binds its
  Retry/Reconnect button to a fresh connection attempt.
- `AboutPanel` reads `CFBundleShortVersionString` and `CFBundleVersion` from the
  bundle and falls back to the client version outside a bundle. The app sets no
  icon, so the Dock and About panel show AppKit's default application icon.
- `WindowRestorationController` merges one window's frame into
  `window-frames.json` beside the other app state, honors
  `window.restoreFrames`, and restores the display, frame and full-screen state
  through `WindowFrameRestorer`. The daemon still owns the layout; this file is
  app view state only.
- Settings adds a live theme preview from the shipping palettes and a
  `window.restoreFrames` switch. A saved font, size or appearance reaches the
  open terminal without a relaunch.

## Shortcuts

`Sources/DaVinciKit/Shortcuts` names every rebindable workspace action. The
name (`shortcut.new-tab`, `shortcut.split-right`, ...) is the stable identity;
the menu title and the Finder row can change without breaking a user's file.

- Defaults bind hardware keys, not layout characters. `cmd+t` means the key a
  US keyboard prints `T`, so the same physical chord works on Dvorak, AZERTY
  and every other layout. The event carries the key code; matching never asks
  what character the layout produced.
- Any action can be rebound or freed with `"none"`. A chord must include
  Command, Control or Option, so a rebind cannot take ordinary typing away
  from the program.
- A chord that another action already owns is rejected with the same line
  number and both action names, and the earlier binding stays in effect.
  Unbind the old action first to move a chord.
- Only a bound chord is consumed. Every other key event continues to the
  terminal, including plain text, Control combinations and unbound Command
  combinations.

The menu bar owns each chord. A command item shows the live binding from the
registry, and selecting it posts `.davinciShortcutAction`; the workspace owner
performs the action, so this module never reaches into a pane or tab.
`ShortcutDispatcher` keeps a local monitor only for Control-Tab, because
`NSWindow` moves the key view loop before the menu bar sees that event. Every
other chord reaches its menu item through AppKit's normal key-equivalent path.

## Run

```sh
swift run --package-path macos daVinci
```

The app opens an empty native window and the standard AppKit menu bar. Quit
with Command-Q.

`--smoke-test` opens the window, prints the client version it read from Zig,
then quits, so a script can verify the launch path:

```sh
swift run --package-path macos daVinci --smoke-test
```

The bundle, signing and live-reload loop are in `scripts/dev`.
`davinci_client.h` includes the repository ABI contract in `include/`, and
terminal rendering is P7.

## Interaction

`Sources/DaVinciKit/Interaction` holds the view-independent copy, paste and
scroll state for P7.3:

- `TerminalLine` and `LineID` model retained content. A line's ID is stable, so
  `SelectionModel` keeps a drag selection on its text while output arrives.
- `SelectionModel` takes pointer gestures (P9.1): the engine's cell, word and
  line click table, word and logical-line drag snapping, rectangular block
  selections, shift extend, edge autoscroll directions and semantic
  command-output selection. Word boundaries, soft wraps, wide cells and
  hard breaks follow the engine's rules, and line semantics bound output.
- `ScrollModel` measures distance from the live bottom, eases toward a target,
  stays pinned at the bottom on output, and jumps there on typing.
- `PasteChunker` splits clipboard text on grapheme boundaries and hands raw
  chunks to a `PasteSink`. The daemon decides bracketed paste and owns the
  escape sequences.
- `PasteSafety` assesses a payload before anything is sent (P9.6). Bracketed
  paste needs no preview; raw multiline or control text gets a compact preview
  with no escape bytes and waits for confirmation.
- `PasteSession` sends a safe or confirmed paste one chunk per UI turn, exposes
  monotonic progress, and treats Escape as cancelling only chunks not yet sent.
  Once a session finishes or is cancelled, Escape belongs to the program again.
- `Clipboard` is the AppKit glue for Command-C and Command-V.
- `CommandBlocks` groups the prompt, input and output lines that shell
  integration marks into command blocks (P11.4). Prompt navigation returns a
  block and its prompt `SelectionPoint`, output selection reuses the P9.1
  output rules, and `outputText(for:in:)` returns one command's output without
  touching the pasteboard when there is none. Multi-line prompts stay in one
  block, and a clear or scrollback eviction drops stale blocks and metadata.
- A command block keeps a stable `CommandID`. The view captures
  `activeCommandID` when output starts, measures the duration between the
  output-start and command-end marks, and calls `finish` with the exit status.
  `summary` gives the quiet `1.2s` / `340ms · exit 1` suffix and its VoiceOver
  text; running, missing and invalid durations produce no misleading suffix.

The terminal view supplies lines each frame and forwards mouse drags as
`SelectionPoint` values; the client adapter implements `PasteSink`.

`TerminalPaneView` now wires those models to the live pane. It folds each
frame into a bounded `TerminalRetainedContent` cache keyed by the engine's row
identities, so a selection keeps its text after output pushes it off screen.
Click, double-click and triple-click map a viewport cell to a stable point;
Shift extends and Option starts a block. Command-C copies the exact selection,
Command-V chunks through `Paste`, Command-F toggles the find bar over the
retained rows, and typing jumps the mirror's viewport back to live output. The
pane implements `NSMenuItemValidation`, so Cut is absent while Copy, Paste,
Select All and Find enable only when they can act. Scrolling sends the
mirror's own up/down/bottom operations and paints a slim indicator while the
view is away from the bottom.

### Keyboard selection

`KeyboardSelection` is the mouse selection model driven from the keyboard. It
enters with one chord, Control-Shift-Space, and leaves with Escape; leaving
keeps the range available to copy. While active it consumes keys so they never
reach the program.

| Key | Motion |
|---|---|
| Arrows | one cell, or one visual row for up/down |
| Option-Left/Right | previous/next word end |
| Option-Up/Down | previous/next logical line start |
| Command-Left/Right | logical line start/end |
| Command-Up/Down | start/end of retained content |
| Home/End | visual line start/end |
| Page Up/Down | one viewport, for selecting across scrollback |
| W | select the word under the focus, then move by words |
| L | select the logical line under the focus |
| O | select the command output under the focus |
| B | toggle a rectangular block selection |
| Command-A, Command-C | select all, copy |

All motions extend the anchor. Word, line, block and output actions reuse the
same `SelectionModel` gesture rules as the mouse, so both produce identical
ranges, including soft wraps, wide cells and live text.
## Find

`Sources/DaVinciKit/Find` holds the P9.3 find bar and its search model:

- `FindSession` searches retained rows in time slices. `update(query:)` only
  resets the scan cursor, so typing never walks history; `searchStep` scans
  rows until its budget runs out. It keeps an exact match count, stores a
  bounded list of positions for next/previous and highlights, and resumes from
  the scanned prefix when output appends rows.
- `FindBarController` owns the ⌘F overlay, count label and next/previous
  buttons, and drives `FindSession` from the main run loop a few milliseconds
  at a time. Escape closes it; Return and Shift-Return move between matches.
- `FindLine` carries a stable `LineID` and optional wide-cell columns, so a
  match keeps its text and highlight geometry while history fills in.
- The P7.1 view draws `TerminalFindHighlight` rectangles above the text. Rows
  are frame source rows, so scrollback and live output resolve the same way as
  the renderer.

The Edit menu binds ⌘F to `showFind:`; a pane puts its find controller in the
responder chain and maps `FindSession.matches` into view highlights.

## Directory

`Sources/DaVinciKit/Directory` chooses where a new tab or split starts (P11.3):

- `DirectoryReport` parses an OSC 7 payload (`file://host/path`) and
  percent-decodes the path. `HostIdentity` decides whether the reported host
  names this machine; a report from anywhere else is ignored.
- `PaneDirectory` prefers the shell report, falls back to the on-demand
  process cwd from P1.6, and exposes the result for a new tab or split.
- `DirectoryFallback` walks from the selected path to the nearest surviving
  directory, so a directory deleted since the last prompt still opens a pane
  next to where the user was working.

The P10 workspace passes the active pane's directory when it creates a tab or
split. Selection only reads the file system; it never creates directories.

## Finder

`Sources/DaVinciKit/Finder` holds the ⌘K picker for P10.5:

- `FinderIndex` searches an immutable snapshot of panes, tabs, hidden windows,
  recent directories and commands. `FuzzyMatcher` folds case, diacritics and
  width, prefers prefixes and consecutive runs, and returns match ranges.
- `FinderModel` holds the query, ranked rows and selection; `RecentDirectories`
  keeps a bounded newest-first directory list; `FinderCommand` is the command
  catalog with menu-style shortcuts.
- `FinderPanelController` is the panel: one field, arrow keys, Return to
  activate, Escape to dismiss, and each row shows its shortcut. It asks a
  `FinderSource` for the snapshot and calls back once when a row is chosen.

The edit menu's **Finder…** item opens it with ⌘K.

## Failure states

`Sources/DaVinciKit/Failure` reports a pane that is not simply running (P7.5):

- `PaneFailureState` says whether the program exited, the daemon was lost or
  the pane is live. An exited program keeps its final output under a bottom
  banner with the exit status and a **Return to restart** button. A lost
  daemon fills the pane with **Sessions ended** and **Restore Layout**, because
  there is no live screen left to keep. Every failure has visible text, so a
  pane is never blank.
- `PaneFailureOverlay` applies the state to an AppKit view and mirrors it into
  accessibility label, value and help text. The restart button binds Return.
- `PaneFailureController` installs the overlay above the existing terminal
  view, so final output is not replaced, and calls `onRestart` or
  `onRestoreLayout` for the offered action. The restore callback is the seam
  for P7.4's launch path.
- `PaneFailureTestHook` reaches every state from the app test runner without
  killing a child or a daemon.

## Restore

`Sources/DaVinciKit/Restore` holds the launch-restore model for P7.4:

- `WindowFrameStore` persists each daemon window's frame in a private,
  versioned file. `WindowFrameRestorer` keeps an exact frame when its display
  is still present, fits a frame onto a fallback display when it is gone, and
  cascades only frames that would land on top of each other.
- `RestoreCoordinator` runs the launch order: show the saved window frame,
  attach with that view's size, draw the snapshot at READY, then fill history
  behind the live screen. A resize before history finishes requests a fresh
  snapshot.
- A down daemon is started once. An engine mismatch pauses the launch and
  exposes `VersionMismatch` plus three explicit choices; nothing attaches
  until one is chosen.

The P7.1 view draws from `onPaneReady`, `onPaneHistory` and `onPaneLive`, and
the P6.2 client adapter calls back with those events and supplies the daemon
operations.

## First run

`Sources/DaVinciKit/FirstRun` makes a cold launch reach a shell with no wizard
or decision (P13.5):

- `FirstRunCoordinator` asks the daemon for its windows. If none exist, it
  starts a down daemon once, creates one default window with a terminal pane,
  and hands it to the P7.4 restore path. Existing windows are left to the
  workspace so first run never duplicates them.
- The default window is centered on the main display, shrinks to fit a smaller
  one, and uses an ordinary 80×24 shell view before the real view measures
  itself.
- An engine mismatch is not a first run. It defers to P7.4's update choice and
  creates nothing before the user decides.
- A daemon that cannot start, a failed window list or create, a window without
  a terminal pane, and invalid IDs are reported instead of showing an empty
  window.

`FirstRunDaemon` is the seam the app's client adapter implements over the P6.2
client with `window.list` and `window.create` (empty parameters select the
daemon's default shell). Tests use a scripted daemon, so no socket or child
process is needed.

## Windows

`Sources/DaVinciKit/Windows` holds the P10.3 window model:

- `WindowScene` keeps windows, tabs and panes in separate registries, so a tab
  can be shown by two windows and a pane can move without restarting its
  program. Hiding, moving, full screen and Stage Manager changes never release
  a program; only an explicit window close hands panes to the daemon's undo
  list. `detachTab` refuses to leave a live tab with no window.
- `WindowHideDelegate` turns the red button into `orderOut`, and the app no
  longer terminates when the last window is hidden.
- `WindowMenuController` keeps a **Hidden Windows** submenu current and brings
  a window back. The Window menu also offers Enter Full Screen.

## Notifications

`Sources/DaVinciKit/Notifications` decides when a finished command earns a
system notice (P11.5):

- `FinishedNoticePolicy` notifies only for a command that ran longer than ten
  seconds while its pane was not visible. `PaneVisibility` requires the window
  to be on the active stage, its tab to be selected and the split not to be
  zoomed away, so a background tab or hidden window is the usual trigger.
- A `ProgramNotificationRequest`, such as an explicit terminal notification,
  bypasses the duration and visibility conditions because the program asked.
  Titles and bodies are untrusted: control bytes are dropped, whitespace is
  collapsed and both fields are bounded.
- `FinishedNoticeCenter` asks the system for permission only when a notice is
  ready. A denied user is never prompted again; an undecided user is asked at
  the first useful notice. `SystemNotificationDecision` maps the system's
  authorization and presentation settings, and an allowed user who turned
  every surface off stays silent.
- `SystemFinishedNoticePresenter` posts through the system notification center
  and routes a click back to the exact pane. The identifier is pane-specific,
  so a newer notice replaces the older one instead of building an inbox.
- `FinishedNotice.paneID(from:)` reads both the user info and the identifier,
  so activation still focuses the right pane when a system strips either.

## Updates

`Sources/DaVinciKit/Updates` checks a signed feed only when the user picks
**Check for Updates…**, verifies an Ed25519 signature over the feed payload,
checks the artifact's size and SHA-256, validates the extracted bundle's
identity and code signature, and atomically replaces only the app bundle. It
has no daemon or session interface, so a build in a running pane is untouched.
Packaging supplies `DVUpdateFeedURL` and `DVUpdatePublicKey`; a development
build without them leaves the command disabled. See
[app updates](../docs/updates.md).

## Remote browser and files

`Sources/DaVinciKit/Remote` is the app-side P17.5 module:

- `RemoteLoopback` maps a remote loopback URL to the address SSH should use
  and builds the local `127.0.0.1` URL without dropping its path.
- `RemotePortForwarder` runs one `ssh -L` process per pane and remote origin,
  prefers the server's own port, allocates a free high port on conflict and
  stops a pane's forwards when the pane closes. A refused pane stops the
  forward it reserved.
- `RemoteBrowserCoordinator` adds pane reuse and the `RemoteBrowserHost` seam
  P17.3 implements. `RemoteBrowserProfileStore` gives each machine a stable
  `WKWebsiteDataStore` identifier in `remote-browser.json`.
- `RemoteFileDropPlanner`, `RemoteFileUpload` and `RemoteFileUploadSession`
  turn a drop into an explicit `scp` proposal, run it one file at a time and
  paste only the remote paths after every file succeeds.
- `RemoteFilePath`, `RemoteFolderListingParser` and `RemoteFolderLister` keep
  received names to one safe component and provide the simple remote folder
  list the picker uses. `RemoteFolderWalker` flattens a download tree without
  following symlinks and with bounded entries and depth.
- `RemoteUploadPlanner` and `RemoteDownloadPlanner` build file and folder
  transfers with explicit overwrite decisions. `RemoteFileTransferSession`
  runs them over the system SFTP with progress and cancel, using a staging
  name so an interrupted transfer never leaves a partial file under its final
  name.

The app test runner covers these through fake ports, hosts and processes, so
its checks need no SSH server, network or WebView. See
[remote machines](../docs/remote.md).

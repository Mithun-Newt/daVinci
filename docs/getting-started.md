# Getting started

This page takes you from a clean checkout to a running shell and a scriptable
session. daVinci is pre-release: the daemon, client library and CLI work today;
the app window and the rest of the interface are still being built. See
[phases](phases.md) for what is done.

## Requirements

- macOS 14 or later. The daemon cross-builds for Intel with
  `zig build -Dtarget=x86_64-macos`.
- Zig 0.17.1, the exact version in [.zig-version](../.zig-version).
- Apple Command Line Tools (`xcode-select --install`). Full Xcode is optional.
- Network access on the first build, when Zig fetches the pinned
  libghostty-vt engine.

## Build

From the repository root:

```sh
zig build
swift build --package-path macos
```

`zig build` writes `davincid`, `davinci` and `libdavinci_client.a` to
`zig-out/`. The Swift package links that archive, so build Zig first.

Run every check CI runs:

```sh
scripts/check
```

## Install a packaged build

No release is published yet. When one is, install it with Homebrew:

```sh
brew install --cask davinci
davinci status
brew uninstall --cask --zap davinci
```

`--zap` removes the app and all release state. A plain uninstall keeps
`~/Library/Application Support/daVinci/`.

Build the same universal bundle locally without an Apple identity:

```sh
scripts/package --version 0.1.0 --build 1 --unsigned
```

That writes `zig-out/release/daVinci.app`, a zip, a disk image, checksums and
the generated cask. Because the local build is unsigned, Gatekeeper will not
approve it as a downloaded app; launch the app from the build directory or use
`scripts/dev` while developing. A manual install can be removed completely
with `scripts/uninstall`. Signing, notarization and the clean-Mac release check
are described in [release packaging](release.md).

## First run: the app

```sh
scripts/dev
```

`scripts/dev` builds both languages, assembles and ad hoc signs
`zig-out/dev/daVinci Dev.app`, launches it, and rebuilds on save. It sets
`DAVINCI_PROFILE=dev` and uses a `daVinci Dev` bundle name. Add `--no-launch`
to build and bundle only, or `--once` to launch without watching for changes.

You can also run the app directly:

```sh
swift run --package-path macos daVinci
```

The app opens straight into a shell pane. Tabs, splits, browser panes, find and
Settings work from the menus and their shortcuts. Quitting with Command-Q leaves
your programs running; reopening shows them again.

`swift run --package-path macos daVinci --smoke-test` opens the window, proves
the Zig client call, and quits, so a script can check the launch path.

## First session: the CLI

The CLI controls the same sessions as the app. It starts the daemon
automatically when something needs it. The examples below assume `zig-out/bin` is on `PATH`; use
the full path otherwise.

```sh
davinci new
```

That prints one line with three IDs, for example:

```text
window 1a2b3c4d5e6f... tab ... pane ...
```

List what exists, then attach to the pane:

```sh
davinci ls
davinci attach <pane>
```

Detach with **Control-\** followed by **d**. The program keeps running. Reattach
whenever you like, from any terminal; `davinci ls` shows it.

> The CLI looks for `davincid` next to itself. If you move `davinci` away from
> the daemon, set `DAVINCI_DAEMON` to the daemon path or put `davincid` on
> `PATH`.

### Script a session

```sh
pane=$(davinci new --cwd ~/src/api | awk '{print $6}')
davinci send "$pane" $'make test\n'
davinci wait "$pane" --prompt --timeout 600000
davinci read "$pane" --history --limit 8192
```

`send` types into the program that is already running; it does not start a
command by itself. `wait` blocks until a condition is met, so scripts do not
poll. Add `--json` for machine-readable output.

Useful commands:

| Command | Does |
|---|---|
| `davinci new` | Create a window, tab and terminal pane |
| `davinci ls` | List windows, tabs and panes |
| `davinci attach <pane>` | Draw a pane's live screen in this terminal |
| `davinci split <pane> [dir]` | Split a pane |
| `davinci close <id>` | Close a pane, tab or window (undoable) |
| `davinci undo` | Restore the most recent close |
| `davinci send <pane> <text>` | Send literal text or a key |
| `davinci read <pane>` | Print screen or scrollback text |
| `davinci wait <pane>` | Wait for exit, text or a prompt |
| `davinci status` / `stop` | Inspect or end the daemon |

Full options, JSON fields and exit codes are in the [CLI reference](cli.md).

## What the app will do

The project model is windows holding tabs holding panes; a pane is a terminal
or a browser. These conventions are the contract the UI is being built to
(P10, P13):

| Action | Result |
|---|---|
| Launch | A ready shell, or exactly the windows you left |
| ⌘T / ⌘D / ⇧⌘D | New tab / split right / split down, in the current directory |
| ⌘W | Close the pane instantly; ⌘Z within 30 s restores it, still running |
| Red button | Hide the window; its programs keep running |
| ⌘Q | Quit the app; programs keep running |
| Stop Everything | The only command that ends all sessions |
| ⌘K | Find any pane, tab or command by typing |

## Where your work lives

The daemon owns every session. Closing a window or quitting the app detaches;
it does not stop programs. Only `davinci stop` or **Stop Everything** ends them.
A daemon crash ends its programs; the next start restores the layout with new
shells.

State lives in `~/Library/Application Support/daVinci/`. The dev loop uses a
separate state directory and config, but the daemon still uses the standard
socket until profile support lands; see
[troubleshooting](troubleshooting.md#daemon-and-connection). See also
[saved layout](persistence.md) and [privacy](privacy.md).

## Configuration

The app creates `~/Library/Application Support/daVinci/config.toml` on first
launch (or `$DAVINCI_STATE_DIR/config.toml` in a dev state directory). Every
setting is optional and commented, so deleting the file restores all defaults.
It currently covers app appearance and window frame restore; the terminal font
settings are read and arrive with the terminal view (P7–P13). Edits reload
without a relaunch. A line that cannot be used is reported with its line number
and the last good values stay in effect. See
[macOS](../macos/README.md#configuration).

## When something goes wrong

Read [troubleshooting](troubleshooting.md). It covers the toolchain, daemon
startup, session IDs, timeouts and where logs are.

## Next

| Read | For |
|---|---|
| [CLI reference](cli.md) | Every command, option, JSON field and exit code |
| [Troubleshooting](troubleshooting.md) | Build, daemon and session problems |
| [Privacy](privacy.md) | What is stored, what leaves the Mac and what we collect |
| [Product](product.md) | Scope and the experience we are building |
| [Architecture](architecture.md) | How the daemon, client and app fit together |

# Privacy

daVinci is local software. It has no account, no sign-in, no analytics and no
telemetry, and it does not upload crash reports or usage data. Nothing in this
page is a promise about a future hosted service; there is none.

This statement describes the product's privacy contract. daVinci is currently
pre-release, so a few controls named here arrive with the settings work in
P13 and remote machines in P17. Where that matters, the text says so.

## What stays on your Mac

The daemon keeps its state under `~/Library/Application Support/daVinci/`. The
directory is private to your account.

| Data | Where | Notes |
|---|---|---|
| Saved layout: windows, tabs, panes, titles, directories and browser URLs | `state.json` | Mode `0600`. Written atomically. A corrupt file is moved aside, not silently replaced. |
| Saved terminal text | `history/` | Mode `0700`, one `0600` file per terminal pane, when history saving is enabled. Styled text without terminal modes. |
| Daemon log | `run/davincid.log` | Mode `0600`, rotated and bounded, containing levels, event names, IDs and numeric or boolean fields. |
| Status and crash marker | `run/davincid.status.json` | Enough to tell a clean stop from a crash at the next start. |
| Local control socket and lock | `run/davincid.sock`, `run/davincid.lock` | A Unix socket reachable only by your account. |
| Browser data | WebKit's website data store | Normal panes use a dedicated daVinci data store; private panes use a nonpersistent store (P12). |

The daemon opens **no network listener**. It does not accept connections from
the network, and the local socket rejects peers owned by another user.

## What can leave your Mac

daVinci itself sends nothing. Four paths can carry data off the machine, and all
are things you start:

- **Web pages.** When a browser pane is in the window (P12), WebKit makes the
  same requests to a site that any browser would. That traffic goes to the site
  you chose, with the cookies and storage of that pane's profile. Page content
  is not sent to daVinci or to the project.
- **Remote machines.** Remote support (P17) carries the daVinci protocol through
  your own `/usr/bin/ssh` connection to a host you name. There is no relay, no
  cloud account and no project-operated server. A remote daemon is untrusted;
  SSH is its only transport.

Building from source also uses the network once: `zig build` downloads the
pinned libghostty-vt engine. That is a build-time download of a public library,
not a runtime report about you.

## What we do not do

- No telemetry, analytics, advertising or usage counters, by default or
  otherwise.
- No user account, cloud sync, hosted workspace or central session store.
- No automatic crash or diagnostic upload.
- No built-in model provider and no background connection to one.
- No reading of other applications' data. Clipboard reads are denied by the
  terminal engine; the app asks macOS for access it needs through normal
  prompts, and does not request Full Disk Access at launch.

## Privacy prompts and app identity

macOS attributes a permission prompt to the signed app bundle, not to the
helper or shell that happens to touch a folder. daVinci therefore declares the
descriptions macOS needs before it can ask:

- Camera and microphone, only when a site in a browser pane asks for them.
- The Desktop, Documents and Downloads folders, removable volumes and network
  volumes, only when a program or page reads or writes there.
- Local network, only for an SSH host you named.

Location is deliberately not declared, because browser panes never grant
location. Nothing in this list is requested when the app launches: a terminal
touches a folder only when a program asks for it, and WebKit asks the pane
before it shows a camera or microphone prompt.

The prompt shows the bundle's display name, `daVinci` (or `daVinci Dev` for a
development build), and its identifier begins with `com.davinci.app`. Run
`davinci doctor` to check the installed bundle's identity, descriptions,
signature and launch agent before reporting a prompt that names the wrong
thing. The command is local and does not start the daemon.

## Terminal and history data

Terminal output, input, environment values and tokens are untrusted and
private. They cannot enter the daemon log: a log record has typed numeric,
boolean and fixed event-name fields and no free-form string field. Nothing in
daVinci logs terminal contents.

Saved history is optional and bounded (2 MiB of text per pane). It can include
secrets that appeared on screen, such as a token echoed by a command. Treat the
`history/` directory like a shell history file:

- A private window never saves history.
- The global switch is `history.save` in `config.toml`, which the **Settings…**
  window and a text editor both edit. A per-window switch is separate. Turn the
  global switch off and remove the directory after stopping the daemon if you
  need existing files gone.
- Removing a pane removes its saved file; stale files for dead panes are pruned.
- Browser panes never keep terminal-style history here.

Saved history is plain styled text, not a live terminal. It is replayed into a
fresh terminal on the next start, so old terminal modes cannot reach a new
program.

## Browser panes

The browser pane uses the system WebKit engine, not a bundled one, and the
project does not receive what pages do. The pane code is in place (P12) and
joins the window with the rest of the UI:

- Normal panes use a dedicated daVinci website data store, separate from your
  default browser.
- Private panes use a nonpersistent store and never save history.
- The layout stores a pane's URL, but not page content, form input or cookies.
  A private pane's URL is redacted before it is saved.
- Certificate errors are shown, never silently bypassed. Camera, microphone,
  location and other permissions need site-specific consent.
- Pages get no native script bridge to the daemon, terminal or filesystem.

## Remote machines

Remote panes (P17) run a daemon on the other Mac. Your keystrokes and the
remote screen cross the SSH connection you opened; they do not pass through the
project. The remote host can see and keep what its own daemon and programs
keep, exactly as if you ran them there. Connect only to machines you trust, and
remember that a remote daemon is untrusted from this side.

## Diagnostics you choose to share

`davinci doctor --bundle` writes a local diagnostic tar that you review before
sharing. It is produced on this Mac, never uploaded, and contains:

- the release version and build, and the macOS version and architecture;
- a redacted `config.toml` with comments and unknown settings removed;
- the daemon status file, bounded and reduced to its documented fields; and
- the recent structured daemon log lines, with only the typed fields the
  daemon writes.

Terminal contents, input, environment values and tokens cannot enter the
archive: the config redaction drops comments and unknown keys, and the log
redaction keeps numbers, booleans and the fixed `level`, `event` and `phase`
names only. A `.sha256` sidecar records the archive checksum. If you report a
problem, include only what you are comfortable sharing; see
[troubleshooting](troubleshooting.md) and [SECURITY.md](../SECURITY.md).

## Third-party software

- **libghostty-vt**, MIT, provides terminal emulation. It is linked into the
  daemon; it sends nothing.
- **WebKit** is the system browser engine used by browser panes.
- **OpenSSH**, through `/usr/bin/ssh`, carries remote sessions.

Licenses and notices are in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
daVinci itself is MIT licensed; see [LICENSE](../LICENSE).

## Reporting a problem

For a privacy or security issue, use the private process in
[SECURITY.md](../SECURITY.md), not a public issue. For ordinary bugs, open an
issue with the command and output only; never include terminal contents,
environment values or tokens.

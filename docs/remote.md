# Remote machines

Use the daVinci app on your Mac to run terminals on another Mac: your own, or a friend's who gave you an account. The SSH transport, machine windows, remote install and the app-side browser and file-drop modules are built and tested. Version bridging and the remaining tasks follow.

```text
your Mac                                   other Mac
daVinci.app ─ client core ─ /usr/bin/ssh ══ sshd ─ davincid bridge ─ Unix socket ─ davincid ─ PTYs
```

The other Mac runs the same per-user daemon. Programs live there, so they continue when your Mac sleeps, loses its network or quits the app.

## Decisions

- **SSH is the only transport.** We add no listener, account, relay or password store. The system `ssh` supplies keys, agent, host checks, jump hosts and `~/.ssh/config`.
- **Agent choice.** Settings › Remote Hosts chooses where `ssh` finds keys: System (the socket launchd gave the app), None (key files only) or a custom socket. The choice becomes `SSH_AUTH_SOCK` for new ssh processes. The live footnote reports only the agent's key count, never key text.
- **Same protocol.** `davincid bridge` copies bytes between SSH's stdin/stdout and the local socket. It parses nothing and prints nothing else to stdout.
- **A window belongs to one machine.** Its tabs, splits and new shells are there. The title shows the machine. Layout is stored by that machine's daemon.
- **Mac to Mac** today. A headless Linux daemon, cloud machines, containers and screen panes are planned in Milestone H ([D105](decisions.md)).
- Reachability is outside daVinci: same network, public SSH host, or a private network the users already run. We do not traverse NAT.

## User flow

1. ⌘K → **Connect to a machine…** → pick an SSH host or type `user@host`.
2. First time: SSH shows the host fingerprint; daVinci offers to install its daemon for that account, naming the path and version. Nothing installs silently.
3. A window opens with a shell there. Next time it restores with everything still running.

The other Mac needs Remote Login enabled and an account. For a friend's Mac, recommend a **separate standard account** made for the guest: SSH access is full access to whichever account it uses.

## The app's connection

A `TerminalWindowSession` targets either the local socket or one SSH host. For a
remote window, the app-local `davinci_client_connect_remote` entry takes the
`user@host` destination and an optional port, and hands both to the same
`src/client/ssh.zig` transport the CLI uses. The terminal stream and each
short-lived control request (for example `window.list`) travel through
`davincid bridge`; the alternative would duplicate host-key, agent and askpass
handling in Swift, which this keeps in one place.

The window title names the machine and its reconnect state. An unreachable host
or an engine mismatch keeps the pane surface and shows a failure overlay; the
hostname is never written to stderr. `MachineChecks` proves the window receives
a `TerminalPaneView`, and a Zig test replaces the SSH executable with a script
that feeds the same frame stream, so connect, attach and render run without a
second Mac. The real two-Mac disconnect run stays P17.8.

## Installing the daemon there

The app never installs silently and never asks for an administrator password.
Before any remote write it loads the bundled `Contents/MacOS/davincid`, hashes
it, verifies its code signature and requires both the `arm64` and `x86_64`
Mach-O slices. It then reads the remote account and presents one proposal
naming the host, version, SHA-256 and destination. A sheet only authorizes the
exact proposal it was built from; a version that changed in between asks again.

The remote layout is per user and versioned:

```text
~/Library/Application Support/daVinci/daemons/<version>/davincid
~/Library/LaunchAgents/com.davinci.app.remote.agent.plist
```

Installation uploads to a private staging directory under `daVinci`, then
checks the uploaded SHA-256, signature and architectures before it moves the
image into the version directory. Only after those checks does it stop the old
job, write the agent plist and bootstrap the job in the `gui/$UID` Aqua domain.
The plist is `ProcessType=Interactive`, `LimitLoadToSessionType=Aqua`,
`RunAtLoad`, and `KeepAlive SuccessfulExit=false`, matching the local P0.8
decision. A same-version image with a different hash is refused rather than
replaced.

A failed upload, hash, signature or architecture check removes its staging
directory before launchd is touched. A failed start restores the previous plist
when one existed; a first install that fails leaves no job running.

Uninstall stops the agent, verifies the job is gone, removes the agent plist
and every daemon image under `daemons/`. It does not remove windows, saved
history or other state. The operation names the versions it will remove, and a
list that changed after the sheet was shown asks again.

The install commands run over the SSH command channel; the daemon protocol
bytes still travel through `davincid bridge`. Host-key and askpass prompts come
from the P17.1 SSH setup, and the machine flow belongs to P17.3.

## Slow and broken networks

Remote output can exceed the connection for long periods; local attach rarely does.

- **Windowed output.** The client sends `OUTPUT_ACK`. The daemon starts at 64 KiB and grows the effective window toward the measured bandwidth-delay product, capped by the 4 MiB grant. A keystroke's echo therefore does not sit behind megabytes in SSH buffers, and a long stall shrinks the window instead of waiting for an overflow.
- **Catch up, don't replay.** When a remote client falls behind, drop queued output and send a screen-only snapshot: the prefix through READY. In probes that was 8–113 KB, 5–20 KB gzip-compressed with full history behind it, versus 1.9 MB for everything.
- **History on demand.** A READY-only catch-up stays screen-only until the user scrolls or searches; that request attaches again with `screen_only: false` from a fresh full-snapshot boundary.
- Snapshot bytes use gzip (RFC 1952) when both ends opt in, never live output and never twice. P17.4 selects the codec; `SNAPSHOT_BEGIN` bit 1 marks a compressed transfer and the declared length stays the decompressed size.
- Reconnect with backoff and on network change or wake. The window keeps the last screen, dimmed, marked **Reconnecting**. Keys typed while disconnected are not sent and never replayed.
- Prediction of typed characters is not in scope. Measure typing at 20, 80 and 200 ms round trip first.

## Proof

P17.8 has two halves. The automated half runs on one Mac and is part of
`zig build test`:

- `1,000 seeded random disconnects recover the screen and never replay input`
  in `src/client/connection-test.zig` cuts the transport during the handshake,
  attach response, snapshot, live output and a queued input frame. Each run
  must reconnect, reach READY with the expected screen, and leave no input
  frame on the next connection. The seed is fixed so a failure is repeatable.

The second half needs two Macs and a separate account because it proves the
unscriptable part: SSH, GUI login, sleep and a network change.

1. On the second Mac, create or pick a standard account for the guest, enable
   Remote Login and log in to the GUI once. Without an active GUI login there
   is no Aqua domain for the daemon to start in (P0.8).
2. Put the matching `davinci` and `davincid` on the guest account's `PATH`.
   Installing that copy is P17.2; until it lands, copy the signed pair by hand
   and verify the version matches the app.
3. From the first Mac, connect to `guest@second-mac` in the app, approve the
   host key, open a window and start a build that prints progress for minutes.
4. Close the first Mac's lid, or turn its Wi-Fi off, and wait past any
   client-side timeout. Join a different network, then reopen the lid.
5. The window must show **Reconnecting**, then return to the same screen while
   the build is still running on the second Mac. Type into the pane after the
   reconnect; no keystroke from the disconnected period may appear twice.
6. Record the two Mac models, macOS versions, networks, elapsed time, the
   remote process state and the final screen in
   [evidence](evidence.md#p178-remote-disconnect-proof).

A pass needs the automated run and the two-Mac run. Until both are recorded,
P17.8 stays open.

## Versions

Attachment needs the same engine on both sides. Remote sessions outlive app updates, so a version change must never strand them. P17.6 keeps the **previous mirror engine bundled in isolation** beside the current one rather than promising cross-version snapshot decoding.

- The app ships the current engine and retains the previous supported engine as a separate library image. Each image has its own isolation key; a snapshot is only decoded by the exact build that produced it.
- After `WELCOME`, the app compares the daemon's opaque `engine_build_id` with both images. An exact match to the current engine opens a normal stream. An exact match to the previous engine loads that image in isolation and opens the same kind of stream, so a machine still on the previous release keeps working after the app updates.
- If no bundled build matches, the session is **not** ended. Connection-level control and plain-text `pane.read` stay available, and the window offers a named choice: keep plain text, or install this app's matching daemon there. Only installing can restart that machine's daemon and end its sessions.
- The host seam never guesses. A missing image, a handle for another build, or a handle from another isolation slot all fall back to control and plain text; the app never decodes a snapshot with the wrong engine.
- A recorded snapshot fixture (`src/terminal/fixtures/snapshot-v1.bin`) pins the decoder. Updating the engine must keep restoring it, or the previous engine has to remain bundled. That test is the gate that turns a future incompatibility into a CI failure instead of a stranded session.

The app-side decision lives in `macos/Sources/DaVinciKit/Remote/RemoteVersionBridge.swift`; P17.3 supplies the host that owns the bundled images.

## macOS behavior to prove

An SSH session is not the logged-in GUI session. Keychain, privacy prompts, clipboard, GUI tools, and whether the daemon survives SSH disconnect, GUI logout and nobody-logged-in are unproven. P0.8 tests them before daemon lifecycle is built. A sleeping Mac is unreachable and its programs pause; keeping it awake is an explicit setting on that Mac.

## Browser panes

A loopback link in a remote window means the remote machine. Open it through an `ssh -L` forward bound to `127.0.0.1`, created on use and closed with the pane. Prefer the same port; otherwise pick another and show it. WebKit's SOCKS proxy setting did not route `localhost` or `127.0.0.1` in our probe, so it cannot replace a forward. Each machine gets its own website data store so cookies on `localhost` do not mix.

The app-side implementation lives in `macos/Sources/DaVinciKit/Remote`:

- `RemoteLoopback` maps a remote loopback URL to `127.0.0.1` or `::1` and builds the local URL without losing the path, query or fragment.
- `RemotePortForwarder` owns one `ssh -L` process per pane and remote origin, prefers the server's port, allocates a free high port on conflict and reports the remap. `ExitOnForwardFailure=yes` stops a failed forward from running silently. Closing a pane stops exactly its forwards; a refused pane stops the forward it reserved, so no forward outlives its pane.
- `RemoteBrowserCoordinator` reuses a pane on the same machine and remote origin, otherwise reserves a pane identifier, starts the forward and asks the workspace to place the pane. `RemoteBrowserHost` is the P17.3 seam.
- `RemoteBrowserProfileStore` gives each SSH destination a stable profile UUID for `WKWebsiteDataStore`, stored as `remote-browser.json` beside `config.toml`. It contains machine names and opaque identifiers only.

## Files

Dropping a file on a remote terminal offers to upload it and then inserts the remote path. Never insert a local path that does not exist there. Downloads use SFTP into a folder the user chooses; names from the remote are sanitized and nothing opens automatically.

`RemoteFileDropPlanner` requires an absolute remote directory with no `.` or `..` component, sanitizes local names to one remote component and makes duplicate names unique within a drop. `RemoteFileUpload` builds one `/usr/bin/scp` argument vector per file, with the remote path shell-quoted for the remote shell. `RemoteFileUploadSession` runs the commands in order with progress, cancellation and a failure status; the terminal receives `pasteText` only after every file succeeds. The planner is a proposal the app shows before uploading.

P17.9 adds the system-SFTP path for files and folders. A remote name from a listing is one path component with no separator, `.`, `..` or control character; malformed names are dropped, not repaired. The download planner resolves every entry below the chosen local folder and refuses a symlink at any level. Upload and download both use a `.davinci-part-` staging name and only write the final name after the bytes are complete, so an interrupted transfer leaves nothing partial under the final name. Existing destinations produce an explicit overwrite question, and the folder picker lists entries without opening them.

## Many machines

One Mac can be the control panel for many: up to 64 connected, listed in ⌘K. Connections are independent and reconnects are staggered. `davinci run --on a,b,c -- <command>` runs a command on named machines and reports each result. daVinci controls terminals and files, not screens.

Each machine keeps a stable retry phase derived from its identity, so a shared
outage that ends does not make all sixty-four retry in one tick. The client's
one I/O thread services every machine without a per-machine idle timer; a
connected idle machine schedules no wakeup, so idle cost does not grow with the
machine count. One machine that keeps failing retries on its own deadline and
does not delay a healthy machine's attach.

## Trust

A remote daemon is **untrusted input** to your Mac.

- Remote data may draw text and request bounded effects; it cannot open URLs or files, run local commands, read the clipboard, or reach another machine's daemon.
- Clipboard writes need the window active, are size-limited, and can be turned off per machine.
- Titles, notifications and paths are labeled with the machine.
- SSH agent forwarding is off unless the user's SSH config enables it.
- Host names and arguments are passed as an argument vector; a host beginning with `-` is rejected.
- A changed host key stops the connection. No bypass button.
- Anyone with that account, or an administrator of that Mac, can see or control sessions on it.

P17.7 enforces the daemon-input half with seeded hostile tests: the frame,
WELCOME, attach-response, gzip, snapshot and live-frame decoders run under
allocation failure, a remote EVENT is ignored, a mirror has no effect or
clipboard sink, and the connection can write only HELLO, its own attach
REQUEST and OUTPUT_ACK. The app-side host, loopback, file-drop and profile
values are checked for option, scheme and path escapes. The SFTP download and
hostile-server file paths are covered by P17.9.

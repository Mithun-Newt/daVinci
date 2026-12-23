# Beta

The beta is the last pre-release checkpoint before [P16.4](phases.md). It pins
the interface generations that the first public release will freeze, records
that the product has no telemetry, and gives a person an ordered checklist for
building, signing, notarizing, tagging, publishing and rolling back a build.

Beta builds are opt-in. A user installs one explicitly; nothing enrolls a
running app in a beta channel and no update is pushed to it. The app checks for
updates only when the user chooses **Check for Updates…**, and the stable feed
contains only stable releases (see [updates](updates.md)).

## Frozen interface generations

These values are the beta contract. A change to either one is a deliberate
interface change, not an incidental edit.

| Interface | Beta value | Source | Drift test |
|---|---|---|---|
| Control wire protocol | selected `0`, offered `0`–`0` | `src/protocol/handshake.zig` (`version`, `version_min`, `version_max`) | `beta pins the control protocol version` in `src/protocol/handshake-test.zig` |
| `config.toml` schema | `1` | `ConfigLoader.schemaVersion` in `macos/Sources/DaVinciKit/Config/ConfigLoader.swift` | `config: schema version is pinned for the beta` in `macos/Sources/DaVinciTest/ConfigChecks.swift` |

The wire protocol is still generation 0. [protocol](protocol.md) is the
contract; P16.4 is the task that declares and freezes v1 after the remaining
cross-version evidence lands. The beta pins the current generation so an
accidental bump cannot ship unnoticed.

`terminal.font.family` defaults to `"Menlo"` at `terminal.font.size = 12` in
Menlo's own normal face. An empty family selects the system monospaced face, which
the picker lists as "SF Mono", so that choice stays available. When the chosen
face lacks a glyph, daVinci draws it from an installed fixed-pitch face that
has it; a private-use prompt glyph is never a box. A font installed or removed
while daVinci runs is used at once: every pane rebuilds its faces and redraws,
and the Settings font list follows.

`config.toml` carries no version field; the schema number is a source constant
because the file must keep working when it is absent or hand-edited. The drift
test also pins the eight active keys (`appearance`, `window.restoreFrames`,
`terminal.font.family`, `terminal.font.size`, `history.save`,
`window.showOnLaunch`, `terminal.copyOnSelect`, `developer.mode`). The last
three are additive: an older file without them still loads. `developer.mode`
also adds a Developer menu and the configuration actions and local socket in
the Developer page while it is on, and removes them when it is off; the change
applies live. Adding, removing or redefining a setting therefore fails the
app-shell test until `ConfigLoader.schemaVersion` and this table are updated
together. Deleting the file still restores every default.

These more keys are accepted, documented in the default file and additive, so
an older file without them still loads:

| Key | Values | Default | Effect |
|---|---|---|---|
| `pane.dimInactive` | `true` / `false` | `true` | dim unfocused panes while two or more are visible |
| `pane.dimAmount` | `0`–`0.6` | `0.2` | how far an unfocused pane recedes |
| `pane.material` | `"glass"` / `"paper"` | `"glass"` | draw pane paper over the window material, or opaque |
| `pane.headerControls` | `"focused"` / `"always"` | `"focused"` | show pane controls on the focused pane and hover, or always |
| `pane.spacing` | `"comfortable"` / `"compact"` | `"comfortable"` | the one gap around and between pane cards |
| `window.tintWithTheme` | `true` / `false` | `true` | tint the chrome with the terminal palette background, or use neutral system tones |
| `pane.translucent` | `true` / `false` | `false` | the pre-v2 spelling; read as `pane.material` (true is glass) |
| `terminal.cursor.color` | `"text"` / `"accent"` | `"text"` | fill the cursor with the text colour or the accent |
| `terminal.cursor.blink` | `"off"` / `"slow"` / `"normal"` / `"fast"`, or the old `true` / `false` | `"normal"` | blink speed, unless a program changes it; true is normal, false is off |
| `terminal.mouse.hideWhileTyping` | `true` / `false` | `true` | hide the pointer while typing until it moves |
| `terminal.font.weight` | 1 through 1000, or `""` | `""` | CSS weight of regular text; empty keeps the face's own; bold is the family's "bolder" face; the old names still read as 300, 400 and 500 |
| `terminal.font.style` | a face's PostScript or style name | `""` | the face inside the family; empty lets the weight choose, else the family's normal face |
| `terminal.font.lineHeight` | −20 through 100 | `0` | percentage adjustment to the face's own line; the PTY gets the new rows |
| `terminal.font.thickness` | 60 through 140, clamped | `85` | percentage of the drawn glyph ink; 100 is the face's own mask, and colour and procedural glyphs stay unchanged |
| `terminal.cursor.style` | `"block"` / `"bar"` / `"underline"` | `"block"` | cursor shape, unless a program chooses one |
| `terminal.cursor.forceStyle` | `true` / `false` | `false` | keep the chosen shape when a program asks for another; drawing only |
| `terminal.colors.minimumContrast` | `true` / `false` | `false` | lift a cell foreground that fails the readable-contrast floor |
| `terminal.colors.displayP3` | `true` / `false` | `false` | interpret theme and program colours in Display P3 instead of sRGB |
| `ssh.agent` | `"system"` / `"none"` / `"custom"` | `"system"` | where ssh finds keys: the launchd agent, none, or the custom socket |
| `ssh.agentSocket` | an absolute socket path | `""` | the socket used when `ssh.agent = "custom"` |

Settings › Notifications adds seventeen more additive keys: one toast
position, four master switches, and a system, badge, sound and sound-name row
for each detected activity state.

| Key | Values | Default | Effect |
|---|---|---|---|
| `notifications.position` | `"top-left"`, `"top-centre"`, `"top-right"`, `"bottom-left"`, `"bottom-centre"` / `"bottom-right"` | `"bottom-right"` | the corner every in-app toast uses |
| `notifications.system` | `true` / `false` | `true` | master switch for system notifications |
| `notifications.badge` | `true` / `false` | `true` | master switch for the Dock badge |
| `notifications.sound` | `true` / `false` | `true` | master switch for sounds |
| `notifications.volume` | 0 through 100 | `70` | `NSSound.volume` for every activity sound |
| `notifications.working.system` | `true` / `false` | `false` | a notice while a program reports progress |
| `notifications.working.badge` | `true` / `false` | `false` | count working panes in the Dock badge |
| `notifications.working.sound` | `true` / `false` | `false` | play a sound when a program starts working |
| `notifications.working.soundName` | a system sound name | `"Glass"` | the sound that plays |
| `notifications.failed.system` | `true` / `false` | `true` | a notice when a report asks for the error state |
| `notifications.failed.badge` | `true` / `false` | `true` | count failed panes in the Dock badge |
| `notifications.failed.sound` | `true` / `false` | `true` | play a sound on a failure |
| `notifications.failed.soundName` | a system sound name | `"Glass"` | the sound that plays |
| `notifications.done.system` | `true` / `false` | `true` | a notice when a long report clears |
| `notifications.done.badge` | `true` / `false` | `true` | count finished panes in the Dock badge |
| `notifications.done.sound` | `true` / `false` | `false` | play a sound on Done |
| `notifications.done.soundName` | a system sound name | `"Glass"` | the sound that plays |

Themes add three more additive keys:

| Key | Values | Default | Effect |
|---|---|---|---|
| `theme.light` | a theme name | `"Daylight"` | the palette that paints the light appearance |
| `theme.dark` | a theme name | `"Midnight"` | the palette that paints the dark appearance |
| `terminal.palette.adaptiveGreys` | `true` / `false` | `true` | derive 256-colour greys 232–255 from the theme; false keeps the fixed xterm ramp, and a theme file entry always wins |

The saved-layout schema (`src/persist/snapshot.zig`) and the client C ABI
(`include/davinci_client.h`) remain version 1 and keep their existing tests.

The release version and build number have one source: the top-level `VERSION`
file (`version=`, `build=`). `build.zig` compiles it into `davinci version` and
the client library, and `scripts/bundle` and `scripts/package` read the same
file for `CFBundleShortVersionString` and `CFBundleVersion`. A command-line
flag or environment variable still overrides a one-off local build. The
`release-workflow` test in `tests/release/run` fails when `VERSION`,
`build.zig.zon` and `.github/workflows/release.yml` disagree.

Run both drift tests after `zig build`:

```sh
zig build test
swift run --package-path macos davinci-app-test
```

`scripts/check` runs the Zig half. The app-shell executable carries the Swift
half; it is not part of the current `scripts/check` steps.

## No telemetry

daVinci has no account, analytics, telemetry, usage counters, advertising SDK
or automatic crash upload. That is a product rule, not a setting. There is
nothing to opt in to or out of.

Recorded audit on 4 Dec 2026, from the repository root:

```sh
grep -RInE 'telemetry|analytics|amplitude|mixpanel|segment\.io|sentry|crashlytics|google-analytics|gtag|posthog|datadog|bugsnag|firebase|phone[- ]?home|usage report|track(ing)? event' \
  --exclude-dir=.git --exclude-dir=zig-out --exclude-dir=.zig-cache \
  src macos/Sources include scripts packaging
```

Result: no matches (exit status 1). The same scan over `site` finds only the
sentence in `site/README.md` that says the static site has no analytics; the
site itself has no scripts, cookies or third-party loads.

Outbound paths are deliberately narrow:

| Path | What it can reach | Who starts it |
|---|---|---|
| Browser pane | The site shown in that pane, through system WebKit | The user navigates |
| Remote machine | The daemon protocol over the user's `/usr/bin/ssh` | The user connects |
| App update | The signed HTTPS feed and artifact, after the app verifies the feed signature | The user chooses **Check for Updates…** |
| Build | The pinned engine archive during `zig build` | The developer builds |

The daemon has no network listener and no client code: a scan of `src/daemon`,
`src/pty`, `src/model`, `src/persist`, `src/terminal`, `src/protocol` and
`include` finds no `URLSession`, `NWConnection`, `AF_INET`, `getaddrinfo` or
HTTP URL use outside test fixtures. The only app socket code outside WebKit and
the updater allocates a loopback port for `ssh -L` (`LocalPortAllocation`).

`davinci doctor --bundle` now writes the local diagnostic archive described in
[privacy](privacy.md#diagnostics-you-choose-to-share). It is bounded, redacts
comments and unknown config keys, keeps only the daemon logger's typed fields,
and writes a `.sha256` sidecar. It stays on this Mac until the person chooses
to share it; it never uploads itself. The `--app` option selects the bundle
whose privacy identity `davinci doctor` checks, so `--bundle` now names the
archive rather than an app path.

## Beta release checklist

A human runs this list on the release commit. Do not skip a step because CI is
green. Steps 3–6 need a Developer ID Application identity, a `notarytool`
keychain profile and access to the GitHub release and Homebrew tap; this
repository worker does not hold those credentials.

### 0. Confirm scope

- [ ] The tree is clean and the commit is the intended squash on `main`.
- [ ] `scripts/check` passes on that exact commit.
- [ ] `zig build test` and `swift run --package-path macos davinci-app-test`
      pass, including the two drift tests above.
- [ ] The release notes list user-visible changes and known limitations below.

### 1. Build

```sh
scripts/package --version X.Y.Z --build N --unsigned
```

- [ ] Both `arm64` and `x86_64` slices are present in the app, daemon and CLI.
- [ ] `zig-out/release/daVinci-X.Y.Z.zip` installs on a clean account and
      `davinci status` works from `daVinci.app/Contents/Resources/bin`.
- [ ] This unsigned artifact is a smoke test only. Never publish it, because it
      has no hardened runtime, Developer ID signature or notarization.

### 2. Sign

```sh
scripts/package --version X.Y.Z --build N \
  --identity "Developer ID Application: Example (TEAMID)" \
  --notary-profile davinci-notary
```

- [ ] `codesign --verify --deep --strict --verbose=2 daVinci.app` succeeds.
- [ ] `codesign -dv --verbose=4 daVinci.app` reports the expected team,
      hardened runtime and a trusted timestamp.
- [ ] `davincid` and the bundled `davinci` are signed before the app.

### 3. Notarize

The same `scripts/package` run submits the app, staples it, then signs,
submits and staples the disk image. Check both:

```sh
xcrun stapler validate zig-out/release/daVinci.app
xcrun stapler validate zig-out/release/daVinci-X.Y.Z.dmg
spctl --assess --type execute --verbose=4 zig-out/release/daVinci.app
```

- [ ] Both validations pass and Gatekeeper accepts the app.
- [ ] A clean Mac with no daVinci state installs from the disk image, launches,
      runs `davinci status`, and uninstalls with `scripts/uninstall --yes`.
- [ ] A plain `brew uninstall --cask davinci` removes the app and CLI link and
      leaves user state; `--zap` removes user state too.

### 4. Tag

```sh
git tag -a vX.Y.Z -m "daVinci X.Y.Z"
git push origin vX.Y.Z
```

- [ ] The tag points at the same commit that produced the artifacts.
- [ ] Annotated tag message names the version and beta channel explicitly.
- [ ] The artifacts' `BUILD_INFO` and `SHA256SUMS` are archived with the tag.

### 5. Publish

- [ ] Create the GitHub release for the tag as a **pre-release** while the beta
      is not the public release.
- [ ] Upload the zip, disk image, `SHA256SUMS`, `BUILD_INFO` and the generated
      `davinci.rb` from `zig-out/release/`.
- [ ] Publish the generated cask to the tap only after the assets resolve.
- [ ] Run `brew fetch --cask davinci` and confirm the cask checksum matches the
      uploaded zip.
- [ ] Record the published version, build, commit, tag and SHA-256 in the
      release notes.

### 6. Rollback

Rollback is a release action, not a code revert. Keep the previous generated
cask, zip, checksum and build info until the next release is proven.

- [ ] Stop new installs first: edit the tap cask back to the previous version
      and SHA-256, or mark the GitHub release as a draft/hidden so a new user
      cannot download it.
- [ ] Keep the tag and release assets for investigation; do not rewrite or
      force-push `main` or the tag.
- [ ] Tell users how to reinstall the previous version from the cask or zip.
      The app updater keeps the old bundle until the new bundle reads back
      correctly, so it does not strand a running build.
- [ ] If the daemon is implicated, users may stop it explicitly with
      `davinci stop`; no rollback path ends a session silently.
- [ ] Re-run the clean-account install check on the restored version.
- [ ] Open a follow-up issue with the failed version, symptoms and evidence
      before publishing another beta.

## Known limitations

- **Two weeks without a session-loss bug is not recorded.** The P16.3 Done-when
  is a dogfood observation, not something this repository state can prove.
- **The diagnostic bundle exists, but no real incident has been triaged with
  it.** The redaction and bounds tests run in `zig build test`; a report from a
  second Mac still has to show that the archive is useful in practice.
- **Signing, notarization, tagging and publishing are not run here.** No
  Developer ID identity, notarytool profile, GitHub release permission or tap
  access exists in this worker. The checklist above is written, not executed.
- **The wire protocol is generation 0.** P16.4 owns declaring the frozen v1
  contract after the remaining cross-version evidence.
- **Platform and program coverage is incomplete.** The
  [compatibility](compatibility.md) matrix lists unexercised Intel hardware,
  older macOS versions, TUIs, agents and end-to-end remote sessions.
- **The name is not cleared for a public release.** Decision D30 gates P16.4 on
  a written trademark opinion or a rename; the beta keeps the working name.
- **P16.3 stays unchecked.** The diagnostic bundle now exists, but the
  Done-when is two weeks without a session-loss bug, which this repository
  state cannot prove; this page records the gap instead of ticking it.

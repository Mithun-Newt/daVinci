# Brand

The name and the site are original to daVinci and are recorded here so a later
change is a decision, not an accident. See [D30](decisions.md#d30--keep-the-working-name-davinci-with-a-release-rename-gate)
for the recorded decision and [product](product.md) for the product voice.

This page records a search, not a legal opinion. A clearance opinion is part of
the P16.4 release gate.

## Name

| Use | Form |
|---|---|
| Product name, prose | `daVinci` |
| Daemon binary | `davincid` |
| CLI binary | `davinci` |
| Environment prefix | `DAVINCI_` |
| Bundle identifier | `com.davinci.app` |
| Repository slug, file names | lowercase as required by the host or file system |

`daVinci` is one word with a lowercase `d` and a capital `V`, including at the
start of a sentence and in a heading. Do not write `DaVinci`, `Da Vinci`,
`davinci` or `Da Vinci Terminal` as the product name. Do not add "Resolve", a
film or video reference, or a Leonardo likeness: those belong to other owners
and to a different product category.

The tagline is the one in [product](product.md): **Your work is always there,
and the tool is never in your way.** Do not describe daVinci as a version,
clone or replacement of another terminal or multiplexer, per
[CONTRIBUTING](../CONTRIBUTING.md#originality).

## Trademark check

A search on 2026-12-04 found live software-class registrations for `DA VINCI`
and `DAVINCI`. The list below is representative, not exhaustive; word marks in
Classes 9 and 42 are crowded:

| Mark | Owner | Registration | Classes | Goods or services |
|---|---|---|---|---|
| DAVINCI | Blackmagic Design Pty Ltd | US 4547811 | 9 | Film, video and image post-production software |
| DA VINCI | Blackmagic Design Pty Ltd | US 3989906 | 9 | Post-production restoration, colour correction and editing |
| DAVINCI RESOLVE | Blackmagic Design Pty Ltd | US 5659269 | 9 | Film, video and image post-production software |
| DA VINCI | Blackmagic Design Pty Ltd | UK00918047813 | 9, 42 | Recording, computing and software-development services |
| DAVINCI | Da Vinci Media GmbH | US 7634555 | 9 | Streaming audiovisual software |
| DAVINCI | Vector Informatik GmbH | US 7525475 | 9, 35, 42 | Software creation, installation and consulting |
| DAVINCI | Ping Identity Corporation | US 8413300 | 42 | Identity-verification SaaS |
| DA VINCI | NING CHIU & COMPANY, INC. | US 3091339 | 9 | Retail merchandise system software |
| DA VINCI | Enhanced Vision Systems, Inc. | US 4265114 | 9 | Medical low-vision camera apparatus |

Sources were the public USPTO record summaries at
[Trademarkia](https://www.trademarkia.com/davinci-77967187),
[Justia](https://trademarks.justia.com/877/32/davinci-87732717.html),
[TrademarkElite](https://www.trademarkelite.com/trademark/trademark-detail/79341816/DAVINCI)
and [CopyMark](https://getcopymark.com/trademark/97550466), plus the UK record
at [Trademarkia](https://www.trademarkia.com/da-vinci-UK00918047813). Search
dates and owners should be re-checked before release.

**Assessment.** Leonardo da Vinci died in 1519, so the historical name itself is
not protected by copyright, and the public record shows that `Da Vinci` is
treated as a historical name rather than only a surname. That does not remove
trademark risk: several live word marks cover software, and the closest family,
Blackmagic Design's Class 9 marks, is for a different kind of program but the
same broad class. Vector Informatik's Class 42 mark covers software-development
services. A terminal multiplexer is not film editing, identity SaaS or retail
software, but the spellings are identical and confusion is possible.

The project therefore uses a distinct one-word spelling and its own copy, never
uses `Resolve` or film/video language, and claims no
trademark rights. It keeps `daVinci` only as the pre-release working name. The
first public release (P16.4) is gated on a written clearance opinion or a
rename. If a rights holder objects, rename rather than argue.

## Icon

The app icon is the Option-key mark (`⌥`): a `#373737` glyph on a `#181818`
tile in Apple's macOS app-icon grid. The mark is centred: left 22.3 %, right
inset 22.3 %, top 26.1 % and bottom inset 26.1 % of the tile, with no
gradient, glow or border beyond what the system adds.
[D106](decisions.md#d106--the-option-key-mark-is-the-app-icon) records the
artwork and supersedes the earlier logo artwork of
[D101](decisions.md#d101--the-davinci-logo-is-the-app-icon), which replaced the
generic icon of [D39](decisions.md#d39--no-custom-app-icon).

`scripts/gen-app-icon` draws the mark with Core Graphics into
`brand/AppIcon.icon` (an Icon Composer document), compiles that with `actool`
into `brand/Assets.car` and `brand/AppIcon.icns` with every 1x and 2x size
from 16 through 1024, and writes the site favicon. Regenerating needs Xcode 26
or later for `actool` and `iconutil`; the generated files are committed, so
`scripts/bundle` and CI need only the Command Line Tools.

`scripts/bundle`, for release and development profiles alike, copies
`Assets.car` and `AppIcon.icns` into `Contents/Resources` and writes
`CFBundleIconName` and `CFBundleIconFile` as `AppIcon`. About, first run and
Settings read `NSApp.applicationIconImage`, so they show the same icon. The
site's wordmark and product illustration are inline SVG in `site/index.html`
using `brand/daVinci-logo.svg`; `site/favicon.svg` with `site/favicon.png`
carry the app icon instead.

## Site

`site/index.html` is a single static page: no analytics, cookies, third-party
fonts, scripts or trackers, and no request to a host other than the one serving
it. The copy is original and links to the repository and documentation. It is
source-controlled so the words and layout can be reviewed with the code; a
domain and hosting are part of P16.4, not this task.

The page is self-contained, with its wordmark and illustration as inline SVG,
so it needs no image file beside it. Keep it usable without JavaScript.

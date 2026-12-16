# Themes

Grimoire takes its themes from `@jennifer/themes`, the deck it shares with
cantrip and lore, so a theme looks the same in a book, a talk and a wiki.
Twenty-eight ship. Every one defines a **light and a dark palette** - that is not
optional in the theme model, so no theme can render a broken dark mode - plus
code colours for each, the fonts, a corner radius, and the measure of the text
column. A book can also bring its own as a TOML file: see
[Custom themes](#custom-themes).

**[The themes site](https://jennifer-language.github.io/shared-themes/)** shows
every theme: both palettes, the code colours, the type, how it measures against
WCAG 2.2, and screenshots of this manual and of a cantrip talk in it. It is the
gallery; this page is about using one.

```sh
grimoire themes                  # the list, with one line each
grimoire build --theme nordic    # try one without editing the config
```

```toml
[html]
theme = "nordic"
mode = "auto"     # what a first-time reader gets: auto | light | dark
```

`grimoire` is the default: warm parchment and ink with a rust accent, and serif
headings over a sans body.

![grimoire](screenshots/grimoire.png)

## The layers

A theme names its colours and its fonts once, and each kind of output draws it
as that output needs. Grimoire uses two of the deck's layers:

- **web**, for the site: the fonts are the system stacks a browser has, each
  ending in a generic family.
- **print**, for the PDF: paper is white, so the **light** palette is used in
  either mode - the dark one would print as slabs of toner. Heading bars take
  the accent mixed toward white, deepest at level one, and the table header
  band the light `surfaceAlt`. So `terminal` prints with green heading bars and
  `sepia` with brown ones, and the hierarchy still reads at a glance.

Code colours are adjusted in every layer to keep the theme's contrast against
its code background, WCAG AA (4.5:1) at least, so highlighted code stays
readable on every theme.

## How the stylesheet is built

`assets/grimoire.css` is the theme's values as custom properties (`--gr-bg`,
`--gr-syn-keyword`, `--gr-adm-warning`, ...), for the light mode, for the dark
mode under `prefers-color-scheme`, and again under `data-theme` for the in-page
selector; then the layout rules, one constant sheet that only ever reads those
properties. So a theme never restates a rule, it supplies values.

The fourteen palette slots:

| Slot | What it paints |
| ---- | -------------- |
| `bg` | the page background |
| `surface` | raised surfaces: sidebar, code blocks, cards |
| `surfaceAlt` | hover and zebra-stripe fills |
| `border` | hairline rules and outlines |
| `text` | body text |
| `muted` | secondary text: captions, breadcrumbs, metadata |
| `heading` | heading text |
| `accent` | links, the active chapter, focus rings |
| `accentHover` | the accent under a pointer |
| `onAccent` | text drawn on an accent fill |
| `codeText` | code text |
| `codeBg` | inline-code and code-block background |
| `selection` | the text-selection highlight |
| `shadow` | the shadow colour, including its alpha |

The [admonitions](markdown.md#admonitions) are not per-theme: a warning is amber
in every book or it is not a warning. Each fill is its hue at low alpha, so it
composes with whatever the theme put behind it.

`contentWidth` is the only width a theme sets. The two beside it - the book
contents on one side, the page contents on the other - are not a matter of
taste, so they are Grimoire's, the same for every theme, and they **grow with
the viewport**:

| | narrow | wide |
| - | -----: | ---: |
| book contents | 302px | up to 400px |
| on this page | 232px | up to 340px |

Both columns hold titles, and a title is as long as it is. At a fixed width the
only thing that gives is the line count, so a page with headings like
"Immutability, yanking, and deletion" wraps nearly every row and a list meant to
be scanned at a glance reads as a paragraph. Below about 1590px nothing has
changed - the old fixed widths are the floor - and above it the columns take
their share of the room a large screen has going spare.

The shell as a whole is still capped, at 1886px, which is both columns at their
widest plus the roomiest measure any theme asks for (860px). Uncapped, the two
columns end up pinned to the far edges of a wide monitor with the text stranded
in the middle, and a contents list is only useful beside the thing it lists.

### Adding one

A new theme goes into the deck, in the
[shared-themes repository](https://github.com/jennifer-language/shared-themes),
and reaches Grimoire when its `camcorder.lock` moves to a release that has it.
Nothing in Grimoire names a theme: `grimoire themes`, the `--theme` flag, the
configuration check and the PDF colours all read the deck. For one book, a theme
file is the shorter road.

## Custom themes

A book does not need a shipped theme to have its own look. Point `html.theme` at
a theme file instead of a name:

```toml
[html]
theme = "theme/house.toml"   # relative to grimoire.toml
```

A theme file gives what a shipped theme gives, in TOML, and **extends** a
shipped theme for everything it leaves out, so it states only what differs. Each
theme page on the themes site has a *Start a house theme from it* link: the
theme as a file, every value written out, to change and cut down.

```toml
name = "house"                # defaults to the file's name
label = "House"
description = "Our colours"
extends = "carbon"            # the shipped theme to start from; default "grimoire"
radius = 4                    # corner radius, 0-64
contentWidth = 800            # the measure, 480-1600
stylesheet = "house.css"      # optional, appended after the generated stylesheet

[fonts]
body = '"House Sans", Arial, sans-serif'
heading = "serif"             # a role (sans, serif, mono): the layer's own stack
mono = "mono"

[light]
accent = "#c2410c"
accentHover = "#9a3412"

[dark]
bg = "#0c100e"
accent = "#f4772f"

[syntax.dark]                 # code colours: comment, keyword, type, literal,
keyword = "#f4772f"           # string, number, variable, symbol, builtin, title

[[font]]                      # a self-hosted face, copied into assets/
family = "House Sans"
file = "fonts/house-sans.woff2"
weight = "100 900"
```

`[light]` and `[dark]` take any of the fourteen slots above, by name. A colour is
hex (`#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`) or `rgb()` / `rgba()` / `hsl()` /
`hsla()`; a code colour is `#rgb` or `#rrggbb`, because it is measured for
contrast. The six light slots the printed book draws with (`surface`,
`surfaceAlt`, `border`, `muted`, `accent`, `codeBg`) must be `#rrggbb`, because
that is the form the PDF writer reads; `[print.light]` sets them for the book
alone, keeping a different screen value.

**`[[font]]`** names a self-hosted face: Grimoire writes its `@font-face` rule
(with `font-display: optional`) after the generated stylesheet and copies the
file into `assets/` at the same relative path. Every page preloads the `.woff2`
and `.woff` files among a theme's files, so the browser fetches the fonts with
the HTML rather than after the stylesheet, and the text never jumps from a
fallback face to the web font while a page is shown.

**`stylesheet`** is for what the values do not cover: any rule of your own, or
the admonition colours (`--gr-adm-*`). It is appended to `assets/grimoire.css`
after the theme's own rules and fonts, so it wins; match the selectors the
generated sheet uses for dark mode, as described above. **`[web] stylesheet`**
replaces it on the site. Other **`files`** it needs (images, say) are listed in
`files` and copied into `assets/` the same way. All of these are paths inside
the theme file's directory.

The deck adds `[web]`, `[slides]` and `[print]` tables, each taking `light`,
`dark`, `syntax` and `fonts` for that layer only; Grimoire reads `[web]` for the
site and `[print]` for the PDF. The whole format, key by key, is on the themes
site: [the theme-file format](https://jennifer-language.github.io/shared-themes/format.html)
and [writing a house theme](https://jennifer-language.github.io/shared-themes/guide.html).

Unlike `grimoire.toml`, a theme file is **strict**. A configuration typo falls
back to a default, but a theme file is something the book asked for by name,
so a missing file, an unknown key, a colour that does not parse or a path that
leaves the theme's directory stops the build with a message that names the file
and the problem. Every value ends up in a stylesheet, which is also why none of
them may contain `{`, `}`, `;`, `<` or `>`.

A theme given on the command line (`--theme house.toml`) is relative to where
the command runs, as any path argument is.

## Regenerating the screenshot

`scripts/screenshots.sh` rebuilds the image above, `docs/screenshots/grimoire.png`;
the screenshots of every theme are the themes site's.

```sh
scripts/screenshots.sh              # the default theme
scripts/screenshots.sh nordic       # another, into docs/screenshots/nordic.png
```

It needs `chromium`, ImageMagick, and a Jennifer interpreter on `PATH`
(override with `CHROMIUM`, `MAGICK`, `JENNIFER`). The book is built **once**,
and the theme is swapped by rewriting `assets/grimoire.css` with
`scripts/theme-css.j`. Each theme is captured twice, with the colour mode pinned
in `localStorage` before the first paint, and the pair is composited side by
side.

`PAGE`, `SRC`, `OUT`, and the four size variables at the top of the script
override the defaults, so pointing it at a different page or a different book
is a variable, not an edit:

```sh
PAGE=index.html SRC=docs OUT=/tmp/shots scripts/screenshots.sh grimoire
```

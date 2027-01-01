# Plugins

A plugin is code Grimoire runs while it builds. It is handed the book as JSON
and answers with JSON: the rewritten chapters, or what it wrote. It runs one of
two ways, with the same request and the same reply:

| Mode | What it is | Runs on |
| - | - | - |
| **module** | a Jennifer module Grimoire loads into the build with the `plugin` library and calls: `reply(request) as string` | `jennifer` and `jennifer-tiny`, unless its header asks for a capability `jennifer-tiny` lacks |
| **program** | an executable in any language: the request on stdin, the reply on stdout, exit status `0` | `jennifer` only, which can start a process |

The fourteen plugins that ship are modules. A plugin of your own is a program
unless its table says `module`.

There are two kinds:

| | |
| - | - |
| **preprocessor** | rewrites the Markdown before anything renders, so what it changes reaches the site, the search index and the printable book alike |
| **renderer** | runs once the site is written, and makes something else out of the same book: a second edition, a sitemap, a check |

## Using one

Name it in `grimoire.toml`. An empty table is enough:

```toml
[preprocessor.include]
```

That runs the `include` plugin. A table with no `command` or `module` looks for
`grimoire-NAME` beside Grimoire - in the `plugins/` directory of wherever it is
installed - and then on `PATH`. A shipped plugin found beside Grimoire is its
module, loaded into the build: `plugins/NAME.j` for a renderer, the vendored
`@jennifer/plugins` deck's `NAME.j` for a preprocessor; anything else of that
name is a program. When there is no `grimoire-NAME`, the same places are searched for
`cantrip-NAME`: [Cantrip](https://cantrip.jennifer-lang.dev/docs/plugins.html) speaks
this contract too, so a preprocessor written for its slide decks runs over a
book, and the other way round.

`module` names a Jennifer module of your own, loaded the same way:

```toml
[preprocessor.diagrams]
module = "tools/diagrams.j"
style = "dark"
```

Set `command` for a program, and `args` for arguments that come before the
request:

```toml
[preprocessor.diagrams]
command = "./tools/draw-diagrams"
args = ["--strict"]
style = "dark"
```

A `module`, and a `command` with a `/` in it, is a path relative to the
directory the build runs in, or absolute - which is how a book points at a
plugin it keeps in its own repository, needing nothing installed. These keys
are Grimoire's own:

| Key | Type | Default | Meaning |
| - | - | - | - |
| `module` | string | `""` | a `.j` module to load into the build; not with `command` or `args` |
| `command` | string | `grimoire-NAME` | the program to run |
| `args` | list of string | `[]` | arguments before the request; a shipped plugin given `args` runs as its launcher, a program |
| `timeout` | int | `600` | seconds a program may run before it is stopped, with its children; `0` for no limit. A module runs in the build and has none; the shipped ones stop a `katex`, Mermaid renderer or `git` of their own after 60 seconds |

Every other key in the table is the plugin's own; Grimoire passes them through
without reading them, `command` and `args` included, `module` and `timeout`
not. A key of Grimoire's with the wrong type, `module` that does not end in `.j`,
and `module` beside `command` or `args` stop the build.

A renderer is configured the same way, under `[renderer.NAME]`:

```toml
[renderer.sitemap]
baseUrl = "https://example.com/manual/"
```

Preprocessors run in the order the file lists them, each over what the last
produced, once for the whole book, before any chapter is rendered. Renderers run
after everything else, site and PDF both on disk. A plugin that fails stops the
build. A module's error is reported with its place, a program's with its
standard error:

```
grimoire: preprocessor include: index.md:3: nope.j: no such file
grimoire: preprocessor diagrams: exited 1: diagrams: dot not found
grimoire: renderer slow: /home/you/book/tools/slow did not finish within 600 s (set `timeout` in its table)
```

A generic error kind a plugin raises keeps its kind: `"limit"` for a cap it
reached, `"timeout"` for a program stopped at its `timeout`.

Nothing is discovered automatically. A plugin has to be named in the file
before Grimoire will run it - and once it is, it runs with your permissions and
can do anything you can; a module runs inside the build itself, with no sandbox.
Grimoire itself reaches the network for nothing; a plugin is your decision.

Which is why the build says what it runs rather than only that it ran:

```sh
grimoire plugins            # what this book would run, and where each came from
grimoire build --verbose    # the same path, printed as each one starts
```

A plugin that came from `PATH`, or from somewhere else on the machine, is
reported as a build warning - not refused, because the book naming it is the
gate, but said out loud, because that is the one part of a build that reading
the book's own repository does not show you. One that ships with Grimoire or
sits inside the book passes without comment.

On `jennifer-tiny`, which cannot start a process, a module plugin runs and a
program plugin stops the build. A module whose header asks for a capability
`jennifer-tiny` lacks (`# pragma-jennifer-capability: exec`) stops it too,
naming the plugin, rather than building a book with the plugin silently
skipped:

```
grimoire: preprocessor lastmod: /opt/grimoire/vendor/jennifer/plugins/lastmod.j needs the `exec` capability, which this interpreter does not have; build with the default `jennifer`
```

## What ships

Fourteen, installed with Grimoire in its own `plugins/` directory rather than
onto `PATH`, each a module and a launcher that runs the module as a program. The
nine preprocessors' modules come from the
[`@jennifer/plugins`](https://github.com/jennifer-language/shared-plugins) deck,
which Cantrip vendors too; the five renderers' are in `plugins/`. They
are found by name anyway, and `grimoire` stays the only command installed - `grimoire<TAB>` completes to a word rather than stopping at a prefix
shared with every plugin. **None of them is enabled by default**; a plugin runs
because `grimoire.toml` names it, and `grimoire plugins` says which ones this
book would run.

| | | |
| - | - | - |
| `grimoire-include` | preprocessor | pulls a file, or a range of its lines, into a chapter |
| `grimoire-apiref` | preprocessor | writes reference chapters from Jennifer docblocks |
| `grimoire-glossary` | preprocessor | links the first use of each glossary term to its definition |
| `grimoire-lastmod` | preprocessor | adds a `Last updated` line to each chapter, from git |
| `grimoire-macros` | preprocessor | replaces `{{ version }}` with what the book says it is |
| `grimoire-figure` | preprocessor | writes the caption a picture already carries under it |
| `grimoire-emoji` | preprocessor | turns `:rocket:` into the character it stands for |
| `grimoire-katex` | preprocessor | typesets `` $`...`$ `` and a `math` fence as MathML, with `katex` |
| `grimoire-mermaid` | preprocessor | draws a `mermaid` fence as an SVG and a PNG, with a Mermaid renderer |
| `grimoire-sitemap` | renderer | writes `sitemap.xml` from the outline, and a `robots.txt` pointing at it |
| `grimoire-epub` | renderer | builds an EPUB from the same book |
| `grimoire-feed` | renderer | writes an RSS feed of what changed, from git |
| `grimoire-linkcheck` | renderer | fails the build on a dead cross-reference |
| `grimoire-redirects` | renderer | writes meta-refresh stubs for pages that moved |

Ten of the fourteen need nothing installed. `grimoire-feed` and
`grimoire-lastmod` ask git for dates and write nothing without a checkout;
`grimoire-linkcheck` reaches the network only when `external` is on;
`grimoire-katex` and `grimoire-mermaid` drive a program you install, and say
what to install when it is missing. Those five declare the `exec` or `net`
capability, so they need the default `jennifer`; the other nine run on
`jennifer-tiny` as well.

Each one has a book of its own under `examples/` in the Grimoire repository,
small enough to read in one screen, which the pipeline builds on every push;
the `katex` and `mermaid` books need their programs, so `scripts/check-katex.sh`
and `scripts/check-mermaid.sh` build them where those are installed.

For plugins written by users, see the
[`grimoire-plugin` topic](https://github.com/topics/grimoire-plugin) on GitHub.

### `grimoire-include`

It pulls a file into a chapter:

```markdown
{{#include examples/hello.j}}          the whole file
{{#include examples/hello.j:3:12}}     lines 3 to 12
{{#include examples/hello.j:5}}        line 5 onwards
```

Lines count from 1. A range that names no lines of the file - a line past its
end, `:0:`, an end before the start - stops the build, naming the chapter and
line, rather than quoting less than the book asked for.

A snippet pasted into a chapter is wrong the day the code changes and nobody
notices; a file read at build time is either right or a failed build. Put the
directive inside a fence to include code as code:

````markdown
```jennifer
{{#include examples/hello.j:1:12}}
```
````

The directive has to be alone on its line; a line that starts like one and is
not one (`{{#include}}`, `{{#include a.j:x}}`, text after the braces) stops the
build. Its indentation is put in front of every line it pulls in, so a directive
in a list item stays in the item. Paths are relative to `book.src`, and one that
leads out of the book, with `..` or through a symbolic link, is refused. A
backslash in front of a directive at the start of a line prints it instead of
following it, which is how this page shows the syntax. Includes are resolved
once: an included file's own directives are left alone.

```toml
[preprocessor.include]
maxBytes = 1048576   # the largest file to include; 0 is this default, 1 MiB
```

A file over `maxBytes`, or a chapter whose includes come to over four times it,
throws `"limit"`.

### `grimoire-apiref`

It writes reference chapters from Jennifer docblocks. Where a chapter says

```markdown
{{#apiref src}}
```

the directive is replaced by the documentation of every `.j` file under that
path: the module summary, then each exported struct, function and constant, with
the types and descriptions its docblocks carry. A directory is walked in sorted
order so two builds agree, and test overlays are skipped - they document the
tests, not the module.

```toml
[preprocessor.apiref]
depth = 2        # heading level for the module, 1 to 5; members go one deeper
private = true   # also document what the module does not export
```

The chapter is still a chapter: it keeps its title, its prose around the
directive, and its place in `SUMMARY.md`. Paths are relative to where the build
runs rather than to the book, because source usually sits beside a book instead
of inside it. One that leads out of that directory, with `..`, as an absolute
path or through a symbolic link, is refused, and so is a file that is not a `.j`
file. A line that starts like the directive and is not one stops the build.
Nothing undocumented is ever listed.

### `grimoire-glossary`

It links the first use of each glossary term on a page to its definition. The
terms are the headings of the glossary chapter, so the list maintains itself: a
definition added there starts being linked on the next build, and one renamed
stops.

```toml
[preprocessor.glossary]
chapter = "glossary.md"    # where the definitions are
depth = 2                  # the heading level they sit at, 1 to 6
terms = "docs/terms.toml"  # optional: aliases, for the words that are not headings
```

Only the **first** use on a page is linked: a term linked at every mention is a
page of blue text, and the second link is never the one a reader follows. The
glossary chapter itself, headings, code, HTML blocks and comments, bare URLs,
link definitions and anything already inside a link are left alone, and a term
only matches as a whole word - `index` is not found inside `indexed`. Terms are
tried longest first, so `search index` is linked before `index` can take its
first word. A term is its heading's text without the markup, and a heading that
names its anchor, `{#name}`, is linked by that name.

The aliases file maps a spelling to the term it means, and one that names a term
the glossary does not define is an error rather than a link into nothing:

```toml
[terms]
outlines = "outline"
"search indexes" = "search index"
```

### `grimoire-lastmod`

It adds a line to the foot of each chapter, dated by the last commit that
touched it:

```markdown
*Last updated: 2026-03-01*
```

```toml
[preprocessor.lastmod]
format = "%Y-%m-%d"     # a strftime layout, handed to git as written
label = "Last updated"  # the words in front of the date
```

The date comes from git rather than from the filesystem, because a fresh
checkout stamps every file with the moment it was cloned - a build from one
would claim the whole book changed today. A chapter with no commit behind it
gets no line, and a book built from a tarball gets no dates and no error. In a
checkout, a git that is missing or fails stops the build, and so does a shallow
clone, where git would date every chapter by the newest commit.

**A month name follows the machine's locale.** `%B` gives `March` on one runner
and its translation on another, so a book that has to build identically
everywhere wants a numeric format.

Needs `git`, and a checkout with its full history: `fetch-depth: 0` for
`actions/checkout`.

### `grimoire-macros`

It replaces `{{ version }}` with what the book says it is. A version number
written by hand is wrong the day after it is written, and nobody notices until a
reader copies it.

```toml
[preprocessor.macros]
strict = true              # an unknown name stops the build
env = ["CI_COMMIT_TAG"]    # the environment variables this book may read

[preprocessor.macros.vars]
version = "1.4.0"
minimum = "0.25.0"
```

Three sources, looked up in that order: the book itself (`{{ book.title }}`,
`{{ book.description }}`, `{{ book.language }}`, `{{ book.authors }}`), the
`vars` table, and `{{ env.NAME }}` for the variables `env` names. The
environment is an allow-list on purpose - a build that can print any variable it
likes is one careless page away from publishing a token - and a named variable
that is not set stops the build rather than expanding to nothing.

A name with nothing behind it stops the build too, naming the chapter that asked
for it, because a placeholder that reaches a reader is worse than a build that
stopped. `strict = false` leaves it as written, for a book that writes braces
for some other reason.

Fenced and indented code is left alone, so a page showing what a macro looks
like still shows it. Elsewhere, a code span in a sentence included, a backslash
does the same for one occurrence: `\{{ version }}` prints itself.

### `grimoire-figure`

It writes the caption a picture already carries. An image standing alone in a
paragraph gets its title - or its alt text, if there is no title - written
underneath; an image inside a sentence, or on a line of a longer paragraph, is
part of it and is left alone. The caption takes the image's indentation, so both
stay in a list item.

```toml
[preprocessor.figure]
caption = "auto"   # or "title", or "alt"
html = false       # true writes a <figure> instead
```

`auto` prefers the title and falls back to the alt text, which is what a book
that writes both means by writing both:

```markdown
![A build, end to end](pipeline.png "How a book is built")
```

The caption is **Markdown** by default - an emphasised line under the picture -
because that is the form that reaches every edition: the site, the EPUB and the
printable book. `html = true` writes a `<figure>` with a `<figcaption>`, which
is better markup and **disappears from the PDF**: the printable build draws
pictures and text and skips a block of HTML it cannot read. A book with no
printable edition should turn it on; one with a PDF should not.

### `grimoire-emoji`

It turns `:rocket:` into the character it stands for, so a book can be written
in plain ASCII and still read the way its author meant.

```toml
[preprocessor.emoji]

[preprocessor.emoji.extra]
grimoire = "*"     # a book's own, which also redefines one of ours
```

The table is the shortcodes documentation actually uses - a status, a warning, a
direction, a piece of the toolchain - and a book adds its own with `extra`,
which wins over the built-in of the same name.

A colon is punctuation long before it is markup, so `10:30`, `3:2`,
`std::vector`, `https://example.com` and `Note: a thing` all keep their colons:
a name is replaced only when it is a whole shortcode with a boundary on each
side, and one the table does not know is left as written. Code is left alone,
fenced, indented or in a sentence, and a backslash prints a shortcode the table
knows: `\:rocket:`. A name in `extra` is of `a-z`, `0-9`, `_`, `+` and `-`.

**Check the printable book after turning this on.** It draws what its fonts
carry, and an emoji reaches the page as whatever `TRANSLITERATIONS` in
`src/pdfbook.j` says, or as a question mark if it says nothing - which is
exactly what `jennifer run scripts/check-print.j` reports.

### `grimoire-katex`

It typesets TeX maths as MathML while the book is built, with the
[`katex`](https://katex.org/) command line. Nothing reaches the reader but the
`<math>` element: no stylesheet, no fonts, no script. The syntax is GitHub's:

````markdown
Inline maths sits in the line: $`a^2 + b^2 = c^2`$.

```math
\sum_{i=1}^{n} i = \frac{n(n+1)}{2}
```
````

`$$...$$` and plain `$...$` are not maths, because a technical book is full of
`$HOME` and `$5`; neither is a `math` fence inside a block quote.

```toml
[preprocessor.katex]
inline = true                 # false: only math fences
macroFile = "tex/macros.tex"  # --macro-file, relative to the book's src
strict = false                # true: --strict, LaTeX-faithful
leqno = false                 # --leqno: equation numbers on the left
fleqn = false                 # --fleqn: display maths flush left
program = ""                  # katex's path, when it is not on PATH
jobs = 0                      # formulas typeset at a time; 0 is one per CPU
timeoutSec = 60               # seconds one run of `katex` may take, up to 86400; 0 is 60

[preprocessor.katex.macros]   # each passed as -m '\RR:\mathbb{R}'
'\RR' = '\mathbb{R}'
```

| Edition | |
| - | - |
| the site, the EPUB | the MathML; an EPUB chapter holding some is marked `properties="mathml"` |
| the printable book | the TeX source in monospace |
| the search index | nothing: maths is left out |

Every call is `katex -F mathml -e 1000 -s 100` (`-d` for display maths): a
runaway macro is an error rather than a hang, and no size above 100 em.
`--trust` is never passed, so `\href` and the other commands that write HTML are
refused. Each distinct formula is typeset once, so the book is the same at any
`--jobs`.

Needs `katex` (`npm install -g katex`, checked with 0.19.1) and the `mathml`
feature; a book with no maths runs no `katex`. `scripts/check-katex.sh` builds
`examples/katex` with the real `katex` and checks every edition.

### `grimoire-mermaid`

It draws a book's `mermaid` fences as pictures while the book is built: an SVG
for the site and the EPUB, a PNG for the printable book, and no reader's
browser runs JavaScript. A fence becomes a paragraph holding only the picture:

```markdown
![From Markdown to a book](_generated/mermaid/6b79d22118f154bc.svg)
```

The alt text is the diagram's `accTitle:`, or "Diagram". A file is named after
a hash of the diagram, the renderer and its version, and the settings that change
the picture, so the same diagram twice is drawn once and a rebuild writes the
same names. A fence inside a block quote stays code.

```toml
[preprocessor.mermaid]
renderer = "merman"   # or "mmdr"
program = ""          # the renderer's path, when it is not on PATH
theme = "neutral"     # handed to the renderer: neutral, default, dark, forest, ...
font = ""             # merman only: a font file; default the file fc-match names for DejaVu Sans
png = true            # false: SVG only, for a book without a PDF
scale = 2             # the PNG's size against the diagram's own, above 0 and at most 8
jobs = 0              # renders at a time; 0 is one per CPU
timeoutSec = 60       # seconds one run of the renderer may take, up to 86400; 0 is 60
```

At `scale = 2`, `[pdf] imageDpi = 192` prints the PNG at its own size. A diagram
over 256 KiB, or a rendered file over 16 MiB, throws `"limit"`. An SVG that holds
a script, a `<foreignObject>`, an event attribute or a link other than `http`,
`https`, `mailto` or a relative one is refused: the file is published beside the
book, and opening it would run what it holds.

Needs a renderer, [`merman-cli`](https://github.com/Latias94/merman) (checked
with 0.10.0; `fc-match` finds its default font) or
[`mmdr`](https://github.com/1jehuang/mermaid-rs-renderer) (checked with 0.3.1),
and the `files` feature; a book with no `mermaid` fence runs none.
`scripts/check-mermaid.sh` builds `examples/mermaid` with the real renderer and
checks every edition.

### `grimoire-sitemap`

The reference renderer. It writes `sitemap.xml` from the
outline, and a `robots.txt` pointing at it unless the output directory already
has one - a hand-written robots file is the author's, not a plugin's to replace.

The document is built as a tree and encoded by the `xml` library rather than
assembled as text: a published path can hold an ampersand, and one unescaped is
a document no crawler will read.

A book does not know where it is published, so `baseUrl` is required. Without it
the renderer writes nothing and says so, which surfaces as a build warning:

```
grimoire: sitemap: no baseUrl configured, nothing written
```

### `grimoire-epub`

It builds an EPUB from the same outline: a third edition beside the site and the
printable book, reflowable, for a reader that is not a browser.

```toml
[renderer.epub]
output = "book.epub"
cover = "assets/cover.png"      # optional
stylesheet = "assets/epub.css"  # optional; a default is built in
```

It takes the Markdown from the request rather than the built HTML, so what it
renders is what the book says. Links between chapters are rewritten to the files
inside the archive, fragments included, and headings carry the ids the site gives
them, so a link to `page.md#heading` lands on the heading. Pictures are carried
in, the ones a preprocessor generated included. Nothing has
to be installed: an EPUB is a zip of XHTML and two small XML files, and the
interpreter ships everything that takes - `doctree` writes the chapters
as the well-formed XML a content document has to be, and the `xml` library builds
the package and the navigation.

A chapter's own raw HTML is escaped rather than passed through, which is the one
place the EPUB differs from the site; [MathML](#mathml) is the exception, carried
in as it is. A hand-written `<div>` need only be valid
HTML5 to reach a page; an EPUB reader refuses a content document that is not
valid XML, so every chapter is parsed back before it goes into the archive and a
book that would produce one is a failed build rather than a file nothing opens.

The archive is written by hand rather than with `archive.pack`, because the
container format requires the `mimetype` entry to come first and be **stored**
rather than deflated, and there is no per-entry compression setting. The
identifier is derived from the title and the language, so a rebuild produces the
same bytes.

### `grimoire-feed`

It writes an RSS feed of what changed: one item per chapter, dated by the last
commit that touched it and titled by that commit's subject, newest first.

```toml
[renderer.feed]
baseUrl = "https://example.com/manual/"   # required
output = "feed.xml"
limit = 20
```

A book does not know where it is published, so `baseUrl` is required: without it
the feed would carry relative links, which a reader has nothing to resolve
against, and the renderer writes nothing and says so as a build warning.

The dates come from git for the same reason `grimoire-lastmod` uses it. A
chapter with no commit behind it is left out; it joins the feed the first time it
is committed.

A chapter title and a commit subject are somebody's prose, so the feed is built
as a tree and encoded rather than assembled as text - one ampersand against a
hand-written `<title>` is a feed no reader will parse.

Needs `git`, and a checkout rather than an export.

### `grimoire-linkcheck`

It fails the build on a dead cross-reference. A build reports a chapter whose
file is missing and a `#name` link that its own page does not answer, but not
a link to another page that goes nowhere: the page is written, it looks right,
and the link is dead until a reader finds it.

```toml
[renderer.linkcheck]
external = false   # true also checks http(s) links
```

It walks the built site, resolves every relative `href` and `src`, checks the
fragments too, and exits non-zero with the whole list rather than the first
finding:

```
grimoire: renderer linkcheck: 2 dead link(s):
site/index.html: missing.html -> no such file
site/index.html: two.html#nowhere -> no such anchor
```

**Code spans are cut out before anything is read.** A page that documents an
`href` puts the literal string in its own output, and a checker cannot tell that
from a link a reader can click. Without this the check fires on every page about
HTML, which is how a check ends up switched off.

`external` is the one thing in a Grimoire build that reaches the network. URLs
are checked once each, deduplicated across the site, HEAD first and GET second,
because a server refusing HEAD is common enough to be worth the second round
trip.

### `grimoire-redirects`

It writes meta-refresh stubs for pages that moved. A URL that was published once
is a promise, and a static host has no server to answer with a 301.

```toml
[renderer.redirects]
"old-start.html" = "index.html"
"guide/old-syntax.html" = "syntax.html"
```

Every key is an old path and every value a new one, both relative to the site
root. The target is written relative to the stub, so a book published under a
subdirectory keeps working; a value that is a full URL is used as written.

Three things are refused, each as a build warning rather than silently: a path
outside the site, a chapter of the book (the outline says which those are, and a
stub there would replace a page with a redirect away from itself), and any other
file already in place. Its own stubs carry a `generator` tag and are rewritten
without comment, which is what keeps a build that is not `--clean` quiet.

## Writing one

The request is a single JSON object: the argument of a module's `reply`, or a
program's stdin:

```json
{"api": 1, "kind": "preprocessor", "features": ["files", "mathml"],
 "book": {"title": "...", "description": "...", "authors": ["Ada"],
          "language": "en", "src": "docs", "out": "site",
          "generated": "/tmp/grimoire-content-123/_generated"},
 "plugin": {"name": "include", "settings": {"theme": "dark"},
            "files": "/tmp/grimoire-content-123/_generated/include"},
 "entries": [{"kind": "page", "title": "Introduction", "src": "index.md",
              "out": "index.html", "level": 0, "number": "1"}],
 "chapters": [{"src": "index.md", "content": "# Introduction\n..."}]}
```

`kind` is `"preprocessor"` or `"renderer"`, so one program can implement both
and tell which it is being asked for. A renderer gets the same request once the
site exists, with `book.out` holding the directory it was built into.

A preprocessor replies, as `reply`'s result or on stdout, with the chapters it
changed:

```json
{"api": 1, "chapters": [{"src": "index.md", "content": "# Introduction\n..."}]}
```

A renderer writes its own files and reports rather than rewrites:

```json
{"api": 1, "written": ["book.epub"], "warnings": ["no cover image"]}
```

Both lists are optional. `written` is printed with the build's other lines under
`--verbose`; `warnings` joins the build's own, each prefixed with the renderer's
name.

| | |
| - | - |
| `api` | the contract version, `1`. Refuse a request whose version you do not know, and Grimoire refuses a reply that does not claim its own |
| `entries` | the whole outline, parts and separators included, so a plugin can see where a chapter sits |
| `chapters` | every chapter the build resolved, in outline order |
| `features` | what this build offers on top of api 1: `"files"` and `"mathml"`, see below |
| `plugin.files` | a preprocessor's own directory for generated files, absolute and empty; a renderer gets none |
| `book.generated` | the directory that stands in for `book.src/_generated`, absolute, or `""` when no preprocessor ran |
| a preprocessor's reply | may be sparse: a chapter it does not mention is unchanged. Naming one the book does not have is an error |
| a renderer's reply | `written` and `warnings`, both optional; the files themselves are the renderer's to write |
| failure | a module throws: an `Error` of kind `"plugin"`, or a generic kind such as `"limit"`; a program exits non-zero. Either stops the build |

Two rules the contract cannot enforce. A plugin has to be **deterministic** -
the same request gives the same reply - because byte-identical output at any
`--jobs` is a promise Grimoire makes and a plugin is now part of it. And a
program should write nothing but the reply to stdout; diagnostics belong on
stderr, where a failing build will show them. A module writes nothing at all:
its stdout is the build's.

Adding or reordering chapters is not part of this version. Only the `chapters`
in a preprocessor's reply are read back, so a plugin changes what a chapter says,
never which chapters exist.

### Generated files

A preprocessor that makes pictures, or anything else a chapter links to, writes
them into `plugin.files`. Grimoire creates that directory, empty, before the
plugin runs, inside the scratch tree it builds the rewritten book in, and treats
every file there as if it lay under `book.src/_generated/NAME/`, where `NAME` is
the plugin's table name (`plugin.name`). A chapter links to one with the path it
would use for a file in the source:

```markdown
![Build flow](../_generated/diagrams/3f9c2a.svg)
```

from `guide/build.md`, or `_generated/diagrams/3f9c2a.svg` from a chapter at the
top. From there it is a picture like any other:

- the site gets a copy at the same path, `site/_generated/diagrams/3f9c2a.svg`;
- the EPUB carries it in, reading it from `book.generated`;
- the printable book draws it, or draws the PNG beside an SVG, see
  [images in print](configuration.md#pdf);
- `grimoire-linkcheck` sees it, because it checks the built site.

The directory is new on every build and goes with the scratch tree, so nothing
from an earlier build is left in it. A later preprocessor finds what an earlier
one wrote under `book.generated`, and a renderer is told the same directory.

`_generated` is reserved while any preprocessor is configured:

- a book whose `src` already has a `_generated` file or directory stops the
  build, and the fix is to rename it;
- `_generated` in the site belongs to the build. It is emptied and refilled on
  every build, so a picture a chapter no longer uses does not stay published,
  with or without `--clean`.

Name files after their content, a hash of what produced them, so a rebuild
writes the same names and `--jobs` cannot change them. A table name has to be
usable as a directory name.

### The plugin kit

A plugin written in Jennifer does not have to write any of the above itself.
The kit Grimoire's own plugins are built on is the
[`@jennifer/plugins`](https://github.com/jennifer-language/shared-plugins) deck.
It is not in the registry: a plugin takes it from its repository, and
`camcorder.lock` pins the commit.

```toml
[decks]
"@jennifer/plugins" = "^0.2.0"

[sources]
"@jennifer/plugins" = "https://git.jennifer-lang.dev/jennifer-language/shared-plugins.git"
```

```jennifer
import "@jennifer/plugins/pluginkit.j" as kit;

# What Grimoire calls in-process.
export func reply(request as string) as string {
    def req as json.Value init kit.request($request, "preprocessor");
    def replies as list of string;
    # ... kit.chapterReply(src, content) for each chapter it changed
    return kit.preprocessorReply($replies);
}

# What the launcher exits with: print reply(request), or report and return 1.
export func run(request as string) as int {
    return kit.run("grimoire-NAME", reply, $request);
}
```

Errors are `Error` values of kind `"plugin"`, or `"limit"` for a reached cap.
Bounded concurrent work is in a second module of the deck,
`@jennifer/plugins/pluginwork.j`.

| Function | |
| - | - |
| `api()`, `features()`, `filesSince()` | the contract version, the features this Grimoire offers, the version that added `files` |
| `requireFeature(req, name)` | refuse a request without a feature, naming the Grimoire version that added it |
| `request(text, kind)` | decode a request and refuse an empty one, another api or the other kind, and for a preprocessor one whose chapters or `book.src` are missing or of another type |
| `bookText(req, key)`, `bookAuthors(req)` | the book's `title`, `description` or `language`, "" when left out; its authors |
| `run(name, reply, request)` | the launcher's entry point: print `reply(request)` and return 0, or report what it threw and return 1 |
| `report(name, message)` | print `name: message` on stderr and return 1 |
| `hasFeature(req, name)`, `requireFiles(req)` | whether a feature is offered; `plugin.files`, refusing a Grimoire before 0.5.0 |
| `chapterReply(src, content)`, `preprocessorReply(chapters)`, `rendererReply(written, warnings)` | the replies |
| `fail(message)`, `failAt(kind, chapter, line, message)`, `limit(message)` | throw; `failAt` starts the message `chapter:line: ` and fills `file` and `line` |
| `settingText`, `settingBool`, `settingInt`, `settingNumber`, `settingTexts` `(req, key, fallback)` | a typed setting, refusing a value of another type |
| `settingTable(req, key)` | the keys of a table setting, refusing a value that is no table |
| `hasSetting(req, key)`, `settingKeys(req)`, `checkSettings(req, known)` | whether a key is set; the plugin's keys; refuse an unknown one. Grimoire's `command` and `args` are allowed and never listed |
| `reservedKeys()`, `pointerKey(key)` | Grimoire's own keys; a key escaped for a JSON pointer |
| `blocksIn(content)` | what every line is, as `Blocks`: `kinds` (`text`, `heading`, `fence`, `code`, `html`, `definition`, `rule`, or "" for a blank line), `starts` (the first line of its block, -1 for a blank one), `fences`, and `labels`, the link labels the chapter defines |
| `blockEnd(blocks, first)`, `labelKey(label)` | the line after a block's last; a link label as `labels` holds it |
| `fencesIn(content)` | every fenced code block as a `Fence`: `first`, `last`, `closed`, `mark`, `size`, `width`, `indent`, `info`, `body`, `lead`, `quoted` |
| `fencedLines(content)` | per line, whether it is code, fenced or indented: the lines a rewrite leaves alone |
| `codeSpans(text)`, `withoutCodeSpans(lines, blocks)`, `blanked(text)` | the inline code spans of a paragraph; a chapter's lines with every span overwritten by `~`, their length kept; one text overwritten |
| `openerOf(line)`, `closes(line, open)`, `languageOf(info)`, `chomp(line)` | the pieces: CommonMark openers and closers, the info string's first word, a line without its `\r` |
| `generatedName()`, `generatedLink(chapter, plugin, file)` | `_generated`; a chapter-relative link to a generated file |
| `contentName(parts, digits)` | a hex name from the sha256 of the parts |
| `runProgram(argv, input)`, `runWithin(argv, input, seconds)`, `settingTimeout(req)`, `firstLine(text)`, `missingProgram(program, why, install, setting)`, `onPath(command)` | run a program as a `Ran` whose `message` is its first error line; past the deadline, 60 seconds or the one given, it is killed with its children and `"timeout"` thrown; the `timeoutSec` setting; the message for one that is not installed |
| `pluginwork.work(jobs, worker, context, items)` | in `pluginwork.j`: call `worker(context, item)` for every item, up to `jobs` at a time; results in item order, and the first failure in item order thrown again |

Fences follow CommonMark, in list items, block quotes, definitions and footnotes
too: three or more backticks or tildes, up to three columns in, closed by at
least as many of the same character with nothing after them, a shorter fence
inside a longer one being content, and an unclosed fence running to the end of
its container or the chapter. What replaces a fence starts with its `lead` (the
marker of a list item the fence opens) on the first line and with its `indent` on
the others. A fence in a block quote is `quoted`; the plugins here leave it as
code.

### MathML

A preprocessor that typesets maths writes MathML into the chapter: a `<math>`
element in the MathML namespace, as an HTML block for display maths and inline in
a paragraph for inline maths. Write the opening tag of a display element alone on
its line, which is what makes Markdown read an HTML block, and put the rest of
the element on the next line. In inline maths, write the characters Markdown
would still read between the tags (`*`, `_`, `` ` ``, `[`, `]`, `\`) as numeric
entities, `&#42;` and so on, so `a*b*c` is not emphasis.

MathML is not raw HTML to Grimoire. An element is taken as MathML when it is
well-formed XML with no comment, CDATA section or processing instruction, and
every element and attribute in it is on an allow-list of presentation MathML:

| | |
| - | - |
| elements | `math`, `semantics`, `annotation`, `merror`, `mfrac`, `mi`, `mmultiscripts`, `mn`, `mo`, `mover`, `mpadded`, `mphantom`, `mprescripts`, `mroot`, `mrow`, `ms`, `mspace`, `msqrt`, `mstyle`, `msub`, `msubsup`, `msup`, `mtable`, `mtd`, `mtext`, `mtr`, `mlabeledtr`, `munder`, `munderover`, `menclose`, `none`, all in the MathML namespace and unprefixed |
| text alone | `mi`, `mn`, `mo`, `ms`, `mtext` and `annotation` hold no element: a browser reads what is inside the first five as HTML |
| attributes | presentation and layout only (`mathvariant`, `mathcolor`, `display`, `stretchy`, `columnalign`, `encoding`, ...); no event handler, `href`, `src`, `style`, `srcdoc`, or any attribute in another namespace |
| not accepted | `annotation-xml`, `maction`, `mglyph`, and anything not listed |

Such an element goes through whatever `[html] rawHtml` says, inside list items
too, and anything else is treated as raw HTML.

| Edition | What MathML becomes |
| - | - |
| the site | the element, drawn by the browser in the text's own colour |
| the EPUB | the element, and the chapter is marked `properties="mathml"` in the package, as EPUB 3 asks |
| the printable book | the TeX source from `<annotation encoding="application/x-tex">` in monospace: in the line for inline maths, centred on its own lines for display maths |
| the search index | nothing: an element's text is single letters and operators nobody searches for, and a heading's anchor and contents entry leave it out too |

The request offers `mathml` in `features` from Grimoire 0.5.0; a plugin that
writes MathML checks for it and refuses an older Grimoire, which would print the
markup as text in the EPUB and drop it from the printable book.

## Versions

The request carries `"api": 1`. Read it and refuse a number you do not know
rather than guessing at a shape; Grimoire refuses a reply that does not claim the
same number. It changes when the request or the reply changes shape, not when
Grimoire does, so a plugin that works with api 1 keeps working until that number
moves.

What only adds to the request is a **feature** instead, listed in `features`,
and the number stays. A plugin that does not know a feature ignores it. One that
needs it checks the list and refuses a request without it, naming the Grimoire
version it needs, because an older Grimoire sends neither the list nor the
fields behind it:

| Feature | Since | Adds |
| - | - | - |
| `files` | 0.5.0 | `plugin.files` for a preprocessor and `book.generated` for both kinds; files under `_generated/` reach every edition |
| `mathml` | 0.5.0 | a `<math>` element a chapter holds reaches every edition, see [MathML](#mathml) |

## Publishing one

Anything that reads stdin and writes stdout will do, in any language, and a
checkout plus a path in `grimoire.toml` is a complete way to ship one.

A Jennifer plugin is a module and a launcher beside it, which serves both
modes: a book loads the module with `module = "path/NAME.j"`, and any other
host runs the launcher. Write it that way from the start: `jennifer test`
splices a `NAME_test.j` into the `NAME.j` it names, so a plugin written as one
script cannot be tested at all. The module exports `reply(request) as string`,
which throws on failure, and `run(request) as int` for the launcher; it never
calls `exit` or prints, because inside Grimoire, as inside the test runner, the
process and its stdout are not its own. Its header names any capability it
needs (`# pragma-jennifer-capability: exec`), so `jennifer-tiny` refuses it by
name.

```
bin/grimoire-NAME     the launcher: read stdin, import the module, exit run(stdin)
src/NAME.j            the module: reply(request), and run(request) for the launcher
src/NAME_test.j       the white-box overlay
deck.toml             the manifest, if you publish it with jvc
```

A plugin built on the [plugin kit](#the-plugin-kit) declares
`@jennifer/plugins` in `deck.toml`; `jvc install` vendors it into `vendor/`.

That layout is also a Jennifer **app**, which is how
[jvc](https://github.com/jennifer-language/jvc) installs a program: an unscoped
`name` in `deck.toml` and `bin` pointing at the launcher.

```sh
jvc app install https://github.com/you/grimoire-NAME             # onto PATH
jvc app install https://github.com/you/grimoire-NAME --scope project  # beside one book
```

The command an install leaves behind is the package name, and that is the name
Grimoire looks for when a book writes `[preprocessor.NAME]` with no `command`.
Name a preprocessor `grimoire-NAME` or `cantrip-NAME`: each tool tries its own
prefix first and the other's second, so either name works in both.
Renaming the package renames the command and breaks that. An app is installed
from its repository rather than from the registry, which indexes decks - trees of
modules that are vendored and imported, never run.

Give the repository the `grimoire-plugin` topic, so it shows up with the
[other plugins written by users](https://github.com/topics/grimoire-plugin).

Ship it with a README showing the `grimoire.toml` table that enables it and any
keys of its own, the api version it speaks, a licence, and a note if it needs
anything at build time that a build otherwise does not: network access, a binary
like `dot` or `pandoc`, a font. That last one matters more than it sounds.
Grimoire fetches nothing while it builds, and a book that adds a plugin changes
that promise for itself. A `NEEDS` file beside the launcher, one command per
line, says the same thing to the container image, which checks it and warns.

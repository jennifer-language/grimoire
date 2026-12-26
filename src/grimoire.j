# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * Grimoire - build a documentation website, and a printable PDF, from a
 * directory of Markdown files.
 *
 * Point it at a directory of Markdown. If that directory holds a `SUMMARY.md`
 * it is used as the book outline, in the mdBook shape; if it does not, the
 * outline is derived from the directory tree, the way MkDocs does. The output is
 * a self-contained static site - themed, searchable, and with a colour-mode
 * selector - that works served from a web root, served from a subdirectory, or
 * opened straight off the disk.
 *
 *   grimoire build --src docs --out site
 *   grimoire build --pdf
 *   grimoire serve
 *   grimoire themes
 *
 * @module grimoire
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use io;
use fs;
use path;
use time;
use convert;
use strings;
use regex;

import "args.j" as args;
import "./config.j" as config;
import "./summary.j" as summary;
import "./build.j" as build;
import "./plugin.j" as plugin;
import "./theme.j" as theme;
import "./locale.j" as locale;
import "./serve.j" as serve;
import "./watch.j" as watch;
import "./version.j" as version;

def const DEFAULT_CONFIG as string init "grimoire.toml";
def const DEFAULT_ADDR as string init "127.0.0.1:8080";

# --- command-line surface -------------------------------------------

# commonFlags are the four overrides every build-shaped command accepts, so
# `build`, `pdf`, and `serve` all take the same source and output arguments.
func commonFlags(p as args.Parser) {
    def out as args.Parser init $p;
    $out = args.flag($out, "config", "c", DEFAULT_CONFIG, "path to grimoire.toml");
    $out = args.flag($out, "src", "s", "", "source directory (overrides the config)");
    $out = args.flag($out, "out", "o", "", "output directory (overrides the config)");
    $out = args.boolFlag($out, "verbose", "v", "report each chapter as it is rendered");
    return $out;
}

# The interface language, on the two commands that render a site. Not on `pdf`:
# the printed book has no chrome to translate.
func uiLanguageFlag(p as args.Parser) {
    return args.flag(
        $p,
        "ui-language",
        "L",
        "",
        "language for Grimoire's own strings (overrides the config)");
}

# Where the two navigation columns go, on the same two commands. Trying an
# arrangement is exactly what `serve --watch` is for, so it takes them as well.
func columnFlags(p as args.Parser) {
    def out as args.Parser init $p;
    $out = args.flag($out, "nav", "", "", "book contents column: left, right, or off");
    $out = args.flag($out, "toc", "", "", "on-this-page column: left, right, or off");
    return $out;
}

# Emptying the output directory first, on the two commands that write one.
#
# Both directions, unlike the one-way boolean flags around them: this setting has
# a reasonable answer either way, so a book that turns it on in `grimoire.toml`
# still needs a way to say "not this time" - and that way had better not be
# editing the file.
func cleanFlags(p as args.Parser) {
    def out as args.Parser init $p;
    $out = args.boolFlag($out, "clean", "", "empty the output directory first");
    $out = args.boolFlag($out, "no-clean", "", "keep what is already in the output directory");
    return $out;
}

# Where the title in the top bar links, on the two commands that render a site.
# Book identity rather than a per-run choice, like `repoUrl` and `logo` beside it
# - but it is also the setting whose effect you most want to see before writing
# it down, which is what a flag is for. `--title-url ""` puts it back to the
# book's own landing page.
func titleUrlFlag(p as args.Parser) {
    return args.flag($p, "title-url", "", "", "where the title in the top bar links");
}

# Whether a hand-written HTML block in the Markdown reaches the page as written.
# On by default; both directions for the same reason `--clean` has both, and
# because the interesting case - a book assembled from Markdown its author did
# not write - is usually one run rather than a setting.
func rawHtmlFlags(p as args.Parser) {
    def out as args.Parser init $p;
    $out = args.boolFlag($out, "raw-html", "", "emit hand-written HTML blocks as written");
    $out = args.boolFlag($out, "no-raw-html", "", "escape hand-written HTML blocks");
    return $out;
}

# The dpi a picture is drawn at in the printable book, on the two commands that
# render one. A book that settles on a value puts it in `grimoire.toml`; the flag
# is for the run that is checking how a diagram lands on the page, which is a
# thing to try three times in a row rather than to edit a file for.
func imageDpiFlag(p as args.Parser) {
    return args.intFlag(
        $p,
        "image-dpi",
        "",
        0,
        "dpi a picture is drawn at in the PDF (0 = as configured)");
}

func buildParser() {
    def p as args.Parser init commonFlags(args.parser("grimoire build", "Build the site"));
    $p = args.flag($p, "theme", "t", "", "theme name (overrides the config)");
    $p = args.flag($p, "mode", "m", "", "default colour mode: auto, light, or dark");
    $p = columnFlags($p);
    $p = cleanFlags($p);
    $p = rawHtmlFlags($p);
    $p = titleUrlFlag($p);
    $p = args.boolFlag($p, "pdf", "", "also render the book to PDF");
    $p = imageDpiFlag($p);
    $p = args.boolFlag($p, "no-search", "", "skip the search index");
    $p = args.intFlag($p, "jobs", "j", 0, "chapters to render in parallel (0 = one per CPU)");
    $p = args.boolFlag($p, "quiet", "q", "print nothing on success");
    return uiLanguageFlag($p);
}

func pdfParser() {
    def p as args.Parser init commonFlags(args.parser(
        "grimoire pdf",
        "Render the book to PDF only"));
    $p = args.flag($p, "output", "", "", "PDF path, relative to the output directory");
    $p = args.flag($p, "paper", "", "", "page size: a4 or letter");
    return imageDpiFlag($p);
}

func serveParser() {
    def p as args.Parser init commonFlags(args.parser(
        "grimoire serve",
        "Build, then serve the site"));
    $p = args.flag($p, "addr", "a", DEFAULT_ADDR, "address to listen on");
    $p = args.boolFlag($p, "no-build", "", "serve what is already in the output directory");
    $p = args.boolFlag($p, "watch", "w", "rebuild whenever a source file changes");
    $p = args.boolFlag($p, "no-reload", "", "with --watch, do not reload the browser");
    $p = columnFlags($p);
    # Only the build `serve` does on the way in prunes; a watch rebuild never
    # does, or the directory being served would empty itself on every save.
    $p = cleanFlags($p);
    $p = rawHtmlFlags($p);
    $p = titleUrlFlag($p);
    return uiLanguageFlag($p);
}

func initParser() {
    def p as args.Parser init args.parser("grimoire init", "Write a starter book into a directory");
    $p = args.positionalOpt($p, "dir", ".", "directory to initialise (default: the current one)");
    return $p;
}

# `plugins` takes the config file and nothing else: it reports what a build would
# run, so a flag that changed the build would make it report something else.
func pluginsParser() {
    def p as args.Parser init args.parser(
        "grimoire plugins",
        "List the plugins this book runs, and where each one comes from");
    return args.flag($p, "config", "c", DEFAULT_CONFIG, "path to grimoire.toml");
}

func parser() {
    def p as args.Parser init args.parser(
        "grimoire",
        "Build a documentation site and a PDF from a directory of Markdown files");
    $p = args.version($p, version.line());
    $p = args.command($p, "build", "Build the site", buildParser());
    $p = args.command($p, "pdf", "Render the book to PDF only", pdfParser());
    $p = args.command($p, "serve", "Build, then serve the site over HTTP", serveParser());
    $p = args.command(
        $p,
        "themes",
        "List the built-in themes",
        args.parser("grimoire themes", "List the built-in themes"));
    $p = args.command($p, "plugins", "List the plugins this book runs", pluginsParser());
    $p = args.command($p, "init", "Write a starter book into a directory", initParser());
    return $p;
}

# --- configuration --------------------------------------------------

# warn reports a problem that does not stop the build: a renderer's own
# warning, a plugin from outside the book.
func warn(message as string) {
    io.eprintf("grimoire: %s\n", $message);
}

# refuseFlag stops the command over a flag value it cannot use, as the
# configuration file does over a key: kind "config", naming the flag.
func refuseFlag(name as string, message as string) {
    throw Error{kind: "config", message: "--" + $name + ": " + $message, file: "", line: 0, col: 0};
}

# position reads one of the two column-placement flags.
func position(r as args.Result, name as string) as string {
    def value as string init args.asString($r, $name);
    if (not config.validPosition($value)) {
        refuseFlag($name, "no such position " + $value + " (left, right, or off)");
    }
    return $value;
}

# configure loads the config file named on the command line and layers the
# command-line overrides on top, so a flag always wins over a file.
func configure(r as args.Result, appDir as string) {
    def c as config.Config init config.load(args.asString($r, "config"));
    # Remembered so the asset pass can leave it out of the site: with `src = "."`
    # the manifest sits inside the source tree, and Grimoire's input is not part
    # of the book.
    $c.configFile = args.asString($r, "config");
    # Where Grimoire itself is installed, so the build can find the assets it
    # ships (the Jennifer highlight.js grammar). The launcher works it out from
    # its own path and hands it down, rather than anything here reading the
    # working directory - `grimoire` has to run correctly from anywhere.
    $c.appDir = $appDir;
    if (args.has($r, "src")) {
        $c.srcDir = args.asString($r, "src");
    }
    if (args.has($r, "out")) {
        $c.outDir = args.asString($r, "out");
    }
    # A theme file named in grimoire.toml is relative to that file, so a book
    # builds the same from any directory; one named on the command line is
    # relative to where the command runs, as any path argument is.
    if (theme.isFile($c.theme) and not path.isAbs($c.theme) and $c.configFile != "") {
        $c.theme = path.join(path.dir($c.configFile), $c.theme);
    }
    if (args.has($r, "theme")) {
        $c.theme = args.asString($r, "theme");
    }
    if (args.has($r, "mode")) {
        $c.defaultMode = args.asString($r, "mode");
        if (not config.validMode($c.defaultMode)) {
            refuseFlag("mode", "no such mode " + $c.defaultMode + " (auto, light, or dark)");
        }
    }
    if (args.has($r, "nav")) {
        $c.navPosition = position($r, "nav");
    }
    if (args.has($r, "toc")) {
        $c.tocPosition = position($r, "toc");
    }
    if (args.has($r, "output")) {
        $c.pdfOutput = args.asString($r, "output");
        if (strings.trim($c.pdfOutput) == "") {
            refuseFlag("output", "must not be empty");
        }
    }
    if (args.has($r, "paper")) {
        $c.pdfPaper = args.asString($r, "paper");
        if (not config.validPaper($c.pdfPaper)) {
            refuseFlag("paper", "no such paper size " + $c.pdfPaper + " (a4 or letter)");
        }
    }
    # 0, the flag's default, keeps what the configuration says.
    if (args.has($r, "image-dpi")) {
        def dpi as int init args.asInt($r, "image-dpi");
        if ($dpi < 0 or $dpi > config.maxDpi()) {
            refuseFlag(
                "image-dpi",
                "must be 1 to " + convert.toString(config.maxDpi()) + " (0 keeps the configured" +
                    " value), not " + convert.toString($dpi));
        }
        if ($dpi > 0) {
            $c.pdfImageDpi = $dpi;
        }
    }
    if (args.has($r, "pdf")) {
        $c.pdf = true;
    }
    # `--no-clean` wins over `--clean`, which is the safe way round: the two
    # together are a mistake, and the reading that deletes nothing is the one to
    # take when it is not clear which was meant.
    if (args.has($r, "clean")) {
        $c.clean = true;
    }
    if (args.has($r, "no-clean")) {
        $c.clean = false;
    }
    # Same rule as the pair above: the two together are a mistake, and the
    # reading that escapes is the one to take when it is not clear which was
    # meant. Escaping shows the markup; the other way runs it.
    # Taken verbatim, empty included: `--title-url ""` is how a run puts the link
    # back to the book's own landing page when the file says otherwise.
    if (args.has($r, "title-url")) {
        $c.titleUrl = args.asString($r, "title-url");
    }
    if (args.has($r, "raw-html")) {
        $c.rawHtml = true;
    }
    if (args.has($r, "no-raw-html")) {
        $c.rawHtml = false;
    }
    if (args.has($r, "no-search")) {
        $c.search = false;
    }
    if (args.has($r, "jobs")) {
        $c.jobs = args.asInt($r, "jobs");
        if ($c.jobs < 0) {
            refuseFlag("jobs", "must be 0 (one per CPU) or more, not " + convert.toString($c.jobs));
        }
    }
    if (args.has($r, "ui-language")) {
        $c.uiLanguage = args.asString($r, "ui-language");
    }
    if (args.has($r, "verbose")) {
        $c.verbose = true;
    }
    # Grimoire's own strings are library state rather than a value threaded
    # through the renderer, so they are selected here, at the one point where the
    # configuration is finished and nothing has rendered yet. Every worker that
    # spawns later shares the choice.
    locale.install($c.uiLanguage);
    return $c;
}

# checkTheme stops the command over a theme it cannot draw, before anything is
# rendered: a theme file is read now, so a broken one is reported with the file
# and the problem, and a name that is no shipped theme is refused rather than
# drawn as another.
func checkTheme(c as config.Config) {
    if (theme.isFile($c.theme)) {
        theme.resolve($c.theme);
        return;
    }
    if (not theme.has($c.theme)) {
        throw Error{
            kind: "config",
            message: "html.theme: no theme named " + $c.theme + " (see: grimoire themes)",
            file: "",
            line: 0,
            col: 0
        };
    }
}

# checkLanguage stops the command when Grimoire has no strings of its own in the
# interface language. That follows `book.language` unless `html.uiLanguage` or
# `--ui-language` sets it, so a book in a language without a catalog says which
# one its furniture is to be in rather than getting English it did not ask for.
func checkLanguage(c as config.Config) {
    if (not locale.has($c.uiLanguage)) {
        throw Error{
            kind: "config",
            message: "no interface strings for " + $c.uiLanguage + " (have: " +
                strings.join(locale.names(), ", ") + "); set html.uiLanguage to one of them",
            file: "",
            line: 0,
            col: 0
        };
    }
}

func reportWarnings(report as build.Report) {
    for (def note in $report.warnings) {
        warn($note);
    }
}

# The same courtesy `build.j` extends to its progress lines, for the one count
# this module formats itself: a summary that says "1 entries" reads as a bug.
func entryCount(n as int) {
    if ($n == 1) {
        return "1 entry";
    }
    return convert.toString($n) + " entries";
}

func humanBytes(n as int) {
    if ($n < 1024) {
        return convert.toString($n) + " B";
    }
    if ($n < 1024 * 1024) {
        return convert.toString($n // 1024) + " KiB";
    }
    # One decimal at this scale: a 1.9 MiB PDF reported as "1 MiB" reads as a bug.
    def tenths as int init ($n * 10) // (1024 * 1024);
    return convert.toString($tenths // 10) + "." + convert.toString($tenths % 10) + " MiB";
}

# --- commands -------------------------------------------------------

func runBuild(r as args.Result, appDir as string) {
    def c as config.Config init configure($r, $appDir);
    checkTheme($c);
    checkLanguage($c);
    def started as time.Time init time.now();
    def report as build.Report init build.run($c);
    def elapsed as int init time.milliseconds(time.sub(time.now(), $started));
    reportWarnings($report);
    if (args.has($r, "quiet")) {
        return 0;
    }
    io.printf(
        "built %d pages into %s/ (%s, %d assets) in %d ms\n",
        $report.pages,
        $c.outDir,
        humanBytes($report.written),
        $report.assets,
        $elapsed);
    # Said out loud whenever anything was deleted, and not only under --verbose:
    # this is the one thing a build does that cannot be undone by running it
    # again, so it belongs in the summary a reader actually sees.
    if ($report.pruned > 0) {
        io.printf("  pruned: %s from %s/ before building\n", entryCount($report.pruned), $c.outDir);
    }
    if ($c.search) {
        io.printf("  search index: %d sections\n", $report.records);
    }
    if ($report.pdfBytes > 0) {
        io.printf(
            "  pdf: %s (%s)\n",
            path.join($c.outDir, $c.pdfOutput),
            humanBytes($report.pdfBytes));
    }
    return 0;
}

func runPdf(r as args.Result, appDir as string) {
    def c as config.Config init configure($r, $appDir);
    if (not fs.isDir($c.srcDir)) {
        warn("source directory not found: " + $c.srcDir);
        return 1;
    }
    def started as time.Time init time.now();
    def entries as list of summary.Entry init build.outline($c);
    def size as int init build.writePdf($c, $entries);
    def elapsed as int init time.milliseconds(time.sub(time.now(), $started));
    io.printf(
        "rendered %s (%s) in %d ms\n",
        path.join($c.outDir, $c.pdfOutput),
        humanBytes($size),
        $elapsed);
    return 0;
}

func runServe(r as args.Result, appDir as string) {
    def c as config.Config init configure($r, $appDir);
    if (not args.has($r, "no-build")) {
        checkTheme($c);
        checkLanguage($c);
        def report as build.Report init build.run($c);
        reportWarnings($report);
        io.printf("built %d pages into %s/\n", $report.pages, $c.outDir);
    }
    if (not fs.isDir($c.outDir)) {
        warn("nothing to serve: " + $c.outDir + " does not exist");
        return 1;
    }
    # Reloading the browser is the other half of watching, and is off without it:
    # there is nothing to reload for when nothing is rebuilding.
    def live as bool init args.has($r, "watch") and not args.has($r, "no-reload");
    if (args.has($r, "watch")) {
        io.printf("%s\n", watch.notice($c, $live));
        return watch.run($c, args.asString($r, "config"), args.asString($r, "addr"), $live);
    }
    return serve.run($c.outDir, args.asString($r, "addr"), $live);
}

# runPlugins answers "what does this book execute", without building anything.
#
# A plugin runs with the permissions of whoever starts the build, and nothing
# about a table name says which program answers to it - a bare name is looked for
# beside Grimoire and then on `PATH`, and a `command` with a separator is a path.
# This is the step before building somebody else's book.
func runPlugins(r as args.Result, appDir as string) {
    def c as config.Config init config.load(args.asString($r, "config"));
    $c.appDir = $appDir;
    def found as list of plugin.Resolved init plugin.plan($c);
    if (len($found) == 0) {
        io.printf(
            "No plugins configured. A book names the ones it wants in %s:\n\n",
            args.asString($r, "config"));
        io.printf("  [preprocessor.include]\n  [renderer.sitemap]\n");
        return 0;
    }
    io.printf("Plugins this book runs, from %s:\n\n", args.asString($r, "config"));
    for (def line in plugin.listing($found)) {
        io.printf("  %s\n", $line);
    }
    io.printf("\nEach one runs with your permissions and can do anything you can.\n");
    io.printf("Nothing is discovered: every plugin above is named in the file.\n");
    return 0;
}

func runThemes() {
    io.printf("Built-in themes (set html.theme in grimoire.toml):\n\n");
    for (def line in theme.catalog()) {
        io.printf("  %s\n", $line);
    }
    io.printf("\nEvery theme ships both a light and a dark palette; readers pick with the\n");
    io.printf("selector in the top bar, which defaults to following the system setting.\n");
    io.printf("\nA book can use its own theme instead: set html.theme to a .toml theme file.\n");
    io.printf("Every theme, with screenshots and its contrast: %s\n", theme.SITE);
    return 0;
}

# The starter book `init` writes. A raw string throughout: the TOML holds braces
# and the edit-URL template holds a placeholder, neither of which should be read
# as a Jennifer interpolation slot.
def const STARTER_CONFIG as string init '# Grimoire book configuration.
# Every key is optional - delete what you do not need.

[book]
title = "My Book"
description = "What this book is about."
authors = ["Your Name"]
# What introduces those names in the page footer and on the PDF cover.
# "" prints them alone.
authorsLabel = "Written by"
language = "en"
src = "docs"

[build]
out = "site"
# Empty the output directory before building, so a chapter deleted from the book
# stops being published. Off by default, because an output directory can also
# hold files this tool never wrote. Top-level dotfiles are kept either way.
clean = false

[html]
# Any of the built-in themes (`grimoire themes` lists them), or a
# theme file of your own: theme = "theme/house.toml".
theme = "grimoire"
# The colour mode a first-time reader gets: auto, light, or dark.
mode = "auto"
# Where the two navigation columns go. navPosition is the book outline,
# tocPosition the headings of the page being read. Each takes left, right, or
# off; off leaves that column out of the pages entirely.
navPosition = "left"
tocPosition = "right"
# A hand-written HTML block in the Markdown reaches the page as written. Turn it
# off for a book assembled from Markdown you did not write - a generated
# reference, contributed chapters - and those blocks are escaped and shown
# instead. Everything else on a page is escaped either way.
rawHtml = true
tocDepth = 3
sectionNumbers = true
# The footer is emitted verbatim, so it may carry HTML.
footer = "Rendered with <a href=\"https://grimoire.jennifer-lang.dev/\">Grimoire</a>"
# Where the title in the top bar links. Unset, it goes to this book. Point it at
# the site this book belongs to and the title becomes the way back out. Absolute
# or root-relative: it is not rewritten per page.
# titleUrl = "https://example.com/"
# repoUrl = "https://example.com/my/book"
# repoLabel = "Source"
# editUrl = "https://example.com/my/book/edit/main/docs/{path}"
# An SVG is inlined into the mark beside the title, so it follows the colour
# mode; any other image is referenced. The path is relative to `src`.
# logo = "logo.svg"
# Give each page a `keywords` meta tag, worked out from its own title, headings,
# and code spans.
keywords = true
# Words the keyword pass should ignore on top of the list for the language this
# book is written in - whatever is furniture in the subject it covers.
# keywordStopwords = ["def", "init", "return"]

[highlight]
# Syntax highlighting for code blocks. This is the master switch, and on its own
# it is the built-in highlighter: Jennifer blocks are coloured while the site is
# built, with no JavaScript and nothing fetched. Off by default.
enabled = false

[highlightjs]
# Additionally load highlight.js from a CDN, which is what colours the languages
# the built-in highlighter does not know. This is the only setting that makes a
# built site depend on a third party, and it does nothing unless [highlight]
# above is also enabled. Everything else here describes that CDN layer.
enabled = false
cdn = "https://cdnjs.cloudflare.com/ajax/libs/highlight.js/11.11.1"
style = "github"
styleDark = "github-dark"
languages = ["bash", "go", "json", "yaml", "xml", "ini"]

[search]
enabled = true
bodyChars = 1200

# Two files for a reader that is a program rather than a person: llms.txt at the
# site root, and the search index as JSON beside its JavaScript twin. Static
# files, written at build time - there is nothing to run and nothing to serve.
[agents]
enabled = true

# A plugin run over the book before it renders, and one run over the site after
# it. Named here; the ones that ship with Grimoire are found by name, a module
# of your own is named with module = "tools/NAME.j", and a program with
# command = "./tools/NAME". Nothing runs that is not listed.
# [preprocessor.include]
# [renderer.sitemap]

[pdf]
enabled = false
output = "my-book.pdf"
paper = "a4"
bookmarkLevel = 3
# Print "page/total" at the outside edge of every page footer.
pageNumbers = false
# The other side of that footer: {version} is the git tag, {commit} the short
# commit id when there is no tag. "" leaves that side empty.
# footerLeft = "My Book {version} {commit}"
# Open the book with a title page. Off starts it at the first chapter.
titlePage = true
# Chapters to leave out of the PDF; the site still carries them. A path relative
# to `src`, or a directory with a trailing slash.
# exclude = ["api/", "technical/coverage.md"]
';

def const STARTER_SUMMARY as string init '# Summary

[Introduction](index.md)

# Getting started

- [Installation](getting-started/installation.md)
- [First steps](getting-started/first-steps.md)
';

def const STARTER_INDEX as string init '# Introduction

Welcome. This book was scaffolded by `grimoire init`.

Write your chapters as Markdown files under `docs/`, list them in
`docs/SUMMARY.md`, and run:

```sh
grimoire build
```

Delete `SUMMARY.md` if you would rather have the outline derived from the
directory tree.
';

def const STARTER_INSTALL as string init '# Installation

Describe how to install the thing this book is about.

```sh
# an example command
echo hello
```
';

def const STARTER_FIRST as string init '# First steps

Walk the reader through their first success.

> Tip: headings become anchors, entries in the on-this-page column,
> and records in the search index - so write them as the questions a reader
> would ask.
';

# writeIfAbsent never clobbers: `init` on an existing directory fills the gaps
# and leaves everything already written alone.
func writeIfAbsent(target as string, body as string) {
    if (fs.exists($target)) {
        io.printf("  kept    %s\n", $target);
        return false;
    }
    def dir as string init path.dir($target);
    if ($dir != "" and $dir != ".") {
        fs.mkdirAll($dir);
    }
    fs.writeString($target, $body);
    io.printf("  wrote   %s\n", $target);
    return true;
}

# shellWord quotes a path for a command line a reader will paste, when it holds
# anything a shell would read as more than one word.
func shellWord(text as string) as string {
    if (regex.matches('^[A-Za-z0-9_./@%+=:,-]+$', $text)) {
        return $text;
    }
    return "'" + strings.replace($text, "'", "'\\''") + "'";
}

# nextSteps is the line `init` ends with: the commands that build and preview
# the new book, starting from the directory `init` ran in.
func nextSteps(dir as string) as string {
    if (path.clean($dir) == ".") {
        return "next: grimoire build && grimoire serve";
    }
    return "next: cd " + shellWord($dir) + " && grimoire build && grimoire serve";
}

func runInit(r as args.Result) {
    def dir as string init args.asString($r, "dir");
    fs.mkdirAll($dir);
    io.printf("initialising a Grimoire book in %s/\n", $dir);
    writeIfAbsent(path.join($dir, DEFAULT_CONFIG), STARTER_CONFIG);
    writeIfAbsent(path.join($dir, "docs/SUMMARY.md"), STARTER_SUMMARY);
    writeIfAbsent(path.join($dir, "docs/index.md"), STARTER_INDEX);
    writeIfAbsent(path.join($dir, "docs/getting-started/installation.md"), STARTER_INSTALL);
    writeIfAbsent(path.join($dir, "docs/getting-started/first-steps.md"), STARTER_FIRST);
    io.printf("\n%s\n", nextSteps($dir));
    return 0;
}

# --- entry ----------------------------------------------------------

func dispatch(r as args.Result, appDir as string) {
    match ($r.command) {
        when "build" { return runBuild($r, $appDir); }
        when "pdf" { return runPdf($r, $appDir); }
        when "serve" { return runServe($r, $appDir); }
        when "themes" { return runThemes(); }
        when "plugins" { return runPlugins($r, $appDir); }
        when "init" { return runInit($r); }
        else {
            io.printf("%s\n", args.usage(parser()));
            return 2;
        }
    }
}

/**
 * Run Grimoire: parse the command line, dispatch the command, and turn anything
 * thrown along the way into a diagnostic and a non-zero status. This is the
 * whole program; the `grimoire` launcher exists only to locate it and to say
 * where Grimoire itself is installed.
 * @param appDir {string} the directory holding Grimoire's own bundled assets
 * @param argv {list of string} the command line, program name first
 * @return {int} the process exit status
 */
export func run(appDir as string, argv as list of string) as int {
    try {
        def result as args.Result init args.parse(parser(), $argv);
        if ($result.done) {
            io.printf("%s\n", $result.helpText);
            return 0;
        }
        return dispatch($result, $appDir);
    } catch (e) {
        warn($e.message);
        return 1;
    }
}

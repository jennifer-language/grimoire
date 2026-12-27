# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * The build itself: read the outline, render every chapter, write the site, and
 * report what happened. This is the only module that touches the filesystem for
 * output, so everything below it stays pure and testable.
 *
 * The generated site is deliberately **portable**: every asset and every
 * cross-link is written relative to the page that holds it, so the same output
 * directory works served from a web root, served from a subdirectory, or opened
 * straight off the disk with no server at all.
 * @module build
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use io;
use fs;
use os;
use path;
use task;
use strings;
use lists;
use maps;
use convert;
use encoding;
use xml;

import "html.j" as html;
import "doctree.j" as doctree;
import "./config.j" as config;
import "./summary.j" as summary;
import "./content.j" as content;
import "./layout.j" as layout;
import "./theme.j" as theme;
import "@jennifer/themes/themefile.j" as themefile;
import "./agents.j" as agents;
import "./plugin.j" as plugin;
import "./assets.j" as assets;
import "./keywords.j" as keywords;
import "./search.j" as search;
import "./pdfbook.j" as pdfbook;
import "./util.j" as util;

# Where Grimoire keeps the highlight.js grammar it ships, relative to its own
# program directory (`src/`, where main.j lives).
def const HLJS_GRAMMAR as string init "assets/hljs-jennifer.js";

# Folded into the scheduling key so equal-sized chapters keep a stable order; it
# only has to exceed the number of chapters a book can hold.
def const WEIGHT_SCALE as int init 1000000;

/**
 * What a build produced.
 * @field pages {int} chapters written
 * @field assets {int} non-Markdown files copied from the source tree
 * @field records {int} sections in the search index
 * @field written {int} total bytes written
 * @field warnings {list of string} non-fatal problems worth telling the user about
 * @field pdfBytes {int} the PDF size, or 0 when no PDF was built
 * @field pruned {int} entries removed from the output directory before the
 *   build, 0 when `[build] clean` is off
 */
export def struct Report {
    pages as int,
    assets as int,
    records as int,
    written as int,
    warnings as list of string,
    pdfBytes as int,
    pruned as int
};

# note prints one progress line when the run asked for them. Printing from inside
# a render worker is safe - `io.printf` writes a whole line at a time, so lines
# from concurrent workers interleave but never garble - though with more than one
# job the order is the order chapters finish, not the order they are listed.
func note(c as config.Config, message as string) {
    if ($c.verbose) {
        io.printf("%s\n", $message);
    }
}

# --- pruning the output directory ------------------------------------
#
# `[build] clean` is the only thing in Grimoire that deletes anything, so the
# rules around it are written out rather than left to `fs.removeAll` and hope.

# absolutePath resolves a configured path against the working directory, so that
# the containment tests below compare two paths of the same kind. `path.clean`
# rather than `fs.realpath`: the output directory may not exist yet, and a
# refusal has to happen before anything is created.
func absolutePath(p as string) {
    if (path.isAbs($p)) {
        return path.clean($p);
    }
    return path.clean(path.join(os.cwd(), $p));
}

# contains reports whether `outer` is `inner` or an ancestor of it. The trailing
# separator on both sides is what keeps `/book/site` from looking like an
# ancestor of `/book/site-notes`.
func contains(outer as string, inner as string) {
    if ($outer == $inner) {
        return true;
    }
    return strings.startsWith($inner + "/", $outer + "/");
}

# refuseToPrune returns the reason the output directory must not be emptied, or
# "" when it is safe to do so.
#
# Every one of these is a configuration that would delete something the user
# cannot get back, and each is a plausible typo rather than a hypothetical: `out`
# left at its default while `src` is the project root, an `--out .` meant as
# `--out ./site`, an `--out ..` typed from a subdirectory, an absolute path that
# lost its last component. Refusing costs a re-run; the alternative does not have
# a re-run.
func refuseToPrune(c as config.Config) as string {
    return refuseToPruneFrom($c, absolutePath("."));
}

# refuseToPruneFrom is refuseToPrune with the working directory `here` (an
# absolute path) given, so a test does not depend on where it runs.
func refuseToPruneFrom(c as config.Config, here as string) as string {
    def out as string init absolutePath($c.outDir);
    def src as string init absolutePath($c.srcDir);
    if (path.dir($out) == $out) {
        return "refusing to empty a filesystem root: " + $out;
    }
    if ($out == $here) {
        return "refusing to empty the working directory: " + $out;
    }
    if (contains($out, $here)) {
        return "refusing to empty " + $out + ": the working directory " + $here + " is inside it";
    }
    def home as string init os.getEnv("HOME");
    if ($home != "" and contains($out, absolutePath($home))) {
        return "refusing to empty " + $out + ": the home directory " + absolutePath($home) +
            " is inside it";
    }
    if (contains($out, $src)) {
        return "refusing to empty " + $out + ": the sources in " + $src + " are inside it";
    }
    return "";
}

# prune empties the output directory when the book asked for it, and reports how
# many entries went. Nothing at all when it did not ask, which is the default.
#
# The directory itself stays: it may be a mount, a symlink, or the root a `serve`
# is already answering from, and replacing it would break all three.
#
# Top-level dotfiles are kept. A `.git` (an output directory that is a publishing
# worktree), a `.nojekyll`, a `.gitignore` - none of those are Grimoire's output,
# and all of them are painful to lose and easy to forget. Anything Grimoire
# itself puts there comes from the source tree and is copied back in the same
# build.
#
# A configuration that names the wrong directory stops the build rather than
# being skipped quietly: not doing what was asked is worse than saying why.
func prune(c as config.Config) {
    if (not $c.clean) {
        return 0;
    }
    def refusal as string init refuseToPrune($c);
    if ($refusal != "") {
        throw Error{kind: "grimoire", message: $refusal, file: $c.outDir, line: 0, col: 0};
    }
    if (not fs.isDir($c.outDir)) {
        return 0;
    }
    # `fs.list` hands back bare names, not the `fs.Stat` values `fs.walk` yields.
    def removed as int init 0;
    for (def name in fs.list($c.outDir)) {
        if (strings.startsWith($name, ".")) {
            continue;
        }
        note($c, "  pruned  " + $name);
        fs.removeAll(path.join($c.outDir, $name));
        $removed = $removed + 1;
    }
    return $removed;
}

# writeFile creates the parent directory and writes the file, returning the byte
# count so the report can total the output without a second stat pass.
#
# `len` on a string is its rune count, and the total is printed as "55 KiB", so a
# book with any non-ASCII text in it - which `util.slugify` deliberately supports
# - reported less than it wrote. `encoding.lenBytes` is what the file actually
# costs on disk.
func writeFile(target as string, text as string) {
    def dir as string init path.dir($target);
    if ($dir != "" and $dir != ".") {
        fs.mkdirAll($dir);
    }
    fs.writeString($target, $text);
    return encoding.lenBytes($text);
}

# copyThemeFiles copies the files a theme file lists (its web fonts, say) into
# assets/, at the same relative paths, so its stylesheet can reach them as
# url("fonts/x.woff2"). A shipped theme lists none.
func copyThemeFiles(c as config.Config) {
    def t as themefile.Loaded init theme.resolve($c.theme);
    def written as int init 0;
    for (def one in $t.files) {
        def target as string init path.join($c.outDir, "assets", $one);
        def dir as string init path.dir($target);
        if ($dir != "" and $dir != ".") {
            fs.mkdirAll($dir);
        }
        def data as bytes init fs.readBytes(path.join($t.dir, $one));
        fs.writeBytes($target, $data);
        $written = $written + len($data);
    }
    return $written;
}

# searchNote names the search index in the asset line only when one is built.
# plural picks the right noun for a count, so a progress line does not say
# "1 jobs".
func plural(n as int, one as string, many as string) {
    if ($n == 1) {
        return convert.toString($n) + " " + $one;
    }
    return convert.toString($n) + " " + $many;
}

func searchNote(c as config.Config) {
    def out as string init "";
    if ($c.search) {
        $out = $out + ", search index";
    }
    if ($c.agents) {
        $out = $out + ", " + agents.llmsFile();
    }
    return $out;
}

# resolvePages drops outline entries whose source is missing and de-duplicates
# repeated targets, keeping the first mention - the position a reader will use
# for previous / next. A build refuses a missing source before it gets here
# (`requirePages`); `grimoire plugins` and the tests read it as it stands.
func resolvePages(c as config.Config, entries as list of summary.Entry) {
    def out as list of summary.Entry;
    def seen as map of string to int;
    for (def e in summary.pages($entries)) {
        if (maps.has($seen, $e.out)) {
            continue;
        }
        if (not fs.isFile(path.join($c.srcDir, $e.src))) {
            continue;
        }
        $seen[$e.out] = 1;
        $out[] = $e;
    }
    return $out;
}

# rendersRoot reports whether the outline itself puts a chapter at the site root.
# This has to be answered from the outline rather than from the output directory:
# on a rebuild the previous run's index.html is still sitting there, so asking the
# filesystem answers a question about the last build, not this one.
func rendersRoot(pages as list of summary.Entry) {
    for (def p in $pages) {
        if ($p.out == "index.html") {
            return true;
        }
    }
    return false;
}

# missingPages lists the outline entries with no file behind them.
func missingPages(c as config.Config, entries as list of summary.Entry) {
    def out as list of string;
    for (def e in summary.pages($entries)) {
        if (not fs.isFile(path.join($c.srcDir, $e.src))) {
            $out[] = $e.src;
        }
    }
    return $out;
}

/**
 * The chapters a build renders, refusing an outline that names a chapter with
 * no file behind it, or that has no chapter at all. A book with a hole in it
 * is not built: a reader following the outline would reach nothing.
 * @param c {config.Config} the book configuration
 * @param entries {list of summary.Entry} the outline
 * @return {list of summary.Entry} the chapters, in outline order
 * @throws {Error} kind "grimoire" naming every missing source, or saying the
 *   book has no chapters
 */
export func requirePages(
    c as config.Config,
    entries as list of summary.Entry) as list of summary.Entry {
    def missing as list of string init missingPages($c, $entries);
    if (len($missing) > 0) {
        throw Error{
            kind: "grimoire",
            message: "the outline names chapters with no source file in " + $c.srcDir + ": " +
                strings.join($missing, ", "),
            file: $c.srcDir,
            line: 0,
            col: 0
        };
    }
    def pages as list of summary.Entry init resolvePages($c, $entries);
    if (len($pages) == 0) {
        throw Error{
            kind: "grimoire",
            message: "the book has no chapters: " + $c.srcDir + " holds no Markdown file to build",
            file: $c.srcDir,
            line: 0,
            col: 0
        };
    }
    return $pages;
}

# How many keywords a page's meta tag carries. Enough to describe a chapter,
# few enough that the tag stays a summary rather than a word list.
def const KEYWORD_LIMIT as int init 10;

# pageKeywords derives the `keywords` meta tag for a page, or "" when the book
# has turned them off.
func pageKeywords(c as config.Config, rendered as content.Rendered) {
    if (not $c.keywords) {
        return "";
    }
    return keywords.line($rendered, KEYWORD_LIMIT, $c.language, $c.keywordStopwords);
}

# editUrl fills the `{path}` slot of the configured template with the chapter's
# source path.
func editUrl(c as config.Config, src as string) {
    if ($c.editUrlTemplate == "") {
        return "";
    }
    return strings.replace($c.editUrlTemplate, '{path}', $src);
}

# titleFor prefers the outline title (it is what the sidebar shows) and falls
# back to the chapter's own first heading.
func titleFor(entry as summary.Entry, rendered as content.Rendered) {
    if ($entry.title != "") {
        return $entry.title;
    }
    return $rendered.title;
}

# plainTitle strips the Markdown out of an outline title, for the search index
# and the document title where markup would only be noise.
func plainTitle(title as string) {
    return util.squeeze(strings.replace($title, "`", ""));
}

# copyAssets mirrors every non-Markdown file from the source tree into the
# output, so images, downloads, and a favicon sit beside the pages that use them.
# A favicon or a linked logo from outside the tree is placed too, by
# `placeBrandFiles`, since nothing else would bring it across.
#
# Everything under the output directory is skipped, because for a book whose
# `out` sits inside its `src` - `src = "docs"`, `out = "docs/site"`, the layout
# `serve --watch` is built around - the walk reaches the last build. Copying that
# into this one nests a `site/` inside `site/` and does it again every run: the
# tree grows without bound, the asset count doubles, and a chapter deleted from
# the sources is republished for ever.
#
# The containment test is `absolutePath` and `contains`, the pair `refuseToPrune`
# already uses one screen up, so a relative `out` and an absolute `--out` are
# both recognised and the answer to "is this path inside the output" is written
# once in this file. `prune` has refused this arrangement since it existed; the
# copy pass was simply never told.
# The metadata directories a version control system keeps. None of them is ever
# a book's asset, and a book whose `src` is its repository root - `src = "."` is
# a perfectly ordinary thing to write for a project whose root *is* the book -
# would otherwise publish every object in its own history, credentials in a
# `.git/config` included.
def const VCS_DIRS as list of string init [".git", ".hg", ".svn", ".bzr", ".jj", ".sl"];

# Whether a path inside the source tree lies in, or is, a dotfile or a dot
# directory: `.env`, `.secret/id_rsa`, `.well-known/x`. These are not published
# unless `[build] dotfiles` lists them, because the files a dot hides are the
# ones nobody meant to put on a website: keys, tokens, editor state.
func dotted(rel as string) as bool {
    for (def part in strings.split($rel, "/")) {
        if (strings.startsWith($part, ".") and $part != "." and $part != "..") {
            return true;
        }
    }
    return false;
}

# Whether `[build] dotfiles` lists a path inside the source tree, as the file or
# as a directory holding it.
func listedDotfile(c as config.Config, rel as string) as bool {
    for (def listed in $c.dotfiles) {
        def entry as string init path.clean($listed);
        if ($rel == $entry or strings.startsWith($rel, $entry + "/")) {
            return true;
        }
    }
    return false;
}

# Whether a walked path lies in, or is, one of those.
func underVersionControl(target as string) {
    for (def part in strings.split(strings.replace($target, "\\", "/"), "/")) {
        if (lists.contains(VCS_DIRS, $part)) {
            return true;
        }
    }
    return false;
}

func copyAssets(c as config.Config) {
    def count as int init 0;
    def ours as string init absolutePath($c.outDir);
    for (def st in fs.walk($c.srcDir)) {
        if ($st.isDir) {
            continue;
        }
        if (contains($ours, absolutePath($st.path))) {
            continue;
        }
        if (underVersionControl($st.path)) {
            continue;
        }
        if ($c.configFile != "" and absolutePath($st.path) == absolutePath($c.configFile)) {
            continue;
        }
        def rel as string init util.relativeTo($c.srcDir, $st.path);
        if (strings.lower(path.ext($rel)) == ".md") {
            continue;
        }
        if (dotted($rel) and not listedDotfile($c, $rel)) {
            continue;
        }
        def target as string init path.join($c.outDir, $rel);
        def dir as string init path.dir($target);
        if ($dir != "" and $dir != ".") {
            fs.mkdirAll($dir);
        }
        fs.writeBytes($target, fs.readBytes($st.path));
        $count = $count + 1;
    }
    # After the tree, so the two fixed names are the last word on their paths.
    return $count + placeBrandFiles($c) + copyGenerated($c);
}

# copyGenerated mirrors the files preprocessors wrote into the site, under
# `_generated/` - the path a chapter's link already names, because those files
# are treated as lying there in the source tree.
#
# The directory is the build's own while a preprocessor runs (the source may not
# have one, see `plugin.refuseGenerated`), so it is emptied first: a diagram
# deleted from a chapter would otherwise stay published for ever under a build
# that is not `--clean`, and every edit under `serve --watch` would leave
# another file behind. A book with no preprocessor leaves the directory alone,
# because there it can only be the author's.
func copyGenerated(c as config.Config) {
    def from as string init config.generatedDir($c);
    if ($from == "") {
        return 0;
    }
    def into as string init path.join($c.outDir, config.generatedName());
    if (fs.exists($into)) {
        fs.removeAll($into);
    }
    if (not fs.isDir($from)) {
        return 0;
    }
    def count as int init 0;
    for (def st in fs.walk($from)) {
        if ($st.isDir) {
            continue;
        }
        def target as string init path.join($into, util.relativeTo($from, $st.path));
        fs.mkdirAll(path.dir($target));
        fs.writeBytes($target, fs.readBytes($st.path));
        $count = $count + 1;
    }
    return $count;
}

# redirect is the stand-in landing page for a book whose outline has no chapter
# at the site root: a meta refresh plus a plain link, so it works with scripting
# off and never leaves a reader on a blank page.
# An attribute value, which needs the quote on top of what `html.escape` does for
# text - `escape` leaves it alone on purpose, since it is legal in element text.
# `content.j` and `layout.j` each keep the same two-line helper for the same
# reason.
func attrEsc(s as string) {
    return strings.replace(html.escape($s), '"', "&quot;");
}

# The title is text here as it is everywhere else. It was going in raw, which is
# the one place in the program that treated it as markup - an `&` in a book title
# produced an invalid document, and the page nobody looks at is the worst place
# for the exception to live.
func redirect(c as config.Config, target as string) {
    def title as string init html.escape($c.title);
    def href as string init attrEsc($target);
    return "<!DOCTYPE html>\n<html lang=\"" + attrEsc($c.language) + "\">\n<head>\n" +
        '<meta charset="utf-8">' + "\n" +
        '<meta http-equiv="refresh" content="0; url=' + $href + '">' + "\n" +
        '<link rel="canonical" href="' + $href + '">' + "\n" +
        "<title>" + $title + "</title>\n</head>\n<body>\n" +
        '<p>Continue to <a href="' + $href + '">' + $title + "</a>.</p>\n" +
        "</body>\n</html>\n";
}

# --- brand and highlighting assets ---------------------------------

# outsideSource reports whether a configured logo or favicon is a local file
# that lies outside the source tree - the case `copyAssets`, which mirrors only
# that tree, never reaches. A URL is not a file anywhere, and "" is not set.
func outsideSource(c as config.Config, value as string) {
    if ($value == "" or util.isExternal($value)) {
        return false;
    }
    return not contains(absolutePath($c.srcDir), absolutePath(path.join($c.srcDir, $value)));
}

# brandHref is where the built site finds a configured logo or favicon: a URL as
# it stands, a file in the source tree at its place there, and a file outside it
# at the fixed name `placeBrandFiles` copies it to. `name` is that name's stem.
#
# The in-tree path is recomputed rather than passed through, because the value is
# written against `src` and `../docs/icon.png` with `src = "docs"` is in the tree
# but would leave the site if a page root were put in front of it as written.
#
# Fixed names rather than the file's own: the favicon and the logo can each come
# from anywhere on the disk, and two files called `mark.png` in two directories
# would otherwise land on one path in a different order on every build.
func brandHref(c as config.Config, value as string, name as string) {
    if ($value == "" or util.isExternal($value)) {
        return $value;
    }
    if (outsideSource($c, $value)) {
        return "assets/grimoire-" + $name + strings.lower(path.ext($value));
    }
    return util.relativeTo(absolutePath($c.srcDir), absolutePath(path.join($c.srcDir, $value)));
}

# placeBrandFiles copies a favicon, and a logo that is linked rather than
# inlined, into the site when it lives outside the source tree, and returns how
# many it copied. One that is missing is left to the warning `buildWarnings`
# gives; one in the tree is `copyAssets`'s.
func placeBrandFiles(c as config.Config) {
    def count as int init 0;
    if (outsideSource($c, $c.favicon)) {
        $count = $count + placeBrandFile($c, $c.favicon, "favicon");
    }
    if (outsideSource($c, $c.logo) and strings.lower(path.ext($c.logo)) != ".svg") {
        $count = $count + placeBrandFile($c, $c.logo, "logo");
    }
    return $count;
}

func placeBrandFile(c as config.Config, value as string, name as string) {
    def source as string init path.join($c.srcDir, $value);
    if (not fs.isFile($source)) {
        return 0;
    }
    def target as string init path.join($c.outDir, brandHref($c, $value, $name));
    fs.mkdirAll(path.dir($target));
    fs.writeBytes($target, fs.readBytes($source));
    return 1;
}

# resolveBrand is the book's brand as every page shows it: the mark beside the
# title, and where the favicon is found. Both are worked out once per build
# rather than per page, and the favicon travels with the mark because the page
# head needs the same answer `brandHref` gives the logo - a page root in front
# of a site path, and nothing in front of a URL.
func resolveBrand(c as config.Config) {
    def b as layout.Brand init resolveMark($c);
    $b.favicon = brandHref($c, $c.favicon, "favicon");
    return $b;
}

# resolveMark turns the configured logo into the markup the top bar uses.
# An SVG is read and inlined so it inherits the colour mode and costs no extra
# request; anything else is referenced as an image. An inlined SVG runs with the
# page's own origin, so it is parsed and rewritten from an allow-list
# (`cleanSvg`): a logo is artwork, and one that holds anything else is refused.
#
# A URL is referenced as an image too, SVG or not. Inlining it would mean
# fetching it, and a build makes no network request: the reader's browser does
# the fetching, the way it does for any image on another host.
func resolveMark(c as config.Config) {
    if ($c.logo == "") {
        return layout.noBrand();
    }
    if (util.isExternal($c.logo)) {
        return layout.imageBrand($c.logo);
    }
    def source as string init path.join($c.srcDir, $c.logo);
    if (not fs.isFile($source)) {
        return layout.noBrand();
    }
    if (strings.lower(path.ext($c.logo)) != ".svg") {
        # In the tree it is copied by copyAssets with every other non-Markdown
        # file; outside it, by placeBrandFiles. Either way brandHref says where.
        return layout.imageBrand(brandHref($c, $c.logo, "logo"));
    }
    return layout.svgBrand(cleanSvg(fs.readString($source), $source));
}

# --- inlined SVG ------------------------------------------------------

def const SVG_NS as string init "http://www.w3.org/2000/svg";

# The kinds every library shares: passed on as they are, never read as a fault
# in the file.
def const GENERIC_KINDS as list of string init ["limit", "timeout", "closed", "cancelled"];
def const XLINK_NS as string init "http://www.w3.org/1999/xlink";
def const XML_NS as string init "http://www.w3.org/XML/1998/namespace";

# The elements an inlined logo may hold: shapes, text, paint servers, clipping,
# masking and a few filter primitives. Nothing that runs, embeds, links or
# fetches: no `script`, `foreignObject`, `iframe`, `a`, `image`, `feImage`,
# `animate` or `set` (which can rewrite an attribute into a `javascript:` URL).
def const SVG_ELEMENTS as list of string init [
    "svg",
    "g",
    "defs",
    "symbol",
    "use",
    "title",
    "desc",
    "style",
    "path",
    "rect",
    "circle",
    "ellipse",
    "line",
    "polyline",
    "polygon",
    "text",
    "tspan",
    "textPath",
    "linearGradient",
    "radialGradient",
    "stop",
    "clipPath",
    "mask",
    "pattern",
    "marker",
    "filter",
    "feBlend",
    "feColorMatrix",
    "feComposite",
    "feDropShadow",
    "feFlood",
    "feGaussianBlur",
    "feMerge",
    "feMergeNode",
    "feMorphology",
    "feOffset"
];

# The elements whose content is text alone. `title` and `desc` are where an HTML
# parser switches back to HTML inside an SVG, so an element in them would be
# read as HTML, not as SVG.
def const SVG_TEXT_ONLY as list of string init ["title", "desc", "style"];

# What a drawing program leaves in a file that a browser never draws:
# `metadata`, and its own namespaces. Dropped with everything inside them.
def const SVG_EDITOR_NS as list of string init [
    "http://www.inkscape.org/namespaces/inkscape",
    "http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd",
    "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
    "http://creativecommons.org/ns#",
    "http://purl.org/dc/elements/1.1/",
    "http://ns.adobe.com/AdobeIllustrator/10.0/",
    "http://www.bohemiancoding.com/sketch/ns"
];

# The attributes an inlined logo may carry: geometry, presentation, text,
# paint servers, filters and accessibility. No event handler, and no `href`
# but the fragment links `hrefTarget` allows.
def const SVG_ATTRS as list of string init [
    "id",
    "class",
    "style",
    "transform",
    "viewBox",
    "width",
    "height",
    "x",
    "y",
    "x1",
    "y1",
    "x2",
    "y2",
    "cx",
    "cy",
    "r",
    "rx",
    "ry",
    "fx",
    "fy",
    "fr",
    "d",
    "points",
    "pathLength",
    "fill",
    "fill-opacity",
    "fill-rule",
    "stroke",
    "stroke-width",
    "stroke-linecap",
    "stroke-linejoin",
    "stroke-miterlimit",
    "stroke-dasharray",
    "stroke-dashoffset",
    "stroke-opacity",
    "opacity",
    "color",
    "display",
    "visibility",
    "overflow",
    "preserveAspectRatio",
    "version",
    "baseProfile",
    "clip-path",
    "clip-rule",
    "mask",
    "filter",
    "offset",
    "stop-color",
    "stop-opacity",
    "gradientUnits",
    "gradientTransform",
    "spreadMethod",
    "patternUnits",
    "patternContentUnits",
    "patternTransform",
    "clipPathUnits",
    "maskUnits",
    "maskContentUnits",
    "markerUnits",
    "markerWidth",
    "markerHeight",
    "refX",
    "refY",
    "orient",
    "marker-start",
    "marker-mid",
    "marker-end",
    "font-family",
    "font-size",
    "font-weight",
    "font-style",
    "font-variant",
    "font-stretch",
    "text-anchor",
    "dominant-baseline",
    "alignment-baseline",
    "baseline-shift",
    "letter-spacing",
    "word-spacing",
    "text-decoration",
    "writing-mode",
    "dx",
    "dy",
    "rotate",
    "textLength",
    "lengthAdjust",
    "startOffset",
    "method",
    "spacing",
    "vector-effect",
    "paint-order",
    "shape-rendering",
    "text-rendering",
    "image-rendering",
    "color-interpolation",
    "color-interpolation-filters",
    "mix-blend-mode",
    "isolation",
    "enable-background",
    "filterUnits",
    "primitiveUnits",
    "in",
    "in2",
    "result",
    "stdDeviation",
    "mode",
    "operator",
    "k1",
    "k2",
    "k3",
    "k4",
    "values",
    "type",
    "flood-color",
    "flood-opacity",
    "radius",
    "role",
    "focusable",
    "tabindex",
    "lang",
    "aria-label",
    "aria-labelledby",
    "aria-describedby",
    "aria-hidden",
    "aria-roledescription"
];

# The elements that may link, and only to a fragment of the same document.
def const SVG_LINKERS as list of string init [
    "use",
    "linearGradient",
    "radialGradient",
    "pattern",
    "textPath",
    "filter"
];

# refuseSvg stops the build over a logo that is not artwork.
func refuseSvg(origin as string, message as string) {
    throw Error{
        kind: "grimoire",
        message: "logo " + $origin + ": " + $message +
            "; an inlined SVG may hold shapes, text and paint, nothing that runs or fetches",
        file: $origin,
        line: 0,
        col: 0
    };
}

# safeCss reports whether CSS text, a `style` attribute or element, or a
# presentation attribute's value, stays inside the document: no `url()` but a
# fragment, no `@import`, nothing a browser could run.
func safeCss(text as string) as bool {
    def squeezed as string init strings.lower(strings.replace(
        strings.replace(strings.replace($text, " ", ""), "\t", ""),
        "\n",
        ""));
    if (strings.contains($squeezed, "@import") or strings.contains($squeezed, "javascript:") or
        strings.contains($squeezed, "expression(") or strings.contains($squeezed, "\\")) {
        return false;
    }
    def rest as string init $squeezed;
    def at as int init strings.indexOf($rest, "url(");
    while ($at >= 0) {
        $rest = $rest[$at + 4..len($rest)];
        if (not (strings.startsWith($rest, "#") or strings.startsWith($rest, "'#") or
            strings.startsWith($rest, '"#'))) {
            return false;
        }
        $at = strings.indexOf($rest, "url(");
    }
    return true;
}

# An attribute value escaped for a double-quoted attribute.
func svgAttrText(value as string) as string {
    return strings.replace(html.escape($value), '"', "&quot;");
}

# svgStartTag writes one allowed element's opening tag with the attributes it
# may keep, refusing one it may not. `href` and `xlink:href` both become
# `href`, which every browser reads.
func svgStartTag(e as xml.Value, origin as string) as string {
    def name as string init xml.localName($e);
    def out as string init "<" + $name;
    if ($name == "svg") {
        $out = $out + ' xmlns="' + SVG_NS + '"';
    }
    for (def attr in xml.attrs($e)) {
        def value as string init xml.attr($e, $attr);
        def colon as int init strings.indexOf($attr, ":");
        if ($attr == "xmlns" or strings.startsWith($attr, "xmlns:")) {
            continue;
        }
        if ($colon >= 0) {
            def uri as string init xml.lookupPrefix($e, $attr[..$colon]);
            def local as string init $attr[$colon + 1..len($attr)];
            if (lists.contains(SVG_EDITOR_NS, $uri)) {
                continue;
            }
            if ($uri == XLINK_NS and $local == "href") {
                $out = $out + ' href="' + svgAttrText(hrefTarget($name, $value, $origin)) + '"';
                continue;
            }
            if ($uri == XML_NS and $local == "space") {
                $out = $out + ' xml:space="' + svgAttrText($value) + '"';
                continue;
            }
            refuseSvg($origin, "<" + $name + "> carries " + $attr);
        }
        if ($attr == "href") {
            $out = $out + ' href="' + svgAttrText(hrefTarget($name, $value, $origin)) + '"';
            continue;
        }
        if (not lists.contains(SVG_ATTRS, $attr) and not strings.startsWith($attr, "data-")) {
            refuseSvg($origin, "<" + $name + "> carries " + $attr);
        }
        if (not safeCss($value)) {
            refuseSvg($origin, "<" + $name + "> " + $attr + " reaches outside the document");
        }
        $out = $out + " " + $attr + '="' + svgAttrText($value) + '"';
    }
    return $out + ">";
}

# hrefTarget allows a link to a fragment of the same document, on an element
# that links, and refuses anything else.
func hrefTarget(element as string, value as string, origin as string) as string {
    if (not lists.contains(SVG_LINKERS, $element)) {
        refuseSvg($origin, "<" + $element + "> carries a link");
    }
    if (not strings.startsWith($value, "#")) {
        refuseSvg($origin, "<" + $element + "> links to " + $value + ", not to a fragment");
    }
    return $value;
}

/**
 * An SVG file rewritten for inlining into a page: parsed as XML and written
 * out again from an allow-list of elements and attributes.
 *
 * A drawing program's metadata and its own namespaces are dropped; anything
 * else the list does not hold - a script, an event handler, a foreign object,
 * an external link or fetch - stops the build, naming the file. Writing the
 * tree out rather than passing the text through means the page holds what was
 * checked, not text an HTML parser may read differently.
 * @param markup {string} the file's text
 * @param origin {string} the file, for the messages
 * @return {string} the `<svg>` element, ready to inline
 * @throws {Error} kind "grimoire" for a file that is not well-formed XML, not
 *   an SVG, or holds anything outside the allow-list
 */
export func cleanSvg(markup as string, origin as string) as string {
    def r as xml.Reader init xml.reader($markup);
    def out as list of string;
    # Depth of a dropped sub-tree, 0 when nothing is being dropped; and whether
    # the open element takes text alone.
    def skipping as int init 0;
    def textOnly as list of bool;
    def open as list of string;
    def rootSeen as bool init false;
    # A file without the SVG namespace is still read as SVG when it is inlined
    # into HTML, so the namespace it has is the one its elements have to be in.
    def svgNs as string init SVG_NS;
    while (true) {
        def ev as xml.Event init xml.Event{
            kind: "eof",
            tag: "",
            text: "",
            depth: 0,
            node: xml.element("x")
        };
        try {
            $ev = xml.next($r);
        } catch (e) {
            if (lists.contains(GENERIC_KINDS, $e.kind)) {
                throw $e;
            }
            refuseSvg($origin, "not well-formed XML: " + $e.message);
        }
        if ($ev.kind == "eof") {
            break;
        }
        if ($skipping > 0) {
            if ($ev.kind == "start") {
                $skipping = $skipping + 1;
            } elseif ($ev.kind == "end") {
                $skipping = $skipping - 1;
            }
            continue;
        }
        if ($ev.kind == "text") {
            if (len($textOnly) > 0 and $textOnly[len($textOnly) - 1] and
                not safeCss($ev.text)) {
                refuseSvg($origin, "a style reaches outside the document");
            }
            if (len($textOnly) > 0) {
                $out[] = html.escape($ev.text);
            }
            continue;
        }
        if ($ev.kind == "end") {
            $out[] = "</" + $open[len($open) - 1] + ">";
            $open = $open[..len($open) - 1];
            $textOnly = $textOnly[..len($textOnly) - 1];
            continue;
        }
        def e as xml.Value init $ev.node;
        def ns as string init xml.namespace($e);
        def name as string init xml.localName($e);
        if (not $rootSeen) {
            if (($ns != SVG_NS and $ns != "") or xml.tag($e) != "svg") {
                refuseSvg($origin, "the root element is not <svg>");
            }
            $svgNs = $ns;
            $rootSeen = true;
        }
        if (lists.contains(SVG_EDITOR_NS, $ns) or ($ns == $svgNs and $name == "metadata")) {
            $skipping = 1;
            continue;
        }
        if (len($textOnly) > 0 and $textOnly[len($textOnly) - 1]) {
            refuseSvg($origin, "<" + xml.tag($e) + "> inside an element that holds text alone");
        }
        if ($ns != $svgNs or xml.tag($e) != $name or not lists.contains(SVG_ELEMENTS, $name)) {
            refuseSvg($origin, "<" + xml.tag($e) + "> is not allowed");
        }
        $out[] = svgStartTag($e, $origin);
        $open[] = $name;
        $textOnly[] = lists.contains(SVG_TEXT_ONLY, $name);
    }
    return strings.join($out, "");
}

# shipHighlightGrammar copies Grimoire's own Jennifer highlight.js grammar into
# the site. No CDN carries a Jennifer language, so without this the one language
# a Jennifer book is certain to contain would be the one left unhighlighted.
func shipHighlightGrammar(c as config.Config) {
    def source as string init path.join($c.appDir, HLJS_GRAMMAR);
    if (not fs.isFile($source)) {
        return 0;
    }
    return writeFile(path.join($c.outDir, "assets/hljs-jennifer.js"), fs.readString($source));
}

# One worker's share of the render: the chapters it wrote and the index records
# it produced. Chapters are independent, so the expensive part of a build - the
# Markdown parse, which is the bulk of it - parallelises cleanly.
# Records are returned grouped by chapter, with the chapter each group belongs
# to, so the caller can reassemble them in outline order. Concatenating whole
# workers instead would make the search index depend on how the work was split -
# the same book would produce a different file at `-j 4` and `-j 16`.
#
# A chapter's broken in-page links come back the same way, as `DeadPage`s, so
# the build reports them in outline order whatever the split.
def struct Slice {
    chapters as list of int,
    chapterRecords as list of list of search.Record,
    written as int,
    deadPages as list of DeadPage
};

# One chapter's broken in-page links: its index in `pages`, and one
# `file:line:col: ...` line per link.
def struct DeadPage {
    chapter as int,
    lines as list of string
};

# deadLine is the report line of one issue in chapter `src`: a position the
# parser did not give (0) leaves the line or column out.
func deadLine(src as string, issue as doctree.LinkIssue) as string {
    def where as string init $src;
    if ($issue.line > 0) {
        $where = $where + ":" + convert.toString($issue.line);
        if ($issue.col > 0) {
            $where = $where + ":" + convert.toString($issue.col);
        }
    }
    if ($issue.what == "duplicate") {
        return $where + ": #" + $issue.id + " -> an HTML block repeats an id the page already has";
    }
    return $where + ": #" + $issue.id + " -> no such anchor";
}

# deadReport is the error for a build whose chapters hold broken in-page links,
# every one listed in outline order, or "" for none.
func deadReport(pages as list of DeadPage) as string {
    def ordered as list of DeadPage init lists.sortBy($pages, deadOrder);
    def lines as list of string;
    for (def p in $ordered) {
        for (def line in $p.lines) {
            $lines[] = $line;
        }
    }
    if (len($lines) == 0) {
        return "";
    }
    return plural(len($lines), "dead in-page link", "dead in-page links") + ":\n" +
        strings.join($lines, "\n");
}

func deadOrder(p as DeadPage) as int {
    return $p.chapter;
}

# What the chapter workers produced together: the bytes they wrote and the
# search records in outline order.
def struct Gathered {
    written as int,
    records as list of search.Record
};

# awaitWorkers waits for every chapter worker and puts their slices together.
# Every chapter is rendered before the dead links are reported, so one run
# lists every dead link of the book rather than the first chapter's.
func awaitWorkers(workers as list of task of Slice, chapters as int) as Gathered {
    def written as int init 0;
    def perChapter as list of list of search.Record init emptyGroups($chapters);
    def deadPages as list of DeadPage;
    for (def worker in $workers) {
        def slice as Slice init task.wait($worker);
        $written = $written + $slice.written;
        $perChapter = placeRecords($perChapter, $slice);
        $deadPages = lists.concat($deadPages, $slice.deadPages);
    }
    def dead as string init deadReport($deadPages);
    if ($dead != "") {
        throw Error{kind: "grimoire", message: $dead, file: "", line: 0, col: 0};
    }
    return Gathered{written: $written, records: flattenRecords($perChapter)};
}

# workerCount picks the parallelism: the configured value, else one worker per
# CPU, never more workers than there are chapters to render.
func workerCount(c as config.Config, total as int) {
    def n as int init $c.jobs;
    if ($n < 1) {
        $n = os.NCPU;
    }
    if ($n > $total) {
        $n = $total;
    }
    if ($n < 1) {
        return 1;
    }
    return $n;
}

# prepareDirs creates every output directory up front, on this task, so the
# workers only ever write files - no two of them race to create the same parent.
func prepareDirs(c as config.Config, pages as list of summary.Entry) {
    def seen as map of string to int;
    for (def e in $pages) {
        def dir as string init path.dir(path.join($c.outDir, $e.out));
        if ($dir != "" and $dir != "." and not maps.has($seen, $dir)) {
            $seen[$dir] = 1;
            fs.mkdirAll($dir);
        }
    }
    fs.mkdirAll(path.join($c.outDir, "assets"));
    # The PDF task writes concurrently with the render workers, so its directory
    # is created here too - on this task, before anything is spawned.
    if ($c.pdf) {
        def pdfDir as string init path.dir(path.join($c.outDir, $c.pdfOutput));
        if ($pdfDir != "" and $pdfDir != ".") {
            fs.mkdirAll($pdfDir);
        }
    }
}

# pageRecords turns one rendered chapter into its search records, skipping the
# empty lead-in a chapter has when its first heading is also its first line.
func pageRecords(c as config.Config, out as string, title as string, rendered as content.Rendered) {
    def records as list of search.Record;
    for (def section in $rendered.sections) {
        if ($section.text == "" and $section.heading == "") {
            continue;
        }
        $records[] = search.record(
            $out,
            $title,
            $section.heading,
            $section.anchor,
            $section.text,
            $c.searchBodyChars);
    }
    return $records;
}

# One chapter's place in the work queue: its index in `pages`, and how much work
# it is likely to be.
def struct Chunk {
    index as int,
    weight as int
};

# byWeight orders the heaviest chapter first. The index is folded into the key so
# equal-sized chapters keep a fixed order and the build stays deterministic.
func byWeight(c as Chunk) {
    return -($c.weight * WEIGHT_SCALE) + $c.index;
}

# leastLoaded returns the worker with the smallest accumulated weight, preferring
# the lowest-numbered on a tie so the assignment is deterministic.
func leastLoaded(loads as list of int) {
    def at as int init 0;
    def i as int init 1;
    while ($i < len($loads)) {
        if ($loads[$i] < $loads[$at]) {
            $at = $i;
        }
        $i = $i + 1;
    }
    return $at;
}

# assignWork splits the chapters across workers, heaviest first, each one going
# to whichever worker is least loaded so far.
#
# Chapter sizes here span two orders of magnitude - 135 KiB against a 7 KiB
# median - so how the work is split decides the wall clock. Dealing them out in
# outline order leaves one worker holding 337 KiB while another holds far less;
# this rule gets the largest share down to 213 KiB on eight workers, which is
# exactly the total divided by eight. At sixteen it reaches 135 KiB, the size of
# the single largest chapter and therefore the floor - a chapter cannot be split.
#
# Sorting first and then dealing round-robin is the obvious approximation and is
# not good enough: it improves on eight workers but is *worse* than plain
# round-robin on sixteen. Taking the least-loaded worker each time is the version
# that holds up.
func assignWork(c as config.Config, pages as list of summary.Entry, jobs as int) {
    def chunks as list of Chunk;
    def i as int init 0;
    while ($i < len($pages)) {
        def file as string init path.join(config.contentDir($c), $pages[$i].src);
        def weight as int init 0;
        if (fs.isFile($file)) {
            $weight = fs.stat($file).size;
        }
        $chunks[] = Chunk{index: $i, weight: $weight};
        $i = $i + 1;
    }
    def buckets as list of list of int;
    def loads as list of int;
    for (def w in 0..$jobs) {
        def empty as list of int;
        $buckets[] = $empty;
        $loads[] = 0;
    }
    for (def chunk in lists.sortBy($chunks, byWeight)) {
        def w as int init leastLoaded($loads);
        # The append sugar does not chain after an index, and value semantics mean
        # the inner list has to be taken out, extended, and put back.
        def bucket as list of int init $buckets[$w];
        $bucket[] = $chunk.index;
        $buckets[$w] = $bucket;
        $loads[$w] = $loads[$w] + $chunk.weight;
    }
    return $buckets;
}

/**
 * The work split a build would use, for inspecting or testing the scheduler
 * without running a build.
 * @param c {config.Config} the book configuration
 * @param pages {list of summary.Entry} the chapters to render
 * @param jobs {int} how many workers to split across
 * @return {list of list of int} each worker's chapter indices
 */
export func assignment(
    c as config.Config,
    pages as list of summary.Entry,
    jobs as int) as list of list of int {
    return assignWork($c, $pages, $jobs);
}

/**
 * The chapters a build would render, in outline order and with missing sources
 * dropped.
 * @param c {config.Config} the book configuration
 * @param entries {list of summary.Entry} the outline
 * @return {list of summary.Entry} the renderable chapters
 */
export func resolvedPages(
    c as config.Config,
    entries as list of summary.Entry) as list of summary.Entry {
    return resolvePages($c, $entries);
}

# emptyGroups is one empty record group per chapter, ready to be filled in.
func emptyGroups(n as int) {
    def out as list of list of search.Record;
    for (def i in 0..$n) {
        def none as list of search.Record;
        $out[] = $none;
    }
    return $out;
}

# placeRecords slots one worker's results back into their chapters' positions, so
# the index is assembled in outline order rather than in whatever order the work
# happened to be split.
func placeRecords(groups as list of list of search.Record, slice as Slice) {
    def out as list of list of search.Record init $groups;
    def k as int init 0;
    while ($k < len($slice.chapters)) {
        $out[$slice.chapters[$k]] = $slice.chapterRecords[$k];
        $k = $k + 1;
    }
    return $out;
}

func flattenRecords(groups as list of list of search.Record) {
    def out as list of search.Record;
    for (def group in $groups) {
        $out = lists.concat($out, $group);
    }
    return $out;
}

# tocFor builds the per-page contents list, or nothing when the book does not
# show one. The headings are collected either way - the search index and the PDF
# bookmarks are built from the same pass - so this skips only the list itself.
func tocFor(c as config.Config, rendered as content.Rendered) {
    if (not config.showsToc($c)) {
        return "";
    }
    return content.tocHtml($rendered.headings, $c.tocDepth);
}

# renderChapter renders one chapter, naming it in anything the render throws:
# a duplicate heading id or a cap reached is a fault in that file. The kind is
# kept.
func renderChapter(c as config.Config, src as string, source as string) as content.Rendered {
    try {
        return content.render(fs.readString($source), $c.highlight, $c.rawHtml);
    } catch (e) {
        throw Error{kind: $e.kind, message: $src + ": " + $e.message, file: $src, line: 0, col: 0};
    }
}

# renderSlice renders the chapters one worker was given. Which chapters those
# are is decided up front by `assignWork`, so a worker just walks its own list.
func renderSlice(
    c as config.Config,
    pages as list of summary.Entry,
    labels as list of string,
    items as list of layout.NavItem,
    brand as layout.Brand,
    mine as list of int) {
    def chapters as list of int;
    def chapterRecords as list of list of search.Record;
    def written as int init 0;
    def deadPages as list of DeadPage;
    def at as int init 0;
    while ($at < len($mine)) {
        def i as int init $mine[$at];
        def entry as summary.Entry init $pages[$i];
        def source as string init path.join(config.contentDir($c), $entry.src);
        note($c, "  render  " + $entry.src + "  ->  " + $entry.out);
        def rendered as content.Rendered init renderChapter($c, $entry.src, $source);
        if (len($rendered.deadLinks) > 0) {
            def lines as list of string;
            for (def issue in $rendered.deadLinks) {
                $lines[] = deadLine($entry.src, $issue);
            }
            $deadPages[] = DeadPage{chapter: $i, lines: $lines};
        }
        def root as string init util.relPrefix(util.depthOf($entry.out));
        def view as layout.View init layout.View{
            title: plainTitle(titleFor($entry, $rendered)),
            keywords: pageKeywords($c, $rendered),
            body: $rendered.html,
            toc: tocFor($c, $rendered),
            root: $root,
            prevTitle: "",
            prevHref: "",
            nextTitle: "",
            nextHref: "",
            editUrl: editUrl($c, $entry.src)
        };
        if ($i > 0) {
            $view.prevTitle = $labels[$i - 1];
            $view.prevHref = $root + $pages[$i - 1].out;
        }
        if ($i + 1 < len($pages)) {
            $view.nextTitle = $labels[$i + 1];
            $view.nextHref = $root + $pages[$i + 1].out;
        }
        def nav as string init "";
        if (config.showsNav($c)) {
            $nav = layout.navHtml($items, $entry.out, $root);
        }
        $written = $written +
            writeFile(path.join($c.outDir, $entry.out), layout.page($c, $view, $nav, $brand));
        # The records feed the browser index and the JSON one, so either reason
        # is reason enough to collect them.
        if ($c.search or $c.agents) {
            $chapters[] = $i;
            $chapterRecords[] = pageRecords($c, $entry.out, $view.title, $rendered);
        }
        $at = $at + 1;
    }
    return Slice{
        chapters: $chapters,
        chapterRecords: $chapterRecords,
        written: $written,
        deadPages: $deadPages
    };
}

# rendered names what a renderer reports having written, for the build's own
# line about it. A renderer that reports nothing gets no list rather than an
# empty one - plenty of them write nothing at all and simply check.
func rendered(written as list of string) {
    if (len($written) == 0) {
        return "";
    }
    return "  ->  " + strings.join($written, ", ");
}

# missingLocal reports whether a configured logo or favicon names a local file
# that is not there.
func missingLocal(c as config.Config, value as string) {
    return $value != "" and not util.isExternal($value) and
        not fs.isFile(path.join($c.srcDir, $value));
}

# buildWarnings collects what a build wants to say but not fail over: a book
# still gets built with a missing logo or favicon, or a highlight.js grammar it
# could not find. Shipping the grammar happens here because whether it shipped is
# the warning.
#
# A URL is not checked: nothing in a build reaches the network to look. A missing
# favicon has no fallback the way a logo does - the page links it regardless -
# so the warning is the only place a typo shows before a browser.
func buildWarnings(c as config.Config) {
    def out as list of string;
    if (missingLocal($c, $c.logo)) {
        $out[] = "logo not found, falling back to the default mark: " + $c.logo;
    }
    if (missingLocal($c, $c.favicon)) {
        $out[] = "favicon not found, every page links to a file the site does not have: " +
            $c.favicon;
    }
    if (config.usesHighlightJs($c) and shipHighlightGrammar($c) == 0) {
        $out[] = "highlight.js grammar for Jennifer not found at " +
            path.join($c.appDir, HLJS_GRAMMAR) +
            "; other languages still highlight, Jennifer falls back to the built-in pass";
    }
    if (config.highlightJsIgnored($c)) {
        $out[] = "[highlightjs] enabled = true is ignored while [highlight] enabled = false;" +
            " no highlighting and no CDN request";
    }
    # A plugin whose program came from `PATH` or from elsewhere on the machine is
    # the one thing in a build that reading the book's own repository does not
    # show you. `grimoire plugins` lists all of them; this says the ones worth
    # noticing without being asked.
    for (def concern in plugin.concerns($c)) {
        $out[] = $concern;
    }
    return $out;
}

/**
 * Build the site: render every chapter, write the theme stylesheet, the runtime,
 * and the search index, copy the source tree's other files across, and render
 * the PDF when the configuration asks for one. Chapters render in parallel, one
 * task per CPU by default.
 * @param c {config.Config} the book configuration
 * @return {Report} what was written
 * @throws {Error} when the source directory is absent or a chapter fails to render;
 *   kind "grimoire" listing every broken in-page link (`file:line:col: #id -> ...`),
 *   once every chapter is rendered
 */
export func run(c as config.Config) as Report {
    if (not fs.isDir($c.srcDir)) {
        throw Error{
            kind: "grimoire",
            message: "source directory not found: " + $c.srcDir,
            file: $c.srcDir,
            line: 0,
            col: 0
        };
    }
    def entries as list of summary.Entry init summary.load($c.srcDir);
    def pages as list of summary.Entry init requirePages($c, $entries);
    # Preprocessors run here, on this task, before anything is spawned: they see
    # the resolved outline, and everything downstream - the render, the search
    # index, the PDF - reads the chapters they hand back rather than the files on
    # disk. `contentDir` is the only thing that changes; assets and images still
    # come from the source tree.
    $c.contentDir = plugin.preprocess($c, $entries, $pages);
    def records as list of search.Record;
    def written as int init 0;
    # Before anything is created, so a refusal leaves the directory exactly as it
    # was found.
    def pruned as int init prune($c);
    fs.mkdirAll($c.outDir);
    # The sidebar and the pager labels are Markdown. Render them once here rather
    # than once per chapter: on a book this size that is the difference between
    # a few hundred Markdown parses and a few tens of thousands. A book with no
    # sidebar skips the outline pass entirely; the pager labels are still needed.
    def items as list of layout.NavItem;
    if (config.showsNav($c)) {
        $items = layout.navItems($entries, $c.sectionNumbers);
    }
    def labels as list of string;
    for (def e in $pages) {
        $labels[] = content.inline($e.title);
    }
    def brand as layout.Brand init resolveBrand($c);
    prepareDirs($c, $pages);
    # The PDF is one long serial layout - the parse and page flow inside the
    # `markdown` module, which cannot be split across tasks. Starting it here
    # rather than after the site means it overlaps the parallel chapter render
    # instead of queueing behind it, so `--pdf` costs about max(site, pdf)
    # instead of their sum. It writes a different file, so nothing races.
    def pdfTasks as list of task of int;
    if ($c.pdf) {
        note($c, "  pdf     laying out " + $c.pdfOutput + " (alongside the site)");
        # The chapters as the preprocessors above left them: the layout reads
        # the same scratch tree the site does, which outlives this task.
        $pdfTasks[] = spawn {
            return layoutPdf($c, $entries);
        };
    }
    def jobs as int init workerCount($c, len($pages));
    def buckets as list of list of int init assignWork($c, $pages, $jobs);
    # No `grimoire:` prefix here - that one is reserved for warnings on stderr, and
    # a progress header wearing it would read like something had gone wrong.
    note(
        $c,
        "building " + $c.srcDir + " -> " + $c.outDir + " (theme " + $c.theme + ", " +
            plural(len($pages), "chapter", "chapters") + ", " +
            plural($jobs, "job", "jobs") + ")");
    def workers as list of task of Slice;
    for (def w in 0..$jobs) {
        def mine as list of int init $buckets[$w];
        $workers[] = spawn {
            return renderSlice($c, $pages, $labels, $items, $brand, $mine);
        };
    }
    def gathered as Gathered init awaitWorkers($workers, len($pages));
    $written = $written + $gathered.written;
    $records = $gathered.records;
    note($c, "  assets  stylesheet, runtime" + searchNote($c));
    $written = $written +
        writeFile(path.join($c.outDir, "assets/grimoire.css"), theme.stylesheetFor($c.theme));
    $written = $written + copyThemeFiles($c);
    $written = $written + writeFile(path.join($c.outDir, "assets/grimoire.js"), assets.runtime());
    if ($c.search) {
        $written = $written +
            writeFile(path.join($c.outDir, "assets/search-index.js"), search.script($records));
    }
    # The same records, plus the outline, for a reader that is a program. Static
    # files rather than a service: a published book is machine-readable the
    # moment it is deployed, with nothing running anywhere.
    if ($c.agents) {
        $written = $written +
            writeFile(path.join($c.outDir, agents.indexFile()), agents.index($c, $records));
        $written = $written +
            writeFile(path.join($c.outDir, agents.llmsFile()), agents.llms($c, $entries, $pages));
    }
    # A book whose outline never lands on the site root still needs a landing page,
    # and it is rewritten on every build: the first chapter, the title, or the
    # outline order can all have changed since the last run.
    if (not rendersRoot($pages)) {
        $written = $written +
            writeFile(path.join($c.outDir, "index.html"), redirect($c, $pages[0].out));
    }
    def warnings as list of string init buildWarnings($c);
    def copied as int init copyAssets($c);
    note($c, "  copied  " + plural($copied, "file", "files") + " from " + $c.srcDir);
    def pdfBytes as int init 0;
    for (def pdfTask in $pdfTasks) {
        $pdfBytes = task.wait($pdfTask);
        $written = $written + $pdfBytes;
    }
    # Renderers run last: what they are given is the book already built, site and
    # PDF both on disk.
    for (def result in plugin.render($c, $entries, $pages)) {
        note($c, "  render  " + $result.name + rendered($result.written));
        for (def warning in $result.warnings) {
            $warnings[] = $result.name + ": " + $warning;
        }
    }
    # After the renderers, which read the same chapters the site did.
    plugin.discard($c, $c.contentDir);
    return Report{
        pages: len($pages),
        assets: $copied,
        records: len($records),
        written: $written,
        warnings: $warnings,
        pdfBytes: $pdfBytes,
        pruned: $pruned
    };
}

/**
 * Render just the PDF, without rebuilding the site.
 * @param c {config.Config} the book configuration
 * @param entries {list of summary.Entry} the book outline
 * @return {int} the size of the written PDF, in bytes
 * @throws {Error} when the document cannot be laid out
 */
export func writePdf(c as config.Config, entries as list of summary.Entry) as int {
    # `grimoire pdf` builds the same book as `grimoire build`, so the chapters
    # reach the layout through the same preprocessors.
    $c.contentDir = plugin.preprocess($c, $entries, requirePages($c, $entries));
    defer plugin.discard($c, $c.contentDir);
    return layoutPdf($c, $entries);
}

# layoutPdf writes the PDF from chapters already preprocessed: `run` hands it
# the scratch tree its own preprocessors wrote, so a plugin runs once per build
# rather than once for the site and again for the PDF.
func layoutPdf(c as config.Config, entries as list of summary.Entry) {
    def target as string init path.join($c.outDir, $c.pdfOutput);
    def dir as string init path.dir($target);
    if ($dir != "" and $dir != ".") {
        fs.mkdirAll($dir);
    }
    def data as bytes init pdfbook.render($c, $entries);
    fs.writeBytes($target, $data);
    return len($data);
}

/**
 * Load the outline for a configuration, for callers that need it without
 * running a full build (the PDF-only path).
 * @param c {config.Config} the book configuration
 * @return {list of summary.Entry} the outline
 */
export func outline(c as config.Config) as list of summary.Entry {
    return summary.load($c.srcDir);
}

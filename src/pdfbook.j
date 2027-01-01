# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * The printable build: the whole book as one paginated PDF, each chapter parsed
 * by the `markdown` module and the book laid out by `doctree` over `pdf`.
 *
 * The work here is turning a pile of independent pages into one document. Every
 * chapter owns a level-one heading, which would flatten the book into a list of
 * peers, so chapter headings are demoted one level and the part headings from
 * `SUMMARY.md` take their place at the top - giving the PDF outline the same
 * part / chapter / section shape the sidebar has. A cover page carries the
 * title, authors, and build date, and the document Info dictionary is filled in
 * so the file identifies itself in a reader.
 * @module pdfbook
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use io;
use os;
use strings;
use convert;
use regex;
use maps;
use lists;
use fs;
use path;
use time;
use encoding;
use math;

import "markdown.j" as markdown;
import "doctree.j" as doctree;
import "pdf.j" as pdf;
import "./config.j" as config;
import "./locale.j" as locale;
import "@jennifer/themes/colour.j" as colour;
import "@jennifer/themes/model.j" as model;
import "./theme.j" as theme;
import "./summary.j" as summary;
import "./util.j" as util;
import "./mathml.j" as mathml;
import "./keycap.j" as keycap;

# How far the page-number footer sits from the bottom edge, in points. Inside the
# 48-point page margin, so it never collides with the text block above it.
def const FOOTER_MARGIN as int init 30;

# A4 and US Letter in PDF points, the two sizes the configuration offers.
def const A4_WIDTH as int init 595;
def const A4_HEIGHT as int init 842;
def const LETTER_WIDTH as int init 612;
def const LETTER_HEIGHT as int init 792;

# --- text sanitising ------------------------------------------------
#
# The standard-14 PDF fonts encode WinAnsi (windows-1252), which covers Latin-1
# plus the typographic quotes, dashes, ellipsis, and bullet - but not arrows, box
# drawing, or check marks, all of which turn up in technical prose. Rather than
# let one arrow abort a whole book, transliterate what has an obvious ASCII
# reading and replace the rest with a question mark.
#
# WinAnsi also leaves out most of Europe. It covers the French, German and
# Spanish letters and stops there, which leaves Polish, Czech, Hungarian,
# Turkish, Croatian, Romanian, Latvian and Lithuanian with no alphabet to print
# in. Latin Extended-A holds those, and every character in it is a Latin letter
# with a diacritic, so the reading is the letter without it: `Zwykły tekst`
# prints as `Zwykly tekst`. That is not the Polish the author wrote, but it is
# their book rather than a page of question marks, and it is what a passport does
# with the same name.
#
# The pass is layered so the common case costs one call: try the whole document,
# then fall back to the offending line, then to the offending rune. Practically
# every line is clean, so the per-rune loop - which would be far too slow over
# megabytes of Markdown - only ever runs on the handful of lines that need it.

def const CODEC as string init "windows-1252";

def const TRANSLITERATIONS as map of string to string init {
    "←": "<-",
    "→": "->",
    "↔": "<->",
    "⇐": "<=",
    "⇒": "=>",
    "⇔": "<=>",
    "↑": "^",
    "↓": "v",
    "↵": "\\n",
    "⏎": "\\n",
    "≤": "<=",
    "≥": ">=",
    "≠": "!=",
    "≡": "==",
    "≈": "~=",
    "∞": "inf",
    "−": "-",
    "─": "-",
    "━": "-",
    "│": "|",
    "┃": "|",
    "┌": "+",
    "┐": "+",
    "└": "+",
    "┘": "+",
    "├": "+",
    "┤": "+",
    "┬": "+",
    "┴": "+",
    "┼": "+",
    "═": "=",
    "║": "|",
    "✓": "yes",
    "✔": "yes",
    "✗": "no",
    "✘": "no",
    "✅": "yes",
    "❌": "no",
    "❤": "<3",
    "♥": "<3",
    "★": "*",
    "☆": "*",
    "▶": ">",
    "◀": "<",
    "●": "*",
    "■": "*",
    "␣": "_",
    "α": "alpha",
    "β": "beta",
    "γ": "gamma",
    "δ": "delta",
    "θ": "theta",
    "λ": "lambda",
    "π": "pi",
    "σ": "sigma",
    "φ": "phi",
    "ω": "omega",
    # Latin Extended-A, less the seven letters WinAnsi already draws, plus the
    # two Romanian pairs from Extended-B that a cedilla is often mistaken for.
    # The reading is the base letter: the diacritic is what the font cannot
    # carry, and dropping it leaves a word a reader still recognises. The four
    # that are not a letter plus a mark say so where they sit.
    "Ā": "A",
    "ā": "a",
    "Ă": "A",
    "ă": "a",
    "Ą": "A",
    "ą": "a",
    "Ć": "C",
    "ć": "c",
    "Ĉ": "C",
    "ĉ": "c",
    "Ċ": "C",
    "ċ": "c",
    "Č": "C",
    "č": "c",
    "Ď": "D",
    "ď": "d",
    "Đ": "D", # stroke, not a mark: Croatian and Vietnamese
    "đ": "d",
    "Ē": "E",
    "ē": "e",
    "Ĕ": "E",
    "ĕ": "e",
    "Ė": "E",
    "ė": "e",
    "Ę": "E",
    "ę": "e",
    "Ě": "E",
    "ě": "e",
    "Ĝ": "G",
    "ĝ": "g",
    "Ğ": "G",
    "ğ": "g",
    "Ġ": "G",
    "ġ": "g",
    "Ģ": "G",
    "ģ": "g",
    "Ĥ": "H",
    "ĥ": "h",
    "Ħ": "H",
    "ħ": "h",
    "Ĩ": "I",
    "ĩ": "i",
    "Ī": "I",
    "ī": "i",
    "Ĭ": "I",
    "ĭ": "i",
    "Į": "I",
    "į": "i",
    "İ": "I",
    "ı": "i",
    "Ĳ": "IJ", # a ligature, so two letters
    "ĳ": "ij",
    "Ĵ": "J",
    "ĵ": "j",
    "Ķ": "K",
    "ķ": "k",
    "ĸ": "k",
    "Ĺ": "L",
    "ĺ": "l",
    "Ļ": "L",
    "ļ": "l",
    "Ľ": "L",
    "ľ": "l",
    "Ŀ": "L",
    "ŀ": "l",
    "Ł": "L",
    "ł": "l",
    "Ń": "N",
    "ń": "n",
    "Ņ": "N",
    "ņ": "n",
    "Ň": "N",
    "ň": "n",
    "ŉ": "'n", # the apostrophe is part of the letter
    "Ŋ": "Ng", # eng, a letter of its own in Sami
    "ŋ": "ng",
    "Ō": "O",
    "ō": "o",
    "Ŏ": "O",
    "ŏ": "o",
    "Ő": "O",
    "ő": "o",
    "Ŕ": "R",
    "ŕ": "r",
    "Ŗ": "R",
    "ŗ": "r",
    "Ř": "R",
    "ř": "r",
    "Ś": "S",
    "ś": "s",
    "Ŝ": "S",
    "ŝ": "s",
    "Ş": "S",
    "ş": "s",
    "Ţ": "T",
    "ţ": "t",
    "Ť": "T",
    "ť": "t",
    "Ŧ": "T",
    "ŧ": "t",
    "Ũ": "U",
    "ũ": "u",
    "Ū": "U",
    "ū": "u",
    "Ŭ": "U",
    "ŭ": "u",
    "Ů": "U",
    "ů": "u",
    "Ű": "U",
    "ű": "u",
    "Ų": "U",
    "ų": "u",
    "Ŵ": "W",
    "ŵ": "w",
    "Ŷ": "Y",
    "ŷ": "y",
    "Ź": "Z",
    "ź": "z",
    "Ż": "Z",
    "ż": "z",
    "ſ": "s",
    "Ș": "S",
    "ș": "s",
    "Ț": "T",
    "ț": "t"
};

# encodable reports whether the PDF font encoding can carry the whole string.
func encodable(s as string) {
    try {
        def probe as bytes init encoding.encode(CODEC, $s);
        return len($probe) >= 0;
    } catch (e) {
        return false;
    }
}

# Codepoints that carry no glyph of their own: the emoji and text variation
# selectors, a zero-width joiner or space, a byte-order mark. They have no ASCII
# reading because they say nothing on their own - the character they modify does.
# Dropping them beats printing a question mark for something that was invisible
# to begin with.
func invisible(ch as string) {
    def cp as int init convert.toCodepoint($ch);
    return $cp == 0xFE0E or $cp == 0xFE0F or $cp == 0x200B or $cp == 0x200D or $cp == 0xFEFF;
}

func asciiFor(ch as string) {
    if (maps.has(TRANSLITERATIONS, $ch)) {
        return TRANSLITERATIONS[$ch];
    }
    if (invisible($ch)) {
        return "";
    }
    return "?";
}

func sanitizeLine(line as string) {
    if (encodable($line)) {
        return $line;
    }
    def out as list of string;
    for (def ch in strings.chars($line)) {
        if (encodable($ch)) {
            $out[] = $ch;
        } else {
            $out[] = asciiFor($ch);
        }
    }
    return strings.join($out, "");
}

/**
 * Replace every character the PDF font encoding cannot carry with an ASCII
 * reading, so a stray arrow or box-drawing rune cannot abort the whole render.
 * @param text {string} the text to sanitise
 * @return {string} text the standard-14 fonts can encode
 */
export func sanitize(text as string) as string {
    if (encodable($text)) {
        return $text;
    }
    def out as list of string;
    for (def line in strings.split($text, "\n")) {
        $out[] = sanitizeLine($line);
    }
    return strings.join($out, "\n");
}

# quotePrefix returns a line's leading blockquote markers (`> `, `> > `), which
# have to come off before the line can be read as anything else. A fenced block
# written inside a blockquote carries the marker on every line, the fences
# included - miss that and the fence is never recognised, and the code inside it
# gets rewritten as if it were prose.
func quotePrefix(line as string) {
    def out as list of string;
    for (def ch in strings.chars($line)) {
        if ($ch == ">" or $ch == " " or $ch == "\t") {
            $out[] = $ch;
            continue;
        }
        break;
    }
    def prefix as string init strings.join($out, "");
    if (not strings.contains($prefix, ">")) {
        return "";
    }
    return $prefix;
}

# fenceAt reports whether a line opens or closes a fenced code block, inside a
# blockquote or not. Headings and rules inside a fence are content, not
# structure, so every transform below has to know where the fences are.
func fenceAt(line as string) {
    def t as string init strings.trim($line);
    def prefix as string init quotePrefix($t);
    if ($prefix != "") {
        $t = strings.trim($t[len($prefix)..len($t)]);
    }
    return strings.startsWith($t, "```") or strings.startsWith($t, "~~~");
}

# headingLevel returns the ATX heading depth of a line, or 0 when it is not a
# heading.
func headingLevel(line as string) {
    def n as int init 0;
    for (def ch in strings.chars($line)) {
        if ($ch == "#") {
            $n = $n + 1;
        } else {
            break;
        }
    }
    if ($n == 0 or $n > 6) {
        return 0;
    }
    def rest as string init $line[$n..len($line)];
    if ($rest == "" or strings.startsWith($rest, " ")) {
        return $n;
    }
    return 0;
}

# --- links and images in print --------------------------------------
#
# The PDF layout does not nest inline spans, so a link inside `**bold**` arrives
# as flat text and is typeset as the literal `[label](target.md)`. Rewriting the
# links before layout fixes that, and is the right call for print anyway: a
# cross-reference to another chapter is not clickable on paper, so it should read
# as its label alone, while an external URL is worth keeping in parentheses
# because the URL is the only way a reader can follow it.
#
# An image is left exactly as written, because the layout can now draw one: it is
# handed the bytes for every picture in the book and falls back to the bracketed
# alt text for anything it was not given. What the image needs from this pass is
# the other thing - its target resolved from chapter-relative to book-relative,
# since the whole book is laid out as one document with one map of pictures, and
# two chapters may each write `images/plot.png` meaning two different files.

# An image: the alt text, the target, and an optional quoted title, each captured
# so the span can be rebuilt around a different target.
def const IMAGE as string init '!\[([^\]]*)\]\(([^)\s]+)((?:\s+"[^"]*")?)\)';

# An inline link: a bracketed label, and a target with an optional quoted title.
# Neither pattern carries the `!` an image opens with - images are stepped over
# rather than matched, see printLinks.
def const LINK_INTERNAL as string init '\[([^\]]*)\]\(' +
    '(?:[^)\s]*\.md(?:#[^)\s]*)?|#[^)\s]*)(?:\s+"[^"]*")?\)';
def const LINK_OTHER as string init '\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)';

# bookPath resolves one image target against the directory of the chapter that
# wrote it. Anything that does not name a file in the book - a URL, a data URI, a
# site-absolute path - is left alone, and so is every target when the caller has
# no directory to resolve against.
func bookPath(dir as string, url as string) {
    if ($dir == "" or util.isExternal($url) or strings.startsWith($url, "/") or
        strings.startsWith($url, "data:")) {
        return $url;
    }
    return path.join($dir, $url);
}

# resolveImages rewrites the target of every image on a line, and touches nothing
# else on it.
func resolveImages(line as string, dir as string) {
    if ($dir == "") {
        return $line;
    }
    def spans as list of regex.Match init regex.findAll(IMAGE, $line);
    if (len($spans) == 0) {
        return $line;
    }
    def out as list of string;
    def at as int init 0;
    for (def m in $spans) {
        $out[] = $line[$at..$m.start];
        $out[] = "![" + $m.groups[0] + "](" + bookPath($dir, $m.groups[1]) + $m.groups[2] + ")";
        $at = $m.end;
    }
    $out[] = $line[$at..len($line)];
    return strings.join($out, "");
}

# linksIn rewrites the links in one stretch of a line, which is where the two
# patterns above are safe to run.
func linksIn(part as string) {
    def out as string init regex.replace(LINK_INTERNAL, $part, "$1");
    return regex.replace(LINK_OTHER, $out, "$1 ($2)");
}

# printLinks rewrites the links on a line while leaving its images whole. Both
# link patterns match the `[alt](url)` inside an image otherwise: an image target
# is never a `.md` file, so it falls through to the general pattern and collects
# its own path, printing `alt (screenshots/x.png)`. Stepping over the image spans
# is what keeps them out of it. RE2 has no lookbehind, so there is no pattern for
# "a `[` with no `!` before it", and a prefix like `(^|[^!])` would swallow the
# character that separates two adjacent links.
func printLinks(line as string) {
    if (not strings.contains($line, "](")) {
        return $line;
    }
    def spans as list of regex.Match init regex.findAll(IMAGE, $line);
    if (len($spans) == 0) {
        return linksIn($line);
    }
    def out as list of string;
    def at as int init 0;
    for (def m in $spans) {
        $out[] = linksIn($line[$at..$m.start]);
        $out[] = $m.text;
        $at = $m.end;
    }
    $out[] = linksIn($line[$at..len($line)]);
    return strings.join($out, "");
}

/**
 * Apply every print-only inline rewrite to one line: links resolved for paper,
 * image targets resolved against the chapter that wrote them, and nothing else -
 * the layout nests inline spans itself, and hard-folds a token too wide for its
 * column, so neither needs help here. Exported so the rewrite can be exercised
 * directly, since it is the one place a bad pattern mangles prose rather than
 * failing loudly.
 * @param line {string} one line of Markdown, outside any fenced code block
 * @param dir {string} the chapter's directory within the source tree, relative
 *     and without a trailing slash (`""` to leave image targets alone)
 * @return {string} the rewritten line
 */
export func printLine(line as string, dir as string) as string {
    def parts as list of string init codeSplit($line);
    for (def i in 0..len($parts)) {
        if ($i % 2 == 0) {
            $parts[$i] = printLinks(resolveImages($parts[$i], $dir));
        }
    }
    return strings.join($parts, "");
}

/**
 * Split a line at its code spans: the even entries are the text between them,
 * the odd ones the spans themselves, backticks included, so joining the list
 * gives the line back. A span opens at a run of backticks and closes at the
 * next run of the same length; a run with no partner is text, as is a backtick
 * escaped by a backslash. What a code span holds is code, not markup, so the
 * print rewrites and the image scan leave it alone. A span that continues on
 * the next line is not seen; each line is split on its own.
 * @param line {string} one line of Markdown
 * @return {list of string} text, span, text, ..., text (always an odd count)
 */
export func codeSplit(line as string) as list of string {
    if (not strings.contains($line, "`")) {
        return [$line];
    }
    def cs as list of string init strings.chars($line);
    def n as int init len($cs);
    def out as list of string;
    def start as int init 0;
    def i as int init 0;
    while ($i < $n) {
        if ($cs[$i] == "\\") {
            $i = $i + 2;
            continue;
        }
        if ($cs[$i] != "`") {
            $i = $i + 1;
            continue;
        }
        def j as int init $i;
        while ($j < $n and $cs[$j] == "`") {
            $j = $j + 1;
        }
        def close as int init closingRun($cs, $j, $j - $i);
        if ($close < 0) {
            $i = $j;
            continue;
        }
        $out[] = strings.join($cs[$start..$i], "");
        $out[] = strings.join($cs[$i..$close], "");
        $start = $close;
        $i = $close;
    }
    $out[] = strings.join($cs[$start..$n], "");
    return $out;
}

# closingRun is the end of the first run of exactly `size` backticks at or after
# `from`, or -1.
func closingRun(cs as list of string, from as int, size as int) as int {
    def k as int init $from;
    def n as int init len($cs);
    while ($k < $n) {
        if ($cs[$k] != "`") {
            $k = $k + 1;
            continue;
        }
        def m as int init $k;
        while ($m < $n and $cs[$m] == "`") {
            $m = $m + 1;
        }
        if ($m - $k == $size) {
            return $m;
        }
        $k = $m;
    }
    return -1;
}

# prepare demotes a chapter's headings by `by` levels, resolves its links for
# paper and its image targets against `dir` - the chapter's own directory, since
# the book is laid out as one document - and leaves everything else exactly as
# written.
#
# "Exactly as written" is load-bearing: every line keeps its own indentation.
# Reflowing a paragraph here - gathering its lines and trimming each one - would
# strip the indent from a continuation line, and an indented continuation that
# loses its indent stops belonging to its list item and becomes a paragraph of
# its own, stranded between the items. The layout reflows paragraphs anyway.
func prepare(md as string, by as int, dir as string) {
    def out as list of string;
    def inFence as bool init false;
    # Transliterate before the layout sees the text: the module substitutes a
    # single character for anything it cannot encode, which turns an arrow into
    # `?`, while `->` says what the arrow said.
    def source as string init sanitize($md);
    for (def line in strings.split($source, "\n")) {
        if (fenceAt($line)) {
            $inFence = not $inFence;
            $out[] = $line;
            continue;
        }
        # Inside a fence every line is content: no rewrite, and no folding either -
        # the layout folds a code line to the column width itself.
        if ($inFence) {
            $out[] = $line;
            continue;
        }
        def level as int init headingLevel($line);
        if ($level > 0) {
            def target as int init $level + $by;
            if ($target > 6) {
                $target = 6;
            }
            $out[] = strings.replicate("#", $target) +
                printLine($line[$level..len($line)], $dir);
            continue;
        }
        # Every other line keeps its own shape, indentation included: the layout
        # reflows paragraphs itself, and an indented line is how a continuation
        # stays inside the list item it belongs to.
        $out[] = printLine($line, $dir);
    }
    return strings.join($out, "\n");
}

# hasTitle reports whether a chapter carries its own level-one heading; one that
# does not gets its outline title inserted, so no chapter lands in the PDF
# unlabelled.
func hasTitle(md as string) {
    def inFence as bool init false;
    for (def line in strings.split($md, "\n")) {
        if (fenceAt($line)) {
            $inFence = not $inFence;
            continue;
        }
        if (not $inFence and headingLevel($line) == 1) {
            return true;
        }
    }
    return false;
}

# coverText prepares one configured value for the cover, which is assembled as
# Markdown and then parsed like any other page.
#
# The angle brackets matter. `mplx <mplx@jennifer-lang.dev>` is the conventional way to
# write a name and an address, and it is also a CommonMark email autolink - so
# left alone it parses as a link and the brackets vanish, leaving `mplx
# mplx@jennifer-lang.dev` on the title page. A backslash escape is no help here, since
# the module emits `\<` literally; a character reference is, because the parser
# resolves one back to the character it names.
#
# `&` goes first, or escaping it afterwards would corrupt the `&lt;` just written.
func coverText(value as string) {
    def out as string init strings.replace($value, "&", "&amp;");
    $out = strings.replace($out, "<", "&lt;");
    return strings.replace($out, ">", "&gt;");
}

# cover is the first page: title, description, authors, and the build date.
func cover(c as config.Config) {
    def out as list of string;
    $out[] = "# " + coverText($c.title);
    $out[] = "";
    if ($c.description != "") {
        $out[] = "*" + coverText($c.description) + "*";
        $out[] = "";
    }
    def authors as string init config.authorCredit($c);
    if ($authors != "") {
        $out[] = "**" + coverText($authors) + "**";
        $out[] = "";
    }
    # The build date, and only the build date: the tool credit belongs in the
    # document metadata, not on the reader's title page.
    $out[] = time.format(time.now(), "%Y-%m-%d");
    $out[] = "";
    return strings.join($out, "\n");
}

# The layout's page-break directive: a raw HTML comment on a line of its own,
# which the Markdown module parses into a page_break node. A comment because the
# same source still has to render as HTML, where a browser shows nothing.
def const PAGE_BREAK as string init "<!-- pagebreak -->";

# excluded reports whether a chapter is one the book keeps out of print.
#
# A pattern is a source path relative to `src`, matched exactly; one ending in
# `/` excludes everything beneath it. That is deliberately less than a glob: the
# thing being named is a chapter or a section of the outline, and both are
# already paths.
#
# The case this exists for is a section that is worth having on the site and
# worth not having on paper - a generated API reference of several hundred pages
# of tables, a coverage report - where the alternative is building the book twice
# and rendering the PDF from the smaller one.
func excluded(c as config.Config, src as string) {
    def rel as string init strings.replace($src, "\\", "/");
    for (def pattern in $c.pdfExclude) {
        if ($pattern == "") {
            continue;
        }
        if (strings.endsWith($pattern, "/")) {
            if (strings.startsWith($rel, $pattern)) {
                return true;
            }
            continue;
        }
        if ($rel == $pattern) {
            return true;
        }
    }
    return false;
}

/**
 * One piece of the printed book: the cover, a part heading, or a chapter, as the
 * Markdown `render` parses on its own.
 * @field src {string} the chapter's source path relative to `src`, "" for the
 *     cover and a part heading
 * @field text {string} the piece's Markdown, already prepared for print
 */
export def struct Piece {
    src as string,
    text as string
};

/**
 * Assemble the whole book for the PDF layout - a cover, then each part heading,
 * then each chapter - as a list of pieces, each parsed on its own by `render`.
 *
 * Parsing a piece at a time is what keeps a book inside `markdown.parse`'s
 * document caps (200,000 nodes, 4,194,304 characters): they bound one chapter
 * rather than the whole book. It also gives print the scope the site has:
 * footnotes and link reference definitions resolve within the chapter that
 * holds them, and a fence or HTML block left open at the end of a chapter does
 * not swallow the next one.
 *
 * Joined with a newline, the pieces are the book as one Markdown document. Each
 * chapter opens with a blank line, so that join stays clean too.
 *
 * `[pdf] exclude` drops chapters here rather than earlier, so the site keeps
 * them. A part whose chapters are all excluded is dropped with them - its
 * heading is held back until a chapter survives to sit under it, so the printed
 * book never carries a part title with nothing beneath it.
 *
 * Every chapter opens a page of its own, by one of two mechanisms.
 *
 * A chapter outside the parts - a prefix or suffix chapter, or every chapter in a
 * book with no parts at all - keeps its level-one heading, and the layout starts
 * a fresh page at every level-one heading. That is also what gives the cover a
 * page to itself.
 *
 * A part runs from its heading to the **next separator**, and `SUMMARY.md` has
 * no other way to say that the parts are over. Without that rule the promise
 * above was only half kept: the state was set at the first part heading and
 * never cleared, so a prefix chapter stayed at level one while an appendix
 * listed after the parts was demoted and page-broken as though it sat inside
 * the last one. A `---` between the parts and the suffix chapters ends the part
 * and puts them back where the sidebar already shows them.
 *
 * A chapter **under a part** is demoted one level, so the part heading can take
 * the top of the outline and the PDF bookmarks get the same part / chapter /
 * section shape the sidebar has. A demoted heading does not break the page, so
 * the break is asked for explicitly with a `<!-- pagebreak -->` directive. The
 * exception is the chapter that opens a part: the part heading is itself a
 * level-one heading and has just broken the page, and a second break there would
 * leave the part title alone on a sheet of its own.
 * @param c {config.Config} the book configuration
 * @param entries {list of summary.Entry} the book outline
 * @return {list of Piece} the cover, the part headings and the chapters, in order
 */
export func combine(c as config.Config, entries as list of summary.Entry) as list of Piece {
    def out as list of Piece;
    if ($c.pdfTitlePage) {
        $out[] = Piece{src: "", text: sanitize(cover($c))};
    }
    def underPart as bool init false;
    def opensPart as bool init false;
    def pendingPart as string init "";
    for (def e in $entries) {
        if ($e.kind == summary.partKind()) {
            $underPart = true;
            $opensPart = true;
            $pendingPart = $e.title;
            continue;
        }
        # A separator ends the part it follows. It is the only mark in a
        # `SUMMARY.md` that can say so, and the sidebar already draws it as a
        # rule between sections, so a book that wants suffix chapters after its
        # parts writes the `---` it would have written anyway.
        if ($e.kind == summary.separatorKind()) {
            $underPart = false;
            $opensPart = false;
            $pendingPart = "";
            continue;
        }
        if ($e.kind != summary.pageKind()) {
            continue;
        }
        def file as string init path.join(config.contentDir($c), $e.src);
        if (not fs.isFile($file)) {
            continue;
        }
        if (excluded($c, $e.src)) {
            if ($c.verbose) {
                io.printf("  skipped %s (excluded from the PDF)\n", $e.src);
            }
            continue;
        }
        # The part heading goes out only now that a chapter survives to sit under
        # it.
        if ($pendingPart != "") {
            $out[] = Piece{src: "", text: sanitize("\n# " + $pendingPart + "\n")};
            $pendingPart = "";
        }
        def shift as int init 0;
        if ($underPart) {
            $shift = 1;
        }
        if ($c.verbose) {
            io.printf("  chapter %s\n", $e.src);
        }
        def source as string init fs.readString($file);
        def lines as list of string init [""];
        # A demoted chapter has to ask for its page; an undemoted one gets it from
        # its own level-one heading, and the first chapter of a part gets it from
        # the part heading above.
        if ($underPart and not $opensPart) {
            $lines[] = PAGE_BREAK;
            $lines[] = "";
        }
        $opensPart = false;
        if (not hasTitle($source)) {
            $lines[] = strings.replicate("#", 1 + $shift) + " " + $e.title;
            $lines[] = "";
        }
        $lines[] = prepare($source, $shift, path.dir($e.src));
        $out[] = Piece{src: $e.src, text: sanitize(strings.join($lines, "\n"))};
    }
    return $out;
}

# parsePiece parses one piece, naming the chapter in an error so a book that
# fails says where. The kind is kept, so a reached cap is still "limit".
func parsePiece(p as Piece) {
    try {
        return markdown.parse($p.text);
    } catch (e) {
        if ($p.src == "") {
            throw $e;
        }
        throw Error{kind: $e.kind, message: $p.src + ": " + $e.message};
    }
}

/**
 * Parse the book a piece at a time and hang every piece's top-level blocks off
 * one document root, for the single layout pass that numbers the pages and
 * builds the outline. A block never spans two pieces, so the tree is the one a
 * single parse of the joined text would give wherever that text needs nothing
 * from another chapter: the footnotes and link reference definitions a chapter
 * defines are its own, and its notes print at its end.
 *
 * The caps that still bound the whole book are the layout's: `doctree` refuses
 * a tree of over 500,000 nodes at render time.
 * @param pieces {list of Piece} the book, as `combine` assembles it
 * @return {doctree.Node} the document root
 * @throws {Error} kind "limit" when one piece is past a `markdown.parse` cap, or
 *     "markdown"; either names the chapter
 */
export func parseBook(pieces as list of Piece) as doctree.Node {
    def blocks as list of doctree.Node;
    for (def p in $pieces) {
        def tree as doctree.Node init parsePiece($p);
        for (def block in $tree.children) {
            $blocks[] = $block;
        }
    }
    # An empty document to hang them off, rather than a hand-built Node: the
    # struct is the module's, and this cannot fall behind a field it gains.
    def doc as doctree.Node init markdown.parse("");
    $doc.children = $blocks;
    return $doc;
}

# The Grimoire credit, carried in the PDF metadata rather than on the title page.
# `Creator` is where a generator signs its work and `Producer` names what wrote
# the bytes; both are Grimoire here, since it is the tool in both roles.
def const GRIMOIRE_URL as string init "https://grimoire.jennifer-lang.dev/";
def const PDF_CREDIT as string init "Made with Grimoire - " + GRIMOIRE_URL;

# fillOf turns a palette colour into a layout fill.
func fillOf(hex as string) {
    def c as colour.Rgb init colour.parse($hex);
    return doctree.rgb($c.r, $c.g, $c.b);
}

# tintOf turns a palette colour into a fill mixed toward white, for a bar that
# has to sit behind black text.
func tintOf(hex as string, percent as int) {
    def c as colour.Rgb init colour.tint(colour.parse($hex), $percent);
    return doctree.rgb($c.r, $c.g, $c.b);
}

# options builds the layout options: the configured paper size, tighter margins
# than the module default (a reference book wants the width), heading bars and a
# table header band drawn from the book's own theme, and the document metadata.
#
# The theme's **light** palette is the one used: paper is white, so the dark
# palette's near-black surfaces would print as slabs of toner. Heading bars are
# the accent mixed toward white, deepest at level one, so the hierarchy reads at
# a glance and each theme keeps its identity in print.
/**
 * The layout options for a book: paper size, margins, fonts, the theme-derived
 * heading and table fills, and the document metadata. Exported so a build can be
 * timed phase by phase without reaching into the module.
 * @param c {config.Config} the book configuration
 * @return {doctree.PdfOptions} the layout options
 */
export func pdfOptions(c as config.Config) as doctree.PdfOptions {
    return options($c);
}

func options(c as config.Config) {
    def opts as doctree.PdfOptions init doctree.pdfDefaults();
    $opts.imageDpi = $c.pdfImageDpi;
    $opts.pageWidth = A4_WIDTH;
    $opts.pageHeight = A4_HEIGHT;
    if ($c.pdfPaper == "letter") {
        $opts.pageWidth = LETTER_WIDTH;
        $opts.pageHeight = LETTER_HEIGHT;
    }
    $opts.margin = 48;
    $opts.bodySize = 10;
    $opts.tablePad = 3;
    def light as model.Palette init theme.paper($c.theme).light;
    $opts.tableHeaderFill = fillOf($light.surfaceAlt);
    $opts.headingStyles = [
        doctree.headingStyle(tintOf($light.accent, 22)),
        doctree.headingStyle(tintOf($light.accent, 12)),
        doctree.headingStyle(tintOf($light.accent, 6)),
        doctree.headingStyle(fillOf($light.surface)),
        doctree.headingStyle(doctree.noFill()),
        doctree.headingStyle(doctree.noFill())
    ];
    # A blockquote gets a tinted panel and an accent bar down its left edge, and a
    # code block a panel with a hairline. Both are the theme's own colours, and
    # both are mixed well toward white: these sit behind black body text for whole
    # paragraphs at a time, so they have to read as a tint rather than as a band.
    $opts.quoteFill = tintOf($light.accent, 8);
    $opts.quoteRule = fillOf($light.accent);
    $opts.codeFill = fillOf($light.codeBg);
    $opts.codeBorder = fillOf($light.border);
    $opts.title = $c.title;
    $opts.author = config.authorLine($c);
    $opts.subject = $c.description;
    $opts.creator = PDF_CREDIT;
    $opts.producer = PDF_CREDIT;
    $opts.bookmarkLevel = $c.pdfBookmarkLevel;
    # What the layout calls a callout. The markers are the parser's to recognise
    # and the words are Grimoire's, so the printable book calls one what the site
    # calls it, in the book's own language.
    #
    # Sanitised here, and this is the one string that needs saying: every other
    # word on the page went through `prepare`, but a label is handed to the
    # layout as an option and never passes that way. Left raw, the module's own
    # fallback would substitute one `?` per character, so a Polish book would
    # print a transliterated sentence under a label full of question marks.
    def labels as map of string to string init locale.admonitionLabels();
    for (def kind in maps.keys($labels)) {
        $labels[$kind] = sanitize($labels[$kind]);
    }
    $opts.admonitionLabels = $labels;
    # The module substitutes this for anything the standard-14 fonts cannot
    # encode. Grimoire transliterates the characters worth keeping (an arrow, a
    # box-drawing rule) before the text ever gets here, so this is the last
    # resort for the rest, and a visible marker beats a silent hole.
    $opts.unencodable = "?";
    return $opts;
}

# gitOut runs one git command inside `dir` and returns its trimmed output, or ""
# when there is no answer to be had: git missing from the PATH, the directory not
# a repository, the command failing, or - on `jennifer-tiny`, which ships no
# `os/exec` - the call throwing outright. A version stamp is a nicety, and none of
# those is a reason to fail a build over it.
func gitOut(dir as string, args as list of string) {
    def argv as list of string init ["git", "-C", $dir];
    for (def a in $args) {
        $argv[] = $a;
    }
    try {
        def result as os.Result init os.run($argv);
        if ($result.exitCode != 0) {
            return "";
        }
        return strings.trim($result.stdout);
    } catch (e) {
        return "";
    }
}

# stamp reads one footer slot: an environment variable if the build sets one,
# otherwise git.
#
# The environment comes first because the place most likely to want a version
# stamp is the place least likely to be able to run git for it - a container
# build. The official Jennifer image carries no git at all, so a CI job that
# mounts its checkout and builds inside the image gets nothing out of
# `git describe`, while the runner outside it knows the answer perfectly well and
# can hand it over.
func stamp(name as string, dir as string, args as list of string) {
    def fromEnv as string init strings.trim(os.getEnv($name));
    if ($fromEnv != "") {
        return $fromEnv;
    }
    return gitOut($dir, $args);
}

# footerText fills the `{version}` and `{commit}` slots of the configured footer
# template from the book's own checkout.
#
# Exactly one of the two is ever non-empty: on a tagged commit the build has a
# version and the commit id is noise, and off a tag it has no version and the
# commit is the only thing that identifies the build. That is what lets one
# template cover both - `"Grimoire {version} Manual {commit}"` reads as
# "Grimoire 0.1.0 Manual" on a tag and "Grimoire Manual 0e173c1" off one - and
# why the result is squeezed afterwards, to close the gap the empty slot leaves.
#
# A leading `v` comes off the tag, so `v0.1.0` and `0.1.0` both print as 0.1.0.
func footerText(c as config.Config) {
    def describe as list of string init ["describe", "--tags", "--exact-match"];
    def tag as string init stamp("GRIMOIRE_VERSION", $c.srcDir, $describe);
    if (strings.startsWith($tag, "v")) {
        $tag = $tag[1..len($tag)];
    }
    def commit as string init "";
    if ($tag == "") {
        def head as list of string init ["rev-parse", "--short", "HEAD"];
        $commit = stamp("GRIMOIRE_COMMIT", $c.srcDir, $head);
    }
    # Raw strings: a cooked "..." would read `{version}` as an interpolation.
    def out as string init strings.replace($c.pdfFooterLeft, '{version}', $tag);
    return util.squeeze(strings.replace($out, '{commit}', $commit));
}

# footer draws the running page footer: the book's version stamp on the left, the
# page number on the right. Either side alone is enough to want one; neither
# means no footer at all.
#
# This is why the render below goes through `renderPdfDoc` rather than straight
# to bytes: a page number needs the total, and the total does not exist until the
# whole book has been laid out. The label sits inside the bottom margin, below the
# text block, in the theme's muted colour - a footer is for placing yourself, not
# for reading.
func footer(c as config.Config, doc as pdf.Document) {
    def left as string init "";
    if ($c.pdfFooterLeft != "") {
        $left = footerText($c);
    }
    def right as string init "";
    if ($c.pdfPageNumbers) {
        $right = "%page%/%pages%";
    }
    if ($left == "" and $right == "") {
        return $doc;
    }
    def label as pdf.PageLabel init pdf.pageLabel();
    $label.left = sanitize($left);
    $label.right = $right;
    $label.size = 8;
    $label.margin = FOOTER_MARGIN;
    def muted as colour.Rgb init colour.parse(theme.paper($c.theme).light.muted);
    $label.red = $muted.r;
    $label.green = $muted.g;
    $label.blue = $muted.b;
    return pdf.setFooter($doc, $label);
}

# --- pictures --------------------------------------------------------
#
# The layout draws a picture when it is handed the bytes, keyed by the target
# exactly as the combined document writes it - which is what the resolution in
# `prepare` is for - and falls back to the bracketed alt text for anything it was
# not given. So an SVG with no PNG beside it, a file that is not there, and a
# picture on another host all cost nothing here: they are simply not in the map,
# and the reader gets the caption instead of a hole.
#
# Nothing is fetched. A build makes no network request, and an image on another
# host is not a file this can read.

# What `pdf.loadImage` accepts. Tested on the name before the read rather than
# caught after the throw, so a book of SVG diagrams does not read every one of
# them into memory to find out.
def const RASTER as list of string init [".png", ".jpg", ".jpeg"];

func drawable(url as string) {
    def lower as string init strings.lower($url);
    for (def ext in RASTER) {
        if (strings.endsWith($lower, $ext)) {
            return true;
        }
    }
    return false;
}

# bookFile is where a book-relative target is on disk: under `_generated/` it is
# a file a preprocessor wrote into the scratch tree, anywhere else a file in the
# source tree.
func bookFile(c as config.Config, url as string) {
    def generated as string init config.generatedDir($c);
    def prefix as string init config.generatedName() + "/";
    def clean as string init path.clean($url);
    if ($generated != "" and strings.startsWith($clean, $prefix)) {
        return path.join($generated, $clean[len($prefix)..len($clean)]);
    }
    return path.join($c.srcDir, $clean);
}

# rasterFor is the file the printable book draws for a target, or "" for none.
# A PNG or a JPEG is drawn as itself. An SVG is not something the layout can
# draw, so a PNG of the same name beside it is drawn in its place: a book that
# ships a diagram both ways - a drawing tool's export, or a preprocessor that
# writes both - gets the picture on paper and the vector on the site.
func rasterFor(c as config.Config, url as string) {
    if (drawable($url)) {
        return bookFile($c, $url);
    }
    if (not strings.endsWith(strings.lower($url), ".svg")) {
        return "";
    }
    def sibling as string init bookFile($c, $url[..len($url) - len(".svg")] + ".png");
    if (not fs.isFile($sibling)) {
        return "";
    }
    return $sibling;
}

# imageTargets lists every image target in the book, in reading order and without
# the ones inside a fence or a code span: a chapter that *documents* the syntax
# writes `![alt](x.png)` as code, and loading that file would put bytes in the
# PDF that nothing ever draws, or stop the build when it does not exist.
func imageTargets(md as string) {
    def out as list of string;
    def inFence as bool init false;
    for (def line in strings.split($md, "\n")) {
        if (fenceAt($line)) {
            $inFence = not $inFence;
            continue;
        }
        if ($inFence or not strings.contains($line, "](")) {
            continue;
        }
        def parts as list of string init codeSplit($line);
        for (def i in 0..len($parts)) {
            if ($i % 2 != 0) {
                continue;
            }
            for (def m in regex.findAll(IMAGE, $parts[$i])) {
                $out[] = $m.groups[1];
            }
        }
    }
    return $out;
}

# pictures loads every drawable image the book refers to, once each, keyed by the
# target the document writes.
#
# Reading order, not map order. The map is handed to the layout, which registers
# a PDF resource per entry in the order it iterates, so building it from anything
# order-dependent - a directory listing, a set - would name the same picture
# differently on two runs and break the promise that `--jobs` cannot change a
# byte of the output.
#
# A picture the book names and the printable book would draw, but that is not
# there or cannot be read, stops the build: a page with a hole where a figure
# was is not the book that was written. An SVG with no PNG beside it is not such
# a picture; the layout cannot draw one, and the site carries it.
func pictures(c as config.Config, pieces as list of Piece) {
    def out as map of string to pdf.Image init {};
    def n as int init 0;
    for (def p in $pieces) {
        for (def url in imageTargets($p.text)) {
            if (maps.has($out, $url) or util.isExternal($url) or strings.startsWith($url, "/")) {
                continue;
            }
            def file as string init rasterFor($c, $url);
            if ($file == "") {
                continue;
            }
            $out[$url] = loadPicture($p.src, $url, $file, "img" + convert.toString($n));
            $n = $n + 1;
            if ($c.verbose) {
                io.printf("  image %s\n", $url);
            }
        }
    }
    return $out;
}

# loadPicture reads one picture for the layout, refusing one that is not there
# or that the layout cannot read. A generic kind passes through.
func loadPicture(chapter as string, url as string, file as string, name as string) as pdf.Image {
    if (not fs.isFile($file)) {
        refuseImage($chapter, $url, "no such file in the book");
    }
    try {
        return pdf.loadImage($name, fs.readBytes($file));
    } catch (e) {
        if (lists.contains(["limit", "timeout", "closed", "cancelled"], $e.kind)) {
            throw $e;
        }
        refuseImage($chapter, $url, "cannot be drawn: " + $e.message);
    }
    return pdf.loadImage($name, fs.readBytes($file));
}

# refuseImage stops the printable book over a picture it cannot draw.
func refuseImage(chapter as string, url as string, why as string) {
    def where as string init $chapter;
    if ($where == "") {
        $where = "the book";
    }
    throw Error{
        kind: "grimoire",
        message: $where + ": image " + $url + ": " + $why,
        file: $chapter,
        line: 0,
        col: 0
    };
}

/**
 * Render the book to PDF bytes.
 *
 * Each piece `combine` assembles is parsed on its own (`parseBook`) and the
 * blocks are laid out as one document, so the page numbers and the outline run
 * through the whole book. The parse is about a third of this build, the layout
 * another third.
 * @param c {config.Config} the book configuration
 * @param entries {list of summary.Entry} the book outline
 * @return {bytes} the PDF document
 * @throws {Error} kind "markdown" or "pdf" when a document cannot be laid out,
 *     "limit" when a chapter or the whole book is past a module's cap
 */
export func render(c as config.Config, entries as list of summary.Entry) as bytes {
    def pieces as list of Piece init combine($c, $entries);
    def opts as doctree.PdfOptions init options($c);
    $opts.images = pictures($c, $pieces);
    def tree as doctree.Node init printable(parseBook($pieces), $opts);
    return pdf.render(footer($c, doctree.renderPdfDoc($tree, $opts)));
}

# printable is the parsed book with its maths made printable. The layout draws
# text, not MathML, and drops raw HTML without a word, so each element becomes
# the TeX source it carries, in monospace: a code span inline, and centred lines
# for display maths. A key cap is a code span too, the nearest thing the layout
# has. A book with neither is handed back untouched.
func printable(book as doctree.Node, opts as doctree.PdfOptions) {
    def doc as doctree.Node init $book;
    if (keycap.holds($doc)) {
        $doc = keycap.rewrite($doc, "codespan");
    }
    if (not mathml.holds($doc)) {
        return $doc;
    }
    def column as float init convert.toFloat($opts.pageWidth - 2 * $opts.margin);
    def glyph as float init pdf.measureText($opts.monoFont, $opts.bodySize, "0");
    def chars as int init math.floor($column / $glyph);
    return mathml.rewrite($doc, "tex", $chars).node;
}

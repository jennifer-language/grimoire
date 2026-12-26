# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * The book outline: a `SUMMARY.md` parser in the mdBook shape (part headings,
 * nested list entries, prefix and suffix chapters, draft entries, separators)
 * and an automatic fallback that derives an outline by walking the source
 * directory when no `SUMMARY.md` is present. Both produce the same flat
 * `list of Entry`, which is all the sidebar, the page chain, and the PDF need.
 * @module summary
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use fs;
use path;
use convert;

import "./util.j" as util;

# The four things a line of a SUMMARY can contribute. A "draft" is an entry with
# a title but no target - mdBook's placeholder for a chapter not yet written; it
# shows in the sidebar, greyed out and unlinked.
def const PART as string init "part";
def const PAGE as string init "page";
def const DRAFT as string init "draft";
def const SEPARATOR as string init "separator";

/**
 * One line of the book outline.
 * @field kind {string} "part", "page", "draft", or "separator"
 * @field title {string} the display title (empty for a separator)
 * @field src {string} the source path relative to the source root (pages only)
 * @field out {string} the output path relative to the site root (pages only)
 * @field level {int} the nesting depth, 0 for a top-level entry
 * @field number {string} the dotted section number ("" when unnumbered)
 */
export def struct Entry {
    kind as string,
    title as string,
    src as string,
    out as string,
    level as int,
    number as string
};

/**
 * The kind constant for a part heading.
 * @return {string} "part"
 */
export func partKind() as string {
    return PART;
}

/**
 * The kind constant for a linked page.
 * @return {string} "page"
 */
export func pageKind() as string {
    return PAGE;
}

/**
 * The kind constant for a draft (titled but unlinked) entry.
 * @return {string} "draft"
 */
export func draftKind() as string {
    return DRAFT;
}

/**
 * The kind constant for a separator rule.
 * @return {string} "separator"
 */
export func separatorKind() as string {
    return SEPARATOR;
}

# indentOf counts the leading blanks of a line, a tab standing for four spaces -
# the unit mdBook itself uses when a SUMMARY mixes the two.
func indentOf(line as string) {
    def n as int init 0;
    for (def ch in strings.chars($line)) {
        if ($ch == " ") {
            $n = $n + 1;
        } elseif ($ch == "\t") {
            $n = $n + 4;
        } else {
            break;
        }
    }
    return $n;
}

# stripMarker removes a leading list marker (`-`, `*`, `+`, or `12.`) and returns
# the remainder, or "" when the line does not start with one.
func stripMarker(text as string) {
    if (strings.startsWith($text, "- ") or strings.startsWith($text, "* ") or
        strings.startsWith($text, "+ ")) {
        return strings.trim($text[2..len($text)]);
    }
    def digits as int init 0;
    for (def ch in strings.chars($text)) {
        if ($ch >= "0" and $ch <= "9") {
            $digits = $digits + 1;
        } else {
            break;
        }
    }
    if ($digits > 0 and strings.startsWith($text[$digits..len($text)], ". ")) {
        return strings.trim($text[$digits + 2..len($text)]);
    }
    return "";
}

# refuse stops the build over an outline line it cannot read as one.
func refuse(line as string, message as string) {
    throw Error{
        kind: "grimoire",
        message: "SUMMARY.md: " + $line + ": " + $message,
        file: "SUMMARY.md",
        line: 0,
        col: 0
    };
}

# linkParts pulls `[title](target)` apart into `[title, target]`, or returns an
# empty list when the text is not a Markdown link at all. Nested brackets in the
# title are not supported, matching the Markdown module's own inline scanner;
# parentheses in the target are, balanced, as Markdown reads them. A link with
# no closing parenthesis, or with anything after it, is an error: the line was
# meant as an entry, and part of it would be lost.
func linkParts(text as string) {
    def empty as list of string;
    if (not strings.startsWith($text, "[")) {
        return $empty;
    }
    def mid as int init strings.indexOf($text, "](");
    if ($mid < 0) {
        return $empty;
    }
    def depth as int init 1;
    def at as int init $mid + 2;
    def chars as list of string init strings.chars($text);
    while ($at < len($chars) and $depth > 0) {
        if ($chars[$at] == "(") {
            $depth = $depth + 1;
        } elseif ($chars[$at] == ")") {
            $depth = $depth - 1;
        }
        $at = $at + 1;
    }
    if ($depth > 0) {
        refuse($text, "the link target is not closed");
    }
    if (strings.trim(strings.join($chars[$at..len($chars)], "")) != "") {
        refuse($text, "text after the link; an entry is one link alone");
    }
    def title as string init strings.join($chars[1..$mid], "");
    def target as string init strings.join($chars[$mid + 2..$at - 1], "");
    return [strings.trim($title), strings.trim($target)];
}

# chapterPath is an outline target as a path inside the source directory, or an
# error for one that is not: a URL or any other scheme, an absolute path, or a
# path that climbs out. The outline decides which files are read and where the
# pages are written, so a target outside the book would read outside the source
# and write outside the site.
func chapterPath(line as string, target as string) {
    def slashed as string init strings.replace($target, "\\", "/");
    def colon as int init strings.indexOf($slashed, ":");
    def slash as int init strings.indexOf($slashed, "/");
    if ($colon >= 0 and ($slash < 0 or $colon < $slash)) {
        refuse($line, "the target " + $target + " is not a path inside the book");
    }
    if (strings.startsWith($slashed, "/")) {
        refuse($line, "the target " + $target + " is absolute; write it relative to SUMMARY.md");
    }
    def src as string init util.cleanPath($slashed);
    if ($src == "" or $src == ".." or strings.startsWith($src, "../")) {
        refuse($line, "the target " + $target + " is outside the source directory");
    }
    return $src;
}

# nextNumber advances the dotted section counter to `level` and renders it. The
# counter list is threaded through the caller because a Jennifer value is copied,
# not shared - so the updated counters come back alongside the rendered number.
func advance(counters as list of int, level as int) { # lint-disable: L205
    while (len($counters) > $level + 1) {
        $counters = $counters[..len($counters) - 1];
    }
    while (len($counters) < $level + 1) {
        $counters[] = 0;
    }
    $counters[$level] = $counters[$level] + 1;
    return $counters;
}

func renderNumber(counters as list of int) {
    def parts as list of string;
    for (def n in $counters) {
        $parts[] = convert.toString($n);
    }
    return strings.join($parts, ".");
}

# hashRun counts the leading `#` characters of a trimmed line.
func hashRun(trimmed as string) {
    def count as int init 0;
    for (def ch in strings.chars($trimmed)) {
        if ($ch != "#") {
            return $count;
        }
        $count = $count + 1;
    }
    return $count;
}

# isHeading reports whether a trimmed line is a heading: one to six hashes
# followed by a space or by nothing, as Markdown asks. Testing for a leading `#`
# alone would read `#tag` as a part named "tag". A line that fails here is not an
# outline entry either, so it is passed over like any other prose in the file.
func isHeading(trimmed as string, hashes as int) {
    if ($hashes < 1 or $hashes > 6) {
        return false;
    }
    if ($hashes == len($trimmed)) {
        return true;
    }
    def next as string init $trimmed[$hashes..$hashes + 1];
    return $next == " " or $next == "\t";
}

# headingText is a heading's text: the leading run of hashes removed, and a
# closing run removed only when a space stands before it - which is what Markdown
# means by a closing sequence.
#
# The distinction is the whole point. This was `strings.replace($trimmed, "#", "")`,
# which took out every hash in the line, so a part titled "C# and F#" was published
# as "C and F" - in the sidebar and, through `pdfbook.combine`, in the printed
# outline as well. A hash inside the text has nothing to do with the syntax.
func headingText(trimmed as string, hashes as int) {
    def body as string init strings.trim($trimmed[$hashes..len($trimmed)]);
    def cut as int init len($body);
    while ($cut > 0 and $body[$cut - 1..$cut] == "#") {
        $cut = $cut - 1;
    }
    if ($cut == len($body)) {
        return $body;
    }
    if ($cut == 0) {
        return "";
    }
    def before as string init $body[$cut - 1..$cut];
    if ($before != " " and $before != "\t") {
        return $body;
    }
    return strings.trim($body[..$cut]);
}

/**
 * Parse `SUMMARY.md` source into the book outline. Recognised lines are a
 * `# Part heading`, a `- [Title](path.md)` entry (nested by indentation, and
 * numbered continuously across the book), a bare `[Title](path.md)` prefix or
 * suffix chapter, a `- [Title]()` draft, and a `---` separator. Anything else -
 * prose, HTML comments, blank lines - is ignored, so a hand-maintained SUMMARY
 * with notes in it still parses. A line that is meant as a link but cannot be
 * read as one entry is an error, and so is a target that is not a path inside
 * the source directory.
 * @param text {string} the `SUMMARY.md` source
 * @return {list of Entry} the outline, in reading order
 * @throws {Error} kind "grimoire" for a link that is not closed, text after a
 *   link, and a target that is a URL, absolute, or outside the book
 */
export func parse(text as string) as list of Entry {
    def out as list of Entry;
    def counters as list of int;
    def baseIndent as int init -1;
    for (def rawLine in strings.split(util.stripComments($text), "\n")) {
        def trimmed as string init strings.trim($rawLine);
        if ($trimmed == "") {
            continue;
        }
        if (util.isThematicBreak($trimmed)) {
            $out[] = Entry{kind: SEPARATOR, title: "", src: "", out: "", level: 0, number: ""};
            continue;
        }
        def hashes as int init hashRun($trimmed);
        if (isHeading($trimmed, $hashes)) {
            def heading as string init headingText($trimmed, $hashes);
            # The conventional `# Summary` title is the document's own heading, not
            # a part of the book; every other heading opens a part.
            if (strings.lower($heading) != "summary") {
                $out[] = Entry{kind: PART, title: $heading, src: "", out: "", level: 0, number: ""};
            }
            continue;
        }
        def item as string init stripMarker($trimmed);
        def listed as bool init $item != "";
        if (not $listed) {
            $item = $trimmed;
        }
        def parts as list of string init linkParts($item);
        if (len($parts) != 2) {
            continue;
        }
        def indent as int init indentOf($rawLine);
        if ($listed and $baseIndent < 0) {
            $baseIndent = $indent;
        }
        def level as int init 0;
        if ($listed and $indent > $baseIndent) {
            $level = ($indent - $baseIndent) // 2;
        }
        def target as string init $parts[1];
        if ($target == "") {
            $out[] = Entry{
                kind: DRAFT,
                title: $parts[0],
                src: "",
                out: "",
                level: $level,
                number: ""
            };
            continue;
        }
        def src as string init chapterPath($trimmed, $target);
        def number as string init "";
        # Prefix and suffix chapters (a link with no list marker) sit outside the
        # numbering, exactly as they do in mdBook.
        if ($listed) {
            $counters = advance($counters, $level);
            $number = renderNumber($counters);
        }
        $out[] = Entry{
            kind: PAGE,
            title: $parts[0],
            src: $src,
            out: util.htmlPath($src),
            level: $level,
            number: $number
        };
    }
    return $out;
}

# markdownFiles walks `dir` and returns every Markdown source under it, as paths
# relative to `dir`, sorted so the generated outline is deterministic.
func markdownFiles(dir as string) {
    def out as list of string;
    for (def st in fs.walk($dir)) {
        if ($st.isDir) {
            continue;
        }
        def rel as string init util.relativeTo($dir, $st.path);
        if (strings.lower(path.ext($rel)) != ".md") {
            continue;
        }
        if (strings.lower(path.base($rel)) == "summary.md") {
            continue;
        }
        $out[] = strings.replace($rel, "\\", "/");
    }
    return lists.sort($out);
}

# titleFor derives a display title from a file name: `first-program.md` becomes
# "First program". Used only by the automatic outline; a SUMMARY always wins.
func titleFor(rel as string) {
    def stem as string init path.stem($rel);
    if ($stem == "index" or $stem == "README") {
        def dir as string init util.dirOf($rel);
        if ($dir == "") {
            return "Introduction";
        }
        $stem = path.base($dir);
    }
    def words as string init strings.replace(strings.replace($stem, "-", " "), "_", " ");
    if ($words == "") {
        return $rel;
    }
    def head as string init strings.upper($words[..1]);
    return $head + $words[1..len($words)];
}

# indexFirst sorts a directory's own landing page ahead of its siblings, so an
# automatic outline opens each section with its overview.
func rankOf(rel as string) {
    def stem as string init path.stem($rel);
    if ($stem == "index" or $stem == "README") {
        return 0;
    }
    return 1;
}

/**
 * Derive an outline by walking the source directory, for a book with no
 * `SUMMARY.md`. Files sort alphabetically inside each directory with the
 * directory's own `index.md` / `README.md` first, and each subdirectory opens a
 * part named after itself - the shape MkDocs produces from a bare directory of
 * Markdown.
 * @param dir {string} the source directory
 * @return {list of Entry} the generated outline
 */
export func fromDirectory(dir as string) as list of Entry {
    def files as list of string init markdownFiles($dir);
    def roots as list of string;
    def nested as list of string;
    for (def rel in $files) {
        if (util.dirOf($rel) == "") {
            $roots[] = $rel;
        } else {
            $nested[] = $rel;
        }
    }
    def out as list of Entry;
    def counters as list of int;
    for (def rel in $roots) {
        if (rankOf($rel) != 0) {
            continue;
        }
        $out[] = Entry{
            kind: PAGE,
            title: titleFor($rel),
            src: $rel,
            out: util.htmlPath($rel),
            level: 0,
            number: ""
        };
    }
    for (def rel in $roots) {
        if (rankOf($rel) == 0) {
            continue;
        }
        $counters = advance($counters, 0);
        $out[] = Entry{
            kind: PAGE,
            title: titleFor($rel),
            src: $rel,
            out: util.htmlPath($rel),
            level: 0,
            number: renderNumber($counters)
        };
    }
    def currentDir as string init "";
    for (def rel in $nested) {
        def dirName as string init util.dirOf($rel);
        if ($dirName != $currentDir) {
            $currentDir = $dirName;
            $out[] = Entry{
                kind: PART,
                title: titleFor($dirName + "/index.md"),
                src: "",
                out: "",
                level: 0,
                number: ""
            };
        }
        $counters = advance($counters, 0);
        $out[] = Entry{
            kind: PAGE,
            title: titleFor($rel),
            src: $rel,
            out: util.htmlPath($rel),
            level: 0,
            number: renderNumber($counters)
        };
    }
    return $out;
}

/**
 * Load the book outline for a source directory: `SUMMARY.md` when it exists,
 * otherwise an outline derived from the directory tree.
 * @param dir {string} the source directory
 * @return {list of Entry} the outline, in reading order
 */
export func load(dir as string) as list of Entry {
    def file as string init path.join($dir, "SUMMARY.md");
    if (fs.isFile($file)) {
        return parse(fs.readString($file));
    }
    return fromDirectory($dir);
}

/**
 * Just the linked pages of an outline, in reading order - the sequence the
 * previous / next chain and the PDF walk.
 * @param entries {list of Entry} the outline
 * @return {list of Entry} the page entries
 */
export func pages(entries as list of Entry) as list of Entry {
    def out as list of Entry;
    for (def e in $entries) {
        if ($e.kind == PAGE) {
            $out[] = $e;
        }
    }
    return $out;
}

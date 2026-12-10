# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <jennifer@mplx.dev>
# pragma-jennifer-version: >=0.29.0

/**
 * `{{#include}}`: a file pulled into a chapter.
 *
 *     {{#include examples/hello.j}}          the whole file
 *     {{#include examples/hello.j:3:12}}     lines 3 to 12, inclusive
 *     {{#include examples/hello.j:5}}        line 5 onwards
 *
 * The point is a book that quotes code it does not own a copy of. A snippet
 * pasted into a chapter is wrong the day the code changes and nobody notices
 * until a reader tries it; a file read at build time is either right or a failed
 * build.
 *
 * Paths are relative to the book's source directory. A path that leads out of
 * it, with `..` or through a symbolic link, is refused: a book is a directory,
 * and a preprocessor that reads `/etc/passwd` into a page because someone wrote
 * a chapter that says so is a hole rather than a feature. A line that starts a
 * directive and is not one, and a range that names no lines of the file, are
 * errors: the book meant to quote something.
 *
 * This is also the reference implementation of the preprocessor contract, and it
 * is deliberately the plugin that needs nothing installed: read a JSON request
 * on stdin, write a JSON reply on stdout, exit 0. `src/plugin.j` documents the
 * shape.
 * @module include
 * @author mplx <jennifer@mplx.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;
use json;
use regex;
use strings;
use convert;
import "../src/pluginkit.j" as kit;

# `{{#include path}}`, `{{#include path:from}}`, `{{#include path:from:to}}`.
# The directive stands alone on its line: a marker inside a sentence is prose
# about the syntax, which a manual documenting this plugin is full of.
def const RANGE as string init '(?::([0-9]+))?(?::([0-9]+))?';
def const DIRECTIVE as string init '^[ \t]*\{\{#include[ \t]+([^:}]+?)' + RANGE +
    '[ \t]*\}\}[ \t]*$';

# A line that starts like a directive; one that does not then match DIRECTIVE
# is malformed.
def const OPENER as string init '^[ \t]*\{\{#include';

# A directive written with a backslash in front of it is left on the page without
# the backslash, which is how a book documents the syntax. The convention is
# mdBook's, and a chapter about this plugin needs it.
def const ESCAPED as string init '^([ \t]*)\\(\{\{#include.*)$';

/**
 * The requested range of a file, counting from 1 the way an editor does.
 *
 * A range that names no lines of the file is an error rather than an empty or
 * shortened quote: a first line past the end, a last line past the end, or a
 * last line before the first. The book meant to quote those lines, and when the
 * file has changed under it the build says so.
 * @param file {string} the file's path, for the message when the range is wrong
 * @param text {string} the file's contents
 * @param lo {int} the first line, 1-based, or 0 for the whole file
 * @param hi {int} the last line, or 0 for the end of the file
 * @return {string} the lines, joined
 * @throws {Error} kind "plugin" when the range is not lines of the file
 */
export func slice(file as string, text as string, lo as int, hi as int) as string {
    def all as list of string init strings.split($text, "\n");
    # A file ends with a newline, which splits into a trailing empty line that is
    # not a line of the file.
    if (len($all) > 0 and $all[len($all) - 1] == "") {
        $all = $all[..len($all) - 1];
    }
    if ($lo == 0) {
        return strings.join($all, "\n");
    }
    if ($lo > len($all)) {
        kit.fail($file + ": line " + convert.toString($lo) + " is past the end of the file (" +
            convert.toString(len($all)) + " lines)");
    }
    if ($hi > len($all)) {
        kit.fail($file + ": line " + convert.toString($hi) + " is past the end of the file (" +
            convert.toString(len($all)) + " lines)");
    }
    if ($hi != 0 and $hi < $lo) {
        kit.fail($file + ": the range " + convert.toString($lo) + ":" + convert.toString($hi) +
            " ends before it starts");
    }
    def last as int init $hi;
    if ($last == 0) {
        $last = len($all);
    }
    def out as list of string;
    def i as int init $lo - 1;
    while ($i < $last) {
        $out[] = $all[$i];
        $i = $i + 1;
    }
    return strings.join($out, "\n");
}

/**
 * A directive's path, as a file inside the book.
 *
 * Checked on the real paths, with every symbolic link followed, so a link in the
 * book that points out of it is as far out as the file it points at.
 * @param root {string} the book's source directory
 * @param wanted {string} the path as the directive wrote it
 * @return {string} the file to read
 * @throws {Error} kind "plugin" when it leads out of the book, or is not there
 */
export func resolve(root as string, wanted as string) as string {
    def name as string init strings.trim($wanted);
    if (path.isAbs($name)) {
        kit.fail($name + ": outside the book");
    }
    def target as string init path.clean(path.join($root, $name));
    def lexical as string init path.clean($name);
    if ($lexical == ".." or strings.startsWith($lexical, "../")) {
        kit.fail($name + ": outside the book");
    }
    if (not fs.isFile($target)) {
        kit.fail($name + ": no such file");
    }
    def realRoot as string init fs.realpath($root);
    if (not strings.startsWith(fs.realpath($target), $realRoot + "/")) {
        kit.fail($name + ": outside the book");
    }
    return $target;
}

# A range bound as written, or 0 when it was not.
func number(text as string) as int {
    if ($text == "") {
        return 0;
    }
    return convert.toInt($text);
}

/**
 * One chapter, with every directive replaced by what it names.
 *
 * Directives are resolved once, not recursively: a file that includes a file
 * that includes a file is a knot to untangle at three in the morning, and
 * nothing in a book needs it.
 * @param root {string} the book's source directory
 * @param chapter {string} the chapter's `src`, for the messages
 * @param content {string} the chapter, as Markdown
 * @return {string} the chapter, with the files pulled in
 * @throws {Error} kind "plugin", at the chapter and line, for a malformed
 *   directive and one that names something it may not read
 */
export func expand(root as string, chapter as string, content as string) as string {
    def out as list of string;
    def n as int init 0;
    for (def line in strings.split($content, "\n")) {
        $n = $n + 1;
        def esc as regex.Match init regex.find(ESCAPED, $line);
        if (len($esc.groups) > 0) {
            $out[] = $esc.groups[0] + $esc.groups[1];
            continue;
        }
        if (not regex.matches(OPENER, $line)) {
            $out[] = $line;
            continue;
        }
        $out[] = included($root, $chapter, $n, $line);
    }
    return strings.join($out, "\n");
}

# included is what one directive line stands for, refused at its place in the
# chapter when it is not a directive or names nothing it may quote.
func included(root as string, chapter as string, n as int, line as string) as string {
    def m as regex.Match init regex.find(DIRECTIVE, $line);
    if (len($m.groups) == 0) {
        kit.failAt(
            "plugin",
            $chapter,
            $n,
            "not a directive: " + strings.trim($line) +
                ' (write {{#include PATH}}, {{#include PATH:FROM}} or {{#include PATH:FROM:TO}}' +
                " alone on the line)");
    }
    if (($m.groups[1] != "" and number($m.groups[1]) == 0) or
        ($m.groups[2] != "" and number($m.groups[2]) == 0)) {
        kit.failAt("plugin", $chapter, $n, "lines count from 1: " + strings.trim($line));
    }
    try {
        def file as string init resolve($root, $m.groups[0]);
        return slice(
            strings.trim($m.groups[0]),
            fs.readString($file),
            number($m.groups[1]),
            number($m.groups[2]));
    } catch (e) {
        if ($e.kind != "plugin") {
            throw $e;
        }
        kit.failAt("plugin", $chapter, $n, $e.message);
    }
    return "";
}

# The reply: the chapters that carried a directive, and no others.
func replyFor(req as json.Value) {
    def root as string init json.asString($req, "/book/src");
    def replies as list of string;
    for (def i in 0..json.length($req, "/chapters")) {
        def at as string init "/chapters/" + convert.toString($i);
        def content as string init json.asString($req, $at + "/content");
        def expanded as string init expand($root, json.asString($req, $at + "/src"), $content);
        if ($expanded != $content) {
            $replies[] = kit.chapterReply(json.asString($req, $at + "/src"), $expanded);
        }
    }
    return kit.preprocessorReply($replies);
}

/**
 * Answer one request with the reply Grimoire reads. Grimoire calls this
 * in-process; the launcher prints it through `run`.
 * @param request {string} the JSON request
 * @return {string} the JSON reply
 * @throws {Error} kind "plugin" for a request or a book it cannot answer
 */
export func reply(request as string) as string {
    return replyFor(kit.request($request, "preprocessor"));
}

/**
 * The launcher's entry point: print `reply(request)` and return 0, or report
 * what it threw on stderr and return 1.
 * @param request {string} the JSON request from stdin
 * @return {int} the exit status
 */
export func run(request as string) as int {
    return kit.run("grimoire-include", reply, $request);
}

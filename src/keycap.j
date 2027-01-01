# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * Key caps in a chapter: `<kbd>Ctrl</kbd>`.
 *
 * Markdown has no syntax for a key, and a page about software keeps needing
 * one. An element without attributes around plain text can carry no script, so
 * exactly that is drawn, whatever `[html] rawHtml` says. Anything else - an
 * attribute, markup inside, an opening tag nobody closed - stays what inline
 * HTML is: text, shown as written.
 *
 * The parser hands the element back as an `html_inline` tag, text and another
 * tag. The site and the EPUB carry the element, the printable book draws a code
 * span, and the search index has the key's name without the tags.
 * @module keycap
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use convert;
use strings;

import "doctree.j" as doctree;

def const OPEN as string init "<kbd>";

def const CLOSE as string init "</kbd>";

# What stands for the two tags while another renderer escapes the page: text no
# chapter writes, between two private-use characters.
def const MARK_OPEN as string init convert.fromCodepoint(0xE000) + "grimoire-kbd" +
    convert.fromCodepoint(0xE001);

def const MARK_CLOSE as string init convert.fromCodepoint(0xE000) + "grimoire-kbd-end" +
    convert.fromCodepoint(0xE001);

/**
 * Where the key cap that begins at a node ends.
 * @param nodes {list of doctree.Node} a node's children
 * @param from {int} the index to look at
 * @return {int} the index of its closing tag, or -1 when no key cap begins there
 */
export func closing(nodes as list of doctree.Node, from as int) as int {
    if ($nodes[$from].kind != "html_inline" or $nodes[$from].text != OPEN) {
        return -1;
    }
    for (def k in $from + 1..len($nodes)) {
        if ($nodes[$k].kind == "html_inline" and $nodes[$k].text == CLOSE) {
            if ($k == $from + 1) {
                return -1;
            }
            return $k;
        }
        if ($nodes[$k].kind != "text") {
            return -1;
        }
    }
    return -1;
}

/**
 * The name on a key cap.
 * @param nodes {list of doctree.Node} the children it is among
 * @param from {int} its opening tag
 * @param end {int} its closing tag, as `closing` gave it
 * @return {string} the text between the two, unescaped
 */
export func label(nodes as list of doctree.Node, from as int, end as int) as string {
    def parts as list of string;
    for (def k in $from + 1..$end) {
        $parts[] = $nodes[$k].text;
    }
    return strings.join($parts, "");
}

/**
 * Whether a node, or anything under it, holds a key cap.
 * @param n {doctree.Node} the node
 * @return {bool} true when it does
 */
export func holds(n as doctree.Node) as bool {
    for (def i in 0..len($n.children)) {
        if (closing($n.children, $i) >= 0 or holds($n.children[$i])) {
            return true;
        }
    }
    return false;
}

/**
 * A tree with every key cap as one node that holds the key's name.
 * @param n {doctree.Node} the tree
 * @param kind {string} "codespan" for print, "text" for search, or "mark" for
 *     text that `unmarked` turns into the element once the page is rendered
 * @return {doctree.Node} the rewritten tree
 */
export func rewrite(n as doctree.Node, kind as string) as doctree.Node {
    def out as doctree.Node init $n;
    def kids as list of doctree.Node;
    def i as int init 0;
    while ($i < len($n.children)) {
        def end as int init closing($n.children, $i);
        if ($end < 0) {
            $kids[] = rewrite($n.children[$i], $kind);
            $i = $i + 1;
            continue;
        }
        def cap as doctree.Node init $n.children[$i];
        $cap.kind = $kind;
        $cap.text = label($n.children, $i, $end);
        if ($kind == "mark") {
            $cap.kind = "text";
            $cap.text = MARK_OPEN + $cap.text + MARK_CLOSE;
        }
        $kids[] = $cap;
        $i = $end + 1;
    }
    $out.children = $kids;
    return $out;
}

/**
 * A rendered page with the key caps `rewrite` marked as elements.
 * @param page {string} the HTML or XHTML
 * @return {string} the page
 */
export func unmarked(page as string) as string {
    return strings.replace(strings.replace($page, MARK_OPEN, OPEN), MARK_CLOSE, CLOSE);
}

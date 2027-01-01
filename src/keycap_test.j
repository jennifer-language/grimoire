# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

use testing;

import "markdown.j" as markdown;

func textOf(md as string, kind as string) {
    return doctree.text(rewrite(markdown.parse($md), $kind));
}

func testAKeyCapBecomesOneNode() {
    def doc as doctree.Node init markdown.parse("Press <kbd>Ctrl</kbd>+<kbd>&uarr;</kbd>.\n");
    testing.assertTrue(holds($doc));
    def kids as list of doctree.Node init rewrite($doc, "codespan").children[0].children;
    testing.assertEqual(len($kids), 5);
    testing.assertEqual($kids[1].kind, "codespan");
    testing.assertEqual($kids[1].text, "Ctrl");
    testing.assertEqual($kids[3].text, "\u2191");
}

func testKeyCapsAreFoundInsideOtherBlocks() {
    def md as string init "| Key |\n| --- |\n| <kbd>n</kbd> |\n\n- **<kbd>p</kbd>**\n";
    testing.assertFalse(strings.contains(textOf($md, "text"), "kbd"));
}

func testAnythingElseIsLeftAlone() {
    for (def md in [
        "<kbd>s",
        "s</kbd>",
        "<kbd></kbd>",
        "<kbd class=\"x\">s</kbd>",
        "<kbd>*s*</kbd>",
        "<kbd><b>s</b></kbd>",
        "`<kbd>s</kbd>`"
    ]) {
        def doc as doctree.Node init markdown.parse($md + "\n");
        testing.assertFalse(holds($doc));
        testing.assertEqual(textOf($md + "\n", "text"), doctree.text($doc));
    }
}

func testLabelAndClosing() {
    def kids as list of doctree.Node init markdown.parse("a <kbd>b c</kbd>\n").children[0].children;
    testing.assertEqual(closing($kids, 0), -1);
    testing.assertEqual(closing($kids, 1), 3);
    testing.assertEqual(label($kids, 1, 3), "b c");
}

func testMarkedKeyCapsComeBackAsElements() {
    def text as string init textOf("a <kbd>b</kbd> c\n", "mark");
    testing.assertFalse(strings.contains($text, "<"));
    testing.assertEqual(unmarked($text), "a <kbd>b</kbd> c");
}

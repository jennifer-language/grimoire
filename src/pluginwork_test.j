# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <jennifer@mplx.dev>
# pragma-jennifer-version: >=0.29.0

/**
 * White-box tests for `pluginwork.j`, run by `jennifer test src/pluginwork_test.j`.
 * @module pluginwork_test
 * @author mplx <jennifer@mplx.dev>
 * @license LGPL-3.0-only
 */
use testing;
use convert;

# A worker: the item's text, after sleeping its `wait` in milliseconds; an item
# with `fail` throws, with a place in the book.
func echoItem(context as json.Value, item as json.Value) {
    if (json.has($item, "/wait")) {
        os.run(["sleep", json.asString($item, "/wait")]);
    }
    if (json.has($item, "/fail")) {
        def at as string init json.asString($item, "/fail");
        def line as int init json.asInt($item, "/line");
        throw Error{
            kind: json.asString($context, "/kind"),
            message: $at + ":" + convert.toString($line) + ": failed",
            file: $at,
            line: $line,
            col: 0
        };
    }
    return json.asString($context, "/prefix") + json.asString($item, "/text");
}

func items(texts as list of string) {
    def out as list of json.Value;
    for (def t in $texts) {
        $out[] = json.decode('{"text":' + json.encode($t) + '}');
    }
    return $out;
}

func testWorkReturnsResultsInItemOrder() {
    def ctx as json.Value init json.decode('{"prefix":"> ","kind":"plugin"}');
    def list1 as list of json.Value init items(["a", "b", "c", "d", "e"]);
    $list1[0] = json.decode('{"text":"a","wait":"0.3"}');
    for (def jobs in [1, 2, 0]) {
        testing.assertEqual(
            work($jobs, echoItem, $ctx, $list1),
            ["> a", "> b", "> c", "> d", "> e"]);
    }
    testing.assertEqual(len(work(4, echoItem, $ctx, [])), 0);
}

func failingWork() {
    def ctx as json.Value init json.decode('{"prefix":"","kind":"limit"}');
    work(
        2,
        echoItem,
        $ctx,
        [
            json.decode('{"text":"a","fail":"one.md","line":3,"wait":"0.3"}'),
            json.decode('{"text":"b","fail":"two.md","line":9}')
        ]);
}

# The first failure in item order is the one reported, whichever task met its
# own first, with its kind and its place kept.
func testWorkReportsTheFirstFailureInItemOrder() {
    testing.assertThrows("failingWork", "limit");
    try {
        failingWork();
    } catch (e) {
        testing.assertEqual($e.message, "one.md:3: failed");
        testing.assertEqual($e.file, "one.md");
        testing.assertEqual($e.line, 3);
    }
}

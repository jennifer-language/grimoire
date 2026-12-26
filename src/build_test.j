# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `build.j`, run by `jennifer test src/build_test.j`.
 *
 * `run` is covered by the end-to-end checks, which build a real book. What is
 * worth testing here is the scheduler and the reassembly around it, because both
 * are load-bearing for a promise that is easy to break by accident: **byte
 * identical output at any `--jobs`**.
 *
 * Anything that accumulates across chapters has to be put back in outline order
 * rather than in the order workers finish, and any ranking has to break ties
 * deterministically. `assignWork` and `placeRecords` are the two places that do
 * this today, and each has a case below that would fail if the tie-break went
 * away - a failure that a single-threaded build would never show.
 * @module build_test
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use testing;
use fs;
use os;
use path;
use strings;
use lists;

func entry(title as string, src as string) {
    return summary.Entry{
        kind: summary.pageKind(),
        title: $title,
        src: $src,
        out: util.htmlPath($src),
        level: 0,
        number: ""
    };
}

# A book on disk, with chapters of the given sizes in KiB, so the scheduler has
# real weights to work with.
func sized(sizes as list of int) {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-build-");
    def i as int init 0;
    while ($i < len($sizes)) {
        fs.writeString(
            path.join($root, "ch" + convert.toString($i) + ".md"),
            strings.replicate("x", $sizes[$i] * 1024));
        $i = $i + 1;
    }
    return $root;
}

func pagesOf(root as string, count as int) {
    def out as list of summary.Entry;
    for (def i in 0..$count) {
        $out[] = entry("Chapter", "ch" + convert.toString($i) + ".md");
    }
    return $out;
}

func configFor(root as string) {
    def c as config.Config init config.defaults();
    $c.srcDir = $root;
    return $c;
}

# --- absolutePath and contains ---------------------------------------

func testAbsolutePathLeavesAnAbsolutePathAlone() {
    testing.assertEqual(absolutePath("/a/b"), "/a/b");
    testing.assertEqual(absolutePath("/a/./b/../c"), "/a/c");
}

func testAbsolutePathResolvesAgainstTheWorkingDirectory() {
    testing.assertEqual(absolutePath("site"), path.join(os.cwd(), "site"));
    testing.assertEqual(absolutePath("."), os.cwd());
}

# The trailing separator on both sides is what keeps `/book/site` from looking
# like an ancestor of `/book/site-notes` - which would refuse a perfectly good
# configuration, or worse, accept a bad one.
func testContainsIsAboutPathSegmentsNotPrefixes() {
    testing.assertTrue(contains("/book", "/book/docs"));
    testing.assertTrue(contains("/book", "/book"));
    testing.assertFalse(contains("/book/site", "/book/site-notes"));
    testing.assertFalse(contains("/book/docs", "/book"));
    testing.assertFalse(contains("/other", "/book/docs"));
}

# --- refuseToPrune ---------------------------------------------------
#
# Tested through the policy function rather than by running `prune`, on purpose.
# Every case below describes a configuration that would delete something
# irreplaceable, so the test that proves it is refused must not be the test that
# finds out it is not.

func pruneConfig(src as string, out as string) {
    def c as config.Config init config.defaults();
    $c.clean = true;
    $c.srcDir = $src;
    $c.outDir = $out;
    return $c;
}

func testPruningAnOrdinaryOutputDirectoryIsAllowed() {
    testing.assertEqual(refuseToPrune(pruneConfig("/book/docs", "/book/site")), "");
    testing.assertEqual(refuseToPrune(pruneConfig("/book/docs", "/tmp/elsewhere")), "");
}

func testRefusesAFilesystemRoot() {
    testing.assertNotEqual(refuseToPrune(pruneConfig("/book/docs", "/")), "");
    testing.assertContains(refuseToPrune(pruneConfig("/book/docs", "/")), "filesystem root");
}

# `--out .` meant as `--out ./site` is the typo this catches.
func testRefusesTheWorkingDirectory() {
    def refusal as string init refuseToPrune(pruneConfig("/somewhere/else", "."));
    testing.assertContains($refusal, "working directory");
}

# `out` left at its default while `src` is the project root, and the sources go
# with the build output.
func testRefusesToDeleteTheSourcesItIsAboutToRead() {
    testing.assertContains(
        refuseToPrune(pruneConfig("/book/docs", "/book")),
        "the sources in /book/docs are inside it");
    testing.assertContains(refuseToPrune(pruneConfig("/book/docs", "/book/docs")), "are inside it");
}

# `--out .. --clean` typed from a subdirectory would empty an ancestor of the
# directory the command runs in, and everything beside it.
# The working directory is given: from /work, `..` is `/`, which the root check
# refuses first.
func testRefusesAnAncestorOfTheWorkingDirectory() {
    testing.assertContains(
        refuseToPruneFrom(pruneConfig("/somewhere/else", "/book"), "/book/docs"),
        "refusing to empty /book: the working directory /book/docs is inside it");
    testing.assertContains(
        refuseToPruneFrom(pruneConfig("/somewhere/else", "/book"), "/book/docs/part"),
        "the working directory /book/docs/part is inside it");
    testing.assertNotEqual(refuseToPrune(pruneConfig("/somewhere/else", "..")), "");
}

func testRefusesTheHomeDirectoryAndItsAncestors() {
    def home as string init os.getEnv("HOME");
    if ($home == "" or contains(absolutePath($home), os.cwd())) {
        return;
    }
    testing.assertContains(
        refuseToPrune(pruneConfig("/somewhere/else", $home)),
        "the home directory");
}

# A book whose output directory sits inside its source tree is a layout
# `watch.j` already accounts for, and it is fine to prune: what is being emptied
# is Grimoire's own output, not the chapters beside it.
func testAllowsAnOutputDirectoryInsideTheSources() {
    testing.assertEqual(refuseToPrune(pruneConfig("/book/docs", "/book/docs/site")), "");
}

# --- prune -----------------------------------------------------------

# A built-looking output directory, plus the things a prune has to leave behind.
func populated() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-prune-");
    fs.mkdirAll(path.join($root, "assets"));
    fs.mkdirAll(path.join($root, ".git"));
    fs.writeString(path.join($root, "index.html"), "page");
    fs.writeString(path.join($root, "stale.html"), "a chapter that was deleted");
    fs.writeString(path.join($root, "assets/grimoire.css"), "css");
    fs.writeString(path.join($root, ".nojekyll"), "");
    fs.writeString(path.join($root, ".git/HEAD"), "ref: refs/heads/main");
    return $root;
}

func testPruneDoesNothingWhenCleanIsOff() {
    def root as string init populated();
    def c as config.Config init pruneConfig("docs", $root);
    $c.clean = false;
    testing.assertEqual(prune($c), 0);
    testing.assertTrue(fs.isFile(path.join($root, "stale.html")));
    fs.removeAll($root);
}

func testPruneEmptiesTheDirectory() {
    def root as string init populated();
    testing.assertEqual(prune(pruneConfig("docs", $root)), 3);
    testing.assertFalse(fs.exists(path.join($root, "stale.html")));
    testing.assertFalse(fs.exists(path.join($root, "index.html")));
    testing.assertFalse(fs.exists(path.join($root, "assets")));
    fs.removeAll($root);
}

# A `.git` here is an output directory that is a publishing worktree, and a
# `.nojekyll` is a deployment flag. Neither is Grimoire's output, both are
# painful to lose, and nothing in a build puts them back.
func testPruneKeepsTopLevelDotfiles() {
    def root as string init populated();
    prune(pruneConfig("docs", $root));
    testing.assertTrue(fs.isFile(path.join($root, ".nojekyll")));
    testing.assertTrue(fs.isFile(path.join($root, ".git/HEAD")));
    fs.removeAll($root);
}

# The directory itself stays: it may be a mount, a symlink, or the root a
# `serve` is already answering from.
func testPruneLeavesTheDirectoryItself() {
    def root as string init populated();
    prune(pruneConfig("docs", $root));
    testing.assertTrue(fs.isDir($root));
    fs.removeAll($root);
}

func testPruneOfAnAbsentDirectoryIsNotAnError() {
    def c as config.Config init pruneConfig(
        "docs",
        path.join(os.tempDir(), "grimoire-no-such-out"));
    testing.assertEqual(prune($c), 0);
}

# The refusal has to reach the caller, not be swallowed into a build that then
# writes into a directory it declined to empty. Arranged inside a temporary tree,
# so that a regression here deletes a fixture rather than a repository.
func pruneAnAncestorOfTheSources() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-refuse-");
    fs.mkdirAll(path.join($root, "docs"));
    return prune(pruneConfig(path.join($root, "docs"), $root));
}

func testARefusedPruneThrows() {
    testing.assertThrows("pruneAnAncestorOfTheSources", "grimoire");
}

# --- plural and searchNote -------------------------------------------

# So a progress line does not say "1 jobs".
func testPluralPicksTheRightNoun() {
    testing.assertEqual(plural(1, "job", "jobs"), "1 job");
    testing.assertEqual(plural(2, "job", "jobs"), "2 jobs");
    testing.assertEqual(plural(0, "job", "jobs"), "0 jobs");
}

# The note names what the build is about to write, so both switches show in it
# and a book with neither says nothing.
func testSearchNoteFollowsTheSetting() {
    def c as config.Config init config.defaults();
    testing.assertEqual(searchNote($c), ", search index, llms.txt");
    $c.agents = false;
    testing.assertEqual(searchNote($c), ", search index");
    $c.search = false;
    testing.assertEqual(searchNote($c), "");
    $c.agents = true;
    testing.assertEqual(searchNote($c), ", llms.txt");
}

# --- editUrl ---------------------------------------------------------

func testEditUrlFillsThePathSlot() {
    def c as config.Config init config.defaults();
    # Raw strings: a cooked one would read `{path}` as an interpolation.
    $c.editUrlTemplate = 'https://example.com/edit/main/docs/{path}';
    testing.assertEqual(editUrl($c, "guide/x.md"), "https://example.com/edit/main/docs/guide/x.md");
}

func testEditUrlIsEmptyWithoutATemplate() {
    testing.assertEqual(editUrl(config.defaults(), "x.md"), "");
}

# --- titleFor and plainTitle -----------------------------------------

# The outline title wins because it is what the sidebar shows; the chapter's own
# first heading is the fallback.
func testTitleForPrefersTheOutline() {
    def r as content.Rendered init content.Rendered{
        html: "",
        title: "From the chapter",
        headings: [],
        sections: [],
        deadLinks: []
    };
    testing.assertEqual(titleFor(entry("From the outline", "x.md"), $r), "From the outline");
    testing.assertEqual(titleFor(entry("", "x.md"), $r), "From the chapter");
}

func testPlainTitleStripsMarkup() {
    testing.assertEqual(plainTitle("The `code` chapter"), "The code chapter");
    testing.assertEqual(plainTitle("  spaced   out  "), "spaced out");
}

# --- rendersRoot -----------------------------------------------------

# Answered from the outline rather than from the output directory: on a rebuild
# the previous run's index.html is still sitting there, so asking the filesystem
# answers a question about the last build.
func testRendersRootReadsTheOutline() {
    testing.assertTrue(rendersRoot([entry("Home", "index.md")]));
    testing.assertTrue(rendersRoot([entry("Home", "README.md")]));
    testing.assertFalse(rendersRoot([entry("Guide", "guide/x.md")]));
    testing.assertFalse(rendersRoot([]));
}

# --- resolvePages and missingPages -----------------------------------

func testResolvePagesDropsMissingSources() {
    def root as string init sized([1, 1]);
    def pages as list of summary.Entry init pagesOf($root, 2);
    $pages[] = entry("Ghost", "nope.md");
    testing.assertEqual(len(resolvePages(configFor($root), $pages)), 2);
    fs.removeAll($root);
}

# Keeping the first mention is what makes previous / next follow the position a
# reader will actually use.
func testResolvePagesKeepsTheFirstOfADuplicate() {
    def root as string init sized([1]);
    def pages as list of summary.Entry init [
        entry("First mention", "ch0.md"),
        entry("Second mention", "ch0.md")
    ];
    def out as list of summary.Entry init resolvePages(configFor($root), $pages);
    testing.assertEqual(len($out), 1);
    testing.assertEqual($out[0].title, "First mention");
    fs.removeAll($root);
}

# A broken SUMMARY is reported rather than silently skipped.
func testMissingPagesNamesWhatIsAbsent() {
    def root as string init sized([1]);
    def pages as list of summary.Entry init [entry("Real", "ch0.md"), entry("Ghost", "nope.md")];
    def missing as list of string init missingPages(configFor($root), $pages);
    testing.assertEqual(len($missing), 1);
    testing.assertEqual($missing[0], "nope.md");
    fs.removeAll($root);
}

func requireGhost() {
    def root as string init sized([1]);
    defer fs.removeAll($root);
    requirePages(configFor($root), [entry("Real", "ch0.md"), entry("Ghost", "nope.md")]);
}

func requireNothing() {
    def root as string init sized([]);
    defer fs.removeAll($root);
    requirePages(configFor($root), []);
}

# A build refuses an outline with a hole in it, or with nothing in it, rather
# than publishing a book a reader cannot follow.
func testABuildRequiresEveryChapterAndAtLeastOne() {
    testing.assertThrows("requireGhost", "grimoire");
    testing.assertThrows("requireNothing", "grimoire");
    try {
        requireGhost();
    } catch (e) {
        testing.assertContains($e.message, "nope.md");
    }
    def root as string init sized([1]);
    testing.assertEqual(len(requirePages(configFor($root), [entry("Real", "ch0.md")])), 1);
    fs.removeAll($root);
}

# --- workerCount -----------------------------------------------------

func testWorkerCountHonoursTheConfiguration() {
    def c as config.Config init config.defaults();
    $c.jobs = 4;
    testing.assertEqual(workerCount($c, 100), 4);
}

func testWorkerCountDefaultsToOnePerCpu() {
    def c as config.Config init config.defaults();
    $c.jobs = 0;
    testing.assertEqual(workerCount($c, 1000), os.NCPU);
}

# Never more workers than there are chapters: the extra ones would only idle.
func testWorkerCountNeverExceedsTheChapterCount() {
    def c as config.Config init config.defaults();
    $c.jobs = 16;
    testing.assertEqual(workerCount($c, 3), 3);
}

func testWorkerCountIsNeverZero() {
    def c as config.Config init config.defaults();
    $c.jobs = 8;
    testing.assertEqual(workerCount($c, 0), 1);
    $c.jobs = -5;
    testing.assertTrue(workerCount($c, 10) >= 1);
}

# --- leastLoaded -----------------------------------------------------

func testLeastLoadedFindsTheSmallest() {
    testing.assertEqual(leastLoaded([5, 2, 9]), 1);
    testing.assertEqual(leastLoaded([1]), 0);
}

# The lowest-numbered worker on a tie, so the assignment is deterministic.
func testLeastLoadedPrefersTheLowestOnATie() {
    testing.assertEqual(leastLoaded([0, 0, 0]), 0);
    testing.assertEqual(leastLoaded([3, 1, 1]), 1);
}

# --- assignWork ------------------------------------------------------

func testAssignWorkGivesEveryChapterToExactlyOneWorker() {
    def root as string init sized([10, 3, 7, 1, 5]);
    def buckets as list of list of int init assignment(configFor($root), pagesOf($root, 5), 3);
    def seen as list of int;
    for (def bucket in $buckets) {
        for (def i in $bucket) {
            testing.assertFalse(lists.contains($seen, $i));
            $seen[] = $i;
        }
    }
    testing.assertEqual(len($seen), 5);
    fs.removeAll($root);
}

func testAssignWorkMakesOneBucketPerWorker() {
    def root as string init sized([1, 1]);
    testing.assertEqual(len(assignment(configFor($root), pagesOf($root, 2), 4)), 4);
    fs.removeAll($root);
}

# The heaviest chapter goes out first, which is the whole point of the rule: deal
# them out in outline order and one worker ends up holding far more than the rest.
func testAssignWorkPlacesTheHeaviestFirst() {
    def root as string init sized([1, 20, 1]);
    def buckets as list of list of int init assignment(configFor($root), pagesOf($root, 3), 3);
    testing.assertEqual($buckets[0][0], 1);
    fs.removeAll($root);
}

# Even chapters balance evenly, which is the case a naive scheduler also gets
# right - worth pinning so a rewrite cannot regress it.
func testAssignWorkBalancesEvenChapters() {
    def root as string init sized([5, 5, 5, 5]);
    def buckets as list of list of int init assignment(configFor($root), pagesOf($root, 4), 2);
    testing.assertEqual(len($buckets[0]), 2);
    testing.assertEqual(len($buckets[1]), 2);
    fs.removeAll($root);
}

# The promise this whole file is here for. Equal-sized chapters have to break
# their tie the same way every run, or two builds at the same `--jobs` would
# disagree - and a single-threaded build would never show it.
func testAssignWorkIsDeterministic() {
    def root as string init sized([4, 4, 4, 4, 4, 4]);
    def c as config.Config init configFor($root);
    def pages as list of summary.Entry init pagesOf($root, 6);
    def first as list of list of int init assignment($c, $pages, 3);
    for (def again in 0..5) {
        def rerun as list of list of int init assignment($c, $pages, 3);
        for (def w in 0..len($first)) {
            testing.assertEqual(
                strings.join(numbers($rerun[$w]), ","),
                strings.join(numbers($first[$w]), ","));
        }
    }
    fs.removeAll($root);
}

func numbers(xs as list of int) {
    def out as list of string;
    for (def x in $xs) {
        $out[] = convert.toString($x);
    }
    return $out;
}

func testAssignWorkCopesWithAMissingSource() {
    def root as string init sized([1]);
    def pages as list of summary.Entry init [entry("Real", "ch0.md"), entry("Ghost", "nope.md")];
    def buckets as list of list of int init assignment(configFor($root), $pages, 2);
    testing.assertEqual(len($buckets), 2);
    fs.removeAll($root);
}

# --- emptyGroups and placeRecords ------------------------------------

func testEmptyGroupsIsOnePerChapter() {
    testing.assertEqual(len(emptyGroups(5)), 5);
    testing.assertEqual(len(emptyGroups(0)), 0);
    testing.assertEqual(len(emptyGroups(3)[0]), 0);
}

# The other half of the determinism promise: a worker's results go back into
# their chapters' positions, not into the order the workers happened to finish.
func testPlaceRecordsRestoresOutlineOrder() {
    def groups as list of list of search.Record init emptyGroups(4);
    def slice as Slice init Slice{
        chapters: [2, 0],
        chapterRecords: [
            [search.record("c.html", "C", "", "", "third", 1200)],
            [search.record("a.html", "A", "", "", "first", 1200)]
        ],
        written: 0,
        deadPages: []
    };
    def placed as list of list of search.Record init placeRecords($groups, $slice);
    testing.assertEqual($placed[0][0].path, "a.html");
    testing.assertEqual(len($placed[1]), 0);
    testing.assertEqual($placed[2][0].path, "c.html");
    testing.assertEqual(len($placed[3]), 0);
}

func testFlattenRecordsKeepsOrder() {
    def groups as list of list of search.Record init [
        [search.record("a.html", "A", "", "", "one", 1200)],
        [],
        [search.record("c.html", "C", "", "", "three", 1200)]
    ];
    def flat as list of search.Record init flattenRecords($groups);
    testing.assertEqual(len($flat), 2);
    testing.assertEqual($flat[0].path, "a.html");
    testing.assertEqual($flat[1].path, "c.html");
}

# --- pageRecords -----------------------------------------------------

func testPageRecordsSkipsAnEmptyLeadIn() {
    def r as content.Rendered init content.Rendered{
        html: "",
        title: "T",
        headings: [],
        sections: [
            content.Section{anchor: "", heading: "", text: ""},
            content.Section{anchor: "a", heading: "A", text: "body"}
        ],
        deadLinks: []
    };
    def records as list of search.Record init pageRecords(config.defaults(), "x.html", "T", $r);
    testing.assertEqual(len($records), 1);
    testing.assertEqual($records[0].heading, "A");
}

# --- pageKeywords ----------------------------------------------------

func testPageKeywordsFollowsTheSetting() {
    def r as content.Rendered init content.Rendered{
        html: "",
        title: "Concurrency",
        headings: [],
        sections: [],
        deadLinks: []
    };
    def c as config.Config init config.defaults();
    testing.assertContains(pageKeywords($c, $r), "concurrency");
    $c.keywords = false;
    testing.assertEqual(pageKeywords($c, $r), "");
}

# --- redirect --------------------------------------------------------

# A meta refresh plus a plain link, so it works with scripting off and never
# leaves a reader on a blank page.
func testRedirectWorksWithoutScripting() {
    def page as string init redirect(config.defaults(), "guide/index.html");
    testing.assertContains($page, 'http-equiv="refresh"');
    testing.assertContains($page, 'href="guide/index.html"');
    testing.assertContains($page, 'rel="canonical"');
    testing.assertContains($page, "<a href=");
}

# The title is text on this page as on every other. It went in raw until a test
# asked, and an `&` in a book title made an invalid document on the one page
# nobody looks at.
func testRedirectEscapesTheTitle() {
    def c as config.Config init config.defaults();
    $c.title = "Ada & <Grace>";
    def page as string init redirect($c, "guide/index.html");
    testing.assertContains($page, "<title>Ada &amp; &lt;Grace&gt;</title>");
    testing.assertFalse(strings.contains($page, "<Grace>"));
}

func testRedirectEscapesTheLanguageTag() {
    def c as config.Config init config.defaults();
    $c.language = 'en" onload="x';
    testing.assertFalse(strings.contains(redirect($c, "x.html"), 'onload="x"'));
}

# --- cleanSvg --------------------------------------------------------

# What `cleanSvg` refused, or "" when it took the file.
func svgRefusal(markup as string) {
    try {
        cleanSvg($markup, "logo.svg");
    } catch (e) {
        testing.assertEqual($e.kind, "grimoire");
        return $e.message;
    }
    return "";
}

# Artwork goes through, written out again from the tree: the namespace on the
# root, every allowed attribute, text escaped.
func testCleanSvgKeepsArtwork() {
    testing.assertEqual(
        cleanSvg(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">' +
                '<path d="M0 0h24v24H0z" fill="url(#g)"/><title>A &amp; B</title></svg>',
            "logo.svg"),
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">' +
            '<path d="M0 0h24v24H0z" fill="url(#g)"></path><title>A &amp; B</title></svg>');
    testing.assertEqual(
        cleanSvg("<svg><circle r=\"1\"/></svg>", "logo.svg"),
        '<svg xmlns="http://www.w3.org/2000/svg"><circle r="1"></circle></svg>');
}

# A logo is artwork. Each of these runs with the page's origin once inlined, or
# fetches from elsewhere, and is refused rather than quietly cut out.
func testCleanSvgRefusesWhatRunsOrFetches() {
    testing.assertContains(svgRefusal("<svg><script>alert(1)</script></svg>"), "<script>");
    testing.assertContains(svgRefusal("<svg><SCRIPT>x</SCRIPT></svg>"), "<SCRIPT>");
    testing.assertContains(svgRefusal('<svg onload="alert(1)"><g/></svg>'), "onload");
    testing.assertContains(svgRefusal("<svg><g onclick=\"x()\"/></svg>"), "onclick");
    testing.assertContains(
        svgRefusal("<svg><foreignObject><div>x</div></foreignObject></svg>"),
        "<foreignObject>");
    testing.assertContains(
        svgRefusal('<svg xmlns:x="http://www.w3.org/1999/xlink"><a x:href="javascript:alert(1)">' +
            "<circle/></a></svg>"),
        "<a>");
    testing.assertContains(
        svgRefusal('<svg><use href="javascript:alert(1)"/></svg>'),
        "not to a fragment");
    testing.assertContains(
        svgRefusal('<svg><use href="https://example.com/x.svg#a"/></svg>'),
        "not to a fragment");
    testing.assertContains(svgRefusal('<svg><rect href="#a"/></svg>'), "carries a link");
    testing.assertContains(
        svgRefusal('<svg><rect fill="url(https://example.com/t)"/></svg>'),
        "reaches outside");
    testing.assertContains(
        svgRefusal("<svg><style>@import url(x.css);</style></svg>"),
        "a style reaches outside");
    testing.assertContains(
        svgRefusal('<svg><animate attributeName="href" to="javascript:alert(1)"/></svg>'),
        "<animate>");
    # `title` is where an HTML parser goes back to HTML.
    testing.assertContains(
        svgRefusal("<svg><title><img src=\"x\"/></title></svg>"),
        "holds text alone");
}

# Not XML at all, an unclosed script, a document that is not an SVG.
func testCleanSvgRefusesWhatIsNotAnSvg() {
    testing.assertContains(svgRefusal("not markup at all"), "not well-formed XML");
    testing.assertContains(svgRefusal("<svg><circle/><g>never closed"), "not well-formed");
    testing.assertContains(svgRefusal("<svg><circle/><script>never closed"), "logo.svg");
    testing.assertContains(svgRefusal("<html><svg/></html>"), "root element is not <svg>");
}

# What a drawing program leaves in a file is dropped, not refused: a browser
# never draws it.
func testCleanSvgDropsEditorMetadata() {
    def svg as string init '<svg xmlns="http://www.w3.org/2000/svg" ' +
        'xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" ' +
        'xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd" ' +
        'inkscape:version="1.3"><sodipodi:namedview id="n"/><metadata><x/></metadata>' +
        '<g inkscape:label="Layer"><circle r="1"/></g></svg>';
    testing.assertEqual(
        cleanSvg($svg, "logo.svg"),
        '<svg xmlns="http://www.w3.org/2000/svg"><g><circle r="1"></circle></g></svg>');
}

# --- resolveBrand ----------------------------------------------------

func testResolveBrandIsEmptyWithoutALogo() {
    def root as string init sized([1]);
    testing.assertEqual(resolveBrand(configFor($root)).svg, "");
    testing.assertEqual(resolveBrand(configFor($root)).image, "");
    fs.removeAll($root);
}

func testResolveBrandFallsBackWhenTheFileIsMissing() {
    def root as string init sized([1]);
    def c as config.Config init configFor($root);
    $c.logo = "nope.svg";
    testing.assertEqual(resolveBrand($c).svg, "");
    testing.assertEqual(resolveBrand($c).image, "");
    fs.removeAll($root);
}

func testResolveBrandReferencesANonSvg() {
    def root as string init sized([1]);
    fs.writeString(path.join($root, "logo.png"), "not really a png");
    def c as config.Config init configFor($root);
    $c.logo = "logo.png";
    testing.assertEqual(resolveBrand($c).image, "logo.png");
    fs.removeAll($root);
}

# An XML prolog or a DOCTYPE is legal in a standalone file but not inside an
# HTML document, so everything before the root element comes off.
func testResolveBrandDropsAnXmlProlog() {
    def root as string init sized([1]);
    fs.writeString(
        path.join($root, "logo.svg"),
        '<?xml version="1.0"?>' + "\n<svg><circle/></svg>");
    def c as config.Config init configFor($root);
    $c.logo = "logo.svg";
    testing.assertTrue(strings.startsWith(resolveBrand($c).svg, "<svg"));
    fs.removeAll($root);
}

func resolveScriptedLogo() {
    def root as string init sized([1]);
    fs.writeString(path.join($root, "logo.svg"), "<svg><script>alert(1)</script></svg>");
    def c as config.Config init configFor($root);
    $c.logo = "logo.svg";
    defer fs.removeAll($root);
    resolveBrand($c);
}

func resolveMarkupLessLogo() {
    def root as string init sized([1]);
    fs.writeString(path.join($root, "logo.svg"), "not markup at all");
    def c as config.Config init configFor($root);
    $c.logo = "logo.svg";
    defer fs.removeAll($root);
    resolveBrand($c);
}

# A logo that is not artwork stops the build, naming the file.
func testResolveBrandRefusesALogoThatIsNotArtwork() {
    testing.assertThrows("resolveScriptedLogo", "grimoire");
    testing.assertThrows("resolveMarkupLessLogo", "grimoire");
}

# A URL is linked as it stands. Resolving it against `src` is what made it a
# missing file, and the build fell back to the default mark.
func testResolveBrandLinksALogoUrl() {
    def root as string init sized([1]);
    def c as config.Config init configFor($root);
    $c.logo = "https://example.org/brand/mark.svg";
    testing.assertEqual(resolveBrand($c).image, "https://example.org/brand/mark.svg");
    testing.assertEqual(resolveBrand($c).svg, "");
    fs.removeAll($root);
}

func testResolveBrandCarriesTheFavicon() {
    def root as string init sized([1]);
    def c as config.Config init configFor($root);
    testing.assertEqual(resolveBrand($c).favicon, "");
    $c.favicon = "https://example.org/icon.png";
    testing.assertEqual(resolveBrand($c).favicon, "https://example.org/icon.png");
    $c.favicon = "img/icon.png";
    testing.assertEqual(resolveBrand($c).favicon, "img/icon.png");
    fs.removeAll($root);
}

# A raster logo outside `src` is linked at the name it is copied to; the path as
# written would point out of the site from every page.
func testResolveBrandLinksAnOutOfTreeLogoAtItsPlacedName() {
    def root as string init bookWithBrandOutside();
    def c as config.Config init brandConfig($root);
    testing.assertEqual(resolveBrand($c).image, "assets/grimoire-logo.png");
    fs.removeAll($root);
}

# --- brandHref, placeBrandFiles ----------------------------------------

# A book in `docs/` with a raster logo, an SVG logo, and a favicon beside it,
# outside the source tree.
func bookWithBrandOutside() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-brand-");
    fs.mkdirAll(path.join($root, "docs"));
    fs.mkdirAll(path.join($root, "art"));
    fs.writeString(path.join($root, "docs/index.md"), "# Home\n");
    fs.writeString(path.join($root, "docs/inside.png"), "png");
    fs.writeString(path.join($root, "art/mark.png"), "png");
    fs.writeString(path.join($root, "art/mark.svg"), "<svg/>");
    fs.writeString(path.join($root, "art/Icon.ICO"), "ico");
    return $root;
}

func brandConfig(root as string) {
    def c as config.Config init config.defaults();
    $c.srcDir = path.join($root, "docs");
    $c.outDir = path.join($root, "site");
    $c.logo = "../art/mark.png";
    $c.favicon = "../art/Icon.ICO";
    return $c;
}

func testBrandHrefLeavesAUrlAndAnEmptyValueAlone() {
    def c as config.Config init configFor("docs");
    testing.assertEqual(brandHref($c, "", "favicon"), "");
    testing.assertEqual(
        brandHref($c, "https://a.example/i.png", "favicon"),
        "https://a.example/i.png");
    testing.assertEqual(brandHref($c, "//cdn.example/i.png", "favicon"), "//cdn.example/i.png");
}

# Inside the tree the path is the one the file has there, however the value
# spelled it - `../docs/` out and back in is still `docs/`.
func testBrandHrefKeepsAnInTreeFileAtItsPlace() {
    def c as config.Config init configFor("docs");
    testing.assertEqual(brandHref($c, "favicon.ico", "favicon"), "favicon.ico");
    testing.assertEqual(brandHref($c, "./img/icon.png", "favicon"), "img/icon.png");
    testing.assertEqual(brandHref($c, "../docs/icon.png", "favicon"), "icon.png");
}

func testBrandHrefNamesAnOutOfTreeFileAfterItsRole() {
    def c as config.Config init configFor("docs");
    testing.assertEqual(brandHref($c, "../art/Icon.ICO", "favicon"), "assets/grimoire-favicon.ico");
    testing.assertEqual(brandHref($c, "../art/mark.png", "logo"), "assets/grimoire-logo.png");
}

func testOutsideSourceIsAboutLocalFilesOnly() {
    def c as config.Config init configFor("docs");
    testing.assertFalse(outsideSource($c, ""));
    testing.assertFalse(outsideSource($c, "https://a.example/i.png"));
    testing.assertFalse(outsideSource($c, "icon.png"));
    testing.assertTrue(outsideSource($c, "../icon.png"));
    # A sibling whose name starts with the source directory's is not inside it.
    testing.assertTrue(outsideSource($c, "../docs-art/icon.png"));
}

# `copyAssets` mirrors the tree and nothing else, so a favicon or a linked logo
# from beside it never reached the site. An SVG logo is inlined, so it needs no
# copy.
func testCopyAssetsPlacesOutOfTreeBrandFiles() {
    def root as string init bookWithBrandOutside();
    def c as config.Config init brandConfig($root);
    testing.assertEqual(copyAssets($c), 3);
    testing.assertEqual(fs.readString(path.join($root, "site/assets/grimoire-favicon.ico")), "ico");
    testing.assertEqual(fs.readString(path.join($root, "site/assets/grimoire-logo.png")), "png");
    $c.logo = "../art/mark.svg";
    testing.assertEqual(placeBrandFiles($c), 1);
    fs.removeAll($root);
}

func testPlaceBrandFilesLeavesInTreeAndRemoteFilesToOthers() {
    def root as string init bookWithBrandOutside();
    def c as config.Config init brandConfig($root);
    $c.logo = "inside.png";
    $c.favicon = "https://a.example/i.png";
    testing.assertEqual(placeBrandFiles($c), 0);
    $c.favicon = "../art/missing.ico";
    testing.assertEqual(placeBrandFiles($c), 0);
    fs.removeAll($root);
}

# --- buildWarnings: logo and favicon -----------------------------------

func testBuildWarningsNameAMissingFavicon() {
    def root as string init bookWithBrandOutside();
    def c as config.Config init brandConfig($root);
    $c.favicon = "fav1con.ico";
    def warnings as string init strings.join(buildWarnings($c), "\n");
    testing.assertContains($warnings, "favicon not found");
    testing.assertContains($warnings, "fav1con.ico");
    fs.removeAll($root);
}

# Nothing in a build reaches the network, so a URL is never reported missing.
func testBuildWarningsTrustAUrl() {
    def root as string init bookWithBrandOutside();
    def c as config.Config init brandConfig($root);
    $c.logo = "https://a.example/mark.svg";
    $c.favicon = "https://a.example/icon.png";
    testing.assertEqual(len(buildWarnings($c)), 0);
    fs.removeAll($root);
}

func testBuildWarningsAreQuietForFilesThatExist() {
    def root as string init bookWithBrandOutside();
    testing.assertEqual(len(buildWarnings(brandConfig($root))), 0);
    fs.removeAll($root);
}

# --- tocFor ----------------------------------------------------------

# The headings are collected either way - the search index and the PDF bookmarks
# are built from the same pass - so turning the column off skips only the list.
func testTocForFollowsTheSetting() {
    def r as content.Rendered init content.render("## A\n\n## B\n", false, true);
    def c as config.Config init config.defaults();
    testing.assertNotEqual(tocFor($c, $r), "");
    $c.tocPosition = "off";
    testing.assertEqual(tocFor($c, $r), "");
    testing.assertEqual(len($r.headings), 2);
}

# --- copyAssets ------------------------------------------------------
#
# The output directory sitting inside the source tree is a supported layout -
# `serve --watch` carries a whole mechanism for it - and an asset walk that did
# not skip the output would copy the last build into this one, nesting
# `site/site/site/` a level deeper on every run and republishing chapters deleted
# from the sources.

func bookWithNestedOutput() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-nested-");
    fs.mkdirAll(path.join($root, "docs"));
    fs.writeString(path.join($root, "docs/index.md"), "# Book\n");
    fs.writeString(path.join($root, "docs/logo.png"), "x");
    return $root;
}

func nestedConfig(root as string) {
    def c as config.Config init config.defaults();
    $c.srcDir = path.join($root, "docs");
    $c.outDir = path.join($root, "docs/site");
    return $c;
}

func testCopyAssetsSkipsItsOwnOutput() {
    def root as string init bookWithNestedOutput();
    def c as config.Config init nestedConfig($root);
    # Stand in for a previous build: assets already written under the output.
    fs.mkdirAll(path.join($root, "docs/site/assets"));
    fs.writeString(path.join($root, "docs/site/index.html"), "<html></html>");
    fs.writeString(path.join($root, "docs/site/assets/grimoire.css"), 'body{}');

    testing.assertEqual(copyAssets($c), 1);
    testing.assertFalse(fs.isDir(path.join($root, "docs/site/site")));
}

# --- generated files -------------------------------------------------

# A preprocessor's files are treated as lying under `src/_generated/`, so the
# asset pass puts them at that path in the site, beside everything else.
func testCopyAssetsCopiesGeneratedFiles() {
    def root as string init bookWithNestedOutput();
    def c as config.Config init nestedConfig($root);
    def scratch as string init fs.makeTempDir(os.tempDir(), "grimoire-content-");
    fs.mkdirAll(path.join($scratch, "_generated/mermaid"));
    fs.writeString(path.join($scratch, "_generated/mermaid/abc.svg"), "<svg/>");
    fs.writeString(path.join($scratch, "_generated/mermaid/abc.png"), "png");
    $c.contentDir = $scratch;
    testing.assertEqual(copyAssets($c), 3);
    testing.assertEqual(
        fs.readString(path.join($root, "docs/site/_generated/mermaid/abc.svg")),
        "<svg/>");
    testing.assertTrue(fs.isFile(path.join($root, "docs/site/_generated/mermaid/abc.png")));
    fs.removeAll($scratch);
    fs.removeAll($root);
}

# The site's `_generated` is the build's own while a preprocessor runs, so a
# file the last build generated and this one did not is gone: a diagram deleted
# from a chapter, or every edit under `serve --watch`, would otherwise leave
# files behind.
func testGeneratedFilesFromALastBuildDoNotStay() {
    def root as string init bookWithNestedOutput();
    def c as config.Config init nestedConfig($root);
    fs.mkdirAll(path.join($root, "docs/site/_generated/mermaid"));
    fs.writeString(path.join($root, "docs/site/_generated/mermaid/old.svg"), "<svg/>");
    def scratch as string init fs.makeTempDir(os.tempDir(), "grimoire-content-");
    fs.mkdirAll(path.join($scratch, "_generated/mermaid"));
    fs.writeString(path.join($scratch, "_generated/mermaid/new.svg"), "<svg/>");
    $c.contentDir = $scratch;
    copyAssets($c);
    testing.assertFalse(fs.exists(path.join($root, "docs/site/_generated/mermaid/old.svg")));
    testing.assertTrue(fs.isFile(path.join($root, "docs/site/_generated/mermaid/new.svg")));
    # A preprocessor that generated nothing still clears what an earlier one left.
    fs.removeAll(path.join($scratch, "_generated"));
    copyAssets($c);
    testing.assertFalse(fs.exists(path.join($root, "docs/site/_generated")));
    fs.removeAll($scratch);
    fs.removeAll($root);
}

# Without a preprocessor `_generated` is an ordinary name, and whatever the
# output holds under it is left alone.
func testWithoutAPreprocessorTheSitesGeneratedIsLeftAlone() {
    def root as string init bookWithNestedOutput();
    def c as config.Config init nestedConfig($root);
    fs.mkdirAll(path.join($root, "docs/site/_generated"));
    fs.writeString(path.join($root, "docs/site/_generated/keep.txt"), "mine");
    testing.assertEqual(copyAssets($c), 1);
    testing.assertEqual(fs.readString(path.join($root, "docs/site/_generated/keep.txt")), "mine");
    fs.removeAll($root);
}

# Twice, because the failure was cumulative: the count doubled and the tree grew
# a level with each run, so a single call could not have shown it.
func testCopyAssetsIsStableAcrossRuns() {
    def root as string init bookWithNestedOutput();
    def c as config.Config init nestedConfig($root);
    testing.assertEqual(copyAssets($c), 1);
    testing.assertEqual(copyAssets($c), 1);
    testing.assertEqual(copyAssets($c), 1);
    testing.assertFalse(fs.isDir(path.join($root, "docs/site/site")));
}

# The same directory written another way is still the same directory. A textual
# prefix test would compare the spellings and miss this; `absolutePath` resolves
# both sides first, which is also what makes a relative `src` and an absolute
# `--out` comparable.
func testCopyAssetsSkipsItsOutputHoweverItIsSpelled() {
    def root as string init bookWithNestedOutput();
    def c as config.Config init config.defaults();
    $c.srcDir = path.join($root, "docs");
    $c.outDir = $root + "/docs/../docs/./site/";
    fs.mkdirAll(path.join($root, "docs/site"));
    fs.writeString(path.join($root, "docs/site/index.html"), "<html></html>");
    testing.assertEqual(copyAssets($c), 1);
}

# An output directory outside the sources is not excluded from anything: the
# ordinary layout still copies every asset it finds.
func testCopyAssetsCopiesEverythingWhenTheOutputIsElsewhere() {
    def root as string init bookWithNestedOutput();
    def c as config.Config init config.defaults();
    $c.srcDir = path.join($root, "docs");
    $c.outDir = path.join($root, "site");
    testing.assertEqual(copyAssets($c), 1);
    testing.assertTrue(fs.isFile(path.join($root, "site/logo.png")));
}

# --- underVersionControl ---------------------------------------------

# A repository's own metadata is never a book's asset, and `src = "."` puts it
# inside the source tree. `.github` is not version control and stays.
func testVersionControlMetadataIsRecognised() {
    testing.assertTrue(underVersionControl(".git/config"));
    testing.assertTrue(underVersionControl(".git/objects/ab/cdef"));
    testing.assertTrue(underVersionControl("vendor/thing/.hg/store"));
    testing.assertTrue(underVersionControl(".jj/repo"));
    testing.assertFalse(underVersionControl(".github/workflows/test.yml"));
    testing.assertFalse(underVersionControl("docs/gitignore.md"));
    testing.assertFalse(underVersionControl("docs/a.png"));
}

# --- copyAssets with the book at the repository root -----------------

func bookAtItsRoot() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-root-");
    fs.mkdirAll(path.join($root, "sources"));
    fs.mkdirAll(path.join($root, ".git/objects"));
    fs.mkdirAll(path.join($root, ".hidden"));
    fs.writeString(path.join($root, "index.md"), "# Book\n");
    fs.writeString(path.join($root, "a.md"), "# A\n");
    fs.writeString(path.join($root, "notes.csv"), "z");
    fs.writeString(path.join($root, "sources/program.txt"), "x");
    fs.writeString(path.join($root, ".hidden/secret.txt"), "y");
    fs.writeString(path.join($root, ".git/config"), "[core]");
    fs.writeString(path.join($root, "grimoire.toml"), '[book]');
    return $root;
}

# Every path intact, the chapters left as chapters, the repository not published,
# the dotfiles not published, and the manifest that configured the build not
# published either.
func testCopyAssetsFromARootKeepsWholePaths() {
    def root as string init bookAtItsRoot();
    def c as config.Config init config.defaults();
    $c.srcDir = $root;
    $c.outDir = path.join($root, "out");
    $c.configFile = path.join($root, "grimoire.toml");
    testing.assertEqual(copyAssets($c), 2);
    testing.assertTrue(fs.isFile(path.join($root, "out/sources/program.txt")));
    testing.assertTrue(fs.isFile(path.join($root, "out/notes.csv")));
    testing.assertFalse(fs.exists(path.join($root, "out/.hidden")));
    testing.assertFalse(fs.exists(path.join($root, "out/.git")));
    testing.assertFalse(fs.isFile(path.join($root, "out/md")));
    testing.assertFalse(fs.isFile(path.join($root, "out/a.md")));
    testing.assertFalse(fs.isDir(path.join($root, "out/.git")));
    testing.assertFalse(fs.isFile(path.join($root, "out/grimoire.toml")));
    fs.removeAll($root);
}

# --- writeFile -------------------------------------------------------

# The report prints this as "55 KiB". `len` on a string is its rune count, which
# would under-report a book with any non-ASCII text in it.
func testWriteFileReturnsBytesNotRunes() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-bytes-");
    def target as string init path.join($root, "page.html");
    testing.assertEqual(writeFile($target, "abc"), 3);
    # Three umlauts: three characters, six bytes. `len` would say three, and the
    # build summary would under-report every page of a book that is not written
    # in English.
    def umlauts as string init "äöü";
    testing.assertEqual(len($umlauts), 3);
    testing.assertEqual(writeFile($target, $umlauts), 6);
    testing.assertEqual(len(fs.readBytes($target)), 6);
}

# --- theme files -------------------------------------------------------

# A theme file's fonts land in assets/ at their own relative paths, so its
# stylesheet's url(fonts/x.woff2) resolves; a shipped theme copies nothing.
func testAThemesFilesAreCopiedIntoAssets() {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-themefiles-");
    fs.mkdirAll(path.join($dir, "fonts"));
    fs.writeString(path.join($dir, "fonts/a.woff2"), "font-bytes");
    fs.writeString(path.join($dir, "t.toml"), 'files = ["fonts/a.woff2"]');
    def c as config.Config init config.defaults();
    $c.outDir = path.join($dir, "site");
    $c.theme = path.join($dir, "t.toml");
    testing.assertEqual(copyThemeFiles($c), 10);
    testing.assertEqual(fs.readString(path.join($dir, "site/assets/fonts/a.woff2")), "font-bytes");
    $c.theme = "nordic";
    testing.assertEqual(copyThemeFiles($c), 0);
}

# --- dotfiles --------------------------------------------------------

# A dotfile is what nobody meant to publish: a key, a token, editor state. Only
# the ones `[build] dotfiles` lists reach the site.
func testDotfilesAreNotPublishedUnlessListed() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-dot-");
    fs.mkdirAll(path.join($root, "docs/.secret"));
    fs.mkdirAll(path.join($root, "docs/.well-known"));
    fs.mkdirAll(path.join($root, "docs/img"));
    fs.writeString(path.join($root, "docs/index.md"), "# Home\n");
    fs.writeString(path.join($root, "docs/.env"), "TOKEN=x");
    fs.writeString(path.join($root, "docs/.secret/id_rsa"), "key");
    fs.writeString(path.join($root, "docs/img/.DS_Store"), "x");
    fs.writeString(path.join($root, "docs/img/a.png"), "png");
    fs.writeString(path.join($root, "docs/.well-known/security.txt"), "Contact: x");
    fs.writeString(path.join($root, "docs/.nojekyll"), "");
    def c as config.Config init config.defaults();
    $c.srcDir = path.join($root, "docs");
    $c.outDir = path.join($root, "site");
    testing.assertEqual(copyAssets($c), 1);
    testing.assertTrue(fs.isFile(path.join($root, "site/img/a.png")));
    testing.assertFalse(fs.exists(path.join($root, "site/.env")));
    testing.assertFalse(fs.exists(path.join($root, "site/.secret")));
    testing.assertFalse(fs.exists(path.join($root, "site/img/.DS_Store")));
    $c.dotfiles = [".well-known", "./.nojekyll"];
    testing.assertEqual(copyAssets($c), 3);
    testing.assertTrue(fs.isFile(path.join($root, "site/.well-known/security.txt")));
    testing.assertTrue(fs.isFile(path.join($root, "site/.nojekyll")));
    testing.assertFalse(fs.exists(path.join($root, "site/.env")));
    fs.removeAll($root);
}

# --- dead in-page links ----------------------------------------------

func issue(line as int, col as int, what as string, id as string) as doctree.LinkIssue {
    return doctree.LinkIssue{
        pointer: "",
        line: $line,
        col: $col,
        kind: "link",
        id: $id,
        what: $what
    };
}

# A line names the chapter and as much of the position as the parser gave.
func testDeadLineNamesTheChapterAndPosition() {
    testing.assertEqual(
        deadLine("a.md", issue(3, 1, "missing", "x")),
        "a.md:3:1: #x -> no such anchor");
    testing.assertEqual(
        deadLine("a.md", issue(3, 0, "missing", "x")),
        "a.md:3: #x -> no such anchor");
    testing.assertEqual(
        deadLine("a.md", issue(0, 0, "missing", "x")),
        "a.md: #x -> no such anchor");
    testing.assertEqual(
        deadLine("a.md", issue(5, 1, "duplicate", "top")),
        "a.md:5:1: #top -> an HTML block repeats an id the page already has");
}

# The report is in outline order whichever worker finished first, and a
# sound book has none.
func testDeadReportIsInOutlineOrder() {
    def pages as list of DeadPage init [
        DeadPage{chapter: 2, lines: ["c.md:1:1: #z -> no such anchor"]},
        DeadPage{
            chapter: 0,
            lines: ["a.md:1:1: #x -> no such anchor", "a.md:2:1: #y -> no such anchor"]
        }
    ];
    testing.assertEqual(
        deadReport($pages),
        "3 dead in-page links:\na.md:1:1: #x -> no such anchor\na.md:2:1: #y -> no such anchor\n" +
            "c.md:1:1: #z -> no such anchor");
    testing.assertEqual(deadReport([]), "");
}

# A book with two broken chapters, rendered by three workers.
func deadBook() as config.Config {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-dead-");
    def src as string init path.join($root, "src");
    fs.mkdirAll($src);
    fs.writeString(
        path.join($src, "SUMMARY.md"),
        "# Summary\n\n- [One](one.md)\n- [Two](two.md)\n- [Three](three.md)\n");
    fs.writeString(path.join($src, "one.md"), "# One\n\nTo [nowhere](#nowhere).\n");
    fs.writeString(path.join($src, "two.md"), "# Two\n\nTo [two](#two).\n");
    fs.writeString(
        path.join($src, "three.md"),
        "# Three\n\n" + '<div id="three"></div>' + "\n\nTo [gone](#gone).\n");
    def c as config.Config init config.defaults();
    $c.srcDir = $src;
    $c.outDir = path.join($root, "site");
    $c.jobs = 3;
    return $c;
}

# The build fails once every chapter is rendered, listing every dead link of
# the book, not only the first chapter's.
func testABuildWithDeadLinksFailsListingThemAll() {
    def c as config.Config init deadBook();
    def message as string init "";
    try {
        run($c);
    } catch (e) {
        testing.assertEqual($e.kind, "grimoire");
        $message = $e.message;
    }
    testing.assertEqual(
        $message,
        "3 dead in-page links:\none.md:3:1: #nowhere -> no such anchor\n" +
            "three.md:3:1: #three -> an HTML block repeats an id the page already has\n" +
            "three.md:5:1: #gone -> no such anchor");
    fs.removeAll(path.dir($c.srcDir));
}

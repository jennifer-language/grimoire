# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `config.j`, run by `jennifer test src/config_test.j`.
 *
 * The module's whole stance is that a configuration file is user input: an
 * unknown key is ignored, a key of the wrong type keeps its default, and an
 * enumerated setting outside its allowed set falls back rather than reaching the
 * renderer. Those three are what most of the cases below are about - each one is
 * a build that succeeds instead of a build that aborts, so a regression in any of
 * them would be silent.
 * @module config_test
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use testing;
use fs;
use os;
use path;

# --- defaults --------------------------------------------------------

func testDefaultsBuildDocsIntoSite() {
    def c as Config init defaults();
    testing.assertEqual($c.srcDir, "docs");
    testing.assertEqual($c.outDir, "site");
    testing.assertEqual($c.theme, "grimoire");
    testing.assertEqual($c.defaultMode, "auto");
    testing.assertEqual($c.language, "en");
    testing.assertEqual($c.jobs, 0);
}

# Search on, PDF off, highlighting off. The last of those is the one worth
# pinning: turning it on is a decision, not a default.
func testDefaultsHaveSearchOnAndTheRestOff() {
    def c as Config init defaults();
    testing.assertTrue($c.search);
    testing.assertTrue($c.keywords);
    testing.assertFalse($c.pdf);
    testing.assertFalse($c.highlight);
    testing.assertFalse($c.highlightJs);
}

# Off by default, and this is the one default worth being deliberate about: the
# other reading is just as reasonable, and getting it wrong deletes files. A book
# opts in; nothing opts in on its behalf.
func testTheOutputDirectoryIsNotPrunedByDefault() {
    testing.assertFalse(defaults().clean);
}

# On by default, which is what every comparable generator does and what a book
# that writes its own markup needs. The other default would silently change what
# every existing book renders.
func testRawHtmlIsAllowedByDefault() {
    testing.assertTrue(defaults().rawHtml);
}

# "" means the book's own landing page, which is what it linked to before there
# was a setting.
func testTheTitleLinksToTheBookByDefault() {
    testing.assertEqual(defaults().titleUrl, "");
}

func testTitleUrlIsReadFromTheHtmlTable() {
    testing.assertEqual(
        apply(defaults(), '[html]
titleUrl = "https://example.com/"
').titleUrl,
        "https://example.com/");
}

func testRawHtmlIsReadFromTheHtmlTable() {
    testing.assertFalse(apply(defaults(), '[html]
rawHtml = false
').rawHtml);
    testing.assertTrue(apply(defaults(), '[html]
rawHtml = true
').rawHtml);
}

func testCleanIsReadFromTheBuildTable() {
    testing.assertTrue(apply(defaults(), '[build]
clean = true
').clean);
    testing.assertFalse(apply(defaults(), '[build]
clean = false
').clean);
}

func testDefaultsPlaceTheColumnsWhereTheyHaveAlwaysBeen() {
    def c as Config init defaults();
    testing.assertEqual($c.navPosition, "left");
    testing.assertEqual($c.tocPosition, "right");
    testing.assertEqual($c.tocDepth, 3);
}

# --- apply: the happy path -------------------------------------------

func testApplyLayersEveryTable() {
    def toml as string init '[book]
title = "My Book"
language = "de"
src = "chapters"

[build]
out = "public"
jobs = 4

[html]
theme = "nordic"
tocDepth = 2

[search]
enabled = false

[pdf]
enabled = true
paper = "letter"
';
    def c as Config init apply(defaults(), $toml);
    testing.assertEqual($c.title, "My Book");
    testing.assertEqual($c.language, "de");
    testing.assertEqual($c.srcDir, "chapters");
    testing.assertEqual($c.outDir, "public");
    testing.assertEqual($c.jobs, 4);
    testing.assertEqual($c.theme, "nordic");
    testing.assertEqual($c.tocDepth, 2);
    testing.assertFalse($c.search);
    testing.assertTrue($c.pdf);
    testing.assertEqual($c.pdfPaper, "letter");
}

func testApplyReadsStringLists() {
    def c as Config init apply(defaults(), '[book]
authors = ["Ada", "Grace"]
');
    testing.assertEqual(len($c.authors), 2);
    testing.assertEqual($c.authors[0], "Ada");
}

# --- apply: strict -----------------------------------------------------

# A document refused, as kind "config" with the file and the key in the message.
def struct Refused {
    kind as string,
    message as string
};

func refusal(text as string) {
    try {
        applyFrom(defaults(), $text, "book.toml");
    } catch (e) {
        return Refused{kind: $e.kind, message: $e.message};
    }
    return Refused{kind: "", message: ""};
}

func assertRefused(text as string, key as string, says as string) {
    def r as Refused init refusal($text);
    testing.assertEqual($r.kind, "config");
    testing.assertContains($r.message, "book.toml: `" + $key + "`");
    testing.assertContains($r.message, $says);
}

# A misspelt key that is ignored is a setting the author believes is in force.
func testAnUnknownKeyOrSectionIsRefused() {
    assertRefused(
        '[html]
theme = "nordic"
noSuchKey = "whatever"
',
        "html.noSuchKey",
        "not a setting Grimoire knows");
    assertRefused('[nosuchtable]
x = 1
', "nosuchtable", "not a section Grimoire knows");
    assertRefused('title = "loose"
', "title", "not a section Grimoire knows");
    assertRefused('html = 3
', "html", "must be a table");
}

func testAWrongTypeIsRefused() {
    assertRefused(
        '[html]
tocDepth = "three"
',
        "html.tocDepth",
        "must be a whole number, not string");
    assertRefused('[search]
enabled = "yes"
', "search.enabled", "must be true or false");
    assertRefused('[book]
title = 42
', "book.title", "must be a string, not int");
    assertRefused(
        '[book]
authors = ["Ada", 7, "Grace"]
',
        "book.authors",
        "must be a list of strings");
    assertRefused('[html]
titleUrl = 42
', "html.titleUrl", "must be a string");
    assertRefused('[build]
clean = "yes"
', "build.clean", "must be true or false");
}

func testApplyOfAnEmptyDocumentChangesNothing() {
    def c as Config init apply(defaults(), "");
    testing.assertEqual($c.title, defaults().title);
    testing.assertEqual($c.theme, defaults().theme);
}

# --- apply: enumerated settings --------------------------------------

func testTheColourModeIsOneOfThree() {
    testing.assertEqual(apply(defaults(), '[html]
mode = "dark"
').defaultMode, "dark");
    assertRefused('[html]
mode = "chartreuse"
', "html.mode", "auto, light, dark");
    assertRefused('[html]
mode = "bogus"
', "html.mode", "not \"bogus\"");
}

# The dpi a drawn picture's pixels are read at. Only a picture narrower than the
# text column is affected by it - a wider one is scaled to the column whatever it
# says - so this is the knob that stops a small diagram filling the measure.
func testApplyReadsTheImageDpi() {
    testing.assertEqual(defaults().pdfImageDpi, 96);
    testing.assertEqual(apply(defaults(), '[pdf]
imageDpi = 192
').pdfImageDpi, 192);
}

# Zero would divide a picture's pixels by nothing.
func testAnUnusableImageDpiIsRefused() {
    assertRefused('[pdf]
imageDpi = 0
', "pdf.imageDpi", "must be 1 to 2400");
    assertRefused('[pdf]
imageDpi = -5
', "pdf.imageDpi", "not -5");
}

func testThePaperSizeIsA4OrLetter() {
    testing.assertEqual(apply(defaults(), '[pdf]
paper = "letter"
').pdfPaper, "letter");
    assertRefused('[pdf]
paper = "a3"
', "pdf.paper", "a4, letter");
}

func testApplyAcceptsEveryColumnPosition() {
    def c as Config init apply(defaults(), '[html]
navPosition = "right"
tocPosition = "off"
');
    testing.assertEqual($c.navPosition, "right");
    testing.assertEqual($c.tocPosition, "off");
}

func testAnUnknownColumnPositionIsRefused() {
    assertRefused('[html]
navPosition = "sideways"
', "html.navPosition", "left, right, off");
    assertRefused('[html]
tocPosition = "middle"
', "html.tocPosition", "left, right, off");
}

# --- apply: numeric bounds -------------------------------------------

func testNumbersOutsideTheirRangeAreRefused() {
    testing.assertEqual(apply(defaults(), '[html]
tocDepth = 6
').tocDepth, 6);
    assertRefused('[html]
tocDepth = 0
', "html.tocDepth", "must be 1 to 6");
    assertRefused('[html]
tocDepth = 9
', "html.tocDepth", "not 9");
    assertRefused('[html]
tocDepth = -5
', "html.tocDepth", "not -5");
    assertRefused('[search]
bodyChars = -1
', "search.bodyChars", "must be 120 or more");
    assertRefused('[build]
jobs = -3
', "build.jobs", "must be 0 or more");
    assertRefused('[pdf]
bookmarkLevel = 7
', "pdf.bookmarkLevel", "must be 0 to 6");
}

func testANameThatNamesNothingIsRefused() {
    assertRefused('[book]
src = ""
', "book.src", "must not be empty");
    assertRefused('[build]
out = " "
', "build.out", "must not be empty");
}

# On by default: the two machine-readable files cost a re-encoding of what the
# build already has, and a book nobody can read with a program is a book with a
# missing audience.
func testAgentFilesAreOnUntilTurnedOff() {
    testing.assertTrue(defaults().agents);
    testing.assertFalse(apply(defaults(), '[agents]
enabled = false
').agents);
    testing.assertTrue(apply(defaults(), '[agents]
enabled = true
').agents);
}

func testTheSearchBodyHasAFloor() {
    assertRefused('[search]
bodyChars = 10
', "search.bodyChars", "120 or more");
    testing.assertEqual(apply(defaults(), '[search]
bodyChars = 400
').searchBodyChars, 400);
}

# --- the interface language follows the book -------------------------

# A German book gets a German interface without being told twice, and a book that
# says otherwise is taken at its word.
func testUiLanguageFollowsTheBookLanguage() {
    testing.assertEqual(apply(defaults(), '[book]
language = "de"
').uiLanguage, "de");
}

func testUiLanguageCanDifferFromTheBook() {
    def c as Config init apply(defaults(), '[book]
language = "de"

[html]
uiLanguage = "en"
');
    testing.assertEqual($c.language, "de");
    testing.assertEqual($c.uiLanguage, "en");
}

# --- apply: malformed input ------------------------------------------

func decodeBrokenToml() {
    return apply(defaults(), "[unclosed\nkey = ");
}

# A document that does not parse is the `toml` library's own kind, as the
# docblock on `apply` says.
func testApplyThrowsOnADocumentThatDoesNotParse() {
    testing.assertThrows("decodeBrokenToml", "toml");
    testing.assertContains(refusal("[unclosed\nkey = ").message, "book.toml: ");
}

# --- load ------------------------------------------------------------

func testLoadOfAMissingFileIsTheDefaults() {
    def c as Config init load(path.join(os.tempDir(), "grimoire-no-such-config.toml"));
    testing.assertEqual($c.title, defaults().title);
    testing.assertEqual($c.srcDir, defaults().srcDir);
}

func testLoadReadsAFile() {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-config-");
    def file as string init path.join($dir, "grimoire.toml");
    fs.writeString($file, '[book]
title = "From disk"
');
    testing.assertEqual(load($file).title, "From disk");
    fs.removeAll($dir);
}

# --- plugin tables ---------------------------------------------------

# A plugin's whole table reaches it as JSON, and a key can be anything TOML
# allows - a redirect table is a path to a path. A pointer separates its segments
# with `/` too, so a key of that shape has to be escaped or it addresses two
# levels that are not there, and the build fails with `no key "old"` and nothing
# about the plugin in it.
func testAPluginSettingKeyMayHoldASlash() {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-config-");
    def file as string init path.join($dir, "grimoire.toml");
    fs.writeString(
        $file,
        '[book]
title = "Moved"

[renderer.redirects]
"old/page.html" = "new/page.html"
"plain.html" = "index.html"
');
    def c as Config init load($file);
    testing.assertEqual(len($c.renderers), 1);
    def settings as json.Value init json.decode($c.renderers[0].settings);
    testing.assertEqual(json.asString($settings, "/old~1page.html"), "new/page.html");
    testing.assertEqual(json.asString($settings, "/plain.html"), "index.html");
    fs.removeAll($dir);
}

# JSON has no date, so a TOML date-time crosses as its RFC 3339 text. The branch
# is the one a plugin table rarely takes, which is how a call to a function that
# does not exist sat in it unnoticed.
func testAPluginDatetimeSettingCrossesAsText() {
    def doc as toml.Value init toml.decode("at = 1979-05-27T07:32:00Z\n");
    testing.assertEqual(jsonOf($doc, "/at", []), '"1979-05-27T07:32:00Z"');
}

# A local date, time or date-time has no offset, so it crosses as its TOML text.
func testAPluginLocalDateSettingCrossesAsText() {
    def doc as toml.Value init toml.decode(
        "d = 0979-05-07\nt = 07:32:00.25\ndt = 1979-05-27T07:32:00\n");
    testing.assertEqual(jsonOf($doc, "/d", []), '"0979-05-07"');
    testing.assertEqual(jsonOf($doc, "/t", []), '"07:32:00.25"');
    testing.assertEqual(jsonOf($doc, "/dt", []), '"1979-05-27T07:32:00"');
}

func testAPointerKeyEscapesInTheOrderTheStandardSays() {
    testing.assertEqual(pointerKey("plain.html"), "plain.html");
    testing.assertEqual(pointerKey("old/page.html"), "old~1page.html");
    testing.assertEqual(pointerKey("a~b"), "a~0b");
    # `~` first, then `/`: the other order turns the `~1` it just wrote into
    # `~01` and the key stops resolving.
    testing.assertEqual(pointerKey("a~/b"), "a~0~1b");
}

# --- validPosition, showsNav, showsToc -------------------------------

func testValidPositionAcceptsExactlyThreeValues() {
    testing.assertTrue(validPosition("left"));
    testing.assertTrue(validPosition("right"));
    testing.assertTrue(validPosition("off"));
    testing.assertFalse(validPosition("middle"));
    testing.assertFalse(validPosition(""));
    testing.assertFalse(validPosition("Left"));
}

func testShowsNavAndShowsTocFollowThePositions() {
    def c as Config init defaults();
    testing.assertTrue(showsNav($c));
    testing.assertTrue(showsToc($c));
    $c.navPosition = "right";
    testing.assertTrue(showsNav($c));
    $c.navPosition = "off";
    testing.assertFalse(showsNav($c));
    $c.tocPosition = "off";
    testing.assertFalse(showsToc($c));
}

# --- the highlighting pair -------------------------------------------

# `highlight` is the master switch. A book that says "no highlighting" must not
# start making third-party requests because a second table was left enabled.
func testHighlightJsNeedsHighlightOn() {
    def c as Config init defaults();
    $c.highlightJs = true;
    testing.assertFalse(usesHighlightJs($c));
    testing.assertTrue(highlightJsIgnored($c));
    $c.highlight = true;
    testing.assertTrue(usesHighlightJs($c));
    testing.assertFalse(highlightJsIgnored($c));
}

func testHighlightJsNeedsACdn() {
    def c as Config init defaults();
    $c.highlight = true;
    $c.highlightJs = true;
    $c.highlightCdn = "";
    testing.assertFalse(usesHighlightJs($c));
}

func testBuiltInHighlightingAloneMakesNoRequests() {
    def c as Config init defaults();
    $c.highlight = true;
    testing.assertFalse(usesHighlightJs($c));
    testing.assertFalse(highlightJsIgnored($c));
}

# --- the author lines ------------------------------------------------

# Two forms, and only one of them is labelled: the meta tag and the PDF Info
# dictionary are read by software and want the names alone.
func testAuthorLineIsTheBareNames() {
    def c as Config init defaults();
    $c.authors = ["Ada Lovelace", "Grace Hopper"];
    testing.assertEqual(authorLine($c), "Ada Lovelace, Grace Hopper");
}

func testAuthorCreditIsLabelled() {
    def c as Config init defaults();
    $c.authors = ["Ada Lovelace"];
    testing.assertEqual(authorCredit($c), "Written by Ada Lovelace");
    $c.authorsLabel = "Built with love by";
    testing.assertEqual(authorCredit($c), "Built with love by Ada Lovelace");
}

func testAnEmptyLabelPrintsTheNamesAlone() {
    def c as Config init defaults();
    $c.authors = ["Ada Lovelace"];
    $c.authorsLabel = "";
    testing.assertEqual(authorCredit($c), "Ada Lovelace");
    $c.authorsLabel = "   ";
    testing.assertEqual(authorCredit($c), "Ada Lovelace");
}

func testBothAuthorFormsAreEmptyWithNoAuthors() {
    def c as Config init defaults();
    testing.assertEqual(authorLine($c), "");
    testing.assertEqual(authorCredit($c), "");
}

# Generated files live in the scratch tree, so there are none without one, and
# `srcDir` itself is never mistaken for it.
func testGeneratedDirIsInTheScratchTreeOnly() {
    def c as Config init defaults();
    $c.srcDir = "docs";
    testing.assertEqual(generatedDir($c), "");
    $c.contentDir = "docs";
    testing.assertEqual(generatedDir($c), "");
    $c.contentDir = "/tmp/grimoire-content-1";
    testing.assertEqual(generatedDir($c), "/tmp/grimoire-content-1/_generated");
    testing.assertEqual(generatedName(), "_generated");
}

# --- plugin tables: Grimoire's own keys ------------------------------

# `module` and `timeout` say how a plugin runs, so they are read here and kept
# out of the settings the plugin receives; its own keys go through untouched.
func testAPluginTableMayNameAModule() {
    def c as Config init apply(
        defaults(),
        '[preprocessor.mine]
module = "tools/mine.j"
style = "dark"

[renderer.slow]
command = "./tools/slow"
timeout = 30
');
    testing.assertEqual($c.preprocessors[0].module, "tools/mine.j");
    testing.assertEqual($c.preprocessors[0].timeout, 600);
    testing.assertEqual($c.preprocessors[0].settings, '{"style":"dark"}');
    testing.assertEqual($c.renderers[0].module, "");
    testing.assertEqual($c.renderers[0].timeout, 30);
    testing.assertEqual($c.renderers[0].settings, '{"command":"./tools/slow"}');
}

func testAPluginTableIsCheckedForGrimoiresKeys() {
    assertRefused(
        '[preprocessor.mine]
module = "tools/mine"
',
        "preprocessor.mine.module",
        "must name a `.j` file");
    assertRefused(
        '[preprocessor.mine]
module = "tools/mine.j"
command = "./tools/mine"
',
        "preprocessor.mine",
        "a module or a program");
    assertRefused(
        '[preprocessor.mine]
module = "tools/mine.j"
args = ["-v"]
',
        "preprocessor.mine",
        "a module or a program");
    assertRefused('[renderer.slow]
timeout = -1
', "renderer.slow.timeout", "must be 0 or more");
    assertRefused(
        '[renderer.slow]
args = ["-v", 2]
',
        "renderer.slow.args",
        "must be a list of strings");
    assertRefused('[renderer.slow]
command = ""
', "renderer.slow.command", "must not be empty");
    assertRefused('[renderer]
slow = 1
', "renderer.slow", "must be a table");
}

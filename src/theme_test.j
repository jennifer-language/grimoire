# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `theme.j`, run by `jennifer test src/theme_test.j`.
 *
 * The themes and the theme-file format are tested in `@jennifer/themes`; what
 * is Grimoire's is the default, the fallback for an unknown name, which layer
 * the site and the book draw with, and what a theme file adds to the
 * stylesheet.
 * @module theme_test
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use testing;
use strings;
use fs;
use os;
use path;

func testFallbackIsGrimoire() {
    testing.assertEqual(fallback(), "grimoire");
}

# The fallback has to be a theme that exists, or a typo in `grimoire.toml` would
# degrade to nothing rather than to a themed site.
func testFallbackResolves() {
    testing.assertTrue(has(fallback()));
}

# The shell cap in `stylesheet.j` is sized so that both side columns at their
# widest still leave room for the roomiest theme's measure. That sum is written
# there as a number, and this keeps it honest: a theme in the deck asking for
# more than 860 would start taking width off its own prose on a wide screen.
func testNoThemeAsksForAWiderMeasureThanTheShellAllows() {
    for (def name in names()) {
        testing.assertTrue(web($name).contentWidth <= 860);
    }
}

func testHasRejectsAnUnknownName() {
    testing.assertFalse(has("nosuchtheme"));
    testing.assertFalse(has(""));
    testing.assertFalse(has("Grimoire"));
}

func testIsFileIsTheExtension() {
    testing.assertTrue(isFile("theme/house.toml"));
    testing.assertFalse(isFile("nordic"));
}

func testStylesheetNamesTheThemeItRendered() {
    for (def name in names()) {
        def css as string init stylesheetFor($name);
        testing.assertContains($css, "grimoire theme: ");
        testing.assertContains($css, "(" + $name + ")");
    }
}

# Every theme has to produce a stylesheet a browser can actually use: both colour
# schemes, the metrics the layout reads, and the layout rules themselves.
func testEveryStylesheetCarriesBothPalettesAndTheLayout() {
    for (def name in names()) {
        def css as string init stylesheetFor($name);
        testing.assertContains($css, "--gr-bg:");
        testing.assertContains($css, "--gr-sidebar-w:");
        testing.assertContains($css, "prefers-color-scheme: dark");
        testing.assertContains($css, ':root[data-theme="dark"]');
        testing.assertContains($css, ':root[data-theme="light"]');
        testing.assertContains($css, ".gr-shell");
        testing.assertContains($css, "@media print");
    }
}

# A typo degrades to the default rather than to no site; the commands refuse
# the name before a build, so this is only the last line.
func testAnUnknownNameIsTheFallback() {
    testing.assertEqual(stylesheetFor("nosuchtheme"), stylesheetFor(fallback()));
    testing.assertEqual(resolve("").theme.name, fallback());
}

# The site draws with the web layer, the book with the print layer, whose dark
# palette is its light one: paper is white whatever the screen prefers.
func testTheBookDrawsWithThePrintLayer() {
    for (def name in names()) {
        testing.assertEqual(web($name).layer, "web");
        testing.assertEqual(paper($name).layer, "print");
        testing.assertEqual(paper($name).dark, paper($name).light);
    }
}

func testCatalogHasALinePerTheme() {
    testing.assertEqual(len(catalog()), len(names()));
}

# The catalog sorts, because someone reading `grimoire themes` is looking a
# name up; and every line begins with it.
func testCatalogIsAlphabeticalAndStartsWithTheName() {
    def previous as string init "";
    for (def line in catalog()) {
        testing.assertTrue(has(strings.split($line, " ")[0]));
        testing.assertContains($line, " - ");
        testing.assertTrue($previous == "" or $previous < $line);
        $previous = $line;
    }
}

# writeTheme puts a theme file, and the files it names, into a fresh directory.
func writeTheme(toml as string, extra as map of string to string) {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-resolve-");
    fs.writeString(path.join($dir, "t.toml"), $toml);
    for (def name in $extra) {
        fs.mkdirAll(path.dir(path.join($dir, $name)));
        fs.writeString(path.join($dir, $name), $extra[$name]);
    }
    return path.join($dir, "t.toml");
}

func testResolveAFileExtendsTheNamedTheme() {
    def file as string init writeTheme('extends = "carbon"' + "\n" + 'label = "Mine"', {});
    def t as themefile.Loaded init resolve($file);
    testing.assertEqual($t.theme.label, "Mine");
    testing.assertEqual($t.theme.light, resolve("carbon").theme.light);
    testing.assertEqual($t.theme.radius, resolve("carbon").theme.radius);
}

func testResolveAFileWithoutExtendsUsesTheDefault() {
    def t as themefile.Loaded init resolve(writeTheme('label = "Mine"', {}));
    testing.assertEqual($t.theme.dark, resolve(fallback()).theme.dark);
}

func testResolveRefusesAnUnknownBase() {
    try {
        resolve(writeTheme('extends = "nordik"', {}));
        testing.assertTrue(false);
    } catch (e) {
        testing.assertEqual($e.kind, "theme");
        testing.assertContains($e.message, "extends nordik, which is not a shipped theme");
    }
}

# A theme file's own stylesheet follows the generated one, so it wins; a
# shipped theme adds nothing to the generated sheet.
func testAThemeStylesheetIsAppended() {
    def file as string init writeTheme(
        'stylesheet = "t.css"',
        {"t.css": '.marker { color: red; }'});
    def css as string init stylesheetFor($file);
    testing.assertTrue(strings.indexOf($css, ":root") < strings.indexOf($css, ".marker"));
    testing.assertEqual(stylesheetFor("nordic"), stylesheet.render(web("nordic")));
}

# A `[web]` stylesheet is used on the site instead of the one for every layer.
func testTheWebStylesheetWins() {
    def file as string init writeTheme(
        'stylesheet = "all.css"' + "\n[web]\n" + 'stylesheet = "web.css"',
        {"all.css": '.everywhere { }', "web.css": '.site { }'});
    def css as string init stylesheetFor($file);
    testing.assertContains($css, '.site { }');
    testing.assertFalse(strings.contains($css, ".everywhere"));
}

# Self-hosted faces get their `@font-face` rules before the theme's own
# stylesheet, naming the file where the build copies it: beside the CSS.
func testFontFacesAreWrittenAndCopied() {
    def file as string init writeTheme(
        'stylesheet = "t.css"' + "\n[[font]]\n" + 'family = "House Sans"' + "\n" +
            'file = "fonts/house.woff2"',
        {"fonts/house.woff2": "x", "t.css": '.marker { }'});
    def t as themefile.Loaded init resolve($file);
    testing.assertEqual($t.files, ["fonts/house.woff2"]);
    def css as string init stylesheetFor($file);
    testing.assertContains($css, 'font-family: "House Sans";');
    testing.assertContains($css, 'url("fonts/house.woff2")');
    testing.assertTrue(strings.indexOf($css, "@font-face") < strings.indexOf($css, ".marker"));
}

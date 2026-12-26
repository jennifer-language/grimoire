# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `stylesheet.j`, run by `jennifer test src/stylesheet_test.j`.
 *
 * The themes, their colours and their contrast are the deck's to test; what is
 * Grimoire's is the shape of the sheet: every mode block carries every
 * palette, the column widths, and the layout rules the rest of the program
 * relies on.
 * @module stylesheet_test
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use testing;
use strings;

import "@jennifer/themes/" as themes;

# sample is the default theme as the site shows it.
func sample() {
    return themes.forLayer(themes.byName("grimoire"), "web");
}

# --- stylesheet ------------------------------------------------------

func testStylesheetNamesItsTheme() {
    testing.assertContains(render(sample()), "grimoire theme: Grimoire (grimoire)");
}

func testStylesheetCarriesTheThemeMetrics() {
    def css as string init render(sample());
    def r as model.Resolved init sample();
    testing.assertContains($css, "--gr-radius: " + convert.toString($r.radius) + "px;");
    testing.assertContains($css, "--gr-content-w: " + convert.toString($r.contentWidth) + "px;");
    testing.assertContains($css, "--gr-font-body: " + $r.fontBody + ";");
    testing.assertContains($css, "--gr-sidebar-w:");
    testing.assertContains($css, "--gr-toc-w:");
    testing.assertContains($css, "--gr-topbar-h:");
}

# --- the two side columns grow with the viewport ---------------------

# Both hold titles, and a title is as long as it is: at a fixed width the only
# thing that gives is the line count, which turns a list meant to be scanned into
# a paragraph. They scale with the viewport instead.
func testTheSideColumnsScaleWithTheViewport() {
    def css as string init render(sample());
    testing.assertContains($css, "--gr-sidebar-w: clamp(302px, 19vw, 400px);");
    testing.assertContains($css, "--gr-toc-w: clamp(232px, 15vw, 340px);");
}

# The floors are the widths these columns have always had, so nothing renders
# differently below the point where the viewport share overtakes them - about
# 1590px for the sidebar. A narrow screen is not what this was about.
func testTheFloorsAreTheOldFixedWidths() {
    testing.assertEqual(SIDEBAR_MIN, 302);
    testing.assertEqual(TOC_MIN, 232);
    testing.assertTrue(SIDEBAR_MAX > SIDEBAR_MIN);
    testing.assertTrue(TOC_MAX > TOC_MIN);
}

# The invariant that makes the growth free rather than borrowed: at the cap,
# both columns at their widest still leave room for the roomiest theme's measure
# and the padding around it. Without this, widening a column would only narrow
# the prose.
# 860 is the roomiest measure any shipped theme asks for, and 68 is the padding
# the text column carries either side of it. `theme_test.j` holds the other half
# of this: it fails if a theme is ever added that wants more than 860, which is
# the moment this number would go quietly wrong.
func testTheShellCapCoversBothColumnsAndTheWidestMeasure() {
    testing.assertTrue(SHELL_MAX >= SIDEBAR_MAX + TOC_MAX + 860 + 68);
}

# A column that keeps growing stops being navigation and becomes a second column
# of text, so both are capped well short of the measure beside them.
func testNeitherColumnGrowsIntoASecondTextColumn() {
    testing.assertTrue(SIDEBAR_MAX <= 460);
    testing.assertTrue(TOC_MAX <= 400);
}

# The dark palette appears three times over: once under the media query for a
# reader who chose nothing, and once under each explicit attribute so the in-page
# selector can override the system preference in either direction.
func testStylesheetCoversAllThreeWaysAModeCanBeChosen() {
    def css as string init render(sample());
    testing.assertContains($css, "@media (prefers-color-scheme: dark)");
    testing.assertContains($css, ':root:not([data-theme="light"])');
    testing.assertContains($css, ':root[data-theme="dark"]');
    testing.assertContains($css, ':root[data-theme="light"]');
}

# A reader whose system is dark and who never touches the selector gets the
# `@media` block and nothing else, so the code and admonition colours have to be
# in it. One missing there is light token colours on a dark page.
func testEveryModeBlockCarriesEveryPalette() {
    def r as model.Resolved init sample();
    def darkKey as string init css.syntaxRows($r.syntaxDark, PREFIX)[1];
    def lightKey as string init css.syntaxRows($r.syntaxLight, PREFIX)[1];
    testing.assertNotEqual($darkKey, $lightKey);
    def blocks as list of string init strings.split(render($r), '}');
    def dark as int init 0;
    def light as int init 0;
    for (def block in $blocks) {
        if (strings.contains($block, $darkKey + ";")) {
            testing.assertContains($block, "--gr-adm-note: #6cb0f8");
            testing.assertContains($block, "--gr-bg: " + $r.dark.bg + ";");
            $dark = $dark + 1;
        }
        if (strings.contains($block, $lightKey + ";")) {
            testing.assertContains($block, "--gr-adm-note: #1f6feb");
            testing.assertContains($block, "--gr-bg: " + $r.light.bg + ";");
            $light = $light + 1;
        }
    }
    testing.assertEqual($dark, 2);
    testing.assertEqual($light, 2);
}

# The panel and its label both read the two properties a modifier class sets, so
# the class and the ramp can only be right together.
func testTheAdmonitionRulesReadTheRamp() {
    def css as string init render(sample());
    testing.assertContains($css, '.gr-content .gr-adm {');
    testing.assertContains($css, "background: var(--gr-adm-fill);");
    testing.assertContains($css, "border-left: 3px solid var(--gr-adm-accent);");
    testing.assertContains($css, "color: var(--gr-adm-accent);");
    for (def kind in ["note", "tip", "important", "warning", "caution"]) {
        testing.assertContains($css, ".gr-adm-" + $kind);
        testing.assertContains($css, "--gr-adm-accent: var(--gr-adm-" + $kind + ");");
    }
}

# A title is the author's words and is left as written; the standing labels are
# the engine's and are set in small capitals.
func testACustomTitleIsNotSetInCapitals() {
    testing.assertContains(render(sample()), "text-transform: none;");
    testing.assertContains(render(sample()), ".gr-content .gr-adm-titled");
}

# A callout is a unit the way a code block and a table are: split across a page
# break it reads as two things, one of them unlabelled.
func testACalloutIsNotBrokenAcrossAPrintedPage() {
    # A raw string: a cooked one reads the braces as an interpolation.
    testing.assertContains(render(sample()), '.gr-content .gr-adm { break-inside: avoid; }');
}

func testStylesheetEndsWithTheLayoutRules() {
    def css as string init render(sample());
    testing.assertContains($css, ".gr-shell");
    testing.assertContains($css, ".gr-topbar");
    testing.assertContains($css, ".gr-content");
    testing.assertContains($css, "@media print");
}

# The other half of the column-placement feature: `layout.j` writes `data-nav`
# and `data-toc` onto the shell, and these selectors are the only thing that
# reads them. The two files can only be right together.
func testStylesheetPlacesBothNavigationColumns() {
    def css as string init render(sample());
    testing.assertContains($css, '.gr-shell[data-nav="left"] .gr-sidebar');
    testing.assertContains($css, '.gr-shell[data-nav="right"] .gr-sidebar');
    testing.assertContains($css, '.gr-shell[data-toc="left"] .gr-toc');
    testing.assertContains($css, '.gr-shell[data-toc="right"] .gr-toc');
    testing.assertContains($css, '.gr-shell[data-nav="off"] .gr-toc');
}

# A grid would need a column template per combination; the row is flex so that a
# column simply missing costs nothing. Undoing that quietly breaks six of the
# nine arrangements, and only in a browser.
func testTheShellIsAFlexRow() {
    def css as string init render(sample());
    testing.assertContains($css, "display: flex");
    # A raw string: a brace in a cooked one opens an interpolation slot.
    testing.assertContains($css, '.gr-main { flex: 1 1 auto; min-width: 0;');
}

func testStylesheetIsDeterministic() {
    testing.assertEqual(render(sample()), render(sample()));
}

# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * Grimoire's side of the themes: they come from `@jennifer/themes`, the deck
 * Grimoire shares with cantrip and lore, and this module picks the default,
 * resolves an `html.theme` setting and hands back a ready-to-write
 * stylesheet. Adding a theme happens in the deck; nothing here changes.
 * @module theme
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;

import "@jennifer/themes/" as themes;
import "@jennifer/themes/css.j" as css;
import "@jennifer/themes/model.j" as model;
import "@jennifer/themes/themefile.j" as themefile;
import "./stylesheet.j" as stylesheet;

/**
 * Where the shipped themes are shown, each with both palettes and
 * screenshots of the apps that use it.
 */
export def const SITE as string init themes.SITE;

/**
 * The name of the theme used when the configuration names none, and the one a
 * theme file extends when it names none.
 * @return {string} the fallback theme name
 */
export func fallback() as string {
    return "grimoire";
}

/**
 * The names of the shipped themes, alphabetically.
 * @return {list of string} the theme names
 */
export func names() as list of string {
    return themes.names();
}

/**
 * Whether a theme of that name ships with Grimoire.
 * @param name {string} the theme name
 * @return {bool} true when the name resolves
 */
export func has(name as string) as bool {
    return themes.has($name);
}

/**
 * Whether an `html.theme` setting names a theme file rather than a shipped
 * theme.
 * @param spec {string} the setting
 * @return {bool} true when it ends in `.toml`
 */
export func isFile(spec as string) as bool {
    return themefile.isFile($spec);
}

/**
 * The theme an `html.theme` setting names, with a theme file's extras.
 *
 * A name is looked up among the shipped themes; an unknown one falls back to
 * the default, so a typo degrades to a themed site rather than no site (the
 * commands refuse it before building). A setting ending in `.toml` is a theme
 * file, read on top of the shipped theme it `extends` (the default when it
 * names none).
 * @param spec {string} a shipped theme's name, or a theme file's path
 * @return {themefile.Loaded} the theme and, for a file, its directory,
 *     stylesheets, files and font faces
 * @throws {Error} kind "theme" when a theme file is unusable or extends an
 *   unknown theme
 */
export func resolve(spec as string) as themefile.Loaded {
    def name as string init $spec;
    if (not themefile.isFile($spec) and not themes.has($spec)) {
        $name = fallback();
    }
    return themes.resolve($name, fallback());
}

/**
 * The theme as the site shows it: the deck's `web` layer.
 * @param spec {string} a shipped theme's name, or a theme file
 * @return {model.Resolved} the resolved theme
 * @throws {Error} kind "theme" when a theme file is unusable
 */
export func web(spec as string) as model.Resolved {
    return themes.forLayer(resolve($spec).theme, "web");
}

/**
 * The theme as the printed book draws it: the deck's `print` layer, whose
 * light palette is the paper's.
 * @param spec {string} a shipped theme's name, or a theme file
 * @return {model.Resolved} the resolved theme
 * @throws {Error} kind "theme" when a theme file is unusable
 */
export func paper(spec as string) as model.Resolved {
    return themes.forLayer(resolve($spec).theme, "print");
}

/**
 * The stylesheet for a theme, ready to write to `assets/grimoire.css`.
 *
 * A theme file's `@font-face` rules and its own stylesheet follow the
 * generated sheet, so its rules and its `--gr-*` overrides win over the
 * shipped values. Its fonts are copied into `assets/` at their relative paths,
 * beside this file, so the rules name them as they are.
 * @param spec {string} a shipped theme's name, or a theme file
 * @return {string} the stylesheet source
 * @throws {Error} kind "theme" when a theme file is unusable
 */
export func stylesheetFor(spec as string) as string {
    def l as themefile.Loaded init resolve($spec);
    def out as string init stylesheet.render(themes.forLayer($l.theme, "web"));
    def faces as string init css.fontFaces($l.faces, "");
    if ($faces != "") {
        $out = $out + "\n/* the theme's fonts */\n" + $faces;
    }
    def own as string init themefile.stylesheetFor($l, "web");
    if ($own != "") {
        $out = $out + "\n/* the theme's own stylesheet */\n" +
            fs.readString(path.join($l.dir, $own));
    }
    return $out;
}

/**
 * A one-line catalog of the shipped themes, for `grimoire themes`, sorted by
 * name: `name - Label: description`.
 * @return {list of string} one description line per theme
 */
export func catalog() as list of string {
    return themes.catalogLines();
}

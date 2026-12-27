# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * The Grimoire build configuration: a `Config` value with a working default for
 * every field, plus the `grimoire.toml` reader that layers a book's own settings
 * on top. Every knob has a default, so a directory of Markdown files builds with
 * no configuration file at all.
 * @module config
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use toml;
use io;
use json;
use fs;
use strings;
use lists;
use convert;
use time;
use maps;
use path;

import "@jennifer/plugins/pluginkit.j" as kit;

/**
 * A resolved book configuration. The `book` fields describe the document, the
 * `html` fields the generated site, and the `pdf` fields the printable build.
 * @field title {string} the book title, shown in the sidebar and every page title
 * @field description {string} a one-line description, emitted as a meta tag
 * @field authors {list of string} the book's authors
 * @field authorsLabel {string} what introduces the author names where a reader
 *   sees them - the page footer and the PDF cover ("" for the names alone)
 * @field language {string} the BCP 47 language tag for the `html` element
 * @field uiLanguage {string} the language Grimoire's own strings are rendered in
 *   - "Search", "On this page", the colour-mode buttons. Follows `language`
 *   unless it is set, for the book written in one language whose reader-facing
 *   furniture should be in another
 * @field srcDir {string} the directory holding the Markdown sources
 * @field contentDir {string} the directory chapters are *read* from, which is
 *   `srcDir` unless a preprocessor rewrote them into a scratch tree. Derived by
 *   the build rather than configured; `config.contentDir` reads it
 * @field configFile {string} the manifest this configuration was read from, so
 *   the asset pass can leave it out of the site. It only ever *is* in the source
 *   tree for a book whose `src` is its own root, and Grimoire's input is not the
 *   book's content. Derived from the command line, not configured
 * @field outDir {string} the directory the site is written to
 * @field dotfiles {list of string} paths under `srcDir` that begin with a dot, or
 *   lie under a directory that does, and are published all the same
 *   (`.well-known`, `.nojekyll`); every other dotfile in the source tree is left
 *   out of the site
 * @field clean {bool} empty the output directory before building, so a chapter
 *   deleted from the book stops being published. Off by default, because the
 *   other reading is just as reasonable - an output directory can hold files
 *   that were never Grimoire's to begin with
 * @field theme {string} the built-in theme name
 * @field defaultMode {string} the initial colour mode: "auto", "light", or "dark"
 * @field rawHtml {bool} emit a hand-written HTML block from the Markdown source
 *   verbatim. On by default, which is what every comparable generator does and
 *   what a book that writes its own markup needs; off escapes those blocks, for
 *   a book assembled from Markdown its author did not write
 * @field tocDepth {int} the deepest heading level shown in the per-page contents
 * @field navPosition {string} which side the book-contents sidebar sits on:
 *   "left", "right", or "off" to build the pages without it at all
 * @field tocPosition {string} which side the per-page contents column sits on:
 *   "left", "right", or "off" to build the pages without it at all
 * @field sectionNumbers {bool} whether the sidebar numbers its chapters
 * @field footer {string} HTML placed in the page footer, emitted verbatim ("" for none)
 * @field titleUrl {string} where the title in the top bar links ("" for the
 *   book's own landing page, which is the default). Set it to send a reader back
 *   to the site the book is part of. Used as written rather than resolved per
 *   page, so an absolute or root-relative URL is what belongs here
 * @field repoUrl {string} a source-repository URL linked from the top bar ("" for none)
 * @field repoLabel {string} the label for the repository link
 * @field editUrlTemplate {string} an edit-this-page URL with a `{path}` slot ("" for none)
 * @field favicon {string} a favicon, relative to the source dir, or a URL ("" for none)
 * @field logo {string} a logo beside the title, relative to the source dir, or a URL ("" for none)
 * @field keywords {bool} derive a `keywords` meta tag for each page from its own
 *   title, headings, and code spans
 * @field keywordStopwords {list of string} further words this book's keyword pass
 *   should ignore, on top of the list for the book's language
 * @field search {bool} whether to build the search index and ship the search UI
 * @field searchBodyChars {int} how much body text each search record keeps
 * @field agents {bool} write the two files a program reads rather than a reader:
 *   `llms.txt` at the site root and the search index as JSON
 * @field preprocessors {list of Plugin} the `[preprocessor.NAME]` tables, in the
 *   order the file lists them
 * @field renderers {list of Plugin} the `[renderer.NAME]` tables, in the order
 *   the file lists them
 * @field pdf {bool} whether `grimoire build` also renders the PDF
 * @field pdfOutput {string} the PDF path, relative to the output directory
 * @field pdfPaper {string} the page size: "a4" or "letter"
 * @field pdfBookmarkLevel {int} bookmark headings up to this level (0 disables)
 * @field pdfPageNumbers {bool} print "page/total" in the footer of every PDF page
 * @field pdfFooterLeft {string} a template for the left of the PDF page footer,
 *   with `{version}` and `{commit}` slots ("" leaves that side empty)
 * @field pdfTitlePage {bool} open the PDF with a title page; off starts it at the
 *   first chapter
 * @field pdfImageDpi {int} the resolution a picture's pixels are read at when it
 *     is drawn into the PDF: higher packs the same picture into a smaller box on
 *     the page. Only reaches a picture narrower than the text column, since a
 *     wider one is scaled to the column whatever its dpi
 * @field pdfExclude {list of string} chapters to leave out of the PDF, as source
 *   paths relative to `src`; a trailing `/` excludes a whole directory
 * @field jobs {int} chapters to render in parallel (0 = one per CPU)
 * @field highlight {bool} whether code blocks are highlighted at all. On its own
 *   this is the built-in, build-time Jennifer highlighter: no CDN, no JavaScript,
 *   nothing fetched. Off by default
 * @field highlightJs {bool} additionally load highlight.js from a CDN, which is
 *   what highlights the languages the built-in highlighter does not know. Has no
 *   effect unless `highlight` is on
 * @field highlightCdn {string} the highlight.js CDN base URL, with no trailing slash
 * @field highlightStyle {string} the highlight.js stylesheet used in light mode;
 *   read from `[highlightjs]`, since it describes the CDN layer and nothing else
 * @field highlightStyleDark {string} the highlight.js stylesheet used in dark mode
 * @field highlightLanguages {list of string} extra highlight.js language packs to load
 * @field appDir {string} where Grimoire itself lives, for its own bundled assets;
 *   set by the CLI from the program path, never read from `grimoire.toml`
 * @field verbose {bool} report each chapter as it is rendered; set by the CLI,
 *   never read from `grimoire.toml` - it describes one run, not the book
 */
/**
 * One configured plugin: a module Grimoire loads, or a program it runs, while
 * it builds. A preprocessor rewrites the Markdown before anything renders; a
 * renderer runs once the site is written. They are described the same way, so
 * they are one struct.
 *
 * `settings` is the plugin's own table from `grimoire.toml`, already converted
 * to JSON, because that is the shape the plugin receives it in. Grimoire reads
 * `command`, `args`, `module` and `timeout` out of the table and passes the
 * rest through without looking at it; `module` and `timeout` describe how the
 * plugin is run, not what it does, and are left out of `settings`.
 * @field name {string} the table name, `[preprocessor.NAME]` or `[renderer.NAME]`
 * @field command {string} the program to run; defaults to `grimoire-NAME`
 * @field args {list of string} arguments passed before the request arrives on stdin
 * @field module {string} a Jennifer module to load in-process instead of a
 *   program, as written ("" for none)
 * @field timeout {int} seconds a program may run before it is stopped; 0 for no limit
 * @field settings {string} the table as a JSON object, without `module` and `timeout`
 */
export def struct Plugin {
    name as string,
    command as string,
    args as list of string,
    module as string,
    timeout as int,
    settings as string
};

export def struct Config {
    title as string,
    description as string,
    authors as list of string,
    authorsLabel as string,
    language as string,
    uiLanguage as string,
    srcDir as string,
    contentDir as string,
    configFile as string,
    outDir as string,
    dotfiles as list of string,
    clean as bool,
    theme as string,
    defaultMode as string,
    rawHtml as bool,
    tocDepth as int,
    navPosition as string,
    tocPosition as string,
    sectionNumbers as bool,
    footer as string,
    titleUrl as string,
    repoUrl as string,
    repoLabel as string,
    editUrlTemplate as string,
    favicon as string,
    logo as string,
    keywords as bool,
    keywordStopwords as list of string,
    search as bool,
    searchBodyChars as int,
    agents as bool,
    preprocessors as list of Plugin,
    renderers as list of Plugin,
    pdf as bool,
    pdfOutput as string,
    pdfPaper as string,
    pdfBookmarkLevel as int,
    pdfPageNumbers as bool,
    pdfFooterLeft as string,
    pdfTitlePage as bool,
    pdfImageDpi as int,
    pdfExclude as list of string,
    jobs as int,
    highlight as bool,
    highlightJs as bool,
    highlightCdn as string,
    highlightStyle as string,
    highlightStyleDark as string,
    highlightLanguages as list of string,
    appDir as string,
    verbose as bool
};

# The default footer credit. Written as HTML because the footer is emitted
# verbatim: it comes from the book's own configuration, not from untrusted input,
# and a credit line that wants a link should be able to say so directly.
def const DEFAULT_FOOTER as string init 'Rendered with ' +
    '<a href="https://grimoire.jennifer-lang.dev/">Grimoire</a>';

# What introduces the author names on the page and on the PDF cover. A bare name
# standing on its own says nothing about what it is, so something has to; this is
# the least presumptuous phrasing that still reads as a credit. `book.authorsLabel`
# replaces it, and "" drops it and prints the names alone.
def const DEFAULT_AUTHORS_LABEL as string init "Written by";

# The highlight.js release Grimoire pins by default. A pinned version rather than
# a floating "latest": a documentation build should render the same today and in
# a year, and a silent major-version bump on a CDN is exactly the kind of change
# that breaks a language grammar.
def const HLJS_CDN as string init "https://cdnjs.cloudflare.com/ajax/libs/highlight.js/11.11.1";

# Where either navigation column may sit. "off" is a third position rather than a
# separate boolean because the two settings are one decision per column - a book
# that wants both on the left and a book that wants neither are the same knob
# turned differently, and a `nav = "off"` plus a `navPosition = "left"` that
# contradict each other is a state worth not being able to express.
def const POSITIONS as list of string init ["left", "right", "off"];

# The colour modes and the paper sizes there are.
def const MODES as list of string init ["auto", "light", "dark"];
def const PAPERS as list of string init ["a4", "letter"];

# The least body text a search record keeps: less than this and a result shows
# a fragment nobody can place.
def const MIN_BODY_CHARS as int init 120;

# The highest picture resolution: past it a picture is drawn smaller than a
# printer can reproduce.
def const MAX_DPI as int init 2400;

/**
 * The default configuration: build `docs/` into `site/` with the `grimoire`
 * theme, a three-level page contents, search on, and the PDF off.
 * @return {Config} the defaults
 */
export func defaults() as Config {
    return Config{
        title: "Documentation",
        description: "",
        authors: [],
        authorsLabel: DEFAULT_AUTHORS_LABEL,
        language: "en",
        uiLanguage: "en",
        srcDir: "docs",
        contentDir: "",
        configFile: "",
        outDir: "site",
        dotfiles: [],
        clean: false,
        theme: "grimoire",
        defaultMode: "auto",
        rawHtml: true,
        tocDepth: 3,
        navPosition: "left",
        tocPosition: "right",
        sectionNumbers: true,
        footer: DEFAULT_FOOTER,
        titleUrl: "",
        repoUrl: "",
        repoLabel: "Source",
        editUrlTemplate: "",
        favicon: "",
        logo: "",
        keywords: true,
        keywordStopwords: [],
        search: true,
        searchBodyChars: 1200,
        agents: true,
        preprocessors: [],
        renderers: [],
        pdf: false,
        pdfOutput: "book.pdf",
        pdfPaper: "a4",
        pdfBookmarkLevel: 3,
        pdfPageNumbers: false,
        pdfFooterLeft: "",
        pdfTitlePage: true,
        pdfImageDpi: 96,
        pdfExclude: [],
        jobs: 0,
        highlight: false,
        highlightJs: false,
        highlightCdn: HLJS_CDN,
        highlightStyle: "github",
        highlightStyleDark: "github-dark",
        highlightLanguages: ["bash", "go", "json", "yaml", "xml", "ini", "nginx"],
        appDir: ".",
        verbose: false
    };
}

# Every key a section may hold, and its type: "string", "bool", "int", or
# "strings" for a list of strings. A key or a section not listed here is an
# error, and so is a value of another type: a misspelt key that is ignored is a
# setting the author believes is in force.
def const SCHEMA as map of string to map of string to string init {
    "book": {
        "title": "string",
        "description": "string",
        "authors": "strings",
        "authorsLabel": "string",
        "language": "string",
        "src": "string"
    },
    "build": {"out": "string", "clean": "bool", "jobs": "int", "dotfiles": "strings"},
    "html": {
        "theme": "string",
        "mode": "string",
        "uiLanguage": "string",
        "rawHtml": "bool",
        "navPosition": "string",
        "tocPosition": "string",
        "tocDepth": "int",
        "sectionNumbers": "bool",
        "footer": "string",
        "titleUrl": "string",
        "repoUrl": "string",
        "repoLabel": "string",
        "editUrl": "string",
        "favicon": "string",
        "logo": "string",
        "keywords": "bool",
        "keywordStopwords": "strings"
    },
    "highlight": {"enabled": "bool"},
    "highlightjs": {
        "enabled": "bool",
        "cdn": "string",
        "style": "string",
        "styleDark": "string",
        "languages": "strings"
    },
    "search": {"enabled": "bool", "bodyChars": "int"},
    "agents": {"enabled": "bool"},
    "pdf": {
        "enabled": "bool",
        "output": "string",
        "paper": "string",
        "bookmarkLevel": "int",
        "pageNumbers": "bool",
        "footerLeft": "string",
        "titlePage": "bool",
        "imageDpi": "int",
        "exclude": "strings"
    }
};

# The plugin sections: each holds tables, one per plugin, whose keys are the
# plugin's own apart from these.
def const PLUGIN_SECTIONS as list of string init ["preprocessor", "renderer"];
def const PLUGIN_KEYS as map of string to string init {
    "command": "string",
    "args": "strings",
    "module": "string",
    "timeout": "int"
};

# How long a plugin program may run, in seconds, unless its table says otherwise.
def const PLUGIN_TIMEOUT as int init 600;

# The words a type is described by in an error.
def const TYPE_WORDS as map of string to string init {
    "string": "a string",
    "bool": "true or false",
    "int": "a whole number",
    "strings": "a list of strings"
};

# One configuration file being read: the document, and the file's name for the
# messages.
def struct Source {
    doc as toml.Value,
    file as string
};

# A key as the author wrote it, from a pointer: `/html/mode` is `html.mode`.
func keyOf(ptr as string) {
    def parts as list of string;
    for (def part in strings.split($ptr[1..len($ptr)], "/")) {
        $parts[] = strings.replace(strings.replace($part, "~1", "/"), "~0", "~");
    }
    return strings.join($parts, ".");
}

/**
 * Refuse a configuration: kind "config", the message naming the file and the
 * key, and `file` set to the file.
 * @param file {string} the configuration file
 * @param key {string} the key, dotted (`html.mode`), or "" for the file itself
 * @param message {string} what is wrong with it
 * @throws {Error} kind "config"
 */
export func refuse(file as string, key as string, message as string) as null {
    def text as string init $file + ": " + $message;
    if ($key != "") {
        $text = $file + ": `" + $key + "` " + $message;
    }
    throw Error{kind: "config", message: $text, file: $file, line: 0, col: 0};
}

# Whether the value at a pointer is a list of strings.
func allStrings(src as Source, ptr as string) as bool {
    if (toml.typeOf($src.doc, $ptr) != "list") {
        return false;
    }
    for (def i in 0..toml.length($src.doc, $ptr)) {
        if (toml.typeOf($src.doc, $ptr + "/" + convert.toString($i)) != "string") {
            return false;
        }
    }
    return true;
}

# The value at a pointer has to be of one type; a key that is not there is not
# this function's business.
func expectType(src as Source, ptr as string, want as string) {
    def got as string init toml.typeOf($src.doc, $ptr);
    def ok as bool init $got == $want;
    if ($want == "strings") {
        $ok = allStrings($src, $ptr);
    }
    if (not $ok) {
        refuse($src.file, keyOf($ptr), "must be " + TYPE_WORDS[$want] + ", not " + $got);
    }
}

func strAt(src as Source, ptr as string, deflt as string) {
    if (not toml.has($src.doc, $ptr)) {
        return $deflt;
    }
    expectType($src, $ptr, "string");
    return toml.asString($src.doc, $ptr);
}

func intAt(src as Source, ptr as string, deflt as int) {
    if (not toml.has($src.doc, $ptr)) {
        return $deflt;
    }
    expectType($src, $ptr, "int");
    return toml.asInt($src.doc, $ptr);
}

func boolAt(src as Source, ptr as string, deflt as bool) {
    if (not toml.has($src.doc, $ptr)) {
        return $deflt;
    }
    expectType($src, $ptr, "bool");
    return toml.asBool($src.doc, $ptr);
}

func stringsAt(src as Source, ptr as string, deflt as list of string) {
    if (not toml.has($src.doc, $ptr)) {
        return $deflt;
    }
    expectType($src, $ptr, "strings");
    def out as list of string;
    for (def i in 0..toml.length($src.doc, $ptr)) {
        $out[] = toml.asString($src.doc, $ptr + "/" + convert.toString($i));
    }
    return $out;
}

# An enumerated setting has to be one of its values.
func oneOf(src as Source, ptr as string, allowed as list of string, deflt as string) {
    def value as string init strAt($src, $ptr, $deflt);
    if (not lists.contains($allowed, $value)) {
        refuse(
            $src.file,
            keyOf($ptr),
            "must be one of " + strings.join($allowed, ", ") + ", not " + json.encode($value));
    }
    return $value;
}

# A whole-number setting has to lie in a range; `hi` below `lo` means no upper
# bound.
func intIn(src as Source, ptr as string, lo as int, hi as int, deflt as int) {
    def value as int init intAt($src, $ptr, $deflt);
    if ($value < $lo or ($hi >= $lo and $value > $hi)) {
        def range as string init convert.toString($lo) + " or more";
        if ($hi >= $lo) {
            $range = convert.toString($lo) + " to " + convert.toString($hi);
        }
        refuse($src.file, keyOf($ptr), "must be " + $range + ", not " + convert.toString($value));
    }
    return $value;
}

# A string setting that names something has to name something.
func nonEmpty(src as Source, ptr as string, deflt as string) {
    def value as string init strAt($src, $ptr, $deflt);
    if (strings.trim($value) == "") {
        refuse($src.file, keyOf($ptr), "must not be empty");
    }
    return $value;
}

# checkPluginTable refuses a plugin entry that is not a table, or that gives one
# of Grimoire's own keys a value of the wrong type.
func checkPluginTable(src as Source, at as string) {
    if (toml.typeOf($src.doc, $at) != "map") {
        refuse($src.file, keyOf($at), "must be a table");
    }
    for (def key in maps.keys(PLUGIN_KEYS)) {
        if (toml.has($src.doc, $at + "/" + $key)) {
            expectType($src, $at + "/" + $key, PLUGIN_KEYS[$key]);
        }
    }
}

# checkKeys refuses a section, a key, or a value type the schema does not have,
# before anything is read. The plugin tables are checked for their reserved
# keys only; the rest of a plugin's table is the plugin's to check.
func checkKeys(src as Source) {
    if (toml.typeOf($src.doc, "") != "map") {
        refuse($src.file, "", "is not a table of sections");
    }
    for (def section in toml.keys($src.doc, "")) {
        def ptr as string init "/" + pointerKey($section);
        if (lists.contains(PLUGIN_SECTIONS, $section)) {
            if (toml.typeOf($src.doc, $ptr) != "map") {
                refuse($src.file, $section, "must be a table of plugin tables");
            }
            for (def name in toml.keys($src.doc, $ptr)) {
                checkPluginTable($src, $ptr + "/" + pointerKey($name));
            }
            continue;
        }
        if (not maps.has(SCHEMA, $section)) {
            refuse(
                $src.file,
                $section,
                "is not a section Grimoire knows; the sections are " +
                    strings.join(lists.sort(maps.keys(SCHEMA)), ", ") + ", preprocessor, renderer");
        }
        if (toml.typeOf($src.doc, $ptr) != "map") {
            refuse($src.file, $section, "must be a table");
        }
        def known as map of string to string init SCHEMA[$section];
        for (def key in toml.keys($src.doc, $ptr)) {
            def at as string init $ptr + "/" + pointerKey($key);
            if (not maps.has($known, $key)) {
                refuse(
                    $src.file,
                    keyOf($at),
                    "is not a setting Grimoire knows; [" + $section + "] has " +
                        strings.join(lists.sort(maps.keys($known)), ", "));
            }
            expectType($src, $at, $known[$key]);
        }
    }
}

# A key, as one segment of a pointer. A TOML key is any string - `"old/page.html"
# = "new/page.html"` is exactly how a redirect table is written - and a pointer
# separates its segments with `/`, so an unescaped key of that shape addresses two
# levels that do not exist. RFC 6901 order: `~` first, then `/`.
func pointerKey(key as string) {
    return strings.replace(strings.replace($key, "~", "~0"), "/", "~1");
}

# jsonOf renders a TOML node as JSON text, leaving the keys in `skip` out of a
# table at the top.
#
# A plugin receives its own table, and the wire format is JSON, so the two have
# to meet somewhere. The text is assembled rather than built as a `json.Value`
# because every branch then returns a string, and `json.encode` of a scalar does
# the escaping. An offset date-time goes over as its RFC 3339 text, a local one
# as its TOML text: JSON has no date.
#
# The braces are raw strings; a cooked one reads them as an interpolation.
func jsonOf(doc as toml.Value, ptr as string, skip as list of string) {
    def none as list of string;
    match (toml.typeOf($doc, $ptr)) {
        when "map" {
            def parts as list of string;
            for (def key in toml.keys($doc, $ptr)) {
                if (lists.contains($skip, $key)) {
                    continue;
                }
                $parts[] = json.encode($key) + ":" +
                    jsonOf($doc, $ptr + "/" + pointerKey($key), $none);
            }
            return '{' + strings.join($parts, ",") + '}';
        }
        when "list" {
            def parts as list of string;
            for (def i in 0..toml.length($doc, $ptr)) {
                $parts[] = jsonOf($doc, $ptr + "/" + convert.toString($i), $none);
            }
            return "[" + strings.join($parts, ",") + "]";
        }
        when "string" { return json.encode(toml.asString($doc, $ptr)); }
        when "int" { return convert.toString(toml.asInt($doc, $ptr)); }
        when "float" { return json.encode(toml.asFloat($doc, $ptr)); }
        when "bool" { if (toml.asBool($doc, $ptr)) {
            return "true";
        }
        return "false"; }
        when "datetime" { return json.encode(time.iso(toml.asDatetime($doc, $ptr))); }
        when "local-date", "local-time", "local-datetime" {
            return json.encode(localText($doc, $ptr, toml.typeOf($doc, $ptr)));
        }
        else { return "null"; }
    }
}

# localText renders a TOML local date, time or date-time as its TOML text, which
# is also its ISO 8601 form: a local value has no offset, so it has no RFC 3339
# text and no instant to convert.
func localText(doc as toml.Value, ptr as string, form as string) {
    def l as toml.Local init toml.asLocal($doc, $ptr);
    def date as string init io.sprintf(
        "%d|pad=4|fill=0-%d|pad=2|fill=0-%d|pad=2|fill=0",
        $l.year,
        $l.month,
        $l.day);
    def clock as string init io.sprintf(
        "%d|pad=2|fill=0:%d|pad=2|fill=0:%d|pad=2|fill=0",
        $l.hour,
        $l.minute,
        $l.second);
    if ($l.nanosecond > 0) {
        def frac as string init io.sprintf("%d|pad=9|fill=0", $l.nanosecond);
        while (strings.endsWith($frac, "0")) {
            $frac = $frac[..len($frac) - 1];
        }
        $clock = $clock + "." + $frac;
    }
    match ($form) {
        when "local-date" { return $date; }
        when "local-time" { return $clock; }
        else { return $date + "T" + $clock; }
    }
}

# pluginsAt reads the `[preprocessor.NAME]` or `[renderer.NAME]` tables in
# document order, which is the order they run in: each preprocessor rewrites what
# the last produced.
#
# `command` defaults to `grimoire-NAME`, so the common case is an empty table. A
# table sets `command` or `module`, not both, and `args` belong to a program.
func pluginsAt(src as Source, section as string) {
    def out as list of Plugin;
    if (not toml.has($src.doc, "/" + $section)) {
        return $out;
    }
    def none as list of string;
    for (def name in toml.keys($src.doc, "/" + $section)) {
        def ptr as string init "/" + $section + "/" + pointerKey($name);
        def spec as Plugin init Plugin{
            name: $name,
            command: nonEmpty($src, $ptr + "/command", "grimoire-" + $name),
            args: stringsAt($src, $ptr + "/args", $none),
            module: strAt($src, $ptr + "/module", ""),
            timeout: intIn($src, $ptr + "/timeout", 0, -1, PLUGIN_TIMEOUT),
            settings: jsonOf($src.doc, $ptr, ["module", "timeout"])
        };
        if (toml.has($src.doc, $ptr + "/module")) {
            if (not strings.endsWith($spec.module, ".j")) {
                refuse($src.file, keyOf($ptr + "/module"), "must name a `.j` file");
            }
            if (toml.has($src.doc, $ptr + "/command") or toml.has($src.doc, $ptr + "/args")) {
                refuse(
                    $src.file,
                    keyOf($ptr),
                    "sets `module` and `command` or `args`; a plugin is a module or a program");
            }
        }
        $out[] = $spec;
    }
    return $out;
}

/**
 * The directory chapters are read from: the scratch tree a preprocessor wrote,
 * or the source directory when nothing rewrote anything.
 * @param c {Config} the book configuration
 * @return {string} the directory
 */
export func contentDir(c as Config) as string {
    if ($c.contentDir == "") {
        return $c.srcDir;
    }
    return $c.contentDir;
}

/**
 * The name of the directory generated files are treated as lying in, under
 * `src`: `_generated`.
 * @return {string} the directory name
 */
export func generatedName() as string {
    return kit.generatedName();
}

/**
 * Where the files preprocessors generated for this build actually are: the
 * `_generated` directory of the scratch tree, or "" when no preprocessor ran.
 *
 * A target under `_generated/` in a chapter is looked up here rather than under
 * `src`, by the asset copy and the printable book alike.
 * @param c {Config} the book configuration
 * @return {string} the directory, or ""
 */
export func generatedDir(c as Config) as string {
    if ($c.contentDir == "" or $c.contentDir == $c.srcDir) {
        return "";
    }
    return $c.contentDir + "/" + kit.generatedName();
}

/**
 * Layer a `grimoire.toml` document onto a base configuration, as `applyFrom`
 * does, with the messages naming `grimoire.toml`.
 * @param base {Config} the configuration to layer onto
 * @param text {string} the TOML source
 * @return {Config} the merged configuration
 * @throws {Error} kind "toml" when the document does not parse, kind "config"
 *   for a section, key, type or value Grimoire does not accept
 */
export func apply(base as Config, text as string) as Config {
    return applyFrom($base, $text, "grimoire.toml");
}

# decoded parses the document, naming the file in a syntax error. A cap the
# decoder reached stays "limit".
func decoded(text as string, file as string) {
    try {
        return toml.decode($text);
    } catch (e) {
        if ($e.kind != "toml") {
            throw $e;
        }
        throw Error{kind: "toml", message: $file + ": " + $e.message, file: $file, line: 0, col: 0};
    }
}

/**
 * Layer a configuration document onto a base configuration.
 *
 * Strict: a section or key Grimoire does not know, a value of the wrong type,
 * and a value outside what a setting allows are each an error naming the file
 * and the key, so a typo stops the build instead of leaving a default in force.
 * @param base {Config} the configuration to layer onto
 * @param text {string} the TOML source
 * @param file {string} where it came from, for the messages
 * @return {Config} the merged configuration
 * @throws {Error} kind "toml" when the document does not parse, kind "config"
 *   for a section, key, type or value Grimoire does not accept
 */
export func applyFrom(base as Config, text as string, file as string) as Config {
    def src as Source init Source{doc: decoded($text, $file), file: $file};
    checkKeys($src);
    def c as Config init $base;
    $c.title = strAt($src, "/book/title", $c.title);
    $c.description = strAt($src, "/book/description", $c.description);
    $c.authors = stringsAt($src, "/book/authors", $c.authors);
    $c.authorsLabel = strAt($src, "/book/authorsLabel", $c.authorsLabel);
    $c.language = nonEmpty($src, "/book/language", $c.language);
    # Read after `language` because that is its default: a German book gets a
    # German interface without being told twice.
    $c.uiLanguage = nonEmpty($src, "/html/uiLanguage", $c.language);
    $c.srcDir = nonEmpty($src, "/book/src", $c.srcDir);
    $c.outDir = nonEmpty($src, "/build/out", $c.outDir);
    $c.clean = boolAt($src, "/build/clean", $c.clean);
    $c.dotfiles = stringsAt($src, "/build/dotfiles", $c.dotfiles);
    for (def listed in $c.dotfiles) {
        def clean as string init path.clean($listed);
        if (path.isAbs($clean) or $clean == "." or $clean == ".." or
            strings.startsWith($clean, "../")) {
            refuse(
                $src.file,
                "build.dotfiles",
                "must name paths inside the source directory, not " + json.encode($listed));
        }
    }
    $c.jobs = intIn($src, "/build/jobs", 0, -1, $c.jobs);
    $c.theme = nonEmpty($src, "/html/theme", $c.theme);
    $c.defaultMode = oneOf($src, "/html/mode", MODES, $c.defaultMode);
    $c.rawHtml = boolAt($src, "/html/rawHtml", $c.rawHtml);
    $c.tocDepth = intIn($src, "/html/tocDepth", 1, 6, $c.tocDepth);
    $c.navPosition = oneOf($src, "/html/navPosition", POSITIONS, $c.navPosition);
    $c.tocPosition = oneOf($src, "/html/tocPosition", POSITIONS, $c.tocPosition);
    $c.sectionNumbers = boolAt($src, "/html/sectionNumbers", $c.sectionNumbers);
    $c.footer = strAt($src, "/html/footer", $c.footer);
    $c.titleUrl = strAt($src, "/html/titleUrl", $c.titleUrl);
    $c.repoUrl = strAt($src, "/html/repoUrl", $c.repoUrl);
    $c.repoLabel = strAt($src, "/html/repoLabel", $c.repoLabel);
    $c.editUrlTemplate = strAt($src, "/html/editUrl", $c.editUrlTemplate);
    $c.favicon = strAt($src, "/html/favicon", $c.favicon);
    $c.logo = strAt($src, "/html/logo", $c.logo);
    $c.keywords = boolAt($src, "/html/keywords", $c.keywords);
    $c.keywordStopwords = stringsAt($src, "/html/keywordStopwords", $c.keywordStopwords);
    $c.search = boolAt($src, "/search/enabled", $c.search);
    $c.searchBodyChars = intIn($src, "/search/bodyChars", MIN_BODY_CHARS, -1, $c.searchBodyChars);
    $c.agents = boolAt($src, "/agents/enabled", $c.agents);
    $c.preprocessors = pluginsAt($src, "preprocessor");
    $c.renderers = pluginsAt($src, "renderer");
    $c.pdf = boolAt($src, "/pdf/enabled", $c.pdf);
    $c.pdfOutput = nonEmpty($src, "/pdf/output", $c.pdfOutput);
    $c.pdfPaper = oneOf($src, "/pdf/paper", PAPERS, $c.pdfPaper);
    $c.pdfBookmarkLevel = intIn($src, "/pdf/bookmarkLevel", 0, 6, $c.pdfBookmarkLevel);
    $c.pdfPageNumbers = boolAt($src, "/pdf/pageNumbers", $c.pdfPageNumbers);
    $c.pdfFooterLeft = strAt($src, "/pdf/footerLeft", $c.pdfFooterLeft);
    $c.pdfTitlePage = boolAt($src, "/pdf/titlePage", $c.pdfTitlePage);
    $c.pdfImageDpi = intIn($src, "/pdf/imageDpi", 1, MAX_DPI, $c.pdfImageDpi);
    $c.pdfExclude = stringsAt($src, "/pdf/exclude", $c.pdfExclude);
    $c.highlight = boolAt($src, "/highlight/enabled", $c.highlight);
    $c.highlightJs = boolAt($src, "/highlightjs/enabled", $c.highlightJs);
    $c.highlightCdn = strAt($src, "/highlightjs/cdn", $c.highlightCdn);
    $c.highlightStyle = strAt($src, "/highlightjs/style", $c.highlightStyle);
    $c.highlightStyleDark = strAt($src, "/highlightjs/styleDark", $c.highlightStyleDark);
    $c.highlightLanguages = stringsAt($src, "/highlightjs/languages", $c.highlightLanguages);
    return $c;
}

/**
 * Read a configuration file, falling back to the defaults when it is absent.
 * @param file {string} the path to a `grimoire.toml`
 * @return {Config} the resolved configuration
 * @throws {Error} when the file exists but is refused, as `applyFrom` does
 */
export func load(file as string) as Config {
    if (not fs.isFile($file)) {
        return defaults();
    }
    return applyFrom(defaults(), fs.readString($file), $file);
}

/**
 * Whether a string names a colour mode: "auto", "light" or "dark".
 * @param value {string} the candidate
 * @return {bool} true when it is one
 */
export func validMode(value as string) as bool {
    return lists.contains(MODES, $value);
}

/**
 * Whether a string names a paper size: "a4" or "letter".
 * @param value {string} the candidate
 * @return {bool} true when it is one
 */
export func validPaper(value as string) as bool {
    return lists.contains(PAPERS, $value);
}

/**
 * The largest resolution a picture may be drawn at, in dots per inch.
 * @return {int} the cap
 */
export func maxDpi() as int {
    return MAX_DPI;
}

/**
 * Whether a string names a column position. The CLI needs the test on its own,
 * to refuse a mistyped flag the way the configuration file refuses a key.
 * @param value {string} the candidate
 * @return {bool} true for "left", "right", or "off"
 */
export func validPosition(value as string) as bool {
    return lists.contains(POSITIONS, $value);
}

/**
 * Whether pages carry the book-contents sidebar. Off means the markup is never
 * emitted rather than hidden, so the outline is not rendered per page either.
 * @param c {Config} the configuration
 * @return {bool} true when the sidebar is shown
 */
export func showsNav(c as Config) as bool {
    return $c.navPosition != "off";
}

/**
 * Whether pages carry the per-page contents column. Off means the headings are
 * still collected - the search index and the PDF bookmarks want them - but no
 * list is built from them and no column is emitted.
 * @param c {Config} the configuration
 * @return {bool} true when the contents column is shown
 */
export func showsToc(c as Config) as bool {
    return $c.tocPosition != "off";
}

/**
 * Whether the build should pull highlight.js from a CDN.
 *
 * `highlight` is the master switch: with it off there is no highlighting at all,
 * and turning `highlightjs` on by itself does nothing - a book that says "no
 * highlighting" should not start making third-party requests because a second
 * table was left enabled. The build reports that combination rather than
 * silently picking one of the two readings.
 * @param c {Config} the configuration
 * @return {bool} true when highlight.js should be loaded
 */
export func usesHighlightJs(c as Config) as bool {
    return $c.highlight and $c.highlightJs and $c.highlightCdn != "";
}

/**
 * Whether the configuration asks for highlight.js while highlighting is off -
 * a contradiction worth telling the user about.
 * @param c {Config} the configuration
 * @return {bool} true when the two settings disagree
 */
export func highlightJsIgnored(c as Config) as bool {
    return $c.highlightJs and not $c.highlight;
}

/**
 * The authors as a bare, comma-separated list ("" when there are none). This is
 * the machine-readable form: the HTML `author` meta tag and the PDF Info
 * dictionary both want the names alone, with no label in front of them.
 * @param c {Config} the configuration
 * @return {string} the joined author list
 */
export func authorLine(c as Config) as string {
    return strings.join($c.authors, ", ");
}

/**
 * The authors as a labelled credit line ("" when there are none) - the form a
 * reader sees, in the page footer and on the PDF cover. A bare name standing on
 * its own says nothing about what it is; the label is what makes it a credit,
 * and `book.authorsLabel` is what a book calls it. An empty label prints the
 * names alone, for a book that would rather say it in its own words.
 * @param c {Config} the configuration
 * @return {string} the labelled author line
 */
export func authorCredit(c as Config) as string {
    def names as string init authorLine($c);
    if ($names == "") {
        return "";
    }
    if (strings.trim($c.authorsLabel) == "") {
        return $names;
    }
    return strings.trim($c.authorsLabel) + " " + $names;
}

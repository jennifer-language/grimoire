# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * Plugins: preprocessors, which rewrite the book's Markdown before it is
 * rendered, and renderers, which make something else of the built book.
 *
 * A plugin is a Jennifer module loaded in-process with the `plugin` library, or
 * a program in any language run once per build. Both answer the same JSON
 * request with the same JSON reply, so everything after the call is one code
 * path. A module exports `reply(request) as string` and throws on failure; a
 * program reads the request on stdin, writes the reply on stdout and exits 0.
 *
 * The plugins that ship are modules: a renderer's is `plugins/NAME.j`, beside
 * the launcher `plugins/grimoire-NAME` that runs the same module as a program; a
 * preprocessor's is in the vendored `@jennifer/plugins` deck. A book opts
 * a plugin of its own into module mode with `module = "path/NAME.j"`; without
 * it a plugin is a program, found beside Grimoire, in its `plugins/` directory,
 * or on `PATH`, or at the path `command` names. The shipped launchers are
 * deliberately not installed into `/usr/bin`: sharing a prefix with the command
 * itself would cost a keystroke on every `grimoire<TAB>`.
 *
 * A module runs on both interpreters as long as its header asks for nothing
 * `jennifer-tiny` lacks; a program needs `exec`, which only the default
 * `jennifer` has.
 *
 * Each configured plugin is run **once** over the whole book, in the order
 * `grimoire.toml` lists them, on the main task before any chapter is spawned.
 * That is what keeps the byte-identical-output promise intact: nothing here
 * races, and the rendered result depends on the plugins only through the text
 * they hand back. A plugin that answers differently for the same input breaks
 * that promise on its own, which is the one rule the contract cannot enforce.
 *
 * The request arrives on stdin as one JSON object and the reply is read from
 * stdout:
 *
 *     {"api": 1, "kind": "preprocessor", "features": ["files"],
 *      "book": {"title": ..., "description": ..., "authors": [...],
 *               "language": ..., "src": ..., "out": ..., "generated": ...},
 *      "plugin": {"name": "include", "settings": { ... }, "files": ...},
 *      "entries": [{"kind": "page", "title": ..., "src": ..., "out": ...,
 *                   "level": 0, "number": ...}, ...],
 *      "chapters": [{"src": "index.md", "content": "# ..."}, ...]}
 *
 *     {"api": 1, "chapters": [{"src": "index.md", "content": "# ..."}]}
 *
 * The reply may be sparse: a chapter it does not mention is unchanged. `entries`
 * carries the whole outline, parts and separators included, so a plugin can see
 * where a chapter sits without reparsing `SUMMARY.md`. Adding or reordering
 * entries is not part of this version - the reply's `chapters` is the only thing
 * read back.
 *
 * The rewritten book is materialised into a scratch directory and the build
 * reads chapters from there. Assets, images, and the logo keep coming from the
 * source tree. The one exception is the `files` feature: each preprocessor is
 * handed an empty directory of its own, `_generated/NAME/` inside that scratch
 * tree, and what it writes there is treated as if it lay at the same path under
 * `book.src`. That is how a plugin that draws pictures gets them into the site,
 * the EPUB and the printable book without writing into the author's tree.
 * @module plugin
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use io;
use strings;
use json;
use maps;
use fs;
use os;
use path;
use convert;
use meta;
use lists;
use plugin;

import "./config.j" as config;
import "@jennifer/plugins/pluginkit.j" as kit;
import "./summary.j" as summary;

# The api version and the features come from the plugin kit, which plugins
# written in Jennifer import too, so the two sides cannot disagree about them.

# fail raises a build error that names the plugin, because "exit 1" on its own
# sends the reader to the wrong repository.
func fail(kind as string, name as string, message as string) {
    throw Error{
        kind: "grimoire",
        message: $kind + " " + $name + ": " + $message,
        file: "",
        line: 0,
        col: 0
    };
}

# The kinds every library shares. A plugin error of one of these keeps its kind,
# so a cap reached or a time run out reads as one wherever it is caught.
def const GENERIC as list of string init ["limit", "timeout", "closed", "cancelled"];

# failWith raises what a plugin threw, naming the plugin: a generic kind passes
# through, any other becomes the build's own. A place the error carries goes
# into the message unless it starts with it already (`kit.failAt` puts the
# chapter and line there itself).
func failWith(kind as string, name as string, err as Error) {
    def message as string init $err.message;
    if ($err.file != "" and $err.line > 0 and not strings.startsWith($message, $err.file + ":")) {
        $message = $err.file + ":" + convert.toString($err.line) + ": " + $message;
    }
    def errKind as string init "grimoire";
    if (lists.contains(GENERIC, $err.kind)) {
        $errKind = $err.kind;
    }
    throw Error{
        kind: $errKind,
        message: $kind + " " + $name + ": " + $message,
        file: $err.file,
        line: $err.line,
        col: $err.col
    };
}

# jsonEntry renders one outline entry.
func jsonEntry(e as summary.Entry) {
    return '{"kind":' + json.encode($e.kind) +
        ',"title":' + json.encode($e.title) +
        ',"src":' + json.encode($e.src) +
        ',"out":' + json.encode($e.out) +
        ',"level":' + convert.toString($e.level) +
        ',"number":' + json.encode($e.number) + '}';
}

# jsonChapter renders one chapter and its current text.
func jsonChapter(src as string, content as string) {
    return '{"src":' + json.encode($src) + ',"content":' + json.encode($content) + '}';
}

# request builds the JSON handed to one plugin. The text is assembled rather
# than built as a `json.Value` because the payload is a fixed shape with one
# opaque hole in it - `settings` is already JSON, straight from the config.
#
# `files` is the directory this plugin may write into, and only a preprocessor
# gets one: a renderer writes its own output under `book.out`. `generated` is
# the directory standing in for `book.src/_generated`, "" when no preprocessor
# ran, so a later plugin can find what an earlier one wrote.
func request(
    c as config.Config,
    spec as config.Plugin,
    kind as string,
    entries as list of summary.Entry,
    pages as list of summary.Entry,
    sources as map of string to string,
    files as string,
    generated as string) {
    def outline as list of string;
    for (def e in $entries) {
        $outline[] = jsonEntry($e);
    }
    def chapters as list of string;
    for (def p in $pages) {
        $chapters[] = jsonChapter($p.src, $sources[$p.src]);
    }
    def authors as list of string;
    for (def name in $c.authors) {
        $authors[] = json.encode($name);
    }
    def features as list of string;
    for (def f in kit.features()) {
        $features[] = json.encode($f);
    }
    def own as string init "";
    if ($kind == "preprocessor") {
        $own = ',"files":' + json.encode($files);
    }
    return '{"api":' + convert.toString(kit.api()) +
        ',"kind":' + json.encode($kind) +
        ',"features":[' + strings.join($features, ",") + ']' +
        ',"book":{"title":' + json.encode($c.title) +
        ',"description":' + json.encode($c.description) +
        ',"authors":[' + strings.join($authors, ",") + ']' +
        ',"language":' + json.encode($c.language) +
        ',"src":' + json.encode($c.srcDir) +
        ',"out":' + json.encode($c.outDir) +
        ',"generated":' + json.encode($generated) + '}' +
        ',"plugin":{"name":' + json.encode($spec.name) +
        ',"settings":' + $spec.settings + $own + '}' +
        ',"entries":[' + strings.join($outline, ",") + ']' +
        ',"chapters":[' + strings.join($chapters, ",") + ']}';
}

# merge reads a reply and returns the sources with its rewrites applied. A
# chapter the reply does not mention keeps the text it had; a chapter the book
# does not have is an error rather than a new file, because the outline decides
# what a book contains and a preprocessor does not.
func merge(
    kind as string,
    spec as config.Plugin,
    sources as map of string to string,
    reply as string) {
    def out as map of string to string init $sources;
    def doc as json.Value init json.decode($reply);
    if (json.typeOf($doc) != "map" or not json.has($doc, "/api")) {
        fail($kind, $spec.name, "reply is not an object with an `api` field");
    }
    if (json.asInt($doc, "/api") != kit.api()) {
        fail(
            $kind,
            $spec.name,
            "reply speaks api " + convert.toString(json.asInt($doc, "/api")) +
                ", this build speaks " + convert.toString(kit.api()));
    }
    if (not json.has($doc, "/chapters")) {
        return $out;
    }
    for (def i in 0..json.length($doc, "/chapters")) {
        def at as string init "/chapters/" + convert.toString($i);
        def src as string init json.asString($doc, $at + "/src");
        if (not maps.has($out, $src)) {
            fail($kind, $spec.name, "reply rewrites a chapter the book does not have: " + $src);
        }
        $out[$src] = json.asString($doc, $at + "/content");
    }
    return $out;
}

# The directory Grimoire keeps its own plugins in. `appDir` points at the module
# tree - `src/`, where the bundled highlight.js grammar lives - and `plugins/`
# sits beside it, because `src/` holds modules and nothing else.
def const SHIPPED as string init "plugins";

# Where a program came from, in the order a bare name is looked for. The words
# are what `grimoire plugins` prints, so they are written for a reader deciding
# whether to trust a book.
def const SHIPS as string init "ships with Grimoire";
def const IN_BOOK as string init "in this book";
def const OUTSIDE as string init "outside this book";
def const ON_PATH as string init "found on PATH";
def const NOWHERE as string init "not found";

# How a plugin runs: loaded into this process, or started as a program.
def const MODULE as string init "module";
def const EXEC as string init "exec";

/**
 * One configured plugin, and the program it would actually run.
 *
 * Resolution and reporting read the same answer from here, so what a build says
 * it runs is what it runs.
 * @field kind {string} "preprocessor" or "renderer"
 * @field name {string} the table name in `grimoire.toml`
 * @field command {string} the command as configured
 * @field args {list of string} the arguments that come before the request
 * @field path {string} the module or program that will run, absolute, or ""
 *   when nothing was found
 * @field origin {string} where it came from, in words: one of the five above
 * @field mode {string} "module" for a module loaded in-process, "exec" for a
 *   program
 */
export def struct Resolved {
    kind as string,
    name as string,
    command as string,
    args as list of string,
    path as string,
    origin as string,
    mode as string
};

# Whether a path is inside the directory the build runs in, which is the tree a
# reader can review by reading the book's own repository.
func within(here as string, target as string) {
    def root as string init path.clean($here);
    def full as string init path.clean($target);
    return $full == $root or strings.startsWith($full, $root + "/");
}

/**
 * Work out what one configured plugin would run.
 *
 * A table with `module` names a Jennifer module, resolved against the directory
 * the build runs in and loaded in-process. A command with a separator in it is
 * a path and is used as written: that is how a book points at a plugin it keeps
 * in its own repository. A bare name is looked for beside Grimoire first and
 * left to `PATH` otherwise; a table that sets no `command` tries
 * `grimoire-NAME`, then `cantrip-NAME` (`candidates`). A shipped
 * `grimoire-NAME` with its module `NAME.j` beside it is that module, loaded
 * in-process, unless the table passes `args`, which only a program takes.
 *
 * Looking beside Grimoire is what keeps the plugins that ship out of `/usr/bin`.
 * They would work there, but `grimoire` and `grimoire-include` share a prefix,
 * so installing them next to the command turns `grimoire<TAB>` from a completed
 * word into an ambiguous one - a small tax on every invocation, paid by
 * everyone, to save a lookup here.
 * @param c {config.Config} the book configuration, for `appDir`
 * @param kind {string} "preprocessor" or "renderer"
 * @param spec {config.Plugin} the table as `grimoire.toml` wrote it
 * @return {Resolved} the program, and where it came from
 */
export func resolved(c as config.Config, kind as string, spec as config.Plugin) as Resolved {
    def out as Resolved init Resolved{
        kind: $kind,
        name: $spec.name,
        command: $spec.command,
        args: $spec.args,
        path: "",
        origin: NOWHERE,
        mode: EXEC
    };
    if ($spec.module != "") {
        $out.command = $spec.module;
        $out.mode = MODULE;
        return located($out, $spec.module);
    }
    if (strings.contains($spec.command, "/")) {
        return located($out, $spec.command);
    }
    for (def command in candidates($spec)) {
        def shipped as string init path.join(shippedDir($c), $command);
        if (fs.isFile($shipped)) {
            $out.path = $shipped;
            $out.origin = SHIPS;
            def module as string init shippedModule($c, $command);
            if ($module != "" and len($spec.args) == 0) {
                $out.path = $module;
                $out.mode = MODULE;
            }
            return $out;
        }
        # `os.run` does this lookup itself and says nothing about it, which is the
        # point of doing it again here: a reader deciding whether to build a book
        # wants the path before it runs, not the error afterwards.
        def found as string init kit.onPath($command);
        if ($found != "") {
            $out.path = $found;
            $out.origin = ON_PATH;
            return $out;
        }
    }
    return $out;
}

# located resolves a path from the book's configuration against the directory
# the build runs in, and says whether that is inside the book.
func located(found as Resolved, target as string) as Resolved {
    def out as Resolved init $found;
    def full as string init $target;
    if (not path.isAbs($full)) {
        $full = path.join(os.cwd(), $full);
    }
    if (not fs.isFile($full)) {
        return $out;
    }
    $out.path = path.clean($full);
    $out.origin = OUTSIDE;
    if (within(os.cwd(), $out.path)) {
        $out.origin = IN_BOOK;
    }
    return $out;
}

# The directory the shipped plugins are in: `plugins/` beside the module tree,
# absolute, because `plugin.load` reads a relative path as one from this file.
func shippedDir(c as config.Config) as string {
    def app as string init $c.appDir;
    if (not path.isAbs($app)) {
        $app = path.join(os.cwd(), $app);
    }
    return path.join(path.dir(path.clean($app)), SHIPPED);
}

# Where the preprocessors that ship come from: the `@jennifer/plugins` deck,
# vendored beside the module tree like the themes.
def const VENDORED as string init "vendor/jennifer/plugins";

# The module a shipped launcher runs, `NAME.j` for `grimoire-NAME`: beside the
# launcher for a renderer, in the vendored `@jennifer/plugins` deck for a
# preprocessor. "" when there is neither (a `cantrip-NAME`, or a program of its
# own).
func shippedModule(c as config.Config, command as string) as string {
    if (not strings.startsWith($command, "grimoire-")) {
        return "";
    }
    def file as string init $command[len("grimoire-")..len($command)] + ".j";
    def module as string init path.join(shippedDir($c), $file);
    if (fs.isFile($module)) {
        return $module;
    }
    $module = path.join(path.dir(shippedDir($c)), VENDORED, $file);
    if (fs.isFile($module)) {
        return $module;
    }
    return "";
}

/**
 * The bare names a plugin answers to, in the order they are tried.
 *
 * A table that sets no `command` runs `grimoire-NAME`, and when there is no such
 * program, `cantrip-NAME`: Cantrip's preprocessors speak the same contract, so
 * `[preprocessor.NAME]` finds one written for Cantrip. A `command` the table
 * sets is tried alone.
 * @param spec {config.Plugin} the table as `grimoire.toml` wrote it
 * @return {list of string} one or two commands
 */
export func candidates(spec as config.Plugin) as list of string {
    if ($spec.command == "grimoire-" + $spec.name) {
        return [$spec.command, "cantrip-" + $spec.name];
    }
    return [$spec.command];
}

/**
 * Every plugin this book would run, preprocessors first, in configuration order.
 * @param c {config.Config} the book configuration
 * @return {list of Resolved} one entry per configured plugin
 */
export func plan(c as config.Config) as list of Resolved {
    def out as list of Resolved;
    for (def spec in $c.preprocessors) {
        $out[] = resolved($c, "preprocessor", $spec);
    }
    for (def spec in $c.renderers) {
        $out[] = resolved($c, "renderer", $spec);
    }
    return $out;
}

# One padded column. `io.printf` has no width verbs, so the padding is done here.
func padded(text as string, width as int) {
    def out as string init $text;
    while (len($out) < $width) {
        $out = $out + " ";
    }
    return $out;
}

/**
 * The plan as aligned lines, one per plugin.
 *
 * Four columns: what kind it is, what it is called, what will run, and where
 * that came from, with `module` for one loaded in-process. The path is the
 * whole point - a table name says nothing about which code answers to it.
 * @param plan {list of Resolved} what `plan` worked out
 * @return {list of string} one line per plugin, aligned
 */
export func listing(plan as list of Resolved) as list of string {
    def kinds as int init 0;
    def names as int init 0;
    for (def r in $plan) {
        if (len($r.kind) > $kinds) {
            $kinds = len($r.kind);
        }
        if (len($r.name) > $names) {
            $names = len($r.name);
        }
    }
    def out as list of string;
    for (def r in $plan) {
        def target as string init $r.path;
        if ($target == "") {
            $target = $r.command;
        }
        def origin as string init $r.origin;
        if ($r.mode == MODULE) {
            $origin = $origin + ", module";
        }
        def line as string init padded($r.kind, $kinds) + "  " + padded($r.name, $names) +
            "  ->  " + $target + "  (" + $origin + ")";
        if (len($r.args) > 0) {
            $line = $line + "\n" + padded("", $kinds + $names + 2) + "      args: " +
                strings.join($r.args, " ");
        }
        $out[] = $line;
    }
    return $out;
}

/**
 * The plugins worth saying something about before a build runs.
 *
 * A program that ships with Grimoire, or one the book carries in its own tree,
 * is reviewable by reading the repository. One that came from `PATH` or from
 * somewhere else on the machine is not, and one that is missing will stop the
 * build. Neither is refused here: a book names what it runs, and that is the
 * gate. Saying so is what this is for.
 * @param c {config.Config} the book configuration
 * @return {list of string} one warning per plugin that came from outside the book
 */
export func concerns(c as config.Config) as list of string {
    def out as list of string;
    for (def r in plan($c)) {
        if ($r.origin == SHIPS or $r.origin == IN_BOOK) {
            continue;
        }
        if ($r.origin == NOWHERE) {
            $out[] = $r.kind + " " + $r.name + ": nothing named " + $r.command +
                " was found; the build will stop when it runs";
            continue;
        }
        if ($r.origin == ON_PATH) {
            $out[] = $r.kind + " " + $r.name + ": runs " + $r.path +
                ", found on PATH rather than in this book";
            continue;
        }
        $out[] = $r.kind + " " + $r.name + ": runs " + $r.path +
            ", which is outside this book";
    }
    return $out;
}

# runOne hands the request to one plugin and returns its reply: a module's
# `reply`, or a program's stdout.
func runOne(c as config.Config, kind as string, spec as config.Plugin, body as string) as string {
    def found as Resolved init resolved($c, $kind, $spec);
    # Under `--verbose`, what is about to run, by its real path. A plugin is the
    # one thing a build executes that the build did not write.
    if ($c.verbose) {
        def shown as string init $found.path;
        if ($shown == "") {
            $shown = $found.command;
        }
        io.printf("  plugin  %s %s  ->  %s  (%s)\n", $kind, $spec.name, $shown, $found.mode);
    }
    if ($found.path == "") {
        def place as string init "beside Grimoire or on PATH";
        if ($found.mode == MODULE or strings.contains($found.command, "/")) {
            $place = "relative to " + os.cwd();
        }
        fail($kind, $spec.name, "nothing named " + $found.command + " was found " + $place);
    }
    if ($found.mode == MODULE) {
        return callModule($kind, $spec.name, $found.path, $body);
    }
    return runProgram($kind, $spec, $found.path, $body);
}

/**
 * The capabilities a module's header asks for that an interpreter lacks.
 *
 * Read from the `# pragma-jennifer-capability:` lines of the header, the
 * comment lines before the first line of code, which is where the interpreter
 * reads them. Checked before loading so the refusal can name the plugin and
 * say what to run instead.
 * @param file {string} the module
 * @param available {list of string} what the interpreter has, `meta.CAPABILITIES`
 * @return {list of string} what the header asks for that is not available
 */
export func missingCapabilities(file as string, available as list of string) as list of string {
    def out as list of string;
    for (def raw in strings.split(fs.readString($file), "\n")) {
        def line as string init strings.trim($raw);
        if ($line != "" and not strings.startsWith($line, "#")) {
            break;
        }
        def key as string init "# pragma-jennifer-capability:";
        if (not strings.startsWith($line, $key)) {
            continue;
        }
        for (def word in strings.split($line[len($key)..len($line)], ",")) {
            def name as string init strings.trim($word);
            if ($name != "" and not lists.contains($available, $name) and
                not lists.contains($out, $name)) {
                $out[] = $name;
            }
        }
    }
    return $out;
}

# callModule loads a module plugin, once per run, and calls its `reply`. What
# the call throws is the plugin's failure: it is reported with the plugin's
# name, its kind kept when it is a generic one, its place kept in the message.
func callModule(kind as string, name as string, file as string, body as string) as string {
    def missing as list of string init missingCapabilities($file, meta.CAPABILITIES);
    if (len($missing) > 0) {
        fail(
            $kind,
            $name,
            $file + " needs the `" + strings.join($missing, "`, `") +
                "` capability, which this interpreter does not have;" +
                " build with the default `jennifer`");
    }
    def m as plugin.Module;
    try {
        $m = plugin.load($file);
    } catch (e) {
        if (lists.contains(GENERIC, $e.kind)) {
            throw $e;
        }
        fail($kind, $name, "cannot load " + $file + ": " + $e.message);
    }
    if (not plugin.has($m, "reply")) {
        fail($kind, $name, $file + " exports no `reply` function");
    }
    def answer as func(string) as string init plugin.function($m, "reply");
    try {
        return $answer($body);
    } catch (e) {
        def err as Error init Error{
            kind: "grimoire",
            message: "threw a value that is not an Error",
            file: "",
            line: 0,
            col: 0
        };
        try {
            def thrown as Error init $e;
            $err = $thrown;
        } catch (other) {
            try {
                $err.kind = $e.kind;
                $err.message = $e.message;
            } catch (shapeless) {
                $err.kind = "grimoire";
            }
        }
        failWith($kind, $name, $err);
    }
    return "";
}

# The shell line that feeds a program its request: the file named first goes
# to stdin of the program and arguments that follow. `exec` replaces the shell,
# so the program is the process the timeout stops and its status is the one
# read back. `os.run` takes stdin but no time limit, `os.spawnWith` a time limit
# but no stdin, so the request reaches the program through a file.
def const FEED as string init 'f=$1; shift; exec "$@" < "$f"';

# runProgram starts a plugin program, feeds it the request, and waits for it at
# most `spec.timeout` seconds, stopping it and its children past that.
func runProgram(
    kind as string,
    spec as config.Plugin,
    program as string,
    body as string) as string {
    if (not meta.hasCapability("exec")) {
        fail(
            $kind,
            $spec.name,
            "this interpreter cannot run programs; a program plugin needs the default `jennifer`" +
                " (a module plugin runs on both)");
    }
    def scratch as string init fs.makeTempDir(os.tempDir(), "grimoire-request-");
    defer fs.removeAll($scratch);
    def input as string init path.join($scratch, "request.json");
    fs.writeString($input, $body);
    def argv as list of string init ["sh", "-c", FEED, "sh", $input, $program];
    for (def arg in $spec.args) {
        $argv[] = $arg;
    }
    def p as os.Process;
    try {
        $p = os.spawn($argv, os.SpawnOptions{group: true});
    } catch (e) {
        if (lists.contains(GENERIC, $e.kind)) {
            throw $e;
        }
        fail($kind, $spec.name, "could not run " + $program + " (" + $e.message + ")");
    }
    def result as os.Result;
    try {
        if ($spec.timeout == 0) {
            $result = os.wait($p);
        } else {
            $result = os.waitTimeout($p, $spec.timeout * 1000);
        }
    } catch (e) {
        if ($e.kind == "timeout") {
            os.signal($p, "kill");
            os.wait($p);
            throw Error{
                kind: "timeout",
                message: $kind + " " + $spec.name + ": " + $program + " did not finish within " +
                    convert.toString($spec.timeout) + " s (set `timeout` in its table)",
                file: "",
                line: 0,
                col: 0
            };
        }
        if (lists.contains(GENERIC, $e.kind)) {
            throw $e;
        }
        fail($kind, $spec.name, "could not run " + $program + " (" + $e.message + ")");
    }
    if ($result.exitCode != 0) {
        fail(
            $kind,
            $spec.name,
            "exited " + convert.toString($result.exitCode) + ": " +
                strings.trim($result.stderr));
    }
    return $result.stdout;
}

# scratchRoot makes the directory a preprocessed book is written to, as an
# absolute path: it is handed to plugins as `plugin.files`, and a plugin runs
# with the build's working directory, not this one.
func scratchRoot() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-content-");
    if (not path.isAbs($root)) {
        $root = path.join(os.cwd(), $root);
    }
    return path.clean($root);
}

# writeChapters writes the rewritten book into the scratch tree. Every chapter
# is written, not only the rewritten ones, so the directory is a complete source
# tree and the rest of the build needs to know nothing about plugins.
func writeChapters(
    root as string,
    pages as list of summary.Entry,
    sources as map of string to string) {
    for (def p in $pages) {
        def target as string init path.join($root, $p.src);
        def dir as string init path.dir($target);
        if ($dir != "" and $dir != ".") {
            fs.mkdirAll($dir);
        }
        fs.writeString($target, $sources[$p.src]);
    }
}

# refuseGenerated stops a build whose source already has the directory that
# preprocessors' files stand in for. Merging the two would let a plugin's output
# and the author's file claim one path, and which one a reader got would depend
# on the order of a copy; refusing says so before anything runs.
func refuseGenerated(c as config.Config) {
    def taken as string init path.join($c.srcDir, config.generatedName());
    if (fs.exists($taken)) {
        fail(
            "preprocessor",
            $c.preprocessors[0].name,
            $taken + " exists, but `" + config.generatedName() +
                "` is reserved for the files preprocessors generate; rename it");
    }
}

# filesFor is the directory one preprocessor writes into, created empty. The
# table name becomes a directory, so it has to be one path component: a quoted
# TOML key can hold a `/` or be `..`.
func filesFor(root as string, spec as config.Plugin) {
    if ($spec.name == "" or $spec.name == "." or $spec.name == ".." or
        strings.contains($spec.name, "/") or strings.contains($spec.name, "\\")) {
        fail("preprocessor", $spec.name, "the table name has to be usable as a directory name");
    }
    def dir as string init path.join($root, path.join(config.generatedName(), $spec.name));
    fs.mkdirAll($dir);
    return $dir;
}

/**
 * Run every configured preprocessor over the book.
 *
 * The scratch tree is made first, so each preprocessor can be handed an empty
 * directory of its own inside it (`plugin.files`). A preprocessor that fails
 * takes the tree with it, so a stopped build leaves nothing in the temp
 * directory.
 * @param c {config.Config} the book configuration
 * @param entries {list of summary.Entry} the whole outline, parts included
 * @param pages {list of summary.Entry} the chapters the build resolved, in
 *   outline order - the ones whose sources exist
 * @return {string} the directory chapters are to be read from: a scratch tree
 *   when a plugin ran, `srcDir` when none is configured
 * @throws {Error} kind "grimoire" when a plugin is missing, fails, or answers
 *   with something this version cannot read, and when the source has a
 *   `_generated` entry of its own; a generic kind ("limit", "timeout", ...) a
 *   plugin raised keeps its kind
 */
export func preprocess(
    c as config.Config,
    entries as list of summary.Entry,
    pages as list of summary.Entry) as string {
    if (len($c.preprocessors) == 0) {
        return $c.srcDir;
    }
    refuseGenerated($c);
    def sources as map of string to string;
    for (def p in $pages) {
        $sources[$p.src] = fs.readString(path.join($c.srcDir, $p.src));
    }
    def root as string init scratchRoot();
    errdefer fs.removeAll($root);
    def generated as string init path.join($root, config.generatedName());
    for (def spec in $c.preprocessors) {
        def files as string init filesFor($root, $spec);
        def reply as string init runOne(
            $c,
            "preprocessor",
            $spec,
            request($c, $spec, "preprocessor", $entries, $pages, $sources, $files, $generated));
        $sources = merge("preprocessor", $spec, $sources, $reply);
    }
    writeChapters($root, $pages, $sources);
    return $root;
}

# reported reads a renderer's reply: what it wrote, and anything it wants the
# build to say. A renderer writes its own files, so there is nothing to apply -
# only to report.
func reported(kind as string, spec as config.Plugin, reply as string, key as string) {
    def out as list of string;
    def doc as json.Value init json.decode($reply);
    if (json.typeOf($doc) != "map" or not json.has($doc, "/api")) {
        fail($kind, $spec.name, "reply is not an object with an `api` field");
    }
    if (json.asInt($doc, "/api") != kit.api()) {
        fail(
            $kind,
            $spec.name,
            "reply speaks api " + convert.toString(json.asInt($doc, "/api")) +
                ", this build speaks " + convert.toString(kit.api()));
    }
    if (not json.has($doc, "/" + $key)) {
        return $out;
    }
    for (def i in 0..json.length($doc, "/" + $key)) {
        $out[] = json.asString($doc, "/" + $key + "/" + convert.toString($i));
    }
    return $out;
}

/**
 * One renderer's result: what it wrote, and what it wants said.
 * @field name {string} the table name it was configured under
 * @field written {list of string} the paths it reports having written
 * @field warnings {list of string} anything it wants the build to report
 */
export def struct Rendered {
    name as string,
    written as list of string,
    warnings as list of string
};

/**
 * Run every configured renderer over the built site.
 *
 * Called once the site and the PDF are on disk, because that is what a renderer
 * is given: the same book, already built. It writes its own files and Grimoire
 * reads back only what it says it did.
 * @param c {config.Config} the book configuration
 * @param entries {list of summary.Entry} the whole outline, parts included
 * @param pages {list of summary.Entry} the chapters the build resolved
 * @return {list of Rendered} one result per renderer, in configuration order
 * @throws {Error} kind "grimoire" when a renderer is missing, fails, or answers
 *   with something this version cannot read; a generic kind keeps its kind
 */
export func render(
    c as config.Config,
    entries as list of summary.Entry,
    pages as list of summary.Entry) as list of Rendered {
    def out as list of Rendered;
    if (len($c.renderers) == 0) {
        return $out;
    }
    # The chapters go over as the preprocessors left them, which is the book the
    # site was built from. A renderer making a second edition wants that text,
    # not the HTML it can read off disk for itself.
    def sources as map of string to string;
    for (def p in $pages) {
        $sources[$p.src] = fs.readString(path.join(config.contentDir($c), $p.src));
    }
    # What the preprocessors generated, for an edition that carries pictures in.
    def generated as string init config.generatedDir($c);
    for (def spec in $c.renderers) {
        def reply as string init runOne(
            $c,
            "renderer",
            $spec,
            request($c, $spec, "renderer", $entries, $pages, $sources, "", $generated));
        $out[] = Rendered{
            name: $spec.name,
            written: reported("renderer", $spec, $reply, "written"),
            warnings: reported("renderer", $spec, $reply, "warnings")
        };
    }
    return $out;
}

/**
 * Remove a scratch tree, if the directory given is one.
 *
 * Called once the build has finished with it. The test is on the path rather
 * than on a flag, so a caller that never ran a plugin - and is holding `srcDir`
 * - cannot delete the book.
 * @param c {config.Config} the book configuration
 * @param dir {string} the directory `preprocess` returned
 * @return {bool} whether anything was removed
 */
export func discard(c as config.Config, dir as string) as bool {
    if ($dir == "" or $dir == $c.srcDir or not strings.contains($dir, "grimoire-content-")) {
        return false;
    }
    fs.removeAll($dir);
    return true;
}

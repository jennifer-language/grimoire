# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `plugin.j`, run by `jennifer test src/plugin_test.j`.
 *
 * The contract is the thing under test, and both halves of it are text: a
 * request a program written in any language has to be able to read, and a reply
 * this build has to read back. `request` and `merge` are tested directly for
 * that reason - a change to either is a change other people's programs see.
 *
 * The runner itself is exercised through real subprocesses. `sh` is what the
 * fixtures are written in, so the tests need no interpreter but the one already
 * running them, and a plugin that misbehaves - wrong exit code, wrong api,
 * unknown chapter, missing binary - is a case rather than a hypothetical.
 * @module plugin_test
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use testing;
use strings;
use maps;
use time;

# A book on disk: two chapters, one of them nested.
func book() {
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-plugin-");
    fs.writeString(path.join($root, "index.md"), "# One\n");
    fs.mkdirAll(path.join($root, "deep"));
    fs.writeString(path.join($root, "deep/two.md"), "# Two\n");
    return $root;
}

func entryFor(src as string, title as string) {
    return summary.Entry{
        kind: summary.pageKind(),
        title: $title,
        src: $src,
        out: $src + ".html",
        level: 0,
        number: ""
    };
}

func pagesOf() {
    return [entryFor("index.md", "One"), entryFor("deep/two.md", "Two")];
}

func sourcesOf() {
    def out as map of string to string;
    $out["index.md"] = "# One\n";
    $out["deep/two.md"] = "# Two\n";
    return $out;
}

func specFor(command as string) {
    def none as list of string;
    return config.Plugin{
        name: "probe",
        command: $command,
        args: $none,
        module: "",
        timeout: 600,
        settings: '{"depth":2}'
    };
}

# A shell script that answers with `reply`, whatever it is asked. Written to a
# temp directory and made executable, so the runner reaches it the way it reaches
# any other plugin.
func plugAnswering(reply as string) {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-plug-");
    def file as string init path.join($dir, "plug.sh");
    fs.writeString($file, "#!/bin/sh\ncat > /dev/null\ncat <<'REPLY'\n" + $reply + "\nREPLY\n");
    os.run(["chmod", "+x", $file]);
    return $file;
}

# A script that reads the request, writes it to a file, and answers with a fixed
# reply - so a test can assert on what the plugin was actually handed.
func plugRecording(into as string, reply as string) {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-plug-");
    def file as string init path.join($dir, "plug.sh");
    fs.writeString($file, "#!/bin/sh\ncat > " + $into + "\ncat <<'REPLY'\n" + $reply + "\nREPLY\n");
    os.run(["chmod", "+x", $file]);
    return $file;
}

func plugFailing(code as string, message as string) {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-plug-");
    def file as string init path.join($dir, "plug.sh");
    fs.writeString(
        $file,
        "#!/bin/sh\ncat > /dev/null\necho '" + $message + "' >&2\nexit " + $code + "\n");
    os.run(["chmod", "+x", $file]);
    return $file;
}

func configWith(root as string, command as string) {
    def c as config.Config init config.apply(
        config.defaults(),
        '[book]
title = "T"

[preprocessor.probe]
command = "' + $command + '"
');
    $c.srcDir = $root;
    return $c;
}

# --- the request -----------------------------------------------------

# Every field a plugin is promised. Asserted as JSON rather than as text: the
# shape is the contract, and a reader parses it.
func testTheRequestCarriesTheBookAndTheChapters() {
    def c as config.Config init config.defaults();
    $c.title = "The Book";
    $c.language = "de";
    $c.authors = ["Ada"];
    def body as string init request(
        $c,
        specFor("x"),
        "preprocessor",
        pagesOf(),
        pagesOf(),
        sourcesOf(),
        "",
        "");
    def doc as json.Value init json.decode($body);
    testing.assertEqual(json.asInt($doc, "/api"), 1);
    testing.assertEqual(json.asString($doc, "/book/title"), "The Book");
    testing.assertEqual(json.asString($doc, "/book/language"), "de");
    testing.assertEqual(json.asString($doc, "/book/authors/0"), "Ada");
    testing.assertEqual(json.asString($doc, "/plugin/name"), "probe");
    testing.assertEqual(json.asInt($doc, "/plugin/settings/depth"), 2);
    testing.assertEqual(json.length($doc, "/chapters"), 2);
    testing.assertEqual(json.asString($doc, "/chapters/0/src"), "index.md");
    testing.assertEqual(json.asString($doc, "/chapters/0/content"), "# One\n");
}

# The outline goes over whole, so a plugin can see which part a chapter sits
# under without reading `SUMMARY.md` itself.
func testTheRequestCarriesTheOutline() {
    def entries as list of summary.Entry init [
        summary.Entry{
            kind: summary.partKind(),
            title: "Guides",
            src: "",
            out: "",
            level: 0,
            number: ""
        },
        entryFor("index.md", "One")
    ];
    def body as string init request(
        config.defaults(),
        specFor("x"),
        "preprocessor",
        $entries,
        pagesOf(),
        sourcesOf(),
        "",
        "");
    def doc as json.Value init json.decode($body);
    testing.assertEqual(json.length($doc, "/entries"), 2);
    testing.assertEqual(json.asString($doc, "/entries/0/kind"), summary.partKind());
    testing.assertEqual(json.asString($doc, "/entries/0/title"), "Guides");
}

# A chapter is JSON-encoded text, so a quotation mark or a newline in a book is
# not a wire problem.
func testTheRequestEscapesTheContent() {
    def sources as map of string to string;
    $sources["index.md"] = 'a "quote" and a \\ backslash' + "\nand a newline\n";
    def pages as list of summary.Entry init [entryFor("index.md", "One")];
    def body as string init request(
        config.defaults(),
        specFor("x"),
        "preprocessor",
        $pages,
        $pages,
        $sources,
        "",
        "");
    def doc as json.Value init json.decode($body);
    testing.assertEqual(json.asString($doc, "/chapters/0/content"), $sources["index.md"]);
}

# --- generated files -------------------------------------------------

# The feature is advertised in the request, so a plugin that needs it can refuse
# an older Grimoire. A preprocessor is told where to write; a renderer writes
# under `book.out` and is only told where the generated files are.
func testTheRequestOffersTheFilesFeature() {
    def pre as json.Value init json.decode(request(
        config.defaults(),
        specFor("x"),
        "preprocessor",
        pagesOf(),
        pagesOf(),
        sourcesOf(),
        "/tmp/scratch/_generated/probe",
        "/tmp/scratch/_generated"));
    testing.assertEqual(json.asString($pre, "/features/0"), "files");
    testing.assertEqual(json.asString($pre, "/features/1"), "mathml");
    testing.assertEqual(json.asString($pre, "/plugin/files"), "/tmp/scratch/_generated/probe");
    testing.assertEqual(json.asString($pre, "/book/generated"), "/tmp/scratch/_generated");
    def post as json.Value init json.decode(request(
        config.defaults(),
        specFor("x"),
        "renderer",
        pagesOf(),
        pagesOf(),
        sourcesOf(),
        "",
        ""));
    testing.assertEqual(json.asString($post, "/features/0"), "files");
    testing.assertFalse(json.has($post, "/plugin/files"));
    testing.assertEqual(json.asString($post, "/book/generated"), "");
}

# The shell line that reads `plugin.files` off a request into `$dir`, which is
# enough for a path with no quote in it.
def const FILES_OF_REQUEST as string init
    'dir=$(printf "%s" "$req" | sed -n "s/.*\"files\":\"\([^\"]*\)\".*/\1/p")';

# A shell plugin that lists its `plugin.files` directory into `seen`, writes a
# picture there, and answers with an empty reply.
func plugWritingFiles(seen as string) {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-plug-");
    def file as string init path.join($dir, "plug.sh");
    def script as list of string init [
        '#!/bin/sh',
        'req=$(cat)',
        FILES_OF_REQUEST,
        'printf "%s\n" "$dir" > ' + $seen,
        'ls -A "$dir" >> ' + $seen,
        'echo "<svg/>" > "$dir/pic.svg"',
        'echo "{\"api\":1}"'
    ];
    fs.writeString($file, strings.join($script, "\n") + "\n");
    os.run(["chmod", "+x", $file]);
    return $file;
}

# Each preprocessor gets an empty directory of its own, as an absolute path in
# the scratch tree, at the place `_generated/NAME` names under the book.
func testAPreprocessorWritesIntoItsOwnDirectory() {
    def root as string init book();
    def seen as string init path.join(os.tempDir(), "grimoire-plugin-files.txt");
    def c as config.Config init configWith($root, plugWritingFiles($seen));
    def pages as list of summary.Entry init pagesOf();
    def dir as string init preprocess($c, $pages, $pages);
    def lines as list of string init strings.split(strings.trim(fs.readString($seen)), "\n");
    # The path, and nothing listed after it: the directory was empty.
    testing.assertEqual(len($lines), 1);
    testing.assertEqual($lines[0], path.join($dir, "_generated/probe"));
    testing.assertTrue(path.isAbs($lines[0]));
    testing.assertTrue(fs.isFile(path.join($dir, "_generated/probe/pic.svg")));
    $c.contentDir = $dir;
    testing.assertEqual(config.generatedDir($c), path.join($dir, "_generated"));
    discard($c, $dir);
    fs.removeAll($root);
    fs.removeAll($seen);
}

# `_generated` in the source would claim the paths a plugin's files are treated
# as having, so a book that has one is refused before anything runs.
func testASourceWithItsOwnGeneratedIsRefused() {
    def root as string init book();
    fs.mkdirAll(path.join($root, "_generated"));
    def c as config.Config init configWith($root, plugAnswering('{"api":1}'));
    def pages as list of summary.Entry init pagesOf();
    def threw as bool init false;
    try {
        preprocess($c, $pages, $pages);
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "grimoire");
        testing.assertContains($e.message, "_generated");
        testing.assertContains($e.message, "reserved");
    }
    testing.assertTrue($threw);
    fs.removeAll($root);
}

# A failed preprocessor takes the scratch tree with it: under `serve --watch` a
# build that keeps failing would otherwise fill the temp directory.
func testAFailedPreprocessorLeavesNoScratchTree() {
    def root as string init book();
    def seen as string init path.join(os.tempDir(), "grimoire-plugin-files-failed.txt");
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-plug-");
    def file as string init path.join($dir, "plug.sh");
    def script as list of string init [
        '#!/bin/sh',
        'req=$(cat)',
        FILES_OF_REQUEST,
        'printf "%s" "$dir" > ' + $seen,
        'echo nope >&2',
        'exit 1'
    ];
    fs.writeString($file, strings.join($script, "\n") + "\n");
    os.run(["chmod", "+x", $file]);
    def c as config.Config init configWith($root, $file);
    def pages as list of summary.Entry init pagesOf();
    def threw as bool init false;
    try {
        preprocess($c, $pages, $pages);
    } catch (e) {
        $threw = true;
    }
    testing.assertTrue($threw);
    def files as string init strings.trim(fs.readString($seen));
    testing.assertContains($files, "grimoire-content-");
    testing.assertFalse(fs.exists($files));
    testing.assertFalse(fs.exists(path.dir(path.dir($files))));
    fs.removeAll($root);
    fs.removeAll($seen);
    fs.removeAll($dir);
}

# The table name becomes a directory, so one that would climb out of the
# scratch tree, or nest, is refused.
func testATableNameThatIsNoDirectoryNameIsRefused() {
    def root as string init book();
    def c as config.Config init configWith($root, plugAnswering('{"api":1}'));
    $c.preprocessors[0].name = "..";
    def pages as list of summary.Entry init pagesOf();
    def threw as bool init false;
    try {
        preprocess($c, $pages, $pages);
    } catch (e) {
        $threw = true;
        testing.assertContains($e.message, "directory name");
    }
    testing.assertTrue($threw);
    fs.removeAll($root);
}

# A renderer is told where the generated files are, so an edition that carries
# pictures in can find them; with no preprocessor there are none.
func testARendererIsToldWhereGeneratedFilesAre() {
    def root as string init book();
    def seen as string init path.join(os.tempDir(), "grimoire-renderer-generated.json");
    def c as config.Config init rendererConfig($root, plugRecording($seen, '{"api":1}'));
    def pages as list of summary.Entry init pagesOf();
    render($c, $pages, $pages);
    testing.assertEqual(json.asString(json.decode(fs.readString($seen)), "/book/generated"), "");
    def scratch as string init fs.makeTempDir(os.tempDir(), "grimoire-content-");
    fs.writeString(path.join($scratch, "index.md"), "# One\n");
    fs.mkdirAll(path.join($scratch, "deep"));
    fs.writeString(path.join($scratch, "deep/two.md"), "# Two\n");
    $c.contentDir = $scratch;
    render($c, $pages, $pages);
    testing.assertEqual(
        json.asString(json.decode(fs.readString($seen)), "/book/generated"),
        path.join($scratch, "_generated"));
    fs.removeAll($scratch);
    fs.removeAll($root);
    fs.removeAll($seen);
}

# --- the reply -------------------------------------------------------

func testMergeAppliesARewrite() {
    def out as map of string to string init merge(
        "preprocessor",
        specFor("x"),
        sourcesOf(),
        '{"api":1,"chapters":[{"src":"index.md","content":"rewritten"}]}');
    testing.assertEqual($out["index.md"], "rewritten");
    testing.assertEqual($out["deep/two.md"], "# Two\n");
}

# A reply is allowed to be sparse: a plugin that touches one chapter says so and
# the rest are left alone.
func testMergeLeavesUnmentionedChaptersAlone() {
    def out as map of string to string init merge(
        "preprocessor",
        specFor("x"),
        sourcesOf(),
        '{"api":1}');
    testing.assertEqual($out["index.md"], "# One\n");
    testing.assertEqual(len(maps.keys($out)), 2);
}

# The outline decides what a book contains. A reply naming something else is a
# plugin working from a book this is not.
func mergeUnknownChapter() {
    merge(
        "preprocessor",
        specFor("x"),
        sourcesOf(),
        '{"api":1,"chapters":[{"src":"nope.md","content":"x"}]}');
}

func testMergeRefusesAChapterTheBookDoesNotHave() {
    testing.assertThrows("mergeUnknownChapter", "grimoire");
}

# A plugin written against a later contract is refused rather than read as
# though it spoke this one.
func mergeFutureApi() {
    merge("preprocessor", specFor("x"), sourcesOf(), '{"api":99,"chapters":[]}');
}

func testMergeRefusesAnotherApiVersion() {
    testing.assertThrows("mergeFutureApi", "grimoire");
}

func mergeGarbage() {
    merge("preprocessor", specFor("x"), sourcesOf(), '["not", "an", "object"]');
}

func testMergeRefusesSomethingThatIsNotTheContract() {
    testing.assertThrows("mergeGarbage", "grimoire");
}

# --- running one -----------------------------------------------------

func testAPluginRewritesTheBook() {
    def root as string init book();
    def c as config.Config init configWith(
        $root,
        plugAnswering('{"api":1,"chapters":[{"src":"index.md","content":"# Rewritten\n"}]}'));
    def pages as list of summary.Entry init pagesOf();
    def dir as string init preprocess($c, $pages, $pages);
    testing.assertNotEqual($dir, $root);
    testing.assertEqual(fs.readString(path.join($dir, "index.md")), "# Rewritten\n");
    # The scratch tree is a complete book, not only what changed, so nothing
    # downstream has to know a plugin ran.
    testing.assertEqual(fs.readString(path.join($dir, "deep/two.md")), "# Two\n");
    discard($c, $dir);
    fs.removeAll($root);
}

func testTheRequestReachesThePlugin() {
    def root as string init book();
    def seen as string init path.join(os.tempDir(), "grimoire-plugin-seen.json");
    def c as config.Config init configWith($root, plugRecording($seen, '{"api":1}'));
    def pages as list of summary.Entry init pagesOf();
    def dir as string init preprocess($c, $pages, $pages);
    def doc as json.Value init json.decode(fs.readString($seen));
    testing.assertEqual(json.asString($doc, "/plugin/name"), "probe");
    testing.assertEqual(json.length($doc, "/chapters"), 2);
    discard($c, $dir);
    fs.removeAll($root);
    fs.removeAll($seen);
}

# A build that half-ran a plugin is worse than one that stopped, so a non-zero
# exit is an error with the plugin's own message in it.
func testAFailingPluginStopsTheBuild() {
    def root as string init book();
    def c as config.Config init configWith($root, plugFailing("2", "no such include"));
    def pages as list of summary.Entry init pagesOf();
    def threw as bool init false;
    try {
        preprocess($c, $pages, $pages);
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "grimoire");
        testing.assertContains($e.message, "preprocessor probe");
        testing.assertContains($e.message, "no such include");
    }
    testing.assertTrue($threw);
    fs.removeAll($root);
}

# "executable file not found" on its own sends the reader to the wrong
# repository.
func testAMissingPluginSaysWhichOne() {
    def root as string init book();
    def c as config.Config init configWith($root, "grimoire-no-such-plugin-here");
    def pages as list of summary.Entry init pagesOf();
    def threw as bool init false;
    try {
        preprocess($c, $pages, $pages);
    } catch (e) {
        $threw = true;
        testing.assertContains($e.message, "preprocessor probe");
        testing.assertContains($e.message, "grimoire-no-such-plugin-here");
    }
    testing.assertTrue($threw);
    fs.removeAll($root);
}

# --- renderers -------------------------------------------------------

func rendererConfig(root as string, command as string) {
    def c as config.Config init config.apply(
        config.defaults(),
        '[book]
title = "T"

[renderer.probe]
command = "' + $command + '"
');
    $c.srcDir = $root;
    return $c;
}

# The same request with a different `kind`, so one program can implement both
# and know which it is being asked for.
func testARendererIsAskedAsARenderer() {
    def root as string init book();
    def seen as string init path.join(os.tempDir(), "grimoire-renderer-seen.json");
    def c as config.Config init rendererConfig($root, plugRecording($seen, '{"api":1}'));
    def pages as list of summary.Entry init pagesOf();
    render($c, $pages, $pages);
    def doc as json.Value init json.decode(fs.readString($seen));
    testing.assertEqual(json.asString($doc, "/kind"), "renderer");
    testing.assertEqual(json.asString($doc, "/book/out"), $c.outDir);
    # The chapters go over as the preprocessors left them: a renderer making a
    # second edition wants that text, not the HTML it can read off disk.
    testing.assertEqual(json.length($doc, "/chapters"), 2);
    fs.removeAll($root);
    fs.removeAll($seen);
}

func testARendererReportsWhatItWrote() {
    def root as string init book();
    def c as config.Config init rendererConfig(
        $root,
        plugAnswering('{"api":1,"written":["book.epub","cover.png"]}'));
    def pages as list of summary.Entry init pagesOf();
    def results as list of Rendered init render($c, $pages, $pages);
    testing.assertEqual(len($results), 1);
    testing.assertEqual($results[0].name, "probe");
    testing.assertEqual(len($results[0].written), 2);
    testing.assertEqual($results[0].written[0], "book.epub");
    testing.assertEqual(len($results[0].warnings), 0);
    fs.removeAll($root);
}

# A renderer that has something to say says it where the build's own warnings
# are already printed.
func testARendererCanWarn() {
    def root as string init book();
    def c as config.Config init rendererConfig(
        $root,
        plugAnswering('{"api":1,"warnings":["no cover image"]}'));
    def pages as list of summary.Entry init pagesOf();
    def results as list of Rendered init render($c, $pages, $pages);
    testing.assertEqual(len($results[0].warnings), 1);
    testing.assertEqual($results[0].warnings[0], "no cover image");
    fs.removeAll($root);
}

# Plenty of renderers write nothing and simply check.
func testARendererNeedNotReportAnything() {
    def root as string init book();
    def c as config.Config init rendererConfig($root, plugAnswering('{"api":1}'));
    def pages as list of summary.Entry init pagesOf();
    def results as list of Rendered init render($c, $pages, $pages);
    testing.assertEqual(len($results[0].written), 0);
    testing.assertEqual(len($results[0].warnings), 0);
    fs.removeAll($root);
}

func testAFailingRendererStopsTheBuild() {
    def root as string init book();
    def c as config.Config init rendererConfig($root, plugFailing("3", "pandoc not found"));
    def pages as list of summary.Entry init pagesOf();
    def threw as bool init false;
    try {
        render($c, $pages, $pages);
    } catch (e) {
        $threw = true;
        testing.assertEqual($e.kind, "grimoire");
        # The kind is part of the message: a renderer reported as a preprocessor
        # sends the reader to the wrong table in their configuration.
        testing.assertContains($e.message, "renderer probe");
        testing.assertContains($e.message, "pandoc not found");
    }
    testing.assertTrue($threw);
    fs.removeAll($root);
}

# --- finding the program ---------------------------------------------

# A bare name is looked for beside Grimoire before `PATH`, which is where the
# plugins that ship live: they stay out of `/usr/bin`, where they would share a
# prefix with the `grimoire` command and cost a keystroke on every completion.
func testABareNameIsFoundBesideGrimoire() {
    def app as string init fs.makeTempDir(os.tempDir(), "grimoire-app-");
    fs.mkdirAll(path.join($app, "plugins"));
    def shipped as string init path.join($app, "plugins/grimoire-probe");
    # `appDir` is the module tree; the plugins sit beside it.
    # The braces live in a raw string: a cooked one reads them as an
    # interpolation.
    fs.writeString($shipped, "#!/bin/sh\ncat > /dev/null\necho " + '{"api":1}' + "\n");
    os.run(["chmod", "+x", $shipped]);
    def c as config.Config init config.defaults();
    $c.appDir = path.join($app, "src");
    testing.assertEqual(resolved($c, "preprocessor", specFor("grimoire-probe")).path, $shipped);
    # Anything it does not ship is left to `PATH`, where this one is not either.
    testing.assertEqual(resolved($c, "preprocessor", specFor("grimoire-elsewhere")).path, "");
    fs.removeAll($app);
}

# A table that sets no `command` also answers to `cantrip-NAME`, the prefix
# Cantrip's plugins use; one that sets a command is tried alone.
func testADefaultCommandAlsoFindsACantripPlugin() {
    def none as list of string;
    def spec as config.Plugin init config.Plugin{
        name: "probe",
        command: "grimoire-probe",
        args: $none,
        module: "",
        timeout: 600,
        settings: '{}'
    };
    testing.assertEqual(candidates($spec), ["grimoire-probe", "cantrip-probe"]);
    def app as string init fs.makeTempDir(os.tempDir(), "grimoire-app-");
    fs.mkdirAll(path.join($app, "plugins"));
    def other as string init path.join($app, "plugins/cantrip-probe");
    fs.writeString($other, "#!/bin/sh\n");
    def c as config.Config init config.defaults();
    $c.appDir = path.join($app, "src");
    testing.assertEqual(resolved($c, "preprocessor", $spec).path, $other);
    $spec.command = "grimoire-other";
    testing.assertEqual(candidates($spec), ["grimoire-other"]);
    testing.assertEqual(resolved($c, "preprocessor", $spec).path, "");
    fs.removeAll($app);
}

# A name with a separator is a path, which is how a book points at a plugin it
# keeps in its own repository. It is reported as the absolute path that will run,
# because "./tools/mermaid" says nothing about which file that is.
func testAPathIsResolvedAgainstTheDirectoryTheBuildRunsIn() {
    def c as config.Config init config.defaults();
    $c.appDir = "/opt/grimoire/src";
    testing.assertEqual(
        resolved($c, "preprocessor", specFor("./plugins/grimoire-sitemap")).path,
        path.join(os.cwd(), "plugins/grimoire-sitemap"));
    testing.assertEqual(resolved($c, "preprocessor", specFor("/bin/sh")).path, "/bin/sh");
    # A path to nothing resolves to nothing rather than to a plausible string.
    testing.assertEqual(resolved($c, "preprocessor", specFor("./tools/mermaid")).path, "");
}

# The whole path: a shipped plugin runs from beside Grimoire with nothing on
# `PATH` and no `command` in the table.
func testAShippedPluginRunsWithoutBeingInstalled() {
    def root as string init book();
    def app as string init fs.makeTempDir(os.tempDir(), "grimoire-app-");
    fs.mkdirAll(path.join($app, "plugins"));
    def shipped as string init path.join($app, "plugins/grimoire-probe");
    # `appDir` is the module tree; the plugins sit beside it.
    fs.writeString(
        $shipped,
        "#!/bin/sh\ncat > /dev/null\ncat <<'REPLY'\n" +
            '{"api":1,"chapters":[{"src":"index.md","content":"# Shipped\n"}]}' + "\nREPLY\n");
    os.run(["chmod", "+x", $shipped]);
    def c as config.Config init config.apply(
        config.defaults(),
        '[book]
title = "T"

[preprocessor.probe]
');
    $c.srcDir = $root;
    $c.appDir = path.join($app, "src");
    def pages as list of summary.Entry init pagesOf();
    def dir as string init preprocess($c, $pages, $pages);
    testing.assertEqual(fs.readString(path.join($dir, "index.md")), "# Shipped\n");
    discard($c, $dir);
    fs.removeAll($root);
    fs.removeAll($app);
}

# --- no plugins ------------------------------------------------------

# The pipeline a book without plugins gets is the one it had: the same directory,
# no temp tree, no process.
func testWithoutAPluginNothingHappens() {
    def root as string init book();
    def c as config.Config init config.defaults();
    $c.srcDir = $root;
    def pages as list of summary.Entry init pagesOf();
    testing.assertEqual(preprocess($c, $pages, $pages), $root);
    testing.assertEqual(len(render($c, $pages, $pages)), 0);
    fs.removeAll($root);
}

# --- discard ---------------------------------------------------------

# The test is on the path rather than on a flag, so a caller holding `srcDir`
# cannot delete the book.
func testDiscardRefusesAnythingButItsOwnTree() {
    def c as config.Config init config.defaults();
    $c.srcDir = "/books/mine";
    testing.assertFalse(discard($c, "/books/mine"));
    testing.assertFalse(discard($c, ""));
    testing.assertFalse(discard($c, "/tmp/somewhere-else"));
}

# --- what runs, and where it came from --------------------------------

# A plugin's program, by its real path, is the one thing about a build that
# reading the book does not tell you. These cover the four answers.

func testABareNameResolvesBesideGrimoireFirst() {
    def c as config.Config init config.defaults();
    def root as string init fs.makeTempDir(os.tempDir(), "grimoire-app-");
    fs.mkdirAll(path.join($root, "plugins"));
    fs.mkdirAll(path.join($root, "src"));
    def shipped as string init path.join($root, "plugins/grimoire-probe");
    fs.writeString($shipped, "#!/bin/sh\n");
    os.run(["chmod", "+x", $shipped]);
    $c.appDir = path.join($root, "src");
    def r as Resolved init resolved($c, "preprocessor", specFor("grimoire-probe"));
    testing.assertEqual($r.path, $shipped);
    testing.assertEqual($r.origin, "ships with Grimoire");
    fs.removeAll($root);
}

# `sh` is on every machine this runs on, and is exactly the case worth naming:
# a bare name that is not Grimoire's own, answered by something on PATH.
func testABareNameOtherwiseComesFromPath() {
    def c as config.Config init config.defaults();
    $c.appDir = path.join(os.tempDir(), "no-such-grimoire/src");
    def r as Resolved init resolved($c, "preprocessor", specFor("sh"));
    testing.assertEqual($r.origin, "found on PATH");
    testing.assertTrue(strings.endsWith($r.path, "/sh"));
}

func testANameNothingAnswersToIsReportedAsMissing() {
    def c as config.Config init config.defaults();
    $c.appDir = path.join(os.tempDir(), "no-such-grimoire/src");
    def r as Resolved init resolved($c, "renderer", specFor("grimoire-not-installed"));
    testing.assertEqual($r.path, "");
    testing.assertEqual($r.origin, "not found");
}

# A relative path is resolved against the directory the build runs in, and that
# is what decides whether it is part of the book or something else on the
# machine.
func testAPathInsideTheBookIsToldFromOneOutsideIt() {
    def c as config.Config init config.defaults();
    def here as string init path.join(os.cwd(), "plugins/grimoire-sitemap");
    def inside as Resolved init resolved($c, "renderer", specFor("plugins/grimoire-sitemap"));
    testing.assertEqual($inside.path, $here);
    testing.assertEqual($inside.origin, "in this book");
    def outside as Resolved init resolved($c, "renderer", specFor("/bin/sh"));
    testing.assertEqual($outside.path, "/bin/sh");
    testing.assertEqual($outside.origin, "outside this book");
}

func testThePlanIsPreprocessorsThenRenderers() {
    def c as config.Config init config.apply(
        config.defaults(),
        '[book]
title = "T"

[preprocessor.first]
command = "/bin/sh"

[renderer.second]
command = "/bin/sh"
');
    def found as list of Resolved init plan($c);
    testing.assertEqual(len($found), 2);
    testing.assertEqual($found[0].kind, "preprocessor");
    testing.assertEqual($found[0].name, "first");
    testing.assertEqual($found[1].kind, "renderer");
    testing.assertEqual($found[1].name, "second");
}

func testTheListingAlignsAndSaysWhereEachCameFrom() {
    def c as config.Config init config.apply(
        config.defaults(),
        '[book]
title = "T"

[preprocessor.a]
command = "/bin/sh"
args = ["-c", "true"]

[renderer.longer-name]
command = "grimoire-not-installed"
');
    def lines as list of string init listing(plan($c));
    testing.assertEqual(len($lines), 2);
    testing.assertContains(
        $lines[0],
        "preprocessor  a            ->  /bin/sh  (outside this book)");
    testing.assertContains($lines[0], "args: -c true");
    testing.assertContains($lines[1], "renderer      longer-name  ->  grimoire-not-installed");
    testing.assertContains($lines[1], "(not found)");
}

# Shipped and in-book programs are reviewable by reading the repository; the
# other two are what the build says out loud without being asked.
func testOnlyWhatCameFromOutsideTheBookIsWorthAWarning() {
    def c as config.Config init config.apply(
        config.defaults(),
        '[book]
title = "T"

[preprocessor.own]
command = "plugins/grimoire-sitemap"

[preprocessor.borrowed]
command = "/bin/sh"

[renderer.gone]
command = "grimoire-not-installed"
');
    def said as list of string init concerns($c);
    testing.assertEqual(len($said), 2);
    testing.assertContains(
        $said[0],
        "preprocessor borrowed: runs /bin/sh, which is outside this book");
    testing.assertContains(
        $said[1],
        "renderer gone: nothing named grimoire-not-installed was found");
}

# --- module plugins --------------------------------------------------

# A module plugin written to a temp directory: a header, then `body`.
func moduleWith(header as string, body as string) {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-mod-");
    def file as string init path.join($dir, "probe.j");
    fs.writeString($file, "# pragma-jennifer-version: >=0.31.1\n" + $header + $body);
    return $file;
}

func moduleSpec(file as string) {
    def none as list of string;
    return config.Plugin{
        name: "probe",
        command: "grimoire-probe",
        args: $none,
        module: $file,
        timeout: 600,
        settings: '{}'
    };
}

def const REWRITING as string init 'export func reply(request as string) as string {
    return ' + "'" + '{"api":1,"chapters":[{"src":"index.md","content":"# From a module\n"}]}' +
    "'" + ';
}
';

# The same reply, through the same merge, whichever way the plugin runs.
func testAModulePluginRewritesTheBook() {
    def root as string init book();
    def file as string init moduleWith("", REWRITING);
    def c as config.Config init config.apply(
        config.defaults(),
        '[preprocessor.probe]
module = "' + $file + '"
');
    $c.srcDir = $root;
    def pages as list of summary.Entry init pagesOf();
    def dir as string init preprocess($c, $pages, $pages);
    testing.assertEqual(fs.readString(path.join($dir, "index.md")), "# From a module\n");
    testing.assertEqual(fs.readString(path.join($dir, "deep/two.md")), "# Two\n");
    discard($c, $dir);
    fs.removeAll($root);
    fs.removeAll(path.dir($file));
}

# `module` is resolved like `command`, against the directory the build runs in,
# and `grimoire plugins` says the plugin is a module.
func testTheModuleKeyIsResolvedAndListed() {
    def c as config.Config init config.apply(
        config.defaults(),
        '[preprocessor.own]
module = "vendor/jennifer/plugins/emoji.j"

[renderer.gone]
module = "tools/nowhere.j"
');
    def found as list of Resolved init plan($c);
    testing.assertEqual($found[0].mode, "module");
    testing.assertEqual($found[0].path, path.join(os.cwd(), "vendor/jennifer/plugins/emoji.j"));
    testing.assertEqual($found[0].origin, "in this book");
    testing.assertEqual($found[1].path, "");
    testing.assertEqual($found[1].origin, "not found");
    def lines as list of string init listing($found);
    testing.assertContains($lines[0], "vendor/jennifer/plugins/emoji.j  (in this book, module)");
    testing.assertContains($lines[1], "tools/nowhere.j  (not found, module)");
}

# A shipped plugin is its module, loaded in-process; one given `args` is the
# program, since only a program takes arguments.
func testAShippedPluginIsItsModule() {
    def c as config.Config init config.defaults();
    $c.appDir = path.join(os.cwd(), "src");
    def spec as config.Plugin init specFor("grimoire-include");
    def r as Resolved init resolved($c, "preprocessor", $spec);
    testing.assertEqual($r.mode, "module");
    testing.assertEqual($r.path, path.join(os.cwd(), "vendor/jennifer/plugins/include.j"));
    testing.assertEqual($r.origin, "ships with Grimoire");
    # A renderer's module is beside its launcher, not in the deck.
    def renderer as Resolved init resolved($c, "renderer", specFor("grimoire-sitemap"));
    testing.assertEqual($renderer.mode, "module");
    testing.assertEqual($renderer.path, path.join(os.cwd(), "plugins/sitemap.j"));
    $spec.args = ["--verbose"];
    def exec as Resolved init resolved($c, "preprocessor", $spec);
    testing.assertEqual($exec.mode, "exec");
    testing.assertEqual($exec.path, path.join(os.cwd(), "plugins/grimoire-include"));
}

# The request a shipped plugin is asked, run both ways: through its launcher as
# a program, and in-process as a module. The reply is the same bytes.
func testBothModesOfAShippedPluginReplyAlike() {
    def root as string init book();
    def sources as map of string to string;
    $sources["index.md"] = "Launch :rocket: and check :white_check_mark:\n\n```\n:rocket:\n```\n";
    $sources["deep/two.md"] = "Nothing here.\n";
    def c as config.Config init config.defaults();
    $c.srcDir = $root;
    def spec as config.Plugin init specFor("./plugins/grimoire-emoji");
    $spec.name = "emoji";
    $spec.settings = '{"extra":{"grimoire":"*"}}';
    def body as string init request(
        $c,
        $spec,
        "preprocessor",
        pagesOf(),
        pagesOf(),
        $sources,
        "",
        "");
    def program as string init runOne($c, "preprocessor", $spec, $body);
    $spec.command = "grimoire-emoji";
    $spec.module = "vendor/jennifer/plugins/emoji.j";
    def module as string init runOne($c, "preprocessor", $spec, $body);
    testing.assertContains($module, "\U0001F680");
    testing.assertEqual($program, $module);
    fs.removeAll($root);
}

# A failure keeps what it says, and where: a place in the book from
# `kit.failAt`, the module's own file and line for a fault in its code, and a
# generic kind as the kind.
func testAModulePluginsErrorsNameThePluginAndKeepTheirPlace() {
    def placed as string init moduleWith(
        "",
        'export func reply(request as string) as string {
    throw Error{kind: "plugin", message: "index.md:3: no such include", file: "index.md",
        line: 3, col: 0};
}
');
    def faulty as string init moduleWith(
        "",
        'export func reply(request as string) as string {
    def s as string init "ab";
    return $s[3..4];
}
');
    def capped as string init moduleWith(
        "",
        'export func reply(request as string) as string {
    throw Error{kind: "limit", message: "too many", file: "", line: 0, col: 0};
}
');
    def silent as string init moduleWith(
        "",
        'export func other() as int {' + "\n    return 1;\n" + '}' + "\n");
    def broken as string init moduleWith("", "export func reply(\n");
    testing.assertEqual(
        failureOf($placed).message,
        "preprocessor probe: index.md:3: no such include");
    testing.assertEqual(failureOf($placed).kind, "grimoire");
    testing.assertContains(failureOf($faulty).message, "preprocessor probe: " + $faulty + ":4: ");
    testing.assertContains(failureOf($faulty).message, "out of bounds");
    testing.assertEqual(failureOf($capped).kind, "limit");
    testing.assertTrue(strings.startsWith(failureOf($capped).message, "preprocessor probe: "));
    testing.assertTrue(strings.endsWith(failureOf($capped).message, ": too many"));
    testing.assertContains(failureOf($silent).message, "exports no `reply` function");
    testing.assertContains(failureOf($broken).message, "cannot load " + $broken);
    for (def f in [$placed, $faulty, $capped, $silent, $broken]) {
        fs.removeAll(path.dir($f));
    }
}

def struct Failure {
    kind as string,
    message as string
};

func failureOf(file as string) {
    try {
        runOne(config.defaults(), "preprocessor", moduleSpec($file), '{"api":1}');
    } catch (e) {
        return Failure{kind: $e.kind, message: $e.message};
    }
    return Failure{kind: "", message: ""};
}

# What `jennifer-tiny` lacks is read from the module's header before it loads,
# and the refusal names the plugin. A capability no interpreter has stands in
# for `exec` on `jennifer-tiny`.
func testAModuleNeedingACapabilityIsRefusedByName() {
    testing.assertEqual(
        missingCapabilities(path.join(os.cwd(), "vendor/jennifer/plugins/lastmod.j"), ["net"]),
        ["exec"]);
    testing.assertEqual(
        missingCapabilities(path.join(os.cwd(), "plugins/linkcheck.j"), ["exec"]),
        ["net"]);
    testing.assertEqual(
        missingCapabilities(path.join(os.cwd(), "vendor/jennifer/plugins/emoji.j"), []),
        []);
    def needy as string init moduleWith("# pragma-jennifer-capability: teleport\n", REWRITING);
    def f as Failure init failureOf($needy);
    testing.assertEqual($f.kind, "grimoire");
    testing.assertContains($f.message, "preprocessor probe: " + $needy);
    testing.assertContains($f.message, "needs the `teleport` capability");
    testing.assertContains($f.message, "default `jennifer`");
    fs.removeAll(path.dir($needy));
}

# --- program plugins: the run itself ---------------------------------

# A program that does not answer in time is stopped, and the build says which
# one and for how long it waited, as kind "timeout".
func testAProgramPastItsTimeoutIsStopped() {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-plug-");
    def file as string init path.join($dir, "slow.sh");
    fs.writeString($file, "#!/bin/sh\ncat > /dev/null\nsleep 30\n");
    os.run(["chmod", "+x", $file]);
    def spec as config.Plugin init specFor($file);
    $spec.timeout = 1;
    def started as time.Time init time.now();
    def kind as string init "";
    try {
        runOne(config.defaults(), "renderer", $spec, '{"api":1}');
    } catch (e) {
        $kind = $e.kind;
        testing.assertContains($e.message, "renderer probe: ");
        testing.assertContains($e.message, "did not finish within 1 s");
    }
    testing.assertEqual($kind, "timeout");
    testing.assertTrue(time.milliseconds(time.sub(time.now(), $started)) < 10000);
    fs.removeAll($dir);
}

# A program reads its request on stdin and its arguments come first, as before.
func testAProgramGetsItsArgumentsAndTheRequest() {
    def dir as string init fs.makeTempDir(os.tempDir(), "grimoire-plug-");
    def file as string init path.join($dir, "echo.sh");
    fs.writeString($file, "#!/bin/sh\nprintf '%s|' \"$@\"\ncat\n");
    os.run(["chmod", "+x", $file]);
    def spec as config.Plugin init specFor($file);
    $spec.args = ["-a", "b c"];
    testing.assertEqual(runOne(config.defaults(), "renderer", $spec, "REQ"), "-a|b c|REQ");
    fs.removeAll($dir);
}

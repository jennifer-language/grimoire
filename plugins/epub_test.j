# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `epub.j`, run by `jennifer test epub_test.j`.
 *
 * Two things here are worth more than the rest. The archive is written by hand,
 * so the byte order, the checksum and the stored first entry are tested against
 * fixed values rather than against the code that produced them. And the same
 * book has to give the same bytes, which is checked by building one twice.
 * @module epub_test
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use testing;
use os;

# A minimal book on disk: one chapter, one picture, one link between them.
func bookTree() {
    def root as string init fs.makeTempDir(os.tempDir(), "epub-");
    fs.mkdirAll(path.join($root, "src/img"));
    fs.mkdirAll(path.join($root, "out"));
    fs.writeString(path.join($root, "src/index.md"), "# Intro\n\nSee [syntax](guide/syntax.md).\n");
    fs.mkdirAll(path.join($root, "src/guide"));
    fs.writeString(
        path.join($root, "src/guide/syntax.md"),
        "# Syntax\n\n![logo](../img/logo.png)\n");
    fs.writeBytes(path.join($root, "src/img/logo.png"), encoding.encode("utf-8", "PNG"));
    return $root;
}

# The request Grimoire would send for that book. Raw strings throughout: a
# cooked one would read the JSON braces as interpolations.
func requestFor(root as string) {
    return '{"api":1,"kind":"renderer","book":{"title":"A Book","description":"d",' +
        '"authors":["Ada"],"language":"en","src":' + json.encode(path.join($root, "src")) +
        ',"out":' + json.encode(path.join($root, "out")) + '},' +
        '"plugin":{"name":"epub","settings":{}},' +
        '"entries":[{"kind":"page","title":"Intro","src":"index.md","out":"index.html",' +
        '"level":0,"number":"1"},' +
        '{"kind":"page","title":"Syntax","src":"guide/syntax.md","out":"guide/syntax.html",' +
        '"level":0,"number":"2"}],' +
        '"chapters":[{"src":"index.md","content":"# Intro\n\nSee [syntax](guide/syntax.md).\n"},' +
        '{"src":"guide/syntax.md","content":"# Syntax\n\n![logo](../img/logo.png)\n"}]}';
}

func digestOf(data as bytes) {
    return encoding.toText("hex", hash.compute("sha256", $data));
}

func testLittleEndianFieldsAreWrittenLowByteFirst() {
    def small as bytes init le16(0x0201);
    testing.assertEqual(len($small), 2);
    testing.assertEqual($small[0], 1);
    testing.assertEqual($small[1], 2);
    def wide as bytes init le32(0x04030201);
    testing.assertEqual(len($wide), 4);
    testing.assertEqual($wide[0], 1);
    testing.assertEqual($wide[3], 4);
}

# The check value every crc32 implementation is published with.
func testTheChecksumMatchesTheKnownCheckValue() {
    testing.assertEqual(crcOf(bytesOf("123456789")), 0xcbf43926);
    testing.assertEqual(crcOf(bytesOf("")), 0);
}

func testTheArchiveOpensWithAStoredMimetype() {
    def z as bytes init zipOf([
        File{name: "mimetype", data: bytesOf(MIMETYPE)},
        File{name: "OEBPS/style.css", data: bytesOf(CSS)}
    ]);
    testing.assertTrue(binary.startsWith($z, le32(0x04034b50)));
    # Bytes 8 and 9 are the compression method: 0 is stored, 8 is deflate.
    testing.assertEqual($z[8], 0);
    testing.assertEqual($z[9], 0);
    testing.assertEqual(encoding.decode("utf-8", $z[30..38]), "mimetype");
    testing.assertEqual(encoding.decode("utf-8", $z[38..38 + len(MIMETYPE)]), MIMETYPE);
}

# Stored, not deflated, for every entry: a payload that would certainly compress
# is in the archive verbatim.
func testEntriesAreNotCompressed() {
    def payload as string init strings.replicate("a", 400);
    def z as bytes init zipOf([File{name: "long.txt", data: bytesOf($payload)}]);
    testing.assertTrue(binary.contains($z, bytesOf($payload)));
}

func testTheDirectoryCountsEveryEntry() {
    def z as bytes init zipOf([
        File{name: "a", data: bytesOf("1")},
        File{name: "b", data: bytesOf("2")},
        File{name: "c", data: bytesOf("3")}
    ]);
    def end as int init len($z) - 22;
    testing.assertTrue(binary.startsWith($z[$end..len($z)], le32(0x06054b50)));
    testing.assertEqual($z[$end + 10], 3);
}

# The whole point of a content document: it has to be XML, not HTML5. The
# renderer writes it that way and this parses the result back rather than
# grepping for a closing slash, because "well formed" is a parser's judgement.
func testAChapterIsAWellFormedXmlDocument() {
    def out as string init document(
        "en",
        "Intro",
        markdown.toXhtml("# T\n\nA line,\n\n---\n\n![p](x.png) and `code`.\n"));
    testing.assertContains($out, '<?xml version="1.0" encoding="utf-8"?>');
    testing.assertContains($out, "<!DOCTYPE html>");
    testing.assertContains($out, '<img src="x.png" alt="p"/>');
    testing.assertContains($out, "<hr/>");
    testing.assertEqual(xml.tag(xml.decode($out)), "html");
}

# The chapter body is decoded in the XHTML namespace. Decoded in none, it would
# be encoded as `<body xmlns="">` inside the XHTML `<html>`, and EPUBCheck
# refuses every such chapter (RSC-005).
func testTheChapterBodyStaysInTheXhtmlNamespace() {
    def out as string init document("en", "Intro", chapterXhtml("# T\n\nA *line*.\n"));
    testing.assertFalse(strings.contains($out, 'xmlns=""'));
    def page as xml.Value init xml.decode($out);
    for (def kid in xml.children($page)) {
        testing.assertEqual(xml.namespace($kid), XHTML_NS);
    }
}

# A link to `page.md#heading` names the id the site wrote, so a chapter's
# headings carry the same ids: the cases of `content_test.j`.
func testHeadingsCarryTheIdsTheSiteGivesThem() {
    testing.assertContains(chapterXhtml("## Getting Started\n"), '<h2 id="getting-started">');
    def repeated as string init chapterXhtml("## Notes\n\n## Notes\n\n## Notes\n");
    testing.assertContains($repeated, '<h2 id="notes">');
    testing.assertContains($repeated, '<h2 id="notes-1">');
    testing.assertContains($repeated, '<h2 id="notes-2">');
    testing.assertContains(chapterXhtml('## Peripherals {#tapes}' + "\n"), '<h2 id="tapes">');
    testing.assertContains(
        chapterXhtml('## A {#Tapes.and.Drives}' + "\n"),
        '<h2 id="tapesanddrives">');
    def named as string init chapterXhtml('## A {#b}' + "\n\n## B\n");
    testing.assertContains($named, '<h2 id="b">');
    testing.assertContains($named, '<h2 id="b-1">');
    testing.assertContains(chapterXhtml("# Größe   ändern\n"), '<h1 id="grosse-andern">');
}

# The navigation document is the one place `epub:type` is written, and its
# prefix is declared on the `<html>` element. Encoded and parsed back as a bare
# `<body>` fragment, the declaration would be out of sight, and an `xml.decode`
# that checks prefixes would refuse every book with it.
func testTheNavigationDocumentIsWellFormedWithItsPrefixDeclared() {
    def out as string init navXhtml(
        "en",
        "Contents",
        json.decode('[{"kind":"page","title":"Intro","src":"index.md","out":"index.html"}]'));
    testing.assertContains($out, 'xmlns:epub="http://www.idpf.org/2007/ops"');
    testing.assertContains($out, '<nav epub:type="toc" id="toc">');
    testing.assertContains($out, '<a href="index.xhtml">Intro</a>');
    testing.assertEqual(xml.tag(xml.decode($out)), "html");
}

# Whitespace inside a `<pre>` is content, so the document is not pretty-printed:
# an indented one would put spaces into every code block in the book.
#
# The language reaches the archive as a class, which is what a reader that
# highlights looks for. A renderer that dropped it would leave every code block
# in every EPUB unhighlightable, which is invisible in the markup and obvious to
# a reader, so it is asserted here.
func testCodeBlocksKeepTheirWhitespaceAndTheirLanguage() {
    def out as string init document(
        "en",
        "Intro",
        markdown.toXhtml("```sh\nls -l\n\n    indented\n```\n"));
    # Raw for the quotes, cooked for the newlines: a raw string keeps a `\n` as
    # two characters.
    testing.assertContains(
        $out,
        '<pre><code class="language-sh">' + "ls -l\n\n    indented" + "</code></pre>");
}

# A chapter that is not XML would reach a reader as a file it refuses to open,
# with a message about the file rather than about the book.
func chapterThatIsNotXml() {
    document("en", "Intro", "<p>unclosed");
}

func testAChapterThatIsNotXmlIsRefused() {
    testing.assertThrows("chapterThatIsNotXml", "plugin");
}

# Escaping is the library's, not this plugin's. What is tested is that the text
# reaching markup goes through it: a title with an ampersand in it is one careless
# concatenation away from a file no reader will open.
func testTextThatLooksLikeMarkupIsEscaped() {
    def out as string init document("en", 'Tom & Jerry <"quoted">', "<p>body</p>");
    testing.assertFalse(strings.contains($out, "<title>Tom & Jerry"));
    testing.assertContains($out, "Tom &amp; Jerry");
    testing.assertEqual(xml.tag(xml.decode($out)), "html");
    def opf as string init contentOpf(
        "Tom & Jerry",
        "en",
        "A <description>",
        ["Ada & Grace"],
        [],
        [],
        [],
        "");
    testing.assertContains($opf, "<dc:title>Tom &amp; Jerry</dc:title>");
    testing.assertContains($opf, "<dc:creator>Ada &amp; Grace</dc:creator>");
    testing.assertEqual(xml.tag(xml.decode($opf)), "package");
}

func testChapterNamesAreFlattened() {
    testing.assertEqual(fileFor("index.md"), "index.xhtml");
    testing.assertEqual(fileFor("guide/Syntax Rules.md"), "guide-syntax-rules.xhtml");
    testing.assertEqual(fileFor("a/b/c.md"), "a-b-c.xhtml");
}

func testMediaTypesComeFromTheExtension() {
    testing.assertEqual(mediaOf("img/logo.PNG"), "image/png");
    testing.assertEqual(mediaOf("photo.jpeg"), "image/jpeg");
    testing.assertEqual(mediaOf("notes.txt"), "");
    testing.assertEqual(mediaOf("README"), "");
}

func testLinksToChaptersBecomeArchiveNames() {
    def chapters as list of string init ["index.md", "guide/syntax.md"];
    testing.assertContains(
        relinked('<a href="guide/syntax.md">s</a>', "index.md", $chapters),
        'href="guide-syntax.xhtml"');
    testing.assertContains(
        relinked('<a href="../index.md#top">i</a>', "guide/syntax.md", $chapters),
        'href="index.xhtml#top"');
}

func testLinksThatAreNotChaptersAreLeftAlone() {
    def chapters as list of string init ["index.md"];
    def external as string init '<a href="https://example.com/a.md">x</a>';
    testing.assertEqual(relinked($external, "index.md", $chapters), $external);
    def missing as string init '<a href="gone.md">x</a>';
    testing.assertEqual(relinked($missing, "index.md", $chapters), $missing);
}

func testPicturesKeepTheirExtension() {
    testing.assertEqual(pictureName("img/logo.png"), "img-logo.png");
    testing.assertEqual(pictureName("A Logo.PNG"), "a-logo.png");
}

func testPicturesAreFoundRelativeToTheirChapter() {
    def root as string init bookTree();
    def trees as Trees init Trees{src: path.join($root, "src"), generated: ""};
    def found as list of Picture init pictures(
        '<img src="../img/logo.png">',
        $trees,
        "guide/syntax.md");
    testing.assertEqual(len($found), 1);
    testing.assertEqual($found[0].src, "img/logo.png");
    testing.assertEqual($found[0].name, "img-logo.png");
    testing.assertEqual(
        repictured('<img src="../img/logo.png">', $trees, "guide/syntax.md"),
        '<img src="img-logo.png">');
    fs.removeAll($root);
}

# A picture a preprocessor generated is linked as `_generated/NAME/...` and lies
# in the directory the request names as `book.generated`, not in the source.
func testGeneratedPicturesAreCarriedIn() {
    def root as string init bookTree();
    fs.mkdirAll(path.join($root, "gen/mermaid"));
    fs.writeString(path.join($root, "gen/mermaid/abc.svg"), "<svg/>");
    def text as string init strings.replace(
        strings.replace(
            requestFor($root),
            '"src":"guide/syntax.md","content":"# Syntax\n\n',
            '"src":"guide/syntax.md","content":"# Syntax\n\n' +
                '![d](../_generated/mermaid/abc.svg)\n\n'),
        ',"out":' + json.encode(path.join($root, "out")),
        ',"generated":' + json.encode(path.join($root, "gen")) +
            ',"out":' + json.encode(path.join($root, "out")));
    def archive as bytes init epubFor(json.decode($text));
    testing.assertTrue(binary.contains($archive, bytesOf("OEBPS/_generated-mermaid-abc.svg")));
    testing.assertTrue(binary.contains($archive, bytesOf('src="_generated-mermaid-abc.svg"')));
    testing.assertTrue(binary.contains($archive, bytesOf("image/svg+xml")));
    # Without `book.generated` the same link is a file the source does not have,
    # and is left as written.
    def older as bytes init epubFor(json.decode(strings.replace(
        $text,
        ',"generated":' + json.encode(path.join($root, "gen")),
        "")));
    testing.assertFalse(binary.contains($older, bytesOf("OEBPS/_generated-mermaid-abc.svg")));
    fs.removeAll($root);
}

# No clock and no random source: the identifier is the book's own title and
# language, which is what makes a rebuild produce the same file.
func testTheIdentifierIsStableAndShaped() {
    def id as string init identifier("A Book", "en");
    testing.assertEqual($id, identifier("A Book", "en"));
    testing.assertNotEqual($id, identifier("A Book", "de"));
    testing.assertTrue(strings.startsWith($id, "urn:uuid:"));
    testing.assertEqual(len($id), 45);
}

func testTitlesComeFromTheOutline() {
    def root as string init bookTree();
    def titles as map of string to string init titlesOf(json.decode(requestFor($root)));
    testing.assertEqual($titles["index.md"], "Intro");
    testing.assertEqual($titles["guide/syntax.md"], "Syntax");
    fs.removeAll($root);
}

func testTheSameBookGivesTheSameBytes() {
    def root as string init bookTree();
    def req as json.Value init json.decode(requestFor($root));
    testing.assertEqual(digestOf(epubFor($req)), digestOf(epubFor($req)));
    fs.removeAll($root);
}

# The chapter titles the outline gives, not the file names, and the link between
# the two chapters resolved to an archive name.
func testTheBookCarriesItsChaptersAndPicture() {
    def root as string init bookTree();
    def archive as bytes init epubFor(json.decode(requestFor($root)));
    testing.assertTrue(binary.contains($archive, bytesOf("OEBPS/index.xhtml")));
    testing.assertTrue(binary.contains($archive, bytesOf("OEBPS/guide-syntax.xhtml")));
    testing.assertTrue(binary.contains($archive, bytesOf("OEBPS/img-logo.png")));
    testing.assertTrue(binary.contains($archive, bytesOf("<title>Intro</title>")));
    testing.assertTrue(binary.contains($archive, bytesOf('href="guide-syntax.xhtml"')));
    fs.removeAll($root);
}

func coverIsMissing() {
    def root as string init bookTree();
    def text as string init strings.replace(
        requestFor($root),
        '"settings":{}',
        '"settings":{"cover":"img/nope.png"}');
    try {
        epubFor(json.decode($text));
    } catch (e) {
        fs.removeAll($root);
        throw $e;
    }
}

func testAMissingCoverIsRefused() {
    testing.assertThrows("coverIsMissing", "plugin");
}

func testRunWritesTheArchiveWhereTheSettingsSay() {
    def root as string init bookTree();
    def text as string init strings.replace(
        requestFor($root),
        '"settings":{}',
        '"settings":{"output":"dist/book.epub"}');
    testing.assertEqual(run($text), 0);
    testing.assertTrue(fs.isFile(path.join($root, "out/dist/book.epub")));
    fs.removeAll($root);
}

func testRunRefusesARequestItCannotAnswer() {
    def root as string init bookTree();
    testing.assertEqual(run(strings.replace(requestFor($root), '"api":1', '"api":2')), 1);
    testing.assertEqual(run(strings.replace(requestFor($root), '"renderer"', '"preprocessor"')), 1);
    testing.assertEqual(run(""), 1);
    fs.removeAll($root);
}

# --- MathML -----------------------------------------------------------

def const MATH_INLINE as string init '<math xmlns="http://www.w3.org/1998/Math/MathML">' +
    '<semantics><mi>a</mi><mo>&#42;</mo><mi>b</mi><mo>&lt;</mo>' +
    '<annotation encoding="application/x-tex">a&#42;b &lt;</annotation></semantics></math>';

def const MATH_BLOCK as string init
    '<math xmlns="http://www.w3.org/1998/Math/MathML" display="block">' + "\n" +
    '<semantics><mfrac><mi>a</mi><mi>b</mi></mfrac>' +
    '<annotation encoding="application/x-tex">\frac{a}{b}</annotation></semantics></math>';

# MathML goes into the content document as MathML, inline and as a block, and
# the document is still one XML document. Any other raw HTML stays escaped.
func testMathMlIsCarriedIn() {
    def md as string init "# Maths\n\nLet " + MATH_INLINE + " hold, <b>not</b> this.\n\n" +
        MATH_BLOCK + "\n\n<div>raw</div>\n";
    def parts as Xhtml init chapterParts($md);
    testing.assertTrue($parts.mathml);
    testing.assertContains(
        $parts.body,
        "<p>Let <math xmlns=\"http://www.w3.org/1998/Math/MathML\">");
    testing.assertContains($parts.body, "&lt;b&gt;not&lt;/b&gt;");
    testing.assertContains($parts.body, "display=\"block\"");
    testing.assertContains($parts.body, "&lt;div&gt;raw&lt;/div&gt;");
    def page as string init document("en", "Maths", $parts.body);
    def root as xml.Value init xml.decode($page);
    testing.assertEqual(xml.tag($root), "html");
    testing.assertContains($page, "<math xmlns=\"http://www.w3.org/1998/Math/MathML\"");
    testing.assertFalse(chapterParts("# Plain\n\ntext\n").mathml);
}

# EPUB 3 asks a content document with MathML to say so in the package, and
# only that one.
func testAChapterWithMathMlIsMarkedInThePackage() {
    def root as string init bookTree();
    def text as string init strings.replace(
        requestFor($root),
        '"# Intro\n\nSee [syntax](guide/syntax.md).\n"',
        json.encode("# Intro\n\n" + MATH_BLOCK + "\n"));
    def archive as bytes init epubFor(json.decode($text));
    testing.assertTrue(binary.contains(
        $archive,
        bytesOf('href="index.xhtml" media-type="application/xhtml+xml" properties="mathml"')));
    testing.assertFalse(binary.contains(
        $archive,
        bytesOf('href="guide-syntax.xhtml" media-type="application/xhtml+xml" properties')));
    fs.removeAll($root);
}

# A heading's id is made without its maths, as the site makes it.
func testAHeadingIdLeavesTheMathsOut() {
    def body as string init chapterXhtml("# Sum of " + MATH_INLINE + " terms\n");
    testing.assertContains($body, 'id="sum-of-terms"');
}

# A key cap is drawn as on the site, and the chapter stays well-formed.
func testKeyCapsAreDrawn() {
    def body as string init chapterXhtml(
        "# The <kbd>s</kbd> key\n\n<kbd>&lt;</kbd> `<kbd>x</kbd>` <b>y</b>\n");
    testing.assertContains($body, 'id="the-s-key"');
    testing.assertContains(
        $body,
        "<kbd>&lt;</kbd> <code>&lt;kbd&gt;x&lt;/kbd&gt;</code> &lt;b&gt;");
    testing.assertEqual(xml.tag(xml.decode(document("en", "Keys", $body))), "html");
}

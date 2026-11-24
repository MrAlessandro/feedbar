import Testing
@testable import FeedKit

@Suite struct HTMLTextTests {
    @Test func stripsTagsAndSeparatesBlocks() {
        #expect(HTMLText.plainText("<p>Hello</p><p>World</p>") == "Hello World")
        #expect(HTMLText.plainText("foo<b>bar</b> baz<br/>qux") == "foobar baz qux")
        #expect(HTMLText.plainText("<a href=\"x\" title='a > b'>link</a>") == "link")
        #expect(HTMLText.plainText("<img src=x>") == "")
    }

    @Test func dropsScriptsStylesAndComments() {
        let html = "A<script type=\"text/javascript\">var x = '<p>';</script>B<STYLE>p{}</STYLE>C<!-- note -->D"
        #expect(HTMLText.plainText(html) == "A B CD", "comments render as nothing, like in a browser")
    }

    @Test func keepsLiteralAngleBrackets() {
        #expect(HTMLText.plainText("1 < 2 and 3 > 2") == "1 < 2 and 3 > 2")
    }

    @Test func decodesEntities() {
        #expect(HTMLText.decodeEntities("&amp; &lt; &gt; &quot; &apos; &nbsp;") == "& < > \" ' \u{00A0}")
        #expect(HTMLText.decodeEntities("caf&eacute; &euro;5 &hellip; &Omega;&omega;") == "café €5 … Ωω")
        #expect(HTMLText.decodeEntities("&#8217;&#x2014;&#X41;") == "\u{2019}\u{2014}A")
        #expect(HTMLText.decodeEntities("&#146;&#150;") == "\u{2019}\u{2013}", "0x80–0x9F are Windows-1252")
        #expect(HTMLText.decodeEntities("&#0;&#xD800;&#x110000;") == "\u{FFFD}\u{FFFD}\u{FFFD}")
        #expect(HTMLText.decodeEntities("AT&T &unknown; & &;") == "AT&T &unknown; & &;")
    }

    @Test func decodesAfterStripping() {
        #expect(HTMLText.plainText("&lt;b&gt;literal&lt;/b&gt; text") == "literal text", "double-escaped markup is stripped too")
        #expect(HTMLText.plainText("x &lt; y") == "x < y")
    }

    @Test func collapsesWhitespace() {
        #expect(HTMLText.collapseWhitespace("  a \n\t b\u{00A0}\u{00A0}c  ") == "a b c")
        #expect(HTMLText.collapseWhitespace("") == "")
        #expect(HTMLText.collapseWhitespace("it\u{0092}s\u{0081}") == "it\u{2019}s")
    }

    @Test func truncatesAtWordBoundaries() {
        #expect(HTMLText.truncate("The quick brown fox jumps", maxLength: 12) == "The quick…")
        #expect(HTMLText.truncate("abcdefghijklmnop", maxLength: 5) == "abcd…")
        #expect(HTMLText.truncate("short", maxLength: 10) == "short")
        #expect(HTMLText.truncate("exactly10!", maxLength: 10) == "exactly10!")
        #expect(HTMLText.truncate("Hello, world and more", maxLength: 8) == "Hello…", "trailing punctuation removed")
        let long = String(repeating: "word ", count: 100)
        let truncated = HTMLText.truncate(long, maxLength: 280)
        #expect(truncated.count <= 280)
        #expect(truncated.hasSuffix("word…"))
    }

    @Test func summaryHelper() {
        #expect(HTMLText.summary("<p> </p>") == nil)
        #expect(HTMLText.summary("<p>Hi</p>") == "Hi")
    }
}

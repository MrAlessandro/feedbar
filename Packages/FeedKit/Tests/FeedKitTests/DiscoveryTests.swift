import Foundation
import Testing
@testable import FeedKit

@Suite struct DiscoveryTests {
    let page = URL(string: "https://blog.example.com/posts/hello")!

    private func feeds(_ html: String) -> [DiscoveredFeed] {
        FeedDiscovery.feeds(inHTML: Data(html.utf8), baseURL: page)
    }

    @Test func findsAlternateFeedLinks() {
        let found = feeds("""
        <!DOCTYPE html><html><head>
        <link rel="stylesheet" href="/style.css">
        <link rel="alternate" type="application/rss+xml" title="Posts" href="/feed.xml">
        <LINK REL=Alternate TYPE='application/atom+xml' HREF=atom.xml TITLE='Atom &amp; More'>
        <link rel="alternate" type="application/feed+json" href="https://blog.example.com/feed.json?a=1&amp;b=2"/>
        <link rel="alternate" type="application/json+oembed" href="/oembed">
        <link rel="alternate" type="application/json" href="/wp-json/wp/v2/pages/1">
        <link rel="alternate" type="application/rss+xml" href="javascript:alert(1)">
        <link rel="alternate" type="application/rss+xml" title="Duplicate" href="/feed.xml">
        </head><body></body></html>
        """)
        #expect(found.map(\.url.absoluteString) == [
            "https://blog.example.com/feed.xml",
            "https://blog.example.com/posts/atom.xml",
            "https://blog.example.com/feed.json?a=1&b=2",
        ])
        #expect(found.map(\.title) == ["Posts", "Atom & More", nil])
    }

    @Test func commentFeedsComeLast() {
        let found = feeds("""
        <head>
        <link rel="alternate" type="application/rss+xml" title="Blog » Comments Feed" href="/comments/feed/">
        <link rel="alternate" type="application/rss+xml" title="Blog » Feed" href="/feed/">
        </head>
        """)
        #expect(found.map(\.title) == ["Blog » Feed", "Blog » Comments Feed"])
    }

    @Test func respectsBaseHrefAndIgnoresCommentsScriptsAndTheBody() {
        let found = feeds("""
        <html><head>
        <base href="https://cdn.example.com/site/">
        <!-- <link rel="alternate" type="application/rss+xml" href="/commented.xml"> -->
        <script>var s = '<link rel="alternate" type="application/rss+xml" href="/scripted.xml">';</script>
        <link rel="alternate" type="application/rss+xml" href="feed.xml">
        </head><body>
        <link rel="alternate" type="application/rss+xml" href="/in-body.xml">
        </body></html>
        """)
        #expect(found.map(\.url.absoluteString) == ["https://cdn.example.com/site/feed.xml"])
    }

    @Test func recognizesHTML() {
        #expect(FeedDiscovery.looksLikeHTML(Data(), contentType: "text/html; charset=utf-8"))
        #expect(FeedDiscovery.looksLikeHTML(Data("\n<!DOCTYPE html><html>".utf8), contentType: nil))
        #expect(FeedDiscovery.looksLikeHTML(Data("<HTML lang=en>".utf8), contentType: "application/octet-stream"))
        #expect(!FeedDiscovery.looksLikeHTML(Data("<rss version=\"2.0\">".utf8), contentType: "application/xml"))
    }
}

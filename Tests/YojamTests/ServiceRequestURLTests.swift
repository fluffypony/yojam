import AppKit
import XCTest
@testable import Yojam

final class ServiceRequestURLTests: XCTestCase {
    func testURLObjectsWinOverText() {
        let object = URL(string: "https://example.com/object")!
        let pasteboard = makePasteboard()
        let item = NSPasteboardItem()
        item.setString(object.absoluteString, forType: .URL)
        item.setString("https://example.com/text", forType: .string)
        XCTAssertTrue(pasteboard.writeObjects([item]))
        let urls = ServiceRequestURLExtractor.urls(from: pasteboard)
        XCTAssertEqual(urls, [object])
    }

    func testTextSelectionWithALinkIsRouted() {
        let pasteboard = makePasteboard()
        pasteboard.setString("https://example.com/services-test", forType: .string)
        let urls = ServiceRequestURLExtractor.urls(from: pasteboard)
        XCTAssertEqual(urls.map(\.absoluteString), ["https://example.com/services-test"])
    }

    func testEveryLinkInSelectedTextIsRouted() {
        let urls = ServiceRequestURLExtractor.urls(
            in: "see https://one.example.com and https://two.example.com/path today")
        XCTAssertEqual(
            urls.map(\.absoluteString),
            ["https://one.example.com", "https://two.example.com/path"])
    }

    func testBareHostGetsHTTPS() {
        let urls = ServiceRequestURLExtractor.urls(in: " yoj.am ")
        XCTAssertEqual(urls.count, 1)
        XCTAssertEqual(urls.first?.host, "yoj.am")
        XCTAssertTrue(urls.first?.scheme == "http" || urls.first?.scheme == "https")
    }

    func testPlainWordsProduceNothing() {
        XCTAssertTrue(ServiceRequestURLExtractor.urls(in: "hello world").isEmpty)
        XCTAssertTrue(ServiceRequestURLExtractor.urls(from: makePasteboard()).isEmpty)
    }

    func testSafariContextMenuRoutesTheHyperlinkBehindItsTitle() throws {
        // Captured from Safari's right-click Services request on macOS 26.6.2.
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ServicesMenu/safari-context-link.rtf")
        let pasteboard = makePasteboard()
        pasteboard.setData(try Data(contentsOf: fixture), forType: .rtf)
        pasteboard.setString("Open the test target", forType: .string)

        XCTAssertTrue((pasteboard.readObjects(forClasses: [NSURL.self]) ?? []).isEmpty)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://example.com/yojam-services-target"
        ])
    }

    func testHyperlinkDestinationWinsOverURLInItsLabel() throws {
        let richText = NSAttributedString(
            string: "https://label.example.com", attributes: [
                .link: URL(string: "https://destination.example.com")!
            ])
        let pasteboard = try makePasteboard(richText: richText)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://destination.example.com"
        ])
    }

    func testRichSelectionIncludesHyperlinksAndPlainURLsInOrder() throws {
        let richText = NSMutableAttributedString(string: "See https://first.example.com, then ")
        richText.append(NSAttributedString(string: "文書 📄", attributes: [
            .link: "https://linked.example.com"
        ]))
        richText.append(NSAttributedString(string: " and https://last.example.com"))
        let pasteboard = try makePasteboard(richText: richText)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://first.example.com", "https://linked.example.com", "https://last.example.com"
        ])
    }

    func testFormattedTextWithoutHyperlinksStillDetectsURLs() throws {
        let richText = NSAttributedString(string: "See https://example.com/plain", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 14)
        ])
        XCTAssertEqual(
            ServiceRequestURLExtractor.urls(from: try makePasteboard(richText: richText))
                .map(\.absoluteString),
            ["https://example.com/plain"])
    }

    func testInvalidRTFDoesNotHidePlainText() {
        let pasteboard = makePasteboard()
        pasteboard.setData(Data([0, 1, 2]), forType: .rtf)
        pasteboard.setString("https://example.com/text", forType: .string)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://example.com/text"
        ])
    }

    func testHTMLSelectionIncludesHyperlinksAndPlainURLsInOrder() {
        let pasteboard = makePasteboard()
        pasteboard.setString(
            "See https://first.example.com and <A title=x HREF=\"https://linked.example.com/?a=1&amp;b=2\">"
                + "<b>https://label.example.com</b></A>, <a name=here>then</a> https://last.example.com"
                + "<img src=\"https://image.example.com/x.png\">",
            forType: .html)
        pasteboard.setString("See the page", forType: .string)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://first.example.com", "https://linked.example.com/?a=1&b=2", "https://last.example.com"
        ])
    }

    func testFormattingInsideAnAddressDoesNotCutIt() {
        let pasteboard = makePasteboard()
        pasteboard.setString("<b>https://example.com</b>/report", forType: .html)
        XCTAssertEqual(
            ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString),
            ["https://example.com/report"])
        pasteboard.setString("https://example.com/report", forType: .string)
        XCTAssertEqual(
            ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString),
            ["https://example.com/report"])
    }

    func testFormattingDoesNotCutAnAddressBesideAHyperlink() {
        let pasteboard = makePasteboard()
        pasteboard.setString(
            "<p><b>https://first.example.com</b>/<span>re<i>port</i></span>, "
                + "<a href=\"https://linked.example.com/\">other</a>"
                + "<a href=\"https://next.example.com/\">next</a></p>"
                + "<p>https://second.example.com/a</p><p>done</p>"
                + "<table><tr><td>https://third.example.com/b</td><td>c</td></tr></table>"
                + "<div>https://last.example.com/d<br>e</div>",
            forType: .html)
        pasteboard.setString("The plain text", forType: .string)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://first.example.com/report", "https://linked.example.com/",
            "https://next.example.com/", "https://second.example.com/a",
            "https://third.example.com/b", "https://last.example.com/d"
        ])
    }

    /// Pages lay out lines with `span` too. Browsers copy the computed style.
    func testASpanThatIsABlockEndsAnAddress() {
        let pasteboard = makePasteboard()
        pasteboard.setString(
            "<a href=\"https://linked.example.com/\">other</a>"
                + "<span style=\"color: red; Display:block\">https://one.example.com/a</span>"
                + "<span style=\"display: block\">https://two.example.com/b</span>"
                + "<span style=\"display: inline !important\">https://three.example.com/</span>"
                + "<span style=\"display: contents\">c/</span><span style=\"color: blue\">d</span>",
            forType: .html)
        pasteboard.setString("The plain text", forType: .string)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://linked.example.com/", "https://one.example.com/a",
            "https://two.example.com/b", "https://three.example.com/c/d"
        ])
    }

    func testAWordWithADotIsAnAddressOnlyWhenItIsAllOfTheSelection() throws {
        let page = makePasteboard()
        page.setString(
            "<style>@import url('https://fonts.example.com/a.css');</style><ul>"
                + "<li><a href=\"https://example.com/\">Release</a></li><li>1.4</li><li>etc.</li></ul>"
                + "<p>https://example.com/<!-- -->report</p>",
            forType: .html)
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: page).map(\.absoluteString), [
            "https://example.com/", "https://example.com/report"
        ])

        let richText = NSMutableAttributedString(string: "Release", attributes: [
            .link: URL(string: "https://example.com/")!
        ])
        richText.append(NSAttributedString(string: " 1.4"))
        XCTAssertEqual(
            ServiceRequestURLExtractor.urls(from: try makePasteboard(richText: richText))
                .map(\.absoluteString),
            ["https://example.com/"])

        XCTAssertTrue(ServiceRequestURLExtractor.urls(in: "1.4\netc.").isEmpty)
        for host in [try makePasteboard(richText: NSAttributedString(string: "intranet.local")),
                     makePasteboard()] {
            if host.string(forType: .rtf) == nil {
                host.setString("<b>intranet.local</b>", forType: .html)
            }
            XCTAssertEqual(ServiceRequestURLExtractor.urls(from: host).map(\.absoluteString), [
                "https://intranet.local"
            ])
        }
    }

    func testOnlyASelectionWithoutLinkInformationIsBareText() {
        let bare = makePasteboard()
        bare.setString("Read the report", forType: .string)
        XCTAssertEqual(ServiceRequestURLExtractor.bareText(from: bare), "Read the report")

        let linked = makePasteboard()
        linked.setString("<a href=\"https://example.com\">Read</a>", forType: .html)
        linked.setString("Read", forType: .string)
        XCTAssertNil(ServiceRequestURLExtractor.bareText(from: linked))
        XCTAssertNil(ServiceRequestURLExtractor.bareText(from: makePasteboard()))
    }

    func testEveryPasteboardItemIsRead() {
        let pasteboard = makePasteboard()
        let items = ["https://first.example.com", "https://second.example.com"].map { text in
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            return item
        }
        XCTAssertTrue(pasteboard.writeObjects(items))
        XCTAssertEqual(ServiceRequestURLExtractor.urls(from: pasteboard).map(\.absoluteString), [
            "https://first.example.com", "https://second.example.com"
        ])
    }

    private func makePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        let name = pasteboard.name.rawValue
        addTeardownBlock { NSPasteboard(name: .init(name)).releaseGlobally() }
        return pasteboard
    }

    private func makePasteboard(richText: NSAttributedString) throws -> NSPasteboard {
        let pasteboard = makePasteboard()
        let data = try XCTUnwrap(richText.rtf(
            from: NSRange(location: 0, length: richText.length), documentAttributes: [:]))
        pasteboard.setData(data, forType: .rtf)
        pasteboard.setString(richText.string, forType: .string)
        return pasteboard
    }
}

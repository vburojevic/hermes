import Foundation
import Testing
@testable import HermesKit

/// Pages in a reply (`docs/chat.md` §3b): a `::preview{file="…"}` line becomes a page card, shown
/// once the person says yes for the chat.
@Suite("Preview directives")
struct PreviewDirectiveTests {
    private static let page = #"::preview{file="site/planner.html"}"#

    // MARK: - The directive

    @Test func readsFileOrPathAndATitle() {
        #expect(PreviewDirective.parse(Self.page) == PreviewDirective(file: "site/planner.html"))
        #expect(PreviewDirective.parse(#"  ::preview{path='/srv/app/index.htm' title="Plan"}"#)
            == PreviewDirective(file: "/srv/app/index.htm", title: "Plan"))
        #expect(PreviewDirective.parse(#"::preview{file="a.html" path="b.html"}"#)?.file == "a.html")
        #expect(PreviewDirective.parse(#"::preview{file="~/site/A.XHTML" title="  "}"#) == PreviewDirective(file: "~/site/A.XHTML"))
    }

    @Test func onlyAWholeLineNamingAPage() {
        #expect(PreviewDirective.parse(#"See ::preview{file="a.html"}"#) == nil)
        #expect(PreviewDirective.parse(#"::preview{file="a.html"} ::preview{file="b.html"}"#) == nil)
        #expect(PreviewDirective.parse("::preview") == nil)
        #expect(PreviewDirective.parse(#"::preview{title="Plan"}"#) == nil)
        #expect(PreviewDirective.parse(#"::Preview{file="a.html"}"#) == nil)
        #expect(PreviewDirective.parse(#"::widget{file="a.html"}"#) == nil)
    }

    @Test func aPageIsHTMLThatStepsNowhere() {
        for bad in ["notes.md", "script.js", "../secret.html", "site/../../x.html", "./.hidden/a.html", ".env.html",
                    "https://example.com/a.html", "file:///etc/a.html", "//host/a.html", "a\\b.html", "a\u{0}.html", "html", ".html"] {
            #expect(PreviewDirective.parse(#"::preview{file="\#(bad)"}"#) == nil, "\(bad)")
        }
        #expect(PreviewDirective.parse(#"::preview{file="./site/a.html"}"#)?.file == "./site/a.html")
        let long = String(repeating: "a", count: 1100) + ".html"
        #expect(PreviewDirective.parse(#"::preview{file="\#(long)"}"#) == nil)
    }

    @Test func aRelativePageIsInTheChatsFolder() {
        let page = PreviewDirective(file: "./site/planner.html")
        #expect(page.path(in: "/srv/project/") == "/srv/project/site/planner.html")
        #expect(page.path(in: "~/project") == "~/project/site/planner.html")
        #expect(page.path(in: nil) == nil)
        #expect(page.path(in: "relative") == nil)
        #expect(PreviewDirective(file: "/srv/a.html").path(in: nil) == "/srv/a.html")
        #expect(PreviewDirective(file: "~/a.html").path(in: "/srv") == "~/a.html")
    }

    @Test func titleAndLine() {
        #expect(PreviewDirective(file: "site/planner.html").displayTitle == "planner.html")
        #expect(PreviewDirective(file: "a.html", title: "Plan").displayTitle == "Plan")
        let page = PreviewDirective(file: "a.html", title: #"Say "hi""#)
        #expect(page.line == #"::preview{file="a.html" title="Say 'hi'"}"#)
        #expect(PreviewDirective.parse(page.line) == PreviewDirective(file: "a.html", title: "Say 'hi'"))
    }

    // MARK: - In a reply

    @Test func aPageLineSplitsTheReply() {
        let text = "Here's the planner.\n\n\(Self.page)\n\nWant changes?"
        #expect(ReplySplitter.split(text) == [
            .markdown("Here's the planner."), .preview(PreviewDirective(file: "site/planner.html")), .markdown("Want changes?"),
        ])
    }

    @Test func theSamePageTwiceShowsOnceAndATooManyStaysWords() {
        let text = "\(Self.page)\n\(Self.page)\n::preview{file=\"b.html\"}\n::preview{file=\"c.html\" title=\"Third\"}"
        #expect(ReplySplitter.split(text) == [
            .preview(PreviewDirective(file: "site/planner.html")), .preview(PreviewDirective(file: "b.html")), .markdown("Third"),
        ])
    }

    @Test func staysTextInCode() {
        let text = "```\n\(Self.page)\n```"
        #expect(ReplySplitter.split(text) == [.markdown(text)])
    }

    @Test func heldBackWhileItStreams() {
        #expect(ReplySplitter.split("Here it is\n::prev", streaming: true) == [.markdown("Here it is")])
        #expect(ReplySplitter.split("Here it is\n::preview{file=\"a.ht", streaming: true) == [.markdown("Here it is")])
        #expect(ReplySplitter.split("Here it is\n::preview{file=\"a.ht") == [.markdown("Here it is\n::preview{file=\"a.ht")])
    }

    @Test func copiesReadThePathAndPreviewsLeaveItOut() {
        let text = "Here's the planner.\n\n\(Self.page)"
        #expect(ReplySplitter.readableText(text) == "Here's the planner.\n\nsite/planner.html")
        #expect(WidgetPrivacy.previewText(text) == "Here's the planner.")
        #expect(!WidgetPrivacy.hasWidgets(Self.page))
        #expect(WidgetPrivacy.hasPages(Self.page))
        #expect(!WidgetPrivacy.hasPages("```\n\(Self.page)\n```"))
        #expect(SpokenWidgets.words(of: text, inlineWidgets: false, stored: { _ in nil }).text == "Here's the planner.")
    }

    @Test func aReplyThatIsOnlyAPageSaysSo() {
        let turn = AssistantTurn(id: "a", answer: Self.page)
        #expect(turn.previewText == "Sent a page")
    }

    // MARK: - Consent

    @Test func consentIsPerChatAndRemembered() throws {
        var consent = PreviewConsent()
        #expect(!consent.allows("chat-1"))
        consent.allow("chat-1")
        consent.allow("")
        #expect(consent.allows("chat-1"))
        #expect(!consent.allows("chat-2"))
        #expect(!consent.allows(""))
        let decoded = try JSONDecoder().decode(PreviewConsent.self, from: JSONEncoder().encode(consent))
        #expect(decoded.allows("chat-1"))
        consent.forget("chat-1")
        #expect(!consent.allows("chat-1"))
    }

    @Test func consentKeepsTheNewestChats() {
        var consent = PreviewConsent()
        for index in 0..<(PreviewConsent.limit + 5) { consent.allow("chat-\(index)") }
        consent.allow("chat-5") // asked again: now the newest
        consent.allow("extra")
        #expect(!consent.allows("chat-0"))
        #expect(consent.allows("chat-5"))
        #expect(consent.allows("extra"))
        #expect(consent.allows("chat-\(PreviewConsent.limit + 4)"))
        consent.forgetAll()
        #expect(!consent.allows("extra"))
    }

    // MARK: - Drafts

    @Test func aPageDraftIsPlainWords() {
        #expect(PageDraft.clean("  Book the 9:40 train\n") == "Book the 9:40 train")
        #expect(PageDraft.clean("two\nlines") == "two\nlines")
        #expect(PageDraft.clean("rm\u{202E}fdp.exe\u{0007}") == "rmfdp.exe")
        #expect(PageDraft.clean("\u{200B} \n") == nil)
        #expect(PageDraft.clean(String(repeating: "a", count: 5000))?.count == PageDraft.maxLength)
    }
}

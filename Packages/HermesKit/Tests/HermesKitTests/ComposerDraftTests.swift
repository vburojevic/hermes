import Foundation
import Testing
@testable import HermesKit

/// What the composer holds is set aside whole while a queued message is edited in the field, and
/// comes back whole when the edit is saved or cancelled (`docs/follow-ups.md` §4b).
@Suite("The composer's draft, set aside and back")
struct ComposerDraftTests {
    private typealias Draft = ComposerDraft<String, String>

    private let quote = QuotedReply.Draft([.init(author: "Hermes", quote: "Ship it on Friday", rowID: "m1")])

    @Test func everythingInTheComposerComesBack() {
        let draft = Draft(
            text: "ask @writer about this", references: [MessageReference(kind: .bot, value: "writer", location: 4)],
            quotes: quote, images: ["photo 1", "photo 2"], files: ["notes.pdf"], skills: ["research", "humanizer"]
        )
        #expect(draft.setAside?.restored(beside: QuotedReply.Draft()) == draft)
    }

    @Test(arguments: [
        Draft(images: ["photo"]),
        Draft(files: ["notes.pdf"]),
        Draft(skills: ["research"]),
        Draft(command: "goal"),
        Draft(images: ["photo"], files: ["notes.pdf"], skills: ["research"]),
        Draft(text: "words", images: ["photo"], files: ["notes.pdf"], skills: ["research"]),
        Draft(text: "words"),
        Draft(command: "goal", quotes: QuotedReply.Draft([.init(author: "Hermes", quote: "Friday", rowID: "m1")])),
    ])
    func anyOneThingIsEnoughToSetAside(_ draft: ComposerDraft<String, String>) {
        #expect(!draft.isEmpty)
        #expect(draft.setAside?.restored(beside: QuotedReply.Draft()) == draft)
    }

    @Test func anEmptyComposerSetsNothingAside() {
        #expect(Draft().setAside == nil)
        #expect(Draft(text: " \n ").setAside == nil)
    }

    /// Edit one row, then another, then cancel: the first edit's content never joins the draft.
    @Test func editingASecondRowKeepsTheDraftAsItWas() {
        let draft = Draft(text: "mine", images: ["mine.jpg"], files: ["mine.pdf"], skills: ["mine"])
        var composer = draft
        for row in ["first", "second"] {
            let aside = composer.setAside
            composer = Draft(text: row, images: ["\(row).jpg"], files: ["\(row).pdf"], skills: [row])
            composer = aside?.restored(beside: QuotedReply.Draft()) ?? Draft()
        }
        #expect(composer == draft)
    }

    @Test func quotesLeftInTheBarStayFirstAndNeverDouble() {
        let left = QuotedReply.Draft([.init(author: "You", quote: "Which day?", rowID: "m0")])
        let back = Draft(quotes: quote, images: ["photo"]).restored(beside: left)
        #expect(back.quotes.passages.map(\.quote) == ["Which day?", "Ship it on Friday"])
        #expect(back.images == ["photo"])
        #expect(Draft(quotes: quote).restored(beside: quote).quotes == quote)
    }

    @Test func aReferenceWhoseWordsAreGoneStaysOut() {
        let draft = Draft(text: "hello", references: [MessageReference(kind: .bot, value: "writer", location: 0)], images: ["photo"])
        let back = draft.restored(beside: QuotedReply.Draft())
        #expect(back.references.isEmpty)
        #expect(back.images == ["photo"])
    }
}

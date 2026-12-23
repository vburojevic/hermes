import Foundation

/// Everything the composer holds for the next message, as one value: set aside whole while a
/// queued message is edited in the field, and brought back whole when the edit ends
/// (`docs/follow-ups.md` §4b).
public struct ComposerDraft<Image, File> {
    public var text: String
    /// Bots and gateway files in `text`, where their plain form sits in it.
    public var references: [MessageReference]
    /// A command waiting for its argument, which is `text`.
    public var command: String?
    public var quotes: QuotedReply.Draft
    public var images: [Image]
    public var files: [File]
    public var skills: [String]

    public init(text: String = "", references: [MessageReference] = [], command: String? = nil,
                quotes: QuotedReply.Draft = QuotedReply.Draft(), images: [Image] = [], files: [File] = [],
                skills: [String] = []) {
        self.text = text
        self.references = references
        self.command = command
        self.quotes = quotes
        self.images = images
        self.files = files
        self.skills = skills
    }

    /// Nothing a person would miss: blank text alone doesn't count.
    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && command == nil && quotes.isEmpty
            && images.isEmpty && files.isEmpty && skills.isEmpty
    }

    /// What to keep while something else is in the field; nil when there is nothing to keep.
    public var setAside: ComposerDraft? { isEmpty ? nil : self }

    /// The draft as it comes back. Quotes still in the bar stay first: an edited message sent
    /// without words of its own leaves its quotes there.
    public func restored(beside quotesInBar: QuotedReply.Draft) -> ComposerDraft {
        var back = self
        back.references = MessageParts.valid(references, in: text)
        back.quotes = quotesInBar.merging(quotes)
        return back
    }
}

extension ComposerDraft: Equatable where Image: Equatable, File: Equatable {}
extension ComposerDraft: Sendable where Image: Sendable, File: Sendable {}

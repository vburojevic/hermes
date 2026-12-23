import Foundation

/// Which chat rows belong to a call that ended (`callSummary`, `docs/voice.md` §4.3): its
/// messages and replies fold into one card, which sits where the last of them was. A call that
/// sent nothing to the chat has its card where it happened.
public enum CallFolding {
    public struct Span: Sendable, Hashable {
        public var id: UUID
        public var start: Date
        public var end: Date
        /// The call left no messages in the chat, and its card still belongs there.
        public var standsAlone: Bool

        public init(id: UUID, start: Date, end: Date, standsAlone: Bool = false) {
            self.id = id
            self.start = start
            self.end = end
            self.standsAlone = standsAlone
        }
    }

    public struct Folds: Sendable, Equatable {
        /// Row id → the call it belongs to.
        public var rows: [String: UUID] = [:]
        /// The calls whose cards go after this row, oldest first.
        public var cardsAfter: [String: [UUID]] = [:]
        /// The calls from before the chat's first row.
        public var cardsFirst: [UUID] = []
    }

    /// Messages and replies inside a call's time (2 s of slack before it starts, as the first
    /// words are sent as it opens). Notices and commands stay where they are, and so does what the
    /// call's transcript leaves out (`CallTranscript.outsiders`), or nothing would show it.
    ///
    /// `items` can be a window on the chat, `previous` the row before it. A card without rows only
    /// shows when its place is inside it, so a call from further up never turns up at the window's
    /// edge.
    public static func folds(_ items: [TranscriptItem], after previous: TranscriptItem? = nil, spans: [Span],
                             reachesStart: Bool = true, reachesEnd: Bool = true) -> Folds {
        var folds = Folds()
        guard !spans.isEmpty else { return folds }
        let times = items.map(time)
        let outsiders = CallTranscript.outsiders(in: items, after: previous)
        for (item, at) in zip(items, times) where !outsiders.contains(item.id) {
            guard let at, let span = spans.first(where: { at >= $0.start.addingTimeInterval(-2) && at <= $0.end }) else { continue }
            folds.rows[item.id] = span.id
        }
        for span in spans.sorted(by: { $0.start < $1.start }) {
            if let last = items.last(where: { folds.rows[$0.id] == span.id }) {
                folds.cardsAfter[last.id, default: []].append(span.id)
            } else if span.standsAlone {
                // A row without a time belongs with the one before it.
                let next = times.firstIndex { $0.map { $0 > span.end } ?? false } ?? items.count
                if next == 0 {
                    if reachesStart { folds.cardsFirst.append(span.id) }
                } else if next < items.count || reachesEnd {
                    folds.cardsAfter[items[next - 1].id, default: []].append(span.id)
                }
            }
        }
        return folds
    }

    private static func time(_ item: TranscriptItem) -> Date? {
        switch item {
        case .user(let entry): entry.timestamp
        case .assistant(let turn): turn.startedAt
        default: nil
        }
    }
}

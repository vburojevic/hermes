import Foundation

/// Where a pinned widget sits in its chat (`docs/widgets.md` §4.1): the reply that shows it, found
/// in the rows the chat has loaded, never by asking the gateway again.
public enum PinnedWidgetSource {
    public struct Location: Hashable, Sendable {
        /// The reply's row id.
        public var turnID: String
        /// The reply's place among the chat's replies, from 1: "Turn 4".
        public var ordinal: Int

        public init(turnID: String, ordinal: Int) {
            self.turnID = turnID
            self.ordinal = ordinal
        }

        public var label: String { PinnedWidgetSource.label(ordinal: ordinal) }
    }

    /// The reply that shows a widget: its answer or what it said between steps. The newest one
    /// wins when a widget shows twice, as the chat draws the card there.
    public static func locate(widgetID: String, in items: [TranscriptItem]) -> Location? {
        var ordinal = 0
        var found: Location?
        for item in items {
            guard case .assistant(let turn) = item else { continue }
            ordinal += 1
            if WidgetChatFacts.widgetIDs(in: turn).contains(widgetID) {
                found = Location(turnID: turn.id, ordinal: ordinal)
            }
        }
        return found
    }

    /// The ids of every reply in the chat, for `PinnedWidgetRef.validateSourceReturn`.
    public static func turnIDs(in items: [TranscriptItem]) -> Set<String> {
        Set(items.compactMap { item in
            if case .assistant(let turn) = item { turn.id } else { nil }
        })
    }

    public static func label(ordinal: Int) -> String {
        String(localized: "Turn \(ordinal)")
    }

    /// The reply a pin returns to: the one it was pinned from while that still shows the widget,
    /// else the reply that shows it now.
    public static func locate(_ ref: PinnedWidgetRef, in items: [TranscriptItem]) -> Location? {
        var ordinal = 0
        for item in items {
            guard case .assistant(let turn) = item else { continue }
            ordinal += 1
            if turn.id == ref.turnID, WidgetChatFacts.widgetIDs(in: turn).contains(ref.widgetID) {
                return Location(turnID: turn.id, ordinal: ordinal)
            }
        }
        return locate(widgetID: ref.widgetID, in: items)
    }

    /// The pin as the chat shows it now: a reply that was still running when it was pinned has
    /// since been stored under its own row id, so the pin follows the widget to that row.
    public static func anchored(_ ref: PinnedWidgetRef, in items: [TranscriptItem]) -> PinnedWidgetRef {
        guard let location = locate(ref, in: items), location.turnID != ref.turnID else { return ref }
        var anchored = ref
        anchored.turnID = location.turnID
        return anchored
    }
}

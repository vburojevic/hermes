import Foundation

/// What a chat row draws around its words (`chatRow`, `docs/inbox.md` §2): the hairline under it
/// and the rail of a running turn.
public enum InboxRowChrome {
    /// Whether a row ends in its hairline. A list draws none after its last row, and none on
    /// either side of the lit row, whose wash already parts it from its neighbors.
    /// - Parameters:
    ///   - isLit: this row shows as selected (iPhone's list shows no selection).
    ///   - rowBelowIsLit: the row under it shows as selected.
    ///   - isLast: no row of the list follows it.
    public static func showsSeparator(isLit: Bool, rowBelowIsLit: Bool, isLast: Bool) -> Bool {
        !isLit && !rowBelowIsLit && !isLast
    }

    /// Each row with the key of the row under it, nil for the last, so a row can tell whether the
    /// row below is lit without the whole list reading the selection.
    public static func rowsBelow<Rows: Collection>(
        _ rows: Rows, key: (Rows.Element) -> String
    ) -> [(row: Rows.Element, below: String?)] {
        let below = rows.dropFirst().map { Optional(key($0)) } + [nil]
        return zip(rows, below).map { (row: $0, below: $1) }
    }

    /// The rail marks a chat Hermes is working on: the rows whose line shimmers. Never one that
    /// waits for the person (that row is orange), for the gateway (nothing works on it yet) or
    /// that stopped.
    public static func showsRail(for line: ActivityLine?) -> Bool {
        line?.shimmers ?? false
    }
}

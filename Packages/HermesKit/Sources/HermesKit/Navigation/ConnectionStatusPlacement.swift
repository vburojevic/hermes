import Foundation

/// Where iPhone's chat list shows the connection status (`docs/design-to-swiftui.md` §6). The
/// system draws the navigation subtitle on one line and cuts it off at the accessibility text
/// sizes, so from AX1 up the status is the list's first row instead, where it wraps.
public enum ConnectionStatusPlacement: Equatable, Sendable {
    /// The subtitle under the large title.
    case subtitle
    /// The list's first row, above the Chats / Bots switch (or Tasks without Bot Mode).
    case row
    /// Neither: the row hides while a search has text in it, as the rows around it do.
    case hidden

    public init(isAccessibilitySize: Bool, isSearching: Bool) {
        if !isAccessibilitySize {
            self = .subtitle
        } else {
            self = isSearching ? .hidden : .row
        }
    }

    /// Whether the subtitle carries the status. At the accessibility sizes it stays empty, searching
    /// or not, so the status never shows cut off.
    public var showsSubtitle: Bool { self == .subtitle }

    /// Whether the list leads with the status row.
    public var showsRow: Bool { self == .row }
}

/// Where the iPad and iPhone Duo sidebar shows its footer, the connection line and Settings
/// (`docs/inbox.md` §6). At the accessibility text sizes the wrapped line and the gear under it
/// grow taller than a short sidebar can spare: on the Duo's unfolded display the pinned header and
/// footer took 654 of its 669 points and the list showed through the footer. So from AX1 up the
/// footer is the list's last row, as the connection line on iPhone becomes a row there; below AX1
/// it stays pinned under the list. The Mac has no accessibility text sizes, so it always pins.
public enum SidebarFooterPlacement: Equatable, Sendable {
    /// Pinned under the list, which scrolls beneath it.
    case pinned
    /// The list's last row, scrolling with it.
    case lastRow

    public init(isAccessibilitySize: Bool) {
        self = isAccessibilitySize ? .lastRow : .pinned
    }

    /// Whether the sidebar's states (can't reach, connecting, no chats, caught up) are list rows
    /// above the footer rather than drawn over the list. Centered over the list, they are placed
    /// below rows of the default height; from AX1 up the rows grow taller, so a state covered
    /// them, and the footer row under the rows sat beneath it too.
    public var showsStatesInList: Bool { self == .lastRow }
}

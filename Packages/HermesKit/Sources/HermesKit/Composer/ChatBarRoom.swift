import Foundation

/// How a chat's bottom bar shares the height between the top bar and the keyboard (`docs/composer.md`
/// §1). The composer comes first, always whole; then one row of what stands above it (an error, a
/// goal, the mini player, the Inspector's pill), the rest scrolling; the chat keeps what is left.
public enum ChatBarRoom {
    /// How much height there is, for the parts that have a shorter form.
    public enum Level: Sendable, Equatable {
        /// Every part at its full size.
        case full
        /// A phone with the keyboard up: the queue and an error take one row each.
        case tight
        /// A turned phone with the keyboard up: little more than the composer itself fits.
        case cramped
    }

    static let tight: CGFloat = 480
    /// At the accessibility text sizes every row is about a third taller.
    static let tightAtAccessibilitySizes: CGFloat = 640
    static let cramped: CGFloat = 200
    /// What the composer with a one-row queue, one row above it and the chat's lines take together.
    /// Under this the cards pill gives up its place while someone types.
    static let withCardsPill: CGFloat = 320
    /// At the accessibility text sizes the pill is a bar of its own, about 60 pt high.
    static let withCardsPillAtAccessibilitySizes: CGFloat = 400

    /// About three lines of the chat, kept above the bar while something in the bar can still give.
    public static let transcript: CGFloat = 88
    /// The least the parts above the composer take before they scroll: one row.
    public static let row: CGFloat = 60
    /// The queue's rows, opened in a bar without the room for them, take no more than three.
    public static let openQueue: CGFloat = 144
    /// One queued message, whole.
    static let queuedMessage: CGFloat = 44
    static let capStep: CGFloat = 20

    /// - Parameters:
    ///   - ceiling: the top bar's bottom edge in the window's coordinates, `nil` until measured.
    ///   - bottom: the bar's bottom edge, at the top of the keyboard, in the same coordinates.
    public static func level(ceiling: CGFloat?, bottom: CGFloat?, accessibilitySize: Bool) -> Level {
        guard let ceiling, let bottom, bottom > ceiling else { return .full }
        let room = bottom - ceiling
        if room < cramped { return .cramped }
        return room < (accessibilitySize ? tightAtAccessibilitySizes : tight) ? .tight : .full
    }

    /// Whether the Bot's cards pill keeps its place under the toolbar while someone types.
    ///
    /// - Parameter top: the upper edge of the top bar's own rows, which is the same with the pill
    ///   and without it. Measured below the pill, hiding it would make the room that shows it again.
    public static func fitsCardsPill(top: CGFloat?, bottom: CGFloat?, accessibilitySize: Bool) -> Bool {
        guard let top, let bottom, bottom > top else { return true }
        return bottom - top >= (accessibilitySize ? withCardsPillAtAccessibilitySizes : withCardsPill)
    }

    /// The most a short bar takes, so the chat keeps its few lines; `nil` where there is height for
    /// everything. In steps, so a keyboard moving under a finger seldom lays the bar out again.
    public static func cap(ceiling: CGFloat?, bottom: CGFloat?, level: Level) -> CGFloat? {
        guard level != .full, let ceiling, let bottom else { return nil }
        return max(0, ((bottom - ceiling - transcript) / capStep).rounded(.down) * capStep)
    }

    /// The height the composer is offered: all the bar has but a row for the parts above it, less
    /// when they are shorter. A long draft scrolls in what's left; a composer that can't get that
    /// small takes what it needs.
    ///
    /// SwiftUI lays a bar out again in the height it answered with, so this and `partsHeight` give
    /// the same bar when `offered` is the bar's own height. What the chat keeps is in `cap` for
    /// that reason: taken off `offered`, it would shrink the bar a second time.
    public static func composerOffer(_ offered: CGFloat?, parts ideal: CGFloat?, cap: CGFloat?, spacing: CGFloat) -> CGFloat? {
        let offered = min(offered ?? .infinity, cap ?? .infinity)
        guard offered.isFinite else { return nil }
        guard let ideal, ideal > 0 else { return max(0, offered) }
        return max(0, offered - min(row, ideal) - spacing)
    }

    /// The height of the parts above the composer: their own while the bar stays under `cap`, down
    /// to one row after that, and never what would push the composer out of `offered`.
    public static func partsHeight(ideal: CGFloat, composer: CGFloat, offered: CGFloat?, cap: CGFloat?, spacing: CGFloat) -> CGFloat {
        let left = max(0, (offered ?? .infinity) - composer - spacing)
        return min(ideal, left, max(row, (cap ?? .infinity) - composer - spacing))
    }

    /// The bar's own height: the parts, the gap under them and the composer. Parts squeezed out
    /// take their gap with them, so the bar is never taller than offered while the composer fits.
    public static func barHeight(composer: CGFloat, parts: CGFloat?, spacing: CGFloat) -> CGFloat {
        guard let parts, parts > 0 else { return composer }
        return composer + spacing + parts
    }

    /// The height of the queue's rows opened in a tight bar: their own up to `openQueue`, less
    /// where the bar has less, never under one message.
    public static func openQueueHeight(ideal: CGFloat, offered: CGFloat?) -> CGFloat {
        min(ideal, openQueue, max(queuedMessage, offered ?? .infinity))
    }

    /// The field's height: its text, up to its own cap or what the bar has for it, never under a
    /// line. Longer text scrolls.
    public static func fieldHeight(text: CGFloat, line: CGFloat, cap: CGFloat, offered: CGFloat?) -> CGFloat {
        max(line, min(text, cap, offered ?? .infinity))
    }
}

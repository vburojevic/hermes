import SwiftUI

// The iPhone Duo's vertical bar (`docs/design-to-swiftui.md` §6): on the outer display a detail
// column's bar, and a sheet's, runs down the side. It shows only items with a title and a symbol,
// in this order: Back or Cancel, the pinned item, then the rest. Everything here is iOS 27 only;
// before that, and on the Mac, each helper leaves the item as it was.

/// A text button's title in a bar: the word in a horizontal bar, as on iPhone, iPad and Mac today,
/// and the word with its symbol in the vertical bar. VoiceOver reads the word in both.
struct BarItemLabel: View {
    private let title: LocalizedStringKey
    private let systemImage: String

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            VerticalBarItemLabel(title: title, systemImage: systemImage)
        } else {
            Text(title)
        }
        #else
        Text(title)
        #endif
    }
}

#if os(iOS)
@available(iOS 27.1, *)
private struct VerticalBarItemLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    @Environment(\.toolbarVerticalEdge) private var verticalEdge

    var body: some View {
        Group {
            if verticalEdge == nil {
                Label(title, systemImage: systemImage).labelStyle(.titleOnly)
            } else {
                Label(title, systemImage: systemImage)
            }
        }
        // The edge goes nil for a moment while the bar changes sides; the label never animates.
        .transaction { $0.animation = nil }
    }
}

@available(iOS 27.1, *)
private struct VerticalBarReader: View {
    @Binding var isVertical: Bool
    @Environment(\.toolbarVerticalEdge) private var verticalEdge

    var body: some View {
        Color.clear
            .onChange(of: verticalEdge != nil, initial: true) { _, vertical in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { isVertical = vertical }
            }
    }
}
#endif

extension ToolbarItemPlacement {
    /// The bar's one pinned action: trailing in a horizontal bar, as `.primaryAction` puts it, and
    /// right under Back in the vertical bar, where it never moves into More.
    static var pinnedAction: ToolbarItemPlacement {
        #if os(iOS)
        if #available(iOS 27.0, *) { return .topBarPinnedTrailing }
        #endif
        return .primaryAction
    }
}

extension ToolbarContent {
    /// An item the design keeps in the bar when it runs short; the rest move into More from the
    /// bottom up.
    @ToolbarContentBuilder
    func keptInBar() -> some ToolbarContent {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            visibilityPriority(.high)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension View {
    /// Keeps `isVertical` set to whether this view's bar runs down the side, for a bar that offers
    /// more there. The change never animates: the edge goes nil for a moment while the bar moves.
    @ViewBuilder
    func readsVerticalBar(_ isVertical: Binding<Bool>) -> some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            background { VerticalBarReader(isVertical: isVertical) }
        } else {
            self
        }
        #else
        self
        #endif
    }

    #if os(iOS)
    /// A full-screen cover's content in a system container (`docs/design-to-swiftui.md` §5): on
    /// the iPhone Duo a cover's background runs under the side bar while its controls stay in the
    /// safe area, and only content inside a navigation container gets the side bar's insets. The
    /// stack draws no bar and no background of its own; the content paints its background
    /// full-bleed.
    func coverContainer() -> some View {
        NavigationStack {
            toolbarVisibility(.hidden, for: .navigationBar)
                .containerBackground(.clear, for: .navigation)
        }
    }
    #endif

    /// The top bar never shrinks away while the content scrolls (`docs/design-to-swiftui.md` §6).
    /// iOS 27 minimizes it on its own, and reads a chat opening at its newest message as a scroll
    /// down, so the title could be gone before the person touched anything, and back only after
    /// they scrolled up.
    @ViewBuilder
    func keepsTopBarShown() -> some View {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// A sheet whose only button closes it keeps its own horizontal bar on the outer display
    /// (`docs/iphone-duo-design.md` §2, call 7).
    @ViewBuilder
    func keepsHorizontalBar() -> some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            toolbarVerticalBehavior(.disabled)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

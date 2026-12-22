import HermesKit
import SwiftUI

/// The composer and what stands above it, in the height between the top bar and the keyboard
/// (`docs/composer.md` §1, `ChatBarRoom`). The last view is the composer: it is measured first and
/// always whole at the bottom. The view above it, when there is one, takes what the chat can
/// spare and scrolls past that, so the bar never grows over the top bar or behind the keyboard.
struct ChatBarStack<Content: View>: View {
    @ViewBuilder var content: Content

    @Environment(\.bottomBarCap) private var cap

    var body: some View {
        ChatBarLayout(cap: cap) { content }
    }
}

private nonisolated struct ChatBarLayout: Layout {
    let cap: CGFloat?
    var spacing: CGFloat = 10

    private func heights(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (parts: CGFloat?, composer: CGSize) {
        guard let composer = subviews.last else { return (nil, .zero) }
        let parts = subviews.count > 1 ? subviews.first : nil
        let ideal = parts?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height
        let offer = ChatBarRoom.composerOffer(proposal.height, parts: ideal, cap: cap, spacing: spacing)
        let size = composer.sizeThatFits(ProposedViewSize(width: proposal.width, height: offer))
        guard let ideal else { return (nil, size) }
        return (ChatBarRoom.partsHeight(ideal: ideal, composer: size.height, offered: proposal.height, cap: cap, spacing: spacing), size)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (parts, composer) = heights(proposal, subviews)
        return CGSize(width: proposal.width ?? composer.width, height: ChatBarRoom.barHeight(composer: composer.height, parts: parts, spacing: spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (parts, composer) = heights(ProposedViewSize(width: bounds.width, height: proposal.height), subviews)
        if let parts {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: parts))
        }
        subviews.last?.place(
            at: CGPoint(x: bounds.midX, y: bounds.maxY),
            anchor: .bottom,
            proposal: ProposedViewSize(width: bounds.width, height: composer.height)
        )
    }
}

/// What stands above the composer (an error, a goal, the mini player, the Inspector's pill), as
/// tall as it is while it fits and scrolling when `ChatBarStack` gives it less. Its glass has its
/// own container inside the scroll view, as the request dock's does: a container draws its glass
/// above any clip.
struct ChatBarParts<Content: View>: View {
    @ViewBuilder var content: Content

    @State private var overflows = false

    var body: some View {
        ScrollView(.vertical) {
            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) { content }
                    .frame(maxWidth: .infinity)
            }
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.containerSize.height + 1 } action: { overflows = $1 }
        .scrollDisabled(!overflows)
        .scrollClipDisabled(!overflows)
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectHidden()
    }
}

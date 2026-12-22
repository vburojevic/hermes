#if os(iOS)
import HermesKit
import SwiftUI
import UIKit

/// The Review Desk: the iPad's Inspector beside the chat, with column presets, the reply it shows
/// the changes of, full screen and its keyboard commands (`docs/inspector.md` §1a). The iPhone
/// Duo's inner screen and the Mac keep the plain column.
enum ReviewDesk {
    static var isAvailable: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The reply whose changes the Changed Files tab shows, while that tab is the one on show.
    static func anchor(
        for inspector: InspectorModel,
        in conversation: ConversationModel
    ) -> ReviewDeskState.SourceTurnAnchor? {
        guard inspector.selected?.kind == .turnChanges,
              let key = inspector.changesTurn ?? conversation.latestChangesKey
        else { return nil }
        return .changes(key, in: conversation.rows, countsFromStart: !conversation.hasEarlierMessages)
    }
}

extension ReviewDeskState {
    /// Reduce Motion and Low Power Mode snap at once; otherwise the app's usual spring.
    var animation: Animation? { transitionStyle == .instant ? nil : Theme.snappy }
}

/// `reviewDeskColumnControls`: the three width presets as pills, never a drag, and the keyboard
/// commands that work here. At the accessibility sizes they stack, full width.
struct ReviewDeskColumnControls: View {
    let selected: ReviewDeskState.ColumnPreset
    let hints: String
    let stacks: Bool
    let isInstant: Bool
    let select: (ReviewDeskState.ColumnPreset) -> Void

    var body: some View {
        let layout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            let pills = stacks
                ? AnyLayout(VStackLayout(spacing: 6))
                : AnyLayout(HStackLayout(spacing: 6))
            pills {
                ForEach(ReviewDeskState.ColumnPreset.allCases, id: \.self) { preset in
                    pill(preset)
                }
            }
            if !stacks { Spacer(minLength: 4) }
            // The shortcuts are spoken on the pills themselves.
            Text(hints)
                .font(.caption2)
                .foregroundStyle(Theme.tertiaryText)
                .lineLimit(stacks ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector width")
    }

    private func pill(_ preset: ReviewDeskState.ColumnPreset) -> some View {
        let isSelected = preset == selected
        return Button {
            select(preset)
        } label: {
            HStack(spacing: 4) {
                if preset == .expand {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(preset.title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Theme.inkForeground : Theme.primaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, stacks ? 8 : 0)
            .frame(maxWidth: stacks ? .infinity : nil, minHeight: 28)
            .background(isSelected ? Theme.ink : Theme.canvas, in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? Color.clear : Theme.hairline, lineWidth: 0.5))
            .contentShape(Capsule())
            // The button animates its release, and the pill's new colors faded in with it.
            .transaction { if isInstant { $0.animation = nil } }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(preset == .expand ? Text("Expand to full screen") : Text(preset.title))
        .accessibilityHint(preset == .expand ? Text("Control Command F") : Text(""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// `reviewDeskSourceAnchor`: the reply the Changed Files came from, the start of its answer, and
/// Back to Turn N, which scrolls the chat to it and flashes it.
struct ReviewDeskSourceCard: View {
    let inspector: InspectorModel
    let conversation: ConversationModel
    let returnToSource: (ReviewDeskState.SourceTurnAnchor) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Its own view, so a streamed reply redraws this card and not the desk around it.
        if let anchor = ReviewDesk.anchor(for: inspector, in: conversation) {
            let isLarge = typeSize.isAccessibilitySize
            VStack(alignment: .leading, spacing: 10) {
                let head = isLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                head {
                    Text("\(anchor.turnTitle) · Source of these changes")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    if !isLarge { Spacer(minLength: 4) }
                    Button(anchor.returnButtonTitle) { returnToSource(anchor) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(Theme.ink)
                        .accessibilityHint(Text("Command left bracket"))
                }
                if let passage = anchor.heldPassage {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Held passage")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.tertiaryText)
                            .textCase(.uppercase)
                        Text(passage)
                            .font(.footnote)
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(isLarge ? 4 : 3)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.ink, lineWidth: 1.5))
            .accessibilityElement(children: .contain)
        }
    }
}

/// The composer's unsent words while full screen covers the composer: they stay in it, and this
/// says so.
struct ReviewDeskDraftChip: View {
    let conversation: ConversationModel

    var body: some View {
        let kept = ReviewDeskState.PreservedDraftChip(
            text: conversation.draft,
            attachmentCount: conversation.attachments.count + conversation.files.count
        )
        if let kept {
            let preview = kept.previewText(maxCharacters: 48)
            let hasText = !kept.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Label {
                Text(hasText ? "Draft kept: “\(preview)”" : "Draft kept: \(preview)")
                    .lineLimit(2)
            } icon: {
                Image(systemName: "pencil.line")
            }
            .font(.caption)
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// `reviewDeskSingleDecisionBanner`: in the iPad's centered sheet, which covers the chat, one line
/// says something waits on the person there. It answers nothing itself, so an approval is only
/// ever answered on its one card in the chat (`docs/inspector.md` §1a).
struct ReviewDeskDecisionBanner: View {
    let conversation: ConversationModel
    /// The desk as it shows now; the banner adds the chat's waiting decision to it.
    let desk: ReviewDeskState

    var body: some View {
        let waiting = conversation.waitingItems
        if showsBanner(for: waiting.first) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(waiting.count == 1 ? "1 decision waits in the chat" : "\(waiting.count) decisions wait in the chat")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    Text(waiting.count == 1
                         ? "Answer it on its card there. Close the Inspector to get to it."
                         : "Answer them on their cards there. Close the Inspector to get to them.")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.warning, lineWidth: 1))
            .accessibilityElement(children: .combine)
            // Inset here, not by the sheet, so no decision leaves no gap above the tabs.
            .padding(.horizontal, 12)
            .padding(.top, 14)
        }
    }

    private func showsBanner(for first: WaitingItem?) -> Bool {
        var routed = desk
        routed.setActiveDecision(first.map { ReviewDeskState.ActiveDecision(id: $0.id) })
        return routed.decisionRouting.showsSingleDecisionBannerInDesk
    }
}

/// `ipadReviewDeskFullScreen`: the desk over the whole chat, which stays where it was underneath
/// (its scroll place and draft included). Back to Turn N and Dock Beside Chat (⌃⌘F) put the
/// chat back beside it; Esc closes it.
struct ReviewDeskFullScreen: View {
    let inspector: InspectorModel
    let conversation: ConversationModel
    let workspace: BotWorkspace
    let hints: String
    let dock: () -> Void
    let close: () -> Void
    let returnToSource: (ReviewDeskState.SourceTurnAnchor) -> Void

    @AccessibilityFocusState private var voiceOverInDesk: Bool

    var body: some View {
        VStack(spacing: 10) {
            ReviewDeskFullScreenBar(inspector: inspector, conversation: conversation, dock: dock, returnToSource: returnToSource)
                .accessibilityFocused($voiceOverInDesk)
            ReviewDeskDraftChip(conversation: conversation)
                .padding(.horizontal, 8)
            InspectorPanel(inspector: inspector, conversation: conversation, workspace: workspace, style: .panel, deskPane: true)
            Text(hints)
                .font(.caption2)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .padding(.horizontal, 14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding([.horizontal, .bottom], 8)
                .accessibilityHidden(true)
        }
        // The call pill, which the chat shows at its top otherwise: there it would cover this bar.
        .safeAreaInset(edge: .top, spacing: 0) { CallPillSlot() }
        .background(Theme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .background {
            // Esc closes it from anywhere in the window; an approval's own Esc (Deny) steps aside
            // while it shows (`panelOverChat`).
            Button("Close Inspector") { close() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onAppear { voiceOverInDesk = true }
    }
}

/// The full-screen desk's bar: Back to Turn N, the tab's title, Dock Beside Chat.
private struct ReviewDeskFullScreenBar: View {
    let inspector: InspectorModel
    let conversation: ConversationModel
    let dock: () -> Void
    let returnToSource: (ReviewDeskState.SourceTurnAnchor) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let anchor = ReviewDesk.anchor(for: inspector, in: conversation)
        let title = Text(inspector.selected?.title ?? String(localized: "Inspector"))
            .font(.headline)
            .foregroundStyle(Theme.primaryText)
            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            .accessibilityAddTraits(.isHeader)
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    title
                    back(anchor)
                    dockButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Both sides take the same share, so the title sits in the middle.
                HStack(spacing: 12) {
                    back(anchor).frame(maxWidth: .infinity, alignment: .leading)
                    title
                    dockButton.frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(minHeight: 52)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    @ViewBuilder
    private func back(_ anchor: ReviewDeskState.SourceTurnAnchor?) -> some View {
        if let anchor {
            Button {
                returnToSource(anchor)
            } label: {
                Label(anchor.returnButtonTitle, systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .tint(Theme.ink)
            .accessibilityHint(Text("Command left bracket"))
        } else {
            // Holds the left share, so the title stays centered.
            Color.clear.frame(height: 1)
        }
    }

    private var dockButton: some View {
        Button {
            dock()
        } label: {
            Label("Dock Beside Chat", systemImage: "rectangle.split.2x1")
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.ink)
        .foregroundStyle(Theme.inkForeground)
        .accessibilityHint(Text("Control Command F"))
    }
}
#endif

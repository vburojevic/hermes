import HermesKit
import SwiftUI

// Verified deep return (`docs/checkpoints.md` §2.1): the way back to a turn, what the turn links
// to, and why a link didn't open. Transcript and panel content: opaque `surface` cards, no glass.

// MARK: - Back to Turn N (`deepReturnRevalidationBar`)

/// "Back to Turn 4", the gateway and profile it belongs to, and that both were checked.
struct DeepReturnBar: View {
    let bar: DeepReturnRevalidationBar
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        title
                        badge
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 10) {
                        title.frame(maxWidth: .infinity, alignment: .leading)
                        badge.fixedSize()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.ink, lineWidth: 1))
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: bar.backTitle))
        .accessibilityValue(Text(verbatim: "\(bar.badgeTitle), \(bar.scopeSubtitle)"))
        .accessibilityIdentifier("deepReturn.back")
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "chevron.left")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: bar.backTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(verbatim: bar.scopeSubtitle)
                    .font(.caption2)
                    .foregroundStyle(Theme.secondaryText)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var badge: some View {
        Label {
            Text(verbatim: bar.badgeTitle).font(.caption2.weight(.semibold))
        } icon: {
            Image(systemName: bar.badgeSymbol).font(.caption2)
        }
        .labelStyle(.titleAndIcon)
        .foregroundStyle(Theme.success)
        .padding(.horizontal, 8)
        .frame(minHeight: 22)
        .background(Theme.successTint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

// MARK: - A turn's links

/// What the turn's links came to: the chain card, the no-link card, or why one didn't open. It
/// checks them when it shows, and again when the gateway comes back.
struct DeepReturnTurnCard: View {
    let turnKey: String
    let conversation: ConversationModel
    /// Opens the turn's changes; nil where they're already below the card.
    var onReview: (() -> Void)?

    private struct CheckID: Equatable {
        let key: String
        let online: Bool
        let working: Bool
        /// The list itself: pruning keeps the count and changes what's in it.
        let checkpoints: [Checkpoint]?
    }

    var body: some View {
        if let workspace = conversation.workspace, let roster = workspace.roster {
            let model = workspace.deepReturn
            VStack(spacing: 0) {
                if let outcome = model.outcome(for: turnKey, in: conversation) {
                    DeepReturnOutcomeCard(outcome: outcome, conversation: conversation, turnKey: turnKey, onReview: onReview)
                }
            }
            .task(id: CheckID(key: DeepReturnModel.key(turnKey, in: conversation), online: roster.isConnected,
                              working: conversation.isWorking, checkpoints: conversation.checkpoints.list?.checkpoints)) {
                await model.verify(turnKey, in: conversation)
            }
        }
    }
}

struct DeepReturnOutcomeCard: View {
    let outcome: DeepReturnValidationOutcome
    let conversation: ConversationModel
    let turnKey: String
    var onReview: (() -> Void)?

    private var model: DeepReturnModel? { conversation.workspace?.deepReturn }

    var body: some View {
        switch outcome {
        case .verified(let chain):
            if chain.kind == .linked {
                DeepReturnChainCard(chain: chain, conversation: conversation, onReview: onReview)
            } else {
                DeepReturnNoLinkCard(chain: chain, onReview: onReview)
            }
        case .missingBoardCard(let missing):
            VStack(spacing: 8) {
                DeepReturnEdgeRow(symbol: missing.symbol, title: missing.title, message: missing.message,
                                  action: onReview.map { (missing.returnActionTitle, $0) })
                if let checkpoint = missing.checkpoint {
                    DeepReturnCheckpointRow(checkpoint: checkpoint, turnNumber: missing.turn.turnNumber,
                                            turnFiles: missing.turn.changedFiles, model: conversation.checkpoints)
                }
            }
        case .refusedScopeMismatch(let mismatch):
            DeepReturnMismatchCard(mismatch: mismatch, onStay: { model?.stay() }, onSwitch: { model?.switchToTurn() })
        case .backendUnavailable(let unavailable):
            DeepReturnEdgeRow(symbol: unavailable.symbol, title: unavailable.title, message: unavailable.message,
                              isCaution: true, action: (unavailable.retryActionTitle, retry))
        case .missingTurn(let missing):
            DeepReturnEdgeRow(symbol: missing.symbol, title: missing.title, message: missing.message)
        }
    }

    private func retry() {
        Task { await model?.verify(turnKey, in: conversation) }
    }
}

// MARK: - The chain (`deepReturnChainCard`)

/// The turn's exact changes, its Board card and its checkpoint, each found by its id.
struct DeepReturnChainCard: View {
    let chain: DeepReturnVerifiedChain
    let conversation: ConversationModel
    var onReview: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var spokenFocus: String?
    @FocusState private var keyFocus: String?

    private var isLarge: Bool { typeSize.isAccessibilitySize }
    private var landing: DeepReturnModel.Landing? {
        conversation.workspace?.deepReturn.landing(in: conversation).flatMap { $0.link.turnID == chain.turn.turnID ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let onReview { diffRow(onReview) }
            if let card = chain.boardCard { boardRow(card) }
            if let checkpoint = chain.checkpoint {
                DeepReturnCheckpointRow(checkpoint: checkpoint, turnNumber: chain.turn.turnNumber,
                                        turnFiles: chain.turn.changedFiles, model: conversation.checkpoints)
            }
            Text(verbatim: chain.footnote)
                .font(.caption2)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.ink, lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deepReturn.chain")
        // Back from the Board card, focus is on the row that opened it. The chat's card takes it,
        // not the one the panel shows beside it.
        .onChange(of: conversation.workspace?.deepReturn.focusReturned, initial: true) { _, generation in
            guard onReview != nil, let landing, landing.generation == generation, let id = landing.anchor?.focusedElementID else { return }
            spokenFocus = id
            keyFocus = id
        }
    }

    private var header: some View {
        // The badge goes under the title once they don't fit side by side.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                titles.fixedSize()
                Spacer(minLength: 8)
                badge.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                titles
                badge
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(chain.turn.turnLabel) · Exact changes")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
            Text(verbatim: ([chain.scope.displayLabel] + [chain.turn.completedAt.map(CheckpointsModel.time)].compactMap(\.self))
                .joined(separator: " · "))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private var badge: some View {
        Text("ID-linked")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    private func diffRow(_ review: @escaping () -> Void) -> some View {
        let count = chain.turn.changedFiles.count
        return DeepReturnRow(symbol: "plus.forwardslash.minus", tint: Theme.ink) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(count == 1 ? String(localized: "1 file changed") : String(localized: "\(count) files changed"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                DiffCounts(added: chain.turn.totalAdded, removed: chain.turn.totalRemoved)
                    .font(.caption.monospaced().weight(.bold))
            }
            Text(verbatim: chain.turn.changedFiles.map(\.fileName).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
        } action: {
            Button(action: review) {
                Text(!isLarge ? String(localized: "Review") : count == 1 ? String(localized: "Review 1 Changed File")
                    : String(localized: "Review \(count) Changed Files"))
                    .frame(maxWidth: isLarge ? .infinity : nil)
            }
            .inkFilledButton()
            .controlSize(isLarge ? .large : .small)
            .accessibilityIdentifier("deepReturn.review")
        }
    }

    private func boardRow(_ card: DeepReturnBoardCardSummary) -> some View {
        Button {
            conversation.workspace?.deepReturn.openBoardCard(of: chain, from: conversation, focus: "deepReturn.board")
        } label: {
            DeepReturnRow(symbol: "rectangle.stack", tint: Theme.secondaryText) {
                Text("Board card \(card.displayID) · \(card.title)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(verbatim: card.statusLine)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            } action: {
                if isLarge {
                    Text("Open Board Card \(card.displayID)")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .focused($keyFocus, equals: "deepReturn.board")
        .accessibilityFocused($spokenFocus, equals: "deepReturn.board")
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the card on its Board")
        .accessibilityIdentifier("deepReturn.board")
    }
}

/// One link: a glyph, two lines and what opens it. The action goes under the text at the largest
/// sizes, across the row.
private struct DeepReturnRow<Lines: View, Action: View>: View {
    let symbol: String
    let tint: Color
    @ViewBuilder let lines: Lines
    @ViewBuilder let action: Action

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundStyle(tint)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { lines }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            action
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// The checkpoint saved before the turn. Restore… only ever opens the confirmation.
struct DeepReturnCheckpointRow: View {
    let checkpoint: DeepReturnCheckpointSummary
    let turnNumber: Int?
    let turnFiles: [DeepReturnAffectedFile]
    let model: CheckpointsModel

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        DeepReturnRow(symbol: "clock.arrow.circlepath", tint: Theme.secondaryText) {
            Text("Checkpoint \(checkpoint.shortHash)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
            Text(verbatim: detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
        } action: {
            Button {
                model.confirmRestoreFiles(checkpoint, turnNumber: turnNumber, turnFiles: turnFiles)
            } label: {
                Text("Restore…")
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil)
            }
            .cardButton()
            .controlSize(typeSize.isAccessibilitySize ? .large : .small)
            .accessibilityHint("Asks before any file changes")
            .accessibilityIdentifier("deepReturn.restore")
        }
    }

    private var detail: String {
        var parts = [turnNumber.map { String(localized: "Saved before Turn \($0)") } ?? String(localized: "Saved before this turn")]
        if let saved = checkpoint.savedAt { parts.append(CheckpointsModel.time(saved)) }
        parts.append(String(localized: "Requires confirmation"))
        return parts.joined(separator: " · ")
    }
}

// MARK: - No links (`deepReturnNoLinkCard`)

/// A turn that recorded no card and no checkpoint says so. Nothing is guessed from its title.
struct DeepReturnNoLinkCard: View {
    let chain: DeepReturnVerifiedChain
    var onReview: (() -> Void)?

    var body: some View {
        let turn = chain.turn
        let files = turn.changedFiles.count == 1 ? String(localized: "1 file changed") : String(localized: "\(turn.changedFiles.count) files changed")
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "\(turn.turnLabel) · \(files) (+\(turn.totalAdded) −\(turn.totalRemoved))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
            if let onReview {
                Text(verbatim: turn.changedFiles.map(\.path).joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.secondaryText)
                Button("Open Diff", action: onReview)
                    .cardButton()
                    .controlSize(.small)
            }
            Text("No linked Board card or checkpoint recorded for this turn.")
                .font(.caption)
                .foregroundStyle(Theme.tertiaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deepReturn.noLink")
    }
}

// MARK: - Edges (`deepReturnEdgeCards`)

/// A link that didn't open, in words, with the one thing to do about it. Amber only when the
/// gateway can't be reached: a deleted card is nobody's fault and stays neutral.
struct DeepReturnEdgeRow: View {
    let symbol: String
    let title: String
    let message: String
    var isCaution = false
    var action: (title: String, run: () -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            DeepReturnEdgeText(symbol: symbol, title: title, message: message, tint: isCaution ? Theme.caution : Theme.secondaryText)
            if let action {
                Button(action.title, action: action.run)
                    .buttonStyle(.plain)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityIdentifier("deepReturn.edgeAction")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isCaution ? Theme.cautionTint : Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(isCaution ? Theme.caution : Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deepReturn.edge")
    }
}

private struct DeepReturnEdgeText: View {
    let symbol: String
    let title: String
    let message: String
    let tint: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.callout)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// `profileMismatchRow`: the turn belongs to another profile or gateway. Nothing switches until
/// the person says so.
struct DeepReturnMismatchCard: View {
    let mismatch: DeepReturnScopeMismatch
    let onStay: () -> Void
    let onSwitch: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 10) {
            DeepReturnEdgeText(symbol: mismatch.symbol, title: mismatch.title, message: mismatch.message, tint: Theme.secondaryText)
            layout {
                Button(action: onStay) {
                    Text(verbatim: mismatch.stayActionTitle).frame(maxWidth: .infinity)
                }
                .cardButton()
                .accessibilityIdentifier("deepReturn.stay")
                if mismatch.canExplicitlySwitch {
                    Button(action: onSwitch) {
                        Text(verbatim: mismatch.switchActionTitle).frame(maxWidth: .infinity)
                    }
                    .inkFilledButton()
                    .accessibilityIdentifier("deepReturn.switch")
                }
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deepReturn.mismatch")
    }
}

// MARK: - In the chat

/// The turn come back to: Back to Turn N above the reply, what it links to below. Applied to every
/// reply, so a row keeps its identity as they come and go. A reply that used tools says where it
/// starts, below the bar, for the way back to it.
struct DeepReturnLandedTurn: ViewModifier {
    let item: TranscriptItem
    let conversation: ConversationModel
    let onMove: (CGFloat) -> Void

    private var landing: DeepReturnModel.Landing? {
        conversation.workspace?.deepReturn.landing(in: conversation).flatMap { $0.isOn(item) ? $0 : nil }
    }

    private var usesTools: Bool {
        guard case .assistant(let turn) = item else { return false }
        return turn.steps.contains { if case .tool = $0 { true } else { false } }
    }

    func body(content: Content) -> some View {
        let landing = landing
        VStack(alignment: .leading, spacing: 12) {
            if landing != nil, let model = conversation.workspace?.deepReturn, let bar = model.landedBar {
                DeepReturnBar(bar: bar, action: model.landAgain)
            }
            content
                .background {
                    if usesTools {
                        Color.clear
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TranscriptView.contentSpace)).minY } action: { onMove($0) }
                    }
                }
            if landing != nil, case .assistant(let turn) = item {
                DeepReturnTurnCard(turnKey: turn.changesKey, conversation: conversation) {
                    conversation.inspector.showChanges(turn: turn.changesKey)
                }
            }
        }
    }
}

/// Takes the chat to the turn come back to, and ends that when a message is sent or on Esc. An
/// approval's Deny, or a panel over the chat, keeps Esc while it shows.
struct DeepReturnLander: View {
    let conversation: ConversationModel
    /// The chat shows: while it opens, its own opening goes to the turn.
    let settled: Bool
    let offset: @MainActor (String) -> Double?
    let land: @MainActor () async -> Bool

    @Environment(\.panelOverChat) private var panelOverChat

    private struct Pending: Equatable {
        let generation: UUID?
        let settled: Bool
        let loaded: Bool
    }

    var body: some View {
        let model = conversation.workspace?.deepReturn
        let landing = model?.landing(in: conversation)
        Color.clear
            .onAppear { conversation.deepReturnOffset = offset }
            .task(id: Pending(generation: landing?.generation, settled: settled,
                              loaded: landing.map { landing in conversation.rows.contains { landing.isOn($0) } } ?? false)) {
                guard settled else { return }
                _ = await land()
            }
            .onChange(of: conversation.pendingUser != nil) { _, sent in
                if sent { model?.endLanding() }
            }
            .background {
                if landing != nil, conversation.pendingApproval == nil, !panelOverChat {
                    Button("Close Turn Links") { model?.endLanding() }
                        .keyboardShortcut(.cancelAction)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
    }
}

// MARK: - On the Board card

/// Over a Board card opened from a turn: the way back, or why it didn't go.
struct DeepReturnCardHeader: View {
    let workspace: BotWorkspace
    let cardID: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let model = workspace.deepReturn
        if let trip = model.trip(forCard: cardID) {
            switch model.refusal {
            case .refusedScopeMismatch(let mismatch):
                DeepReturnMismatchCard(mismatch: mismatch, onStay: model.stay, onSwitch: model.switchToTurn)
            case .missingTurn(let missing):
                DeepReturnEdgeRow(symbol: missing.symbol, title: missing.title, message: missing.message,
                                  action: (missing.openChatActionTitle, model.openChat))
            default:
                if let bar = model.bar(for: trip) {
                    DeepReturnBar(bar: bar) { model.returnToTurn(reduceMotion: reduceMotion) }
                        #if os(iOS)
                        // The Mac's View menu has it (`HermesApp.resultItems`).
                        .keyboardShortcut("[", modifiers: .command)
                        #endif
                }
            }
        }
    }
}

// MARK: - Restore Files (`checkpointRestoreConfirmSheet`)

/// What goes back, what's replaced and what stays, before any file changes.
struct CheckpointRestoreFilesSheet: View {
    let model: CheckpointsModel
    let target: CheckpointsModel.RestoreTarget
    let close: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var cancelFocused: Bool
    @State private var contentHeight: CGFloat = 340

    private var time: String { CheckpointsModel.time(target.checkpoint.date) }
    private var isRestoring: Bool { model.isWorking(CheckpointsModel.filesKey(target.checkpoint)) }
    private var confirmation: DeepReturnCheckpointRestoreConfirmation {
        DeepReturnCheckpointRestoreConfirmation(
            checkpoint: target.checkpoint, diff: model.diff(for: target.checkpoint), fallbackAffectedFiles: target.turnFiles,
            list: model.list, gatewayName: model.gatewayName, turnNumber: target.turnNumber,
            turnIsRunning: model.chatIsWorking, gatewayOnline: model.isOnline
        )
    }

    var body: some View {
        let confirmation = confirmation
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: confirmation.title)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: confirmation.subtitle(savedAt: time))
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                files(confirmation)
                if !confirmation.affectedFiles.isEmpty { warning(confirmation) }
                unresolved(confirmation)
                if let reason = confirmation.disabledReason {
                    Label(reason, systemImage: symbol(confirmation.availability))
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            buttons(confirmation)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 14)
                .background(Theme.surface)
        }
        .background(Theme.surface)
        .task { await model.loadDiff(target.checkpoint) }
        .onAppear { cancelFocused = true }
        // Contained, so the buttons keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deepReturn.confirm")
        #if os(iOS)
        .presentationDetents([.height(min(contentHeight + (typeSize.isAccessibilitySize ? 160 : 90), 720)), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.surface)
        #else
        // The scroll view has no height of its own, so the sheet takes its content's, plus the buttons'.
        .frame(width: 440, height: min(contentHeight + (typeSize.isAccessibilitySize ? 160 : 52), 600))
        #endif
    }

    @ViewBuilder
    private func files(_ confirmation: DeepReturnCheckpointRestoreConfirmation) -> some View {
        if let failure = model.diffFailure(for: target.checkpoint), model.diff(for: target.checkpoint) == nil {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(Theme.warning)
        } else if !confirmation.affectedFiles.isEmpty {
            fileList(confirmation.affectedFiles)
        }
    }

    /// The files Hermes named only in part stay as they are, so they are listed too.
    @ViewBuilder
    private func unresolved(_ confirmation: DeepReturnCheckpointRestoreConfirmation) -> some View {
        if let note = confirmation.unresolvedFilesNote {
            Text(verbatim: note)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
            fileList(confirmation.unresolvedFiles)
        }
    }

    private func fileList(_ files: [DeepReturnAffectedFile]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files, id: \.path) { file in
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(verbatim: file.path).fixedSize()
                        Spacer(minLength: 8)
                        DiffCounts(added: file.added, removed: file.removed).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: file.path)
                        DiffCounts(added: file.added, removed: file.removed)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(Theme.primaryText)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    private func symbol(_ availability: DeepReturnRestoreAvailability) -> String {
        switch availability {
        case .disabledTurnRunning: "hourglass"
        case .disabledGatewayOffline: "wifi.slash"
        default: "info.circle"
        }
    }

    private func warning(_ confirmation: DeepReturnCheckpointRestoreConfirmation) -> some View {
        Label {
            Text(verbatim: confirmation.warningSummary(savedAt: time)).foregroundStyle(Theme.primaryText)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.warning, lineWidth: 0.5))
    }

    /// Side by side, or Restore Files over Cancel at the largest sizes.
    @ViewBuilder
    private func buttons(_ confirmation: DeepReturnCheckpointRestoreConfirmation) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    restoreButton(confirmation)
                    cancelButton(confirmation)
                }
            } else {
                HStack(spacing: 12) {
                    cancelButton(confirmation)
                    restoreButton(confirmation)
                }
            }
        }
        .font(.body.weight(.semibold))
        .controlSize(.large)
    }

    private func cancelButton(_ confirmation: DeepReturnCheckpointRestoreConfirmation) -> some View {
        Button(action: close) {
            Text(verbatim: confirmation.cancelTitle).frame(maxWidth: .infinity)
        }
        .cardButton()
        .keyboardShortcut(.cancelAction)
        .accessibilityFocused($cancelFocused)
        .accessibilityIdentifier("deepReturn.confirm.cancel")
    }

    private func restoreButton(_ confirmation: DeepReturnCheckpointRestoreConfirmation) -> some View {
        Button(role: .destructive) {
            Task { if await model.restoreFiles(target) { close() } }
        } label: {
            ZStack {
                Text(verbatim: confirmation.confirmTitle).opacity(isRestoring ? 0 : 1)
                if isRestoring { Spinner() }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(Theme.danger)
        .disabled(!confirmation.isRestoreEnabled || isRestoring || model.diff(for: target.checkpoint) == nil)
        .accessibilityIdentifier("deepReturn.confirm.restore")
    }
}

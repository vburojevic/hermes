import HermesKit
import HermesPush
import SwiftUI

/// The waiting card, stepped aside while the person types (`needsYouDock`,
/// `docs/quick-actions.md` §1): the whole question, its picks as chips, Deny and Allow beside a
/// short command, and with several waiting, which one of how many. Tap the question to bring the
/// card back.
struct NeedsYouDock: View {
    let conversation: ConversationModel
    let onExpand: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let items = conversation.waitingItems
        if let shown = WaitingItem.shown(items, selected: conversation.shownWaitingID) {
            let resolvedDecision = OutcomeWorkSummary.resolve(
                turn: AssistantTurn(id: "dock", state: .waitingForApproval),
                waitingItems: items,
                selectedWaitingID: conversation.shownWaitingID,
                inlineFit: isLarge ? .compactOnly : .untruncatedPresentation(maxCharacters: 44, maxLines: 1)
            ).decision
            let inlineApproval: ApprovalRequest? = {
                guard case .approval(let approval) = shown.item,
                      !isLarge,
                      RequestDock.answersHere(approval),
                      resolvedDecision?.allowsInlineApproval == true
                else { return nil }
                return approval
            }()
            let compactReviewApproval: ApprovalRequest? = {
                guard case .approval(let approval) = shown.item, inlineApproval == nil else { return nil }
                return approval
            }()
            VStack(alignment: .leading, spacing: isLarge ? 6 : 9) {
                header(shown.item, index: shown.index, count: items.count)
                if isLarge {
                    VStack(alignment: .leading, spacing: 6) {
                        subjectButton(shown.item, showsWhole: inlineApproval != nil)
                        if let approval = compactReviewApproval {
                            compactReviewButton(approval)
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        subjectButton(shown.item, showsWhole: inlineApproval != nil)
                        // Deny and Allow only when the whole decoded command fits without truncation;
                        // otherwise a compact Review action opens the full card (`outcomeCompactReviewCard`).
                        if let approval = inlineApproval {
                            decision(approval)
                        } else if let approval = compactReviewApproval {
                            compactReviewButton(approval)
                        }
                    }
                }
                answers(shown.item, inlineAllowed: inlineApproval != nil, decision: resolvedDecision)
            }
            .id(shown.item.id)
            .padding(isLarge ? 10 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .motionContract(.replace, value: shown.item.id)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("needsYouDock")
        }
    }

    private func subjectButton(_ item: WaitingItem, showsWhole: Bool) -> some View {
        Button(action: onExpand) {
            Text(subject(item))
                .font(isCommand(item) ? .footnote.monospaced() : .footnote)
                .foregroundStyle(Theme.primaryText)
                // Never cut in the middle: it wraps, and the rest is in the card.
                .lineLimit(showsWhole ? nil : (isLarge ? 1 : RequestDock.questionLines))
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the full card")
    }

    /// Compact `Review` fallback (`outcomeCompactReviewCard`): never places Allow beside an
    /// abbreviated, flagged, or accessibility-scaled command.
    private func compactReviewButton(_ approval: ApprovalRequest) -> some View {
        Button(action: onExpand) {
            Text("Review")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.inkForeground)
                .padding(.horizontal, 14)
                .frame(maxWidth: isLarge ? .infinity : nil, minHeight: isLarge ? 44 : 32)
                .background(Theme.ink, in: Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityHint(compactReviewHint(for: approval))
        .accessibilityIdentifier("needsYouDockReview")
    }

    private func compactReviewHint(for approval: ApprovalRequest) -> String {
        if approval.smartDenied {
            return String(localized: "Flagged by Hermes's safety check. Opens the full approval card to inspect before allowing.")
        }
        if approval.isMemorySave {
            return String(localized: "Opens the full memory card to inspect before saving.")
        }
        return String(localized: "Opens the full approval card to inspect before allowing.")
    }

    // MARK: Parts

    private func header(_ item: WaitingItem, index: Int, count: Int) -> some View {
        HStack(spacing: 10) {
            // Decorative: the title says what's waiting.
            Image(systemName: symbol(item))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.warning)
                .frame(width: 28, height: 28)
                .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            Text(isLarge ? String(localized: "Waiting for you") : String(localized: "\(conversation.askerName) is waiting for you"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(isLarge ? 1 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(stepPlace(item))
            if count > 1 {
                WaitingStepper(conversation: conversation, items: conversation.waitingItems, index: index)
            }
            Button(action: onExpand) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: 32, height: 32)
                    .background(Theme.controlFill, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Show")
            .accessibilityHint("Shows the full card")
        }
    }

    /// Deny and Allow (Don't Save and Save for a memory), answering this request by its id.
    private func decision(_ approval: ApprovalRequest) -> some View {
        HStack(spacing: 8) {
            Button {
                conversation.respond(to: approval, with: .deny)
            } label: {
                Text(approval.isMemorySave ? String(localized: "Don't Save") : String(localized: "Deny"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 34)
                    .background(Theme.controlFill, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            Button {
                conversation.respond(to: approval, with: .once)
            } label: {
                Text(approval.isMemorySave ? String(localized: "Save") : String(localized: "Allow"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.inkForeground)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 34)
                    .background(Theme.ink, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .accessibilityHint(approval.isMemorySave ? "Saves this to memory" : "Allows this command once")
        }
        .fixedSize()
    }

    @ViewBuilder
    private func answers(_ item: WaitingItem, inlineAllowed: Bool, decision: OutcomeWorkSummary.Decision?) -> some View {
        switch item {
        case .approval where inlineAllowed || isLarge:
            // At accessibility sizes, keep the dock short enough to sit between the keyboard and
            // the toolbar; the full explanation lives on the card and in Review's hint.
            EmptyView()
        case .approval(let approval):
            Text(decision?.compactSubtitle ?? (approval.smartDenied
                ? String(localized: "Flagged by Hermes's safety check. Open to inspect before allowing.")
                : (approval.isMemorySave
                    ? String(localized: "Open to inspect full memory before saving")
                    : String(localized: "Open to inspect full command before allowing"))))
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        case .request(let request):
            // At the largest text sizes the picks are on the card, one tap away: the dock stays
            // short enough to sit between the keyboard and the toolbar.
            let chips = isLarge ? [] : RequestDock.chips(for: request)
            if !chips.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(chips) { chip in
                        Button {
                            guard let result = RequestDock.pickedAnswer(chip, to: request) else { return }
                            conversation.answer(request, with: result, receipt: String(localized: "Answered · \(chip.label)"))
                        } label: {
                            Text(chip.label)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.primaryText)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(minHeight: 32)
                                .background(Theme.controlFill, in: Capsule())
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityHint("Answers with this")
                    }
                }
            }
            Text(hint(for: request, chips: chips))
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }

    // MARK: Words

    /// How this one is answered from here: a chip, words in the composer, or its card; and what
    /// Send does with a draft that can't answer it (`docs/quick-actions.md` §1). HermesKit
    /// decides which (`RequestDock.hint`); this words it.
    private func hint(for request: HermesRequest, chips: [RequestDock.Chip]) -> String {
        let hint = RequestDock.hint(
            for: request, steps: conversation.steps(for: request), route: conversation.composerRoute,
            sentPast: conversation.sentWithoutAnswering == request.id, hasDraftText: conversation.hasDraftText,
            hasChips: !chips.isEmpty
        )
        switch hint {
        case .wordsOnly:
            return String(localized: "Type your answer below in words. A picture, a file, a quote or a command sends without answering.")
        case .step(let number, let count, let saved, let how):
            // One step of several (`needsYouDockStep`, `needsYouDockStepSaved`): no chips.
            let place = String(localized: "Question \(number) of \(count).")
            return (saved ? String(localized: "Answer saved.") + " " : "") + place + " " + words(how)
        case .picks: return words(.picks)
        case .openToAnswer: return String(localized: "Open it to answer.")
        case .orTypeOwn: return String(localized: "Or type your own answer below.")
        case .pickOrType: return words(.pickOrType)
        case .type: return words(.type)
        }
    }

    private func words(_ how: RequestDock.Hint.Answered) -> String {
        switch how {
        case .picks: String(localized: "Open it to pick. What you type below sends as a message.")
        case .pickOrType: String(localized: "Open it to pick one, or type your answer below.")
        case .type: String(localized: "Type your answer below and send it.")
        }
    }

    private func symbol(_ item: WaitingItem) -> String {
        switch item {
        case .approval(let approval):
            // A flagged command is answered on its card, never from here (`needsYouDockFlagged`).
            approval.isMemorySave ? "brain" : approval.smartDenied ? "exclamationmark.shield" : "hand.raised.fill"
        case .request(let request):
            switch request.kind {
            case .clarify, .choose: "questionmark.circle.fill"
            case .secret, .sudo, .vaultUnlock, .vaultSaveLogin, .vaultCode: "key.fill"
            case .connection: "link"
            }
        }
    }

    private func subject(_ item: WaitingItem) -> String {
        switch item {
        case .approval(let approval):
            if approval.isMemorySave { return VisibleText.of(approval.memoryText) }
            if let fill = approval.paymentFill { return String(localized: "Fill your card on \(VisibleText.of(fill.site))?") }
            return VisibleText.of(approval.summary)
        case .request(let request):
            // A card of several questions: the step it's on, which the composer answers.
            if let steps = conversation.steps(for: request) { return steps.question.question }
            return ConversationModel.title(of: request)
        }
    }

    /// "Question 2 of 3", read after the title on a card of several questions.
    private func stepPlace(_ item: WaitingItem) -> String {
        guard case .request(let request) = item, let steps = conversation.steps(for: request) else { return "" }
        return String(localized: "Question \(steps.step + 1) of \(steps.questions.count)")
    }

    private func isCommand(_ item: WaitingItem) -> Bool {
        if case .approval(let approval) = item { return approval.command != nil && !approval.isMemorySave }
        return false
    }
}

/// "‹ 1 of 3 ›": what's waiting, one at a time; each is answered by its own id.
struct WaitingStepper: View {
    let conversation: ConversationModel
    let items: [WaitingItem]
    let index: Int

    var body: some View {
        HStack(spacing: 2) {
            Button {
                conversation.shownWaitingID = items[max(index - 1, 0)].id
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .disabled(index == 0)
            .accessibilityLabel("Previous")
            Text("\(index + 1) of \(items.count)")
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .fixedSize()
                .accessibilityLabel("\(index + 1) of \(items.count) waiting")
            Button {
                conversation.shownWaitingID = items[min(index + 1, items.count - 1)].id
            } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .disabled(index >= items.count - 1)
            .accessibilityLabel("Next")
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Theme.primaryText)
        .buttonStyle(.plain)
    }
}

extension AnyTransition {
    /// A request card coming out of the composer: it grows up from its bottom edge, coming into
    /// focus (`Theme.cardMotion`). Answered, it sinks back the same way, quicker, as the chat
    /// takes its place.
    static let risesFromComposer = AnyTransition.asymmetric(
        insertion: .modifier(active: RisesFromComposer(progress: 0), identity: RisesFromComposer(progress: 1)),
        removal: .modifier(active: RisesFromComposer(progress: 0), identity: RisesFromComposer(progress: 1))
            .animation(Theme.snappy)
    )
}

private struct RisesFromComposer: ViewModifier {
    var progress: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(0.9 + 0.1 * progress, anchor: .bottom)
            .blur(radius: 6 * (1 - progress))
            .opacity(progress)
    }
}

/// A settled request, one line in the chat (`approvalReceipt`, `approvalResolved`,
/// `requestTimedOut`…). A session allow links to the chat's permissions.
struct ReceiptRow: View {
    let notice: Notice
    let conversation: ConversationModel
    @State private var showsPermissions = false

    private var symbol: String {
        let kind = String(notice.kind.dropFirst("receipt:".count))
        return kind == "session" ? "checkmark.shield.fill" : kind
    }

    private var isSession: Bool { notice.kind == "receipt:session" }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(isSession ? Theme.success : Theme.tertiaryText)
            Text(notice.text)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isSession {
                Button("Manage") { showsPermissions = true }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.link)
                    .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
        .sheet(isPresented: $showsPermissions) {
            ChatPermissionsSheet(conversation: conversation)
        }
    }
}

/// What's allowed in this chat (`qaPermissions`): the scopes allowed from approval cards and
/// "allow everything". Hermes has no call to revoke a single grant yet, so the sheet says how.
struct ChatPermissionsSheet: View {
    let conversation: ConversationModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(get: { conversation.allowsEverything }, set: { conversation.setAllowsEverything($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Allow Everything in This Chat")
                            Text("\(conversation.askerName) runs any command here without asking, until the chat ends.")
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .tint(Theme.danger)
                }
                Section {
                    if conversation.sessionGrants.isEmpty {
                        Text("Nothing allowed for this chat yet.")
                            .foregroundStyle(Theme.secondaryText)
                    } else {
                        ForEach(conversation.sessionGrants, id: \.self) { grant in
                            Label(grant.capitalized(with: .current), systemImage: "checkmark.shield.fill")
                                .symbolRenderingMode(.hierarchical)
                        }
                    }
                } header: {
                    Text("Allowed in This Chat")
                } footer: {
                    Text("These end with the chat. Commands you always allow apply in every chat; review them with /approvals.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Chat Permissions")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
        .presentationDetents([.medium, .large])
    }
}

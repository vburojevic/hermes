import HermesKit
import HermesPush
import SwiftUI

/// An inbox request expands without opening or answering its chat (`docs/inbox.md` §5).
/// Only attached conversations have verified cards; other rows keep Open Chat as their fallback.
struct InboxRequestRow<Summary: View>: View {
    let conversation: ConversationModel?
    let openChat: () -> Void
    @ViewBuilder let summary: Summary

    @State private var expanded = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    summary
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            .accessibilityHint(expanded ? String(localized: "Hides request actions") : String(localized: "Shows request actions"))
            .accessibilityIdentifier("needsYou.expand")
            if expanded {
                actions
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius))
        .overlay {
            RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius)
                .strokeBorder(contrast == .increased ? Theme.secondaryText : Theme.hairline, lineWidth: 1)
        }
        .padding(.vertical, 4)
        .listRowInsets(EdgeInsets(top: 0, leading: SidebarMetrics.listInset, bottom: 0, trailing: SidebarMetrics.listInset))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    @ViewBuilder private var actions: some View {
        if let conversation, let approval = conversation.pendingApproval,
           !InboxRequestActions.approvalChoices(approval).isEmpty {
            // No truncation: Allow is available only beside the entire visible command.
            Text(VisibleText.of(approval.command ?? ""))
                .font(.footnote.monospaced())
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(InboxRequestActions.approvalChoices(approval), id: \.self) { choice in
                    ActionTile(symbol: choice == .deny ? "xmark" : "checkmark",
                               title: choice == .deny ? String(localized: "Deny") : String(localized: "Allow Once"),
                               detail: choice == .deny ? String(localized: "Don't run this command") : String(localized: "Only this command"),
                               style: choice == .deny ? .danger : .primary) {
                        // A changed, withdrawn or newly flagged request must not receive this tap.
                        guard conversation.pendingApproval == approval,
                              InboxRequestActions.approvalChoices(approval).contains(choice) else { return }
                        conversation.respond(to: approval, with: choice)
                    }
                    .accessibilityIdentifier(choice == .deny ? "needsYou.deny" : "needsYou.allow")
                }
            }
        } else if let conversation, conversation.pendingApproval == nil,
                  let request = conversation.requests.first,
                  let question = InboxRequestActions.question(request),
                  conversation.clarifySteps[request.id]?.answers.isEmpty ?? true {
            Text(VisibleText.of(question.question))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(question.choices, id: \.self) { choice in
                Button(VisibleText.of(choice)) {
                    guard conversation.requests.first == request,
                          InboxRequestActions.question(request) == question,
                          conversation.clarifySteps[request.id]?.answers.isEmpty ?? true else { return }
                    var steps = ClarifySteps(questions: [question])
                    _ = steps.record(choice)
                    conversation.answerSteps(request, steps)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("needsYou.choice")
            }
        }
        Button("Open Chat", action: openChat)
            .buttonStyle(.borderless)
            .accessibilityHint("Opens the owning chat for a custom answer or the full request card")
            .accessibilityIdentifier("needsYou.openChat")
    }
}

import HermesKit
import SwiftUI

private struct HermesNextStartMultiSelectKey: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}

extension EnvironmentValues {
    var hermesNextStartMultiSelect: ((String) -> Void)? {
        get { self[HermesNextStartMultiSelectKey.self] }
        set { self[HermesNextStartMultiSelectKey.self] = newValue }
    }
}

nonisolated struct HermesNextChatToolsAvailability: Sendable {
    let contextUsage: Bool
    let questionsOutline: Bool
    let messageExport: Bool

    var hasAny: Bool { contextUsage || questionsOutline || messageExport }
}

enum HermesNextChatSheet: Identifiable {
    case contextUsage
    case questionsOutline
    case messageExport(preselectID: String?)

    var id: String {
        switch self {
        case .contextUsage: return "contextUsage"
        case .questionsOutline: return "questionsOutline"
        case .messageExport(let preselectID): return "messageExport-\(preselectID ?? "none")"
        }
    }
}

struct HermesNextChatToolsMenuItems: View {
    let availability: HermesNextChatToolsAvailability
    let onOpenContextUsage: () -> Void
    let onOpenQuestionsOutline: () -> Void
    let onOpenMessageExport: () -> Void

    var body: some View {
        if availability.contextUsage {
            Button(String(localized: "Context Usage"), systemImage: "gauge.with.dots.needle.33percent", action: onOpenContextUsage)
        }
        if availability.questionsOutline {
            Button(String(localized: "My Questions"), systemImage: "list.bullet.indent", action: onOpenQuestionsOutline)
        }
        if availability.messageExport {
            Button(String(localized: "Export Messages"), systemImage: "checklist", action: onOpenMessageExport)
        }
    }
}

struct HermesNextNormalChatToolsMenu: View {
    let availability: HermesNextChatToolsAvailability
    let onOpenContextUsage: () -> Void
    let onOpenQuestionsOutline: () -> Void
    let onOpenMessageExport: () -> Void

    var body: some View {
        if availability.hasAny {
            Menu {
                HermesNextChatToolsMenuItems(
                    availability: availability,
                    onOpenContextUsage: onOpenContextUsage,
                    onOpenQuestionsOutline: onOpenQuestionsOutline,
                    onOpenMessageExport: onOpenMessageExport
                )
            } label: {
                #if os(macOS)
                Image(systemName: "ellipsis.circle")
                #else
                Label(String(localized: "Chat Tools"), systemImage: "ellipsis.circle")
                #endif
            }
            .accessibilityLabel(String(localized: "Chat Tools"))
            .accessibilityIdentifier("hermesnext.chatToolsMenu")
            .help(String(localized: "Chat Tools"))
        }
    }
}

struct HermesNextChatToolsPresenter: ViewModifier {
    @Bindable var conversation: ConversationModel
    @Binding var activeSheet: HermesNextChatSheet?
    let availability: HermesNextChatToolsAvailability
    let canCompact: Bool
    let compactUnavailableReason: String?
    let onCompact: (() -> Void)?
    let onJumpToRow: ((String, String) -> Void)?

    @State private var pendingJump: (rowID: String, displayID: String)?

    func body(content: Content) -> some View {
        content
            .environment(
                \.hermesNextStartMultiSelect,
                availability.messageExport ? { rowID in
                    activeSheet = .messageExport(preselectID: rowID)
                } : nil
            )
            .sheet(item: $activeSheet, onDismiss: {
                if let target = pendingJump {
                    pendingJump = nil
                    onJumpToRow?(target.rowID, target.displayID)
                }
            }) { sheet in
                switch sheet {
                case .contextUsage:
                    HermesNextContextUsageSheet(
                        conversation: conversation,
                        canCompact: canCompact,
                        compactUnavailableReason: compactUnavailableReason,
                        onCompact: onCompact
                    )
                case .questionsOutline:
                    HermesNextQuestionsOutlineSheet(conversation: conversation) { rowID, displayID in
                        pendingJump = (rowID, displayID)
                    }
                case .messageExport(let preselectID):
                    HermesNextMessageExportSheet(
                        conversation: conversation,
                        preselectedRowID: preselectID
                    )
                }
            }
    }
}

import Foundation

/// Archive and Start Fresh (`docs/bots-groups-skills.md` §1.5): archives a Bot's chat on Hermes so
/// its next message opens a new one, keeping the old chat whole under Archived.
///
/// A Hermes with #139779 retires the archived chat's "Bot Chat" name in the same edit, so nothing
/// finds it as the Bot's chat again. An older Hermes keeps the name and would reopen the archived
/// chat: the flow reads the title back, and when the name stayed it puts the chat back as it was and
/// says Hermes needs an update, so "nothing changed" stays true.
public struct BotChatArchive: Sendable {
    /// Archives (`true`) or unarchives (`false`) the chat.
    public var setArchived: @Sendable (Bool) async throws -> Void
    /// The chat's title as Hermes keeps it now.
    public var title: @Sendable () async throws -> String?

    public init(setArchived: @escaping @Sendable (Bool) async throws -> Void,
                title: @escaping @Sendable () async throws -> String?) {
        self.setArchived = setArchived
        self.title = title
    }

    public enum Failure: Error, Equatable, Sendable, LocalizedError {
        /// Hermes kept the "Bot Chat" name on the archived chat (before #139779). `restored` says
        /// whether the chat was unarchived again.
        case keepsName(restored: Bool)
        /// A reply is still running in the chat (`session_busy`).
        case busy
        /// The chat isn't on Hermes anymore.
        case notFound
        /// Hermes' database didn't take the edit (`storage_unavailable`, `runtime_draining`).
        case storage
        /// Another refusal, in Hermes' own words when it gave some.
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .keepsName(true):
                String(localized: "This version of Hermes keeps an archived chat as the Bot's chat. Update Hermes to start fresh. Nothing changed, and this chat is still here.")
            case .keepsName(false):
                String(localized: "This version of Hermes keeps an archived chat as the Bot's chat. Update Hermes to start fresh. The chat is archived; unarchive it in Hermes Desktop to keep using it.")
            case .busy:
                String(localized: "A reply is still running. Stop the reply first. Nothing changed, and this chat is still here.")
            case .notFound:
                String(localized: "Hermes doesn't have this chat anymore. Try Again to open the Bot's current chat.")
            case .storage:
                String(localized: "The gateway's database didn't take the change. Nothing changed, and this chat is still here.")
            case .refused(let reason):
                String(localized: "\(reason) Nothing changed, and this chat is still here.")
            }
        }

        private static let storageRefusals: Set<String> = ["storage_unavailable", "runtime_draining"]

        /// Reads a refusal from the archive edit.
        public init(_ error: any Error) {
            switch error {
            case let failure as Failure:
                self = failure
            case BackendClient.Failure.http(409, .some("session_busy")):
                self = .busy
            case BackendClient.Failure.http(404, _):
                self = .notFound
            case BackendClient.Failure.http(503, let detail) where detail.map(Self.storageRefusals.contains) ?? true:
                self = .storage
            default:
                let reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                self = .refused(reason.hasSuffix(".") ? reason : reason + ".")
            }
        }
    }

    /// Archives the chat. Throws `Failure` when the chat stays the Bot's chat.
    public func run() async throws {
        do {
            try await setArchived(true)
        } catch {
            throw Failure(error)
        }
        // The archive landed. A title that can't be read leaves it standing: undoing it on a Hermes
        // that did retire the name would bring the chat back untitled, as nobody's Bot Chat.
        guard let title = try? await title(), title == botChatTitle else { return }
        do {
            try await setArchived(false)
        } catch {
            throw Failure.keepsName(restored: false)
        }
        throw Failure.keepsName(restored: true)
    }
}

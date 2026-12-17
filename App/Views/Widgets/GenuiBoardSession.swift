import HermesKit
import SwiftUI

/// One board from Hermes Desktop as a reply shows it (`docs/chat.md` §3): its blocks, the version
/// shown, what it keeps between visits, and the way a tap reaches the chat. One per board, kept
/// while shown and for the last boards shown (`BoardSessions`), so scrolling back keeps its tab,
/// folds and ticks.
@Observable
final class GenuiBoardSession {
    let id: String
    let profile: String?
    private let client: BackendClient
    weak var conversation: ConversationModel?

    private(set) var document: GenuiBoardDocument
    /// The board's saved versions, newest first; empty while it has only one.
    private(set) var versions: [GenuiBoardVersion]
    /// The version shown when it isn't the newest.
    private(set) var olderVersion: Int?
    private(set) var state: GenuiBoardState
    /// The state was read, so a save puts back what Desktop keeps. Without it nothing is saved,
    /// rather than overwrite what the app couldn't read.
    private var stateWasRead: Bool
    /// The board's text, for Copy as Text and Share as Markdown.
    private(set) var markdown: String?
    /// Linked boards' titles, read once.
    private(set) var linkTitles: [String: String] = [:]
    /// Bumped when the blocks change, so blocks start again from what was saved.
    private(set) var generation = 0

    var pendingOpen: URL?
    /// True once a tap on this board sent a message; the board's follow-ups fold away then, as
    /// they do on Desktop.
    private(set) var sentFromBoard = false
    var showsFullScreen = false
    var openedBoard: GenuiBoardLink?
    /// The tab chosen in each tabs block and the sections the person folded or opened, by
    /// block path, so scrolling away and back keeps them.
    var tabs: [String: Int] = [:]
    var folds: [String: Bool] = [:]

    init(id: String, profile: String?, client: BackendClient, document: GenuiBoardDocument,
         versions: [GenuiBoardVersion], state: GenuiBoardState?, markdown: String?) {
        self.id = id
        self.profile = profile
        self.client = client
        self.document = document
        self.versions = versions
        self.state = state ?? GenuiBoardState()
        stateWasRead = state != nil
        self.markdown = markdown
    }

    /// The newest version, read again: keeps the person's place unless the board changed.
    func refresh(document: GenuiBoardDocument, versions: [GenuiBoardVersion], state: GenuiBoardState?, markdown: String?) {
        guard olderVersion == nil else { return }
        if document != self.document || state.map({ $0 != self.state }) == true { generation += 1 }
        self.document = document
        self.versions = versions
        if let state { self.state = state }
        stateWasRead = stateWasRead || state != nil
        if let markdown { self.markdown = markdown }
    }

    // MARK: Versions

    var shownVersion: Int? { olderVersion ?? document.version }
    var isLatest: Bool { olderVersion == nil }

    /// Saved state belongs to the newest version: an earlier one's ticks and sliders stay here.
    var savesState: Bool { isLatest && stateWasRead }
    /// A board Desktop moved to living keys keeps its ticks its own way (`GenuiBoardState.isLiving`).
    var savesTicks: Bool { savesState && !state.isLiving }

    private var latest: (GenuiBoardDocument, GenuiBoardState)?

    /// Shows one saved version, read through the plugin; the newest when `version` is nil.
    func show(version: Int?) async -> Bool {
        if version == nil || version == versions.first?.version {
            guard let (document, state) = latest else { return true }
            self.document = document
            self.state = state
            olderVersion = nil
            latest = nil
            generation += 1
            return true
        }
        guard let version, let older = try? await client.genuiBoard(id: id, version: version, profile: profile) else { return false }
        if latest == nil { latest = (document, state) }
        document = older
        state = GenuiBoardState()
        olderVersion = version
        generation += 1
        return true
    }

    func time(of version: Int) -> Date? {
        guard let row = versions.first(where: { $0.version == version }) else { return nil }
        return row.savedAt ?? HermesDate.fromISO(row.updatedAt)
    }

    var shownTime: Date? {
        HermesDate.fromISO(document.updatedAt) ?? shownVersion.flatMap { time(of: $0) }
    }

    // MARK: Linked boards

    func loadLinkTitles() async {
        for link in document.links where linkTitles[link.id] == nil {
            if let title = try? await client.genuiBoard(id: link.id, profile: profile)?.title {
                linkTitles[link.id] = title
            }
        }
    }

    // MARK: Taps

    /// Words from the board into the chat under genui's send rules (`GenuiSend`): sent as the
    /// person's message only when the rules allow it and the chat can take one now; otherwise put
    /// in the composer for the person to send. Answers the line the board shows under the tap.
    func send(_ text: String, fill: Bool = false, force: Bool = false) -> String {
        let route = GenuiSend.route(text, fill: fill, force: force)
        guard let conversation else { return GenuiSend.resultWords(nil) }
        if route == .send, conversation.canSendWidgetAnswer, !conversation.isWorking,
           !conversation.isBotTurnOpen, !conversation.isFinishing {
            conversation.sendSuggestion(text)
            sentFromBoard = true
            return GenuiSend.resultWords(.send)
        }
        // A draft the person started stays: the board's words go after it.
        let kept = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        conversation.draft = kept.isEmpty ? text : kept + "\n\n" + text
        return GenuiSend.resultWords(route == .send ? .draft : route)
    }

    /// What a block's tap does; the words to show under it, or nil for a link (asked first).
    func perform(_ action: GenuiAction) -> String? {
        switch action {
        case .send(let text): return send(text)
        case .fill(let text): return send(text, fill: true)
        case .open(let url):
            pendingOpen = url
            return nil
        }
    }

    // MARK: Saving

    /// Saves a checklist's ticks into the board's state. The state is read fresh first, so what
    /// Desktop saved meanwhile stays; false when the save failed.
    func saveTicks(_ ticks: Set<Int>, at path: String) async -> Bool {
        await save { $0.settingTicks(ticks, at: path) }
    }

    func saveCalculator(_ values: [String: Double], at path: String) async -> Bool {
        await save { $0.settingCalculatorValues(values, at: path) }
    }

    private func save(_ change: (GenuiBoardState) -> GenuiBoardState) async -> Bool {
        guard savesState else { return false }
        do {
            let fresh = try await client.genuiBoardState(id: id, profile: profile)
            let next = change(fresh)
            try await client.saveGenuiBoardState(id: id, state: next, profile: profile)
            if isLatest { state = next }
            return true
        } catch {
            return false
        }
    }
}

/// What a `::blocks` line shows once read: the board drawn, its text, or nothing to show.
enum BoardOutcome {
    case board(GenuiBoardSession)
    case text(String)
    case none
}

/// Boards read this run of the app, so scrolling back to one shows it at once. A board changes
/// in Desktop, so one read more than a minute ago is read again, shown as it was meanwhile. The
/// last 32 shown are kept; one let go of that a card still shows stays reachable until that card
/// lets go of it too, so a board on screen never loses what the person entered.
enum BoardSessions {
    private static var kept = RecentCache<BoardTexts.Key, (session: GenuiBoardSession, at: Date)>(capacity: 32)
    /// Every session a card may still hold, weakly.
    private static var shown: [BoardTexts.Key: Weak] = [:]
    private static let freshFor: TimeInterval = 60

    private struct Weak {
        weak var session: GenuiBoardSession?
    }

    static func session(_ id: String, client: BackendClient, profile: String?) -> GenuiBoardSession? {
        session(for: BoardTexts.Key(id: id, client: ObjectIdentifier(client), profile: profile))
    }

    private static func session(for key: BoardTexts.Key) -> GenuiBoardSession? {
        kept.value(for: key)?.session ?? shown[key]?.session
    }

    private static func keep(_ session: GenuiBoardSession, for key: BoardTexts.Key) {
        kept.insert((session, Date()), for: key)
        shown = shown.filter { $0.value.session != nil }
        shown[key] = Weak(session: session)
    }

    /// Reads the board to draw it; its text when it can't be drawn (an older plugin without the
    /// blocks route, a board with nothing the app can draw, any failure); nothing when even the
    /// text can't be read.
    static func load(_ id: String, client: BackendClient, profile: String?) async -> BoardOutcome {
        let key = BoardTexts.Key(id: id, client: ObjectIdentifier(client), profile: profile)
        if let entry = kept.value(for: key), Date().timeIntervalSince(entry.at) < freshFor { return .board(entry.session) }
        do {
            if let document = try await client.genuiBoard(id: id, profile: profile) {
                async let versions = try? client.genuiBoardVersions(id: id, profile: profile)
                async let state = try? client.genuiBoardState(id: id, profile: profile)
                let markdown = await BoardTexts.load(id, client: client, profile: profile)
                let (shownVersions, shownState) = await (versions ?? [], state)
                if let session = session(for: key) {
                    session.refresh(document: document, versions: shownVersions, state: shownState, markdown: markdown)
                    keep(session, for: key)
                    return .board(session)
                }
                let session = GenuiBoardSession(id: id, profile: profile, client: client, document: document,
                                                versions: shownVersions, state: shownState, markdown: markdown)
                keep(session, for: key)
                return .board(session)
            }
        } catch {
            if GenuiBoard.unavailable(error) == .gone {
                kept.removeValue(for: key)
                shown[key] = nil
                return .none
            }
            if let session = session(for: key) { return .board(session) }
        }
        if let markdown = await BoardTexts.load(id, client: client, profile: profile) { return .text(markdown) }
        return .none
    }
}

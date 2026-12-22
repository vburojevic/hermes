import Foundation
import HermesKit
import SwiftUI

// Sending while Hermes works (docs/follow-ups.md): the five ways a message typed mid-turn can go,
// what became of each one, and the per-chat queue of messages that wait for the turn to end.

/// How Send delivers a message while a turn runs (`FollowUps.modeMenu`).
enum FollowUpMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Hermes reads it after the current step and keeps going (`session.steer`).
    case steer
    /// Stops the current step and changes course (`session.redirect`).
    case redirect
    /// Waits in the queue tray and goes as the next turn (`prompt.submit {queued: true}`).
    case sendNext
    /// A quick answer on the side; the turn keeps going (`prompt.btw`).
    case askAside
    /// Another Hermes works on it; the result lands here (`prompt.background`).
    case background

    var id: String { rawValue }

    /// The chip's label.
    var title: String {
        switch self {
        case .steer: String(localized: "Steer")
        case .redirect: String(localized: "Redirect")
        case .sendNext: String(localized: "Send Next")
        case .askAside: String(localized: "Ask Aside")
        case .background: String(localized: "Background")
        }
    }

    /// The menu's name for it (the chip says "Background" for short).
    var menuTitle: String {
        self == .background ? String(localized: "Run in Background") : title
    }

    var detail: String {
        switch self {
        case .steer: String(localized: "Hermes reads it after the current step and keeps going.")
        case .redirect: String(localized: "Stops the current step and changes course.")
        case .sendNext: String(localized: "Waits until this reply is done, then sends it.")
        case .askAside: String(localized: "A quick answer on the side; this reply keeps going.")
        case .background: String(localized: "Another Hermes works on it; the result lands here.")
        }
    }

    var symbol: String {
        switch self {
        case .steer: "arrow.turn.up.right"
        case .redirect: "arrow.uturn.left"
        case .sendNext: "clock"
        case .askAside: "questionmark.bubble"
        case .background: "rectangle.stack"
        }
    }

    /// The modes a default can be (Settings → Chat): the ones Hermes' `busy` setting has.
    static let defaults: [FollowUpMode] = [.steer, .redirect, .sendNext]

    /// `display.busy_input_mode` (`config.get/set {key: "busy"}`) for a default.
    var busyInputMode: String? {
        switch self {
        case .steer: "steer"
        case .redirect: "interrupt"
        case .sendNext: "queue"
        case .askAside, .background: nil
        }
    }

    init?(busyInputMode: String) {
        switch busyInputMode {
        case "steer": self = .steer
        case "interrupt": self = .redirect
        case "queue": self = .sendNext
        default: return nil
        }
    }

    var busySendIntent: ComposerBusySendIntent {
        switch self {
        case .steer: .steer
        case .redirect: .redirect
        case .sendNext: .sendNext
        case .askAside: .askAside
        case .background: .background
        }
    }

    init(_ intent: ComposerBusySendIntent) {
        switch intent {
        case .steer: self = .steer
        case .redirect: self = .redirect
        case .sendNext: self = .sendNext
        case .askAside: self = .askAside
        case .background: self = .background
        }
    }

    static let preferenceKey = "followUpDefault"

    /// Settings → Chat → "Sending while Hermes works". The app defaults to Steer: it never throws
    /// work away (Hermes' own default is to interrupt).
    static var preferredDefault: FollowUpMode {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(FollowUpMode.init(rawValue:)) ?? .steer
    }
}

/// A message sent mid-turn that isn't settled yet, from the gateway's answer and the events after
/// it — never from the mode that was picked. A steer Hermes read moves into its turn as a
/// `SteerNote`; a redirect becomes rows of the transcript.
struct FollowUpRecord: Identifiable, Equatable {
    enum State: Equatable {
        /// `session.steer` → `queued`: accepted, not read yet (dashed bubble, no spinner).
        case steerWaiting
        /// The turn ended before Hermes read it; Hermes sends it as the next message.
        case steerCarriedOver
        /// The turn ended first, Hermes refused it, or nothing sent it: `steerMissed`.
        case steerMissed
        /// Run in Background: working (`backgroundStarted`), then its answer (`backgroundCard`).
        case background(answer: String?)
    }

    let id: String
    let text: String
    var state: State
    /// The live turn it was sent into.
    var turnID: String?
    /// Sent as Redirect while a tool ran: Hermes doesn't stop a tool for it, and reads it after
    /// the step like a steer.
    var wasRedirect = false
    /// `prompt.background`'s task id.
    var taskID: String?
    /// A redirect whose answer was lost: if Hermes took it, the stored chat has it as a message of
    /// its own rather than a steer.
    var answerLost = false
    /// Sent while Hermes asked a question the words didn't answer: Hermes reads it only once the
    /// question is answered (`followUpBubbleAfterAnswer`, `docs/quick-actions.md` §7).
    var whileQuestionWaits = false
    /// The gateway whose answer to this steer was lost 30 seconds ago and hasn't said since
    /// (`docs/errors.md` §8.5 follow.steerUnknown).
    var noWordFrom: String?

    init(text: String, state: State, turnID: String?, wasRedirect: Bool = false, answerLost: Bool = false, whileQuestionWaits: Bool = false) {
        id = "followup-\(UUID().uuidString)"
        self.text = text
        self.state = state
        self.turnID = turnID
        self.wasRedirect = wasRedirect
        self.answerLost = answerLost
        self.whileQuestionWaits = whileQuestionWaits
    }

    /// The bubble's caption (`followUpBubble*`).
    var caption: FollowUpBubbleCaption? {
        let mode: FollowUpMode = wasRedirect ? .redirect : .steer
        switch state {
        case .steerWaiting where noWordFrom != nil:
            return FollowUpBubbleCaption(symbol: mode.symbol, text: Problem.steerUnknown(gateway: noWordFrom ?? "").headline)
        case .steerWaiting where whileQuestionWaits:
            return FollowUpBubbleCaption(symbol: "arrow.turn.up.right", text: String(localized: "Sent as a message · Hermes reads it after you answer"))
        case .steerWaiting:
            return FollowUpBubbleCaption(symbol: mode.symbol, text: String(localized: "\(mode.title) · Hermes reads it after this step"))
        case .steerCarriedOver:
            return FollowUpBubbleCaption(symbol: mode.symbol, text: String(localized: "\(mode.title) · sends as the next message"))
        case .background:
            return FollowUpBubbleCaption(symbol: FollowUpMode.background.symbol, text: FollowUpMode.background.menuTitle)
        case .steerMissed:
            return nil
        }
    }

    /// Dashed while a steer is still unread.
    var isPending: Bool {
        state == .steerWaiting || state == .steerCarriedOver
    }
}

/// The composer's strip while Hermes asks and Send won't answer (`composerNotAnswer` and its
/// Approval, Quote, Attachment and Command forms): where the words go, and why. HermesKit
/// decides which strip shows (`ComposerRoute.strip`); this words it for the mode chip, one
/// string per state so each reads whole in every language.
struct ComposerNotAnswerStrip: Equatable {
    let symbol: String
    let text: String
    /// What VoiceOver reads before the field: the same words as sentences.
    let spoken: String

    init(_ strip: ComposerRoute.Strip, mode: FollowUpMode) {
        symbol = strip == .command ? "terminal" : "arrow.turn.up.right"
        switch (strip, mode) {
        case (.command, _):
            text = String(localized: "Runs as a command · the question still waits")
            spoken = String(localized: "Runs as a command. The question still waits.")
        case (.approvalFirst, _):
            text = String(localized: "Sends next · the approval comes first")
            spoken = String(localized: "Sends next. The approval comes first.")
        case (.onCard, .steer):
            text = String(localized: "Sends as a message · answer on the card")
            spoken = String(localized: "Sends as a message. Answer on the card.")
        case (.onCard, .redirect):
            text = String(localized: "Redirects Hermes · answer on the card")
            spoken = String(localized: "Redirects Hermes. Answer on the card.")
        case (.onCard, .sendNext):
            text = String(localized: "Sends next · answer on the card")
            spoken = String(localized: "Sends next. Answer on the card.")
        case (.onCard, .askAside):
            text = String(localized: "Asks on the side · answer on the card")
            spoken = String(localized: "Asks on the side. Answer on the card.")
        case (.onCard, .background):
            text = String(localized: "Runs in the background · answer on the card")
            spoken = String(localized: "Runs in the background. Answer on the card.")
        case (.wordsOnly, .steer):
            text = String(localized: "Sends as a message · answers are words only")
            spoken = String(localized: "Sends as a message. Answers are words only.")
        case (.wordsOnly, .redirect):
            text = String(localized: "Redirects Hermes · answers are words only")
            spoken = String(localized: "Redirects Hermes. Answers are words only.")
        case (.wordsOnly, .sendNext):
            text = String(localized: "Sends next · answers are words only")
            spoken = String(localized: "Sends next. Answers are words only.")
        case (.wordsOnly, .askAside):
            text = String(localized: "Asks on the side · answers are words only")
            spoken = String(localized: "Asks on the side. Answers are words only.")
        case (.wordsOnly, .background):
            text = String(localized: "Runs in the background · answers are words only")
            spoken = String(localized: "Runs in the background. Answers are words only.")
        }
    }
}

/// The line over a follow-up bubble: what was done with the message. An unread steer's dashed
/// border is the sign it waits; nothing spins (`docs/follow-ups.md` §2).
struct FollowUpBubbleCaption: Equatable {
    let symbol: String
    let text: String
}

/// How a stored message was sent, kept for the captions after the transcript reloads.
enum FollowUpCaption: Equatable {
    case fromQueue
    /// `stoppedWhile`: what Hermes was doing when it changed course ("deleting snapshots").
    case redirect(stoppedWhile: String?)
    case steerAfterReply

    var bubble: FollowUpBubbleCaption {
        switch self {
        case .fromQueue: FollowUpBubbleCaption(symbol: FollowUpMode.sendNext.symbol, text: String(localized: "Sent from the queue"))
        case .redirect: FollowUpBubbleCaption(symbol: FollowUpMode.redirect.symbol, text: FollowUpMode.redirect.title)
        case .steerAfterReply: FollowUpBubbleCaption(symbol: FollowUpMode.steer.symbol, text: String(localized: "Steer · sent after the reply"))
        }
    }
}

/// A refusal shown above the composer (`refusalRow`, `ProblemRow`'s refusal style): its row,
/// and the message Try Again sends from Up Next (nil: it's back in the field). The row offers Try
/// Again only where sending again can help now (`refusalOffersRetry`): never where only the
/// gateway settles it, or Hermes no longer has the chat.
struct RefusedNotice: Equatable {
    let problem: Problem
    let heldItemID: UUID?
}

/// One message waiting in the queue tray (Send Next).
struct QueuedFollowUp: Identifiable, Equatable {
    let id: UUID
    var text: String
    var parts: MessageParts?
    var skills: [String]
    var images: [ImageAttachment]
    var files: [FileAttachment]
    /// It may never have been sent, or may have reached Hermes (kept from before a relaunch, or
    /// taken back by Stop while it waited): it waits for Send, and never goes by itself.
    var isHeld: Bool
    /// Why it's here when it wasn't sent here (a steer the turn couldn't take, Stop clearing the
    /// gateway's queue, a refusal, one Hermes may already have), for its row. Kept across a
    /// relaunch, except a refusal.
    var note: UpNextNote?
    /// Live-voice or Talk turn metadata carried until `sendQueued` starts the turn.
    var voice: VoiceTurn?

    init(id: UUID = UUID(), text: String, parts: MessageParts? = nil, skills: [String] = [], images: [ImageAttachment] = [], files: [FileAttachment] = [], isHeld: Bool = false, note: UpNextNote? = nil, voice: VoiceTurn? = nil) {
        self.id = id
        self.text = text
        self.parts = parts
        self.skills = skills
        self.images = images
        self.files = files
        self.isHeld = isHeld
        self.note = note
        self.voice = voice
    }

    var hasAttachments: Bool { !images.isEmpty || !files.isEmpty }

    /// One line for the tray.
    var line: String {
        // A widget's answer reads as what it does, never its message (`docs/widgets.md` §5).
        if let answer = WidgetAnswer.parse(text) {
            return [ActionBubble.label(answer, payload: nil), answer.words].compactMap { $0 }.joined(separator: " · ")
        }
        // Sent with quotes: the row shows them on a line of their own (`queueItemQuoted`).
        let collapsed = (QuotedReply.parse(text)?.message ?? text).split(whereSeparator: \.isNewline).joined(separator: " ")
        if !collapsed.isEmpty { return collapsed }
        if let file = files.first {
            return VoiceMessageFile.isVoiceMessage(file.name) ? String(localized: "Voice message") : file.name
        }
        return images.isEmpty ? "" : String(localized: "Photo")
    }
}

/// A message of yours the gateway hasn't taken yet: kept on the device until it has, so quitting
/// the app (or iOS ending it) while a busy Mac makes it wait loses nothing (`docs/chat.md` §4).
struct OutboxItem: Equatable {
    var message: QueuedFollowUp
    /// When Send was pressed.
    var sentAt: Date
    /// The newest stored message the chat knew then: after a relaunch the stored chat is asked
    /// whether it has the message (`SubmitCheck`) before it could ever go again.
    var knownNewestID: Int?
}

/// Keeps each chat's queue on the device (Application Support), attachments included, so it
/// survives a restart; and, apart from it, the chat's outbox (`OutboxItem`).
enum FollowUpQueueStore {
    fileprivate nonisolated struct Entry: Codable, Sendable {
        var id: UUID
        var text: String
        var parts: MessageParts?
        var skills: [String]
        var images: [String]
        var files: [StoredFile]
        /// The outbox's only.
        var sentAt: Date?
        var knownNewestID: Int?
        var held: Bool?
        /// Why it's there (`UpNextNote.storedKey`).
        var note: String?
    }

    fileprivate nonisolated struct StoredFile: Codable, Sendable {
        var name: String
        var blob: String
    }

    /// One folder's write, made on the main actor and carried out off it (`perform`).
    private nonisolated struct Write: Sendable {
        let folder: URL
        let entries: [Entry]
        /// The attachments by file name; one already on disk is kept as it is.
        let blobs: [(name: String, data: Data)]
    }

    /// Queues whose write hasn't landed yet, by folder: `read` answers from them, so a chat made
    /// again before its queue is on disk still finds it. A newer write of the same folder
    /// replaces its entry; only the write that left it there removes it.
    private static var unwritten: [String: (items: [OutboxItem], ticket: Int)] = [:]
    private static var tickets = 0
    /// Writes go one after another, in the order they were asked for.
    private static var lastWrite: Task<Void, Never>?
    /// Folders read off the main actor at launch (`preload`), taken once by `read`.
    private static var preloaded = PreloadedReads<StoredFolder>()

    private nonisolated static let queues = "FollowUpQueues"
    private nonisolated static let outboxes = "Outbox"

    private nonisolated static func path(for key: String, in root: String) -> String {
        StoredQueueFolder.path(for: key, in: root)
    }

    private nonisolated static func folder(for key: String, in root: String) -> URL {
        HermesStorage.supportRoot.appending(path: path(for: key, in: root), directoryHint: .isDirectory)
    }

    /// The folder to read, with the release Mac app's own one from the shared folder carried over
    /// (`StorageLayout.itemToRead`).
    private nonisolated static func folderToRead(for key: String, in root: String) -> URL {
        HermesStorage.supportItemToRead(path(for: key, in: root), isDirectory: true) { legacy in
            (try? Data(contentsOf: legacy.appending(path: "queue.json"))).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } != nil
        }
    }

    /// One folder as it is on disk: its entries and their attachments; none for a folder that
    /// isn't there.
    fileprivate nonisolated struct StoredFolder: Sendable {
        var entries: [Entry] = []
        var blobs: [String: Data] = [:]

        init(reading folder: URL) {
            guard let data = try? Data(contentsOf: folder.appending(path: "queue.json")),
                  let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return }
            self.entries = entries
            for name in entries.flatMap({ $0.images + $0.files.map(\.blob) }) {
                blobs[name] = try? Data(contentsOf: folder.appending(path: name))
            }
        }
    }

    /// Queues and outboxes read ahead, off the main actor (`preload`).
    nonisolated struct Preloaded: Sendable {
        fileprivate var folders: [String: StoredFolder] = [:]
    }

    /// Reads the queue and outbox of each key off the main actor, so the chats a launch restores
    /// (`BotWorkspace.restoreWaitingChats`) read no disk on the main thread. Hand the result to
    /// `adopt` before making them.
    nonisolated static func preload(keys: some Sequence<String>) -> Preloaded {
        var preloaded = Preloaded()
        for key in Set(keys) {
            for root in [queues, outboxes] {
                preloaded.folders[path(for: key, in: root)] = StoredFolder(reading: folderToRead(for: key, in: root))
            }
        }
        return preloaded
    }

    /// Makes `preload`'s reads the answer to the next read of each folder, except folders written
    /// since. `forget` lets go of the ones nobody asked for.
    static func adopt(_ read: Preloaded) {
        preloaded.offer(read.folders)
    }

    static func forget(_ read: Preloaded) {
        preloaded.drop(read.folders.keys)
    }

    static func load(key: String) -> [QueuedFollowUp] {
        read(key: key, in: queues).map(\.message)
    }

    static func save(_ queue: [QueuedFollowUp], key: String) {
        write(queue.map { OutboxItem(message: $0, sentAt: .distantPast) }, key: key, in: queues)
    }

    static func loadOutbox(key: String) -> [OutboxItem] {
        read(key: key, in: outboxes)
    }

    static func saveOutbox(_ items: [OutboxItem], key: String) {
        write(items, key: key, in: outboxes)
    }

    private static func read(key: String, in root: String) -> [OutboxItem] {
        let path = path(for: key, in: root)
        if let pending = unwritten[path] { return pending.items }
        let stored = preloaded.take(path) ?? StoredFolder(reading: folderToRead(for: key, in: root))
        return stored.entries.map { entry in
            let message = QueuedFollowUp(
                id: entry.id,
                text: entry.text,
                parts: entry.parts,
                skills: entry.skills,
                images: entry.images.compactMap { name in
                    stored.blobs[name].flatMap { ImageAttachment(jpegData: $0) }
                },
                files: entry.files.compactMap { file in
                    stored.blobs[file.blob].map { FileAttachment(name: file.name, data: $0) }
                },
                isHeld: entry.held ?? false,
                note: UpNextNote(storedKey: entry.note)
            )
            return OutboxItem(message: message, sentAt: entry.sentAt ?? .distantPast, knownNewestID: entry.knownNewestID)
        }
    }

    /// Saves a queue off the main actor: the attachments and the JSON are written in the
    /// background, in order, while `unwritten` answers reads until they land.
    private static func write(_ items: [OutboxItem], key: String, in root: String) {
        let path = path(for: key, in: root)
        tickets += 1
        let ticket = tickets
        unwritten[path] = (items, ticket)
        preloaded.wrote(path)
        var blobs: [(name: String, data: Data)] = []
        let isOutbox = root == outboxes
        let entries = items.map { outboxItem in
            let item = outboxItem.message
            let images = item.images.map { image -> String in
                let name = "\(image.id.uuidString).jpg"
                blobs.append((name, image.jpegData))
                return name
            }
            let files = item.files.map { file -> StoredFile in
                let blob = "\(file.id.uuidString).blob"
                blobs.append((blob, file.data))
                return StoredFile(name: file.name, blob: blob)
            }
            return Entry(id: item.id, text: item.text, parts: item.parts, skills: item.skills, images: images, files: files,
                         sentAt: isOutbox ? outboxItem.sentAt : nil, knownNewestID: isOutbox ? outboxItem.knownNewestID : nil,
                         held: item.isHeld ? true : nil, note: item.note?.storedKey)
        }
        let write = Write(folder: folder(for: key, in: root), entries: entries, blobs: blobs)
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            await perform(write)
            if unwritten[path]?.ticket == ticket { unwritten[path] = nil }
        }
    }

    @concurrent
    private nonisolated static func perform(_ write: Write) async {
        let folder = write.folder
        let manager = FileManager.default
        if write.entries.isEmpty {
            try? manager.removeItem(at: folder)
            return
        }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var keep: Set<String> = ["queue.json"]
        for blob in write.blobs {
            keep.insert(blob.name)
            let url = folder.appending(path: blob.name)
            if !manager.fileExists(atPath: url.path) { try? blob.data.write(to: url) }
        }
        if let data = try? JSONEncoder().encode(write.entries) {
            try? data.write(to: folder.appending(path: "queue.json"), options: .atomic)
        }
        // Attachments of items that left.
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {
            try? manager.removeItem(at: folder.appending(path: name))
        }
    }
}

/// Keeps each gateway's waiting new chats (`WaitingChat`) on the device, in Application Support
/// beside their messages (the outbox), so they survive a restart.
nonisolated enum WaitingChatStore {
    /// Writes and reads take turns here, off the main thread: a read waits for the writes asked
    /// for before it.
    private static let disk = DispatchQueue(label: "co.caffeinatedcode.hermes.waiting-chats", qos: .userInitiated)

    private static func path(for gateway: UUID) -> String {
        "WaitingChats/\(gateway.uuidString).json"
    }

    /// Reads the list off the main thread (`SavedChats`), after any write still under way.
    static func load(gateway: UUID) -> [WaitingChat] {
        disk.sync {
            // The release Mac app's own file from the shared folder is carried over (`StorageLayout.itemToRead`).
            let file = HermesStorage.supportItemToRead(path(for: gateway), isDirectory: false) { legacy in
                (try? Data(contentsOf: legacy)).flatMap { try? JSONDecoder().decode([WaitingChat].self, from: $0) } != nil
            }
            guard let data = try? Data(contentsOf: file) else { return [] }
            return (try? JSONDecoder().decode([WaitingChat].self, from: data)) ?? []
        }
    }

    /// Encodes the list where it's called and writes it off the main thread, in order.
    static func save(_ chats: [WaitingChat], gateway: UUID) {
        let file = HermesStorage.supportRoot.appending(path: path(for: gateway))
        guard !chats.isEmpty else {
            disk.async { try? FileManager.default.removeItem(at: file) }
            return
        }
        guard let data = try? JSONEncoder().encode(chats) else { return }
        disk.async {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}

// MARK: - Settings

/// Settings → Chat → "Sending while Hermes works" (`screens/iphone/settings.elyx`,
/// `macSettingsChat`). It also sets Hermes' own `busy` setting (`display.busy_input_mode`) on
/// every gateway, so other apps behave the same; one already changed there (to Steer or Send Next)
/// is picked up while the app has no choice of its own.
struct FollowUpDefaultPicker: View {
    @Environment(AppModel.self) private var app
    @AppStorage(FollowUpMode.preferenceKey) private var stored = FollowUpMode.steer.rawValue

    private var selection: Binding<FollowUpMode> {
        Binding {
            FollowUpMode(rawValue: stored) ?? .steer
        } set: { mode in
            stored = mode.rawValue
            setOnGateways(mode)
        }
    }

    private var rosters: [BotRoster] {
        app.workspaces.values.compactMap(\.roster).filter(\.isConnected)
    }

    var body: some View {
        Picker(selection: selection) {
            ForEach(FollowUpMode.defaults) { mode in
                Text(mode.title).tag(mode)
            }
        } label: {
            Text("Sending while Hermes works")
            #if os(macOS)
            Text("Return uses this; ⌥Return sends next, ⌘Return redirects.")
            #endif
        }
        .task { await adoptGatewayDefault() }
    }

    private func setOnGateways(_ mode: FollowUpMode) {
        guard let value = mode.busyInputMode else { return }
        for roster in rosters {
            Task { _ = try? await roster.request("config.set", ["key": .string("busy"), "value": .string(value)]) }
        }
    }

    private func adoptGatewayDefault() async {
        guard UserDefaults.standard.object(forKey: FollowUpMode.preferenceKey) == nil, let roster = rosters.first,
              let result = try? await roster.request("config.get", ["key": .string("busy")]),
              let value = GatewayQueue.busyMode(in: result), value != "interrupt", // Hermes' own default
              let mode = FollowUpMode(busyInputMode: value)
        else { return }
        stored = mode.rawValue
    }
}

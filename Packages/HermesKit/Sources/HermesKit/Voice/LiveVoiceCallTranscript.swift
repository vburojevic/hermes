import Foundation

/// Everything said on a live call, by the person and by the live voice (`docs/voice.md` §4.1b).
///
/// It hears the same wire events as `LiveSpeechTurnTracker` and the turn coordinators, but keeps
/// its own books. Those decide what may answer an approval, so they drop words that arrive late or
/// can't be tied to an onset. Dropping words is right there and wrong here: a caption or a
/// transcript authorizes nothing, so every word is kept.
public struct LiveVoiceCallTranscript: Sendable, Equatable {
    /// What the call's events mean for the transcript, whichever engine sent them.
    public enum Event: Sendable, Equatable {
        /// A new connection: its item ids mean nothing to the last one's.
        case connected
        case userSpeechStarted(itemID: String?)
        /// More words of an utterance. `span` is their place in the audio, which tells a repeat.
        case userWords(String, itemID: String?, span: Span? = nil)
        /// The whole utterance as the engine hears it so far, replacing its last guess.
        case userHypothesis(String, itemID: String?)
        /// The whole utterance, which won't change again.
        case userFinal(String, itemID: String?)
        case voiceWords(String, itemID: String?)
        case voiceFinal(String, itemID: String?)
        case voiceAudio(milliseconds: Double, itemID: String?)
        /// The person cut the voice off. `heardMS` is how much of the item had played, when the
        /// player knows.
        case voiceInterrupted(itemID: String?, heardMS: Int?)
        case voiceTurnEnded
        /// Hermes took a request: the chat has it as a message.
        case delegated(prompt: String)
        /// The voice was handed something the chat already shows (a reply of Hermes's) to read out.
        case relayed(String)

        /// Audio comes many times a second and changes no words, only how much of them has played.
        public var isAudio: Bool {
            if case .voiceAudio = self { true } else { false }
        }
    }

    public struct Span: Sendable, Hashable {
        public var startMS: Int
        public var endMS: Int

        public init(startMS: Int, endMS: Int) {
            self.startMS = startMS
            self.endMS = endMS
        }
    }

    /// One line of the call that isn't a message in the chat.
    public struct Line: Sendable, Equatable, Identifiable {
        public var id: Int
        public var isUser: Bool
        public var text: String
        public var at: Date
        /// The person is still saying it.
        public var isOpen: Bool
    }

    /// The words under the face: what the voice is saying, and what the person says over it.
    public struct Caption: Sendable, Equatable {
        public var voice = ""
        /// The line the voice's words belong to; nil when they are Hermes's reply, which the chat
        /// has.
        public var voiceLine: Int?
        public var user = ""
        public var userLine: Int?
        /// The person's words the chat doesn't have yet: `user` without what Hermes took.
        public var userOutsideChat = ""
        /// The last word is all there. Otherwise it may be half of one, whose rest is on its way.
        public var voiceIsWhole = true
        public var userIsWhole = true

        public init() {}

        public var isEmpty: Bool { voice.isEmpty && user.isEmpty }

        /// The last words of each speaker, for a place with room for a few lines.
        public var short: (voice: String, user: String) {
            let limit = voice.isEmpty || user.isEmpty ? captionLength : sharedCaptionLength
            return (tail(voice, limit: limit), tail(user, limit: limit))
        }
    }

    private struct Entry: Sendable, Equatable {
        var id: Int
        var isUser: Bool
        var key: String?
        var text = ""
        var startedAt: Date
        var lastWordsAt: Date
        /// The engine sent its final words for this item.
        var isFinal = false
        /// Words without an item id go to a new entry from here on.
        var isSealed = false
        /// The voice finished its turn after this was said, so nothing can be asking for it still.
        var isPast = false
        /// The person said it while the voice was talking.
        var overVoice = false
        /// The voice was asking something when it was said, so even "yeah" is an answer.
        var answersVoice = false
        var audioMS: Double = 0
        var firstAudioAt: Date?
        var heardMS: Double?
        /// The chat has these words as a message to Hermes.
        var delegation: Delegation?
    }

    private struct Delegation: Sendable, Equatable {
        /// How much of the utterance had been written down when Hermes took it.
        var taken: Int
        var prompt: [String]
        /// The message has these words as they were said; otherwise the voice put them in its own.
        var isLiteral: Bool
        /// Nothing else that was said can be the request.
        var isSure = true
    }

    /// A request Hermes took before its words were written down.
    private struct AwaitedRequest: Sendable, Equatable {
        var prompt: [String]
        var at: Date
        var isSure: Bool
    }

    private struct Relay: Sendable, Equatable {
        var words: [String]
        var at: Date
        var until: Date
    }

    private struct Onset: Sendable, Equatable {
        var key: String?
        var at: Date
        var overVoice: Bool
    }

    /// Words that follow the voice's first ones this closely finish what the person was saying.
    static let trailing: TimeInterval = 3
    /// How long after Hermes took a request its words can still turn up.
    static let requestDelay: TimeInterval = 5
    /// The rest of a word cut in two by the engine comes sooner than this.
    static let wordDelay: TimeInterval = 0.7
    /// How long finished words stay in the caption.
    static let captionLinger: TimeInterval = 4
    static let captionLength = 160
    /// At most this many words are the end of a request that was passed on before it was all
    /// written down; more than that is something new.
    static let sentenceEnd = 4
    /// Each speaker's share when both are in the caption.
    static let sharedCaptionLength = 90

    private var entries: [Entry] = []
    private var relays: [Relay] = []
    private var onset: Onset?
    private var awaited: AwaitedRequest?
    private var spans: Set<Span> = []
    private var connection = 0
    private var nextID = 0

    public init() {}

    // MARK: Hearing the call

    /// `overVoice`: the voice was talking as this arrived.
    public mutating func apply(_ event: Event, at now: Date = .now, overVoice: Bool = false) {
        switch event {
        case .connected:
            connection += 1
            spans = []
            onset = nil
            awaited = nil
            for index in entries.indices { entries[index].isSealed = true }

        case .userSpeechStarted(let itemID):
            let key = scoped(itemID)
            // A repeated onset for an item already here changes nothing.
            if let key, index(of: key, isUser: true) != nil { return }
            if onset?.key != nil, onset?.key == key { return }
            if let last = entries.lastIndex(where: \.isUser) { entries[last].isSealed = true }
            onset = Onset(key: key, at: now, overVoice: overVoice)
            // An item gets its place now: its words can arrive after the answer to them.
            if key != nil { _ = userEntry(key: key, at: now, overVoice: overVoice) }

        case .userWords(let words, let itemID, let span):
            guard !words.isEmpty else { return }
            if let span, !spans.insert(span).inserted { return }
            let index = userEntry(key: scoped(itemID), at: now, overVoice: overVoice)
            guard !entries[index].isFinal else { return }
            entries[index].text += words
            entries[index].lastWordsAt = now

        case .userHypothesis(let text, let itemID):
            guard Self.hasWords(text) else { return }
            let index = userEntry(key: scoped(itemID), at: now, overVoice: overVoice)
            guard !entries[index].isFinal, entries[index].text != text else { return }
            rewrite(index, as: text)
            entries[index].lastWordsAt = now

        case .userFinal(let text, let itemID):
            let key = scoped(itemID)
            // An engine that ends with nothing leaves the words it already heard.
            guard Self.hasWords(text) else {
                if let index = key.flatMap({ index(of: $0, isUser: true) }) { entries[index].isFinal = true }
                return
            }
            let index = userEntry(key: key, at: now, overVoice: overVoice)
            rewrite(index, as: text)
            entries[index].isFinal = true
            entries[index].isSealed = true
            entries[index].lastWordsAt = now

        case .voiceWords(let words, let itemID):
            guard !words.isEmpty else { return }
            let index = voiceEntry(key: scoped(itemID), at: now)
            guard !entries[index].isFinal else { return }
            entries[index].text += words
            entries[index].lastWordsAt = now

        case .voiceFinal(let text, let itemID):
            guard Self.hasWords(text) else { return }
            let index = voiceEntry(key: scoped(itemID), at: now)
            entries[index].text = text
            entries[index].isFinal = true
            entries[index].isSealed = true
            entries[index].lastWordsAt = now

        case .voiceAudio(let milliseconds, let itemID):
            guard milliseconds > 0 else { return }
            let index = voiceEntry(key: scoped(itemID), at: now)
            entries[index].audioMS += milliseconds
            if entries[index].firstAudioAt == nil { entries[index].firstAudioAt = now }

        case .voiceInterrupted(let itemID, let heardMS):
            let key = scoped(itemID)
            guard let index = key.flatMap({ index(of: $0, isUser: false) }) ?? lastReply else { return }
            if key == nil {
                sealUserWords(before: index)
                // Sound that came in after the person cut in belongs to no later reply.
                for later in entries.indices[index...] where !entries[later].isUser { entries[later].isSealed = true }
            }
            stop(index, heardMS: heardMS.map(Double.init), at: now)

        case .voiceTurnEnded:
            if let index = entries.lastIndex(where: { !$0.isUser }) {
                entries[index].isSealed = true
                sealUserWords(before: index)
            }

        case .delegated(let prompt):
            delegate(prompt, at: now)

        case .relayed(let text):
            let words = Self.words(text)
            guard !words.isEmpty else { return }
            // Speech runs at about two and a half words a second.
            relays.append(Relay(words: words, at: now, until: now.addingTimeInterval(30 + Double(words.count) * 0.6)))
        }
    }

    /// The call is over: what was being said is kept, and the voice's last reply ends where the
    /// person stopped hearing it.
    public mutating func finish(at now: Date = .now) {
        if let index = lastReply, entries[index].heardMS == nil {
            stop(index, heardMS: nil, at: now)
        }
        for index in entries.indices {
            entries[index].isFinal = true
            entries[index].isSealed = true
        }
        onset = nil
    }

    // MARK: Reading it

    /// What was said that the chat doesn't have, oldest first.
    public var lines: [Line] {
        let open = openUserIndex
        return ordered.compactMap { index in
            let text = text(at: index)
            guard Self.hasWords(text), !isBackchannel(index), !isReadAloud(index) else { return nil }
            let entry = entries[index]
            return Line(id: entry.id, isUser: entry.isUser, text: text, at: entry.startedAt, isOpen: index == open)
        }
    }

    /// The caption at `now`: the voice's words up to where it has got to, and the person's while
    /// they are new, the ones said over the voice included.
    public func caption(at now: Date, voiceIsTalking: Bool) -> Caption {
        var caption = Caption()
        let order = ordered
        var voice = order.last { !entries[$0].isUser && Self.hasWords(entries[$0].text) && entries[$0].heardMS == nil }
        if let index = order.last(where: { entries[$0].isUser && Self.hasWords(entries[$0].text) && !isBackchannel($0) }) {
            let entry = entries[index]
            let reply = order.last { !entries[$0].isUser && Self.hasWords(entries[$0].text) && isAfter($0, index) }
            let isNew = now.timeIntervalSince(entry.lastWordsAt) < Self.captionLinger
            // Once the voice has answered, only words still arriving are news.
            let isOver = !voiceIsTalking && reply.map { entries[$0].lastWordsAt >= entry.lastWordsAt } == true
            if !isOver, isNew || (index == openUserIndex && !voiceIsTalking) {
                caption.user = Self.clean(entry.text)
                caption.userLine = entry.id
                // The live line comes last, so words with a reply below them stay where they are.
                caption.userOutsideChat = reply == nil ? text(at: index) : ""
                caption.userIsWhole = endsWhole(index, at: now)
            }
            // The voice has started to answer, but its words aren't here yet: not the last reply's.
            if let last = voice, !entry.overVoice, entries[last].startedAt < entry.startedAt, entries[last].lastWordsAt < entry.startedAt { voice = nil }
        }
        if voiceIsTalking, let voice {
            (caption.voice, caption.voiceIsWhole) = spokenSoFar(voice, at: now)
            caption.voiceLine = isReadAloud(voice) ? nil : entries[voice].id
        }
        return caption
    }

    /// The caption changes with time alone: words are about to leave it, a last word is about to
    /// count as whole, or the voice is still getting through a reply whose words are already here.
    public func captionIsMoving(at now: Date) -> Bool {
        entries.suffix(6).contains { entry in
            if entry.isUser { return now.timeIntervalSince(entry.lastWordsAt) < Self.captionLinger }
            guard entry.heardMS == nil else { return false }
            if now.timeIntervalSince(entry.lastWordsAt) < Self.wordDelay { return true }
            guard let started = entry.firstAudioAt else { return false }
            return now.timeIntervalSince(started) * 1000 < entry.audioMS
        }
    }

    // MARK: Entries

    private func scoped(_ itemID: String?) -> String? {
        itemID.map { "\(connection)/\($0)" }
    }

    private func index(of key: String, isUser: Bool) -> Int? {
        entries.lastIndex { $0.key == key && $0.isUser == isUser }
    }

    /// In the order things were said, which isn't always the order they arrived.
    private var ordered: [Int] {
        entries.indices.sorted { (entries[$0].startedAt, entries[$0].id) < (entries[$1].startedAt, entries[$1].id) }
    }

    /// `ordered`, for two of them.
    private func isAfter(_ index: Int, _ other: Int) -> Bool {
        (entries[index].startedAt, entries[index].id) > (entries[other].startedAt, entries[other].id)
    }

    /// The voice's last reply. Sound without words yet is not one.
    private var lastReply: Int? {
        entries.lastIndex { !$0.isUser && Self.hasWords($0.text) } ?? entries.lastIndex { !$0.isUser }
    }

    private mutating func add(isUser: Bool, key: String?, at: Date) -> Int {
        entries.append(Entry(id: nextID, isUser: isUser, key: key, startedAt: at, lastWordsAt: at))
        nextID += 1
        return entries.count - 1
    }

    private mutating func userEntry(key: String?, at now: Date, overVoice: Bool) -> Int {
        if let key {
            if let index = index(of: key, isUser: true) { return index }
        } else if onset == nil || onset?.key != nil,
                  let index = entries.lastIndex(where: \.isUser), !entries[index].isSealed, takesBareWords(index, at: now) {
            return index
        }
        let began = onset.flatMap { $0.key == key || $0.key == nil ? $0 : nil }
        if began != nil { onset = nil }
        let voice = entries.last { !$0.isUser }
        let index = add(isUser: true, key: key, at: began?.at ?? now)
        entries[index].overVoice = began?.overVoice ?? overVoice
        entries[index].answersVoice = voice.map { Self.clean($0.text).hasSuffix("?") } ?? false
        if let request = awaited {
            awaited = nil
            // What the person began to say after Hermes had the request is something else.
            if began.map({ $0.at <= request.at }) ?? (now.timeIntervalSince(request.at) < Self.requestDelay) {
                entries[index].delegation = Delegation(taken: 0, prompt: request.prompt, isLiteral: false, isSure: request.isSure)
            }
        }
        return index
    }

    /// Words without an item id belong to the last utterance until something came after it. Then
    /// only the ones close behind do: engines write down the end of a sentence after they have
    /// begun to answer it.
    private func takesBareWords(_ index: Int, at now: Date) -> Bool {
        let isAnswered = isDelegated(index) || answeredAt(index) != nil
        return !isAnswered || now.timeIntervalSince(entries[index].lastWordsAt) < Self.trailing
    }

    /// When the voice first spoke after this was said.
    private func answeredAt(_ index: Int) -> Date? {
        let entry = entries[index]
        return entries.first { !$0.isUser && $0.startedAt >= entry.startedAt && $0.id > entry.id }?.startedAt
    }

    private mutating func voiceEntry(key: String?, at now: Date) -> Int {
        if let key {
            if let index = index(of: key, isUser: false) { return index }
        } else if let index = entries.lastIndex(where: { !$0.isUser }), !entries[index].isSealed, continues(index, at: now) {
            return index
        }
        return add(isUser: false, key: key, at: now)
    }

    /// Whether the voice's next words without an item id go on with this reply. The person's
    /// "mhm" doesn't end it, and neither do words said over a sentence that keeps going.
    private func continues(_ index: Int, at now: Date) -> Bool {
        let entry = entries[index]
        let gap = now.timeIntervalSince(entry.lastWordsAt)
        let endsSentence = Self.endsSentence(entry.text)
        if endsSentence, relays.contains(where: { $0.at > entry.lastWordsAt && $0.at <= now }) { return false }
        // An engine that sends its sound here also says when a reply ends. Until then this is it,
        // whatever the person says over it.
        if entry.firstAudioAt != nil { return true }
        let wasAnswered = entries.indices.contains {
            entries[$0].isUser && entries[$0].id > entry.id && Self.hasWords(entries[$0].text) && !isBackchannel($0)
        }
        return !wasAnswered || (gap < 1 && !endsSentence)
    }

    /// The turn is complete, so nothing the person said before it is still being written down.
    private mutating func sealUserWords(before voice: Int) {
        for index in entries.indices where entries[index].isUser && entries[index].id < entries[voice].id {
            entries[index].isSealed = true
            entries[index].isPast = true
        }
    }

    private mutating func stop(_ index: Int, heardMS: Double?, at now: Date) {
        entries[index].isSealed = true
        guard entries[index].heardMS == nil else { return }
        let played = entries[index].firstAudioAt.map { now.timeIntervalSince($0) * 1000 }
        guard let heard = heardMS ?? played else { return }
        // Played to the end: nothing was cut.
        if heard < entries[index].audioMS { entries[index].heardMS = max(0, heard) }
    }

    /// The last thing the person said, while nothing has followed it.
    private var openUserIndex: Int? {
        guard let index = ordered.last(where: { Self.hasWords(entries[$0].text) && !isBackchannel($0) }),
              entries[index].isUser, !entries[index].isFinal, !isDelegated(index) else { return nil }
        return index
    }

    // MARK: What the chat already has

    /// Hermes took a request. It is what the person said last that the message repeats, and the
    /// words just before it that the message repeats too. The voice may have put it in its own
    /// words, or taken it before the engine wrote it down: then an older utterance, already
    /// answered, is not it, and the request's own words are still to come.
    private mutating func delegate(_ prompt: String, at now: Date) {
        let prompt = Self.words(prompt)
        let order = ordered
        let said = order.indices.reversed().filter { entries[order[$0]].isUser && !isBackchannel(order[$0]) }
        let open = said.prefix { !isDelegated(order[$0]) && !entries[order[$0]].isPast }
        if let request = open.first(where: { isRequest(order[$0], prompt) }) {
            return take(order, through: request, as: prompt)
        }
        // No other words are waiting for an answer that the request could be.
        let hasUnanswered = open.contains { Self.hasWords(entries[order[$0]].text) && answeredAt(order[$0]) == nil }
        guard onset == nil, let newest = open.first, mayBeRequest(order[newest], at: now) else {
            let repeats = said.first.map { isDelegated(order[$0]) } ?? false
            let isOld = open.isEmpty || onset != nil
            awaited = AwaitedRequest(prompt: prompt, at: now, isSure: isOld && !hasUnanswered && !repeats)
            return
        }
        take(order, through: newest, as: prompt)
        if !Self.hasWords(entries[order[newest]].text) { entries[order[newest]].delegation?.isSure = !hasUnanswered }
    }

    /// The message has these words. An answered "Hi" isn't "say hi to Ana", so it takes more to
    /// tell one that the voice has already replied to.
    private func isRequest(_ index: Int, _ prompt: [String]) -> Bool {
        let words = Self.words(entries[index].text)
        guard !words.isEmpty else { return false }
        guard answeredAt(index) != nil else { return Self.share(of: words, in: prompt) >= 0.6 }
        return (words.count >= 3 || words.count * 2 >= prompt.count) && Self.share(of: words, in: prompt) >= 0.8
    }

    /// Whether a request in the voice's own words can be this. "Let me check" comes just before
    /// Hermes is asked; a reply further back was the answer.
    private func mayBeRequest(_ index: Int, at now: Date) -> Bool {
        guard Self.hasWords(entries[index].text), let answered = answeredAt(index) else { return true }
        return now.timeIntervalSince(answered) < Self.trailing
    }

    /// A request can span several utterances: `last`, and the ones just before it that the message
    /// repeats.
    private mutating func take(_ order: [Int], through last: Int, as prompt: [String]) {
        entries[order[last]].delegation = Self.delegation(of: entries[order[last]].text, in: prompt)
        for index in order[..<last].reversed() {
            guard entries[index].isUser, entries[index].delegation == nil else { break }
            let words = Self.words(entries[index].text)
            guard !words.isEmpty, Self.share(of: words, in: prompt) >= 0.6 else { break }
            entries[index].delegation = Self.delegation(of: entries[index].text, in: prompt)
        }
    }

    /// The chat has this as a message to Hermes. Words that came after a message they may not
    /// belong to count only when they are about the same thing: twice is better than not at all.
    private func isDelegated(_ index: Int) -> Bool {
        guard let delegation = entries[index].delegation else { return false }
        guard delegation.taken == 0, !delegation.isSure else { return true }
        let words = Self.words(entries[index].text)
        guard !words.isEmpty else { return true }
        let common = Set(words).intersection(delegation.prompt)
        return common.count * 2 >= Set(words).count || common.count * 2 >= Set(delegation.prompt).count
    }

    private static func delegation(of text: String, in prompt: [String]) -> Delegation {
        let words = words(text)
        return Delegation(taken: words.isEmpty ? 0 : text.count, prompt: prompt, isLiteral: contains(prompt, words))
    }

    /// The engine heard the utterance anew. What Hermes took stays the same words of it, or all of
    /// it when they changed: the message stands for what was said.
    private mutating func rewrite(_ index: Int, as text: String) {
        if let taken = entries[index].delegation?.taken, taken > 0 {
            let old = Self.letters(String(entries[index].text.prefix(taken))), new = Self.letters(text)
            var count = 0, end = text.startIndex
            while count < old.count, end < text.endIndex {
                if text[end].isLetter || text[end].isNumber { count += 1 }
                end = text.index(after: end)
            }
            entries[index].delegation?.taken = new.hasPrefix(old) ? text.distance(from: text.startIndex, to: end) : text.count
        }
        entries[index].text = text
    }

    /// The words to show for an entry: what was heard of a reply that was cut off, and what the
    /// person added after Hermes had taken the rest.
    private func text(at index: Int) -> String {
        let entry = entries[index]
        if let delegation = entry.delegation, isDelegated(index) {
            // The words came after the message made from them.
            guard delegation.taken > 0 else { return "" }
            let added = Self.clean(Self.added(to: entry.text, after: delegation.taken))
            let words = Self.words(added)
            if words.allSatisfy(delegation.prompt.contains) { return "" }
            // The end of a sentence the voice has already put in its own words.
            return !delegation.isLiteral && words.count <= Self.sentenceEnd ? "" : added
        }
        if let heard = entry.heardMS, entry.audioMS > 0 {
            return Self.head(Self.clean(entry.text), share: heard / entry.audioMS)
        }
        return Self.clean(entry.text)
    }

    /// The text past `count` characters, from the start of the word they end in when it went on.
    private static func added(to text: String, after count: Int) -> String {
        guard text.count > count else { return "" }
        var start = text.index(text.startIndex, offsetBy: count)
        let rest = text[start...]
        guard hasWords(String(rest)) else { return "" }
        while start > text.startIndex, !canBreak(text, at: start) { start = text.index(before: start) }
        return String(text[start...])
    }

    /// "Mhm" while the voice talks isn't a turn. After a question it is the answer, so it stays.
    private func isBackchannel(_ index: Int) -> Bool {
        let entry = entries[index]
        guard entry.isUser, entry.overVoice, !entry.answersVoice else { return false }
        let words = Self.words(entry.text)
        return !words.isEmpty && words.count <= 3 && (words.allSatisfy(Self.fillers.contains) || Self.nods.contains(words.joined(separator: " ")))
    }

    private static let fillers: Set<String> = [
        "mhm", "mm", "mmm", "mmhm", "mmhmm", "hm", "hmm", "uh", "huh", "uhhuh", "um", "ah", "aha", "oh",
        "yeah", "yep", "yup", "ok", "okay", "right", "sure",
    ]
    private static let nods: Set<String> = ["i see", "got it", "oh i see", "makes sense", "all right"]

    /// The voice reading out what the chat shows. A reply in its own words stays a line.
    private func isReadAloud(_ index: Int) -> Bool {
        let entry = entries[index]
        guard !entry.isUser else { return false }
        let relayed = relays.filter { entry.startedAt >= $0.at.addingTimeInterval(-1) && entry.startedAt <= $0.until }.flatMap(\.words)
        guard !relayed.isEmpty else { return false }
        let words = Self.words(entry.text)
        return words.count < 4 ? Self.contains(relayed, words) : Self.share(of: words, in: relayed) >= 0.6
    }

    // MARK: Words

    /// The reply's words up to where the voice has got to, and whether the last one is all there.
    private func spokenSoFar(_ index: Int, at now: Date) -> (words: String, isWhole: Bool) {
        let entry = entries[index]
        let text = Self.clean(entry.text)
        // A second ahead of the estimate: a caption that trails the voice reads as broken.
        guard let started = entry.firstAudioAt, entry.audioMS > 0 else { return (text, endsWhole(index, at: now)) }
        let share = (now.timeIntervalSince(started) + 1) * 1000 / entry.audioMS
        guard share < 1 else { return (text, endsWhole(index, at: now)) }
        let spoken = Self.head(text, share: share, ellipsis: false)
        // Cut between words, except in a script without spaces, where it may be inside one.
        return (spoken, spoken.last.map { !Self.isUnspaced($0) } ?? true)
    }

    /// Whether an utterance's last word is all there: the engine is done with it, went on to a
    /// space, or has sent nothing for longer than the rest of a word takes.
    private func endsWhole(_ index: Int, at now: Date) -> Bool {
        let entry = entries[index]
        return entry.isFinal || entry.isSealed || entry.text.last?.isWhitespace == true
            || now.timeIntervalSince(entry.lastWordsAt) >= Self.wordDelay
    }

    static func hasWords(_ text: String) -> Bool { SpokenAnswers.hasWords(text) }

    static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" || $0 == "-") }
            .map { $0.filter { $0.isLetter || $0.isNumber } }
            .filter { !$0.isEmpty }
    }

    private static func letters(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = clean(text).last else { return true }
        return ".!?…。！？".contains(last)
    }

    private static func contains(_ words: [String], _ run: [String]) -> Bool {
        guard !run.isEmpty, run.count <= words.count else { return false }
        return (0...(words.count - run.count)).contains { Array(words[$0..<($0 + run.count)]) == run }
    }

    /// How much of `words` is in `other` in the same order: the share of its word pairs found there.
    private static func share(of words: [String], in other: [String]) -> Double {
        guard words.count > 1 else { return contains(other, words) ? 1 : 0 }
        let pairs = Set(zip(other, other.dropFirst()).map { "\($0) \($1)" })
        let own = zip(words, words.dropFirst()).map { "\($0) \($1)" }
        return Double(own.count(where: pairs.contains)) / Double(own.count)
    }

    /// The end of `text`, starting at a word.
    public static func tail(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 0 else { return text }
        var start = text.index(text.endIndex, offsetBy: -limit)
        while start < text.endIndex, !canBreak(text, at: start) { start = text.index(after: start) }
        return clean(String(text[start...]))
    }

    /// The first `share` of `text`, ending at a word.
    static func head(_ text: String, share: Double, ellipsis: Bool = true) -> String {
        guard share < 1 else { return text }
        var end = text.index(text.startIndex, offsetBy: Int(Double(text.count) * max(0, share)))
        while end > text.startIndex, !canBreak(text, at: end) { end = text.index(before: end) }
        let words = clean(String(text[..<end]))
        return words.isEmpty || !ellipsis ? words : words + "…"
    }

    private static func canBreak(_ text: String, at index: String.Index) -> Bool {
        guard index > text.startIndex, index < text.endIndex else { return true }
        let before = text[text.index(before: index)], after = text[index]
        return before.isWhitespace || after.isWhitespace || (isUnspaced(before) && isUnspaced(after))
    }

    /// Scripts written without spaces between words (Thai, Khmer, Japanese, Chinese), where a line
    /// can end after any character.
    private static func isUnspaced(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return switch value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3000...0x30FF, 0x3400...0x9FFF,
             0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF: true
        default: false
        }
    }
}

// MARK: - What each engine's events mean

extension LiveVoiceCallTranscript.Event {
    /// GPT-Live, either dialect, from the raw event. A delegation comes with its prompt later, from
    /// the session.
    public init?(voiceLive raw: JSONValue) {
        let event = VoiceLiveWire.decode(raw)
        let itemID = event["item_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        switch event["type"]?.stringValue {
        case "session.started":
            self = .connected
        case "input_audio_buffer.speech_started":
            self = .userSpeechStarted(itemID: itemID)
        case "session.input_transcript.delta":
            var span: LiveVoiceCallTranscript.Span?
            if let start = event["start_ms"]?.truncatedIntValue, let end = event["end_ms"]?.truncatedIntValue {
                span = .init(startMS: start, endMS: end)
            }
            self = .userWords(event["delta"]?.stringValue ?? "", itemID: itemID, span: span)
        case "session.output_transcript.delta":
            self = .voiceWords(event["delta"]?.stringValue ?? "", itemID: itemID)
        default:
            return nil
        }
    }

    /// Grok Voice and ElevenLabs. Interruptions come from the player, which knows what was heard.
    public init?(socket event: RealtimeSocketWire.InboundEvent, outputSampleRate: Double) {
        switch event {
        case .sessionCreated: self = .connected
        case .speechStarted(let itemID, _): self = .userSpeechStarted(itemID: itemID)
        case .inputTranscriptDelta(let itemID, let delta): self = .userWords(delta, itemID: itemID)
        case .inputTranscriptUpdated(let itemID, let transcript): self = .userHypothesis(transcript, itemID: itemID)
        case .inputTranscriptCompleted(let itemID, let transcript): self = .userFinal(transcript, itemID: itemID)
        case .outputTranscriptDelta(let itemID, let delta): self = .voiceWords(delta, itemID: itemID)
        case .outputTranscriptDone(let itemID, let transcript): self = .voiceFinal(transcript, itemID: itemID)
        case .outputAudioDelta(let itemID, let pcm16):
            self = .voiceAudio(milliseconds: Self.milliseconds(pcm16, sampleRate: outputSampleRate), itemID: itemID)
        default: return nil
        }
    }

    /// Gemini Live, whose words carry no item ids.
    public init?(gemini event: GeminiLiveWire.InboundEvent) {
        switch event {
        case .setupComplete: self = .connected
        case .inputTranscription(let text): self = .userWords(text, itemID: nil)
        case .outputTranscription(let text): self = .voiceWords(text, itemID: nil)
        case .outputAudio(let pcm16, let sampleRate):
            self = .voiceAudio(milliseconds: Self.milliseconds(pcm16, sampleRate: Double(sampleRate)), itemID: nil)
        case .interrupted: self = .voiceInterrupted(itemID: nil, heardMS: nil)
        case .turnComplete: self = .voiceTurnEnded
        default: return nil
        }
    }

    private static func milliseconds(_ pcm16: Data, sampleRate: Double) -> Double {
        guard sampleRate > 0 else { return 0 }
        return Double(pcm16.count / 2) / sampleRate * 1000
    }
}

// MARK: - In the call's lines

extension LiveVoiceCallTranscript {
    /// The id a spoken line has among the call's lines, apart from the chat's own.
    public static func callLineID(_ id: Int) -> String { "spoken-\(id)" }

    /// `lines` as the call's own, timed from its start.
    public func callLines(from callStart: Date?) -> [CallLine] {
        lines.map {
            CallLine(id: Self.callLineID($0.id), isUser: $0.isUser, text: $0.text,
                     offset: CallTranscript.offset(of: $0.at, in: callStart))
        }
    }
}

extension LiveVoiceCallTranscript.Caption {
    /// The caption line being said now (`docs/voice.md` §4.3a). The voice's words win while it
    /// talks: the person's, said over it, are a line of their own just above. `replyID` is the
    /// chat's reply, whose line the voice reads out. Once the voice is quiet its words are one of
    /// the call's earlier lines, not the one being said.
    public func liveLine(voiceIsTalking: Bool, replyID: String?, locale: Locale? = nil) -> CaptionLine? {
        let said = voiceIsTalking ? CaptionWords.whole(voice, isFinal: voiceIsWhole, locale: locale) : ""
        // Without a whole word yet the reply still takes its line, empty, so half of one never shows.
        if voiceIsTalking, !voice.isEmpty {
            let id = voiceLine.map(LiveVoiceCallTranscript.callLineID) ?? replyID ?? "live"
            return CaptionLine(id: id, isUser: false, settled: said, isLive: true)
        }
        let heard = CaptionWords.whole(userOutsideChat, isFinal: userIsWhole, locale: locale)
        guard let userLine, SpokenAnswers.hasWords(heard) else { return nil }
        return CaptionLine(id: LiveVoiceCallTranscript.callLineID(userLine), isUser: true, settled: heard, isLive: true)
    }
}

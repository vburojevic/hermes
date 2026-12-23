import Foundation
import HermesMarkdown
import NaturalLanguage

/// One line of a call (`docs/voice.md` §4.3b, §4.3d): what one side said, when in the call, and
/// for the Bot the work its turn did before it answered. The live Transcript, the captions and
/// the call's card in the chat all read these; a `CallRecord` keeps them on the device.
public struct CallLine: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var isUser: Bool
    public var text: String
    /// Seconds into the call; nil when the time isn't known.
    public var offset: TimeInterval?
    /// The steps the Bot's turn ran before these words (`transcriptStepRow`).
    public var work: CallWork?
    /// Seconds into the call when that work was over and the words after it could begin; nil
    /// without work, or while a step still runs.
    public var wordsOffset: TimeInterval?

    public init(id: String, isUser: Bool, text: String, offset: TimeInterval? = nil, work: CallWork? = nil,
                wordsOffset: TimeInterval? = nil) {
        self.id = id
        self.isUser = isUser
        self.text = text
        self.offset = offset
        self.work = work
        self.wordsOffset = wordsOffset
    }

    private static let wordsSuffix = "-words"

    /// The chat turn this line shows: its own id, also for words that `parted` from their steps.
    public var turnID: String {
        id.hasSuffix(Self.wordsSuffix) ? String(id.dropLast(Self.wordsSuffix.count)) : id
    }

    /// The turn as two lines, its steps when they started and its words when they began, for a
    /// call that said something in between. The steps keep the turn's id, which opens it in the
    /// chat. Nil without both.
    var parted: (steps: CallLine, words: CallLine)? {
        guard work != nil, !text.isEmpty, let wordsOffset else { return nil }
        return (CallLine(id: id, isUser: isUser, text: "", offset: offset, work: work),
                CallLine(id: id + Self.wordsSuffix, isUser: isUser, text: text, offset: wordsOffset))
    }

    /// The line for one of the call's turns: the person's words, or the Bot's spoken answer with
    /// the work before it. Nil for a turn that has nothing to show yet.
    public static func of(_ turn: AssistantTurn, spoken: String, callStart: Date?) -> CallLine? {
        let work = CallWork.of(turn)
        let text = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || work != nil else { return nil }
        return CallLine(id: turn.id, isUser: false, text: text,
                        offset: CallTranscript.offset(of: turn.startedAt, in: callStart), work: work,
                        wordsOffset: CallTranscript.offset(of: CallWork.end(of: turn), in: callStart))
    }
}

/// The steps one turn of a call ran (`transcriptStepRow`): its tool glyph (`hammer` when it ran
/// several kinds), a title and "2 steps · 14 s".
public struct CallWork: Hashable, Sendable, Codable {
    public var title: String
    public var symbol: String
    public var steps: Int
    public var duration: TimeInterval
    public var isRunning: Bool
    /// When the running step started, so its time counts up.
    public var runningSince: Date?
    /// The title once the running step is over ("Ran a command"), so a call that ends mid-step
    /// can keep it as done; nil when nothing runs.
    public var doneTitle: String?

    public init(title: String, symbol: String, steps: Int, duration: TimeInterval, isRunning: Bool = false,
                runningSince: Date? = nil, doneTitle: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.steps = steps
        self.duration = duration
        self.isRunning = isRunning
        self.runningSince = runningSince
        self.doneTitle = doneTitle
    }

    /// The work as it stands once the call is over at `end`: a step still running counts as
    /// done, its time up to `end` added, so the call's card never counts up for good.
    public func settled(at end: Date) -> CallWork {
        guard isRunning else { return self }
        var work = self
        work.isRunning = false
        work.title = doneTitle ?? title
        work.doneTitle = nil
        if let since = runningSince { work.duration += max(0, end.timeIntervalSince(since)) }
        work.runningSince = nil
        return work
    }

    /// The tool steps of `turn`, without the plan's checklist; nil when it ran none.
    public static func of(_ turn: AssistantTurn) -> CallWork? {
        let tools = turn.steps.compactMap { step -> ToolActivity? in
            guard case .tool(let tool) = step, !ToolDescriptor.isPlanTool(tool.name) else { return nil }
            return tool
        }
        guard let last = tools.last else { return nil }
        let running = tools.last { $0.status == .running }
        let names = Set(tools.map(\.name))
        let descriptor = ToolDescriptor.describe((running ?? last).name)
        let title = running == nil ? descriptor.doneTitle : descriptor.activeTitle
        return CallWork(
            title: title,
            symbol: names.count == 1 ? descriptor.symbol : "hammer",
            steps: tools.count,
            duration: tools.reduce(0) { $0 + ($1.duration ?? 0) },
            isRunning: running != nil,
            runningSince: running?.startedAt,
            doneTitle: running == nil ? nil : descriptor.doneTitle
        )
    }

    /// When the last of `turn`'s steps was over; nil when it ran none, one still runs or its time
    /// isn't known.
    static func end(of turn: AssistantTurn) -> Date? {
        var end: Date?
        for case .tool(let tool) in turn.steps {
            guard tool.status != .running, let start = tool.startedAt, let duration = tool.duration else { return nil }
            end = max(end ?? .distantPast, start.addingTimeInterval(duration))
        }
        return end
    }

    /// "2 steps · 14 s", "1 step · 1 min 4 s"; while running, the steps alone (the view counts
    /// the time up).
    public var detail: String {
        let count = steps == 1 ? String(localized: "1 step") : String(localized: "\(steps) steps")
        guard !isRunning, duration >= 1 else { return count }
        return "\(count) · \(CallTranscript.length(duration))"
    }
}

/// The call as text and times (`docs/voice.md` §4.3b).
public enum CallTranscript {
    /// Seconds from the call's start to `date`, never below zero; nil when either is unknown.
    public static func offset(of date: Date?, in callStart: Date?) -> TimeInterval? {
        guard let date, let callStart else { return nil }
        return max(0, date.timeIntervalSince(callStart))
    }

    /// When in the call: "0:12", "1:02", "12:40".
    public static func time(_ offset: TimeInterval) -> String {
        Waveform.time(offset)
    }

    /// A length: "14 s", "1 min 4 s", "6 min 12 s".
    public static func length(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        let minutes = whole / 60, rest = whole % 60
        guard minutes > 0 else { return String(localized: "\(rest) s") }
        return rest == 0 ? String(localized: "\(minutes) min") : String(localized: "\(minutes) min \(rest) s")
    }

    /// The whole call to copy, one line each: "You (0:12): How full is the NAS?", and a turn's
    /// steps on their own line before its words ("[Ran a command · 2 steps · 14 s]").
    public static func text(_ lines: [CallLine], speaker: String, you: String = String(localized: "You")) -> String {
        lines.flatMap { line -> [String] in
            var out: [String] = []
            if let work = line.work { out.append("[\(work.title) · \(work.detail)]") }
            guard !line.text.isEmpty else { return out }
            let who = line.isUser ? you : speaker
            let when = line.offset.map { " (\(time($0)))" } ?? ""
            out.append("\(who)\(when): \(line.text)")
            return out
        }
        .joined(separator: "\n")
    }

    /// The lines as the call left them at `end` (§4.3d): work still running is settled, so the
    /// card the call leaves in the chat shows it done.
    public static func settled(_ lines: [CallLine], at end: Date) -> [CallLine] {
        lines.map { line in
            guard let work = line.work, work.isRunning else { return line }
            var line = line
            line.work = work.settled(at: end)
            return line
        }
    }

    /// The rows that are never part of a call, by id (§4.1b): a message from a routine, another Bot
    /// or automation, and the turn that answers it. Nobody said that message in the call and its
    /// reply isn't read out, so both stay in the chat alone. `previous` is the row before the
    /// first one, when `rows` is a window on the chat.
    public static func outsiders(in rows: [TranscriptItem], after previous: TranscriptItem? = nil) -> Set<String> {
        func isFromSomeoneElse(_ row: TranscriptItem?) -> Bool {
            if case .user(let entry)? = row { !entry.isFromPerson } else { false }
        }
        var outsiders: Set<String> = []
        var answersSomeoneElse = isFromSomeoneElse(previous)
        for row in rows {
            // Only the turn right after a message answers it, as in `Delivery.answering(in:)`.
            if case .assistant = row, answersSomeoneElse { outsiders.insert(row.id) }
            answersSomeoneElse = isFromSomeoneElse(row)
            if answersSomeoneElse { outsiders.insert(row.id) }
        }
        return outsiders
    }

    /// The chat's rows that belong to the call (§4.3b): what the person said or typed since `since`
    /// and the Bot's turns, `spoken` giving a turn's words as said aloud, without the `outsiders`.
    public static func lines(of rows: [TranscriptItem], since: Date, callStart: Date?,
                             spoken: (AssistantTurn) -> String) -> [CallLine] {
        let outsiders = Self.outsiders(in: rows)
        var lines: [CallLine] = []
        for row in rows where !outsiders.contains(row.id) {
            switch row {
            case .user(let entry):
                guard (entry.timestamp ?? .now) >= since else { continue }
                lines.append(CallLine(id: entry.id, isUser: true, text: entry.text,
                                      offset: offset(of: entry.timestamp, in: callStart)))
            case .assistant(let turn):
                guard (turn.startedAt ?? .now) >= since,
                      let line = CallLine.of(turn, spoken: spoken(turn), callStart: callStart) else { continue }
                lines.append(line)
            default:
                continue
            }
        }
        return lines
    }

    /// The chat's lines and the ones only spoken (§4.1b), in the order they were said. Each side
    /// keeps its own order, and a line without a time stays behind the one before it. A turn that
    /// something was said during (the questions it asked, small talk while it worked) shows its
    /// steps before that and its words after it.
    public static func merged(chat: [CallLine], spoken: [CallLine]) -> [CallLine] {
        guard !spoken.isEmpty else { return chat }
        var merged: [CallLine] = []
        merged.reserveCapacity(chat.count + spoken.count)
        var rest = spoken[...]
        func takeSpoken(upTo offset: TimeInterval) {
            while let next = rest.first, (next.offset ?? 0) <= offset { merged.append(rest.removeFirst()) }
        }
        for line in chat {
            if let offset = line.offset { takeSpoken(upTo: offset) }
            if let (steps, words) = line.parted, let offset = words.offset, let next = rest.first, (next.offset ?? 0) <= offset {
                merged.append(steps)
                takeSpoken(upTo: offset)
                merged.append(words)
            } else {
                merged.append(line)
            }
        }
        return merged + rest
    }

    /// How many lines the call's card shows before "Show all 18 lines" (§4.3d).
    public static let cardPreviewCount = 6

    /// The lines the call's card shows (§4.3d): the first `cardPreviewCount`, or all of them once
    /// "Show all" was tapped, and how many are still folded away.
    public static func preview(_ lines: [CallLine], showsAll: Bool) -> (lines: [CallLine], hidden: Int) {
        guard !showsAll, lines.count > cardPreviewCount else { return (lines, 0) }
        return (Array(lines.prefix(cardPreviewCount)), lines.count - cardPreviewCount)
    }

    /// The card's engine tag (`callEngineTag`, §4.3d): the live engine the call ended on, or
    /// Hermes Voice; a call that moved from one to another names both ("GPT-Live → Hermes Voice").
    public static func engineTag(started: String?, ended: String?, hermesVoice: String = String(localized: "Hermes Voice")) -> String {
        let last = ended ?? hermesVoice
        guard let started, started != last else { return last }
        return "\(started) → \(last)"
    }
}

/// A caption line (`talkCaptions`, `docs/voice.md` §4.3a): one side's words, settled then still
/// changing (lighter).
public struct CaptionLine: Identifiable, Hashable, Sendable {
    public var id: String
    public var isUser: Bool
    public var settled: String
    public var unsettled: String
    /// The line being said now: the large one.
    public var isLive: Bool

    public init(id: String, isUser: Bool, settled: String, unsettled: String = "", isLive: Bool = false) {
        self.id = id
        self.isUser = isUser
        self.settled = settled
        self.unsettled = unsettled
        self.isLive = isLive
    }

    public var text: String { settled + unsettled }
}

/// Which lines the captions show (`docs/voice.md` §4.3a).
public enum CallCaptions {
    /// The call's last `limit` lines, oldest first, ending with the live line. The turn the live
    /// line belongs to (the reply being said, the words being heard) is already in the call's
    /// lines, so it shows once, as the live line.
    public static func lines(history: [CallLine], live: CaptionLine?, limit: Int) -> [CaptionLine] {
        var lines = earlier(history, live: live).filter { !$0.text.isEmpty }
            .map { CaptionLine(id: $0.turnID, isUser: $0.isUser, settled: $0.text) }
        if let live, !live.text.isEmpty { lines.append(live) }
        return Array(lines.suffix(max(0, limit)))
    }

    /// The call's lines before the live one (§4.3b): the turn being said or heard leaves its
    /// words to the live line and keeps its steps, which come before them.
    public static func earlier(_ history: [CallLine], live: CaptionLine?) -> [CallLine] {
        guard let live else { return history }
        func stepsOnly(_ line: CallLine) -> CallLine? {
            line.work.map { _ in CallLine(id: line.id, isUser: line.isUser, text: "", offset: line.offset, work: line.work) }
        }
        var lines = history.compactMap { $0.turnID == live.id ? stepsOnly($0) : $0 }
        // Found by its id: a line before it with words it repeats is another one.
        guard !history.contains(where: { $0.turnID == live.id }) else { return lines }
        if let index = lines.lastIndex(where: { !$0.text.isEmpty }), lines[index].isUser == live.isUser,
           live.text.isEmpty || sameTurn(lines[index].text, live.text) {
            if let steps = stepsOnly(lines[index]) { lines[index] = steps } else { lines.remove(at: index) }
        }
        return lines
    }

    /// The line Hermes Voice is saying (§4.3a): the reply's sentences up to the one being heard,
    /// then the next, under the reply's turn. What the call itself asks out loud is a line of its
    /// own already (`spoken`, §4.1b), so it shows under that line's id and never among the reply's
    /// words.
    public static func hermesVoiceLine(said: [SpokenSentence], next: SpokenSentence?, turnID: String?,
                                       spoken: [CallLine]) -> CaptionLine? {
        func ownLine(_ sentence: SpokenSentence) -> CallLine? {
            // Only a sentence from no place in a reply can be the call's own.
            guard sentence.range.isEmpty else { return nil }
            return spoken.last { !$0.isUser && letters($0.text) == letters(sentence.text) }
        }
        guard let current = said.last else { return nil }
        if let line = ownLine(current) {
            return CaptionLine(id: line.id, isUser: false, settled: joined([current.text]), isLive: true)
        }
        let words = joined(said.filter { ownLine($0) == nil }.map(\.text))
        let rest = next.flatMap { ownLine($0) == nil ? " " + joined([$0.text]) : nil } ?? ""
        return CaptionLine(id: turnID ?? "live", isUser: false, settled: words, unsettled: rest, isLive: true)
    }

    /// The latest line of each side, in the order they were said (the panel, §4.3a).
    public static func latestOfEachSide(_ lines: [CaptionLine]) -> [CaptionLine] {
        let you = lines.last { $0.isUser }
        let bot = lines.last { !$0.isUser }
        return lines.filter { $0.id == you?.id || $0.id == bot?.id }
    }

    /// A reply's spoken sentences as one caption. A heading or a list item is a sentence of its
    /// own with no stop of its own; joined bare, "The plan" and "Turn on complete checking" would
    /// read as one run-on line, so each gets a period unless it already ends in one. A reply still
    /// streaming leaves its last sentence open (`closesLast: false`): it may not be whole yet.
    public static func joined(_ sentences: [String], closesLast: Bool = true) -> String {
        let sentences = sentences.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return sentences.enumerated()
            .map { index, text in
                endsSentence(text) || !closesLast && index == sentences.count - 1 ? text : text + "."
            }
            .joined(separator: " ")
    }

    private static func endsSentence(_ text: String) -> Bool {
        // A closing quote or bracket keeps the stop inside it: "…done." and (…ready!) both end.
        var rest = Substring(text)
        while let last = rest.last, "\"'”’)]»".contains(last) { rest = rest.dropLast() }
        return rest.last.map { ".!?:;…。！？".contains($0) } ?? false
    }

    /// Whether two texts are the same turn as it grows: one starts with, or holds, the other,
    /// ignoring case, spaces and punctuation.
    static func sameTurn(_ a: String, _ b: String) -> Bool {
        let a = letters(a), b = letters(b)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a.contains(b) || b.contains(a)
    }

    private static func letters(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}

/// Whether the live Transcript stays on its latest line (`docs/voice.md` §4.3b). Only the reader
/// scrolling up stops it, by finger, wheel, keyboard or VoiceOver; words arriving or the sheet
/// changing size move the end away without anyone scrolling. Reaching the end starts it again.
public struct LatestFollower: Equatable, Sendable {
    /// Where the scroll view is.
    public struct Place: Equatable, Sendable {
        public var offset: Double
        public var content: Double
        public var container: Double

        public init(offset: Double, content: Double, container: Double) {
            self.offset = offset
            self.content = content
            self.container = container
        }

        /// The last line shows, give or take a line of text.
        public var isAtEnd: Bool { offset + container >= content - 24 }
    }

    public private(set) var follows = true
    private var last: Place?

    public init() {}

    public mutating func moved(to place: Place) {
        defer { last = place }
        if place.isAtEnd {
            follows = true
        } else if let last, place.offset < last.offset, place.content >= last.content, place.container == last.container {
            // Content that shrinks and a sheet that grows pull the offset back too; growth never does.
            follows = false
        }
    }
}

/// Words, never letters (`docs/voice.md` §4.3a): a live transcript grows by deltas that can end
/// inside a word, so a caption shows whole words only and the last piece waits for the next
/// delta or the turn's end.
public enum CaptionWords {
    /// `text` up to its last whole word. A final text shows whole; one that ends after a space or
    /// punctuation is whole already; otherwise its last word (as the language's tokenizer finds
    /// it, so Japanese, Chinese and Thai work too) waits.
    public static func whole(_ text: String, isFinal: Bool, locale: Locale? = nil) -> String {
        guard !isFinal, let lastScalar = text.unicodeScalars.last else { return text }
        guard CharacterSet.alphanumerics.contains(lastScalar) else { return text }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        if let language = locale?.language.languageCode?.identifier {
            tokenizer.setLanguage(NLLanguage(rawValue: language))
        }
        var lastWord: Range<String.Index>?
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            lastWord = range
            return true
        }
        guard let lastWord, lastWord.upperBound == text.endIndex else { return text }
        var kept = String(text[..<lastWord.lowerBound])
        while kept.last?.isWhitespace == true { kept.removeLast() }
        return kept
    }
}

/// The rings around the face (`talkRings`, `docs/voice.md` §4.3e): a level smoothed 120 ms
/// rising and 300 ms falling, and what it does to each ring.
public struct RingMotion: Sendable, Equatable {
    public static let rise: TimeInterval = 0.12
    public static let fall: TimeInterval = 0.30
    public static let restScale = 1.0
    public static let restOpacity = 0.16
    /// At most 30 frames a second.
    public static let frameInterval: TimeInterval = 1.0 / 30

    public private(set) var level: Double = 0

    public init(level: Double = 0) {
        self.level = min(1, max(0, level))
    }

    /// Moves toward `target` (0…1) over `elapsed` seconds.
    public mutating func follow(_ target: Double, elapsed: TimeInterval) {
        let target = min(1, max(0, target.isNaN ? 0 : target))
        let constant = target > level ? Self.rise : Self.fall
        let step = 1 - exp(-max(0, elapsed) / constant)
        level += (target - level) * step
        if abs(target - level) < 0.001 { level = target }
    }

    /// The rings sit still: the level has come all the way down (or there's none, under Reduce
    /// Motion), so with nothing to follow the call can stop drawing them.
    public static func isAtRest(_ level: Double?) -> Bool {
        (level ?? 0) == 0
    }

    /// The scale of ring `index` (0 the inner) of `count`: 1.0 at rest, up to 1.08 for the outer.
    public static func scale(ring index: Int, of count: Int, level: Double) -> Double {
        let share = Double(index + 1) / Double(max(1, count))
        return 1 + 0.08 * share * min(1, max(0, level))
    }

    /// The rings' opacity: 0.10 when quiet, up to 0.28.
    public static func opacity(level: Double) -> Double {
        0.10 + 0.18 * min(1, max(0, level))
    }
}

/// Dragging along a voice message's waveform (`voiceMessageScrubbing`, `docs/voice.md` §2).
public enum WaveformScrub {
    /// The heights the three bars nearest the playhead rise to.
    public static let lifted: [Double] = [24, 22, 18]

    /// The share of the clip (0…1) under `x` on a waveform `width` wide.
    public static func fraction(at x: Double, width: Double) -> Double {
        min(1, max(0, x / max(1, width)))
    }

    /// The height of bar `index` of `count` (`own` its height from the level) with the playhead
    /// at `fraction`: the nearest bar rises to 24 pt, the next two to 22 and 18, and a bar taller
    /// than that keeps its own.
    public static func height(bar index: Int, of count: Int, own: Double, playhead fraction: Double) -> Double {
        guard count > 0 else { return own }
        func distance(_ bar: Int) -> Double { abs((Double(bar) + 0.5) / Double(count) - fraction) }
        // Only the bars around the playhead can be among the nearest three.
        let near = Int(fraction * Double(count))
        let ranked = (max(0, near - 3)...min(count - 1, near + 3)).sorted { distance($0) < distance($1) }
        guard let rank = ranked.prefix(lifted.count).firstIndex(of: index) else { return own }
        return max(own, lifted[rank])
    }

    /// A haptic the playhead earns moving from `old` to `new` seconds in a clip `duration` long:
    /// a firmer one at either end, a light one at each whole second crossed.
    public enum Tick: Equatable, Sendable { case none, second, end }

    public static func tick(from old: TimeInterval, to new: TimeInterval, duration: TimeInterval) -> Tick {
        guard old != new else { return .none }
        if (new <= 0 && old > 0) || (new >= duration && old < duration) { return .end }
        return Int(old.rounded(.down)) != Int(new.rounded(.down)) ? .second : .none
    }
}

/// The Listen bar's progress (`listenBar`, `docs/voice.md` §3), counted in sentences.
public enum ListenProgress {
    /// 0…1 read, with `sentence` the one being read (0-based) of `count`.
    public static func fraction(sentence: Int?, count: Int) -> Double {
        guard count > 0, let sentence else { return 0 }
        return min(1, max(0, Double(sentence) / Double(count)))
    }

    /// "4 of 12": the sentence being read, counted from one.
    public static func label(sentence: Int?, count: Int) -> String? {
        guard count > 0, let sentence else { return nil }
        return String(localized: "\(min(count, sentence + 1)) of \(count)")
    }

    /// The sentence a click or drag at `x` on a line `width` wide goes to.
    public static func sentence(at x: Double, width: Double, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(count - 1, Int(WaveformScrub.fraction(at: x, width: width) * Double(count)))
    }
}

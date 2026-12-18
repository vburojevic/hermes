import Foundation

/// What a finished turn that used tools and wrote no reply did, in one line from its steps: "Ran
/// the tests and a command · no reply" (`docs/chat.md` §1, 2). A bare "Worked for 6s · 2 tools"
/// read as if a reply were missing. The line never stands in for a reply: it says there was none.
public enum WorkLine {
    /// How many kinds of work the line names before "and N more".
    static let namedKinds = 2

    /// The line for `turn`, or nil when it isn't such a turn: one still running, one with a reply,
    /// with words it said along the way, or with no tools. A Bot that answered with a silence
    /// marker (`keptQuiet`) chose not to reply: the line says none was needed.
    public static func text(for turn: AssistantTurn) -> String? {
        guard turn.state == .complete, turn.answer.isEmpty, turn.audio.isEmpty else { return nil }
        let said = turn.steps.contains { if case .narration(_, let text) = $0 { !text.isEmpty } else { false } }
        guard !said else { return nil }
        let phrases = self.phrases(turn.steps)
        guard !phrases.isEmpty else { return nil }
        let ending = turn.keptQuiet ? String(localized: "no reply needed") : String(localized: "no reply")
        return "\(sentence(phrases)) · \(ending)"
    }

    /// One phrase per kind of work, in the order the turn first did each: "ran 2 commands".
    static func phrases(_ steps: [AssistantStep]) -> [String] {
        var order: [(kind: String, tool: String)] = []
        var counts: [String: Int] = [:]
        for step in steps {
            let kind: String, tool: String
            switch step {
            case .tool(let call): (kind, tool) = (self.kind(of: call), call.name)
            case .subagent: (kind, tool) = ("helpers", "delegate_task")
            case .reasoning, .narration: continue
            }
            if counts[kind] == nil { order.append((kind, tool)) }
            counts[kind, default: 0] += 1
        }
        return order.map { phrase(kind: $0.kind, tool: $0.tool, count: counts[$0.kind] ?? 1) }
    }

    /// Commands are named by what they ran when it's plain ("Tests"), else by their tool.
    static func kind(of tool: ToolActivity) -> String {
        if tool.name == "terminal", let command = tool.startedCommand {
            switch ProcessNaming.name(for: command) {
            case String(localized: "Tests"): return "tests"
            case String(localized: "Build"), String(localized: "Release build"): return "build"
            default: break
            }
        }
        if tool.name == "message_agent" { return "message" }
        return ToolDescriptor.describe(tool.name).symbol
    }

    /// - Parameter tool: the first call of this kind, which names it.
    static func phrase(kind: String, tool: String, count: Int) -> String {
        switch kind {
        case "tests": return String(localized: "ran the tests")
        case "build": return count == 1 ? String(localized: "ran a build") : String(localized: "ran \(count) builds")
        case "message": return count == 1 ? String(localized: "messaged a Bot") : String(localized: "sent \(count) messages to Bots")
        case "helpers": return String(localized: "worked with helpers")
        default:
            let descriptor = ToolDescriptor.describe(tool)
            let title = count == 1 ? descriptor.doneTitle : ToolDescriptor.doneTitle(symbol: kind, count: count) ?? descriptor.doneTitle
            return lowercasedFirst(title)
        }
    }

    /// "Ran the tests and read a file", "Ran 2 commands, read a file and 1 more". A verb the
    /// phrase before used isn't said twice: "Ran the tests and a command".
    static func sentence(_ phrases: [String]) -> String {
        var named = Array(phrases.prefix(namedKinds))
        for index in named.indices.dropFirst() {
            let verb = named[index - 1].prefix { $0 != " " }
            if named[index].hasPrefix(verb + " ") { named[index] = String(named[index].dropFirst(verb.count + 1)) }
        }
        let rest = phrases.count - named.count
        var line: String
        if rest > 0 {
            line = named.joined(separator: ", ") + " " + String(localized: "and \(rest) more")
        } else if named.count == 2 {
            line = String(localized: "\(named[0]) and \(named[1])")
        } else {
            line = named[0]
        }
        line = line.prefix(1).uppercased() + line.dropFirst()
        return line
    }

    static func lowercasedFirst(_ text: String) -> String {
        // "Searched X" keeps its capital: only the verb is lowered.
        text.prefix(1).lowercased() + text.dropFirst()
    }

    /// Fixed-width tabular duration styles for turn headers, helper rows and collapsed summaries
    /// (`docs/chat.md` §4a, `blocks/polish-continuity.elyx`).
    public enum DurationStyle: Sendable, Hashable {
        /// Compact collapsed summary: "8s", "42s", "1m 05s", "2h 05m".
        case compact
        /// Live ticking header with zero-padded seconds under a minute: "08s", "42s", "1m 05s".
        case livePadded
        /// Running helper or step clock: "0:09", "0:18", "1:05", "1:02:03".
        case clock
    }

    /// Formats `seconds` with ASCII digits suited to tabular-figure display so ticking durations
    /// never jitter horizontally. Out-of-range finite values clamp safely without trapping.
    public static func tabularDuration(_ seconds: TimeInterval, style: DurationStyle = .compact) -> String {
        let total = clampedWholeSeconds(seconds)
        switch style {
        case .clock:
            let hours = total / 3600
            let minutes = (total % 3600) / 60
            let secs = total % 60
            if hours > 0 {
                return "\(hours):\(twoDigits(minutes)):\(twoDigits(secs))"
            }
            return "\(minutes):\(twoDigits(secs))"
        case .compact, .livePadded:
            if total < 60 {
                return style == .livePadded ? "\(twoDigits(total))s" : "\(total)s"
            }
            if total < 3600 {
                let minutes = total / 60
                let secs = total % 60
                return "\(minutes)m \(twoDigits(secs))s"
            }
            let hours = total / 3600
            let minutes = (total % 3600) / 60
            return "\(hours)h \(twoDigits(minutes))m"
        }
    }

    private static func clampedWholeSeconds(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let rounded = seconds.rounded()
        guard rounded.isFinite, rounded > 0 else { return 0 }
        return Int(exactly: rounded) ?? Int.max
    }

    /// Compact single-line count for finished helpers and routine steps ("3 helpers done · 5 steps · 42s").
    public static func collapsedSummary(
        finishedHelpers: Int = 0,
        runningHelpers: Int = 0,
        routineSteps: Int = 0,
        duration: TimeInterval? = nil
    ) -> String? {
        var parts: [String] = []
        if runningHelpers > 0 {
            if finishedHelpers > 0 {
                parts.append(String(localized: "\(runningHelpers) running"))
                parts.append(finishedHelpers == 1 ? String(localized: "1 helper done") : String(localized: "\(finishedHelpers) helpers done"))
            } else {
                parts.append(runningHelpers == 1 ? String(localized: "1 helper running") : String(localized: "\(runningHelpers) helpers running"))
            }
        } else if finishedHelpers > 0 {
            parts.append(finishedHelpers == 1 ? String(localized: "1 helper done") : String(localized: "\(finishedHelpers) helpers done"))
        }
        if routineSteps > 0 {
            parts.append(routineSteps == 1 ? String(localized: "1 step") : String(localized: "\(routineSteps) steps"))
        }
        guard !parts.isEmpty else { return nil }
        if let duration, duration.isFinite {
            parts.append(tabularDuration(duration, style: .compact))
        }
        return parts.joined(separator: " · ")
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

extension ToolDescriptor {
    /// A run of `count` calls of one kind, by its symbol, where English has a plural for it: "Ran
    /// 6 commands", "Read 4 files". Nil for a kind without one.
    public static func doneTitle(symbol: String, count: Int) -> String? {
        switch symbol {
        case "terminal": String(localized: "Ran \(count) commands")
        case "doc.text": String(localized: "Read \(count) files")
        case "pencil.line": String(localized: "Edited \(count) files")
        case "square.and.pencil": String(localized: "Wrote \(count) files")
        case "globe": String(localized: "Searched the web \(count) times")
        case "doc.richtext": String(localized: "Read \(count) pages")
        case "doc.text.magnifyingglass": String(localized: "Searched files \(count) times")
        default: nil
        }
    }
}

import Foundation

// The app's CHANGELOG.md, read into builds for What's New and Version History, and the rule for
// which builds What's New shows after an update. Spec: docs/onboarding.md §5.

/// One line of a build: `- **Area:** text`, or plain `- text` with no area.
public struct ChangelogLine: Sendable, Hashable {
    public let area: String?
    public let text: String

    public init(area: String?, text: String) {
        self.area = area
        self.text = text
    }
}

/// A build's lines under one area, in the order the area first appears (`whatsNewAreaGroup`). A
/// line with no area is a group of its own, titled by the line, with nothing under it.
public struct ChangelogAreaGroup: Sendable, Hashable, Identifiable {
    public let id: String
    /// The area ("Chat"), or the whole line when it has none.
    public let title: String
    public let symbol: String
    /// The lines under the area; empty for a line with no area, which is its own title.
    public let lines: [String]
    /// One of the app's plugins this area's changes need: its offer card follows the group while
    /// the plugin is missing or off (`pluginWhatsNew`, docs/onboarding.md §5.5).
    public let plugin: AppPlugin?
}

/// One `### Build <number> (<date>)` section.
public struct ChangelogBuild: Sendable, Hashable, Identifiable {
    /// `yyMMddHHmm`, UTC.
    public let number: String
    /// As written: "December 14, 2026".
    public let date: String
    /// The version section it belongs to: "1.0 beta".
    public let version: String
    public let lines: [ChangelogLine]
    public var id: String { number }

    public init(number: String, date: String, version: String, lines: [ChangelogLine]) {
        self.number = number
        self.date = date
        self.version = version
        self.lines = lines
    }

    public var groups: [ChangelogAreaGroup] { Changelog.groups(lines) }

    /// "December 14", the date without its year.
    public var dayTitle: String { Changelog.dayTitle(date) }
    /// "December 2026", the month it falls in.
    public var monthTitle: String { Changelog.monthTitle(date) }
}

/// A day of the private beta, as one `<details>` block.
public struct ChangelogPrivateBetaDay: Sendable, Hashable, Identifiable {
    public let date: String
    public let lines: [ChangelogLine]
    public var id: String { date }
    public var groups: [ChangelogAreaGroup] { Changelog.groups(lines) }
}

/// A version's overview bullet: `- **Title** rest`.
public struct ChangelogHighlight: Sendable, Hashable, Identifiable {
    public let title: String
    /// What follows the title as a sentence of its own: its leading comma, colon or "with"
    /// dropped and a leading parenthesis unwrapped.
    public let detail: String
    public var id: String { title }
    /// Its glyph in Version History, by the title's first word (docs/onboarding.md §5.3).
    public var symbol: String { Changelog.symbol(forHighlight: title) }
}

/// One `## <version>` section: its intro, highlights, builds newest first and the private beta.
public struct ChangelogVersion: Sendable, Hashable, Identifiable {
    public let title: String
    public let intro: String
    public let highlights: [ChangelogHighlight]
    public let builds: [ChangelogBuild]
    public let privateBetaIntro: String
    public let privateBeta: [ChangelogPrivateBetaDay]
    public var id: String { title }
    /// The private beta's first to last day: "October 14 to 20, 2026".
    public var privateBetaSpan: String { Changelog.span(privateBeta.map(\.date)) }
}

/// The builds of one day, newest first: a row in the Mac's Version History.
public struct ChangelogDay: Sendable, Hashable, Identifiable {
    public let date: String
    public let builds: [ChangelogBuild]
    public var id: String { builds.first?.number ?? date }
    public var title: String { Changelog.dayTitle(date) }
    public var monthTitle: String { Changelog.monthTitle(date) }
}

public struct Changelog: Sendable, Hashable {
    public let versions: [ChangelogVersion]

    public init(versions: [ChangelogVersion]) {
        self.versions = versions
    }

    /// Every build, newest first.
    public var builds: [ChangelogBuild] {
        versions.flatMap(\.builds).sorted { $0.number > $1.number }
    }

    /// Builds grouped by the day they were made, newest first.
    public var days: [ChangelogDay] {
        var days: [ChangelogDay] = []
        for build in builds {
            if let last = days.last, last.date == build.date {
                days[days.count - 1] = ChangelogDay(date: last.date, builds: last.builds + [build])
            } else {
                days.append(ChangelogDay(date: build.date, builds: [build]))
            }
        }
        return days
    }

    /// The newest build the running app has: `running` itself, or the newest before it. A Debug
    /// build (`CFBundleVersion` "1") counts as the newest build the file lists.
    public func current(running: String) -> ChangelogBuild? {
        let builds = builds
        guard let running = Int(running), running > 1 else { return builds.first }
        return builds.first { (Int($0.number) ?? 0) <= running }
    }

    // MARK: Reading

    /// Reads the file. Anything it doesn't know (the intro, links, a heading of another kind) is
    /// skipped, never an error: a bundled file that reads as nothing shows nothing.
    public static func parse(_ text: String) -> Changelog {
        var versions: [ChangelogVersion] = []
        // The version being read and where in it the reader is.
        var title: String?
        var intro: [String] = []
        var highlights: [String] = []
        var builds: [ChangelogBuild] = []
        var privateIntro: [String] = []
        var privateDays: [ChangelogPrivateBetaDay] = []
        enum Place { case overview, build(number: String, date: String), privateBeta, privateDay(String), other }
        var place = Place.other
        var bullets: [String] = []

        func closeBullets() {
            switch place {
            case .overview: highlights += bullets
            case .build(let number, let date):
                builds.append(ChangelogBuild(number: number, date: date, version: title ?? "",
                                             lines: bullets.map(line)))
            case .privateDay(let date):
                privateDays.append(ChangelogPrivateBetaDay(date: date, lines: bullets.map(line)))
            case .privateBeta, .other: break
            }
            bullets = []
        }
        func closeVersion() {
            closeBullets()
            if let title {
                versions.append(ChangelogVersion(
                    title: title, intro: intro.joined(separator: " "),
                    highlights: highlights.compactMap(highlight), builds: builds,
                    privateBetaIntro: privateIntro.joined(separator: " "), privateBeta: privateDays
                ))
            }
            title = nil
            intro = []; highlights = []; builds = []; privateIntro = []; privateDays = []
            place = .other
        }

        for raw in text.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("## ") {
                closeVersion()
                title = String(raw.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                place = .overview
            } else if raw.hasPrefix("# ") {
                closeVersion()
            } else if raw.hasPrefix("### ") {
                closeBullets()
                let heading = String(raw.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                if let build = buildHeading(heading) {
                    place = .build(number: build.number, date: build.date)
                } else if heading.lowercased() == "private beta" {
                    place = .privateBeta
                } else {
                    place = .other
                }
            } else if trimmed.hasPrefix("<summary>") {
                closeBullets()
                if let date = summaryDate(trimmed) { place = .privateDay(date) }
            } else if trimmed.hasPrefix("</details>") {
                closeBullets()
                place = .privateBeta
            } else if trimmed.hasPrefix("<") {
                continue
            } else if raw.hasPrefix("- ") {
                bullets.append(String(raw.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            } else if trimmed.isEmpty {
                continue
            } else if raw.hasPrefix(" "), !bullets.isEmpty {
                // A bullet wrapped onto the next line, indented under it.
                bullets[bullets.count - 1] += " " + trimmed
            } else {
                switch place {
                case .overview where highlights.isEmpty && bullets.isEmpty: intro.append(trimmed)
                case .privateBeta: privateIntro.append(trimmed)
                default: break
                }
            }
        }
        closeVersion()
        return Changelog(versions: versions)
    }

    /// `Build 2612141507 (December 14, 2026)`.
    static func buildHeading(_ heading: String) -> (number: String, date: String)? {
        guard heading.hasPrefix("Build ") else { return nil }
        let rest = heading.dropFirst("Build ".count)
        let number = rest.prefix { $0.isNumber }
        guard !number.isEmpty else { return nil }
        var date = rest.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        if date.hasPrefix("("), date.hasSuffix(")") { date = String(date.dropFirst().dropLast()) }
        return (String(number), date)
    }

    /// `<summary><b>October 20, 2026</b>: 26 changes</summary>`.
    static func summaryDate(_ line: String) -> String? {
        guard let open = line.range(of: "<b>"), let close = line.range(of: "</b>"),
              open.upperBound <= close.lowerBound else { return nil }
        let date = line[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
        return date.isEmpty ? nil : date
    }

    /// `**Area:** text`, or the text as it is.
    static func line(_ bullet: String) -> ChangelogLine {
        guard bullet.hasPrefix("**"), let close = bullet.range(of: ":**") else {
            return ChangelogLine(area: nil, text: bullet)
        }
        let area = bullet[bullet.index(bullet.startIndex, offsetBy: 2)..<close.lowerBound]
            .trimmingCharacters(in: .whitespaces)
        let text = bullet[close.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !area.isEmpty, !text.isEmpty else { return ChangelogLine(area: nil, text: bullet) }
        return ChangelogLine(area: area, text: sentenceCase(text))
    }

    /// The file writes a line as it follows its area ("**Inbox:** chats you open…"); shown under
    /// the area it starts a sentence. A first word with a capital inside ("iPhone") stays as it is.
    static func sentenceCase(_ text: String) -> String {
        guard let first = text.first, first.isLowercase else { return text }
        let word = text.prefix { !$0.isWhitespace }
        guard !word.dropFirst().contains(where: \.isUppercase) else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// `**Title**, rest` or `**Title**: rest`.
    static func highlight(_ bullet: String) -> ChangelogHighlight? {
        guard bullet.hasPrefix("**") else {
            return bullet.isEmpty ? nil : ChangelogHighlight(title: bullet, detail: "")
        }
        let body = bullet.dropFirst(2)
        guard let close = body.range(of: "**") else { return ChangelogHighlight(title: bullet, detail: "") }
        let title = body[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
        var detail = body[close.upperBound...].trimmingCharacters(in: .whitespaces)
        if let first = detail.first, first == "," || first == ":" {
            detail = detail.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        // Shown under its title, the rest reads on its own: "(Hermes profiles) with their own
        // faces" becomes "Hermes profiles with their own faces", "with a live timeline" becomes
        // "A live timeline".
        if detail.hasPrefix("("), let close = detail.firstIndex(of: ")") {
            detail = String(detail[detail.index(after: detail.startIndex)..<close]) + detail[detail.index(after: close)...]
        } else if detail.hasPrefix("with ") {
            detail = String(detail.dropFirst("with ".count))
        }
        return ChangelogHighlight(title: title, detail: sentenceCase(detail))
    }

    // MARK: Groups

    /// Lines grouped by area, in the order each area first appears. Lines with no area stay where
    /// they are, each its own group.
    public static func groups(_ lines: [ChangelogLine]) -> [ChangelogAreaGroup] {
        var order: [String] = []
        var byArea: [String: [String]] = [:]
        var loose: [Int: String] = [:]
        for (index, line) in lines.enumerated() {
            if let area = line.area {
                if byArea[area] == nil { order.append(area); byArea[area] = [] }
                byArea[area]?.append(line.text)
            } else {
                let key = "line-\(index)"
                order.append(key)
                loose[index] = line.text
            }
        }
        return order.map { key in
            if let lines = byArea[key] {
                return ChangelogAreaGroup(id: key, title: key, symbol: symbol(forArea: key), lines: lines,
                                          plugin: plugin(forArea: key))
            }
            let index = Int(key.dropFirst("line-".count)) ?? 0
            // A title, so no full stop: "Fixes and polish." reads "Fixes and polish".
            var title = loose[index] ?? ""
            if title.hasSuffix("."), !title.hasSuffix("..") { title.removeLast() }
            return ChangelogAreaGroup(id: key, title: title, symbol: fallbackSymbol, lines: [], plugin: nil)
        }
    }

    /// An area's glyph (docs/onboarding.md §5.3); anything else gets the wrench.
    public static func symbol(forArea area: String) -> String {
        areaSymbols[area.lowercased()] ?? fallbackSymbol
    }

    public static let fallbackSymbol = "wrench.and.screwdriver"

    static let areaSymbols: [String: String] = [
        "inbox": "tray",
        "talk": "waveform",
        "bots": "face.smiling",
        "skills": "wand.and.stars",
        "up next": "list.number",
        "chat": "bubble.left",
        "chats": "bubble.left.and.bubble.right",
        "group chats": "person.3",
        "notifications": "bell",
        "push": "bell.badge.fill",
        "share": "square.and.arrow.up",
        "widgets": "widget.small",
        "setup": "checklist",
        "access": "key.horizontal",
        "plugins": "puzzlepiece.extension",
        "mac": "macwindow",
        "duo": "iphone",
        "bot mode": "server.rack",
        "errors": "exclamationmark.triangle",
        "inspector": "sidebar.right",
        "voice": "mic.fill",
        "connections": "network",
        "connecting": "wifi",
        "relay": "paperplane",
        "questions": "questionmark.bubble",
    ]

    /// A version highlight's glyph: "Chat with your own Hermes Agent" gets Chat's.
    public static func symbol(forHighlight title: String) -> String {
        let word = title.prefix { $0.isLetter }.lowercased()
        return highlightSymbols[word] ?? "sparkles"
    }

    static let highlightSymbols: [String: String] = [
        "chat": "bubble.left",
        "approvals": "checkmark.shield",
        "bots": "face.smiling",
        "projects": "square.grid.2x2",
        "widgets": "widget.small",
        "voice": "waveform",
        "memory": "brain",
        "settings": "checklist",
        "privacy": "lock.shield",
    ]

    /// The plugin an area's changes need: cards in replies need the widgets plugin.
    public static func plugin(forArea area: String) -> AppPlugin? {
        switch area.lowercased() {
        case "widgets", "widgets plugin": .widgets
        default: nil
        }
    }

    // MARK: Dates

    /// "December 14, 2026" → "December 14".
    static func dayTitle(_ date: String) -> String {
        guard let comma = date.firstIndex(of: ",") else { return date }
        return String(date[..<comma])
    }

    /// The first to the last of some dates, in any order: "October 14 to 20, 2026", or
    /// "September 30 to October 2, 2026" across months.
    public static func span(_ dates: [String]) -> String {
        let parsed = dates.compactMap { date -> (month: String, day: Int, year: Int, raw: String)? in
            let words = date.replacingOccurrences(of: ",", with: "").split(separator: " ")
            guard words.count == 3, let day = Int(words[1]), let year = Int(words[2]) else { return nil }
            return (String(words[0]), day, year, date)
        }
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                      "October", "November", "December"]
        func key(_ date: (month: String, day: Int, year: Int, raw: String)) -> Int {
            date.year * 10_000 + ((months.firstIndex(of: date.month) ?? 0) + 1) * 100 + date.day
        }
        let sorted = parsed.sorted { key($0) < key($1) }
        guard let first = sorted.first, let last = sorted.last else { return dates.first ?? "" }
        if key(first) == key(last) { return first.raw }
        if first.year != last.year { return "\(first.raw) to \(last.raw)" }
        if first.month != last.month { return "\(first.month) \(first.day) to \(last.raw)" }
        return "\(first.month) \(first.day) to \(last.day), \(last.year)"
    }

    /// "December 14, 2026" → "December 2026".
    static func monthTitle(_ date: String) -> String {
        let words = date.replacingOccurrences(of: ",", with: "").split(separator: " ")
        guard words.count == 3 else { return date }
        return "\(words[0]) \(words[2])"
    }
}

/// Which builds What's New shows after an update (docs/onboarding.md §5.1): every build since the
/// last one seen, newest first; nothing on a first install.
public enum WhatsNewGate {
    /// The newest build What's New was shown for or skipped on a first install.
    public static let lastSeenKey = "whatsNew.lastSeenBuild"
    /// What the hand-written What's New kept: present on any install that has run since it shipped.
    public static let legacySeenKey = "whatsNew.seen"
    /// Builds shown in full; earlier ones fold into one row that opens Version History.
    public static let shownInFull = 3

    public enum Decision: Sendable, Hashable {
        /// Nothing new.
        case nothing
        /// A first install: mark this build seen and show nothing.
        case markSeen(String)
        /// Show these builds, newest first, then mark the first seen.
        case show([ChangelogBuild])
    }

    /// - Parameters:
    ///   - running: the app's `CFBundleVersion`.
    ///   - lastSeen: `lastSeenKey`'s value.
    ///   - hasLegacySeen: `legacySeenKey` is set, so the app ran before this What's New.
    ///   - hasGateways: the app has a gateway, so it isn't a first install.
    public static func decide(_ changelog: Changelog, running: String, lastSeen: String?,
                              hasLegacySeen: Bool, hasGateways: Bool) -> Decision {
        guard let current = changelog.current(running: running) else { return .nothing }
        guard let lastSeen else {
            return hasLegacySeen || hasGateways ? .show([current]) : .markSeen(current.number)
        }
        guard let seen = Int(lastSeen) else { return .show([current]) }
        let top = Int(current.number) ?? 0
        guard seen < top else { return .nothing }
        let unseen = changelog.builds.filter {
            let number = Int($0.number) ?? 0
            return number > seen && number <= top
        }
        return .show(unseen.isEmpty ? [current] : unseen)
    }

    /// The builds shown in full, newest first, and those folded into the earlier row.
    public static func split(_ builds: [ChangelogBuild]) -> (shown: [ChangelogBuild], earlier: [ChangelogBuild]) {
        (Array(builds.prefix(shownInFull)), Array(builds.dropFirst(shownInFull)))
    }
}

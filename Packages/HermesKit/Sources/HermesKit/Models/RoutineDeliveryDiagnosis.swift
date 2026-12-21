import Foundation

// MARK: - Explicit IANA Timezone Formatting

/// Resolved schedule timezone for a routine or task, pairing its short zone label with its
/// canonical IANA identifier (`docs/tasks.md`, `blocks/polish-routines.elyx`).
public struct ResolvedRoutineTimeZone: Equatable, Hashable, Sendable {
    public let timeZone: TimeZone
    public let identifier: String
    /// `true` when the job explicitly pinned `timezone`; `false` when falling back to device time.
    public let isExplicitJobTimeZone: Bool

    public init(timeZone: TimeZone, identifier: String, isExplicitJobTimeZone: Bool) {
        self.timeZone = timeZone
        self.identifier = identifier
        self.isExplicitJobTimeZone = isExplicitJobTimeZone
    }

    /// Short timezone abbreviation at `date` (e.g. `CET`, `CEST`, `EST`, `PDT`, `JST`, `UTC`),
    /// resolving European and common IANA zones reliably even under `en_US` locale.
    public func abbreviation(at date: Date) -> String {
        if identifier == "UTC" || identifier == "Etc/UTC" || identifier == "Etc/GMT" {
            return "UTC"
        }
        if let short = Self.localizedShortAbbreviation(for: timeZone, at: date, localeIdentifier: "en_US"),
           !Self.isGenericOffset(short) {
            return short
        }
        if let british = Self.localizedShortAbbreviation(for: timeZone, at: date, localeIdentifier: "en_GB"),
           !Self.isGenericOffset(british) {
            return british
        }
        if let mapped = Self.knownAbbreviation(for: identifier, isDST: timeZone.isDaylightSavingTime(for: date)) {
            return mapped
        }
        if let raw = timeZone.abbreviation(for: date), !raw.isEmpty {
            return raw
        }
        return Self.offsetString(secondsFromGMT: timeZone.secondsFromGMT(for: date))
    }

    /// Explicit zone label such as `CET (Europe/Zagreb)` or `UTC` when abbreviation matches the id.
    public func explicitLabel(at date: Date) -> String {
        let abbr = abbreviation(at: date)
        if abbr.caseInsensitiveCompare(identifier) == .orderedSame {
            return abbr
        }
        return "\(abbr) (\(identifier))"
    }

    private static func localizedShortAbbreviation(for timeZone: TimeZone, at date: Date, localeIdentifier: String) -> String? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: localeIdentifier)
        formatter.timeZone = timeZone
        formatter.dateFormat = "zzz"
        let value = formatter.string(from: date).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func isGenericOffset(_ abbreviation: String) -> Bool {
        abbreviation.hasPrefix("GMT+") || abbreviation.hasPrefix("GMT-") || abbreviation.hasPrefix("UTC+") || abbreviation.hasPrefix("UTC-")
    }

    private static func knownAbbreviation(for identifier: String, isDST: Bool) -> String? {
        switch identifier {
        case "Asia/Tokyo": return "JST"
        case "Asia/Seoul": return "KST"
        case "Asia/Kolkata", "Asia/Calcutta": return "IST"
        case "Asia/Singapore": return "SGT"
        case "Asia/Hong_Kong": return "HKT"
        case "Asia/Shanghai": return "CST"
        case "Australia/Sydney", "Australia/Melbourne", "Australia/Brisbane":
            return isDST ? "AEDT" : "AEST"
        case "Pacific/Auckland":
            return isDST ? "NZDT" : "NZST"
        default:
            return nil
        }
    }

    private static func offsetString(secondsFromGMT: Int) -> String {
        if secondsFromGMT == 0 { return "UTC" }
        let sign = secondsFromGMT >= 0 ? "+" : "-"
        let totalMinutes = abs(secondsFromGMT) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return "GMT\(sign)\(hours)"
        }
        return String(format: "GMT%@%d:%02d", sign, hours, minutes)
    }
}

/// Deterministic schedule and timestamp formatting with explicit IANA timezones.
public enum RoutineScheduleFormatter {
    /// Resolves an optional IANA timezone string, falling back explicitly to `fallback`.
    public static func resolveTimeZone(ianaIdentifier: String?, fallback: TimeZone = .current) -> ResolvedRoutineTimeZone {
        if let raw = ianaIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let parsed = TimeZone(identifier: raw) {
            return ResolvedRoutineTimeZone(timeZone: parsed, identifier: raw, isExplicitJobTimeZone: true)
        }
        return ResolvedRoutineTimeZone(timeZone: fallback, identifier: fallback.identifier, isExplicitJobTimeZone: false)
    }

    /// Formats a next/last run timestamp with explicit abbreviation + IANA timezone, e.g.
    /// `"Tomorrow 07:30 CET (Europe/Zagreb)"`, `"Today 07:30 CET (Europe/Zagreb)"`,
    /// `"Monday 07:30 CET (Europe/Zagreb)"`, or `"12 Oct, 07:30 CET (Europe/Zagreb)"`.
    public static func nextRunLabel(
        _ date: Date,
        now: Date = .now,
        timeZoneIdentifier: String? = nil,
        fallbackTimeZone: TimeZone = .current,
        calendar baseCalendar: Calendar = Calendar(identifier: .gregorian),
        locale: Locale = Locale(identifier: "en_US")
    ) -> String {
        let resolved = resolveTimeZone(ianaIdentifier: timeZoneIdentifier, fallback: fallbackTimeZone)
        var calendar = baseCalendar
        calendar.timeZone = resolved.timeZone
        calendar.locale = locale

        let time = timeOnly(date, timeZone: resolved.timeZone)
        let zone = resolved.explicitLabel(at: date)

        let startOfNow = calendar.startOfDay(for: now)
        let startOfDate = calendar.startOfDay(for: date)
        let dayDiff = calendar.dateComponents([.day], from: startOfNow, to: startOfDate).day

        switch dayDiff {
        case 0:
            return "Today \(time) \(zone)"
        case 1:
            return "Tomorrow \(time) \(zone)"
        case -1:
            return "Yesterday \(time) \(zone)"
        case let delta? where (2..<6).contains(delta):
            let weekday = format(date, pattern: "EEEE", timeZone: resolved.timeZone, locale: locale)
            return "\(weekday) \(time) \(zone)"
        default:
            let dayMonth = format(date, pattern: "d MMM", timeZone: resolved.timeZone, locale: locale)
            return "\(dayMonth), \(time) \(zone)"
        }
    }

    /// Compact AX5 next-run label: `"Next: 07:30 CET (Europe/Zagreb)"`.
    public static func compactNextRunAX5(
        _ date: Date,
        timeZoneIdentifier: String? = nil,
        fallbackTimeZone: TimeZone = .current
    ) -> String {
        let resolved = resolveTimeZone(ianaIdentifier: timeZoneIdentifier, fallback: fallbackTimeZone)
        let time = timeOnly(date, timeZone: resolved.timeZone)
        return "Next: \(time) \(resolved.explicitLabel(at: date))"
    }

    /// Compact local clock time with short timezone abbreviation, e.g. `"07:30 CET"`.
    public static func compactTimeWithZone(
        _ date: Date,
        timeZoneIdentifier: String? = nil,
        fallbackTimeZone: TimeZone = .current
    ) -> String {
        let resolved = resolveTimeZone(ianaIdentifier: timeZoneIdentifier, fallback: fallbackTimeZone)
        return "\(timeOnly(date, timeZone: resolved.timeZone)) \(resolved.abbreviation(at: date))"
    }

    /// Compact schedule + zone + destination line for list rows, e.g. `"Every day 07:30 CET · Telegram"`.
    public static func listScheduleLine(
        scheduleDisplay: String,
        deliver: String?,
        referenceDate: Date = .now,
        timeZoneIdentifier: String? = nil,
        fallbackTimeZone: TimeZone = .current
    ) -> String {
        let resolved = resolveTimeZone(ianaIdentifier: timeZoneIdentifier, fallback: fallbackTimeZone)
        let abbr = resolved.abbreviation(at: referenceDate)
        let words = ScheduleText.humanize(scheduleDisplay)
            .replacingOccurrences(of: " at ", with: " ")
        let schedulePart: String
        if words.isEmpty {
            schedulePart = abbr
        } else {
            schedulePart = "\(words) \(abbr)"
        }
        let target = RoutineDeliveryTarget.parse(deliver)
        return "\(schedulePart) · \(target.shortLabel)"
    }

    /// Compact tabular duration label matching the Wave 2D cards (`"18s"`, `"4s"`, `"2m 5s"`, `"1h 3m"`).
    public static func durationLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remSeconds = total % 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return remSeconds > 0 ? "\(minutes)m \(remSeconds)s" : "\(minutes)m"
    }

    private static func timeOnly(_ date: Date, timeZone: TimeZone) -> String {
        format(date, pattern: "HH:mm", timeZone: timeZone, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func format(_ date: Date, pattern: String, timeZone: TimeZone, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

// MARK: - Delivery Target Parsing

/// Parsed representation of a job's `deliver` field (`docs/tasks.md` §2).
public struct RoutineDeliveryTarget: Equatable, Hashable, Sendable {
    public let raw: String
    public let channelName: String
    public let destination: String?
    /// Human-readable target label, e.g. `"Telegram · chat 481920"`, `"Bot Chat"`, `"Kept on the gateway"`.
    public let displayLabel: String
    /// Short label for list rows, e.g. `"Telegram"`, `"Bot Chat"`, `"Local"`.
    public let shortLabel: String
    public let isBotChat: Bool
    /// Target Bot profile when `deliver` names `bot-chat:<profile>`.
    public let targetProfile: String?
    public let isLocalOnly: Bool
    /// Individual targets when `deliver` carries a comma-separated list.
    public let allTargets: [String]

    public static func parse(_ deliver: String?) -> RoutineDeliveryTarget {
        let rawTrimmed = deliver?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = rawTrimmed
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let primary = parts.first ?? "local"
        let lower = primary.lowercased()

        if lower == "local" {
            return RoutineDeliveryTarget(
                raw: rawTrimmed.isEmpty ? "local" : rawTrimmed,
                channelName: "Local",
                destination: nil,
                displayLabel: "Kept on the gateway",
                shortLabel: "Local",
                isBotChat: false,
                targetProfile: nil,
                isLocalOnly: true,
                allTargets: parts.isEmpty ? ["local"] : parts
            )
        }
        if lower == "origin" {
            return RoutineDeliveryTarget(
                raw: rawTrimmed,
                channelName: "Origin",
                destination: nil,
                displayLabel: "Where it was made",
                shortLabel: "Origin",
                isBotChat: false,
                targetProfile: nil,
                isLocalOnly: false,
                allTargets: parts
            )
        }
        if lower == "bot-chat" || lower.hasPrefix("bot-chat:") {
            let profile = lower.hasPrefix("bot-chat:")
                ? String(primary.dropFirst("bot-chat:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            let cleanProfile = (profile?.isEmpty == false) ? profile : nil
            let display = cleanProfile.map { "Bot Chat (@\($0))" } ?? "Bot Chat"
            return RoutineDeliveryTarget(
                raw: rawTrimmed,
                channelName: "Bot Chat",
                destination: cleanProfile,
                displayLabel: display,
                shortLabel: "Bot Chat",
                isBotChat: true,
                targetProfile: cleanProfile,
                isLocalOnly: false,
                allTargets: parts
            )
        }
        if lower == "apppush" || lower.hasPrefix("apppush:") {
            let mode = lower.hasPrefix("apppush:")
                ? String(primary.dropFirst("apppush:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            let cleanMode = (mode?.isEmpty == false) ? mode : nil
            let display = cleanMode == "fail" ? "Hermes app notifications (failures)" : "Hermes app notifications"
            return RoutineDeliveryTarget(
                raw: rawTrimmed,
                channelName: "App push",
                destination: cleanMode,
                displayLabel: display,
                shortLabel: "App push",
                isBotChat: false,
                targetProfile: nil,
                isLocalOnly: false,
                allTargets: parts
            )
        }

        let pieces = primary.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let platformRaw = String(pieces[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let channelName = Self.canonicalChannelName(platformRaw)
        let destination: String? = pieces.count > 1
            ? {
                let value = String(pieces[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }()
            : nil

        let displayLabel: String
        if let destination {
            if platformRaw.lowercased() == "telegram", Self.isTelegramNumericChatID(destination) {
                displayLabel = "\(channelName) · chat \(destination)"
            } else {
                displayLabel = "\(channelName) · \(destination)"
            }
        } else {
            displayLabel = channelName
        }

        return RoutineDeliveryTarget(
            raw: rawTrimmed,
            channelName: channelName,
            destination: destination,
            displayLabel: displayLabel,
            shortLabel: channelName,
            isBotChat: false,
            targetProfile: nil,
            isLocalOnly: false,
            allTargets: parts
        )
    }

    private static func canonicalChannelName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "telegram": return "Telegram"
        case "slack": return "Slack"
        case "discord": return "Discord"
        case "whatsapp": return "WhatsApp"
        case "signal": return "Signal"
        case "email", "mail": return "Email"
        case "webhook": return "Webhook"
        default:
            return raw.isEmpty ? "Delivery" : raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    private static func isTelegramNumericChatID(_ value: String) -> Bool {
        let digits = value.hasPrefix("-") ? value.dropFirst() : value[...]
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }
}

// MARK: - Execution vs Delivery Facts & Status Taxonomy

/// Semantic surface tone matching `docs/polish-wave2.md` §4 (`tokens/colors.elyx`).
public enum RoutineStatusTone: String, Equatable, Hashable, Sendable {
    /// Currently running (shimmer activity line).
    case active
    /// Delivery failed — action required without conflating with execution failure (`warning`).
    case warning
    /// Execution failed or last run did not start (`danger`).
    case danger
    /// Degraded or uncertain state: wrong profile, retry uncertainty, paused (`caution`).
    case caution
    /// Healthy scheduled run or clean silent run without output (`surface`, never red).
    case neutral
}

/// Complete Wave 2D routine status taxonomy (`blocks/polish-routines.elyx`).
public enum RoutineStatusKind: Equatable, Hashable, Sendable {
    /// Live run in progress (`live_execution` claimed/running).
    case running(since: Date)
    /// Job ran and finished with saved output, but delivery failed (`delivery_failed` / `last_delivery_error`).
    case deliveryFailed
    /// Scheduled run never started (`last_fire_error`).
    case didNotStart
    /// Execution itself failed (`error` / `blocked_config` / `last_error`).
    case executionFailed
    /// Trigger timed out on the control socket (`control_socket_no_answer`); never auto-retried.
    case retryUncertain
    /// Routine targets a Bot profile but runs in a different profile (e.g. `default`).
    case wrongProfile
    /// Completed cleanly with nothing new to post — explicitly not an error.
    case ranWithoutOutput
    /// Routine is paused.
    case paused
    /// Routine is healthy and waiting for its next scheduled run.
    case scheduled
}

/// Execution-only outcome, visibly separated from delivery so a failed delivery is never misread
/// as a job that never ran.
public struct RoutineExecutionFact: Equatable, Hashable, Sendable {
    public enum Outcome: String, Equatable, Hashable, Sendable {
        case succeeded
        case succeededWithoutOutput
        case didNotStart
        case failed
        case running
        case retryUncertain
        case notYetRun
    }

    public let outcome: Outcome
    public let headline: String
    public let detail: String
    public let ranAt: Date?
    public let durationSeconds: TimeInterval?
    public let outputSavedInPastRuns: Bool
    public let savedOutputSummary: String?

    public init(
        outcome: Outcome,
        headline: String,
        detail: String,
        ranAt: Date? = nil,
        durationSeconds: TimeInterval? = nil,
        outputSavedInPastRuns: Bool = false,
        savedOutputSummary: String? = nil
    ) {
        self.outcome = outcome
        self.headline = headline
        self.detail = detail
        self.ranAt = ranAt
        self.durationSeconds = durationSeconds
        self.outputSavedInPastRuns = outputSavedInPastRuns
        self.savedOutputSummary = savedOutputSummary
    }
}

/// Delivery-only outcome, visibly separated from execution.
public struct RoutineDeliveryFact: Equatable, Hashable, Sendable {
    public enum Outcome: String, Equatable, Hashable, Sendable {
        case failed
        case unverified
        case suppressed
        case delivered
        case notApplicable
    }

    public let outcome: Outcome
    public let headline: String?
    public let detail: String?
    public let rawError: String?
    public let target: RoutineDeliveryTarget
    public let unverifiedTargets: [String]

    public init(
        outcome: Outcome,
        headline: String? = nil,
        detail: String? = nil,
        rawError: String? = nil,
        target: RoutineDeliveryTarget,
        unverifiedTargets: [String] = []
    ) {
        self.outcome = outcome
        self.headline = headline
        self.detail = detail
        self.rawError = rawError
        self.target = target
        self.unverifiedTargets = unverifiedTargets
    }
}

/// Metadata when a routine runs in one profile (e.g. `default`) while targeting a different Bot profile.
public struct RoutineProfileMismatch: Equatable, Hashable, Sendable {
    public let runningProfile: String
    public let targetProfile: String
    public let targetDisplayName: String?
    public let headline: String
    public let detail: String
    public let fixActionTitle: String

    public init(runningProfile: String, targetProfile: String, targetDisplayName: String? = nil) {
        self.runningProfile = runningProfile
        self.targetProfile = targetProfile
        self.targetDisplayName = targetDisplayName
        self.headline = "Wrong profile · Runs in \(runningProfile)"
        let owner = RoutineProfileMismatch.ownerLabel(profile: targetProfile, displayName: targetDisplayName)
        self.detail = "Target is \(owner) · Move routine profile"
        self.fixActionTitle = "Fix"
    }

    public var targetOwnerLabel: String {
        Self.ownerLabel(profile: targetProfile, displayName: targetDisplayName)
    }

    static func ownerLabel(profile: String, displayName: String?) -> String {
        if let display = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !display.isEmpty {
            return "\(display) (@\(profile))"
        }
        return "@\(profile)"
    }
}

// MARK: - Sanitized Unsent Repair Draft

/// Strips credentials, tokens, webhook secrets, and local home paths from diagnostic text before
/// staging an unsent repair prompt for user review.
public enum RoutineRepairSanitizer {
    public struct Result: Equatable, Hashable, Sendable {
        public let text: String
        public let redacted: Bool
    }

    private struct Rule: Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, template: String = "[redacted]", options: NSRegularExpression.Options = []) {
            // All patterns are static literals tested by RoutineDeliveryDiagnosisTests.
            self.regex = try! NSRegularExpression(pattern: pattern, options: options)
            self.template = template
        }
    }

    // Order matters: full webhook URLs and Telegram `/bot<token>` paths run before shorter token rules.
    private static let rules: [Rule] = [
        // Slack and Discord webhook URLs carry secret tokens in their path.
        Rule(#"https?://hooks\.slack\.com/services/[^\s"'<>)\]]+"#, template: "https://hooks.slack.com/services/[redacted]", options: [.caseInsensitive]),
        Rule(#"https?://(?:ptb\.|canary\.)?discord(?:app)?\.com/api/webhooks/[^\s"'<>)\]]+"#, template: "https://discord.com/api/webhooks/[redacted]", options: [.caseInsensitive]),
        // Telegram Bot API URLs embed the bot token directly after `/bot`.
        Rule(#"\bbot\d{6,15}:[A-Za-z0-9_\-]{20,}(?![A-Za-z0-9_\-])"#),
        // URL userinfo credentials (`https://user:pass@host`).
        Rule(#"(https?://)[^/\s:@]+:[^/\s@]+@"#, template: "$1[redacted]@", options: [.caseInsensitive]),
        // Authorization headers (`Bearer ...`, `Basic ...`).
        Rule(#"\b(Bearer|Basic)\s+[A-Za-z0-9._\-~+/=]{8,}"#, template: "$1 [redacted]", options: [.caseInsensitive]),
        // Query parameters containing tokens or secrets.
        Rule(#"([?&](?:token|api[_-]?key|apikey|secret|webhook[_-]?secret|access[_-]?token|auth|key|password|sig|signature)=)[^&\s"'<>)\]]+"#, template: "$1[redacted]", options: [.caseInsensitive]),
        // Key-value secret fields in diagnostic output (`webhook_secret=...`, `bot_token: ...`, `token=...`),
        // plus double- and single-quoted JSON / Python dict fields across the full secret-key set.
        Rule(#"(\b(?:webhook[_-]?secret|signing[_-]?secret|api[_-]?key|apikey|x-api-key|bot[_-]?token|access[_-]?token|refresh[_-]?token|secret[_-]?key|client[_-]?secret|private[_-]?key|auth[_-]?token|authorization|password|passwd)\s*[:=]\s*["']?)[^\s"',;)\]}]*[^\s"',;)\]}\.]"#, template: "$1[redacted]", options: [.caseInsensitive]),
        Rule(#"(\b(?:token|secret)\s*=\s*["']?)[^\s"',;)\]}]*[^\s"',;)\]}\.]"#, template: "$1[redacted]", options: [.caseInsensitive]),
        Rule(#"(["'](?:(?:\w*[_-])?(?:token|secret)|api[_-]?key|apikey|x-api-key|secret[_-]?key|private[_-]?key|authorization|password|passwd)["']\s*[:=]\s*")[^"]+(")"#, template: "$1[redacted]$2", options: [.caseInsensitive]),
        Rule(#"(["'](?:(?:\w*[_-])?(?:token|secret)|api[_-]?key|apikey|x-api-key|secret[_-]?key|private[_-]?key|authorization|password|passwd)["']\s*[:=]\s*')[^']+(')"#, template: "$1[redacted]$2", options: [.caseInsensitive]),
        Rule(#"(["'](?:(?:\w*[_-])?(?:token|secret)|api[_-]?key|apikey|x-api-key|secret[_-]?key|private[_-]?key|authorization|password|passwd)["']\s*[:=]\s*)[^\s"',;)\]}]*[^\s"',;)\]}\.]"#, template: "$1[redacted]", options: [.caseInsensitive]),
        // Provider API keys and webhook secrets.
        Rule(#"\bsk-(?:proj-|ant-|or-v1-|live-|test-)?[A-Za-z0-9_\-]{8,}(?![A-Za-z0-9_\-])"#),
        Rule(#"\bsk_(?:live|test)_[A-Za-z0-9_\-]{8,}(?![A-Za-z0-9_\-])"#),
        Rule(#"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{10,}\b"#),
        Rule(#"\bgithub_pat_[A-Za-z0-9_]{10,}\b"#),
        Rule(#"\bAIza[0-9A-Za-z\-_]{16,}(?![0-9A-Za-z\-_])"#),
        Rule(#"\bxai-[A-Za-z0-9_\-]{8,}(?![A-Za-z0-9_\-])"#),
        Rule(#"\bhf_[A-Za-z0-9]{10,}\b"#),
        Rule(#"\bgsk_[A-Za-z0-9]{10,}\b"#),
        Rule(#"\bAKIA[0-9A-Z]{16}\b"#),
        Rule(#"\bwhsec_[A-Za-z0-9_\-]{8,}(?![A-Za-z0-9_\-])"#),
        // Slack bot/user/app tokens (`xoxb-...`, `xoxp-...`, `xapp-...`).
        Rule(#"\bxox[baprs]-[A-Za-z0-9\-]{10,}(?![A-Za-z0-9\-])"#),
        Rule(#"\bxapp-[A-Za-z0-9\-]{10,}(?![A-Za-z0-9\-])"#),
        // Standalone Telegram bot token (`123456789:AAH...`).
        Rule(#"\b\d{6,15}:[A-Za-z0-9_\-]{20,}(?![A-Za-z0-9_\-])"#),
        // Local home and private temp paths (never matches IANA zones like `Europe/Zagreb`).
        Rule(#"/Users/[^\s"',;)\]}]+"#),
        Rule(#"/home/[^\s"',;)\]}]+"#),
        Rule(#"[A-Za-z]:\\Users\\[^\s"',;)\]}]+"#),
        Rule(#"~/[^\s"',;)\]}]+"#),
        Rule(#"~/(?=$|[\s"',;)\]}])"#),
        Rule(#"/private/(?:var|tmp)/[^\s"',;)\]}]+"#),
        Rule(#"/var/folders/[^\s"',;)\]}]+"#),
    ]

    public static func sanitize(_ raw: String, maxLength: Int = 240) -> Result {
        // Collapse control characters and newlines so untrusted error strings cannot spoof new lines.
        let flattened = raw
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var current = flattened
        var didRedact = false
        for rule in rules {
            let range = NSRange(current.startIndex..., in: current)
            let updated = rule.regex.stringByReplacingMatches(in: current, options: [], range: range, withTemplate: rule.template)
            if updated != current {
                didRedact = true
                current = updated
            }
        }

        if current.count > maxLength {
            let idx = current.index(current.startIndex, offsetBy: max(0, maxLength - 1))
            current = String(current[..<idx]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return Result(text: current, redacted: didRedact)
    }
}

/// Prefilled, sanitized, strictly unsent repair prompt staged for the person to review before
/// sending (`blocks/polish-routines.elyx` `routineRepairDraftCard`).
public struct RoutineRepairDraft: Equatable, Hashable, Sendable {
    public let title: String
    public let badge: String
    public let body: String
    public let guarantee: String
    public let wasRedacted: Bool
    /// Repair drafts never auto-send diagnostics.
    public let autoSends: Bool
    /// Repair drafts never auto-rerun a job.
    public let autoReruns: Bool
    public let targetProfile: String?
    public let deliveryTarget: RoutineDeliveryTarget

    public init(
        title: String = "Repair draft · Review first",
        badge: String = "Unsent draft",
        body: String,
        guarantee: String = "Sanitized: keys and private paths removed · Nothing sends or reruns until you confirm.",
        wasRedacted: Bool,
        targetProfile: String?,
        deliveryTarget: RoutineDeliveryTarget
    ) {
        self.title = title
        self.badge = badge
        self.body = body
        self.guarantee = guarantee
        self.wasRedacted = wasRedacted
        self.autoSends = false
        self.autoReruns = false
        self.targetProfile = targetProfile
        self.deliveryTarget = deliveryTarget
    }

    /// Builds a sanitized, unsent repair draft naming the routine, profile, schedule with explicit
    /// timezone, delivery target, and failure reason while never asking to rerun today's job.
    public static func build(
        routineName: String,
        profile: String,
        scheduleSummary: String,
        deliveryTarget: RoutineDeliveryTarget,
        failureReason: String?,
        kind: RoutineStatusKind = .deliveryFailed,
        targetProfileForMismatch: String? = nil
    ) -> RoutineRepairDraft {
        let cleanName = RoutineRepairSanitizer.sanitize(routineName, maxLength: 80)
        let cleanProfile = RoutineRepairSanitizer.sanitize(profile, maxLength: 48)
        let cleanSchedule = RoutineRepairSanitizer.sanitize(scheduleSummary, maxLength: 80)
        let cleanTarget = RoutineRepairSanitizer.sanitize(deliveryTarget.raw, maxLength: 80)
        let cleanReason = failureReason.map { RoutineRepairSanitizer.sanitize($0, maxLength: 200) }
        let cleanTargetProfile = targetProfileForMismatch.map { RoutineRepairSanitizer.sanitize($0, maxLength: 48) }

        let redacted = cleanName.redacted
            || cleanProfile.redacted
            || cleanSchedule.redacted
            || cleanTarget.redacted
            || (cleanReason?.redacted ?? false)
            || (cleanTargetProfile?.redacted ?? false)

        let name = cleanName.text.isEmpty ? "Untitled routine" : cleanName.text
        let prof = cleanProfile.text.isEmpty ? "default" : cleanProfile.text
        let sched = cleanSchedule.text
        let reasonSuffix = cleanReason.flatMap { $0.text.isEmpty ? nil : $0.text }

        let metaParts = ["profile: \(prof)", sched].filter { !$0.isEmpty }.joined(separator: ", ")
        let body: String
        switch kind {
        case .deliveryFailed:
            let dest = cleanTarget.text.isEmpty ? deliveryTarget.displayLabel : cleanTarget.text
            if let reasonSuffix {
                body = "My \"\(name)\" routine (\(metaParts)) finished running, but delivery to \(dest) failed with \(reasonSuffix). Help me fix delivery or switch it to Bot Chat without rerunning today's job."
            } else {
                body = "My \"\(name)\" routine (\(metaParts)) finished running, but delivery to \(dest) failed. Help me fix delivery or switch it to Bot Chat without rerunning today's job."
            }
        case .wrongProfile:
            let wanted = cleanTargetProfile.flatMap { $0.text.isEmpty ? nil : $0.text } ?? prof
            body = "My \"\(name)\" routine (\(metaParts)) is currently running in profile \(prof) instead of \(wanted). Help me move it to \(wanted) without rerunning today's job."
        case .didNotStart:
            if let reasonSuffix {
                body = "My \"\(name)\" routine (\(metaParts)) did not start (\(reasonSuffix)). Help me check the scheduler without rerunning the job automatically."
            } else {
                body = "My \"\(name)\" routine (\(metaParts)) did not start. Help me check the scheduler without rerunning the job automatically."
            }
        case .executionFailed:
            if let reasonSuffix {
                body = "My \"\(name)\" routine (\(metaParts)) failed during execution with \(reasonSuffix). Help me diagnose the cause without rerunning it until I confirm."
            } else {
                body = "My \"\(name)\" routine (\(metaParts)) failed during execution. Help me diagnose the cause without rerunning it until I confirm."
            }
        default:
            let dest = cleanTarget.text.isEmpty ? deliveryTarget.displayLabel : cleanTarget.text
            body = "Help me review the \"\(name)\" routine (\(metaParts), delivery: \(dest)) without running it now."
        }

        return RoutineRepairDraft(
            body: body,
            wasRedacted: redacted,
            targetProfile: cleanTargetProfile.flatMap { $0.text.isEmpty ? nil : $0.text } ?? prof,
            deliveryTarget: deliveryTarget
        )
    }
}

// MARK: - Unified Diagnosis Model

/// Pure Wave 2D classification and presentation model for a Task (`CronJob`) or Bot Routine
/// (`BotRoutine`), separating Execution from Delivery, resolving explicit IANA timezones,
/// surfacing the full routine status taxonomy, and building sanitized unsent repair drafts.
public struct RoutineDeliveryDiagnosis: Equatable, Hashable, Sendable {
    public let kind: RoutineStatusKind
    public let tone: RoutineStatusTone
    /// Short badge label for list rows (`"Delivery failed"`, `"Didn't start"`, `"Ran · No output"`, etc.).
    public let badgeText: String?
    public let headline: String
    public let detail: String?
    public let execution: RoutineExecutionFact
    public let delivery: RoutineDeliveryFact
    public let profileMismatch: RoutineProfileMismatch?
    public let resolvedTimeZone: ResolvedRoutineTimeZone
    /// Explicit next run label with IANA timezone, e.g. `"Tomorrow 07:30 CET (Europe/Zagreb)"`, or `"Paused"`.
    public let nextRunLabel: String?
    /// Compact AX5 next run label (`"Next: 07:30 CET (Europe/Zagreb)"`).
    public let nextRunCompactAX5: String?
    /// Compact list schedule line (`"Every day 07:30 CET · Telegram"`).
    public let listScheduleLine: String
    public let deliveryTarget: RoutineDeliveryTarget
    public let ownerLabel: String
    public let repairDraft: RoutineRepairDraft?

    /// True when the routine is in an actionable or failure state (explicitly `false` for
    /// `.ranWithoutOutput`, `.scheduled`, `.paused`, and `.running`).
    public var isError: Bool {
        switch kind {
        case .deliveryFailed, .didNotStart, .executionFailed:
            true
        case .running, .retryUncertain, .wrongProfile, .ranWithoutOutput, .paused, .scheduled:
            false
        }
    }

    /// True when delivery settings can be reviewed for this state.
    public var canReviewDelivery: Bool {
        kind == .deliveryFailed || !delivery.unverifiedTargets.isEmpty
    }

    /// True when a sanitized unsent repair draft is available.
    public var canDraftRepair: Bool {
        repairDraft != nil
    }

    /// Routine failures and trigger uncertainty never auto-retry.
    public var shouldAutoRetry: Bool { false }

    /// Running indicator line preserving `"Running now · 24 s"` (`docs/tasks.md` §1).
    public func runningHeadline(now: Date) -> String? {
        guard case .running(let since) = kind else { return nil }
        let elapsed = max(0, Int(now.timeIntervalSince(since).rounded()))
        return "Running now · \(elapsed) s"
    }

    // MARK: Entry Points

    /// Diagnoses a gateway Task (`CronJob`).
    public static func diagnose(
        job: CronJob,
        lastRun: CronRun? = nil,
        runningProfile: String = "default",
        expectedProfile: String? = nil,
        ownerDisplayName: String? = nil,
        refusal: RoutineRefusal? = nil,
        now: Date = .now,
        fallbackTimeZone: TimeZone = .current
    ) -> RoutineDeliveryDiagnosis {
        let (taggedBot, cleanTitle) = BotRoutine.parse(name: job.name)
        let input = DiagnosisInput(
            title: taggedBot != nil ? cleanTitle : job.name,
            taggedBot: taggedBot,
            scheduleDisplay: job.scheduleDisplay,
            deliver: job.deliver,
            timezone: job.timezone,
            isPaused: job.isPaused,
            pausedReason: job.pausedReason,
            nextRunAt: job.nextRunAt,
            lastRunAt: job.lastRunAt,
            lastStatus: job.lastStatus,
            lastError: job.lastError,
            lastDeliveryError: job.lastDeliveryError,
            lastDeliveryUnverified: job.lastDeliveryUnverified,
            lastFireError: job.lastFireError,
            lastFireErrorAt: job.lastFireErrorAt,
            runningSince: job.runningSince,
            executionFailed: job.hasFailed,
            deliveryFailed: job.deliveryFailed,
            missedRun: job.missedRun
        )
        return diagnose(
            input: input,
            lastRun: lastRun,
            runningProfile: runningProfile,
            expectedProfile: expectedProfile,
            ownerDisplayName: ownerDisplayName,
            refusal: refusal,
            now: now,
            fallbackTimeZone: fallbackTimeZone
        )
    }

    /// Diagnoses a Bot Routine (`BotRoutine`).
    public static func diagnose(
        routine: BotRoutine,
        lastRun: CronRun? = nil,
        runningProfile: String,
        expectedProfile: String? = nil,
        ownerDisplayName: String? = nil,
        refusal: RoutineRefusal? = nil,
        now: Date = .now,
        fallbackTimeZone: TimeZone = .current
    ) -> RoutineDeliveryDiagnosis {
        let input = DiagnosisInput(
            title: routine.title,
            taggedBot: routine.taggedBot,
            scheduleDisplay: routine.schedule,
            deliver: routine.deliver,
            timezone: routine.timezone,
            isPaused: routine.isPaused,
            pausedReason: routine.pausedReason,
            nextRunAt: routine.nextRunAt,
            lastRunAt: routine.lastRunAt,
            lastStatus: routine.lastStatus,
            lastError: routine.lastError,
            lastDeliveryError: routine.lastDeliveryError,
            lastDeliveryUnverified: routine.lastDeliveryUnverified,
            lastFireError: routine.lastFireError,
            lastFireErrorAt: routine.lastFireErrorAt,
            runningSince: routine.runningSince,
            executionFailed: routine.executionFailed,
            deliveryFailed: routine.deliveryFailed,
            missedRun: routine.missedRun
        )
        return diagnose(
            input: input,
            lastRun: lastRun,
            runningProfile: runningProfile,
            expectedProfile: expectedProfile,
            ownerDisplayName: ownerDisplayName,
            refusal: refusal,
            now: now,
            fallbackTimeZone: fallbackTimeZone
        )
    }

    // MARK: Core Classification

    private struct DiagnosisInput {
        let title: String
        let taggedBot: String?
        let scheduleDisplay: String
        let deliver: String?
        let timezone: String?
        let isPaused: Bool
        let pausedReason: String?
        let nextRunAt: Date?
        let lastRunAt: Date?
        let lastStatus: String?
        let lastError: String?
        let lastDeliveryError: String?
        let lastDeliveryUnverified: [String]
        let lastFireError: String?
        let lastFireErrorAt: Date?
        let runningSince: Date?
        let executionFailed: Bool
        let deliveryFailed: Bool
        let missedRun: Bool
    }

    private static let silentStatuses: Set<String> = ["no_change", "silent", "suppressed", "no_output"]

    private static func diagnose(
        input: DiagnosisInput,
        lastRun: CronRun?,
        runningProfile: String,
        expectedProfile: String?,
        ownerDisplayName: String?,
        refusal: RoutineRefusal?,
        now: Date,
        fallbackTimeZone: TimeZone
    ) -> RoutineDeliveryDiagnosis {
        let resolvedZone = RoutineScheduleFormatter.resolveTimeZone(
            ianaIdentifier: input.timezone,
            fallback: fallbackTimeZone
        )
        let target = RoutineDeliveryTarget.parse(input.deliver)
        let cleanRunningProfile = runningProfile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "default"
            : runningProfile.trimmingCharacters(in: .whitespacesAndNewlines)

        let intendedProfile = nonEmpty(expectedProfile) ?? nonEmpty(input.taggedBot) ?? nonEmpty(target.targetProfile)
        let profileMismatch: RoutineProfileMismatch?
        if let intendedProfile, intendedProfile.caseInsensitiveCompare(cleanRunningProfile) != .orderedSame {
            profileMismatch = RoutineProfileMismatch(
                runningProfile: cleanRunningProfile,
                targetProfile: intendedProfile,
                targetDisplayName: ownerDisplayName
            )
        } else {
            profileMismatch = nil
        }

        let ownerProfile = intendedProfile ?? cleanRunningProfile
        let ownerLabel = RoutineProfileMismatch.ownerLabel(profile: ownerProfile, displayName: ownerDisplayName)

        let nextRunLabel: String?
        let nextRunCompactAX5: String?
        if input.isPaused {
            nextRunLabel = "Paused"
            nextRunCompactAX5 = "Paused"
        } else if let next = input.nextRunAt {
            nextRunLabel = RoutineScheduleFormatter.nextRunLabel(
                next,
                now: now,
                timeZoneIdentifier: input.timezone,
                fallbackTimeZone: fallbackTimeZone
            )
            nextRunCompactAX5 = RoutineScheduleFormatter.compactNextRunAX5(
                next,
                timeZoneIdentifier: input.timezone,
                fallbackTimeZone: fallbackTimeZone
            )
        } else {
            nextRunLabel = nil
            nextRunCompactAX5 = nil
        }

        let referenceDate = input.nextRunAt ?? input.lastRunAt ?? now
        let listScheduleLine = RoutineScheduleFormatter.listScheduleLine(
            scheduleDisplay: input.scheduleDisplay,
            deliver: input.deliver,
            referenceDate: referenceDate,
            timeZoneIdentifier: input.timezone,
            fallbackTimeZone: fallbackTimeZone
        )

        let ranAt = lastRun?.startedAt ?? input.lastRunAt
        let duration = lastRun?.duration
        let compactRunTime = ranAt.map {
            RoutineScheduleFormatter.compactTimeWithZone($0, timeZoneIdentifier: input.timezone, fallbackTimeZone: fallbackTimeZone)
        }
        let durationText = duration.map(RoutineScheduleFormatter.durationLabel)
        let scheduleSummaryForDraft: String = {
            if let time = compactRunTime {
                let zone = resolvedZone.explicitLabel(at: ranAt ?? now)
                let clock = time.split(separator: " ").first.map(String.init) ?? time
                return "\(clock) \(zone)"
            }
            let humanized = ScheduleText.humanize(input.scheduleDisplay)
            let zone = resolvedZone.explicitLabel(at: referenceDate)
            return humanized.isEmpty ? zone : "\(humanized) · \(zone)"
        }()

        let statusLower = input.lastStatus?.lowercased() ?? ""
        let isRanWithoutOutput: Bool = {
            guard !input.executionFailed, !input.deliveryFailed, !input.missedRun else { return false }
            if silentStatuses.contains(statusLower) { return true }
            if let lastRun, lastRun.ranWithoutOutput { return true }
            return false
        }()

        // 1. Live execution preserves "Running now · 24 s".
        if let since = input.runningSince {
            let elapsed = max(0, Int(now.timeIntervalSince(since).rounded()))
            let exec = RoutineExecutionFact(
                outcome: .running,
                headline: "Running now · \(elapsed) s",
                detail: "Started at \(RoutineScheduleFormatter.compactTimeWithZone(since, timeZoneIdentifier: input.timezone, fallbackTimeZone: fallbackTimeZone))",
                ranAt: since
            )
            let deliv = RoutineDeliveryFact(outcome: .notApplicable, target: target)
            return RoutineDeliveryDiagnosis(
                kind: .running(since: since),
                tone: .active,
                badgeText: "Running now",
                headline: exec.headline,
                detail: exec.detail,
                execution: exec,
                delivery: deliv,
                profileMismatch: profileMismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: nil
            )
        }

        // 2. Retry uncertainty (`control_socket_no_answer`): never auto-retried.
        if refusal == .gatewayDidNotAnswer {
            let exec = RoutineExecutionFact(
                outcome: .retryUncertain,
                headline: RoutineRefusal.gatewayDidNotAnswer.shortTitle,
                detail: RoutineRefusal.gatewayDidNotAnswer.guidance,
                ranAt: ranAt,
                durationSeconds: duration
            )
            let deliv = RoutineDeliveryFact(outcome: .notApplicable, target: target)
            return RoutineDeliveryDiagnosis(
                kind: .retryUncertain,
                tone: .caution,
                badgeText: "May still start",
                headline: exec.headline,
                detail: exec.detail,
                execution: exec,
                delivery: deliv,
                profileMismatch: profileMismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: nil
            )
        }

        // 3. Last run didn't start (`last_fire_error`): job never ran.
        // In Hermes (`cron/jobs.py`), `note_fire_forward_failure` stamps `last_fire_error` without
        // clearing an older `last_status: "error"` / `last_error`, and `mark_job_run` only clears
        // `last_fire_error` on `success == True`. Compare timestamps when both exist so a newer
        // missed fire surfaces as `.didNotStart` instead of being masked by an older execution error.
        let fireErrorSupersedesExecution: Bool = {
            guard input.missedRun, input.lastFireError != nil else { return false }
            if !input.executionFailed || input.lastError == nil {
                return true
            }
            if let fireAt = input.lastFireErrorAt {
                guard let ranAt else { return true }
                return fireAt >= ranAt
            }
            return false
        }()
        if fireErrorSupersedesExecution, let fireError = input.lastFireError {
            let fireTime = (input.lastFireErrorAt ?? ranAt).map {
                RoutineScheduleFormatter.compactTimeWithZone($0, timeZoneIdentifier: input.timezone, fallbackTimeZone: fallbackTimeZone)
            }
            let headline = fireTime.map { "Last run didn't start · \($0)" } ?? "Last run didn't start"
            let detail = "last_fire_error: \(fireError)"
            let exec = RoutineExecutionFact(
                outcome: .didNotStart,
                headline: headline,
                detail: detail,
                ranAt: input.lastFireErrorAt ?? ranAt
            )
            let deliv = RoutineDeliveryFact(outcome: .notApplicable, target: target)
            let draft = RoutineRepairDraft.build(
                routineName: input.title,
                profile: cleanRunningProfile,
                scheduleSummary: scheduleSummaryForDraft,
                deliveryTarget: target,
                failureReason: fireError,
                kind: .didNotStart
            )
            return RoutineDeliveryDiagnosis(
                kind: .didNotStart,
                tone: .danger,
                badgeText: "Didn't start",
                headline: headline,
                detail: detail,
                execution: exec,
                delivery: deliv,
                profileMismatch: profileMismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: draft
            )
        }

        // 4. Execution failed (`error` / `blocked_config` / `last_error`).
        if input.executionFailed {
            let headline = compactRunTime.map { "Last run failed · \($0)" } ?? "Last run failed"
            let detail = input.lastError ?? lastRun?.error ?? "The routine stopped before it could finish."
            let exec = RoutineExecutionFact(
                outcome: .failed,
                headline: headline,
                detail: detail,
                ranAt: ranAt,
                durationSeconds: duration
            )
            let deliv = RoutineDeliveryFact(outcome: .notApplicable, target: target)
            let draft = RoutineRepairDraft.build(
                routineName: input.title,
                profile: cleanRunningProfile,
                scheduleSummary: scheduleSummaryForDraft,
                deliveryTarget: target,
                failureReason: detail,
                kind: .executionFailed
            )
            return RoutineDeliveryDiagnosis(
                kind: .executionFailed,
                tone: .danger,
                badgeText: "Failed",
                headline: headline,
                detail: detail,
                execution: exec,
                delivery: deliv,
                profileMismatch: profileMismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: draft
            )
        }

        // 5. Delivery failed: Execution succeeded (output saved) vs Delivery failed (results didn't arrive).
        if input.deliveryFailed {
            let execParts = ["Job ran and finished", compactRunTime, durationText].compactMap { $0 }
            let execHeadline = execParts.joined(separator: " · ")
            let pastRunsOwner: String = {
                if let display = nonEmpty(ownerDisplayName) {
                    return "\(display)'s Past runs"
                }
                return "Past runs"
            }()
            let execDetail = "Output saved in \(pastRunsOwner) · Read inline"
            let exec = RoutineExecutionFact(
                outcome: .succeeded,
                headline: execHeadline,
                detail: execDetail,
                ranAt: ranAt,
                durationSeconds: duration,
                outputSavedInPastRuns: true,
                savedOutputSummary: lastRun?.summary
            )

            let delivHeadline = "Delivery failed · Results didn't arrive"
            let delivDetail = deliveryFailureSentence(target: target, error: input.lastDeliveryError)
            let deliv = RoutineDeliveryFact(
                outcome: .failed,
                headline: delivHeadline,
                detail: delivDetail,
                rawError: input.lastDeliveryError,
                target: target,
                unverifiedTargets: input.lastDeliveryUnverified
            )
            let draft = RoutineRepairDraft.build(
                routineName: input.title,
                profile: cleanRunningProfile,
                scheduleSummary: scheduleSummaryForDraft,
                deliveryTarget: target,
                failureReason: input.lastDeliveryError,
                kind: .deliveryFailed
            )
            return RoutineDeliveryDiagnosis(
                kind: .deliveryFailed,
                tone: .warning,
                badgeText: "Delivery failed",
                headline: delivHeadline,
                detail: delivDetail,
                execution: exec,
                delivery: deliv,
                profileMismatch: profileMismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: draft
            )
        }

        // 6. Wrong profile mismatch (runs in `default` while targeting a Bot profile).
        if let mismatch = profileMismatch, !input.isPaused {
            let execOutcome: RoutineExecutionFact.Outcome = ranAt != nil ? .succeeded : .notYetRun
            let execHeadline = compactRunTime.map { "Last ran · \($0)" } ?? "Runs in \(mismatch.runningProfile)"
            let exec = RoutineExecutionFact(
                outcome: execOutcome,
                headline: execHeadline,
                detail: mismatch.detail,
                ranAt: ranAt,
                durationSeconds: duration,
                outputSavedInPastRuns: ranAt != nil && !isRanWithoutOutput,
                savedOutputSummary: lastRun?.summary
            )
            let deliv = RoutineDeliveryFact(
                outcome: input.lastDeliveryUnverified.isEmpty ? .notApplicable : .unverified,
                target: target,
                unverifiedTargets: input.lastDeliveryUnverified
            )
            let draft = RoutineRepairDraft.build(
                routineName: input.title,
                profile: mismatch.runningProfile,
                scheduleSummary: scheduleSummaryForDraft,
                deliveryTarget: target,
                failureReason: nil,
                kind: .wrongProfile,
                targetProfileForMismatch: mismatch.targetProfile
            )
            return RoutineDeliveryDiagnosis(
                kind: .wrongProfile,
                tone: .caution,
                badgeText: "Wrong profile",
                headline: mismatch.headline,
                detail: mismatch.detail,
                execution: exec,
                delivery: deliv,
                profileMismatch: mismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: draft
            )
        }

        // 7. Paused.
        if input.isPaused {
            let exec = RoutineExecutionFact(
                outcome: ranAt != nil ? .succeeded : .notYetRun,
                headline: "Paused",
                detail: input.pausedReason ?? "This routine won't run until you resume it.",
                ranAt: ranAt,
                durationSeconds: duration,
                outputSavedInPastRuns: ranAt != nil && !isRanWithoutOutput,
                savedOutputSummary: lastRun?.summary
            )
            let deliv = RoutineDeliveryFact(outcome: .notApplicable, target: target)
            return RoutineDeliveryDiagnosis(
                kind: .paused,
                tone: .caution,
                badgeText: "Paused",
                headline: "Paused",
                detail: input.pausedReason,
                execution: exec,
                delivery: deliv,
                profileMismatch: profileMismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: nil
            )
        }

        // 8. Ran without output (clean silent run — explicitly not an error).
        if isRanWithoutOutput {
            let parts = ["Ran without output", compactRunTime, durationText].compactMap { $0 }
            let headline = parts.joined(separator: " · ")
            let detail = "Completed cleanly with nothing new to post · Not an error"
            let exec = RoutineExecutionFact(
                outcome: .succeededWithoutOutput,
                headline: headline,
                detail: detail,
                ranAt: ranAt,
                durationSeconds: duration,
                outputSavedInPastRuns: false
            )
            let deliv = RoutineDeliveryFact(
                outcome: .suppressed,
                headline: "Nothing new to deliver",
                detail: detail,
                target: target
            )
            return RoutineDeliveryDiagnosis(
                kind: .ranWithoutOutput,
                tone: .neutral,
                badgeText: "Ran · No output",
                headline: headline,
                detail: detail,
                execution: exec,
                delivery: deliv,
                profileMismatch: profileMismatch,
                resolvedTimeZone: resolvedZone,
                nextRunLabel: nextRunLabel,
                nextRunCompactAX5: nextRunCompactAX5,
                listScheduleLine: listScheduleLine,
                deliveryTarget: target,
                ownerLabel: ownerLabel,
                repairDraft: nil
            )
        }

        // 9. Normal scheduled state.
        let execOutcome: RoutineExecutionFact.Outcome = ranAt != nil ? .succeeded : .notYetRun
        let execHeadline: String = {
            if let time = compactRunTime {
                let parts = ["Job ran and finished", time, durationText].compactMap { $0 }
                return parts.joined(separator: " · ")
            }
            return nextRunLabel.map { "Scheduled · \($0)" } ?? "Scheduled"
        }()
        let exec = RoutineExecutionFact(
            outcome: execOutcome,
            headline: execHeadline,
            detail: ranAt != nil ? "Last run completed normally." : "Waiting for the first scheduled run.",
            ranAt: ranAt,
            durationSeconds: duration,
            outputSavedInPastRuns: ranAt != nil,
            savedOutputSummary: lastRun?.summary
        )
        let delivOutcome: RoutineDeliveryFact.Outcome = {
            if !input.lastDeliveryUnverified.isEmpty { return .unverified }
            return ranAt != nil ? .delivered : .notApplicable
        }()
        let deliv = RoutineDeliveryFact(
            outcome: delivOutcome,
            headline: delivOutcome == .unverified ? "Delivery unverified" : nil,
            detail: delivOutcome == .unverified ? "The platform accepted the send without confirming delivery." : nil,
            target: target,
            unverifiedTargets: input.lastDeliveryUnverified
        )
        return RoutineDeliveryDiagnosis(
            kind: .scheduled,
            tone: .neutral,
            badgeText: nil,
            headline: nextRunLabel ?? "Scheduled",
            detail: nil,
            execution: exec,
            delivery: deliv,
            profileMismatch: profileMismatch,
            resolvedTimeZone: resolvedZone,
            nextRunLabel: nextRunLabel,
            nextRunCompactAX5: nextRunCompactAX5,
            listScheduleLine: listScheduleLine,
            deliveryTarget: target,
            ownerLabel: ownerLabel,
            repairDraft: nil
        )
    }

    private static func deliveryFailureSentence(target: RoutineDeliveryTarget, error: String?) -> String {
        let lower = error?.lowercased() ?? ""
        let rejected = lower.contains("rejected")
            || lower.contains("403")
            || lower.contains("401")
            || lower.contains("forbidden")
            || lower.contains("unauthorized")
            || lower.contains("removed")
        if !target.isLocalOnly {
            if rejected {
                return "The routine completed normally, but \(target.channelName) rejected the post."
            }
            return "The routine completed normally, but delivery to \(target.channelName) failed."
        }
        return "The routine completed normally, but its results didn't arrive."
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

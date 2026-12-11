import Foundation

/// The status words for a gateway or Bot Mode that isn't working, said the same everywhere they
/// show: the sidebar's line, the navigation subtitle and Settings' rows (`docs/errors.md` §5.3).
public struct StatusWords: Equatable, Sendable {
    /// Which dot: grey offline, amber while the app retries, orange when only the person can fix
    /// it, red when Hermes answers but its gateway is down (`docs/errors.md` §7.5).
    public enum Tone: Sendable, Equatable {
        case offline, retrying, needsYou, down
    }

    public let tone: Tone
    /// The sidebar's line: "Can't reach · trying again in 8 s".
    public let line: String
    /// Settings' short word beside the dot.
    public let title: String
    /// What Settings adds to the address line.
    public let detail: String?

    /// A gateway that failed. `retrying` says the app looks again by itself, and `seconds` how
    /// long until it does, when the place showing it counts down.
    public static func gateway(_ problem: Problem?, retrying: Bool, seconds: Int? = nil) -> StatusWords {
        if let words = needsYou(problem) { return words }
        if problem?.id == "conn.offline" {
            let offline = String(localized: "Offline")
            return StatusWords(tone: .offline, line: offline, title: offline, detail: nil)
        }
        let title = String(localized: "Can't reach")
        guard retrying else { return StatusWords(tone: .retrying, line: title, title: title, detail: nil) }
        let trying = if let seconds, seconds > 0 {
            String(localized: "trying again in \(seconds) s")
        } else {
            String(localized: "trying again")
        }
        return StatusWords(tone: .retrying, line: "\(title) · \(trying)", title: title, detail: trying)
    }

    /// Bot Mode that stopped or can't connect, while chats still work over the gateway.
    public static func botMode(_ problem: Problem) -> StatusWords {
        if let words = needsYou(problem) { return words }
        // The headline names the host: "Studio Mac's gateway isn't running".
        switch problem.id {
        case "bot.close4513":
            return StatusWords(tone: .down, line: problem.headline, title: String(localized: "Not running"), detail: nil)
        case "bot.gatewayStarting":
            return StatusWords(tone: .retrying, line: problem.headline + "…", title: String(localized: "Starting…"), detail: nil)
        default:
            break
        }
        return StatusWords(tone: .retrying, line: String(localized: "Bots offline · chats still work"),
                           title: String(localized: "Bots offline"), detail: String(localized: "chats still work"))
    }

    /// A cause only the person can fix: "Needs you · Key rejected".
    private static func needsYou(_ problem: Problem?) -> StatusWords? {
        guard let problem, problem.emphasis == .needsYou, let status = problem.status,
              let line = problem.statusLine else { return nil }
        return StatusWords(tone: .needsYou, line: line, title: String(localized: "Needs you"), detail: status)
    }
}

import Foundation

/// A gateway refusal that is only a name for code (`use_session_mutation_model`,
/// `invalid_params`). It says nothing to a person, so the app shows plain words in its place and
/// keeps the name for Details and Copy Details (`docs/errors.md` §2.1).
public enum MachineToken {
    /// The name the first line of `message` consists of, or `nil` when it is words: a sentence, a
    /// plain word ("busy"), or several words around a name ("browser.enabled is not set"). Banners
    /// show that line alone, so what follows it doesn't hide the name from Details.
    public static func token(in message: String) -> String? {
        let trimmed = Problem.firstLine(message)
        let name = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!`'\""))
        guard name.count <= maximumLength, let first = name.unicodeScalars.first, isLetter(first) else { return nil }
        var hasSeparator = false
        var lastWasSeparator = false
        for scalar in name.unicodeScalars {
            if separators.contains(scalar) {
                hasSeparator = true
                lastWasSeparator = true
            } else if isLetter(scalar) || ("0"..."9").contains(scalar) {
                lastWasSeparator = false
            } else {
                return nil
            }
        }
        return hasSeparator && !lastWasSeparator ? name : nil
    }

    /// What to say in place of `message` when it is a name for code, `nil` when it can be shown.
    public static func words(for message: String) -> String? {
        guard let token = token(in: message) else { return nil }
        return switch token {
        case "use_session_mutation_model":
            // Newer gateways change a chat's model another way, which the app uses only where the
            // gateway says it can.
            String(localized: "This gateway couldn't change the setting here. It may need an update.")
        case "session_busy":
            String(localized: "Hermes is still busy with this chat. Try again when it's done.")
        default:
            String(localized: "The gateway rejected the request.")
        }
    }

    /// Longer than any code Hermes answers with, short enough for one line in Details.
    private static let maximumLength = 80
    private static let separators: Set<Unicode.Scalar> = ["_", "-", ".", ":"]

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }
}

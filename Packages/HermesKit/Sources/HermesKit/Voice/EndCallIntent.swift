import Foundation

/// Whether a settled turn the person said is them ending the call (`docs/voice.md` §4.7): “hang
/// up”, “end the call”, or a closing such as “that’s all, thanks” or “bye for now”.
///
/// It errs towards carrying on. Every word has to belong to a closing, so a farewell inside a
/// request (“thanks, bye, actually check my calendar first”), a question (“how do I end a
/// call?”) or a negation (“don’t hang up yet”) never ends the call. “That’s all” or “we’re done”
/// alone could answer a question, so they end it only with thanks, a farewell or “for now”.
/// English only, like the stop words (`TalkEars.isStopPhrase`).
public enum EndCallIntent {
    /// A closing turn is short.
    static let longest = 10

    /// Whether `words` end the call. `names` are the Bot's name as it might be said (“bye,
    /// Hermes”).
    public static func isEndingCall(_ words: String, names: [String] = []) -> Bool {
        // A question is never a closing, however it ends.
        guard !words.contains("?"), !words.contains("¿") else { return false }
        let said = SpokenAnswers.normalized(words).split(separator: " ").map(String.init)
        guard !said.isEmpty, said.count <= longest else { return false }
        let named = Set(names.flatMap { SpokenAnswers.normalized($0).split(separator: " ").map(String.init) })
        var kinds: Set<Kind> = []
        var index = 0
        while index < said.count {
            if let (kind, length) = phrase(in: said, at: index) {
                kinds.insert(kind)
                index += length
            } else if fillers.contains(said[index]) || named.contains(said[index]) {
                index += 1
            } else {
                return false
            }
        }
        if kinds.contains(.hangUp) || kinds.contains(.farewell) { return true }
        return kinds.contains(.done) && (kinds.contains(.thanks) || kinds.contains(.forNow))
    }

    enum Kind {
        /// “Hang up”, “end the call”: ends it alone.
        case hangUp
        /// “Bye”, “see you later”: ends it alone.
        case farewell
        /// “That’s all”, “we’re done”: ends it only with thanks, a farewell or “for now”.
        case done
        case thanks
        case forNow
    }

    /// The longest phrase that starts at `index`.
    private static func phrase(in said: [String], at index: Int) -> (Kind, Int)? {
        for (words, kind) in phrases where index + words.count <= said.count {
            if Array(said[index..<index + words.count]) == words { return (kind, words.count) }
        }
        return nil
    }

    /// Longest first, so “hang up the call” is one phrase and “good bye” isn’t “good”.
    private static let phrases: [([String], Kind)] = {
        let hangUp = [
            "hang up the call", "hang up now", "hang up", "end the call", "end this call", "end our call", "end call",
            "end the call now", "finish the call", "stop the call",
        ]
        let farewell = [
            "goodbye", "good bye", "bye bye", "byebye", "bye", "see you later", "see you soon", "see you", "see ya",
            "talk to you later", "talk later", "talk soon", "good night", "goodnight", "take care",
        ]
        let done = [
            "thats all", "that is all", "thats it", "that is it", "thatll be all", "that will be all",
            "were done", "we are done", "were all done", "all done", "im done", "i am done", "nothing else",
            "were finished", "we are finished", "im finished",
        ]
        let thanks = ["thank you very much", "thank you so much", "thanks very much", "thanks so much", "thanks a lot", "thank you", "thankyou", "thanks", "many thanks", "cheers", "ta"]
        let forNow = ["for now", "for today"]
        let all = hangUp.map { ($0, Kind.hangUp) } + farewell.map { ($0, Kind.farewell) } + done.map { ($0, Kind.done) }
            + thanks.map { ($0, Kind.thanks) } + forNow.map { ($0, Kind.forNow) }
        return all
            .map { (phrase, kind) in (phrase.split(separator: " ").map(String.init), kind) }
            .sorted { $0.0.count > $1.0.count }
    }()

    /// Words that carry nothing on their own around a closing (“okay, let’s hang up”).
    private static let fillers: Set<String> = [
        "okay", "ok", "okey", "alright", "all", "right", "so", "well", "great", "cool", "perfect", "good", "nice",
        "awesome", "fine", "yeah", "yes", "yep", "yup", "sure", "please", "lets", "let", "us", "then", "now",
        "just", "oh", "ah", "um", "uh", "hmm", "and", "you", "again", "really", "hermes",
    ]
}

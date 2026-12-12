import Testing
@testable import HermesKit

@Suite("Ending a call by voice")
struct EndCallIntentTests {
    @Test(arguments: ["end call", "hang up", "end the call", "hang up the call", "End the call.", "HANG UP!", "  hang   up  "])
    func theFixedPhrasesEndIt(_ words: String) {
        #expect(EndCallIntent.isEndingCall(words))
    }

    @Test(arguments: [
        "That's all, thanks.", "that’s all for now", "Okay, let's hang up.", "Bye for now.", "Goodbye.",
        "See you later, bye!", "We're done, thanks.", "All done, hang up.", "Thanks, bye.", "Okay, thank you, goodbye.",
        "bye bye", "Alright, that's it for today, thanks.", "Good night, Hermes.",
    ])
    func naturalClosingsEndIt(_ words: String) {
        #expect(EndCallIntent.isEndingCall(words))
    }

    @Test(arguments: [
        "How do I end a call?", "What phrase ends the call?", "Don't hang up yet.", "Can you explain how hang up works?",
        "Before we hang up, check the build.", "Don't end the call.", "Do not hang up", "hang up?", "should I hang up",
        "Never hang up on me.",
    ])
    func questionsAndMentionsCarryOn(_ words: String) {
        #expect(!EndCallIntent.isEndingCall(words))
    }

    @Test(arguments: [
        "Thanks, bye. Actually wait, check my calendar first.", "Bye. Also remind me to call the bank tomorrow.",
        "Say goodbye to the team for me.", "Thanks, that's all I needed to know about the deploy.",
        "End the call after you've checked the logs.", "Okay bye, but first send that email.",
        "Write a goodbye message for the release notes.",
    ])
    func aFarewellInsideARequestCarriesOn(_ words: String) {
        #expect(!EndCallIntent.isEndingCall(words))
    }

    @Test(arguments: ["Thanks.", "Okay.", "That's all.", "We're done.", "All done", "That's it", "Great, thank you", "Stop", "Hang on", ""])
    func acknowledgementsAloneCarryOn(_ words: String) {
        #expect(!EndCallIntent.isEndingCall(words))
    }

    @Test func aLongTurnIsNeverAClosing() {
        #expect(!EndCallIntent.isEndingCall("okay okay okay okay okay okay okay okay okay okay bye"))
        #expect(EndCallIntent.isEndingCall("okay okay okay bye"))
    }

    @Test func theBotsNameCanBeSaid() {
        #expect(EndCallIntent.isEndingCall("Bye, Nova.", names: ["Nova"]))
        #expect(!EndCallIntent.isEndingCall("Bye, Nova.", names: ["Atlas"]))
        #expect(EndCallIntent.isEndingCall("thanks Hermes, that's all"))
    }
}

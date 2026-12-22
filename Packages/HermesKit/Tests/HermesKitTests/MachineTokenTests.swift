import Testing
@testable import HermesKit

@Suite("A refusal that is only a name for code")
struct MachineTokenTests {
    @Test(arguments: [
        "use_session_mutation_model", "invalid_params", "session_busy", "not-found", "model.switch.denied",
        "gateway:stale_generation", "E_1001", " invalid_params\n", "invalid_params.",
    ])
    func namesForCodeAreFound(message: String) {
        #expect(MachineToken.token(in: message) != nil)
        #expect(MachineToken.words(for: message)?.contains("_") == false)
    }

    @Test func theNameIsKeptWithoutWhatSurroundsIt() {
        #expect(MachineToken.token(in: " `invalid_params`.\n") == "invalid_params")
    }

    /// The words and the name come from the same line, the one a banner shows.
    @Test func aNameOnTheFirstLineCounts() {
        #expect(MachineToken.token(in: "invalid_params\nfield: model") == "invalid_params")
        #expect(MachineToken.token(in: "No such model\ninvalid_params") == nil)
    }

    /// Anything a person can read stays as Hermes said it.
    @Test(arguments: [
        "", " ", "busy", "Failed.", "No such model", "browser.extension_control.enabled is not set",
        "Unknown model: gpt-6", "não_encontrado", "_", "a_", "4001", "/model", "https://example.com/a_b",
    ])
    func wordsAreLeftAlone(message: String) {
        #expect(MachineToken.token(in: message) == nil)
        #expect(MachineToken.words(for: message) == nil)
    }

    @Test func knownNamesSayWhatHappened() {
        #expect(MachineToken.words(for: "use_session_mutation_model")
            == "This gateway couldn't change the setting here. It may need an update.")
        #expect(MachineToken.words(for: "session_busy") == "Hermes is still busy with this chat. Try again when it's done.")
        #expect(MachineToken.words(for: "invalid_params") == "The gateway rejected the request.")
        #expect(MachineToken.words(for: "some_new_code") == "The gateway rejected the request.")
    }

    @Test func aTokenTooLongForDetailsIsNotOne() {
        #expect(MachineToken.token(in: String(repeating: "a_b", count: 60)) == nil)
    }
}

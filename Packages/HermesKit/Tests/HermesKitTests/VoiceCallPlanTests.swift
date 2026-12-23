import Foundation
import Testing
@testable import HermesKit

@Suite("Call voice card")
struct VoiceCallPlanTests {
    private func live(selected: String, mode: String, available: Bool, ready: Set<VoiceLiveEngine>) -> VoiceLiveStatus {
        VoiceLiveStatus(
            mode: mode, available: available, selected: selected,
            engines: Dictionary(uniqueKeysWithValues: VoiceLiveEngine.allCases.map { ($0, .init(available: ready.contains($0))) })
        )
    }

    private func plan(_ status: VoiceLiveStatus, saved: String? = nil, here: Bool = false,
                      cantStart: Set<VoiceLiveEngine> = []) -> VoiceCallPlan {
        VoiceCallPlan(state: .ready(listsEngines: status.listsEngines), live: status,
                      savedMode: saved ?? status.selected ?? status.mode, usesHermesVoiceHere: here, cantStart: cantStart)
    }

    @Test func autoNamesTheEngineItPicksAndCountsTheReadyOnes() {
        let plan = plan(live(selected: "auto", mode: "gpt-live", available: true, ready: [.gptLive, .geminiLive]))
        #expect(plan.answers == .live(.gptLive))
        #expect(plan.choices.map(\.title) == ["Auto · GPT-Live", "GPT-Live", "Grok Voice", "Gemini Live", "ElevenLabs", "Hermes Voice"])
        #expect(plan.choices.filter(\.isSelected).map(\.mode) == ["auto"])
        #expect(plan.choices.filter(\.needsSetup).compactMap(\.engine) == [.grokLive, .elevenLabsLive])
        #expect(plan.enginesSummary == "2 of 4 ready")
        #expect(!plan.showsPause, "A live engine hears the pause itself")
    }

    @Test func autoWithNothingReadyFallsBackToHermesVoice() {
        let plan = plan(live(selected: "auto", mode: "chained", available: false, ready: []))
        #expect(plan.answers == .hermesVoice(.noneReady))
        #expect(plan.choices.first?.title == "Auto · none ready")
        #expect(plan.showsPause)
        #expect(plan.enginesSummary == "0 of 4 ready")
    }

    @Test func autoNeverPicksElevenLabs() {
        // The person just tapped Auto: the status still answers for ElevenLabs.
        let status = live(selected: "elevenlabs-live", mode: "elevenlabs-live", available: true, ready: [.elevenLabsLive])
        #expect(plan(status).answers == .live(.elevenLabsLive))
        #expect(plan(status, saved: "auto").answers == .hermesVoice(.noneReady))
    }

    @Test func aTapShowsBeforeTheStatusCatchesUp() {
        let status = live(selected: "auto", mode: "gpt-live", available: true, ready: [.gptLive, .grokLive])
        let plan = plan(status, saved: "grok-live")
        #expect(plan.answers == .live(.grokLive))
        #expect(plan.choices.filter(\.isSelected).map(\.mode) == ["grok-live"])
    }

    @Test func aChosenEngineThatCannotRunSaysSo() {
        let plan = plan(live(selected: "grok-live", mode: "grok-live", available: false, ready: [.gptLive]))
        #expect(plan.answers == .hermesVoice(.engineNotReady(.grokLive)))
        #expect(plan.showsPause)
    }

    @Test func anEngineWhoseCallsFailIsNotReady() {
        // The gateway has a Gemini key, but the key reaches no live model.
        let chosen = plan(live(selected: "gemini-live", mode: "gemini-live", available: true, ready: [.gptLive, .geminiLive]),
                          cantStart: [.geminiLive])
        #expect(chosen.answers == .hermesVoice(.engineNotReady(.geminiLive)))
        #expect(chosen.choices.filter(\.needsSetup).compactMap(\.engine) == [.grokLive, .geminiLive, .elevenLabsLive])
        #expect(chosen.enginesSummary == "1 of 4 ready")
    }

    @Test func autoWalksPastAnEngineWhoseCallsFail() {
        let status = live(selected: "auto", mode: "gpt-live", available: true, ready: [.gptLive, .grokLive, .elevenLabsLive])
        let next = plan(status, cantStart: [.gptLive])
        #expect(next.answers == .live(.grokLive))
        #expect(next.choices.first?.title == "Auto · Grok Voice")
        #expect(plan(status, cantStart: [.gptLive, .grokLive]).answers == .hermesVoice(.noneReady), "Auto never picks ElevenLabs")
    }

    @Test func hermesVoiceIsChosenOrOnlyOnThisDevice() {
        let chosen = live(selected: "chained", mode: "chained", available: true, ready: [.gptLive])
        #expect(plan(chosen).answers == .hermesVoice(.chosen))
        let auto = live(selected: "auto", mode: "gpt-live", available: true, ready: [.gptLive])
        let here = plan(auto, here: true)
        #expect(here.answers == .hermesVoice(.thisDevice))
        #expect(here.showsPause)
        #expect(here.mode == "auto", "The gateway's own mode stays as it is")
    }

    @Test func anOlderHermesHasGPTLiveAndHermesVoiceOnly() {
        let status = VoiceLiveStatus(mode: "gpt-live", available: true)
        let plan = VoiceCallPlan(state: .ready(listsEngines: false), live: status, savedMode: "auto", usesHermesVoiceHere: false)
        #expect(plan.choices.map(\.title) == ["GPT-Live", "Hermes Voice"])
        #expect(plan.answers == .live(.gptLive))
        #expect(plan.enginesSummary == "Ready")
    }

    @Test func noStatusMakesUpNoEngines() {
        func answers(_ state: VoiceLiveEnginesState) -> VoiceCallPlan.Answers {
            let plan = VoiceCallPlan(state: state, live: nil, savedMode: "auto", usesHermesVoiceHere: false)
            #expect(plan.choices.isEmpty)
            #expect(plan.enginesSummary == nil)
            return plan.answers
        }
        #expect(answers(.loading) == .checking)
        #expect(answers(.failed("500")) == .unknown)
        #expect(answers(.botModeDisconnected) == .hermesVoice(.noLiveVoice))
        #expect(answers(.routeMissing) == .hermesVoice(.noLiveVoice))
    }
}

@Suite("Voice setup health")
struct VoiceSetupHealthTests {
    private func status(_ feature: String, _ title: String, _ state: SetupStatus.State) -> SetupStatus {
        SetupStatus(id: VoiceSetupRules.id(feature, profile: nil), state: state, title: title)
    }

    @Test func foldsToOneLineWhenEverythingIsReady() {
        let health = VoiceSetupHealth([
            status("talk", "Talk", .ready), status("listen", "Listen", .ready), status("messages", "Voice messages", .ready),
        ])
        #expect(health.isAllReady)
        #expect(health.headline == "Talk, Listen and voice messages are ready")
        #expect(health.state == .ready)
    }

    @Test func putsWhatHasNoFallbackFirstAndKeepsTheReadyOnesInOneLine() {
        let health = VoiceSetupHealth([
            status("talk", "Talk", .limited), status("listen", "Listen", .ready), status("messages", "Voice messages", .notSetUp),
        ])
        #expect(!health.isAllReady)
        #expect(health.attention.map(\.title) == ["Voice messages", "Talk"])
        #expect(health.headline == "2 voice features need setup")
        #expect(health.readyLine == "Listen is ready")
        #expect(health.state == .notSetUp)
    }

    @Test func namesTheOneThingThatNeedsSetup() {
        #expect(VoiceSetupHealth([status("talk", "Talk", .limited)]).headline == "Talk needs setup")
        #expect(VoiceSetupHealth([status("messages", "Voice messages", .limited)]).headline == "Voice messages need setup")
    }

    @Test func neverCallsAnUnreadStatusReady() {
        let checking = VoiceSetupHealth([status("talk", "Talk", .checking), status("listen", "Listen", .ready)])
        #expect(!checking.isAllReady)
        #expect(checking.headline == "Checking voice setup…")
        #expect(VoiceSetupHealth([status("talk", "Talk", .unknown)]).headline == "Can’t check every voice feature")
        #expect(VoiceSetupHealth([]).state == .checking)
    }
}

@Suite("Voice shortlist")
struct VoiceShortlistTests {
    @Test func keepsTheOrderAndTheChosenVoice() {
        let all = ["marin", "cedar", "quartz", "ember", "sol"]
        #expect(VoiceShortlist.ids(all, selected: "Cedar") == ["marin", "cedar", "quartz"])
        #expect(VoiceShortlist.ids(all, selected: "sol") == ["marin", "cedar", "sol"])
        #expect(VoiceShortlist.ids(all, selected: "unknown") == ["marin", "cedar", "quartz"])
        #expect(VoiceShortlist.ids(["a", "b"], selected: "b") == ["a", "b"])
    }
}

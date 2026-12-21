import Foundation
import Testing
@testable import HermesKit

/// Finding a pinned widget's reply in its chat (`docs/widgets.md` §4.1).
@Suite("PinnedWidgetSource")
struct PinnedWidgetSourceTests {
    private let gateway = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!

    private func reply(_ id: String, _ answer: String = "Done.") -> TranscriptItem {
        .assistant(AssistantTurn(id: id, answer: answer))
    }

    private func ask(_ id: String) -> TranscriptItem {
        .user(UserEntry(id: id, text: "How did I do?"))
    }

    private var chat: [TranscriptItem] {
        [
            ask("u1"), reply("t1"),
            ask("u2"), reply("t2"),
            ask("u3"), reply("t3", "Here it is.\n\n::widget{id=\"w_steps001\"}"),
            ask("u4"), reply("t4"),
        ]
    }

    private func ref(turnID: String) -> PinnedWidgetRef {
        PinnedWidgetRef(
            gatewayID: gateway, chatID: "chat_1", turnID: turnID, widgetID: "w_steps001",
            savedRevision: 1, savedAt: .now, sourceLabel: "Turn 3", title: "Steps"
        )
    }

    @Test func findsTheReplyAndItsPlace() throws {
        let location = try #require(PinnedWidgetSource.locate(widgetID: "w_steps001", in: chat))
        #expect(location.turnID == "t3")
        #expect(location.ordinal == 3)
        #expect(location.label == "Turn 3")
    }

    @Test func findsAWidgetBetweenSteps() throws {
        let turn = AssistantTurn(id: "t9", steps: [.narration(id: "n1", text: "::widget{id=\"w_steps001\"}")], answer: "Done.")
        let location = try #require(PinnedWidgetSource.locate(widgetID: "w_steps001", in: [ask("u1"), .assistant(turn)]))
        #expect(location == .init(turnID: "t9", ordinal: 1))
    }

    @Test func aWidgetNoReplyShowsIsMissing() {
        #expect(PinnedWidgetSource.locate(widgetID: "w_other001", in: chat) == nil)
    }

    @Test func turnIDsAreTheReplies() {
        #expect(PinnedWidgetSource.turnIDs(in: chat) == ["t1", "t2", "t3", "t4"])
    }

    @Test func aPinKeepsItsReplyWhileItStillShowsTheWidget() throws {
        var items = chat
        items.append(reply("t5", "Again:\n\n::widget{id=\"w_steps001\"}"))
        #expect(PinnedWidgetSource.locate(ref(turnID: "t3"), in: items)?.turnID == "t3")
        #expect(PinnedWidgetSource.anchored(ref(turnID: "t3"), in: items).turnID == "t3")
        // Pinned from the later reply, it returns there.
        #expect(PinnedWidgetSource.locate(ref(turnID: "t5"), in: items)?.ordinal == 5)
    }

    @Test func aPinFromARunningReplyFollowsTheStoredRow() {
        let anchored = PinnedWidgetSource.anchored(ref(turnID: "live-1"), in: chat)
        #expect(anchored.turnID == "t3")
        #expect(anchored.widgetID == "w_steps001")
        let valid = anchored.validateSourceReturn(
            inGateway: gateway, chatID: "chat_1", availableTurnIDs: PinnedWidgetSource.turnIDs(in: chat)
        )
        #expect(valid == .valid(anchored.sourceReturnTarget))
    }

    @Test func aPinWhoseWidgetIsGoneKeepsItsTurnAndCannotReturn() {
        let gone = ref(turnID: "t7")
        let items = [ask("u1"), reply("t1")]
        #expect(PinnedWidgetSource.anchored(gone, in: items) == gone)
        #expect(gone.validateSourceReturn(inGateway: gateway, chatID: "chat_1", availableTurnIDs: PinnedWidgetSource.turnIDs(in: items)) == .turnMissing)
    }
}

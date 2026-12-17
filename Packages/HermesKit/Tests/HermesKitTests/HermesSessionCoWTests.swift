import Foundation
import HermesKit
import Testing

/// `HermesSession` keeps its cold metadata in a copy-on-write box: copies stay equal and hash
/// alike, mutating one copy never alters another, and JSON round-trips match every field.
@Suite("HermesSession copy-on-write metadata")
struct HermesSessionCoWTests {
    @Test func copiesStayIndependentWhenColdMetadataChanges() {
        var original = HermesSession(
            id: "s-1", source: "api_server", model: "claude-opus",
            title: "First", startedAt: Date(timeIntervalSince1970: 1_000),
            lastActive: Date(timeIntervalSince1970: 2_000), preview: "Hello", messageCount: 4
        )
        original.endReason = "completed"
        original.toolCallCount = 3
        original.inputTokens = 120
        original.outputTokens = 450
        original.estimatedCostUSD = 0.02
        original.parentSessionID = "parent-1"
        original.lineageRootID = "root-1"

        var copy = original
        #expect(copy == original)
        #expect(copy.hashValue == original.hashValue)

        copy.preview = "Updated preview"
        copy.messageCount = 9
        copy.lineageRootID = "root-2"

        #expect(copy != original)
        #expect(original.preview == "Hello")
        #expect(original.messageCount == 4)
        #expect(original.lineageRootID == "root-1")
        #expect(copy.preview == "Updated preview")
        #expect(copy.messageCount == 9)
        #expect(copy.lineageRootID == "root-2")
    }

    @Test func equalValuesAcrossDistinctBoxesMatchAndHashAlike() {
        var a = HermesSession(id: "s-2", source: "telegram", model: "m1", startedAt: nil, lastActive: nil, preview: "Hi", messageCount: 1)
        var b = HermesSession(id: "s-2", source: "cli", model: "m1", startedAt: nil, lastActive: nil, preview: "Other", messageCount: 2)
        b.source = "telegram"
        b.preview = "Hi"
        b.messageCount = 1
        a.estimatedCostUSD = 0.5
        b.estimatedCostUSD = 0.5

        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(Set([a, b]).count == 1)
    }

    @Test func codableRoundTripPreservesAllMetadata() throws {
        let json = """
        {
          "id": "s-3",
          "source": "discord",
          "model": "gpt-5",
          "title": "Design review",
          "started_at": 1700000000,
          "ended_at": 1700000500,
          "end_reason": "stopped",
          "message_count": 12,
          "tool_call_count": 5,
          "input_tokens": 1000,
          "output_tokens": 2000,
          "estimated_cost_usd": 0.125,
          "parent_session_id": "s-parent",
          "last_active": 1700000400,
          "preview": "Check this layout",
          "_lineage_root_id": "s-root",
          "pinned": true,
          "archived": false,
          "is_internal_child": true,
          "last_read_at": 1700000300
        }
        """
        let decoded = try JSONDecoder().decode(HermesSession.self, from: Data(json.utf8))
        let encoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(HermesSession.self, from: encoded)
        #expect(roundTripped == decoded)
        #expect(roundTripped.source == "discord")
        #expect(roundTripped.model == "gpt-5")
        #expect(roundTripped.endReason == "stopped")
        #expect(roundTripped.messageCount == 12)
        #expect(roundTripped.toolCallCount == 5)
        #expect(roundTripped.inputTokens == 1000)
        #expect(roundTripped.outputTokens == 2000)
        #expect(roundTripped.estimatedCostUSD == 0.125)
        #expect(roundTripped.parentSessionID == "s-parent")
        #expect(roundTripped.lineageRootID == "s-root")
        #expect(roundTripped.pinned == true)
        #expect(roundTripped.isInternalChild == true)
    }
}

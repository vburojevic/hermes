import Foundation
import Testing
@testable import HermesKit

/// Bot Mode's skills routes (`docs/bots-groups-skills.md` §3): `GET /api/skills` lists every
/// skill with its switch, `PUT /api/skills/toggle` saves one.
@Suite("Skills over Bot Mode")
struct BackendSkillsTests {
    private static func json(_ status: Int, _ text: String) -> LoopbackServer.Answer {
        .page(status, "application/json", Data(text.utf8))
    }

    private static let listed = #"""
    [
      {"name": "arxiv", "description": "Search and summarize arXiv papers.", "category": "research",
       "locked": false, "enabled": true, "usage": {"uses": 4}, "provenance": "bundled"},
      {"name": "blogwatcher", "description": "Follow blogs and newsletters.", "category": "research",
       "locked": false, "enabled": false, "usage": null, "provenance": "hub"},
      {"name": "deep-research", "description": "Many sources, one answer.", "category": "research",
       "locked": true, "enabled": true, "provenance": "agent"},
      {"name": "", "description": "No name, so not a skill."}
    ]
    """#

    @Test func listsSkillsThatAreOffAndLocked() async throws {
        let server = try await LoopbackServer.start { line, _ in
            line.hasPrefix("GET /api/skills") ? Self.json(200, Self.listed) : Self.json(404, #"{"detail":"Not Found"}"#)
        }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        let skills = try await client.backendSkills(profile: nil)
        #expect(skills.map(\.name) == ["arxiv", "blogwatcher", "deep-research"])
        #expect(skills.map(\.isEnabled) == [true, false, true])
        #expect(skills.map(\.locked) == [false, false, true])
        #expect(skills.map(\.provenance) == ["bundled", "hub", "agent"])
        #expect(skills[0].category == "research")
        #expect(server.requests == ["GET /api/skills HTTP/1.1"])
    }

    @Test func asksForTheBotsProfile() async throws {
        let server = try await LoopbackServer.start { line, _ in
            line.hasPrefix("GET /api/skills") ? Self.json(200, "[]") : Self.json(404, "{}")
        }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        #expect(try await client.backendSkills(profile: "research").isEmpty)
        #expect(server.requests == ["GET /api/skills?profile=research HTTP/1.1"])
    }

    @Test func savesASwitch() async throws {
        let server = try await LoopbackServer.start { line, _ in
            line.hasPrefix("PUT /api/skills/toggle")
                ? Self.json(200, #"{"ok":true,"name":"arxiv","enabled":false}"#)
                : Self.json(404, "{}")
        }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        #expect(try await client.toggleSkill(name: "arxiv", enabled: false, profile: "research") == false)
        #expect(server.requests == ["PUT /api/skills/toggle?profile=research HTTP/1.1"])
    }

    @Test func aRefusedSignInSaysSo() async throws {
        let server = try await LoopbackServer.start { _, _ in Self.json(401, #"{"detail":"Unauthorized"}"#) }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("wrong"))
        await #expect(throws: BackendClient.Failure.signInRequired) { try await client.backendSkills(profile: nil) }
    }

    @Test func aServerFailureKeepsItsStatus() async throws {
        let server = try await LoopbackServer.start { _, _ in Self.json(500, #"{"detail":"Internal Server Error"}"#) }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        do {
            try await client.toggleSkill(name: "arxiv", enabled: false, profile: nil)
            Issue.record("A 500 saved the switch")
        } catch let BackendClient.Failure.http(status, _) {
            #expect(status == 500)
        }
    }
}

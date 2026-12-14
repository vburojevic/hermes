import Foundation

// Boards from Hermes Desktop (`docs/chat.md` §3): the community hermes-genui plugin keeps each
// board in its store and writes `::blocks{id="…"}` into Desktop and dashboard replies. The app
// reads a board's blocks from the plugin's dashboard routes (`dashboard/plugin_api.py`) and draws
// them (`GenuiBoardModel.swift`), keeps ticks and slider values in the board's saved state, and
// falls back to the board as Markdown text (`GET /blocks/{id}/markdown`) when it can't draw it.

extension BackendClient {
    /// A board's text (`GET /api/plugins/hermes-genui/blocks/{id}/markdown`). The plugin answers
    /// `{"markdown": "…"}`; an answer without it reads as a writer that failed.
    public func genuiBoardMarkdown(id: String, profile: String?) async throws -> String {
        var query: [URLQueryItem] = []
        if let profile, !profile.isEmpty { query.append(URLQueryItem(name: "profile", value: profile)) }
        let json = try await rest("api/plugins/hermes-genui/blocks/" + Self.escape(id) + "/markdown", query: query)
        guard let markdown = json["markdown"]?.stringValue else { throw Failure.http(500, GenuiBoard.writerUnavailableDetail) }
        return markdown
    }

    /// A board's blocks (`GET …/blocks/{id}[?version=N]`), read for drawing. Nil when the plugin
    /// answered but nothing in the board can be drawn, so the caller shows its text instead.
    public func genuiBoard(id: String, version: Int? = nil, profile: String?) async throws -> GenuiBoardDocument? {
        var query = Self.genuiProfile(profile)
        if let version { query.append(URLQueryItem(name: "version", value: String(version))) }
        let json = try await rest(Self.genuiPath(id), query: query)
        return GenuiBoardDocument.read(json)
    }

    /// The board's saved versions, newest first (`GET …/blocks/{id}/versions`).
    public func genuiBoardVersions(id: String, profile: String?) async throws -> [GenuiBoardVersion] {
        let json = try await rest(Self.genuiPath(id) + "/versions", query: Self.genuiProfile(profile))
        guard case .array(let rows)? = json["versions"] else { return [] }
        return rows.compactMap(GenuiBoardVersion.init)
    }

    /// What the board keeps between visits (`GET …/blocks/{id}/state`): `{}` until something
    /// is saved.
    public func genuiBoardState(id: String, profile: String?) async throws -> GenuiBoardState {
        let json = try await rest(Self.genuiPath(id) + "/state", query: Self.genuiProfile(profile))
        guard case .object(let values)? = json["state"] else { return GenuiBoardState() }
        return GenuiBoardState(values)
    }

    /// Replaces the board's saved state (`PUT …/blocks/{id}/state`). A state over the plugin's
    /// 20 KB limit is refused here, before it's sent, the way the plugin would refuse it (413).
    public func saveGenuiBoardState(id: String, state: GenuiBoardState, profile: String?) async throws {
        guard state.encoded != nil else { throw Failure.http(413, GenuiBoard.stateTooBigDetail) }
        _ = try await rest(Self.genuiPath(id) + "/state", method: "PUT", query: Self.genuiProfile(profile),
                           body: .object(["state": .object(state.values)]))
    }

    private static func genuiPath(_ id: String) -> String {
        "api/plugins/hermes-genui/blocks/" + escape(id)
    }

    private static func genuiProfile(_ profile: String?) -> [URLQueryItem] {
        guard let profile, !profile.isEmpty else { return [] }
        return [URLQueryItem(name: "profile", value: profile)]
    }
}

/// One saved version of a board.
public struct GenuiBoardVersion: Sendable, Equatable, Identifiable {
    public var version: Int
    public var updatedAt: String?
    public var savedAt: Date?
    public var current: Bool
    public var id: Int { version }

    init?(_ json: JSONValue) {
        guard let version = json["version"]?.truncatedIntValue, version >= 1 else { return nil }
        self.version = version
        updatedAt = json["updated_at"]?.stringValue.map { String($0.prefix(40)) }
        savedAt = HermesDate.fromEpoch(json["saved_at"]?.doubleValue) ?? HermesDate.fromISO(json["saved_at"]?.stringValue)
        current = json["current"]?.boolValue == true
    }
}

/// Why a board's text can't be shown, read from the answer Hermes or the plugin gave
/// (`docs/setup.md`, Boards from Hermes Desktop).
public enum GenuiBoard {
    public enum Unavailable: Hashable, Sendable {
        /// hermes-genui isn't installed: the dashboard has no route for it.
        case notInstalled
        /// Installed but turned off: Hermes answers 404 "Plugin not found".
        case pluginOff
        /// The plugin has no board with that id (another profile's, or deleted).
        case gone
        /// The plugin refused the request (400): an id or version it can't read.
        case invalid
        /// The plugin's text writer didn't load (500 "text writer unavailable").
        case writerUnavailable
        /// The board has no such version (404 "no version N of this board").
        case noVersion
        /// The saved state is over the plugin's limit (413 "state too big").
        case stateTooBig
        /// Anything else: offline, signed out, busy.
        case failed
    }

    static let writerUnavailableDetail = "text writer unavailable"
    static let stateTooBigDetail = "state too big"

    public static func unavailable(_ error: any Error) -> Unavailable {
        guard case BackendClient.Failure.http(let status, let detail) = error else { return .failed }
        switch (status, detail) {
        case (404, "Plugin not found"): return .pluginOff
        case (404, "not found"): return .gone
        case (404, let detail?) where detail.hasPrefix("no version "): return .noVersion
        case (413, _): return .stateTooBig
        case (404, "Not Found"), (404, nil): return .notInstalled
        case (404, let detail?) where HermesVersionGap.isMissingRoute(detail): return .notInstalled
        case (400, _): return .invalid
        case (500, let detail?) where detail == writerUnavailableDetail: return .writerUnavailable
        default: return .failed
        }
    }
}

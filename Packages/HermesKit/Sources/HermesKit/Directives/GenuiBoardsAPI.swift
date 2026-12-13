import Foundation

// Boards from Hermes Desktop (`docs/chat.md` §3): the community hermes-genui plugin keeps each
// board in its store and writes `::blocks{id="…"}` into Desktop and dashboard replies. The app
// reads a board as Markdown text from the plugin's dashboard route
// (`dashboard/plugin_api.py`, `GET /blocks/{id}/markdown`) and never draws its blocks.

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
        /// Anything else: offline, signed out, busy.
        case failed
    }

    static let writerUnavailableDetail = "text writer unavailable"

    public static func unavailable(_ error: any Error) -> Unavailable {
        guard case BackendClient.Failure.http(let status, let detail) = error else { return .failed }
        switch (status, detail) {
        case (404, "Plugin not found"): return .pluginOff
        case (404, "not found"): return .gone
        case (404, "Not Found"), (404, nil): return .notInstalled
        case (404, let detail?) where HermesVersionGap.isMissingRoute(detail): return .notInstalled
        case (400, _): return .invalid
        case (500, let detail?) where detail == writerUnavailableDetail: return .writerUnavailable
        default: return .failed
        }
    }
}

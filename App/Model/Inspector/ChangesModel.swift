import Foundation
import HermesKit
import Observation

/// The Changes tab (`changeRow`, `shipBar`): the repository's changes in a scope (This Turn,
/// Branch, Uncommitted), one file's diff, staging, and shipping them: commit with the message,
/// push, open a pull request. Errors show inline, in git's or gh's words.
@MainActor
@Observable
final class ChangesModel {
    @ObservationIgnored private weak var inspector: InspectorModel?
    /// The folder the chat works in; git runs in the repository around it.
    let root: String
    var scope = ReviewScope.lastTurn {
        didSet { if scope != oldValue { Task { await refresh() } } }
    }
    private(set) var list: ReviewList?
    private(set) var isLoading = false
    /// Why the list didn't load; never shown as "no changes" (`docs/errors.md` §10.3).
    private(set) var loadProblem: Problem?
    var selectedFile: String? {
        didSet { if selectedFile != oldValue { Task { await loadDiff() } } }
    }
    private(set) var diff: String?
    /// Why the selected file's diff didn't load (insp.changesDiff).
    private(set) var diffProblem: Problem?
    private(set) var git: GitWorkingTree?
    private(set) var ship: ShipInfo?
    private(set) var gitHub: GitHubAuth?
    /// What the shipBar sends: a subject line, then a body.
    var message = ""
    private(set) var isDrafting = false
    private(set) var draftedByHermes = false
    private(set) var isShipping = false
    /// Why staging, drafting, committing or the pull request failed (insp.changesShip).
    var shipProblem: Problem?
    /// What to do before Hermes can draft the message: not a failure, so no card.
    var shipNote: String?
    /// The pull request just made, to open.
    private(set) var pullRequestURL: URL?
    /// Files staged or unstaged here while the call runs.
    private(set) var busyFiles: Set<String> = []

    init(inspector: InspectorModel, root: String) {
        self.inspector = inspector
        self.root = root
    }

    var files: [ReviewFile] { list?.files ?? [] }
    var stagedCount: Int { files.filter(\.staged).count }

    /// "feature/beta-page → main · 3 of 4 files staged".
    var branchLine: String? {
        guard let git, let branch = git.branch else { return nil }
        var line = branch
        if let base = git.defaultBranch, base != branch { line += " → \(base)" }
        return line
    }

    /// Whether This Turn has a starting point (the commit when the turn began).
    var turnBase: String? { inspector?.turnBase }

    func loadIfNeeded() async {
        if list == nil, !isLoading { await refresh() }
    }

    /// Whether `gh` can make pull requests, checked whenever the tab shows (a sign-in on the
    /// gateway counts at once).
    func refreshGitHub() async {
        guard let backend = inspector?.backend else { return }
        gitHub = try? await backend.gitHubAuth()
        ship = try? await backend.shipInfo(root)
    }

    /// "4 files · +169 −12".
    var summary: String? {
        guard let list, !list.files.isEmpty else { return nil }
        let files = list.files.count == 1 ? String(localized: "1 file") : String(localized: "\(list.files.count) files")
        return "\(files) · +\(list.added) −\(list.removed)"
    }

    /// The commit message's first line, and the rest.
    var subject: String {
        get { message.components(separatedBy: "\n").first ?? "" }
        set { message = Self.join(newValue, body) }
    }

    var body: String {
        get {
            let lines = message.components(separatedBy: "\n")
            return lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
        set { message = Self.join(subject, newValue) }
    }

    private static func join(_ subject: String, _ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .newlines)
        return trimmed.isEmpty ? subject.replacingOccurrences(of: "\n", with: " ") : subject.replacingOccurrences(of: "\n", with: " ") + "\n\n" + trimmed
    }

    func refresh() async {
        guard let backend = inspector?.backend else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let base = scope == .lastTurn ? turnBase : nil
            if scope == .lastTurn, base == nil {
                // No turn has started here since the app opened the chat: show what's uncommitted.
                list = try await backend.reviewList(root, scope: .uncommitted)
            } else {
                list = try await backend.reviewList(root, scope: scope, base: base)
            }
            loadProblem = nil
            if selectedFile == nil || !files.contains(where: { $0.path == selectedFile }) {
                selectedFile = files.first?.path
            } else {
                await loadDiff()
            }
        } catch {
            loadProblem = Problem.changesLoad(error, in: context)
        }
        git = try? await backend.gitStatus(root)
        ship = try? await backend.shipInfo(root)
        if gitHub == nil { gitHub = try? await backend.gitHubAuth() }
    }

    private func loadDiff() async {
        guard let backend = inspector?.backend, let file = selectedFile else {
            diff = nil
            diffProblem = nil
            return
        }
        let effective: ReviewScope = scope == .lastTurn && turnBase == nil ? .uncommitted : scope
        do {
            diff = try await backend.reviewDiff(root, file: file, scope: effective, base: effective == .lastTurn ? turnBase : nil)
            diffProblem = nil
        } catch {
            diff = nil
            diffProblem = Problem.changesDiff(error, in: context)
        }
    }

    /// Try Again on the diff's card.
    func reloadDiff() async { await loadDiff() }

    private var context: Problem.Context { inspector?.problemContext ?? Problem.Context(place: .backend) }

    func toggleStaged(_ file: ReviewFile) async {
        guard let backend = inspector?.backend else { return }
        busyFiles.insert(file.path)
        defer { busyFiles.remove(file.path) }
        do {
            if file.staged {
                try await backend.unstage(root, file: file.path)
            } else {
                try await backend.stage(root, file: file.path)
            }
            shipProblem = nil
        } catch {
            shipProblem = Problem.changesShip(
                error, verb: file.staged ? String(localized: "unstage \(ProjectPath.lastComponent(file.path))") : String(localized: "stage \(ProjectPath.lastComponent(file.path))"), in: context)
        }
        await refresh()
    }

    // MARK: Shipping

    /// Hermes drafts the message from the staged diff and recent subjects (`llm.oneshot`,
    /// `commit_message`), with the chat's model. Asked for, never automatic.
    func draftMessage() async {
        guard let backend = inspector?.backend, let roster = inspector?.workspace?.roster else { return }
        isDrafting = true
        defer { isDrafting = false }
        do {
            let context = try await backend.commitContext(root)
            guard !context.diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                shipNote = String(localized: "Stage a file first: Hermes drafts the message from what's staged.")
                return
            }
            var params: [String: JSONValue] = [
                "template": .string("commit_message"), "temperature": .number(0.8),
                "variables": .object(["avoid": .string(message), "diff": .string(context.diff), "recent_commits": .string(context.recent)]),
            ]
            if let session = inspector?.conversation?.runtimeSessionID { params["session_id"] = .string(session) }
            if let profile = inspector?.profile { params["profile"] = .string(profile) }
            let result = try await roster.request("llm.oneshot", params, timeout: .seconds(90))
            if let text = result["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                message = text
                draftedByHermes = true
                shipProblem = nil
                shipNote = nil
            }
        } catch {
            shipProblem = Problem.changesShip(error, verb: String(localized: "draft the message"), in: context)
        }
    }

    func edited() { draftedByHermes = false }

    /// Commit and Push.
    func commitAndPush() async {
        await shipping(String(localized: "commit and push")) { backend in
            try await backend.commit(self.root, message: self.message, push: true)
            self.message = ""
            self.draftedByHermes = false
        }
    }

    /// Create Pull Request: commits what's staged when there's a message, pushes, then `gh pr
    /// create --fill`. An open pull request on the branch opens instead.
    func createPullRequest() async {
        if let url = ship?.openPullRequest {
            pullRequestURL = url
            return
        }
        await shipping(String(localized: "create the pull request")) { backend in
            if !self.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, self.stagedCount > 0 {
                try await backend.commit(self.root, message: self.message, push: false)
                self.message = ""
                self.draftedByHermes = false
            }
            self.pullRequestURL = try await backend.createPullRequest(self.root)
        }
    }

    func consumePullRequestURL() -> URL? {
        defer { pullRequestURL = nil }
        return pullRequestURL
    }

    /// Why Create Pull Request can't work here, if it can't (`/api/git/gh-auth`).
    var pullRequestBlocker: String? {
        guard let gitHub else { return nil }
        let machine = inspector?.gatewayMachineName ?? String(localized: "the gateway")
        if !gitHub.available { return String(localized: "Install the GitHub CLI (gh) on \(machine) to create pull requests.") }
        if !gitHub.authenticated { return String(localized: "Sign in to GitHub on \(machine)") }
        return nil
    }

    var canCommit: Bool {
        stagedCount > 0 && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isShipping
    }

    /// `verb` is what was asked, for the card's headline: "Couldn't commit and push".
    private func shipping(_ verb: String, _ work: @escaping (BackendClient) async throws -> Void) async {
        guard let backend = inspector?.backend else { return }
        isShipping = true
        defer { isShipping = false }
        do {
            try await work(backend)
            shipProblem = nil
            shipNote = nil
        } catch {
            shipProblem = Problem.changesShip(error, verb: verb, in: context)
        }
        await refresh()
    }
}

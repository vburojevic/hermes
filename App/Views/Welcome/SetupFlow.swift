import HermesKit
import SwiftUI

// Setup after pairing (`setupModel`, `setupYou`, `setupReady`): a model if the gateway has none,
// a little about the person, and places to start. Every step can be skipped. Spec:
// docs/onboarding.md §3.

/// A provider the model step offers (`model.options`).
struct SetupProvider: Identifiable, Hashable {
    let slug: String
    let name: String
    let authType: String
    let freeTier: Bool
    var id: String { slug }

    /// Saved with a key on the gateway (`model.save_key`); the rest sign in or run there.
    var takesKey: Bool { authType == "api_key" }
    var isNous: Bool { slug == "nous" }
    var isLocal: Bool { ["ollama", "lmstudio", "lm-studio", "llamacpp", "local", "custom"].contains(slug) }

    var symbol: String {
        if isNous { return "sparkles" }
        if isLocal { return "desktopcomputer" }
        switch slug {
        case "openrouter": return "arrow.triangle.branch"
        case "anthropic": return "text.bubble"
        case "openai", "openai-codex": return "circle.hexagongrid"
        case "gemini", "google": return "diamond"
        default: return "cpu"
        }
    }

    func detail(gateway: String) -> String {
        if isNous { return freeTier ? String(localized: "Free tier to start · sign in with Nous") : String(localized: "Sign in with Nous") }
        if isLocal { return String(localized: "Ollama or LM Studio, nothing leaves \(gateway)") }
        switch slug {
        case "openrouter": return String(localized: "One key, hundreds of models")
        case "anthropic": return String(localized: "Claude models")
        case "openai": return String(localized: "GPT models")
        case "gemini", "google": return String(localized: "Gemini models")
        default: return takesKey ? String(localized: "Add its API key") : String(localized: "Sign in on \(gateway)")
        }
    }
}

/// Where the last step can send the person (`startCard`), only what the gateway backs.
enum StartingPoint: Identifiable, Hashable {
    case project(root: String, label: String, sessions: Int)
    case bots(count: Int, lead: String?)
    case briefing
    case question(gateway: String)

    var id: String {
        switch self {
        case .project(let root, _, _): "project:\(root)"
        case .bots: "bots"
        case .briefing: "briefing"
        case .question: "question"
        }
    }

    var symbol: String {
        switch self {
        case .project: "folder"
        case .bots: "person.3"
        case .briefing: "sun.max"
        case .question: "bubble.left"
        }
    }

    var title: String {
        switch self {
        case .project(_, let label, _): String(localized: "Make \(label) a project")
        case .bots(let count, _): count == 1 ? String(localized: "Meet your Bot") : String(localized: "Meet your \(count) Bots")
        case .briefing: String(localized: "Get a morning briefing")
        case .question(let gateway): String(localized: "Ask about \(gateway)")
        }
    }

    var detail: String {
        switch self {
        case .project(let root, _, let sessions):
            String(localized: "Hermes has worked in \(Self.shortPath(root)) \(sessions) times")
        case .bots(_, let lead):
            lead.map { String(localized: "\($0) and the others are ready in Bot Mode") } ?? String(localized: "They're ready in Bot Mode")
        case .briefing: String(localized: "Weather, calendar and what needs you, at 07:30")
        case .question: "“\(StartingPoint.firstQuestion)”"
        }
    }

    static let firstQuestion = String(localized: "What’s using the most disk space?")

    /// `/Users/studio/Code/hermes-app` → `~/Code/hermes-app`.
    static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/")
        if parts.count > 2, parts[0] == "Users" || parts[0] == "home" { return "~/" + parts.dropFirst(2).joined(separator: "/") }
        return path
    }
}

@MainActor
@Observable
final class SetupModel {
    enum Step: Int, CaseIterable { case model, you, ready }

    let workspace: BotWorkspace
    var step: Step = .model
    /// nil while checking the gateway.
    private(set) var needsModel: Bool?
    private(set) var providers: [SetupProvider] = []
    var selected: SetupProvider?
    var showsAllProviders = false
    var message: String?
    private(set) var isWorking = false

    var name: String
    var uses: [String] = []
    var savesToMemory = true

    private(set) var startingPoints: [StartingPoint]?

    static let useChoices = [
        String(localized: "Code"), String(localized: "My home server"), String(localized: "Research"),
        String(localized: "Writing"), String(localized: "Life admin"),
    ]

    init(workspace: BotWorkspace) {
        self.workspace = workspace
        name = WelcomeProgress.shared.name
    }

    var gatewayName: String { workspace.bot.name }
    private var profile: String? { workspace.bot.profileName }
    private var roster: BotRoster? { workspace.roster }

    private func params(_ extra: [String: JSONValue] = [:]) -> [String: JSONValue] {
        var params = extra
        if let profile { params["profile"] = .string(profile) }
        return params
    }

    // MARK: Model

    /// Asks the gateway whether it has a model (`setup.status`). Only Bot Mode speaks that
    /// protocol; without it the step is skipped.
    func checkModel() async {
        guard needsModel == nil else { return }
        for _ in 0..<40 where roster != nil && roster?.isConnected != true {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let roster, roster.isConnected,
              let status = try? await roster.request("setup.status", params()) else {
            needsModel = false
            if step == .model { step = .you }
            return
        }
        // `ready` says the gateway's boot check has settled; `provider_configured` whether a
        // model provider is set up.
        let configured = status["provider_configured"]?.boolValue ?? true
        let ready = status["ready"]?.boolValue ?? true
        needsModel = !configured || !ready
        if needsModel == true {
            await loadProviders()
        } else if step == .model {
            step = .you
        }
    }

    private func loadProviders() async {
        guard let roster, let options = try? await roster.request("model.options", params(["include_unconfigured": .bool(true)])) else { return }
        guard case .array(let list)? = options["providers"] else { return }
        let rows = list.compactMap { row -> SetupProvider? in
            guard let slug = row["slug"]?.stringValue, let name = row["name"]?.stringValue else { return nil }
            return SetupProvider(slug: slug, name: name, authType: row["auth_type"]?.stringValue ?? "api_key",
                                 freeTier: row["free_tier"]?.boolValue == true || row["free_tier_row"]?.boolValue == true)
        }
        // Nous Portal first when its free tier is there, then the usual first picks, then the rest.
        let preferred = ["openrouter", "anthropic", "openai", "gemini"]
        func rank(_ provider: SetupProvider) -> Int {
            if provider.isNous { return provider.freeTier ? -1 : preferred.count }
            if let index = preferred.firstIndex(of: provider.slug) { return index }
            return provider.isLocal ? preferred.count + 1 : preferred.count + 2
        }
        providers = rows.map { (rank: rank($0), provider: $0) }
            .sorted { ($0.rank, $0.provider.name) < ($1.rank, $1.provider.name) }
            .map(\.provider)
        selected = providers.first
    }

    var shownProviders: [SetupProvider] {
        if showsAllProviders { return providers }
        let firsts = providers.filter { !$0.isLocal }.prefix(3)
        let local = providers.first(where: \.isLocal).map { [$0] } ?? []
        return Array(firsts) + local
    }

    /// Nous Portal: the free tier if the gateway can mint it (`free_tier.provision`), else the
    /// Nous sign-in in the browser. True when the gateway now has a model.
    func setUpNous() async -> Bool {
        guard let roster else { return false }
        isWorking = true
        defer { isWorking = false }
        if selected?.freeTier == true,
           let result = try? await roster.request("free_tier.provision", params()),
           result["has_guest"]?.boolValue == true {
            return true
        }
        do {
            let flow = try await roster.startProviderSignIn(provider: "nous", profile: profile)
            Task { @MainActor in _ = await BrowserSignIn.shared.open(flow.url) }
            defer { BrowserSignIn.shared.cancel() }
            for _ in 0..<120 {
                try await Task.sleep(for: .seconds(max(flow.interval, 1)))
                let status = try await roster.pollProviderSignIn(provider: "nous", sessionID: flow.sessionID, profile: profile)
                if status == "approved" { return true }
                if status != "pending" { break }
            }
            message = String(localized: "The Nous sign-in didn't finish. Try again, or pick another provider.")
        } catch {
            message = error.localizedDescription
        }
        return false
    }

    /// Saves the key on the gateway (`model.save_key`). The key is only in memory here, never
    /// stored on the device or logged.
    func saveKey(_ key: String, for provider: SetupProvider) async -> Bool {
        guard let roster else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await roster.request("model.save_key", params(["slug": .string(provider.slug), "api_key": .string(key)]))
            return true
        } catch let error as GatewayRPCError {
            switch error.code {
            case 4003: message = String(localized: "\(provider.name) signs in on \(gatewayName): run hermes model there.")
            case 4006: message = String(localized: "\(gatewayName)'s keys are managed for it and can't be changed from here.")
            default: message = String(localized: "\(gatewayName) didn't take the key. Check it and try again.")
            }
        } catch {
            message = error.localizedDescription
        }
        return false
    }

    // MARK: About you

    /// "Remember that I'm Sam and I mostly use you for code and my home server." as the
    /// first message of a chat nobody opens; Hermes saves it with its memory tool. Nothing is
    /// sent with Save to Memory off.
    func saveAboutYou() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        WelcomeProgress.shared.name = trimmed
        guard savesToMemory, let sentence = aboutYouSentence else { return }
        workspace.sendInBackground(sentence)
        WelcomeProgress.shared.mark(.aboutYou)
    }

    var aboutYouSentence: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let things = uses.map { $0.lowercased(with: .current) }
        let list = things.formatted(.list(type: .and))
        switch (trimmed.isEmpty, things.isEmpty) {
        case (false, false): return String(localized: "Remember that I'm \(trimmed) and I mostly use you for \(list).")
        case (false, true): return String(localized: "Remember that I'm \(trimmed).")
        case (true, false): return String(localized: "Remember that I mostly use you for \(list).")
        case (true, true): return nil
        }
    }

    func toggleUse(_ use: String) {
        if let index = uses.firstIndex(of: use) { uses.remove(at: index) } else { uses.append(use) }
    }

    // MARK: Starting points

    /// Up to four, each only when the gateway backs it.
    func loadStartingPoints() async {
        guard startingPoints == nil else { return }
        var points: [StartingPoint] = []
        // A folder Hermes has worked in often that isn't a project yet.
        for _ in 0..<12 where roster?.isConnected == true && !workspace.projects.isAvailable {
            try? await Task.sleep(for: .milliseconds(250))
        }
        await workspace.projects.loadDiscovered()
        if let repo = workspace.projects.suggestedRepos.filter({ $0.sessions >= 3 }).max(by: { $0.sessions < $1.sessions }) {
            points.append(.project(root: repo.root, label: repo.label, sessions: repo.sessions))
        }
        if let roster, roster.isConnected {
            let bots = roster.visibleBots.filter { !$0.isDefault }
            if !bots.isEmpty { points.append(.bots(count: bots.count, lead: bots.first?.title)) }
        }
        if let client = workspace.client, let jobs = try? await client.jobs(), jobs.isEmpty {
            points.append(.briefing)
        }
        points.append(.question(gateway: gatewayName))
        startingPoints = Array(points.prefix(4))
    }

    /// Goes where the card points. False if it couldn't (a project the gateway refused).
    func open(_ point: StartingPoint) async -> Bool {
        switch point {
        case .project(let root, let label, _):
            isWorking = true
            defer { isWorking = false }
            do {
                let project = try await workspace.projects.create(name: label, folders: [root], primary: root, appearance: ProjectAppearance())
                workspace.sidebarMode = .chats
                workspace.selection = .project(project.id)
                WelcomeProgress.shared.mark(.meetBots)
                PairingArrivalStore.shared.skip(gatewayID: workspace.id)
            } catch {
                message = error.localizedDescription
                return false
            }
        case .bots:
            workspace.sidebarMode = .bots
            workspace.pick(nil)
        case .briefing:
            workspace.sidebarMode = .chats
            workspace.selection = .tasks
            workspace.pendingNewTask = .morningBriefing
            PairingArrivalStore.shared.skip(gatewayID: workspace.id)
        case .question:
            workspace.startChat(typing: StartingPoint.firstQuestion)
            PairingArrivalStore.shared.skip(gatewayID: workspace.id)
        }
        return true
    }
}

// MARK: - The flow

/// Setup after the first pairing, full screen on iPhone, a sheet on iPad and the Mac.
struct SetupFlowView: View {
    @State private var model: SetupModel
    /// Only the model step, from Settings → Setup → Models: done once a provider is saved.
    var modelOnly = false
    let onFinish: () -> Void

    init(workspace: BotWorkspace, startAt step: SetupModel.Step? = nil, modelOnly: Bool = false, onFinish: @escaping () -> Void) {
        let model = SetupModel(workspace: workspace)
        if let step { model.step = step }
        _model = State(initialValue: model)
        self.modelOnly = modelOnly
        self.onFinish = onFinish
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.step {
                case .model: SetupModelStep(model: model)
                case .you: SetupYouStep(model: model)
                case .ready: SetupReadyStep(model: model, onFinish: onFinish)
                }
            }
            .animation(.smooth(duration: 0.3), value: model.step)
            .background(Theme.groupedBackground.ignoresSafeArea())
            .toolbar(.hidden)
        }
        .task { await model.checkModel() }
        .onChange(of: model.step) {
            if modelOnly, model.step != .model { onFinish() }
        }
        .alert("Setup", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }
}

/// One bar per step, done in ink (`setupSteps`).
struct SetupStepBars: View {
    let step: SetupModel.Step

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SetupModel.Step.allCases, id: \.self) { item in
                Capsule()
                    .fill(item.rawValue <= step.rawValue ? Theme.ink : Theme.controlFill)
                    .frame(height: 4)
            }
        }
        .frame(width: 200)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Step \(step.rawValue + 1) of \(SetupModel.Step.allCases.count)"))
    }
}

/// A step's frame: the bars, the title and words, the content, and the bottom buttons.
private struct SetupPage<Content: View, Buttons: View>: View {
    let step: SetupModel.Step
    let title: String
    let detail: String
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SetupStepBars(step: step)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
                Text(title)
                    .font(.title.weight(.bold))
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 40)
                Text(detail)
                    .font(.body)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                content
                    .padding(.top, 28)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 110)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaBar(edge: .bottom) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) { buttons }
                    .font(.headline)
                    .buttonBorderShape(.capsule)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .frame(maxWidth: 560)
        }
    }
}

// MARK: Step 1: a model

private struct SetupModelStep: View {
    @Bindable var model: SetupModel
    @State private var keyFor: SetupProvider?

    var body: some View {
        SetupPage(
            step: .model,
            title: String(localized: "Hermes needs a model"),
            detail: String(localized: "\(model.gatewayName) doesn’t have a model provider yet. Pick one; you’ll add its key next, and it stays on \(model.gatewayName).")
        ) {
            if model.needsModel == nil || model.providers.isEmpty {
                SkeletonRows()
                    .padding(.top, 20)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    LearnedCard {
                        ForEach(model.shownProviders) { provider in
                            providerRow(provider)
                        }
                    }
                    if !model.showsAllProviders, model.providers.count > model.shownProviders.count {
                        Button("Show All Providers") { withAnimation { model.showsAllProviders = true } }
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 16)
                    }
                }
            }
        } buttons: {
            Button { withAnimation { model.step = .you } } label: {
                Text("Later").frame(maxWidth: .infinity, minHeight: 50)
            }
            .glassButton()
            Button { Task { await continueTapped() } } label: {
                Group {
                    if model.isWorking { Spinner() } else { Text("Continue") }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .prominentGlassButton()
            .disabled(model.selected == nil || model.isWorking)
        }
        .navigationDestination(item: $keyFor) { provider in
            SetupKeyView(model: model, provider: provider) {
                keyFor = nil
                withAnimation { model.step = .you }
            }
        }
    }

    private func providerRow(_ provider: SetupProvider) -> some View {
        let isSelected = model.selected == provider
        return Button {
            model.selected = provider
        } label: {
            HStack(spacing: 12) {
                Image(systemName: provider.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? Theme.inkForeground : Theme.secondaryText)
                    .frame(width: 32, height: 32)
                    .background(isSelected ? Theme.ink : Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.name)
                        .font(.body)
                        .foregroundStyle(Theme.primaryText)
                    Text(provider.detail(gateway: model.gatewayName))
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isSelected ? "checkmark" : "chevron.right")
                    .font(.system(size: isSelected ? 15 : 12, weight: .semibold))
                    .foregroundStyle(isSelected ? Theme.primaryText : Theme.tertiaryText)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func continueTapped() async {
        guard let provider = model.selected else { return }
        if provider.isNous {
            if await model.setUpNous() { withAnimation { model.step = .you } }
        } else if provider.takesKey {
            keyFor = provider
        } else {
            model.message = provider.isLocal
                ? String(localized: "Set up a local model on \(model.gatewayName) with hermes model, then come back.")
                : String(localized: "\(provider.name) signs in on \(model.gatewayName): run hermes model there.")
        }
    }
}

/// A provider's key, saved on the gateway with `model.save_key`. Never kept on the device.
private struct SetupKeyView: View {
    let model: SetupModel
    let provider: SetupProvider
    let onSaved: () -> Void
    @State private var key = ""
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(provider.name) key")
                    .font(.title.weight(.bold))
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Text("Paste the API key from your \(provider.name) account. It’s saved on \(model.gatewayName), not on this device.")
                    .font(.body)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                SecureField("API key", text: $key)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($focused)
                    .font(.body.monospaced())
                    .padding(.horizontal, 16)
                    .frame(minHeight: 50)
                    .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.top, 28)
                    .onSubmit { Task { await save() } }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.groupedBackground)
        .toolbar(.visible)
        .safeAreaBar(edge: .bottom) {
            Button { Task { await save() } } label: {
                Group {
                    if model.isWorking { Spinner() } else { Text("Save Key") }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .prominentGlassButton()
            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isWorking)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .frame(maxWidth: 560)
        }
        .onAppear { focused = true }
        .onDisappear { key = "" }
    }

    private func save() async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if await model.saveKey(trimmed, for: provider) {
            key = ""
            onSaved()
        }
    }
}

// MARK: Step 2: about you

private struct SetupYouStep: View {
    @Bindable var model: SetupModel
    @FocusState private var nameFocused: Bool

    var body: some View {
        SetupPage(
            step: .you,
            title: String(localized: "A little about you"),
            detail: String(localized: "So Hermes can get to the point. Skip it if you like.")
        ) {
            VStack(alignment: .leading, spacing: 8) {
                LearnedSectionTitle(title: String(localized: "What should Hermes call you?"))
                TextField("Your name", text: $model.name)
                    .textFieldStyle(.plain)
                    .textContentType(.givenName)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($nameFocused)
                    .onSubmit { nameFocused = false }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                LearnedSectionTitle(title: String(localized: "Mostly for"))
                    .padding(.top, 14)
                FlowLayout(spacing: 8) {
                    ForEach(SetupModel.useChoices, id: \.self) { use in
                        Button {
                            model.toggleUse(use)
                        } label: {
                            ChipLabel(title: use, isActive: model.uses.contains(use))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.uses.contains(use) ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, 2)
                Toggle(isOn: $model.savesToMemory) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Save to Memory")
                            .font(.body)
                            .foregroundStyle(Theme.primaryText)
                        Text("Hermes will remember this in every chat")
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.top, 22)
                Text("You can see and change it later in Settings → Memory.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 16)
            }
        } buttons: {
            Button { withAnimation { model.step = .ready } } label: {
                Text("Skip").frame(maxWidth: .infinity, minHeight: 50)
            }
            .glassButton()
            Button {
                model.saveAboutYou()
                withAnimation { model.step = .ready }
            } label: {
                Text("Continue").frame(maxWidth: .infinity, minHeight: 50)
            }
            .prominentGlassButton()
        }
    }
}

// MARK: Step 3: starting points

private struct SetupReadyStep: View {
    let model: SetupModel
    let onFinish: () -> Void

    private var title: String {
        let name = WelcomeProgress.shared.name
        return name.isEmpty ? String(localized: "You’re set") : String(localized: "You’re set, \(name)")
    }

    var body: some View {
        SetupPage(
            step: .ready,
            title: title,
            detail: String(localized: "Connected to \(model.gatewayName). Here are a few good places to start.")
        ) {
            if let points = model.startingPoints {
                VStack(spacing: 10) {
                    ForEach(points) { point in
                        Button {
                            Task {
                                if await model.open(point) { onFinish() }
                            }
                        } label: {
                            StartCard(point: point)
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(model.isWorking)
                    }
                }
            } else {
                SkeletonRows()
                    .padding(.top, 20)
            }
        } buttons: {
            Button {
                PairingArrivalStore.shared.skip(gatewayID: model.workspace.id)
                onFinish()
            } label: {
                Text("Start Chatting").frame(maxWidth: .infinity, minHeight: 50)
            }
            .prominentGlassButton()
        }
        .task { await model.loadStartingPoints() }
    }
}

/// A starting point (`startCard`): ink tile, title, why.
struct StartCard: View {
    let point: StartingPoint

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: point.symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.inkForeground)
                .frame(width: 38, height: 38)
                .background(Theme.ink, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(point.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(point.detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Presenting

/// Setup over the window once the first gateway is paired: full screen on iPhone and iPad, a
/// sheet on the Mac. `-HERMES_SETUP model|you|ready` opens it on that step (screenshots).
/// Also hosts Wave 1E pairing arrival staging and non-roster arrival cards (gateway-only, failure).
struct SetupPresentation: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pausesDecorativeMotion) private var motionPaused

    private struct Target: Identifiable {
        let id: UUID
        var step: SetupModel.Step?
    }

    @State private var debugStep: SetupModel.Step?
    @State private var arrivalStore = PairingArrivalStore.shared
    #if DEBUG
    @State private var liveMotionPaused = false
    #endif

    private var target: Binding<Target?> {
        Binding(
            get: { app.setupGatewayID.map { Target(id: $0, step: debugStep) } },
            set: { if $0 == nil { app.setupGatewayID = nil } }
        )
    }

    private var activeWorkspace: BotWorkspace? {
        app.currentWorkspace
    }

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .fullScreenCover(item: target) { target in flow(target) }
            #else
            .sheet(item: target) { target in
                flow(target)
                    .frame(width: 560, height: 680)
            }
            #endif
            .overlay(alignment: .bottom) {
                if app.setupGatewayID == nil, let workspace = activeWorkspace {
                    PairingArrivalGlobalOverlay(workspace: workspace, store: arrivalStore) {
                        router?.sheet = .addGateway
                    } retry: {
                        Task { await workspace.connect() }
                    }
                }
            }
            .onChange(of: app.setupGatewayID) { _, setupID in
                guard setupID == nil, let workspace = activeWorkspace else { return }
                evaluateGatewayOnlyIfPending(for: workspace)
            }
            .onChange(of: arrivalStore.pending?.gatewayID) { _, pendingID in
                guard pendingID != nil, app.setupGatewayID == nil, let workspace = activeWorkspace else { return }
                evaluateGatewayOnlyIfPending(for: workspace)
            }
            #if DEBUG
            .onChange(of: motionPaused, initial: true) { _, paused in
                liveMotionPaused = paused
            }
            .task {
                guard let raw = UserDefaults.standard.string(forKey: "HERMES_SETUP") else { return }
                try? await Task.sleep(for: .seconds(2))
                debugStep = ["model": .model, "you": .you, "ready": .ready][raw] ?? .model
                app.setupGatewayID = app.selectedBotID
            }
            .task {
                await stageDebugArrivalIfRequested()
            }
            #endif
    }

    private func evaluateGatewayOnlyIfPending(for workspace: BotWorkspace) {
        guard let pending = arrivalStore.pending, pending.gatewayID == workspace.id, !pending.hasBotMode else { return }
        arrivalStore.evaluatePending(
            for: workspace,
            discoveredBots: [],
            visibleBotIDs: [],
            reduceMotion: reduceMotion,
            lowPowerMode: PowerState.shared.isLowPower,
            pausesDecorativeMotion: motionPaused
        )
    }

    #if DEBUG
    private func stageDebugArrivalIfRequested() async {
        guard let raw = LaunchFlags.take("HERMES_PAIRING_ARRIVAL") else { return }
        for _ in 0..<60 where app.currentWorkspace == nil {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard let workspace = app.currentWorkspace else { return }
        let mode = raw.lowercased()
        let needsRoster = mode != "gateway-only" && mode != "failure"
        if needsRoster, let roster = workspace.roster {
            workspace.sidebarMode = .bots
            workspace.pick(nil)
            for _ in 0..<60 where !roster.hasLoaded {
                try? await Task.sleep(for: .milliseconds(200))
            }
            // Let the grid lay out once before staging the arrival overlay.
            try? await Task.sleep(for: .milliseconds(350))
        } else {
            try? await Task.sleep(for: .milliseconds(500))
        }
        #if os(macOS)
        if mode != "paused" && mode != "reduce-motion" && mode != "static" && mode != "low-power" {
            // A Mac window launched from the terminal can take a moment to activate; wait briefly
            // so `liveMotionPaused` reflects the live active window state before staging.
            for _ in 0..<25 where liveMotionPaused {
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        #endif
        guard !Task.isCancelled else { return }
        let forceStatic = UserDefaults.standard.bool(forKey: "HERMES_PAIRING_ARRIVAL_STATIC")
        arrivalStore.stageDebug(
            raw,
            in: workspace,
            reduceMotion: reduceMotion || forceStatic,
            lowPowerMode: PowerState.shared.isLowPower,
            pausesDecorativeMotion: liveMotionPaused
        )
    }
    #endif

    @ViewBuilder
    private func flow(_ target: Target) -> some View {
        if let workspace = app.workspaces[target.id] {
            SetupFlowView(workspace: workspace, startAt: target.step) {
                app.setupGatewayID = nil
            }
        }
    }
}

// MARK: - Pairing Bot Arrival Encore (Wave 1E · docs/onboarding.md §3.1)

/// Coordinates `PairingBotArrival` across pairing, Setup, `BotsHomeView`, and `BotRosterSections`.
/// Persists consumed gateway IDs in `UserDefaults` so reconnects, foregrounding, and roster
/// refreshes never replay a first-pairing arrival.
@MainActor
@Observable
final class PairingArrivalStore {
    static let shared = PairingArrivalStore()

    struct PendingPairing: Equatable {
        let gatewayID: UUID
        let gatewayName: String
        let hasBotMode: Bool
    }

    struct ScrollRequest: Equatable {
        let id = UUID()
        let gatewayID: UUID
        let botID: String
        let animated: Bool
    }

    enum StaticReason: Equatable {
        case reduceMotion
        case lowPower
        case paused

        var subtitle: String {
            switch self {
            case .reduceMotion: String(localized: "Reduce Motion · Static arrival · Ready immediately")
            case .lowPower: String(localized: "Low Power Mode · Static arrival · Ready immediately")
            case .paused: String(localized: "Static arrival · Ready immediately")
            }
        }
    }

    private let defaults: UserDefaults
    private(set) var arrival: PairingBotArrival
    private(set) var pending: PendingPairing?
    private(set) var activeGatewayName = ""
    private(set) var activeStaticReason = StaticReason.reduceMotion
    private(set) var isBotsHomeVisible = false
    private(set) var hapticTrigger = 0
    private(set) var scrollRequest: ScrollRequest?
    #if DEBUG
    private var isDebugStaged = false
    /// Keeps `-HERMES_PAIRING_ARRIVAL` debug staging deterministic against live scroll visibility
    /// changes (including AX5 where tall cards sit above the fold) until the user taps `Show`,
    /// `Skip`, or dismisses.
    private var debugLocksVisibility = false
    #endif

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: PairingBotArrival.consumedGatewaysKey) ?? []
        self.arrival = PairingBotArrival(consumedGatewayIDStrings: stored)
    }

    var activeOutcome: PairingBotArrival.Outcome { arrival.activeOutcome }
    var activeGatewayID: UUID? { arrival.activeGatewayID }

    func outcome(for gatewayID: UUID) -> PairingBotArrival.Outcome {
        arrival.activeGatewayID == gatewayID ? arrival.activeOutcome : .none
    }

    func isHighlighted(_ botID: String, in gatewayID: UUID) -> Bool {
        outcome(for: gatewayID).highlightedBotIDs.contains(botID)
    }

    func showsAuraPulse(for botID: String, in gatewayID: UUID) -> Bool {
        guard case .singleVisible(let bot, motion: .encore) = outcome(for: gatewayID) else { return false }
        return bot.id == botID
    }

    func setBotsHomeVisible(_ visible: Bool) {
        if isBotsHomeVisible != visible { isBotsHomeVisible = visible }
    }

    func markConsumed(_ gatewayID: UUID) {
        guard !arrival.hasConsumed(gatewayID) else { return }
        arrival.markConsumed(gatewayID)
        persistConsumed()
    }

    func markConsumed(_ gatewayIDs: some Sequence<UUID>) {
        let before = arrival.consumedGateways.count
        arrival.markConsumed(gatewayIDs)
        if arrival.consumedGateways.count != before { persistConsumed() }
    }

    func forget(gatewayID: UUID) {
        if pending?.gatewayID == gatewayID { pending = nil }
        arrival.forget(gatewayID: gatewayID)
        persistConsumed()
    }

    /// Arms the first-pairing arrival for a newly saved gateway. Already-consumed gateways are
    /// ignored so updates and reconnects never replay.
    func noteFirstPairing(gateway: BotConfiguration) {
        guard !arrival.hasConsumed(gateway.id) else { return }
        pending = PendingPairing(gatewayID: gateway.id, gatewayName: gateway.name, hasBotMode: gateway.backend != nil)
    }

    /// Resolves a pending first-pairing arrival once the roster or workspace is ready.
    func evaluatePending(
        for workspace: BotWorkspace,
        discoveredBots: [PairingBotArrival.Bot],
        visibleBotIDs: Set<String>,
        reduceMotion: Bool,
        lowPowerMode: Bool,
        pausesDecorativeMotion: Bool
    ) {
        guard let pending, pending.gatewayID == workspace.id else { return }
        self.pending = nil
        activeGatewayName = workspace.bot.name
        activeStaticReason = staticReason(reduceMotion: reduceMotion, lowPowerMode: lowPowerMode)
        let outcome = arrival.present(
            PairingBotArrival.Input(
                gatewayID: workspace.id,
                isFirstPairing: true,
                discoveredBots: discoveredBots,
                visibleBotIDs: visibleBotIDs,
                reduceMotion: reduceMotion,
                lowPowerMode: lowPowerMode,
                pausesDecorativeMotion: pausesDecorativeMotion
            )
        )
        persistConsumed()
        if outcome.playsSuccessHaptic {
            hapticTrigger += 1
        }
        announce(outcome, gatewayName: activeGatewayName)
    }

    func updateVisibleBots(_ visibleBotIDs: Set<String>, for gatewayID: UUID) {
        #if DEBUG
        if debugLocksVisibility { return }
        #endif
        arrival.updateVisibleBots(visibleBotIDs, for: gatewayID)
    }

    func settleEncore() {
        arrival.settleEncore()
    }

    /// Skips or enters a chat immediately (0 ms) and marks the gateway consumed.
    func skip(gatewayID: UUID) {
        if pending?.gatewayID == gatewayID { pending = nil }
        #if DEBUG
        debugLocksVisibility = false
        #endif
        arrival.skip(gatewayID: gatewayID)
        persistConsumed()
    }

    func dismiss() {
        #if DEBUG
        debugLocksVisibility = false
        #endif
        arrival.dismiss()
        persistConsumed()
    }

    func requestScrollToBot(_ botID: String, in gatewayID: UUID, animated: Bool) {
        #if DEBUG
        debugLocksVisibility = false
        #endif
        scrollRequest = ScrollRequest(gatewayID: gatewayID, botID: botID, animated: animated)
    }

    func clearScrollRequest(_ id: UUID) {
        if scrollRequest?.id == id { scrollRequest = nil }
    }

    private func staticReason(reduceMotion: Bool, lowPowerMode: Bool) -> StaticReason {
        if reduceMotion { return .reduceMotion }
        if lowPowerMode { return .lowPower }
        return .paused
    }

    private func persistConsumed() {
        #if DEBUG
        if isDebugStaged { return }
        #endif
        defaults.set(arrival.consumedGatewayIDStrings, forKey: PairingBotArrival.consumedGatewaysKey)
    }

    private func announce(_ outcome: PairingBotArrival.Outcome, gatewayName: String) {
        let message: String? = switch outcome {
        case .singleVisible(let bot, _):
            String(localized: "Connected to \(gatewayName). \(bot.name) is ready.")
        case .offscreenBanner(let bot, _):
            String(localized: "\(bot.name) added below in Your Bots.")
        case .multiBots(let bots, _, _):
            String(localized: "\(bots.count) Bots ready on \(gatewayName).")
        case .gatewayOnly:
            String(localized: "Connected to \(gatewayName). Chats and tasks are ready.")
        case .failure(let detail):
            detail
        case .none:
            nil
        }
        if let message {
            AccessibilityNotification.Announcement(message).post()
        }
    }

    #if DEBUG
    /// Stages a deterministic Wave 1E arrival state for `-HERMES_PAIRING_ARRIVAL` screenshots.
    func stageDebug(
        _ raw: String,
        in workspace: BotWorkspace,
        reduceMotion: Bool,
        lowPowerMode: Bool,
        pausesDecorativeMotion: Bool
    ) {
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        let mode = parts[0].lowercased()
        let explicitBotID = parts.count > 1 ? parts[1] : nil
        let discovered = (workspace.roster?.visibleBots ?? []).map(PairingBotArrival.Bot.init)
        let targetBot: PairingBotArrival.Bot = {
            if let explicitBotID, let match = discovered.first(where: { $0.id == explicitBotID || $0.handle == explicitBotID }) {
                return match
            }
            if let researcher = discovered.first(where: { $0.id == "researcher" || $0.handle == "researcher" }) {
                return researcher
            }
            if let secondary = discovered.first(where: { $0.id != "default" }) {
                return secondary
            }
            return discovered.first ?? PairingBotArrival.Bot(id: "researcher", name: "Research Buddy", handle: "researcher")
        }()

        isDebugStaged = true
        debugLocksVisibility = true
        pending = nil
        activeGatewayName = workspace.bot.name
        arrival.forget(gatewayID: workspace.id)

        let effectiveReduceMotion = reduceMotion || mode == "reduce-motion" || mode == "static"
        let effectiveLowPower = lowPowerMode || mode == "low-power"
        let effectivePaused = pausesDecorativeMotion || mode == "paused"
        activeStaticReason = staticReason(reduceMotion: effectiveReduceMotion, lowPowerMode: effectiveLowPower)

        switch mode {
        case "offscreen":
            _ = arrival.present(
                PairingBotArrival.Input(
                    gatewayID: workspace.id,
                    isFirstPairing: true,
                    discoveredBots: [targetBot],
                    visibleBotIDs: [],
                    reduceMotion: effectiveReduceMotion,
                    lowPowerMode: effectiveLowPower,
                    pausesDecorativeMotion: effectivePaused
                )
            )
        case "multi":
            let bots = discovered.count >= 2 ? discovered : [
                PairingBotArrival.Bot(id: "default", name: "Hermes", handle: "hermes"),
                targetBot,
            ]
            _ = arrival.present(
                PairingBotArrival.Input(
                    gatewayID: workspace.id,
                    isFirstPairing: true,
                    discoveredBots: bots,
                    visibleBotIDs: Set(bots.map(\.id)),
                    reduceMotion: effectiveReduceMotion,
                    lowPowerMode: effectiveLowPower,
                    pausesDecorativeMotion: effectivePaused
                )
            )
        case "gateway-only":
            _ = arrival.present(
                PairingBotArrival.Input(
                    gatewayID: workspace.id,
                    isFirstPairing: true,
                    discoveredBots: [],
                    visibleBotIDs: [],
                    reduceMotion: effectiveReduceMotion,
                    lowPowerMode: effectiveLowPower,
                    pausesDecorativeMotion: effectivePaused
                )
            )
        case "failure":
            _ = arrival.present(
                PairingBotArrival.Input(
                    gatewayID: workspace.id,
                    isFirstPairing: true,
                    connectionError: "Gateway didn’t answer within 10s (NSURLErrorDomain -1001). Check Tailscale or local address."
                )
            )
        default:
            let outcome = arrival.present(
                PairingBotArrival.Input(
                    gatewayID: workspace.id,
                    isFirstPairing: true,
                    discoveredBots: [targetBot],
                    visibleBotIDs: [targetBot.id],
                    reduceMotion: effectiveReduceMotion,
                    lowPowerMode: effectiveLowPower,
                    pausesDecorativeMotion: effectivePaused
                )
            )
            if outcome.playsSuccessHaptic { hapticTrigger += 1 }
        }
    }
    #endif
}

// MARK: - Wave 1E Arrival Overlay & Cards

/// Anchored arrival surface on `BotsHomeView` (iPhone, iPad landscape, Mac).
/// Renders the active `PairingBotArrival.Outcome` over real Bot tiles without ever fabricating
/// dummy cells or attaching per-row shaders.
struct PairingArrivalBotsOverlay: View {
    let workspace: BotWorkspace
    let roster: BotRoster
    let store: PairingArrivalStore
    let scrollToBot: (String, Bool) -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var outcome: PairingBotArrival.Outcome { store.outcome(for: workspace.id) }
    private var gatewayName: String { store.activeGatewayName.isEmpty ? workspace.bot.name : store.activeGatewayName }
    private var isWideLayout: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
        #endif
    }

    var body: some View {
        Group {
            switch outcome {
            case .none:
                EmptyView()
            case .singleVisible(let bot, _):
                if outcome.usesStaticPresentation {
                    PairingArrivalReduceMotionCard(
                        headline: String(localized: "Connected to \(gatewayName). \(bot.name) is ready."),
                        subtitle: store.activeStaticReason.subtitle,
                        buttonTitle: String(localized: "Open \(bot.name)"),
                        action: { openBot(bot.id) }
                    )
                } else if isWideLayout {
                    PairingArrivalWideBanner(
                        bot: bot,
                        appearance: .forArrivalBot(bot, in: roster),
                        gatewayName: gatewayName,
                        showsAuraPulse: outcome.showsAuraPulse,
                        onAuraSettled: { store.settleEncore() },
                        openChat: { openBot(bot.id) },
                        skip: { store.skip(gatewayID: workspace.id) }
                    )
                } else {
                    PairingArrivalSingleBotCard(
                        bot: bot,
                        appearance: .forArrivalBot(bot, in: roster),
                        gatewayName: gatewayName,
                        showsAuraPulse: outcome.showsAuraPulse,
                        onAuraSettled: { store.settleEncore() },
                        openChat: { openBot(bot.id) },
                        yourBots: { store.dismiss() },
                        skip: { store.skip(gatewayID: workspace.id) }
                    )
                }
            case .offscreenBanner(let bot, _):
                PairingArrivalOffscreenBanner(
                    bot: bot,
                    appearance: .forArrivalBot(bot, in: roster),
                    gatewayName: gatewayName,
                    showBot: { scrollToBot(bot.id, !outcome.usesStaticPresentation && !reduceMotion) }
                )
            case .multiBots(let bots, _, _):
                VStack(spacing: 10) {
                    if let offscreen = outcome.offscreenJumpTarget {
                        PairingArrivalOffscreenBanner(
                            bot: offscreen,
                            appearance: .forArrivalBot(offscreen, in: roster),
                            gatewayName: gatewayName,
                            showBot: { scrollToBot(offscreen.id, !outcome.usesStaticPresentation && !reduceMotion) }
                        )
                    }
                    if outcome.usesStaticPresentation {
                        PairingArrivalReduceMotionCard(
                            headline: String(localized: "Connected to \(gatewayName). \(bots.count) Bots are ready."),
                            subtitle: store.activeStaticReason.subtitle,
                            buttonTitle: String(localized: "Open Your Bots"),
                            action: { store.dismiss() }
                        )
                    } else {
                        PairingArrivalMultiBotsCard(
                            bots: bots,
                            roster: roster,
                            gatewayName: gatewayName,
                            openYourBots: { store.dismiss() }
                        )
                    }
                }
            case .gatewayOnly, .failure:
                // Gateway-only and failure cards render in `PairingArrivalGlobalOverlay` so they
                // appear consistently whether `BotsHomeView` is visible or not.
                EmptyView()
            }
        }
        #if os(macOS)
        .frame(maxWidth: 920)
        .padding(.horizontal, 40)
        .padding(.bottom, 24)
        #else
        .frame(maxWidth: isWideLayout ? 790 : 390)
        .padding(.horizontal, 16)
        .padding(.bottom, isWideLayout ? 24 : 12)
        #endif
        .frame(maxWidth: .infinity)
        .transition(outcome.usesStaticPresentation || reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
        .animation(outcome.usesStaticPresentation || reduceMotion ? nil : Theme.cardMotion, value: outcome)
    }

    private func openBot(_ botID: String) {
        store.skip(gatewayID: workspace.id)
        workspace.sidebarMode = .bots
        workspace.pick(.bot(botID))
    }
}

/// Global overlay for arrival states that happen outside `BotsHomeView` (gateway-only pairing
/// without Bot Mode, or staged failure/multi previews when the grid isn't on screen).
struct PairingArrivalGlobalOverlay: View {
    let workspace: BotWorkspace
    let store: PairingArrivalStore
    let editAddress: () -> Void
    let retry: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var outcome: PairingBotArrival.Outcome { store.outcome(for: workspace.id) }
    private var gatewayName: String { store.activeGatewayName.isEmpty ? workspace.bot.name : store.activeGatewayName }

    var body: some View {
        Group {
            switch outcome {
            case .gatewayOnly:
                if outcome.usesStaticPresentation {
                    PairingArrivalReduceMotionCard(
                        headline: String(localized: "Connected to \(gatewayName). Chats and tasks are ready."),
                        subtitle: store.activeStaticReason.subtitle,
                        buttonTitle: String(localized: "Start Chatting"),
                        action: { store.dismiss() }
                    )
                } else {
                    PairingArrivalGatewayOnlyCard(
                        gateway: workspace.bot,
                        gatewayName: gatewayName,
                        startChatting: { store.dismiss() }
                    )
                }
            case .failure(let message):
                PairingArrivalFailureCard(
                    gatewayName: gatewayName,
                    message: message,
                    editAddress: {
                        store.dismiss()
                        editAddress()
                    },
                    tryAgain: {
                        store.dismiss()
                        retry()
                    }
                )
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 20)
        .padding(.bottom, 24)
        .transition(outcome.usesStaticPresentation || reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
        .animation(outcome.usesStaticPresentation || reduceMotion ? nil : Theme.cardMotion, value: outcome)
    }
}

/// `arrivalSingleBotCard` (Elyx `blocks/polish-pairing-arrival.elyx`, `iphoneArrivalSingleBot`,
/// `iphoneArrivalAx5`): floating Liquid Glass arrival confirmation on iPhone, switching to an
/// opaque full-width stacked card at accessibility text sizes.
struct PairingArrivalSingleBotCard: View {
    let bot: PairingBotArrival.Bot
    let appearance: BotAppearance
    let gatewayName: String
    let showsAuraPulse: Bool
    let onAuraSettled: () -> Void
    let openChat: () -> Void
    let yourBots: () -> Void
    let skip: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ax5Card
        } else {
            standardCard
        }
    }

    private var standardCard: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return VStack(spacing: 12) {
            ZStack {
                PairingArrivalAuraPulse(size: 84, playsPulse: showsAuraPulse, onSettled: onAuraSettled)
                BotFace(appearance: appearance, size: 52, mood: .idle)
                    .equatable()
            }
            .frame(width: 84, height: 84)

            Text("\(bot.name) joined")
                .font(.title3.weight(.bold))
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text("Connected to \(gatewayName) · Ready in Your Bots")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                PairingArrivalButton(title: String(localized: "Open Chat"), role: .primary, action: openChat)
                    .accessibilityIdentifier("pairing.arrival.open")
                PairingArrivalButton(title: String(localized: "Your Bots"), role: .secondary, action: yourBots)
                    .accessibilityIdentifier("pairing.arrival.yourBots")
            }

            Button(action: skip) {
                Text("Skip for now · Never replays on reconnect")
                    .font(.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pairing.arrival.skip")
        }
        .padding(.top, 18)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.arrival.single")
    }

    /// `iphoneArrivalAx5`: opaque card, flat face, stacked full-width wrapping actions.
    private var ax5Card: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(spacing: 12) {
            BotFace(appearance: appearance, size: 52, mood: .idle)
                .equatable()

            Text("\(bot.name) ready")
                .font(.title2.weight(.bold))
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text("Connected to \(gatewayName) · Ready in Your Bots")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            PairingArrivalButton(title: String(localized: "Open Chat"), role: .primary, action: openChat)
                .accessibilityIdentifier("pairing.arrival.open")

            PairingArrivalButton(title: String(localized: "Skip for Now"), role: .secondary, action: skip)
                .accessibilityIdentifier("pairing.arrival.skip")
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.arrival.single")
    }
}

/// Wide-layout (iPad landscape & Mac) compact arrival confirmation anchored cleanly below the
/// Bots grid (`ipadArrivalLandscape`, `macArrival`), matching the wide layout proportions while
/// keeping a single subtle aura stage for normal motion.
private struct PairingArrivalWideBanner: View {
    let bot: PairingBotArrival.Bot
    let appearance: BotAppearance
    let gatewayName: String
    let showsAuraPulse: Bool
    let onAuraSettled: () -> Void
    let openChat: () -> Void
    let skip: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    PairingArrivalAuraPulse(size: 40, playsPulse: showsAuraPulse, onSettled: onAuraSettled)
                    BotFace(appearance: appearance, size: 26, mood: .idle)
                        .equatable()
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Connected to \(gatewayName). \(bot.name) is ready.")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Ready in Your Bots · Never replays on reconnect")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Skip", action: skip)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("pairing.arrival.skip")
            }

            PairingArrivalButton(
                title: String(localized: "Open \(bot.name)"),
                role: .primary,
                focusRing: true,
                action: openChat
            )
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("pairing.arrival.open")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.arrival.single")
    }
}

/// `arrivalMultiBotsCard` (Elyx `blocks/polish-pairing-arrival.elyx`): shows all discovered flat
/// `BotFace`s together with zero per-row shaders.
struct PairingArrivalMultiBotsCard: View {
    let bots: [PairingBotArrival.Bot]
    let roster: BotRoster
    let gatewayName: String
    let openYourBots: () -> Void

    private var namesLine: String {
        let names = bots.map(\.name)
        let list = names.formatted(.list(type: .and))
        return String(localized: "\(list) are live in Your Bots.")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ForEach(bots.prefix(4)) { bot in
                    BotFace(appearance: .forArrivalBot(bot, in: roster), size: 38, mood: .idle)
                        .equatable()
                }
            }

            Text("\(bots.count) Bots ready on \(gatewayName)")
                .font(.headline.weight(.bold))
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(namesLine)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            PairingArrivalButton(title: String(localized: "Open Your Bots"), role: .primary, action: openYourBots)
                .accessibilityIdentifier("pairing.arrival.yourBots")
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.arrival.multi")
    }
}

/// `arrivalGatewayOnlyCard` (Elyx `blocks/polish-pairing-arrival.elyx`): honest gateway-only
/// confirmation using `BotAvatar` when Bot Mode is not enabled.
struct PairingArrivalGatewayOnlyCard: View {
    let gateway: BotConfiguration
    let gatewayName: String
    let startChatting: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(spacing: 10) {
            BotAvatar(bot: gateway, size: 48)

            Text("Connected to \(gatewayName)")
                .font(.headline.weight(.bold))
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text("Chats and tasks are ready. Turn on Bot Mode on your gateway anytime to add Bots.")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            PairingArrivalButton(title: String(localized: "Start Chatting"), role: .primary, action: startChatting)
                .accessibilityIdentifier("pairing.arrival.startChatting")
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.arrival.gatewayOnly")
    }
}

/// `arrivalOffscreenBanner` (Elyx `blocks/polish-pairing-arrival.elyx`, `iphoneArrivalAx5`):
/// crisp `1.5 pt ink` bordered named destination banner when a newly paired Bot sits offscreen.
/// Never creates a dummy cell; tapping `Show` scrolls cleanly to the real tile.
struct PairingArrivalOffscreenBanner: View {
    let bot: PairingBotArrival.Bot
    let appearance: BotAppearance
    let gatewayName: String
    let showBot: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            VStack(alignment: .leading, spacing: 10) {
                Text("Added below in Your Bots")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)

                Text("No dummy cell created · Tap to jump")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                PairingArrivalButton(
                    title: String(localized: "Show \(bot.name)"),
                    role: .primary,
                    action: showBot
                )
                .accessibilityIdentifier("pairing.arrival.show")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Theme.ink, lineWidth: 1.5))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("pairing.arrival.offscreen")
        } else {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            HStack(spacing: 10) {
                BotFace(appearance: appearance, size: 28, mood: .idle)
                    .equatable()

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(bot.name) added below")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                    Text("\(gatewayName) · Offscreen in Your Bots")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                PairingArrivalButton(
                    title: String(localized: "Show"),
                    role: .primary,
                    compact: true,
                    action: showBot
                )
                .accessibilityLabel(Text("Show \(bot.name)"))
                .accessibilityIdentifier("pairing.arrival.show")
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Theme.ink, lineWidth: 1.5))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("pairing.arrival.offscreen")
        }
    }
}

/// `arrivalFailureCard` (Elyx `blocks/polish-pairing-arrival.elyx`): clear error domain/code with
/// `Edit Address` and `Try Again`; never plays an arrival flourish on failure.
struct PairingArrivalFailureCard: View {
    let gatewayName: String
    let message: String
    let editAddress: () -> Void
    let tryAgain: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.danger)
                    .accessibilityHidden(true)
                Text("Couldn’t connect to \(gatewayName)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(message)
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    PairingArrivalButton(title: String(localized: "Try Again"), role: .primary, action: tryAgain)
                        .accessibilityIdentifier("pairing.arrival.retry")
                    PairingArrivalButton(title: String(localized: "Edit Address"), role: .secondary, action: editAddress)
                        .accessibilityIdentifier("pairing.arrival.editAddress")
                }
            } else {
                HStack(spacing: 8) {
                    PairingArrivalButton(title: String(localized: "Edit Address"), role: .secondary, minHeight: 36, action: editAddress)
                        .accessibilityIdentifier("pairing.arrival.editAddress")
                    PairingArrivalButton(title: String(localized: "Try Again"), role: .primary, minHeight: 36, action: tryAgain)
                        .accessibilityIdentifier("pairing.arrival.retry")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                shape.fill(Theme.surface)
                shape.fill(Theme.dangerWash)
            }
        }
        .overlay(shape.strokeBorder(Theme.dangerBorder, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.arrival.failure")
    }
}

/// `arrivalReduceMotionCard` (Elyx `blocks/polish-pairing-arrival.elyx`, `iphoneArrivalReduceMotion`,
/// `ipadArrivalLandscape`, `macArrival`): static success sentence with zero aura or flight motion
/// and a `2 pt` `focus-ring` primary action.
struct PairingArrivalReduceMotionCard: View {
    let headline: String
    let subtitle: String
    let buttonTitle: String
    let action: () -> Void

    @AccessibilityFocusState private var primaryFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let isAX = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: isAX ? 8 : 10) {
            if isAX {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.success)
                        .accessibilityHidden(true)

                    Text(headline)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.success)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            PairingArrivalButton(
                title: buttonTitle,
                role: .primary,
                focusRing: true,
                compact: isAX,
                action: action
            )
            .keyboardShortcut(.defaultAction)
            .accessibilityFocused($primaryFocused)
            .accessibilityIdentifier("pairing.arrival.open")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.arrival.reduceMotion")
        .onAppear { primaryFocused = true }
    }
}

/// Opaque capsule/rounded-rect action button used inside Wave 1E arrival surfaces (zero glass on
/// glass; full-width wrapping 22 pt rounded rect at AX5; optional 2 pt outside `focus-ring`).
private struct PairingArrivalButton: View {
    enum Role { case primary, secondary }

    let title: String
    let role: Role
    var focusRing = false
    var compact = false
    var minHeight: CGFloat = 40
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isAX = dynamicTypeSize.isAccessibilitySize
        let fill: Color = role == .primary ? Theme.ink : Theme.surfaceRaised
        let foreground: Color = role == .primary ? Theme.inkForeground : Theme.primaryText
        Button(action: action) {
            Text(title)
                .font(isAX ? (compact ? .subheadline.weight(.semibold) : .headline.weight(.semibold)) : (compact ? .footnote.weight(.semibold) : .subheadline.weight(.semibold)))
                .foregroundStyle(foreground)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, isAX ? (compact ? 10 : 14) : (compact ? 6 : 9))
                .padding(.horizontal, compact ? 14 : 16)
                .frame(maxWidth: compact && !isAX ? nil : .infinity, minHeight: isAX ? nil : (compact ? 32 : minHeight))
                .background {
                    if isAX {
                        RoundedRectangle(cornerRadius: 22, style: .continuous).fill(fill)
                    } else {
                        Capsule().fill(fill)
                    }
                }
                .overlay {
                    if focusRing {
                        if isAX {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .stroke(Palette.focusRing, lineWidth: 2)
                                .padding(-2)
                        } else {
                            Capsule()
                                .stroke(Palette.focusRing, lineWidth: 2)
                                .padding(-2)
                        }
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

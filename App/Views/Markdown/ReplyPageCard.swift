import HermesKit
import SwiftUI
import WebKit

/// A page a reply names (`::preview{file="site/planner.html"}`, `docs/chat.md` §3b): asked once
/// per chat, then shown in the reply, in a sandbox with no network that reads only the files in
/// the page's folder. Without Bot Mode there's nothing to read it through: the card says so.
struct ReplyPageCard: View {
    let page: PreviewDirective

    @Environment(\.references) private var references
    @Environment(\.openURL) private var openURL
    @Environment(WindowRouter.self) private var router: WindowRouter?
    @State private var consent = PageConsentStore.shared
    /// Said yes here, in a chat that has no id yet (or outside a chat): for this card only.
    @State private var shownHere = false
    @State private var phase = InlinePage.Phase.loading
    @State private var generation = 0

    static let pageHeight: CGFloat = 240

    private var conversation: ConversationModel? { references.conversation }

    /// The chat consent is kept for: its session once it has one.
    private var chat: String? {
        conversation.map { $0.sessionID ?? $0.id.uuidString }
    }

    private var path: String? {
        page.path(in: conversation?.workingFolder ?? references.workspace?.projects.defaultFolder)
    }

    private var isAllowed: Bool {
        shownHere || chat.map(consent.allows) == true
    }

    var body: some View {
        Group {
            if let backend = references.roster?.boardClient {
                if !isAllowed {
                    consentCard
                } else if let path, let url = GatewayFileScheme.url(for: path) {
                    pageCard(url: url, path: path, backend: backend)
                } else {
                    pageCard(problem: String(localized: "Hermes didn't say which folder it's in."))
                }
            } else {
                setupCard
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .accessibilityIdentifier("reply.page")
    }

    // MARK: Asking

    private var consentCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: 40, height: 40)
                    .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                    Text("\(page.file) · runs its own scripts")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Text("Show this page here? It runs in a sandbox with no network and reads only the files in its folder.")
                .font(.subheadline)
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    showButton
                    inspectorButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    showButton
                    inspectorButton
                }
            }
            Text("You're asked once per chat.")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reply.page.consent")
    }

    private var showButton: some View {
        Button("Show Page") {
            // A chat that has no session yet is kept by its id until it gets one; this card
            // stays shown either way.
            if let chat { consent.allow(chat) }
            shownHere = true
        }
        .inkFilledButton()
        .accessibilityHint(Text("Shows pages in this chat from now on"))
        .accessibilityIdentifier("reply.page.show")
    }

    private var inspectorButton: some View {
        Button("Open in Inspector") { openInInspector() }
            .cardButton()
            .disabled(path == nil)
    }

    // MARK: The page

    private func pageCard(url: URL, path: String, backend: BackendClient) -> some View {
        VStack(spacing: 0) {
            bar(reloads: true)
            Divider().overlay(Theme.hairline)
            ZStack {
                InlinePage(
                    url: url, backend: backend, profile: conversation?.gatewayProfileForCheckpoints,
                    generation: generation, phase: $phase,
                    onLink: { openURL($0) },
                    onDraft: conversation.map { conversation in { conversation.offerPageDraft($0) } })
                    .opacity(phase == .loaded ? 1 : 0)
                    .accessibilityLabel(Text("Page: \(page.displayTitle)"))
                switch phase {
                case .loading:
                    SkeletonBars()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Theme.controlFill)
                case .loaded:
                    EmptyView()
                case .failed(let reason):
                    failure(reason)
                }
            }
            .frame(height: phase.isFailed ? 200 : Self.pageHeight)
        }
        .modifier(PageFrame())
    }

    private func pageCard(problem: String) -> some View {
        VStack(spacing: 0) {
            bar(reloads: false)
            Divider().overlay(Theme.hairline)
            failure(problem, retries: false)
                .frame(height: 200)
        }
        .modifier(PageFrame())
    }

    private func bar(reloads: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(page.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                Text("\(page.file) · no network")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if reloads {
                barButton("arrow.clockwise", label: "Reload") { reload() }
            }
            barButton("sidebar.right", label: "Open in Inspector") { openInInspector() }
                .disabled(path == nil)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
    }

    private func barButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(Theme.primaryText)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    private func failure(_ reason: String, retries: Bool = true) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 20))
                .foregroundStyle(Theme.danger)
                .accessibilityHidden(true)
            Text("Couldn't show this page")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
            Text(reason)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            if retries {
                Button("Try Again") { reload() }
                    .cardButton()
                    .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
        .accessibilityElement(children: .contain)
    }

    // MARK: Bot Mode

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 40, height: 40)
                    .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pages need Bot Mode")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.primaryText)
                    Text("Turn on Bot Mode on this gateway to show pages in chat.")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let conversation {
                Button(Problem.Action.setUpBotMode.title) { _ = conversation.perform(.setUpBotMode, router: router) }
                    .cardButton()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reply.page.setup")
    }

    // MARK: Actions

    private func reload() {
        phase = .loading
        generation += 1
    }

    /// The page in the chat's Inspector, as a Preview tab; outside a chat, the file itself.
    private func openInInspector() {
        guard let path else { return }
        if let conversation {
            conversation.inspector.open(.preview, key: path, title: page.displayTitle)
        } else {
            references.openInInspector(path)
        }
    }
}

/// The page card's frame (`mediaCards.preview`): the surface, its corner and hairline.
private struct PageFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// A page that's loading: three still bars in the shape of a page (`docs/chat.md` §4a).
private struct SkeletonBars: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let fill = Theme.surface.opacity(contrast == .increased ? 1 : 0.9)
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                Capsule().fill(fill).frame(width: proxy.size.width * 0.45, height: 12)
                Capsule().fill(fill).frame(width: proxy.size.width * 0.85, height: 10)
                Capsule().fill(fill).frame(width: proxy.size.width * 0.7, height: 10)
            }
        }
        .padding(16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading"))
    }
}

// MARK: - The sandbox

/// The web view a reply's page runs in (`docs/chat.md` §3b):
/// - no network: a rule list blocks every web, socket and file address, and each response
///   carries a policy that lets the page load only from its own folder;
/// - no cookies or storage kept: a data store of its own that lives as long as the card;
/// - Lockdown Mode's web restrictions;
/// - files read only from the page's folder, nothing hidden below it (`PreviewFileAccess`);
/// - one way out: the page can put words in the composer after a tap in the page, never send.
struct InlinePage {
    enum Phase: Equatable {
        case loading, loaded
        case failed(String)

        var isFailed: Bool { if case .failed = self { true } else { false } }
    }

    let url: URL
    let backend: BackendClient
    let profile: String?
    let generation: Int
    @Binding var phase: Phase
    let onLink: (URL) -> Void
    let onDraft: ((String) -> Void)?

    /// What every response says the page may load: its own folder, inline code, data and blobs.
    static let policy = "default-src 'none'; script-src hermes-fs: 'unsafe-inline'; style-src hermes-fs: 'unsafe-inline' data:; "
        + "img-src hermes-fs: data: blob:; media-src hermes-fs: data: blob:; font-src hermes-fs: data:; connect-src hermes-fs:; "
        + "frame-src 'none'; worker-src 'none'; form-action 'none'; base-uri 'none'"

    /// Blocks every address that leaves the device, and files on it. One rule per scheme: a
    /// content blocker's `url-filter` has no alternation, and a list with it doesn't compile.
    static let rules = "[" + ["^https?:", "^wss?:", "^ftp:", "^file:"]
        .map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"# }
        .joined(separator: ",") + "]"

    /// The rule list, compiled once and shared by every page. A compile that fails isn't kept:
    /// the next page or picture that asks compiles it again, so one failure doesn't leave them
    /// blank for the rest of the run.
    private static let compiled = SuccessCache<WKContentRuleList>()

    static func ruleList() async -> WKContentRuleList? {
        await compiled.value {
            try? await WKContentRuleListStore.default()
                .compileContentRuleList(forIdentifier: "hermes.replyPage.noNetwork", encodedContentRuleList: rules)
        }
    }

    /// The bridge lives in a world of its own, which the page's scripts can't reach: a draft is
    /// taken only within a few seconds of a real tap or key in the page, and only as words.
    static let bridge = """
    (() => {
      let touched = 0;
      const mark = (event) => { if (event.isTrusted) touched = Date.now(); };
      addEventListener('pointerdown', mark, true);
      addEventListener('keydown', mark, true);
      document.addEventListener('hermes:draft', (event) => {
        if (Date.now() - touched > 5000) return;
        touched = 0;
        const text = typeof event.detail === 'string' ? event.detail : document.documentElement.getAttribute('data-hermes-draft');
        if (typeof text === 'string' && text.trim()) window.webkit.messageHandlers.hermesDraft.postMessage(text.slice(0, 2000));
      });
    })();
    """

    func makeWebView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.isLockdownModeEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let scheme = GatewayFileScheme(backend: backend, profile: profile, policy: Self.policy)
        scheme.allowFolder(of: url)
        configuration.setURLSchemeHandler(scheme, forURLScheme: GatewayFileScheme.scheme)
        let controller = WKUserContentController()
        if onDraft != nil {
            let world = Self.world
            controller.addUserScript(WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
            controller.add(context.coordinator.drafts, contentWorld: world, name: "hermesDraft")
        }
        configuration.userContentController = controller
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        configuration.dataDetectorTypes = []
        #endif
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        #if os(macOS)
        view.setValue(false, forKey: "drawsBackground")
        #else
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        #endif
        context.coordinator.page = self
        context.coordinator.start(view)
        return view
    }

    func update(_ view: WKWebView, context: Context) {
        context.coordinator.page = self
        if context.coordinator.generation != generation { context.coordinator.start(view) }
    }

    static func dismantle(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.stopLoading()
        // The draft handler sits in the page's own script world: removed there, or WebKit keeps
        // the coordinator and the web view alive.
        let controller = view.configuration.userContentController
        controller.removeAllScriptMessageHandlers(from: world)
        controller.removeAllScriptMessageHandlers()
        controller.removeAllUserScripts()
    }

    /// The script world the draft bridge runs in, apart from the page's own scripts.
    static let world = WKContentWorld.world(name: "hermes.replyPage")

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var page: InlinePage?
        var generation = -1
        /// The load the card started; nothing else replaces the page.
        private var expected: URL?
        private var load: Task<Void, Never>?
        private var timeout: Task<Void, Never>?
        let drafts = DraftHandler()

        override init() {
            super.init()
            drafts.onDraft = { [weak self] text in self?.page?.onDraft?(text) }
        }

        /// Loads the page, once the no-network rules are in place; gives up after 15 s.
        func start(_ view: WKWebView) {
            guard let page else { return }
            generation = page.generation
            let generation = generation
            stop()
            page.phase = .loading
            load = Task { [weak self, weak view] in
                guard let rules = await InlinePage.ruleList() else {
                    self?.fail(String(localized: "The page couldn't be kept off the network."), generation: generation)
                    return
                }
                guard let self, let view, !Task.isCancelled, self.generation == generation else { return }
                let controller = view.configuration.userContentController
                controller.removeAllContentRuleLists()
                controller.add(rules)
                expected = page.url
                view.load(URLRequest(url: page.url))
            }
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, self?.page?.phase == .loading else { return }
                self?.fail(String(localized: "The page took too long to start."), generation: generation)
            }
        }

        func stop() {
            load?.cancel()
            timeout?.cancel()
        }

        private func fail(_ reason: String, generation: Int) {
            guard generation == self.generation else { return }
            timeout?.cancel()
            page?.phase = .failed(reason)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.targetFrame?.isMainFrame ?? true {
                if let expected, url == expected {
                    self.expected = nil
                    return .allow
                }
                // A jump within the page (`#section`).
                if let current = webView.url, url.fragment() != nil, url.host() == current.host(), url.path() == current.path() {
                    return .allow
                }
                // A link the person tapped goes where a reply's links go (`WebLink`); the page
                // itself never moves.
                if action.navigationType == .linkActivated, WebLink.isWeb(url) { page?.onLink(url) }
                return .cancel
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            timeout?.cancel()
            page?.phase = .loaded
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            failed(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            failed(error)
        }

        private func failed(_ error: any Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
            let reason = switch (nsError.domain, nsError.code) {
            case (NSURLErrorDomain, NSURLErrorNoPermissionsToReadFile):
                String(localized: "It's outside the folders pages can read.")
            case (NSURLErrorDomain, NSURLErrorFileDoesNotExist), (NSURLErrorDomain, NSURLErrorResourceUnavailable):
                String(localized: "It's no longer on the gateway.")
            default:
                String(localized: "The gateway didn't send the page.")
            }
            fail(reason, generation: generation)
        }
    }

    /// The bridge's one message (a weak hop, so the web view doesn't keep the card).
    final class DraftHandler: NSObject, WKScriptMessageHandler {
        var onDraft: ((String) -> Void)?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let text = message.body as? String else { return }
            onDraft?(text)
        }
    }
}

#if os(macOS)
extension InlinePage: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(context: context) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context: context) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
}
#else
extension InlinePage: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context: context) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context: context) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
}
#endif

extension ConversationModel {
    /// Words a page in a reply offers (`docs/chat.md` §3b): into an empty composer only, for the
    /// person to read and send themselves.
    func offerPageDraft(_ text: String) {
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let words = PageDraft.clean(text) else { return }
        draft = words
    }
}

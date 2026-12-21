import HermesKit
import SwiftUI

/// A widget where a reply's directive is (`docs/widgets.md` §2, §9): the card once its payload is
/// known, a skeleton under the directive's `alt` until then, and "Couldn't load this widget" when
/// it can't be found on this device. A widget that ends a reply with no words is where VoiceOver
/// lands reading back onto it (`docs/chat.md` §1): one element of whichever of these shows.
struct WidgetSlot: View {
    let directive: WidgetDirective

    @Environment(\.widgetHost) private var host

    var body: some View {
        if let host {
            switch host.store.result(directive.id) {
            case .ready(let payload)?:
                WidgetCard(payload: payload, pinnable: true)
            case .fallback(let fallback)?:
                WidgetFallbackView(fallback: fallback)
            case nil:
                if host.store.missing.contains(directive.id) {
                    WidgetMissingCard(alt: directive.alt, problem: host.store.missingProblem[directive.id]) {
                        host.store.retryMissing(directive.id, conversation: host.conversation)
                    }
                } else {
                    WidgetLoadingCard(title: directive.alt, kind: .rows)
                        .task(id: directive.id) { host.store.loadMissing(directive.id, conversation: host.conversation) }
                }
            }
        } else {
            WidgetLoadingCard(title: directive.alt, kind: .rows)
        }
    }
}

/// An inline ` ```widget ` block a delivery carried (§2). The store's copy wins once a newer
/// revision arrives as a tool result.
struct InlineWidgetSlot: View {
    let json: JSONValue

    @Environment(\.widgetHost) private var host
    @State private var fallback: WidgetReader.Result?

    var body: some View {
        let id = json["id"]?.stringValue
        let jsonRev = json["rev"]?.intValue ?? 1
        let stored = id.flatMap { host?.store.result($0) }.flatMap { $0.rev >= jsonRev ? $0 : nil }
        let current = stored ?? fallback ?? WidgetReader.read(json)
        Group {
            switch current {
            case .ready(let payload): WidgetCard(payload: payload)
            case .fallback(let fallback): WidgetFallbackView(fallback: fallback)
            }
        }
        .task(id: id) {
            if host?.store == nil, fallback == nil { fallback = WidgetReader.read(json) }
            host?.store.ingest(json, fromText: true)
        }
    }
}

/// The shared card (`Parts.card`): header, banner, body, the resolution or status line, footer
/// and actions, with the widget menu.
struct WidgetCard: View {
    let payload: WidgetPayload
    /// The card stands where a reply's directive is, so a pin can lead back to it. A stack's
    /// widgets and inline blocks have no directive of their own and offer no pin (`docs/widgets.md` §4.1).
    var pinnable = false

    @Environment(\.widgetHost) private var host
    @Environment(\.widgetDensity) private var density
    @Environment(\.openURL) private var openURL
    @Environment(\.references) private var references
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.widgetFillsContainer) private var fillsContainer
    @State private var clock = Date.now
    @State private var pendingOpen: URL?
    @State private var copied = false
    @State private var showsSource = false
    @Environment(\.widgetPreview) private var preview
    /// The card ends its row: its title is where VoiceOver lands, and nothing else in it asks.
    @Environment(\.voiceOverLandingEnds) private var landingEnds

    /// The clock the card reads: the gallery's, else the one it keeps.
    private var now: Date { preview?.now ?? clock }

    var body: some View {
        let interaction = preview?.interaction ?? host?.interaction(for: payload, now: now)
            ?? WidgetInteraction.evaluate(payload, facts: WidgetChatFacts(), now: now)
        let view = host?.store.view(payload.id) ?? WidgetViewState()
        Group {
            if host?.store.hidden.contains(payload.id) == true {
                EmptyView()
            } else if case .choice(let choice) = payload.content, choice.style == .suggestions {
                // Follow-ups have no card (`Asking.choiceSuggestions`).
                SuggestionRows(payload: payload, model: choice)
                    .environment(\.voiceOverLandingEnds, landingEnds)
            } else if let reason = foldReason(interaction), !view.unfolded {
                WidgetFoldedCard(payload: payload, reason: reason) {
                    host?.store.updateView(payload.id) { $0.unfolded = true }
                }
                .modifier(VoiceOverLandingTarget())
                .environment(\.voiceOverLandingEnds, landingEnds)
            } else {
                card(interaction: unfoldedInteraction(interaction, view: view))
            }
        }
        // The card's text and the widgets in a stack never end the row (`landingEnds`).
        .environment(\.voiceOverLandingEnds, false)
        .task(id: nextDeadline(interaction)) {
            // Wakes once at the next moment the card changes by itself: expiry, staleness, the
            // 60 s answer timeout. No timer runs in between.
            guard let deadline = nextDeadline(interaction) else { return }
            let wait = deadline.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait + 0.05)) }
            guard !Task.isCancelled else { return }
            clock = .now
        }
    }

    private func card(interaction: WidgetInteraction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .stack(let stack) = payload.content {
                stackContainer(stack, interaction: interaction)
            } else {
                surfaceCard(interaction: interaction)
            }
            // `pinFirstSaveReceipt`: below the card, so nothing above it moves (`docs/widgets.md` §4.1).
            if pinnable, let host, let ref = host.pin(for: payload.id) {
                PinReceipt(ref: ref, label: host.current(ref).label) { host.unpin(ref) }
                    .frame(maxWidth: payload.isWide ? WidgetDensity.wideMaxWidth : WidgetDensity.maxWidth, alignment: .leading)
            }
        }
        // Both kinds of card: a stack's widgets open their links through it too.
        .confirmationDialog(openTitle, isPresented: Binding(get: { pendingOpen != nil }, set: { if !$0 { pendingOpen = nil } }), titleVisibility: .visible) {
            if let url = pendingOpen {
                Button("Open") { perform(url) }
            }
        } message: {
            if let url = pendingOpen { Text(url.absoluteString) }
        }
    }

    private func makeContext(_ interaction: WidgetInteraction) -> WidgetContext {
        WidgetContext(
            payload: payload, interaction: interaction, density: density, now: now, host: host,
            answer: { answer in host?.send(answer) },
            open: { open($0) },
            copy: { copy($0) }
        )
    }

    /// A stack has no card of its own: a header line, then its widgets (`Composition.stack`).
    private func stackContainer(_ stack: StackWidget, interaction: WidgetInteraction) -> some View {
        let context = makeContext(interaction)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    if let bot = payload.envelope.producer?.bot {
                        WidgetBotFace(handle: bot, size: 26)
                    } else {
                        WidgetGlyph(name: payload.envelope.icon, fallback: payload.type.defaultSymbol, size: 15)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(payload.title).font(WidgetFont.valueSmall).accessibilityAddTraits(.isHeader)
                        let subtitle = payload.envelope.subtitle
                        let schedule = stack.schedule.map(\.label).flatMap { label in subtitle?.contains(label) == true ? nil : label }
                        let line = [schedule, subtitle, String(localized: "\(stack.children.count) widgets")].compactMap { $0 }
                        Text(line.joined(separator: " · ")).font(WidgetFont.subtitle).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 6)
                    // A scheduled stack's schedule already says so (`Composition.stack` shows no tag then).
                    if let tag = stack.tag, stack.schedule == nil { WidgetTagView(tag: WidgetTag(label: tag)) }
                    if payload.isPrivate {
                        Image(systemName: "lock.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                            .accessibilityLabel(String(localized: "Private"))
                    }
                }
                .accessibilityElement(children: .combine)
                .modifier(VoiceOverLandingTarget())
                .environment(\.voiceOverLandingEnds, landingEnds)
                // Outside the combined header, so Pin stays its own button.
                if offersPin {
                    PinCapsule { host?.pin(payload) }
                }
            }
            StackBody(model: stack, context: context)
            WidgetActionRow(context: context)
        }
        .frame(maxWidth: stack.hasAdjacentChartAgenda ? WidgetDensity.chartAgendaPairWidth : (payload.isWide ? WidgetDensity.wideMaxWidth : WidgetDensity.maxWidth), alignment: .leading)
        .environment(\.widgetContext, context)
        .environment(\.openURL, linkAction)
        .contextMenu { menu(interaction) }
        .modifier(WidgetAuthAlert(id: payload.id))
        .modifier(PrivateWidgetCover(isPrivate: WidgetReader.Result.ready(payload).isPrivate, radius: density.radius))
    }

    private func surfaceCard(interaction: WidgetInteraction) -> some View {
        let context = WidgetContext(
            payload: payload, interaction: interaction, density: density, now: now, host: host,
            answer: { answer in host?.send(answer) },
            open: { open($0) },
            copy: { copy($0) }
        )
        return VStack(alignment: .leading, spacing: density.gap) {
            HStack(alignment: .top, spacing: 8) {
                WidgetHeader(payload: payload, now: now, interaction: interaction)
                    .environment(\.voiceOverLandingEnds, landingEnds)
                if offersPin {
                    PinCapsule { host?.pin(payload) }
                }
            }
            banners(interaction)
            WidgetBodyView(context: context)
            WidgetStatusLine(context: context)
            WidgetFooter(payload: payload, context: context)
            WidgetActionRow(context: context)
        }
        .padding(.top, density.padTop)
        .padding(.horizontal, density.pad)
        .padding(.bottom, density.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: density.radius, style: .continuous))
        .overlay {
            if payload.type == .chart || payload.type == .agenda {
                RoundedRectangle(cornerRadius: density.radius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
            }
        }
        .overlay(alignment: .top) {
            if copied {
                Text("Copied")
                    .font(WidgetFont.caption.weight(.semibold))
                    .foregroundStyle(Theme.inkForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Theme.ink, in: Capsule())
                    .offset(y: -10)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: fillsContainer ? .infinity : (payload.isWide ? WidgetDensity.wideMaxWidth : WidgetDensity.maxWidth), alignment: .leading)
        .environment(\.widgetContext, context)
        .environment(\.openURL, linkAction)
        #if os(iOS)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: density.radius, style: .continuous))
        #endif
        .contextMenu { menu(interaction) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityTitle(interaction))
        .sheet(isPresented: $showsSource) {
            WidgetSourceSheet(payload: payload)
        }
        .modifier(WidgetAuthAlert(id: payload.id))
        .modifier(PrivateWidgetCover(isPrivate: payload.isPrivate, radius: density.radius))
        #if os(macOS)
        .onCopyCommand { [NSItemProvider(object: copyText as NSString)] }
        #endif
    }

    /// An alert is a tinted card; everything else is `surface`.
    private var background: Color {
        if case .alert(let alert) = payload.content, alert.status != .resolved {
            switch alert.severity {
            case .critical: return Theme.dangerTint
            case .warning: return Theme.warningTint
            case .info: return Theme.infoTint
            }
        }
        return Theme.surface
    }

    @ViewBuilder
    private func banners(_ interaction: WidgetInteraction) -> some View {
        if case .expired = interaction, let expires = payload.envelope.expiresAt {
            WidgetBanner(tone: .pending, symbol: "hourglass", text: String(localized: "This request expired at \(WidgetFormatter().time(expires) ?? expires)."))
        } else if let staleAt = WidgetClock.staleAt(payload.envelope), now >= staleAt, let asOf = WidgetClock.date(payload.envelope.asOf) {
            WidgetBanner(tone: .stale, symbol: "clock.fill", text: staleText(asOf: asOf))
        }
        if let banner = payload.envelope.banner {
            WidgetBanner(tone: tone(banner.state), symbol: tone(banner.state).symbol, text: banner.text)
        }
    }

    private func staleText(asOf: Date) -> String {
        let formatter = WidgetFormatter(now: now)
        let time = formatter.time(payload.envelope.asOf) ?? ""
        let age = formatter.age(since: asOf)
        if payload.envelope.refresh?.mode == .agent {
            return String(localized: "Data from \(time), \(age). Refresh for the latest.")
        }
        return String(localized: "Data from \(time), \(age).")
    }

    private func tone(_ state: WidgetEnvelope.Banner.State) -> WidgetTone {
        switch state {
        case .info: .info
        case .warning: .warning
        case .unverified: .unverified
        }
    }

    // MARK: - Folding

    private func foldReason(_ interaction: WidgetInteraction) -> String? {
        switch interaction {
        case .superseded where payload.type != .approval:
            String(localized: "Updated · the newer one is below")
        case .notAnswered:
            String(localized: "Not answered · you replied in the chat")
        default:
            nil
        }
    }

    /// A question opened again can still be answered until it expires (Answer Anyway).
    private func unfoldedInteraction(_ interaction: WidgetInteraction, view: WidgetViewState) -> WidgetInteraction {
        if case .notAnswered = interaction, view.unfolded { return .open }
        return interaction
    }

    // MARK: - Time

    private func nextDeadline(_ interaction: WidgetInteraction) -> Date? {
        var dates: [Date] = []
        if let expires = WidgetClock.date(payload.envelope.expiresAt), expires > now { dates.append(expires) }
        if let stale = WidgetClock.staleAt(payload.envelope), stale > now { dates.append(stale) }
        if case .waiting(_, true, _) = interaction, let host, let answer = host.facts.answer(to: payload.id, rev: payload.rev),
           let since = host.store.enteredTurn[answer.mid] ?? answer.at {
            let timeout = since.addingTimeInterval(WidgetInteraction.answerTimeout)
            if timeout > now { dates.append(timeout) }
        }
        if case .resolved = interaction, let until = WidgetClock.date(payload.envelope.resolution?.undo?.until), until > now { dates.append(until) }
        return dates.min()
    }

    // MARK: - Open and copy

    /// An address in the widget's words (`Text(widgetLinking:)`): asked about first, like its links.
    /// What the app's own buttons open (a contact's Call, Message and Mail) goes on as before.
    private var linkAction: OpenURLAction {
        OpenURLAction { url in
            guard WebLink.isWeb(url) else { return .systemAction }
            open(url.absoluteString)
            return .handled
        }
    }

    /// Where a link goes is shown first: the host as the network sees it (punycode), or the file.
    private func open(_ string: String) {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "hermes-file" else { return }
        pendingOpen = url
    }

    private var openTitle: String {
        guard let url = pendingOpen else { return "" }
        if url.scheme?.lowercased() == "hermes-file" {
            return String(localized: "Open \(url.absoluteString.dropFirst("hermes-file:".count).split(separator: "/").last.map(String.init) ?? "")?")
        }
        return String(localized: "Open \(url.host(percentEncoded: true) ?? url.absoluteString)?")
    }

    private func perform(_ url: URL) {
        pendingOpen = nil
        if url.scheme?.lowercased() == "hermes-file" {
            references.openWidgetFile(url.absoluteString)
        } else if WebLink.isWeb(url) {
            openURL(url)
        }
    }

    private func copy(_ value: String) {
        Pasteboard.copy(value)
        withAnimation(Theme.snappy) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Theme.snappy) { copied = false }
        }
    }

    private var copyText: String { payload.envelope.fallbackText }

    /// `pinActionCard`: a chart, agenda or result in a stored chat, not pinned yet.
    private var offersPin: Bool {
        guard pinnable, let host, preview == nil else { return false }
        return host.canPin(payload) && host.pin(for: payload.id) == nil
    }

    // MARK: - The widget menu

    @ViewBuilder
    private func menu(_ interaction: WidgetInteraction) -> some View {
        Button("Copy as Text", systemImage: "doc.on.doc") { Pasteboard.copy(copyText) }
        if payload.envelope.refresh?.mode == .agent, interaction.acceptsAnswers {
            Button("Refresh", systemImage: "arrow.clockwise") { host?.send(.plain(payload, "refresh")) }
        }
        Button("Where This Came From", systemImage: "info.circle") { showsSource = true }
        if pinnable, let ref = host?.pin(for: payload.id) {
            Button("Unpin", systemImage: "pin.slash") { host?.unpin(ref) }
        } else if pinnable, host?.canPin(payload) == true {
            Button("Pin to This Chat", systemImage: "pin") { host?.pin(payload) }
        }
        Divider()
        Button("Hide", systemImage: "eye.slash") { host?.store.hide(payload.id) }
    }

    private func accessibilityTitle(_ interaction: WidgetInteraction) -> String {
        var parts = [payload.envelope.summary ?? payload.title]
        if let badge = WidgetHeader.badge(for: payload, now: now, interaction: interaction) { parts.append(badge.word) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Pins

/// The card header's Pin button (`pinActionCard`).
private struct PinCapsule: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Pin", systemImage: "pin")
                .font(WidgetFont.caption.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.controlFill, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -11)
        .accessibilityLabel("Pin to this chat")
        .accessibilityHint("Keeps this widget in the chat's Pins, linked to this reply.")
    }
}

/// `pinFirstSaveReceipt`: what was pinned, where it links and Unpin, on an opaque card.
private struct PinReceipt: View {
    let ref: PinnedWidgetRef
    let label: String
    let unpin: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The largest sizes stack Unpin under the words, full width.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Image(systemName: "pin.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Pinned to this chat · rev \(ref.savedRevision)")
                    .font(WidgetFont.caption.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text("Linked to \(label) · Updates when revised")
                    .font(WidgetFont.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if !stacked { Spacer(minLength: 8) }
            Button("Unpin", action: unpin)
                .buttonStyle(WidgetActionButtonStyle(role: .secondary, fillsWidth: stacked))
                .accessibilityLabel("Unpin from this chat")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .strokeBorder(Theme.ink, lineWidth: 1.5)
        }
    }
}

extension WidgetPayload {
    /// Wide layouts take 720 pt on iPad and Mac: lanes, option cards, a stack's grid.
    var isWide: Bool {
        switch content {
        case .compare(let compare): compare.layout != .grid
        case .list(let list): list.layout == .lanes
        case .stack(let stack): stack.layout == .grid || stack.layout == .carousel
        default: false
        }
    }
}

// MARK: - Header

/// `Parts.cardHeader`: the glyph or the producing Bot's face, the title and subtitle, and the one
/// state badge (or a lock when private).
struct WidgetHeader: View {
    let payload: WidgetPayload
    let now: Date
    /// Where its request stands: an answer on its way reads "Waiting" until the update.
    var interaction: WidgetInteraction = .open

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            leading
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(payload.title)
                    .font(WidgetFont.title)
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    // Where VoiceOver lands when the card ends its reply (`WidgetCard`).
                    .modifier(VoiceOverLandingTarget())
                if let subtitle = payload.envelope.subtitle, !subtitle.isEmpty {
                    Text(widgetLinking: subtitle)
                        .font(WidgetFont.subtitle)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let badge = Self.badge(for: payload, now: now, interaction: interaction) {
                WidgetBadge(tone: badge.tone, word: badge.word)
            } else if let meta = payload.headerMeta {
                // A trailing meta where there's no badge ("4 of 9", "14 open", "Step 3 of 5").
                Text(meta)
                    .font(WidgetFont.label.monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize()
                    .padding(.top, 1)
            }
            if payload.isPrivate {
                Image(systemName: "lock.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
                    .padding(.top, 3)
                    .accessibilityLabel(String(localized: "Private"))
            }
        }
    }

    @ViewBuilder
    private var leading: some View {
        // The card's own icon wins; a `bot:` icon is the producer's face only when it names the
        // producer (contract §9); with no icon, the producing Bot's face.
        let producer = payload.envelope.producer?.bot
        if let handle = WidgetSymbols.botHandle(payload.envelope.icon) {
            if handle == producer {
                WidgetBotFace(handle: handle, size: 20)
            } else {
                WidgetGlyph(name: nil, fallback: payload.type.defaultSymbol, size: 13)
            }
        } else if payload.envelope.icon == nil, let producer {
            WidgetBotFace(handle: producer, size: 20)
        } else {
            WidgetGlyph(name: payload.envelope.icon, fallback: payload.type.defaultSymbol, size: 13)
        }
    }

    /// One badge, by precedence: critical, stale, unverified, warning, pending, info, ok. Without a
    /// state the worst item state decides; nothing is shown for plain good news.
    static func badge(for payload: WidgetPayload, now: Date, interaction: WidgetInteraction = .open) -> (tone: WidgetTone, word: String)? {
        var candidates: [(WidgetTone, String?)] = []
        // An answer in flight, from this device or another (`Asking.approvalPending`): "Waiting".
        switch interaction {
        case .sending, .waiting: candidates.append((.pending, String(localized: "Waiting")))
        default: break
        }
        if let stale = WidgetClock.staleAt(payload.envelope), now >= stale, let asOf = WidgetClock.date(payload.envelope.asOf) {
            candidates.append((.stale, WidgetFormatter(now: now).age(since: asOf)))
        }
        if let state = payload.envelope.state {
            candidates.append((WidgetTone(state), payload.envelope.stateLabel))
        } else if let derived = payload.derivedBadge {
            candidates.append(derived)
        } else if let worst = payload.itemTones.min(), worst < .info {
            candidates.append((worst, nil))
        }
        guard let pick = candidates.min(by: { $0.0 < $1.0 }) else { return nil }
        return (pick.0, pick.1 ?? pick.0.word)
    }
}

extension WidgetPayload {
    /// The header's trailing meta where the primitive has one (each primitive's spec, "Header").
    var headerMeta: String? {
        switch content {
        case .checklist(let list) where !list.items.isEmpty:
            let done = list.items.filter(\.checked).count
            switch list.progress {
            case .bar, .count: return String(localized: "\(done) of \(list.items.count)")
            case .open: return String(localized: "\(list.items.count - done) open")
            case .none: return nil
            }
        case .outline(let outline):
            func leaves(_ nodes: [OutlineWidget.Node]) -> [OutlineWidget.Node] {
                nodes.flatMap { node in node.children?.isEmpty == false ? leaves(node.children ?? []) : [node] }
            }
            let all = leaves(outline.nodes)
            if outline.mode == .files { return String(localized: "\(all.count) files") }
            let stated = all.filter { $0.state != nil }
            guard !stated.isEmpty else { return nil }
            return String(localized: "\(stated.filter { $0.state == .done }.count) of \(stated.count)")
        case .list(let list):
            guard let noun = list.noun else { return nil }
            return "\(list.total ?? list.items.count) \(noun)"
        case .steps(let steps):
            guard let index = steps.steps.firstIndex(where: { $0.state == .running }) else { return nil }
            return String(localized: "Step \(index + 1) of \(steps.steps.count)")
        case .sources(let sources):
            return "\(sources.items.count)"
        default:
            return nil
        }
    }

    /// A badge the client derives from the content when the payload sends no `state`: a weather
    /// alert's severity, a flight's state (each primitive's spec, "Header").
    var derivedBadge: (WidgetTone, String?)? {
        switch content {
        case .weather(let weather):
            guard let alert = weather.alerts?.first, alert.severity != .info else { return nil }
            return (alert.severity == .critical ? .critical : .warning, String(localized: "Warning"))
        case .route(let route):
            return route.flight.map { WidgetFlight.badge($0.state) }
        default:
            return nil
        }
    }

    /// The states of a payload's items, for a header without a state of its own.
    var itemTones: [WidgetTone] {
        switch content {
        case .metric(let metric): metric.items.compactMap(\.state).map(WidgetTone.init)
        case .status(let status): status.items.map { WidgetTone($0.state) }
        case .list(let list): list.items.compactMap(\.state).map(WidgetTone.init)
        default: []
        }
    }
}

// MARK: - Banner, footer, status

/// `Parts.cardBanner`: one line to read before the body.
struct WidgetBanner: View {
    let tone: WidgetTone
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tone == .unverified ? Theme.primaryText : tone.color)
                .accessibilityHidden(true)
            Text(widgetLinking: text)
                .font(WidgetFont.label)
                .foregroundStyle(tone == .info ? Theme.info : Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone == .unverified ? Theme.canvas : tone.tint, in: RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous))
        .overlay {
            if tone.isDashed {
                RoundedRectangle(cornerRadius: WidgetDensity.wellRadius, style: .continuous)
                    .strokeBorder(Theme.primaryText.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// `Parts.cardFooter`: where the data came from and when, and Refresh when the agent can.
struct WidgetFooter: View {
    let payload: WidgetPayload
    let context: WidgetContext

    var body: some View {
        let source = payload.envelope.source
        let time = WidgetFormatter().time(payload.envelope.asOf)
        if source != nil || payload.envelope.refresh?.mode == .agent {
            HStack(spacing: 5) {
                if let source {
                    // The source's own glyph (airplane, heart.fill…) when it names one the app
                    // knows, else the link glyph (`docs/widgets.md` §9).
                    Image(systemName: WidgetSymbols.resolve(source.symbol) ?? "link")
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                    // Where in the source when the producer says ("invoices/0042.pdf", "listed 9 days
                    // ago"), else when (`Parts.cardFooter`).
                    Text([source.name, source.detail ?? time].compactMap { $0 }.joined(separator: " · "))
                        .font(WidgetFont.caption)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if payload.envelope.refresh?.mode == .agent, context.canAnswer {
                    Button {
                        context.answer(.plain(payload, "refresh"))
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Refresh"))
                }
            }
            .foregroundStyle(Theme.tertiaryText)
            .accessibilityElement(children: .contain)
        }
    }
}

/// What happened to the widget's request (`Parts.resolutionLine`), or where it stands: queued,
/// waiting, answered on another device, no answer yet, not sent, expired, for someone else.
struct WidgetStatusLine: View {
    let context: WidgetContext

    var body: some View {
        switch context.interaction {
        case .resolved:
            if let resolution = context.payload.envelope.resolution { resolutionLine(resolution) }
        case .sending(_, true):
            note("clock", String(localized: "Queued · sends after the current turn"))
        case .waiting(_, false, let device):
            note("checkmark.circle", device.map { String(localized: "Answered on \($0) · waiting") } ?? String(localized: "Answered · waiting"))
        case .noAnswer(let answer):
            HStack(spacing: 6) {
                note("exclamationmark.circle", String(localized: "No answer from \(producer) yet"))
                Spacer(minLength: 4)
                Button("Try Again") { context.host?.resend(answer.text) }
                    .font(WidgetFont.label.weight(.semibold))
                    .underline()
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.primaryText)
                    .frame(minHeight: 32)
            }
        case .notSent:
            // Why it stayed here, and Try Again with the same answer (`docs/errors.md` §13.3).
            let unsent = context.host?.store.unsent[context.payload.id]
            HStack(spacing: 6) {
                note("exclamationmark.circle", unsent?.line ?? String(localized: "Not sent"))
                Spacer(minLength: 4)
                if let unsent {
                    Button("Try Again") { context.answer(unsent.answer) }
                        .font(WidgetFont.label.weight(.semibold))
                        .underline()
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.primaryText)
                        .frame(minHeight: 32)
                }
            }
        case .expired:
            let time = WidgetFormatter().time(context.payload.envelope.expiresAt ?? "") ?? ""
            note("hourglass", String(localized: "Expired at \(time) · nothing happened"))
        case .readOnly(let name):
            note("person", String(localized: "For \(name)"))
        case .superseded:
            note("arrow.down", String(localized: "Updated · the newer one is below"))
        case .open, .notAnswered, .sending(_, false), .waiting(_, true, _):
            EmptyView()
        }
    }

    private var producer: String {
        context.payload.envelope.producer?.name ?? String(localized: "Hermes")
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(widgetLinking: text)
                .font(WidgetFont.label)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.secondaryText)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func resolutionLine(_ resolution: WidgetResolution) -> some View {
        let look = Self.look(resolution.state)
        let time = WidgetFormatter().time(resolution.at)
        let canUndo = resolution.undo.map { WidgetClock.date($0.until).map { $0 > context.now } ?? false } ?? false
        HStack(spacing: 6) {
            Image(systemName: look.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(look.color)
                .accessibilityHidden(true)
            Text(resolution.message ?? look.word)
                .font(WidgetFont.label.weight(.medium))
                .foregroundStyle(resolution.state == .failed ? Theme.danger : Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if resolution.state == .failed, context.host != nil {
                Button("Retry") { context.answer(.plain(context.payload, "retry")) }
                    .font(WidgetFont.label.weight(.semibold))
                    .underline()
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.primaryText)
                    .frame(minHeight: 32)
            } else if canUndo, let undo = resolution.undo, context.host != nil {
                Button("Undo") { context.answer(.plain(context.payload, undo.action)) }
                    .font(WidgetFont.label.weight(.semibold))
                    .underline()
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.primaryText)
                    .frame(minHeight: 32)
            }
            // Who answered and when (contract §6.4): "Mac · 10:16".
            let meta = [resolution.by, time].compactMap { $0 }.filter { !$0.isEmpty }
            if !meta.isEmpty {
                Text(meta.joined(separator: " · "))
                    .font(WidgetFont.caption.monospacedDigit())
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }

    static func look(_ state: WidgetResolution.State) -> (symbol: String, color: Color, word: String) {
        switch state {
        case .done: ("checkmark.circle.fill", Theme.success, String(localized: "Done"))
        case .failed: ("xmark.octagon.fill", Theme.danger, String(localized: "Failed"))
        case .rejected: ("xmark.circle", Theme.secondaryText, String(localized: "Rejected · nothing happened"))
        case .cancelled: ("minus.circle", Theme.secondaryText, String(localized: "Cancelled"))
        case .expired: ("hourglass", Theme.secondaryText, String(localized: "Expired · nothing happened"))
        case .elsewhere: ("checkmark.circle", Theme.secondaryText, String(localized: "Answered elsewhere"))
        }
    }
}

/// `Parts.actionRow`: at most two buttons, the secondary left and the one primary right; more go
/// in "…". Off once the request is resolved, expired or answered.
struct WidgetActionRow: View {
    let context: WidgetContext

    var body: some View {
        let actions = context.payload.envelope.actions ?? []
        if !actions.isEmpty, showsActions {
            let primary = actions.first { $0.style == .primary }
            let rest = actions.filter { $0.id != primary?.id }
            let secondary = rest.first
            let overflow = Array(rest.dropFirst())
            HStack(spacing: 8) {
                if let secondary { button(secondary) }
                if let primary { button(primary) }
                if !overflow.isEmpty {
                    Menu {
                        ForEach(overflow, id: \.id) { action in
                            Button(action.label, role: action.style == .destructive ? .destructive : nil) { tap(action) }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                            .frame(width: 44, height: 44)
                            .background(Theme.controlFill, in: Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "More Actions"))
                    .disabled(!context.canAnswer)
                }
            }
        }
    }

    private var showsActions: Bool {
        switch context.interaction {
        case .resolved, .expired, .superseded, .readOnly: false
        default: true
        }
    }

    @State private var confirming: WidgetAction?

    private func button(_ action: WidgetAction) -> some View {
        let role: WidgetActionButtonStyle.Role = action.style == .primary ? .primary : action.style == .destructive ? .destructive : .secondary
        return Button(action.label) { tap(action) }
            .buttonStyle(WidgetActionButtonStyle(role: role, isPending: context.pendingAction == action.id))
            .disabled(!context.canAnswer)
            .confirmationDialog(action.confirm?.title ?? action.label, isPresented: Binding(
                get: { confirming?.id == action.id }, set: { if !$0 { confirming = nil } }
            ), titleVisibility: .visible) {
                Button(action.label, role: .destructive) { context.perform(action) }
            } message: {
                if let message = action.confirm?.message { Text(message) }
            }
    }

    private func tap(_ action: WidgetAction) {
        if action.confirm != nil {
            confirming = action
        } else {
            context.perform(action)
        }
    }
}

// MARK: - States

/// `Parts.cardLoading`: the directive's `alt` as the title over the primitive's skeleton.
struct WidgetLoadingCard: View {
    let title: String?
    let kind: WidgetSkeletonKind

    @Environment(\.widgetDensity) private var density

    var body: some View {
        VStack(alignment: .leading, spacing: density.gap) {
            HStack(spacing: 8) {
                Image(systemName: "square.dashed")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
                Text(title ?? String(localized: "Loading widget"))
                    .font(WidgetFont.title)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            WidgetSkeleton(kind: kind)
        }
        .padding(.top, density.padTop)
        .padding(.horizontal, density.pad)
        .padding(.bottom, density.pad)
        .frame(maxWidth: WidgetDensity.maxWidth, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: density.radius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Loading: \(title ?? "")"))
        .modifier(VoiceOverLandingTarget())
    }
}

/// `Parts.skeleton*`: grey blocks in the primitive's shape, with a slow shimmer (none with Reduce
/// Motion).
struct WidgetSkeleton: View {
    let kind: WidgetSkeletonKind

    var body: some View {
        Group {
            // The blocks fade towards what's right behind them; the code well stays still under
            // its lines, as the card does under the others.
            if kind == .code {
                blocks.modifier(SkeletonShimmer(towards: Theme.canvas)).widgetWell()
            } else {
                blocks.modifier(SkeletonShimmer(towards: Theme.surface))
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var blocks: some View {
        switch kind {
        case .value:
            VStack(alignment: .leading, spacing: 8) {
                block(width: 110, height: 10)
                block(width: 150, height: 26)
                block(width: 80, height: 10)
            }
        case .rows:
            VStack(alignment: .leading, spacing: 12) {
                ForEach(0..<3, id: \.self) { index in
                    HStack(spacing: 10) {
                        block(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 6) {
                            block(width: [180, 140, 160][index], height: 9)
                            block(width: 90, height: 8)
                        }
                    }
                }
            }
        case .chart:
            VStack(alignment: .leading, spacing: 8) {
                block(width: 90, height: 18)
                block(width: nil, height: 90)
            }
        case .media:
            VStack(alignment: .leading, spacing: 8) {
                block(width: nil, height: 140)
                block(width: 160, height: 9)
            }
        case .grid:
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<4, id: \.self) { _ in
                    GridRow {
                        ForEach(0..<7, id: \.self) { _ in block(width: nil, height: 14) }
                    }
                }
            }
        case .code:
            VStack(alignment: .leading, spacing: 7) {
                ForEach([0.85, 0.6, 0.9, 0.5, 0.7], id: \.self) { fraction in
                    GeometryReader { proxy in block(width: proxy.size.width * fraction, height: 8) }
                        .frame(height: 8)
                }
            }
        }
    }

    private func block(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Theme.controlFill)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

/// The skeleton's slow shimmer (1.4 s): the blocks fade halfway towards what's right behind them,
/// the card's surface or the code well, and back. Towards the canvas, black in dark, blocks on a
/// card sank below it. Its moving part exists only while the loop runs, so it stops when the card
/// goes or can't be seen (`DecorativeLoop`).
private struct SkeletonShimmer: ViewModifier {
    let towards: Color

    func body(content: Content) -> some View {
        DecorativeLoop { runs in
            content.overlay {
                if runs { SkeletonGlow(towards: towards).mask(content) }
            }
        }
    }
}

private struct SkeletonGlow: View {
    let towards: Color

    var body: some View {
        PulseFillLayer(color: towards, maxOpacity: 0.5, duration: 0.7)
    }
}

/// The directive's id has no payload on this device (`Parts.cardError`).
/// `widget.missing` (`docs/errors.md` §13.3): the directive's `alt`, why it couldn't load (the
/// chat didn't read, or answered without it) and what to do.
struct WidgetMissingCard: View {
    let alt: String?
    var problem: Problem?
    let retry: () -> Void

    @Environment(\.widgetDensity) private var density

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityHidden(true)
                Text(problem?.headline ?? String(localized: "Couldn't load this widget"))
                    .font(WidgetFont.title)
            }
            .foregroundStyle(Theme.primaryText)
            Text([alt, problem?.cause ?? String(localized: "Not available on this device")].compactMap { $0 }.joined(separator: " · "))
                .font(WidgetFont.label)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let fix = problem?.fix, !fix.isEmpty {
                Text(fix.joined(separator: " "))
                    .font(WidgetFont.label)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Try Again", action: retry)
                .buttonStyle(WidgetActionButtonStyle(fillsWidth: false))
                .modifier(VoiceOverLandingTarget())
        }
        .padding(.top, density.padTop)
        .padding(.horizontal, density.pad)
        .padding(.bottom, density.pad)
        .frame(maxWidth: WidgetDensity.maxWidth, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: density.radius, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// A widget the app shows as text (`Parts.fallbackText`): its `fallback_text` as reply prose with
/// a quiet "Shown as text", and why in the menu.
struct WidgetFallbackView: View {
    let fallback: WidgetFallback

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownView(text: fallback.text ?? fallback.title ?? String(localized: "A widget this app can't show."))
                .environment(\.voiceOverLandingEnds, false)
            // Its last element, where VoiceOver lands when it ends a reply (`WidgetSlot`). A kind
            // this app doesn't draw says so where it's seen, with how to update
            // (`docs/errors.md` §13.3 `widget.unknownType`).
            if let update {
                VStack(alignment: .leading, spacing: 2) {
                    Label(update.headline, systemImage: "info.circle")
                    Text(update.fix.joined(separator: " "))
                }
                .font(WidgetFont.caption)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .modifier(VoiceOverLandingTarget())
            } else {
                Label("Shown as text", systemImage: "info.circle")
                    .font(WidgetFont.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .modifier(VoiceOverLandingTarget())
            }
        }
        .contextMenu {
            Button("Copy as Text", systemImage: "doc.on.doc") { Pasteboard.copy(fallback.text ?? "") }
            Section(reason) {}
        }
    }

    private var update: Problem? {
        switch fallback.reason {
        case .unknownType, .newerVersion: .widgetUnknownType
        case .invalid: nil
        }
    }

    private var reason: String {
        switch fallback.reason {
        case .unknownType, .newerVersion: Problem.widgetUnknownType.cause ?? ""
        case .invalid(let why): String(localized: "Shown as text: \(why)")
        }
    }
}

/// One line for a widget folded away (`Parts.cardFolded`, `cardFoldedUnanswered`).
struct WidgetFoldedCard: View {
    let payload: WidgetPayload
    let reason: String
    let open: () -> Void

    @Environment(\.widgetDensity) private var density

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                WidgetGlyph(name: payload.envelope.icon, fallback: payload.type.defaultSymbol, size: 12, color: Theme.secondaryText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(payload.title)
                        .font(WidgetFont.title)
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                    Text(reason)
                        .font(WidgetFont.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, density.pad)
            .frame(minHeight: 48)
            .frame(maxWidth: WidgetDensity.maxWidth, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: density.radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: density.radius, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("\(payload.title), \(reason)")
        .accessibilityHint(String(localized: "Shows the widget"))
    }
}

/// Where This Came From: the source, when the data is from, who made it, its id and revision.
struct WidgetSourceSheet: View {
    let payload: WidgetPayload

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let source = payload.envelope.source {
                    Section("Source") {
                        LabeledContent("Name", value: source.name)
                        if let kind = source.kind { LabeledContent("Kind", value: kind.rawValue.capitalized) }
                        if let detail = source.detail { LabeledContent("Detail", value: detail) }
                        if let url = source.url { LabeledContent("Address", value: url).textSelection(.enabled) }
                    }
                }
                Section("This widget") {
                    LabeledContent("Data from", value: WidgetFormatter().dateTime(payload.envelope.asOf) ?? payload.envelope.asOf)
                    if let producer = payload.envelope.producer { LabeledContent("Made by", value: producer.name) }
                    LabeledContent("Kind", value: payload.type.rawValue)
                    LabeledContent("ID", value: payload.id).textSelection(.enabled)
                    LabeledContent("Revision", value: String(payload.rev))
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Where This Came From")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 380)
        #else
        .presentationDetents([.medium])
        #endif
    }
}

/// Why an answer that needed Face ID wasn't sent (`docs/widgets.md` §6).
private struct WidgetAuthAlert: ViewModifier {
    let id: String

    @Environment(\.widgetHost) private var host

    func body(content: Content) -> some View {
        let problem = host?.store.authProblem[id]
        content.alert(problem?.problem.headline ?? String(localized: "Not sent"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { host?.store.authProblem[id] = nil } })) {
            if problem?.opensSettings == true {
                Button("Open Settings") { DeviceSetup.openSettings(.app) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem?.message ?? "")
        }
    }
}

/// A private widget is blurred while the app isn't in front, so the app switcher's picture of it
/// shows nothing (contract §9). Non-private widgets skip `.blur` and `scenePhase` observation;
/// private widgets keep a single stable branch across phase changes so in-progress edits survive.
struct PrivateWidgetCover: ViewModifier {
    let isPrivate: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        #if os(iOS)
        if isPrivate {
            content.modifier(ActivePrivateWidgetCover(radius: radius))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
private struct ActivePrivateWidgetCover: ViewModifier {
    let radius: CGFloat

    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let covered = phase != .active
        content
            .blur(radius: covered ? 24 : 0, opaque: false)
            .overlay {
                if covered {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Theme.surface.opacity(0.7))
                        .overlay {
                            Label("Private", systemImage: "lock.fill")
                                .font(WidgetFont.caption.weight(.semibold))
                                .foregroundStyle(Theme.secondaryText)
                        }
                }
            }
    }
}
#endif

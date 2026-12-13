import HermesKit
import SwiftUI

// How a feature that needs something configured says so (`docs/setup.md` §2,
// `docs/design-to-swiftui.md` §8): its state, the fix the app can make, the steps to take
// elsewhere and what still works, drawn the same way for every feature. Each view takes a
// `SetupStatus` from the feature's producer; the actions stay with the feature.

/// "Ready", "Partly set up", "Not set up", "Checking…", "Can't check": always a word and a
/// symbol (`docs/setup.md` §2), so the state never rests on colour alone. VoiceOver reads the word.
struct SetupStateLabel: View {
    let state: SetupStatus.State

    var body: some View {
        HStack(spacing: 5) {
            if let symbol = state.symbol {
                Image(systemName: symbol)
                    .foregroundStyle(color)
                    .imageScale(.medium)
                    .accessibilityHidden(true)
            } else {
                Spinner()
            }
            Text(state.word)
                .foregroundStyle(Theme.secondaryText)
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spokenWord)
    }

    private var color: Color {
        switch state {
        case .ready: Theme.success
        case .limited, .notRunning: Theme.warning
        case .notSetUp, .starting: Theme.secondaryText
        case .unknown, .checking: Theme.tertiaryText
        }
    }
}

/// The steps to set a feature up elsewhere, numbered when there's more than one, each with its
/// command to copy.
struct SetupSteps: View {
    let steps: [SetupStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if steps.count > 1 {
                        Text("\(index + 1).")
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(step.text)
                            .foregroundStyle(Theme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        if let command = step.command {
                            SetupCommand(command: command)
                        }
                    }
                }
            }
        }
        .font(.subheadline)
    }
}

extension EnvironmentValues {
    /// What a command's box is filled with: the surface, or the canvas inside a card that is
    /// itself the surface (`GatewayJobCard`), so the box doesn't vanish into it.
    @Entry var setupInsetFill: Color = Theme.surface
}

/// A command or config line, monospaced and selectable, with a Copy button.
struct SetupCommand: View {
    let command: String
    @Environment(\.setupInsetFill) private var fill
    @State private var copied = false

    var body: some View {
        HStack(spacing: 4) {
            Text(command)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Theme.primaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.leading, 12)
            Button {
                Pasteboard.copy(command)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(copied ? Theme.success : Theme.secondaryText)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copied ? Text("Copied") : Text("Copy"))
            .accessibilityHint(Text(command))
            .help("Copy")
        }
        .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// Check Again: asks once more, with a spinner while it does.
struct SetupCheckButton: View {
    let check: () async -> Void
    var style = Style.row
    /// Shares a row of equal-width capsules.
    var fillsWidth = false
    @State private var isChecking = false

    enum Style {
        /// A Form row.
        case row
        /// A capsule, in cards and full-area messages.
        case card
        /// An ink capsule, where Check Again is the card's main action (`BotModeWarningCard`).
        case ink
    }

    var body: some View {
        let button = Button {
            Task {
                isChecking = true
                await check()
                isChecking = false
            }
        } label: {
            if style == .row {
                // A Label, so its glyph lines up with Learn More's.
                Label {
                    Text(isChecking ? "Checking…" : "Check Again")
                } icon: {
                    if isChecking { Spinner() } else { Image(systemName: "arrow.clockwise") }
                }
            } else {
                HStack(spacing: 6) {
                    if isChecking { Spinner() }
                    Text(isChecking ? "Checking…" : "Check Again")
                }
                .frame(maxWidth: fillsWidth ? .infinity : nil)
            }
        }
        .disabled(isChecking)
        switch style {
        case .row: button
        case .card: button.cardButton()
        case .ink: button.inkFilledButton()
        }
    }
}

/// Learn More: Hermes Agent's page about the feature.
struct SetupDocsLink: View {
    let url: URL

    var body: some View {
        if WebLink.isWeb(url) {
            Link(destination: url) {
                Label("Learn More", systemImage: "book")
            }
        }
    }
}

// MARK: - Restart warning

extension View {
    /// Asks before a restart stops running replies (`alertRestartRunning`,
    /// `macAlertRestartRunning`): Cancel, and Restart as the destructive choice, which Return
    /// picks on the Mac. VoiceOver reads the title, then the message.
    func restartWarning(_ pending: Binding<PendingRestart?>) -> some View {
        alert(
            pending.wrappedValue?.warning.title ?? "",
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
            presenting: pending.wrappedValue
        ) { restart in
            Button("Cancel", role: .cancel) {}
            Button("Restart", role: .destructive) { Task { await restart.perform() } }
                .keyboardShortcut(.defaultAction)
        } message: { restart in
            Text(restart.warning.message)
        }
    }
}

// MARK: - In a Form

/// A fix that asks first (it restarts Hermes, or changes how the dashboard runs). The dialog
/// hangs off the fix button itself, so on iPad and the Mac it points at the button.
struct SetupConfirmation {
    var title: String
    var message: String
    var action: String
}

/// A feature's setup as a Form section (Settings pages): the state and what it means, what still
/// works, the fix, the steps, Check Again and Learn More. A ready feature is one row.
struct SetupSection<Controls: View>: View {
    let status: SetupStatus
    var showsTitle = true
    var check: (() async -> Void)?
    var fix: (() -> Void)?
    var confirm: SetupConfirmation?
    @ViewBuilder var controls: Controls
    @State private var confirming = false

    init(
        _ status: SetupStatus,
        showsTitle: Bool = true,
        check: (() async -> Void)? = nil,
        fix: (() -> Void)? = nil,
        confirm: SetupConfirmation? = nil,
        @ViewBuilder controls: () -> Controls
    ) {
        self.status = status
        self.showsTitle = showsTitle
        self.check = check
        self.fix = fix
        self.confirm = confirm
        self.controls = controls()
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                SetupStateLabel(state: status.state)
                if let detail = status.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Theme.primaryText)
                }
                if let fallback = status.fallback {
                    Text(fallback)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)

            if status.state != .checking {
                controls
                if let title = status.fix?.title, let fix {
                    Button(title) {
                        if confirm == nil { fix() } else { confirming = true }
                    }
                    .confirmationDialog(confirm?.title ?? "", isPresented: $confirming, titleVisibility: .visible) {
                        Button(confirm?.action ?? title, action: fix)
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(confirm?.message ?? "")
                    }
                }
            }
            if status.showsSteps {
                SetupSteps(steps: status.steps)
                    .padding(.vertical, 4)
            }
            if status.state != .ready, let check {
                SetupCheckButton(check: check)
            }
            if status.showsDocs, let docs = status.docs {
                SetupDocsLink(url: docs)
            }
        } header: {
            if showsTitle { Text(status.title) }
        }
    }
}

extension SetupSection where Controls == EmptyView {
    init(_ status: SetupStatus, showsTitle: Bool = true, check: (() async -> Void)? = nil, fix: (() -> Void)? = nil,
         confirm: SetupConfirmation? = nil) {
        self.init(status, showsTitle: showsTitle, check: check, fix: fix, confirm: confirm) { EmptyView() }
    }
}

/// A feature's own setup page, for `SetupRow`s whose feature has no page of its own.
struct FeatureSetupPage: View {
    let status: SetupStatus
    var check: (() async -> Void)?
    var fix: (() -> Void)?

    var body: some View {
        Form {
            SetupSection(status, showsTitle: false, check: check, fix: fix)
        }
        .formStyle(.grouped)
        .navigationTitle(status.title)
    }
}

/// A Settings row for a feature: its name, what its state means and the state, opening its page
/// (`docs/setup.md` §3). Its fix, where it offers one, is a button on the Mac's row and
/// VoiceOver's action on iPhone and iPad, whose rows keep to the name, the line and the state.
struct SetupRow<Destination: View>: View {
    let status: SetupStatus
    let symbol: String
    var fix: (() -> Void)?
    var confirm: SetupConfirmation?
    /// Opens the page on the Mac, where a button can't sit inside a NavigationLink's label.
    var open: () -> Void
    @ViewBuilder var destination: Destination
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirming = false

    init(
        _ status: SetupStatus,
        symbol: String,
        fix: (() -> Void)? = nil,
        confirm: SetupConfirmation? = nil,
        open: @escaping () -> Void,
        @ViewBuilder destination: () -> Destination
    ) {
        self.status = status
        self.symbol = symbol
        self.fix = status.offersFix ? fix : nil
        self.confirm = confirm
        self.open = open
        self.destination = destination()
    }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 12) {
                    content
                    Spacer(minLength: 8)
                    if !typeSize.isAccessibilitySize {
                        SetupStateLabel(state: status.state)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(status.spokenLabel)
            .accessibilityAddTraits(.isLink)
            if let fix, let title = status.fix?.title {
                fixButton(title, fix)
                    .controlSize(.small)
            }
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
        }
        #else
        let link = NavigationLink {
            destination
        } label: {
            HStack(spacing: 12) {
                content
                Spacer(minLength: 8)
                if !typeSize.isAccessibilitySize {
                    SetupStateLabel(state: status.state)
                }
            }
        }
        .accessibilityLabel(status.spokenLabel)
        if let fix, let title = status.fix?.title {
            link
                .accessibilityAction(named: Text(title)) {
                    if confirm == nil { fix() } else { confirming = true }
                }
                .confirmationDialog(confirm?.title ?? "", isPresented: $confirming, titleVisibility: .visible) {
                    Button(confirm?.action ?? title, action: fix)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(confirm?.message ?? "")
                }
        } else {
            link
        }
        #endif
    }

    private var content: some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: symbol, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title)
                    .foregroundStyle(Theme.primaryText)
                if let line = status.line {
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
                // Large text: the state under the name, so neither is squeezed.
                if typeSize.isAccessibilitySize {
                    SetupStateLabel(state: status.state)
                }
            }
        }
    }

    /// The fix as the row's capsule. A fix that asks first hangs its dialog off the button.
    private func fixButton(_ title: String, _ fix: @escaping () -> Void) -> some View {
        Button(title) {
            if confirm == nil { fix() } else { confirming = true }
        }
        .cardButton()
        .confirmationDialog(confirm?.title ?? "", isPresented: $confirming, titleVisibility: .visible) {
            Button(confirm?.action ?? title, action: fix)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirm?.message ?? "")
        }
    }
}

// MARK: - Outside a Form

/// A feature's setup as a card, on pages that aren't Forms (the top of a page, a panel, the
/// Inspector): the same parts as `SetupSection`, with the fix as the card's one ink button.
struct SetupCard<Controls: View>: View {
    let status: SetupStatus
    var check: (() async -> Void)?
    var fix: (() -> Void)?
    @ViewBuilder var controls: Controls

    init(
        _ status: SetupStatus,
        check: (() async -> Void)? = nil,
        fix: (() -> Void)? = nil,
        @ViewBuilder controls: () -> Controls
    ) {
        self.status = status
        self.check = check
        self.fix = fix
        self.controls = controls()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(status.title)
                        .font(.headline)
                        .foregroundStyle(Theme.primaryText)
                    Spacer(minLength: 8)
                    SetupStateLabel(state: status.state)
                }
                if let detail = status.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Theme.primaryText)
                }
                if let fallback = status.fallback {
                    Text(fallback)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)

            if status.state != .checking {
                controls
            }
            if status.showsSteps {
                SetupSteps(steps: status.steps)
            }
            SetupActions(status: status, check: check, fix: fix)
        }
        .padding(16)
        .surface(radius: Theme.Radius.card)
    }
}

extension SetupCard where Controls == EmptyView {
    init(_ status: SetupStatus, check: (() async -> Void)? = nil, fix: (() -> Void)? = nil) {
        self.init(status, check: check, fix: fix) { EmptyView() }
    }
}

/// Why Bot Mode can't sign in at its address (`docs/setup.md` §4.1): a warm card with what
/// answered there, what to do on the computer running Hermes, and Check Again. A Form row in
/// Settings → Setup and inside Edit Gateway's Bots section.
struct BotModeWarningCard: View {
    let problem: BotModeWarning
    /// A tinted block inside a section (Edit Gateway), rather than a whole tinted row (Setup).
    var inset = false
    var check: (() async -> Void)?
    var fix: (() -> Void)?

    private var checkStyle: SetupCheckButton.Style {
        #if os(macOS)
        inset ? .card : .ink
        #else
        .ink
        #endif
    }

    private var steps: AttributedString? {
        problem.steps.flatMap {
            try? AttributedString(markdown: $0, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Not set up", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                Text(problem.title)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                Text(problem.body)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                if let steps {
                    Text(steps)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                }
                Label(problem.source, systemImage: "server.rack")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)

            if fix != nil || check != nil {
                HStack(spacing: 8) {
                    let paired = fix != nil && problem.fix != nil && check != nil
                    if let fix, let title = problem.fix?.title {
                        Button(action: fix) {
                            Text(title).frame(maxWidth: paired ? .infinity : nil)
                        }
                        .cardButton()
                    }
                    if let check {
                        SetupCheckButton(check: check, style: checkStyle, fillsWidth: paired)
                    }
                }
            }
        }
        .padding(inset ? 16 : 0)
        .background {
            if inset {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.warningTint)
            }
        }
        .padding(.vertical, 6)
    }
}

/// A full-area message for a panel or page whose feature isn't set up (the Board without Bot
/// Mode, Learned without the curator): `StateMessage`'s layout with the steps and actions.
struct SetupMessage: View {
    let status: SetupStatus
    let symbol: String
    /// The title, when the feature's name alone doesn't say it ("The Board needs Bot Mode").
    var headline: String?
    var check: (() async -> Void)?
    var fix: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.tertiaryText)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
                Text(headline ?? status.title)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let detail = status.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                }
                if let fallback = status.fallback {
                    Text(fallback)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                }
                if status.showsSteps {
                    SetupSteps(steps: status.steps)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .surface(radius: Theme.Radius.card)
                        .padding(.top, 4)
                }
                SetupActions(status: status, check: check, fix: fix, centred: true)
                    .padding(.top, 6)
            }
            .frame(maxWidth: 440)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
    }
}

/// A card's or message's buttons: the fix in ink, Check Again beside it, Learn More last.
private struct SetupActions: View {
    let status: SetupStatus
    var check: (() async -> Void)?
    var fix: (() -> Void)?
    var centred = false

    private var fixTitle: String? {
        guard status.state != .checking, fix != nil else { return nil }
        return status.fix?.title
    }

    private var showsCheck: Bool { status.state != .ready && check != nil }
    private var docs: URL? { status.showsDocs ? status.docs : nil }

    var body: some View {
        if fixTitle != nil || showsCheck || docs != nil {
            VStack(alignment: centred ? .center : .leading, spacing: 10) {
                if fixTitle != nil || showsCheck {
                    HStack(spacing: 10) {
                        if showsCheck, let check {
                            SetupCheckButton(check: check, style: .card)
                        }
                        if let fixTitle, let fix {
                            Button(fixTitle, action: fix)
                                .inkFilledButton()
                        }
                    }
                }
                if let docs {
                    SetupDocsLink(url: docs)
                        .font(.subheadline)
                }
            }
            .frame(maxWidth: centred ? nil : .infinity, alignment: .leading)
        }
    }
}

/// One line where a feature runs on its fallback or can't run (the Talk screen, the Listen
/// player): what's happening and why, with a button to its setup.
struct SetupNote: View {
    let status: SetupStatus
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: status.state == .limited ? "info.circle" : "exclamationmark.circle")
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(actionTitle ?? String(localized: "Set Up…"), action: action)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.link)
                    .fontWeight(.medium)
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        status.state == .limited ? (status.fallback ?? status.detail ?? status.title) : (status.detail ?? status.title)
    }
}

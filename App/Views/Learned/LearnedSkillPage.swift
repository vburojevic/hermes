import HermesKit
import SwiftUI

/// A learned skill (`learnedSkill`): where it came from and its use, Keep As Is, what it's
/// connected to, its SKILL.md, and a bottom glass bar with Archive and Use in a Chat.
struct LearnedSkillPage: View {
    let model: LearnedModel
    let skillID: String

    @State private var text: String?
    @State private var confirmsArchive = false
    @State private var editing = false
    /// A save the gateway refused after the editor closed: the text typed and why.
    @State private var refusedEdit: (draft: String, error: String)?
    @State private var openedMemory: LearningNode?
    @State private var copied = false
    /// A related skill opened from here, pushed by item like every Learned page (`LearnedPage`).
    @State private var pushed: LearnedRoute?
    /// iPad: the SKILL.md in the Inspector's File tab, in a sheet.
    @State private var inspectorTarget: LearnedModel.InspectorTarget?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dynamicTypeSize) private var typeSize

    /// At the accessibility sizes labels sit above their values and the bottom buttons stack,
    /// so nothing is cut off (`learnedSkillAx5`).
    private var stacks: Bool { typeSize.isAccessibilitySize }

    private var skill: LearningNode? { model.node(skillID) }

    var body: some View {
        Group {
            if let skill {
                content(skill)
            } else if model.isLoading {
                SkeletonRows()
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                StateMessage(symbol: "archivebox", title: String(localized: "\(skillID) isn't here anymore"),
                             message: String(localized: "It may have been archived or merged. Tidying can restore it."))
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle(skill?.label ?? skillID)
        #if os(iOS)
        .toolbarTitleDisplayMode(.large)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Edit", systemImage: "pencil") { edit() }
                        .disabled(text == nil)
                    Button(copied ? "Copied" : "Copy", systemImage: "doc.on.doc") {
                        if let text { Pasteboard.copy(text); copied = true }
                    }
                    .disabled(text == nil)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .task(id: skillID) {
            if model.graph == nil { await model.load() }
            if let skill { text = await model.text(of: skill) }
            #if DEBUG
            // `-HERMES_LEARNED_EDIT YES` with `-HERMES_LEARNED skill:<id>` runs Edit (screenshots).
            if text != nil, UserDefaults.standard.bool(forKey: "HERMES_LEARNED_EDIT") { edit() }
            #endif
        }
        .sheet(isPresented: $editing) {
            if let skill {
                LearnedSkillEditor(model: model, skill: skill, text: $text, refused: refusedEdit) { draft, error in
                    refusedEdit = (draft, error)
                    editing = true
                }
            }
        }
        .navigationDestination(item: $pushed) { route in
            LearnedPage.page(for: route, model: model)
        }
        .sheet(item: $openedMemory) { memory in
            LearnedMemorySheet(model: model, memory: memory)
        }
        .sheet(item: $inspectorTarget, onDismiss: {
            // What was saved there is the skill's text now.
            Task { if let skill { text = await model.text(of: skill) } }
        }) { target in
            NavigationStack {
                InspectorPanel(inspector: target.conversation.inspector, conversation: target.conversation, workspace: model.workspace,
                               style: .window, onlyTab: target.tabID)
                    .navigationTitle("SKILL.md")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { inspectorTarget = nil }
                        }
                    }
            }
        }
        .modifier(LearnedMessages(model: model))
        // Outside the messages, so a notice sits above the bar rather than over it.
        .safeAreaBar(edge: .bottom) {
            if let skill { bottomBar(skill) }
        }
    }

    private func content(_ skill: LearningNode) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LearnedMacTitle(title: skill.label)
                facts(skill)
                keepAsIs(skill)
                let connections = model.connections(of: skill.id)
                if !connections.isEmpty {
                    LearnedSectionTitle(title: String(localized: "Connected"))
                    LearnedCard {
                        ForEach(connections) { other in
                            connectionRow(other)
                        }
                    }
                }
                LearnedSectionTitle(title: "SKILL.md")
                skillText
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 110)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Facts

    private func facts(_ skill: LearningNode) -> some View {
        LearnedCard {
            fact(String(localized: "Made by"), madeBy(skill))
            fact(String(localized: "Used"), used(skill))
            fact(String(localized: "Category"), LearningMapView.categoryName(skill.category))
            if skill.state != .active {
                fact(String(localized: "State"), skill.state == .stale ? String(localized: "Stale") : String(localized: "Archived"))
            }
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(title).foregroundStyle(Theme.primaryText)
            if !stacks { Spacer(minLength: 0) }
            Text(value)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(stacks ? .leading : .trailing)
        }
        .font(.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, stacks ? 12 : 0)
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }

    /// "Hermes, Sep 18" / "You with /learn, Sep 18". The gateway doesn't keep the chat a skill
    /// was written in, so the date stands in.
    private func madeBy(_ skill: LearningNode) -> String {
        let who = switch skill.createdBy {
        case "agent": String(localized: "Hermes")
        case "learn": String(localized: "You, with /learn")
        default: String(localized: "Used by Hermes")
        }
        guard let date = skill.learnedAt else { return who }
        return "\(who), \(date.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func used(_ skill: LearningNode) -> String {
        let times = skill.useCount == 0 ? String(localized: "Not yet") : (skill.useCount == 1 ? String(localized: "Once") : String(localized: "\(skill.useCount) times"))
        guard skill.useCount > 0, let date = skill.date else { return times }
        return "\(times) · \(Formatting.relativePhrase(date))"
    }

    // MARK: Keep As Is

    private func keepAsIs(_ skill: LearningNode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep As Is").font(.body).foregroundStyle(Theme.primaryText)
                    Text("Tidying won't merge, change or archive it")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Keep As Is", isOn: Binding(
                    get: { model.isPinned(skill) },
                    set: { pinned in Task { await model.setPinned(skill, pinned) } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!model.isOnline)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, stacks ? 12 : 0)
            .frame(minHeight: 60)
            .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            Text("Pinned skills are left alone when Hermes tidies up.")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 16)
        }
    }

    // MARK: Connections

    @ViewBuilder
    private func connectionRow(_ other: LearningNode) -> some View {
        if other.isSkill {
            Button { pushed = .skill(other.id) } label: {
                LearnedSkillRow(skill: other, subtitle: other.useCount == 1 ? String(localized: "Related skill · used once") : String(localized: "Related skill · used \(other.useCount) times"))
            }
            .buttonStyle(.plain)
            .learnedSkillActions(model: model, skill: other) { pushed = .skill(other.id) }
        } else {
            Button {
                openedMemory = other
            } label: {
                HStack(spacing: 12) {
                    LearnedGlyph(symbol: "brain")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(other.label)
                            .font(.body)
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(2)
                        Text(other.memorySource == "profile" ? String(localized: "Memory · About you") : String(localized: "Memory · Hermes's notes"))
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: SKILL.md

    @ViewBuilder
    private var skillText: some View {
        if let text {
            Text(String(text.prefix(1600)))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(14)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .onTapGesture { edit() }
                .accessibilityAction(named: Text("Edit")) { edit() }
        } else {
            SkeletonRows(count: 3, twoLines: false)
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 90)
                .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    /// Edit: the Inspector's File tab on iPad and the Mac (its own window on the Mac); a code
    /// editor sheet on iPhone.
    private func edit() {
        refusedEdit = nil
        #if os(macOS)
        Task {
            if let target = await model.openInInspector(skillID) {
                target.conversation.inspector.detach(target.tabID)
                openWindow(value: InspectorWindowRef(workspaceID: model.workspace.id, conversationID: target.conversation.id, tabID: target.tabID))
            } else {
                editing = true
            }
        }
        #else
        if sizeClass == .regular {
            Task {
                if let target = await model.openInInspector(skillID) {
                    inspectorTarget = target
                } else {
                    editing = true
                }
            }
        } else {
            editing = true
        }
        #endif
    }

    // MARK: Bottom bar

    private func bottomBar(_ skill: LearningNode) -> some View {
        (stacks ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
            Button {
                confirmsArchive = true
            } label: {
                Label("Archive", systemImage: "archivebox")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 50)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .disabled(skill.state == .archived || model.busy.contains(skill.id) || model.isPinned(skill))
            // On the button, so on iPad the popover points at Archive rather than the page's edge.
            .confirmationDialog(String(localized: "Archive \(skill.label)?"), isPresented: $confirmsArchive, titleVisibility: .visible) {
                Button("Archive", role: .destructive) {
                    // The page closes at once; the map loses the skill when the gateway has archived it.
                    Task { await model.archive(skill) }
                    dismiss()
                }
            } message: {
                Text("Hermes stops using it. You can restore it from Tidying.")
            }
            Button {
                model.useInChat(skill)
            } label: {
                Label("Use in a Chat", systemImage: "text.bubble")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 50)
            }
            .prominentGlassButton()
            .buttonBorderShape(.capsule)
        }
        .font(.body.weight(.semibold))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: 720)
    }
}

/// Editing a SKILL.md where the Inspector isn't (iPhone, or a gateway that won't say where the
/// file is): the code editor, saved with `PUT /api/learning/node`. Save closes it at once and the
/// page shows the new text; a refusal opens it again with the text typed and why.
struct LearnedSkillEditor: View {
    let model: LearnedModel
    let skill: LearningNode
    @Binding var text: String?
    /// What was typed and why the gateway refused it, when it did.
    var refused: (draft: String, error: String)?
    let onRefused: (String, String) -> Void

    @State private var draft = ""
    @State private var error: String?
    /// What the draft changed, worked out off the main thread a moment after typing stops, as the
    /// Inspector's file editor does, so a keystroke never waits on the diff.
    @State private var changes = TextChanges.none
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.dangerWash)
                }
                CodeTextView(text: $draft, language: "markdown", isEditable: true,
                             changedLines: changes.lines)
            }
            .task(id: Edit(original: text ?? "", draft: draft)) { await recount() }
            .navigationTitle(skill.label)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { BarItemLabel("Cancel", systemImage: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        BarItemLabel("Save", systemImage: "checkmark")
                    }
                    .disabled(draft == text || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear {
            draft = refused?.draft ?? text ?? ""
            error = refused?.error
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 640, minHeight: 420, idealHeight: 560)
        #endif
    }

    /// The texts the changes are worked out between.
    private struct Edit: Equatable {
        let original: String
        let draft: String
    }

    private func recount() async {
        let original = text ?? "", draft = draft
        guard original != draft else {
            changes = .none
            return
        }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let changes = await TextChanges.working(from: original, to: draft)
        guard !Task.isCancelled else { return }
        self.changes = changes
    }

    private func save() async {
        let expected = text ?? ""
        let content = draft
        text = content
        dismiss()
        if let failure = await model.save(skill, content: content, expected: expected) {
            text = expected
            onRefused(content, failure)
        }
    }
}

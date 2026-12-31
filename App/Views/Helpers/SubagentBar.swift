import HermesKit
import SwiftUI

/// Reports only changes in presence, not each update to a helper's activity.
struct HelperBarPresence: View {
    let store: HelperStore
    @Binding var isVisible: Bool

    var body: some View {
        let visible = !store.barState.isEmpty
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: visible, initial: true) { _, value in
                if isVisible != value { isVisible = value }
            }
    }
}

/// The same bar can open a page in chat or a sheet over a call.
struct SubagentBar: View {
    let store: HelperStore
    let appearance: BotAppearance
    var callLayout = false
    var onTrayChange: (Bool) -> Void = { _ in }
    let open: (_ helperID: String, _ teamID: String) -> Void

    @State private var trayOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pausesDecorativeMotion) private var motionPaused

    var body: some View {
        let state = store.barState
        Group {
            if !state.isEmpty {
                VStack(spacing: 0) {
                    if trayOpen {
                        tray(state)
                    } else {
                        closedBar(state)
                    }
                }
                .glassEffect(.regular, in: .rect(cornerRadius: trayOpen ? 18 : 22))
                // The closed pill is as wide as its content, up to a limit, and centred; the open
                // tray fills the width as before.
                .frame(maxWidth: .infinity)
                .onDisappear {
                    trayOpen = false
                    // A view that goes away takes its own onChange with it, so tell the call directly.
                    onTrayChange(false)
                }
            }
        }
        .onChange(of: trayOpen) { _, open in onTrayChange(open) }
    }

    /// The closed bar: a centred pill, as wide as its content up to 280 pt; long names truncate.
    private func closedBar(_ state: HelperBarState) -> some View {
        PillHug(maxWidth: 280) {
            HStack(spacing: 8) {
                if state.tray.count == 1, let entry = state.tray.first {
                    Button {
                        open(entry.helper.id, entry.teamID)
                    } label: {
                        HStack(spacing: 8) {
                            face(entry.helper)
                            Text(name(entry.helper))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Theme.primaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(-1)
                            if entry.helper.status.isFailure {
                                Text("Failed").font(.footnote.weight(.medium)).foregroundStyle(Theme.danger)
                            } else {
                                elapsed(entry.helper)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accessibility(entry.helper))
                    .accessibilityHint("Opens the helper")
                    if entry.helper.status.isFailure { dismiss(entry.helper) }
                    Button { open(entry.helper.id, entry.teamID) } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.tertiaryText)
                            .frame(minWidth: 32, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(name(entry.helper))")
                } else {
                    Button { trayOpen = true } label: {
                        // The labels win: drop faces until the count and failure fit.
                        ViewThatFits(in: .horizontal) {
                            pillContent(state, faceLimit: 5)
                            pillContent(state, faceLimit: 4)
                            pillContent(state, faceLimit: 3)
                            pillContent(state, faceLimit: 2)
                            pillContent(state, faceLimit: 1)
                            pillContent(state, faceLimit: 0)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(summary(state))
                    .accessibilityHint("Shows the helpers")
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state.faces.map(\.id))
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func pillContent(_ state: HelperBarState, faceLimit: Int) -> some View {
        HStack(spacing: 8) {
            faceRow(state.faces, limit: faceLimit)
            let count = state.live.count
            if count > 0 {
                Text(count == 1 ? String(localized: "1 helper") : String(localized: "\(count) helpers"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .fixedSize()
            }
            if !state.failures.isEmpty {
                let failed = state.failures.count
                Label("\(failed) failed", systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.danger)
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(systemName: "chevron.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.tertiaryText)
        }
    }

    /// Spell out the faces: a ForEach closure inside ViewThatFits would be laid out off the main actor.
    @ViewBuilder
    private func faceRow(_ entries: [HelperBarState.Entry], limit: Int) -> some View {
        HStack(spacing: -6) {
            if limit > 0, entries.indices.contains(0) { face(entries[0].helper) }
            if limit > 1, entries.indices.contains(1) { face(entries[1].helper) }
            if limit > 2, entries.indices.contains(2) { face(entries[2].helper) }
            if limit > 3, entries.indices.contains(3) { face(entries[3].helper) }
            if limit > 4, entries.indices.contains(4) { face(entries[4].helper) }
        }
    }

    /// A layout that is as wide as its content, up to `maxWidth`: a short pill stays short, a
    /// long name gets the limit and truncates.
    private nonisolated struct PillHug: Layout {
        let maxWidth: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let sub = subviews.first else { return .zero }
            let ideal = sub.sizeThatFits(.unspecified)
            let limit = min(maxWidth, proposal.width ?? maxWidth)
            let width = min(ideal.width, limit)
            return sub.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
        }
    }

    private func summary(_ state: HelperBarState) -> String {
        var parts: [String] = []
        let count = state.live.count
        if count > 0 {
            parts.append(count == 1 ? String(localized: "1 helper") : String(localized: "\(count) helpers"))
        }
        let failed = state.failures.count
        if failed > 0 {
            parts.append(String(localized: "\(failed) failed"))
        }
        return parts.joined(separator: ", ")
    }

    private func tray(_ state: HelperBarState) -> some View {
        VStack(spacing: 0) {
            Button { trayOpen = false } label: {
                HStack {
                    let count = state.live.count
                    Text(count == 0 ? String(localized: "\(state.failures.count) failed") : count == 1 ? String(localized: "1 helper") : String(localized: "\(count) helpers"))
                        .font(.footnote.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .foregroundStyle(Theme.primaryText)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Closes the helpers")
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(state.tray) { entry in
                        trayRow(entry)
                    }
                }
            }
            // In a call the tray takes only the room left above the controls, up to 220 pt, and
            // scrolls; a taller floor would push the call buttons off the screen.
            .frame(minHeight: callLayout ? min(CGFloat(state.tray.count) * 52, 100) : 0,
                   maxHeight: 220)
        }
        .padding(.horizontal, 14)
    }

    private func trayRow(_ entry: HelperBarState.Entry) -> some View {
        let helper = entry.helper
        return HStack(spacing: 8) {
            Button {
                open(helper.id, entry.teamID)
            } label: {
                HStack(spacing: 8) {
                    face(helper)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(helper))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(activity(helper))
                            .font(.caption)
                            .foregroundStyle(helper.status.isFailure ? Theme.danger : Theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !helper.status.isFailure {
                        elapsed(helper)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibility(helper))
            .accessibilityHint("Opens the helper")
            if helper.status.isFailure { dismiss(helper) }
        }
    }

    private func face(_ helper: Helper) -> some View {
        BotFace(appearance: appearance, size: 28, isWorking: helper.status == .running)
            .environment(\.pausesDecorativeMotion, motionPaused || reduceMotion || helper.status != .running)
            .overlay(alignment: .bottomTrailing) {
                if helper.status.isFailure {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.danger)
                }
            }
            .accessibilityHidden(true)
    }

    private func elapsed(_ helper: Helper) -> some View {
        Group {
            if helper.status == .queued {
                Text("Wait").font(.caption).foregroundStyle(Theme.secondaryText)
            } else {
                HelperStateLabel(helper: helper)
            }
        }
    }

    private func dismiss(_ helper: Helper) -> some View {
        Button { store.markFailureSeen(helper) } label: {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss failure for \(name(helper))")
    }

    private func activity(_ helper: Helper) -> String {
        if helper.status == .queued { return String(localized: "Waiting for a free slot") }
        if helper.status.isFailure { return HelperFormat.failureLine(helper) }
        if let tool = helper.currentTool {
            return [tool, helper.currentToolPreview].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        return helper.thinking ?? String(localized: "Running")
    }

    private func accessibility(_ helper: Helper) -> String {
        var parts = [name(helper), activity(helper)]
        if helper.status == .running, let seconds = HelperFormat.elapsed(helper, now: .now) {
            parts.append(HelperFormat.spoken(seconds))
        }
        return parts.joined(separator: ", ")
    }

    private func name(_ helper: Helper) -> String {
        guard helper.goal.isEmpty else { return helper.goal }
        let number = store.team(containing: helper.id)?.number(of: helper) ?? "1"
        return String(localized: "Helper \(number)")
    }
}

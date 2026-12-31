import HermesKit
import SwiftUI

/// A Bot chat's helper cards: the same single cards a regular chat shows, live while they run
/// and once they end. A team without known details shows nothing here, as before.
struct BotHelperCards: View {
    let turn: AssistantTurn
    let extraTeamIDs: [String]
    let store: HelperStore

    @Environment(\.helperNavigator) private var navigator

    var body: some View {
        let teams = TurnTeams.slots(for: turn, extra: extraTeamIDs, store: store)
            .compactMap { slot -> HelperTeam? in
                guard case .team(let team) = slot else { return nil }
                guard team.isLive || HelperCards.canShow(team) else { return nil }
                return team
            }
        ForEach(teams, id: \.id) { team in
            HelperCardList(team: team, openHelper: { navigator?.openHelper($0, team.id) },
                        openTeam: { navigator?.openTeam(team.id) })
        }
    }
}

/// One card per helper at the delegation's place in the chat (`helperForkCard`): face, name,
/// activity, time and chevron while it runs; the same card reads Done, Failed or Stopped in
/// place. Five cards, then Show more; Open Team stays reachable. Faces stay still here.
struct HelperCardList: View {
    let team: HelperTeam
    let openHelper: (String) -> Void
    let openTeam: () -> Void

    @Environment(\.listenContext) private var listenContext
    @State private var expanded = false

    var body: some View {
        let states = HelperCards.states(for: team)
        let page = HelperCards.shown(states, expanded: expanded)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(page.shown) { state in
                if let helper = team.helpers[state.id] {
                    Button { openHelper(state.id) } label: {
                        card(state, helper: helper)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .modifier(HelperCardAccessibility(state: state, helper: helper, team: team))
                    .accessibilityHint("Opens helper")
                }
            }
            if page.more > 0 {
                Button("Show more") { expanded = true }
                    .font(.footnote.weight(.medium))
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityLabel(String(localized: "Show \(page.more) more helpers"))
            }
            Button("Open Team", action: openTeam)
                .font(.footnote.weight(.medium))
                .frame(minHeight: 44, alignment: .leading)
        }
    }

    private func card(_ state: HelperCardState, helper: Helper) -> some View {
        HStack(alignment: .center, spacing: 10) {
            BotFace(appearance: listenContext?.appearance ?? BotAppearance(profile: "hermes"), size: 30)
                .environment(\.pausesDecorativeMotion, true)
                .opacity(state.phase == .done || state.phase == .stopped ? 0.6 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if state.isFailure {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.danger)
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                TimelineView(.periodic(from: .now, by: state.phase == .running ? 1 : 86_400)) { context in
                    HStack(spacing: 0) {
                        Text(state.activity)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(-1)
                        if state.phase != .queued, let seconds = HelperFormat.elapsed(helper, now: context.date) {
                            Text(" · \(HelperFormat.clock(seconds))")
                                .fixedSize()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(state.isFailure ? Theme.danger : Theme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// The card's spoken label, updating the running time for VoiceOver at most every 2 s.
private struct HelperCardAccessibility: ViewModifier {
    let state: HelperCardState
    let helper: Helper
    let team: HelperTeam

    func body(content: Content) -> some View {
        TimelineView(.periodic(from: .now, by: state.phase == .running ? 2 : 86_400)) { context in
            content
                .accessibilityLabel(spoken(now: context.date))
                .accessibilityAddTraits(.isButton)
        }
    }

    private func spoken(now: Date) -> String {
        switch state.phase {
        case .queued:
            return "\(state.name), \(state.activity)"
        case .running:
            guard let seconds = HelperFormat.elapsed(helper, now: now) else { return "\(state.name), \(state.activity)" }
            return "\(state.name), \(state.activity), \(HelperFormat.spoken(seconds))"
        case .done:
            guard let seconds = HelperFormat.elapsed(helper, now: now) else { return "\(state.name), \(state.activity)" }
            return "\(state.name), \(state.activity), \(HelperFormat.clock(seconds))"
        case .ended:
            guard let seconds = HelperFormat.elapsed(helper, now: now) else { return "\(state.name), \(state.activity)" }
            return "\(state.name), \(state.activity), \(HelperFormat.clock(seconds))"
        case .failed:
            let reason = HelperFormat.failureLine(helper)
            guard let seconds = HelperFormat.elapsed(helper, now: now) else { return "\(state.name), \(reason)" }
            return "\(state.name), \(reason), \(HelperFormat.clock(seconds))"
        case .stopped:
            guard let seconds = HelperFormat.elapsed(helper, now: now) else { return "\(state.name), \(state.activity)" }
            return "\(state.name), \(state.activity), \(HelperFormat.clock(seconds))"
        }
    }
}

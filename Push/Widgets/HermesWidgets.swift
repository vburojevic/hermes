import ActivityKit
import AppIntents
import HermesPush
import SwiftUI
import UIKit
import WidgetKit

@main
struct HermesWidgets: WidgetBundle {
    var body: some Widget {
        TurnActivityWidget()
        TalkActivityWidget()
        TalkControl()
        BotHomeWidget()
    }
}

struct BotWidgetEntry: TimelineEntry {
    let date: Date
    let entity: WidgetBotEntity?
    let bot: BotWidget?
    let reply: String?
    /// The reply line hides on a locked device unless Show Message Text is Always.
    let replyHidesWhenLocked: Bool
    let isActive: Bool
    /// Pre-rendered full-color face bitmap for `.systemSmall` (avoids `ImageRenderer` inside `body`).
    let smallFaceImage: UIImage?
}

struct BotWidgetProvider: AppIntentTimelineProvider {
    private static func faceMood(for bot: BotWidget?) -> FaceMood {
        switch bot?.mood {
        case .working: .working
        case .sleeping, nil: .sleeping
        default: .idle
        }
    }

    private static func renderSmallFace(for bot: BotWidget?) -> UIImage? {
        if bot?.isPhoto == true, let target = bot?.target,
           let url = PushShared.current.faceURL(gateway: target.gatewayID, bot: target.profile),
           let image = UIImage(contentsOfFile: url.path) {
            return image
        }
        let look = bot?.look ?? FaceLook(profile: "default")
        let mood = faceMood(for: bot)
        guard let cgImage = FacePainter.renderStillImage(look, mood: mood, size: 48, scale: 3, time: 0.6) else { return nil }
        return UIImage(cgImage: cgImage, scale: 3, orientation: .up)
    }

    private func entry(_ configuration: BotWidgetConfiguration, at date: Date) -> BotWidgetEntry {
        let directory = BotWidgetDirectoryStore(defaults: PushShared.current.defaults).read()
        // A picked Bot stays, even once removed from its gateway; only a forgotten gateway falls
        // back to the default Bot (docs/bots-groups-skills.md §1.1a).
        let selected = configuration.bot?.target.flatMap { directory.cachedBot($0) }
            ?? directory.defaultBot(lastGateway: directory.lastGateway)
        var bot = selected
        if let fallback = bot?.idleFallback, fallback.date <= date {
            bot?.mood = .idle
        }
        let entity = bot.map { WidgetBotEntity(bot: $0, subtitle: configuration.bot?.subtitle) }
        let showDetails = PushShared.current.preferences.showDetails
        let reply = bot.flatMap {
            directory.bot($0.target) == nil ? nil :
                BotWidgetReplyStore(defaults: PushShared.current.defaults)
                    .read(target: $0.target, showDetails: showDetails)?.text
        }
        return BotWidgetEntry(date: date, entity: entity, bot: bot, reply: reply,
                              replyHidesWhenLocked: showDetails != .always,
                              isActive: bot.map { directory.bot($0.target) != nil } ?? false,
                              smallFaceImage: Self.renderSmallFace(for: bot))
    }
    func placeholder(in context: Context) -> BotWidgetEntry {
        let target = BotWidget.Target(gatewayID: UUID(), profile: "default")!
        let bot = BotWidget(target: target, name: "Hermes", look: FaceLook(profile: "default"), mood: .idle, moodAt: .now)
        return BotWidgetEntry(date: .now, entity: WidgetBotEntity(bot: bot, subtitle: nil), bot: bot, reply: nil,
                              replyHidesWhenLocked: true, isActive: true,
                              smallFaceImage: Self.renderSmallFace(for: bot))
    }
    func snapshot(for configuration: BotWidgetConfiguration, in context: Context) async -> BotWidgetEntry {
        entry(configuration, at: .now)
    }
    func timeline(for configuration: BotWidgetConfiguration, in context: Context) async -> Timeline<BotWidgetEntry> {
        let now = Date.now
        let current = entry(configuration, at: now)
        if let fallback = current.bot?.idleFallback, fallback.date > now {
            return Timeline(entries: [current, entry(configuration, at: fallback.date)], policy: .never)
        }
        return Timeline(entries: [current], policy: .never)
    }
}

/// A Bot on the Home Screen (Chat, Talk) and the Lock Screen (its newest reply line)
/// (`docs/bots-groups-skills.md` §1.1a).
struct BotHomeWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "BotHomeWidget", intent: BotWidgetConfiguration.self, provider: BotWidgetProvider()) { entry in
            BotWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Bot")
        .description("Chat or talk to a Bot.")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}

private struct BotWidgetView: View {
    let entry: BotWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular {
            HStack(spacing: 8) {
                face(size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.entity?.title ?? "No gateway yet").font(.headline).lineLimit(1)
                    if let reply = entry.reply, !reply.isEmpty {
                        Text(reply).font(.caption).lineLimit(2).privacySensitive(entry.replyHidesWhenLocked)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .widgetURL(entry.isActive ? entry.bot?.target.chatURL(scheme: Self.scheme) : nil)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                face(size: 48)
                Spacer(minLength: 0)
                Text(entry.entity?.title ?? "No gateway yet").font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                if let entity = entry.entity {
                    HStack(spacing: 6) {
                        if let target = entity.target {
                            Link(destination: target.chatURL(scheme: Self.scheme)) {
                                Text("Chat").frame(maxWidth: .infinity).padding(.vertical, 6)
                                    .background(.fill.tertiary, in: .capsule)
                            }
                            .accessibilityLabel("Chat with \(entity.title)")
                        }
                        Button(intent: WidgetTalkIntent(bot: entity)) {
                            Text("Talk").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.caption.weight(.semibold))
                } else {
                    Text("Add Gateway").font(.caption.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private static var scheme: String {
        #if DEBUG
        "hermesapp-dev"
        #else
        "hermesapp"
        #endif
    }

    @ViewBuilder private func face(size: CGFloat) -> some View {
        let bot = entry.bot
        let look = bot?.look ?? FaceLook(profile: "default")
        let mood: FaceMood = switch bot?.mood {
        case .working: .working
        case .sleeping, nil: .sleeping
        default: .idle
        }
        if family == .systemSmall, let image = entry.smallFaceImage {
            Image(uiImage: image).resizable().widgetAccentedRenderingMode(.fullColor)
                .scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        } else if bot?.isPhoto == true, let target = bot?.target,
                  let url = PushShared.current.faceURL(gateway: target.gatewayID, bot: target.profile),
                  let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().widgetAccentedRenderingMode(.fullColor)
                .scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        } else {
            StillFace(look: look, mood: mood, size: size, time: 0.6)
        }
    }
}

/// A long turn, or a Bot's work on a Board card, on the Lock Screen and in the Dynamic Island
/// (`docs/notifications.md` §4). The gateway's updates arrive sealed; the device key opens them here.
struct TurnActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TurnActivityAttributes.self) { context in
            let state = DeviceKey.state(context.state, gateway: context.attributes.gatewayID)
            TurnActivityView(attributes: context.attributes, state: state)
                .padding(16)
                // The Lock Screen gives an activity 160 points: past the first accessibility size
                // the answers and the step would be cut instead of wrapping (§4).
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .widgetURL(Self.link(context.attributes, state))
        } dynamicIsland: { context in
            let state = DeviceKey.state(context.state, gateway: context.attributes.gatewayID)
            let attributes = context.attributes
            let face = Self.face(attributes, state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Group {
                        if let face {
                            IslandFace(look: face, state: state, size: 24)
                        } else {
                            HermesWing()
                                .fill(.white)
                                .frame(width: 22, height: 22)
                        }
                    }
                    .padding(.leading, 6)
                    .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ActivityText.title(attributes, state))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let subtitle = ActivityText.subtitle(attributes, state) {
                            Text(subtitle)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    IslandStatus(state: state, expanded: true)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandDetail(attributes: attributes, state: state)
                }
            } compactLeading: {
                if let face {
                    IslandFace(look: face, state: state, size: 20)
                        .accessibilityLabel(ActivityText.who(attributes, state))
                } else {
                    HermesWing()
                        .fill(.white)
                        .frame(width: 20, height: 20)
                        .accessibilityLabel("Hermes")
                }
            } compactTrailing: {
                HStack(spacing: 6) {
                    // The count only beside a short timer: past 10:00 the timer needs the room,
                    // and Needs you always takes the whole side (§4.1). With no update coming,
                    // the stale date at 10:00 is what draws this again.
                    if let helpers = state.helperCount, state.showsCompactHelpers(at: .now, isStale: context.isStale) {
                        HStack(spacing: 3) {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 15))
                            Text("\(helpers)")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(ActivityText.helpers(helpers))
                    }
                    IslandStatus(state: state, expanded: false)
                }
            } minimal: {
                Group {
                    if let face, state.phase != .needsYou {
                        StillFace(look: face, mood: IslandFace.mood(state), size: 22, time: 0.6)
                            .frame(width: 22, height: 24)
                            .accessibilityLabel(ActivityText.who(attributes, state))
                    } else {
                        HermesWing()
                            .fill(state.phase == .needsYou ? Palette.warning : .white)
                            .frame(width: 20, height: 20)
                            .accessibilityLabel(state.phase == .needsYou ? "Hermes needs you" : "Hermes")
                    }
                }
                .frame(width: 37, height: 37)
            }
            .keylineTint(state.phase == .needsYou ? Palette.warning : nil)
            .widgetURL(Self.link(attributes, state))
        }
    }

    /// The face to show: the one the app started the turn with, or, for Board work started by a
    /// push, the face of the profile the sealed state names.
    static func face(_ attributes: TurnActivityAttributes, _ state: TurnActivityState) -> FaceLook? {
        attributes.face ?? state.botFace.map { FaceLook(profile: $0) }
    }

    /// A tap opens the turn's chat (`ChatLink`), or the card for Board work (`CardLink`, §4.3), in
    /// the scheme this build registers: Hermes Dev answers its own links, not the App Store app's
    /// (as `BoardModel.link(to:)`). Allow and Deny keep their own intents; the link only shows.
    static func link(_ attributes: TurnActivityAttributes, _ state: TurnActivityState) -> URL {
        #if DEBUG
        let scheme = "hermesapp-dev"
        #else
        let scheme = "hermesapp"
        #endif
        if attributes.isBoard, let card = attributes.cardID {
            // A push-started activity carries the board's slug sealed, not in its attributes.
            let board = attributes.board ?? state.boardSlug
            return CardLink(gateway: attributes.gatewayID, card: card, projectID: attributes.projectID, board: board)
                .url(scheme: scheme)
        }
        return ChatLink(gateway: attributes.gatewayID, session: attributes.sessionID).url(scheme: scheme)
    }
}

/// The words an activity shows, the same on the Lock Screen and in the Island.
enum ActivityText {
    static func title(_ attributes: TurnActivityAttributes, _ state: TurnActivityState) -> String {
        state.title ?? attributes.chatTitle
    }

    /// Who is working: the Bot's name, or Hermes.
    static func who(_ attributes: TurnActivityAttributes, _ state: TurnActivityState) -> String {
        state.bot ?? attributes.bot ?? "Hermes"
    }

    /// The gateway for a turn, the Bot and its board for Board work. While the activity waits on
    /// the person the helper count moves here, so the step row holds only what they answer.
    static func subtitle(_ attributes: TurnActivityAttributes, _ state: TurnActivityState) -> String? {
        var parts: [String]
        if state.isBoard || attributes.isBoard {
            parts = [state.bot, state.boardName].compactMap { $0?.isEmpty == false ? $0 : nil }
        } else {
            let gateway = attributes.gatewayName.isEmpty ? state.gateway : attributes.gatewayName
            parts = gateway.map { [$0] } ?? []
        }
        if state.phase == .needsYou, let helpers = state.helperCount {
            parts.append(helpers == 1 ? String(localized: "1 helper running") : String(localized: "\(helpers) helpers running"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func helpers(_ count: Int) -> String {
        count == 1 ? String(localized: "1 helper") : String(localized: "\(count) helpers")
    }
}

/// Each gateway's keys, read once per process: the widget opens each sealed state with them.
enum DeviceKey {
    nonisolated(unsafe) private static var cached: [UUID: [PushDeviceKey]] = [:]
    /// The app's token for the states it writes itself (`PushShared.activityToken`), read until found.
    nonisolated(unsafe) private static var token: String?

    static func state(_ content: TurnActivityAttributes.ContentState, gateway: UUID) -> TurnActivityState {
        let keys = cached[gateway] ?? PushShared.current.keys(for: gateway)
        cached[gateway] = keys
        if token == nil { token = PushShared.current.activityToken(creating: false) }
        return content.state(keys: keys, token: token)
    }
}

// MARK: - Lock Screen

/// `liveActivity`, `liveActivityNeedsYou`, `liveActivityDone`, and Board work (§4.3).
struct TurnActivityView: View {
    let attributes: TurnActivityAttributes
    let state: TurnActivityState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                if let face = TurnActivityWidget.face(attributes, state) {
                    IslandFace(look: face, state: state, size: 30)
                        .accessibilityHidden(true)
                } else {
                    AppTile(size: 30)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(ActivityText.title(attributes, state))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let subtitle = ActivityText.subtitle(attributes, state) {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            switch state.phase {
            case .working:
                if let step = state.step {
                    StepRow(glyph: "apple.terminal", tint: Color.secondary, helpers: state.helperCount) {
                        Text(step)
                            .font(.subheadline)
                            .lineLimit(2)
                    }
                } else if let helpers = state.helperCount {
                    HelperChip(count: helpers)
                }
                if let progress = state.progress, progress.total > 1 {
                    ProgressSegments(progress: progress)
                }
            case .needsYou:
                if let command = state.command {
                    StepRow(glyph: "hand.raised.fill", tint: Palette.warning) {
                        Text(command)
                            .font(.system(.footnote, design: .monospaced))
                            .lineLimit(3)
                    }
                    // Allow here only beside a command shown whole; a longer one, or a card fill
                    // (Face ID on its card, `docs/web.md` §4), opens the app.
                    if let requestID = state.requestID, VisibleText.fitsAtAGlance(command, limit: 50), !PaymentFill.isPaymentFill(command) {
                        AnswerButtons(attributes: attributes, requestID: requestID, onDark: false)
                    }
                } else if let question = state.question {
                    StepRow(glyph: "hand.raised.fill", tint: Palette.warning) {
                        Text(question)
                            .font(.subheadline)
                            .lineLimit(3)
                    }
                    if state.isBoard || attributes.isBoard {
                        Text("Open the card to answer")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            case .done:
                StepRow(glyph: state.ok == false ? "xmark.circle.fill" : "checkmark.circle.fill",
                        tint: state.ok == false ? Palette.danger : Palette.success) {
                    Text(ActivityText.doneLine(state))
                        .font(.subheadline)
                        .lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var trailing: some View {
        switch state.phase {
        case .working:
            if let started = state.startedAt {
                Text(timerInterval: started...Date.distantFuture, countsDown: false)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 72, alignment: .trailing)
            }
        case .needsYou:
            Text("Waiting")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Palette.warning)
                .fixedSize()
        case .done:
            if let started = state.startedAt, let ended = state.endedAt {
                Text(Duration.seconds(max(0, ended.timeIntervalSince(started))).formatted(.time(pattern: .minuteSecond)))
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }
}

extension ActivityText {
    static func doneLine(_ state: TurnActivityState) -> String {
        let result = state.result?.trimmingCharacters(in: .whitespaces) ?? ""
        if state.ok == false { return result.isEmpty ? String(localized: "Didn't finish") : result }
        if result.isEmpty { return String(localized: "Done") }
        // Replies often open with "Done." already: don't say it twice.
        return result.lowercased().hasPrefix("done") ? result : String(localized: "Done · \(result)")
    }
}

/// The step, the command or the question beside its glyph, with the helper count after it. The
/// words take the room left by the count and wrap: the count never gives way (§4).
struct StepRow<Label: View>: View {
    let glyph: String
    let tint: Color
    var helpers: Int?
    var onDark = false
    @ViewBuilder let label: Label

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: glyph)
                .font(.system(size: 15))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                label
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let helpers {
                HelperChip(count: helpers, onDark: onDark)
            }
        }
    }
}

/// `helpersChip`: how many helpers this turn or card still has running (`docs/helpers.md` §5).
struct HelperChip: View {
    let count: Int
    var onDark = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 15))
            Text(ActivityText.helpers(count))
                .font(.footnote.weight(.medium))
        }
        .foregroundStyle(onDark ? AnyShapeStyle(Color.white.opacity(0.6)) : AnyShapeStyle(.secondary))
        .padding(EdgeInsets(top: 3, leading: 7, bottom: 3, trailing: 8))
        .background(onDark ? AnyShapeStyle(Color.white.opacity(0.15)) : AnyShapeStyle(.fill.tertiary), in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ActivityText.helpers(count))
    }
}

/// A Bot's face in the Island and on the Lock Screen (`docs/bot-faces.md` §5.6): working with
/// its dots while the turn runs, listening while it waits on the person, idle when it's done,
/// happy when a card is done. Activities don't animate, so it's one frame.
struct IslandFace: View {
    let look: FaceLook
    let state: TurnActivityState
    let size: CGFloat

    var body: some View {
        StillFace(look: look, mood: Self.mood(state), size: size, time: 0.6)
            // Small faces: the body's box, the dots tucked under it.
            .frame(width: size, height: size * 1.1)
    }

    static func mood(_ state: TurnActivityState) -> FaceMood {
        switch state.phase {
        case .working: .working
        case .needsYou: .listening
        case .done: state.isBoard && state.ok != false ? .happy : .idle
        }
    }
}

/// The app icon: the white wing on black.
struct AppTile: View {
    var size: CGFloat = 40

    var body: some View {
        let corner = size * 7 / 30
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(.black)
            .frame(width: size, height: size)
            .overlay {
                HermesWing()
                    .fill(.white)
                    .padding(size * 0.22)
            }
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// Plan steps done, the current one, and the rest.
struct ProgressSegments: View {
    let progress: TurnActivityState.Progress

    var body: some View {
        let total = min(progress.total, 12)
        let done = min(progress.done, total)
        HStack(spacing: 4) {
            ForEach(0..<total, id: \.self) { index in
                Capsule()
                    .fill(index < done ? AnyShapeStyle(.primary) : index == done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary))
                    .frame(height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(min(done + 1, total)) of \(total)")
    }
}

/// Deny and Allow Once, each after Face ID. Side by side, or stacked at accessibility sizes so
/// neither label is cut.
struct AnswerButtons: View {
    let attributes: TurnActivityAttributes
    let requestID: String
    let onDark: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Button(intent: AnswerFromActivityIntent(gatewayID: attributes.gatewayID, sessionID: attributes.sessionID, requestID: requestID, allow: false)) {
                Text("Deny")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Palette.danger)
                    .frame(maxWidth: .infinity, minHeight: onDark ? 36 : 44)
                    .background(onDark ? AnyShapeStyle(Color.white.opacity(0.14)) : AnyShapeStyle(.fill.tertiary), in: .capsule)
            }
            .buttonStyle(.plain)
            Button(intent: AnswerFromActivityIntent(gatewayID: attributes.gatewayID, sessionID: attributes.sessionID, requestID: requestID, allow: true)) {
                Text("Allow Once")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(onDark ? Color.black : Palette.onInk)
                    .frame(maxWidth: .infinity, minHeight: onDark ? 36 : 44)
                    .background(onDark ? AnyShapeStyle(Color.white) : AnyShapeStyle(Palette.ink), in: .capsule)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Dynamic Island

/// The timer while working, orange Needs you while waiting, the done mark at the end.
struct IslandStatus: View {
    let state: TurnActivityState
    let expanded: Bool

    var body: some View {
        switch state.phase {
        case .working:
            if let started = state.startedAt {
                Text(timerInterval: started...Date.distantFuture, countsDown: false)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 52, alignment: .trailing)
            }
        case .needsYou:
            Text("Needs you")
                .font(expanded ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(Palette.warning)
                .fixedSize()
        case .done:
            Image(systemName: state.ok == false ? "xmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(state.ok == false ? Palette.danger : Palette.success)
                .accessibilityLabel(state.ok == false ? "Didn't finish" : "Done")
        }
    }
}

/// `islandActivity`: the step with the helper count, the command and the answers, or the question.
struct IslandDetail: View {
    let attributes: TurnActivityAttributes
    let state: TurnActivityState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch state.phase {
            case .needsYou:
                if let command = state.command {
                    StepRow(glyph: "hand.raised.fill", tint: Palette.warning, onDark: true) {
                        Text(command)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(2)
                    }
                    if let requestID = state.requestID, VisibleText.fitsAtAGlance(command, limit: 50), !PaymentFill.isPaymentFill(command) {
                        AnswerButtons(attributes: attributes, requestID: requestID, onDark: true)
                    }
                } else if let question = state.question {
                    StepRow(glyph: "hand.raised.fill", tint: Palette.warning, onDark: true) {
                        Text(question)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    if state.isBoard || attributes.isBoard {
                        Text("Open the card to answer")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            case .working:
                if let step = state.step {
                    StepRow(glyph: "apple.terminal", tint: Color.white.opacity(0.6), helpers: state.helperCount, onDark: true) {
                        Text(step)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(2)
                    }
                } else if let helpers = state.helperCount {
                    HelperChip(count: helpers, onDark: true)
                }
                if let progress = state.progress, progress.total > 1 {
                    ProgressSegments(progress: progress)
                        .environment(\.colorScheme, .dark)
                }
            case .done:
                StepRow(glyph: state.ok == false ? "xmark.circle.fill" : "checkmark.circle.fill",
                        tint: state.ok == false ? Palette.danger : Palette.success, onDark: true) {
                    Text(ActivityText.doneLine(state))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }
}

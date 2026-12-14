import AppIntents
import Foundation
import HermesPush
import WidgetKit

/// The Bot widget's one setting, its Bot (`docs/bots-groups-skills.md` §1.1a).
struct BotWidgetConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Bot"
    @Parameter(title: "Bot") var bot: WidgetBotEntity?
}

struct WidgetBotEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Bot"
    static let defaultQuery = WidgetBotQuery()
    var id: String
    var title: String
    var subtitle: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: subtitle.map { "\($0)" })
    }

    var target: BotWidget.Target? {
        guard let separator = id.firstIndex(of: "|"),
              let gateway = UUID(uuidString: String(id[..<separator])) else { return nil }
        return BotWidget.Target(gatewayID: gateway, profile: String(id[id.index(after: separator)...]))
    }

    init(bot: BotWidget, subtitle: String?) {
        id = bot.target.gatewayID.uuidString + "|" + bot.target.profile
        title = bot.name
        self.subtitle = subtitle
    }

    init(id: String, title: String) {
        self.id = id
        self.title = title
        subtitle = nil
    }
}

struct WidgetBotQuery: EntityStringQuery {
    private func bots() -> [WidgetBotEntity] {
        let directory = BotWidgetDirectoryStore(defaults: PushShared.current.defaults).read()
        let multiple = Set(directory.bots.map(\.target.gatewayID)).count > 1
        return directory.bots.map {
            WidgetBotEntity(bot: $0, subtitle: multiple ? directory.gatewayNames[$0.target.gatewayID] : nil)
        }
    }

    func entities(for identifiers: [String]) async throws -> [WidgetBotEntity] {
        let directory = BotWidgetDirectoryStore(defaults: PushShared.current.defaults).read()
        let active = bots()
        return identifiers.compactMap { id in
            if let bot = active.first(where: { $0.id == id }) { return bot }
            guard let separator = id.firstIndex(of: "|"),
                  let gateway = UUID(uuidString: String(id[..<separator])),
                  let target = BotWidget.Target(gatewayID: gateway, profile: String(id[id.index(after: separator)...]))
            else { return nil }
            if let bot = directory.cachedBot(target) {
                return WidgetBotEntity(bot: bot, subtitle: directory.gatewayNames[gateway])
            }
            // A forgotten gateway must still let the intent open the app.
            return WidgetBotEntity(id: id, title: "Bot")
        }
    }

    func entities(matching string: String) async throws -> [WidgetBotEntity] {
        bots().filter { $0.title.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [WidgetBotEntity] { bots() }
}

#if os(iOS)
enum BotWidgetReload {
    static func matching(_ changed: Set<BotWidget.Target>, oldDefault: BotWidget.Target?, newDefault: BotWidget.Target?) async {
        guard let widgets = try? await WidgetCenter.shared.currentConfigurations() else { return }
        let needsReload = widgets.contains { info in
            guard info.kind == "BotHomeWidget",
                  let configuration = info.widgetConfigurationIntent(of: BotWidgetConfiguration.self) else { return false }
            if let target = configuration.bot?.target, changed.contains(target) { return true }
            return oldDefault != newDefault || oldDefault.map(changed.contains) == true || newDefault.map(changed.contains) == true
        }
        if needsReload { WidgetCenter.shared.reloadTimelines(ofKind: "BotHomeWidget") }
    }

    static func matching(_ target: BotWidget.Target) async {
        let directory = BotWidgetDirectoryStore(defaults: PushShared.current.defaults).read()
        let defaultTarget = directory.defaultBot(lastGateway: directory.lastGateway)?.target
        await matching([target], oldDefault: defaultTarget, newDefault: defaultTarget)
    }
}
#endif

#if !HERMES_NOTIFICATION_SERVICE
/// Starts a call from a Bot widget without changing the existing Talk shortcut.
struct WidgetTalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Bot"
    static var supportedModes: IntentModes { .foreground(.immediate) }
    @available(iOS 27.0, macOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Bot") var bot: WidgetBotEntity?

    init() {}
    init(bot: WidgetBotEntity?) { self.bot = bot }

    func perform() async throws -> some IntentResult {
        #if !HERMES_WIDGET
        if let target = bot?.target {
            await MainActor.run { TalkCenter.shared.widgetRequest = target }
        }
        #endif
        return .result()
    }
}

/// Starts a call (`docs/voice.md` §4.4): Siri and Shortcuts ("Talk to Hermes", "Talk to Ada in
/// Hermes"), the Control Center control, the Lock Screen and the Action button. It opens the
/// app, which opens the chat and calls.
struct StartTalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Hermes"
    static let description = IntentDescription("Starts a call with Hermes or one of your Bots.")
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Bot") var bot: BotEntity?

    init() {}

    init(bot: BotEntity?) {
        self.bot = bot
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Talk to \(\.$bot)")
    }

    func perform() async throws -> some IntentResult {
        #if !HERMES_WIDGET
        let name = bot?.id
        await MainActor.run { TalkCenter.shared.request(botName: name) }
        #endif
        return .result()
    }
}

/// Opens a Bot's chat with a message staged in the composer (`docs/composer.md` §8): Siri and
/// Shortcuts ("Send to Hermes", "Send to Ada in Hermes"). Stages into the composer without
/// auto-sending so the person reviews before sending.
struct SendToBotIntent: AppIntent {
    static let title: LocalizedStringResource = "Send to Bot"
    static let description = IntentDescription("Opens Hermes to a Bot with your message ready to send.")
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Bot") var bot: BotEntity?
    @Parameter(title: "Message") var message: String?

    init() {}

    init(bot: BotEntity?, message: String? = nil) {
        self.bot = bot
        self.message = message
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to \(\.$bot)")
    }

    func perform() async throws -> some IntentResult {
        #if !HERMES_WIDGET
        let name = bot?.id
        let text = message
        await MainActor.run { ShareInbox.shared.requestShortcut(botProfile: name, text: text) }
        #endif
        return .result()
    }
}

/// A Bot to call: its profile name and title.
struct BotEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Bot"
    static let defaultQuery = BotQuery()

    var id: String
    var title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

struct BotQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [BotEntity] {
        TalkDirectory.bots().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [BotEntity] {
        TalkDirectory.bots().filter { $0.title.localizedStandardContains(string) || $0.id.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [BotEntity] {
        TalkDirectory.bots()
    }
}

/// The Bots the app last saw, kept where Shortcuts and the control can read them (the App Group).
/// Names only: nothing a Bot said.
nonisolated enum TalkDirectory {
    private static let key = "talk.bots"

    static func bots() -> [BotEntity] {
        let saved = PushShared.current.defaults.array(forKey: key) as? [[String]] ?? []
        return saved.compactMap { pair in pair.count == 2 ? BotEntity(id: pair[0], title: pair[1]) : nil }
    }

    static func save(_ bots: [(id: String, title: String)]) {
        let pairs = bots.map { [$0.id, $0.title] }
        guard pairs != (PushShared.current.defaults.array(forKey: key) as? [[String]] ?? []) else { return }
        PushShared.current.defaults.set(pairs, forKey: key)
    }
}
#endif

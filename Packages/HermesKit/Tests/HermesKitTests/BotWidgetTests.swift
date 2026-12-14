import Foundation
import Testing
import HermesKit
import HermesPush

@Test func widgetPickerExcludesHiddenBots() {
    let shown = BotProfile(json: .object(["name": .string("shown")]))
    let hidden = BotProfile(json: .object([
        "name": .string("hidden"),
        "ui_meta": .object(["hermes-bots": .object(["hidden": .bool(true)])])
    ]))
    let source = BotMessageShortcut.Source(gatewayID: UUID(), gatewayName: "Gateway",
                                           bots: BotWidgetSelection.shownBots([shown, hidden]))
    #expect(BotWidgetSelection.items(from: [source]).map(\.profile) == ["shown"])
}

@Test func widgetSelectionUsesGatewayAndRosterOrderWithoutShortcutLimit() throws {
    let first = UUID(), second = UUID()
    let sources = [
        BotMessageShortcut.Source(gatewayID: first, gatewayName: "First", bots: (0..<5).map { ("bot\($0)", "Bot \($0)") }),
        BotMessageShortcut.Source(gatewayID: second, gatewayName: "Second", bots: [("same", "Bot 0")]),
    ]
    let items = BotWidgetSelection.items(from: sources)
    #expect(items.count == 6)
    #expect(items.map(\.profile) == ["bot0", "bot1", "bot2", "bot3", "bot4", "same"])
    #expect(items.map(\.subtitle) == ["First", "First", "First", "First", "First", "Second"])
    let target = try #require(BotWidget.Target(gatewayID: second, profile: "same"))
    #expect(BotWidgetSelection.shortcutTarget(target) == BotMessageShortcut.Target(gatewayID: second, profile: "same"))
    #expect(BotWidget.Target(gatewayID: first, profile: "") == nil)
}

@Test func widgetRepliesCompareIndependentWritersAndRespectPrivacyCutoff() {
    let date = Date(timeIntervalSince1970: 100)
    let app = BotWidget.Reply(text: "App", at: date)
    let notice = BotWidget.Reply(text: "Notice", at: date.addingTimeInterval(1))
    #expect(BotWidget.Reply.newest(app: app, notification: notice, showDetails: .always) == notice)
    #expect(BotWidget.Reply.newest(app: app, notification: notice, showDetails: .unlocked) == notice)
    #expect(BotWidget.Reply.newest(app: app, notification: notice, showDetails: .never) == nil)
    #expect(BotWidget.Reply.newest(app: app, notification: notice, showDetails: .always, clearedAt: date.addingTimeInterval(2)) == nil)
}

@Test func widgetReplyStoreKeepsWritersAndForgetsGateway() throws {
    let suite = "BotWidgetTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = BotWidgetReplyStore(defaults: defaults)
    let gateway = UUID()
    let target = try #require(BotWidget.Target(gatewayID: gateway, profile: "default"))
    let date = Date(timeIntervalSince1970: 100)
    store.write("**first**\nignored", at: date, target: target, writer: .app, showDetails: .always)
    store.write("new", at: date.addingTimeInterval(1), target: target, writer: .notification, showDetails: .unlocked)
    #expect(store.read(target: target, showDetails: .always)?.text == "new")
    #expect(store.read(target: target, showDetails: .never) == nil)
    store.clear(target: target, at: date.addingTimeInterval(2))
    store.write("late", at: date.addingTimeInterval(1), target: target, writer: .notification, showDetails: .always)
    #expect(store.read(target: target, showDetails: .always) == nil)
    store.write("fresh", at: date.addingTimeInterval(3), target: target, writer: .app, showDetails: .always)
    #expect(store.read(target: target, showDetails: .always)?.text == "fresh")
    store.forget(gateway: gateway)
    #expect(store.read(target: target, showDetails: .always) == nil)
}

@Test func widgetDirectoryDefaultsAndForgetsOnlyOneGateway() throws {
    let first = UUID(), second = UUID(), date = Date(timeIntervalSince1970: 100)
    let a = try #require(BotWidget.Target(gatewayID: first, profile: "default"))
    let b = try #require(BotWidget.Target(gatewayID: second, profile: "default"))
    let look = FaceLook(profile: "default")
    var directory = BotWidgetDirectory(bots: [
        BotWidget(target: a, name: "Hermes", look: look, mood: .idle, moodAt: date),
        BotWidget(target: b, name: "Hermes", look: look, mood: .sleeping, moodAt: date),
    ])
    directory = try JSONDecoder().decode(BotWidgetDirectory.self, from: JSONEncoder().encode(directory))
    #expect(directory.defaultBot(lastGateway: second)?.target == b)
    #expect(directory.defaultBot(lastGateway: nil)?.target == a)
    directory.forget(gateway: second)
    #expect(directory.defaultBot(lastGateway: second)?.target == a)
    #expect(directory.bot(a)?.name == "Hermes")
    directory.forget(gateway: first)
    #expect(directory.defaultBot(lastGateway: first) == nil)
}

@Test func widgetDefaultsToTheFirstShownBotWithoutADefaultProfile() throws {
    let gateway = UUID(), other = UUID(), date = Date(timeIntervalSince1970: 100)
    let elsewhere = try #require(BotWidget.Target(gatewayID: other, profile: "default"))
    let ops = try #require(BotWidget.Target(gatewayID: gateway, profile: "ops"))
    let writer = try #require(BotWidget.Target(gatewayID: gateway, profile: "writer"))
    let directory = BotWidgetDirectory(bots: [
        BotWidget(target: elsewhere, name: "Hermes", look: FaceLook(profile: "default"), mood: .idle, moodAt: date),
        BotWidget(target: ops, name: "Ops", look: FaceLook(profile: "ops"), mood: .idle, moodAt: date),
        BotWidget(target: writer, name: "Ada", look: FaceLook(profile: "writer"), mood: .idle, moodAt: date),
    ])
    #expect(directory.defaultBot(lastGateway: gateway)?.target == ops)
}

@Test func widgetRetainsRemovedBotUntilGatewayForgotten() throws {
    let gateway = UUID()
    let target = try #require(BotWidget.Target(gatewayID: gateway, profile: "ops"))
    let look = FaceLook(profile: "ops")
    var directory = BotWidgetDirectory()
    directory.retiredBots = [.init(target: target, name: "Ops", look: look, isPhoto: true)]
    directory = try JSONDecoder().decode(BotWidgetDirectory.self, from: JSONEncoder().encode(directory))
    #expect(directory.bot(target) == nil)
    #expect(directory.cachedBot(target)?.name == "Ops")
    #expect(directory.cachedBot(target)?.look == look)
    #expect(directory.cachedBot(target)?.isPhoto == true)
    directory.forget(gateway: gateway)
    #expect(directory.cachedBot(target) == nil)
}

@Test func widgetReplyKeepsNewestAndClearsForPrivacyOrRemoval() throws {
    let gateway = UUID(), target = try #require(BotWidget.Target(gatewayID: gateway, profile: "default"))
    let date = Date(timeIntervalSince1970: 100)
    let bot = BotWidget(target: target, name: "Hermes", look: FaceLook(profile: "default"), mood: .working, moodAt: date)
    let suite = "BotWidgetTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = BotWidgetReplyStore(defaults: defaults)
    store.write("**Hello** [world](https://example.com)\nNot this line", at: date, target: target, writer: .app, showDetails: .always)
    store.write("Older", at: date.addingTimeInterval(-1), target: target, writer: .app, showDetails: .unlocked)
    #expect(store.read(target: target, showDetails: .always)?.text == "Hello world")
    store.write(String(repeating: "x", count: 200), at: date.addingTimeInterval(1), target: target, writer: .app, showDetails: .unlocked)
    #expect(store.read(target: target, showDetails: .always)?.text.count == 120)
    #expect(bot.idleFallback?.date == date.addingTimeInterval(300))
    #expect(bot.idleFallback?.mood == .idle)
    store.clear(target: target, at: date.addingTimeInterval(2))
    #expect(store.read(target: target, showDetails: .always) == nil)
    store.write("Secret", at: date.addingTimeInterval(3), target: target, writer: .app, showDetails: .never)
    #expect(store.read(target: target, showDetails: .always) == nil)
    store.clearAll(at: date.addingTimeInterval(4))
    #expect(store.read(target: target, showDetails: .always) == nil)
}

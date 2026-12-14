import Foundation

// A board from Hermes Desktop, read for the app to draw (`docs/chat.md` §3). The board is stored by
// the hermes-genui plugin as JSON blocks; this reads them the way Desktop does, so a board looks and
// behaves the same in both: the same layouts and nesting limits, the same send rules, the same form
// message and the same saved ticks. A block the app can't draw keeps its place as text.

/// A whole board: its blocks and the envelope around them.
public struct GenuiBoardDocument: Sendable, Equatable {
    public var blocks: [GenuiBlock]
    public var version: Int?
    public var updatedAt: String?
    public var links: [GenuiBoardLink]
    public var followUps: [GenuiFollowUp]
    public var align: GenuiAlign?
    public var textAlign: GenuiAlign?

    /// At most this many blocks at the top level, and containers this deep, are read.
    public static let maxTopLevel = 40
    public static let maxDepth = 8

    /// The stored board (`GET /blocks/{id}`): a list of blocks, one block, or an envelope object
    /// with `blocks` beside its fields. Nil when nothing in it can be drawn or shown as text.
    public static func read(_ json: JSONValue) -> GenuiBoardDocument? {
        var envelope: JSONValue = json
        var data: JSONValue = json
        // The plugin answers {"blocks": <what was stored>, "stored": …, version…}; what was stored
        // can itself be a list, one block, or an envelope.
        if case .object = json, json["type"]?.stringValue == nil, let stored = json["blocks"] {
            data = stored
            if case .object = stored, stored["type"]?.stringValue == nil, let inner = stored["blocks"] {
                envelope = stored.merging(over: json)
                data = inner
            }
        }
        let raw: [JSONValue]
        switch data {
        case .array(let list): raw = list
        case .object: raw = [data]
        default: return nil
        }
        var reader = GenuiBlockReader()
        var blocks: [GenuiBlock] = []
        for (index, item) in raw.prefix(maxTopLevel).enumerated() {
            blocks += reader.read(item, path: String(index), depth: 0, inTab: false)
        }
        guard !blocks.isEmpty else { return nil }
        let version = envelope["version"]?.doubleValue.flatMap { $0.rounded() == $0 && (1...9999).contains($0) ? Int($0) : nil }
        return GenuiBoardDocument(
            blocks: blocks,
            version: version,
            updatedAt: envelope["updated_at"]?.stringValue.map { String($0.prefix(40)) },
            links: GenuiBoardLink.read(envelope["links"]),
            followUps: GenuiFollowUp.read(envelope["follow_ups"]),
            align: GenuiAlign(envelope["align"]),
            textAlign: GenuiAlign(envelope["text_align"]))
    }

    /// The board's title: its first heading, else its first section's title.
    public var title: String? {
        for block in blocks {
            if case .heading(let text) = block.content { return text }
            if case .section(let title?, _, _) = block.content { return title }
        }
        return nil
    }

    /// The paths of every checklist and calculator, for the state they save.
    public var allBlocks: [GenuiBlock] {
        blocks.flatMap { $0.flattened }
    }
}

extension JSONValue {
    /// This object's fields with `other`'s filling in what it lacks.
    func merging(over other: JSONValue) -> JSONValue {
        guard case .object(var mine) = self, case .object(let theirs) = other else { return self }
        for (key, value) in theirs where mine[key] == nil && key != "blocks" { mine[key] = value }
        return .object(mine)
    }
}

public enum GenuiAlign: String, Sendable, Equatable {
    case left, center, right

    init?(_ json: JSONValue?) {
        guard let text = json?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        self.init(rawValue: text)
    }
}

/// Another board this one points to.
public struct GenuiBoardLink: Sendable, Equatable, Identifiable {
    public var id: String
    public var note: String?

    static func read(_ json: JSONValue?) -> [GenuiBoardLink] {
        guard let list = json?.arrayValue else { return [] }
        var links: [GenuiBoardLink] = []
        for item in list where links.count < 3 {
            let id = (item.stringValue ?? item["id"]?.stringValue)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard TranscriptDirective.isBoardID(id), !links.contains(where: { $0.id == id }) else { continue }
            links.append(GenuiBoardLink(id: id, note: GenuiText.first([item["note"]], max: 80)))
        }
        return links
    }
}

/// A suggested next question under the board. `message` is what goes to the chat.
public struct GenuiFollowUp: Sendable, Equatable, Hashable {
    public var label: String
    public var message: String

    static func read(_ json: JSONValue?) -> [GenuiFollowUp] {
        guard let list = json?.arrayValue else { return [] }
        var items: [GenuiFollowUp] = []
        for item in list where items.count < 4 {
            guard let label = GenuiText.first([item["label"], item["text"]], max: 60),
                  let message = GenuiText.first([item["run"], item["ask"], item["message"]], max: 500),
                  !GenuiSend.actsBeforeTheModel(message) else { continue }
            items.append(GenuiFollowUp(label: label, message: message))
        }
        return items
    }
}

/// One block, with its place in the stored JSON (`"0"`, `"1.children.2"`, `"0.tabs.1.children.0"`),
/// which is also the key its saved state files under.
public struct GenuiBlock: Sendable, Equatable, Identifiable {
    public var path: String
    public var content: Content
    public var align: GenuiAlign?
    public var id: String { path }

    public indirect enum Content: Sendable, Equatable {
        case heading(String)
        case text(String)
        case stat(GenuiStat)
        case kpis([GenuiStat])
        case divider
        case badge(String, tone: GenuiTone)
        case link(String, url: URL)
        case button(String, action: GenuiAction)
        case bar(GenuiBar)
        /// A picture the board points at. The app draws its place and caption and opens the page
        /// on a tap, without loading the picture from a server the board names.
        case image(caption: String?, url: URL?)
        case callout(GenuiCallout)
        case list(GenuiList)
        case progress(GenuiProgress)
        case table(GenuiTable)
        case checklist(GenuiChecklist)
        case actions([GenuiActionItem])
        case tiles([GenuiTile])
        case form(GenuiForm)
        case calculator(GenuiCalculator)
        case section(String?, collapsed: Bool, children: [GenuiBlock])
        case tabs([GenuiTab])
        case row([GenuiBlock])
        case grid([GenuiBlock])
        case columns([GenuiBlock])
        /// A kind the app doesn't draw: its words, shown as text.
        case unsupported(type: String, text: String)
    }

    var flattened: [GenuiBlock] {
        switch content {
        case .section(_, _, let children), .row(let children), .grid(let children), .columns(let children):
            [self] + children.flatMap(\.flattened)
        case .tabs(let tabs): [self] + tabs.flatMap { $0.children.flatMap(\.flattened) }
        default: [self]
        }
    }

    /// The block's type word as Desktop names it.
    public var type: String {
        switch content {
        case .heading: "heading"
        case .text: "text"
        case .stat: "stat"
        case .kpis: "kpis"
        case .divider: "divider"
        case .badge: "badge"
        case .link: "link"
        case .button: "button"
        case .bar: "bar"
        case .image: "image"
        case .callout: "callout"
        case .list: "list"
        case .progress: "progress"
        case .table: "table"
        case .checklist: "checklist"
        case .actions: "actions"
        case .tiles: "tiles"
        case .form: "form"
        case .calculator: "calculator"
        case .section: "section"
        case .tabs: "tabs"
        case .row: "row"
        case .grid: "grid"
        case .columns: "columns"
        case .unsupported(let type, _): type
        }
    }
}

public enum GenuiTone: String, Sendable, Equatable {
    case neutral, good, warn, bad, info, tip

    init(_ json: JSONValue?) {
        switch json?.stringValue?.lowercased() {
        case "good", "positive", "success", "up": self = .good
        case "warn", "warning", "caution": self = .warn
        case "bad", "negative", "danger", "error", "down": self = .bad
        case "info": self = .info
        case "tip": self = .tip
        default: self = .neutral
        }
    }
}

/// What a tap does: send words to the chat (under the send rules), or open a web page.
public enum GenuiAction: Sendable, Equatable, Hashable {
    case send(String)
    case fill(String)
    case open(URL)
}

public struct GenuiStat: Sendable, Equatable {
    public var label: String
    public var value: String
    public var number: Double?
    public var unit: String?
    public var change: Double?
    public var changeInPoints: Bool
    public var invertTone: Bool

    /// The value as it reads, number and unit together.
    public func shown(locale: Locale = .current) -> String {
        if let number { return GenuiNumber.withUnit(number, unit: unit, locale: locale) }
        return [value, unit].compactMap { $0 }.joined(separator: " ")
    }

    public var changeText: String? { GenuiNumber.change(change, points: changeInPoints) }

    /// Whether the change is good news: up is good unless the board says lower is better.
    public var changeIsGood: Bool? {
        guard let change, change != 0 else { return nil }
        return (change > 0) != invertTone
    }
}

public struct GenuiBar: Sendable, Equatable {
    public var label: String
    /// nil when the board wrote the value as null: a figure nobody knows, drawn as an empty track
    /// that reads No data.
    public var value: Double?
    public var max: Double
    public var unit: String?
}

public struct GenuiCallout: Sendable, Equatable {
    public var tone: GenuiTone
    public var title: String?
    public var text: String
}

public struct GenuiList: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var title: String
        public var subtitle: String?
        public var value: String?
        public var action: GenuiAction?
    }
    public var title: String?
    public var ranked: Bool
    public var items: [Item]
}

public struct GenuiProgress: Sendable, Equatable {
    public var title: String?
    public var value: Double
    public var goal: Double
    public var unit: String?
    public var tone: GenuiTone
    public var fraction: Double { goal > 0 ? min(max(value / goal, 0), 1) : 0 }
}

public struct GenuiTable: Sendable, Equatable {
    public struct Column: Sendable, Equatable {
        public var id: String
        public var label: String
        public var numeric: Bool
    }
    public var caption: String?
    public var columns: [Column]
    /// Each row's cells in column order, as they read.
    public var rows: [[String]]
    public var interactive: Bool

    /// What Send says for the picked rows: the caption, the header, then one line a row.
    public func pickedMessage(_ picked: [Int]) -> String {
        var lines = [caption.map { "\($0):" } ?? "Table:", columns.map(\.label).joined(separator: " | ")]
        for index in picked.sorted() where rows.indices.contains(index) {
            lines.append(rows[index].joined(separator: " | "))
        }
        return lines.joined(separator: "\n")
    }
}

public struct GenuiChecklist: Sendable, Equatable {
    public enum ItemState: String, Sendable, Equatable { case pending, active, done, blocked, skipped }
    public struct Item: Sendable, Equatable {
        public var text: String
        public var group: String?
        public var state: ItemState
        public var note: String?
    }
    public var title: String?
    public var numbered: Bool
    public var items: [Item]

    /// The items ticked before anyone touched the board.
    public var startingTicks: Set<Int> {
        Set(items.indices.filter { items[$0].state == .done })
    }
}

public struct GenuiActionItem: Sendable, Equatable, Hashable {
    public var label: String
    public var action: GenuiAction
}

public struct GenuiTile: Sendable, Equatable {
    public var title: String
    public var subtitle: String?
    public var action: GenuiAction?
}

public struct GenuiTab: Sendable, Equatable {
    public var label: String
    public var badge: Int?
    public var children: [GenuiBlock]
}

/// Picks out the first usable text from a list of candidate fields, trimmed and cut to a length.
enum GenuiText {
    static func first(_ candidates: [JSONValue?], max: Int) -> String? {
        for candidate in candidates {
            guard let candidate else { continue }
            let text: String
            switch candidate {
            case .string(let value): text = value
            case .number: text = candidate.displayText
            default: continue
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            return trimmed.count > max ? String(trimmed.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "…" : trimmed
        }
        return nil
    }

    static func list(_ candidates: [JSONValue?]) -> [JSONValue]? {
        candidates.lazy.compactMap { $0?.arrayValue }.first
    }

    /// The words in an arbitrary block, for a block shown as text: titles, labels and texts in
    /// the order they appear, one per line.
    static func words(in json: JSONValue, limit: Int = 600) -> String {
        var lines: [String] = []
        var count = 0
        func walk(_ value: JSONValue, depth: Int) {
            guard depth < 8, count < limit else { return }
            switch value {
            case .object(let object):
                for key in ["title", "label", "name", "text", "subtitle", "caption", "value", "note", "description"] {
                    guard let text = object[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty else { continue }
                    lines.append(text)
                    count += text.count
                }
                for key in object.keys.sorted() {
                    if case .array = object[key] { walk(object[key]!, depth: depth + 1) }
                    if case .object = object[key] { walk(object[key]!, depth: depth + 1) }
                }
            case .array(let list):
                for item in list { walk(item, depth: depth + 1) }
            case .string(let text) where depth > 0:
                lines.append(text)
                count += text.count
            default: break
            }
        }
        walk(json, depth: 0)
        let text = lines.joined(separator: "\n")
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}

/// Reads raw blocks into `GenuiBlock`s with Desktop's layout rules (`blocks/layout/read.ts`).
struct GenuiBlockReader {
    static let wideKinds: Set<String> = [
        "chart", "timeline", "images", "table", "section", "grid", "list", "heatmap", "flip", "progress", "streak",
        "actions", "tiles", "checklist", "calculator", "form",
    ]

    /// How many containers (rows, sections, grids, columns, tabs) enclose the block being read.
    private var nesting = 0

    mutating func read(_ raw: JSONValue, path: String, depth: Int, inTab: Bool) -> [GenuiBlock] {
        guard case .object = raw, let type = raw["type"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased(),
              !type.isEmpty else {
            if let text = raw.stringValue, !text.isEmpty { return [GenuiBlock(path: path, content: .text(text))] }
            return []
        }
        // A hard stop well past what Desktop draws, so a hostile board can't nest without end. It counts
        // every container a block sits in, apart from `depth`, which flattening holds still.
        guard nesting <= GenuiBoardDocument.maxDepth else { return [] }
        let align = GenuiAlign(raw["align"]) ?? GenuiAlign(raw["text_align"])
        switch type {
        case "row", "section", "grid", "columns":
            nesting += 1
            defer { nesting -= 1 }
            return container(raw, type: type, path: path, depth: depth, inTab: inTab)
        case "tabs":
            nesting += 1
            defer { nesting -= 1 }
            return tabs(raw, path: path, depth: depth, inTab: inTab)
        default:
            let content = Self.leaf(raw, type: type)
            return content.map { [GenuiBlock(path: path, content: $0, align: align)] } ?? []
        }
    }

    private mutating func children(_ raw: JSONValue, path: String, depth: Int, inTab: Bool) -> [GenuiBlock] {
        let list = GenuiText.list([raw["children"], raw["items"], raw["blocks"], raw["content"]]) ?? []
        var blocks: [GenuiBlock] = []
        for (index, child) in list.prefix(GenuiBoardDocument.maxTopLevel).enumerated() {
            blocks += read(child, path: "\(path).children.\(index)", depth: depth, inTab: inTab)
        }
        return blocks
    }

    private mutating func container(_ raw: JSONValue, type: String, path: String, depth: Int, inTab: Bool) -> [GenuiBlock] {
        let deepestAllowed = type == "section" || type == "columns" ? 0 : 1
        let flatten = depth > deepestAllowed
        var kids = children(raw, path: path, depth: flatten ? depth : depth + 1, inTab: inTab)
        guard !kids.isEmpty else { return [] }
        let title = GenuiText.first([raw["title"], raw["label"]], max: 60)
        if flatten {
            if type == "section", let title { return [GenuiBlock(path: path, content: .heading(title))] + kids }
            return kids
        }
        switch type {
        case "section":
            let collapsed = raw["collapsed"]?.boolValue == true
            return [GenuiBlock(path: path, content: .section(title ?? (collapsed ? "Details" : nil), collapsed: collapsed, children: kids))]
        case "columns":
            if kids.count == 1 { return kids }
            return [GenuiBlock(path: path, content: .columns(Array(kids.prefix(3))))]
        default:
            if type == "row", kids.contains(where: { Self.wideKinds.contains($0.type) }) { return kids }
            if kids.count == 1 { return kids }
            if type == "row" { return [GenuiBlock(path: path, content: .row(Array(kids.prefix(3))))] }
            kids = Array(kids.prefix(6))
            return [GenuiBlock(path: path, content: .grid(kids))]
        }
    }

    private mutating func tabs(_ raw: JSONValue, path: String, depth: Int, inTab: Bool) -> [GenuiBlock] {
        let list = GenuiText.list([raw["tabs"], raw["items"]]) ?? []
        let flatten = depth > 0 || inTab
        var tabs: [GenuiTab] = []
        for (index, item) in list.enumerated() {
            guard case .object = item, let label = GenuiText.first([item["label"], item["title"]], max: 30) else { continue }
            let tabPath = "\(path).tabs.\(index)"
            let list = GenuiText.list([item["children"], item["items"], item["blocks"], item["content"]]) ?? []
            var kids: [GenuiBlock] = []
            for (childIndex, child) in list.prefix(GenuiBoardDocument.maxTopLevel).enumerated() {
                kids += read(child, path: "\(tabPath).children.\(childIndex)", depth: depth, inTab: true)
            }
            guard !kids.isEmpty else { continue }
            let badge = item["badge"]?.doubleValue.flatMap { $0.rounded() == $0 && (1...999).contains($0) ? Int($0) : nil }
            tabs.append(GenuiTab(label: label, badge: badge, children: kids))
            if flatten { break }
        }
        guard let first = tabs.first else { return [] }
        if flatten || tabs.count == 1 { return first.children }
        return [GenuiBlock(path: path, content: .tabs(Array(tabs.prefix(6))))]
    }

    // MARK: Leaves

    static func leaf(_ raw: JSONValue, type: String) -> GenuiBlock.Content? {
        switch type {
        case "heading":
            return GenuiText.first([raw["text"], raw["title"]], max: 200).map { .heading($0) }
        case "text", "markdown", "paragraph":
            return GenuiText.first([raw["text"], raw["markdown"], raw["content"]], max: 4000).map { .text($0) }
        case "stat":
            return stat(raw).map { .stat($0) }
        case "kpis":
            let items = (GenuiText.list([raw["items"]]) ?? []).prefix(4).compactMap(stat)
            return items.isEmpty ? nil : .kpis(items)
        case "divider":
            return .divider
        case "badge":
            return GenuiText.first([raw["text"], raw["label"]], max: 40).map { .badge($0, tone: GenuiTone(raw["tone"])) }
        case "link":
            guard let url = WebURL.https(raw["url"]?.stringValue) else { return unsupported(raw, type: type) }
            return .link(GenuiText.first([raw["text"], raw["label"]], max: 120) ?? url.host() ?? url.absoluteString, url: url)
        case "button":
            guard let label = GenuiText.first([raw["label"], raw["text"]], max: 60), let action = action(raw) else {
                return unsupported(raw, type: type)
            }
            return .button(label, action: action)
        case "bar":
            let value: Double?
            switch raw["value"] {
            case .null: value = nil
            case let given?: guard let number = given.doubleValue, number.isFinite else { return unsupported(raw, type: type) }
                value = number
            case nil: return unsupported(raw, type: type)
            }
            let max = raw["max"]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? 100
            return .bar(GenuiBar(label: GenuiText.first([raw["label"], raw["title"]], max: 80) ?? "", value: value,
                                 max: max, unit: GenuiText.first([raw["unit"]], max: 12)))
        case "image":
            let url = [raw["url"], raw["src"], raw["image"]].lazy.compactMap { WebURL.https($0?.stringValue) }.first
            let caption = GenuiText.first([raw["caption"], raw["alt"], raw["title"]], max: 120)
            guard url != nil || caption != nil else { return nil }
            return .image(caption: caption, url: url)
        case "callout":
            guard let text = GenuiText.first([raw["text"], raw["body"]], max: 2000) else { return unsupported(raw, type: type) }
            return .callout(GenuiCallout(tone: GenuiTone(raw["tone"]), title: GenuiText.first([raw["title"]], max: 80), text: text))
        case "list":
            return list(raw) ?? unsupported(raw, type: type)
        case "progress":
            return progress(raw) ?? unsupported(raw, type: type)
        case "table":
            return table(raw) ?? unsupported(raw, type: type)
        case "checklist":
            return checklist(raw) ?? unsupported(raw, type: type)
        case "actions":
            // Up to three buttons, as Desktop draws them. A button whose message would run a
            // command (/, @ or !) is never drawn: the plugin refuses it, so a board carrying one
            // didn't come through its checks.
            let items = (GenuiText.list([raw["items"], raw["actions"]]) ?? []).compactMap { item -> GenuiActionItem? in
                guard let label = GenuiText.first([item["label"], item["text"]], max: 60), let action = action(item) else { return nil }
                switch action {
                case .send(let words), .fill(let words): if GenuiSend.actsBeforeTheModel(words) { return nil }
                case .open: break
                }
                return GenuiActionItem(label: label, action: action)
            }.prefix(3)
            return items.isEmpty ? unsupported(raw, type: type) : .actions(Array(items))
        case "tiles":
            let items = (GenuiText.list([raw["items"]]) ?? []).prefix(12).compactMap { item -> GenuiTile? in
                guard let title = GenuiText.first([item["title"], item["label"]], max: 60) else { return nil }
                return GenuiTile(title: title, subtitle: GenuiText.first([item["subtitle"]], max: 120), action: action(item))
            }
            return items.isEmpty ? unsupported(raw, type: type) : .tiles(Array(items))
        case "form":
            return GenuiForm.read(raw).map { .form($0) } ?? unsupported(raw, type: type)
        case "calculator":
            return GenuiCalculator.read(raw).map { .calculator($0) } ?? unsupported(raw, type: type)
        case "simulate":
            return GenuiCalculator.readSimulation(raw).map { .calculator($0) } ?? unsupported(raw, type: type)
        default:
            return unsupported(raw, type: type)
        }
    }

    static func unsupported(_ raw: JSONValue, type: String) -> GenuiBlock.Content? {
        let text = GenuiText.words(in: raw)
        return text.isEmpty ? nil : .unsupported(type: type, text: text)
    }

    /// `run` sends, `ask` or `fill` fills the composer, `url` opens a web page.
    static func action(_ raw: JSONValue) -> GenuiAction? {
        if let run = GenuiText.first([raw["run"], raw["message"]], max: 2000) { return .send(run) }
        if let ask = GenuiText.first([raw["ask"], raw["fill"]], max: 2000) { return .fill(ask) }
        if let url = WebURL.https(raw["url"]?.stringValue) { return .open(url) }
        return nil
    }

    static func stat(_ raw: JSONValue) -> GenuiStat? {
        guard let label = GenuiText.first([raw["label"], raw["title"], raw["name"]], max: 60),
              let valueJSON = raw["value"] else { return nil }
        let number: Double? = if case .number(let n) = valueJSON, n.isFinite { n } else { nil }
        guard let value = GenuiText.first([valueJSON], max: 40) else { return nil }
        let unit = GenuiText.first([raw["unit"]], max: 12)
        var change = raw["change"]?.doubleValue
        var points = raw["change_unit"]?.stringValue == "pt"
        if let number, let previous = raw["previous"]?.doubleValue, previous.isFinite {
            // As Desktop: a percentage's change is in points, anything else is a share of before.
            if unit == "%" {
                change = number - previous
                points = true
            } else if previous != 0 {
                change = (number - previous) / abs(previous) * 100
                points = false
            }
        }
        return GenuiStat(label: label, value: value, number: number, unit: unit, change: change,
                         changeInPoints: points, invertTone: raw["invert_tone"]?.boolValue == true)
    }

    static func list(_ raw: JSONValue) -> GenuiBlock.Content? {
        let items = (GenuiText.list([raw["items"]]) ?? []).prefix(12).compactMap { item -> GenuiList.Item? in
            if let text = item.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
                return GenuiList.Item(title: text)
            }
            guard let title = GenuiText.first([item["title"], item["label"], item["text"]], max: 120) else { return nil }
            return GenuiList.Item(title: title, subtitle: GenuiText.first([item["subtitle"]], max: 160),
                                  value: GenuiText.first([item["value"]], max: 40), action: action(item))
        }
        guard !items.isEmpty else { return nil }
        return .list(GenuiList(title: GenuiText.first([raw["title"]], max: 80), ranked: raw["ranked"]?.boolValue == true,
                               items: Array(items)))
    }

    static func progress(_ raw: JSONValue) -> GenuiBlock.Content? {
        guard let value = raw["value"]?.doubleValue, value.isFinite else { return nil }
        let goal = (raw["goal"] ?? raw["max"])?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? 100
        return .progress(GenuiProgress(title: GenuiText.first([raw["title"], raw["label"]], max: 80), value: value, goal: goal,
                                       unit: GenuiText.first([raw["unit"]], max: 12), tone: GenuiTone(raw["tone"])))
    }

    static func table(_ raw: JSONValue) -> GenuiBlock.Content? {
        let rawColumns = (GenuiText.list([raw["columns"]]) ?? []).prefix(8)
        var columns: [GenuiTable.Column] = []
        for (index, column) in rawColumns.enumerated() {
            if let label = GenuiText.first([column], max: 40) {
                columns.append(.init(id: String(index), label: label, numeric: false))
            } else if let label = GenuiText.first([column["label"], column["id"]], max: 40) {
                let kind = column["kind"]?.stringValue ?? "text"
                columns.append(.init(id: column["id"]?.stringValue ?? String(index), label: label,
                                     numeric: ["number", "currency", "percent", "bar"].contains(kind)))
            }
        }
        guard !columns.isEmpty else { return nil }
        let rows = (GenuiText.list([raw["rows"]]) ?? []).prefix(30).compactMap { row -> [String]? in
            if let cells = row.arrayValue {
                return columns.indices.map { cells.indices.contains($0) ? cellText(cells[$0]) : "" }
            }
            guard let cells = row["cells"] ?? (row["type"] == nil ? row : nil) else { return nil }
            return columns.map { cellText(cells[$0.id] ?? .null) }
        }
        guard !rows.isEmpty else { return nil }
        return .table(GenuiTable(caption: GenuiText.first([raw["caption"], raw["title"]], max: 80), columns: columns,
                                 rows: Array(rows), interactive: raw["interactive"]?.boolValue == true))
    }

    static func cellText(_ cell: JSONValue) -> String {
        switch cell {
        case .string(let text): text
        case .number: cell.displayText
        case .bool(let flag): flag ? "Yes" : "No"
        case .object: GenuiText.first([cell["text"], cell["value"], cell["label"]], max: 120) ?? ""
        default: ""
        }
    }

    static func checklist(_ raw: JSONValue) -> GenuiBlock.Content? {
        let items = (GenuiText.list([raw["items"]]) ?? []).prefix(40).compactMap { item -> GenuiChecklist.Item? in
            if let text = GenuiText.first([item], max: 200) { return .init(text: text, state: .pending) }
            guard let text = GenuiText.first([item["text"], item["label"], item["title"]], max: 200) else { return nil }
            var state = GenuiChecklist.ItemState.pending
            switch item["state"]?.stringValue?.lowercased() {
            case "done", "complete", "completed": state = .done
            case "active": state = .active
            case "blocked": state = .blocked
            case "skipped": state = .skipped
            default: break
            }
            if item["done"]?.boolValue == true { state = .done }
            return .init(text: text, group: GenuiText.first([item["group"]], max: 40), state: state,
                         note: GenuiText.first([item["note"]], max: 200))
        }
        guard !items.isEmpty else { return nil }
        return .checklist(GenuiChecklist(title: GenuiText.first([raw["title"]], max: 80),
                                         numbered: raw["numbered"]?.boolValue == true, items: Array(items)))
    }
}

extension GenuiChecklist.Item {
    init(text: String, state: GenuiChecklist.ItemState) {
        self.init(text: text, group: nil, state: state, note: nil)
    }
}

extension GenuiList.Item {
    init(title: String) {
        self.init(title: title, subtitle: nil, value: nil, action: nil)
    }
}

/// A web address a board may open: https only.
enum WebURL {
    static func https(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), let url = URL(string: text),
              url.scheme?.lowercased() == "https", url.host()?.isEmpty == false else { return nil }
        return url
    }
}

// MARK: - Sending

/// Genui's send rules (`host/actions.ts`): what a tap on a board may put in the chat by itself.
public enum GenuiSend {
    /// Longer than this, words go to the composer for the person to send.
    public static let maxSent = 120

    public enum Route: Sendable, Equatable {
        /// Sent to the chat as the person's message.
        case send
        /// Put in the composer; the person presses Send.
        case draft
        /// Put in the composer because it would act before the model reads it (a slash command,
        /// an @-reference, a shell line).
        case blocked
    }

    /// Where these words go. `fill` (an ask or a tile that fills the composer) only ever drafts;
    /// `force` (a tapped follow-up, picked table rows) lifts the length rule, never the guard.
    public static func route(_ text: String, fill: Bool = false, force: Bool = false) -> Route {
        if actsBeforeTheModel(text) { return .blocked }
        if fill { return .draft }
        if !force, text.count > maxSent { return .draft }
        return .send
    }

    /// Words Hermes would act on before the model reads them: a slash command, an @-reference that
    /// attaches files or pages, or a shell line. Hidden characters in front don't hide them.
    public static func actsBeforeTheModel(_ text: String) -> Bool {
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            switch scalar.properties.generalCategory {
            case .format, .control: return false
            default: return true
            }
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = visible.first, "/@!".contains(first) { return true }
        return visible.contains(atReference)
    }

    // `@word:` (an @-reference with a value, like `@url:` or `@file:`), or `@diff` / `@staged`.
    nonisolated(unsafe) static let atReference = /@\w[\w-]*:|@(?:diff|staged)\b/

    /// What the board says after a tap: Desktop's messages, in the app's own punctuation.
    public static func resultWords(_ route: Route?) -> String {
        switch route {
        case .send: "Sent to chat."
        case .draft: "In the composer. Press Send."
        case .blocked: "Not sent by itself. It's in the composer: press Send."
        case nil: "Couldn't send. Nothing was sent or kept."
        }
    }
}

// MARK: - Forms

public struct GenuiForm: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable { case select, radio, checkbox, text, slider }

    public struct Option: Sendable, Equatable, Hashable {
        public var value: String
        public var label: String
    }

    public struct Field: Sendable, Equatable, Identifiable {
        public var id: String
        public var kind: Kind
        public var label: String
        public var group: String?
        public var required: Bool
        public var options: [Option]
        public var placeholder: String?
        public var multiline: Bool
        public var min: Double
        public var max: Double
        public var step: Double
        public var unit: String?
        public var startingValue: GenuiForm.Value
    }

    public enum Value: Sendable, Equatable, Hashable {
        case none
        case text(String)
        case choice(String)
        case choices([String])
        case number(Double)
    }

    public var id: String
    public var title: String?
    public var submit: String
    public var fields: [Field]

    static let kindNames: [String: Kind] = [
        "select": .select, "dropdown": .select, "radio": .radio, "choice": .radio, "checkbox": .checkbox,
        "checkboxes": .checkbox, "multi": .checkbox, "multiselect": .checkbox, "text": .text, "input": .text,
        "textarea": .text, "slider": .slider, "range": .slider,
    ]

    static func read(_ raw: JSONValue) -> GenuiForm? {
        guard let rawFields = GenuiText.list([raw["fields"], raw["inputs"], raw["questions"]]) else { return nil }
        var fields: [Field] = []
        for item in rawFields {
            guard fields.count < 12, let field = readField(item), !fields.contains(where: { $0.id == field.id }) else { continue }
            fields.append(field)
        }
        guard !fields.isEmpty else { return nil }
        let title = GenuiText.first([raw["title"], raw["label"]], max: 80)
        let given = GenuiText.first([raw["id"], raw["name"]], max: 40)
        let slug = (title ?? "").lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let id = given ?? (slug.isEmpty ? "form-1" : String(slug.prefix(40)))
        return GenuiForm(id: id, title: title, submit: GenuiText.first([raw["submit"], raw["button"]], max: 30) ?? "Send",
                         fields: fields)
    }

    static func readField(_ item: JSONValue) -> Field? {
        guard case .object = item,
              let id = GenuiText.first([item["id"], item["name"]], max: 40),
              id.wholeMatch(of: /[A-Za-z_][\w-]{0,39}/) != nil, !["__proto__", "constructor", "prototype"].contains(id),
              let named = (item["kind"] ?? item["type"])?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased(),
              let kind = kindNames[named] else { return nil }
        let label = GenuiText.first([item["label"], item["title"], item["question"]], max: 100) ?? id
        var field = Field(id: id, kind: kind, label: label, group: GenuiText.first([item["group"], item["section"]], max: 40),
                          required: item["required"]?.boolValue == true, options: [], placeholder: nil, multiline: false,
                          min: 0, max: 100, step: 1, unit: nil, startingValue: .none)
        switch kind {
        case .text:
            field.placeholder = GenuiText.first([item["placeholder"], item["hint"]], max: 120)
            field.multiline = named == "textarea" || item["multiline"]?.boolValue == true
            if let value = GenuiText.first([item["value"], item["default"]], max: 2000) { field.startingValue = .text(value) }
        case .slider:
            let min = item["min"]?.doubleValue.flatMap { $0.isFinite ? $0 : nil } ?? 0
            let max = item["max"]?.doubleValue.flatMap { $0.isFinite && $0 > min ? $0 : nil } ?? Swift.max(min + 1, 100)
            let step = item["step"]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? GenuiCalculator.niceStep((max - min) / 100)
            field.min = min
            field.max = max
            field.step = step
            field.unit = GenuiText.first([item["unit"]], max: 12)
            let given = (item["value"] ?? item["default"])?.doubleValue ?? min
            field.startingValue = .number(GenuiCalculator.onStep(given, min: min, max: max, step: step))
        case .select, .radio, .checkbox:
            var options: [Option] = []
            for option in (GenuiText.list([item["options"], item["choices"]]) ?? []) where options.count < 60 {
                let value = GenuiText.first([option], max: 100)
                    ?? GenuiText.first([option["value"], option["id"], option["label"]], max: 100)
                guard let value, !options.contains(where: { $0.value == value }) else { continue }
                let label = option.stringValue == nil ? GenuiText.first([option["label"], option["name"]], max: 100) ?? value : value
                options.append(Option(value: value, label: label))
            }
            guard !options.isEmpty else { return nil }
            field.options = options
            let values = Set(options.map(\.value))
            if kind == .checkbox {
                let given = item["value"].map { $0.arrayValue ?? [$0] } ?? []
                var ticked: [String] = []
                for value in given.compactMap({ GenuiText.first([$0], max: 100) }) where values.contains(value) && !ticked.contains(value) {
                    ticked.append(value)
                }
                field.startingValue = .choices(ticked)
            } else if let given = GenuiText.first([item["value"], item["default"]], max: 100), values.contains(given) {
                field.startingValue = .choice(given)
            }
        }
        return field
    }

    public var startingValues: [String: Value] {
        Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.startingValue) })
    }

    /// Send is offered once every required field has an answer.
    public func canSend(_ values: [String: Value]) -> Bool {
        fields.allSatisfy { !$0.required || Self.hasValue(values[$0.id] ?? .none) }
    }

    static func hasValue(_ value: Value) -> Bool {
        switch value {
        case .none: false
        case .number: true
        case .choices(let list): !list.isEmpty
        case .text(let text), .choice(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// What Send puts in the chat: one plain message the model reads like anything typed.
    ///
    ///     Form: Weekend (trip)
    ///     — The basics —
    ///     Where: Beach
    ///     Notes: (none)
    public func answerMessage(_ values: [String: Value], locale: Locale = .current) -> String {
        var lines = [title.map { "Form: \($0) (\(id))" } ?? "Form: \(id)"]
        for (index, field) in fields.enumerated() {
            if let group = field.group, index == 0 || fields[index - 1].group != group { lines.append("— \(group) —") }
            let words = Self.answerWords(field, values[field.id] ?? .none, locale: locale)
            lines.append("\(field.label): \(words.isEmpty ? "(none)" : words)")
        }
        return lines.joined(separator: "\n")
    }

    static func answerWords(_ field: Field, _ value: Value, locale: Locale) -> String {
        guard hasValue(value) else { return "" }
        func label(_ value: String) -> String { field.options.first { $0.value == value }?.label ?? value }
        switch value {
        case .none: return ""
        case .number(let number): return GenuiNumber.withUnit(number, unit: field.unit, locale: locale)
        case .text(let text):
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " / ")
        case .choice(let choice): return label(choice)
        case .choices(let choices): return choices.map(label).joined(separator: ", ")
        }
    }
}

// MARK: - Calculators

public struct GenuiCalculator: Sendable, Equatable {
    public struct Input: Sendable, Equatable, Identifiable {
        public var id: String
        public var label: String
        public var min: Double
        public var max: Double
        public var step: Double
        public var value: Double
        public var unit: String?
    }

    public struct Output: Sendable, Equatable {
        public var label: String
        public var formula: String
        public var unit: String?
    }

    public var title: String?
    public var inputs: [Input]
    public var outputs: [Output]
    /// Fixed numbers the formulas use (a simulation's `values`); the sliders can't move them.
    public var constants: [String: Double] = [:]

    static func read(_ raw: JSONValue) -> GenuiCalculator? {
        var inputs: [Input] = []
        for item in GenuiText.list([raw["inputs"], raw["sliders"]]) ?? [] where inputs.count < 6 {
            guard let id = GenuiText.first([item["id"], item["name"], item["key"]], max: 24),
                  id.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,23}/) != nil, !GenuiFormula.isHelper(id),
                  !inputs.contains(where: { $0.id == id }) else { continue }
            let given = (item["value"] ?? item["default"])?.doubleValue.flatMap { $0.isFinite ? $0 : nil }
            let min = item["min"]?.doubleValue.flatMap { $0.isFinite ? $0 : nil } ?? 0
            let fallbackMax = given.map { $0 > min ? $0 * 2 : 100 } ?? 100
            let max = item["max"]?.doubleValue.flatMap { $0.isFinite && $0 > min ? $0 : nil } ?? Swift.max(fallbackMax, min + 1)
            let step = item["step"]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? niceStep((max - min) / 100)
            inputs.append(Input(id: id, label: GenuiText.first([item["label"], item["title"]], max: 40) ?? id, min: min, max: max,
                                step: step, value: Swift.min(max, Swift.max(min, given ?? min)),
                                unit: GenuiText.first([item["unit"]], max: 12)))
        }
        var outputs: [Output] = []
        for item in GenuiText.list([raw["outputs"], raw["results"]]) ?? [] where outputs.count < 6 {
            guard let label = GenuiText.first([item["label"], item["title"], item["name"]], max: 60),
                  let formula = GenuiText.first([item["formula"], item["expr"], item["value"]], max: GenuiFormula.maxLength) else { continue }
            outputs.append(Output(label: label, formula: formula, unit: GenuiText.first([item["unit"]], max: 12)))
        }
        guard !inputs.isEmpty, !outputs.isEmpty else { return nil }
        return GenuiCalculator(title: GenuiText.first([raw["title"]], max: 80), inputs: inputs, outputs: outputs)
    }

    /// A simulation (`simulate`): formulas played over time, which Desktop animates. The app draws
    /// it as a calculator: a slider for the time, one for each of its inputs, and each pile's
    /// formula worked out where they stand. Time starts at its end, so the results read as the
    /// outcome.
    static func readSimulation(_ raw: JSONValue) -> GenuiCalculator? {
        let t = raw["t"]
        guard let time = GenuiText.first([t?["name"]], max: 24), time.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,23}/) != nil,
              !GenuiFormula.isHelper(time), let to = t?["to"]?.doubleValue, to.isFinite, to > 0 else { return nil }
        let step = t?["step"]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? 1
        var constants: [String: Double] = [:]
        if case .object(let values)? = raw["values"] {
            for (name, value) in values.sorted(by: { $0.key < $1.key }).prefix(8) where name != time && name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,23}/) != nil
                && !GenuiFormula.isHelper(name) {
                if let number = value.doubleValue, number.isFinite { constants[name] = number }
            }
        }
        var raw = raw
        if case .object(var object) = raw {
            let sliders = (GenuiText.list([object["inputs"]]) ?? []).prefix(4).filter { item in
                let name = GenuiText.first([item["name"], item["id"]], max: 24)
                return name != time && name.map { constants[$0] == nil } ?? false
            }
            let timeSlider = JSONValue.object(["id": .string(time), "label": t?["label"] ?? t?["unit"] ?? .string(time),
                                               "min": .number(0), "max": .number(to), "step": .number(step), "value": .number(to)])
            object["inputs"] = .array([timeSlider] + sliders)
            let piles = (GenuiText.list([raw["view"]?["piles"], raw["view"]?["series"]]) ?? []).prefix(3)
            object["outputs"] = .array(piles.map { pile in
                var output: [String: JSONValue] = ["label": pile["name"] ?? .null, "formula": pile["formula"] ?? .null]
                if let unit = object["unit"] { output["unit"] = unit }
                return .object(output)
            })
            raw = .object(object)
        }
        guard var calculator = read(raw) else { return nil }
        calculator.constants = constants
        return calculator
    }

    public var startingValues: [String: Double] {
        Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0.value) })
    }

    /// Each output's value for these inputs, nil where it can't be worked out.
    public func results(_ values: [String: Double]) -> [Double?] {
        // A fixed value wins over anything saved under its name: no slider moves it.
        let all = startingValues.merging(values) { _, new in new }.merging(constants) { _, fixed in fixed }
        return outputs.map { GenuiFormula.evaluate($0.formula, values: all) }
    }

    /// A step that reads well: 1, 2 or 5 times a power of ten, near the rough size given.
    public static func niceStep(_ rough: Double) -> Double {
        guard rough > 0, rough.isFinite else { return 1 }
        let power = pow(10, (log10(rough)).rounded(.down))
        let scaled = rough / power
        let nice: Double = scaled < 1.5 ? 1 : scaled < 3.5 ? 2 : scaled < 7.5 ? 5 : 10
        return nice * power
    }

    public static func onStep(_ value: Double, min: Double, max: Double, step: Double) -> Double {
        let inRange = Swift.min(max, Swift.max(min, value))
        guard step > 0 else { return inRange }
        let snapped = min + ((inRange - min) / step).rounded() * step
        return Swift.min(max, Swift.max(min, snapped))
    }
}

// MARK: - Saved state

/// What a board keeps between visits (`GET`/`PUT /blocks/{id}/state`), shared with Hermes Desktop.
///
/// Checklist ticks file under the checklist's path, as a list of ticked item numbers, the same as
/// Desktop on a board without living keys. Calculator values file under `app:<path>`, a key only
/// the app writes and Desktop keeps as it is. A save puts back every key the app didn't change.
public struct GenuiBoardState: Sendable, Equatable {
    public static let limit = 20 * 1024
    public var values: [String: JSONValue]

    public init(_ values: [String: JSONValue] = [:]) { self.values = values }

    /// A board Desktop has moved to living keys (`k:…`) files ticks by a key the app can't work
    /// out, so the app leaves them alone and starts from the board's own.
    public var isLiving: Bool { values.keys.contains { $0.hasPrefix("k:") } }

    public func ticks(at path: String, count: Int) -> Set<Int>? {
        guard !isLiving, let list = values[path]?.arrayValue else { return nil }
        return Set(list.compactMap { $0.doubleValue }.filter { $0.rounded() == $0 && $0 >= 0 && $0 < Double(count) }.map { Int($0) })
    }

    public func settingTicks(_ ticks: Set<Int>, at path: String) -> GenuiBoardState {
        var copy = self
        copy.values[path] = .array(ticks.sorted().map { .number(Double($0)) })
        return copy
    }

    public func calculatorValues(at path: String) -> [String: Double] {
        guard case .object(let object) = values["app:" + path] else { return [:] }
        return object.compactMapValues { $0.doubleValue.flatMap { $0.isFinite ? $0 : nil } }
    }

    public func settingCalculatorValues(_ numbers: [String: Double], at path: String) -> GenuiBoardState {
        var copy = self
        copy.values["app:" + path] = .object(numbers.mapValues { .number($0) })
        return copy
    }

    /// The state as the body of a save, or nil when it's over the plugin's limit.
    public var encoded: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(JSONValue.object(["state": .object(values)])), data.count <= Self.limit else { return nil }
        return data
    }
}

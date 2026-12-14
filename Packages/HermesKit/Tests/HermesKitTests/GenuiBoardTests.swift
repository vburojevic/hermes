import Foundation
@testable import HermesKit
import Testing

// Boards drawn in the app (`docs/chat.md` §3): reading a stored board the way Hermes Desktop does,
// its send rules, its form message, its saved state and the plugin's routes.
struct GenuiBoardTests {
    private static func board(_ text: String) -> GenuiBoardDocument? {
        JSONValue.parse(text).flatMap(GenuiBoardDocument.read)
    }

    private static let en = Locale(identifier: "en_US")

    // MARK: - The envelope

    @Test func readsAListOfBlocks() throws {
        let doc = try #require(Self.board(#"{"blocks":[{"type":"heading","text":"Trip"},{"type":"text","text":"Hi"}],"stored":true}"#))
        #expect(doc.blocks.map(\.type) == ["heading", "text"])
        #expect(doc.blocks.map(\.path) == ["0", "1"])
        #expect(doc.title == "Trip")
        #expect(doc.version == nil)
    }

    @Test func readsAnEnvelopeAndItsFields() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":{"align":"center","text_align":"left","version":2,"updated_at":"2026-12-09T18:40:00Z",
          "links":["0a1b2c3d",{"id":"ffffffff","note":"Older plan"},"NOT-AN-ID","11111111","22222222"],
          "follow_ups":[{"label":"Cheaper","run":"Find a cheaper train"},{"label":"Shell","run":"/reset"},
                        {"text":"Ask","ask":"What else?"},{"label":"No message"}],
          "blocks":[{"type":"text","text":"Body"}]},"stored":true}
        """#))
        #expect(doc.version == 2)
        #expect(doc.updatedAt == "2026-12-09T18:40:00Z")
        #expect(doc.align == .center)
        #expect(doc.textAlign == .left)
        #expect(doc.links.map(\.id) == ["0a1b2c3d", "ffffffff", "11111111"])
        #expect(doc.links[1].note == "Older plan")
        #expect(doc.followUps == [GenuiFollowUp(label: "Cheaper", message: "Find a cheaper train"),
                                  GenuiFollowUp(label: "Ask", message: "What else?")])
    }

    @Test func aLoneBlockIsAListOfOne() throws {
        let doc = try #require(Self.board(#"{"blocks":{"type":"text","text":"Only"}}"#))
        #expect(doc.blocks.count == 1)
    }

    @Test func aVersionOutOfRangeIsLeftOut() throws {
        #expect(Self.board(#"{"blocks":[{"type":"divider"}],"version":0}"#)?.version == nil)
        #expect(Self.board(#"{"blocks":[{"type":"divider"}],"version":1.5}"#)?.version == nil)
        #expect(Self.board(#"{"blocks":[{"type":"divider"}],"version":10000}"#)?.version == nil)
        #expect(Self.board(#"{"blocks":[{"type":"divider"}],"version":9999}"#)?.version == 9999)
    }

    @Test func nothingDrawableReadsAsNil() {
        #expect(Self.board(#"{"blocks":[]}"#) == nil)
        #expect(Self.board(#"{"blocks":[{"type":"text","text":"  "}]}"#) == nil)
        #expect(Self.board(#"{"markdown":"x"}"#) == nil)
    }

    @Test func atMostFortyTopLevelBlocks() throws {
        let many = (0..<55).map { #"{"type":"text","text":"Line \#($0)"}"# }.joined(separator: ",")
        let doc = try #require(Self.board(#"{"blocks":[\#(many)]}"#))
        #expect(doc.blocks.count == GenuiBoardDocument.maxTopLevel)
    }

    @Test func nestingPastTheLimitIsCutOff() throws {
        // A leaf inside eight containers is kept; inside nine it is dropped, even though nested
        // sections flatten into headings and never draw that deep.
        func nested(_ levels: Int) -> String {
            var raw = #"{"type":"text","text":"Deep"}"#
            for level in 0..<levels {
                let type = ["section", "grid", "row", "tabs"][level % 4]
                raw = type == "tabs"
                    ? #"{"type":"tabs","tabs":[{"label":"T","children":[\#(raw),{"type":"text","text":"x"}]}]}"#
                    : #"{"type":"\#(type)","title":"S","children":[\#(raw),{"type":"text","text":"x"}]}"#
            }
            return #"{"blocks":[\#(raw)]}"#
        }
        func hasDeep(_ doc: GenuiBoardDocument) -> Bool {
            doc.allBlocks.contains { if case .text("Deep") = $0.content { true } else { false } }
        }
        #expect(hasDeep(try #require(Self.board(nested(GenuiBoardDocument.maxDepth)))))
        #expect(!hasDeep(try #require(Self.board(nested(GenuiBoardDocument.maxDepth + 1)))))
        #expect(!hasDeep(try #require(Self.board(nested(40)))))
    }

    // MARK: - Layouts

    @Test func aSectionHoldsItsChildren() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"section","title":"Days","collapsed":true,"children":[{"type":"text","text":"A"},{"type":"text","text":"B"}]}]}
        """#))
        guard case .section(let title, let collapsed, let kids) = doc.blocks[0].content else {
            Issue.record("expected a section")
            return
        }
        #expect(title == "Days")
        #expect(collapsed)
        #expect(kids.map(\.path) == ["0.children.0", "0.children.1"])
    }

    @Test func aFoldedSectionWithoutATitleIsDetails() throws {
        let doc = try #require(Self.board(#"{"blocks":[{"type":"section","collapsed":true,"items":[{"type":"text","text":"A"}]}]}"#))
        guard case .section(let title, _, _) = doc.blocks[0].content else {
            Issue.record("expected a section")
            return
        }
        #expect(title == "Details")
    }

    @Test func aSectionInASectionFlattensToAHeading() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"section","title":"Outer","children":[
          {"type":"section","title":"Inner","children":[{"type":"text","text":"A"}]}]}]}
        """#))
        guard case .section(_, _, let kids) = doc.blocks[0].content else {
            Issue.record("expected a section")
            return
        }
        #expect(kids.map(\.type) == ["heading", "text"])
        #expect(kids[1].path == "0.children.0.children.0")
    }

    @Test func aRowHoldingAWideBlockLaysItsChildrenOut() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"row","children":[{"type":"stat","label":"A","value":1},{"type":"table","columns":["x"],"rows":[["1"]]}]}]}
        """#))
        #expect(doc.blocks.map(\.type) == ["stat", "table"])
    }

    @Test func aRowOfOneIsItsChild() throws {
        let doc = try #require(Self.board(#"{"blocks":[{"type":"row","children":[{"type":"badge","text":"New"}]}]}"#))
        #expect(doc.blocks.map(\.type) == ["badge"])
    }

    @Test func rowsKeepThreeAndGridsSix() throws {
        let stats = (0..<8).map { #"{"type":"stat","label":"S\#($0)","value":\#($0)}"# }.joined(separator: ",")
        let doc = try #require(Self.board(#"{"blocks":[{"type":"row","children":[\#(stats)]},{"type":"grid","children":[\#(stats)]}]}"#))
        guard case .row(let row) = doc.blocks[0].content, case .grid(let grid) = doc.blocks[1].content else {
            Issue.record("expected a row and a grid")
            return
        }
        #expect(row.count == 3)
        #expect(grid.count == 6)
    }

    @Test func tabsKeepTheirLabelsBadgesAndPaths() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"tabs","tabs":[
          {"label":"Days","badge":3,"children":[{"type":"text","text":"D"}]},
          {"title":"Costs","badge":0,"children":[{"type":"checklist","items":["Book"]}]},
          {"label":"Empty","children":[]}]}]}
        """#))
        guard case .tabs(let tabs) = doc.blocks[0].content else {
            Issue.record("expected tabs")
            return
        }
        #expect(tabs.map(\.label) == ["Days", "Costs"])
        #expect(tabs.map(\.badge) == [3, nil])
        #expect(tabs[1].children[0].path == "0.tabs.1.children.0")
    }

    @Test func tabsInsideAContainerShowTheirFirstTab() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"section","title":"S","children":[{"type":"tabs","tabs":[
          {"label":"One","children":[{"type":"text","text":"First"}]},{"label":"Two","children":[{"type":"text","text":"Second"}]}]}]}]}
        """#))
        guard case .section(_, _, let kids) = doc.blocks[0].content else {
            Issue.record("expected a section")
            return
        }
        #expect(kids.count == 1)
        #expect(kids[0].content == .text("First"))
    }

    @Test func kindsTheAppDoesntDrawKeepTheirWords() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"include","title":"Shared plan"},{"type":"chart","title":"Spend","series":[{"label":"Food"}]},
                   {"type":"image","url":"https://example.com/a.png"}]}
        """#))
        #expect(doc.blocks.map(\.type) == ["include", "chart", "image"])
        guard case .unsupported(_, let text) = doc.blocks[1].content else {
            Issue.record("expected text")
            return
        }
        #expect(text == "Spend\nFood")
    }

    @Test func linksAndButtonsOpenOnlyWebPages() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"link","text":"Site","url":"https://example.com"},{"type":"link","text":"App","url":"hermesapp://x"},
                   {"type":"button","label":"Go","url":"file:///etc"},{"type":"button","label":"Ask","run":"Plan day 2"}]}
        """#))
        #expect(doc.blocks[0].content == .link("Site", url: URL(string: "https://example.com")!))
        #expect(doc.blocks[1].type == "link")
        if case .unsupported = doc.blocks[1].content {} else { Issue.record("a hermesapp link isn't drawn as a link") }
        #expect(doc.blocks[3].content == .button("Ask", action: .send("Plan day 2")))
    }

    // MARK: - Blocks

    @Test func aStatWorksOutItsChangeFromBefore() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"kpis","items":[{"label":"Spend","value":1100,"previous":1000,"unit":"€"},
                                           {"label":"Rate","value":4.1,"previous":5,"unit":"%"},
                                           {"label":"Given","value":"12","change":-3}]}]}
        """#))
        guard case .kpis(let stats) = doc.blocks[0].content else {
            Issue.record("expected kpis")
            return
        }
        #expect(stats[0].changeText == "▲ 10.0%")
        #expect(stats[0].shown(locale: Self.en) == "€1,100")
        #expect(stats[1].changeText == "▼ 0.9 pt")
        #expect(stats[1].changeIsGood == false)
        #expect(stats[2].changeText == "▼ 3.0%")
        #expect(stats[2].shown() == "12")
    }

    @Test func tablesReadBothShapesAndBuildThePickMessage() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"table","caption":"Trains","interactive":true,
          "columns":[{"id":"time","label":"Time"},{"id":"price","label":"Price","kind":"currency"}],
          "rows":[{"cells":{"time":"08:10","price":42}},{"time":"09:40","price":38.5},["ignored"]]}]}
        """#))
        guard case .table(let table) = doc.blocks[0].content else {
            Issue.record("expected a table")
            return
        }
        #expect(table.columns.map(\.numeric) == [false, true])
        #expect(table.rows == [["08:10", "42"], ["09:40", "38.5"], ["ignored", ""]])
        #expect(table.pickedMessage([1, 0]) == "Trains:\nTime | Price\n08:10 | 42\n09:40 | 38.5")
    }

    @Test func checklistsKnowWhatWasDone() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"checklist","title":"Before you go","items":["Passport",{"text":"Tickets","done":true},{"text":"Bag","state":"active"}]}]}
        """#))
        guard case .checklist(let list) = doc.blocks[0].content else {
            Issue.record("expected a checklist")
            return
        }
        #expect(list.items.map(\.state) == [.pending, .done, .active])
        #expect(list.startingTicks == [1])
    }

    @Test func calculatorsWorkOutTheirOutputs() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"calculator","title":"Loan","inputs":[
          {"id":"amount","label":"Amount","min":0,"max":500000,"value":200000,"unit":"$"},
          {"id":"rate","label":"Rate","min":1,"max":15,"step":0.1,"value":6,"unit":"%"},
          {"id":"years","label":"Years","min":1,"max":30,"value":20},{"id":"round","label":"Not allowed"}],
          "outputs":[{"label":"Monthly","formula":"emi(amount, rate, years)","unit":"$"},{"label":"Bad","formula":"amount / 0"}]}]}
        """#))
        guard case .calculator(let calc) = doc.blocks[0].content else {
            Issue.record("expected a calculator")
            return
        }
        #expect(calc.inputs.map(\.id) == ["amount", "rate", "years"])
        let results = calc.results([:])
        #expect(results[0].map { ($0 * 100).rounded() / 100 } == 1432.86)
        #expect(results[1] == nil)
        #expect(calc.results(["years": 10])[0].map { $0.rounded() } == 2220)
    }

    @Test func aBarWithANullValueReadsAsNoData() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"bar","label":"Spent","value":null,"max":100},{"type":"bar","label":"Saved","value":40,"max":100},
                   {"type":"bar","label":"Missing","max":100}]}
        """#))
        guard case .bar(let unknown) = doc.blocks[0].content, case .bar(let known) = doc.blocks[1].content else {
            Issue.record("expected two bars")
            return
        }
        #expect(unknown.value == nil)
        #expect(known.value == 40)
        if case .unsupported = doc.blocks[2].content {} else { Issue.record("a bar without a value isn't drawn as a bar") }
    }

    @Test func actionsKeepThreeAndNeverACommand() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"actions","items":[{"label":"Reset","run":"/reset"},{"label":"Mention","run":"@helper go"},
          {"label":"Shell","fill":"!ls"},{"label":"One","run":"Plan day 1"},{"label":"Two","fill":"Plan day 2"},
          {"label":"Site","url":"https://example.com"},{"label":"Four","run":"Plan day 4"}]}]}
        """#))
        guard case .actions(let items) = doc.blocks[0].content else {
            Issue.record("expected actions")
            return
        }
        #expect(items.map(\.label) == ["One", "Two", "Site"])
        #expect(items[1].action == .fill("Plan day 2"))
    }

    @Test func anImageKeepsItsCaptionAndOnlyAWebAddress() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"image","url":"https://example.com/a.png","caption":"The view"},
                   {"type":"image","src":"http://example.com/b.png","alt":"Plain web"},
                   {"type":"image","url":"file:///etc/passwd"}]}
        """#))
        #expect(doc.blocks.count == 2)
        #expect(doc.blocks[0].content == .image(caption: "The view", url: URL(string: "https://example.com/a.png")!))
        #expect(doc.blocks[1].content == .image(caption: "Plain web", url: nil))
    }

    @Test func aSimulationReadsAsACalculatorAtItsEnd() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"simulate","title":"Savings","unit":"$",
          "t":{"name":"t","to":10,"step":1,"unit":"years"},
          "inputs":[{"name":"rate","label":"Rate","min":1,"max":15,"value":10,"unit":"%"}],
          "values":{"P":1000},
          "view":{"kind":"chart","piles":[{"name":"Simple","formula":"P * (1 + rate / 100 * t)"},
                                          {"name":"Compound","formula":"P * (1 + rate / 100) ^ t"}]}}]}
        """#))
        guard case .calculator(let calc) = doc.blocks[0].content else {
            Issue.record("expected a calculator")
            return
        }
        #expect(doc.blocks[0].type == "calculator")
        #expect(calc.title == "Savings")
        #expect(calc.inputs.map(\.id) == ["t", "rate"])
        #expect(calc.inputs[0].label == "years")
        #expect(calc.inputs[0].value == 10)
        #expect(calc.inputs[0].max == 10)
        #expect(calc.constants == ["P": 1000])
        #expect(calc.outputs.map(\.label) == ["Simple", "Compound"])
        #expect(calc.outputs.map(\.unit) == ["$", "$"])
        let results = calc.results([:])
        #expect(results[0] == 2000)
        #expect(results[1].map { $0.rounded() } == 2594)
        #expect(calc.results(["t": 0]) == [1000, 1000])
        // A slider can't stand in for a fixed value.
        #expect(calc.results(["P": 1])[0] == 2000)
    }

    @Test func aSimulationWithoutATimeIsText() throws {
        let doc = try #require(Self.board(#"""
        {"blocks":[{"type":"simulate","title":"Savings","view":{"piles":[{"name":"Simple","formula":"1"}]}}]}
        """#))
        if case .unsupported = doc.blocks[0].content {} else { Issue.record("a simulation without t isn't drawn") }
    }

    // MARK: - Formulas and numbers

    @Test(arguments: [
        ("1 + 2 * 3", 7.0), ("2 ^ 3 ^ 2", 512), ("-(4 - 6)", 2), ("max(1, 9, 3)", 9), ("if(a > 2, 10, 20)", 10),
        ("round(2.346, 2)", 2.35), ("round(-2.5)", -2), ("pct(25, 200)", 12.5), ("(a >= 3) == 1", 1),
    ])
    func formulasEvaluate(formula: String, expected: Double) {
        #expect(GenuiFormula.evaluate(formula, values: ["a": 3]) == expected)
    }

    @Test(arguments: ["1 / 0", "unknown + 1", "1 +", "((1)", "round(1, 2, 3)", String(repeating: "1+", count: 200) + "1"])
    func formulasThatCantBeWorkedOut(formula: String) {
        #expect(GenuiFormula.evaluate(formula, values: [:]) == nil)
    }

    @Test func ifWorksOutOnlyTheBranchItPicks() {
        #expect(GenuiFormula.evaluate("if(1, 5, 1 / 0)", values: [:]) == 5)
    }

    @Test func numbersReadTheWayDesktopWritesThem() {
        #expect(GenuiNumber.withUnit(1234.6, unit: "$", locale: Self.en) == "$1,235")
        #expect(GenuiNumber.withUnit(12.5, unit: "$", locale: Self.en) == "$12.5")
        #expect(GenuiNumber.withUnit(4.25, unit: "%", locale: Self.en) == "4.25%")
        #expect(GenuiNumber.withUnit(1, unit: "years", locale: Self.en) == "1 year")
        #expect(GenuiNumber.withUnit(3, unit: "years", locale: Self.en) == "3 years")
        #expect(GenuiNumber.withUnit(1.2, unit: "₹Cr", locale: Self.en) == "₹1.2 Cr")
        #expect(GenuiNumber.withUnit(-40, unit: "€", locale: Self.en) == "-€40")
    }

    // MARK: - Sending

    @Test(arguments: [
        ("Find a cheaper train", false, false, GenuiSend.Route.send),
        ("Find a cheaper train", true, false, .draft),
        (String(repeating: "a", count: 121), false, false, .draft),
        (String(repeating: "a", count: 121), false, true, .send),
        (String(repeating: "a", count: 120), false, false, .send),
        ("/reset", false, true, .blocked),
        ("@file:notes.md summarise", false, false, .blocked),
        ("!rm -rf ~", true, false, .blocked),
        ("\u{200B}/model gpt", false, false, .blocked),
        ("  \n/help", false, false, .blocked),
        ("Look at @diff please", false, false, .blocked),
        ("Email me at someone@example", false, false, .send),
    ])
    func sendRules(text: String, fill: Bool, force: Bool, route: GenuiSend.Route) {
        #expect(GenuiSend.route(text, fill: fill, force: force) == route)
    }

    @Test func eachRouteHasItsWords() {
        #expect(GenuiSend.resultWords(.send) == "Sent to chat.")
        #expect(GenuiSend.resultWords(.draft) == "In the composer. Press Send.")
        #expect(GenuiSend.resultWords(.blocked) == "Not sent by itself. It's in the composer: press Send.")
        #expect(GenuiSend.resultWords(nil) == "Couldn't send. Nothing was sent or kept.")
    }

    // MARK: - Forms

    private static let formJSON = #"""
    {"blocks":[{"type":"form","title":"Weekend trip","fields":[
      {"id":"where","kind":"radio","label":"Where","group":"The basics","options":[{"value":"beach","label":"Beach"},"City","City"],"required":true},
      {"id":"budget","type":"range","label":"Budget","min":0,"max":1000,"step":50,"value":420,"unit":"$"},
      {"id":"extras","kind":"checkbox","label":"Extras","group":"Extras","options":["Car","Hotel","Tours"],"value":["Hotel","Spa"]},
      {"id":"notes","kind":"textarea","label":"Notes","group":"Extras"},
      {"id":"bad id","kind":"text"},{"id":"color","kind":"select","options":[]}]}]}
    """#

    @Test func aFormReadsItsFields() throws {
        let doc = try #require(Self.board(Self.formJSON))
        guard case .form(let form) = doc.blocks[0].content else {
            Issue.record("expected a form")
            return
        }
        #expect(form.id == "weekend-trip")
        #expect(form.fields.map(\.id) == ["where", "budget", "extras", "notes"])
        #expect(form.fields[0].options.map(\.value) == ["beach", "City"])
        #expect(form.fields[1].startingValue == .number(400))
        #expect(form.fields[2].startingValue == .choices(["Hotel"]))
        #expect(form.fields[3].multiline)
        #expect(!form.canSend(form.startingValues))
    }

    @Test func aFormSendsOnePlainMessage() throws {
        let doc = try #require(Self.board(Self.formJSON))
        guard case .form(let form) = doc.blocks[0].content else {
            Issue.record("expected a form")
            return
        }
        var values = form.startingValues
        values["where"] = .choice("beach")
        values["notes"] = .text("  Quiet place\n\nnear water ")
        #expect(form.canSend(values))
        #expect(form.answerMessage(values, locale: Self.en) == """
        Form: Weekend trip (weekend-trip)
        — The basics —
        Where: Beach
        Budget: $400
        — Extras —
        Extras: Hotel
        Notes: Quiet place / near water
        """)
        values["extras"] = .choices([])
        values["notes"] = .text("   ")
        #expect(form.answerMessage(values, locale: Self.en).hasSuffix("Extras: (none)\nNotes: (none)"))
    }

    @Test func aFormWithoutATitleIsNamedByItsID() throws {
        let doc = try #require(Self.board(#"{"blocks":[{"type":"form","fields":[{"id":"a","kind":"text","label":"A"}]}]}"#))
        guard case .form(let form) = doc.blocks[0].content else {
            Issue.record("expected a form")
            return
        }
        #expect(form.answerMessage([:]) == "Form: form-1\nA: (none)")
    }

    // MARK: - Saved state

    @Test func ticksAndSliderValuesKeepOtherKeys() throws {
        let state = GenuiBoardState(["0.tabs.1.children.0": .array([.number(2), .number(0), .number(9)]), "theirs": .string("kept")])
        #expect(state.ticks(at: "0.tabs.1.children.0", count: 3) == [0, 2])
        let changed = state.settingTicks([1, 0], at: "0.tabs.1.children.0").settingCalculatorValues(["rate": 6.5], at: "2")
        #expect(changed.values["0.tabs.1.children.0"] == .array([.number(0), .number(1)]))
        #expect(changed.values["theirs"] == .string("kept"))
        #expect(changed.calculatorValues(at: "2") == ["rate": 6.5])
    }

    @Test func aLivingBoardKeepsItsOwnTicks() {
        let state = GenuiBoardState(["k:abc": .array([.number(0)]), "0": .array([.number(1)])])
        #expect(state.isLiving)
        #expect(state.ticks(at: "0", count: 3) == nil)
    }

    @Test func aStateOverTheLimitIsRefused() {
        let big = GenuiBoardState(["x": .string(String(repeating: "a", count: GenuiBoardState.limit))])
        #expect(big.encoded == nil)
        #expect(GenuiBoardState(["x": .string("a")]).encoded != nil)
    }

    // MARK: - The plugin's routes

    private static func json(_ status: Int, _ text: String) -> LoopbackServer.Answer {
        .page(status, "application/json", Data(text.utf8))
    }

    @Test func readsABoardItsVersionsAndItsState() async throws {
        let server = try await LoopbackServer.start { line, _ in
            if line.hasPrefix("GET /api/plugins/hermes-genui/blocks/670759fe/versions") {
                return Self.json(200, #"{"versions":[{"version":2,"updated_at":"2026-12-09","saved_at":1765300000,"current":true},{"version":1}]}"#)
            }
            if line.hasPrefix("GET /api/plugins/hermes-genui/blocks/670759fe/state") {
                return Self.json(200, #"{"state":{"0":[1]}}"#)
            }
            if line.hasPrefix("PUT /api/plugins/hermes-genui/blocks/670759fe/state") { return Self.json(200, #"{"ok":true}"#) }
            if line.hasPrefix("GET /api/plugins/hermes-genui/blocks/670759fe") {
                return Self.json(200, #"{"blocks":[{"type":"text","text":"Hi"}],"stored":true,"version":2}"#)
            }
            return Self.json(404, #"{"detail":"Not Found"}"#)
        }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        #expect(try await client.genuiBoard(id: "670759fe", profile: "travel")?.version == 2)
        _ = try await client.genuiBoard(id: "670759fe", version: 1, profile: nil)
        let versions = try await client.genuiBoardVersions(id: "670759fe", profile: nil)
        #expect(versions.map(\.version) == [2, 1])
        #expect(versions[0].current)
        let state = try await client.genuiBoardState(id: "670759fe", profile: nil)
        #expect(state.ticks(at: "0", count: 2) == [1])
        try await client.saveGenuiBoardState(id: "670759fe", state: state.settingTicks([0, 1], at: "0"), profile: "travel")
        #expect(server.requests == [
            "GET /api/plugins/hermes-genui/blocks/670759fe?profile=travel HTTP/1.1",
            "GET /api/plugins/hermes-genui/blocks/670759fe?version=1 HTTP/1.1",
            "GET /api/plugins/hermes-genui/blocks/670759fe/versions HTTP/1.1",
            "GET /api/plugins/hermes-genui/blocks/670759fe/state HTTP/1.1",
            "PUT /api/plugins/hermes-genui/blocks/670759fe/state?profile=travel HTTP/1.1",
        ])
    }

    @Test func aStateNotYetSavedIsEmpty() async throws {
        let server = try await LoopbackServer.start { _, _ in Self.json(200, "{}") }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        #expect(try await client.genuiBoardState(id: "670759fe", profile: nil) == GenuiBoardState())
    }

    @Test func aStateTooBigIsNeverSent() async throws {
        let server = try await LoopbackServer.start { _, _ in Self.json(200, #"{"ok":true}"#) }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        let big = GenuiBoardState(["x": .string(String(repeating: "a", count: GenuiBoardState.limit))])
        do {
            try await client.saveGenuiBoardState(id: "670759fe", state: big, profile: nil)
            Issue.record("expected a refusal")
        } catch {
            #expect(GenuiBoard.unavailable(error) == .stateTooBig)
        }
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: [
        (413, #"{"error":"state too big"}"#, GenuiBoard.Unavailable.stateTooBig),
        (400, #"{"error":"body must be {\"state\": {...}}"}"#, .invalid),
        (404, #"{"error":"not found"}"#, .gone),
        (404, #"{"error":"no version 7 of this board"}"#, .noVersion),
        (500, #"{"detail":"Internal Server Error"}"#, .failed),
    ] as [(Int, String, GenuiBoard.Unavailable)])
    func eachStateRefusalHasItsReason(status: Int, body: String, reason: GenuiBoard.Unavailable) async throws {
        let server = try await LoopbackServer.start { _, _ in Self.json(status, body) }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("x"))
        do {
            try await client.saveGenuiBoardState(id: "670759fe", state: GenuiBoardState(), profile: nil)
            Issue.record("expected a refusal")
        } catch {
            #expect(GenuiBoard.unavailable(error) == reason)
        }
    }
}

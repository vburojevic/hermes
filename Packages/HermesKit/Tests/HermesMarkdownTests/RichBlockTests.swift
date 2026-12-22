import CoreGraphics
import Foundation
import Testing
@testable import HermesMarkdown

@Suite("Display math")
struct DisplayMathTests {
    private func blocks(_ source: String) -> [MarkdownBlock] {
        MarkdownDocument(parsing: source).blocks
    }

    @Test func dollarsOnOneLineBecomeAFormula() {
        #expect(blocks("Area:\n\n$$\\pi r^2$$\n\nDone.") == [
            .paragraph([.text("Area:")]),
            .codeBlock(language: "math", code: "\\pi r^2"),
            .paragraph([.text("Done.")]),
        ])
    }

    @Test func formulaOverSeveralLines() {
        let source = "$$\n\\sum_{i=1}^{n} i\n= \\frac{n(n+1)}{2}\n$$"
        #expect(blocks(source) == [.codeBlock(language: "math", code: "\\sum_{i=1}^{n} i\n= \\frac{n(n+1)}{2}")])
    }

    @Test func bracketsWork() {
        #expect(blocks("\\[\nx^2\n\\]") == [.codeBlock(language: "math", code: "x^2")])
        #expect(blocks("\\[ a + b \\]") == [.codeBlock(language: "math", code: "a + b")])
    }

    @Test func unclosedFormulaStaysText() {
        let fenced = DisplayMath.fencing("$$\nx^2 + y^2")
        #expect(fenced == "$$\nx^2 + y^2")
    }

    @Test func blankLineEndsTheSearch() {
        let source = "$$\nx\n\ny\n$$"
        #expect(DisplayMath.fencing(source) == source)
    }

    @Test func codeFencesAreLeftAlone() {
        let source = "```\n$$x$$\n```"
        #expect(DisplayMath.fencing(source) == source)
        let tilde = "~~~sh\necho $$\n$$y$$\n~~~"
        #expect(DisplayMath.fencing(tilde) == tilde)
    }

    @Test func pricesStayText() {
        let source = "It costs $5 and $10, or $$ if you are in a hurry."
        #expect(DisplayMath.fencing(source) == source)
        #expect(blocks(source).first == .paragraph([.text(source)]))
    }

    @Test func backticksInsideGetALongerFence() {
        let fenced = DisplayMath.fencing("$$\n\\text{```}\n$$")
        #expect(fenced.hasPrefix("````math\n"))
        #expect(blocks("$$\n\\text{```}\n$$") == [.codeBlock(language: "math", code: "\\text{```}")])
    }

    @Test func indentedFourSpacesIsNotAFormula() {
        let source = "    $$x$$"
        #expect(DisplayMath.fencing(source) == source)
    }
}

@Suite("Rich blocks")
struct RichBlockTests {
    @Test func languagesPickTheBlock() {
        #expect(RichBlock(language: "math", code: " x ") == .math("x"))
        #expect(RichBlock(language: "Mermaid", code: "graph TD\nA-->B") == .diagram("graph TD\nA-->B"))
        #expect(RichBlock(language: "svg", code: "<svg viewBox=\"0 0 1 1\"></svg>") == .svg("<svg viewBox=\"0 0 1 1\"></svg>"))
        #expect(RichBlock(language: nil, code: "<svg/>") == .svg("<svg/>"))
        #expect(RichBlock(language: "swift", code: "let x = 1") == nil)
        #expect(RichBlock(language: "math", code: "   ") == nil)
        #expect(RichBlock(language: nil, code: "plain text") == nil)
    }

    @Test func blocksThatFallBackToCodeKeepTheirCardsName() {
        #expect(CodeHighlighter.displayName(for: "svg") == "SVG")
        #expect(CodeHighlighter.displayName(for: "Mermaid") == "Mermaid")
        #expect(CodeHighlighter.displayName(for: "latex") == "LaTeX")
    }

    @Test func largeSVGIsLeftForTheInspector() {
        let big = "<svg>" + String(repeating: "<rect/>", count: 400) + "</svg>"
        #expect(!RichBlock.isInlineSVG(big))
        #expect(RichBlock(language: "svg", code: big) == nil)
    }

    @Test func inlineSVGNeedsOneWholeElement() {
        #expect(RichBlock.isInlineSVG("<?xml version=\"1.0\"?>\n<svg width=\"4\"></svg>"))
        #expect(!RichBlock.isInlineSVG("<svgfoo></svgfoo>"))
        #expect(!RichBlock.isInlineSVG("<svg><rect/>"))
        #expect(!RichBlock.isInlineSVG("<div><svg></svg></div>"))
    }

    @Test func svgWrittenIntoTheReplyBecomesABlock() {
        let source = "Here:\n\n<svg viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>\n\nThat's it."
        let blocks = MarkdownDocument(parsing: source).blocks
        #expect(blocks.count == 3)
        guard case .codeBlock(let language, let code) = blocks[1] else {
            Issue.record("expected a code block, got \(blocks[1])")
            return
        }
        #expect(language == "svg")
        #expect(code.contains("<circle"))
    }

    @Test func otherHTMLStaysHTML() {
        let blocks = MarkdownDocument(parsing: "<div>hi</div>").blocks
        #expect(blocks == [.html("<div>hi</div>")])
    }
}

@Suite("SVG sanitizer")
struct SVGSanitizerTests {
    @Test func keepsDrawing() throws {
        let source = ##"<svg viewBox="0 0 120 60" xmlns="http://www.w3.org/2000/svg"><rect x="1" y="1" width="50" height="20" fill="#f80"/></svg>"##
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(!result.removedSomething)
        #expect(result.svg.contains("<rect"))
        #expect(result.size == CGSize(width: 120, height: 60))
    }

    @Test func removesScriptsAndHandlers() throws {
        let source = #"<svg onload="alert(1)" width="10" height="10"><script>alert(2)</script><circle r="3" onclick="x()"/></svg>"#
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(result.removedSomething)
        #expect(!result.svg.lowercased().contains("script"))
        #expect(!result.svg.lowercased().contains("onload"))
        #expect(!result.svg.lowercased().contains("onclick"))
        #expect(!result.svg.contains("alert"))
        #expect(result.svg.contains("<circle"))
        #expect(result.size == CGSize(width: 10, height: 10))
    }

    @Test func removesEmbeddedPagesAndLinks() throws {
        let source = #"<svg><foreignObject><iframe src="https://example.com"/></foreignObject><a href="https://example.com"><text>go</text></a></svg>"#
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(result.removedSomething)
        #expect(!result.svg.contains("foreignObject"))
        #expect(!result.svg.contains("example.com"))
        #expect(!result.svg.contains("<a"))
    }

    @Test func outsideReferencesGoInsideOnesStay() throws {
        let source = #"<svg><defs><linearGradient id="g"/></defs><rect fill="url(#g)"/><use href="https://example.com/s.svg#x"/><image href="http://example.com/a.png"/></svg>"#
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(result.removedSomething)
        #expect(result.svg.contains("url(#g)"))
        #expect(!result.svg.contains("example.com"))
    }

    @Test func inlinePicturesStay() throws {
        let source = #"<svg><image href="data:image/png;base64,iVBORw0KGgo=" width="1" height="1"/></svg>"#
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(result.svg.contains("data:image/png"))
        let svgInside = #"<svg><image href="data:image/svg+xml;base64,PHN2Zz4=" width="1" height="1"/></svg>"#
        let stripped = try #require(SVGSanitizer.sanitize(svgInside))
        #expect(!stripped.svg.contains("data:image/svg"))
    }

    @Test func stylesThatLoadAreDropped() throws {
        let source = #"<svg><style>@import url(https://example.com/x.css);</style><rect style="fill:url(https://example.com/p)"/></svg>"#
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(result.removedSomething)
        #expect(!result.svg.contains("example.com"))
    }

    @Test func stillPicturesAreKnown() throws {
        let still = try #require(SVGSanitizer.sanitize(#"<svg width="10" height="10"><rect fill="red" width="4" height="4"/></svg>"#))
        #expect(still.isStill)
        let spinning = try #require(SVGSanitizer.sanitize(
            #"<svg><style>@keyframes s { to { transform: rotate(1turn) } } rect { animation: s 1s infinite }</style><rect/></svg>"#))
        #expect(!spinning.isStill)
        let fading = try #require(SVGSanitizer.sanitize(#"<svg><rect style="transition: opacity 1s"/></svg>"#))
        #expect(!fading.isStill)
        let gif = try #require(SVGSanitizer.sanitize(#"<svg><image href="data:image/gif;base64,R0lGOD==" width="1" height="1"/></svg>"#))
        #expect(!gif.isStill)
    }

    /// A 1×1 PNG, and the same with an `acTL` chunk before its image data (an animated PNG).
    static let stillPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=="
    static let animatedPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACGFjVEwAAAACAAAAAPONk3AAAAANSURBVHicY/jPwPAfAAUAAf+JmT0dAAAAAElFTkSuQmCC"

    @Test func stillPNGInsideHoldsStill() throws {
        let source = #"<svg width="10" height="10"><rect width="4" height="4"/><image href="data:image/png;base64,"# + Self.stillPNG + #"" width="1" height="1"/></svg>"#
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(result.svg.contains("data:image/png"))
        #expect(result.isStill)
    }

    @Test func animatedPNGInsideMoves() throws {
        let source = #"<svg><image href="data:image/png;base64,"# + Self.animatedPNG + #"" width="1" height="1"/></svg>"#
        let result = try #require(SVGSanitizer.sanitize(source))
        #expect(result.svg.contains("data:image/png"))
        #expect(!result.isStill)
        // After a still one, too, and with the base64 broken over lines.
        let wrapped = String(Self.animatedPNG.prefix(40)) + "\n" + String(Self.animatedPNG.dropFirst(40))
        let second = #"<svg><image href="data:image/png;base64,"# + Self.stillPNG + #""/><image xlink:href="DATA:image/PNG;base64,"#
            + wrapped + #""/></svg>"#
        let both = try #require(SVGSanitizer.sanitize(second))
        #expect(!both.isStill)
    }

    @Test func unreadablePNGInsideCountsAsMoving() throws {
        // Only a signature, not base64, or not a PNG at all: none can be ruled out as animated.
        for payload in ["base64,iVBORw0KGgo=", "base64,!!!!", "base64,R0lGODlhAQABAAAAACw=", "charset=utf-8,%89PNG"] {
            let result = try #require(SVGSanitizer.sanitize(#"<svg><image href="data:image/png;"# + payload + #""/></svg>"#))
            #expect(!result.isStill, "\(payload)")
        }
    }

    @Test func inlineSVGInsideMoves() throws {
        // The sanitizer drops an inline SVG image, so what is drawn holds still…
        let animated = "PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciPjxzdHlsZT5yZWN0e2FuaW1hdGlvbjpzIDFzIGluZmluaXRlfTwvc3R5bGU+PHJlY3QvPjwvc3ZnPg=="
        let cleaned = try #require(SVGSanitizer.sanitize(#"<svg><image href="data:image/svg+xml;base64,"# + animated + #""/></svg>"#))
        #expect(cleaned.removedSomething)
        #expect(cleaned.isStill)
        // …but a kept one would count as moving, since it can carry its own animation.
        let kept = SVGSanitizer.Result(svg: #"<svg><image href="data:image/svg+xml;base64,"# + animated + #""/></svg>"#,
                                       removedSomething: false, size: nil)
        #expect(!kept.isStill)
    }

    @Test func refusesEntitiesAndBrokenXML() {
        #expect(SVGSanitizer.sanitize(#"<!DOCTYPE svg [<!ENTITY a "aaaa">]><svg>&a;</svg>"#) == nil)
        #expect(SVGSanitizer.sanitize("<svg><rect></svg>") == nil)
        #expect(SVGSanitizer.sanitize("<html></html>") == nil)
    }
}

@Suite("Mermaid parsing")
struct MermaidDiagramTests {
    @Test func readsShapesAndLinks() throws {
        let diagram = try #require(MermaidDiagram.parse("""
        flowchart TD
            A[Ask Hermes] --> B{Needs a tool?}
            B -- yes --> C(Run the tool)
            B -->|no| D([Answer])
            C --> D
        """))
        #expect(diagram.direction == .down)
        #expect(diagram.nodes.map(\.id) == ["A", "B", "C", "D"])
        #expect(diagram.nodes.map(\.shape) == [.box, .decision, .rounded, .stadium])
        #expect(diagram.nodes[1].label == "Needs a tool?")
        #expect(diagram.edges.count == 4)
        #expect(diagram.edges[1].label == "yes")
        #expect(diagram.edges[2].label == "no")
        #expect(diagram.edges.allSatisfy { $0.arrow })
    }

    @Test func chainsAndGroups() throws {
        let diagram = try #require(MermaidDiagram.parse("graph LR\nA & B --> C --> D"))
        #expect(diagram.direction == .right)
        #expect(diagram.edges.map { [$0.from, $0.to] } == [[0, 2], [1, 2], [2, 3]])
    }

    @Test func lineStylesAndArrows() throws {
        let diagram = try #require(MermaidDiagram.parse("graph TD\nA -.-> B\nB ==> C\nC --- D\nD <--> E\nE ~~~ F"))
        #expect(diagram.edges.map(\.style) == [.dotted, .thick, .solid, .solid])
        #expect(diagram.edges[2].arrow == false)
        #expect(diagram.edges[3].backArrow)
        #expect(diagram.nodes.count == 6)
    }

    @Test func quotedLabelsAndEntities() throws {
        let diagram = try #require(MermaidDiagram.parse(#"graph TD; A["Say #quot;hi#quot;<br>twice"]; A-->B((End))"#))
        #expect(diagram.nodes[0].label == "Say \"hi\"\ntwice")
        #expect(diagram.nodes[1].shape == .circle)
    }

    @Test func laterLabelReplacesABareMention() throws {
        let diagram = try #require(MermaidDiagram.parse("graph TD\nA --> B\nB[Build it]"))
        #expect(diagram.nodes[1].label == "Build it")
    }

    @Test func stylingLinesAreSkipped() throws {
        let diagram = try #require(MermaidDiagram.parse("""
        ---
        title: Plan
        ---
        graph TD
        %% a comment
        classDef hot fill:#f80
        A --> B
        class A hot
        style B fill:#eee
        click A "https://example.com"
        subgraph one
        B --> C
        end
        """))
        #expect(diagram.nodes.map(\.id) == ["A", "B", "C"])
        #expect(diagram.edges.count == 2)
    }

    @Test func refusesWhatItCannotDraw() {
        #expect(MermaidDiagram.parse("sequenceDiagram\nA->>B: hi") == nil)
        #expect(MermaidDiagram.parse("graph TD") == nil)
        #expect(MermaidDiagram.parse("graph TD\nA --> ") == nil)
        #expect(MermaidDiagram.parse("graph XY\nA --> B") == nil)
        #expect(MermaidDiagram.parse("graph TD\nA[unclosed --> B") == nil)
    }

    @Test func capsTheSize() {
        let many = (0...MermaidDiagram.maxNodes).map { "N\($0)" }.joined(separator: "\n")
        #expect(MermaidDiagram.parse("graph TD\n" + many) == nil)
        let long = "graph TD\nA[" + String(repeating: "x", count: MermaidDiagram.maxSource) + "]"
        #expect(MermaidDiagram.parse(long) == nil)
    }
}

@Suite("Mermaid layout")
struct MermaidLayoutTests {
    private let node = CGSize(width: 80, height: 30)

    private func layout(_ source: String, label: CGSize? = nil) throws -> (MermaidDiagram, MermaidLayout) {
        let diagram = try #require(MermaidDiagram.parse(source))
        let layout = MermaidLayout(diagram: diagram, nodeSizes: Array(repeating: node, count: diagram.nodes.count),
                                   labelSizes: diagram.edges.map { $0.label == nil ? nil : label })
        return (diagram, layout)
    }

    @Test func ranksGoDown() throws {
        let (_, layout) = try layout("graph TD\nA --> B --> C")
        #expect(layout.frames[0].minY < layout.frames[1].minY)
        #expect(layout.frames[1].minY < layout.frames[2].minY)
        #expect(layout.frames[0].midX == layout.frames[1].midX)
        #expect(layout.routes.count == 2)
        #expect(layout.size.height >= layout.frames[2].maxY)
    }

    @Test func branchesSitSideBySide() throws {
        let (_, layout) = try layout("graph TD\nA --> B\nA --> C")
        #expect(layout.frames[1].minY == layout.frames[2].minY)
        #expect(!layout.frames[1].intersects(layout.frames[2]))
        #expect(abs(layout.frames[2].minX - layout.frames[1].maxX) >= MermaidLayout.nodeGap - 0.5)
    }

    @Test func leftToRightSwapsAxes() throws {
        let (_, layout) = try layout("graph LR\nA --> B")
        #expect(layout.frames[0].maxX < layout.frames[1].minX)
        #expect(layout.frames[0].midY == layout.frames[1].midY)
    }

    @Test func bottomToTopMirrors() throws {
        let (_, layout) = try layout("graph BT\nA --> B")
        #expect(layout.frames[0].minY > layout.frames[1].maxY)
    }

    @Test func cyclesStillLayOut() throws {
        let (_, layout) = try layout("graph TD\nA --> B --> C --> A")
        #expect(layout.frames.count == 3)
        #expect(Set(layout.frames.map(\.minY)).count == 3)
        #expect(layout.routes.count == 3)
    }

    @Test func labelsGetRoom() throws {
        let (_, plain) = try layout("graph TD\nA --> B")
        let (_, labeled) = try layout("graph TD\nA -->|a long label| B", label: CGSize(width: 60, height: 14))
        #expect(labeled.frames[1].minY > plain.frames[1].minY)
        #expect(labeled.routes[0].labelCenter != nil)
        #expect(plain.routes[0].labelCenter == nil)
    }

    @Test func loopBackRunsInALaneBesideTheRow() throws {
        // The shape of the mock's flowchart: a line back from the decision to the first box.
        let (diagram, layout) = try layout(
            "flowchart LR\nbrief[Brief] --> review{Approved?}\nreview -->|Yes| build\nreview -.->|No| brief\nbuild ==> launch",
            label: CGSize(width: 24, height: 14))
        let forward = try #require(layout.routes.first { diagram.edges[$0.edge].to == 1 })
        let back = try #require(layout.routes.first { diagram.edges[$0.edge].to == 0 })
        let row = layout.frames.map(\.maxY).max() ?? 0
        // It leaves and enters from below the row, runs below it, and shares no point with the
        // line going forward between the same boxes.
        #expect(back.points.count == 4)
        #expect(back.points[0].y == layout.frames[1].maxY && back.points[3].y == layout.frames[0].maxY)
        #expect(back.points[1].y > row && back.points[2].y > row)
        #expect(Set(back.points).isDisjoint(with: forward.points))
        // Its words sit on the lane, clear of every box.
        let center = try #require(back.labelCenter)
        #expect(center.y == back.points[1].y)
        let words = CGRect(x: center.x - 12, y: center.y - 7, width: 24, height: 14)
        #expect(layout.frames.allSatisfy { !$0.intersects(words) })
        #expect(CGRect(origin: .zero, size: layout.size).contains(words))
    }

    @Test func loopBackFromAMiddleNodeGoesRoundItsRow() throws {
        // C sits between B and D, so a line from it back to A leaves through the gap above its row.
        let (diagram, layout) = try layout("graph TD\nA --> B & C & D\nC --> A")
        let back = try #require(layout.routes.first { diagram.edges[$0.edge].from == 2 })
        #expect(back.points.first?.y == layout.frames[2].minY)
        #expect(back.points.last?.y == layout.frames[0].maxY)
        let lane = back.points[2].x
        #expect(layout.frames.allSatisfy { $0.maxX < lane })
        let bounds = CGRect(origin: .zero, size: layout.size).insetBy(dx: -0.5, dy: -0.5)
        #expect(back.points.allSatisfy { bounds.contains($0) })
    }

    @Test func everythingFitsInside() throws {
        let (_, layout) = try layout("graph TD\nA --> B & C & D\nB & C --> E")
        let bounds = CGRect(origin: .zero, size: layout.size)
        #expect(layout.frames.allSatisfy { bounds.contains($0) })
        #expect(layout.routes.allSatisfy { $0.points.allSatisfy { bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) } })
    }
}

@Suite("Link cards")
struct LinkCardTests {
    private func card(_ string: String) -> LinkCard? {
        URL(string: string).flatMap(LinkCard.init(url:))
    }

    @Test func youTube() throws {
        let video = try #require(card("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=84"))
        #expect(video.service == .youTube)
        #expect(video.title == "Video · from 1:24")
        #expect(video.address == "youtube.com/watch?v=dQw4w9WgXcQ&t=84")
        #expect(card("https://youtu.be/dQw4w9WgXcQ?t=1m5s")?.title == "Video · from 1:05")
        #expect(card("https://youtube.com/shorts/abc123")?.title == "Short")
        #expect(card("https://www.youtube.com/@hermes")?.title == "Channel · @hermes")
        #expect(card("https://www.youtube.com/playlist?list=PL1")?.title == "Playlist")
        #expect(card("https://www.youtube.com/watch") == nil)
    }

    @Test func vimeoAndBilibili() {
        #expect(card("https://vimeo.com/76979871")?.service == .vimeo)
        #expect(card("https://vimeo.com/76979871")?.title == "Video")
        #expect(card("https://vimeo.com/about") == nil)
        #expect(card("https://www.bilibili.com/video/BV1xx411c7mD?p=2")?.title == "Video · part 2")
        #expect(card("https://b23.tv/abc")?.service == .bilibili)
    }

    @Test func spotifyAndSoundCloud() {
        #expect(card("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")?.title == "Track")
        #expect(card("https://open.spotify.com/intl-de/album/1")?.title == "Album")
        #expect(card("https://open.spotify.com/show/1")?.title == "Podcast")
        #expect(card("https://soundcloud.com/artist")?.title == "Profile")
        #expect(card("https://soundcloud.com/artist/sets/mix")?.title == "Playlist")
        #expect(card("https://soundcloud.com/artist/night-drive")?.title == "Track · night-drive")
        #expect(card("https://soundcloud.com/discover") == nil)
    }

    @Test func gitHub() {
        #expect(card("https://github.com/NousResearch/hermes-agent")?.title == "NousResearch/hermes-agent")
        #expect(card("https://github.com/NousResearch/hermes-agent/pull/42")?.title == "NousResearch/hermes-agent · Pull request 42")
        #expect(card("https://github.com/NousResearch/hermes-agent/issues/7")?.title == "NousResearch/hermes-agent · Issue 7")
        #expect(card("https://github.com/o/r/commit/abcdef1234567")?.title == "o/r · Commit abcdef1")
        #expect(card("https://github.com/settings") == nil)
        #expect(card("https://github.com/") == nil)
    }

    @Test func onlyWebAndKnownServices() {
        #expect(card("http://youtube.com/watch?v=x")?.service == .youTube)
        #expect(card("ftp://youtube.com/watch?v=x") == nil)
        #expect(card("https://example.com/watch?v=x") == nil)
        #expect(card("https://notyoutube.com/watch?v=x") == nil)
    }
}

@Suite("Reply cards")
struct ReplyCardTests {
    @Test func loneImageIsAPicture() {
        #expect(ReplyCard(paragraph: [.image(source: "/out/chart.png", alt: "chart")]) == .picture(source: "/out/chart.png", alt: "chart"))
    }

    @Test func loneLinkToAGatewayFileIsAFile() {
        #expect(ReplyCard(paragraph: [.link(destination: "/out/report.pdf", content: [.text("report.pdf")])])
            == .file(path: "/out/report.pdf", name: "report.pdf"))
        #expect(ReplyCard(paragraph: [.link(destination: "/out/My%20Report.pdf", content: [])])
            == .file(path: "/out/My Report.pdf", name: "My Report.pdf"))
    }

    @Test func loneServiceLinkIsALinkCard() throws {
        let card = try #require(ReplyCard(paragraph: [.link(destination: "https://youtu.be/abc", content: [.text("https://youtu.be/abc")])]))
        guard case .link(let link) = card else {
            Issue.record("expected a link card, got \(card)")
            return
        }
        #expect(link.service == .youTube)
    }

    @Test func linksInSentencesStayLinks() {
        #expect(ReplyCard(paragraph: [.text("See "), .link(destination: "https://youtu.be/abc", content: [.text("this")])]) == nil)
        #expect(ReplyCard(paragraph: [.link(destination: "https://example.com", content: [.text("example")])]) == nil)
        #expect(ReplyCard(paragraph: [.link(destination: "file://evil.example/a.pdf", content: [])]) == nil)
    }

    @Test func autolinkedServiceURLBecomesACard() {
        let blocks = MarkdownDocument(parsing: "https://github.com/NousResearch/hermes-agent").blocks
        guard case .paragraph(let inlines) = blocks.first else {
            Issue.record("expected a paragraph")
            return
        }
        #expect(ReplyCard(paragraph: inlines) != nil)
    }
}

@Suite("Reply file kinds")
struct ReplyFileKindTests {
    @Test func namesKnownKindsByExtension() {
        #expect(ReplyFileKind(path: "/out/brief.pdf").name == "PDF document")
        #expect(ReplyFileKind(path: "/out/launch-plan.DOCX").name == "Word document")
        #expect(ReplyFileKind(path: "/out/budget.xlsx").symbol == "tablecells")
        #expect(ReplyFileKind(path: "/out/site.zip").name == "ZIP archive")
        #expect(ReplyFileKind(path: "/out/notes.odt").name == "Document")
    }

    @Test func unknownExtensionsReadAsTheirExtension() {
        #expect(ReplyFileKind(path: "/out/cover.psd").name == "PSD file")
        #expect(ReplyFileKind(path: "/out/cover.psd").symbol == "doc")
    }

    @Test func metaAddsTheSizeOnceKnown() {
        let kind = ReplyFileKind(path: "/out/brief.pdf")
        #expect(kind.meta(bytes: nil) == "PDF document")
        #expect(kind.meta(bytes: 48_000).hasPrefix("PDF document · 48"))
    }
}

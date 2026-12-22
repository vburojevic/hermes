import Foundation
import Testing
@testable import HermesMarkdown

@Suite("Block-scoped quote and list copy")
struct BlockCopySliceTests {
    @Test func singleQuoteExtractsPlainTextAndRawMarkdown() {
        let source = """
        Intro paragraph.

        > Keep sent questions at the top of the viewport, and keep **one** moving indicator per place.

        After paragraph.
        """
        let document = MarkdownDocument(parsing: source)
        let path = MarkdownBlockPath([.block(1)])
        guard let slice = document.blockCopySlice(at: path) else {
            Issue.record("expected quote slice")
            return
        }
        #expect(slice.kind == .blockQuote)
        #expect(slice.hasMarkdown)
        #expect(slice.fallback == nil)
        #expect(slice.plainText == "Keep sent questions at the top of the viewport, and keep one moving indicator per place.")
        #expect(slice.markdown == "> Keep sent questions at the top of the viewport, and keep **one** moving indicator per place.")
    }

    @Test func multiParagraphQuotePreservesStructureAndInlineFormatting() {
        let source = """
        > First line with `code` and *emphasis*.
        >
        > Second paragraph with [a link](https://example.com/spec) and ~~strike~~.
        """
        let document = MarkdownDocument(parsing: source)
        guard let slice = document.blockCopySlice(at: MarkdownBlockPath([.block(0)])) else {
            Issue.record("expected multi-paragraph quote slice")
            return
        }
        #expect(slice.plainText == "First line with code and emphasis.\n\nSecond paragraph with a link and strike.")
        #expect(slice.markdown == source)
    }

    @Test func nestedQuoteDedentsCleanlyAndStandsAlone() {
        let source = """
        > Outer summary.
        >
        > > Inner **nested** quote line 1
        > > Inner nested quote line 2
        """
        let document = MarkdownDocument(parsing: source)
        let innerPath = MarkdownBlockPath([.block(0), .block(1)])
        guard let inner = document.blockCopySlice(at: innerPath) else {
            Issue.record("expected nested quote slice")
            return
        }
        #expect(inner.kind == .blockQuote)
        #expect(inner.plainText == "Inner nested quote line 1 Inner nested quote line 2")
        #expect(inner.markdown == "> Inner **nested** quote line 1\n> Inner nested quote line 2")
    }

    @Test func unorderedListItemIsolatesSingleItemWithInlineCode() {
        let source = """
        - `@MainActor` is the default isolation for every Xcode app target.
        - Region-based isolation removes most false `Sendable` errors.
        """
        let document = MarkdownDocument(parsing: source)
        let first = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(0)]))
        let second = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(1)]))
        #expect(first?.kind == .listItem(marker: .bullet))
        #expect(first?.plainText == "@MainActor is the default isolation for every Xcode app target.")
        #expect(first?.markdown == "- `@MainActor` is the default isolation for every Xcode app target.")
        #expect(second?.plainText == "Region-based isolation removes most false Sendable errors.")
        #expect(second?.markdown == "- Region-based isolation removes most false `Sendable` errors.")
    }

    @Test func orderedAndTaskListItemsPreserveExactMarkers() {
        let source = """
        3. Third step with **bold**.
        4. Fourth step.

        - [x] Read the migration guide
        - [ ] Update CI to Xcode 27
        """
        let document = MarkdownDocument(parsing: source)
        let fourth = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(1)]))
        let done = document.blockCopySlice(at: MarkdownBlockPath([.block(1), .listItem(0)]))
        let todo = document.blockCopySlice(at: MarkdownBlockPath([.block(1), .listItem(1)]))

        #expect(fourth?.kind == .listItem(marker: .number(4)))
        #expect(fourth?.plainText == "Fourth step.")
        #expect(fourth?.markdown == "4. Fourth step.")

        #expect(done?.kind == .listItem(marker: .checkbox(true)))
        #expect(done?.plainText == "Read the migration guide")
        #expect(done?.markdown == "- [x] Read the migration guide")

        #expect(todo?.kind == .listItem(marker: .checkbox(false)))
        #expect(todo?.plainText == "Update CI to Xcode 27")
        #expect(todo?.markdown == "- [ ] Update CI to Xcode 27")
    }

    @Test func nestedListItemsPreserveParentAndDedentChildren() {
        let source = """
        - Parent item
          - Child one with `code`
          - Child two
            1. Grandchild
        - Sibling
        """
        let document = MarkdownDocument(parsing: source)

        let parent = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(0)]))
        #expect(parent?.plainText == "Parent item\n\n• Child one with code\n• Child two\n\t1. Grandchild")
        #expect(parent?.markdown == "- Parent item\n  - Child one with `code`\n  - Child two\n    1. Grandchild")

        let childTwo = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(0), .block(1), .listItem(1)]))
        #expect(childTwo?.plainText == "Child two\n\n1. Grandchild")
        #expect(childTwo?.markdown == "- Child two\n  1. Grandchild")

        let grandchild = document.blockCopySlice(
            at: MarkdownBlockPath([.block(0), .listItem(0), .block(1), .listItem(1), .block(1), .listItem(0)])
        )
        #expect(grandchild?.kind == .listItem(marker: .number(1)))
        #expect(grandchild?.plainText == "Grandchild")
        #expect(grandchild?.markdown == "1. Grandchild")
    }

    @Test func listItemInsideQuoteAndQuoteInsideListItem() {
        let source = """
        > - First quoted item
        > - Second quoted item

        - Outer item

          > Quoted inside list
          > second line
        """
        let document = MarkdownDocument(parsing: source)

        let quotedItem = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .block(0), .listItem(1)]))
        #expect(quotedItem?.plainText == "Second quoted item")
        #expect(quotedItem?.markdown == "- Second quoted item")

        let quoteInList = document.blockCopySlice(at: MarkdownBlockPath([.block(1), .listItem(0), .block(1)]))
        #expect(quoteInList?.kind == .blockQuote)
        #expect(quoteInList?.plainText == "Quoted inside list second line")
        #expect(quoteInList?.markdown == "> Quoted inside list\n> second line")
    }

    @Test func multibyteUTF8CharactersSliceCleanly() {
        let source = """
        > Café — résumé 🚀 with `naïve` text.

        - Über — 日本語 item with **élan** ✨
        """
        let document = MarkdownDocument(parsing: source)

        let quote = document.blockCopySlice(at: MarkdownBlockPath([.block(0)]))
        #expect(quote?.plainText == "Café — résumé 🚀 with naïve text.")
        #expect(quote?.markdown == "> Café — résumé 🚀 with `naïve` text.")

        let item = document.blockCopySlice(at: MarkdownBlockPath([.block(1), .listItem(0)]))
        #expect(item?.plainText == "Über — 日本語 item with élan ✨")
        #expect(item?.markdown == "- Über — 日本語 item with **élan** ✨")
    }

    @Test func externalReferenceLinkFallsBackInsteadOfCopyingBrokenMarkdown() {
        let source = """
        > Read [the design spec][spec] before implementing.

        [spec]: https://example.com/design
        """
        let document = MarkdownDocument(parsing: source)
        guard let slice = document.blockCopySlice(at: MarkdownBlockPath([.block(0)])) else {
            Issue.record("expected fallback slice")
            return
        }
        #expect(slice.plainText == "Read the design spec before implementing.")
        #expect(!slice.hasMarkdown)
        #expect(slice.markdown == nil)
        #expect(slice.fallback == BlockCopySlice.Fallback(reason: .sourceUnavailable))
        // Assistive actions must match validated availability and never produce a success payload on failure.
        #expect(slice.assistiveActions == [.copyText])
        #expect(slice.copyPayload(for: .copyText)?.text == "Read the design spec before implementing.")
        #expect(slice.copyPayload(for: .copyText)?.receipt == "Copied text")
        #expect(slice.copyPayload(for: .copyMarkdown) == nil)
    }

    @Test func missingSourceAndStreamingReturnExplicitFallbacks() {
        let synthetic = MarkdownDocument(blocks: [.blockQuote([.paragraph([.text("Quoted")])])])
        let syntheticSlice = synthetic.blockCopySlice(at: MarkdownBlockPath([.block(0)]))
        #expect(syntheticSlice?.plainText == "Quoted")
        #expect(syntheticSlice?.markdown == nil)
        #expect(syntheticSlice?.fallback == BlockCopySlice.Fallback(reason: .missingSource))

        let live = MarkdownDocument(parsing: "> Still arriving")
        let streamingSlice = live.blockCopySlice(at: MarkdownBlockPath([.block(0)]), isStreaming: true)
        #expect(streamingSlice?.plainText == "Still arriving")
        #expect(streamingSlice?.markdown == nil)
        #expect(streamingSlice?.fallback == BlockCopySlice.Fallback(reason: .streaming))
    }

    @Test func unsupportedBlocksReturnUnsupportedLookup() {
        let source = """
        # Heading

        Plain paragraph.

        ```swift
        let x = 1
        ```

        | A | B |
        |---|---|
        | 1 | 2 |

        ---

        -\u{20}
        """
        let document = MarkdownDocument(parsing: source)
        for index in 0..<document.blocks.count {
            let lookup = document.blockCopyLookup(at: MarkdownBlockPath([.block(index)]))
            #expect(lookup == .unsupported(BlockCopySlice.Fallback(reason: .unsupportedBlock)))
        }
        // Empty list item is unsupported.
        let emptyItem = document.blockCopyLookup(at: MarkdownBlockPath([.block(5), .listItem(0)]))
        #expect(emptyItem == .unsupported(BlockCopySlice.Fallback(reason: .unsupportedBlock)))
        // Out of bounds path is unsupported.
        #expect(document.blockCopyLookup(at: MarkdownBlockPath([.block(99)])) == .unsupported(BlockCopySlice.Fallback(reason: .unsupportedBlock)))
    }

    @Test func replyPlainTextUnitsTrackCopyAncestorsAndSelectionFallbacks() {
        let source = """
        Intro.

        > Quoted **line** here.

        - First `item`
        - Second item
        """
        let document = MarkdownDocument(parsing: source)
        let units = ReplyPlainText.units(document.blocks)
        #expect(units.count == 4)
        #expect(units[0].copyAncestors.isEmpty)
        #expect(units[1].copyTarget == MarkdownBlockPath([.block(1)]))
        #expect(units[2].copyTarget == MarkdownBlockPath([.block(2), .listItem(0)]))
        #expect(units[3].copyTarget == MarkdownBlockPath([.block(2), .listItem(1)]))

        // Build placed paragraphs matching ReplyText's drawn layout.
        var drawn = ""
        var placed: [ReplyPlainText.Placed] = []
        for unit in units {
            if !drawn.isEmpty { drawn += "\n" }
            let start = (drawn as NSString).length
            let marks = unit.markers.isEmpty ? "" : "\t" + unit.prefix.trimmingCharacters(in: .whitespaces) + "\t"
            drawn += marks + unit.text
            let end = (drawn as NSString).length
            placed.append(.init(unit: unit, range: NSRange(location: start, length: end - start),
                                content: start + (marks as NSString).length, isWhole: false))
        }
        let nsDrawn = drawn as NSString

        // Full selection of quote returns authorized Markdown + plain text.
        let fullQuote = ReplyPlainText.blockCopySlice(
            for: placed[1].range, in: placed, drawn: nsDrawn, hidden: [], document: document
        )
        #expect(fullQuote?.plainText == "Quoted line here.")
        #expect(fullQuote?.markdown == "> Quoted **line** here.")
        #expect(fullQuote?.fallback == nil)

        // Full selection of list item (starting at its content words) returns authorized Markdown.
        let itemContentRange = NSRange(location: placed[2].content, length: NSMaxRange(placed[2].range) - placed[2].content)
        let fullItem = ReplyPlainText.blockCopySlice(
            for: itemContentRange, in: placed, drawn: nsDrawn, hidden: [], document: document
        )
        #expect(fullItem?.plainText == "First item")
        #expect(fullItem?.markdown == "- First `item`")

        // Partial selection inside the quote falls back cleanly to Copy Text only.
        let partialRange = NSRange(location: placed[1].content, length: 6) // "Quoted"
        let partial = ReplyPlainText.blockCopySlice(
            for: partialRange, in: placed, drawn: nsDrawn, hidden: [], document: document
        )
        #expect(partial?.plainText == "Quoted")
        #expect(partial?.markdown == nil)
        #expect(partial?.fallback == BlockCopySlice.Fallback(reason: .partialSelection))

        // Selection spanning quote + first list item falls back to Copy Text only.
        let crossRange = NSRange(location: placed[1].range.location, length: NSMaxRange(placed[2].range) - placed[1].range.location)
        let cross = ReplyPlainText.blockCopySlice(
            for: crossRange, in: placed, drawn: nsDrawn, hidden: [], document: document
        )
        #expect(cross?.markdown == nil)
        #expect(cross?.fallback == BlockCopySlice.Fallback(reason: .partialSelection))
        #expect(cross?.plainText == "Quoted line here.\n\n• First item")
    }

    @Test func displayMathEarlierInDocumentDoesNotBlockQuoteCopy() {
        let source = """
        $$E = mc^2$$

        > Keep the equation **separate** from the quote.
        """
        let document = MarkdownDocument(parsing: source)
        let quote = document.blockCopySlice(at: MarkdownBlockPath([.block(1)]))
        #expect(quote?.plainText == "Keep the equation separate from the quote.")
        #expect(quote?.markdown == "> Keep the equation **separate** from the quote.")
    }

    @Test func repeatedAndSkippedOrderedMarkersKeepOriginalMarkdown() {
        let source = """
        1. First step
        1. Second step with `code`
        5. Skipped fifth step
           1. Nested alpha
           1. Nested beta
           9. Nested skipped
        """
        let document = MarkdownDocument(parsing: source)

        let second = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(1)]))
        #expect(second?.hasMarkdown == true)
        #expect(second?.plainText == "Second step with code")
        #expect(second?.markdown == "1. Second step with `code`")

        let fifth = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(2)]))
        #expect(fifth?.hasMarkdown == true)
        #expect(fifth?.markdown?.hasPrefix("5. Skipped fifth step") == true)

        let nestedBeta = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(2), .block(1), .listItem(1)]))
        #expect(nestedBeta?.hasMarkdown == true)
        #expect(nestedBeta?.plainText == "Nested beta")
        #expect(nestedBeta?.markdown == "1. Nested beta")

        let nestedSkipped = document.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(2), .block(1), .listItem(2)]))
        #expect(nestedSkipped?.hasMarkdown == true)
        #expect(nestedSkipped?.plainText == "Nested skipped")
        #expect(nestedSkipped?.markdown == "9. Nested skipped")
    }

    @Test func visibleSelectionAroundHiddenInlineCodePaddingAuthorizesFullBlock() {
        // Mirrors ReplyText's U+202F hidden padding placed around inline code spans.
        let source = """
        > `code`

        - `alpha` and `beta`
        """
        let document = MarkdownDocument(parsing: source)
        let units = ReplyPlainText.units(document.blocks)
        #expect(units.count == 2)

        // Build drawn string + hidden IndexSet with real U+202F padding on both sides of each code run.
        var drawn = ""
        var hidden = IndexSet()
        var placed: [ReplyPlainText.Placed] = []
        let pad = "\u{202F}"

        func appendInline(_ inlines: [MarkdownInline]) {
            for inline in inlines {
                switch inline {
                case .code(let value):
                    let open = (drawn as NSString).length
                    drawn += pad
                    hidden.insert(open)
                    drawn += value
                    let close = (drawn as NSString).length
                    drawn += pad
                    hidden.insert(close)
                case .text(let value):
                    drawn += value
                default:
                    drawn += inline.plainText
                }
            }
        }

        for unit in units {
            if !drawn.isEmpty { drawn += "\n" }
            let start = (drawn as NSString).length
            let marks = unit.markers.isEmpty ? "" : "\t•\t"
            drawn += marks
            let contentStart = (drawn as NSString).length
            if case .paragraph(let inlines) = unit.content {
                appendInline(inlines)
            } else {
                drawn += unit.text
            }
            let end = (drawn as NSString).length
            placed.append(.init(unit: unit, range: NSRange(location: start, length: end - start),
                                content: contentStart, isWhole: false))
        }
        let nsDrawn = drawn as NSString

        // Quote `code` has hidden U+202F at start and end: selecting ONLY visible "code" must authorize Markdown.
        let quoteVisible = IndexSet(integersIn: placed[0].content..<NSMaxRange(placed[0].range)).subtracting(hidden)
        let quoteRange = NSRange(location: quoteVisible.first!, length: quoteVisible.last! - quoteVisible.first! + 1)
        #expect(nsDrawn.substring(with: quoteRange) == "code")
        let fullQuote = ReplyPlainText.blockCopySlice(
            for: quoteRange, in: placed, drawn: nsDrawn, hidden: hidden, document: document
        )
        #expect(fullQuote?.hasMarkdown == true)
        #expect(fullQuote?.plainText == "code")
        #expect(fullQuote?.markdown == "> `code`")

        // Selecting strictly fewer visible characters ("cod") stays a genuine partial-block fallback.
        let partialQuote = ReplyPlainText.blockCopySlice(
            for: NSRange(location: quoteRange.location, length: 3),
            in: placed, drawn: nsDrawn, hidden: hidden, document: document
        )
        #expect(partialQuote?.hasMarkdown == false)
        #expect(partialQuote?.plainText == "cod")
        #expect(partialQuote?.fallback == BlockCopySlice.Fallback(reason: .partialSelection))

        // List item starting & ending with inline code: selecting visible "alpha" through "beta" authorizes Markdown.
        let itemVisible = IndexSet(integersIn: placed[1].content..<NSMaxRange(placed[1].range)).subtracting(hidden)
        let itemRange = NSRange(location: itemVisible.first!, length: itemVisible.last! - itemVisible.first! + 1)
        let fullItem = ReplyPlainText.blockCopySlice(
            for: itemRange, in: placed, drawn: nsDrawn, hidden: hidden, document: document
        )
        #expect(fullItem?.hasMarkdown == true)
        #expect(fullItem?.plainText == "alpha and beta")
        #expect(fullItem?.markdown == "- `alpha` and `beta`")
    }

    @Test func largeListUsesPrebuiltIndexWithoutReparsingWholeDocumentPerItem() {
        let count = 60
        let source = (1...count).map { "\($0). Step number \($0) with `code_\($0)`" }.joined(separator: "\n")
        let document = MarkdownDocument(parsing: source)
        #expect(document.hasPrebuiltBlockCopyIndex == true)

        for i in 0..<count {
            let path = MarkdownBlockPath([.block(0), .listItem(i)])
            #expect(document.hasCopyableBlock(at: path) == true)
            let slice = document.blockCopySlice(at: path)
            #expect(slice?.hasMarkdown == true)
            #expect(slice?.assistiveActions == [.copyText, .copyMarkdown])
            #expect(slice?.plainText == "Step number \(i + 1) with code_\(i + 1)")
            #expect(slice?.markdown == "\(i + 1). Step number \(i + 1) with `code_\(i + 1)`")
        }
    }

    @Test func depthLimitedQuoteFallsBackInsteadOfAuthorizingTransformedSource() {
        let deepLine = String(repeating: ">", count: MarkdownDocument.maxQuoteDepth + 1) + " Deep quote"
        let source = deepLine + "\n\n> Untouched **normal** quote."
        let document = MarkdownDocument(parsing: source)

        guard let deepSlice = document.blockCopySlice(at: MarkdownBlockPath([.block(0)])) else {
            Issue.record("expected fallback slice for depth-clamped quote")
            return
        }
        #expect(deepSlice.plainText == "Deep quote")
        #expect(deepSlice.hasMarkdown == false)
        #expect(deepSlice.markdown == nil)
        #expect(deepSlice.fallback == BlockCopySlice.Fallback(reason: .sourceUnavailable))
        #expect(deepSlice.assistiveActions == [.copyText])
        #expect(deepSlice.copyPayload(for: .copyMarkdown) == nil)

        // An unrelated quote on untouched lines in the same document still authorizes Markdown.
        let normalSlice = document.blockCopySlice(at: MarkdownBlockPath([.block(1)]))
        #expect(normalSlice?.hasMarkdown == true)
        #expect(normalSlice?.markdown == "> Untouched **normal** quote.")
    }

    @Test func longMarkRunTransformedByBoundedNestingFallsBack() {
        let marks = String(repeating: "*", count: MarkdownDocument.maxMarkRun + 4)
        let source = "> \(marks) text\n\n> Safe quote."
        let document = MarkdownDocument(parsing: source)

        let transformed = document.blockCopySlice(at: MarkdownBlockPath([.block(0)]))
        #expect(transformed?.hasMarkdown == false)
        #expect(transformed?.fallback == BlockCopySlice.Fallback(reason: .sourceUnavailable))

        let untouched = document.blockCopySlice(at: MarkdownBlockPath([.block(1)]))
        #expect(untouched?.hasMarkdown == true)
        #expect(untouched?.markdown == "> Safe quote.")
    }

    @Test func crlfAndCrLineEndingsIndexLaterBlocksAndPreserveSeparators() {
        let listSource = "- first\r\n- second\r\n- third"
        let listDoc = MarkdownDocument(parsing: listSource)
        let first = listDoc.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(0)]))
        let second = listDoc.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(1)]))
        let third = listDoc.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(2)]))
        #expect(first?.markdown == "- first")
        #expect(second?.hasMarkdown == true)
        #expect(second?.plainText == "second")
        #expect(second?.markdown == "- second")
        #expect(third?.markdown == "- third")

        let quoteSource = "> First **line**\r\n> Second `line`"
        let quoteDoc = MarkdownDocument(parsing: quoteSource)
        let quote = quoteDoc.blockCopySlice(at: MarkdownBlockPath([.block(0)]))
        #expect(quote?.hasMarkdown == true)
        #expect(quote?.plainText == "First line Second line")
        #expect(quote?.markdown == "> First **line**\r\n> Second `line`")

        let nestedSource = "> Outer\r\n>\r\n> > Inner one\r\n> > Inner two"
        let nestedDoc = MarkdownDocument(parsing: nestedSource)
        let inner = nestedDoc.blockCopySlice(at: MarkdownBlockPath([.block(0), .block(1)]))
        #expect(inner?.hasMarkdown == true)
        #expect(inner?.markdown == "> Inner one\r\n> Inner two")

        let crlfWithMath = "$$E = mc^2$$\r\n\r\n> After math 1\r\n> After math 2"
        let mathDoc = MarkdownDocument(parsing: crlfWithMath)
        let afterMath = mathDoc.blockCopySlice(at: MarkdownBlockPath([.block(1)]))
        #expect(afterMath?.hasMarkdown == true)
        #expect(afterMath?.markdown == "> After math 1\r\n> After math 2")

        let crOnly = "- alpha\r- beta"
        let crDoc = MarkdownDocument(parsing: crOnly)
        #expect(crDoc.blockCopySlice(at: MarkdownBlockPath([.block(0), .listItem(1)]))?.markdown == "- beta")
    }

    @Test func hostedListItemsStartingWithQuoteOrHeadingMapToCopyTarget() throws {
        let quoteItemDoc = MarkdownDocument(parsing: "- > First quote")
        let quoteUnits = ReplyPlainText.units(quoteItemDoc.blocks)
        #expect(quoteUnits.count == 1)
        let quoteHosted = try #require(ReplyPlainText.hosted(quoteUnits[0], names: false))
        let quoteTarget = try #require(ReplyPlainText.hostedBlockCopyTarget(for: quoteUnits[0], hosted: quoteHosted))
        #expect(quoteTarget == MarkdownBlockPath([.block(0), .listItem(0)]))
        let quoteSlice = try #require(quoteItemDoc.blockCopySlice(at: quoteTarget))
        #expect(quoteSlice.kind == .listItem(marker: .bullet))
        #expect(quoteSlice.plainText == "First quote")
        #expect(quoteSlice.hasMarkdown == true)
        #expect(quoteSlice.markdown == "- > First quote")

        let headingItemDoc = MarkdownDocument(parsing: "- # Heading")
        let headingUnits = ReplyPlainText.units(headingItemDoc.blocks)
        #expect(headingUnits.count == 1)
        let headingHosted = try #require(ReplyPlainText.hosted(headingUnits[0], names: false))
        let headingTarget = try #require(ReplyPlainText.hostedBlockCopyTarget(for: headingUnits[0], hosted: headingHosted))
        #expect(headingTarget == MarkdownBlockPath([.block(0), .listItem(0)]))
        let headingSlice = try #require(headingItemDoc.blockCopySlice(at: headingTarget))
        #expect(headingSlice.kind == .listItem(marker: .bullet))
        #expect(headingSlice.plainText == "Heading")
        #expect(headingSlice.hasMarkdown == true)
        #expect(headingSlice.markdown == "- # Heading")

        // Ordered, task, nested, named-pill, tabbed, and HTML hosted prose items also map cleanly.
        let orderedHeadingDoc = MarkdownDocument(parsing: "2. ## Ordered heading")
        let orderedUnits = ReplyPlainText.units(orderedHeadingDoc.blocks)
        let orderedHosted = try #require(ReplyPlainText.hosted(orderedUnits[0], names: false))
        #expect(ReplyPlainText.hostedBlockCopyTarget(for: orderedUnits[0], hosted: orderedHosted)
            == MarkdownBlockPath([.block(0), .listItem(0)]))

        let multiBlockQuoteItemDoc = MarkdownDocument(parsing: "- > First quote\n\n  Follow-up line")
        let multiUnits = ReplyPlainText.units(multiBlockQuoteItemDoc.blocks)
        let multiHosted = try #require(ReplyPlainText.hosted(multiUnits[0], names: false))
        let multiTarget = try #require(ReplyPlainText.hostedBlockCopyTarget(for: multiUnits[0], hosted: multiHosted))
        #expect(multiTarget == MarkdownBlockPath([.block(0), .listItem(0)]))
        #expect(multiBlockQuoteItemDoc.blockCopySlice(at: multiTarget)?.markdown == "- > First quote\n\n  Follow-up line")

        let nestedTaskQuoteDoc = MarkdownDocument(parsing: "- [x] Done\n  - > Checked quote")
        let taskUnits = ReplyPlainText.units(nestedTaskQuoteDoc.blocks)
        #expect(taskUnits.count == 2)
        let taskHosted = try #require(ReplyPlainText.hosted(taskUnits[1], names: false))
        let taskTarget = try #require(ReplyPlainText.hostedBlockCopyTarget(for: taskUnits[1], hosted: taskHosted))
        #expect(nestedTaskQuoteDoc.blockCopySlice(at: taskTarget)?.markdown == "- > Checked quote")

        let literalTaskQuoteDoc = MarkdownDocument(parsing: "- [x] > Literal text")
        let literalTaskUnits = ReplyPlainText.units(literalTaskQuoteDoc.blocks)
        #expect(ReplyPlainText.hosted(literalTaskUnits[0], names: false) == nil)
        #expect(literalTaskUnits[0].copyTarget == MarkdownBlockPath([.block(0), .listItem(0)]))

        let nestedListDoc = MarkdownDocument(parsing: "- - Nested item")
        let nestedUnits = ReplyPlainText.units(nestedListDoc.blocks)
        let nestedHosted = try #require(ReplyPlainText.hosted(nestedUnits[0], names: false))
        #expect(ReplyPlainText.hostedBlockCopyTarget(for: nestedUnits[0], hosted: nestedHosted)
            == MarkdownBlockPath([.block(0), .listItem(0), .block(0), .listItem(0)]))

        let namedItemDoc = MarkdownDocument(parsing: "- Ask @Bot for status")
        let namedUnits = ReplyPlainText.units(namedItemDoc.blocks)
        let namedHosted = try #require(ReplyPlainText.hosted(namedUnits[0], names: true))
        #expect(ReplyPlainText.hostedBlockCopyTarget(for: namedUnits[0], hosted: namedHosted)
            == MarkdownBlockPath([.block(0), .listItem(0)]))

        let namedQuoteDoc = MarkdownDocument(parsing: "> Ask @Bot for status")
        let namedQuoteUnits = ReplyPlainText.units(namedQuoteDoc.blocks)
        let namedQuoteHosted = try #require(ReplyPlainText.hosted(namedQuoteUnits[0], names: true))
        #expect(ReplyPlainText.hostedBlockCopyTarget(for: namedQuoteUnits[0], hosted: namedQuoteHosted)
            == MarkdownBlockPath([.block(0)]))
    }

    @Test func hostedCodeTablesCardsRulesAndEmptyItemsStayExcludedFromBlockCopy() throws {
        let excludedInputs = [
            "- ```swift\n  let x = 1\n  ```",
            "> ```swift\n> let x = 1\n> ```",
            "- | A | B |\n  |---|---|\n  | 1 | 2 |",
            "> | A | B |\n> |---|---|\n> | 1 | 2 |",
            "- ![Diagram](https://example.com/diagram.png)",
            "> ![Diagram](https://example.com/diagram.png)",
            "- [report.pdf](/tmp/report.pdf)",
            "- https://github.com/org/repo/pull/42",
            "- ---",
            "- ",
            "- > Quoted lead\n\n  ```swift\n  let x = 1\n  ```",
        ]
        for markdown in excludedInputs {
            let doc = MarkdownDocument(parsing: markdown)
            let units = ReplyPlainText.units(doc.blocks)
            for unit in units {
                guard let hosted = ReplyPlainText.hosted(unit, names: false) else { continue }
                #expect(
                    ReplyPlainText.hostedBlockCopyTarget(for: unit, hosted: hosted) == nil,
                    "Expected hosted block to stay excluded for: \(markdown)"
                )
            }
        }

        // Top-level hosted paragraph outside any quote or list has no copy target either.
        let topNamed = MarkdownDocument(parsing: "Ask @Bot directly")
        let topUnits = ReplyPlainText.units(topNamed.blocks)
        let topHosted = try #require(ReplyPlainText.hosted(topUnits[0], names: true))
        #expect(ReplyPlainText.hostedBlockCopyTarget(for: topUnits[0], hosted: topHosted) == nil)
    }
}

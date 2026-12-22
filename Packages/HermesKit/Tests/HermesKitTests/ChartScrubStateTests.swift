import Foundation
import Testing
@testable import HermesKit

/// Fixed-headline chart scrubbing state machine (`docs/widgets.md` §9, §10;
/// `blocks/polish-chart-scrub.elyx`).
@Suite("Chart scrub state")
struct ChartScrubStateTests {
    private let formatter = WidgetFormatter(locale: Locale(identifier: "en_US"))

    private func decodeChart(_ json: String) throws -> ChartWidget {
        try JSONDecoder().decode(ChartWidget.self, from: Data(json.utf8))
    }

    private func stepsWeekModel(
        values: [Double?] = [7820, 6110, 10240, 7180, 9120, 13210, 7892],
        headline: String? = #"{"value": {"value": 8796, "format": "integer", "unit": "steps"}, "label": "Daily average"}"#
    ) throws -> ChartWidget {
        let encodedValues = values.map { $0.map { String(Int($0)) } ?? "null" }.joined(separator: ", ")
        let headlineField = headline.map { #""headline": \#($0),"# } ?? ""
        return try decodeChart("""
        {
          "kind": "bar",
          \(headlineField)
          "x": { "kind": "label", "unit": "day", "values": ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"] },
          "y": { "format": "integer", "unit": "steps" },
          "series": [{ "id": "steps", "label": "Steps", "values": [\(encodedValues)] }]
        }
        """)
    }

    @Test func aggregateSelectSwitchAndClearLifecycle() throws {
        var state = ChartScrubState(model: try stepsWeekModel(), formatter: formatter)

        // Rest state: Daily average · 8,796 steps.
        #expect(state.selectedIndex == nil)
        #expect(state.headline.modeLabel == "Daily average")
        #expect(state.headline.valueText == "8,796")
        #expect(state.headline.unitText == "steps")
        #expect(!state.headline.isSelected)
        #expect(!state.headline.isMissing)
        #expect(!state.isHighlighted(5))
        #expect(!state.isMuted(0))

        // Select Saturday (index 5): 13,210 steps; peers mute.
        state.toggle(5)
        #expect(state.selectedIndex == 5)
        #expect(state.headline.modeLabel == "Saturday")
        #expect(state.headline.valueText == "13,210")
        #expect(state.headline.unitText == "steps")
        #expect(state.headline.isSelected)
        #expect(state.isHighlighted(5))
        #expect(!state.isMuted(5))
        #expect(state.isMuted(1))

        // Switch to Tuesday (index 1): 6,110 steps.
        state.toggle(1)
        #expect(state.selectedIndex == 1)
        #expect(state.headline.modeLabel == "Tuesday")
        #expect(state.headline.valueText == "6,110")
        #expect(state.headline.unitText == "steps")
        #expect(state.isHighlighted(1))
        #expect(state.isMuted(5))

        // Tap Tuesday again: clears back to aggregate rest state.
        state.toggle(1)
        #expect(state.selectedIndex == nil)
        #expect(state.headline.modeLabel == "Daily average")
        #expect(state.headline.valueText == "8,796")
        #expect(state.headline.unitText == "steps")
        #expect(!state.headline.isSelected)
        #expect(!state.isMuted(5))
    }

    @Test func missingDayReadsExplicitEmptyWithoutFabricatingZero() throws {
        var state = ChartScrubState(
            model: try stepsWeekModel(values: [7820, 6110, 10240, nil, 9120, 13210, 7892]),
            formatter: formatter
        )

        // Select Thursday (index 3, null).
        state.select(3)
        #expect(state.selectedIndex == 3)
        #expect(state.samples[3].isMissing)
        #expect(state.headline.modeLabel == "Thursday")
        #expect(state.headline.valueText == "No data")
        #expect(state.headline.unitText == "not recorded")
        #expect(state.headline.isSelected)
        #expect(state.headline.isMissing)
        #expect(state.headline.spokenLabel.lowercased().contains("no data"))

        // Clear restores aggregate without crash or collapse.
        state.clear()
        #expect(state.headline.modeLabel == "Daily average")
        #expect(!state.headline.isMissing)
    }

    @Test func derivedAverageSkipsMissingDaysInsteadOfCountingZero() throws {
        // Only Mon (10,000) and Wed (20,000) recorded -> average must be 15,000, not 30,000 / 7.
        let model = try stepsWeekModel(
            values: [10_000, nil, 20_000, nil, nil, nil, nil],
            headline: nil
        )
        let state = ChartScrubState(model: model, formatter: formatter)

        #expect(state.headline.modeLabel == "Daily average")
        #expect(state.headline.valueText == "15,000")
        #expect(state.headline.unitText == "steps")
        #expect(!state.headline.isSinglePoint)
        #expect(state.singleRecordedIndex == nil)
    }

    @Test func singleDataPointShowsRealValueWithoutFabricatingWeeklyAverage() throws {
        let model = try stepsWeekModel(
            values: [nil, nil, nil, nil, 9420, nil, nil],
            headline: nil
        )
        var state = ChartScrubState(model: model, formatter: formatter)

        #expect(state.singleRecordedIndex == 4)
        #expect(state.highlightedIndex == 4)
        #expect(state.isHighlighted(4))
        #expect(state.headline.isSinglePoint)
        #expect(state.headline.modeLabel == "Only Friday recorded")
        #expect(state.headline.valueText == "9,420")
        #expect(state.headline.unitText == "steps")
        #expect(!state.headline.isSelected)

        // Scrubbing onto an empty day still reports No data, and clearing returns to Friday.
        state.select(0)
        #expect(state.headline.modeLabel == "Monday")
        #expect(state.headline.valueText == "No data")
        #expect(state.headline.unitText == "not recorded")

        state.clear()
        #expect(state.headline.modeLabel == "Only Friday recorded")
        #expect(state.headline.valueText == "9,420")
    }

    @Test func singleElementSeriesIsHandledCleanly() throws {
        let model = try decodeChart("""
        {
          "kind": "bar",
          "x": { "kind": "label", "values": ["Fri"] },
          "y": { "format": "integer", "unit": "steps" },
          "series": [{ "id": "steps", "label": "Steps", "values": [9420] }]
        }
        """)
        var state = ChartScrubState(model: model, formatter: formatter)
        #expect(state.singleRecordedIndex == 0)
        #expect(state.headline.valueText == "9,420")
        #expect(state.index(atBarFraction: 0.5) == 0)
        #expect(state.index(atPointFraction: 0.5) == 0)
        #expect(state.compactAxisIndices() == [0])

        state.step(.next)
        #expect(state.selectedIndex == 0)
        state.step(.next)
        #expect(state.selectedIndex == 0)
        state.step(.previous)
        #expect(state.selectedIndex == 0)
    }

    @Test func veryLongFormattedNumbersPreserveTabularFormatting() throws {
        let model = try decodeChart("""
        {
          "kind": "bar",
          "headline": {
            "value": { "value": 842110, "format": "integer", "unit": "tokens" },
            "label": "Daily average"
          },
          "x": { "kind": "label", "unit": "day", "values": ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"] },
          "y": { "format": "integer", "unit": "tokens" },
          "series": [{ "id": "tokens", "label": "Tokens", "values": [412500, 520100, 690400, 815000, 920300, 1248920, 999999999] }]
        }
        """)
        var state = ChartScrubState(model: model, formatter: formatter)

        state.select(5)
        #expect(state.headline.modeLabel == "Saturday")
        #expect(state.headline.valueText == "1,248,920")
        #expect(state.headline.unitText == "tokens")

        state.select(6)
        #expect(state.headline.modeLabel == "Sunday")
        #expect(state.headline.valueText == "999,999,999")
        #expect(state.headline.unitText == "tokens")
    }

    @Test func keyboardLeftRightAndEscapeStepping() throws {
        var state = ChartScrubState(
            model: try stepsWeekModel(values: [7820, 6110, 10240, nil, 9120, 13210, 7892]),
            formatter: formatter
        )

        // From rest, right arrow selects first slot (Monday).
        state.step(.next)
        #expect(state.selectedIndex == 0)
        #expect(state.headline.modeLabel == "Monday")

        // Left arrow at index 0 clamps at 0.
        state.step(.previous)
        #expect(state.selectedIndex == 0)

        // Step across to index 3 (missing Thursday) and beyond.
        state.step(.next) // 1 (Tuesday)
        state.step(.next) // 2 (Wednesday)
        state.step(.next) // 3 (Thursday - missing)
        #expect(state.selectedIndex == 3)
        #expect(state.headline.isMissing)
        #expect(state.headline.valueText == "No data")

        state.step(.next) // 4 (Friday)
        #expect(state.selectedIndex == 4)
        #expect(!state.headline.isMissing)

        // Escape clears back to aggregate.
        state.clear()
        #expect(state.selectedIndex == nil)
        #expect(state.headline.modeLabel == "Daily average")

        // From rest, left arrow selects last slot (Sunday), and right arrow clamps at last.
        state.step(.previous)
        #expect(state.selectedIndex == 6)
        #expect(state.headline.modeLabel == "Sunday")
        state.step(.next)
        #expect(state.selectedIndex == 6)
    }

    @Test func outOfBoundsSelectionAndEmptyChartAreSafe() {
        var empty = ChartScrubState(samples: [], formatter: formatter)
        #expect(empty.headline.isMissing)
        #expect(empty.headline.valueText == "No data")
        #expect(empty.index(atBarFraction: 0.5) == nil)
        #expect(empty.index(atPointFraction: 0.5) == nil)
        #expect(empty.compactAxisIndices() == [])
        empty.select(0)
        empty.toggle(0)
        empty.step(.next)
        empty.step(.previous)
        #expect(empty.selectedIndex == nil)
    }

    @Test func rawNumericSampleReadsTheSameAtRestSelectedAndSpoken() {
        var state = ChartScrubState(samples: [.init(axisLabel: "Fri", value: 9420)], formatter: formatter)
        #expect(state.headline.valueText == "9,420")
        #expect(state.headline.spokenLabel == "Only Fri recorded, 9,420")

        state.toggle(0)
        #expect(state.headline.isSelected)
        #expect(!state.headline.isMissing)
        #expect(state.headline.valueText == "9,420")
        #expect(state.headline.spokenLabel == "Fri, 9,420")
        #expect(state.samples[0].valueText == "9,420")
        #expect(state.samples[0].spokenSummary == "Fri, 9,420")

        state.clear()
        #expect(state.headline.valueText == "9,420")
    }

    @Test func rawNumericSamplesUseTheFormatterLocaleAndKeepZeroUnitsAndDetail() {
        var state = ChartScrubState(
            samples: [
                .init(axisLabel: "Thu", value: 0),
                .init(axisLabel: "Fri", value: 9420.5, unitText: "steps", detailText: "Goal met"),
            ],
            formatter: WidgetFormatter(locale: Locale(identifier: "de_DE"))
        )
        state.select(0)
        #expect(state.headline.valueText == "0")
        #expect(state.headline.spokenLabel == "Thu, 0")
        state.select(1)
        #expect(state.headline.valueText == "9.420,5")
        #expect(state.headline.unitText == "steps")
        #expect(state.headline.spokenLabel == "Fri, 9.420,5, steps, Goal met")
    }

    @Test func rawNumericSampleSpeaksItsValueBeforeAStateIsBuilt() {
        let sample = ChartScrubState.Sample(axisLabel: "Fri", value: 9420)
        #expect(sample.valueText == nil)
        #expect(sample.spokenSummary == "Fri, \(WidgetFormatter.number(9420))")
    }

    @Test func suppliedSampleTextIsNeverReformatted() {
        var state = ChartScrubState(
            samples: [
                .init(axisLabel: "Thu", value: 9420, valueText: "9.4K"),
                .init(axisLabel: "Fri", value: 9420, spokenSummary: "Friday, over nine thousand"),
                .init(axisLabel: "Sat", value: nil, valueText: "Rest day"),
            ],
            formatter: formatter
        )
        state.select(0)
        #expect(state.headline.valueText == "9.4K")
        #expect(state.headline.spokenLabel == "Thu, 9.4K")
        state.select(1)
        #expect(state.headline.valueText == "9,420")
        #expect(state.headline.spokenLabel == "Friday, over nine thousand")
        state.select(2)
        #expect(state.headline.valueText == "Rest day")
        #expect(state.headline.spokenLabel == "Sat, Rest day")
    }

    @Test func missingSamplesBesideRawOnesStayMissing() {
        let gap = ChartScrubState.SeriesReading(label: "A", value: nil)
        var state = ChartScrubState(
            samples: [
                .init(axisLabel: "Thu", value: nil),
                .init(axisLabel: "Fri", value: 9420),
                // The readings decide: a slot whose every series is a gap has no data to read out.
                .init(axisLabel: "Sat", value: 9420, seriesReadings: [gap]),
                // The primary value is a gap here, so the readout never borrows series B's number.
                .init(axisLabel: "Sun", value: nil, seriesReadings: [gap, .init(label: "B", value: 7)]),
            ],
            formatter: formatter
        )
        for (index, day) in [(0, "Thu"), (2, "Sat")] {
            state.select(index)
            #expect(state.headline.isMissing)
            #expect(state.headline.valueText == "No data")
            #expect(state.headline.unitText == "not recorded")
            #expect(state.headline.spokenLabel == "\(day), no data, not recorded")
            #expect(state.samples[index].valueText == nil)
        }
        state.select(3)
        #expect(!state.headline.isMissing)
        #expect(state.headline.valueText == "—")
        #expect(state.samples[3].valueText == nil)
    }

    @Test func fractionMappingAndCompactAX5Axis() throws {
        var state = ChartScrubState(model: try stepsWeekModel(), formatter: formatter)

        // Bar fraction mapping clamps cleanly at edges.
        #expect(state.index(atBarFraction: -0.5) == 0)
        #expect(state.index(atBarFraction: 0.0) == 0)
        #expect(state.index(atBarFraction: 0.999) == 6)
        #expect(state.index(atBarFraction: 1.5) == 6)

        // Point fraction mapping hits endpoints and midpoint.
        #expect(state.index(atPointFraction: 0.0) == 0)
        #expect(state.index(atPointFraction: 0.5) == 3)
        #expect(state.index(atPointFraction: 1.0) == 6)

        // AX5 compact 3-label axis: [Mon, Thu, Sun] at rest; [Mon, Sat, Sun] when Saturday selected.
        #expect(state.compactAxisIndices() == [0, 3, 6])
        state.select(5)
        #expect(state.compactAxisIndices() == [0, 5, 6])
        // When selecting an endpoint (0 or 6), keep middle index so 3 distinct labels stay shown.
        state.select(0)
        #expect(state.compactAxisIndices() == [0, 3, 6])
        state.select(6)
        #expect(state.compactAxisIndices() == [0, 3, 6])
    }

    @Test func bundledChartExamplesPreserveDeltaCurrencyAndGaps() throws {
        // chart-1: Resting heart rate (line with gap at index 10).
        let chart1JSON = try #require(WidgetSpec.shared.examples(for: .chart).first { $0.name == "chart-1" }?.json)
        guard case .ready(let payload1) = WidgetReader.read(chart1JSON),
              case .chart(let model1) = payload1.content else {
            Issue.record("chart-1 failed to decode")
            return
        }
        var state1 = ChartScrubState(model: model1, formatter: formatter)
        #expect(state1.headline.valueText == "61")
        #expect(state1.headline.unitText == "bpm")
        #expect(state1.headline.modeLabel == "resting, today")
        state1.select(10)
        #expect(state1.headline.isMissing)
        #expect(state1.headline.valueText == "No data")
        #expect(state1.headline.unitText == "not recorded")

        // chart-2: Installs (bar with delta and Wednesday callout at rest, yielding during scrub).
        let chart2JSON = try #require(WidgetSpec.shared.examples(for: .chart).first { $0.name == "chart-2" }?.json)
        guard case .ready(let payload2) = WidgetReader.read(chart2JSON),
              case .chart(let model2) = payload2.content else {
            Issue.record("chart-2 failed to decode")
            return
        }
        var state2 = ChartScrubState(model: model2, formatter: formatter)
        #expect(state2.headline.valueText == "6,886")
        #expect(state2.headline.delta != nil)
        #expect(state2.calloutIndex == 6)
        #expect(state2.headline.calloutText == "Wed · 1,204")
        #expect(state2.isCalledOutAtRest(6))
        #expect(!state2.isMuted(6))
        #expect(state2.isMuted(2))
        state2.select(2)
        #expect(state2.headline.modeLabel == "Saturday")
        #expect(state2.headline.valueText == "910")
        #expect(state2.headline.delta == nil)
        #expect(state2.headline.calloutText == nil)
        #expect(!state2.isCalledOutAtRest(6))
        #expect(state2.isMuted(6))
        #expect(!state2.isMuted(2))
        state2.clear()
        #expect(state2.headline.valueText == "6,886")
        #expect(state2.headline.calloutText == "Wed · 1,204")
        #expect(state2.isCalledOutAtRest(6))

        // chart-4: AAPL (currency stays whole in valueText with no split unit).
        let chart4JSON = try #require(WidgetSpec.shared.examples(for: .chart).first { $0.name == "chart-4" }?.json)
        guard case .ready(let payload4) = WidgetReader.read(chart4JSON),
              case .chart(let model4) = payload4.content else {
            Issue.record("chart-4 failed to decode")
            return
        }
        var state4 = ChartScrubState(model: model4, formatter: formatter)
        #expect(state4.headline.valueText == "$242.18")
        #expect(state4.headline.unitText == nil)
        state4.select(4)
        #expect(state4.headline.valueText == "$243.20")
        #expect(state4.headline.unitText == nil)
    }

    @Test func nonWeekdayLabelsStayVerbatim() throws {
        let model = try decodeChart("""
        {
          "kind": "bar",
          "x": { "kind": "label", "values": ["Sun", "Moon", "Mars"] },
          "y": { "format": "integer" },
          "series": [{ "id": "s", "label": "Count", "values": [10, 20, 30] }]
        }
        """)
        var state = ChartScrubState(model: model, formatter: formatter)
        state.select(0)
        #expect(state.headline.modeLabel == "Sun")
    }

    @Test func suppliedHeadlineHonorsOmittedLabelNullAndDisplayThroughWidgetReader() throws {
        // 1. Supplied unlabeled total (30 over [10, 20]) must NEVER invent "Average".
        let unlabeled = try readChart("""
        {
          "type": "chart", "v": 1, "id": "w_unlabeled", "title": "Orders",
          "as_of": "2026-10-16T09:00:00Z", "fallback_text": "Orders: 30",
          "kind": "bar",
          "headline": { "value": { "value": 30, "format": "integer" } },
          "x": { "kind": "label", "values": ["A", "B"] },
          "y": { "format": "integer" },
          "series": [{ "id": "s", "label": "Orders", "values": [10, 20] }]
        }
        """)
        var state1 = ChartScrubState(model: unlabeled, formatter: formatter)
        #expect(state1.headline.modeLabel == "")
        #expect(state1.headline.valueText == "30")
        #expect(!state1.headline.isMissing)
        state1.select(0)
        #expect(state1.headline.modeLabel == "A")
        #expect(state1.headline.valueText == "10")
        state1.clear()
        #expect(state1.headline.modeLabel == "")
        #expect(state1.headline.valueText == "30")

        // 2. Supplied labeled "Total" with value null must stay unknown ("—"), never fall back to mean 15.
        let unknownTotal = try readChart("""
        {
          "type": "chart", "v": 1, "id": "w_nulltotal", "title": "Orders",
          "as_of": "2026-10-16T09:00:00Z", "fallback_text": "Orders: unknown",
          "kind": "bar",
          "headline": { "label": "Total", "value": { "value": null } },
          "x": { "kind": "label", "values": ["A", "B"] },
          "y": { "format": "integer" },
          "series": [{ "id": "s", "label": "Orders", "values": [10, 20] }]
        }
        """)
        var state2 = ChartScrubState(model: unknownTotal, formatter: formatter)
        #expect(state2.headline.modeLabel == "Total")
        #expect(state2.headline.valueText == WidgetFormatter.unknown)
        #expect(state2.headline.isMissing)
        state2.select(1)
        #expect(state2.headline.valueText == "20")
        state2.clear()
        #expect(state2.headline.modeLabel == "Total")
        #expect(state2.headline.valueText == WidgetFormatter.unknown)

        // 3. Supplied display override on a null value must be respected verbatim.
        let displayOverride = try readChart("""
        {
          "type": "chart", "v": 1, "id": "w_display", "title": "Orders",
          "as_of": "2026-10-16T09:00:00Z", "fallback_text": "Orders: Pending",
          "kind": "bar",
          "headline": { "label": "Total", "value": { "value": null, "display": "Pending" } },
          "x": { "kind": "label", "values": ["A", "B"] },
          "y": { "format": "integer" },
          "series": [{ "id": "s", "label": "Orders", "values": [10, 20] }]
        }
        """)
        let state3 = ChartScrubState(model: displayOverride, formatter: formatter)
        #expect(state3.headline.modeLabel == "Total")
        #expect(state3.headline.valueText == "Pending")
        #expect(!state3.headline.isMissing)

        // 4. Omitted headline computes actual average.
        let derived = try readChart("""
        {
          "type": "chart", "v": 1, "id": "w_derived", "title": "Orders",
          "as_of": "2026-10-16T09:00:00Z", "fallback_text": "Orders",
          "kind": "bar",
          "x": { "kind": "label", "values": ["A", "B"] },
          "y": { "format": "integer" },
          "series": [{ "id": "s", "label": "Orders", "values": [10, 20] }]
        }
        """)
        let state4 = ChartScrubState(model: derived, formatter: formatter)
        #expect(state4.headline.modeLabel == "Average")
        #expect(state4.headline.valueText == "15")
    }

    @Test func multiSeriesPartialGapPreservesSeriesIdentity() throws {
        let model = try decodeChart("""
        {
          "kind": "line",
          "x": { "kind": "label", "values": ["Day 1", "Day 2"] },
          "y": { "format": "integer" },
          "series": [
            { "id": "a", "label": "A", "values": [10, null] },
            { "id": "b", "label": "B", "values": [100, 200] }
          ]
        }
        """)
        var state = ChartScrubState(model: model, formatter: formatter)

        // Rest aggregate keeps series A (10) and series B (average 150) separate — never mixed to 105.
        #expect(state.headline.valueText == "A 10")
        #expect(state.headline.detailText == "B 150")
        #expect(!state.headline.valueText.contains("105"))

        // Slot 0: both series present and labeled.
        state.select(0)
        #expect(state.headline.modeLabel == "Day 1")
        #expect(state.headline.valueText == "A 10")
        #expect(state.headline.detailText == "B 100")
        #expect(state.headline.spokenLabel.contains("A 10"))
        #expect(state.headline.spokenLabel.contains("B 100"))

        // Slot 1: A is missing, B is 200 — must keep both series labels and explicit gap, never bare "200".
        state.select(1)
        #expect(state.headline.modeLabel == "Day 2")
        #expect(state.headline.valueText == "A No data")
        #expect(state.headline.detailText == "B 200")
        #expect(state.headline.spokenLabel.contains("A no data"))
        #expect(state.headline.spokenLabel.contains("B 200"))
    }

    @Test func negativeAndMixedSignBarsPreserveSignedDomain() throws {
        let mixed = try decodeChart("""
        {
          "kind": "bar",
          "x": { "kind": "label", "values": ["Q1", "Q2", "Q3", "Q4"] },
          "y": { "format": "integer" },
          "target": { "value": -50, "label": "Floor" },
          "series": [{ "id": "net", "label": "Net", "values": [-100, -1, 0, 20] }]
        }
        """)
        let mixedState = ChartScrubState(model: mixed, formatter: formatter)
        #expect(mixedState.hasNegativeValues)
        let mixedDomain = mixedState.signedYDomain(target: mixed.target?.value, explicitMin: mixed.y?.min, explicitMax: mixed.y?.max)
        #expect(mixedDomain == -100.0...20.0)

        let allNegative = try decodeChart("""
        {
          "kind": "bar",
          "x": { "kind": "label", "values": ["Mon", "Tue", "Wed"] },
          "y": { "format": "integer" },
          "series": [{ "id": "loss", "label": "Delta", "values": [-100, -40, -10] }]
        }
        """)
        let negState = ChartScrubState(model: allNegative, formatter: formatter)
        #expect(negState.hasNegativeValues)
        let negDomain = negState.signedYDomain(target: nil, explicitMin: nil, explicitMax: nil)
        #expect(negDomain == -100.0...0.0)
    }

    @Test func stackedGapsAndRepeatedLabelsUsePositionalSlots() throws {
        let gapped = try decodeChart("""
        {
          "kind": "stacked",
          "x": { "kind": "label", "values": ["A", "B", "C"] },
          "y": { "format": "integer" },
          "series": [
            { "id": "s1", "label": "One", "values": [10, null, 30] },
            { "id": "s2", "label": "Two", "values": [5, null, 15] }
          ]
        }
        """)
        var state = ChartScrubState(model: gapped, formatter: formatter)
        #expect(state.samples.count == 3)
        #expect(state.positionalBarDomain == -0.5...2.5)
        // Middle slot B is an explicit gap at index 1; right slot C is index 2.
        #expect(state.index(atBarFraction: 0.5) == 1)
        #expect(state.index(atBarFraction: 0.85) == 2)
        state.select(1)
        #expect(state.headline.modeLabel == "B")
        #expect(state.headline.isMissing)
        #expect(state.headline.valueText == "No data")
        state.select(2)
        #expect(state.headline.modeLabel == "C")
        #expect(state.headline.valueText == "45")
        #expect(state.headline.detailText == "One 30 · Two 15")

        // Repeated axis labels keep distinct positional slots without collapsing.
        let repeated = try decodeChart("""
        {
          "kind": "stacked",
          "x": { "kind": "label", "values": ["Mon", "Mon", "Mon", "Mon", "Mon"] },
          "y": { "format": "integer" },
          "series": [
            { "id": "s1", "label": "One", "values": [1, 2, 3, 4, 5] },
            { "id": "s2", "label": "Two", "values": [1, 1, 1, 1, 1] }
          ]
        }
        """)
        var repState = ChartScrubState(model: repeated, formatter: formatter)
        #expect(repState.samples.count == 5)
        #expect(repState.positionalBarDomain == -0.5...4.5)
        #expect(repState.compactAxisIndices() == [0, 2, 4])
        repState.select(3)
        #expect(repState.compactAxisIndices() == [0, 3, 4])
        #expect(repState.headline.valueText == "5")
    }

    @Test func customCalloutLabelPreservedAtRestAndRestoredOnClear() throws {
        let model = try decodeChart("""
        {
          "kind": "bar",
          "headline": { "value": { "value": 300, "format": "integer" }, "label": "total" },
          "x": { "kind": "label", "values": ["Mon", "Tue", "Wed"] },
          "y": { "format": "integer" },
          "series": [{ "id": "s", "label": "Visits", "values": [80, 100, 120] }],
          "callout": { "x": "Wed", "label": "Launch peak" }
        }
        """)
        var state = ChartScrubState(model: model, formatter: formatter)
        #expect(state.calloutIndex == 2)
        #expect(state.headline.calloutText == "Launch peak")
        #expect(state.isCalledOutAtRest(2))
        state.select(0)
        #expect(state.headline.calloutText == nil)
        #expect(!state.isCalledOutAtRest(2))
        state.clear()
        #expect(state.headline.calloutText == "Launch peak")
        #expect(state.isCalledOutAtRest(2))
    }

    @Test func stackedSignedYDomainUsesCumulativePerSlotSumsAndTargets() throws {
        // Mixed-sign stacks across slots: A=[10, -5], B=[20, -7] -> stacks reach +30 and -12.
        let mixedStacks = try decodeChart("""
        {
          "kind": "stacked",
          "x": { "kind": "label", "values": ["Q1", "Q2"] },
          "y": { "format": "integer" },
          "series": [
            { "id": "a", "label": "A", "values": [10, -5] },
            { "id": "b", "label": "B", "values": [20, -7] }
          ]
        }
        """)
        let mixedState = ChartScrubState(model: mixedStacks, formatter: formatter)
        #expect(mixedState.isStacked)
        #expect(mixedState.hasNegativeValues)
        #expect(mixedState.signedYDomain() == -12.0...30.0)

        // Same-slot mixed sign: positive stacks upward (+10), negative stacks downward (-5).
        let sameSlotMixed = try decodeChart("""
        {
          "kind": "stacked",
          "x": { "kind": "label", "values": ["S1", "S2"] },
          "y": { "format": "integer" },
          "series": [
            { "id": "a", "label": "A", "values": [10, -3] },
            { "id": "b", "label": "B", "values": [-5, 8] }
          ]
        }
        """)
        let sameSlotState = ChartScrubState(model: sameSlotMixed, formatter: formatter)
        #expect(sameSlotState.signedYDomain() == -5.0...10.0)

        // Positive stacks with a negative target alone still use cumulative positive sums (50) and keep target (-5).
        let negativeTarget = try decodeChart("""
        {
          "kind": "stacked",
          "x": { "kind": "label", "values": ["Q1", "Q2"] },
          "y": { "format": "integer" },
          "target": { "value": -5, "label": "Floor" },
          "series": [
            { "id": "a", "label": "A", "values": [10, 20] },
            { "id": "b", "label": "B", "values": [20, 30] }
          ]
        }
        """)
        let targetState = ChartScrubState(model: negativeTarget, formatter: formatter)
        #expect(targetState.isStacked)
        #expect(targetState.hasNegativeValues)
        #expect(targetState.signedYDomain(target: negativeTarget.target?.value) == -5.0...50.0)
    }

    @Test func calloutForMissingSeriesNeverBorrowsAnotherSeriesOrStackedTotal() throws {
        // Stacked chart: A=10, B=null on Day 2, callout explicitly names series "b".
        let stacked = try decodeChart("""
        {
          "kind": "stacked",
          "x": { "kind": "label", "values": ["Day 1", "Day 2"] },
          "y": { "format": "integer" },
          "series": [
            { "id": "a", "label": "A", "values": [10, 10] },
            { "id": "b", "label": "B", "values": [100, null] }
          ],
          "callout": { "x": "Day 2", "series": "b" }
        }
        """)
        var stackedState = ChartScrubState(model: stacked, formatter: formatter)
        #expect(stackedState.headline.calloutText == "Day 2 · B No data")
        #expect(stackedState.headline.calloutText?.contains("10") == false)
        stackedState.select(0)
        #expect(stackedState.headline.calloutText == nil)
        stackedState.clear()
        #expect(stackedState.headline.calloutText == "Day 2 · B No data")

        // Line chart: A=10, B=null on Day 2, callout explicitly names series "b".
        let line = try decodeChart("""
        {
          "kind": "line",
          "x": { "kind": "label", "values": ["Day 1", "Day 2"] },
          "y": { "format": "integer" },
          "series": [
            { "id": "a", "label": "A", "values": [10, 10] },
            { "id": "b", "label": "B", "values": [100, null] }
          ],
          "callout": { "x": "Day 2", "series": "b" }
        }
        """)
        var lineState = ChartScrubState(model: line, formatter: formatter)
        #expect(lineState.headline.calloutText == "Day 2 · B No data")
        #expect(lineState.headline.calloutText?.contains("10") == false)
        lineState.select(0)
        #expect(lineState.headline.calloutText == nil)
        lineState.clear()
        #expect(lineState.headline.calloutText == "Day 2 · B No data")

        // Unknown explicit series id omits numeric callout instead of borrowing another series.
        let unknownSeries = try decodeChart("""
        {
          "kind": "stacked",
          "x": { "kind": "label", "values": ["Day 1", "Day 2"] },
          "y": { "format": "integer" },
          "series": [{ "id": "a", "label": "A", "values": [10, 20] }],
          "callout": { "x": "Day 2", "series": "missing" }
        }
        """)
        let unknownState = ChartScrubState(model: unknownSeries, formatter: formatter)
        #expect(unknownState.headline.calloutText == nil)
    }

    @Test func suppliedCountdownHeadlinePreservesLiveTargetAcrossScrubAndShareCharts() throws {
        let deadline = "2026-12-18T12:00:00Z"
        let expectedDate = try #require(WidgetClock.date(deadline))

        let barCountdown = try readChart("""
        {
          "type": "chart", "v": 1, "id": "w_cdbar01", "title": "Launch window",
          "as_of": "2026-12-17T12:00:00Z", "fallback_text": "Launch window",
          "kind": "bar",
          "headline": {
            "label": "Closes in",
            "value": { "value": "\(deadline)", "format": "countdown" }
          },
          "x": { "kind": "label", "values": ["Mon", "Tue"] },
          "y": { "format": "integer" },
          "series": [{ "id": "s", "label": "Signups", "values": [12, 24] }]
        }
        """)
        var barState = ChartScrubState(model: barCountdown, formatter: formatter)
        #expect(barState.headline.countdownTarget == expectedDate)
        #expect(barState.headline.modeLabel == "Closes in")

        // Scrubbing a sample pauses countdown (nil target); clearing restores the live target.
        barState.select(1)
        #expect(barState.headline.countdownTarget == nil)
        #expect(barState.headline.valueText == "24")
        barState.clear()
        #expect(barState.headline.countdownTarget == expectedDate)

        // Share chart also preserves the live countdown target on restHeadline.
        let shareCountdown = try readChart("""
        {
          "type": "chart", "v": 1, "id": "w_cdshare1", "title": "Quota",
          "as_of": "2026-12-17T12:00:00Z", "fallback_text": "Quota",
          "kind": "share",
          "headline": {
            "label": "Resets in",
            "value": { "value": "\(deadline)", "format": "countdown" }
          },
          "parts": [
            { "label": "Used", "value": { "value": 40, "format": "integer" } },
            { "label": "Free", "value": { "value": 60, "format": "integer" } }
          ]
        }
        """)
        let shareState = ChartScrubState(model: shareCountdown, formatter: formatter)
        #expect(shareState.restHeadline.countdownTarget == expectedDate)

        // A display override wins verbatim instead of starting a live countdown.
        let displayOverride = try readChart("""
        {
          "type": "chart", "v": 1, "id": "w_cddisp01", "title": "Window",
          "as_of": "2026-12-17T12:00:00Z", "fallback_text": "Window",
          "kind": "share",
          "headline": {
            "label": "Status",
            "value": { "value": "\(deadline)", "format": "countdown", "display": "Paused" }
          },
          "parts": [
            { "label": "Used", "value": { "value": 40, "format": "integer" } },
            { "label": "Free", "value": { "value": 60, "format": "integer" } }
          ]
        }
        """)
        let overrideState = ChartScrubState(model: displayOverride, formatter: formatter)
        #expect(overrideState.restHeadline.countdownTarget == nil)
        #expect(overrideState.restHeadline.valueText == "Paused")
    }

    private func readChart(_ jsonString: String) throws -> ChartWidget {
        let data = try #require(jsonString.data(using: .utf8))
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let result = WidgetReader.read(json)
        guard case .ready(let payload) = result,
              case .chart(let model) = payload.content else {
            throw NSError(domain: "ChartScrubStateTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(result)"])
        }
        return model
    }
}

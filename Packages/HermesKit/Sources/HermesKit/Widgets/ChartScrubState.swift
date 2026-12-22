import Foundation

/// Pure state machine for fixed-headline chart scrubbing (`docs/widgets.md` §9, §10;
/// `blocks/polish-chart-scrub.elyx`). Resolves the chart's headline from supplied widget data only:
/// aggregate summary at rest -> selected sample -> switched sample -> cleared back to aggregate.
public struct ChartScrubState: Equatable, Hashable, Sendable {
    /// One series's reading at a given x slot, preserving series identity even across partial gaps.
    public struct SeriesReading: Equatable, Hashable, Sendable {
        public var label: String
        public var value: Double?
        public var valueText: String?

        public var isMissing: Bool { value == nil && valueText == nil }

        public init(label: String, value: Double?, valueText: String? = nil) {
            self.label = label
            self.value = value
            self.valueText = valueText
        }
    }

    /// One slot along the chart's x axis.
    public struct Sample: Equatable, Hashable, Sendable {
        /// Original x value from the payload (used to match explicit callouts reliably).
        public var rawX: String
        /// Short label drawn beneath the plot ("Mon", "Oct 16", "2:30 PM").
        public var axisLabel: String
        /// Full label shown in the fixed headline ("Saturday", "Fri 16 Oct", "2:30 PM").
        public var headlineLabel: String
        /// Primary numeric value, or `nil` when nothing was recorded for this slot (never 0).
        public var value: Double?
        /// Formatted value without trailing non-tight unit ("13,210", "$242.18"), or `nil` when missing.
        /// A raw number may leave it out: `ChartScrubState(samples:)` fills it in for its locale.
        public var valueText: String?
        /// Optional unit displayed beside `valueText` ("steps", "bpm", "tokens").
        public var unitText: String?
        /// Optional multi-series breakdown shown alongside the primary value when scrubbing.
        public var detailText: String?
        /// Per-series readings in payload order (non-empty for multi-series charts).
        public var seriesReadings: [SeriesReading]
        /// The caller's own spoken sentence, or `nil` to read out the fields above.
        private var suppliedSpokenSummary: String?

        /// Complete spoken sentence for VoiceOver.
        public var spokenSummary: String {
            get {
                if let suppliedSpokenSummary { return suppliedSpokenSummary }
                if isMissing { return "\(headlineLabel), no data, not recorded" }
                return ChartScrubState.joinSpoken([headlineLabel, valueText ?? formattedValue(), unitText, detailText])
            }
            set { suppliedSpokenSummary = newValue }
        }

        public var isMissing: Bool {
            if !seriesReadings.isEmpty {
                return seriesReadings.allSatisfy(\.isMissing)
            }
            return value == nil && valueText == nil
        }

        public init(
            rawX: String? = nil,
            axisLabel: String,
            headlineLabel: String? = nil,
            value: Double?,
            valueText: String? = nil,
            unitText: String? = nil,
            detailText: String? = nil,
            seriesReadings: [SeriesReading] = [],
            spokenSummary: String? = nil
        ) {
            self.rawX = rawX ?? axisLabel
            self.axisLabel = axisLabel
            self.headlineLabel = headlineLabel ?? axisLabel
            self.value = value
            self.valueText = valueText
            self.unitText = unitText
            self.detailText = detailText
            self.seriesReadings = seriesReadings
            self.suppliedSpokenSummary = spokenSummary
        }

        private func formattedValue(locale: Locale = .autoupdatingCurrent) -> String? {
            value.map { WidgetFormatter.number($0, locale: locale) }
        }

        /// The sample with a raw number written out for `locale`, so rest, scrub and VoiceOver all
        /// read the same text. Supplied text and missing slots stay as they are.
        fileprivate func formatted(locale: Locale) -> Sample {
            guard valueText == nil, !isMissing else { return self }
            var sample = self
            sample.valueText = formattedValue(locale: locale)
            return sample
        }
    }

    /// What the fixed-height headline slot renders for the current scrub state.
    public struct Headline: Equatable, Hashable, Sendable {
        /// Top row label ("Daily average", "Saturday", "Only Friday recorded", or "" when omitted on a supplied headline).
        public var modeLabel: String
        /// Large tabular readout ("8,796", "13,210", "1,248,920", "No data", "—").
        public var valueText: String
        /// Unit or explicit empty explanation ("steps", "bpm", "not recorded").
        public var unitText: String?
        /// Aggregate delta, shown only at rest (never while scrubbing a sample).
        public var delta: WidgetDelta?
        /// Extra series breakdown (multi-series scrub or rest summary).
        public var detailText: String?
        /// Rest-state callout badge text (e.g., "Wed · 1,204" or custom `callout.label`); nil while scrubbing.
        public var calloutText: String?
        /// Live deadline for a producer-supplied `.countdown` rest headline (nil when scrubbing or when `display` overrides it).
        public var countdownTarget: Date?
        /// Whether the person is actively inspecting a sample.
        public var isSelected: Bool
        /// Whether the shown reading is an explicit missing/unknown data state.
        public var isMissing: Bool
        /// Whether only one sample in the chart has recorded data.
        public var isSinglePoint: Bool
        /// Complete spoken readout for VoiceOver.
        public var spokenLabel: String

        public init(
            modeLabel: String,
            valueText: String,
            unitText: String? = nil,
            delta: WidgetDelta? = nil,
            detailText: String? = nil,
            calloutText: String? = nil,
            countdownTarget: Date? = nil,
            isSelected: Bool = false,
            isMissing: Bool = false,
            isSinglePoint: Bool = false,
            spokenLabel: String? = nil
        ) {
            self.modeLabel = modeLabel
            self.valueText = valueText
            self.unitText = unitText
            self.delta = delta
            self.detailText = detailText
            self.calloutText = calloutText
            self.countdownTarget = countdownTarget
            self.isSelected = isSelected
            self.isMissing = isMissing
            self.isSinglePoint = isSinglePoint
            if let spokenLabel {
                self.spokenLabel = spokenLabel
            } else {
                let parts = [modeLabel, valueText, unitText, detailText, calloutText].compactMap { $0 }.filter { !$0.isEmpty }
                self.spokenLabel = parts.joined(separator: ", ")
            }
        }
    }

    public enum StepDirection: Equatable, Hashable, Sendable {
        case previous
        case next
    }

    public let samples: [Sample]
    public let restHeadline: Headline
    /// Index of the sole recorded sample when exactly one slot has data, else `nil`.
    public let singleRecordedIndex: Int?
    /// Index of the payload's explicit callout (`model.callout.x`), if present among x values.
    public let calloutIndex: Int?
    /// Formatted callout text preserved at rest and restored after clearing.
    public let calloutText: String?
    /// Whether any series value, target, or explicit y-axis minimum is negative.
    public let hasNegativeValues: Bool
    /// Whether this chart stacks multiple series per x slot (positive values stack upward, negative downward).
    public let isStacked: Bool
    /// Currently selected/scrubbed sample index, or `nil` for the aggregate rest state.
    public private(set) var selectedIndex: Int?

    // MARK: - Initializers

    /// Builds scrub state from pre-built samples (and an optional explicit rest headline).
    /// Raw numbers without a `valueText` are formatted here for `formatter`'s locale.
    /// When `restHeadline` is omitted: a single recorded point shows its own real value without
    /// fabricating an average; multiple points compute the mean of recorded values only (never
    /// counting missing slots as 0); zero recorded points show an explicit "No data" state.
    public init(
        samples: [Sample],
        restHeadline: Headline? = nil,
        defaultAverageLabel: String = "Daily average",
        unitText: String? = nil,
        calloutIndex: Int? = nil,
        calloutText: String? = nil,
        isStacked: Bool = false,
        formatter: WidgetFormatter = WidgetFormatter()
    ) {
        let samples = samples.map { $0.formatted(locale: formatter.locale) }
        self.samples = samples
        let recordedIndices = samples.indices.filter { !samples[$0].isMissing }
        self.singleRecordedIndex = recordedIndices.count == 1 ? recordedIndices[0] : nil
        self.calloutIndex = calloutIndex.flatMap { samples.indices.contains($0) ? $0 : nil }
        self.calloutText = calloutText
        self.hasNegativeValues = samples.contains { sample in
            if let value = sample.value, value < 0 { return true }
            return sample.seriesReadings.contains { ($0.value ?? 0) < 0 }
        }
        self.isStacked = isStacked
        self.selectedIndex = nil

        if let restHeadline {
            self.restHeadline = restHeadline
        } else if recordedIndices.count == 1 {
            let only = samples[recordedIndices[0]]
            let label = String(localized: "Only \(only.headlineLabel) recorded")
            let value = only.valueText ?? WidgetFormatter.unknown
            let unit = only.unitText ?? unitText
            self.restHeadline = Headline(
                modeLabel: label,
                valueText: value,
                unitText: unit,
                delta: nil,
                detailText: only.detailText,
                calloutText: calloutText,
                isSelected: false,
                isMissing: false,
                isSinglePoint: true,
                spokenLabel: Self.joinSpoken([label, value, unit, only.detailText, calloutText])
            )
        } else if recordedIndices.isEmpty {
            let emptyValue = String(localized: "No data")
            let emptyUnit = String(localized: "not recorded")
            self.restHeadline = Headline(
                modeLabel: defaultAverageLabel,
                valueText: emptyValue,
                unitText: emptyUnit,
                delta: nil,
                detailText: nil,
                calloutText: nil,
                isSelected: false,
                isMissing: true,
                isSinglePoint: false,
                spokenLabel: Self.joinSpoken([defaultAverageLabel, emptyValue, emptyUnit])
            )
        } else {
            let numbers = recordedIndices.compactMap { samples[$0].value }
            let mean = numbers.isEmpty ? nil : numbers.reduce(0, +) / Double(numbers.count)
            let formatted = mean.map { WidgetFormatter.number($0.rounded(), digits: 0, locale: formatter.locale) } ?? WidgetFormatter.unknown
            let resolvedUnit = unitText ?? recordedIndices.compactMap { samples[$0].unitText }.first
            self.restHeadline = Headline(
                modeLabel: defaultAverageLabel,
                valueText: formatted,
                unitText: resolvedUnit,
                delta: nil,
                detailText: nil,
                calloutText: calloutText,
                isSelected: false,
                isMissing: false,
                isSinglePoint: false,
                spokenLabel: Self.joinSpoken([defaultAverageLabel, formatted, resolvedUnit, calloutText])
            )
        }
    }

    /// Builds scrub state from a supplied `ChartWidget` payload.
    public init(
        model: ChartWidget,
        formatter: WidgetFormatter = WidgetFormatter(),
        calendar: Calendar = .current
    ) {
        let xValues = model.x?.values ?? []
        let series = Array((model.series ?? []).prefix(3))
        let expandWeekdays = (model.x?.kind ?? .label) == .label && Self.allWeekdayAbbreviations(xValues)
        let yFormat = WidgetQuantity.Format(rawValue: model.y?.format.rawValue ?? "number") ?? .number

        func makeYQuantity(_ value: Double) -> WidgetQuantity {
            WidgetQuantity(
                value: .number(value),
                format: yFormat,
                unit: model.y?.unit,
                currency: model.y?.currency,
                precision: model.y?.precision
            )
        }

        let noDataWord = String(localized: "No data")
        let noDataSpoken = String(localized: "no data")
        let notRecordedWord = String(localized: "not recorded")

        let builtSamples: [Sample] = xValues.indices.map { index in
            let rawX = xValues[index]
            let axis = Self.axisLabel(rawX, x: model.x, formatter: formatter, calendar: calendar)
            let full = Self.headlineLabel(rawX, axisLabel: axis, x: model.x, expandWeekday: expandWeekdays, formatter: formatter, calendar: calendar)

            if series.count <= 1 {
                let value = series.first.flatMap { index < $0.values.count ? $0.values[index] : nil }
                guard let value else {
                    return Sample(
                        rawX: rawX,
                        axisLabel: axis,
                        headlineLabel: full,
                        value: nil,
                        valueText: nil,
                        unitText: nil,
                        detailText: nil,
                        spokenSummary: Self.joinSpoken([full, noDataSpoken, notRecordedWord])
                    )
                }
                let quantity = makeYQuantity(value)
                let split = Self.splitQuantity(quantity, formatter: formatter)
                return Sample(
                    rawX: rawX,
                    axisLabel: axis,
                    headlineLabel: full,
                    value: value,
                    valueText: split.value,
                    unitText: split.unit,
                    detailText: nil,
                    spokenSummary: Self.joinSpoken([full, formatter.string(quantity)])
                )
            } else {
                // Multi-series: preserve every series's identity and missing status in payload order.
                let readings: [SeriesReading] = series.map { line in
                    let value = index < line.values.count ? line.values[index] : nil
                    let formatted = value.map { formatter.string(makeYQuantity($0)) }
                    return SeriesReading(label: line.label, value: value, valueText: formatted)
                }
                let presentValues = readings.compactMap(\.value)
                guard !presentValues.isEmpty else {
                    return Sample(
                        rawX: rawX,
                        axisLabel: axis,
                        headlineLabel: full,
                        value: nil,
                        valueText: nil,
                        unitText: nil,
                        detailText: nil,
                        seriesReadings: readings,
                        spokenSummary: Self.joinSpoken([full, noDataSpoken, notRecordedWord])
                    )
                }

                let visualEntries: [String] = readings.map { reading in
                    let val = reading.valueText ?? noDataWord
                    return reading.label.isEmpty ? val : "\(reading.label) \(val)"
                }
                let spokenEntries: [String] = readings.map { reading in
                    let val = reading.valueText ?? noDataSpoken
                    return reading.label.isEmpty ? val : "\(reading.label) \(val)"
                }

                if model.kind == .stacked {
                    let total = presentValues.reduce(0, +)
                    let totalQuantity = makeYQuantity(total)
                    let split = Self.splitQuantity(totalQuantity, formatter: formatter)
                    return Sample(
                        rawX: rawX,
                        axisLabel: axis,
                        headlineLabel: full,
                        value: total,
                        valueText: split.value,
                        unitText: split.unit,
                        detailText: visualEntries.joined(separator: " · "),
                        seriesReadings: readings,
                        spokenSummary: Self.joinSpoken([full, formatter.string(totalQuantity)] + spokenEntries)
                    )
                } else {
                    // Keep primary series consistently in valueText (labeled) and peers in detailText,
                    // never silently switching which series the main readout describes across gaps.
                    let primaryText = visualEntries[0]
                    let peerText = visualEntries.count > 1 ? visualEntries.dropFirst().joined(separator: " · ") : nil
                    return Sample(
                        rawX: rawX,
                        axisLabel: axis,
                        headlineLabel: full,
                        value: readings[0].value,
                        valueText: primaryText,
                        unitText: nil,
                        detailText: peerText,
                        seriesReadings: readings,
                        spokenSummary: Self.joinSpoken([full] + spokenEntries)
                    )
                }
            }
        }

        let recordedIndices = builtSamples.indices.filter { !builtSamples[$0].isMissing }
        let singleIndex = recordedIndices.count == 1 ? recordedIndices[0] : nil
        let defaultAverageLabel = model.x?.unit == .day ? String(localized: "Daily average") : String(localized: "Average")

        // Preserve explicit payload callout at rest and after clearing (yielding while scrubbing).
        let resolvedCalloutIndex: Int? = model.callout.flatMap { callout in
            xValues.firstIndex(of: callout.x)
        }
        let resolvedCalloutText: String? = {
            guard let callout = model.callout, let idx = resolvedCalloutIndex else { return nil }
            if let custom = callout.label, !custom.isEmpty {
                return custom
            }
            let sample = builtSamples[idx]
            if let seriesID = callout.series {
                // Keep explicit series lookup separate from the unspecified-series fallback so a
                // missing series reading never borrows another series's value or a stacked total.
                guard let targetSeries = series.first(where: { $0.id == seriesID }) else {
                    return nil
                }
                if idx < targetSeries.values.count, let val = targetSeries.values[idx] {
                    let formatted = formatter.string(makeYQuantity(val))
                    if series.count > 1, !targetSeries.label.isEmpty {
                        return "\(sample.axisLabel) · \(targetSeries.label) \(formatted)"
                    }
                    return "\(sample.axisLabel) · \(formatted)"
                }
                let gap = targetSeries.label.isEmpty ? noDataWord : "\(targetSeries.label) \(noDataWord)"
                return "\(sample.axisLabel) · \(gap)"
            }
            if let valueText = sample.valueText {
                let combined = [valueText, sample.unitText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                return "\(sample.axisLabel) · \(combined)"
            }
            return nil
        }()

        // Detect signed/negative geometry across all series, target, and explicit y-min.
        let hasNegativeSeries = series.contains { line in line.values.contains { ($0 ?? 0) < 0 } }
        let hasNegativeTarget = (model.target?.value ?? 0) < 0
        let hasNegativeExplicitMin = (model.y?.min ?? 0) < 0
        let hasNegative = hasNegativeSeries || hasNegativeTarget || hasNegativeExplicitMin

        let resolvedRest: Headline
        if let supplied = model.headline {
            // Always honor a producer-supplied headline: display override, unknown value, and label
            // (including omitted label) — never fabricate an "Average" label or overwrite null with a mean.
            let hasDisplay = supplied.value.display.map { !$0.isEmpty } ?? false
            let isUnknownValue = !hasDisplay && (supplied.value.value == nil || supplied.value.value == .null)
            let split = Self.splitQuantity(supplied.value, formatter: formatter)
            let countdownTarget: Date? = {
                guard !hasDisplay,
                      supplied.value.format == .countdown,
                      let raw = supplied.value.value?.string else { return nil }
                return WidgetClock.date(raw)
            }()
            let modeLabel = supplied.label ?? ""
            let spokenValue = isUnknownValue ? String(localized: "not known") : formatter.string(supplied.value)
            let spokenDelta = supplied.delta.map { formatter.delta($0).spoken }
            resolvedRest = Headline(
                modeLabel: modeLabel,
                valueText: split.value,
                unitText: split.unit,
                delta: supplied.delta,
                detailText: nil,
                calloutText: resolvedCalloutText,
                countdownTarget: countdownTarget,
                isSelected: false,
                isMissing: isUnknownValue,
                isSinglePoint: singleIndex != nil,
                spokenLabel: Self.joinSpoken([modeLabel, spokenValue, spokenDelta, resolvedCalloutText])
            )
        } else if recordedIndices.isEmpty {
            resolvedRest = Headline(
                modeLabel: defaultAverageLabel,
                valueText: noDataWord,
                unitText: notRecordedWord,
                delta: nil,
                detailText: nil,
                calloutText: nil,
                isSelected: false,
                isMissing: true,
                isSinglePoint: false,
                spokenLabel: Self.joinSpoken([defaultAverageLabel, noDataSpoken, notRecordedWord])
            )
        } else if series.count > 1, model.kind != .stacked {
            // Multi-series derived rest aggregate: keep each series's own statistics separate, never mixing A and B.
            func seriesAggregate(_ line: ChartWidget.Series) -> (label: String, valueText: String, unitText: String?, spoken: String, isMissing: Bool) {
                let recorded: [(index: Int, value: Double)] = xValues.indices.compactMap { i in
                    guard i < line.values.count, let v = line.values[i] else { return nil }
                    return (i, v)
                }
                if recorded.isEmpty {
                    let prefix = line.label.isEmpty ? noDataWord : "\(line.label) \(noDataWord)"
                    let spoken = line.label.isEmpty ? noDataSpoken : "\(line.label) \(noDataSpoken)"
                    return (line.label, prefix, nil, spoken, true)
                }
                if recorded.count == 1 {
                    let formatted = formatter.string(makeYQuantity(recorded[0].value))
                    let text = line.label.isEmpty ? formatted : "\(line.label) \(formatted)"
                    let day = builtSamples[recorded[0].index].headlineLabel
                    return (line.label, text, nil, "\(text) (\(day) only)", false)
                }
                let mean = recorded.map(\.value).reduce(0, +) / Double(recorded.count)
                let quantity = makeYQuantity(yFormat == .integer ? mean.rounded() : mean)
                let formatted = formatter.string(quantity)
                let text = line.label.isEmpty ? formatted : "\(line.label) \(formatted)"
                return (line.label, text, nil, "\(text) average", false)
            }

            let summaries = series.map(seriesAggregate)
            let primary = summaries[0]
            let peers = summaries.dropFirst().map(\.valueText)
            let peerDetail = peers.isEmpty ? nil : peers.joined(separator: " · ")
            let primaryRecordedCount = series[0].values.prefix(xValues.count).compactMap { $0 }.count
            let modeLabel: String
            if primaryRecordedCount == 1,
               let soleIdx = xValues.indices.first(where: { $0 < series[0].values.count && series[0].values[$0] != nil }) {
                modeLabel = series[0].label.isEmpty
                    ? String(localized: "Only \(builtSamples[soleIdx].headlineLabel) recorded")
                    : "\(series[0].label) · \(String(localized: "Only \(builtSamples[soleIdx].headlineLabel) recorded"))"
            } else if primaryRecordedCount > 1 {
                modeLabel = series[0].label.isEmpty ? defaultAverageLabel : "\(series[0].label) · \(defaultAverageLabel)"
            } else {
                modeLabel = series[0].label.isEmpty ? defaultAverageLabel : series[0].label
            }
            resolvedRest = Headline(
                modeLabel: modeLabel,
                valueText: primary.valueText,
                unitText: primary.unitText,
                delta: nil,
                detailText: peerDetail,
                calloutText: resolvedCalloutText,
                isSelected: false,
                isMissing: primary.isMissing,
                isSinglePoint: singleIndex != nil,
                spokenLabel: Self.joinSpoken([modeLabel] + summaries.map(\.spoken) + [resolvedCalloutText])
            )
        } else if let singleIndex {
            let only = builtSamples[singleIndex]
            let label = String(localized: "Only \(only.headlineLabel) recorded")
            resolvedRest = Headline(
                modeLabel: label,
                valueText: only.valueText ?? WidgetFormatter.unknown,
                unitText: only.unitText,
                delta: nil,
                detailText: only.detailText,
                calloutText: resolvedCalloutText,
                isSelected: false,
                isMissing: false,
                isSinglePoint: true,
                spokenLabel: Self.joinSpoken([label, only.valueText, only.unitText, only.detailText, resolvedCalloutText])
            )
        } else {
            let numbers = recordedIndices.compactMap { builtSamples[$0].value }
            let mean = numbers.reduce(0, +) / Double(numbers.count)
            let quantity = makeYQuantity(yFormat == .integer ? mean.rounded() : mean)
            let split = Self.splitQuantity(quantity, formatter: formatter)
            resolvedRest = Headline(
                modeLabel: defaultAverageLabel,
                valueText: split.value,
                unitText: split.unit,
                delta: nil,
                detailText: nil,
                calloutText: resolvedCalloutText,
                isSelected: false,
                isMissing: false,
                isSinglePoint: false,
                spokenLabel: Self.joinSpoken([defaultAverageLabel, formatter.string(quantity), resolvedCalloutText])
            )
        }

        self.samples = builtSamples
        self.restHeadline = resolvedRest
        self.singleRecordedIndex = singleIndex
        self.calloutIndex = resolvedCalloutIndex
        self.calloutText = resolvedCalloutText
        self.hasNegativeValues = hasNegative
        self.isStacked = model.kind == .stacked
        self.selectedIndex = nil
    }

    // MARK: - Derived readout

    /// The active headline for the fixed-height slot: the scrubbed sample when selected, else rest.
    public var headline: Headline {
        guard let selectedIndex, samples.indices.contains(selectedIndex) else {
            return restHeadline
        }
        let sample = samples[selectedIndex]
        if sample.isMissing {
            let emptyValue = String(localized: "No data")
            let emptyUnit = String(localized: "not recorded")
            return Headline(
                modeLabel: sample.headlineLabel,
                valueText: emptyValue,
                unitText: emptyUnit,
                delta: nil,
                detailText: nil,
                calloutText: nil,
                isSelected: true,
                isMissing: true,
                isSinglePoint: singleRecordedIndex != nil,
                spokenLabel: sample.spokenSummary
            )
        }
        return Headline(
            modeLabel: sample.headlineLabel,
            valueText: sample.valueText ?? WidgetFormatter.unknown,
            unitText: sample.unitText,
            delta: nil,
            detailText: sample.detailText,
            calloutText: nil,
            isSelected: true,
            isMissing: false,
            isSinglePoint: singleRecordedIndex != nil,
            spokenLabel: sample.spokenSummary
        )
    }

    /// Index highlighted visually on the plot with the selection band and top dot:
    /// the active scrub selection, or the sole recorded point when the chart has only one recorded value.
    public var highlightedIndex: Int? {
        selectedIndex ?? singleRecordedIndex
    }

    /// Whether the given slot should show the active ink highlight, vertical band, top dot and
    /// bold axis label.
    public func isHighlighted(_ index: Int) -> Bool {
        highlightedIndex == index
    }

    /// Whether the given slot is emphasized at rest by an explicit payload callout (yielding during scrub).
    public func isCalledOutAtRest(_ index: Int) -> Bool {
        selectedIndex == nil && calloutIndex == index
    }

    /// Whether a peer bar should mute: while another slot is actively selected, or at rest when an
    /// explicit payload callout distinguishes one bar.
    public func isMuted(_ index: Int) -> Bool {
        if let selectedIndex {
            return selectedIndex != index
        }
        if let calloutIndex {
            return calloutIndex != index
        }
        return false
    }

    /// Upper bound for scaling non-negative bar heights cleanly (>= 1 even when all values are 0 or missing).
    public func barUpperBound(target: Double? = nil, explicitMax: Double? = nil) -> Double {
        let maxSample: Double = samples.compactMap { sample -> Double? in
            if isStacked, !sample.seriesReadings.isEmpty {
                let positiveSum = sample.seriesReadings.compactMap(\.value).filter { $0 > 0 }.reduce(0, +)
                return positiveSum
            }
            return sample.value
        }.max() ?? 0
        let ceiling = max(maxSample, target ?? 0, explicitMax ?? 0)
        return ceiling > 0 ? ceiling : 1
    }

    /// Signed y-axis domain preserving both positive and negative bars/targets around zero without clamping.
    /// For stacked bars, sums positive and negative readings separately per slot so cumulative stacks never clip.
    public func signedYDomain(
        target: Double? = nil,
        explicitMin: Double? = nil,
        explicitMax: Double? = nil,
        extraValues: [Double] = []
    ) -> ClosedRange<Double> {
        let sampleValues: [Double] = samples.flatMap { sample -> [Double] in
            if !sample.seriesReadings.isEmpty {
                let values = sample.seriesReadings.compactMap(\.value)
                if isStacked {
                    let positiveSum = values.filter { $0 > 0 }.reduce(0, +)
                    let negativeSum = values.filter { $0 < 0 }.reduce(0, +)
                    return [positiveSum, negativeSum]
                }
                return values
            }
            return sample.value.map { [$0] } ?? []
        }
        let all = sampleValues + [target].compactMap { $0 } + extraValues + [0]
        let low = explicitMin ?? (all.min() ?? 0)
        let high = explicitMax ?? (all.max() ?? 0)
        if high <= low {
            return low...(low + 1)
        }
        return low...high
    }

    /// Positional numeric domain for Swift Charts bar/stacked plots so empty gap slots stay in place
    /// and repeated axis labels never collapse.
    public var positionalBarDomain: ClosedRange<Double> {
        -0.5...(Double(max(samples.count - 1, 0)) + 0.5)
    }

    // MARK: - Transitions

    /// Selects a specific sample index (ignoring out-of-bounds indices), or clears when `nil`.
    public mutating func select(_ index: Int?) {
        guard let index else {
            selectedIndex = nil
            return
        }
        guard samples.indices.contains(index) else { return }
        selectedIndex = index
    }

    /// Tap interaction: selects an unselected bar, switches to another bar, or clears back to the
    /// rest aggregate when tapping the already-selected bar again.
    public mutating func toggle(_ index: Int) {
        guard samples.indices.contains(index) else { return }
        selectedIndex = selectedIndex == index ? nil : index
    }

    /// Clears the active selection back to the rest aggregate summary (Escape / hover leave / VoiceOver clear).
    public mutating func clear() {
        selectedIndex = nil
    }

    /// Keyboard `←` / `→` (and VoiceOver adjustable) stepping across samples.
    /// Starting from rest: `.next` selects the first sample, `.previous` selects the last.
    /// Clamps cleanly at both ends without crashing or wrapping unexpectedly.
    public mutating func step(_ direction: StepDirection) {
        guard !samples.isEmpty else { return }
        guard let current = selectedIndex else {
            selectedIndex = direction == .next ? 0 : samples.count - 1
            return
        }
        switch direction {
        case .previous:
            selectedIndex = max(0, current - 1)
        case .next:
            selectedIndex = min(samples.count - 1, current + 1)
        }
    }

    /// Maps a horizontal position fraction in `0...1` across equal-width bar columns to a sample index.
    public func index(atBarFraction fraction: Double) -> Int? {
        guard !samples.isEmpty else { return nil }
        let clamped = min(max(fraction, 0), 1)
        return min(samples.count - 1, max(0, Int(floor(clamped * Double(samples.count)))))
    }

    /// Maps a horizontal position fraction in `0...1` across evenly spaced continuous points to the
    /// nearest sample index.
    public func index(atPointFraction fraction: Double) -> Int? {
        guard !samples.isEmpty else { return nil }
        guard samples.count > 1 else { return 0 }
        let clamped = min(max(fraction, 0), 1)
        return min(samples.count - 1, max(0, Int((clamped * Double(samples.count - 1)).rounded())))
    }

    /// Three-label compact axis for AX5 (`screens/iphone/polish-chart-scrub-ax5.elyx`): first,
    /// active/middle, and last indices without duplicates so labels stay readable at large sizes.
    public func compactAxisIndices() -> [Int] {
        let count = samples.count
        guard count > 3 else { return Array(0..<count) }
        let last = count - 1
        let middle: Int
        if let active = highlightedIndex, active > 0, active < last {
            middle = active
        } else {
            middle = count / 2
        }
        return [0, middle, last]
    }

    // MARK: - Formatting helpers

    /// Splits a quantity into a large headline number and an optional trailing unit so numbers stay
    /// bold and tabular while units sit cleanly beside them in secondary text.
    public static func splitQuantity(_ quantity: WidgetQuantity, formatter: WidgetFormatter) -> (value: String, unit: String?) {
        if let display = quantity.display, !display.isEmpty {
            return (display, nil)
        }
        guard let value = quantity.value, value != .null else {
            return (WidgetFormatter.unknown, nil)
        }
        switch quantity.format {
        case .currency, .percent, .bytes, .duration, .text, .date, .time, .datetime, .relative, .countdown:
            return (formatter.string(quantity), nil)
        case .number, .integer:
            guard case .number = value, let rawUnit = quantity.unit, !rawUnit.isEmpty else {
                return (formatter.string(quantity), nil)
            }
            if WidgetFormatter.isTight(rawUnit) {
                return (formatter.string(quantity), nil)
            }
            var bare = quantity
            bare.unit = nil
            bare.unitOne = nil
            let resolvedUnit: String
            if let one = quantity.unitOne, !one.isEmpty, WidgetFormatter.number(quantity) == 1 {
                resolvedUnit = one
            } else {
                resolvedUnit = rawUnit
            }
            return (formatter.string(bare), resolvedUnit)
        }
    }

    private static let weekdayMap: [String: String] = [
        "mon": "Monday",
        "tue": "Tuesday",
        "wed": "Wednesday",
        "thu": "Thursday",
        "fri": "Friday",
        "sat": "Saturday",
        "sun": "Sunday",
    ]

    private static func allWeekdayAbbreviations(_ values: [String]) -> Bool {
        guard !values.isEmpty else { return false }
        return values.allSatisfy { weekdayMap[$0.lowercased()] != nil }
    }

    private static func axisLabel(_ raw: String, x: ChartWidget.X?, formatter: WidgetFormatter, calendar: Calendar) -> String {
        switch x?.kind ?? .label {
        case .label:
            return raw
        case .date:
            if let components = JSONSchemaValidator.parseDate(raw),
               let date = calendar.date(from: components),
               calendar.isDateInToday(date) {
                return String(localized: "Today")
            }
            if x?.unit == .month, let components = JSONSchemaValidator.parseDate(raw), let month = components.month,
               calendar.shortMonthSymbols.indices.contains(month - 1) {
                return calendar.shortMonthSymbols[month - 1]
            }
            return formatter.date(raw).map { $0.split(separator: " ").suffix(2).joined(separator: " ") } ?? raw
        case .time:
            return formatter.time(raw) ?? raw
        }
    }

    private static func headlineLabel(
        _ raw: String,
        axisLabel: String,
        x: ChartWidget.X?,
        expandWeekday: Bool,
        formatter: WidgetFormatter,
        calendar: Calendar
    ) -> String {
        switch x?.kind ?? .label {
        case .label:
            if expandWeekday, let full = weekdayMap[raw.lowercased()] {
                return full
            }
            return raw
        case .date:
            if let components = JSONSchemaValidator.parseDate(raw),
               let date = calendar.date(from: components),
               calendar.isDateInToday(date) {
                return String(localized: "Today")
            }
            return formatter.date(raw) ?? axisLabel
        case .time:
            return formatter.time(raw) ?? axisLabel
        }
    }

    private static func joinSpoken(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

import HermesKit
import SwiftUI

/// "What Hermes checked" (`docs/errors.md` §3.1): one row per step of the connection ladder, how
/// far it got and what it found. Check Again updates the rows as each step answers.
struct ProblemChecks: View {
    let rows: [ProblemCheckRow]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What Hermes checked")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(rows) { row in
                    ProblemCheckLine(row: row)
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.snappy, value: rows)
    }
}

/// One step: its glyph, its name and the short word for what it found.
private struct ProblemCheckLine: View {
    let row: ProblemCheckRow

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.problemIsNarrow) private var isNarrow

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize || isNarrow {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    glyph
                    VStack(alignment: .leading, spacing: 2) {
                        label
                        value
                    }
                }
            } else {
                HStack(spacing: 10) {
                    glyph
                    label
                    Spacer(minLength: 8)
                    value
                }
            }
        }
        .frame(minHeight: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }

    private var label: some View {
        Text(row.label)
            .font(.subheadline)
            .foregroundStyle(row.state == .notReached ? Theme.tertiaryText : Theme.primaryText)
    }

    @ViewBuilder private var value: some View {
        if let value = row.value {
            Text(value)
                .font(.footnote)
                .foregroundStyle(row.state == .failed ? Theme.danger : Theme.secondaryText)
        }
    }

    @ViewBuilder private var glyph: some View {
        Group {
            switch row.state {
            case .passed:
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.success)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.danger)
            case .checking:
                Spinner(size: .mini)
            case .notReached:
                Circle()
                    .strokeBorder(Theme.tertiaryText, style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.6]))
                    .frame(width: 13, height: 13)
            }
        }
        .font(.system(size: 15))
        .frame(width: 18, height: 18)
    }
}

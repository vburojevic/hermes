import HermesKit
import SwiftUI

nonisolated struct HermesNextContextCategory: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let tokens: Int
    let estimated: Bool
}

nonisolated struct HermesNextContextBreakdown: Sendable {
    let contextUsed: Int?
    let contextMax: Int?
    let contextPercent: Double?
    let contextSource: String?
    let contextEstimated: Bool
    let estimatedTotal: Int?
    let categories: [HermesNextContextCategory]

    var remainingTokens: Int? {
        guard let used = contextUsed, let max = contextMax, max > 0 else { return nil }
        return Swift.max(0, max - used)
    }

    var effectivePercent: Double? {
        if let pct = contextPercent { return Swift.min(Swift.max(pct, 0), 100) }
        guard let used = contextUsed, let max = contextMax, max > 0 else { return nil }
        return Swift.min(Swift.max(Double(used) / Double(max) * 100.0, 0), 100)
    }

    var categoryDenominator: Int {
        if let total = estimatedTotal, total > 0 { return total }
        let sum = categories.reduce(0) { $0 + Swift.max(0, $1.tokens) }
        return Swift.max(sum, 1)
    }

    var denominatorIsEstimatedTotal: Bool {
        if let total = estimatedTotal, total > 0 { return true }
        return false
    }

    static func parse(_ json: JSONValue) -> HermesNextContextBreakdown {
        let used = intValue(json["context_used"]) ?? intValue(json["used_tokens"]) ?? intValue(json["used"])
        let maxVal = intValue(json["context_max"]) ?? intValue(json["max_tokens"]) ?? intValue(json["limit"])
        let pct = doubleValue(json["context_percent"]) ?? doubleValue(json["percent"])
        let source = json["context_source"]?.stringValue ?? json["source"]?.stringValue
        let estimated = boolValue(json["context_estimated"]) ?? true
        let estTotal = intValue(json["estimated_total"]) ?? intValue(json["categories_total"])

        var items: [HermesNextContextCategory] = []
        if case .array(let rawCategories)? = json["categories"] {
            for (idx, entry) in rawCategories.enumerated() {
                let id = entry["id"]?.stringValue ?? entry["key"]?.stringValue ?? "cat-\(idx)"
                let label = entry["label"]?.stringValue ?? entry["name"]?.stringValue ?? id
                let tokens = intValue(entry["tokens"]) ?? intValue(entry["value"]) ?? 0
                let catEstimated = boolValue(entry["estimated"]) ?? estimated
                items.append(HermesNextContextCategory(
                    id: id,
                    label: label,
                    tokens: Swift.max(0, tokens),
                    estimated: catEstimated
                ))
            }
        }
        return HermesNextContextBreakdown(
            contextUsed: used,
            contextMax: maxVal,
            contextPercent: pct,
            contextSource: source,
            contextEstimated: estimated,
            estimatedTotal: estTotal,
            categories: items
        )
    }

    private static func intValue(_ value: JSONValue?) -> Int? {
        guard let value else { return nil }
        switch value {
        case .number(let n): return Int(n.rounded())
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    private static func doubleValue(_ value: JSONValue?) -> Double? {
        guard let value else { return nil }
        switch value {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    private static func boolValue(_ value: JSONValue?) -> Bool? {
        guard let value else { return nil }
        if case .bool(let b) = value { return b }
        return nil
    }
}

enum HermesNextContextFormatters {
    static func tokens(_ count: Int) -> String {
        let value = Swift.max(0, count)
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return "\(value)"
    }

    static func percent(_ value: Double) -> String {
        let clamped = Swift.min(Swift.max(value, 0), 100)
        if clamped < 10 && clamped > 0 {
            return String(format: "%.1f%%", clamped)
        }
        return String(format: "%.0f%%", clamped.rounded())
    }

    /// Returns only context window usage matching the current model (if reported); never substitutes cumulative totalTokens.
    static func latestContextUsage(in conversation: ConversationModel) -> TokenUsage? {
        let currentModel = conversation.model?.model
        for item in conversation.rows.reversed() {
            guard case .assistant(let turn) = item, let usage = turn.usage else { continue }
            guard usage.contextUsed != nil || usage.contextPercent != nil else { continue }
            if let currentModel, let usageModel = usage.model, !usageModel.isEmpty, usageModel != currentModel {
                continue
            }
            return usage
        }
        return nil
    }

    static func ringPercent(for usage: TokenUsage?) -> Double? {
        guard let usage else { return nil }
        if let pct = usage.contextPercent { return Swift.min(Swift.max(pct, 0), 100) }
        if let used = usage.contextUsed, let max = usage.contextMax, max > 0 {
            return Swift.min(Swift.max(Double(used) / Double(max) * 100.0, 0), 100)
        }
        return nil
    }

    static func ringColor(for percent: Double) -> Color {
        if percent >= 92 { return Theme.danger }
        if percent >= 80 { return .orange }
        return .accentColor
    }
}

struct HermesNextContextUsageRingButton: View {
    @Bindable var conversation: ConversationModel
    let action: () -> Void

    private var usage: TokenUsage? {
        HermesNextContextFormatters.latestContextUsage(in: conversation)
    }

    private var percent: Double? {
        HermesNextContextFormatters.ringPercent(for: usage)
    }

    var body: some View {
        Button(action: action) {
            if let percent {
                let progress = Swift.min(Swift.max(percent / 100.0, 0.02), 1.0)
                ZStack {
                    Circle()
                        .stroke(Theme.secondaryText.opacity(0.24), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(
                            HermesNextContextFormatters.ringColor(for: percent),
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 18, height: 18)
                .padding(3)
            } else {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("hermesnext.contextUsage")
        .help(accessibilityText)
    }

    private var accessibilityText: String {
        if let percent {
            return String(localized: "Context Usage") + " " + HermesNextContextFormatters.percent(percent)
        }
        return String(localized: "Context Usage")
    }
}

struct HermesNextContextUsageSheet: View {
    @Bindable var conversation: ConversationModel
    let canCompact: Bool
    let compactUnavailableReason: String?
    let onCompact: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var loadState: LoadState = .idle
    @State private var refreshNonce = UUID()

    private enum FallbackReason {
        case noSession
        case httpOnly
        case disconnected
        case unsupportedRPC
        case timeout
        case failed(String)

        var message: String {
            switch self {
            case .noSession:
                return String(localized: "Send a message first to inspect context usage for this chat.")
            case .httpOnly:
                return String(localized: "This gateway is running in HTTP-only mode and does not provide category breakdown.")
            case .disconnected:
                return String(localized: "Gateway connection is not ready. Showing last known context summary if available.")
            case .unsupportedRPC:
                return String(localized: "This gateway version does not support detailed context breakdown yet.")
            case .timeout:
                return String(localized: "Context breakdown request timed out. Tap Refresh to try again.")
            case .failed(let detail):
                return detail
            }
        }
    }

    private enum LoadState {
        case idle
        case loading
        case loaded(HermesNextContextBreakdown)
        case fallback(TokenUsage?, FallbackReason)
    }

    private struct RequestToken: Equatable {
        let requestID: UUID
        let gatewayID: UUID?
        let sessionID: String
        let model: String?
    }

    private nonisolated struct TimeoutError: Error {}

    var body: some View {
        NavigationStack {
            List {
                switch loadState {
                case .idle, .loading:
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(String(localized: "Loading context breakdown…"))
                                .foregroundStyle(Theme.secondaryText)
                        }
                        .padding(.vertical, 6)
                    }
                case .loaded(let breakdown):
                    summarySection(
                        used: breakdown.contextUsed,
                        max: breakdown.contextMax,
                        percent: breakdown.effectivePercent,
                        remaining: breakdown.remainingTokens,
                        source: breakdown.contextSource,
                        estimated: breakdown.contextEstimated
                    )
                    categoriesSection(breakdown)
                case .fallback(let usage, let reason):
                    if let usage, let pct = HermesNextContextFormatters.ringPercent(for: usage) {
                        let remaining: Int? = {
                            guard let used = usage.contextUsed, let max = usage.contextMax, max > 0 else { return nil }
                            return Swift.max(0, max - used)
                        }()
                        summarySection(
                            used: usage.contextUsed,
                            max: usage.contextMax,
                            percent: pct,
                            remaining: remaining,
                            source: nil,
                            estimated: true
                        )
                    }
                    Section {
                        Label(reason.message, systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }

                if let onCompact {
                    Section {
                        Button {
                            dismiss()
                            onCompact()
                        } label: {
                            HStack {
                                Spacer()
                                Label(String(localized: "Compact Context"), systemImage: "arrow.down.right.and.arrow.up.left")
                                    .font(.headline)
                                Spacer()
                            }
                        }
                        .disabled(!canCompact)
                    } footer: {
                        if !canCompact, let compactUnavailableReason, !compactUnavailableReason.isEmpty {
                            Text(compactUnavailableReason)
                        } else {
                            Text(String(localized: "Compacting summarizes older turns to free context space without clearing your current draft."))
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "Context Usage"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        refreshNonce = UUID()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(String(localized: "Refresh"))
                    .disabled(isLoading)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: taskTriggerKey) {
            await loadBreakdown()
        }
    }

    private var isLoading: Bool {
        if case .loading = loadState { return true }
        return false
    }

    private var taskTriggerKey: String {
        let gw = conversation.workspace?.bot.id.uuidString ?? "none"
        let sid = conversation.runtimeSessionID ?? conversation.sessionID ?? "none"
        let model = conversation.model?.model ?? "default"
        return "\(gw)|\(sid)|\(model)|\(refreshNonce.uuidString)"
    }

    @ViewBuilder
    private func summarySection(
        used: Int?,
        max: Int?,
        percent: Double?,
        remaining: Int?,
        source: String?,
        estimated: Bool
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    if let used, let max, max > 0 {
                        Text("\(HermesNextContextFormatters.tokens(used)) / \(HermesNextContextFormatters.tokens(max))")
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                    } else if let used {
                        Text(HermesNextContextFormatters.tokens(used))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        Text("—")
                            .font(.title3.weight(.semibold))
                    }
                    Spacer()
                    if let percent {
                        Text(HermesNextContextFormatters.percent(percent))
                            .font(.headline)
                            .monospacedDigit()
                            .foregroundStyle(HermesNextContextFormatters.ringColor(for: percent))
                    }
                }

                if let percent {
                    ProgressView(value: Swift.min(Swift.max(percent / 100.0, 0), 1))
                        .tint(HermesNextContextFormatters.ringColor(for: percent))
                }

                HStack(spacing: 12) {
                    if let remaining {
                        Text(String(localized: "Remaining") + ": " + HermesNextContextFormatters.tokens(remaining))
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                            .monospacedDigit()
                    }
                    Spacer()
                    if let source, !source.isEmpty {
                        Text(estimated ? "\(String(localized: "Estimated")) · \(source)" : source)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Theme.surface, in: Capsule())
                    } else if estimated {
                        Text(String(localized: "Estimated"))
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Theme.surface, in: Capsule())
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func categoriesSection(_ breakdown: HermesNextContextBreakdown) -> some View {
        if !breakdown.categories.isEmpty {
            let denominator = breakdown.categoryDenominator
            Section {
                ForEach(breakdown.categories) { category in
                    let ratio = Swift.min(Swift.max(Double(category.tokens) / Double(denominator), 0), 1)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(category.label)
                                .font(.subheadline)
                            Spacer()
                            Text(HermesNextContextFormatters.tokens(category.tokens))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(Theme.secondaryText)
                            Text("(\(HermesNextContextFormatters.percent(ratio * 100)))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.tertiaryText)
                        }
                        ProgressView(value: ratio)
                            .tint(.accentColor)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(String(localized: "Estimated Breakdown"))
            } footer: {
                if breakdown.denominatorIsEstimatedTotal {
                    Text(String(localized: "Category shares are estimated against estimated_total."))
                } else {
                    Text(String(localized: "Category shares are estimated against the sum of reported categories."))
                }
            }
        }
    }

    @MainActor
    private func loadBreakdown() async {
        let fallbackUsage = HermesNextContextFormatters.latestContextUsage(in: conversation)
        guard let sessionID = conversation.runtimeSessionID ?? conversation.sessionID, !sessionID.isEmpty else {
            loadState = .fallback(nil, .noSession)
            return
        }
        guard let roster = conversation.gatewayRosterForCheckpoints else {
            loadState = .fallback(fallbackUsage, .httpOnly)
            return
        }
        guard roster.state.isOnline else {
            loadState = .fallback(fallbackUsage, .disconnected)
            return
        }

        let token = RequestToken(
            requestID: UUID(),
            gatewayID: conversation.workspace?.bot.id,
            sessionID: sessionID,
            model: conversation.model?.model
        )
        loadState = .loading

        var params: [String: JSONValue] = ["session_id": .string(sessionID)]
        if let profile = conversation.gatewayProfileForCheckpoints, !profile.isEmpty {
            params["profile"] = .string(profile)
        }

        do {
            let result = try await Self.requestWithBoundedTimeout(roster: roster, params: params, seconds: 10)
            guard !Task.isCancelled, isCurrentToken(token) else { return }
            let breakdown = HermesNextContextBreakdown.parse(result)
            loadState = .loaded(breakdown)
        } catch is CancellationError {
            return
        } catch is TimeoutError {
            guard isCurrentToken(token) else { return }
            loadState = .fallback(fallbackUsage, .timeout)
        } catch let rpcError as GatewayRPCError {
            guard isCurrentToken(token) else { return }
            let desc = rpcError.localizedDescription
            if desc.contains("-32601") || desc.localizedCaseInsensitiveContains("method not found") {
                loadState = .fallback(fallbackUsage, .unsupportedRPC)
            } else {
                loadState = .fallback(fallbackUsage, .failed(desc))
            }
        } catch {
            guard isCurrentToken(token) else { return }
            loadState = .fallback(fallbackUsage, .failed(error.localizedDescription))
        }
    }

    private func isCurrentToken(_ token: RequestToken) -> Bool {
        let currentGW = conversation.workspace?.bot.id
        let currentSID = conversation.runtimeSessionID ?? conversation.sessionID
        let currentModel = conversation.model?.model
        return currentGW == token.gatewayID && currentSID == token.sessionID && currentModel == token.model
    }

    private static func requestWithBoundedTimeout(
        roster: BotRoster,
        params: [String: JSONValue],
        seconds: Int
    ) async throws -> JSONValue {
        try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask {
                try await roster.request("session.context_breakdown", params, timeout: .seconds(seconds))
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw TimeoutError()
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }
}

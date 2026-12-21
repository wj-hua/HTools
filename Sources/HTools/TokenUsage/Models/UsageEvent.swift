import Foundation

/// A single token-consuming turn from one of the tracked tools.
struct UsageEvent: Codable {
    static let unknownModelName = "未知模型"

    let tool: Tool
    let date: Date
    let inputTokens: Int
    let cacheReadTokens: Int
    let cacheCreationTokens: Int
    let outputTokens: Int
    let reasoningTokens: Int

    /// The specific model identifier used for this turn, when the source records one.
    let model: String?

    /// The tool's own identifier for the request that produced this turn, when it
    /// exposes one. Used to drop repeats when a tool copies an entry into a second
    /// file so the same request is not counted twice.
    let requestID: String?

    init(
        tool: Tool,
        date: Date,
        inputTokens: Int,
        cacheReadTokens: Int,
        cacheCreationTokens: Int,
        outputTokens: Int,
        reasoningTokens: Int,
        model: String? = nil,
        requestID: String? = nil
    ) {
        self.tool = tool
        self.date = date
        self.inputTokens = inputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = (trimmed?.isEmpty == false) ? trimmed : nil
        self.requestID = requestID
    }

    var totalTokens: Int {
        inputTokens + cacheReadTokens + cacheCreationTokens + outputTokens + reasoningTokens
    }

    static func displayModelName(_ model: String?) -> String {
        guard let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return unknownModelName
        }
        return trimmed
    }
}

/// Token breakdown totals for a single model or aggregate slice.
struct TokenTotals {
    var inputTokens = 0
    var cacheReadTokens = 0
    var cacheCreationTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0

    var totalTokens: Int {
        inputTokens + cacheReadTokens + cacheCreationTokens + outputTokens + reasoningTokens
    }

    mutating func add(_ event: UsageEvent) {
        inputTokens += event.inputTokens
        cacheReadTokens += event.cacheReadTokens
        cacheCreationTokens += event.cacheCreationTokens
        outputTokens += event.outputTokens
        reasoningTokens += event.reasoningTokens
    }

    mutating func merge(_ other: TokenTotals) {
        inputTokens += other.inputTokens
        cacheReadTokens += other.cacheReadTokens
        cacheCreationTokens += other.cacheCreationTokens
        outputTokens += other.outputTokens
        reasoningTokens += other.reasoningTokens
    }
}

/// Aggregated totals for one model across one or more tools.
struct ModelUsageSummary: Identifiable {
    let model: String
    let totals: TokenTotals
    let totalsByTool: [Tool: TokenTotals]

    var id: String { model }

    var sortedTools: [Tool] {
        totalsByTool.keys.sorted { t1, t2 in
            let c1 = totalsByTool[t1]?.totalTokens ?? 0
            let c2 = totalsByTool[t2]?.totalTokens ?? 0
            return c1 != c2 ? c1 > c2 : t1.rawValue < t2.rawValue
        }
    }
}

/// Aggregated totals for one tool within a bucket (an hour, a day, a whole range, ...).
struct ToolTotals {
    var inputTokens = 0
    var cacheReadTokens = 0
    var cacheCreationTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0
    var totalsByModel: [String: TokenTotals] = [:]

    var totalTokens: Int {
        inputTokens + cacheReadTokens + cacheCreationTokens + outputTokens + reasoningTokens
    }

    mutating func add(_ event: UsageEvent) {
        inputTokens += event.inputTokens
        cacheReadTokens += event.cacheReadTokens
        cacheCreationTokens += event.cacheCreationTokens
        outputTokens += event.outputTokens
        reasoningTokens += event.reasoningTokens
        let modelName = UsageEvent.displayModelName(event.model)
        totalsByModel[modelName, default: TokenTotals()].add(event)
    }

    var sortedModels: [(model: String, totals: TokenTotals)] {
        totalsByModel
            .filter { $0.value.totalTokens > 0 }
            .map { (model: $0.key, totals: $0.value) }
            .sorted { lhs, rhs in
                lhs.totals.totalTokens != rhs.totals.totalTokens
                    ? lhs.totals.totalTokens > rhs.totals.totalTokens
                    : lhs.model < rhs.model
            }
    }
}

/// One row in the aggregated usage list: a time bucket with per-tool totals.
struct UsageBucket: Identifiable {
    let id: String
    let label: String
    let startDate: Date
    var totalsByTool: [Tool: ToolTotals] = [:]

    var combinedTotal: Int {
        totalsByTool.values.reduce(0) { $0 + $1.totalTokens }
    }

    /// Aggregated model summaries across all tools in this bucket, sorted by total tokens descending.
    var sortedModels: [ModelUsageSummary] {
        var totalsByModel: [String: TokenTotals] = [:]
        var toolBreakdownByModel: [String: [Tool: TokenTotals]] = [:]

        for (tool, toolTotals) in totalsByTool {
            for (model, modelTotals) in toolTotals.totalsByModel where modelTotals.totalTokens > 0 {
                totalsByModel[model, default: TokenTotals()].merge(modelTotals)
                toolBreakdownByModel[model, default: [:]][tool, default: TokenTotals()].merge(modelTotals)
            }
        }

        return totalsByModel
            .map { model, totals in
                ModelUsageSummary(
                    model: model,
                    totals: totals,
                    totalsByTool: toolBreakdownByModel[model] ?? [:]
                )
            }
            .sorted { lhs, rhs in
                lhs.totals.totalTokens != rhs.totals.totalTokens
                    ? lhs.totals.totalTokens > rhs.totals.totalTokens
                    : lhs.model < rhs.model
            }
    }
}

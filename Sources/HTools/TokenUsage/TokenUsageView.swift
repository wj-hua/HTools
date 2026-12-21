import Charts
import SwiftUI

struct TokenUsageView: View {
    @ObservedObject var store: UsageStore
    @AppStorage("tokenGranularity") private var granularity: Granularity = .day
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTrendDate: Date?
    @State private var showAllSummaryModels = false

    private var buckets: [UsageBucket] {
        store.buckets(for: granularity)
    }

    private var tools: [Tool] {
        Tool.allCases.filter { store.availableTools.contains($0) }
    }

    var body: some View {
        Group {
            if store.events.isEmpty {
                if store.isRefreshing {
                    ProgressView("正在扫描本地 Token 日志…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("暂无 Token 消耗数据", systemImage: "chart.bar.doc.horizontal")
                    } description: {
                        Text("支持 Claude Code、Codex、agy、DeepSeek Harness 的本地日志")
                    } actions: {
                        Button("重新扫描") { store.refresh() }
                    }
                }
            } else {
                content
            }
        }
        .navigationTitle("Token 用量")
        .navigationSubtitle(lastRefreshedText)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("统计周期", selection: $granularity) {
                    ForEach(Granularity.allCases) { g in
                        Text(g.rawValue).tag(g)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Picker("统计时区", selection: $store.timeZoneIdentifier) {
                    Text("跟随系统（\(TimeZone.autoupdatingCurrent.identifier)）").tag("")
                    Divider()
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { identifier in
                        Text(identifier.replacingOccurrences(of: "_", with: " ")).tag(identifier)
                    }
                }
                .help("选择 Token 统计时区")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.refresh()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeating, isActive: store.isRefreshing)
                }
                .help("重新扫描本地日志")
                .keyboardShortcut("r", modifiers: .command)
            }
        }
        // 页面可见且 App 在前台时，数据超过 1 分钟就自动重新扫描；
        // 未变化的日志文件走缓存，只解析新增内容。
        .task {
            while !Task.isCancelled {
                if NSApp.isActive { store.refreshIfStale() }
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshIfStale()
        }
    }

    private var lastRefreshedText: String {
        if store.isRefreshing { return "正在同步…" }
        guard let date = store.lastRefreshed else { return "" }
        return "同步于 \(date.formatted(date: .omitted, time: .shortened))"
    }

    private var content: some View {
        let bucket = currentBucket
        let models = bucket.sortedModels
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                overviewCard(bucket, models: models)
                if granularity != .total {
                    trendCard
                }
                toolGrid(bucket)
                if !models.isEmpty {
                    modelSummaryCard(bucket, models: models)
                }
            }
            .padding(20)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.standard, value: granularity)
        .onChange(of: granularity) { showAllSummaryModels = false }
    }

    // MARK: - 概览

    private func overviewCard(_ bucket: UsageBucket, models: [ModelUsageSummary]) -> some View {
        let total = bucket.combinedTotal
        return Card(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(periodTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        BigNumber(text: TokenFormat.string(total), unit: "tokens", size: 40)
                        Text(bucket.label)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if total > 0 {
                        HStack(alignment: .top, spacing: 24) {
                            if let topModel = models.first {
                                VStack(alignment: .trailing, spacing: 6) {
                                    Text("主力模型")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Text(topModel.model)
                                        .font(.title3.weight(.semibold))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: 260, alignment: .trailing)
                                        .help(topModel.model)
                                    Text("占 \(TokenFormat.percentage(value: topModel.totals.totalTokens, total: total))")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            if let top = sortedTools(in: bucket).first,
                               let topTotal = bucket.totalsByTool[top]?.totalTokens, topTotal > 0 {
                                VStack(alignment: .trailing, spacing: 6) {
                                    Text("主力工具")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    HStack(spacing: 8) {
                                        IconTile(image: top.logo, tint: top.accentColor, size: 28)
                                        Text(top.rawValue)
                                            .font(.title3.weight(.semibold))
                                    }
                                    Text("占 \(TokenFormat.percentage(value: topTotal, total: total))")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }
                    }
                }

                if total > 0 {
                    ProportionBar(
                        segments: tools.map { tool in
                            .init(
                                id: tool.id,
                                color: tool.accentColor,
                                value: Double(bucket.totalsByTool[tool]?.totalTokens ?? 0)
                            )
                        },
                        height: 10
                    )

                    HStack(spacing: 16) {
                        ForEach(sortedTools(in: bucket)) { tool in
                            let amount = bucket.totalsByTool[tool]?.totalTokens ?? 0
                            if amount > 0 {
                                HStack(spacing: 5) {
                                    Circle().fill(tool.accentColor).frame(width: 7, height: 7)
                                    Text(tool.shortName)
                                        .foregroundStyle(.secondary)
                                    Text(TokenFormat.percentage(value: amount, total: total))
                                        .monospacedDigit()
                                }
                                .font(.caption)
                            }
                        }
                    }
                } else {
                    Text("当前周期暂无模型 Token 消耗")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 趋势

    private struct TrendPoint: Identifiable {
        let id: String
        let date: Date
        let tool: Tool
        let tokens: Int
    }

    private var trendBuckets: [UsageBucket] {
        let limit: Int
        switch granularity {
        case .hour: limit = 24
        case .day: limit = 14
        case .week, .month: limit = 12
        case .total: limit = 0
        }
        return Array(buckets.prefix(limit).reversed())
    }

    private var trendPoints: [TrendPoint] {
        trendBuckets.flatMap { bucket in
            tools.compactMap { tool -> TrendPoint? in
                guard let amount = bucket.totalsByTool[tool]?.totalTokens, amount > 0 else { return nil }
                return TrendPoint(id: "\(bucket.id)-\(tool.id)", date: bucket.startDate, tool: tool, tokens: amount)
            }
        }
    }

    private var chartUnit: Calendar.Component {
        switch granularity {
        case .hour: return .hour
        case .day: return .day
        case .week: return .weekOfYear
        case .month, .total: return .month
        }
    }

    private var chartCalendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = store.timeZone
        return calendar
    }

    private var selectedTrendBucket: UsageBucket? {
        guard let selectedTrendDate,
              let interval = chartCalendar.dateInterval(of: chartUnit, for: selectedTrendDate) else { return nil }
        return trendBuckets.first { $0.startDate == interval.start && $0.combinedTotal > 0 }
    }

    private var trendCard: some View {
        let selectedBucket = selectedTrendBucket
        return Card(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader("趋势", systemImage: "chart.bar.fill") {
                    Text("最近 \(Set(trendPoints.map(\.date)).count) 个\(granularity.rawValue)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Chart {
                    ForEach(trendPoints) { point in
                        BarMark(
                            x: .value("时间", point.date, unit: chartUnit),
                            y: .value("Tokens", point.tokens)
                        )
                        .foregroundStyle(by: .value("工具", point.tool.rawValue))
                        .cornerRadius(3)
                        .opacity(selectedBucket == nil || selectedBucket?.startDate == point.date ? 1 : 0.35)
                    }
                    if let selectedBucket {
                        RuleMark(x: .value("时间", selectedBucket.startDate, unit: chartUnit))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .annotation(
                                position: .top,
                                spacing: 8,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                            ) {
                                trendDetails(selectedBucket)
                                    .allowsHitTesting(false)
                            }
                    }
                }
                .environment(\.timeZone, store.timeZone)
                .environment(\.calendar, chartCalendar)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Color.clear
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    guard let plotFrame = proxy.plotFrame,
                                          geometry[plotFrame].contains(location) else {
                                        selectedTrendDate = nil
                                        return
                                    }
                                    selectedTrendDate = proxy.value(
                                        atX: location.x - geometry[plotFrame].minX,
                                        as: Date.self
                                    )
                                case .ended:
                                    selectedTrendDate = nil
                                }
                            }
                    }
                }
                .chartForegroundStyleScale(
                    domain: tools.map(\.rawValue),
                    range: tools.map(\.accentColor)
                )
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let tokens = value.as(Int.self) {
                                Text(TokenFormat.string(tokens))
                            }
                        }
                    }
                }
                .chartLegend(position: .bottom, alignment: .leading, spacing: 12)
                .frame(height: 220)
            }
        }
        .onChange(of: granularity) { selectedTrendDate = nil }
        .onChange(of: store.timeZoneIdentifier) { selectedTrendDate = nil }
    }

    private func trendDetails(_ bucket: UsageBucket) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(trendPeriodLabel(bucket))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("总用量：\(TokenFormat.string(bucket.combinedTotal)) tokens")
                .font(.callout.weight(.semibold))
            ForEach(sortedTools(in: bucket)) { tool in
                if let toolTotals = bucket.totalsByTool[tool], toolTotals.totalTokens > 0 {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Circle().fill(tool.accentColor).frame(width: 7, height: 7)
                            Text(tool.rawValue)
                            Spacer(minLength: 16)
                            Text(TokenFormat.string(toolTotals.totalTokens))
                        }
                        .font(.caption)

                        let toolModels = toolTotals.sortedModels
                        if !toolModels.isEmpty {
                            Text(trendModelLine(toolModels))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 15)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .monospacedDigit()
        .padding(12)
        .frame(maxWidth: 320, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func trendModelLine(_ models: [(model: String, totals: TokenTotals)]) -> String {
        let preview = models.prefix(3).map { "\($0.model) \(TokenFormat.string($0.totals.totalTokens))" }
        var line = preview.joined(separator: " · ")
        if models.count > 3 {
            line += " 等 \(models.count) 个"
        }
        return line
    }

    private func trendPeriodLabel(_ bucket: UsageBucket) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = chartCalendar
        formatter.timeZone = store.timeZone
        switch granularity {
        case .hour: formatter.dateFormat = "yyyy年M月d日 HH:mm"
        case .day, .week: formatter.dateFormat = "yyyy年M月d日"
        case .month, .total: formatter.dateFormat = "yyyy年M月"
        }
        let start = formatter.string(from: bucket.startDate)
        if granularity == .week,
           let end = chartCalendar.date(byAdding: .day, value: 6, to: bucket.startDate) {
            return "\(start) – \(formatter.string(from: end))"
        }
        return start
    }

    // MARK: - 各工具明细

    private func toolGrid(_ bucket: UsageBucket) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], spacing: 14) {
            ForEach(sortedTools(in: bucket)) { tool in
                ToolUsageCard(
                    tool: tool,
                    totals: bucket.totalsByTool[tool] ?? ToolTotals(),
                    periodTotal: bucket.combinedTotal
                )
            }
        }
    }

    private func sortedTools(in bucket: UsageBucket) -> [Tool] {
        tools.sorted { t1, t2 in
            let c1 = bucket.totalsByTool[t1]?.totalTokens ?? 0
            let c2 = bucket.totalsByTool[t2]?.totalTokens ?? 0
            return c1 != c2 ? c1 > c2 : t1.rawValue < t2.rawValue
        }
    }

    // MARK: - 模型明细

    private func modelSummaryCard(_ bucket: UsageBucket, models: [ModelUsageSummary]) -> some View {
        let total = bucket.combinedTotal
        let previewLimit = 8
        let displayed = showAllSummaryModels ? models : Array(models.prefix(previewLimit))

        return Card(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader("模型明细", systemImage: "cpu") {
                    Text("共 \(models.count) 个模型")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(displayed) { item in
                        ModelSummaryRow(item: item, periodTotal: total)
                    }
                }

                if models.count > previewLimit {
                    Button {
                        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy) {
                            showAllSummaryModels.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(showAllSummaryModels ? "收起" : "展开其余 \(models.count - previewLimit) 个模型")
                            Image(systemName: showAllSummaryModels ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                }
            }
        }
    }

    // MARK: - 当前周期

    private var periodTitle: String {
        switch granularity {
        case .hour: return "本小时消耗"
        case .day: return "今日消耗"
        case .week: return "本周消耗"
        case .month: return "本月消耗"
        case .total: return "历史累计消耗"
        }
    }

    private var currentBucket: UsageBucket {
        store.currentBucket(for: granularity)
    }
}

private struct ToolUsageCard: View {
    let tool: Tool
    let totals: ToolTotals
    let periodTotal: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAllModels = false

    private let previewLimit = 4
    private var isActive: Bool { totals.totalTokens > 0 }
    private var share: Double {
        periodTotal > 0 ? Double(totals.totalTokens) / Double(periodTotal) : 0
    }

    var body: some View {
        let models = totals.sortedModels
        let displayedModels = showAllModels ? models : Array(models.prefix(previewLimit))

        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    IconTile(image: tool.logo, tint: tool.accentColor, size: 32, isActive: isActive)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tool.rawValue)
                            .font(.headline)
                        Text(isActive ? "占本期 \(TokenFormat.percentage(value: totals.totalTokens, total: periodTotal))" : "本期未使用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Text(TokenFormat.string(totals.totalTokens))
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(isActive ? .primary : .secondary)
                        .contentTransition(.numericText())
                }

                ProgressView(value: share)
                    .progressViewStyle(.linear)
                    .tint(tool.accentColor)

                if isActive {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            MetricCell(label: "输入", value: TokenFormat.string(totals.inputTokens), tint: tool.accentColor)
                            MetricCell(label: "输出", value: TokenFormat.string(totals.outputTokens), tint: .indigo)
                            MetricCell(label: "思考", value: TokenFormat.string(totals.reasoningTokens), tint: .purple)
                        }
                        GridRow {
                            MetricCell(label: "缓存读取", value: TokenFormat.string(totals.cacheReadTokens), tint: .teal)
                            MetricCell(label: "缓存写入", value: TokenFormat.string(totals.cacheCreationTokens), tint: .orange)
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        }
                    }

                    if !models.isEmpty {
                        Divider().opacity(0.6)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("模型")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if models.count > 1 {
                                    Text("\(models.count) 个")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .monospacedDigit()
                                }
                            }

                            ForEach(displayedModels, id: \.model) { item in
                                let ratio = totals.totalTokens > 0
                                    ? Double(item.totals.totalTokens) / Double(totals.totalTokens)
                                    : 0
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(item.model)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        Text(TokenFormat.string(item.totals.totalTokens))
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                        Text(TokenFormat.percentage(value: item.totals.totalTokens, total: totals.totalTokens))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                            .frame(minWidth: 38, alignment: .trailing)
                                    }

                                    MiniShareBar(fraction: ratio, tint: tool.accentColor.opacity(0.75))
                                }
                                .help(modelBreakdownTooltip(model: item.model, totals: item.totals))
                            }

                            if models.count > previewLimit {
                                Button {
                                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy) {
                                        showAllModels.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(showAllModels ? "收起" : "展开其余 \(models.count - previewLimit) 个模型")
                                        Image(systemName: showAllModels ? "chevron.up" : "chevron.down")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                .buttonStyle(PressableButtonStyle(scale: 0.96))
                            }
                        }
                    }
                }
            }
        }
        .opacity(isActive ? 1 : 0.7)
    }
}

private struct ModelSummaryRow: View {
    let item: ModelUsageSummary
    let periodTotal: Int

    private var share: Double {
        periodTotal > 0 ? Double(item.totals.totalTokens) / Double(periodTotal) : 0
    }

    var body: some View {
        let modelTools = item.sortedTools
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.model)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.model)

                HStack(spacing: 6) {
                    ForEach(modelTools) { tool in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(tool.accentColor)
                                .frame(width: 6, height: 6)
                            Text(tool.shortName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 12)

                Text(TokenFormat.string(item.totals.totalTokens))
                    .font(.system(.callout, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                Text(TokenFormat.percentage(value: item.totals.totalTokens, total: periodTotal))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(minWidth: 44, alignment: .trailing)
            }

            GeometryReader { proxy in
                let filledWidth = max(3, proxy.size.width * share)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.12))
                    ProportionBar(
                        segments: modelTools.map { tool in
                            .init(
                                id: tool.id,
                                color: tool.accentColor,
                                value: Double(item.totalsByTool[tool]?.totalTokens ?? 0)
                            )
                        },
                        height: 5
                    )
                    .frame(width: min(proxy.size.width, filledWidth))
                }
            }
            .frame(height: 5)

            Text(modelBreakdownSummary(item.totals))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

private struct MiniShareBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.12))
                if fraction > 0 {
                    Capsule()
                        .fill(tint)
                        .frame(width: min(proxy.size.width, max(3, proxy.size.width * fraction)))
                }
            }
        }
        .frame(height: 3)
    }
}

private func modelBreakdownSummary(_ totals: TokenTotals) -> String {
    var parts = [
        "输入 \(TokenFormat.string(totals.inputTokens))",
        "输出 \(TokenFormat.string(totals.outputTokens))"
    ]
    if totals.reasoningTokens > 0 {
        parts.append("思考 \(TokenFormat.string(totals.reasoningTokens))")
    }
    if totals.cacheReadTokens > 0 {
        parts.append("缓存读 \(TokenFormat.string(totals.cacheReadTokens))")
    }
    if totals.cacheCreationTokens > 0 {
        parts.append("缓存写 \(TokenFormat.string(totals.cacheCreationTokens))")
    }
    return parts.joined(separator: " · ")
}

private func modelBreakdownTooltip(model: String, totals: TokenTotals) -> String {
    "\(model)\n\(modelBreakdownSummary(totals))"
}

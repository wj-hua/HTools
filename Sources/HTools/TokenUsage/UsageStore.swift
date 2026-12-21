import Foundation
import Combine

@MainActor
final class UsageStore: ObservableObject {
    @Published var events: [UsageEvent] = []
    @Published var isRefreshing = false
    @Published var lastRefreshed: Date?
    @Published var availableTools: Set<Tool> = []
    @Published private(set) var bucketsByGranularity: [Granularity: [UsageBucket]] = [:]

    @Published var timeZoneIdentifier: String = UserDefaults.standard.string(forKey: "tokenTimeZone") ?? "" {
        didSet {
            UserDefaults.standard.set(timeZoneIdentifier, forKey: "tokenTimeZone")
            bucketsByGranularity = Self.aggregate(events, timeZone: timeZone)
        }
    }

    var timeZone: TimeZone { Self.resolveTimeZone(timeZoneIdentifier) }

    static func resolveTimeZone(_ identifier: String) -> TimeZone {
        TimeZone(identifier: identifier) ?? .autoupdatingCurrent
    }

    nonisolated static func aggregate(_ events: [UsageEvent], timeZone: TimeZone) -> [Granularity: [UsageBucket]] {
        Dictionary(uniqueKeysWithValues: Granularity.allCases.map {
            ($0, UsageAggregator.buckets(for: events, granularity: $0, timeZone: timeZone))
        })
    }

    func buckets(for granularity: Granularity) -> [UsageBucket] {
        bucketsByGranularity[granularity] ?? []
    }

    /// 包含当前时刻的周期；该周期还没有任何消耗时返回一个空桶。
    func currentBucket(for granularity: Granularity) -> UsageBucket {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let now = Date()
        let allBuckets = buckets(for: granularity)

        switch granularity {
        case .hour:
            if let interval = calendar.dateInterval(of: .hour, for: now),
               let b = allBuckets.first(where: { interval.contains($0.startDate) }) {
                return b
            }
            return UsageBucket(id: "current-hour", label: now.formatted(Date.FormatStyle(timeZone: timeZone).hour().minute()), startDate: now)
        case .day:
            if let b = allBuckets.first(where: { calendar.isDate($0.startDate, inSameDayAs: now) }) {
                return b
            }
            return UsageBucket(id: "today", label: now.formatted(Date.FormatStyle(timeZone: timeZone).month().day().weekday()), startDate: now)
        case .week:
            if let interval = calendar.dateInterval(of: .weekOfYear, for: now),
               let b = allBuckets.first(where: { interval.contains($0.startDate) }) {
                return b
            }
            return UsageBucket(id: "this-week", label: "本周", startDate: now)
        case .month:
            if let b = allBuckets.first(where: { calendar.isDate($0.startDate, equalTo: now, toGranularity: .month) }) {
                return b
            }
            return UsageBucket(id: "this-month", label: now.formatted(Date.FormatStyle(timeZone: timeZone).year().month()), startDate: now)
        case .total:
            return allBuckets.first ?? UsageBucket(id: "total", label: "全部", startDate: .distantPast)
        }
    }

    /// A scan already in progress is not restarted: the detached parsing work cannot
    /// be cancelled anyway, and its result is at most a few seconds old.
    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            let selectedTimeZone = timeZone
            let (resultEvents, resultTools, resultBuckets) = await Self.loadAllData(timeZone: selectedTimeZone)
            self.events = resultEvents
            self.availableTools = resultTools
            self.bucketsByGranularity = selectedTimeZone == self.timeZone ? resultBuckets : Self.aggregate(resultEvents, timeZone: self.timeZone)
            self.lastRefreshed = Date()
            self.isRefreshing = false
            if ProcessInfo.processInfo.environment["USEDTOKEN_DEBUG_DUMP"] != nil {
                Self.debugDump(resultEvents)
            }
        }
    }

    /// Refreshes only when the data is older than `maxAge`. Cheap to call often:
    /// unchanged files are served from `UsageFileCache`.
    func refreshIfStale(maxAge: TimeInterval = 60) {
        if let lastRefreshed, Date().timeIntervalSince(lastRefreshed) < maxAge { return }
        refresh()
    }

    static func loadAllData(saveCache: Bool = true, timeZone: TimeZone = .current) async -> (events: [UsageEvent], tools: Set<Tool>, buckets: [Granularity: [UsageBucket]]) {
        await Task.detached(priority: .userInitiated) {
            var all: [UsageEvent] = []
            all.append(contentsOf: ClaudeCodeParser.parseAll())
            all.append(contentsOf: CodexParser.parseAll())
            all.append(contentsOf: AgyParser.parseAll())
            all.append(contentsOf: DeepSeekHarnessParser.parseAll())
            if saveCache { UsageFileCache.shared.save() }

            // Drop repeated requests from copied session histories before bucketing.
            var seenRequestIDs = Set<String>()
            all = all.filter { event in
                guard let requestID = event.requestID else { return true }
                return seenRequestIDs.insert(requestID).inserted
            }

            let buckets = aggregate(all, timeZone: timeZone)

            let tools = Set(all.map(\.tool))
            return (all, tools, buckets)
        }.value
    }

    private static func debugDump(_ events: [UsageEvent]) {
        print("== events by tool ==")
        for tool in Tool.allCases {
            let toolEvents = events.filter { $0.tool == tool }
            let total = toolEvents.reduce(0) { $0 + $1.totalTokens }
            print("\(tool.rawValue): \(toolEvents.count) events, \(total) tokens")
            var byModel: [String: Int] = [:]
            for event in toolEvents {
                byModel[UsageEvent.displayModelName(event.model), default: 0] += event.totalTokens
            }
            for (model, amount) in byModel.sorted(by: { $0.value > $1.value }) {
                print("    \(model): \(amount)")
            }
        }
        for g in Granularity.allCases {
            print("-- \(g.rawValue) --")
            for bucket in UsageAggregator.buckets(for: events, granularity: g).prefix(5) {
                print("  \(bucket.label): \(bucket.combinedTotal) (" +
                      bucket.totalsByTool.map { "\($0.key.rawValue)=\($0.value.totalTokens)" }.joined(separator: ", ") + ")")
            }
        }
        exit(0)
    }
}

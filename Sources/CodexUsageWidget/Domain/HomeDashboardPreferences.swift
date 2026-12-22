import Foundation

struct HomeDashboardPreferences: Codable, Equatable {
    static let storageKey = "AiGoodBro.home.dashboard.preferences"
    static let defaultHeight = 340
    static let minimumHeight = 260
    static let maximumHeight = 900
    static let defaultSplitRatio = 0.34
    static let minimumSplitRatio = 0.28
    static let maximumSplitRatio = 0.72
    static let summaryKeys = ["totalTokens", "totalCost", "activeDays", "currentStreak", "activeTimeMs", "peakDayTokens", "favoriteModel", "messages"]
    var heatmapStart = ""
    var heatmapMetric = "cost"
    var costCurrency = "RMB"
    var range = "30"
    var mode = "bars"
    var stackBy = "client"
    var height = Self.defaultHeight
    var splitRatio = Self.defaultSplitRatio
    var summaryWidths: [String: Double] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case heatmapStart, heatmapMetric, costCurrency, range, mode, stackBy, height, splitRatio, summaryWidths
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        heatmapStart = try values.decodeIfPresent(String.self, forKey: .heatmapStart) ?? ""
        heatmapMetric = try values.decodeIfPresent(String.self, forKey: .heatmapMetric) ?? "cost"
        costCurrency = try values.decodeIfPresent(String.self, forKey: .costCurrency) ?? "RMB"
        range = try values.decodeIfPresent(String.self, forKey: .range) ?? "30"
        mode = try values.decodeIfPresent(String.self, forKey: .mode) ?? "bars"
        stackBy = try values.decodeIfPresent(String.self, forKey: .stackBy) ?? "client"
        height = min(
            Self.maximumHeight,
            max(
                Self.minimumHeight,
                try values.decodeIfPresent(Int.self, forKey: .height) ?? Self.defaultHeight))
        let decodedRatio = try values.decodeIfPresent(Double.self, forKey: .splitRatio) ?? Self.defaultSplitRatio
        splitRatio = min(
            Self.maximumSplitRatio,
            max(
                Self.minimumSplitRatio,
                decodedRatio.isFinite ? decodedRatio : Self.defaultSplitRatio))
        summaryWidths = try values.decodeIfPresent([String: Double].self, forKey: .summaryWidths) ?? [:]
    }

    var isValid: Bool {
        (heatmapStart.isEmpty || TokenMonitorResponse.validDate(heatmapStart))
            && ["tokens", "cost"].contains(heatmapMetric)
            && ["RMB", "USD"].contains(costCurrency)
            && ["7", "30", "90", "365", "all"].contains(range)
            && ["bars", "kline"].contains(mode)
            && ["client", "model"].contains(stackBy)
            && (Self.minimumHeight...Self.maximumHeight).contains(height)
            && splitRatio.isFinite && (Self.minimumSplitRatio...Self.maximumSplitRatio).contains(splitRatio)
            && summaryWidths.count <= Self.summaryKeys.count
            && summaryWidths.allSatisfy { Self.summaryKeys.contains($0.key) && $0.value.isFinite && (0.02...1).contains($0.value) }
    }

    static func load(_ data: Data?) -> Self {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return .init() }
        return value
    }
}

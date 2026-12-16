import Foundation

/// A weekly limit that applies to one model only (Claude's "This week: Fable only").
///
/// It is a cap inside the weekly limit, not beside it: usage on that model counts
/// against both. `utilization` is the provider's percentage of the model's own
/// limit; the two `…OfWeekly` values place it on the weekly ring.
public struct ClaudeModelLimit: Codable, Sendable, Equatable {
    /// Provider display name, shown as is ("Fable").
    public let modelName: String
    /// Percent of the model's own weekly limit, 0...100.
    public let utilization: Double
    public let resetsAt: Date?
    /// The most of the weekly limit this model may use, in percent (50 = half).
    public let allowancePercentOfWeekly: Double?
    /// How much of the weekly limit this model has used, in percent.
    public let usedPercentOfWeekly: Double?

    public init(modelName: String, utilization: Double, resetsAt: Date? = nil,
                allowancePercentOfWeekly: Double? = nil, usedPercentOfWeekly: Double? = nil) {
        self.modelName = modelName
        self.utilization = utilization
        self.resetsAt = resetsAt
        self.allowancePercentOfWeekly = allowancePercentOfWeekly
        self.usedPercentOfWeekly = usedPercentOfWeekly
    }

    /// Where the model's cap sits on the weekly ring, 0...1. Nil when the provider
    /// did not say, in which case the model cannot be placed on that ring.
    public var capFractionOfWeekly: Double? {
        guard let allowancePercentOfWeekly, allowancePercentOfWeekly > 0, allowancePercentOfWeekly <= 100 else { return nil }
        return allowancePercentOfWeekly / 100
    }

    /// The model's part of the weekly ring, 0...1, never past its cap.
    public var shareFractionOfWeekly: Double? {
        guard let cap = capFractionOfWeekly else { return nil }
        // Derived from the precise reading; the provider's own share is a whole percent.
        return min(max(0, utilization / 100 * cap), cap)
    }

    /// The model's part of the weekly ring and where its cap sits, both 0...1 of
    /// the whole ring. Drawn as the stronger part of the weekly fill plus a tick.
    public struct RingSegment: Sendable, Equatable {
        public let share: Double
        public let cap: Double
        public init(share: Double, cap: Double) {
            self.share = share
            self.cap = cap
        }
    }

    /// Nil when the provider did not report the cap. The share never passes the
    /// weekly fill: model usage is part of weekly usage, so a longer segment
    /// could only come from two readings taken at different moments.
    public func ringSegment(weeklyUtilization: Double?) -> RingSegment? {
        guard let cap = capFractionOfWeekly, let share = shareFractionOfWeekly,
              let weeklyUtilization, weeklyUtilization.isFinite else { return nil }
        let weekly = min(max(0, weeklyUtilization / 100), 1)
        return RingSegment(share: min(share, weekly), cap: cap)
    }

    /// True once this limit is in warning range and nearer its end than the week is,
    /// so it is the reading worth a line in the dial.
    public func isClosestLimit(weeklyUtilization: Double?) -> Bool {
        utilization >= 85 && utilization > (weeklyUtilization ?? 0)
    }

    /// Reads the first model-scoped weekly limit from a usage response. Optional
    /// data: anything missing or malformed yields nil and never fails the reading.
    public static func parse(from data: Data) -> ClaudeModelLimit? {
        struct Envelope: Decodable {
            let limits: [Limit]?
            let weekly_scoped_shares: [Share]?
        }
        struct Limit: Decodable {
            let group: String?
            let kind: String?
            let percent: Double?
            let percent_precise: Double?
            let resets_at: String?
            let scope: Scope?
        }
        struct Scope: Decodable { let model: Model? }
        struct Model: Decodable { let display_name: String? }
        struct Share: Decodable {
            let limit_index: Int?
            let allowance_percent_of_weekly: Double?
            let used_percent_of_weekly: Double?
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let limits = envelope.limits,
              let index = limits.firstIndex(where: { limit in
                  guard let name = limit.scope?.model?.display_name else { return false }
                  return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      && (limit.kind == "weekly_scoped" || limit.group == "weekly")
              }),
              let name = limits[index].scope?.model?.display_name,
              let percent = limits[index].percent_precise ?? limits[index].percent,
              percent.isFinite, percent >= 0
        else { return nil }
        let share = envelope.weekly_scoped_shares?.first { $0.limit_index == index }
        let allowance = share?.allowance_percent_of_weekly.flatMap { $0.isFinite && $0 > 0 && $0 <= 100 ? $0 : nil }
        let used = share?.used_percent_of_weekly.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return ClaudeModelLimit(modelName: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                utilization: min(percent, 100),
                                resetsAt: limits[index].resets_at.flatMap(date(from:)),
                                allowancePercentOfWeekly: allowance,
                                usedPercentOfWeekly: used)
    }

    private static func date(from text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = formatter.date(from: text) { return value }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

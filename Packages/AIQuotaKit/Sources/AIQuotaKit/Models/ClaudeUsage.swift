import Foundation
import MobileAccessCore

public struct ClaudeUsage: Codable, Sendable, Equatable {
    public let fiveHourUtilization: Double?
    public let fiveHourResetsAt: Date?
    public let sevenDayUtilization: Double?
    public let sevenDayResetsAt: Date?
    public let extraUsage: ExtraUsage?
    public let bonusUsage: BonusUsage?
    public let usageCredits: UsageCredits?
    public let spendLimit: SpendLimit?
    public internal(set) var planLabel: PlanLabel
    public let primaryMetric: Metric
    public let source: Source
    /// Verified web organization of this fetch; absent for OAuth and old caches.
    public internal(set) var quotaScopeID: String?
    public let fetchedAt: Date
    public let weeklyBreakdown: ClaudeWeeklyBreakdown?
    /// A model-only weekly limit inside the weekly window ("Fable only"); absent
    /// when the provider reports none and in older caches.
    public let modelLimit: ClaudeModelLimit?

    public enum DisplayKind: String, Codable, Sendable, Equatable {
        case fiveHour
        case sevenDay
        case spendLimit
        case unknown

        public var displayLabel: String {
            switch self {
            case .fiveHour: "5h"
            case .sevenDay: "7d"
            case .spendLimit: String(localized: "Spend", bundle: .module)
            case .unknown: String(localized: "Usage", bundle: .module)
            }
        }
    }

    public enum PlanLabel: String, Codable, Sendable, Equatable {
        case pro
        case max
        case team
        case enterprise
        case ultra
        case unknown

        public var displayName: String {
            switch self {
            case .pro: "Pro"
            case .max: "Max"
            case .team: "Team"
            case .enterprise: "Enterprise"
            case .ultra: "Ultra"
            case .unknown: "Unknown"
            }
        }
    }

    public enum Source: String, Codable, Sendable, Equatable {
        case web
        case oauth
        case unknown
    }

    public struct Metric: Codable, Sendable, Equatable {
        public let kind: DisplayKind
        public let utilization: Double?
        public let resetAt: Date?

        public init(kind: DisplayKind, utilization: Double?, resetAt: Date?) {
            self.kind = kind
            self.utilization = utilization
            self.resetAt = resetAt
        }

        public var displayLabel: String { kind.displayLabel }
    }

    public struct ExtraUsage: Codable, Sendable, Equatable {
        public let isEnabled: Bool
        public let monthlyLimit: Int
        public let usedCredits: Double
        public let utilization: Double

        public init(isEnabled: Bool, monthlyLimit: Int, usedCredits: Double, utilization: Double) {
            self.isEnabled = isEnabled
            self.monthlyLimit = monthlyLimit
            self.usedCredits = usedCredits
            self.utilization = utilization
        }
    }

    public struct BonusUsage: Codable, Sendable, Equatable {
        public let spent: Double
        public let monthlyLimit: Double?
        public let utilization: Double?
        public let currencyCode: String?

        public init(
            spent: Double,
            monthlyLimit: Double? = nil,
            utilization: Double? = nil,
            currencyCode: String? = nil
        ) {
            self.spent = spent
            self.monthlyLimit = monthlyLimit
            self.utilization = utilization
            self.currencyCode = currencyCode
        }
    }

    public struct UsageCredits: Codable, Sendable, Equatable {
        public enum Severity: Codable, Sendable, Equatable {
            case normal
            case warning
            case critical
            case unknown

            public init(serverValue: String?) {
                switch serverValue?.lowercased() {
                case nil, "", "normal":
                    self = .normal
                case "warning", "warn":
                    self = .warning
                case "critical", "error":
                    self = .critical
                default:
                    self = .unknown
                }
            }

            public var needsAttention: Bool {
                switch self {
                case .warning, .critical:
                    true
                case .normal, .unknown:
                    false
                }
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                self.init(serverValue: try? container.decode(String.self))
            }

            public func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                let value = switch self {
                case .normal: "normal"
                case .warning: "warning"
                case .critical: "critical"
                case .unknown: "unknown"
                }
                try container.encode(value)
            }
        }

        public let spent: Double
        public let monthlyLimit: Double?
        public let utilization: Double?
        public let currencyCode: String?
        public let severity: Severity
        public let isEnabled: Bool
        public let limitReached: Bool

        public init(
            spent: Double,
            monthlyLimit: Double? = nil,
            utilization: Double? = nil,
            currencyCode: String? = nil,
            severity: Severity = .normal,
            isEnabled: Bool = true,
            limitReached: Bool = false
        ) {
            self.spent = spent
            self.monthlyLimit = monthlyLimit
            self.utilization = monthlyLimit == nil ? nil : utilization
            self.currencyCode = currencyCode
            self.severity = severity
            self.isEnabled = isEnabled
            self.limitReached = limitReached
        }

        public var isUnlimited: Bool { monthlyLimit == nil }

        public var needsAttention: Bool {
            limitReached
                || severity.needsAttention
                || (monthlyLimit != nil && (utilization ?? 0) >= 85)
        }
    }

    public struct SpendLimit: Codable, Sendable, Equatable {
        public let used: Double
        public let limit: Double
        public let utilization: Double
        public let currencyCode: String?

        public init(used: Double, limit: Double, utilization: Double, currencyCode: String? = nil) {
            self.used = used
            self.limit = limit
            self.utilization = utilization
            self.currencyCode = currencyCode
        }
    }

    public var usedPercent: Int { UsagePercentage.roundedForDisplay(primaryMetric.utilization ?? 0) }
    public var limitReached: Bool { (primaryMetric.utilization ?? 0) >= 100 }
    public var percentFraction: Double { ((primaryMetric.utilization ?? 0) / 100.0).clamped(to: 0...1) }
    public var remainingPercent: Int { max(0, 100 - usedPercent) }
    public var resetAt: Date? { primaryMetric.resetAt }
    public var resetAfterSeconds: Int? { primaryMetric.resetAt.map { max(0, Int($0.timeIntervalSinceNow)) } }
    public var sevenDayResetAfterSeconds: Int? { sevenDayResetsAt.map { max(0, Int($0.timeIntervalSinceNow)) } }
    public var planDisplayName: String { planLabel.displayName }
    public var hasFiveHourWindow: Bool { fiveHourUtilization != nil && fiveHourResetsAt != nil }
    public var hasSevenDayWindow: Bool { sevenDayUtilization != nil && sevenDayResetsAt != nil }
    public var primaryMetricLabel: String { primaryMetric.displayLabel }
    /// The model-only limit, when the weekly window is shown as the second ring.
    public var displayedModelLimit: ClaudeModelLimit? {
        primaryMetric.kind == .fiveHour && sevenDayUtilization != nil ? modelLimit : nil
    }
    /// Where the model-only limit sits on the weekly ring.
    public var modelRingSegment: ClaudeModelLimit.RingSegment? {
        displayedModelLimit?.ringSegment(weeklyUtilization: sevenDayUtilization)
    }
    /// The model-only reading for status colour, 0 when there is none.
    public var modelLimitPercent: Int {
        displayedModelLimit.map { UsagePercentage.roundedForDisplay($0.utilization) } ?? 0
    }
    /// True when the model-only limit, not the week, is the reading to show second.
    public var modelLimitIsClosest: Bool {
        displayedModelLimit?.isClosestLimit(weeklyUtilization: sevenDayUtilization) == true
    }
    public var shouldExplainUsageCreditsSeparation: Bool {
        guard let usageCredits, usageCredits.spent > 0,
              let fiveHourUtilization,
              let sevenDayUtilization
        else { return false }
        return fiveHourUtilization == 0 && sevenDayUtilization == 0
    }

    public init(
        fiveHourUtilization: Double?,
        fiveHourResetsAt: Date?,
        sevenDayUtilization: Double?,
        sevenDayResetsAt: Date?,
        extraUsage: ExtraUsage?,
        bonusUsage: BonusUsage? = nil,
        usageCredits: UsageCredits? = nil,
        spendLimit: SpendLimit? = nil,
        planLabel: PlanLabel? = nil,
        source: Source = .unknown,
        fetchedAt: Date,
        weeklyBreakdown: ClaudeWeeklyBreakdown? = nil,
        quotaScopeID: String? = nil,
        modelLimit: ClaudeModelLimit? = nil
    ) {
        self.fiveHourUtilization = fiveHourUtilization
        self.fiveHourResetsAt = fiveHourResetsAt
        self.sevenDayUtilization = sevenDayUtilization
        self.sevenDayResetsAt = sevenDayResetsAt
        self.extraUsage = extraUsage
        let resolvedBonusUsage = bonusUsage ?? extraUsage.map {
            BonusUsage(
                spent: $0.usedCredits,
                monthlyLimit: Double($0.monthlyLimit),
                utilization: $0.utilization
            )
        }
        self.bonusUsage = resolvedBonusUsage
        self.usageCredits = usageCredits ?? resolvedBonusUsage.map {
            UsageCredits(
                spent: $0.spent,
                monthlyLimit: $0.monthlyLimit,
                utilization: $0.utilization,
                currencyCode: $0.currencyCode,
                isEnabled: extraUsage?.isEnabled ?? true,
                limitReached: ($0.utilization ?? 0) >= 100
            )
        }
        self.spendLimit = spendLimit
        self.planLabel = planLabel ?? Self.inferPlanLabel(
            extraUsage: extraUsage,
            spendLimit: spendLimit,
            hasWindowUsage: fiveHourUtilization != nil || sevenDayUtilization != nil
        )
        self.primaryMetric = Self.makePrimaryMetric(
            fiveHourUtilization: fiveHourUtilization,
            fiveHourResetsAt: fiveHourResetsAt,
            sevenDayUtilization: sevenDayUtilization,
            sevenDayResetsAt: sevenDayResetsAt,
            spendLimit: spendLimit
        )
        self.source = source
        self.quotaScopeID = quotaScopeID
        self.fetchedAt = fetchedAt
        self.weeklyBreakdown = weeklyBreakdown
        self.modelLimit = modelLimit
    }

    public static func makePrimaryMetric(
        fiveHourUtilization: Double?,
        fiveHourResetsAt: Date?,
        sevenDayUtilization: Double?,
        sevenDayResetsAt: Date?,
        spendLimit: SpendLimit?
    ) -> Metric {
        if let fiveHourUtilization {
            return Metric(kind: .fiveHour, utilization: fiveHourUtilization, resetAt: fiveHourResetsAt)
        }
        if let sevenDayUtilization {
            return Metric(kind: .sevenDay, utilization: sevenDayUtilization, resetAt: sevenDayResetsAt)
        }
        if let spendLimit {
            return Metric(kind: .spendLimit, utilization: spendLimit.utilization, resetAt: nil)
        }
        return Metric(kind: .unknown, utilization: nil, resetAt: nil)
    }

    /// Used only when Anthropic did not report a plan. A usage-based spend limit
    /// with no 5-hour or 7-day windows is the Enterprise billing shape. Anything
    /// else (windows, extra usage) is shared by Pro, Max and Team, so the plan is
    /// left unknown rather than guessed.
    public static func inferPlanLabel(
        extraUsage: ExtraUsage?,
        spendLimit: SpendLimit?,
        hasWindowUsage: Bool = true
    ) -> PlanLabel {
        if spendLimit != nil { return .enterprise }
        return .unknown
    }

    public static let placeholder = ClaudeUsage(
        fiveHourUtilization: 34,
        fiveHourResetsAt: Date.now.addingTimeInterval(14_400),
        sevenDayUtilization: 30,
        sevenDayResetsAt: Date.now.addingTimeInterval(86_400 * 5),
        extraUsage: ExtraUsage(
            isEnabled: true,
            monthlyLimit: 2000,
            usedCredits: 1609,
            utilization: 80.45
        ),
        planLabel: .max,
        fetchedAt: .now
    )

    public static let exhausted = ClaudeUsage(
        fiveHourUtilization: 100,
        fiveHourResetsAt: Date.now.addingTimeInterval(3_600),
        sevenDayUtilization: 75,
        sevenDayResetsAt: Date.now.addingTimeInterval(86_400 * 2),
        extraUsage: nil,
        planLabel: .pro,
        fetchedAt: .now
    )

    enum CodingKeys: String, CodingKey {
        case fiveHourUtilization
        case fiveHourResetsAt
        case sevenDayUtilization
        case sevenDayResetsAt
        case extraUsage
        case bonusUsage
        case usageCredits
        case spendLimit
        case planLabel
        case source
        case fetchedAt
        case weeklyBreakdown
        case quotaScopeID
        case modelLimit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fiveHourUtilization = try container.decodeIfPresent(Double.self, forKey: .fiveHourUtilization)
        let fiveHourResetsAt = try container.decodeIfPresent(Date.self, forKey: .fiveHourResetsAt)
        let sevenDayUtilization = try container.decodeIfPresent(Double.self, forKey: .sevenDayUtilization)
        let sevenDayResetsAt = try container.decodeIfPresent(Date.self, forKey: .sevenDayResetsAt)
        let extraUsage = try container.decodeIfPresent(ExtraUsage.self, forKey: .extraUsage)
        let bonusUsage = try container.decodeIfPresent(BonusUsage.self, forKey: .bonusUsage)
        let usageCredits = try container.decodeIfPresent(UsageCredits.self, forKey: .usageCredits)
        let spendLimit = try container.decodeIfPresent(SpendLimit.self, forKey: .spendLimit)
        let planLabel = try container.decodeIfPresent(PlanLabel.self, forKey: .planLabel)
        let source = try container.decodeIfPresent(Source.self, forKey: .source) ?? .unknown
        let fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
        self.init(
            fiveHourUtilization: fiveHourUtilization,
            fiveHourResetsAt: fiveHourResetsAt,
            sevenDayUtilization: sevenDayUtilization,
            sevenDayResetsAt: sevenDayResetsAt,
            extraUsage: extraUsage,
            bonusUsage: bonusUsage,
            usageCredits: usageCredits,
            spendLimit: spendLimit,
            planLabel: planLabel,
            source: source,
            fetchedAt: fetchedAt,
            weeklyBreakdown: try? container.decodeIfPresent(ClaudeWeeklyBreakdown.self, forKey: .weeklyBreakdown),
            quotaScopeID: try container.decodeIfPresent(String.self, forKey: .quotaScopeID),
            modelLimit: try? container.decodeIfPresent(ClaudeModelLimit.self, forKey: .modelLimit)
        )
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

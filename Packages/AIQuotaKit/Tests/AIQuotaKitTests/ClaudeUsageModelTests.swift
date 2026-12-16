import Foundation
import Testing
@testable import AIQuotaKit
import MobileAccessCore

@Suite("ClaudeUsage model")
struct ClaudeUsageModelTests {
    @Test("product analytics survives API decoding and cache round trips")
    func weeklyProductBreakdown() throws {
        let json = Data(#"{"seven_day":{"utilization":44},"seven_day_breakdown":{"as_of":"2026-10-13T09:16:00Z","window_started_at":"2026-10-09T09:16:00Z","rows":[{"key":"code","display_name":"Claude Code","percent":72},{"key":"chat","display_name":"Chats","percent":21}]}}"#.utf8)
        let usage = try ClaudeClient._decodeUsageForTesting(json, source: .web, fetchedAt: .now)
        #expect(usage.sevenDayUtilization == 44)
        #expect(usage.weeklyBreakdown?.rows.map(\.displayName) == ["Claude Code", "Chats"])
        #expect(usage.weeklyBreakdown?.rows.map(\.percent) == [72, 21])
        let cached = try JSONDecoder().decode(ClaudeUsage.self, from: JSONEncoder().encode(usage))
        #expect(cached == usage)
    }

    @Test("invalid optional product analytics does not discard allowance")
    func invalidWeeklyProductBreakdown() throws {
        for breakdown in ["null", "{}", #"{"as_of":"2026-10-13T09:16:00Z","window_started_at":"2026-10-09T09:16:00Z","rows":[{"key":"code","display_name":"Code","percent":120}]}"#] {
            let data = Data("{\"seven_day\":{\"utilization\":44},\"seven_day_breakdown\":\(breakdown)}".utf8)
            let usage = try ClaudeClient._decodeUsageForTesting(data, fetchedAt: .now)
            #expect(usage.sevenDayUtilization == 44)
            #expect(usage.weeklyBreakdown == nil)
        }
        // Older caches have no weeklyBreakdown key.
        let old = try ClaudeClient._decodeUsageForTesting(Data(#"{"seven_day":{"utilization":44}}"#.utf8), fetchedAt: .now)
        #expect(old.weeklyBreakdown == nil)
        #expect(try JSONDecoder().decode(ClaudeUsage.self, from: JSONEncoder().encode(old)) == old)
    }

    @Test("model-only weekly limit is read from the limits array and survives the cache")
    func modelOnlyWeeklyLimit() throws {
        let json = Data(#"{"five_hour":{"utilization":12,"resets_at":"2026-12-11T20:00:00Z"},"seven_day":{"utilization":21,"resets_at":"2026-12-15T14:00:00Z"},"limits":[{"group":"session","kind":"session","percent":12,"percent_precise":12.4,"resets_at":"2026-12-11T20:00:00Z","is_active":false,"severity":"normal","scope":null},{"group":"weekly","kind":"weekly_all","percent":21,"percent_precise":21.2,"resets_at":"2026-12-15T14:00:00Z","is_active":true,"severity":"normal","scope":null},{"group":"weekly","kind":"weekly_scoped","percent":6,"percent_precise":5.8,"resets_at":"2026-12-15T14:00:00Z","is_active":false,"severity":"normal","scope":{"model":{"id":null,"display_name":"Fable"},"surface":null}}],"weekly_scoped_shares":[{"limit_index":2,"allowance_percent_of_weekly":50,"used_percent_of_weekly":3}]}"#.utf8)
        let usage = try ClaudeClient._decodeUsageForTesting(json, source: .web, fetchedAt: .now)
        let limit = try #require(usage.modelLimit)
        #expect(limit.modelName == "Fable")
        #expect(limit.utilization == 5.8)
        #expect(limit.allowancePercentOfWeekly == 50)
        #expect(usage.displayedModelLimit == limit)
        #expect(usage.modelLimitPercent == 6)
        #expect(!usage.modelLimitIsClosest)
        let segment = try #require(usage.modelRingSegment)
        #expect(segment.cap == 0.5)
        #expect(abs(segment.share - 0.029) < 0.0001)
        let cached = try JSONDecoder().decode(ClaudeUsage.self, from: JSONEncoder().encode(usage))
        #expect(cached == usage)
    }

    @Test("a missing or malformed model limit never discards the allowance")
    func malformedModelLimit() throws {
        for extra in [#""limits":null"#, #""limits":"soon""#, #""limits":[{"kind":"weekly_scoped","percent":"lots"}]"#,
                      #""limits":[{"group":"weekly","kind":"weekly_all","percent":21,"scope":null}]"#] {
            let data = Data("{\"five_hour\":{\"utilization\":12},\"seven_day\":{\"utilization\":44},\(extra)}".utf8)
            let usage = try ClaudeClient._decodeUsageForTesting(data, fetchedAt: .now)
            #expect(usage.sevenDayUtilization == 44)
            #expect(usage.modelLimit == nil)
            #expect(usage.modelRingSegment == nil)
            #expect(usage.modelLimitPercent == 0)
        }
    }

    @Test("the model's ring segment never passes the weekly fill, and takes the readout only when closest")
    func modelRingSegmentRules() {
        let limit = ClaudeModelLimit(modelName: "Fable", utilization: 92, resetsAt: nil,
                                     allowancePercentOfWeekly: 50, usedPercentOfWeekly: 46)
        #expect(limit.ringSegment(weeklyUtilization: 56)?.share == 0.46)
        #expect(limit.ringSegment(weeklyUtilization: 30)?.share == 0.30)
        #expect(limit.ringSegment(weeklyUtilization: nil) == nil)
        #expect(limit.isClosestLimit(weeklyUtilization: 56))
        #expect(!limit.isClosestLimit(weeklyUtilization: 97))
        let calm = ClaudeModelLimit(modelName: "Fable", utilization: 64, resetsAt: nil,
                                    allowancePercentOfWeekly: 50, usedPercentOfWeekly: 32)
        #expect(!calm.isClosestLimit(weeklyUtilization: 40))
    }

    @Test("primary metric prefers 5-hour, then 7-day, then spend limit")
    func primaryMetricPrecedence() {
        let reset5h = Date(timeIntervalSince1970: 1_800)
        let reset7d = Date(timeIntervalSince1970: 86_400)
        let usage = ClaudeUsage(
            fiveHourUtilization: 42,
            fiveHourResetsAt: reset5h,
            sevenDayUtilization: 73,
            sevenDayResetsAt: reset7d,
            extraUsage: nil,
            spendLimit: .init(used: 80, limit: 100, utilization: 80),
            planLabel: .enterprise,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.primaryMetric.kind == .fiveHour)
        #expect(usage.primaryMetric.utilization == 42)
        #expect(usage.primaryMetric.resetAt == reset5h)
        #expect(usage.usedPercent == 42)
    }

    @Test("seven-day wins when 5-hour window is absent")
    func sevenDayPrimaryWhenFiveHourMissing() {
        let reset7d = Date(timeIntervalSince1970: 86_400)
        let usage = ClaudeUsage(
            fiveHourUtilization: nil,
            fiveHourResetsAt: nil,
            sevenDayUtilization: 64,
            sevenDayResetsAt: reset7d,
            extraUsage: nil,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.primaryMetric.kind == .sevenDay)
        #expect(usage.primaryMetric.resetAt == reset7d)
        // Windows are shared by Pro, Max and Team: an unreported plan stays unknown.
        #expect(usage.planLabel == .unknown)
    }

    @Test("spend limit is distinct from Max extra usage")
    func spendLimitAndExtraUsageStayDistinct() {
        let enterprise = ClaudeUsage(
            fiveHourUtilization: nil,
            fiveHourResetsAt: nil,
            sevenDayUtilization: nil,
            sevenDayResetsAt: nil,
            extraUsage: nil,
            spendLimit: .init(used: 120, limit: 300, utilization: 40, currencyCode: "USD"),
            fetchedAt: Date(timeIntervalSince1970: 0)
        )
        let max = ClaudeUsage(
            fiveHourUtilization: 20,
            fiveHourResetsAt: Date(timeIntervalSince1970: 1_800),
            sevenDayUtilization: 25,
            sevenDayResetsAt: Date(timeIntervalSince1970: 86_400),
            extraUsage: .init(isEnabled: true, monthlyLimit: 2000, usedCredits: 100, utilization: 5),
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(enterprise.primaryMetric.kind == .spendLimit)
        #expect(enterprise.planLabel == .enterprise)
        #expect(enterprise.extraUsage == nil)
        #expect(max.spendLimit == nil)
        // Pro and Team can buy extra usage too, so it no longer implies Max.
        #expect(max.planLabel == .unknown)
    }

    @Test("missing all usage signals remains unknown")
    func allMissingUsageSignalsRemainUnknown() {
        let usage = ClaudeUsage(
            fiveHourUtilization: nil,
            fiveHourResetsAt: nil,
            sevenDayUtilization: nil,
            sevenDayResetsAt: nil,
            extraUsage: nil,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.primaryMetric.kind == .unknown)
        #expect(usage.primaryMetric.utilization == nil)
        #expect(usage.resetAt == nil)
        #expect(usage.planLabel == .unknown)
    }

    @Test("Claude usage decoder tolerates nullable buckets and uses model weekly fallbacks")
    func decoderUsesModelSpecificWeeklyFallbacks() throws {
        let json = """
        {
          "five_hour": { "utilization": null, "resets_at": null },
          "seven_day": null,
          "seven_day_sonnet": {
            "utilization": 37,
            "resets_at": "2026-05-21T10:00:00.000Z"
          },
          "extra_usage": {
            "is_enabled": true,
            "monthly_limit": 2000,
            "used_credits": 741,
            "utilization": 37.05
          }
        }
        """

        let usage = try ClaudeClient._decodeUsageForTesting(
            Data(json.utf8),
            planLabel: .max,
            source: .oauth,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.primaryMetric.kind == .sevenDay)
        #expect(usage.sevenDayUtilization == 37)
        #expect(usage.extraUsage?.monthlyLimit == 2000)
        #expect(usage.extraUsage?.usedCredits == 741)
        #expect(usage.bonusUsage?.spent == 741)
        #expect(usage.planLabel == .max)
    }

    @Test("Claude bonus spend decodes when monthly limit is unlimited")
    func bonusSpendDecodesWithoutMonthlyLimit() throws {
        let json = """
        {
          "five_hour": {
            "utilization": 100,
            "resets_at": "2026-06-27T19:00:00.000Z"
          },
          "seven_day": {
            "utilization": 38,
            "resets_at": "2026-07-01T18:00:00.000Z"
          },
          "extra_usage": {
            "is_enabled": true,
            "monthly_limit": null,
            "used_credits": 19164,
            "currency": "USD"
          }
        }
        """

        let usage = try ClaudeClient._decodeUsageForTesting(
            Data(json.utf8),
            planLabel: .pro,
            source: .web,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.extraUsage == nil)
        #expect(usage.bonusUsage?.spent == 191.64)
        #expect(usage.bonusUsage?.monthlyLimit == nil)
        #expect(usage.bonusUsage?.currencyCode == "USD")
        #expect(usage.usageCredits?.spent == 191.64)
        #expect(usage.usageCredits?.isUnlimited == true)
        #expect(usage.usageCredits?.utilization == nil)
    }

    @Test("Claude web spend is authoritative and honors money exponent")
    func webSpendIsAuthoritative() throws {
        let json = """
        {
          "five_hour": {
            "utilization": 0,
            "resets_at": "2026-07-30T16:50:00.000Z"
          },
          "seven_day": {
            "utilization": 0,
            "resets_at": "2026-08-05T18:00:00.000Z"
          },
          "extra_usage": {
            "is_enabled": true,
            "monthly_limit": null,
            "used_credits": 9999,
            "currency": "USD",
            "spend_limit_reached": false
          },
          "spend": {
            "used": {
              "amount_minor": 43960,
              "currency": "USD",
              "exponent": 3
            },
            "limit": null,
            "percent": 0,
            "severity": "normal",
            "enabled": true
          }
        }
        """

        let usage = try ClaudeClient._decodeUsageForTesting(
            Data(json.utf8),
            planLabel: .pro,
            source: .web,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.usageCredits?.spent == 43.96)
        #expect(usage.usageCredits?.currencyCode == "USD")
        #expect(usage.usageCredits?.isUnlimited == true)
        #expect(usage.usageCredits?.needsAttention == false)
        #expect(usage.shouldExplainUsageCreditsSeparation == true)
    }

    @Test("Claude spend warning and cap state require attention")
    func spendWarningAndCapStateRequireAttention() throws {
        let json = """
        {
          "five_hour": { "utilization": 12, "resets_at": null },
          "seven_day": { "utilization": 0, "resets_at": null },
          "extra_usage": {
            "is_enabled": true,
            "spend_limit_reached": true
          },
          "spend": {
            "used": { "amount_minor": 8500, "currency": "USD", "exponent": 2 },
            "limit": { "amount_minor": 10000, "currency": "USD", "exponent": 2 },
            "percent": 85,
            "severity": "future_server_value",
            "enabled": true
          }
        }
        """

        let usage = try ClaudeClient._decodeUsageForTesting(
            Data(json.utf8),
            planLabel: .pro,
            source: .web,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.usageCredits?.monthlyLimit == 100)
        #expect(usage.usageCredits?.utilization == 85)
        #expect(usage.usageCredits?.severity == .unknown)
        #expect(usage.usageCredits?.limitReached == true)
        #expect(usage.usageCredits?.needsAttention == true)
        #expect(usage.shouldExplainUsageCreditsSeparation == false)
    }

    @Test("missing plan windows never claim credits are separate")
    func missingWindowsDoNotClaimCreditSeparation() {
        let usage = ClaudeUsage(
            fiveHourUtilization: nil,
            fiveHourResetsAt: nil,
            sevenDayUtilization: nil,
            sevenDayResetsAt: nil,
            extraUsage: nil,
            usageCredits: .init(spent: 20, currencyCode: "USD"),
            planLabel: .enterprise,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.shouldExplainUsageCreditsSeparation == false)
    }

    @Test("Claude Enterprise extra usage spend decodes cents as dollars")
    func enterpriseSpendLimitDecodesCentsAsDollars() throws {
        let json = """
        {
          "five_hour": null,
          "seven_day": null,
          "extra_usage": {
            "monthly_limit": 100000,
            "used_credits": 4132,
            "currency": "USD"
          }
        }
        """

        let usage = try ClaudeClient._decodeUsageForTesting(
            Data(json.utf8),
            planLabel: .enterprise,
            source: .web,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(usage.primaryMetric.kind == .spendLimit)
        #expect(usage.spendLimit?.used == 41.32)
        #expect(usage.spendLimit?.limit == 1000)
        #expect(usage.spendLimit?.currencyCode == "USD")
        #expect(usage.extraUsage == nil)
        #expect(usage.bonusUsage == nil)
    }
}

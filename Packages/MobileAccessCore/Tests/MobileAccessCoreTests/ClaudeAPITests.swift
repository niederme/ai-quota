import Foundation
import CryptoKit
import Testing
@testable import MobileAccessCore

private struct ClaudeMock: HTTPTransport {
    let handler: @Sendable (URLRequest) throws -> HTTPResult
    func send(_ request: URLRequest) async throws -> HTTPResult { try handler(request) }
}
private let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
private func reply(_ body: String, status: Int = 200) -> HTTPResult {
    HTTPResult(data: Data(body.utf8), status: status)
}

@Test func claudeChallengeBindsStateAndPKCE() throws {
    let challenge = try ClaudeChallenge(now: timestamp)
    let second = try ClaudeChallenge(now: timestamp)
    #expect(challenge.state != second.state)
    #expect(challenge.verifier != second.verifier)
    let url = try #require(URLComponents(url: challenge.authorizationURL, resolvingAgainstBaseURL: false))
    let query = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(url.host == "claude.ai")
    #expect(query["scope"] == "org:create_api_key user:profile")
    #expect(query["code_challenge_method"] == "S256")
    let expected = Data(SHA256.hash(data: Data(challenge.verifier.utf8))).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    #expect(query["code_challenge"] == expected)
    #expect(try challenge.code(from: " code#\(challenge.state)\n", now: timestamp) == "code")
    for invalid in ["code", "code#wrong", "#\(challenge.state)", "a b#\(challenge.state)"] {
        #expect(throws: (any Error).self) { try challenge.code(from: invalid, now: timestamp) }
    }
    #expect(throws: (any Error).self) {
        try challenge.code(from: "code#\(challenge.state)", now: timestamp.addingTimeInterval(901))
    }
}
@Test func claudeExchangeRejectsWrongStateBeforeNetwork() async throws {
    let api = ClaudeAPI(transport: ClaudeMock { _ in
        Issue.record("Invalid state must not reach the network")
        return reply("{}")
    })
    let challenge = try ClaudeChallenge(now: timestamp)
    await #expect(throws: (any Error).self) {
        try await api.exchange("code#wrong", challenge: challenge, now: timestamp)
    }
}
@Test func claudeBrowserCallbackOnlyAcceptsCurrentAuthorization() throws {
    let challenge = try ClaudeChallenge(now: timestamp)
    let valid = try #require(URL(string: "https://console.anthropic.com/oauth/code/callback?code=abc%2B123&state=\(challenge.state)"))
    #expect(try challenge.authorizationCode(from: valid, now: timestamp) == "abc+123#\(challenge.state)")
    for url in [
        "https://example.com/oauth/code/callback?code=abc&state=\(challenge.state)",
        "http://console.anthropic.com/oauth/code/callback?code=abc&state=\(challenge.state)",
        "https://console.anthropic.com/oauth/code/callback?code=abc&state=wrong",
        "https://console.anthropic.com/oauth/code/callback?code=abc",
        "https://console.anthropic.com/oauth/code/callback?code=abc&code=other&state=\(challenge.state)",
        "https://console.anthropic.com/oauth/code/callback?code=abc&state=\(challenge.state)&state=other"
    ] {
        #expect(throws: (any Error).self) {
            try challenge.authorizationCode(from: #require(URL(string: url)), now: timestamp)
        }
    }
    #expect(throws: ClaudeAccessError.self) {
        try challenge.authorizationCode(from: valid, now: timestamp.addingTimeInterval(901))
    }
}
@Test func claudeExchangeUsesJSONAndDoesNotCreateKeys() async throws {
    let challenge = try ClaudeChallenge(now: timestamp)
    let api = ClaudeAPI(transport: ClaudeMock { request in
        #expect(request.url?.absoluteString == "https://console.anthropic.com/v1/oauth/token")
        #expect(request.httpMethod == "POST")
        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        #expect(body["code"] == "code")
        #expect(body["state"] == challenge.state)
        #expect(body["code_verifier"] == challenge.verifier)
        #expect(body["redirect_uri"] == ClaudeAPI.redirectURI)
        return reply(#"{"access_token":"synthetic","refresh_token":"refresh","expires_in":3600}"#)
    })
    let tokens = try await api.exchange("code#\(challenge.state)", challenge: challenge, now: timestamp)
    #expect(tokens.expiresAt == timestamp.addingTimeInterval(3600))
}
@Test func claudeRenewalKeepsOrRotatesRefreshToken() async throws {
    for rotated in [false, true] {
        let api = ClaudeAPI(transport: ClaudeMock { request in
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body["grant_type"] == "refresh_token")
            #expect(body["scope"] == nil)
            #expect(body["refresh_token"] == "original")
            #expect(body["client_id"] == ClaudeAPI.clientID)
            return reply(rotated
                ? #"{"access_token":"new","refresh_token":"rotated","expires_in":3600}"#
                : #"{"access_token":"new","expires_in":3600}"#)
        })
        let old = ClaudeTokens(accessToken: "old", refreshToken: "original", expiresAt: timestamp)
        let new = try await api.renew(old, now: timestamp)
        #expect(new.refreshToken == (rotated ? "rotated" : "original"))
        #expect(!new.needsRefresh(at: timestamp))
    }
}
@Test func claudeUsageSupportsBothDateFormsAndMissingWindows() throws {
    let data = Data(#"{"five_hour":{"utilization":12,"resets_at":"2027-01-15T12:00:00.123Z"},"seven_day":{"utilization":45,"resets_at":"2027-01-20T12:00:00Z"}}"#.utf8)
    let reading = try ClaudeAPI.decodeUsage(data, now: timestamp)
    #expect(reading.shortTerm?.usedPercent == 12)
    #expect(reading.weekly?.usedPercent == 45)
    #expect(reading.shortTerm?.resetsAt != nil)
    #expect(reading.weekly?.resetsAt != nil)
    let missing = try ClaudeAPI.decodeUsage(Data(#"{"five_hour":null,"seven_day":{"utilization":0}}"#.utf8), now: timestamp)
    #expect(missing.shortTerm == nil)
    #expect(missing.weekly?.usedPercent == 0)
}
@Test func claudeEnterpriseSpendWithoutRollingWindowsIsAReading() throws {
    let data = Data(#"{"five_hour":null,"seven_day":null,"spend":{"used":{"amount_minor":473,"exponent":2,"currency":"USD"},"limit":{"amount_minor":10000,"exponent":2,"currency":"USD"}}}"#.utf8)
    let reading = try ClaudeAPI.decodeUsage(data, now: timestamp)
    #expect(reading.windows.isEmpty)
    #expect(reading.monthlyBudget?.used == 4.73)
    #expect(reading.monthlyBudget?.limit == 100)
    #expect(reading.monthlyBudget?.usedPercent == 4.73)
    #expect(reading.monthlyBudget?.unit == "USD")
    #expect(reading.monthlyBudget?.resetsAt == nil)
    #expect(reading.monthlyBudget?.confirmedResetDescription(readingAt: timestamp, relativeTo: timestamp) == nil)
    #expect(reading.primaryDisplayWindow?.usedPercent == 4.73)
    #expect(try JSONDecoder().decode(QuotaReading.self, from: JSONEncoder().encode(reading)) == reading)
}
@Test func claudeEnterpriseMonthlyAmountRetainsNonUSDCurrency() throws {
    let budget = try #require(MonthlyBudget(used: 4.73, limit: 100, unit: "EUR"))
    let amount = budget.amountText(budget.used)
    #expect(amount.contains("€") || amount.contains("EUR"))
    #expect(budget.unitLabel == "monthly spend")
}
@Test func claudeEnterpriseExtraUsageAllowanceIsAReading() throws {
    let data = Data(#"{"extra_usage":{"used_credits":4.73,"monthly_limit":100,"currency":"USD"}}"#.utf8)
    let reading = try ClaudeAPI.decodeUsage(data, now: timestamp)
    #expect(reading.monthlyBudget?.used == 4.73)
    #expect(reading.monthlyBudget?.limit == 100)
}
@Test func claudeWeeklyVariantCanSupplyMissingGeneralWindow() throws {
    for key in ["seven_day_oauth_apps", "seven_day_sonnet", "seven_day_opus", "seven_day_cowork"] {
        let data = Data("{\"seven_day\":null,\"\(key)\":{\"utilization\":31}}".utf8)
        #expect(try ClaudeAPI.decodeUsage(data, now: timestamp).weekly?.usedPercent == 31)
    }
}
@Test func claudeIncompleteBudgetDoesNotInventAllowance() {
    for raw in [#"{"spend":{"used":{"amount_minor":473,"exponent":2,"currency":"USD"}}}"#,
                #"{"spend":{"used":{"amount_minor":473,"exponent":2,"currency":"USD"},"limit":{"amount_minor":0,"exponent":2,"currency":"USD"}}}"#] {
        #expect(throws: AccessError.noWindows) { try ClaudeAPI.decodeUsage(Data(raw.utf8), now: timestamp) }
    }
}
@Test func claudeBadReadingsStayUnavailable() {
    for raw in [#"{}"#, #"{"five_hour":{"utilization":null}}"#,
                #"{"five_hour":{"utilization":101}}"#,
                #"{"five_hour":{"utilization":1,"resets_at":"invalid"}}"#] {
        #expect(throws: (any Error).self) { try ClaudeAPI.decodeUsage(Data(raw.utf8), now: timestamp) }
    }
}
@Test func claudeUsageHeadersAndFailureAreHonest() async throws {
    let api = ClaudeAPI(transport: ClaudeMock { request in
        #expect(request.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "AIQuotaMobileProbe/0.1")
        #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == nil)
        return reply("private provider body", status: 403)
    })
    let tokens = ClaudeTokens(accessToken: "synthetic", refreshToken: nil, expiresAt: timestamp)
    do {
        _ = try await api.usage(tokens)
        Issue.record("Expected failure")
    } catch let error as ClaudeAccessError {
        #expect(error.errorDescription?.contains("usage update") == true)
        #expect(error.errorDescription?.contains("403") == true)
        #expect(error.errorDescription?.contains("private provider body") == false)
    }
}


@Test func claudeRenewalFailureOffersSafeRecovery() async throws {
    let tokens = ClaudeTokens(accessToken: "old", refreshToken: "refresh", expiresAt: timestamp)
    for body in [#"{"error":"invalid_grant","error_description":"secret"}"#, #"{"error":"invalid_scope"}"#] {
        let api = ClaudeAPI(transport: ClaudeMock { _ in reply(body, status: 400) })
        do {
            _ = try await api.renew(tokens)
            Issue.record("Expected renewal failure")
        } catch let error as ClaudeAccessError {
            let message = error.errorDescription ?? ""
            #expect(!message.contains("secret"))
            if body.contains("invalid_grant") {
                #expect(message.contains("Reconnect Claude"))
            } else {
                #expect(message.contains("sign-in renewal"))
                #expect(message.contains("400"))
            }
        }
    }
}

@Test func renewalErrorsClassifyNestedCodesAndNeverExposeUnknownBodies() async throws {
    for (body, expected) in [
        (#"{"error":{"type":"invalid_grant","message":"secret-token"}}"#, "reconnect"),
        (#"{"error":{"type":"invalid_scope","message":"secret-token"}}"#, "invalid_scope"),
        (#"{"error":"secret-token","error_description":"private"}"#, "unknown")
    ] {
        let api = ClaudeAPI(transport: ClaudeMock { _ in reply(body, status: 400) })
        do {
            _ = try await api.renew(ClaudeTokens(accessToken: "test", refreshToken: "test-refresh", expiresAt: timestamp))
            Issue.record("Expected failure")
        } catch let error as ClaudeAccessError {
            #expect(!error.localizedDescription.contains("secret-token"))
            #expect(!error.localizedDescription.contains("private"))
            if expected == "reconnect" { #expect(error.requiresReconnect) }
            else {
                #expect(!error.requiresReconnect)
                guard case let .renewalRejected(status, reason) = error else { Issue.record("Expected renewal classification"); continue }
                #expect(status == 400)
                #expect(reason == (expected == "unknown" ? nil : expected))
            }
        }
    }
}


private actor ChangingClaudeProfile: HTTPTransport {
    var profileResponses: [HTTPResult]
    init(_ responses: [HTTPResult]) { profileResponses = responses }
    func send(_ request: URLRequest) async throws -> HTTPResult {
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
        if request.url?.path == "/api/oauth/usage" {
            return reply(#"{"five_hour":{"utilization":12},"seven_day":{"utilization":31},"extra_usage":{"used_credits":15.58,"currency":"USD"}}"#)
        }
        #expect(request.url?.absoluteString == "https://api.anthropic.com/api/oauth/profile")
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(request.timeoutInterval <= 5)
        return profileResponses.removeFirst()
    }
}

@Test func claudePlanTracksUpgradesDowngradesAndUnavailableProfiles() async throws {
    let transport = ChangingClaudeProfile([
        reply(#"{"organization":{"organization_type":"claude_pro"}}"#),
        reply(#"{"organization":{"organization_type":"claude_max"}}"#),
        reply(#"{"organization":{"organization_type":"claude_pro"}}"#),
        reply("{}", status: 503),
        reply(#"{"organization":{"organization_type":"future_plan"}}"#),
        reply("malformed"),
        reply(#"{"organization":{"organization_type":"claude_team"}}"#)
    ])
    let api = ClaudeAPI(transport: transport)
    let tokens = ClaudeTokens(accessToken: "synthetic", refreshToken: nil, expiresAt: timestamp)
    for expected: String? in ["Pro", "Max", "Pro", nil, nil, nil, "Team"] {
        let reading = try await api.usage(tokens, now: timestamp)
        #expect(reading.metadata?.displayPlan == expected)
        #expect(reading.shortTerm?.usedPercent == 12)
        #expect(reading.metadata?.usageSpent == 15.58)
    }
}

@Test func claudeProfileNetworkFailureKeepsQuotaWithoutAPlanGuess() async throws {
    let api = ClaudeAPI(transport: ClaudeMock { request in
        if request.url?.path == "/api/oauth/profile" { throw URLError(.timedOut) }
        return reply(#"{"five_hour":{"utilization":8}}"#)
    })
    let reading = try await api.usage(ClaudeTokens(accessToken: "synthetic", refreshToken: nil, expiresAt: timestamp))
    #expect(reading.shortTerm?.usedPercent == 8)
    #expect(reading.metadata?.plan == nil)
}
@Test func claudeEnterpriseProfileKeepsMonthlyAllowance() async throws {
    let api = ClaudeAPI(transport: ClaudeMock { request in
        if request.url?.path == "/api/oauth/profile" {
            return reply(#"{"organization":{"organization_type":"claude_enterprise"}}"#)
        }
        return reply(#"{"spend":{"used":{"amount_minor":473,"exponent":2,"currency":"USD"},"limit":{"amount_minor":10000,"exponent":2,"currency":"USD"}}}"#)
    })
    let tokens = ClaudeTokens(accessToken: "synthetic", refreshToken: nil, expiresAt: timestamp)
    let reading = try await api.usage(tokens, now: timestamp)
    #expect(reading.metadata?.displayPlan == "Enterprise")
    #expect(reading.monthlyBudget?.used == 4.73)
    #expect(reading.monthlyBudget?.limit == 100)
}

@Test func claudeSingleWindowDoesNotInventWeeklyAllowance() throws {
    let reading = try ClaudeAPI.decodeUsage(Data(#"{"five_hour":{"utilization":4,"resets_at":"2026-09-22T20:00:00Z"},"seven_day":null}"#.utf8), now: timestamp)
    #expect(reading.primaryWindow?.compactLabel == "5h")
    #expect(reading.primaryWindow?.usedPercent == 4)
    #expect(reading.secondaryWindow == nil)
    #expect(reading.accessibilitySummary == "5 hours: 4 percent used")
}

@Test func claudeProductPercentagesRemainIndependentAndPersist() throws {
    let data = Data(#"{"seven_day":{"utilization":6},"seven_day_breakdown":{"as_of":"2026-09-18T17:48:57.074605+00:00","window_started_at":"2026-09-16T18:00:00.015546+00:00","rows":[{"key":"code","display_name":"Claude Code","percent":89},{"key":"chat","display_name":"Chats","percent":12}]}}"#.utf8)
    let reading = try ClaudeAPI.decodeUsage(data, now: timestamp)
    #expect(reading.weekly?.usedPercent == 6)
    #expect(reading.claudeBreakdown?.rows.map(\.percent) == [89, 12])
    #expect(try JSONDecoder().decode(QuotaReading.self, from: JSONEncoder().encode(reading)) == reading)
}
@Test func malformedClaudeProductsNeverDiscardQuota() throws {
    for product in ["null", "{}", #"{"as_of":"bad","window_started_at":"bad","rows":[]}"#,
                    #"{"as_of":"2026-09-18T17:48:57Z","window_started_at":"2026-09-16T18:00:00Z","rows":[{"key":"code","display_name":"Code","percent":101}]}"#,
                    #"{"as_of":"2026-09-18T17:48:57Z","window_started_at":"2026-09-16T18:00:00Z","rows":[{"key":"code","display_name":"Code","percent":0},{"key":"code","display_name":"Code","percent":12}]}"#] {
        let reading = try ClaudeAPI.decodeUsage(Data("{\"seven_day\":{\"utilization\":6},\"seven_day_breakdown\":\(product)}".utf8), now: timestamp)
        #expect(reading.weekly?.usedPercent == 6)
        #expect(reading.claudeBreakdown == nil)
    }
    let old = #"{"fetchedAt":1,"shortTerm":null,"weekly":{"usedPercent":12,"durationSeconds":604800,"resetsAt":null}}"#
    #expect(try JSONDecoder().decode(QuotaReading.self, from: Data(old.utf8)).claudeBreakdown == nil)
}
@Test func claudeProfileLookupPreservesProductBreakdown() async throws {
    let api = ClaudeAPI(transport: ClaudeMock { request in
        if request.url?.path.hasSuffix("profile") == true { return reply(#"{"organization":{"organization_type":"claude_pro"}}"#) }
        return reply(#"{"seven_day":{"utilization":6},"seven_day_breakdown":{"as_of":"2026-09-18T17:48:57Z","window_started_at":"2026-09-16T18:00:00Z","rows":[{"key":"code","display_name":"Claude Code","percent":0}]}}"#)
    })
    let reading = try await api.usage(ClaudeTokens(accessToken: "synthetic", refreshToken: nil, expiresAt: timestamp), now: timestamp)
    #expect(reading.metadata?.plan == "Pro")
    #expect(reading.claudeBreakdown?.rows.first?.percent == 0)
}
@Test func monthlyBudgetUsageTextFitsOneLine() throws {
    let credits = try #require(MonthlyBudget(used: 434.19, limit: 7_000, unit: "credits"))
    #expect(credits.usageText == "434.19 of 7,000 credits")
    let spend = try #require(MonthlyBudget(used: 654.98, limit: 1_000, unit: "USD"))
    #expect(spend.usageText == "$654.98 of $1,000")
    let halfDollar = try #require(MonthlyBudget(used: 654.5, limit: 1_000, unit: "USD"))
    #expect(halfDollar.amountText(halfDollar.used) == "$654.50")
}

private func fableUsage(fiveHour: Double? = 12, weekly: Double? = 45, fable: Double) -> Data {
    let short = fiveHour.map { #"{"utilization":\#($0),"resets_at":"2027-01-15T12:00:00Z"}"# } ?? "null"
    let week = weekly.map { #"{"utilization":\#($0),"resets_at":"2027-01-20T12:00:00Z"}"# } ?? "null"
    return Data(#"""
    {"five_hour":\#(short),"seven_day":\#(week),
     "limits":[{"group":"session","kind":"session","percent":12},
               {"group":"weekly","kind":"weekly_all","percent":45},
               {"group":"weekly","kind":"weekly_scoped","percent":\#(Int(fable)),"percent_precise":\#(fable),
                "resets_at":"2027-01-20T12:00:00Z","scope":{"model":{"display_name":"Fable","id":null},"surface":null}}],
     "weekly_scoped_shares":[{"limit_index":2,"allowance_percent_of_weekly":50,"used_percent_of_weekly":3}]}
    """#.utf8)
}
@Test func claudeModelLimitIsReadBesideTheWeekAndPersists() throws {
    let reading = try ClaudeAPI.decodeUsage(fableUsage(fable: 64.2), now: timestamp)
    #expect(reading.claudeModelLimit?.modelName == "Fable")
    #expect(reading.displayedModelLimit?.displayPercent == 64)
    #expect(reading.modelRingSegment?.cap == 0.5)
    #expect(abs((reading.modelRingSegment?.share ?? 0) - 0.321) < 0.0001)
    #expect(reading.closestModelLimit == nil)
    #expect(reading.statusPercentages == [12, 45, 64.2])
    #expect(reading.displayedModelLimit?.caption(weekly: reading.weekly) == "Fable 64% · resets with 7d")
    #expect(reading.accessibilitySummary == "5 hours: 12 percent used. Weekly: 45 percent used. Fable limit: 64 percent used")
    #expect(try JSONDecoder().decode(QuotaReading.self, from: JSONEncoder().encode(reading)) == reading)
    // Identity and plan rebuilds keep the limit.
    #expect(reading.identifying("org").claudeModelLimit == reading.claudeModelLimit)
}
@Test func claudeModelLimitTakesTheSecondLineOnlyWhenClosest() throws {
    let reading = try ClaudeAPI.decodeUsage(fableUsage(fable: 92), now: timestamp)
    #expect(reading.closestModelLimit?.readout == "92% Fable")
    #expect(reading.closestModelLimit?.caption(weekly: reading.weekly) == "7d 45% used")
    // The model's share never passes the weekly fill.
    #expect(reading.modelRingSegment?.share == 0.45)
    let behind = try ClaudeAPI.decodeUsage(fableUsage(weekly: 96, fable: 92), now: timestamp)
    #expect(behind.closestModelLimit == nil)
    let full = try ClaudeAPI.decodeUsage(fableUsage(weekly: 100, fable: 100), now: timestamp)
    #expect(full.displayedModelLimit?.caption(weekly: full.weekly) == "Fable limit reached · resets with 7d")
    #expect(full.displayedModelLimit?.limitReachedText == "Fable limit reached")
}
@Test func claudeModelLimitNeedsBothRingsAndNeverFailsAReading() throws {
    // No week: the limit has no ring to sit in.
    #expect(try ClaudeAPI.decodeUsage(fableUsage(weekly: nil, fable: 64), now: timestamp).claudeModelLimit == nil)
    // No 5h window: the week is the only ring, so the limit is kept but not shown.
    let weekOnly = try ClaudeAPI.decodeUsage(fableUsage(fiveHour: nil, fable: 64), now: timestamp)
    #expect(weekOnly.claudeModelLimit != nil)
    #expect(weekOnly.displayedModelLimit == nil)
    #expect(weekOnly.statusPercentages == [45])
    // Malformed limits leave the reading intact, and older saved readings still decode.
    let malformed = try ClaudeAPI.decodeUsage(Data(#"{"five_hour":{"utilization":12},"seven_day":{"utilization":45},"limits":"nope"}"#.utf8), now: timestamp)
    #expect(malformed.claudeModelLimit == nil)
    #expect(malformed.weekly?.usedPercent == 45)
    let saved = Data(#"{"fetchedAt":0,"weekly":{"usedPercent":6,"durationSeconds":604800}}"#.utf8)
    #expect(try JSONDecoder().decode(QuotaReading.self, from: saved).claudeModelLimit == nil)
}

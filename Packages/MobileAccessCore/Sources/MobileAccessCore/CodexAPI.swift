import Foundation
import CryptoKit

public enum AccessError: Error, LocalizedError, Sendable, Equatable {
    case http(Int), invalidResponse, noWindows, expired, storage
    public var errorDescription: String? {
        switch self {
        case .http(let status): String(localized: "Provider request failed (HTTP \(status)).", bundle: .module, comment: "Error. The value is an HTTP status code.")
        case .invalidResponse: String(localized: "The provider returned an unexpected response.", bundle: .module, comment: "Error. The provider is Claude or OpenAI.")
        case .noWindows: String(localized: "This account did not report a supported quota window.", bundle: .module, comment: "Error.")
        case .expired: String(localized: "Sign-in expired. Start a new connection.", bundle: .module, comment: "Error.")
        case .storage: String(localized: "The connection could not be saved securely.", bundle: .module, comment: "Error.")
        }
    }
}

public struct HTTPResult: Sendable {
    public let data: Data
    public let status: Int
    public init(data: Data, status: Int) { self.data = data; self.status = status }
}
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResult
}
public struct ProviderTransport: HTTPTransport {
    private let session: URLSession
    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        config.urlCache = nil
        session = URLSession(configuration: config)
    }
    public func send(_ request: URLRequest) async throws -> HTTPResult {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccessError.invalidResponse }
        return HTTPResult(data: data, status: http.statusCode)
    }
}

public struct DeviceChallenge: Decodable, Sendable {
    public let deviceAuthID: String
    public let userCode: String
    public let interval: Double
    public var verificationURL: URL { URL(string: "https://auth.openai.com/codex/device")! }
    enum CodingKeys: String, CodingKey { case deviceAuthID = "device_auth_id", userCode = "user_code", usercode, interval }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceAuthID = try c.decode(String.self, forKey: .deviceAuthID)
        userCode = try c.decodeIfPresent(String.self, forKey: .userCode) ?? c.decode(String.self, forKey: .usercode)
        let number = try? c.decode(Double.self, forKey: .interval)
        let string = try? c.decode(String.self, forKey: .interval)
        interval = max(5, number ?? string.flatMap(Double.init) ?? 5)
        guard !deviceAuthID.isEmpty, !userCode.isEmpty, interval.isFinite, interval <= 900 else {
            throw AccessError.invalidResponse
        }
    }
}
public struct AuthorizationCode: Decodable, Sendable {
    public let code: String
    public let verifier: String
    enum CodingKeys: String, CodingKey { case code = "authorization_code", verifier = "code_verifier" }
}
public struct CodexTokens: Codable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let webSessionToken: String?
    public let accountID: String?
    public let expiresAt: Date

    public init(accessToken: String, refreshToken: String?, webSessionToken: String? = nil,
                accountID: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.webSessionToken = webSessionToken
        self.accountID = accountID
        self.expiresAt = expiresAt
    }

    public func needsRefresh(at date: Date) -> Bool { expiresAt <= date.addingTimeInterval(60) }
}
public struct QuotaWindow: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { durationSeconds }
    public var compactLabel: String {
        // Month-long windows show their length in days ("30d"), like 5h and 7d.
        if isMonthly { return WindowKeyText.days(Int((Double(durationSeconds) / 86400).rounded())) }
        return durationSeconds.isMultiple(of: 86400)
            ? WindowKeyText.days(durationSeconds / 86400) : WindowKeyText.hours(durationSeconds / 3600)
    }
    private var isMonthly: Bool { (28 * 86400...31 * 86400).contains(durationSeconds) }
    public var resetLabel: String { compactLabel }
    /// The reset time has passed but no reading has confirmed the new window yet.
    /// The app never assumes 0% for that window; it keeps the last reading.
    public func awaitsConfirmation(at date: Date = .now) -> Bool {
        resetsAt.map { $0 <= date } ?? false
    }
    /// Shown once in place of one line per window when every window has passed.
    public static var combinedAwaitingConfirmation: String {
        String(localized: "Reset awaiting confirmation", bundle: .module,
               comment: "Shown once when every usage window's reset time has passed but no fresh reading has arrived yet.")
    }
    public static func allAwaitConfirmation(_ windows: [QuotaWindow], at date: Date = .now) -> Bool {
        windows.count > 1 && windows.allSatisfy { $0.awaitsConfirmation(at: date) }
    }
    public var accessibilitySummary: String {
        String(localized: "\(label): \(displayPercent) percent used", bundle: .module,
               comment: "VoiceOver. First value is a window name such as “Weekly”, second a whole-number percent.")
    }
    public func resetDescription(relativeTo date: Date = .now, compact: Bool = false) -> String {
        guard let reset = resetsAt else {
            return String(localized: "reset unavailable", bundle: .module, comment: "Follows a window key, as in “5h reset unavailable”. Lowercase unless the language needs otherwise.")
        }
        guard reset > date else {
            return String(localized: "reset awaiting confirmation", bundle: .module,
                          comment: "Follows a window key, as in “7d reset awaiting confirmation”: the reset time passed but no fresh reading confirmed it.")
        }
        if compact, isMonthly {
            return Self.resets(reset.formatted(.dateTime.month(.abbreviated).day()))
        }
        let format: Date.FormatStyle = Calendar.current.isDate(reset, inSameDayAs: date)
            ? .dateTime.hour().minute()
            : isMonthly || reset.timeIntervalSince(date) >= 6 * 86400
                ? .dateTime.month(.abbreviated).day().hour().minute()
                : .dateTime.weekday(.abbreviated).hour().minute()
        return Self.resets(reset.formatted(format))
    }
    private static func resets(_ when: String) -> String {
        String(localized: "resets \(when)", bundle: .module,
               comment: "Follows a window key, as in “7d resets Wed 3:00 AM”. The value is a date and time.")
    }
    public let usedPercent: Double
    public let durationSeconds: Int
    public let resetsAt: Date?
    public init(usedPercent: Double, durationSeconds: Int, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.durationSeconds = durationSeconds
        self.resetsAt = resetsAt
    }
    public var label: String {
        switch durationSeconds {
        case 604800: String(localized: "Weekly", bundle: .module, comment: "Name of a 7-day usage window.")
        case 28 * 86400...31 * 86400: String(localized: "Monthly", bundle: .module, comment: "Name of a month-long usage window.")
        default: durationSeconds.isMultiple(of: 86400)
            ? String(localized: "\(durationSeconds / 86400) days", bundle: .module, comment: "Name of a usage window measured in days, such as “3 days”.")
            : String(localized: "\(durationSeconds / 3600) hours", bundle: .module, comment: "Name of a usage window measured in hours, such as “5 hours”.")
        }
    }
}
public struct QuotaReading: Codable, Sendable, Equatable {
    public let fetchedAt: Date
    public let shortTerm: QuotaWindow?
    // Legacy persistence key: this slot also holds monthly/other long allowances.
    public let weekly: QuotaWindow?
    public let monthlyBudget: MonthlyBudget?
    public var windows: [QuotaWindow] { [shortTerm, weekly].compactMap { $0 } }
    public var primaryWindow: QuotaWindow? { windows.first }
    public var secondaryWindow: QuotaWindow? { windows.dropFirst().first }
    public var budgetOnly: MonthlyBudget? { windows.isEmpty ? monthlyBudget : nil }
    public var primaryDisplayWindow: QuotaWindow? {
        primaryWindow ?? budgetOnly.map {
            QuotaWindow(usedPercent: $0.usedPercent,
                        durationSeconds: MonthlyBudget.periodDays(containing: fetchedAt) * 86400,
                        resetsAt: $0.resetsAt)
        }
    }
    public var accessibilitySummary: String {
        let summaries = windows.map(\.accessibilitySummary)
            + (displayedModelLimit.map { [$0.accessibilitySummary] } ?? [])
            + (monthlyBudget.map { [$0.accessibilitySummary] } ?? [])
        return summaries.isEmpty
            ? String(localized: "Allowance unavailable", bundle: .module, comment: "VoiceOver summary when an account reported no usage.")
            : summaries.joined(separator: ". ")
    }
    public let metadata: AccountMetadata?
    public let claudeBreakdown: ClaudeWeeklyBreakdown?
    /// Claude's weekly limit for one model only ("Fable"), when the provider reports one.
    public let claudeModelLimit: ClaudeModelLimit?
    public let resetCredits: CodexResetCredits?
    /// Identity verified by the authenticated request, never inferred from cached account labels.
    public let providerIdentity: String?
    public init(fetchedAt: Date, shortTerm: QuotaWindow?, weekly: QuotaWindow?, metadata: AccountMetadata? = nil, claudeBreakdown: ClaudeWeeklyBreakdown? = nil, monthlyBudget: MonthlyBudget? = nil, providerIdentity: String? = nil, resetCredits: CodexResetCredits? = nil, claudeModelLimit: ClaudeModelLimit? = nil) {
        self.fetchedAt = fetchedAt; self.shortTerm = shortTerm; self.weekly = weekly; self.metadata = metadata; self.claudeBreakdown = claudeBreakdown; self.monthlyBudget = monthlyBudget
        self.claudeModelLimit = claudeModelLimit
        self.providerIdentity = providerIdentity
        self.resetCredits = resetCredits
    }
    public func identifying(_ identity: String?, resetCreditsAllowed: Bool = true) -> Self {
        Self(fetchedAt: fetchedAt, shortTerm: shortTerm, weekly: weekly, metadata: metadata,
             claudeBreakdown: claudeBreakdown, monthlyBudget: monthlyBudget, providerIdentity: identity, resetCredits: resetCreditsAllowed ? resetCredits : nil,
             claudeModelLimit: claudeModelLimit)
    }
    public static func decode(_ data: Data, now: Date) throws -> Self {
        let raw = try JSONDecoder().decode(UsageResponse.self, from: data)
        let windows = [raw.rateLimit?.primary, raw.rateLimit?.secondary].compactMap { $0 }
        func convert(_ w: UsageWindow) throws -> QuotaWindow {
            guard w.used.isFinite, (0...100).contains(w.used), w.seconds > 0 else { throw AccessError.invalidResponse }
            return QuotaWindow(usedPercent: w.used, durationSeconds: w.seconds,
                               resetsAt: w.reset.map { Date(timeIntervalSince1970: $0) })
        }
        let parsed = try windows.map(convert)
        let short = parsed.first { $0.durationSeconds < 6 * 86400 }
        let week = parsed.first { $0.durationSeconds >= 6 * 86400 }
        let monthlyBudget = raw.spendControl?.individualLimit?.budget
        guard short != nil || week != nil || monthlyBudget != nil else { throw AccessError.noWindows }
        let balance = raw.credits?.balance?.value
        let metadata = AccountMetadata(plan: raw.planType, balanceUSD: balance.map { $0 / 25 }, usageSpent: nil, usageCurrency: nil)
        return Self(fetchedAt: now, shortTerm: short, weekly: week, metadata: metadata,
                    monthlyBudget: monthlyBudget, resetCredits: raw.resetCredits)
    }

    static func responseIdentity(_ data: Data) throws -> String? {
        try JSONDecoder().decode(UsageResponse.self, from: data).accountID
    }

    static func resetCredits(_ data: Data) throws -> CodexResetCredits? {
        try JSONDecoder().decode(UsageResponse.self, from: data).resetCredits
    }

    static func metadata(_ data: Data) throws -> AccountMetadata {
        let raw = try JSONDecoder().decode(UsageResponse.self, from: data)
        let balance = raw.credits?.balance?.value
        return AccountMetadata(plan: raw.planType, balanceUSD: balance.map { $0 / 25 },
                               usageSpent: nil, usageCurrency: nil)
    }
}

private struct MemberMonthlyUsageResponse: Decodable {
    let effectiveMonthlyLimit: Limit?
    let currentMonthUsage: Double?

    struct Limit: Decodable {
        let limit: Double?
        private enum CodingKeys: String, CodingKey { case limit }
        init(from decoder: Decoder) throws {
            if let keyed = try? decoder.container(keyedBy: CodingKeys.self) {
                limit = try keyed.decodeIfPresent(MetadataNumber.self, forKey: .limit)?.value
            } else {
                limit = try MetadataNumber(from: decoder).value
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case effectiveMonthlyLimit = "effective_monthly_limit"
        case currentMonthUsage = "current_month_usage"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        effectiveMonthlyLimit = try c.decodeIfPresent(Limit.self, forKey: .effectiveMonthlyLimit)
        currentMonthUsage = try c.decodeIfPresent(MetadataNumber.self, forKey: .currentMonthUsage)?.value
    }

    var budget: MonthlyBudget? {
        MonthlyBudget(used: currentMonthUsage, limit: effectiveMonthlyLimit?.limit,
                      unit: "credit")
    }
}
private struct UsageResponse: Decodable {
    let accountID: String?
    let rateLimit: UsageLimit?
    let planType: String?
    let credits: Credits?
    let spendControl: SpendControl?
    let resetCredits: CodexResetCredits?
    struct Credits: Decodable { let balance: MetadataNumber? }
    struct SpendControl: Decodable {
        let individualLimit: IndividualLimit?
        enum CodingKeys: String, CodingKey { case individualLimit = "individual_limit" }
    }
    struct IndividualLimit: Decodable {
        let unit: String?
        let used: MetadataNumber?
        let limit: MetadataNumber?
        let resetAt: MetadataNumber?
        enum CodingKeys: String, CodingKey {
            case unit, used, limit
            case resetAt = "reset_at"
        }
        var budget: MonthlyBudget? {
            MonthlyBudget(used: used?.value, limit: limit?.value, unit: unit,
                          resetsAt: resetAt?.value.map(Date.init(timeIntervalSince1970:)))
        }
    }
    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case rateLimit = "rate_limit"
        case planType = "plan_type"
        case credits
        case spendControl = "spend_control"
        case resetCredits = "rate_limit_reset_credits"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try? c.decode(String.self, forKey: .accountID)
        rateLimit = try c.decodeIfPresent(UsageLimit.self, forKey: .rateLimit)
        planType = try? c.decode(String.self, forKey: .planType)
        credits = try? c.decode(Credits.self, forKey: .credits)
        spendControl = try? c.decode(SpendControl.self, forKey: .spendControl)
        resetCredits = try? c.decode(CodexResetCredits.self, forKey: .resetCredits)
    }
}
private struct UsageLimit: Decodable {
    let primary: UsageWindow?
    let secondary: UsageWindow?
    enum CodingKeys: String, CodingKey { case primary = "primary_window", secondary = "secondary_window" }
}
private struct UsageWindow: Decodable {
    let used: Double
    let seconds: Int
    let reset: Double?
    enum CodingKeys: String, CodingKey { case used = "used_percent", seconds = "limit_window_seconds", reset = "reset_at" }
}

public struct CodexAPI: Sendable {
    // Public first-party Codex CLI client identifier, not an AIQuota client registration.
    // Personal feasibility probe only. Distribution authorization remains unresolved.
    public static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    private let transport: any HTTPTransport
    public init(transport: any HTTPTransport = ProviderTransport()) { self.transport = transport }
    /// Opaque profile scope. Known account IDs survive routine access-token renewal;
    /// unknown identities remain bound to their exact credential.
    public static func tokenHistoryScope(_ tokens: CodexTokens) -> String {
        let identity = tokens.accountID.flatMap { $0.isEmpty ? nil : "account\0" + $0 }
            ?? "credential\0" + tokens.accessToken
        return SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    public func tokenHistory(_ tokens: CodexTokens, now: Date = .now) async throws -> CodexTokenHistory? {
        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/profiles/me/page")!)
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(tokens.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try await transport.send(request)
        if response.status == 403 || response.status == 404 { return nil }
        try validate(response)
        return try CodexTokenHistory.decode(response.data, fetchedAt: now, scopeID: Self.tokenHistoryScope(tokens))
    }
    public func requestChallenge() async throws -> DeviceChallenge {
        let r = try await postJSON("https://auth.openai.com/api/accounts/deviceauth/usercode", ["client_id": Self.clientID])
        try validate(r)
        return try JSONDecoder().decode(DeviceChallenge.self, from: r.data)
    }
    /// nil is pending per the first-party Codex device-auth implementation, not a failed connection.
    public func poll(_ challenge: DeviceChallenge) async throws -> AuthorizationCode? {
        let r = try await postJSON("https://auth.openai.com/api/accounts/deviceauth/token",
                                   ["device_auth_id": challenge.deviceAuthID, "user_code": challenge.userCode])
        if r.status == 403 || r.status == 404 { return nil }
        try validate(r)
        return try JSONDecoder().decode(AuthorizationCode.self, from: r.data)
    }
    public func exchange(_ code: AuthorizationCode, now: Date = .now) async throws -> CodexTokens {
        guard !code.code.isEmpty, !code.verifier.isEmpty else { throw AccessError.invalidResponse }
        return try await tokenRequest(["grant_type": "authorization_code", "code": code.code,
            "code_verifier": code.verifier, "redirect_uri": "https://auth.openai.com/deviceauth/callback",
            "client_id": Self.clientID], previous: nil, now: now)
    }
    public func renew(_ tokens: CodexTokens, now: Date = .now) async throws -> CodexTokens {
        if let refresh = tokens.refreshToken, !refresh.isEmpty {
            return try await tokenRequest(["grant_type": "refresh_token", "refresh_token": refresh,
                "client_id": Self.clientID], previous: tokens, now: now)
        }
        if let session = tokens.webSessionToken, !session.isEmpty {
            return try await renewWebSession(session, previous: tokens, now: now)
        }
        throw AccessError.expired
    }
    public func usage(_ tokens: CodexTokens, now: Date? = nil, includeSpending: Bool = false) async throws -> QuotaReading {
        let fetchedAt = now ?? .now
        var req = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        req.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue(tokens.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://chatgpt.com/codex/settings/usage", forHTTPHeaderField: "Referer")
        let r = try await transport.send(req)
        try validate(r)
        var reading: QuotaReading
        do {
            reading = try QuotaReading.decode(r.data, now: fetchedAt)
        } catch AccessError.noWindows {
            guard let budget = try await fetchMemberMonthlyBudget(tokens) else {
                throw AccessError.noWindows
            }
            reading = QuotaReading(fetchedAt: fetchedAt, shortTerm: nil, weekly: nil,
                metadata: try QuotaReading.metadata(r.data), monthlyBudget: budget,
                resetCredits: try QuotaReading.resetCredits(r.data))
        }
        let responseIdentity = try QuotaReading.responseIdentity(r.data)
        reading = reading.identifying(tokens.accountID, resetCreditsAllowed:
            responseIdentity == nil || responseIdentity?.isEmpty == true || responseIdentity == tokens.accountID)
        guard includeSpending, reading.monthlyBudget == nil else { return reading }
        req.url = URL(string: "https://chatgpt.com/backend-api/wham/usage/credit-usage-events")!
        req.timeoutInterval = 5
        // Optional metadata must not turn a successful quota fetch into a failure.
        guard let response = try? await transport.send(req), (200..<300).contains(response.status),
              let spent = try? Self.decodeSpending(response.data, now: reading.fetchedAt) else { return reading }
        return QuotaReading(fetchedAt: reading.fetchedAt, shortTerm: reading.shortTerm, weekly: reading.weekly,
            metadata: AccountMetadata(plan: reading.metadata?.plan, balanceUSD: reading.metadata?.balanceUSD,
                usageSpent: spent, usageCurrency: "USD"), monthlyBudget: reading.monthlyBudget, providerIdentity: tokens.accountID,
            resetCredits: reading.resetCredits)
    }
    /// Optional overview analytics. This never changes the successful quota reading.
    public func usageHistory(_ tokens: CodexTokens, now: Date = .now) async throws -> CodexUsageHistory {
        var url = URLComponents(string: "https://chatgpt.com/backend-api/wham/usage/daily-token-usage-breakdown")!
        url.queryItems = [
            URLQueryItem(name: "start_date", value: CodexUsageHistory.dateString(now.addingTimeInterval(-29 * 86400))),
            URLQueryItem(name: "end_date", value: CodexUsageHistory.dateString(now)),
            URLQueryItem(name: "group_by", value: "day")
        ]
        var request = URLRequest(url: url.url!)
        request.timeoutInterval = 5
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(tokens.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try await transport.send(request)
        try validate(response)
        return try CodexUsageHistory.decode(response.data, now: now)
    }
    public static func decodeSpending(_ data: Data, now: Date, calendar: Calendar = .current) throws -> Double {
        struct Events: Decodable {
            struct Event: Decodable { let date: String; let credit_amount: Double }
            let data: [Event]
        }
        let events = try JSONDecoder().decode(Events.self, from: data)
        guard let interval = calendar.dateInterval(of: .month, for: now) else { throw AccessError.invalidResponse }
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        var total = 0.0
        for event in events.data {
            guard event.credit_amount.isFinite, event.credit_amount >= 0,
                  let date = formatter.date(from: event.date) else { throw AccessError.invalidResponse }
            if interval.contains(date) { total += event.credit_amount }
        }
        guard total.isFinite else { throw AccessError.invalidResponse }
        return total / 25
    }
    public static func webSessionTokens(accessToken: String, sessionToken: String?, expiresAt: Date?,
                                        now: Date = .now) throws -> CodexTokens {
        guard !accessToken.isEmpty, let sessionToken, !sessionToken.isEmpty else {
            throw AccessError.invalidResponse
        }
        let accessClaims = claims(accessToken)
        let auth = accessClaims["https://api.openai.com/auth"] as? [String: Any]
        let accountID = auth?["chatgpt_account_id"] as? String
        let expiry = expiresAt
            ?? (accessClaims["exp"] as? Double).map { Date(timeIntervalSince1970: $0) }
            ?? now.addingTimeInterval(300)
        guard expiry > now else { throw AccessError.expired }
        return CodexTokens(accessToken: accessToken, refreshToken: nil,
                           webSessionToken: sessionToken,
                           accountID: accountID, expiresAt: expiry)
    }
    private func fetchMemberMonthlyBudget(_ tokens: CodexTokens) async throws -> MonthlyBudget? {
        guard let accountID = tokens.accountID, !accountID.isEmpty else { return nil }
        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/accounts/\(accountID)/spend-controls/current-user/monthly-usage")!)
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try await transport.send(request)
        try validate(response)
        return try JSONDecoder().decode(MemberMonthlyUsageResponse.self, from: response.data).budget
    }
    private func renewWebSession(_ sessionToken: String, previous: CodexTokens,
                                 now: Date) async throws -> CodexTokens {
        var request = URLRequest(url: URL(string: "https://chatgpt.com/api/auth/session")!)
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Referer")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("__Secure-next-auth.session-token=\(sessionToken)", forHTTPHeaderField: "Cookie")
        let response = try await transport.send(request)
        if response.status == 401 { throw AccessError.expired }
        try validate(response)
        let session = try JSONDecoder().decode(WebSessionResponse.self, from: response.data)
        let refreshed = try Self.webSessionTokens(accessToken: session.accessToken,
            sessionToken: sessionToken, expiresAt: Self.parseExpiry(session.expires), now: now)
        return CodexTokens(accessToken: refreshed.accessToken, refreshToken: nil,
                           webSessionToken: sessionToken,
                           accountID: refreshed.accountID ?? previous.accountID,
                           expiresAt: refreshed.expiresAt)
    }
    private func tokenRequest(_ values: [String: String], previous: CodexTokens?, now: Date) async throws -> CodexTokens {
        var req = URLRequest(url: URL(string: "https://auth.openai.com/oauth/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formBody(values)
        let r = try await transport.send(req)
        if previous != nil, r.status == 400,
           let reason = try? JSONDecoder().decode([String: String].self, from: r.data),
           reason["error"] == "invalid_grant" { throw AccessError.expired }
        try validate(r)
        let raw = try JSONDecoder().decode(TokenResponse.self, from: r.data)
        guard !raw.access.isEmpty else { throw AccessError.invalidResponse }
        // JWT claims are routing/expiry hints only, never proof of authentication.
        let claims = Self.claims(raw.id ?? raw.access)
        let auth = claims["https://api.openai.com/auth"] as? [String: Any]
        let accountID = auth?["chatgpt_account_id"] as? String ?? previous?.accountID
        let accessClaims = Self.claims(raw.access)
        let expiry = raw.expires.map { now.addingTimeInterval($0) }
            ?? (accessClaims["exp"] as? Double).map { Date(timeIntervalSince1970: $0) }
            ?? now.addingTimeInterval(300)
        guard expiry > now else { throw AccessError.expired }
        return CodexTokens(accessToken: raw.access, refreshToken: raw.refresh ?? previous?.refreshToken,
                           webSessionToken: nil, accountID: accountID, expiresAt: expiry)
    }
    public static func formBody(_ values: [String: String]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = values.sorted { $0.key < $1.key }.map {
            "\($0.key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }
    private static func claims(_ token: String) -> [String: Any] {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return [:] }
        var text = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text), let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return result
    }
    private static func parseExpiry(_ string: String?) -> Date? {
        guard let string else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        return ISO8601DateFormatter().date(from: string)
    }
    private func postJSON(_ url: String, _ values: [String: String]) async throws -> HTTPResult {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(values)
        return try await transport.send(req)
    }
    private func validate(_ response: HTTPResult) throws {
        guard (200..<300).contains(response.status) else { throw AccessError.http(response.status) }
    }
}
private struct TokenResponse: Decodable {
    let access: String
    let refresh: String?
    let id: String?
    let expires: Double?
    enum CodingKeys: String, CodingKey {
        case access = "access_token", refresh = "refresh_token", id = "id_token", expires = "expires_in"
    }
}

private struct WebSessionResponse: Decodable {
    let accessToken: String
    let expires: String?
}

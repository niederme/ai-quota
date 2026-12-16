import Foundation
import MobileAccessCore
import OSLog

public enum ClaudeEnterpriseReconnectReason: Sendable, Equatable {
    case webAuthenticationRequired
    case accountMismatch
    case oauthExpired
    case oauthIncompatible
}

public enum ClaudeEnterpriseDetailAccessError: Error, Sendable, Equatable {
    case reconnectRequired(
        reason: ClaudeEnterpriseReconnectReason,
        expectedOrganizationID: String?
    )
    case temporarilyUnavailable
}

// MARK: - ClaudeClient

public actor ClaudeClient {
    private let coordinator: ClaudeAuthCoordinator
    private let session: URLSession
    private let accountStorageID: String?
    private let isScoped: Bool
    private let baseURL = URL(string: "https://claude.ai")!
    private let logger = Logger(subsystem: "app.aiquota", category: "ClaudeClient")
    private var oauthPolicyFailures = 0
    private var oauthDisabledForSession = false
    /// Organization behind the current Claude Code token, keyed by token so a
    /// replacement sign-in is looked up again.
    private var oauthOrganizationCache: (accessToken: String, organizationID: String)?
    /// Plan reported by claude.ai for the current web organization.
    private var webPlanCache: (organizationID: String, plan: ClaudeUsage.PlanLabel?, fetchedAt: Date)?

    public init(coordinator: ClaudeAuthCoordinator, accountStorageID: String? = nil) {
        self.coordinator = coordinator
        self.accountStorageID = accountStorageID
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        self.isScoped = accountStorageID != nil || coordinator.accountStorageID != nil
        config.httpCookieStorage = isScoped ? nil : HTTPCookieStorage.shared
        // Scoped coordinators provide an explicit cookie snapshot. Prevent
        // URLSession from reading/writing the process-wide cookie jar in that
        // mode, which could mix accounts during concurrent refreshes.
        config.httpShouldSetCookies = !isScoped
        self.session = URLSession(configuration: config)
    }

    // MARK: - Public API

    public func fetchUsage() async throws -> ClaudeUsage {
        if !isScoped && !oauthDisabledForSession {
            do {
                let oauth = try await coordinator.loadOAuthCredentials(allowKeychain: false)
                // Claude Code's sign-in on this Mac can belong to a different Claude
                // account than this connection (e.g. a work Enterprise login while
                // this connection is a personal Max account). Only use it when it is
                // provably the same organization; otherwise fall through to the web.
                let oauthScopeID = try await verifiedOAuthScope(for: oauth)
                do {
                    var usage = try await fetchOAuthUsage(credentials: oauth)
                    try await verifyOAuthContext(oauth)
                    usage.quotaScopeID = oauthScopeID
                    oauthPolicyFailures = 0
                    recordAttempt(source: .oauth, httpStatus: 200, category: .success)
                    return usage
                } catch let error as ClaudeOAuthFetchError {
                    // An old failure must not invalidate a replacement credential.
                    try await verifyOAuthContext(oauth)
                    switch error {
                    case .unauthorized(let status, let policyBlocked):
                        await coordinator.invalidateCachedOAuthCredentials()
                        if policyBlocked {
                            oauthDisabledForSession = true
                            await coordinator.disableOAuthForSession()
                        } else if status == 403 {
                            oauthPolicyFailures += 1
                            if oauthPolicyFailures >= 3 {
                                oauthDisabledForSession = true
                                await coordinator.disableOAuthForSession()
                            }
                        } else if status == 401 {
                            oauthDisabledForSession = true
                            await coordinator.disableOAuthForSession()
                        }
                        recordAttempt(
                            source: .oauth,
                            httpStatus: status,
                            category: policyBlocked ? .policyBlocked : .authFailed
                        )
                    case .rateLimited:
                        recordAttempt(source: .oauth, httpStatus: 429, category: .rateLimited)
                        throw NetworkError.rateLimited
                    case .invalidResponse(let status):
                        recordAttempt(source: .oauth, httpStatus: status, category: .invalidResponse)
                        throw NetworkError.decodingError(underlying: error)
                    case .serverError(let status):
                        recordAttempt(source: .oauth, httpStatus: status, category: .serverError)
                        throw NetworkError.httpError(statusCode: status)
                    case .networkError(let underlying):
                        recordAttempt(source: .oauth, httpStatus: nil, category: .network)
                        throw underlying
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch is ClaudeOAuthAccountMismatch {
                logger.notice("[ClaudeClient] Claude Code sign-in belongs to another organization; using web session")
            } catch let error as ClaudeOAuthCredentialsError {
                recordAttempt(source: .oauth, httpStatus: nil, category: Self.errorCategory(for: error))
            } catch {
                recordAttempt(source: .oauth, httpStatus: nil, category: .malformedCredentials)
            }
        }

        let ctx = try await coordinator.requestContext()
        try verifyAccountBinding(ctx)
        do {
            let webPlan = await webPlanLabel(for: ctx)
            var usage = try await fetchUsageData(path: "/api/organizations/\(ctx.orgId)/usage",
                                                  cookies: ctx.cookies,
                                                  planLabel: webPlan)
            // Bind to the actual request identity, never a label or OAuth/web guess.
            usage.quotaScopeID = ctx.orgId
            try await verifyCurrentContext(ctx)
            let accounts = AccountRegistry.accounts(for: .claude)
            let account: ConnectedAccount?
            if let accountStorageID {
                account = accounts.first { $0.id == accountStorageID }
            } else {
                account = accounts.first { $0.connectionKind == .legacyPrimary }
            }
            // Optional insight capture never changes a working usage connection.
            // Recheck after the network await and bind only previously unknown metadata.
            if await coordinator.state == .authenticated,
               let current = try? await coordinator.requestContext(), current.orgId == ctx.orgId,
               let capturedAccount = account,
               var account = AccountRegistry.account(id: capturedAccount.id),
               account.workspaceID == nil || account.workspaceID == ctx.orgId,
               !AccountRegistry.accounts(for: .claude).contains(where: { $0.id != account.id && $0.workspaceID == ctx.orgId }) {
                if account.workspaceID == nil {
                    account.workspaceID = ctx.orgId
                    account.updatedAt = .now
                    AccountRegistry.save(account)
                }
            }
            try await verifyCurrentContext(ctx)
            recordAttempt(source: .web, httpStatus: 200, category: .success)
            return usage
        } catch let error as NetworkError {
            // A stale 401 is as unsafe to adopt as a stale successful reading.
            try await verifyCurrentContext(ctx)
            recordAttempt(source: .web, httpStatus: error.httpStatus, category: Self.errorCategory(for: error))
            throw error
        } catch {
            recordAttempt(source: .web, httpStatus: nil, category: .network)
            throw error
        }
    }

    private func verifyOAuthContext(_ requested: ClaudeOAuthCredentials) async throws {
        try Task.checkCancellation()
        guard await coordinator.state == .authenticated,
              let current = try? await coordinator.loadOAuthCredentials(allowKeychain: false),
              current.accessToken == requested.accessToken else { throw CancellationError() }
    }

    private func verifyAccountBinding(_ context: ClaudeRequestContext) throws {
        let accounts = AccountRegistry.accounts(for: .claude)
        let account: ConnectedAccount?
        if let accountStorageID { account = accounts.first { $0.id == accountStorageID } }
        else { account = accounts.first { $0.connectionKind == .legacyPrimary } }
        if let account {
            guard account.workspaceID == nil || account.workspaceID == context.orgId else {
                throw NetworkError.accountIdentityMismatch
            }
        } else if isScoped {
            throw CancellationError() // A removed connection must not recreate data.
        }
    }

    private func verifyCurrentContext(_ requested: ClaudeRequestContext) async throws {
        try Task.checkCancellation()
        guard let current = try? await coordinator.requestContext(),
              current.orgId == requested.orgId,
              current.cookies.map(PersistedCookie.init) == requested.cookies.map(PersistedCookie.init) else {
            throw CancellationError()
        }
        try verifyAccountBinding(current)
    }

    /// Returns the organization that would be used for cookie-authenticated
    /// enterprise detail requests. OAuth-only sessions intentionally have no
    /// organization scope and therefore cannot load these optional details.
    public func enterpriseDetailScopeID(requiresOAuthMatch: Bool) async throws -> String {
        let oauthOrganizationID: String?
        if requiresOAuthMatch {
            let credentials: ClaudeOAuthCredentials
            do {
                credentials = try await coordinator.loadOAuthCredentials(allowKeychain: false)
            } catch let error as ClaudeOAuthCredentialsError {
                throw Self.enterpriseDetailAccessError(for: error)
            } catch {
                throw ClaudeEnterpriseDetailAccessError.reconnectRequired(
                    reason: .oauthIncompatible,
                    expectedOrganizationID: nil
                )
            }

            do {
                guard let rawOrganizationID = try await self.oauthOrganizationID(credentials: credentials),
                      let validated = try? Self.validatedEnterpriseOrganizationID(rawOrganizationID)
                else {
                    throw ClaudeEnterpriseDetailAccessError.reconnectRequired(
                        reason: .oauthIncompatible,
                        expectedOrganizationID: nil
                    )
                }
                oauthOrganizationID = validated
            } catch let error as ClaudeEnterpriseDetailAccessError {
                throw error
            } catch let error as NetworkError {
                throw Self.enterpriseProfileAccessError(for: error)
            } catch {
                throw ClaudeEnterpriseDetailAccessError.temporarilyUnavailable
            }
        } else {
            oauthOrganizationID = nil
        }

        let rawWebOrganizationID: String
        do {
            rawWebOrganizationID = try await coordinator.requestContext().orgId
        } catch {
            if requiresOAuthMatch {
                throw ClaudeEnterpriseDetailAccessError.reconnectRequired(
                    reason: .webAuthenticationRequired,
                    expectedOrganizationID: oauthOrganizationID
                )
            }
            throw error
        }

        guard let webOrganizationID = try? Self.validatedEnterpriseOrganizationID(rawWebOrganizationID) else {
            if requiresOAuthMatch {
                throw ClaudeEnterpriseDetailAccessError.reconnectRequired(
                    reason: .webAuthenticationRequired,
                    expectedOrganizationID: oauthOrganizationID
                )
            }
            throw NetworkError.decodingError(
                underlying: ClaudeEnterpriseDetailValidationError.invalidOrganizationID
            )
        }
        guard let oauthOrganizationID else { return webOrganizationID }
        guard oauthOrganizationID.caseInsensitiveCompare(webOrganizationID) == .orderedSame else {
            throw ClaudeEnterpriseDetailAccessError.reconnectRequired(
                reason: .accountMismatch,
                expectedOrganizationID: oauthOrganizationID
            )
        }
        return webOrganizationID
    }

    public func fetchEnterpriseSpend(
        period: ClaudeEnterprisePeriod,
        verifiedOrganizationID: String
    ) async throws -> ScopedClaudeEnterpriseSpend {
        let context = try await coordinator.requestContext()
        let organizationID = try Self.validatedEnterpriseOrganizationID(context.orgId)
        let verifiedOrganizationID = try Self.validatedEnterpriseOrganizationID(verifiedOrganizationID)
        guard organizationID == verifiedOrganizationID else {
            throw ClaudeEnterpriseDetailAccessError.reconnectRequired(
                reason: .accountMismatch,
                expectedOrganizationID: verifiedOrganizationID
            )
        }
        let path = enterprisePath(
            organizationID: organizationID,
            resource: "spend",
            period: period,
            extraQuery: "&group_by=product_surface&granularity=daily"
        )
        let data = try await fetchWebData(
            path: path,
            verifiedOrganizationID: verifiedOrganizationID,
            cookies: context.cookies
        )
        return try Self._decodeEnterpriseSpendForTesting(
            data,
            scopeID: organizationID,
            period: period,
            fetchedAt: .now
        )
    }

    public func fetchEnterpriseSkills(
        period: ClaudeEnterprisePeriod,
        verifiedOrganizationID: String
    ) async throws -> ScopedClaudeEnterpriseSkills {
        let context = try await coordinator.requestContext()
        let organizationID = try Self.validatedEnterpriseOrganizationID(context.orgId)
        let verifiedOrganizationID = try Self.validatedEnterpriseOrganizationID(verifiedOrganizationID)
        guard organizationID == verifiedOrganizationID else {
            throw ClaudeEnterpriseDetailAccessError.reconnectRequired(
                reason: .accountMismatch,
                expectedOrganizationID: verifiedOrganizationID
            )
        }
        let path = enterprisePath(
            organizationID: organizationID,
            resource: "skills",
            period: period
        )
        let data = try await fetchWebData(
            path: path,
            verifiedOrganizationID: verifiedOrganizationID,
            cookies: context.cookies
        )
        return try Self._decodeEnterpriseSkillsForTesting(
            data,
            scopeID: organizationID,
            period: period,
            fetchedAt: .now
        )
    }

    // MARK: - Private

    private func fetchOAuthUsage(credentials: ClaudeOAuthCredentials) async throws -> ClaudeUsage {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-code/2.1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw ClaudeOAuthFetchError.invalidResponse(status: nil)
            }
            switch http.statusCode {
            case 200...299:
                let raw = try Self.decoder.decode(ClaudeOAuthUsageResponse.self, from: data)
                return Self.buildUsage(
                    from: raw,
                    planLabel: ClaudePlan.label(
                        subscriptionType: credentials.subscriptionType,
                        rateLimitTier: credentials.rateLimitTier
                    ),
                    source: .oauth,
                    weeklyBreakdown: Self.weeklyBreakdown(from: data),
                    modelLimit: ClaudeModelLimit.parse(from: data)
                )
            case 401, 403:
                throw ClaudeOAuthFetchError.unauthorized(
                    status: http.statusCode,
                    policyBlocked: Self.isPolicyBlockedResponse(data)
                )
            case 429:
                throw ClaudeOAuthFetchError.rateLimited
            default:
                throw ClaudeOAuthFetchError.serverError(http.statusCode)
            }
        } catch let error as ClaudeOAuthFetchError {
            throw error
        } catch is DecodingError {
            throw ClaudeOAuthFetchError.invalidResponse(status: nil)
        } catch {
            throw ClaudeOAuthFetchError.networkError(error)
        }
    }

    private func fetchUsageData(
        path: String,
        cookies: [HTTPCookie],
        planLabel: ClaudeUsage.PlanLabel? = nil
    ) async throws -> ClaudeUsage {
        let req = makeRequest(path: path, cookies: cookies)

        // Use the async URLSession API so cooperative cancellation works correctly.
        // When the enclosing Task is cancelled (e.g. startAutoRefresh() restarts the
        // loop), the URLSession request is cancelled and URLError.cancelled is thrown.
        // refreshClaude() already handles URLError.cancelled silently, so isClaudeLoading
        // is always reset via defer and the spinner never gets stuck.
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            logger.error("[ClaudeClient] session error: \(error)")
            throw error
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        logger.info("[ClaudeClient] usage request → HTTP \(status)")

        try checkStatus(response, data: data)

        do {
            let raw = try Self.decoder.decode(ClaudeUsageResponse.self, from: data)
            return Self.buildUsage(from: raw, planLabel: planLabel, source: .web, weeklyBreakdown: Self.weeklyBreakdown(from: data),
                                   modelLimit: ClaudeModelLimit.parse(from: data))
        } catch {
            logger.error("[ClaudeClient] usage response decoding failed")
            throw NetworkError.decodingError(underlying: error)
        }
    }

    private func fetchWebData(
        path: String,
        verifiedOrganizationID: String,
        cookies: [HTTPCookie]
    ) async throws -> Data {
        let request = makeRequest(path: path, cookies: cookies)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        if let http = response as? HTTPURLResponse,
           let accessError = Self.enterpriseDetailEndpointAccessError(
               statusCode: http.statusCode,
               verifiedOrganizationID: verifiedOrganizationID
           ) {
            throw accessError
        }
        try checkStatus(response, data: data)
        return data
    }

    private func enterprisePath(
        organizationID: String,
        resource: String,
        period: ClaudeEnterprisePeriod,
        extraQuery: String = ""
    ) -> String {
        let safeOrganizationID = organizationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            ?? organizationID
        return "/api/organizations/\(safeOrganizationID)/usage/\(resource)"
            + "?start_date=\(period.apiStartDate)"
            + "&end_date=\(period.apiEndDate)"
            + extraQuery
    }

    static func _validatedEnterpriseOrganizationIDForTesting(_ organizationID: String) throws -> String {
        try validatedEnterpriseOrganizationID(organizationID)
    }

    static func _enterpriseDetailAccessErrorForTesting(
        _ error: ClaudeOAuthCredentialsError
    ) -> ClaudeEnterpriseDetailAccessError {
        enterpriseDetailAccessError(for: error)
    }

    static func _enterpriseProfileAccessErrorForTesting(
        statusCode: Int
    ) -> ClaudeEnterpriseDetailAccessError {
        enterpriseProfileAccessError(for: .httpError(statusCode: statusCode))
    }

    static func _enterpriseDetailEndpointAccessErrorForTesting(
        statusCode: Int,
        verifiedOrganizationID: String
    ) -> ClaudeEnterpriseDetailAccessError? {
        enterpriseDetailEndpointAccessError(
            statusCode: statusCode,
            verifiedOrganizationID: verifiedOrganizationID
        )
    }

    private nonisolated static func validatedEnterpriseOrganizationID(
        _ organizationID: String
    ) throws -> String {
        guard let uuid = UUID(uuidString: organizationID) else {
            throw ClaudeEnterpriseDetailValidationError.invalidOrganizationID
        }
        return uuid.uuidString.lowercased()
    }

    private nonisolated static func enterpriseDetailAccessError(
        for error: ClaudeOAuthCredentialsError
    ) -> ClaudeEnterpriseDetailAccessError {
        switch error {
        case .expired:
            return .reconnectRequired(reason: .oauthExpired, expectedOrganizationID: nil)
        case .notFound, .decodeFailed, .missingOAuth, .missingAccessToken, .missingScope:
            return .reconnectRequired(reason: .oauthIncompatible, expectedOrganizationID: nil)
        }
    }

    private nonisolated static func enterpriseProfileAccessError(
        for error: NetworkError
    ) -> ClaudeEnterpriseDetailAccessError {
        if case .httpError(let statusCode) = error, statusCode == 401 {
            return .reconnectRequired(reason: .oauthExpired, expectedOrganizationID: nil)
        }
        return .temporarilyUnavailable
    }

    private nonisolated static func enterpriseDetailEndpointAccessError(
        statusCode: Int,
        verifiedOrganizationID: String
    ) -> ClaudeEnterpriseDetailAccessError? {
        guard statusCode == 401 else { return nil }
        return .reconnectRequired(
            reason: .webAuthenticationRequired,
            expectedOrganizationID: verifiedOrganizationID
        )
    }

    /// Returns the organization the Claude Code token belongs to when it is safe
    /// to use for this connection, or throws `ClaudeOAuthAccountMismatch`.
    ///
    /// - The connection has a known web organization (bound workspace or a live
    ///   claude.ai session): the token must belong to that same organization.
    /// - No web organization is known (OAuth-only setup): the token is the only
    ///   source and is used as before.
    private func verifiedOAuthScope(for credentials: ClaudeOAuthCredentials) async throws -> String? {
        let tokenOrganizationID: String?
        if let cached = oauthOrganizationCache, cached.accessToken == credentials.accessToken {
            tokenOrganizationID = cached.organizationID
        } else if let fetched = try? await oauthOrganizationID(credentials: credentials),
                  let validated = try? Self.validatedEnterpriseOrganizationID(fetched) {
            oauthOrganizationCache = (credentials.accessToken, validated)
            tokenOrganizationID = validated
        } else {
            tokenOrganizationID = nil
        }
        try Task.checkCancellation()

        guard let connectionOrganizationID = await connectionOrganizationID() else {
            return tokenOrganizationID
        }
        guard let tokenOrganizationID,
              tokenOrganizationID.caseInsensitiveCompare(connectionOrganizationID) == .orderedSame
        else { throw ClaudeOAuthAccountMismatch() }
        return connectionOrganizationID
    }

    /// The claude.ai organization this connection is bound to, if any.
    private func connectionOrganizationID() async -> String? {
        let accounts = AccountRegistry.accounts(for: .claude)
        let account = accountStorageID.flatMap { id in accounts.first { $0.id == id } }
            ?? accounts.first { $0.connectionKind == .legacyPrimary }
        // Returned verbatim: it becomes the reading's quotaScopeID, which is
        // compared exactly against the account's workspaceID.
        if let bound = account?.workspaceID, (try? Self.validatedEnterpriseOrganizationID(bound)) != nil {
            return bound
        }
        guard await coordinator.state == .authenticated,
              let orgId = try? await coordinator.requestContext().orgId,
              (try? Self.validatedEnterpriseOrganizationID(orgId)) != nil
        else { return nil }
        return orgId
    }

    /// The plan claude.ai reports for this web organization. Optional: a failure
    /// leaves the plan unreported rather than blocking usage.
    private func webPlanLabel(for context: ClaudeRequestContext) async -> ClaudeUsage.PlanLabel? {
        if let cached = webPlanCache, cached.organizationID == context.orgId,
           Date.now.timeIntervalSince(cached.fetchedAt) < 3600 {
            return cached.plan
        }
        // /api/account carries each membership's rate_limit_tier and billing_type;
        // the organizations list is a fallback for sessions where it doesn't.
        var reachedServer = false
        var plan: ClaudePlan?
        for path in ["/api/account", "/api/organizations"] where plan == nil {
            let request = makeRequest(path: path, cookies: context.cookies)
            guard let (data, response) = try? await session.data(for: request) else {
                logger.info("[ClaudeClient] plan lookup \(path, privacy: .public) → network error")
                continue
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200 else {
                logger.info("[ClaudeClient] plan lookup \(path, privacy: .public) → HTTP \(status)")
                continue
            }
            reachedServer = true
            plan = path == "/api/account"
                ? ClaudePlan.fromWebAccountResponse(data, organizationID: context.orgId)
                : ClaudePlan.fromWebOrganizations(data, organizationID: context.orgId)
        }
        guard reachedServer else {
            // A failed lookup (rate limit, network) must not drop a plan claude.ai
            // already reported for this organization.
            if webPlanCache?.organizationID == context.orgId, let cached = webPlanCache?.plan { return cached }
            return lastReportedPlan(for: context.orgId)
        }
        webPlanCache = (context.orgId, plan?.label, .now)
        logger.info("[ClaudeClient] web plan for organization: \(plan?.rawValue ?? "not reported", privacy: .public)")
        return plan?.label
    }

    /// The plan saved with this connection's last reading of the same organization.
    private func lastReportedPlan(for organizationID: String) -> ClaudeUsage.PlanLabel? {
        let cached = accountStorageID.flatMap { SharedDefaults.loadCachedClaudeUsage(forAccountID: $0) }
            ?? (isScoped ? nil : SharedDefaults.loadCachedClaudeUsage())
        guard let cached, cached.quotaScopeID == organizationID, cached.planLabel != .unknown else { return nil }
        return cached.planLabel
    }

    private func oauthOrganizationID(
        credentials: ClaudeOAuthCredentials
    ) async throws -> String? {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/profile")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("claude-code/2.1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NetworkError.networkUnavailable
        }
        guard (200...299).contains(http.statusCode) else {
            throw NetworkError.httpError(statusCode: http.statusCode)
        }
        return ClaudeAPI.decodeOrganizationID(data)
    }

    // ISO 8601 with fractional seconds, e.g. "2026-03-18T22:00:01.194181+00:00"
    // Stored as a static let so the @Sendable date-decoding closure doesn't
    // capture a locally-allocated (non-Sendable) ISO8601DateFormatter instance.
    private nonisolated(unsafe) static let iso8601Formatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt
    }()

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let str = try container.decode(String.self)
            if let date = ClaudeClient.iso8601Formatter.date(from: str) {
                return date
            }
            let fallback = ISO8601DateFormatter()
            fallback.formatOptions = [.withInternetDateTime]
            guard let date = fallback.date(from: str) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Invalid ISO8601 date: \(str)"
                )
            }
            return date
        }
        return d
    }

    private func makeRequest(path: String, cookies: [HTTPCookie]) -> URLRequest {
        let url = URL(string: "https://claude.ai\(path)")!
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://claude.ai/settings/usage", forHTTPHeaderField: "Referer")
        req.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        req.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("web_claude_ai", forHTTPHeaderField: "anthropic-client-platform")
        req.setValue("1.0.0", forHTTPHeaderField: "anthropic-client-version")
        let scopedCookies = isScoped ? cookies : (HTTPCookieStorage.shared.cookies ?? [])
        if isScoped, let cookieHeader = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"] {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if let deviceId = scopedCookies.first(where: { $0.name == "anthropic-device-id" })?.value {
            req.setValue(deviceId, forHTTPHeaderField: "anthropic-device-id")
        }
        if let anonId = scopedCookies.first(where: { $0.name == "ajs_anonymous_id" })?.value {
            req.setValue(anonId, forHTTPHeaderField: "anthropic-anonymous-id")
        }
        if let sessionId = scopedCookies.first(where: { $0.name == "activitySessionId" })?.value {
            req.setValue(sessionId, forHTTPHeaderField: "x-activity-session-id")
        }
        return req
    }

    private func checkStatus(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw NetworkError.networkUnavailable
        }
        switch http.statusCode {
        case 200...299: break
        case 401, 403:  throw NetworkError.notAuthenticated
        case 429:       throw NetworkError.rateLimited
        default:        throw NetworkError.httpError(statusCode: http.statusCode)
        }
    }

    private func cookie(named name: String) -> String? {
        HTTPCookieStorage.shared.cookies?
            .first { $0.name == name && $0.domain.contains("claude.ai") }?
            .value
    }

    // MARK: - Response → model

    nonisolated static func _decodeUsageForTesting(
        _ data: Data,
        planLabel: ClaudeUsage.PlanLabel? = nil,
        source: ClaudeUsage.Source = .unknown,
        fetchedAt: Date
    ) throws -> ClaudeUsage {
        let raw = try decoder.decode(ClaudeUsageResponse.self, from: data)
        return buildUsage(from: raw, planLabel: planLabel, source: source, fetchedAt: fetchedAt, weeklyBreakdown: weeklyBreakdown(from: data),
                          modelLimit: ClaudeModelLimit.parse(from: data))
    }

    public nonisolated static func _decodeEnterpriseSpendForTesting(
        _ data: Data,
        scopeID: String,
        period: ClaudeEnterprisePeriod,
        fetchedAt: Date
    ) throws -> ScopedClaudeEnterpriseSpend {
        ScopedClaudeEnterpriseSpend(
            report: try JSONDecoder().decode(ClaudeSpendHistory.self, from: data),
            scopeID: scopeID,
            period: period,
            fetchedAt: fetchedAt
        )
    }

    public nonisolated static func _decodeEnterpriseSkillsForTesting(
        _ data: Data,
        scopeID: String,
        period: ClaudeEnterprisePeriod,
        fetchedAt: Date
    ) throws -> ScopedClaudeEnterpriseSkills {
        ScopedClaudeEnterpriseSkills(
            report: try JSONDecoder().decode(ClaudeEnterpriseSkillsResponse.self, from: data),
            scopeID: scopeID,
            period: period,
            fetchedAt: fetchedAt
        )
    }

    private nonisolated static func weeklyBreakdown(from data: Data) -> ClaudeWeeklyBreakdown? {
        // The shared decoder uses explicit API keys; keep it separate from the
        // allowance decoder's convertFromSnakeCase strategy. Invalid optional
        // analytics must not discard a valid allowance reading.
        struct Envelope: Decodable { let seven_day_breakdown: ClaudeWeeklyBreakdown? }
        return (try? JSONDecoder().decode(Envelope.self, from: data))?.seven_day_breakdown
    }

    private nonisolated static func buildUsage(
        from raw: ClaudeUsageResponse,
        planLabel: ClaudeUsage.PlanLabel?,
        source: ClaudeUsage.Source,
        fetchedAt: Date = .now,
        weeklyBreakdown: ClaudeWeeklyBreakdown? = nil,
        modelLimit: ClaudeModelLimit? = nil
    ) -> ClaudeUsage {
        let sevenDay = raw.preferredSevenDayWindow
        let hasNormalWindow = raw.fiveHour?.utilization != nil || sevenDay?.utilization != nil
        let spendLimit = Self.spendLimit(from: raw.extraUsage, source: source, planLabel: planLabel, hasNormalWindow: hasNormalWindow)
        let extra: ClaudeUsage.ExtraUsage? = spendLimit == nil ? Self.extraUsage(from: raw.extraUsage) : nil
        let bonusUsage: ClaudeUsage.BonusUsage? = spendLimit == nil
            ? Self.bonusUsage(from: raw.extraUsage, source: source)
            : nil
        let usageCredits = spendLimit == nil
            ? Self.usageCredits(from: raw.spend, fallback: bonusUsage, extraUsage: raw.extraUsage)
            : nil
        return ClaudeUsage(
            fiveHourUtilization: raw.fiveHour?.utilization,
            fiveHourResetsAt: raw.fiveHour?.resetsAt,
            sevenDayUtilization: sevenDay?.utilization,
            sevenDayResetsAt: sevenDay?.resetsAt,
            extraUsage: extra,
            bonusUsage: bonusUsage,
            usageCredits: usageCredits,
            spendLimit: spendLimit,
            planLabel: planLabel,
            source: source,
            fetchedAt: fetchedAt,
            weeklyBreakdown: weeklyBreakdown,
            // A model limit lives inside the weekly window; without one there is no ring to place it on.
            modelLimit: sevenDay?.utilization == nil ? nil : modelLimit
        )
    }

    private static func bonusUsage(
        from raw: ClaudeUsageResponse.ExtraUsageBucket?,
        source: ClaudeUsage.Source
    ) -> ClaudeUsage.BonusUsage? {
        guard let raw,
              let usedCredits = raw.usedCredits
        else { return nil }

        let divisor = source == .web && raw.currency != nil ? 100.0 : 1.0
        let spent = usedCredits / divisor
        let limit = raw.monthlyLimit.map { $0 / divisor }
        let utilization = raw.utilization ?? limit.map { $0 > 0 ? (spent / $0) * 100 : 0 }

        return ClaudeUsage.BonusUsage(
            spent: spent,
            monthlyLimit: limit,
            utilization: utilization,
            currencyCode: raw.currency
        )
    }

    private static func usageCredits(
        from spend: ClaudeUsageResponse.SpendBucket?,
        fallback: ClaudeUsage.BonusUsage?,
        extraUsage: ClaudeUsageResponse.ExtraUsageBucket?
    ) -> ClaudeUsage.UsageCredits? {
        if let spend, let used = spend.used {
            return ClaudeUsage.UsageCredits(
                spent: used.amount,
                monthlyLimit: spend.limit?.amount,
                utilization: spend.limit == nil ? nil : spend.percent,
                currencyCode: used.currency,
                severity: .init(serverValue: spend.severity),
                isEnabled: spend.enabled ?? extraUsage?.isEnabled ?? true,
                limitReached: extraUsage?.spendLimitReached ?? false
            )
        }

        guard let fallback else { return nil }
        return ClaudeUsage.UsageCredits(
            spent: fallback.spent,
            monthlyLimit: fallback.monthlyLimit,
            utilization: fallback.utilization,
            currencyCode: fallback.currencyCode,
            isEnabled: extraUsage?.isEnabled ?? true,
            limitReached: extraUsage?.spendLimitReached
                ?? ((fallback.utilization ?? 0) >= 100)
        )
    }

    private static func extraUsage(from raw: ClaudeUsageResponse.ExtraUsageBucket?) -> ClaudeUsage.ExtraUsage? {
        guard let raw,
              let monthlyLimit = raw.monthlyLimit,
              let usedCredits = raw.usedCredits
        else { return nil }
        let utilization = raw.utilization ?? (monthlyLimit > 0 ? (usedCredits / Double(monthlyLimit)) * 100 : 0)
        return ClaudeUsage.ExtraUsage(
            isEnabled: raw.isEnabled ?? false,
            monthlyLimit: Int(monthlyLimit.rounded()),
            usedCredits: usedCredits,
            utilization: utilization
        )
    }

    private static func spendLimit(
        from raw: ClaudeUsageResponse.ExtraUsageBucket?,
        source: ClaudeUsage.Source,
        planLabel: ClaudeUsage.PlanLabel?,
        hasNormalWindow: Bool
    ) -> ClaudeUsage.SpendLimit? {
        guard let raw,
              let monthlyLimit = raw.monthlyLimit,
              let usedCredits = raw.usedCredits
        else { return nil }
        guard planLabel == .enterprise || !hasNormalWindow else { return nil }
        let divisor = source == .web ? 100.0 : 1.0
        let used = usedCredits / divisor
        let limit = monthlyLimit / divisor
        let utilization = raw.utilization ?? (limit > 0 ? (used / limit) * 100 : 0)
        return ClaudeUsage.SpendLimit(used: used, limit: limit, utilization: utilization, currencyCode: raw.currency)
    }

    private func recordAttempt(
        source: ClaudeUsage.Source,
        httpStatus: Int?,
        category: ClaudeSourceAttempt.ErrorCategory
    ) {
        // The existing diagnostics ring describes the original connection.
        // Additional accounts have their own visible error state and must not
        // overwrite that ring with another organization's result.
        guard !isScoped else { return }
        SharedDefaults.appendClaudeSourceAttempt(.init(
            source: source,
            httpStatus: httpStatus,
            errorCategory: category
        ))
    }

    private static func isPolicyBlockedResponse(_ data: Data) -> Bool {
        guard let body = String(data: data.prefix(4000), encoding: .utf8)?.lowercased() else {
            return false
        }
        return body.contains("policy")
            || body.contains("disallowed")
            || body.contains("third-party")
            || body.contains("third party")
            || body.contains("not allowed")
            || body.contains("unsupported")
    }

    private static func errorCategory(for error: ClaudeOAuthCredentialsError) -> ClaudeSourceAttempt.ErrorCategory {
        switch error {
        case .notFound:
            .missingCredentials
        case .expired:
            .expiredCredentials
        case .missingScope:
            .missingScope
        case .decodeFailed, .missingOAuth, .missingAccessToken:
            .malformedCredentials
        }
    }

    private static func errorCategory(for error: NetworkError) -> ClaudeSourceAttempt.ErrorCategory {
        switch error {
        case .notAuthenticated, .tokenExpired, .refreshFailed:
            .authFailed
        case .rateLimited:
            .rateLimited
        case .decodingError:
            .invalidResponse
        case .networkUnavailable:
            .network
        case .httpError(let statusCode):
            (500...599).contains(statusCode) ? .serverError : .invalidResponse
        case .unknownEndpoint, .accountIdentityMismatch, .requestFailed:
            .invalidResponse
        }
    }
}

// MARK: - Raw response shape

/// Mirrors the confirmed JSON structure of GET /api/organizations/{org}/usage.
/// All top-level fields are optional so new or removed fields don't break decoding.
private struct ClaudeUsageResponse: Decodable {
    let fiveHour:  WindowBucket?
    let sevenDay:  WindowBucket?
    let extraUsage: ExtraUsageBucket?
    let spend: SpendBucket?

    /// Nullable per-model buckets. Some Team/Max responses omit `seven_day`
    /// but still expose a model-specific weekly window we can display.
    let sevenDayOauthApps: WindowBucket?
    let sevenDayOpus:      WindowBucket?
    let sevenDaySonnet:    WindowBucket?
    let sevenDayCowork:    WindowBucket?

    var preferredSevenDayWindow: WindowBucket? {
        [
            sevenDay,
            sevenDayOauthApps,
            sevenDaySonnet,
            sevenDayOpus,
            sevenDayCowork
        ].compactMap { $0 }.first { $0.utilization != nil }
    }

    struct WindowBucket: Decodable {
        let utilization: Double?
        let resetsAt: Date?
    }

    struct ExtraUsageBucket: Decodable {
        let isEnabled: Bool?
        let monthlyLimit: Double?
        let usedCredits: Double?
        let utilization: Double?
        let currency: String?
        let spendLimitReached: Bool?
    }

    struct SpendBucket: Decodable {
        let used: Money?
        let limit: Money?
        let percent: Double?
        let severity: String?
        let enabled: Bool?
    }

    struct Money: Decodable {
        let amountMinor: Double
        let currency: String?
        let exponent: Int

        var amount: Double {
            amountMinor / pow(10, Double(exponent))
        }
    }
}

private typealias ClaudeOAuthUsageResponse = ClaudeUsageResponse

private enum ClaudeOAuthFetchError: Error {
    case unauthorized(status: Int, policyBlocked: Bool)
    case rateLimited
    case invalidResponse(status: Int?)
    case serverError(Int)
    case networkError(Error)
}

private enum ClaudeEnterpriseDetailValidationError: Error {
    case invalidOrganizationID
}

private extension NetworkError {
    var httpStatus: Int? {
        switch self {
        case .notAuthenticated:
            401
        case .rateLimited:
            429
        case .httpError(let statusCode):
            statusCode
        default:
            nil
        }
    }
}

/// Claude Code's OAuth sign-in belongs to a different organization than the
/// connection being refreshed, so its usage must not be shown for it.
struct ClaudeOAuthAccountMismatch: Error {}

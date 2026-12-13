import Foundation
import WebKit
import AppKit
import os

// MARK: - Probe types

public enum CodexProbeResult: Sendable {
    case found(sessionToken: String)
    case notFound
}

public enum CodexAuthSource: String, Codable, Sendable, Equatable {
    case codexOAuth
    case webSession
    case unknown
}

public struct CodexWebSessionResult: Sendable, Equatable {
    public let sessionToken: String
    public let accessToken: String
    public let expiresAt: Date?
    /// Present only for an explicit reconnect staged in an ephemeral browser.
    public let cookiesToCommit: [HTTPCookie]?

    public init(sessionToken: String, accessToken: String, expiresAt: Date?, cookiesToCommit: [HTTPCookie]? = nil) {
        self.sessionToken = sessionToken
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.cookiesToCommit = cookiesToCommit
    }
}

public struct CodexAccessContext: Sendable, Equatable {
    public let accessToken: String
    public let accountID: String?
    public let source: CodexAuthSource

    public init(accessToken: String, accountID: String?, source: CodexAuthSource) {
        self.accessToken = accessToken
        self.accountID = accountID
        self.source = source
    }
}

/// An access token read from chatgpt.com/api/auth/session, plus the session
/// cookie the server re-issued with it, when it sent one.
public struct CodexSessionRefresh: Sendable, Equatable {
    public let token: String
    public let expiresAt: Date?
    /// ChatGPT renews its session cookie on session reads. Keep this value, not
    /// the one sent, or the saved session can stop working after a relaunch.
    public let renewedSessionToken: String?

    public init(token: String, expiresAt: Date?, renewedSessionToken: String? = nil) {
        self.token = token
        self.expiresAt = expiresAt
        self.renewedSessionToken = renewedSessionToken
    }
}

// MARK: - CodexAuthCoordinator

public actor CodexAuthCoordinator {

    private static let signedOutKey    = "codex.signedOutByUser"
    private static let freshInstallKey = "app.installedAt.v2"
    static let loginURL = URL(string: "https://chatgpt.com/auth/login")!

    public private(set) var state: AuthState = .unknown
    private var continuations: [UUID: AsyncStream<AuthState>.Continuation] = [:]

    // JWT cache — owned entirely by the coordinator
    private var cachedAccessToken: String?
    private var tokenExpiresAt: Date?
    private var accountID: String?
    private var authSource: CodexAuthSource?
    private var oauthDisabledForSession = false
    private var contextGeneration = 0
    /// When ChatGPT last answered a session read for the saved cookie.
    private var lastSessionRenewal: Date?
    /// A running app keeps its access token for a long time. Renew the saved
    /// session cookie at least this often so a relaunch can still use it.
    static let sessionRenewalInterval: TimeInterval = 12 * 60 * 60

    /// A failed restoration is not proof that the saved browser session expired.
    public private(set) var restorationFailure: NetworkError?
    public var hasRetryableRestoration: Bool {
        state == .unauthenticated && restorationFailure.map { !$0.needsReconnect } == true
    }
    private var restorationInFlight = false
    private var restorationRetryCount = 0
    private var nextRestorationAttempt = Date.distantPast
    private let now: @Sendable () -> Date

    private let logger = Logger(subsystem: "ai.quota", category: "codex-coord")

    /// Stable app-owned account identifier. A scoped coordinator uses an
    /// independent persistent WebKit data store and credential snapshot.
    public let accountStorageID: UUID?

    public typealias SessionProbe = @Sendable () async -> CodexProbeResult
    public typealias HeadlessSessionReviver = @Sendable () async -> CodexWebSessionResult?
    public typealias AccessTokenRefresher = @Sendable (_ sessionToken: String) async throws -> (token: String, expiresAt: Date?)
    public typealias SessionRefresher = @Sendable (_ sessionToken: String) async throws -> CodexSessionRefresh
    public typealias OAuthCredentialsLoader = @Sendable () throws -> CodexOAuthCredentials
    public typealias InteractiveSessionProvider = @Sendable (_ expectedAccountID: String?) async throws -> CodexWebSessionResult
    public typealias SessionCommitter = @Sendable (_ cookies: [HTTPCookie], _ isCurrent: @escaping @Sendable () -> Bool) async throws -> Void
    public typealias StagedSessionVerifier = @Sendable (_ session: CodexWebSessionResult) async throws -> CodexWebSessionResult
    private let probe: SessionProbe
    private let headlessSessionReviver: HeadlessSessionReviver
    private let tokenRefresher: SessionRefresher
    private let sessionTokenLoader: @Sendable () -> String?
    private let oauthCredentialsLoader: OAuthCredentialsLoader
    private let expectedAccountID: @Sendable () -> String?
    private let contextWriter: @Sendable (SharedCodexAuthContext) -> Void
    private let interactiveSessionProvider: InteractiveSessionProvider?
    private let sessionCommitter: SessionCommitter
    private let stagedSessionVerifier: StagedSessionVerifier
    private let sessionClearer: (@Sendable () async -> Void)?
    private let commitValidity = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    private var pendingCookieCommit: Task<Void, Error>?
    private var pendingCookieCommitID: UUID?

    public init(
        accountStorageID: UUID? = nil,
        probe: SessionProbe? = nil,
        headlessSessionReviver: HeadlessSessionReviver? = nil,
        tokenRefresher: AccessTokenRefresher? = nil,
        sessionRefresher: SessionRefresher? = nil,
        sessionTokenLoader: (@Sendable () -> String?)? = nil,
        oauthCredentialsLoader: OAuthCredentialsLoader? = nil,
        expectedAccountID: (@Sendable () -> String?)? = nil,
        contextWriter: (@Sendable (SharedCodexAuthContext) -> Void)? = nil,
        interactiveSessionProvider: InteractiveSessionProvider? = nil,
        sessionCommitter: SessionCommitter? = nil,
        stagedSessionVerifier: StagedSessionVerifier? = nil,
        sessionClearer: (@Sendable () async -> Void)? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.now = now
        self.accountStorageID = accountStorageID
        self.interactiveSessionProvider = interactiveSessionProvider
        self.stagedSessionVerifier = stagedSessionVerifier ?? { try await Self.verifyStagedSession($0) }
        self.sessionClearer = sessionClearer
        self.sessionCommitter = sessionCommitter ?? { cookies, isCurrent in
            try await Self.commitStagedCookies(cookies, for: accountStorageID, isCurrent: isCurrent)
        }
        self.contextWriter = contextWriter ?? { context in
            if let accountStorageID {
                SharedAuthContextStore.saveCodex(context, forAccountID: accountStorageID.uuidString)
            } else {
                SharedAuthContextStore.saveCodex(context)
            }
        }
        self.expectedAccountID = expectedAccountID ?? {
            let accounts = AccountRegistry.accounts(for: .codex)
            if let accountStorageID {
                return accounts.first { $0.id == accountStorageID.uuidString }?.workspaceID
            }
            return accounts.first { $0.connectionKind == .legacyPrimary }?.workspaceID
        }
        self.probe = probe ?? CodexAuthCoordinator.wkProbe(for: accountStorageID)
        self.headlessSessionReviver = headlessSessionReviver ?? CodexAuthCoordinator.headlessWebSessionReviver(for: accountStorageID)
        if let sessionRefresher {
            self.tokenRefresher = sessionRefresher
        } else if let tokenRefresher {
            self.tokenRefresher = { session in
                let refreshed = try await tokenRefresher(session)
                return CodexSessionRefresh(token: refreshed.token, expiresAt: refreshed.expiresAt)
            }
        } else {
            self.tokenRefresher = CodexAuthCoordinator.defaultTokenRefresher
        }
        self.sessionTokenLoader = sessionTokenLoader ?? {
            let key = accountStorageID.map { "sessionToken.\($0.uuidString.lowercased())" } ?? "sessionToken"
            return KeychainStore.load(forKey: key)
        }
        self.oauthCredentialsLoader = oauthCredentialsLoader ?? {
            // Codex CLI credentials are a process-global identity. Reusing them
            // for every connected account would silently collapse all scoped
            // coordinators onto that one identity. A caller may still provide
            // an explicitly account-scoped loader.
            guard accountStorageID == nil else { throw CodexOAuthCredentialsError.notFound }
            return try CodexOAuthCredentialsStore.loadUsable()
        }
    }

    private var signedOutDefaultsKey: String {
        guard let accountStorageID else { return Self.signedOutKey }
        return "\(Self.signedOutKey).\(accountStorageID.uuidString.lowercased())"
    }

    private var sessionTokenKey: String {
        guard let accountStorageID else { return "sessionToken" }
        return "sessionToken.\(accountStorageID.uuidString.lowercased())"
    }

    // MARK: - State stream

    public nonisolated var stateStream: AsyncStream<AuthState> {
        AsyncStream { continuation in
            let id = UUID()
            Task { await self.register(continuation: continuation, id: id) }
            continuation.onTermination = { _ in Task { await self.unregister(id: id) } }
        }
    }

    private func register(continuation: AsyncStream<AuthState>.Continuation, id: UUID) {
        continuations[id] = continuation
        continuation.yield(state)
    }

    private func unregister(id: UUID) { continuations.removeValue(forKey: id) }

    private func transition(to newState: AuthState) {
        state = newState
        if newState == .authenticated || newState == .signedOutByUser {
            restorationFailure = nil
            restorationRetryCount = 0
            nextRestorationAttempt = .distantPast
        }
        logger.info("[CodexCoord] → \(String(describing: newState), privacy: .public)")
        for c in continuations.values { c.yield(newState) }
    }

    // MARK: - Bootstrap

    public func bootstrap() async {
        guard state == .unknown else { return }

        await clearStateIfFreshInstall()

        if UserDefaults.standard.bool(forKey: signedOutDefaultsKey) {
            transition(to: .signedOutByUser)
            return
        }

        transition(to: .restoringSession)
        if restoreFromOAuthCredentials() {
            transition(to: .authenticated)
            return
        }

        let operationGeneration = contextGeneration
        let operationExpected = expectedAccountID()
        defer {
            // Cancellation must not strand a connection in a busy state. Keep
            // it unverified and retryable without adopting any canceled result.
            if Task.isCancelled, state == .restoringSession,
               operationGeneration == contextGeneration, expectedAccountID() == operationExpected {
                restorationFailure = .networkUnavailable
                transition(to: .unauthenticated)
                scheduleRestorationRetryIfNeeded()
            }
        }
        // WebKit may not have restored its cookie jar after app replacement.
        // Renew the app-owned, account-local saved session before relying on it.
        if await restorePersistedSession() {
            transition(to: .authenticated)
            return
        }
        guard state == .restoringSession, operationGeneration == contextGeneration,
              expectedAccountID() == operationExpected, !Task.isCancelled else { return }
        let result = await withProbeTimeout(probe)
        guard state == .restoringSession, operationGeneration == contextGeneration,
              expectedAccountID() == operationExpected, !Task.isCancelled else { return }
        if result == nil { restorationFailure = .networkUnavailable }
        if case .found(let token) = result, await restoreFromSessionToken(token) {
            transition(to: .authenticated)
            return
        }
        // The cookie probe can miss an otherwise usable page session (for
        // example, chunked cookies). Existing scoped accounts need the same
        // page-context recovery as the primary, using only their own store.
        let generation = contextGeneration
        let expected = expectedAccountID()
        if accountStorageID != nil, expected != nil,
           let revived = await headlessSessionReviver(), generation == contextGeneration,
           expectedAccountID() == expected, state == .restoringSession, !Task.isCancelled,
           restoreFromWebSession(revived) {
            transition(to: .authenticated)
            return
        }
        if state == .restoringSession, generation == contextGeneration,
           expectedAccountID() == expected, !Task.isCancelled {
            transition(to: .unauthenticated)
            scheduleRestorationRetryIfNeeded()
        }
    }

    // MARK: - signIn()

    public func signIn() async throws {
        switch state {
        case .unauthenticated, .signedOutByUser: break
        default: throw AuthCoordinatorError.invalidTransition(from: state)
        }
        if restoreFromOAuthCredentials() {
            UserDefaults.standard.removeObject(forKey: signedOutDefaultsKey)
            transition(to: .authenticated)
            return
        }
        try await interactiveSignIn(preserveExistingSession: false)
    }

    /// Explicit reconnect accepts an authenticated-but-unverified connection.
    /// It never signs out first or silently reimports process-wide credentials.
    public func reconnect() async throws {
        switch state {
        case .authenticated, .unauthenticated, .signedOutByUser: break
        default: throw AuthCoordinatorError.invalidTransition(from: state)
        }
        try await interactiveSignIn(preserveExistingSession: true)
    }

    static func acceptsInteractiveSession(_ session: CodexWebSessionResult, expectedAccountID: String?) -> Bool {
        guard let expectedAccountID, !expectedAccountID.isEmpty else { return true }
        return CodexOAuthCredentialsStore.jwtAccountID(session.accessToken) == expectedAccountID
    }

    private func interactiveSignIn(preserveExistingSession: Bool) async throws {
        let previousState = state
        let generation = contextGeneration
        let expected = expectedAccountID()
        transition(to: .signingIn)
        do {
            let result: CodexWebSessionResult
            if let interactiveSessionProvider {
                let candidate = try await interactiveSessionProvider(expected)
                guard generation == contextGeneration, state == .signingIn, expectedAccountID() == expected,
                      Self.acceptsInteractiveSession(candidate, expectedAccountID: expected) else {
                    throw NetworkError.accountIdentityMismatch
                }
                result = candidate.cookiesToCommit == nil ? candidate : try await stagedSessionVerifier(candidate)
            } else {
                let login = try await runLoginWindow(expectedAccountID: expected, preserveExistingSession: preserveExistingSession)
                result = .init(sessionToken: login.sessionToken, accessToken: login.accessToken,
                               expiresAt: login.expiresAt, cookiesToCommit: login.cookiesToCommit)
            }
            guard generation == contextGeneration, state == .signingIn,
                  expectedAccountID() == expected,
                  Self.acceptsInteractiveSession(result, expectedAccountID: expected) else {
                throw NetworkError.accountIdentityMismatch
            }
            if let cookies = result.cookiesToCommit {
                guard (Self.sessionToken(from: cookies) ?? "") == result.sessionToken else {
                    throw NetworkError.accountIdentityMismatch
                }
                let commitID = UUID()
                let validity = commitValidity
                let expectedLoader = expectedAccountID
                let committer = sessionCommitter
                validity.withLock { $0 = commitID }
                let task = Task {
                    try await committer(cookies, {
                        validity.withLock { $0 == commitID } && expectedLoader() == expected
                    })
                }
                pendingCookieCommit = task
                pendingCookieCommitID = commitID
                defer {
                    validity.withLock { if $0 == commitID { $0 = nil } }
                    if pendingCookieCommitID == commitID {
                        pendingCookieCommit = nil
                        pendingCookieCommitID = nil
                    }
                }
                try await task.value
                guard generation == contextGeneration, state == .signingIn,
                      expectedAccountID() == expected else { throw NetworkError.accountIdentityMismatch }
            }
            if !result.sessionToken.isEmpty {
                KeychainStore.save(result.sessionToken, forKey: sessionTokenKey)
            } else if result.cookiesToCommit != nil {
                // The verified browser jar is now authoritative. Do not later
                // refresh using an obsolete credential from the previous jar.
                KeychainStore.delete(forKey: sessionTokenKey)
            }
            cachedAccessToken = result.accessToken
            tokenExpiresAt = result.expiresAt ?? Date.now.addingTimeInterval(86400)
            accountID = CodexOAuthCredentialsStore.jwtAccountID(result.accessToken)
            authSource = .webSession
            lastSessionRenewal = now()
            if preserveExistingSession { oauthDisabledForSession = true }
            persistSharedAuthContext(sessionToken: result.sessionToken)
            UserDefaults.standard.removeObject(forKey: signedOutDefaultsKey)
            transition(to: .authenticated)
        } catch {
            if generation == contextGeneration, state == .signingIn {
                transition(to: previousState)
            }
            throw error
        }
    }

    /// Best-effort recovery for already-enrolled installs that lose app-side
    /// Codex state after an app replacement. This mirrors the non-UI sign-in
    /// sources, including a headless WebKit page-context session fetch.
    @discardableResult
    public func restoreWithoutPromptIfPossible(allowSignedOutByUser: Bool = false) async -> Bool {
        logger.notice("[CodexRecovery] requested state=\(String(describing: self.state), privacy: .public) allowSignedOutByUser=\(allowSignedOutByUser)")
        switch state {
        case .authenticated:
            logger.notice("[CodexRecovery] already authenticated")
            return true
        case .unauthenticated:
            break
        case .signedOutByUser where allowSignedOutByUser:
            break
        default:
            logger.notice("[CodexRecovery] skipped unsupported state=\(String(describing: self.state), privacy: .public)")
            return false
        }

        guard !Task.isCancelled, !restorationInFlight,
              !hasRetryableRestoration || now() >= nextRestorationAttempt else { return false }
        let isRetry = hasRetryableRestoration
        // Reserve the next slot before suspending so cancellation cannot turn
        // repeated refresh taps into unbounded restoration attempts.
        if isRetry { scheduleRestorationRetryIfNeeded() }
        restorationInFlight = true
        defer { restorationInFlight = false }

        logger.notice("[CodexRecovery] trying Codex OAuth file")
        if restoreFromOAuthCredentialsForRecovery() {
            UserDefaults.standard.removeObject(forKey: signedOutDefaultsKey)
            transition(to: .authenticated)
            return true
        }

        logger.notice("[CodexRecovery] trying WebKit session probe")
        let operationGeneration = contextGeneration
        let operationExpected = expectedAccountID()
        let operationState = state
        if await restorePersistedSession() {
            transition(to: .authenticated)
            return true
        }
        guard operationGeneration == contextGeneration, state == operationState,
              expectedAccountID() == operationExpected, !Task.isCancelled else { return false }
        let probeResult = await withProbeTimeout(probe)
        guard operationGeneration == contextGeneration, state == operationState,
              expectedAccountID() == operationExpected, !Task.isCancelled else { return false }
        if probeResult == nil { restorationFailure = .networkUnavailable }
        if case .found(let token) = probeResult {
            if await restoreFromSessionToken(token) {
                logger.notice("[CodexRecovery] WebKit probe restored session")
                UserDefaults.standard.removeObject(forKey: signedOutDefaultsKey)
                transition(to: .authenticated)
                return true
            }
            logger.notice("[CodexRecovery] WebKit probe token refresh failed")
        }

        switch probeResult {
        case .notFound:
            logger.notice("[CodexRecovery] WebKit probe did not find a Codex session")
        case .none:
            logger.notice("[CodexRecovery] WebKit probe timed out")
        case .found:
            break
        }

        logger.notice("[CodexRecovery] trying headless WebKit session revival")
        let generation = contextGeneration
        let expected = expectedAccountID()
        if let headlessResult = await headlessSessionReviver(), generation == contextGeneration,
           state == operationState, expectedAccountID() == expected, !Task.isCancelled,
           restoreFromWebSession(headlessResult) {
            logger.notice("[CodexRecovery] headless WebKit revival found sessionToken=\(!headlessResult.sessionToken.isEmpty, privacy: .public)")
            UserDefaults.standard.removeObject(forKey: signedOutDefaultsKey)
            transition(to: .authenticated)
            return true
        }

        logger.notice("[CodexRecovery] headless WebKit revival did not find a Codex session")
        guard generation == contextGeneration, state == operationState,
              expectedAccountID() == expected, !Task.isCancelled else { return false }
        if !isRetry { scheduleRestorationRetryIfNeeded() }
        return false
    }

    /// Only retries an indeterminate restoration, with a single in-flight attempt
    /// and 30s/60s/120s/240s/300s capped backoff. Never overrides explicit sign-out.
    public func retryTransientRestorationIfNeeded() async -> Bool {
        guard hasRetryableRestoration else { return state == .authenticated }
        return await restoreWithoutPromptIfPossible()
    }

    private func scheduleRestorationRetryIfNeeded() {
        guard hasRetryableRestoration else { return }
        nextRestorationAttempt = now().addingTimeInterval(min(300, 30 * pow(2, Double(min(restorationRetryCount, 4)))))
        restorationRetryCount = min(restorationRetryCount + 1, 4)
    }

    // MARK: - signOut()

    public func signOut() async throws {
        if state == .signingIn {
            commitValidity.withLock { $0 = nil }
            if let pendingCookieCommit { _ = try? await pendingCookieCommit.value }
        }
        switch state {
        case .unauthenticated where hasRetryableRestoration || restorationInFlight:
            break
        case .unauthenticated, .signedOutByUser:
            return
        case .authenticated, .signingIn:
            break
        default:
            throw AuthCoordinatorError.invalidTransition(from: state)
        }

        transition(to: .signingOut)
        UserDefaults.standard.set(true, forKey: signedOutDefaultsKey)
        clearTokenCache()
        KeychainStore.delete(forKey: sessionTokenKey)
        clearPersistedSharedAuthContext()
        await clearWKCookies()
        clearURLSessionCookies()
        await verifyWKCookiesEmpty()
        transition(to: .signedOutByUser)
    }

    // MARK: - revalidateSessionAfterAuthFailure()

    @discardableResult
    public func revalidateSessionAfterAuthFailure() async -> Bool {
        guard state == .authenticated else { return false }
        restorationFailure = nil

        if restoreFromOAuthCredentials() {
            return true
        }

        let generation = contextGeneration
        let expected = expectedAccountID()
        if await restorePersistedSession() { return true }
        guard generation == contextGeneration, state == .authenticated,
              expectedAccountID() == expected, !Task.isCancelled else { return false }
        let result = await withProbeTimeout(probe)

        // Re-check: another transition may have run while probe was in flight.
        guard generation == contextGeneration, state == .authenticated, expectedAccountID() == expected,
              !Task.isCancelled else { return false }
        if result == nil { restorationFailure = .networkUnavailable }

        if case .found(let token) = result, await restoreFromSessionToken(token) { return true }
        guard generation == contextGeneration, state == .authenticated, !Task.isCancelled else { return false }
        if await refreshFromAccountBrowser() != nil { return true }
        guard generation == contextGeneration, state == .authenticated,
              expectedAccountID() == expected, !Task.isCancelled else { return false }
        // Preserve the verified identity when restoration has no auth verdict.
        // The caller presents a retryable error and does not publish fresh usage.
        if let restorationFailure, !restorationFailure.needsReconnect { return false }
        // A failed or incomplete probe is not permission to erase the saved
        // session. Explicit sign-out/reset own destructive credential cleanup.
        clearTokenCache()
        transition(to: .unauthenticated)
        return false
    }

    // MARK: - reset()

    public func reset() async {
        // Invalidate and await a staged commit/rollback before destructive reset
        // so a late browser write cannot repopulate a deliberately reset store.
        commitValidity.withLock { $0 = nil }
        if let pendingCookieCommit { _ = try? await pendingCookieCommit.value }
        let deadline = Date.now.addingTimeInterval(30)
        while (state == .signingIn || state == .signingOut || state == .resetting),
              Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard state == .authenticated || state == .unauthenticated || state == .signedOutByUser else {
            logger.warning("[CodexCoord] reset: timed out waiting for in-flight transition to settle; forcing signedOutByUser")
            UserDefaults.standard.set(true, forKey: signedOutDefaultsKey)
            clearTokenCache()
            KeychainStore.delete(forKey: sessionTokenKey)
            clearPersistedSharedAuthContext()
            transition(to: .signedOutByUser)
            return
        }

        transition(to: .resetting)
        UserDefaults.standard.set(true, forKey: signedOutDefaultsKey)
        clearTokenCache()
        KeychainStore.delete(forKey: sessionTokenKey)
        clearPersistedSharedAuthContext()
        await clearWKCookies()
        clearURLSessionCookies()
        let verified = await verifyWKCookiesEmpty()
        if !verified { logger.warning("[CodexCoord] reset: WebKit teardown could not be fully verified") }
        transition(to: .signedOutByUser)
    }

    // MARK: - accessToken() (for OpenAIClient)

    public func accessToken() async throws -> String {
        let context = try await accessContext()
        return context.accessToken
    }

    public func accessContext() async throws -> CodexAccessContext {
        guard state == .authenticated else { throw NetworkError.notAuthenticated }

        if restoreFromOAuthCredentials() {
            guard let token = cachedAccessToken else { throw NetworkError.notAuthenticated }
            return CodexAccessContext(accessToken: token, accountID: accountID, source: .codexOAuth)
        }

        if let token = cachedAccessToken, let exp = tokenExpiresAt, exp.addingTimeInterval(-60) > .now,
           matchesExpectedAccount(accountID) {
            if let renewed = await renewSavedSessionIfDue() {
                return CodexAccessContext(accessToken: renewed, accountID: accountID, source: .webSession)
            }
            return CodexAccessContext(accessToken: token, accountID: accountID, source: authSource ?? .webSession)
        }
        let token = try await refreshAccessToken()
        return CodexAccessContext(accessToken: token, accountID: accountID, source: .webSession)
    }

    public func disableOAuthForSession() {
        oauthDisabledForSession = true
        if authSource == .codexOAuth {
            clearTokenCache()
        }
    }

    // MARK: - Private

    private func matchesExpectedAccount(_ candidate: String?) -> Bool {
        guard let expected = expectedAccountID(), !expected.isEmpty else { return true }
        return candidate == expected
    }

    private func clearTokenCache() {
        contextGeneration += 1
        commitValidity.withLock { $0 = nil }
        cachedAccessToken = nil
        tokenExpiresAt = nil
        accountID = nil
        authSource = nil
        lastSessionRenewal = nil
    }

    private func restoreFromOAuthCredentials() -> Bool {
        guard !oauthDisabledForSession else { return false }
        guard let credentials = try? oauthCredentialsLoader(),
              matchesExpectedAccount(credentials.accountID) else { return false }
        cachedAccessToken = credentials.accessToken
        tokenExpiresAt = credentials.expiresAt ?? Date.now.addingTimeInterval(3600)
        accountID = credentials.accountID
        authSource = .codexOAuth
        persistSharedAuthContext(sessionToken: "")
        return true
    }

    private func restoreFromOAuthCredentialsForRecovery() -> Bool {
        guard !oauthDisabledForSession else {
            logger.notice("[CodexRecovery] Codex OAuth file failed reason=disabledForSession")
            return false
        }
        do {
            let credentials = try oauthCredentialsLoader()
            guard matchesExpectedAccount(credentials.accountID) else {
                logger.notice("[CodexRecovery] OAuth candidate belongs to another workspace; preserving this account")
                return false
            }
            cachedAccessToken = credentials.accessToken
            tokenExpiresAt = credentials.expiresAt ?? Date.now.addingTimeInterval(3600)
            accountID = credentials.accountID
            authSource = .codexOAuth
            persistSharedAuthContext(sessionToken: "")
            logger.notice("[CodexRecovery] Codex OAuth file usable")
            return true
        } catch {
            logger.notice("[CodexRecovery] Codex OAuth file failed reason=\(Self.recoveryErrorDescription(error), privacy: .public)")
            return false
        }
    }

    private static func recoveryErrorDescription(_ error: Error) -> String {
        switch error {
        case CodexOAuthCredentialsError.notFound:
            return "notFound"
        case CodexOAuthCredentialsError.decodeFailed:
            return "decodeFailed"
        case CodexOAuthCredentialsError.missingTokens:
            return "missingTokens"
        case CodexOAuthCredentialsError.missingAccessToken:
            return "missingAccessToken"
        case CodexOAuthCredentialsError.expired:
            return "expired"
        default:
            return String(describing: error)
        }
    }

    private func restorePersistedSession() async -> Bool {
        guard let token = sessionTokenLoader(), !token.isEmpty else { return false }
        return await restoreFromSessionToken(token)
    }

    private func restoreFromSessionToken(_ sessionToken: String) async -> Bool {
        guard !sessionToken.isEmpty else { return false }

        let generation = contextGeneration
        let expected = expectedAccountID()
        let operationState = state
        do {
            let refreshed = try await tokenRefresher(sessionToken)
            guard generation == contextGeneration, state == operationState, expectedAccountID() == expected,
                  !Task.isCancelled else { return false }
            guard matchesExpectedAccount(CodexOAuthCredentialsStore.jwtAccountID(refreshed.token)) else {
                restorationFailure = .accountIdentityMismatch
                return false
            }
            let savedSession = adoptRenewedSession(refreshed, sent: sessionToken)
            cachedAccessToken = refreshed.token
            tokenExpiresAt = refreshed.expiresAt ?? Date.now.addingTimeInterval(86400)
            accountID = CodexOAuthCredentialsStore.jwtAccountID(refreshed.token)
            authSource = .webSession
            persistSharedAuthContext(sessionToken: savedSession)
            restorationFailure = nil
            return true
        } catch {
            guard generation == contextGeneration, state == operationState, expectedAccountID() == expected,
                  !Task.isCancelled else { return false }
            // A canceled transport can throw even when its caller is not canceled.
            // It has no authentication verdict, just like a timeout.
            restorationFailure = (error as? NetworkError) ?? .networkUnavailable
            // Preserve any existing context on transient restoration failure.
            return false
        }
    }

    @discardableResult
    private func restoreFromWebSession(_ result: CodexWebSessionResult) -> Bool {
        guard matchesExpectedAccount(CodexOAuthCredentialsStore.jwtAccountID(result.accessToken)) else {
            restorationFailure = .accountIdentityMismatch
            logger.notice("[CodexRecovery] Web candidate belongs to another workspace; preserving this account")
            return false
        }
        if !result.sessionToken.isEmpty {
            KeychainStore.save(result.sessionToken, forKey: sessionTokenKey)
        }
        cachedAccessToken = result.accessToken
        tokenExpiresAt = result.expiresAt ?? Date.now.addingTimeInterval(86400)
        accountID = CodexOAuthCredentialsStore.jwtAccountID(result.accessToken)
        authSource = .webSession
        lastSessionRenewal = now()
        persistSharedAuthContext(sessionToken: result.sessionToken)
        restorationFailure = nil
        return true
    }

    private func persistSharedAuthContext(sessionToken: String? = nil) {
        let effectiveSessionToken = sessionToken ?? KeychainStore.load(forKey: sessionTokenKey) ?? ""
        let context = SharedCodexAuthContext(
            sessionToken: effectiveSessionToken,
            accessToken: cachedAccessToken,
            accessTokenExpiresAt: tokenExpiresAt,
            accountID: accountID
        )
        contextWriter(context)
    }

    private func clearPersistedSharedAuthContext() {
        if let accountStorageID {
            SharedAuthContextStore.clearCodex(forAccountID: accountStorageID.uuidString)
        } else {
            SharedAuthContextStore.clearCodex()
        }
    }

    private func clearURLSessionCookies() {
        // Scoped coordinators never copy their browser cookies into the process
        // global jar, so signing one account out must leave that jar untouched.
        guard accountStorageID == nil else { return }
        for cookie in HTTPCookieStorage.shared.cookies ?? []
            where cookie.domain.contains("chatgpt.com") || cookie.domain.contains("openai.com") {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    private func clearWKCookies() async {
        if let sessionClearer { await sessionClearer(); return }
        let accountStorageID = self.accountStorageID
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                let dataStore = Self.websiteDataStore(for: accountStorageID)
                dataStore.httpCookieStore.getAllCookies { cookies in
                    let relevant = cookies.filter { $0.domain.contains("chatgpt.com") || $0.domain.contains("openai.com") }
                    guard !relevant.isEmpty else { cont.resume(); return }
                    let g = DispatchGroup()
                    for c in relevant { g.enter(); dataStore.httpCookieStore.delete(c) { g.leave() } }
                    g.notify(queue: .main) { cont.resume() }
                }
            }
        }
    }

    @discardableResult
    private func verifyWKCookiesEmpty() async -> Bool {
        if sessionClearer != nil { return true }
        let accountStorageID = self.accountStorageID
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            Task { @MainActor in
                Self.websiteDataStore(for: accountStorageID).httpCookieStore.getAllCookies { cookies in
                    let remaining = cookies.filter { $0.domain.contains("chatgpt.com") || $0.domain.contains("openai.com") }
                    cont.resume(returning: remaining.isEmpty)
                }
            }
        }
    }

    @discardableResult
    private func refreshAccessToken() async throws -> String {
        guard let sessionToken = KeychainStore.load(forKey: sessionTokenKey), !sessionToken.isEmpty else {
            if let refreshed = await refreshFromAccountBrowser() { return refreshed }
            throw NetworkError.notAuthenticated
        }
        let generation = contextGeneration
        let expected = expectedAccountID()
        let session = try await tokenRefresher(sessionToken)
        guard generation == contextGeneration, state == .authenticated, expectedAccountID() == expected,
              !Task.isCancelled, matchesExpectedAccount(CodexOAuthCredentialsStore.jwtAccountID(session.token)) else {
            throw NetworkError.accountIdentityMismatch
        }
        let savedSession = adoptRenewedSession(session, sent: sessionToken)
        cachedAccessToken = session.token
        tokenExpiresAt = session.expiresAt ?? Date.now.addingTimeInterval(86400)
        accountID = CodexOAuthCredentialsStore.jwtAccountID(session.token)
        authSource = .webSession
        persistSharedAuthContext(sessionToken: savedSession)
        return session.token
    }

    /// Saves the session cookie ChatGPT re-issued, or the one sent when it
    /// re-issued none. Returns the value now saved.
    private func adoptRenewedSession(_ refresh: CodexSessionRefresh, sent sessionToken: String) -> String {
        let saved: String
        lastSessionRenewal = now()
        if let renewed = refresh.renewedSessionToken, !renewed.isEmpty {
            saved = renewed
            if renewed != sessionToken {
                logger.notice("[CodexRefresh] saved the renewed ChatGPT session cookie")
            }
        } else {
            saved = sessionToken
        }
        KeychainStore.save(saved, forKey: sessionTokenKey)
        return saved
    }

    /// While the app runs it reuses its access token for days, so it never asks
    /// ChatGPT for a renewed session cookie. Ask now and then, so the saved one
    /// still works after a relaunch. Failure keeps the current access token.
    private func renewSavedSessionIfDue() async -> String? {
        guard authSource == .webSession else { return nil }
        if let lastSessionRenewal, now().timeIntervalSince(lastSessionRenewal) < Self.sessionRenewalInterval {
            return nil
        }
        // One attempt per interval, whatever the outcome.
        lastSessionRenewal = now()
        guard let saved = KeychainStore.load(forKey: sessionTokenKey), !saved.isEmpty else { return nil }
        return try? await refreshAccessToken()
    }

    /// The account-local browser jar can remain valid when a provider changes
    /// its cookie names. Renew from that jar without importing another account.
    private func refreshFromAccountBrowser() async -> String? {
        let generation = contextGeneration
        let expected = expectedAccountID()
        let currentUser = cachedAccessToken.flatMap(CodexOAuthCredentialsStore.jwtUserID)
        guard state == .authenticated, let revived = await headlessSessionReviver(),
              generation == contextGeneration, state == .authenticated,
              expectedAccountID() == expected, !Task.isCancelled,
              Self.acceptsInteractiveSession(revived, expectedAccountID: expected),
              CodexOAuthCredentialsStore.jwtUserID(revived.accessToken) == currentUser,
              restoreFromWebSession(revived) else { return nil }
        return cachedAccessToken
    }

    private static func defaultTokenRefresher(_ sessionToken: String) async throws -> CodexSessionRefresh {
        try await refreshSession(sessionToken, session: .shared)
    }

    static func refreshSessionToken(_ sessionToken: String, session transport: URLSession) async throws -> (token: String, expiresAt: Date?) {
        let refreshed = try await refreshSession(sessionToken, session: transport)
        return (token: refreshed.token, expiresAt: refreshed.expiresAt)
    }

    static func refreshSession(_ sessionToken: String, session transport: URLSession) async throws -> CodexSessionRefresh {
        guard !sessionToken.isEmpty else { throw NetworkError.notAuthenticated }

        var req = URLRequest(url: URL(string: "https://chatgpt.com/api/auth/session")!)
        req.timeoutInterval = 15
        req.httpShouldHandleCookies = false
        req.setValue("https://chatgpt.com", forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
        req.setValue("__Secure-next-auth.session-token=\(sessionToken)", forHTTPHeaderField: "Cookie")

        let (data, response) = try await transport.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw NetworkError.networkUnavailable }
        switch http.statusCode {
        case 200: break
        case 401: throw NetworkError.tokenExpired
        case 429: throw NetworkError.rateLimited
        default: throw NetworkError.httpError(statusCode: http.statusCode)
        }
        guard !data.isEmpty else { throw NetworkError.requestFailed }

        struct SessionResponse: Decodable { let accessToken: String?; let expires: String? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let session: SessionResponse
        do { session = try decoder.decode(SessionResponse.self, from: data) }
        catch { throw NetworkError.requestFailed }
        guard let token = session.accessToken, !token.isEmpty else {
            // An empty session object is the signed-out response. An unexpected
            // error-shaped payload has no authentication verdict.
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object.isEmpty {
                throw NetworkError.notAuthenticated
            }
            throw NetworkError.requestFailed
        }
        return CodexSessionRefresh(
            token: token,
            expiresAt: Self.parseExpiryValue(session.expires),
            renewedSessionToken: renewedSessionToken(from: http)
        )
    }

    /// Session cookies (whole or chunked) that a chatgpt.com response sets.
    /// Deletions and empty values are left out.
    static func renewedSessionCookies(from response: HTTPURLResponse, now: Date = .now) -> [HTTPCookie] {
        guard let url = response.url else { return [] }
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String, let value = value as? String else { continue }
            // HTTP/2 and HTTP/3 send lowercase names; HTTPCookie expects "Set-Cookie".
            headers[key.caseInsensitiveCompare("Set-Cookie") == .orderedSame ? "Set-Cookie" : key] = value
        }
        let name = "__Secure-next-auth.session-token"
        return HTTPCookie.cookies(withResponseHeaderFields: headers, for: url).filter { cookie in
            (cookie.name == name || cookie.name.hasPrefix(name + "."))
                && !cookie.value.isEmpty
                && (cookie.expiresDate.map { $0 > now } ?? true)
        }
    }

    static func renewedSessionToken(from response: HTTPURLResponse, now: Date = .now) -> String? {
        sessionToken(from: renewedSessionCookies(from: response, now: now))
    }

    /// Replaces the session cookies in a staged jar with the ones a response renewed.
    static func mergingRenewedSessionCookies(_ renewed: [HTTPCookie], into cookies: [HTTPCookie]) -> [HTTPCookie] {
        guard let token = sessionToken(from: renewed), !token.isEmpty else { return cookies }
        let name = "__Secure-next-auth.session-token"
        let kept = cookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            let isChatGPT = domain == "chatgpt.com" || domain.hasSuffix(".chatgpt.com")
            return !(isChatGPT && (cookie.name == name || cookie.name.hasPrefix(name + ".")))
        }
        return kept + renewed
    }

    private static func parseExpiryValue(_ string: String?) -> Date? {
        guard let string else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: string) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: string)
    }

    private func withProbeTimeout(_ probe: @escaping SessionProbe) async -> CodexProbeResult? {
        await withCheckedContinuation { cont in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let probeTask = Task {
                let result = await probe()
                resumed.withLock { alreadyDone in
                    guard !alreadyDone else { return }
                    alreadyDone = true
                    cont.resume(returning: result)
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(10))
                resumed.withLock { alreadyDone in
                    guard !alreadyDone else { return }
                    alreadyDone = true
                    probeTask.cancel()
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private func runLoginWindow(expectedAccountID: String?, preserveExistingSession: Bool) async throws -> CodexLoginResult {
        let accountStorageID = self.accountStorageID
        let verifier = stagedSessionVerifier
        return try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in
                let controller = CodexLoginWindowController(accountStorageID: accountStorageID,
                    expectedAccountID: expectedAccountID, preserveExistingSession: preserveExistingSession,
                    stagedSessionVerifier: verifier) { result in
                    continuation.resume(with: result)
                }
                controller.show()
            }
        }
    }

    private func clearStateIfFreshInstall() async {
        // Account containers are created after install and must not participate
        // in the app-wide legacy migration sentinel.
        guard accountStorageID == nil else { return }
        let sentinel = Self.freshInstallKey
        guard UserDefaults.standard.object(forKey: sentinel) == nil else { return }
        guard !(await AuthInstallState.isExistingInstall()) else {
            UserDefaults.standard.set(true, forKey: sentinel)
            return
        }
        // Missing defaults or WebKit records do not prove a fresh installation.
        // Only explicit sign-out/reset may erase the saved account session.
        SharedDefaults.clearUsage()
        SharedDefaults.clearClaudeUsage()
        // Do not clear WebKit cookies here. A misclassified update/archive build
        // can otherwise destroy valid provider sessions before probes can use them.
        UserDefaults.standard.set(true, forKey: sentinel)
    }

    static func sessionToken(from cookies: [HTTPCookie]) -> String? {
        let cookies = cookies.filter {
            let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return domain == "chatgpt.com" || domain.hasSuffix(".chatgpt.com")
        }
        let name = "__Secure-next-auth.session-token"
        if let exact = cookies.first(where: { $0.name == name }), !exact.value.isEmpty { return exact.value }
        let chunks = cookies.compactMap { cookie -> (Int, String)? in
            guard cookie.name.hasPrefix(name + "."),
                  let index = Int(cookie.name.dropFirst(name.count + 1)), index >= 0 else { return nil }
            return (index, cookie.value)
        }.sorted { $0.0 < $1.0 }
        guard !chunks.isEmpty, chunks.enumerated().allSatisfy({ $0.offset == $0.element.0 }) else { return nil }
        let value = chunks.map(\.1).joined()
        return value.isEmpty ? nil : value
    }

    /// Verify the frozen reconnect jar independently. A session fetch may renew
    /// opaque cookie bytes; observer generations are not identity evidence.
    static func verifyStagedSession(_ candidate: CodexWebSessionResult,
                                    session: URLSession? = nil) async throws -> CodexWebSessionResult {
        guard let cookies = candidate.cookiesToCommit,
              (sessionToken(from: cookies) ?? "") == candidate.sessionToken else {
            throw NetworkError.accountIdentityMismatch
        }
        let request = try stagedSessionRequest(cookies: cookies)
        let transport: URLSession
        if let session { transport = session } else { transport = stagedSessionTransport() }
        defer { if session == nil { transport.finishTasksAndInvalidate() } }
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw NetworkError.refreshFailed }
        guard http.statusCode == 200 else { throw NetworkError.httpError(statusCode: http.statusCode) }
        struct VerifiedSession: Decodable { let accessToken: String; let expires: String? }
        let verified = try JSONDecoder().decode(VerifiedSession.self, from: data)
        guard !verified.accessToken.isEmpty,
              let workspace = CodexOAuthCredentialsStore.jwtAccountID(candidate.accessToken), !workspace.isEmpty,
              CodexOAuthCredentialsStore.jwtAccountID(verified.accessToken) == workspace,
              CodexOAuthCredentialsStore.jwtUserID(candidate.accessToken) == CodexOAuthCredentialsStore.jwtUserID(verified.accessToken)
        else { throw NetworkError.accountIdentityMismatch }
        // The check itself can renew the session cookie. Commit the renewed one,
        // or the saved session may already be stale when sign-in finishes.
        let renewed = renewedSessionCookies(from: http)
        if let renewedToken = sessionToken(from: renewed), !renewedToken.isEmpty {
            let committed = mergingRenewedSessionCookies(renewed, into: cookies)
            guard sessionToken(from: committed) == renewedToken else { throw NetworkError.accountIdentityMismatch }
            return .init(sessionToken: renewedToken, accessToken: verified.accessToken,
                         expiresAt: parseExpiryValue(verified.expires), cookiesToCommit: committed)
        }
        return .init(sessionToken: candidate.sessionToken, accessToken: verified.accessToken,
                     expiresAt: parseExpiryValue(verified.expires), cookiesToCommit: cookies)
    }

    static func stagedSessionRequest(cookies: [HTTPCookie], now: Date = .now) throws -> URLRequest {
        let url = URL(string: "https://chatgpt.com/api/auth/session")!
        let applicable = cookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            let path = cookie.path.isEmpty ? "/" : cookie.path
            let pathMatches = url.path == path || url.path.hasPrefix(path.hasSuffix("/") ? path : path + "/")
            return domain == url.host && pathMatches && (cookie.expiresDate == nil || cookie.expiresDate! > now)
        }
        guard !applicable.isEmpty,
              let header = HTTPCookie.requestHeaderFields(with: applicable)["Cookie"], !header.isEmpty else {
            throw NetworkError.notAuthenticated
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue(header, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Referer")
        return request
    }

    static func stagedSessionTransport(configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: CodexSessionRedirectBlocker(), delegateQueue: nil)
    }

    private static func wkProbe(for accountStorageID: UUID?) -> SessionProbe {
        {
            await withCheckedContinuation { cont in
                Task { @MainActor in
                    Self.websiteDataStore(for: accountStorageID).httpCookieStore.getAllCookies { cookies in
                        guard let token = Self.sessionToken(from: cookies) else {
                            cont.resume(returning: .notFound)
                            return
                        }
                        if accountStorageID == nil {
                            for c in cookies where c.domain.contains("chatgpt.com") || c.domain.contains("openai.com") {
                                HTTPCookieStorage.shared.setCookie(c)
                            }
                        }
                        cont.resume(returning: .found(sessionToken: token))
                    }
                }
            }
        }
    }

    private static func headlessWebSessionReviver(for accountStorageID: UUID?) -> HeadlessSessionReviver {
        {
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    let reviver = CodexHeadlessSessionReviver(accountStorageID: accountStorageID) { result in
                        continuation.resume(returning: result)
                    }
                    reviver.start()
                }
            }
        }
    }

    @MainActor
    private static func commitStagedCookies(_ cookies: [HTTPCookie], for accountStorageID: UUID?,
                                            isCurrent: @escaping @Sendable () -> Bool) async throws {
        let store = websiteDataStore(for: accountStorageID).httpCookieStore
        try await replaceCookies(cookies, isCurrent: isCurrent,
            read: { await store.allCookies() },
            write: { await store.setCookie($0) },
            delete: { await store.deleteCookie($0) })
    }

    @MainActor
    static func replaceCookies(_ cookies: [HTTPCookie], isCurrent: @escaping @Sendable () -> Bool,
                               read: @MainActor () async -> [HTTPCookie],
                               write: @MainActor (HTTPCookie) async throws -> Void,
                               delete: @MainActor (HTTPCookie) async throws -> Void) async throws {
        func isCodexDomain(_ cookie: HTTPCookie) -> Bool {
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return domain == "chatgpt.com" || domain.hasSuffix(".chatgpt.com")
                || domain == "openai.com" || domain.hasSuffix(".openai.com")
        }
        guard cookies.contains(where: isCodexDomain) else { throw NetworkError.notAuthenticated }
        let old = await read().filter(isCodexDomain)
        guard isCurrent() else { throw NetworkError.accountIdentityMismatch }
        do {
            for cookie in old {
                guard isCurrent() else { throw NetworkError.accountIdentityMismatch }
                try await delete(cookie)
            }
            for cookie in cookies.filter(isCodexDomain) {
                guard isCurrent() else { throw NetworkError.accountIdentityMismatch }
                try await write(cookie) // preserve the original native attributes
            }
            guard isCurrent() else { throw NetworkError.accountIdentityMismatch }
        } catch {
            // Reset waits for this rollback before clearing the store. Other
            // invalidations restore the exact previous browser connection.
            for cookie in await read().filter(isCodexDomain) { try? await delete(cookie) }
            for cookie in old { try? await write(cookie) }
            throw error
        }
    }

    @MainActor
    private static func websiteDataStore(for accountStorageID: UUID?) -> WKWebsiteDataStore {
        accountStorageID.map(WKWebsiteDataStore.init(forIdentifier:)) ?? .default()
    }

    @MainActor
    fileprivate static func fetchSessionInPage(
        webView: WKWebView,
        includeCookies: Bool = false,
        completion: @escaping @MainActor (CodexWebSessionResult?) -> Void
    ) {
        webView.callAsyncJavaScript("""
            const controller = new AbortController();
            const timeout = setTimeout(() => controller.abort(), 15000);
            try {
                const r = await fetch('/api/auth/session', {
                    credentials: 'include',
                    cache: 'no-store',
                    signal: controller.signal,
                    headers: { 'Accept': 'application/json' }
                });
                if (!r.ok) return null;
                return await r.json();
            } catch(e) { return null; }
            finally { clearTimeout(timeout); }
        """, arguments: [:], in: nil, in: .page) { result in
            Task { @MainActor in
                guard case .success(let value) = result,
                      let dict = value as? [String: Any],
                      let accessToken = dict["accessToken"] as? String,
                      !accessToken.isEmpty
                else {
                    completion(nil)
                    return
                }

                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let sessionToken = Self.sessionToken(from: cookies) ?? ""

                completion(CodexWebSessionResult(
                    sessionToken: sessionToken,
                    accessToken: accessToken,
                    expiresAt: parseExpiryValue(dict["expires"] as? String),
                    cookiesToCommit: includeCookies ? cookies : nil
                ))
            }
        }
    }
}

/// A frozen jar must never be forwarded to a redirect destination.
private final class CodexSessionRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: - CodexLoginResult

/// Returned by CodexLoginWindowController — carries both the session token (for Keychain)
/// and the access token JWT. Staged reconnect results are independently verified
/// against their frozen cookie jar before this result reaches the coordinator.
struct CodexLoginResult {
    let sessionToken: String   // may be empty if the cookie wasn't found in WK store
    let accessToken: String    // JWT from /api/auth/session body
    let expiresAt: Date?
    let cookiesToCommit: [HTTPCookie]?

    init(sessionToken: String, accessToken: String, expiresAt: Date?, cookiesToCommit: [HTTPCookie]? = nil) {
        self.sessionToken = sessionToken
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.cookiesToCommit = cookiesToCommit
    }

    init(_ session: CodexWebSessionResult) {
        self.sessionToken = session.sessionToken
        self.accessToken = session.accessToken
        self.expiresAt = session.expiresAt
        self.cookiesToCommit = session.cookiesToCommit
    }
}

// MARK: - CodexHeadlessSessionReviver

@MainActor
private final class CodexHeadlessSessionReviver: NSObject {
    private var webView: WKWebView?
    private var timeoutTask: Task<Void, Never>?
    private var detectionRetryTask: Task<Void, Never>?
    private var selfRetain: CodexHeadlessSessionReviver?
    private var hasCompleted = false
    private var isFetchingSession = false
    private let onComplete: (@MainActor (CodexWebSessionResult?) -> Void)
    private let accountStorageID: UUID?
    private let logger = Logger(subsystem: "ai.quota", category: "codex-coord")

    init(accountStorageID: UUID?, onComplete: @escaping (@MainActor (CodexWebSessionResult?) -> Void)) {
        self.accountStorageID = accountStorageID
        self.onComplete = onComplete
    }

    func start() {
        selfRetain = self
        let config = WKWebViewConfiguration()
        config.websiteDataStore = accountStorageID.map(WKWebsiteDataStore.init(forIdentifier:)) ?? .default()
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 1, height: 1), configuration: config)
        webView.navigationDelegate = self
        self.webView = webView
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            await MainActor.run { [weak self] in
                self?.complete(nil, reason: "timeout")
            }
        }
        webView.load(URLRequest(url: CodexAuthCoordinator.loginURL))
    }

    private func tryFetchSession() {
        guard !hasCompleted, !isFetchingSession, let webView else { return }
        guard let url = webView.url,
              url.host?.contains("chatgpt.com") == true
        else { return }
        if url.path.hasPrefix("/auth/") || url.path == "/login" {
            logger.notice("[CodexRecovery] headless WebKit landed on auth path=\(url.path, privacy: .public)")
        }
        isFetchingSession = true
        CodexAuthCoordinator.fetchSessionInPage(webView: webView) { [weak self] result in
            guard let self, !self.hasCompleted else { return }
            self.isFetchingSession = false
            if let result {
                self.complete(result, reason: "found")
            } else {
                self.scheduleDetectionRetry()
            }
        }
    }

    private func scheduleDetectionRetry() {
        guard detectionRetryTask == nil, !hasCompleted else { return }
        detectionRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            await MainActor.run { [weak self] in
                guard let self, !self.hasCompleted else { return }
                self.detectionRetryTask = nil
                self.tryFetchSession()
            }
        }
    }

    private func complete(_ result: CodexWebSessionResult?, reason: String) {
        guard !hasCompleted else { return }
        hasCompleted = true
        logger.notice("[CodexRecovery] headless WebKit completed reason=\(reason, privacy: .public)")
        timeoutTask?.cancel()
        timeoutTask = nil
        detectionRetryTask?.cancel()
        detectionRetryTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        let callback = onComplete
        selfRetain = nil
        callback(result)
    }
}

@MainActor
extension CodexHeadlessSessionReviver: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        tryFetchSession()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        logger.notice("[CodexRecovery] headless WebKit navigation failed error=\(String(describing: error), privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        logger.notice("[CodexRecovery] headless WebKit provisional navigation failed error=\(String(describing: error), privacy: .public)")
    }
}

struct CodexLoginCompletionGate {
    enum Decision: Equatable { case complete, waitForAccount, invalidSnapshot }

    func evaluate(_ session: CodexWebSessionResult, expectedAccountID: String?) -> Decision {
        guard CodexAuthCoordinator.acceptsInteractiveSession(session, expectedAccountID: expectedAccountID) else {
            return .waitForAccount
        }
        if let cookies = session.cookiesToCommit,
           (CodexAuthCoordinator.sessionToken(from: cookies) ?? "") != session.sessionToken {
            return .invalidSnapshot
        }
        return .complete
    }
}

// MARK: - CodexLoginWindowController

/// Presents a WKWebView login window and resolves with a CodexLoginResult.
///
/// Auth detection strategy: on every chatgpt.com page load (via didFinish) and on every
/// cookie change (via CodexCookieObserver), we call callAsyncJavaScript to fetch
/// /api/auth/session from the page context. A matching staged response is verified
/// against its frozen cookie jar before completion. No secondary navigation to the JSON endpoint is needed —
/// this avoids the "didFinish never fires for JSON endpoint" / "evaluateJavaScript hangs"
/// failure modes from the previous approach.
@MainActor
private final class CodexLoginWindowController: NSObject {
    private var window: NSWindow?
    private var webView: WKWebView?
    private let popups = LoginPopupWindows()
    private var cookieObserver: CodexCookieObserver?
    private var hasCompleted = false
    private var attempt = CodexLoginAttempt()
    private let callbackReplay = LoginCallbackReplayGuard()
    private var browserStack: NSStackView?
    private let feedbackView = CodexLoginFeedbackView()
    private var lastFeedback: CodexLoginFeedback?
    private var retryButton: NSButton?
    private let completionGate = CodexLoginCompletionGate()
    private let stagedSessionVerifier: CodexAuthCoordinator.StagedSessionVerifier
    private var selfRetain: CodexLoginWindowController?
    private let onComplete: (Result<CodexLoginResult, Error>) -> Void
    private let accountStorageID: UUID?
    private let expectedAccountID: String?
    private var stagesCookies: Bool
    private let logger = Logger(subsystem: "ai.quota", category: "codex-login")

    init(accountStorageID: UUID?, expectedAccountID: String?, preserveExistingSession: Bool,
         stagedSessionVerifier: @escaping CodexAuthCoordinator.StagedSessionVerifier,
         onComplete: @escaping (Result<CodexLoginResult, Error>) -> Void) {
        self.accountStorageID = accountStorageID
        self.expectedAccountID = expectedAccountID
        self.stagesCookies = preserveExistingSession
        self.stagedSessionVerifier = stagedSessionVerifier
        self.onComplete = onComplete
    }

    func show() {
        selfRetain = self
        popups.onTearDown = { [weak self] popup in
            self?.callbackReplay.reset(for: ObjectIdentifier(popup))
        }
        let browser = makeBrowser()
        webView = browser
        showLoginWindow()
        browser.load(URLRequest(url: CodexAuthCoordinator.loginURL))
    }

    private func makeBrowser() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = stagesCookies ? .nonPersistent()
            : accountStorageID.map(WKWebsiteDataStore.init(forIdentifier:)) ?? .default()
        let browser = WKWebView(frame: .init(x: 0, y: 0, width: 520, height: 680), configuration: config)
        browser.navigationDelegate = self
        browser.uiDelegate = self
        let observer = CodexCookieObserver { [weak self] in
            guard let self, let browser = self.webView else { return }
            self.tryFetchSession(webView: browser)
        }
        config.websiteDataStore.httpCookieStore.add(observer)
        cookieObserver = observer
        return browser
    }

    private func showFeedback(_ feedback: CodexLoginFeedback) {
        window?.title = feedback.title
        retryButton?.title = feedback.retryTitle
        retryButton?.isHidden = false
        guard lastFeedback != feedback else { return }
        lastFeedback = feedback
        feedbackView.show(feedback)
    }

    /// Fetches /api/auth/session via JS fetch from the current page context.
    /// Verify a matching result before completion; otherwise retain the browser.
    private func tryFetchSession(webView: WKWebView, manualCheck: Bool = false) {
        guard !hasCompleted else { return }
        // A closed OAuth popup can still deliver a queued navigation callback
        // after Retry has replaced its temporary browser session.
        guard webView.configuration.websiteDataStore === self.webView?.configuration.websiteDataStore else { return }
        guard webView.url?.host?.contains("chatgpt.com") == true else { return }
        guard let generation = attempt.beginFetch() else { return }
        logger.info("[CodexLogin] tryFetchSession from \(webView.url?.path ?? "?")")

        CodexAuthCoordinator.fetchSessionInPage(webView: webView, includeCookies: stagesCookies) { [weak self] session in
            Task { @MainActor [weak self] in
                guard let self, !self.hasCompleted, self.attempt.accepts(generation) else { return }
                defer { self.attempt.finishFetch(generation) }
                guard let session else {
                    self.logger.info("[CodexLogin] session fetch: no accessToken yet")
                    if manualCheck { self.showFeedback(.noSession) }
                    return
                }

                switch self.completionGate.evaluate(session, expectedAccountID: self.expectedAccountID) {
                case .complete:
                    do {
                        let count = session.cookiesToCommit?.count ?? 0
                        let recognized = !session.sessionToken.isEmpty
                        self.logger.notice("[CodexLogin] candidate workspace accepted cookieCount=\(count, privacy: .public) recognizedSessionCookie=\(recognized, privacy: .public)")
                        self.window?.title = String(localized: "Checking ChatGPT sign-in…", bundle: .module)
                        let verified = session.cookiesToCommit == nil ? session : try await self.stagedSessionVerifier(session)
                        guard !self.hasCompleted, self.attempt.accepts(generation) else { return }
                        guard CodexAuthCoordinator.acceptsInteractiveSession(verified, expectedAccountID: self.expectedAccountID) else {
                            self.showFeedback(.differentAccount)
                            self.logger.notice("[CodexLogin] snapshot verification rejected workspace")
                            return
                        }
                        self.logger.notice("[CodexLogin] session verified; completing sign-in")
                        self.complete(CodexLoginResult(verified))
                    } catch {
                        guard !self.hasCompleted, self.attempt.accepts(generation) else { return }
                        if case NetworkError.accountIdentityMismatch = error {
                            self.showFeedback(.differentAccount)
                        } else {
                            self.showFeedback(.verificationFailed)
                        }
                        if case NetworkError.httpError(let status) = error {
                            self.logger.notice("[CodexLogin] snapshot verification failed reason=http status=\(status, privacy: .public); existing session preserved")
                        } else if case NetworkError.accountIdentityMismatch = error {
                            self.logger.notice("[CodexLogin] snapshot verification failed reason=identity; existing session preserved")
                        } else {
                            self.logger.notice("[CodexLogin] snapshot verification failed reason=unavailable; existing session preserved")
                        }
                    }
                case .waitForAccount:
                    self.showFeedback(.differentAccount)
                    self.logger.notice("[CodexLogin] waiting for the saved workspace")
                case .invalidSnapshot:
                    self.showFeedback(.inconsistentSession)
                    self.logger.notice("[CodexLogin] snapshot token mismatch; existing session preserved")
                }
            }
        }
    }

    private func showLoginWindow() {
        guard let webView, window == nil else { return }
        let win = NSWindow(contentRect: .init(x: 0, y: 0, width: 520, height: 680),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = String(localized: "Sign in to ChatGPT", bundle: .module)
        let content = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        feedbackView.isHidden = true
        stack.addArrangedSubview(feedbackView)
        stack.addArrangedSubview(webView)
        let footer = NSView()
        stack.addArrangedSubview(footer)
        browserStack = stack
        content.addSubview(stack)

        let check = NSButton(title: String(localized: "Check sign-in", bundle: .module), target: self, action: #selector(checkSignIn))
        check.toolTip = String(localized: "Check again after signing in or choosing the saved workspace.", bundle: .module)
        let cancel = NSButton(title: String(localized: "Cancel", bundle: .module), target: self, action: #selector(cancelSignIn))
        let retry = NSButton(title: String(localized: "Try another account", bundle: .module), target: self, action: #selector(tryAnotherAccount))
        retry.toolTip = String(localized: "Start a fresh sign-in without changing your saved connection.", bundle: .module)
        retry.isHidden = true
        retryButton = retry
        for view in [check, cancel, retry] {
            view.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(view)
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 44),
            check.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -12),
            check.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            cancel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 12),
            cancel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            retry.leadingAnchor.constraint(equalTo: cancel.trailingAnchor, constant: 8),
            retry.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            retry.trailingAnchor.constraint(lessThanOrEqualTo: check.leadingAnchor, constant: -8)
        ])
        win.contentView = content
        win.center()
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.delegate = self
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func checkSignIn() {
        guard let webView else { return }
        tryFetchSession(webView: webView, manualCheck: true)
    }

    @objc private func tryAnotherAccount() {
        guard !hasCompleted, let oldBrowser = webView, let browserStack else { return }
        attempt.restart()
        callbackReplay.resetAll()
        closePopupWindows()
        if let cookieObserver { oldBrowser.configuration.websiteDataStore.httpCookieStore.remove(cookieObserver) }
        oldBrowser.stopLoading()
        oldBrowser.navigationDelegate = nil
        oldBrowser.uiDelegate = nil
        browserStack.removeArrangedSubview(oldBrowser)
        oldBrowser.removeFromSuperview()
        // A fresh temporary store cannot log out or overwrite a saved account.
        // Its cookies still pass the normal independent verification and commit.
        stagesCookies = true
        let browser = makeBrowser()
        webView = browser
        browserStack.insertArrangedSubview(browser, at: 1)
        feedbackView.isHidden = true
        lastFeedback = nil
        retryButton?.isHidden = true
        retryButton?.title = String(localized: "Try another account", bundle: .module)
        window?.title = String(localized: "Sign in to ChatGPT", bundle: .module)
        browser.load(URLRequest(url: CodexAuthCoordinator.loginURL))
    }

    @objc private func cancelSignIn() { fail(with: CancellationError()) }

    private func complete(_ result: CodexLoginResult) {
        guard !hasCompleted else { return }
        hasCompleted = true
        closePopupWindows()
        if let webView, let cookieObserver {
            webView.configuration.websiteDataStore.httpCookieStore.remove(cookieObserver)
        }
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        window?.close()
        window = nil; webView = nil; cookieObserver = nil; browserStack = nil
        let callback = onComplete
        selfRetain = nil
        callback(.success(result))
    }

    private func fail(with error: Error) {
        guard !hasCompleted else { return }
        hasCompleted = true
        closePopupWindows()
        if let webView, let cookieObserver {
            webView.configuration.websiteDataStore.httpCookieStore.remove(cookieObserver)
        }
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        window?.close()
        window = nil; webView = nil; cookieObserver = nil; browserStack = nil
        let callback = onComplete
        selfRetain = nil
        callback(.failure(error))
    }

    fileprivate func closePopupWindows() { popups.closeAll() }

    fileprivate func hostPopup(_ popup: WKWebView, title: String) { popups.host(popup, title: title) }

    fileprivate func closePopupWindow(hosting webView: WKWebView) { popups.close(hosting: webView) }

    /// The sign-in browser and its open popups. A browser replaced by Try
    /// another account, or a popup that has closed, can still deliver a
    /// queued callback; it is no longer part of this sign-in.
    fileprivate func belongsToSignIn(_ webView: WKWebView) -> Bool {
        !hasCompleted && (webView === self.webView || popups.contains(webView))
    }
}

@MainActor
extension CodexLoginWindowController: WKNavigationDelegate {
    // A Safari "Add to Dock" web app for chatgpt.com claims the whole site, so
    // WebKit hands it the sign-in callback and this window waits forever. A
    // request this window loads itself is not offered to other apps, so the
    // callback is cancelled once and loaded again unchanged.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // A request for a new window belongs to its popup, never to this view.
        guard navigationAction.targetFrame?.isMainFrame == true else { return .allow }
        guard belongsToSignIn(webView) else { return .cancel }
        let view = ObjectIdentifier(webView)
        let request = navigationAction.request
        var actionNavigation: AnyObject?
        if #available(macOS 27.0, *) { actionNavigation = navigationAction.mainFrameNavigation }
        let eligible = LoginCallbackReplayRule.codex.isEligible(
            url: request.url, isMainFrame: true, currentHost: callbackReplay.committedHost(for: view),
            attemptActive: !hasCompleted)
        let fingerprint = LoginCallbackReplayFingerprint(request: request)
        guard callbackReplay.verdict(for: view, fingerprint: fingerprint,
                                     actionNavigation: actionNavigation, eligible: eligible) == .replay,
              let fingerprint else { return .allow }
        // Without a navigation to track there is nothing to recognise later,
        // so the original request goes ahead as it would have.
        guard let replayed = webView.load(request) else { return .allow }
        callbackReplay.didStartReplay(for: view, navigation: replayed, fingerprint: fingerprint)
        // Never log the request itself: its query carries the sign-in code.
        logger.notice("[CodexLogin] loading the sign-in callback in this window")
        return .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard belongsToSignIn(webView) else { return }
        // The replay stays tracked: a committed page can still fail to finish.
        callbackReplay.didCommit(for: ObjectIdentifier(webView), navigation: navigation, host: webView.url?.host)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard belongsToSignIn(webView) else { return }
        callbackReplay.navigationStarted(for: ObjectIdentifier(webView), navigation: navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        noteFailedNavigation(navigation, in: webView, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailedNavigation(navigation, in: webView, error: error)
    }

    /// The callback this window replaced reports itself as cancelled; that is
    /// expected, and it is told apart by being a different navigation, not by
    /// its error. Only the failure of the replay this window started is put
    /// in front of the person, with a way to start again.
    private func noteFailedNavigation(_ navigation: WKNavigation?, in webView: WKWebView, error: Error) {
        guard belongsToSignIn(webView) else { return }
        let view = ObjectIdentifier(webView)
        // Another navigation has taken over if one was seen starting, or if
        // the web view is still loading after this one has ended.
        let overtaken = callbackReplay.isOvertaken(for: view) || webView.isLoading
        let wasReplay = callbackReplay.navigationEnded(for: view, navigation: navigation)
        guard wasReplay else { return }
        let failure = error as NSError
        logger.notice("[CodexLogin] sign-in callback load failed domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public) overtaken=\(overtaken, privacy: .public)")
        guard LoginCallbackReplayFailure.needsRetry(isTrackedReplay: wasReplay, error: error, overtaken: overtaken) else { return }
        showFeedback(.callbackFailed)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard belongsToSignIn(webView) else { return }
        callbackReplay.navigationEnded(for: ObjectIdentifier(webView), navigation: navigation)
        guard let url = webView.url, url.host?.contains("chatgpt.com") == true else { return }
        logger.info("[CodexLogin] didFinish: \(url.path)")

        if url.path.hasPrefix("/auth/") || url.path == "/login" {
            // Login page — window is already visible, nothing extra needed.
        } else {
            // Authenticated chatgpt.com page — try to fetch the session.
            tryFetchSession(webView: webView)
        }
    }
}

@MainActor
extension CodexLoginWindowController: WKUIDelegate {
    // Third-party sign-in providers (Google, Apple) run their OAuth flows in
    // window.open() popups. Without hosting the popup the flow dies silently.
    // The popup shares the login webview's WKWebsiteDataStore, so resulting
    // session cookies reach the existing cookie observer.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard belongsToSignIn(webView) else { return nil }
        let popup = WKWebView(frame: .init(x: 0, y: 0, width: 480, height: 640), configuration: configuration)
        popup.navigationDelegate = self
        popup.uiDelegate = self
        hostPopup(popup, title: String(localized: "Sign in", bundle: .module))
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        closePopupWindow(hosting: webView)
    }
}

@MainActor
extension CodexLoginWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        // Only the main login window cancels the flow; popup windows close
        // as part of the OAuth handshake and must not abort it.
        guard (notification.object as? NSWindow) === window else { return }
        guard !hasCompleted else { return }
        fail(with: CancellationError())
    }
}

/// Fires when any cookie changes in the WK store, triggering a session fetch attempt.
private final class CodexCookieObserver: NSObject, WKHTTPCookieStoreObserver, @unchecked Sendable {
    private let onCookiesChanged: @MainActor @Sendable () -> Void
    init(onCookiesChanged: @MainActor @Sendable @escaping () -> Void) { self.onCookiesChanged = onCookiesChanged }

    func cookiesDidChange(in store: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in self?.onCookiesChanged() }
    }
}

import Foundation
import WebKit
import AppKit
import os

// MARK: - Probe types

public enum ClaudeProbeResult: Sendable {
    case found(orgId: String, cookies: [HTTPCookie])
    case notFound
}

/// Outcome of a live server check of a web session's cookies.
public enum ClaudeSessionValidation: Sendable, Equatable {
    /// The sessionKey survived a round-trip; the session is usable.
    case valid(orgId: String)
    /// The server rejected the session, or no sessionKey cookie exists.
    case invalid
    /// No verdict — the server could not be reached or answered abnormally.
    case indeterminate
}

public enum ClaudeWebReconnectError: Error, Sendable, Equatable {
    case organizationMismatch
    case invalidOrganization
}

// MARK: - Request context

/// Value type the coordinator produces for authenticated requests.
public struct ClaudeRequestContext: Sendable {
    public let orgId: String
    public let cookies: [HTTPCookie]

    public init(orgId: String, cookies: [HTTPCookie]) {
        self.orgId = orgId
        self.cookies = cookies
    }
}

// MARK: - ClaudeAuthCoordinator

/// Owns all Claude auth state and WebKit I/O.
/// WebKit is only read inside transitions; results are recorded here.
/// All other code receives state via stateStream or requestContext().
public actor ClaudeAuthCoordinator {

    // MARK: Persistence keys

    private static let signedOutKey    = "claude.signedOutByUser"
    private static let freshInstallKey = "app.installedAt.v2"  // shared with CodexAuthCoordinator

    // MARK: State

    public private(set) var state: AuthState = .unknown
    private var continuations: [UUID: AsyncStream<AuthState>.Continuation] = [:]

    // MARK: Auth context (captured during transitions)

    private var capturedOrgId: String?
    private var capturedCookies: [HTTPCookie] = []
    private var cachedOAuthCredentials: ClaudeOAuthCredentials?
    private var oauthDisabledForSession = false
    private var authGeneration = 0

    // MARK: Logger

    private let logger = Logger(subsystem: "ai.quota", category: "claude-coord")

    /// Stable app-owned account identifier. A scoped coordinator uses an
    /// independent persistent WebKit data store and credential snapshot.
    public let accountStorageID: UUID?

    // MARK: Probe injection

    /// Real probe reads the coordinator's WebKit data store. Tests inject a mock.
    public typealias SessionProbe = @Sendable () async -> ClaudeProbeResult
    public typealias HeadlessSessionReviver = @Sendable () async -> ClaudeProbeResult?
    public typealias OAuthCredentialsLoader = @Sendable (_ allowKeychain: Bool) throws -> ClaudeOAuthCredentials
    public typealias SessionValidator = @Sendable (_ cookies: [HTTPCookie]) async -> ClaudeSessionValidation
    public typealias WebSessionClearer = @Sendable () async -> Void
    public typealias WebSessionRestorer = @Sendable (_ cookies: [HTTPCookie]) async -> Void
    public typealias LoginWindowRunner = @Sendable () async throws -> (orgId: String, cookies: [HTTPCookie])
    /// Lists every organization a signed-in web session can reach, or nil
    /// when the server can't say.
    public typealias OrganizationLister = @Sendable (_ cookies: [HTTPCookie]) async -> [String]?
    private let probe: SessionProbe
    private let headlessSessionReviver: HeadlessSessionReviver
    private let keychainAccessAllowed: @Sendable () -> Bool
    private let oauthCredentialsLoader: OAuthCredentialsLoader
    private let sessionValidator: SessionValidator
    private let webSessionClearer: WebSessionClearer
    private let interactiveSignInClearer: WebSessionClearer
    private let webSessionRestorer: WebSessionRestorer
    private let loginWindowRunner: LoginWindowRunner
    private let organizationLister: OrganizationLister
    private let contextWriter: (@Sendable (SharedClaudeAuthContext?) -> Void)?
    private let contextLoader: @Sendable () -> SharedClaudeAuthContext?
    private let signedOutReader: (@Sendable () -> Bool)?
    private let signedOutWriter: (@Sendable (Bool) -> Void)?
    private let webSessionResetter: WebSessionClearer?
    private let webSessionVerifier: (@Sendable () async -> Bool)?

    public init(
        accountStorageID: UUID? = nil,
        probe: SessionProbe? = nil,
        headlessSessionReviver: HeadlessSessionReviver? = nil,
        oauthCredentialsLoader: OAuthCredentialsLoader? = nil,
        keychainAccessAllowed: @escaping @Sendable () -> Bool = { ClaudeOAuthKeychainReader.isAccessAllowed() },
        sessionValidator: SessionValidator? = nil,
        webSessionClearer: WebSessionClearer? = nil,
        interactiveSignInClearer: WebSessionClearer? = nil,
        webSessionRestorer: WebSessionRestorer? = nil,
        loginWindowRunner: LoginWindowRunner? = nil,
        organizationLister: OrganizationLister? = nil,
        contextWriter: (@Sendable (SharedClaudeAuthContext?) -> Void)? = nil,
        contextLoader: (@Sendable () -> SharedClaudeAuthContext?)? = nil,
        signedOutReader: (@Sendable () -> Bool)? = nil,
        signedOutWriter: (@Sendable (Bool) -> Void)? = nil,
        webSessionResetter: WebSessionClearer? = nil,
        webSessionVerifier: (@Sendable () async -> Bool)? = nil
    ) {
        self.webSessionResetter = webSessionResetter
        self.webSessionVerifier = webSessionVerifier
        self.contextWriter = contextWriter
        // An injected writer means the real Keychain snapshot is not this
        // coordinator's to read; tests opt in by injecting a loader too.
        self.contextLoader = contextLoader ?? (contextWriter != nil ? { @Sendable in nil } : { @Sendable in
            if let accountStorageID {
                return SharedAuthContextStore.loadClaude(forAccountID: accountStorageID.uuidString)
            }
            return SharedAuthContextStore.loadClaude()
        })
        self.signedOutReader = signedOutReader
        self.signedOutWriter = signedOutWriter
        self.accountStorageID = accountStorageID
        self.probe = probe ?? ClaudeAuthCoordinator.wkProbe(for: accountStorageID)
        self.headlessSessionReviver = headlessSessionReviver ?? ClaudeAuthCoordinator.headlessWebSessionReviver(for: accountStorageID)
        self.oauthCredentialsLoader = oauthCredentialsLoader ?? { allowKeychain in
            // Claude Code credentials are a process-global identity. Reusing
            // them for every connected account would collapse scoped accounts
            // onto one identity. Callers may inject an account-specific loader.
            guard accountStorageID == nil else { throw ClaudeOAuthCredentialsError.notFound }
            return try ClaudeOAuthCredentialsStore.loadUsable(
                keychainReader: allowKeychain ? .claudeCodeNoninteractive : nil
            )
        }
        self.keychainAccessAllowed = keychainAccessAllowed
        self.sessionValidator = sessionValidator ?? ClaudeAuthCoordinator.liveSessionValidator
        self.webSessionClearer = webSessionClearer ?? ClaudeAuthCoordinator.clearRejectedWebSession(for: accountStorageID)
        // Injected test clearers keep covering both paths unless a test opts in.
        self.interactiveSignInClearer = interactiveSignInClearer
            ?? (webSessionClearer ?? ClaudeAuthCoordinator.clearAllClaudeWebData(for: accountStorageID))
        self.webSessionRestorer = webSessionRestorer ?? ClaudeAuthCoordinator.restoreWebSession(for: accountStorageID)
        self.loginWindowRunner = loginWindowRunner ?? ClaudeAuthCoordinator.showLoginWindow(for: accountStorageID)
        self.organizationLister = organizationLister ?? { await ClaudeAuthCoordinator.listOrganizations(cookies: $0) }
    }

    private var signedOutDefaultsKey: String {
        guard let accountStorageID else { return Self.signedOutKey }
        return "\(Self.signedOutKey).\(accountStorageID.uuidString.lowercased())"
    }

    // MARK: - State stream

    /// Emits the current state immediately on subscription, then subsequent transitions.
    public nonisolated var stateStream: AsyncStream<AuthState> {
        AsyncStream { continuation in
            let id = UUID()
            Task { await self.register(continuation: continuation, id: id) }
            continuation.onTermination = { _ in
                Task { await self.unregister(id: id) }
            }
        }
    }

    private func register(continuation: AsyncStream<AuthState>.Continuation, id: UUID) {
        continuations[id] = continuation
        continuation.yield(state)
    }

    private func unregister(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func transition(to newState: AuthState) {
        state = newState
        logger.info("[ClaudeCoord] → \(String(describing: newState), privacy: .public)")
        for c in continuations.values { c.yield(newState) }
    }

    // MARK: - Bootstrap

    /// Called once at process start. Safe to call multiple times; subsequent calls are no-ops.
    public func bootstrap() async {
        guard state == .unknown else { return }

        await clearStateIfFreshInstall()

        if (signedOutReader?() ?? UserDefaults.standard.bool(forKey: signedOutDefaultsKey)) {
            transition(to: .signedOutByUser)
            return
        }

        transition(to: .restoringSession)
        if restoreFromOAuthCredentials(allowKeychain: false) {
            transition(to: .authenticated)
            return
        }

        let generation = authGeneration
        let result = await withProbeTimeout(probe)
        guard state == .restoringSession, generation == authGeneration else { return }
        if case .found(let orgId, let cookies) = result {
            cachedOAuthCredentials = nil
            capturedOrgId = orgId
            capturedCookies = cookies
            injectCookies(cookies)
            persistSharedAuthContext()
            transition(to: .authenticated)
            return
        }
        logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) WebKit probe \(result == nil ? "timed out" : "found no session", privacy: .public)")

        // After an app update WebKit can come back without this account's
        // cookies (or too slowly for the probe). The app saved the same
        // session in its own Keychain snapshot, so try that before asking the
        // user to reconnect. It is only adopted if the server accepts it.
        if await restoreFromSavedWebSession(writeBackToWebKit: result != nil, generation: generation) {
            transition(to: .authenticated)
            return
        }
        guard state == .restoringSession, generation == authGeneration else { return }

        // Scoped accounts get the same page-context recovery the primary gets
        // from restoreWithoutPromptIfPossible, using only their own store.
        if accountStorageID != nil, case .found(let revivedOrgId, let cookies) = await headlessSessionReviver() {
            guard state == .restoringSession, generation == authGeneration else { return }
            let orgId = await savedOrganization(reachableWith: cookies) ?? revivedOrgId
            guard state == .restoringSession, generation == authGeneration else { return }
            logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) headless WebKit revival restored the session")
            cachedOAuthCredentials = nil
            capturedOrgId = orgId
            capturedCookies = cookies
            injectCookies(cookies)
            persistSharedAuthContext()
            transition(to: .authenticated)
            return
        }
        guard state == .restoringSession, generation == authGeneration else { return }
        logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) no usable session; reconnect needed")
        transition(to: .unauthenticated)
    }

    private var logScope: String {
        accountStorageID.map { "account=\($0.uuidString.prefix(8).lowercased())" } ?? "account=primary"
    }

    /// Adopts the app-owned Keychain snapshot of this account's web session if,
    /// and only if, claude.ai still accepts it. A rejected or unverifiable
    /// snapshot is left in place untouched so a later launch can try again.
    private func restoreFromSavedWebSession(writeBackToWebKit: Bool, generation: Int) async -> Bool {
        guard let saved = contextLoader() else {
            logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) no saved web session")
            return false
        }
        let cookies = saved.httpCookies
        guard Self.hasWebSessionCookies(cookies) else {
            logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) saved web session has no session cookie")
            return false
        }
        let validation = await sessionValidator(cookies)
        guard state == .restoringSession, generation == authGeneration else { return false }
        switch validation {
        case .valid:
            break
        case .invalid:
            logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) saved web session rejected by claude.ai")
            return false
        case .indeterminate:
            logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) saved web session could not be checked")
            return false
        }
        // Repopulate WebKit only when it came back empty, so a slow-but-intact
        // store never has newer cookies overwritten by the snapshot.
        if writeBackToWebKit { await webSessionRestorer(cookies) }
        guard state == .restoringSession, generation == authGeneration else { return false }
        logger.notice("[ClaudeRestore] \(self.logScope, privacy: .public) restored the saved web session")
        cachedOAuthCredentials = nil
        capturedOrgId = saved.orgId
        capturedCookies = cookies
        injectCookies(cookies)
        persistSharedAuthContext()
        return true
    }

    /// A revived page reports whichever organization claude.ai last opened. Keep
    /// the account on its saved organization while the session can still reach it.
    private func savedOrganization(reachableWith cookies: [HTTPCookie]) async -> String? {
        guard let saved = contextLoader()?.orgId else { return nil }
        guard let reachable = await organizationLister(cookies), reachable.contains(saved) else { return nil }
        return saved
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
        SharedDefaults.clearUsage()
        SharedDefaults.clearClaudeUsage()
        // Do not clear WebKit cookies here. A misclassified update/archive build
        // can otherwise destroy a valid Claude session before the probe can use it.
        UserDefaults.standard.set(true, forKey: sentinel)
    }

    // MARK: - signIn()

    /// Legal from: unauthenticated, signedOutByUser.
    /// Throws invalidTransition from all other states.
    public func signIn() async throws {
        switch state {
        case .unauthenticated, .signedOutByUser: break
        default: throw AuthCoordinatorError.invalidTransition(from: state)
        }
        let previousState = state
        authGeneration += 1
        let generation = authGeneration
        transition(to: .signingIn)
        do {
            try Task.checkCancellation()
            if restoreFromOAuthCredentials(allowKeychain: true) {
                setSignedOut(false)
                transition(to: .authenticated)
                return
            }
            let result = await withProbeTimeout(probe)
            try checkSignInIsCurrent(generation)
            if case .found(let orgId, let cookies) = result {
                cachedOAuthCredentials = nil
                capturedOrgId = orgId
                capturedCookies = cookies
                injectCookies(cookies)
                persistSharedAuthContext()
                setSignedOut(false)
                transition(to: .authenticated)
                return
            }
            await webSessionClearer()
            try checkSignInIsCurrent(generation)
            let (orgId, cookies) = try await loginWindowRunner()
            try checkSignInIsCurrent(generation)
            cachedOAuthCredentials = nil
            capturedOrgId = orgId
            capturedCookies = cookies
            injectCookies(cookies)
            persistSharedAuthContext()
            setSignedOut(false)
            transition(to: .authenticated)
        } catch {
            guard generation == authGeneration, state == .signingIn else { throw error }
            clearPersistedSharedAuthContext()
            transition(to: previousState)
            throw error
        }
    }

    /// Adds or replaces the app-owned Claude web session through the normal
    /// connection flow. The current authenticated connection is restored if the
    /// user closes the login window or signs into a different organization.
    public func reconnectWithWebAuthentication(
        expectedOrganizationID: String?
    ) async throws {
        switch state {
        case .authenticated, .unauthenticated, .signedOutByUser: break
        default: throw AuthCoordinatorError.invalidTransition(from: state)
        }
        // Validate before opening a browser or changing any existing session.
        let expected = try expectedOrganizationID.map(Self.normalizedOrganizationID)
        let previousState = state
        let previousOrgID = capturedOrgId
        let previousCookies = capturedCookies
        let previousOAuthCredentials = cachedOAuthCredentials
        let previousOAuthDisabledForSession = oauthDisabledForSession
        authGeneration += 1
        let generation = authGeneration
        transition(to: .signingIn)

        do {
            // Reconnect is the person choosing which login to use. Clear every
            // trace of the stored claude.ai session (cookies and site storage),
            // or the window can adopt that session and close before they type.
            await interactiveSignInClearer()
            try checkSignInIsCurrent(generation)
            let (orgId, cookies) = try await loginWindowRunner()
            try checkSignInIsCurrent(generation)
            logger.notice("[ClaudeReconnect] signed in org=\(orgId, privacy: .public) expected=\(expected ?? "none", privacy: .public)")
            var normalizedOrganizationID = try Self.normalizedOrganizationID(orgId)
            if let expected, normalizedOrganizationID != expected {
                // One claude.ai login can belong to several organizations (for
                // example a personal Max plan and an Enterprise team). The login
                // window picks one; keep the saved one if this login reaches it.
                let reachable = await organizationLister(cookies)?
                    .compactMap { try? Self.normalizedOrganizationID($0) } ?? []
                try checkSignInIsCurrent(generation)
                guard reachable.contains(expected) else {
                    throw ClaudeWebReconnectError.organizationMismatch
                }
                normalizedOrganizationID = expected
            }

            capturedOrgId = normalizedOrganizationID
            capturedCookies = cookies
            injectCookies(cookies)
            if expected == nil {
                cachedOAuthCredentials = nil
                oauthDisabledForSession = true
            } else {
                cachedOAuthCredentials = previousOAuthCredentials
                oauthDisabledForSession = previousOAuthDisabledForSession
            }
            persistSharedAuthContext()
            setSignedOut(false)
            transition(to: .authenticated)
        } catch {
            // Reset invalidates this transaction. Neither a late success nor a
            // cancellation/mismatch rollback may resurrect its old connection.
            guard generation == authGeneration, state == .signingIn else { throw error }
            await webSessionClearer()
            guard generation == authGeneration, state == .signingIn else { throw error }
            if previousOrgID != nil {
                await webSessionRestorer(previousCookies)
                guard generation == authGeneration, state == .signingIn else { throw error }
            }
            capturedOrgId = previousOrgID
            capturedCookies = previousCookies
            cachedOAuthCredentials = previousOAuthCredentials
            oauthDisabledForSession = previousOAuthDisabledForSession
            if previousOrgID == nil {
                clearPersistedSharedAuthContext()
            } else {
                injectCookies(previousCookies)
                persistSharedAuthContext()
            }
            transition(to: previousState)
            throw error
        }
    }

    private func checkSignInIsCurrent(_ generation: Int) throws {
        try Task.checkCancellation()
        guard generation == authGeneration, state == .signingIn else {
            throw CancellationError()
        }
    }

    /// Best-effort recovery for already-enrolled installs that lose their app-side
    /// Claude state after an app replacement. This mirrors the non-UI paths used by
    /// Sign In, but never opens the login window.
    @discardableResult
    public func restoreWithoutPromptIfPossible(allowSignedOutByUser: Bool = false) async -> Bool {
        logger.notice("[ClaudeRecovery] requested state=\(String(describing: self.state), privacy: .public) allowSignedOutByUser=\(allowSignedOutByUser)")
        switch state {
        case .authenticated:
            logger.notice("[ClaudeRecovery] already authenticated")
            return true
        case .unauthenticated:
            break
        case .signedOutByUser where allowSignedOutByUser:
            break
        default:
            logger.notice("[ClaudeRecovery] skipped unsupported state=\(String(describing: self.state), privacy: .public)")
            return false
        }

        if restoreFromOAuthCredentialsForRecovery() {
            setSignedOut(false)
            transition(to: .authenticated)
            return true
        }

        logger.notice("[ClaudeRecovery] trying WebKit session probe")
        let probeResult = await withProbeTimeout(probe)
        if case .found(let orgId, let cookies) = probeResult {
            logger.notice("[ClaudeRecovery] WebKit probe found orgId=\(orgId, privacy: .public) cookies=\(cookies.count)")
            cachedOAuthCredentials = nil
            capturedOrgId = orgId
            capturedCookies = cookies
            injectCookies(cookies)
            persistSharedAuthContext()
            setSignedOut(false)
            transition(to: .authenticated)
            return true
        }

        switch probeResult {
        case .notFound:
            logger.notice("[ClaudeRecovery] WebKit probe did not find a Claude session")
        case .none:
            logger.notice("[ClaudeRecovery] WebKit probe timed out")
        case .found:
            break
        }

        logger.notice("[ClaudeRecovery] trying headless WebKit session revival")
        let headlessResult = await headlessSessionReviver()
        if case .found(let orgId, let cookies) = headlessResult {
            logger.notice("[ClaudeRecovery] headless WebKit revival found orgId=\(orgId, privacy: .public) cookies=\(cookies.count)")
            cachedOAuthCredentials = nil
            capturedOrgId = orgId
            capturedCookies = cookies
            injectCookies(cookies)
            persistSharedAuthContext()
            setSignedOut(false)
            transition(to: .authenticated)
            return true
        }

        switch headlessResult {
        case .notFound:
            logger.notice("[ClaudeRecovery] headless WebKit revival did not find a Claude session")
        case .none:
            logger.notice("[ClaudeRecovery] headless WebKit revival timed out")
        case .found:
            break
        }
        return false
    }

    // MARK: - signOut()

    /// Legal from: authenticated (real transition).
    /// No-op from: unauthenticated, signedOutByUser.
    /// Throws invalidTransition from transient states.
    public func signOut() async throws {
        switch state {
        case .unauthenticated, .signedOutByUser:
            return  // explicit no-op
        case .authenticated:
            break
        default:
            throw AuthCoordinatorError.invalidTransition(from: state)
        }

        transition(to: .signingOut)
        setSignedOut(true)
        clearAuthContext()
        await clearWKCookies()
        await verifyWKCookiesEmpty()
        transition(to: .signedOutByUser)
    }

    // MARK: - revalidateSessionAfterAuthFailure()

    /// Legal from: authenticated. Returns false from all other states (no transition).
    @discardableResult
    public func revalidateSessionAfterAuthFailure() async -> Bool {
        guard state == .authenticated else { return false }

        if restoreFromOAuthCredentials(allowKeychain: false) {
            return true
        }

        let result = await withProbeTimeout(probe)

        // Re-check: another transition (e.g. signOut) may have run while probe was in flight.
        guard state == .authenticated else { return false }

        switch result {
        case .found(_, let cookies):
            // The API just returned 401, so existing cookies are suspect: the passive
            // probe accepts long-lived cookies (lastActiveOrg) that outlive the
            // sessionKey, which would keep a dead session "authenticated" forever.
            // Only stay authenticated if the sessionKey survives a live round-trip.
            let validation = await sessionValidator(cookies)

            // Re-check: another transition may have run while validation was in flight.
            guard state == .authenticated else { return false }

            switch validation {
            case .valid(let orgId):
                cachedOAuthCredentials = nil
                capturedOrgId = orgId
                capturedCookies = cookies
                injectCookies(cookies)
                persistSharedAuthContext()
                return true
            case .indeterminate:
                // Offline or server hiccup — no verdict, so keep the session.
                // The next refresh cycle revalidates again if the 401 persists.
                logger.notice("[ClaudeCoord] revalidate: session check indeterminate; keeping session")
                return true
            case .invalid:
                logger.notice("[ClaudeCoord] revalidate: server rejected web session; signing out")
                clearAuthContext()
                transition(to: .unauthenticated)
                return false
            }
        case .notFound, .none:
            clearAuthContext()
            transition(to: .unauthenticated)
            return false
        }
    }

    // MARK: - reset()

    /// Legal from: authenticated, unauthenticated, signedOutByUser.
    /// If signingIn or signingOut is in progress, waits for it to settle first.
    public func reset() async {
        authGeneration += 1
        // The invalidated login no longer owns this state. Waiting for it would
        // strand reset until timeout because its stale completion cannot transition.
        if state == .signingIn { transition(to: .unauthenticated) }
        // Wait up to 30 seconds for any in-flight transient transition to settle.
        let deadline = Date.now.addingTimeInterval(30)
        while (state == .signingIn || state == .signingOut || state == .resetting),
              Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        guard state == .authenticated || state == .unauthenticated || state == .signedOutByUser else {
            logger.warning("[ClaudeCoord] reset: timed out waiting for in-flight transition to settle; forcing signedOutByUser")
            setSignedOut(true)
            clearAuthContext()
            transition(to: .signedOutByUser)
            return
        }

        transition(to: .resetting)
        setSignedOut(true)
        clearAuthContext()
        await clearWKCookies()
        let verified = await verifyWKCookiesEmpty()
        if !verified {
            logger.warning("[ClaudeCoord] reset: WebKit teardown could not be fully verified")
        }
        transition(to: .signedOutByUser)
    }

    // MARK: - requestContext()

    /// Called by ClaudeClient before each request.
    /// Returns the account's cookies with its orgId. Scoped clients must attach
    /// these cookies to an account-local URLSession or request header.
    /// Throws notAuthenticated if the coordinator is not in authenticated state.
    public func requestContext() async throws -> ClaudeRequestContext {
        guard state == .authenticated, let orgId = capturedOrgId else {
            throw NetworkError.notAuthenticated
        }
        injectCookies(capturedCookies)
        return ClaudeRequestContext(orgId: orgId, cookies: capturedCookies)
    }

    public func loadOAuthCredentials(allowKeychain: Bool) throws -> ClaudeOAuthCredentials {
        guard !oauthDisabledForSession else { throw ClaudeOAuthCredentialsError.notFound }

        // Recheck consent for every use, including credentials cached before the
        // user disabled reuse. File credentials and web sign-in remain independent.
        let hasKeychainConsent = keychainAccessAllowed()
        if !hasKeychainConsent { cachedOAuthCredentials = nil }

        let fileError: Error?
        do {
            let credentials = try oauthCredentialsLoader(false)
            cachedOAuthCredentials = nil
            return credentials
        } catch {
            fileError = error
        }

        if let cachedOAuthCredentials,
           !cachedOAuthCredentials.isExpired,
           cachedOAuthCredentials.hasRequiredScope {
            return cachedOAuthCredentials
        }

        guard allowKeychain && hasKeychainConsent else {
            throw fileError ?? ClaudeOAuthCredentialsError.notFound
        }

        let credentials = try oauthCredentialsLoader(true)
        cachedOAuthCredentials = credentials
        return credentials
    }

    /// Cheap non-interactive check for usable Claude Code credentials (file or
    /// Keychain). Used to decide whether retrying enrolled-session recovery has
    /// any chance of succeeding without prompting the user.
    public func hasUsableOAuthCredentials() -> Bool {
        (try? loadOAuthCredentials(allowKeychain: true)) != nil
    }

    public func invalidateCachedOAuthCredentials() {
        cachedOAuthCredentials = nil
    }

    public func disableOAuthForSession() {
        oauthDisabledForSession = true
        cachedOAuthCredentials = nil
    }

    // MARK: - Private helpers

    private func clearAuthContext() {
        cachedOAuthCredentials = nil
        capturedOrgId = nil
        capturedCookies = []
        clearPersistedSharedAuthContext()
        if accountStorageID == nil {
            for cookie in HTTPCookieStorage.shared.cookies ?? []
                where cookie.domain.contains("claude.ai") {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
    }

    private func setSignedOut(_ value: Bool) {
        if let signedOutWriter { signedOutWriter(value) }
        else if value { UserDefaults.standard.set(true, forKey: signedOutDefaultsKey) }
        else { UserDefaults.standard.removeObject(forKey: signedOutDefaultsKey) }
    }

    private func persistSharedAuthContext() {
        guard let capturedOrgId else { return }
        if let contextWriter {
            contextWriter(SharedClaudeAuthContext(orgId: capturedOrgId, cookies: capturedCookies.map(PersistedCookie.init)))
            return
        }
        if let accountStorageID {
            SharedAuthContextStore.saveClaude(
                orgId: capturedOrgId,
                cookies: capturedCookies,
                forAccountID: accountStorageID.uuidString
            )
        } else {
            SharedAuthContextStore.saveClaude(orgId: capturedOrgId, cookies: capturedCookies)
        }
    }

    private func clearPersistedSharedAuthContext() {
        if let contextWriter { contextWriter(nil); return }
        if let accountStorageID {
            SharedAuthContextStore.clearClaude(forAccountID: accountStorageID.uuidString)
        } else {
            SharedAuthContextStore.clearClaude()
        }
    }

    private func restoreFromOAuthCredentials(allowKeychain: Bool) -> Bool {
        guard (try? loadOAuthCredentials(allowKeychain: allowKeychain)) != nil else {
            return false
        }
        capturedOrgId = nil
        capturedCookies = []
        clearPersistedSharedAuthContext()
        return true
    }

    private func restoreFromOAuthCredentialsForRecovery() -> Bool {
        logger.notice("[ClaudeRecovery] trying Claude Code OAuth file")
        do {
            _ = try loadOAuthCredentials(allowKeychain: false)
            logger.notice("[ClaudeRecovery] Claude Code OAuth file usable")
            capturedOrgId = nil
            capturedCookies = []
            clearPersistedSharedAuthContext()
            return true
        } catch {
            logger.notice("[ClaudeRecovery] Claude Code OAuth file failed reason=\(Self.recoveryErrorDescription(error), privacy: .public)")
        }

        logger.notice("[ClaudeRecovery] trying Claude Code Keychain fallback")
        do {
            _ = try loadOAuthCredentials(allowKeychain: true)
            logger.notice("[ClaudeRecovery] Claude Code Keychain fallback usable")
            capturedOrgId = nil
            capturedCookies = []
            clearPersistedSharedAuthContext()
            return true
        } catch {
            logger.notice("[ClaudeRecovery] Claude Code Keychain fallback failed reason=\(Self.recoveryErrorDescription(error), privacy: .public)")
            return false
        }
    }

    private static func recoveryErrorDescription(_ error: Error) -> String {
        if let credentialsError = error as? ClaudeOAuthCredentialsError {
            switch credentialsError {
            case .notFound: return "notFound"
            case .decodeFailed: return "decodeFailed"
            case .missingOAuth: return "missingOAuth"
            case .missingAccessToken: return "missingAccessToken"
            case .expired: return "expired"
            case .missingScope: return "missingScope"
            }
        }
        return String(describing: error)
    }

    private func injectCookies(_ cookies: [HTTPCookie]) {
        guard accountStorageID == nil else { return }
        for cookie in cookies { HTTPCookieStorage.shared.setCookie(cookie) }
    }

    private func clearWKCookies() async {
        if let webSessionResetter { await webSessionResetter(); return }
        await Self.clearWebSession(for: accountStorageID)
    }

    /// A rejected Claude session needs a fresh account login, but Claude's current
    /// login page may first issue Cloudflare challenge cookies. Keep those browser
    /// verification cookies so a retry does not force the user through Turnstile
    /// again. Legacy mode also clears URLSession's global cookie jar; scoped
    /// accounts never write to that jar.
    private static func clearRejectedWebSession(for accountStorageID: UUID?) -> WebSessionClearer {
        {
            await clearWebKitCookies(for: accountStorageID, where: shouldClearBeforeSignIn)
            if accountStorageID == nil {
                clearURLSessionCookies(where: shouldClearBeforeSignIn)
            }
        }
    }

    /// Removes all claude.ai website data (cookies, local storage, IndexedDB,
    /// caches) from the account's web store, so the next login window starts
    /// signed out. The previous session is restored on cancel by the caller.
    private static func clearAllClaudeWebData(for accountStorageID: UUID?) -> WebSessionClearer {
        {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                Task { @MainActor in
                    let store = websiteDataStore(for: accountStorageID)
                    let types = WKWebsiteDataStore.allWebsiteDataTypes()
                    store.fetchDataRecords(ofTypes: types) { records in
                        let claude = records.filter { $0.displayName.contains("claude.ai") }
                        guard !claude.isEmpty else { cont.resume(); return }
                        store.removeData(ofTypes: types, for: claude) { cont.resume() }
                    }
                }
            }
            await clearWebKitCookies(for: accountStorageID) { $0.domain.contains("claude.ai") }
            if accountStorageID == nil {
                clearURLSessionCookies { $0.domain.contains("claude.ai") }
            }
        }
    }

    private static func clearWebSession(for accountStorageID: UUID?) async {
        await clearWebKitCookies(for: accountStorageID) { $0.domain.contains("claude.ai") }
        if accountStorageID == nil {
            clearURLSessionCookies { $0.domain.contains("claude.ai") }
        }
    }

    private static func restoreWebSession(for accountStorageID: UUID?) -> WebSessionRestorer {
        { cookies in
            if accountStorageID == nil {
                for cookie in cookies { HTTPCookieStorage.shared.setCookie(cookie) }
            }
            guard !cookies.isEmpty else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                Task { @MainActor in
                    let group = DispatchGroup()
                    let store = websiteDataStore(for: accountStorageID)
                    for cookie in cookies {
                        group.enter()
                        store.httpCookieStore.setCookie(cookie) { group.leave() }
                    }
                    group.notify(queue: .main) { continuation.resume() }
                }
            }
        }
    }

    private static func normalizedOrganizationID(_ value: String) throws -> String {
        guard let uuid = UUID(uuidString: value) else {
            throw ClaudeWebReconnectError.invalidOrganization
        }
        return uuid.uuidString.lowercased()
    }

    private static func clearWebKitCookies(
        for accountStorageID: UUID?,
        where shouldDelete: @escaping @Sendable (HTTPCookie) -> Bool
    ) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                let dataStore = websiteDataStore(for: accountStorageID)
                dataStore.httpCookieStore.getAllCookies { cookies in
                    let matching = cookies.filter(shouldDelete)
                    guard !matching.isEmpty else { cont.resume(); return }
                    let g = DispatchGroup()
                    for cookie in matching {
                        g.enter()
                        dataStore.httpCookieStore.delete(cookie) { g.leave() }
                    }
                    g.notify(queue: .main) { cont.resume() }
                }
            }
        }
    }

    private static func clearURLSessionCookies(
        where shouldDelete: (HTTPCookie) -> Bool
    ) {
        for cookie in HTTPCookieStorage.shared.cookies?.filter(shouldDelete) ?? [] {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    static func shouldClearBeforeSignIn(_ cookie: HTTPCookie) -> Bool {
        guard cookie.domain.contains("claude.ai") else { return false }
        return cookie.name == "sessionKey"
            || cookie.name == "lastActiveOrg"
            || cookie.name == "unified_session_manifest"
            || cookie.name.hasPrefix("__Secure-next-auth.session-token")
            || cookie.name.hasPrefix("next-auth.session-token")
    }

    @discardableResult
    private func verifyWKCookiesEmpty() async -> Bool {
        if let webSessionVerifier { return await webSessionVerifier() }
        let accountStorageID = self.accountStorageID
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            Task { @MainActor in
                Self.websiteDataStore(for: accountStorageID).httpCookieStore.getAllCookies { cookies in
                    let remaining = cookies.filter { $0.domain.contains("claude.ai") }
                    cont.resume(returning: remaining.isEmpty)
                }
            }
        }
    }

    /// Runs the probe with a 10-second timeout. Returns nil on timeout.
    ///
    /// Uses withCheckedContinuation + OSAllocatedUnfairLock rather than withTaskGroup so the
    /// timeout can win without waiting for the probe task to finish. withTaskGroup waits for
    /// ALL child tasks before returning — if the probe is stuck in a WKHTTPCookieStore
    /// getAllCookies callback that never fires (e.g. after the web content process crashes),
    /// the group hangs forever. The atomic guard here ensures the continuation is resumed
    /// exactly once regardless of which side wins.
    private func withProbeTimeout(_ probe: @escaping SessionProbe) async -> ClaudeProbeResult? {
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

    // MARK: - Login window

    private static func showLoginWindow(for accountStorageID: UUID?) -> LoginWindowRunner {
        {
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in
                    let controller = CoordLoginWindowController(accountStorageID: accountStorageID) { result in
                        continuation.resume(with: result)
                    }
                    controller.show()
                }
            }
        }
    }

    // MARK: - Default WKWebView probe

    private static func wkProbe(for accountStorageID: UUID?) -> SessionProbe {
        {
            await withCheckedContinuation { (cont: CheckedContinuation<ClaudeProbeResult, Never>) in
                Task { @MainActor in
                    Self.websiteDataStore(for: accountStorageID).httpCookieStore.getAllCookies { cookies in
                        let claudeCookies = cookies.filter { $0.domain.contains("claude.ai") }
                        Task {
                            guard let orgId = await ClaudeAuthCoordinator.resolveOrgId(from: claudeCookies) else {
                                cont.resume(returning: .notFound)
                                return
                            }
                            cont.resume(returning: .found(orgId: orgId, cookies: claudeCookies))
                        }
                    }
                }
            }
        }
    }

    private static func headlessWebSessionReviver(for accountStorageID: UUID?) -> HeadlessSessionReviver {
        {
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    let reviver = ClaudeHeadlessSessionReviver(accountStorageID: accountStorageID) { result in
                        if let result {
                            continuation.resume(returning: .found(orgId: result.orgId, cookies: result.cookies))
                        } else {
                            continuation.resume(returning: .notFound)
                        }
                    }
                    reviver.start()
                }
            }
        }
    }

    @MainActor
    private static func websiteDataStore(for accountStorageID: UUID?) -> WKWebsiteDataStore {
        accountStorageID.map(WKWebsiteDataStore.init(forIdentifier:)) ?? .default()
    }

    /// Resolves an orgId only for cookies that plausibly form a usable session.
    /// The long-lived lastActiveOrg cookie outlives the account session, so it must
    /// never be trusted on its own: without server validation an expired session
    /// keeps "authenticating" from every probe site (bootstrap, sign-in, recovery,
    /// login polling) and the app loops on 401s. lastActiveOrg is only used to
    /// pick the preferred org once the session cookies prove valid — or, when the
    /// server is unreachable, as benefit of the doubt so an offline launch
    /// doesn't visually sign the user out.
    fileprivate static func resolveOrgId(from cookies: [HTTPCookie]) async -> String? {
        let lastActiveOrg = (cookies.first(where: { $0.name == "lastActiveOrg" })?.value)
            .flatMap { $0.isEmpty ? nil : $0 }
        guard hasWebSessionCookies(cookies) else { return nil }
        switch await validateSession(cookies: cookies) {
        case .valid(let serverOrgId):
            return lastActiveOrg ?? serverOrgId
        case .invalid:
            return nil
        case .indeterminate:
            return lastActiveOrg
        }
    }

    private static func organizationsRequest(url: URL, cookies: [HTTPCookie]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        let cookieHeader = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"]
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Real session validator: proves the account session cookies are still accepted by
    /// the server. Never trusts long-lived cookies — an expired session must come
    /// back .invalid so revalidation can sign out.
    private static var liveSessionValidator: SessionValidator {
        { cookies in
            guard hasWebSessionCookies(cookies) else { return .invalid }
            return await validateSession(cookies: cookies)
        }
    }

    static func hasWebSessionCookies(_ cookies: [HTTPCookie]) -> Bool {
        cookies.contains { cookie in
            guard !cookie.value.isEmpty else { return false }
            return cookie.name == "sessionKey"
                || cookie.name == "unified_session_manifest"
                || cookie.name.hasPrefix("__Secure-next-auth.session-token")
                || cookie.name.hasPrefix("next-auth.session-token")
        }
    }

    private static func validateSession(cookies: [HTTPCookie]) async -> ClaudeSessionValidation {
        guard let url = URL(string: "https://claude.ai/api/organizations") else { return .indeterminate }
        let request = organizationsRequest(url: url, cookies: cookies)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .indeterminate }
            let status = http.statusCode
            switch status {
            case 200:
                // A 200 that doesn't decode is an interstitial (e.g. Cloudflare),
                // not proof the session is dead.
                guard let organizations = try? JSONDecoder().decode([ClaudeWebOrganization].self, from: data) else {
                    return .indeterminate
                }
                guard let orgId = ClaudeWebOrganization.preferredOrgId(in: organizations) else {
                    return .invalid
                }
                return .valid(orgId: orgId)
            case 403 where isCloudflareChallenge(response: http, data: data):
                return .indeterminate
            case 401, 403:
                return .invalid
            default:
                return .indeterminate
            }
        } catch {
            return .indeterminate
        }
    }

    private static func listOrganizations(cookies: [HTTPCookie]) async -> [String]? {
        guard let url = URL(string: "https://claude.ai/api/organizations") else { return nil }
        let request = organizationsRequest(url: url, cookies: cookies)
        guard let result = try? await URLSession.shared.data(for: request),
              (result.1 as? HTTPURLResponse)?.statusCode == 200,
              let organizations = try? JSONDecoder().decode([ClaudeWebOrganization].self, from: result.0)
        else { return nil }
        return organizations.map(\.uuid)
    }

    static func isCloudflareChallenge(response: HTTPURLResponse, data: Data) -> Bool {
        if response.value(forHTTPHeaderField: "CF-Mitigated")?.localizedCaseInsensitiveContains("challenge") == true {
            return true
        }
        guard let body = String(data: data.prefix(8_000), encoding: .utf8)?.lowercased() else {
            return false
        }
        return body.contains("challenges.cloudflare.com")
            || body.contains("cf-chl-")
            || body.contains("verify you are human")
            || body.contains("performing security verification")
    }

    @MainActor
    fileprivate static func detectOrgIdInPage(
        webView: WKWebView,
        completion: @escaping @MainActor (String?) -> Void
    ) {
        webView.callAsyncJavaScript("""
            const r = await fetch('/api/organizations', {credentials: 'include'});
            if (!r.ok) return null;
            const orgs = await r.json();
            if (!Array.isArray(orgs) || orgs.length === 0) return null;
            const chatOrg = orgs.find((org) =>
                Array.isArray(org.capabilities) &&
                org.capabilities.map((cap) => String(cap).toLowerCase()).includes('chat')
            );
            const nonApiOrg = orgs.find((org) => {
                if (!Array.isArray(org.capabilities) || org.capabilities.length === 0) return true;
                const caps = org.capabilities.map((cap) => String(cap).toLowerCase());
                return !(caps.length === 1 && caps[0] === 'api');
            });
            const org = chatOrg || nonApiOrg || orgs[0];
            return org.uuid || org.id || null;
        """, arguments: [:], in: nil, in: .page) { result in
            guard case .success(let value) = result,
                  let orgId = value as? String,
                  !orgId.isEmpty
            else {
                completion(nil)
                return
            }
            completion(orgId)
        }
    }
}

private struct ClaudeWebOrganization: Decodable {
    let uuid: String
    let capabilities: [String]?

    var normalizedCapabilities: Set<String> {
        Set((capabilities ?? []).map { $0.lowercased() })
    }

    var hasChatCapability: Bool {
        normalizedCapabilities.contains("chat")
    }

    var isAPIOnly: Bool {
        !normalizedCapabilities.isEmpty && normalizedCapabilities == ["api"]
    }

    static func preferredOrgId(in organizations: [ClaudeWebOrganization]) -> String? {
        organizations.first(where: { $0.hasChatCapability })?.uuid
            ?? organizations.first(where: { !$0.isAPIOnly })?.uuid
            ?? organizations.first?.uuid
    }
}

// MARK: - ClaudeHeadlessSessionReviver

@MainActor
private final class ClaudeHeadlessSessionReviver: NSObject {
    private var webView: WKWebView?
    private var timeoutTask: Task<Void, Never>?
    private var detectionRetryTask: Task<Void, Never>?
    private var selfRetain: ClaudeHeadlessSessionReviver?
    private var hasCompleted = false
    private let onComplete: (@MainActor ((orgId: String, cookies: [HTTPCookie])?) -> Void)
    private let accountStorageID: UUID?
    private let logger = Logger(subsystem: "ai.quota", category: "claude-coord")

    init(accountStorageID: UUID?, onComplete: @escaping (@MainActor ((orgId: String, cookies: [HTTPCookie])?) -> Void)) {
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
        webView.load(URLRequest(url: URL(string: "https://claude.ai/")!))
    }

    private func tryDetectSession() {
        guard !hasCompleted, let webView else { return }
        guard let url = webView.url,
              url.host?.contains("claude.ai") == true
        else { return }
        guard !url.path.hasPrefix("/login"),
              !url.path.hasPrefix("/magic-link"),
              !url.path.hasPrefix("/auth")
        else {
            logger.notice("[ClaudeRecovery] headless WebKit landed on auth path=\(url.path, privacy: .public)")
            return
        }

        ClaudeAuthCoordinator.detectOrgIdInPage(webView: webView) { [weak self, weak webView] orgId in
            Task { @MainActor [weak self, weak webView] in
                guard let self, !self.hasCompleted else { return }
                guard let orgId, let webView else {
                    self.scheduleDetectionRetry()
                    return
                }
                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let claudeCookies = cookies.filter { $0.domain.contains("claude.ai") }
                self.complete((orgId: orgId, cookies: claudeCookies), reason: "found")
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
                self.tryDetectSession()
            }
        }
    }

    private func complete(_ result: (orgId: String, cookies: [HTTPCookie])?, reason: String) {
        guard !hasCompleted else { return }
        hasCompleted = true
        logger.notice("[ClaudeRecovery] headless WebKit completed reason=\(reason, privacy: .public)")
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
extension ClaudeHeadlessSessionReviver: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        tryDetectSession()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        logger.notice("[ClaudeRecovery] headless WebKit navigation failed error=\(String(describing: error), privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        logger.notice("[ClaudeRecovery] headless WebKit provisional navigation failed error=\(String(describing: error), privacy: .public)")
    }
}

// MARK: - CoordLoginWindowController

/// Presents the WKWebView login window and resolves with the captured orgId and cookies,
/// or rejects if the user cancels. Internal to the coordinator.
@MainActor
private final class CoordLoginWindowController: NSObject {
    private var window: NSWindow?
    private var webView: WKWebView?
    private let popups = LoginPopupWindows()
    private let callbackReplay = LoginCallbackReplayGuard()
    private var cookieObserver: CoordCookieObserver?
    private var pollTimer: Timer?
    private var hasCompleted = false
    private var selfRetain: CoordLoginWindowController?  // keeps self alive until continuation resumes
    private let onComplete: (Result<(orgId: String, cookies: [HTTPCookie]), Error>) -> Void
    private let accountStorageID: UUID?
    private let logger = Logger(subsystem: "ai.quota", category: "claude-login")

    init(accountStorageID: UUID?, onComplete: @escaping (Result<(orgId: String, cookies: [HTTPCookie]), Error>) -> Void) {
        self.accountStorageID = accountStorageID
        self.onComplete = onComplete
    }

    func show() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = accountStorageID.map(WKWebsiteDataStore.init(forIdentifier:)) ?? .default()
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 520, height: 680), configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        self.webView = webView
        popups.onTearDown = { [weak self] popup in
            self?.callbackReplay.reset(for: ObjectIdentifier(popup))
        }

        let observer = CoordCookieObserver { [weak self] orgId, cookies in
            Task { @MainActor [weak self] in self?.complete(orgId: orgId, cookies: cookies) }
        }
        config.websiteDataStore.httpCookieStore.add(observer)
        self.cookieObserver = observer

        let win = NSWindow(contentRect: .init(x: 0, y: 0, width: 520, height: 680),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = String(localized: "Sign in to Claude", bundle: .module)
        win.contentView = webView
        win.center()
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.delegate = self
        self.window = win

        selfRetain = self  // prevent deallocation until complete() or fail() resumes the continuation
        webView.load(URLRequest(url: URL(string: "https://claude.ai/login")!))
        // Window is revealed in didFinish once the login page has settled, hiding intermediate SPA states.
        win.alphaValue = 0
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pollCookies() }
        }
    }

    private func stopPolling() { pollTimer?.invalidate(); pollTimer = nil }

    private func pollCookies() {
        guard !hasCompleted, let wv = webView else { stopPolling(); return }
        wv.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, !self.hasCompleted else { return }
            let claudeCookies = cookies.filter { $0.domain.contains("claude.ai") }
            Task { [weak self] in
                guard let orgId = await ClaudeAuthCoordinator.resolveOrgId(from: claudeCookies) else { return }
                await MainActor.run { [weak self] in
                    self?.complete(orgId: orgId, cookies: claudeCookies)
                }
            }
        }
    }

    private func complete(orgId: String, cookies: [HTTPCookie]) {
        guard !hasCompleted else { return }
        hasCompleted = true
        stopPolling()
        closePopupWindows()
        callbackReplay.resetAll()
        window?.close()
        window = nil; webView = nil; cookieObserver = nil
        let callback = onComplete
        selfRetain = nil  // allow deallocation after continuation resumes
        callback(.success((orgId: orgId, cookies: cookies)))
    }

    private func fail(with error: Error) {
        guard !hasCompleted else { return }
        hasCompleted = true
        stopPolling()
        closePopupWindows()
        callbackReplay.resetAll()
        window?.close()
        window = nil; webView = nil; cookieObserver = nil
        let callback = onComplete
        selfRetain = nil  // allow deallocation after continuation resumes
        callback(.failure(error))
    }

    fileprivate func closePopupWindows() { popups.closeAll() }

    fileprivate func hostPopup(_ popup: WKWebView, title: String) { popups.host(popup, title: title) }

    fileprivate func closePopupWindow(hosting webView: WKWebView) { popups.close(hosting: webView) }

    /// The sign-in browser and its open popups, while the sign-in is running.
    /// Anything else is a web view that has already been let go.
    fileprivate func belongsToSignIn(_ webView: WKWebView) -> Bool {
        !hasCompleted && (webView === self.webView || popups.contains(webView))
    }

    /// The replayed callback did not load, so the sign-in has stopped where
    /// it is. Offers to start it again from the sign-in page.
    fileprivate func offerToStartAgain() {
        guard !hasCompleted, let window, window.isVisible, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Couldn’t finish sign-in", bundle: .module)
        alert.addButton(withTitle: String(localized: "Try again", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, !self.hasCompleted, let webView = self.webView else { return }
            self.closePopupWindows()
            self.callbackReplay.resetAll()
            webView.load(URLRequest(url: URL(string: "https://claude.ai/login")!))
        }
    }
}

@MainActor
extension CoordLoginWindowController: WKNavigationDelegate {
    // With a Safari "Add to Dock" web app for claude.ai installed, macOS
    // hands the last step of Sign in with Apple to that app, and this window
    // never finishes. A request this window loads itself is not offered to
    // other apps, so that one navigation is cancelled and loaded again here.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // A request for a new window belongs to its popup, never to this view.
        guard navigationAction.targetFrame?.isMainFrame == true else { return .allow }
        guard belongsToSignIn(webView) else { return .cancel }
        let view = ObjectIdentifier(webView)
        let request = navigationAction.request
        var actionNavigation: AnyObject?
        if #available(macOS 27.0, *) { actionNavigation = navigationAction.mainFrameNavigation }
        // The callback is a form post: without its body there is nothing
        // worth loading again, so that request is left exactly as it was.
        let eligible = LoginCallbackReplayRule.claude.isEligible(
            url: request.url, isMainFrame: true, currentHost: callbackReplay.committedHost(for: view),
            attemptActive: !hasCompleted) && LoginCallbackReplayRule.carriesItsBody(request)
        let fingerprint = LoginCallbackReplayFingerprint(request: request)
        guard callbackReplay.verdict(for: view, fingerprint: fingerprint,
                                     actionNavigation: actionNavigation, eligible: eligible) == .replay,
              let fingerprint else { return .allow }
        // Without a navigation to track there is nothing to recognise later,
        // so the original request goes ahead as it would have.
        guard let replayed = webView.load(request) else { return .allow }
        callbackReplay.didStartReplay(for: view, navigation: replayed, fingerprint: fingerprint)
        // Never log the request itself: it carries the sign-in code.
        logger.notice("[ClaudeLogin] loading the sign-in callback in this window")
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard belongsToSignIn(webView) else { return }
        callbackReplay.navigationStarted(for: ObjectIdentifier(webView), navigation: navigation)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard belongsToSignIn(webView) else { return }
        // The replay stays tracked: a committed page can still fail to finish.
        callbackReplay.didCommit(for: ObjectIdentifier(webView), navigation: navigation, host: webView.url?.host)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailedNavigation(navigation, in: webView, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteFailedNavigation(navigation, in: webView, error: error)
    }

    /// Only the replayed callback matters here; every other failure is the
    /// page's own to show, as before.
    private func noteFailedNavigation(_ navigation: WKNavigation?, in webView: WKWebView, error: Error) {
        guard belongsToSignIn(webView) else { return }
        let view = ObjectIdentifier(webView)
        // Another navigation has taken over if one was seen starting, or if
        // the web view is still loading after this one has ended.
        let overtaken = callbackReplay.isOvertaken(for: view) || webView.isLoading
        let wasReplay = callbackReplay.navigationEnded(for: view, navigation: navigation)
        guard wasReplay else { return }
        let failure = error as NSError
        logger.notice("[ClaudeLogin] sign-in callback load failed domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public) overtaken=\(overtaken, privacy: .public)")
        guard LoginCallbackReplayFailure.needsRetry(isTrackedReplay: wasReplay, error: error, overtaken: overtaken) else { return }
        offerToStartAgain()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard belongsToSignIn(webView) else { return }
        callbackReplay.navigationEnded(for: ObjectIdentifier(webView), navigation: navigation)
        // Reveal the window the first time the page finishes loading.
        if let win = window, win.alphaValue == 0 {
            win.makeKeyAndOrderFront(nil)
            win.alphaValue = 1
            NSApp.activate(ignoringOtherApps: true)
        }
        startPolling()
        tryAPIorgDetection(webView: webView)
    }

    private func tryAPIorgDetection(webView: WKWebView) {
        guard let url = webView.url,
              url.host?.contains("claude.ai") == true,
              !url.path.hasPrefix("/login"),
              !url.path.hasPrefix("/magic-link"),
              !url.path.hasPrefix("/auth"),
              !hasCompleted
        else { return }

        ClaudeAuthCoordinator.detectOrgIdInPage(webView: webView) { [weak self, weak webView] orgId in
            guard let self, !self.hasCompleted else { return }
            guard let orgId, let webView else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                let claudeCookies = cookies.filter { $0.domain.contains("claude.ai") }
                Task { @MainActor [weak self] in
                    self?.complete(orgId: orgId, cookies: claudeCookies)
                }
            }
        }
    }
}

@MainActor
extension CoordLoginWindowController: WKUIDelegate {
    // claude.ai's "Continue with Google" runs its OAuth flow in a window.open()
    // popup (Google Identity Services, display=popup). Without hosting that
    // popup the flow dies silently and Anthropic shows a generic login error.
    // The popup shares the login webview's WKWebsiteDataStore, so the session
    // cookies it produces are visible to the existing cookie observer/polling.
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
extension CoordLoginWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        // Only the main login window cancels the flow; popup windows close
        // as part of the OAuth handshake and must not abort it.
        guard (notification.object as? NSWindow) === window else { return }
        guard !hasCompleted else { return }
        fail(with: NetworkError.notAuthenticated)
    }
}

// MARK: - CoordCookieObserver

private final class CoordCookieObserver: NSObject, WKHTTPCookieStoreObserver, @unchecked Sendable {
    private var hasFound = false
    private let onFound: @MainActor @Sendable (String, [HTTPCookie]) -> Void

    init(onFound: @MainActor @Sendable @escaping (String, [HTTPCookie]) -> Void) { self.onFound = onFound }

    func cookiesDidChange(in store: WKHTTPCookieStore) {
        store.getAllCookies { [weak self] cookies in
            Task { [weak self] in
                guard let self, !self.hasFound else { return }
                let claude = cookies.filter { $0.domain.contains("claude.ai") }
                guard let orgId = await ClaudeAuthCoordinator.resolveOrgId(from: claude) else { return }
                await MainActor.run {
                    guard !self.hasFound else { return }
                    self.hasFound = true
                    self.onFound(orgId, claude)
                }
            }
        }
    }
}

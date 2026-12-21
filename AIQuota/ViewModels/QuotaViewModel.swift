import Foundation
import AppKit
import CoreGraphics
import Network
import os
import AIQuotaKit
import MobileAccessCore
import WidgetKit

@MainActor
@Observable
final class QuotaViewModel {

    private let logger = Logger(subsystem: "ai.quota", category: "refresh")

    // MARK: - Codex (OpenAI)

    var isReadOnlyPreview = false
    private(set) var isManualRefreshing = false
    var showsManualRefreshProgress: Bool {
        isManualRefreshing || additionalAccounts.contains { $0.isManualRefreshing }
    }
    var codexTokenHistory: AIQuotaKit.CodexTokenHistory?
    var isTokenHistoryLoading = false
    var tokenHistoryUnavailable = false
    var tokenHistoryFailed = false
    private var tokenHistoryTask: Task<Void, Never>?
    private var tokenHistoryAttempt: Date?
    private var tokenHistoryGeneration = 0
    private var tokenHistoryScope = AIQuotaKit.CodexTokenHistoryScope()

    func refreshTokenHistory(force: Bool = false) {
        guard !isReadOnlyPreview, !Self.isDemoBuild, isCodexAuthenticated else { return }
        guard tokenHistoryTask == nil else { return }
        if codexTokenHistory == nil { isTokenHistoryLoading = true }
        let generation = tokenHistoryGeneration
        tokenHistoryTask = Task {
            defer {
                if generation == tokenHistoryGeneration {
                    isTokenHistoryLoading = false
                    tokenHistoryTask = nil
                }
            }
            var verifiedAccount = false
            var requestScopeID: String?
            do {
                let scopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == tokenHistoryGeneration, isCodexAuthenticated else { return }
                if tokenHistoryScope.update(scopeID: scopeID) {
                    codexTokenHistory = nil
                    tokenHistoryAttempt = nil
                    tokenHistoryUnavailable = false
                    tokenHistoryFailed = false
                }
                verifiedAccount = true
                requestScopeID = scopeID
                if !force, let attempt = tokenHistoryAttempt, Date.now.timeIntervalSince(attempt) < 900 { return }
                tokenHistoryAttempt = .now
                isTokenHistoryLoading = true
                let history = try await codexClient.fetchTokenHistory()
                let currentScopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == tokenHistoryGeneration, isCodexAuthenticated else { return }
                guard currentScopeID == scopeID, history == nil || history?.scopeID == scopeID else {
                    codexTokenHistory = nil
                    tokenHistoryAttempt = nil
                    _ = tokenHistoryScope.update(scopeID: currentScopeID)
                    return
                }
                codexTokenHistory = history
                tokenHistoryUnavailable = history == nil
                tokenHistoryFailed = false
            } catch {
                let currentScopeID = try? await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == tokenHistoryGeneration else { return }
                if !verifiedAccount || requestScopeID == nil || currentScopeID != requestScopeID {
                    codexTokenHistory = nil
                    tokenHistoryAttempt = nil
                }
                tokenHistoryFailed = true
            }
        }
    }

    private func clearTokenHistory() {
        tokenHistoryGeneration += 1
        tokenHistoryScope = AIQuotaKit.CodexTokenHistoryScope()
        tokenHistoryTask?.cancel()
        tokenHistoryTask = nil
        codexTokenHistory = nil
        tokenHistoryAttempt = nil
        isTokenHistoryLoading = false
        tokenHistoryUnavailable = false
        tokenHistoryFailed = false
    }

    var codexUsageHistory: CodexUsageHistory?
    var isUsageHistoryLoading = false
    var usageHistoryFailed = false
    private var usageHistoryTask: Task<Void, Never>?
    private var usageHistoryAttempt: Date?
    private var usageHistoryGeneration = 0
    private var usageHistoryScope = AIQuotaKit.CodexTokenHistoryScope()

    func refreshUsageHistory(force: Bool = false) {
        guard !isReadOnlyPreview, !Self.isDemoBuild, isCodexAuthenticated else { return }
        guard usageHistoryTask == nil else { return }
        if codexUsageHistory == nil { isUsageHistoryLoading = true }
        let generation = usageHistoryGeneration
        usageHistoryTask = Task {
            defer {
                if generation == usageHistoryGeneration {
                    isUsageHistoryLoading = false
                    usageHistoryTask = nil
                }
            }
            var verifiedAccount = false
            var requestScopeID: String?
            do {
                let scopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == usageHistoryGeneration, isCodexAuthenticated else { return }
                if usageHistoryScope.update(scopeID: scopeID) {
                    codexUsageHistory = nil
                    usageHistoryAttempt = nil
                    usageHistoryFailed = false
                }
                verifiedAccount = true
                requestScopeID = scopeID
                if !force, let attempt = usageHistoryAttempt, Date.now.timeIntervalSince(attempt) < 900 { return }
                usageHistoryAttempt = .now
                isUsageHistoryLoading = true
                let history = try await codexClient.fetchUsageHistory()
                let currentScopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == usageHistoryGeneration, isCodexAuthenticated else { return }
                guard currentScopeID == scopeID else {
                    codexUsageHistory = nil
                    usageHistoryAttempt = nil
                    _ = usageHistoryScope.update(scopeID: currentScopeID)
                    return
                }
                codexUsageHistory = history
                usageHistoryFailed = false
            } catch {
                let currentScopeID = try? await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == usageHistoryGeneration else { return }
                if !verifiedAccount || requestScopeID == nil || currentScopeID != requestScopeID {
                    codexUsageHistory = nil
                    usageHistoryAttempt = nil
                }
                usageHistoryFailed = true
            }
        }
    }

    private func clearUsageHistory() {
        usageHistoryGeneration += 1
        usageHistoryScope = AIQuotaKit.CodexTokenHistoryScope()
        usageHistoryTask?.cancel()
        usageHistoryTask = nil
        codexUsageHistory = nil
        usageHistoryAttempt = nil
        isUsageHistoryLoading = false
        usageHistoryFailed = false
    }

    var codexUsage: CodexUsage?
    var codexAutoReload: CodexAutoReload?
    var isCodexLoading = false
    var codexError: NetworkError?
    private(set) var isCodexRestorationRetryable = false

    let codexCoordinator: CodexAuthCoordinator
    private let codexClient: OpenAIClient

    // MARK: - Claude

    var claudeUsage: ClaudeUsage?
    var isClaudeLoading = false
    var claudeError: NetworkError?

    var claudeEnterpriseSpend: ScopedClaudeEnterpriseSpend?
    var claudeEnterpriseSkills: ScopedClaudeEnterpriseSkills?
    var isClaudeSpendLoading = false
    var isClaudeSkillsLoading = false
    var claudeSpendFailed = false
    var claudeSkillsFailed = false
    var isClaudeEnterpriseReconnectLoading = false
    private(set) var claudeEnterpriseReconnectRequired = false
    private var claudeEnterpriseReconnectExpectedOrganizationID: String?
    private var claudeEnterpriseReconnectPromptPolicy = ClaudeEnterpriseReconnectPromptPolicy()
    var isClaudeEnterpriseReconnectPromptPresented: Bool {
        claudeEnterpriseReconnectPromptPolicy.isPresented
    }
    private var claudeDetailScopeID: String?
    private var claudeDetailAllowanceSource: ClaudeUsage.Source?
    private var claudeSpendTask: Task<Void, Never>?
    private var claudeSkillsTask: Task<Void, Never>?
    private var claudeSpendAttempt: Date?
    private var claudeSkillsAttempt: Date?
    private var claudeDetailGeneration = 0

    /// Additional accounts keep their own coordinators, snapshots, and refresh state.
    /// The original coordinator for each provider remains the legacy connection.
    var additionalAccounts: [AdditionalAccountSession] = []

    var hasAdditionalAccounts: Bool { !additionalAccounts.isEmpty }

    func primaryAccount(for provider: ServiceType) -> ConnectedAccount? {
        AccountRegistry.accounts(for: provider).first { $0.connectionKind == .legacyPrimary }
    }

    private func ensurePrimaryAccount(for provider: ServiceType, selectNewAccount: Bool = true) {
        guard primaryAccount(for: provider) == nil else { return }
        let existingIDs = AccountRegistry.accounts().map(\.id)
        let account = AccountRegistry.upsert(
            provider: provider,
            displayLabel: "Personal",
            authSource: .webSession,
            connectionKind: .legacyPrimary,
            labelExplicitlyNamed: false
        )
        if selectNewAccount {
            settings.registerMenuBarAccount(id: account.id, existingAccountIDs: existingIDs)
            saveSettings()
        }
        if AccountRegistry.selectedAccountID(for: provider) == nil {
            AccountRegistry.selectAccount(id: account.id, for: provider)
        }
    }

    private func initializeMenuBarAccountsIfNeeded() {
        guard settings.menuBarAccountIDs == nil else { return }
        let primary = AccountRegistry.orderedAccounts().filter {
            $0.connectionKind == .legacyPrimary && enrolledServices.contains($0.provider)
        }
        let preferred: [ConnectedAccount]
        if settings.menuBarDisplayMode == .both {
            preferred = [.codex, .claude].compactMap { service in
                primary.first { $0.provider == service }
            }
        } else {
            preferred = primary.filter { $0.provider == settings.menuBarService }
        }
        let selected = Array((preferred.isEmpty ? primary : preferred).prefix(2).map(\.id))
        guard !selected.isEmpty else { return }
        settings.menuBarAccountIDs = selected
        SharedDefaults.saveSettings(settings)
    }

    private func nameFromConnectedPlan(for provider: ServiceType, accountID: String, plan: String?) -> String {
        AccountNameSuggestion.make(
            service: provider == .codex ? "Codex" : "Claude",
            plan: plan,
            existingLabels: AccountRegistry.accounts(for: provider).filter { $0.id != accountID }.map(\.displayLabel)
        )
    }

    /// Explains why an add-account attempt ended without a new account.
    var connectAccountNotice: String?

    /// Connect and fetch this account's plan before offering its name in onboarding or Settings.
    func connectAccount(for provider: ServiceType) async -> ConnectedAccount? {
        guard !isReadOnlyPreview, !Self.isDemoBuild else { return nil }
        if primaryAccount(for: provider) == nil {
            if provider == .codex { await signIn() } else { await signInClaude() }
            // The auth-state observer can start the first refresh before signIn's
            // refresh call. Wait for that request too, so naming sees its plan.
            while provider == .codex ? isCodexLoading : isClaudeLoading {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return nil }
            }
            let authenticated = provider == .codex ? isCodexAuthenticated : isClaudeAuthenticated
            guard authenticated, !Task.isCancelled else { return nil }
            ensurePrimaryAccount(for: provider)
            guard let account = primaryAccount(for: provider) else { return nil }
            let plan = provider == .codex ? codexUsage?.displayPlan : claudeUsage?.planDisplayName
            renameAccount(id: account.id, to: nameFromConnectedPlan(for: provider, accountID: account.id, plan: plan), explicitlyNamed: false)
            return AccountRegistry.account(id: account.id)
        } else {
            return await addAccount(for: provider)
        }
    }

    private func addAccount(for provider: ServiceType) async -> ConnectedAccount? {
        await bindPrimaryIdentity(for: provider)
        let existingIDs = AccountRegistry.accounts().map(\.id)
        let account = AccountRegistry.upsert(
            provider: provider,
            displayLabel: AccountNameSuggestion.make(
                service: provider == .codex ? "Codex" : "Claude", plan: nil,
                existingLabels: AccountRegistry.accounts(for: provider).map(\.displayLabel)
            ),
            authSource: .webSession,
            labelExplicitlyNamed: false
        )
        settings.registerMenuBarAccount(id: account.id, existingAccountIDs: existingIDs)
        saveSettings()
        let session = AdditionalAccountSession(account: account)
        additionalAccounts.append(session)
        await session.signIn()
        guard session.isAuthenticated, session.account.workspaceID != nil, !Task.isCancelled else {
            // Never keep a card that did not finish connecting. A duplicate
            // would otherwise sit beside the original as "Couldn't load allowance".
            if session.isDuplicateIdentity {
                connectAccountNotice = provider == .codex
                    ? String(localized: "That Codex account is already connected.")
                    : String(localized: "That Claude account is already connected.")
            }
            await removeAccount(id: account.id)
            return nil
        }
        let plan = provider == .codex ? session.codexUsage?.displayPlan : session.claudeUsage?.planDisplayName
        renameAccount(id: account.id, to: nameFromConnectedPlan(for: provider, accountID: account.id, plan: plan), explicitlyNamed: false)
        startAutoRefresh(immediateRefresh: false)
        return AccountRegistry.account(id: account.id)
    }

    func saveConnectedAccount(id: String, name: String, showInMenuBar: Bool?) {
        renameAccount(id: id, to: name)
        if let showInMenuBar {
            var ids = settings.menuBarAccountIDs ?? []
            ids.removeAll { $0 == id }
            if showInMenuBar { ids.append(id) }
            settings.menuBarAccountIDs = ids
            saveSettings()
        }
    }

    private func bindPrimaryIdentity(for provider: ServiceType) async {
        guard var account = primaryAccount(for: provider) else { return }
        let identity: String?
        switch provider {
        case .codex:
            identity = try? await codexCoordinator.accessContext().accountID
        case .claude:
            identity = try? await claudeCoordinator.requestContext().orgId
        }
        guard let identity, !identity.isEmpty else { return }
        // Bind only an unbound primary, and never to an identity another
        // connection already owns. Overwriting a bound Claude primary with the
        // org its web session happens to resolve to now (lastActiveOrg can
        // point at a work organization) would rebind the personal account to
        // another account's data.
        guard account.workspaceID == nil,
              !AccountRegistry.accounts(for: provider).contains(where: {
                  $0.id != account.id && $0.workspaceID == identity
              }) else { return }
        account.workspaceID = identity
        account.updatedAt = .now
        AccountRegistry.save(account)
    }

    func reconnectAccount(id: String) async {
        guard let session = additionalAccounts.first(where: { $0.id == id }) else { return }
        await session.signIn()
        if session.isAuthenticated { startAutoRefresh(immediateRefresh: false) }
    }

    func recoveryAction(for account: ConnectedAccount) -> AccountRecoveryAction {
        if account.connectionKind == .isolated {
            return additionalAccounts.first { $0.id == account.id && $0.provider == account.provider }?.recoveryAction ?? .reconnect
        }
        if account.provider == .codex, isCodexRestorationRetryable, codexState == .unauthenticated { return .retry }
        return AccountRecoveryAction.resolve(
            authenticated: account.provider == .codex ? isCodexAuthenticated : isClaudeAuthenticated,
            error: account.provider == .codex ? codexError : claudeError)
    }

    /// User-invoked only. An additional connection must never fall back to the
    /// primary provider's sign-in route, even if its session was removed.
    func reconnect(_ account: ConnectedAccount) async {
        if account.connectionKind == .isolated {
            await reconnectAccount(id: account.id)
        } else if account.provider == .codex {
            await signIn()
        } else {
            await signInClaude()
        }
    }

    func signOutAccount(id: String) async {
        guard let session = additionalAccounts.first(where: { $0.id == id }) else { return }
        await session.signOut()
        if !isCodexAuthenticated && !isClaudeAuthenticated && !isCodexRestorationRetryable &&
            !additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }) {
            stopAutoRefresh()
        }
    }

    func removeAccount(id: String) async {
        guard let session = additionalAccounts.first(where: { $0.id == id }) else { return }
        await session.signOut()
        AccountRegistry.remove(id: id)
        await QuotaInsightStore.shared.remove(accountID: id)
        additionalAccounts.removeAll { $0.id == id }
        if var selected = settings.menuBarAccountIDs, selected.contains(id) {
            selected.removeAll { $0 == id }
            settings.menuBarAccountIDs = selected
            saveSettings()
        }
        if !isCodexAuthenticated && !isClaudeAuthenticated && !isCodexRestorationRetryable &&
            !additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }) {
            stopAutoRefresh()
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func renameAccount(id: String, to rawName: String, explicitlyNamed: Bool = true) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var account = AccountRegistry.account(id: id) else { return }
        // Automatic plan suggestions must never become aliases or overwrite one.
        guard explicitlyNamed || account.labelExplicitlyNamed == false else { return }
        account.displayLabel = name
        account.labelExplicitlyNamed = explicitlyNamed
        account.updatedAt = .now
        AccountRegistry.save(account)
        additionalAccounts.first { $0.id == id }?.updateAccount(account)
        WidgetCenter.shared.reloadAllTimelines()
    }

    let claudeCoordinator: ClaudeAuthCoordinator
    private let claudeClient: ClaudeClient

    // MARK: - Auth state (derived from coordinator streams)

    var claudeState: AuthState = .unknown
    var codexState:  AuthState = .unknown

    var isClaudeAuthenticated: Bool { claudeState == .authenticated }
    var isCodexAuthenticated:  Bool { codexState  == .authenticated }
    var isCodexRecovering: Bool { isCodexRecoveryPending || codexState == .unknown || codexState == .restoringSession || codexState == .signingIn }
    var isClaudeRecovering: Bool { isClaudeRecoveryPending || claudeState == .unknown || claudeState == .restoringSession }
    var isRestoringSession: Bool {
        isCodexRecovering || isClaudeRecovering
    }

    private let resetCoordinator: AppResetCoordinator

    // MARK: - Shared state

    var settings: AppSettings = SharedDefaults.loadSettings() {
        didSet {
            // Covers the Settings picker and Reset AIQuota (back to System).
            if settings.appearance != oldValue.appearance { settings.appearance.apply() }
        }
    }
    private var lastSavedSettings: AppSettings = SharedDefaults.loadSettings()
    /// Which service's panel is visible in the popover.
    var activeService: ServiceType = .codex

    // MARK: - Enrollment

    /// Persisted in SharedDefaults (app-group) so the widget can read it.
    /// Populated from first successful sign-in; cleared only on explicit Sign Out or reset.
    var enrolledServices: Set<ServiceType> = SharedDefaults.loadEnrolledServices()

    var isCodexEnrolled: Bool { enrolledServices.contains(.codex) }
    var isClaudeEnrolled: Bool { enrolledServices.contains(.claude) }
    private var isCodexRecoveryPending = false
    private var isClaudeRecoveryPending = false
    /// Set when enrolled-session recovery definitively failed (all sources
    /// rejected). Blocks popover-open recovery retries — which would just replay
    /// the same spinner — until fresh Claude Code credentials appear or the user
    /// signs in.
    private var claudeRecoveryExhausted = false

    // MARK: - Onboarding

    /// True if the user has never completed the onboarding wizard.
    var shouldShowOnboarding: Bool {
        !UserDefaults.standard.bool(forKey: "onboarding.v1.hasCompleted")
            && !onboardingTriggeredThisSession
    }

    /// Set to true after the window has been opened once per session,
    /// so clicking the menu bar icon repeatedly doesn't re-open it.
    private(set) var onboardingTriggeredThisSession = false

    private var hasCompletedOnboarding: Bool {
        UserDefaults.standard.bool(forKey: "onboarding.v1.hasCompleted")
    }

    func markOnboardingTriggered() {
        onboardingTriggeredThisSession = true
    }

    func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: "onboarding.v1.hasCompleted")
        onboardingTriggeredThisSession = true
        trackAnalytics(
            "onboarding_completed",
            extraParams: [
                "completed_from": "guided_setup",
                "has_connected_service": boolString(!enrolledServices.isEmpty)
            ]
        )
    }

    /// "codex", "claude", "both", or "none" — used as an analytics param.
    var analyticsServicesParam: String {
        switch enrolledServices.count {
        case 0:  return "none"
        case 1:  return enrolledServices.first!.rawValue
        default: return "both"
        }
    }

    var analyticsContextParams: [String: String] {
        [
            "services": analyticsServicesParam,
            "service_count": String(enrolledServices.count),
            "active_service": activeService.rawValue,
            "menu_bar_service": settings.menuBarService.rawValue,
            "menu_bar_display": settings.menuBarDisplayMode.rawValue,
            "notifications_enabled": boolString(settings.notifications.enabled),
            "onboarding_completed": boolString(hasCompletedOnboarding)
        ]
    }

    func recordDailyActiveIfNeeded() {
        let today = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        let key = "analytics.lastActiveDate"
        guard UserDefaults.standard.string(forKey: key) != today else { return }
        UserDefaults.standard.set(today, forKey: key)
        trackAnalytics("app_active", extraParams: ["surface": "popover"])
    }

    func resetOnboardingForReplay() {
        // Called from Settings "Guided Setup…" button — lets the user re-run
        // the wizard without wiping any auth or settings state.
        onboardingTriggeredThisSession = false
    }

    /// Full reset: signs out all services, clears cached data, resets settings
    /// and onboarding state — the app behaves exactly like a fresh install.
    func resetToNewUser() async {
        clearTokenHistory()
        clearUsageHistory()
        clearClaudeEnterpriseDetails()
        // Step 1: stop refresh and await quiescence.
        // Capture the task reference *before* stopAutoRefresh() sets refreshTask = nil,
        // otherwise the await below is always a no-op.
        let inFlight = refreshTask
        stopAutoRefresh()
        await inFlight?.value  // actually suspends until the in-flight refresh completes

        for account in additionalAccounts {
            await account.signOut()
        }
        additionalAccounts.removeAll()
        for account in AccountRegistry.accounts() {
            AccountRegistry.remove(id: account.id)
        }

        // Step 2: auth reset
        let result = await resetCoordinator.reset()
        await NotificationManager.shared.clearResetHistory(for: .codex)
        await NotificationManager.shared.clearResetHistory(for: .claude)
        if !result.warnings.isEmpty {
            logger.warning("[Reset] warnings: \(result.warnings.joined(separator: "; "))")
        }

        // Step 3: product state reset (only after auth reset completes)
        await QuotaInsightStore.shared.clear()
        claudeUsage     = nil
        codexUsage      = nil
        codexAutoReload = nil
        SharedDefaults.clearUsage()
        if let account = primaryAccount(for: .codex) {
            SharedDefaults.clearUsage(forAccountID: account.id)
        }
        SharedDefaults.clearClaudeUsage()
        if let account = primaryAccount(for: .claude) {
            SharedDefaults.clearClaudeUsage(forAccountID: account.id)
        }
        SharedDefaults.clearCodexSourceAttempts()
        SharedDefaults.clearClaudeSourceAttempts()
        settings = .default
        UserDefaults.standard.removeObject(forKey: ClaudeOAuthKeychainReader.consentDefaultsKey)
        // Persist settings directly — calling saveSettings() would invoke startAutoRefresh(),
        // which must not fire while the auth coordinators are still in the resetting state.
        SharedDefaults.saveSettings(settings)
        enrolledServices = []
        SharedDefaults.clearEnrolledServices()
        UserDefaults.standard.removeObject(forKey: "onboarding.v1.hasCompleted")
        onboardingTriggeredThisSession = false
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Backward-compatible aliases (used by MenuBarIconView / AIQuotaApp)

    var usage: CodexUsage? { codexUsage }
    var isLoading: Bool {
        isCodexLoading || isClaudeLoading || additionalAccounts.contains(where: { $0.isLoading })
    }
    var error: NetworkError? {
        get { codexError }
        set { codexError = newValue }
    }
    var isAuthenticated: Bool { isCodexAuthenticated }

    // MARK: - Last refreshed

    var lastRefreshedAt: Date?

    // MARK: - Private

    private var refreshTask: Task<Void, Never>?
    /// Incremented on each manual refresh so the previous task's `defer` doesn't
    /// clear `isLoading` after the new request has already started.
    private var codexRefreshGeneration = 0
    private var claudeRefreshGeneration = 0

    /// Tracks whether the last known network path was unsatisfied so we can
    /// detect a transition back online and refresh immediately.
    private var wasOffline = false
    /// Set to true once NWPathMonitor fires its first update. Prevents false-positive
    /// "No network connection" banners at launch before the monitor has settled.
    private var pathMonitorReady = false
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "ai.quota.pathmonitor")
    private var appLifecycleObservers: [NSObjectProtocol] = []
    private var workspaceLifecycleObservers: [NSObjectProtocol] = []
    private let popoverOpenRefreshMinimumInterval: TimeInterval = 30
    private let recentServiceActivityDuration: TimeInterval = 10 * 60
    private var lastServiceActivityAt: Date?

    // MARK: - Init

    init(readOnlyPreview: Bool = false) {
        let claude = ClaudeAuthCoordinator()
        let codex  = CodexAuthCoordinator()

        self.claudeCoordinator = claude
        self.codexCoordinator  = codex
        self.claudeClient      = ClaudeClient(coordinator: claude)
        self.codexClient       = OpenAIClient(coordinator: codex)
        self.resetCoordinator  = AppResetCoordinator(claude: claude, codex: codex)
        #if DEBUG
        isReadOnlyPreview = readOnlyPreview
        if readOnlyPreview { return }
        #endif
        Task { await QuotaInsightStore.shared.prepare() }
        AccountRegistry.migrateLegacyAccountsIfNeeded()
        for provider in enrolledServices { ensurePrimaryAccount(for: provider, selectNewAccount: false) }
        self.additionalAccounts = AccountRegistry.accounts()
            .filter { $0.connectionKind == .isolated }
            .map(AdditionalAccountSession.init(account:))
        initializeMenuBarAccountsIfNeeded()
        self.isCodexRecoveryPending = enrolledServices.contains(.codex)
        self.isClaudeRecoveryPending = enrolledServices.contains(.claude)

        #if !DEMO_MODE
        // Load cached data immediately
        if let account = primaryAccount(for: .codex), let identity = account.workspaceID,
           let cached = SharedDefaults.loadCachedUsage(forAccountID: account.id), cached.accountID == identity {
            codexUsage = cached
        }
        claudeUsage = SharedDefaults.loadCachedClaudeUsage()

        // Normalise any mixed per-threshold notification state from pre-consolidation builds.
        // OR-resolves each group (any=true → all-true) so aggregate toggles always see
        // a clean on/off state from the first render.
        let preNorm = settings
        settings.notifications.normalizeThresholds()
        if settings != preNorm { SharedDefaults.saveSettings(settings) }

        // Observe coordinator state streams and drive UI state + auto-refresh.
        Task { [weak self] in
            guard let self else { return }
            for await state in claudeCoordinator.stateStream {
                await MainActor.run {
                    self.claudeState = state
                    if state == .signingIn || state == .signingOut || state == .resetting {
                        self.claudeRefreshGeneration += 1
                        self.isClaudeLoading = false
                    }
                    // Auto-enroll on first successful auth (handles migration from pre-enrollment builds)
                    if state == .authenticated && !self.enrolledServices.contains(.claude) {
                        self.enrolledServices.insert(.claude)
                        SharedDefaults.enrollService(.claude)
                        self.trackServiceConnected(.claude)
                    }
                    if state == .authenticated {
                        self.ensurePrimaryAccount(for: .claude)
                        self.initializeMenuBarAccountsIfNeeded()
                        self.claudeRecoveryExhausted = false
                        if self.refreshTask == nil {
                            self.startAutoRefresh()
                        }
                    }
                    // Expiration needs recovery, not deletion of the last reading.
                    // Explicit sign-out still clears account data as before.
                    if state == .signedOutByUser {
                        self.clearClaudeUsageSnapshot()
                    }
                }
            }
        }
        Task { [weak self] in
            guard let self else { return }
            for await state in codexCoordinator.stateStream {
                await MainActor.run {
                    self.codexState = state
                    if state == .authenticated || state == .signedOutByUser { self.isCodexRestorationRetryable = false }
                    if state == .authenticated && !self.enrolledServices.contains(.codex) {
                        self.enrolledServices.insert(.codex)
                        SharedDefaults.enrollService(.codex)
                        self.trackServiceConnected(.codex)
                    }
                    if state == .authenticated {
                        self.ensurePrimaryAccount(for: .codex)
                        self.initializeMenuBarAccountsIfNeeded()
                    }
                    if state == .authenticated && self.refreshTask == nil {
                        self.startAutoRefresh()
                    }
                    if state == .signedOutByUser {
                        self.clearCodexUsageSnapshot()
                    }
                }
            }
        }

        // Request notification permission on launch
        if settings.notifications.enabled {
            Task { await NotificationManager.shared.requestPermission() }
        }

        // Start path monitor first so currentPath is valid before the first fetch
        startPathMonitor()
        startLifecycleObservers()

        // Bootstrap both coordinators, then repair enrolled Claude installs that
        // lost app-side state but still have usable Claude Code credentials.
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.claudeCoordinator.bootstrap() }
                group.addTask { await self.codexCoordinator.bootstrap() }
                for account in self.additionalAccounts {
                    group.addTask { await account.bootstrap() }
                }
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.restoreEnrolledCodexIfNeeded() }
                group.addTask { await self.restoreEnrolledClaudeIfNeeded() }
            }
            if self.additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }),
               self.refreshTask == nil {
                self.startAutoRefresh()
            }
        }
        #endif
    }

    private func restoreEnrolledCodexIfNeeded() async {
        logger.notice("[CodexRecovery] viewModel start enrolled=\(self.isCodexEnrolled) state=\(String(describing: self.codexState), privacy: .public)")
        defer {
            isCodexRecoveryPending = false
            logger.notice("[CodexRecovery] viewModel finished pending=false state=\(String(describing: self.codexState), privacy: .public)")
        }
        guard isCodexEnrolled else {
            logger.notice("[CodexRecovery] viewModel skipped not enrolled")
            return
        }
        let generation = codexRefreshGeneration
        let restored = await codexCoordinator.restoreWithoutPromptIfPossible()
        let state = await codexCoordinator.state
        let retryable = await codexCoordinator.hasRetryableRestoration
        let failure = await codexCoordinator.restorationFailure
        guard generation == codexRefreshGeneration, !Task.isCancelled else { return }
        codexState = state
        isCodexRestorationRetryable = retryable
        guard restored else {
            logger.notice("[CodexRecovery] viewModel restore failed")
            codexError = failure
            if retryable {
                if refreshTask == nil { startAutoRefresh(immediateRefresh: false) }
            } else {
                clearCodexUsageSnapshot(clearPersistedUsage: false)
            }
            return
        }

        logger.notice("[CodexRecovery] viewModel restore succeeded")
        codexState = .authenticated
        codexError = nil
        await refreshCodex()
        if refreshTask == nil { startAutoRefresh() }
    }

    private func restoreEnrolledClaudeIfNeeded() async {
        logger.notice("[ClaudeRecovery] viewModel start enrolled=\(self.isClaudeEnrolled) state=\(String(describing: self.claudeState), privacy: .public)")
        defer {
            isClaudeRecoveryPending = false
            logger.notice("[ClaudeRecovery] viewModel finished pending=false state=\(String(describing: self.claudeState), privacy: .public)")
        }
        guard isClaudeEnrolled else {
            logger.notice("[ClaudeRecovery] viewModel skipped not enrolled")
            return
        }
        guard await claudeCoordinator.restoreWithoutPromptIfPossible(allowSignedOutByUser: true) else {
            logger.notice("[ClaudeRecovery] viewModel restore failed")
            claudeRecoveryExhausted = true
            clearClaudeUsageSnapshot()
            return
        }

        logger.notice("[ClaudeRecovery] viewModel restore succeeded")
        claudeRecoveryExhausted = false
        claudeState = .authenticated
        claudeError = nil
        await refreshClaude()
        if refreshTask == nil { startAutoRefresh() }
    }

    private func clearCodexUsageSnapshot(clearPersistedUsage: Bool = true) {
        clearTokenHistory()
        clearUsageHistory()
        codexUsage = nil
        codexAutoReload = nil
        if clearPersistedUsage {
            SharedDefaults.clearUsage()
            if let account = primaryAccount(for: .codex) {
                SharedDefaults.clearUsage(forAccountID: account.id)
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        // Discarding the snapshot means any in-flight refresh is doomed — kill its
        // spinner too, so a definitive auth rejection can't leave stale loading UI.
        codexRefreshGeneration += 1
        isCodexLoading = false
    }

    private func clearClaudeUsageSnapshot() {
        clearClaudeEnterpriseDetails()
        claudeUsage = nil
        SharedDefaults.clearClaudeUsage()
        if let account = primaryAccount(for: .claude) {
            SharedDefaults.clearClaudeUsage(forAccountID: account.id)
        }
        WidgetCenter.shared.reloadAllTimelines()
        claudeRefreshGeneration += 1
        isClaudeLoading = false
    }

    // MARK: - Network path monitor

    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let isNowSatisfied = path.status == .satisfied
            DispatchQueue.main.async {
                let isFirstFire = !self.pathMonitorReady
                self.pathMonitorReady = true
                if isFirstFire || !isNowSatisfied {
                    self.logger.info("[PathMonitor] status=\(isNowSatisfied ? "satisfied" : "unsatisfied") firstFire=\(isFirstFire)")
                }
                if isNowSatisfied {
                    // Always clear stale network-unavailable banners when path is
                    // satisfied — catches the launch-time false-positive where the
                    // first fetch fails before the monitor has run even once.
                    if case .networkUnavailable = self.codexError  { self.codexError  = nil }
                    if case .networkUnavailable = self.claudeError { self.claudeError = nil }
                    if self.wasOffline {
                        // Came back online — resume the loop with a fresh fetch so
                        // Auto mode can ramp back up immediately.
                        self.wasOffline = false
                        self.restartAutoRefresh(immediateRefresh: true)
                    }
                } else {
                    self.wasOffline = true
                    self.restartAutoRefresh(immediateRefresh: false)
                }
            }
        }
        pathMonitor.start(queue: pathMonitorQueue)
    }

    private func startLifecycleObservers() {
        let notificationCenter = NotificationCenter.default
        appLifecycleObservers.append(
            notificationCenter.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.restartAutoRefresh(immediateRefresh: true)
                }
            }
        )
        appLifecycleObservers.append(
            notificationCenter.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.restartAutoRefresh(immediateRefresh: false)
                }
            }
        )
        appLifecycleObservers.append(
            notificationCenter.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let shouldRefreshNow = !ProcessInfo.processInfo.isLowPowerModeEnabled
                    self.restartAutoRefresh(immediateRefresh: shouldRefreshNow)
                }
            }
        )

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceLifecycleObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.restartAutoRefresh(immediateRefresh: true)
                }
            }
        )
        workspaceLifecycleObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.restartAutoRefresh(immediateRefresh: false)
                }
            }
        )
    }

    /// Returns true only for URLErrors that indicate genuine connectivity loss,
    /// as opposed to transient server/SSL/timeout errors that don't mean the
    /// device is actually offline.
    private func isConnectivityError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .dnsLookupFailed,
             .cannotFindHost,
             .cannotConnectToHost,
             .internationalRoamingOff,
             .callIsActive,
             .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    // MARK: - Refresh

    /// Demo builds never fetch real usage — the DemoDriver scripts all data,
    /// and a live fetch (launch recovery, auto-refresh, wake, manual button)
    /// would overwrite its frames.
    private static var isDemoBuild: Bool {
        #if DEMO_MODE
        true
        #else
        false
        #endif
    }

    func refresh() async {
        // Refresh each account through its own coordinator and cache.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.refreshCodex() }
            group.addTask { await self.refreshClaude() }
            for account in additionalAccounts {
                group.addTask { await account.refresh() }
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func refreshCodex() async {
        guard !Self.isDemoBuild else { return }
        guard !isCodexLoading else { return }
        let gen = codexRefreshGeneration
        isCodexLoading = true
        defer { if codexRefreshGeneration == gen { isCodexLoading = false } }
        if !isCodexAuthenticated {
            // Reconcile from the coordinator: a superseded startup task may
            // have discarded its UI snapshot while restoration was finishing.
            _ = await codexCoordinator.retryTransientRestorationIfNeeded()
            let state = await codexCoordinator.state
            let retryable = await codexCoordinator.hasRetryableRestoration
            let failure = await codexCoordinator.restorationFailure
            guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
            codexState = state
            isCodexRestorationRetryable = retryable
            codexError = failure
        }
        guard isCodexAuthenticated, !Task.isCancelled else { return }
        refreshTokenHistory()
        let previousPlan = codexUsage?.planType
        codexError = nil

        do {
            async let usageResult      = codexClient.fetchUsage()
            async let autoReloadResult = codexClient.fetchAutoReload()
            async let bonusSpendResult = codexClient.fetchBonusCreditsSpentThisMonth()

            var result = try await usageResult
            if result.monthlyBudget == nil, result.reportedWindowShape == nil,
               let budget = try? await codexClient.fetchMemberMonthlyUsage().monthlyBudget {
                result = result.withMonthlyBudget(budget)
            }

            guard gen == codexRefreshGeneration, isCodexAuthenticated, !Task.isCancelled else { return }
            // Auto-reload fetch: fail-open — errors leave codexAutoReload at its previous value
            // so the credit-warning treatment never regresses due to an auxiliary endpoint hiccup.
            if let reloadData = try? await autoReloadResult {
                guard gen == codexRefreshGeneration, isCodexAuthenticated, !Task.isCancelled else { return }
                codexAutoReload = reloadData
            } else {
                logger.info("[CodexRefresh] auto-reload fetch failed — leaving codexAutoReload unchanged")
            }

            if let spent = try? await bonusSpendResult {
                result = result.withBonusCreditsSpentThisMonth(spent)
            } else {
                logger.info("[CodexRefresh] bonus spend fetch failed — leaving monthly spend hidden")
            }

            guard gen == codexRefreshGeneration, isCodexAuthenticated, !Task.isCancelled else { return }
            // A partial response may return the last confirmed cached snapshot.
            // Do not relabel its freshness or emit new activity for retained data.
            guard result.fetchedAt > (codexUsage?.fetchedAt ?? .distantPast) else {
                // Retained windows keep their original freshness, but a partial
                // response cannot keep presenting an older reset balance.
                if result.fetchedAt == codexUsage?.fetchedAt,
                   result.accountID == codexUsage?.accountID, result.resetCredits == nil {
                    codexUsage = result
                    SharedDefaults.saveUsage(result)
                    if let account = primaryAccount(for: .codex) {
                        SharedDefaults.saveUsage(result, forAccountID: account.id)
                    }
                }
                return
            }
            recordServiceActivityIfNeeded(from: codexUsage, to: result)
            codexUsage = result
            lastRefreshedAt = .now
            SharedDefaults.saveUsage(result)
            if let account = primaryAccount(for: .codex) {
                SharedDefaults.saveUsage(result, forAccountID: account.id)
            }
            await NotificationManager.shared.evaluate(current: result, prefs: settings.notifications)
            await NotificationManager.shared.notifyPlanChange(service: "Codex", previous: previousPlan, current: result.planType,
                enabled: settings.notifications.enabled && settings.notifications.codexEnabled)
            if let balance = result.creditBalance {
                await NotificationManager.shared.evaluateTopUp(
                    currentBalance: balance,
                    autoReload: codexAutoReload,
                    prefs: settings.notifications
                )
            }
        } catch let e as NetworkError {
            guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
            if case .accountIdentityMismatch = e {
                guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
                codexUsage = nil
                codexAutoReload = nil
                clearTokenHistory()
                clearUsageHistory()
                codexError = e
                return
            }
            if e.isAuthError {
                guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
                // Session may have expired — try a forced revalidation before clearing
                // auth state. Avoids a brief "Connect" flash when cookies are still valid.
                let recovered = await codexCoordinator.revalidateSessionAfterAuthFailure()
                let state = await codexCoordinator.state
                let failure = await codexCoordinator.restorationFailure
                guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
                codexState = state
                guard recovered, isCodexAuthenticated else { codexError = failure ?? e; return }
                // Retry once after successful revalidation
                do {
                    async let usageResult      = codexClient.fetchUsage()
                    async let bonusSpendResult = codexClient.fetchBonusCreditsSpentThisMonth()
                    var result = try await usageResult
                    if result.monthlyBudget == nil, result.reportedWindowShape == nil,
                       let budget = try? await codexClient.fetchMemberMonthlyUsage().monthlyBudget {
                        result = result.withMonthlyBudget(budget)
                    }
                    if let spent = try? await bonusSpendResult {
                        result = result.withBonusCreditsSpentThisMonth(spent)
                    }
                    guard gen == codexRefreshGeneration, isCodexAuthenticated, !Task.isCancelled else { return }
                    // Retained cached data is not a completed fresh allowance reading.
                    guard result.fetchedAt > (codexUsage?.fetchedAt ?? .distantPast) else {
                        if result.fetchedAt == codexUsage?.fetchedAt,
                           result.accountID == codexUsage?.accountID, result.resetCredits == nil {
                            codexUsage = result
                            SharedDefaults.saveUsage(result)
                            if let account = primaryAccount(for: .codex) {
                                SharedDefaults.saveUsage(result, forAccountID: account.id)
                            }
                        }
                        return
                    }
                    recordServiceActivityIfNeeded(from: codexUsage, to: result)
                    codexUsage = result
                    lastRefreshedAt = .now
                    SharedDefaults.saveUsage(result)
                    if let account = primaryAccount(for: .codex) {
                        SharedDefaults.saveUsage(result, forAccountID: account.id)
                    }
                    await NotificationManager.shared.evaluate(current: result, prefs: settings.notifications)
                    await NotificationManager.shared.notifyPlanChange(service: "Codex", previous: previousPlan, current: result.planType,
                        enabled: settings.notifications.enabled && settings.notifications.codexEnabled)
                    if let balance = result.creditBalance {
                        await NotificationManager.shared.evaluateTopUp(
                            currentBalance: balance,
                            autoReload: codexAutoReload,
                            prefs: settings.notifications
                        )
                    }
                } catch NetworkError.accountIdentityMismatch {
                    guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
                    codexUsage = nil
                    codexAutoReload = nil
                    clearTokenHistory()
                    clearUsageHistory()
                    codexError = .accountIdentityMismatch
                } catch is CancellationError {
                    return
                } catch {
                    guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
                    if let urlError = error as? URLError, urlError.code == .cancelled { return }
                    codexError = (error as? NetworkError) ?? .requestFailed
                }
                return
            } else if case .networkUnavailable = e, !pathMonitorReady {
                // Path monitor hasn't settled yet — suppress the banner to avoid
                // the false-positive "No network connection" flash at launch.
                logger.info("[CodexRefresh] suppressing networkUnavailable: pathMonitor not ready yet")
                return
            } else if case .decodingError = e {
                // Suppress only when we already have usage data — treats it as a transient
                // blip (e.g. server returned an error page during post-reboot network init).
                // If codexUsage is still nil we've never loaded successfully, so surface the
                // error rather than leaving the gauge stuck in a permanent loading state.
                if codexUsage != nil {
                    logger.info("[CodexRefresh] suppressing decodingError — will retry on next cycle")
                    return
                }
            }
            codexError = e
        } catch is CancellationError {
            // Task was cancelled (e.g. a new refresh cycle started) — ignore silently
        } catch {
            guard gen == codexRefreshGeneration, !Task.isCancelled else { return }
            // URLError.cancelled means the surrounding Task was cancelled — ignore silently
            if let urlError = error as? URLError, urlError.code == .cancelled { return }
            let pathStatus = pathMonitor.currentPath.status
            logger.warning("[CodexRefresh] unexpected error: \(error) | path: \(String(describing: pathStatus)) | urlErrCode: \(String(describing: (error as? URLError)?.code.rawValue))")
            // Only surface as network-unavailable if the error is truly connectivity-
            // related, or if NWPathMonitor independently confirms we're offline.
            // Require pathMonitorReady to avoid false-positives at launch before
            // the monitor has fired its first update.
            if isConnectivityError(error) || (pathMonitorReady && pathStatus != .satisfied) {
                codexError = .networkUnavailable
            }
        }
    }

    func refreshClaude() async {
        guard !Self.isDemoBuild else { return }
        guard isClaudeAuthenticated else { return }
        guard !isClaudeLoading else { return }
        let previousPlan = claudeUsage?.planDisplayName
        let gen = claudeRefreshGeneration
        isClaudeLoading = true
        claudeError = nil
        defer { if claudeRefreshGeneration == gen { isClaudeLoading = false } }

        do {
            let result = try await claudeClient.fetchUsage()
            guard gen == claudeRefreshGeneration, isClaudeAuthenticated, !Task.isCancelled else { return }
            if shouldPreserveClaudeLastGood(result) { return }
            recordServiceActivityIfNeeded(from: claudeUsage, to: result)
            claudeUsage = result
            lastRefreshedAt = .now
            SharedDefaults.saveClaudeUsage(result)
            if let account = primaryAccount(for: .claude) {
                SharedDefaults.saveClaudeUsage(result, forAccountID: account.id)
            }
            await NotificationManager.shared.evaluate(claude: result, prefs: settings.notifications)
            guard gen == claudeRefreshGeneration, isClaudeAuthenticated, !Task.isCancelled else { return }
            await NotificationManager.shared.notifyPlanChange(service: "Claude", previous: previousPlan, current: result.planDisplayName,
                enabled: settings.notifications.enabled && settings.notifications.claudeEnabled)
        } catch let e as NetworkError {
            guard gen == claudeRefreshGeneration, isClaudeAuthenticated, !Task.isCancelled else { return }
            if e.isAuthError {
                // Session may have expired — sync fresh cookies and retry the fetch
                // once. Using a direct retry (not recursion) avoids an infinite loop
                // if the session is genuinely invalid.
                let recovered = await claudeCoordinator.revalidateSessionAfterAuthFailure()
                guard gen == claudeRefreshGeneration, !Task.isCancelled else { return }
                guard recovered, isClaudeAuthenticated else { claudeError = e; return }
                do {
                    let result = try await claudeClient.fetchUsage()
                    guard gen == claudeRefreshGeneration, isClaudeAuthenticated, !Task.isCancelled else { return }
                    if self.shouldPreserveClaudeLastGood(result) { return }
                    recordServiceActivityIfNeeded(from: claudeUsage, to: result)
                    claudeUsage = result
                    lastRefreshedAt = .now
                    SharedDefaults.saveClaudeUsage(result)
                    if let account = primaryAccount(for: .claude) {
                        SharedDefaults.saveClaudeUsage(result, forAccountID: account.id)
                    }
                    await NotificationManager.shared.evaluate(claude: result, prefs: settings.notifications)
                    guard gen == claudeRefreshGeneration, isClaudeAuthenticated, !Task.isCancelled else { return }
                    await NotificationManager.shared.notifyPlanChange(service: "Claude", previous: previousPlan, current: result.planDisplayName,
                        enabled: settings.notifications.enabled && settings.notifications.claudeEnabled)
                } catch is CancellationError {
                    return
                } catch {
                    guard gen == claudeRefreshGeneration, !Task.isCancelled else { return }
                    if let urlError = error as? URLError, urlError.code == .cancelled { return }
                    claudeError = (error as? NetworkError) ?? .requestFailed
                }
                return
            } else if case .networkUnavailable = e, !pathMonitorReady {
                // Path monitor hasn't settled yet — suppress the banner to avoid
                // the false-positive "No network connection" flash at launch.
                logger.info("[ClaudeRefresh] suppressing networkUnavailable: pathMonitor not ready yet")
                return
            } else if case .decodingError = e {
                // Suppress only when we already have usage data — treats it as a transient
                // blip (e.g. server returned an error page during post-reboot network init).
                // If claudeUsage is still nil we've never loaded successfully, so surface the
                // error rather than leaving the gauge stuck in a permanent loading state.
                if claudeUsage != nil {
                    logger.info("[ClaudeRefresh] suppressing decodingError — will retry on next cycle")
                    return
                }
            }
            claudeError = e
        } catch is CancellationError {
            // Task was cancelled (e.g. a new refresh cycle started) — ignore silently
        } catch {
            guard gen == claudeRefreshGeneration, isClaudeAuthenticated, !Task.isCancelled else { return }
            // URLError.cancelled means the surrounding Task was cancelled — ignore silently
            if let urlError = error as? URLError, urlError.code == .cancelled { return }
            let pathStatus = pathMonitor.currentPath.status
            logger.warning("[ClaudeRefresh] unexpected error: \(error) | path: \(String(describing: pathStatus)) | urlErrCode: \(String(describing: (error as? URLError)?.code.rawValue))")
            // Only surface as network-unavailable if the error is truly connectivity-
            // related, or if NWPathMonitor independently confirms we're offline.
            // Require pathMonitorReady to avoid false-positives at launch before
            // the monitor has fired its first update.
            if isConnectivityError(error) || (pathMonitorReady && pathStatus != .satisfied) {
                claudeError = .networkUnavailable
            }
        }
    }

    func refreshClaudeEnterpriseDetails(force: Bool = false) {
        refreshClaudeSpendDetails(force: force)
        refreshClaudeSkillsDetails(force: force)
    }

    func refreshClaudeSpendDetails(force: Bool = false) {
        guard !isReadOnlyPreview, !Self.isDemoBuild, isClaudeAuthenticated else { return }
        guard let allowanceSource = claudeUsage?.source, allowanceSource != .unknown else { return }
        guard claudeSpendTask == nil else { return }
        if claudeEnterpriseSpend == nil { isClaudeSpendLoading = true }
        let generation = claudeDetailGeneration
        claudeSpendTask = Task {
            defer {
                if generation == claudeDetailGeneration {
                    isClaudeSpendLoading = false
                    claudeSpendTask = nil
                }
            }
            do {
                let scopeID = try await claudeClient.enterpriseDetailScopeID(
                    requiresOAuthMatch: allowanceSource == .oauth
                )
                guard !Task.isCancelled, generation == claudeDetailGeneration, isClaudeAuthenticated else { return }
                clearClaudeEnterpriseReconnectRequirement()
                adoptClaudeDetailScope(scopeID, allowanceSource: allowanceSource)
                let period = ClaudeEnterprisePeriod.currentMonth()
                if !force,
                   let attempt = claudeSpendAttempt,
                   Date.now.timeIntervalSince(attempt) < 900,
                   claudeEnterpriseSpend.map({
                       Calendar.current.isDate($0.period.startDate, equalTo: period.startDate, toGranularity: .day)
                   }) == true {
                    return
                }
                claudeSpendAttempt = .now
                isClaudeSpendLoading = true
                let spend = try await claudeClient.fetchEnterpriseSpend(
                    period: period,
                    verifiedOrganizationID: scopeID
                )
                let currentScopeID = try await claudeClient.enterpriseDetailScopeID(
                    requiresOAuthMatch: allowanceSource == .oauth
                )
                guard !Task.isCancelled, generation == claudeDetailGeneration, isClaudeAuthenticated else { return }
                guard claudeUsage?.source == allowanceSource else {
                    clearClaudeEnterpriseDetails()
                    return
                }
                guard spend.scopeID == scopeID,
                      currentScopeID == scopeID,
                      claudeDetailScopeID == scopeID,
                      claudeDetailAllowanceSource == allowanceSource
                else {
                    clearClaudeDetailIfScopeChanged(to: currentScopeID)
                    return
                }
                claudeEnterpriseSpend = spend
                claudeSpendFailed = false
            } catch {
                guard !Task.isCancelled, generation == claudeDetailGeneration else { return }
                recordClaudeEnterpriseReconnectRequirementIfNeeded(error)
                claudeSpendFailed = true
            }
        }
    }

    func refreshClaudeSkillsDetails(force: Bool = false) {
        guard !isReadOnlyPreview, !Self.isDemoBuild, isClaudeAuthenticated else { return }
        guard let allowanceSource = claudeUsage?.source, allowanceSource != .unknown else { return }
        guard claudeSkillsTask == nil else { return }
        if claudeEnterpriseSkills == nil { isClaudeSkillsLoading = true }
        let generation = claudeDetailGeneration
        claudeSkillsTask = Task {
            defer {
                if generation == claudeDetailGeneration {
                    isClaudeSkillsLoading = false
                    claudeSkillsTask = nil
                }
            }
            do {
                let scopeID = try await claudeClient.enterpriseDetailScopeID(
                    requiresOAuthMatch: allowanceSource == .oauth
                )
                guard !Task.isCancelled, generation == claudeDetailGeneration, isClaudeAuthenticated else { return }
                clearClaudeEnterpriseReconnectRequirement()
                adoptClaudeDetailScope(scopeID, allowanceSource: allowanceSource)
                let period = ClaudeEnterprisePeriod.currentMonth()
                if !force,
                   let attempt = claudeSkillsAttempt,
                   Date.now.timeIntervalSince(attempt) < 900,
                   claudeEnterpriseSkills.map({
                       Calendar.current.isDate($0.period.startDate, equalTo: period.startDate, toGranularity: .day)
                   }) == true {
                    return
                }
                claudeSkillsAttempt = .now
                isClaudeSkillsLoading = true
                let skills = try await claudeClient.fetchEnterpriseSkills(
                    period: period,
                    verifiedOrganizationID: scopeID
                )
                let currentScopeID = try await claudeClient.enterpriseDetailScopeID(
                    requiresOAuthMatch: allowanceSource == .oauth
                )
                guard !Task.isCancelled, generation == claudeDetailGeneration, isClaudeAuthenticated else { return }
                guard claudeUsage?.source == allowanceSource else {
                    clearClaudeEnterpriseDetails()
                    return
                }
                guard skills.scopeID == scopeID,
                      currentScopeID == scopeID,
                      claudeDetailScopeID == scopeID,
                      claudeDetailAllowanceSource == allowanceSource
                else {
                    clearClaudeDetailIfScopeChanged(to: currentScopeID)
                    return
                }
                claudeEnterpriseSkills = skills
                claudeSkillsFailed = false
            } catch {
                guard !Task.isCancelled, generation == claudeDetailGeneration else { return }
                recordClaudeEnterpriseReconnectRequirementIfNeeded(error)
                claudeSkillsFailed = true
            }
        }
    }

    private func adoptClaudeDetailScope(
        _ scopeID: String,
        allowanceSource: ClaudeUsage.Source
    ) {
        guard claudeDetailScopeID != scopeID || claudeDetailAllowanceSource != allowanceSource else { return }
        claudeDetailScopeID = scopeID
        claudeDetailAllowanceSource = allowanceSource
        claudeEnterpriseSpend = nil
        claudeEnterpriseSkills = nil
        claudeSpendAttempt = nil
        claudeSkillsAttempt = nil
        claudeSpendFailed = false
        claudeSkillsFailed = false
    }

    private func clearClaudeDetailIfScopeChanged(to scopeID: String?) {
        guard claudeDetailScopeID != scopeID else { return }
        claudeDetailScopeID = scopeID
        claudeDetailAllowanceSource = nil
        claudeEnterpriseSpend = nil
        claudeEnterpriseSkills = nil
        claudeSpendAttempt = nil
        claudeSkillsAttempt = nil
    }

    private func clearClaudeEnterpriseDetails() {
        claudeDetailGeneration += 1
        claudeSpendTask?.cancel()
        claudeSkillsTask?.cancel()
        claudeSpendTask = nil
        claudeSkillsTask = nil
        claudeDetailScopeID = nil
        claudeDetailAllowanceSource = nil
        claudeEnterpriseSpend = nil
        claudeEnterpriseSkills = nil
        claudeSpendAttempt = nil
        claudeSkillsAttempt = nil
        isClaudeSpendLoading = false
        isClaudeSkillsLoading = false
        claudeSpendFailed = false
        claudeSkillsFailed = false
        clearClaudeEnterpriseReconnectRequirement()
    }

    func beginClaudeEnterpriseDetailsPresentation() {
        claudeEnterpriseReconnectPromptPolicy.beginDetailPresentation()
        if claudeEnterpriseReconnectRequired {
            claudeEnterpriseReconnectPromptPolicy.offer()
        }
    }

    func dismissClaudeEnterpriseReconnectPrompt() {
        claudeEnterpriseReconnectPromptPolicy.dismiss()
    }

    func reconnectClaudeForEnterpriseDetails() async {
        guard isClaudeAuthenticated, !isClaudeEnterpriseReconnectLoading else { return }
        isClaudeEnterpriseReconnectLoading = true
        claudeEnterpriseReconnectPromptPolicy.dismiss()
        defer { isClaudeEnterpriseReconnectLoading = false }
        do {
            try await claudeCoordinator.reconnectWithWebAuthentication(
                expectedOrganizationID: claudeEnterpriseReconnectExpectedOrganizationID
            )
            claudeState = .authenticated
            clearClaudeEnterpriseDetails()
            await refreshClaude()
            refreshClaudeEnterpriseDetails(force: true)
        } catch {
            claudeSpendFailed = true
            claudeSkillsFailed = true
        }
    }

    private func recordClaudeEnterpriseReconnectRequirementIfNeeded(_ error: Error) {
        guard case let ClaudeEnterpriseDetailAccessError.reconnectRequired(_, expectedOrganizationID) = error else {
            return
        }
        claudeDetailScopeID = nil
        claudeDetailAllowanceSource = nil
        claudeEnterpriseSpend = nil
        claudeEnterpriseSkills = nil
        claudeSpendAttempt = nil
        claudeSkillsAttempt = nil
        claudeEnterpriseReconnectRequired = true
        claudeEnterpriseReconnectExpectedOrganizationID = expectedOrganizationID
        claudeEnterpriseReconnectPromptPolicy.offer()
    }

    private func clearClaudeEnterpriseReconnectRequirement() {
        claudeEnterpriseReconnectRequired = false
        claudeEnterpriseReconnectExpectedOrganizationID = nil
        claudeEnterpriseReconnectPromptPolicy.reset()
    }

    // MARK: - Auto-refresh

    func startAutoRefresh(immediateRefresh: Bool = true, userInitiated: Bool = false) {
        if settings.notifications.enabled {
            Task { await NotificationManager.shared.requestPermission() }
        }
        refreshTask?.cancel()
        isManualRefreshing = userInitiated && immediateRefresh
        refreshTask = Task { [weak self] in
            guard let self else { return }
            if immediateRefresh {
                await refresh()
                // A cancelled older task must not clear a newer manual request.
                if !Task.isCancelled { self.isManualRefreshing = false }
            }
            while !Task.isCancelled {
                let sleepInterval = self.nextRefreshInterval()
                try? await Task.sleep(for: .seconds(sleepInterval))
                guard !Task.isCancelled else { break }
                await self.refresh()
            }
        }
    }

    func stopAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        isManualRefreshing = false
    }

    private func restartAutoRefresh(immediateRefresh: Bool) {
        guard isCodexAuthenticated || isClaudeAuthenticated || isCodexRestorationRetryable ||
              additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }) else { return }
        startAutoRefresh(immediateRefresh: immediateRefresh)
    }

    private func nextRefreshInterval() -> TimeInterval {
        if let fixedRefreshInterval = settings.fixedRefreshInterval {
            return fixedRefreshInterval
        }

        return AutoRefreshPolicy.interval(for: autoRefreshContext())
    }

    private func autoRefreshContext() -> AutoRefreshContext {
        AutoRefreshContext(
            lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            networkAvailable: !pathMonitorReady || pathMonitor.currentPath.status == .satisfied,
            machineIdleSeconds: CGEventSource.secondsSinceLastEventType(
                .combinedSessionState,
                eventType: .null
            ),
            serviceRecentlyActive: serviceWasRecentlyActive,
            codexNearThreshold: isCodexNearThreshold,
            claudeNearThreshold: isClaudeNearThreshold
        )
    }

    private var serviceWasRecentlyActive: Bool {
        guard let lastServiceActivityAt else { return false }
        return Date.now.timeIntervalSince(lastServiceActivityAt) < recentServiceActivityDuration
    }

    private func recordServiceActivityIfNeeded(from previous: CodexUsage?, to current: CodexUsage) {
        if AutoRefreshActivity.changed(from: previous, to: current) {
            lastServiceActivityAt = .now
        }
    }

    private func recordServiceActivityIfNeeded(from previous: ClaudeUsage?, to current: ClaudeUsage) {
        if AutoRefreshActivity.changed(from: previous, to: current) {
            lastServiceActivityAt = .now
        }
    }

    private var isCodexNearThreshold: Bool {
        guard let codexUsage else { return false }
        guard codexUsage.reportedWindowShape != nil else {
            return (codexUsage.displayableMonthlyBudget?.utilization ?? 0) >= 85
        }
        return codexUsage.limitReached
            || codexUsage.weeklyUsedPercent >= 85
            || (codexUsage.hasHourlyWindow && codexUsage.hourlyUsedPercent >= 85)
            || (codexUsage.hasHourlyWindow && codexUsage.hourlyResetAfterSeconds <= 900)
            || codexUsage.weeklyResetAfterSeconds <= 900
    }

    private var isClaudeNearThreshold: Bool {
        guard let claudeUsage else { return false }
        return claudeUsage.limitReached
            || claudeUsage.usedPercent >= 85
            || (claudeUsage.sevenDayUtilization ?? 0) >= 85
            || claudeUsage.modelLimitPercent >= 85
            || (claudeUsage.resetAfterSeconds.map { $0 <= 900 } ?? false)
            || (claudeUsage.sevenDayResetAfterSeconds.map { $0 <= 900 } ?? false)
    }

    private func shouldPreserveClaudeLastGood(_ result: ClaudeUsage) -> Bool {
        guard let existing = claudeUsage else { return false }
        guard existing.planLabel == .pro || existing.planLabel == .max else { return false }
        guard result.primaryMetric.kind == .unknown, result.spendLimit == nil else { return false }
        logger.info("[ClaudeRefresh] preserving last-good Pro/Max usage after transient null-window response")
        return true
    }

    /// User-initiated refresh. Cancels any in-flight auto-refresh and restarts
    /// immediately, bypassing the `isLoading` guard that blocks concurrent calls.
    func manualRefresh() {
        guard !isManualRefreshing else { return }
        refreshTokenHistory(force: true)
        refreshUsageHistory(force: true)
        codexRefreshGeneration += 1
        claudeRefreshGeneration += 1
        isCodexLoading = false
        isClaudeLoading = false
        startAutoRefresh(userInitiated: true)
        trackAnalytics("manual_refresh")
    }

    /// Refresh on menu bar popover open when the cached data is missing or stale,
    /// but avoid refetching on rapid open/close cycles.
    func refreshOnPopoverOpenIfNeeded() {
        if isCodexEnrolled && !isCodexAuthenticated && !isCodexRecoveryPending {
            logger.notice("[CodexRecovery] popover retry scheduled state=\(String(describing: self.codexState), privacy: .public)")
            isCodexRecoveryPending = true
            Task { await restoreEnrolledCodexIfNeeded() }
        }

        if isClaudeEnrolled && !isClaudeAuthenticated && !isClaudeRecoveryPending {
            if !claudeRecoveryExhausted {
                logger.notice("[ClaudeRecovery] popover retry scheduled state=\(String(describing: self.claudeState), privacy: .public)")
                isClaudeRecoveryPending = true
                Task { await restoreEnrolledClaudeIfNeeded() }
            } else {
                // Recovery already failed definitively — don't replay the spinner on
                // every open. Only retry if fresh Claude Code credentials appeared
                // (e.g. the user ran `claude` and its token refreshed). The check runs
                // without raising isClaudeRecoveryPending so the UI stays on Connect
                // unless recovery actually has a chance.
                Task {
                    guard await claudeCoordinator.hasUsableOAuthCredentials() else { return }
                    guard !isClaudeRecoveryPending, !isClaudeAuthenticated else { return }
                    logger.notice("[ClaudeRecovery] popover retry: fresh credentials found; retrying exhausted recovery")
                    isClaudeRecoveryPending = true
                    await restoreEnrolledClaudeIfNeeded()
                }
            }
        }

        guard isCodexAuthenticated || isClaudeAuthenticated || isCodexRestorationRetryable ||
              additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }) else { return }
        guard !isLoading else { return }
        guard shouldRefreshOnPopoverOpen else { return }

        codexRefreshGeneration += 1
        claudeRefreshGeneration += 1
        isCodexLoading = false
        isClaudeLoading = false
        startAutoRefresh(immediateRefresh: true)
    }

    private var shouldRefreshOnPopoverOpen: Bool {
        guard let lastRefreshedAt else { return true }
        return Date.now.timeIntervalSince(lastRefreshedAt) >= popoverOpenRefreshMinimumInterval
    }

    // MARK: - Sign In / Out

    func signIn() async {
        let previousError = codexError
        if await codexCoordinator.state == .unknown { await codexCoordinator.bootstrap() }
        let state = await codexCoordinator.state
        guard state != .signingIn, state != .restoringSession, state != .signingOut, state != .resetting else { return }
        do {
            if primaryAccount(for: .codex) != nil {
                try await codexCoordinator.reconnect()
            } else {
                try await codexCoordinator.signIn()
            }
            codexState = .authenticated
            codexError = nil
            ensurePrimaryAccount(for: .codex)
            await refreshCodex()
            if refreshTask == nil { startAutoRefresh() }
        } catch is CancellationError {
            codexState = await codexCoordinator.state
            codexError = previousError
        } catch let error as NetworkError {
            codexState = await codexCoordinator.state
            codexError = error
        } catch {
            codexState = await codexCoordinator.state
            codexError = .notAuthenticated
        }
    }

    func signInClaude() async {
        let previousError = claudeError
        if await claudeCoordinator.state == .unknown { await claudeCoordinator.bootstrap() }
        let state = await claudeCoordinator.state
        guard state != .signingIn, state != .restoringSession, state != .signingOut, state != .resetting else { return }
        do {
            if let account = primaryAccount(for: .claude) {
                try await claudeCoordinator.reconnectWithWebAuthentication(expectedOrganizationID: account.workspaceID)
            } else {
                try await claudeCoordinator.signIn()
            }
            // Propagate auth state synchronously before refreshClaude() checks isClaudeAuthenticated.
            // The stateStream observer will also fire, but may lag behind by one async hop.
            claudeState = .authenticated
            claudeError = nil
            claudeRecoveryExhausted = false
            // Mirror the stream-observer enrollment so isClaudeEnrolled is true before the refresh.
            if !enrolledServices.contains(.claude) {
                enrolledServices.insert(.claude)
                SharedDefaults.enrollService(.claude)
                trackServiceConnected(.claude)
            }
            await refreshClaude()
            if refreshTask == nil { startAutoRefresh() }
        } catch is CancellationError {
            claudeState = await claudeCoordinator.state
            claudeError = previousError
        } catch ClaudeWebReconnectError.organizationMismatch {
            claudeState = await claudeCoordinator.state
            claudeError = .accountIdentityMismatch
        } catch let error as NetworkError {
            claudeState = await claudeCoordinator.state
            claudeError = error
        } catch {
            claudeState = await claudeCoordinator.state
            claudeError = .notAuthenticated
        }
    }

    func signOut() {
        codexRefreshGeneration += 1
        isCodexRestorationRetryable = false
        clearTokenHistory()
        clearUsageHistory()
        stopAutoRefresh()
        let primaryID = primaryAccount(for: .codex)?.id
        Task {
            do {
                try await codexCoordinator.signOut()
            } catch {
                self.codexError = (error as? NetworkError) ?? .notAuthenticated
                return
            }
            guard await codexCoordinator.state == .signedOutByUser else { return }
            if let primaryID { AccountRegistry.remove(id: primaryID) }
            await NotificationManager.shared.clearResetHistory(for: .codex)
            self.enrolledServices.remove(.codex)
            SharedDefaults.unenrollService(.codex)
            self.trackServiceDisconnected(.codex)
            // If menuBarService is now unenrolled, correct it
            if !self.enrolledServices.contains(self.settings.menuBarService),
               let fallback = self.enrolledServices.first {
                self.settings.menuBarService = fallback
                self.saveSettings()
            }
            if self.isClaudeAuthenticated || self.additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }) {
                self.startAutoRefresh(immediateRefresh: false)
            }
        }
    }

    func signOutClaude() {
        clearClaudeEnterpriseDetails()
        let primaryID = primaryAccount(for: .claude)?.id
        Task {
            try? await claudeCoordinator.signOut()
            if let primaryID { AccountRegistry.remove(id: primaryID) }
            await NotificationManager.shared.clearResetHistory(for: .claude)
            self.enrolledServices.remove(.claude)
            SharedDefaults.unenrollService(.claude)
            self.trackServiceDisconnected(.claude)
            if !self.enrolledServices.contains(self.settings.menuBarService),
               let fallback = self.enrolledServices.first {
                self.settings.menuBarService = fallback
                self.saveSettings()
            }
            if activeService == .claude { activeService = .codex }
            if !self.isCodexAuthenticated && !self.isCodexRestorationRetryable &&
                !self.additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }) {
                self.stopAutoRefresh()
            }
        }
    }

    // MARK: - Settings

    func saveSettings() {
        guard !isReadOnlyPreview else { return }
        let previous = lastSavedSettings
        SharedDefaults.saveSettings(settings)
        if !previous.analyticsEnabled && settings.analyticsEnabled {
            trackAnalytics(
                "analytics_enabled",
                extraParams: [
                    "consent_surface": hasCompletedOnboarding ? "settings" : "onboarding",
                    "has_connected_service": boolString(!enrolledServices.isEmpty)
                ],
                enabledOverride: true
            )
        }
        AnalyticsClient.shared.setCollectionEnabled(settings.analyticsEnabled)
        lastSavedSettings = settings
        if isCodexAuthenticated || isClaudeAuthenticated || isCodexRestorationRetryable ||
            additionalAccounts.contains(where: { $0.isAuthenticated || $0.isCodexRestorationRetryable }) {
            startAutoRefresh()
        }
    }

    private func trackServiceConnected(_ service: ServiceType) {
        trackAnalytics(
            "service_connected",
            extraParams: [
                "service": service.rawValue,
                "services_after_connect": analyticsServicesParam
            ]
        )
    }

    private func trackServiceDisconnected(_ service: ServiceType) {
        trackAnalytics(
            "service_disconnected",
            extraParams: [
                "service": service.rawValue,
                "services_after_disconnect": analyticsServicesParam
            ]
        )
    }

    private func trackAnalytics(
        _ eventName: String,
        extraParams: [String: String] = [:],
        enabledOverride: Bool? = nil
    ) {
        let enabled = enabledOverride ?? settings.analyticsEnabled
        let params = analyticsContextParams.merging(extraParams) { _, new in new }
        Task {
            await AnalyticsClient.shared.send(eventName, params: params, enabled: enabled)
        }
    }

    private func boolString(_ value: Bool) -> String {
        value ? "true" : "false"
    }

}

/// A second or later connection for one provider. Each instance owns its web
/// session, client, snapshot, and refresh lifecycle.
@MainActor
@Observable
final class AdditionalAccountSession: Identifiable {
    nonisolated let id: String
    private(set) var account: ConnectedAccount
    func updateAccount(_ account: ConnectedAccount) { self.account = account }
    var provider: ServiceType { account.provider }
    var isAuthenticated: Bool { state == .authenticated }
    var state: AuthState = .unknown
    var codexUsage: CodexUsage?
    var codexTokenHistory: AIQuotaKit.CodexTokenHistory?
    var codexUsageHistory: CodexUsageHistory?
    var isUsageHistoryLoading = false
    var usageHistoryFailed = false
    var claudeUsage: ClaudeUsage?
    var isLoading = false
    private(set) var isManualRefreshing = false
    var issue: String?
    private(set) var issueError: NetworkError?
    private(set) var isCodexRestorationRetryable = false
    var recoveryAction: AccountRecoveryAction {
        if provider == .codex, state == .unauthenticated, isCodexRestorationRetryable { return .retry }
        return .resolve(authenticated: isAuthenticated, error: issueError, hasIssue: issue != nil)
    }

    private func clearIssue() { issue = nil; issueError = nil }
    private func reportIssue(_ error: Error, message: String? = nil) {
        issueError = error as? NetworkError
        issue = message ?? error.localizedDescription
    }
    /// Sign-in landed on an identity another account already holds.
    private(set) var isDuplicateIdentity = false

    private let codexCoordinator: CodexAuthCoordinator?
    private let claudeCoordinator: ClaudeAuthCoordinator?
    private let codexClient: OpenAIClient?
    private let claudeClient: ClaudeClient?
    private var refreshGeneration = 0
    private var tokenHistoryTask: Task<Void, Never>?
    private var tokenHistoryAttempt: Date?
    private var tokenHistoryGeneration = 0
    private var tokenHistoryScope = AIQuotaKit.CodexTokenHistoryScope()
    private var usageHistoryTask: Task<Void, Never>?
    private var usageHistoryAttempt: Date?
    private var usageHistoryGeneration = 0
    private var usageHistoryScope = AIQuotaKit.CodexTokenHistoryScope()

    init(account: ConnectedAccount) {
        self.id = account.id
        self.account = account
        guard let storageID = UUID(uuidString: account.id) else {
            codexCoordinator = nil
            claudeCoordinator = nil
            codexClient = nil
            claudeClient = nil
            issue = String(localized: "Account storage is invalid. Remove and reconnect this account.")
            return
        }
        switch account.provider {
        case .codex:
            let coordinator = CodexAuthCoordinator(accountStorageID: storageID)
            codexCoordinator = coordinator
            codexClient = OpenAIClient(coordinator: coordinator, accountStorageID: storageID)
            claudeCoordinator = nil
            claudeClient = nil
            if let identity = account.workspaceID,
               let cached = SharedDefaults.loadCachedUsage(forAccountID: account.id), cached.accountID == identity {
                codexUsage = cached
            }
        case .claude:
            let coordinator = ClaudeAuthCoordinator(accountStorageID: storageID)
            claudeCoordinator = coordinator
            claudeClient = ClaudeClient(coordinator: coordinator, accountStorageID: account.id)
            codexCoordinator = nil
            codexClient = nil
            if let identity = account.workspaceID,
               let cached = SharedDefaults.loadCachedClaudeUsage(forAccountID: account.id), cached.quotaScopeID == identity {
                claudeUsage = cached
            }
        }
    }

    func bootstrap() async {
        switch provider {
        case .codex:
            guard let codexCoordinator else { return }
            Task { [weak self] in
                for await value in codexCoordinator.stateStream { self?.adoptState(value) }
            }
            await codexCoordinator.bootstrap()
            adoptState(await codexCoordinator.state)
            isCodexRestorationRetryable = await codexCoordinator.hasRetryableRestoration
            if let failure = await codexCoordinator.restorationFailure { reportIssue(failure) }
        case .claude:
            guard let claudeCoordinator else { return }
            Task { [weak self] in
                for await value in claudeCoordinator.stateStream { self?.adoptState(value) }
            }
            await claudeCoordinator.bootstrap()
            adoptState(await claudeCoordinator.state)
        }
        if isAuthenticated, await bindIdentity() {
            await refresh()
        }
    }

    func signIn() async {
        let previousIssue = issue
        let previousIssueError = issueError
        clearIssue()
        if state == .unknown { await bootstrap() }
        do {
            switch provider {
            case .codex:
                guard let codexCoordinator else { return }
                if account.workspaceID != nil || state == .authenticated {
                    try await codexCoordinator.reconnect()
                } else {
                    try await codexCoordinator.signIn()
                }
                adoptState(.authenticated)
            case .claude:
                guard let claudeCoordinator else { return }
                if account.workspaceID != nil || state == .authenticated {
                    try await claudeCoordinator.reconnectWithWebAuthentication(expectedOrganizationID: account.workspaceID)
                } else {
                    try await claudeCoordinator.signIn()
                }
                adoptState(.authenticated)
            }
            guard await bindIdentity() else { return }
            await refresh()
        } catch is CancellationError {
            if let codexCoordinator { adoptState(await codexCoordinator.state) }
            if let claudeCoordinator { adoptState(await claudeCoordinator.state) }
            issue = previousIssue
            issueError = previousIssueError
        } catch is AuthCoordinatorError {
            // The account is already signing in, restoring or signing out, so
            // this request was a repeat. That is not a failure to show.
            if let codexCoordinator { adoptState(await codexCoordinator.state) }
            if let claudeCoordinator { adoptState(await claudeCoordinator.state) }
            issue = previousIssue
            issueError = previousIssueError
        } catch {
            if let codexCoordinator { adoptState(await codexCoordinator.state) }
            if let claudeCoordinator { adoptState(await claudeCoordinator.state) }
            reportIssue(error)
        }
    }

    func signOut() async {
        refreshGeneration += 1
        isCodexRestorationRetryable = false
        if state == .unknown { await bootstrap() }
        switch provider {
        case .codex:
            await codexCoordinator?.reset()
            codexUsage = nil
            SharedDefaults.clearUsage(forAccountID: id)
        case .claude:
            await claudeCoordinator?.reset()
            claudeUsage = nil
            SharedDefaults.clearClaudeUsage(forAccountID: id)
        }
        adoptState(.signedOutByUser)
        isLoading = false
        isManualRefreshing = false
        clearIssue()
    }

    func refresh(userInitiated: Bool = false) async {
        guard !isLoading else {
            // A manual request can join an automatic refresh already underway.
            if userInitiated { isManualRefreshing = true }
            return
        }
        let generation = refreshGeneration
        isLoading = true
        isManualRefreshing = userInitiated
        defer {
            if generation == refreshGeneration {
                isLoading = false
                isManualRefreshing = false
            }
        }

        if provider == .codex, !isAuthenticated, isCodexRestorationRetryable, let codexCoordinator {
            _ = await codexCoordinator.retryTransientRestorationIfNeeded()
            let state = await codexCoordinator.state
            let retryable = await codexCoordinator.hasRetryableRestoration
            let failure = await codexCoordinator.restorationFailure
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            adoptState(state)
            isCodexRestorationRetryable = retryable
            if let failure { reportIssue(failure) }
            if isAuthenticated {
                guard await bindIdentity(), generation == refreshGeneration, !Task.isCancelled else { return }
            }
        }
        guard isAuthenticated, !Task.isCancelled else { return }
        if provider == .codex { refreshTokenHistory() }
        clearIssue()

        do {
            switch provider {
            case .codex:
                guard let codexClient else { return }
                var result: CodexUsage
                do {
                    result = try await codexClient.fetchUsage()
                } catch let error as NetworkError where error.isAuthError {
                    guard generation == refreshGeneration, isAuthenticated, !Task.isCancelled,
                          let codexCoordinator else { return }
                    let recovered = await codexCoordinator.revalidateSessionAfterAuthFailure()
                    let state = await codexCoordinator.state
                    let failure = await codexCoordinator.restorationFailure
                    guard generation == refreshGeneration, !Task.isCancelled else { return }
                    adoptState(state)
                    guard recovered, isAuthenticated else { throw failure ?? error }
                    // Confirm allowance after renewal before removing the error.
                    result = try await codexClient.fetchUsage()
                }
                if result.monthlyBudget == nil,
                   result.reportedWindowShape == nil,
                   let budget = try? await codexClient.fetchMemberMonthlyUsage().monthlyBudget {
                    result = result.withMonthlyBudget(budget)
                }
                guard generation == refreshGeneration, isAuthenticated, !Task.isCancelled else { return }
                codexUsage = result
                SharedDefaults.saveUsage(result, forAccountID: id)
            case .claude:
                guard let claudeClient else { return }
                let result = try await claudeClient.fetchUsage()
                guard generation == refreshGeneration, isAuthenticated, !Task.isCancelled else { return }
                guard result.quotaScopeID == account.workspaceID else { throw NetworkError.accountIdentityMismatch }
                claudeUsage = result
                SharedDefaults.saveClaudeUsage(result, forAccountID: id)
            }
        } catch is CancellationError {
            return
        } catch NetworkError.accountIdentityMismatch {
            guard generation == refreshGeneration else { return }
            if provider == .claude { claudeUsage = nil; SharedDefaults.clearClaudeUsage(forAccountID: id) }
            codexUsage = nil
            clearTokenHistory()
            clearUsageHistory()
            reportIssue(NetworkError.accountIdentityMismatch)
        } catch let error as NetworkError where error.isAuthError {
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            switch provider {
            case .codex:
                break // Already revalidated and retried once above.
            case .claude:
                guard isAuthenticated else { return }
                if let claudeCoordinator {
                    _ = await claudeCoordinator.revalidateSessionAfterAuthFailure()
                    adoptState(await claudeCoordinator.state)
                }
            }
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            reportIssue(error)
        } catch {
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            if let urlError = error as? URLError, urlError.code == .cancelled { return }
            reportIssue(error)
        }
    }

    /// Optional profile history stays account-scoped and never changes quota auth state.
    func refreshTokenHistory(force: Bool = false) {
        guard provider == .codex, isAuthenticated, let codexClient else { return }
        guard tokenHistoryTask == nil else { return }
        let generation = tokenHistoryGeneration
        tokenHistoryTask = Task {
            defer {
                if generation == tokenHistoryGeneration { tokenHistoryTask = nil }
            }
            var verifiedAccount = false
            var requestScopeID: String?
            do {
                let scopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == tokenHistoryGeneration, isAuthenticated else { return }
                if tokenHistoryScope.update(scopeID: scopeID) {
                    codexTokenHistory = nil
                    tokenHistoryAttempt = nil
                }
                verifiedAccount = true
                requestScopeID = scopeID
                if !force, let attempt = tokenHistoryAttempt, Date.now.timeIntervalSince(attempt) < 900 { return }
                tokenHistoryAttempt = .now
                let history = try await codexClient.fetchTokenHistory()
                let currentScopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == tokenHistoryGeneration, isAuthenticated else { return }
                guard currentScopeID == scopeID, history == nil || history?.scopeID == scopeID else {
                    codexTokenHistory = nil
                    tokenHistoryAttempt = nil
                    _ = tokenHistoryScope.update(scopeID: currentScopeID)
                    return
                }
                codexTokenHistory = history
            } catch {
                let currentScopeID = try? await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == tokenHistoryGeneration else { return }
                if !verifiedAccount || requestScopeID == nil || currentScopeID != requestScopeID {
                    codexTokenHistory = nil
                    tokenHistoryAttempt = nil
                }
            }
        }
    }

    /// The daily credit feed behind the analytics cards, scoped to this
    /// account's workspace. Failures never change quota auth state.
    func refreshUsageHistory(force: Bool = false) {
        guard provider == .codex, isAuthenticated, let codexClient else { return }
        guard usageHistoryTask == nil else { return }
        if codexUsageHistory == nil { isUsageHistoryLoading = true }
        let generation = usageHistoryGeneration
        usageHistoryTask = Task {
            defer {
                if generation == usageHistoryGeneration {
                    isUsageHistoryLoading = false
                    usageHistoryTask = nil
                }
            }
            var verifiedAccount = false
            var requestScopeID: String?
            do {
                let scopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == usageHistoryGeneration, isAuthenticated else { return }
                if usageHistoryScope.update(scopeID: scopeID) {
                    codexUsageHistory = nil
                    usageHistoryAttempt = nil
                    usageHistoryFailed = false
                }
                verifiedAccount = true
                requestScopeID = scopeID
                if !force, let attempt = usageHistoryAttempt, Date.now.timeIntervalSince(attempt) < 900 { return }
                usageHistoryAttempt = .now
                isUsageHistoryLoading = true
                let history = try await codexClient.fetchUsageHistory()
                let currentScopeID = try await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == usageHistoryGeneration, isAuthenticated else { return }
                guard currentScopeID == scopeID else {
                    codexUsageHistory = nil
                    usageHistoryAttempt = nil
                    _ = usageHistoryScope.update(scopeID: currentScopeID)
                    return
                }
                codexUsageHistory = history
                usageHistoryFailed = false
            } catch {
                let currentScopeID = try? await codexClient.tokenHistoryScopeID()
                guard !Task.isCancelled, generation == usageHistoryGeneration else { return }
                if !verifiedAccount || requestScopeID == nil || currentScopeID != requestScopeID {
                    codexUsageHistory = nil
                    usageHistoryAttempt = nil
                } else {
                    usageHistoryFailed = true
                }
            }
        }
    }

    private func clearUsageHistory() {
        usageHistoryGeneration += 1
        usageHistoryScope = AIQuotaKit.CodexTokenHistoryScope()
        usageHistoryTask?.cancel()
        usageHistoryTask = nil
        codexUsageHistory = nil
        usageHistoryAttempt = nil
        usageHistoryFailed = false
        isUsageHistoryLoading = false
    }

    private func clearTokenHistory() {
        tokenHistoryGeneration += 1
        tokenHistoryScope = AIQuotaKit.CodexTokenHistoryScope()
        tokenHistoryTask?.cancel()
        tokenHistoryTask = nil
        codexTokenHistory = nil
        tokenHistoryAttempt = nil
    }

    private func adoptState(_ newState: AuthState) {
        state = newState
        if newState == .authenticated || newState == .signedOutByUser { isCodexRestorationRetryable = false }
        if provider == .codex, newState != .authenticated {
            clearTokenHistory()
            clearUsageHistory()
        }
    }

    private func bindIdentity() async -> Bool {
        let generation = refreshGeneration
        do {
            let identity: String?
            switch provider {
            case .codex:
                identity = try await codexCoordinator?.accessContext().accountID
            case .claude:
                identity = try await claudeCoordinator?.requestContext().orgId
            }
            guard provider != .codex || (generation == refreshGeneration && isAuthenticated && !Task.isCancelled) else { return false }
            guard let identity, !identity.isEmpty else {
                reportIssue(NetworkError.accountIdentityMismatch, message: String(localized: "Could not verify this account's identity. Reconnect to try again."))
                return false
            }
            if let expected = account.workspaceID, expected != identity {
                reportIssue(NetworkError.accountIdentityMismatch, message: String(localized: "This session belongs to a different account. Its connection has been preserved."))
                return false
            }
            if AccountRegistry.accounts(for: provider).contains(where: {
                $0.id != id && $0.workspaceID == identity
            }) {
                isDuplicateIdentity = true
                reportIssue(NetworkError.accountIdentityMismatch, message: String(localized: "This identity is already connected to another account. Both connections have been preserved."))
                return false
            }
            account.workspaceID = identity
            account.updatedAt = .now
            AccountRegistry.save(account)
            return true
        } catch {
            guard provider != .codex || (generation == refreshGeneration && !Task.isCancelled) else { return false }
            reportIssue(error)
            return false
        }
    }
}

// MARK: - Demo support

#if DEMO_MODE
extension QuotaViewModel {
    /// Puts the view model into a stable authenticated-but-empty state
    /// without touching the real auth or network layer.
    func prepareForDemo() {
        stopAutoRefresh()
        claudeState      = .authenticated
        codexState       = .authenticated
        isClaudeRecoveryPending = false
        isCodexRecoveryPending = false
        enrolledServices = [.claude, .codex]
        claudeUsage      = nil
        codexUsage       = nil
        claudeError      = nil
        codexError       = nil
        isClaudeLoading  = true
        isCodexLoading   = true
        lastRefreshedAt  = nil
    }

    /// Pushes a scripted frame of fake usage data into the view model.
    func applyDemoFrame(
        claude: ClaudeUsage?,
        codex: CodexUsage?,
        claudeLoading: Bool = false,
        codexLoading: Bool = false,
        codexAutoReload: CodexAutoReload? = nil
    ) {
        claudeUsage         = claude
        codexUsage          = codex
        isClaudeLoading     = claudeLoading
        isCodexLoading      = codexLoading
        lastRefreshedAt     = claude != nil || codex != nil ? .now : nil
        self.codexAutoReload = codexAutoReload
    }
}
#endif

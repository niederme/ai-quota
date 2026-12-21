import WidgetKit
import AppIntents
import AIQuotaKit

struct QuotaEntry: TimelineEntry {
    let date: Date
    let codexUsage: CodexUsage?
    let claudeUsage: ClaudeUsage?
    let configuration: ConfigurationAppIntent
    let enrolledServices: Set<ServiceType>
    // Keep naming and selection checks on the same registry snapshot as this entry.
    var accounts: [ConnectedAccount] = AccountRegistry.accounts()
    /// The two-service widget's own choices, one per provider. Empty means the original connection.
    var pairedAccounts: [ServiceType: WidgetAccount] = [:]

    var selectedService: ServiceType {
        configuration.account?.provider ?? configuration.service.serviceType
    }

    var selectedAccountUnavailable: Bool {
        guard let selected = configuration.account else { return false }
        return !accounts.contains { $0.id == selected.id && $0.provider == selected.provider }
    }

    func displayName(for provider: ServiceType) -> String {
        let plan = provider == .codex ? codexUsage?.displayPlan : claudeUsage?.planDisplayName
        let account: ConnectedAccount?
        if let selected = pairedAccounts[provider] {
            guard let match = accounts.first(where: { $0.id == selected.id && $0.provider == provider })
            else { return provider == .codex ? String(localized: "Codex connection unavailable") : String(localized: "Claude connection unavailable") }
            account = match
        } else if let selected = configuration.account {
            // An installed widget can retain an entity after its connection is removed.
            // Its label must never fall back to another connection's identity.
            guard selected.provider == provider,
                  let match = accounts.first(where: { $0.id == selected.id && $0.provider == provider })
            else { return provider == .codex ? String(localized: "Codex connection unavailable") : String(localized: "Claude connection unavailable") }
            account = match
        } else {
            account = accounts.first { $0.provider == provider && $0.connectionKind == .legacyPrimary }
        }
        return account?.presentation(plan: plan, among: accounts).title ?? ([provider == .codex ? "Codex" : "Claude", plan].compactMap { $0 }.joined(separator: " "))
    }

    // Backward-compat alias
    var usage: CodexUsage? { codexUsage }

    static let placeholder = QuotaEntry(
        date: .now,
        codexUsage: .placeholder,
        claudeUsage: .placeholder,
        configuration: ConfigurationAppIntent(),
        enrolledServices: [.codex, .claude]
    )
    static let empty = QuotaEntry(
        date: .now,
        codexUsage: nil,
        claudeUsage: nil,
        configuration: ConfigurationAppIntent(),
        enrolledServices: []
    )
}

private extension ServiceOption {
    var serviceType: ServiceType {
        switch self {
        case .codex: return .codex
        case .claude: return .claude
        }
    }
}

private func snapshotCodexUsage(
    _ usage: CodexUsage?,
    configuration: ConfigurationAppIntent?,
    enrolledServices: Set<ServiceType>
) -> CodexUsage? {
    if let account = configuration?.account {
        guard account.provider == .codex else { return nil }
        return SharedDefaults.loadCachedUsage(forAccountID: account.id)
    }
    if let usage { return usage }
    if let configuration {
        return configuration.service.serviceType == .codex && enrolledServices.contains(.codex) ? .placeholder : nil
    }
    return enrolledServices.contains(.codex) ? .placeholder : nil
}

private func snapshotClaudeUsage(
    _ usage: ClaudeUsage?,
    configuration: ConfigurationAppIntent?,
    enrolledServices: Set<ServiceType>
) -> ClaudeUsage? {
    if let account = configuration?.account {
        guard account.provider == .claude else { return nil }
        return SharedDefaults.loadCachedClaudeUsage(forAccountID: account.id)
    }
    if let usage { return usage }
    if let configuration {
        return configuration.service.serviceType == .claude && enrolledServices.contains(.claude) ? .placeholder : nil
    }
    return enrolledServices.contains(.claude) ? .placeholder : nil
}


/// Provider for the two-service widget. It keeps the original widget kind, so
/// widgets placed before account selection existed keep showing the first accounts.
struct PairedQuotaTimelineProvider: AppIntentTimelineProvider {
    typealias Entry  = QuotaEntry
    typealias Intent = MediumConfigurationAppIntent

    func placeholder(in context: Context) -> QuotaEntry { .placeholder }

    func snapshot(for configuration: MediumConfigurationAppIntent, in context: Context) async -> QuotaEntry {
        let enrolledServices = SharedDefaults.loadEnrolledServices()
        return entry(
            for: configuration,
            codex: snapshotCodexUsage(SharedDefaults.loadCachedUsage(), configuration: nil, enrolledServices: enrolledServices),
            claude: snapshotClaudeUsage(SharedDefaults.loadCachedClaudeUsage(), configuration: nil, enrolledServices: enrolledServices),
            enrolledServices: enrolledServices
        )
    }

    func timeline(for configuration: MediumConfigurationAppIntent, in context: Context) async -> Timeline<QuotaEntry> {
        let snapshot = await loadSnapshot(forceRefresh: false)
        let entry = entry(
            for: configuration,
            codex: snapshot.codexUsage,
            claude: snapshot.claudeUsage,
            enrolledServices: SharedDefaults.loadEnrolledServices()
        )
        let nextRefresh = WidgetRefreshPolicy.nextTimelineDate(codex: entry.codexUsage, claude: entry.claudeUsage)
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }

    /// A chosen account shows its own reading. Only the original connection may
    /// fall back to the shared primary reading, so one account never borrows another's numbers.
    private func entry(
        for configuration: MediumConfigurationAppIntent,
        codex primaryCodex: CodexUsage?,
        claude primaryClaude: ClaudeUsage?,
        enrolledServices: Set<ServiceType>
    ) -> QuotaEntry {
        let accounts = AccountRegistry.accounts()
        var paired: [ServiceType: WidgetAccount] = [:]
        var enrolled = enrolledServices
        var codex = primaryCodex
        var claude = primaryClaude
        if let choice = configuration.codexAccount, choice.provider == .codex {
            paired[.codex] = choice
            enrolled.insert(.codex)
            let isOriginal = accounts.first { $0.id == choice.id }?.connectionKind == .legacyPrimary
            codex = SharedDefaults.loadCachedUsage(forAccountID: choice.id) ?? (isOriginal ? primaryCodex : nil)
        }
        if let choice = configuration.claudeAccount, choice.provider == .claude {
            paired[.claude] = choice
            enrolled.insert(.claude)
            let isOriginal = accounts.first { $0.id == choice.id }?.connectionKind == .legacyPrimary
            claude = SharedDefaults.loadCachedClaudeUsage(forAccountID: choice.id) ?? (isOriginal ? primaryClaude : nil)
        }
        return QuotaEntry(
            date: .now,
            codexUsage: codex,
            claudeUsage: claude,
            configuration: ConfigurationAppIntent(),
            enrolledServices: enrolled,
            accounts: accounts,
            pairedAccounts: paired
        )
    }
}

struct QuotaTimelineProvider: AppIntentTimelineProvider {
    typealias Entry  = QuotaEntry
    typealias Intent = ConfigurationAppIntent

    func placeholder(in context: Context) -> QuotaEntry { .placeholder }

    func snapshot(for configuration: ConfigurationAppIntent, in context: Context) async -> QuotaEntry {
        let enrolledServices = SharedDefaults.loadEnrolledServices()
        return QuotaEntry(
            date: .now,
            codexUsage: snapshotCodexUsage(
                SharedDefaults.loadCachedUsage(),
                configuration: configuration,
                enrolledServices: enrolledServices
            ),
            claudeUsage: snapshotClaudeUsage(
                SharedDefaults.loadCachedClaudeUsage(),
                configuration: configuration,
                enrolledServices: enrolledServices
            ),
            configuration: configuration,
            enrolledServices: enrolledServices
        )
    }

    func timeline(for configuration: ConfigurationAppIntent, in context: Context) async -> Timeline<QuotaEntry> {
        let snapshot = await loadSnapshot(forceRefresh: false)
        let enrolled = SharedDefaults.loadEnrolledServices()
        let entry = QuotaEntry(
            date: .now,
            codexUsage: snapshotCodexUsage(snapshot.codexUsage, configuration: configuration,
                                           enrolledServices: enrolled),
            claudeUsage: snapshotClaudeUsage(snapshot.claudeUsage, configuration: configuration,
                                             enrolledServices: enrolled),
            configuration: configuration,
            enrolledServices: enrolled
        )
        let nextRefresh = WidgetRefreshPolicy.nextTimelineDate(
            codex: snapshot.codexUsage,
            claude: snapshot.claudeUsage
        )
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }
}

private func loadSnapshot(forceRefresh: Bool) async -> WidgetRefreshSnapshot {
    let refreshService = WidgetRefreshService()
    return await refreshService.refreshAvailableServices(force: forceRefresh)
}

import SwiftUI
import WidgetKit
import AppIntents
import MobileAccessCore

extension QuotaService: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Service")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.codex: "Codex", .claude: "Claude"]
}

struct WidgetAccount: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "AIQuota account")
    static let defaultQuery = WidgetAccountQuery()

    let id: String
    let profileID: String
    let service: QuotaService
    let label: String
    let identityHint: String?
    let isAvailable: Bool
    var needsFriendlyName = false

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(pickerTitle)", subtitle: pickerDetail.isEmpty ? nil : "\(pickerDetail)")
    }

    var pickerTitle: String {
        let prefix = service.name
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.caseInsensitiveCompare(prefix) == .orderedSame { return prefix }
        if name.lowercased().hasPrefix(prefix.lowercased() + " ") { return name }
        return "\(prefix) · \(name)"
    }

    var pickerDetail: String { identityHint ?? (isAvailable ? (needsFriendlyName ? String(localized: "Name in AIQuota") : "") : String(localized: "Reconnect in AIQuota")) }

    init(_ profile: AccountProfile, identityHint: String?, displayLabel: String? = nil) {
        id = "\(profile.service.rawValue):\(profile.id)"
        profileID = profile.id
        service = profile.service
        label = displayLabel ?? AccountRegistry.presentation(for: profile).title
        self.identityHint = identityHint
        isAvailable = true
    }

    fileprivate init?(unavailableIdentifier identifier: String, requiredService: QuotaService? = nil) {
        guard let separator = identifier.firstIndex(of: ":"),
              let parsedService = QuotaService(rawValue: String(identifier[..<separator])) else { return nil }
        guard requiredService == nil || requiredService == parsedService else { return nil }
        let parsedID = String(identifier[identifier.index(after: separator)...])
        guard !parsedID.isEmpty else { return nil }
        id = identifier
        profileID = parsedID
        service = parsedService
        label = String(localized: "Choose or reconnect")
        identityHint = nil
        isAvailable = false
    }

    static func make(_ profiles: [AccountProfile], readings suppliedReadings: [String: QuotaReading]? = nil) -> [WidgetAccount] {
        let readings = suppliedReadings ?? Dictionary(uniqueKeysWithValues: profiles.compactMap { p in SharedQuotaStore(p).reading().map { (p.orderKey, $0) } })
        return profiles.map { profile in
            let presentation = profile.presentation(among: profiles, readings: readings)
            var option = WidgetAccount(profile, identityHint: nil, displayLabel: presentation.title)
            option.needsFriendlyName = presentation.requiresName
            return option
        }
    }

    static func options(for service: QuotaService, profiles: [AccountProfile]) -> [WidgetAccount] {
        make(profiles.filter { $0.service == service })
    }

    static func soleDefault(in values: [WidgetAccount]) -> WidgetAccount? {
        values.count == 1 ? values[0] : nil
    }

    static func headerLabel(for profile: AccountProfile, among profiles: [AccountProfile]) -> String? {
        guard let option = make(profiles).first(where: { $0.profileID == profile.id && $0.service == profile.service }) else { return nil }
        return [option.label, option.identityHint].compactMap { $0 }.joined(separator: " · ")
    }


}

struct WidgetAccountQuery: EntityQuery {
    private let service: QuotaService?

    init() { service = nil }
    init(service: QuotaService) { self.service = service }

    func entities(for identifiers: [String]) async throws -> [WidgetAccount] {
        let current = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        return identifiers.compactMap { identifier in
            current[identifier] ?? WidgetAccount(unavailableIdentifier: identifier, requiredService: service)
        }
    }

    func suggestedEntities() async throws -> [WidgetAccount] { visibleAccounts.filter { !$0.needsFriendlyName } }
    func defaultResult() async -> WidgetAccount? { WidgetAccount.soleDefault(in: visibleAccounts) }

    private var profiles: [AccountProfile] {
        AccountRegistry.orderedProfiles().filter { service == nil || $0.service == service }
    }
    private var accounts: [WidgetAccount] {
        service.map { WidgetAccount.options(for: $0, profiles: profiles) } ?? WidgetAccount.make(profiles)
    }
    /// The picker offers the cards the app shows. Saved choices still resolve
    /// through `accounts`, signed-out cards included.
    private var visibleAccounts: [WidgetAccount] { widgetVisibleAccounts(accounts, profiles: profiles) }
}

private struct ServiceWidgetAccountOptionsProvider: DynamicOptionsProvider {
    let service: QuotaService

    func results() async throws -> [WidgetAccount] {
        options.filter { !$0.needsFriendlyName }
    }

    func defaultResult() async -> WidgetAccount? {
        WidgetAccount.soleDefault(in: options)
    }

    private var options: [WidgetAccount] {
        let profiles = AccountRegistry.profiles(for: service)
        return widgetVisibleAccounts(WidgetAccount.options(for: service, profiles: profiles), profiles: profiles)
    }
}

enum AccountWidgetShow: String, AppEnum {
    case chosenAccount, closestToLimit
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Show")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.chosenAccount: "Selected account", .closestToLimit: "Closest to a limit"]
}
enum AccountsWidgetOrder: String, AppEnum {
    // Preserve stored raw values so existing explicit widget choices survive.
    case appOrder, closestToLimit, asListed
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Order")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .appOrder: "App order", .closestToLimit: "Closest to a limit", .asListed: "Selection order"
    ]
}

struct QuotaConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Account"
    static let description = IntentDescription("Choose a connection, or the one closest to a limit. Name matching connections in AIQuota first.")
    @Parameter(title: "Show", default: .chosenAccount) var show: AccountWidgetShow
    @Parameter(title: "Service", default: .codex) var service: QuotaService
    @Parameter(title: "Account") var account: WidgetAccount?
    @Parameter(title: "Use account names", default: false) var showAccountNames: Bool
    static var parameterSummary: some ParameterSummary {
        When(\.$show, .equalTo, .chosenAccount) { Summary { \.$show; \.$account; \.$showAccountNames } }
        otherwise: { Summary { \.$show; \.$showAccountNames } }
    }
}
struct QuotaEntry: TimelineEntry {
    let date: Date
    let values: [ProviderReading]
    let accountLabels: [QuotaService: String]
    var accountContents: [WidgetAccountContent]? = nil
    var showAccountNames = false
    var accounts: [WidgetAccountContent] {
        accountContents ?? values.enumerated().map {
            WidgetAccountContent(id: "\($0.offset)", value: $0.element, label: accountLabels[$0.element.service] ?? "")
        }
    }
}

private struct WidgetReading: Sendable {
    let value: ProviderReading
    let accountLabel: String?
    let namespace: String?
    var content: WidgetAccountContent? = nil
}

enum WidgetProfileResolution: Equatable {
    case selected(AccountProfile, headerLabel: String?)
    case noAccount
    case unavailable
}

func resolveWidgetProfile(
    _ selection: WidgetAccount?,
    for service: QuotaService,
    profiles: [AccountProfile],
    defaultProfile: AccountProfile?,
    isSignedIn: (AccountProfile) -> Bool = { _ in true }
) -> WidgetProfileResolution {
    if let selection {
        guard selection.service == service, selection.isAvailable,
              let selected = profiles.first(where: { $0.id == selection.profileID }) else {
            return .unavailable
        }
        // A card restored signed out from another phone may have been connected
        // again as a new card. Follow the account, not the old card.
        let resolved = isSignedIn(selected) ? selected : selected.providerIdentity.flatMap { identity in
            profiles.first { $0.id != selected.id && $0.providerIdentity == identity && isSignedIn($0) }
        } ?? selected
        return .selected(resolved, headerLabel: WidgetAccount.headerLabel(for: resolved, among: profiles))
    }
    // Existing widgets predate account parameters. A nil selection retains the
    // former service default, while the editor only auto-selects a sole account.
    guard let migrated = widgetDefaultProfile(defaultProfile, among: profiles, isSignedIn: isSignedIn) else { return .noAccount }
    return .selected(migrated, headerLabel: WidgetAccount.headerLabel(for: migrated, among: profiles))
}

/// The cards the app shows on its overview: the ones signed in on this device.
/// Setting up a phone from another one restores the account list but never the
/// this-device-only sign-ins, so the old cards arrive signed out. The app hides
/// them; widgets that follow "all accounts", "closest to a limit" or a default
/// must too, or they show a reconnect warning for a card the user can't see.
/// With no card signed in, every card stays so the widget can still ask for a
/// reconnect.
func widgetVisibleProfiles(_ profiles: [AccountProfile], isSignedIn: (AccountProfile) -> Bool) -> [AccountProfile] {
    let signedIn = profiles.filter(isSignedIn)
    return signedIn.isEmpty ? profiles : signedIn
}

/// The service default, unless it is signed out while another card of the
/// service is signed in.
func widgetDefaultProfile(_ defaultProfile: AccountProfile?, among profiles: [AccountProfile],
                          isSignedIn: (AccountProfile) -> Bool) -> AccountProfile? {
    guard let defaultProfile, !isSignedIn(defaultProfile) else { return defaultProfile }
    return profiles.first { $0.service == defaultProfile.service && isSignedIn($0) } ?? defaultProfile
}

private func widgetVisibleAccounts(_ accounts: [WidgetAccount], profiles: [AccountProfile]) -> [WidgetAccount] {
    widgetVisibleAccounts(accounts, profiles: profiles, isSignedIn: widgetHasSavedSignIn)
}

/// The cards the app shows. Whether one needs a distinct name is judged among
/// those cards only: a hidden signed-out card with the same name (carried over
/// from another phone) must not push a visible card out of the picker.
func widgetVisibleAccounts(_ accounts: [WidgetAccount], profiles: [AccountProfile],
                           isSignedIn: (AccountProfile) -> Bool) -> [WidgetAccount] {
    let shown = widgetVisibleProfiles(profiles, isSignedIn: isSignedIn)
    let visible = Set(shown.map(\.orderKey))
    let needsName = Dictionary(WidgetAccount.make(shown).map { ($0.id, $0.needsFriendlyName) }, uniquingKeysWith: { first, _ in first })
    return accounts.filter { visible.contains("\($0.service.rawValue)\u{0}\($0.profileID)") }.map { account in
        var account = account
        account.needsFriendlyName = needsName[account.id] ?? account.needsFriendlyName
        return account
    }
}

private func profile(_ selection: WidgetAccount?, for service: QuotaService) -> WidgetProfileResolution {
    let profiles = AccountRegistry.profiles(for: service)
    return resolveWidgetProfile(selection, for: service, profiles: profiles, defaultProfile: AccountRegistry.defaultProfile(for: service),
                                isSignedIn: widgetHasSavedSignIn)
}

private func entry(_ readings: [WidgetReading], at date: Date = .now, showAccountNames: Bool = false) -> QuotaEntry {
    var labels: [QuotaService: String] = [:]
    for reading in readings { if let label = reading.accountLabel { labels[reading.value.service] = label } }
    return QuotaEntry(date: date, values: readings.map(\.value), accountLabels: labels,
        accountContents: readings.enumerated().map { index, reading in
            reading.content ?? WidgetAccountContent(id: "\(reading.value.service.rawValue):\(reading.namespace ?? String(index))", value: reading.value, label: reading.accountLabel ?? "")
        }, showAccountNames: showAccountNames)
}
private func enriched(_ reading: WidgetReading, selection: WidgetAccount?) -> WidgetReading {
    let store = reading.namespace.map { SharedQuotaStore(reading.value.service, namespace: $0) }
    let profile = AccountRegistry.profiles(for: reading.value.service).first { $0.id == reading.namespace }
    let history = store?.widgetHistory()
    let demo = DemoQuotaData.isEnabled
    return WidgetReading(value: reading.value, accountLabel: reading.accountLabel, namespace: reading.namespace,
        content: WidgetAccountContent(id: selection?.id ?? "\(reading.value.service.rawValue):\(reading.namespace ?? "empty")", value: reading.value,
            label: profile.map { AccountRegistry.presentation(for: $0, reading: reading.value.reading).title } ?? reading.accountLabel ?? "",
            tokenHistory: demo && reading.value.service == .codex ? DemoQuotaData.tokenHistory() : history?.tokens,
            usageHistory: demo && reading.value.service == .codex ? DemoQuotaData.history() : history?.usage))
}
private func ranked(_ readings: [WidgetReading]) -> [WidgetReading] {
    let order = WidgetAccountOrdering.closestFirst(readings.compactMap(\.content)).map(\.id)
    return order.compactMap { id in readings.first { $0.content?.id == id } }
}
private func accountReadings(_ selections: [WidgetAccount], fetch: Bool) async -> [WidgetReading] {
    if !fetch { return selections.map { enriched(snapshotReading($0.service, account: $0), selection: $0) } }
    return await withTaskGroup(of: (Int, WidgetReading).self) { group in
        for (index, account) in selections.enumerated() {
            group.addTask { (index, enriched(await loadReading(account.service, account: account), selection: account)) }
        }
        var result: [(Int, WidgetReading)] = []
        for await value in group { result.append(value) }
        return result.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
private func singleReadings(_ configuration: QuotaConfiguration, fetch: Bool) async -> [WidgetReading] {
    if configuration.show == .closestToLimit {
        let profiles = AccountRegistry.orderedProfiles()
        let selections = widgetVisibleAccounts(WidgetAccount.make(profiles), profiles: profiles)
        let readings = await accountReadings(selections, fetch: fetch)
        if let first = ranked(readings).first { return [first] }
    }
    let service = configuration.account?.service ?? configuration.service
    if DemoQuotaData.isEnabled, configuration.account == nil {
        return [enriched(WidgetReading(value: .init(service: service, reading: DemoQuotaData.reading(service), needsApp: false), accountLabel: nil, namespace: nil), selection: nil)]
    }
    let reading = fetch ? await loadReading(service, account: configuration.account) : snapshotReading(service, account: configuration.account)
    return [enriched(reading, selection: configuration.account)]
}
/// Resolve identity and order before asynchronous loads, so fetch completion cannot
/// move accounts. Missing explicit selections remain present as reconnect entries.
func multipleWidgetSelections(_ configuration: BothConfiguration, profiles: [AccountProfile],
                              defaults: [QuotaService: AccountProfile],
                              isSignedIn: (AccountProfile) -> Bool = { _ in true }) -> [WidgetAccount] {
    let proposed: [WidgetAccount]
    if let accounts = configuration.accounts, !accounts.isEmpty {
        proposed = accounts
    } else if configuration.codexAccount != nil || configuration.claudeAccount != nil {
        proposed = [configuration.codexAccount ?? defaults[.codex].map { WidgetAccount($0, identityHint: nil) },
                    configuration.claudeAccount ?? defaults[.claude].map { WidgetAccount($0, identityHint: nil) }].compactMap { $0 }
    } else {
        // An empty selection means all accounts the app shows, in its current order.
        let visible = Set(widgetVisibleProfiles(profiles, isSignedIn: isSignedIn).map(\.orderKey))
        proposed = WidgetAccount.make(profiles).filter { visible.contains("\($0.service.rawValue)\u{0}\($0.profileID)") }
    }
    var seen = Set<String>()
    let unique = proposed.filter { seen.insert($0.id).inserted }
    guard configuration.order != .asListed else { return unique }
    let positions = Dictionary(profiles.enumerated().map { ($0.element.orderKey, $0.offset) }, uniquingKeysWith: min)
    return unique.enumerated().sorted {
        let lhs = positions["\($0.element.service.rawValue)\u{0}\($0.element.profileID)"] ?? Int.max
        let rhs = positions["\($1.element.service.rawValue)\u{0}\($1.element.profileID)"] ?? Int.max
        return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
    }.map(\.element)
}
private func multipleReadings(_ configuration: BothConfiguration, fetch: Bool) async -> [WidgetReading] {
    let profiles = AccountRegistry.orderedProfiles()
    let defaults = Dictionary(uniqueKeysWithValues: QuotaService.allCases.compactMap { service in
        widgetDefaultProfile(AccountRegistry.defaultProfile(for: service), among: profiles, isSignedIn: widgetHasSavedSignIn).map { (service, $0) }
    })
    let selections = multipleWidgetSelections(configuration, profiles: profiles, defaults: defaults, isSignedIn: widgetHasSavedSignIn)
    if selections.isEmpty {
        return QuotaService.allCases.map { service in
            if DemoQuotaData.isEnabled {
                return enriched(WidgetReading(value: .init(service: service, reading: DemoQuotaData.reading(service), needsApp: false), accountLabel: nil, namespace: nil), selection: nil)
            }
            return enriched(snapshotReading(service), selection: nil)
        }
    }
    let readings = await accountReadings(selections, fetch: fetch)
    return configuration.order == .closestToLimit ? ranked(readings) : readings
}
private func hasSavedCredentials(_ store: SharedQuotaStore) -> Bool {
    switch store.service {
    case .codex: return (try? store.load(CodexTokens.self)) != nil
    case .claude: return (try? store.load(ClaudeTokens.self)) != nil
    }
}
private func widgetHasSavedSignIn(_ profile: AccountProfile) -> Bool {
    DemoQuotaData.isEnabled || hasSavedCredentials(SharedQuotaStore(profile))
}
func widgetNeedsReconnect(
    explicitlyConfigured: Bool,
    reconnectFailure: Bool,
    hasCredentials: Bool,
    hasReading: Bool
) -> Bool {
    (reconnectFailure && (explicitlyConfigured || hasCredentials || hasReading))
        || (explicitlyConfigured && !hasCredentials)
}
private func loadReading(_ service: QuotaService, account: WidgetAccount? = nil) async -> WidgetReading {
    let resolution = profile(account, for: service)
    guard case let .selected(profile, headerLabel) = resolution else {
        let unavailable = if case .unavailable = resolution { true } else { false }
        return WidgetReading(value: ProviderReading(service: service, reading: nil, needsApp: unavailable), accountLabel: unavailable ? String(localized: "Choose or reconnect") : nil, namespace: nil)
    }
    if DemoQuotaData.isEnabled {
        return WidgetReading(value: ProviderReading(service: service, reading: DemoQuotaData.reading(service), needsApp: false), accountLabel: headerLabel, namespace: profile.id)
    }
    let store = SharedQuotaStore(service, namespace: profile.id)
    let hasCredentials = hasSavedCredentials(store)
    if account != nil, !hasCredentials {
        return WidgetReading(value: ProviderReading(service: service, reading: nil, needsApp: true), accountLabel: headerLabel, namespace: profile.id)
    }
    do {
        let reading = try await store.fetch(source: "widget", minimumAge: 60)
        return WidgetReading(value: ProviderReading(service: service, reading: reading, needsApp: false), accountLabel: headerLabel, namespace: profile.id)
    } catch {
        let reconnect = (error as? AccessError) == .expired || (error as? AccessError) == .http(401)
            || (error as? ClaudeAccessError)?.requiresReconnect == true
            || SharedQuotaStore.Failure.classify(error) == .renewal
        let savedReading = store.reading()
        let value = ProviderReading(
            service: service,
            reading: savedReading,
            needsApp: widgetNeedsReconnect(
                explicitlyConfigured: account != nil,
                reconnectFailure: reconnect,
                hasCredentials: hasCredentials,
                hasReading: savedReading != nil
            ),
            updateFailed: true
        )
        return WidgetReading(value: value, accountLabel: headerLabel, namespace: profile.id)
    }
}
private func snapshotReading(_ service: QuotaService, account: WidgetAccount? = nil) -> WidgetReading {
    let resolution = profile(account, for: service)
    guard case let .selected(profile, headerLabel) = resolution else {
        let unavailable = if case .unavailable = resolution { true } else { false }
        return WidgetReading(value: ProviderReading(service: service, reading: nil, needsApp: unavailable), accountLabel: unavailable ? String(localized: "Choose or reconnect") : nil, namespace: nil)
    }
    if DemoQuotaData.isEnabled {
        return WidgetReading(value: ProviderReading(service: service, reading: DemoQuotaData.reading(service), needsApp: false), accountLabel: headerLabel, namespace: profile.id)
    }
    let store = SharedQuotaStore(service, namespace: profile.id)
    let hasCredentials = hasSavedCredentials(store)
    if account != nil, !hasCredentials {
        return WidgetReading(value: ProviderReading(service: service, reading: nil, needsApp: true), accountLabel: headerLabel, namespace: profile.id)
    }
    let savedReading = store.reading()
    let failure = store.failure()
    let value = ProviderReading(
        service: service,
        reading: savedReading,
        needsApp: widgetNeedsReconnect(
            explicitlyConfigured: account != nil,
            reconnectFailure: failure.map { $0 != .temporary } ?? false,
            hasCredentials: hasCredentials,
            hasReading: savedReading != nil
        ),
        updateFailed: failure != nil
    )
    return WidgetReading(value: value, accountLabel: headerLabel, namespace: profile.id)
}
private func timeline(_ readings: [WidgetReading], showAccountNames: Bool) -> Timeline<QuotaEntry> {
    let now = Date.now
    let values = readings.map(\.value)
    let dates = Array(Set([now] + values.flatMap { WidgetFreshness.boundaries($0.reading, after: now) })).sorted()
    for reading in readings where !DemoQuotaData.isEnabled {
        guard let namespace = reading.namespace else { continue }
        SharedQuotaStore(reading.value.service, namespace: namespace).log("widget", "timeline_handoff", reading: reading.value.reading, entryDates: dates)
    }
    return Timeline(entries: dates.map { entry(readings, at: $0, showAccountNames: showAccountNames) }, policy: .after(now.addingTimeInterval(5 * 60)))
}
struct CodexProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry { entry([enriched(snapshotReading(.codex), selection: nil)]) }
    func snapshot(for configuration: QuotaConfiguration, in context: Context) async -> QuotaEntry {
        entry(await singleReadings(configuration, fetch: false), showAccountNames: configuration.showAccountNames)
    }
    func timeline(for configuration: QuotaConfiguration, in context: Context) async -> Timeline<QuotaEntry> {
        WidgetTimeline.make(await singleReadings(configuration, fetch: true), showAccountNames: configuration.showAccountNames)
    }
}
private enum WidgetTimeline {
    static func make(_ values: [WidgetReading], showAccountNames: Bool) -> Timeline<QuotaEntry> { timeline(values, showAccountNames: showAccountNames) }
}
struct BothConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Accounts"
    static let description = IntentDescription("Follows the account order in AIQuota. Leave Accounts empty to show all accounts. Drag accounts in AIQuota or Settings → Account order to change their order.")
    @Parameter(title: "Accounts", description: "Leave empty for all accounts.") var accounts: [WidgetAccount]?
    @Parameter(title: "Order", default: .appOrder) var order: AccountsWidgetOrder
    @Parameter(title: "Use account names", default: false) var showAccountNames: Bool
    static var parameterSummary: some ParameterSummary { Summary { \.$accounts; \.$order; \.$showAccountNames } }
    @Parameter(title: "Codex account", optionsProvider: ServiceWidgetAccountOptionsProvider(service: .codex)) var codexAccount: WidgetAccount?
    @Parameter(title: "Claude account", optionsProvider: ServiceWidgetAccountOptionsProvider(service: .claude)) var claudeAccount: WidgetAccount?
}
struct BothProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry { QuotaEntry(date: .now, values: QuotaService.allCases.map { ProviderReading(service: $0, reading: nil, needsApp: false) }, accountLabels: [:]) }
    func snapshot(for configuration: BothConfiguration, in context: Context) async -> QuotaEntry {
        entry(await multipleReadings(configuration, fetch: false), showAccountNames: configuration.showAccountNames)
    }
    func timeline(for configuration: BothConfiguration, in context: Context) async -> Timeline<QuotaEntry> {
        WidgetTimeline.make(await multipleReadings(configuration, fetch: true), showAccountNames: configuration.showAccountNames)
    }
}
struct SingleLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "CodexLockScreen", intent: QuotaConfiguration.self, provider: CodexProvider()) { entry in
            if let account = entry.accounts.first {
                AccountLockView(account: account, date: entry.date, circular: true, showAccountNames: entry.showAccountNames)
                    .widgetURL(WidgetDestination.app).containerBackground(for: .widget) { Color.clear }
            }
        }
        .configurationDisplayName("Account")
        .description("One account's allowance. Existing Lock Screen widget.")
        .supportedFamilies([.accessoryCircular]).contentMarginsDisabled()
    }
}
struct BothLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "BothLockScreen", intent: BothConfiguration.self, provider: BothProvider()) { entry in
            AccountsLockView(accounts: entry.accounts, date: entry.date, showAccountNames: entry.showAccountNames).widgetURL(WidgetDestination.app).containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Accounts")
        .description("Several accounts at a glance. Existing Lock Screen widget.")
        .supportedFamilies([.accessoryRectangular]).contentMarginsDisabled()
    }
}
enum CompactServices: String, AppEnum {
    case both, codex, claude
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Services")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.both: "Codex and Claude", .codex: "Codex", .claude: "Claude"]
    var services: [QuotaService] { self == .both ? [.codex, .claude] : self == .codex ? [.codex] : [.claude] }
}
struct CompactConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Allowance details"
    @Parameter(title: "Services", default: .both) var services: CompactServices
    @Parameter(title: "Use account names", default: false) var showAccountNames: Bool
    @Parameter(title: "Codex account", optionsProvider: ServiceWidgetAccountOptionsProvider(service: .codex)) var codexAccount: WidgetAccount?
    @Parameter(title: "Claude account", optionsProvider: ServiceWidgetAccountOptionsProvider(service: .claude)) var claudeAccount: WidgetAccount?
}
struct CompactProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry {
        QuotaEntry(date: .now, values: [.init(service: .codex, reading: nil, needsApp: false), .init(service: .claude, reading: nil, needsApp: false)], accountLabels: [:])
    }
    func snapshot(for configuration: CompactConfiguration, in context: Context) async -> QuotaEntry {
        entry(configuration.services.services.map { service in
            enriched(snapshotReading(service, account: service == .codex ? configuration.codexAccount : configuration.claudeAccount), selection: service == .codex ? configuration.codexAccount : configuration.claudeAccount)
        }, showAccountNames: configuration.showAccountNames)
    }
    func timeline(for configuration: CompactConfiguration, in context: Context) async -> Timeline<QuotaEntry> {
        if configuration.services == .both {
            async let codex = loadReading(.codex, account: configuration.codexAccount)
            async let claude = loadReading(.claude, account: configuration.claudeAccount)
            return WidgetTimeline.make(await [enriched(codex, selection: configuration.codexAccount), enriched(claude, selection: configuration.claudeAccount)], showAccountNames: configuration.showAccountNames)
        }
        let service = configuration.services.services[0]
        return WidgetTimeline.make([enriched(await loadReading(service, account: service == .codex ? configuration.codexAccount : configuration.claudeAccount), selection: service == .codex ? configuration.codexAccount : configuration.claudeAccount)], showAccountNames: configuration.showAccountNames)
    }
}
struct CompactLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "CompactLockScreen", intent: CompactConfiguration.self, provider: CompactProvider()) { entry in
            AccountsLockView(accounts: entry.accounts, date: entry.date, showAccountNames: entry.showAccountNames).widgetURL(WidgetDestination.app).containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Accounts")
        .description("Existing two-service configuration.")
        .supportedFamilies([.accessoryRectangular]).contentMarginsDisabled()
    }
}
#if !WIDGET_UNIT_TESTS
@main
#endif
struct QuotaWidgets: WidgetBundle {
    // Lead with the two complete designs; retain all old kind/intent identities
    // until on-device migration has been validated.
    var body: some Widget { SingleHomeScreenWidget(); BothHomeScreenWidget(); TwoRowHomeScreenWidget(); SingleLockScreenWidget(); BothLockScreenWidget(); CompactLockScreenWidget(); ServiceDetailsWidget() }
}
struct ServiceDetailsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "ServiceDetails", intent: QuotaConfiguration.self, provider: CodexProvider()) { entry in
            if let account = entry.accounts.first {
                AccountLockView(account: account, date: entry.date, showAccountNames: entry.showAccountNames).widgetURL(WidgetDestination.app)
                    .containerBackground(for: .widget) { Color.clear }
            }
        }
        .configurationDisplayName("Account")
        .description("One account in depth. Existing Lock Screen widget.")
        .supportedFamilies([.accessoryRectangular]).contentMarginsDisabled()
    }
}
struct HomeEntryView: View {
    let entry: QuotaEntry
    let both: Bool
    var previewFamily: WidgetFamily? = nil
    var twoRows = false
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    var body: some View {
        let displayFamily = previewFamily ?? family
        if displayFamily == .accessoryCircular, let account = entry.accounts.first {
            AccountLockView(account: account, date: entry.date, circular: true, showAccountNames: entry.showAccountNames)
        } else if displayFamily == .accessoryRectangular {
            if both { AccountsLockView(accounts: entry.accounts, date: entry.date, showAccountNames: entry.showAccountNames) }
            else if let account = entry.accounts.first { AccountLockView(account: account, date: entry.date, showAccountNames: entry.showAccountNames) }
        } else {
            HomeQuotaView(values: entry.values, date: entry.date, layout: layout(displayFamily), accounts: entry.accounts, showAccountNames: entry.showAccountNames)
                .background {
                    // Keep the opaque full-color plate out of the system's
                    // material background pass, while honoring background removal.
                    if renderingMode == .fullColor && showsBackground {
                        HomeWidgetBackground()
                    }
                }
        }
    }
    private func layout(_ family: WidgetFamily) -> HomeQuotaView.Layout {
        if twoRows { return .accountsRows }
        if both { return family == .systemSmall ? .accountsSmall : family == .systemLarge ? .large : .dualMedium }
        return family == .systemSmall ? .small : family == .systemLarge ? .accountLarge : .singleMedium
    }
}
struct SingleHomeScreenWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "AIQuotaHomeSingle", intent: QuotaConfiguration.self, provider: CodexProvider()) { entry in
            HomeEntryView(entry: entry, both: false)
                .widgetURL(WidgetDestination.app)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Account")
        .description("One account in depth, or the account closest to a limit.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}
struct BothHomeScreenWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "AIQuotaHomeBoth", intent: BothConfiguration.self, provider: BothProvider()) { entry in
            HomeEntryView(entry: entry, both: true)
                .widgetURL(WidgetDestination.app)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Accounts")
        .description("Follows app order. Choose accounts or an optional sort order in Edit Widget.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}

/// A separate kind preserves the existing Accounts layouts and placed widgets.
struct TwoRowHomeScreenWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "AIQuotaHomeTwoRows", intent: BothConfiguration.self, provider: BothProvider()) { entry in
            HomeEntryView(entry: entry, both: true, twoRows: true)
                .widgetURL(WidgetDestination.app)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Accounts · Two rows")
        .description("Two accounts in one card, with allowance details and available history. Follows your selected account order.")
        .supportedFamilies([.systemLarge])
        .contentMarginsDisabled()
    }
}

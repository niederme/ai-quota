import AppIntents
import SwiftUI
import WidgetKit
import AIQuotaKit
import MobileAccessCore

// The Mac counterpart of the iOS "Accounts" widgets: the user picks which
// accounts appear, up to four dials. New widget kinds, so widgets placed
// before this keep their own kinds and configuration.

// MARK: - Configuration

enum AccountsWidgetOrder: String, AppEnum {
    // Same raw values as the iOS widget.
    case appOrder, closestToLimit, asListed

    nonisolated(unsafe) static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Order")
    nonisolated(unsafe) static var caseDisplayRepresentations: [AccountsWidgetOrder: DisplayRepresentation] = [
        .appOrder: .init(title: "App order"),
        .closestToLimit: .init(title: "Closest to a limit"),
        .asListed: .init(title: "Selection order"),
    ]
}

struct AccountsConfigurationIntent: WidgetConfigurationIntent {
    nonisolated(unsafe) static var title: LocalizedStringResource = "Accounts"
    nonisolated(unsafe) static var description = IntentDescription("Follows the account order in AIQuota. Leave Accounts empty to show all accounts.")

    @Parameter(title: "Accounts", description: "Leave empty for all accounts.")
    var accounts: [WidgetAccount]?

    @Parameter(title: "Order", default: AccountsWidgetOrder.appOrder)
    var order: AccountsWidgetOrder

    @Parameter(title: "Use account names", default: false)
    var showAccountNames: Bool
}

// MARK: - Content

/// One account's dial and captions, resolved from the registry and the cached
/// readings so the views hold no storage or formatting rules.
struct AccountsWidgetItem: Identifiable, Sendable {
    struct Ring: Sendable {
        let percent: Int
        /// Window key as stored ("5h", "7d") or a month length ("31d").
        let key: String
        let resetAt: Date?
    }

    let id: String
    let icon: String
    /// Line one of a split name: the service.
    let service: String
    /// Line two of a split name: the plan, or the user's own account name.
    let detail: String
    /// The same identity on one line.
    let title: String
    let rings: [Ring]
    /// Shown instead of the second ring's readout when a model-only limit is the closest.
    let modelReadout: (percent: Int, name: String)?
    let modelSegment: ClaudeModelLimit.RingSegment?
    let modelPercent: Int
    /// "96.9 of 7,000 credits" and its two-line form, for budget-only accounts.
    let budgetText: String?
    let budgetCompactText: String?
    let hasReading: Bool

    var worstPercent: Int {
        max(rings.map(\.percent).max() ?? 0, modelSegment == nil ? 0 : modelPercent)
    }

    var tint: Color {
        guard hasReading else { return AccountsWidgetPalette.secondary }
        if worstPercent >= 95 { return Color(red: 1, green: 69 / 255, blue: 58 / 255) }
        if worstPercent >= 85 { return Color(red: 1, green: 159 / 255, blue: 10 / 255) }
        return AccountsWidgetPalette.accent
    }

    /// The caption under a dial: the budget, or when the fullest window resets.
    func status(at date: Date, compact: Bool) -> String {
        guard hasReading else { return String(localized: "Not connected") }
        if worstPercent >= 100 { return String(localized: "Limit reached") }
        if let budgetText, let budgetCompactText { return compact ? budgetCompactText : budgetText }
        guard let ring = rings.max(by: { $0.percent < $1.percent }) else { return String(localized: "Usage unavailable") }
        return AccountsWidgetText.reset(ring.resetAt, at: date)
    }

    /// One line per window ("5h resets 11:50 AM"), or the budget.
    func detailLines(at date: Date) -> [String] {
        guard hasReading else { return [String(localized: "Not connected")] }
        if let budgetText { return [budgetText] }
        if rings.count > 1, ResetTimeTextFormatter.allAwaitingConfirmation(rings.map(\.resetAt), now: date) {
            return [ResetTimeTextFormatter.combinedAwaitingCaption]
        }
        return rings.map { ResetTimeTextFormatter.compactWindowCaption($0.key, resetAt: $0.resetAt, now: date) }
    }

    func accessibilityLabel(at date: Date) -> String {
        let readings = rings.map { "\($0.percent)% \(WindowKeyText.display($0.key))" }
        return ([title] + readings + [status(at: date, compact: false)]).joined(separator: ", ")
    }
}

enum AccountsWidgetText {
    /// A clock time today, a weekday and time this week, a date beyond that.
    static func reset(_ reset: Date?, at date: Date) -> String {
        guard let reset, reset != .distantFuture, reset != .distantPast else { return String(localized: "Reset unavailable") }
        guard reset > date else { return String(localized: "Awaiting confirmation") }
        let format: Date.FormatStyle = Calendar.current.isDate(reset, inSameDayAs: date)
            ? .dateTime.hour().minute()
            : reset.timeIntervalSince(date) >= 6 * 86400
                ? .dateTime.month(.abbreviated).day()
                : .dateTime.weekday(.abbreviated).hour().minute()
        return reset.formatted(format)
    }

    /// Whole currency amounts drop their cents ("$1,000"); fractional keep two.
    static func amount(_ value: Double, currency: String?) -> String {
        if let currency {
            let digits = value == value.rounded() ? 0 : 2
            return value.formatted(.currency(code: currency).precision(.fractionLength(digits)))
        }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

extension AccountsWidgetItem {
    init(account: ConnectedAccount, codex: CodexUsage?, claude: ClaudeUsage?,
         peers: [ConnectedAccount], showAccountNames: Bool) {
        let plan = account.provider == .codex ? codex?.displayPlan : claude?.planDisplayName
        let identity = account.presentation(plan: plan, among: peers)
        id = account.id
        icon = account.provider == .codex ? ServiceMark.codex : ServiceMark.claude
        service = identity.service
        // The dial already shows the service logo, so a user's own name drops a
        // repeated service prefix ("Claude · Work" reads "Work").
        var ownName: String?
        if showAccountNames, var alias = identity.alias {
            for prefix in ["\(identity.service) · ", "\(identity.service) "] where alias.hasPrefix(prefix) {
                alias = String(alias.dropFirst(prefix.count))
                break
            }
            let trimmed = alias.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { ownName = trimmed }
        }
        detail = ownName ?? identity.plan ?? ""
        title = showAccountNames ? identity.title : identity.notificationTitle

        var rings: [Ring] = []
        var budget: (used: Double, limit: Double, unit: String, currency: String?)?
        var readingAt = Date.now
        var modelReadout: (percent: Int, name: String)?
        var modelSegment: ClaudeModelLimit.RingSegment?
        var modelPercent = 0

        if let usage = codex {
            readingAt = usage.fetchedAt
            switch usage.reportedWindowShape {
            case .dual:
                rings = [Ring(percent: usage.hourlyUsedPercent, key: "5h", resetAt: usage.hourlyResetAt),
                         Ring(percent: usage.weeklyUsedPercent, key: "7d", resetAt: usage.weeklyResetAt)]
            case .weeklyOnly:
                rings = [Ring(percent: usage.weeklyUsedPercent, key: "7d", resetAt: usage.weeklyResetAt)]
            case nil:
                if let value = usage.displayableMonthlyBudget, let used = value.used, let limit = value.limit, limit > 0 {
                    let unit = value.unit ?? ""
                    let currency = unit.count == 3 && unit.lowercased() != "credit" ? unit.uppercased() : nil
                    budget = (used, limit, unit, currency)
                    rings = [Ring(percent: UsagePercentage.roundedForDisplay(used / limit * 100),
                                  key: CalendarMonthLabel.compact(containing: readingAt), resetAt: value.resetAt)]
                }
            }
        } else if let usage = claude {
            readingAt = usage.fetchedAt
            if usage.primaryMetric.kind == .spendLimit, let value = usage.spendLimit,
               value.used.isFinite, value.limit.isFinite, value.limit > 0 {
                budget = (value.used, value.limit, "", value.currencyCode)
                rings = [Ring(percent: UsagePercentage.roundedForDisplay(value.used / value.limit * 100),
                              key: CalendarMonthLabel.compact(containing: readingAt), resetAt: nil)]
            } else {
                rings = [Ring(percent: usage.usedPercent, key: usage.primaryMetricLabel, resetAt: usage.resetAt)]
                if usage.primaryMetric.kind != .sevenDay, let weekly = usage.sevenDayUtilization {
                    rings.append(Ring(percent: UsagePercentage.roundedForDisplay(weekly), key: "7d", resetAt: usage.sevenDayResetsAt))
                    if let limit = usage.displayedModelLimit {
                        modelSegment = usage.modelRingSegment
                        modelPercent = usage.modelLimitPercent
                        if usage.modelLimitIsClosest { modelReadout = (usage.modelLimitPercent, limit.modelName) }
                    }
                }
            }
        }

        self.rings = rings
        self.modelReadout = modelReadout
        self.modelSegment = modelSegment
        self.modelPercent = modelPercent
        hasReading = !rings.isEmpty
        if let budget {
            let used = AccountsWidgetText.amount(budget.used, currency: budget.currency)
            let limit = AccountsWidgetText.amount(budget.limit, currency: budget.currency)
            let unit = budget.unit.lowercased()
            budgetText = budget.currency == nil && (unit == "credit" || unit == "credits")
                ? String(localized: "\(used) of \(limit) credits")
                : String(localized: "\(used) of \(limit)")
            budgetCompactText = String(localized: "\(used)\nof \(limit)")
        } else {
            budgetText = nil
            budgetCompactText = nil
        }
    }
}

// MARK: - Timeline

struct AccountsEntry: TimelineEntry {
    let date: Date
    let items: [AccountsWidgetItem]

    static let placeholder = AccountsEntry(date: .now, items: [])
}

struct AccountsTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = AccountsEntry
    typealias Intent = AccountsConfigurationIntent

    func placeholder(in context: Context) -> AccountsEntry { .placeholder }

    func snapshot(for configuration: AccountsConfigurationIntent, in context: Context) async -> AccountsEntry {
        AccountsEntry(date: .now, items: Self.items(configuration, primaryCodex: SharedDefaults.loadCachedUsage(),
                                                     primaryClaude: SharedDefaults.loadCachedClaudeUsage()))
    }

    func timeline(for configuration: AccountsConfigurationIntent, in context: Context) async -> Timeline<AccountsEntry> {
        // The widget can refresh the primary connections itself; the app keeps
        // every other account's cached reading current.
        let snapshot = await WidgetRefreshService().refreshAvailableServices(force: false)
        let entry = AccountsEntry(date: .now, items: Self.items(configuration, primaryCodex: snapshot.codexUsage,
                                                                 primaryClaude: snapshot.claudeUsage))
        let next = WidgetRefreshPolicy.nextTimelineDate(codex: snapshot.codexUsage, claude: snapshot.claudeUsage)
        return Timeline(entries: [entry], policy: .after(next))
    }

    static func items(_ configuration: AccountsConfigurationIntent, primaryCodex: CodexUsage?,
                      primaryClaude: ClaudeUsage?) -> [AccountsWidgetItem] {
        let peers = AccountRegistry.accounts()
        let ordered = AccountRegistry.orderedAccounts()
        var chosen = ordered
        if let selection = configuration.accounts, !selection.isEmpty {
            let ids = selection.map(\.id)
            // A placed widget can keep an entity after its connection is removed.
            chosen = configuration.order == .asListed
                ? ids.compactMap { id in ordered.first { $0.id == id } }
                : ordered.filter { ids.contains($0.id) }
        }
        var items = chosen.map { account in
            // An account's own reading first; only the original connection may
            // fall back to the shared primary reading.
            let codex = account.provider == .codex
                ? SharedDefaults.loadCachedUsage(forAccountID: account.id)
                    ?? (account.connectionKind == .legacyPrimary ? primaryCodex : nil)
                : nil
            let claude = account.provider == .claude
                ? SharedDefaults.loadCachedClaudeUsage(forAccountID: account.id)
                    ?? (account.connectionKind == .legacyPrimary ? primaryClaude : nil)
                : nil
            return AccountsWidgetItem(account: account, codex: codex, claude: claude, peers: peers,
                                      showAccountNames: configuration.showAccountNames)
        }
        if configuration.order == .closestToLimit {
            items = items.enumerated().sorted {
                $0.element.worstPercent == $1.element.worstPercent
                    ? $0.offset < $1.offset : $0.element.worstPercent > $1.element.worstPercent
            }.map(\.element)
        }
        return Array(items.prefix(4))
    }
}

// MARK: - Widgets

struct AIQuotaAccountsWidget: Widget {
    let kind = "AIQuotaAccounts"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: AccountsConfigurationIntent.self, provider: AccountsTimelineProvider()) { entry in
            AccountsWidgetView(entry: entry, rows: false)
                .environment(\.colorScheme, .dark)
                .containerBackground(for: .widget) { AccountsWidgetPalette.surface }
        }
        .configurationDisplayName("Accounts")
        .description("Up to four accounts. Choose them and their order in Edit Widget.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(false)
    }
}

struct AIQuotaAccountsRowsWidget: Widget {
    let kind = "AIQuotaAccountsRows"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: AccountsConfigurationIntent.self, provider: AccountsTimelineProvider()) { entry in
            AccountsWidgetView(entry: entry, rows: true)
                .environment(\.colorScheme, .dark)
                .containerBackground(for: .widget) { AccountsWidgetPalette.surface }
        }
        .configurationDisplayName("Accounts · Two rows")
        .description("Two accounts with their reset times. Choose them in Edit Widget.")
        .supportedFamilies([.systemLarge])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(false)
    }
}

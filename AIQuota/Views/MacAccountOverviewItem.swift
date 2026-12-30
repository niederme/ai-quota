import SwiftUI
import AIQuotaKit
import MobileAccessCore

private struct MacReconnectButtonAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// A Mac-sized version of the accepted iOS overview hierarchy: dial, one
/// account identity, plan, usage and reset context. The whole surface opens
/// details; account management lives in Settings and the context menu.
struct MacAccountCard: View {
    @Environment(QuotaViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let account: ConnectedAccount
    let session: AdditionalAccountSession?
    let tokenHistory: AIQuotaKit.CodexTokenHistory?
    let availableWidth: CGFloat
    let showsAccountLabel: Bool
    let open: () -> Void
    let reconnect: () -> Void
    let highlighted: Bool

    private var codexUsage: CodexUsage? {
        MacAccountOverviewUsage.codex(account: account, isolated: session?.codexUsage,
                                      primary: viewModel.codexUsage)
    }
    private var claudeUsage: ClaudeUsage? {
        MacAccountOverviewUsage.claude(account: account, isolated: session?.claudeUsage,
                                       primary: viewModel.claudeUsage)
    }
    private var hasReading: Bool { codexUsage != nil || claudeUsage != nil }
    private var awaitingConnection: Bool { loading && !connected && !hasReading }
    private var showsProgress: Bool {
        guard loading else { return false }
        let signingIn = account.connectionKind == .isolated
            ? session?.state == .signingIn
            : (account.provider == .codex ? viewModel.codexState : viewModel.claudeState) == .signingIn
        return !hasReading || signingIn
    }
    private var loading: Bool {
        if account.connectionKind == .isolated {
            guard let session else { return false }
            return session.isLoading || session.state == .unknown ||
                session.state == .restoringSession || session.state == .signingIn
        }
        return account.provider == .codex
            ? viewModel.isCodexLoading || viewModel.isCodexRecovering
            : viewModel.isClaudeLoading || viewModel.isClaudeRecovering
    }
    private var connected: Bool {
        if account.connectionKind == .isolated { return session?.isAuthenticated == true }
        return account.provider == .codex ? viewModel.isCodexAuthenticated : viewModel.isClaudeAuthenticated
    }
    private var issue: String? {
        if account.connectionKind == .isolated { return session?.issue }
        return account.provider == .codex ? viewModel.codexError?.localizedDescription : viewModel.claudeError?.localizedDescription
    }
    private var serviceName: String { account.provider == .codex ? "Codex" : "Claude" }
    private var icon: String { account.provider == .codex ? ServiceMark.codex : ServiceMark.claude }
    private var plan: String? {
        account.provider == .codex ? codexUsage?.displayPlan : claudeUsage?.planLabel.displayName
    }
    private var identity: MobileAccessCore.AccountPresentation { account.presentation(plan: plan) }
    private var needsReconnect: Bool { viewModel.recoveryAction(for: account) == .reconnect }
    private var opensDetails: Bool {
        connected || hasReading || (account.provider == .codex && viewModel.recoveryAction(for: account) == .retry)
    }
    private var budget: (used: Double, limit: Double, unit: String, currency: String?, reset: Date?)? {
        if account.provider == .codex, codexUsage?.reportedWindowShape == nil,
           let value = codexUsage?.displayableMonthlyBudget,
           let used = value.used, let limit = value.limit {
            let unit = value.unit ?? "monthly allowance"
            let currency = unit.count == 3 && unit.lowercased() != "credit" ? unit.uppercased() : nil
            return (used, limit, unit, currency, value.resetAt)
        }
        if account.provider == .claude, claudeUsage?.primaryMetric.kind == .spendLimit,
           let value = claudeUsage?.spendLimit,
           value.used.isFinite, value.limit.isFinite, value.limit > 0 {
            return (value.used, value.limit, "monthly spend", value.currencyCode, nil)
        }
        return nil
    }
    private var primaryPercent: Int? {
        if let budget { return UsagePercentage.roundedForDisplay(budget.used / budget.limit * 100) }
        if let usage = codexUsage {
            switch usage.reportedWindowShape {
            case .dual: return usage.hourlyUsedPercent
            case .weeklyOnly: return usage.weeklyUsedPercent
            case nil: return nil
            }
        }
        return claudeUsage?.usedPercent
    }
    private var secondaryPercent: Int? {
        if codexUsage?.reportedWindowShape == .dual { return codexUsage?.weeklyUsedPercent }
        if let usage = claudeUsage, usage.primaryMetric.kind != .sevenDay,
           let weekly = usage.sevenDayUtilization { return UsagePercentage.roundedForDisplay(weekly) }
        return nil
    }
    /// The model-only weekly limit ("Fable"), shown only beside a 7d ring.
    private var modelLimit: ClaudeModelLimit? {
        guard budget == nil, secondaryPercent != nil else { return nil }
        return claudeUsage?.displayedModelLimit
    }
    private var modelPercent: Int { modelLimit == nil ? 0 : claudeUsage?.modelLimitPercent ?? 0 }
    private var modelIsClosest: Bool { modelLimit != nil && claudeUsage?.modelLimitIsClosest == true }

    private var primaryLabel: String {
        if budget != nil { return CalendarMonthLabel.compact(containing: readingAt) }
        if account.provider == .codex { return codexUsage?.reportedWindowShape == .dual ? "5h" : "7d" }
        return claudeUsage?.primaryMetricLabel ?? "5h"
    }

    private var readingAt: Date {
        codexUsage?.fetchedAt ?? claudeUsage?.fetchedAt ?? .now
    }

    private var showsTokenHistory: Bool {
        guard connected || loading, account.provider == .codex, let tokenHistory,
              tokenHistory.isAttributed(toWorkspaceID: account.workspaceID) else { return false }
        return CodexTokenHistoryView.hasVisibleData(tokenHistory)
    }

    private func activate() {
        guard !awaitingConnection else { return }
        if opensDetails { open() } else { reconnect() }
    }

    var body: some View {
        // Not a native Button: a Button runs its own mouse tracking and can swallow
        // the drag, so the grid's .onDrag never starts (seen on macOS 26).
        // Tap, keyboard (Return/Space when focused) and VoiceOver still activate it.
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 20) {
                MacAccountDial(icon: icon, primaryPercent: connected || loading ? primaryPercent : nil,
                               primaryLabel: primaryLabel, secondaryPercent: connected || loading ? secondaryPercent : nil,
                               loading: loading, connected: connected || (loading && hasReading),
                               hasIssue: !loading && issue != nil,
                               showsSecondaryPlaceholder: secondaryPercent != nil || !hasReading,
                               modelSegment: connected || loading ? (modelLimit == nil ? nil : claudeUsage?.modelRingSegment) : nil,
                               modelPercent: connected || loading ? modelPercent : 0,
                               modelReadoutName: connected || loading ? (modelIsClosest ? modelLimit?.modelName : nil) : nil)
                    .help(budget == nil ? WindowKeyText.display(primaryLabel) : String(localized: "\(CalendarMonthLabel.spoken(containing: readingAt)). Reset uses the provider's date."))
                details
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            if showsTokenHistory, let tokenHistory {
                CodexTokenHistoryView(history: tokenHistory,
                                      availableWidth: availableWidth + 2 * MacAccountDial.strokeOutset)
                    .padding(.horizontal, -MacAccountDial.strokeOutset)
                    .padding(.top, 8)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 21)
        .padding(.bottom, showsTokenHistory ? 8 : 21)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(RoundedRectangle(cornerRadius: 24))
        .overlay {
            if showsProgress {
                ProgressView()
                    .controlSize(.regular)
                    .tint(Color.overviewPrimary)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .background { MacAccountRowSurface(highlighted: highlighted, pressed: false) }
        .onTapGesture(perform: activate)
        .focusable(!awaitingConnection, interactions: .activate)
        .onKeyPress(keys: [.return, .space], phases: .down) { _ in
            activate()
            return .handled
        }
        .focusEffectDisabled()
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, activate)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityValue(loading ? "Busy, updating allowance" : "")
        .accessibilityAddTraits(loading ? .updatesFrequently : [])
        .accessibilityHint(opensDetails ? "Open account details" : "Reconnect account")
        // Overlay the secondary control as a sibling of the card surface.
        // This keeps its action independent of the card's tap.
        .overlayPreferenceValue(MacReconnectButtonAnchor.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    let bounds = geometry[anchor]
                    reconnectButton
                        .frame(width: bounds.width, height: bounds.height)
                        .position(x: bounds.midX, y: bounds.midY)
                }
            }
        }
    }

    // On the light glass a tinted bordered fill reads pale, so light mode uses
    // a solid deep-purple fill (white label, ~7:1). Dark mode keeps the tinted
    // fill with a near-white label, matching iOS: the purple label was 3.5:1
    // on the pill and read as disabled; the caption ink is ~9:1.
    @ViewBuilder
    private var reconnectButton: some View {
        Group {
            if colorScheme == .light {
                Button("Reconnect", action: reconnect)
                    .buttonStyle(.borderedProminent).tint(Color.gaugeAccent)
            } else {
                Button(action: reconnect) {
                    Text("Reconnect").foregroundStyle(Color.gaugeAccentInk)
                }
                .buttonStyle(.bordered).tint(Color.overviewAccent)
            }
        }
        .controlSize(.regular)
        .disabled(loading)
        .accessibilityLabel("Reconnect \(identity.title)")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(identity.service)
                        .font(.system(size: 20, weight: .semibold))
                        .tracking(-0.25)
                        .foregroundStyle(Color.overviewPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    statusIndicator
                }
                Text(identity.subtitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.overviewPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let budget {
                VStack(alignment: .leading, spacing: 0) {
                    Text(budgetSummary(budget))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Color.overviewResetAccent)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    if let reset = budget.reset {
                        resetCaption(primaryLabel, at: reset, monthly: true)
                    }
                }
            } else if let usage = codexUsage, usage.reportedWindowShape != nil {
                VStack(alignment: .leading, spacing: 0) {
                    if usage.reportedWindowShape == .dual,
                       ResetTimeTextFormatter.allAwaitingConfirmation([usage.hourlyResetAt, usage.weeklyResetAt]) {
                        awaitingCaption
                    } else {
                        resetCaption(primaryLabel, at: usage.reportedWindowShape == .dual ? usage.hourlyResetAt : usage.weeklyResetAt)
                        if usage.reportedWindowShape == .dual { resetCaption("7d", at: usage.weeklyResetAt) }
                    }
                }
            } else if let usage = claudeUsage {
                VStack(alignment: .leading, spacing: 0) {
                    if secondaryPercent != nil,
                       ResetTimeTextFormatter.allAwaitingConfirmation([usage.resetAt, usage.sevenDayResetsAt]) {
                        awaitingCaption
                    } else {
                        resetCaption(primaryLabel, at: usage.resetAt)
                        if secondaryPercent != nil { resetCaption("7d", at: usage.sevenDayResetsAt) }
                    }
                    if let modelLimit { modelCaption(modelLimit, usage: usage) }
                }
            }
            if let creditsUsed {
                Text("Credits used  \(creditsUsed)")
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(Color.overviewSecondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            if needsReconnect {
                reconnectButton
                    .hidden()
                    .accessibilityHidden(true)
                    .anchorPreference(key: MacReconnectButtonAnchor.self, value: .bounds) { $0 }
            }
        }
        .padding(.top, 8)
    }

    // Keep a constant slot in the title so state changes never add a detail
    // line or reduce the width available to multiline usage/reset captions.
    private var statusIndicator: some View {
        Image(systemName: issue == nil ? "info.circle" : "exclamationmark.triangle.fill")
            .font(.system(size: 13))
            .foregroundStyle(issue == nil ? Color.overviewSecondary : Color.overviewWarning)
            .frame(width: 16, height: 16)
            .opacity(status == nil ? 0 : 1)
            .help(statusExplanation ?? "")
            .accessibilityHidden(true) // Included in the full-row label below.
    }

    private var statusExplanation: String? {
        guard let status else { return nil }
        return issue.map { "\(status). \($0)" } ?? status
    }

    private var status: String? {
        // Routine refresh keeps saved readings at full strength. Only initial
        // loading and an explicit reconnect need progress over the row.
        if loading { return nil }
        if issue != nil { return hasReading ? String(localized: "Couldn’t update · Saved reading") : String(localized: "Couldn’t load allowance") }
        if !connected { return hasReading ? nil : String(localized: "Not connected") }
        if !hasReading { return String(localized: "No reading yet") }
        return nil
    }

    // Every window passed at once (a full reset): one line instead of repeating it per window.
    private var awaitingCaption: some View {
        Text(ResetTimeTextFormatter.combinedAwaitingCaption)
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(Color.overviewResetAccent)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func resetCaption(_ window: String, at date: Date?, monthly: Bool = false) -> some View {
        Text(resetText(window, at: date, monthly: monthly))
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(Color.overviewResetAccent)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The reading that is not in the dial: the model-only limit normally, or the
    /// week once the model's name has taken the dial's second line.
    private func modelCaption(_ limit: ClaudeModelLimit, usage: ClaudeUsage) -> some View {
        Text(modelCaptionText(limit, usage: usage))
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(Color.overviewResetAccent)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func modelCaptionText(_ limit: ClaudeModelLimit, usage: ClaudeUsage) -> String {
        let week = WindowKeyText.days(7)
        if modelIsClosest, let weekly = secondaryPercent {
            return String(localized: "model.limit.week", defaultValue: "\(week) \(weekly)% used",
                          comment: "Card caption shown when a model-only limit has taken the dial's second line. First value is the window key “7d”, second the percent of the weekly limit used.")
        }
        let name = limit.modelName
        if modelPercent >= 100 {
            return String(localized: "model.limit.reached", defaultValue: "\(name) limit reached · resets with \(week)",
                          comment: "Card caption. First value is a model name such as “Fable”, second the window key “7d”. The model's own weekly limit is used up and resets when the weekly window does.")
        }
        // The model's limit lives inside the weekly window and resets with it.
        if let reset = limit.resetsAt, let weeklyReset = usage.sevenDayResetsAt,
           abs(reset.timeIntervalSince(weeklyReset)) > 120, reset > .now {
            let format: Date.FormatStyle = Calendar.current.isDateInToday(reset)
                ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute()
            return String(localized: "model.limit.resets.at", defaultValue: "\(name) \(modelPercent)% · resets \(reset.formatted(format))",
                          comment: "Card caption. First value is a model name such as “Fable”, second the percent of that model's weekly limit used, third a clock time or day and time.")
        }
        return String(localized: "model.limit.resets.with", defaultValue: "\(name) \(modelPercent)% · resets with \(week)",
                      comment: "Card caption. First value is a model name such as “Fable”, second the percent of that model's weekly limit used, third the window key “7d”. The model's limit resets when the weekly window does.")
    }

    // Every caption names its window ("5h resets Wed 3:00 AM"), worded like
    // the iOS card's QuotaWindow.resetDescription so both platforms read the same.
    private func resetText(_ window: String, at date: Date?, monthly: Bool) -> String {
        let window = WindowKeyText.display(window)
        guard let date, date != .distantFuture, date != .distantPast else {
            return String(localized: "\(window) reset unavailable")
        }
        let now = Date.now
        guard date > now else { return String(localized: "\(window) reset awaiting confirmation") }
        let format: Date.FormatStyle = Calendar.current.isDate(date, inSameDayAs: now)
            ? .dateTime.hour().minute()
            : monthly || date.timeIntervalSince(now) >= 6 * 86400
                ? .dateTime.month(.abbreviated).day().hour().minute()
                : .dateTime.weekday(.abbreviated).hour().minute()
        return String(localized: "reset.at", defaultValue: "\(window) resets \(date.formatted(format))",
                      comment: "Reset caption at a calendar time. First value is a window key such as “7d”, second a clock time or day and time such as “Wed 3:00 PM”, never a duration. Means the window resets at that time.")
    }

    /// Paid usage credits spent this month on a personal Claude plan (usage
    /// past the plan limits). Same line as the iOS card; hidden at zero.
    private var creditsUsed: String? {
        guard budget == nil, connected, let credits = claudeUsage?.usageCredits,
              credits.spent.isFinite, credits.spent > 0 else { return nil }
        if let code = credits.currencyCode { return credits.spent.formatted(.currency(code: code)) }
        return String(localized: "\(credits.spent.formatted(.number.precision(.fractionLength(0...2)))) credits")
    }

    /// Matches iOS: whole currency amounts drop their cents ("$1,000"), fractional keep two.
    private func amount(_ value: Double, currency: String?) -> String {
        if let currency {
            let digits = value == value.rounded() ? 0 : 2
            return value.formatted(.currency(code: currency).precision(.fractionLength(digits)))
        }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// One line, same as iOS: "434.19 of 7,000 credits" or "$654.98 of $1,000".
    private func budgetSummary(_ budget: (used: Double, limit: Double, unit: String,
                                           currency: String?, reset: Date?)) -> String {
        let unit = budget.unit.lowercased()
        let used = amount(budget.used, currency: budget.currency), limit = amount(budget.limit, currency: budget.currency)
        return budget.currency == nil && (unit == "credit" || unit == "credits")
            ? String(localized: "\(used) of \(limit) credits")
            : String(localized: "\(used) of \(limit)")
    }

    private var accessibilitySummary: String {
        let period = budget == nil ? WindowKeyText.display(primaryLabel) : CalendarMonthLabel.spoken(containing: readingAt)
        let percentage = primaryPercent.map { String(localized: ", \($0) percent used, \(period)") } ?? ""
        let weekly = secondaryPercent.map { String(localized: ", \($0) percent used in 7d") } ?? ""
        let model = modelLimit.map { String(localized: ", \($0.modelName) limit \(modelPercent) percent used") } ?? ""
        let secondary = weekly + model
        let activity = loading ? (hasReading ? String(localized: "Refreshing saved reading") : String(localized: "Connecting")) : statusExplanation
        let credits = creditsUsed.map { ", " + String(localized: "Credits used: \($0)") } ?? ""
        return "\(self.identity.title)\(percentage)\(secondary)\(credits)\(activity.map { ", \($0)" } ?? "")"
    }
}

/// Match the iOS resting card, with stronger hover/focus and press feedback.
struct MacAccountRowSurface: View {
    let highlighted: Bool
    let pressed: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 24)
            .fill(Color.overviewGlass)
            .overlay { Color.overviewAccent.opacity(pressed ? 0.05 : highlighted ? 0.03 : 0) }
            .overlay(alignment: .top) {
                Color.overviewGlassHighlight.frame(height: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .allowsHitTesting(false)
    }
}

/// Keep the empty sheet in the same layout as connected services. The Connect
/// control is native; the rest of the row offers the same connection action.
struct MacAccountPlaceholderRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pressed = false
    let service: ServiceType
    let availableWidth: CGFloat
    let highlighted: Bool
    let connect: () -> Void

    private var name: String { service == .codex ? "Codex" : "Claude" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 20) {
                MacAccountDial(icon: service == .codex ? ServiceMark.codex : ServiceMark.claude,
                               primaryPercent: nil, primaryLabel: "5h", secondaryPercent: nil,
                               loading: false, connected: false, hasIssue: false)
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name)
                            .font(.system(size: 20, weight: .semibold)).tracking(-0.25)
                        Text("Not connected")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(Color.overviewPrimary)
                    placeholderBar(width: 136)
                    placeholderBar(width: 172)
                    Button("Connect", action: connect)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(Color.overviewAccent)
                        .padding(.top, 4)
                        .accessibilityLabel("Connect \(name)")
                }
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if service == .codex {
                CodexEmptyTokenHistoryView(availableWidth: availableWidth + 2 * MacAccountDial.strokeOutset)
                    .padding(.horizontal, -MacAccountDial.strokeOutset)
                    .opacity(0.6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 21)
        .padding(.bottom, service == .codex ? 8 : 21)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 24))
        .background { MacAccountRowSurface(highlighted: highlighted, pressed: pressed) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
        .onTapGesture(perform: connect)
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.return, .space], phases: .down) { _ in connect(); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), not connected")
        .accessibilityAction(named: "Connect", connect)
    }

    private func placeholderBar(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.overviewTrack)
            .frame(maxWidth: width)
            .frame(height: 8)
            .frame(height: 16)
            .accessibilityHidden(true)
    }
}

struct MacFooterButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @FocusState private var focused: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.overviewPrimary)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .background((configuration.isPressed ? Color.overviewGlassHighlight : Color.overviewGlass)
                            .opacity(hovered || focused || configuration.isPressed ? 1 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .focused($focused)
            .focusEffectDisabled()
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}

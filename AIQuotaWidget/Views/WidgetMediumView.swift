import SwiftUI
import AIQuotaKit
import MobileAccessCore

private let widgetAccentColor = Color(red: 0.62, green: 0.22, blue: 0.93)
private let widgetOverageColor = Color(red: 1.0, green: 0.65, blue: 0.0)

private struct WidgetDetailRowData: Identifiable {
    let label: LocalizedStringResource
    let value: String
    let icon: String
    let tint: Color
    var labelTint: Color = .secondary
    var valueTint: Color = .primary
    var usesTwoLineLayout = false

    var id: String { "\(label.key)-\(value)-\(icon)" }
}

private struct WidgetServiceSnapshot {
    let label: String
    let icon: String
    let primaryPercent: Int
    let primaryLimitReached: Bool
    let showsPrimaryMetric: Bool
    let secondaryPercent: Int
    let showsSecondaryMetric: Bool
    let primaryLabel: String
    let secondaryLabel: String
    let resetSeconds: Int
    let weeklyResetSeconds: Int
    let secondaryLimitReached: Bool
    let detailRows: [WidgetDetailRowData]
    let detailFooter: String
    let alertText: String?
    var monthlyBudget: CodexUsage.MonthlyBudget? = nil
    var usageUnavailable = false
    var modelSegment: ClaudeModelLimit.RingSegment? = nil
    var modelPercent: Int = 0
    var modelReadoutName: String? = nil

    var statusColor: Color {
        if (showsPrimaryMetric && primaryLimitReached) || (showsSecondaryMetric && secondaryLimitReached) { return .red }
        let worst = max(showsPrimaryMetric ? primaryPercent : 0, showsSecondaryMetric ? secondaryPercent : 0,
                        showsSecondaryMetric && modelSegment != nil ? modelPercent : 0)
        if worst >= 95 { return .red }
        if worst >= 85 { return Color(red: 1.0, green: 0.65, blue: 0.0) }
        return widgetAccentColor
    }
}

private extension QuotaEntry {
    func snapshot(for service: ServiceType) -> WidgetServiceSnapshot? {
        switch service {
        case .codex:
            guard let usage = codexUsage else { return nil }
            if usage.reportedWindowShape == nil, let budget = usage.displayableMonthlyBudget {
                return WidgetServiceSnapshot(
                    label: displayName(for: .codex), icon: ServiceMark.codex,
                    primaryPercent: Int(min(100, budget.utilization ?? 0)),
                    primaryLimitReached: (budget.utilization ?? 0) >= 100,
                    showsPrimaryMetric: true,
                    secondaryPercent: 0, showsSecondaryMetric: false,
                    primaryLabel: "monthly", secondaryLabel: "",
                    resetSeconds: 0, weeklyResetSeconds: 0,
                    secondaryLimitReached: false,
                    detailRows: [
                        WidgetDetailRowData(label: "Used", value: widgetCreditAmount(budget.used ?? 0), icon: "chart.bar.fill", tint: widgetAccentColor),
                        WidgetDetailRowData(label: "Limit", value: String(localized: "\(widgetCreditAmount(budget.limit ?? 0)) credits"), icon: "sparkles", tint: .secondary),
                        WidgetDetailRowData(label: "Plan", value: usage.displayPlan, icon: "person.fill", tint: .secondary),
                    ],
                    detailFooter: String(localized: "Monthly credits"),
                    alertText: nil,
                    monthlyBudget: budget
                )
            }
            guard usage.reportedWindowShape != nil else {
                return WidgetServiceSnapshot(
                    label: displayName(for: .codex), icon: ServiceMark.codex,
                    primaryPercent: 0, primaryLimitReached: false, showsPrimaryMetric: false,
                    secondaryPercent: 0, showsSecondaryMetric: false,
                    primaryLabel: "", secondaryLabel: "", resetSeconds: 0,
                    weeklyResetSeconds: 0, secondaryLimitReached: false,
                    detailRows: [WidgetDetailRowData(label: "Plan", value: usage.displayPlan, icon: "person.fill", tint: .secondary)],
                    detailFooter: String(localized: "Usage unavailable"), alertText: nil,
                    usageUnavailable: true
                )
            }
            let hasHourlyWindow = usage.hasHourlyWindow
            let weeklyOnly = usage.reportsWeeklyOnlyWindow
            var detailRows = [
                WidgetDetailRowData(
                    label: "Used",
                    value: "\(usage.weeklyUsedPercent)%",
                    icon: "sparkles",
                    tint: usage.limitReached ? .red : widgetAccentColor
                ),
                WidgetDetailRowData(
                    label: "Plan",
                    value: usage.displayPlan,
                    icon: "person.fill",
                    tint: .secondary
                ),
            ]
            if let balance = usage.creditBalance {
                detailRows.append(
                    WidgetDetailRowData(
                        label: "Balance",
                        value: widgetCodexDollarAmount(balance),
                        icon: "creditcard.fill",
                        tint: .secondary
                    )
                )
            }
            if let spent = usage.bonusCreditsSpentThisMonth, spent > 0 {
                detailRows.append(
                    WidgetDetailRowData(
                        label: "Spent",
                        value: widgetCodexDollarAmount(spent),
                        icon: "plus.circle.fill",
                        tint: widgetOverageColor,
                        labelTint: widgetOverageColor,
                        valueTint: widgetOverageColor
                    )
                )
            }
            return WidgetServiceSnapshot(
                label: displayName(for: .codex),
                icon: ServiceMark.codex,
                primaryPercent: weeklyOnly ? usage.weeklyUsedPercent : (hasHourlyWindow ? usage.hourlyUsedPercent : 0),
                primaryLimitReached: weeklyOnly ? usage.isWeeklyExhausted : (hasHourlyWindow && usage.hourlyUsedPercent >= 100),
                showsPrimaryMetric: weeklyOnly || hasHourlyWindow,
                secondaryPercent: usage.weeklyUsedPercent,
                showsSecondaryMetric: !weeklyOnly,
                primaryLabel: weeklyOnly ? "7d" : "5h",
                secondaryLabel: "7d",
                resetSeconds: weeklyOnly ? usage.weeklyResetAfterSeconds : usage.hourlyResetAfterSeconds,
                weeklyResetSeconds: usage.weeklyResetAfterSeconds,
                secondaryLimitReached: usage.isWeeklyExhausted,
                detailRows: detailRows,
                detailFooter: widgetCountdownText(windowKey: "7d", seconds: usage.weeklyResetAfterSeconds),
                alertText: usage.limitReached ? String(localized: "Limit reached") : nil
            )

        case .claude:
            guard let usage = claudeUsage else { return nil }
            var detailRows = [
                WidgetDetailRowData(
                    label: "Used",
                    value: usage.primaryMetric.utilization == nil ? "--" : "\(usage.usedPercent)%",
                    icon: "sparkles",
                    tint: usage.limitReached ? .red : widgetAccentColor
                ),
                WidgetDetailRowData(
                    label: "Plan",
                    value: usage.planDisplayName,
                    icon: "person.fill",
                    tint: .secondary
                ),
            ]
            if let credits = usage.usageCredits, credits.spent > 0 {
                let tint: Color = credits.limitReached || credits.severity == .critical
                    ? .red
                    : widgetOverageColor
                detailRows.append(
                    WidgetDetailRowData(
                        label: "Fable 5 / Post-Limit",
                        value: String(localized: "\(widgetUsageCreditsSpend(credits)) spent"),
                        icon: "plus.circle.fill",
                        tint: tint,
                        labelTint: tint,
                        valueTint: tint,
                        usesTwoLineLayout: true
                    )
                )
            }
            return WidgetServiceSnapshot(
                label: displayName(for: .claude),
                icon: ServiceMark.claude,
                primaryPercent: usage.usedPercent,
                primaryLimitReached: usage.limitReached,
                showsPrimaryMetric: true,
                secondaryPercent: Int(usage.sevenDayUtilization?.rounded() ?? 0),
                showsSecondaryMetric: true,
                primaryLabel: usage.primaryMetricLabel,
                secondaryLabel: "7d",
                resetSeconds: usage.resetAfterSeconds ?? 0,
                weeklyResetSeconds: usage.sevenDayResetAfterSeconds ?? 0,
                secondaryLimitReached: (usage.sevenDayUtilization ?? 0) >= 100,
                detailRows: detailRows,
                detailFooter: usage.sevenDayResetAfterSeconds.map { widgetCountdownText(windowKey: "7d", seconds: $0) } ?? "",
                alertText: usage.limitReached ? String(localized: "Limit reached") : nil,
                modelSegment: usage.modelRingSegment,
                modelPercent: usage.modelLimitPercent,
                modelReadoutName: usage.modelLimitIsClosest ? usage.displayedModelLimit?.modelName : nil
            )
        }
    }
}

/// "7d resets 2d 3h": the window key, then a compact countdown.
private func widgetCountdownText(windowKey: String, seconds: Int) -> String {
    let days = seconds / 86400
    let hours = (seconds % 86400) / 3600
    let minutes = (seconds % 3600) / 60
    let countdown: String
    if days > 0 { countdown = WindowKeyText.pair(WindowKeyText.days(days), WindowKeyText.hours(hours)) }
    else if hours > 0 { countdown = WindowKeyText.pair(WindowKeyText.hours(hours), WindowKeyText.minutes(minutes)) }
    else { countdown = WindowKeyText.minutes(minutes) }
    return String(localized: "reset.countdown", defaultValue: "\(WindowKeyText.display(windowKey)) resets \(countdown)",
                  comment: "Widget footer countdown. First value is a window key such as “7d”, second a remaining duration such as “2d 3h”, never a clock time. Means the window resets IN that much time.")
}

private func widgetUsageCreditsSpend(_ credits: ClaudeUsage.UsageCredits) -> String {
    if let currencyCode = credits.currencyCode {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: credits.spent)) ?? widgetCreditAmount(credits.spent)
    }
    return widgetCreditAmount(credits.spent)
}

private func widgetCodexDollarAmount(_ credits: Double) -> String {
    let amount = credits / 25.0
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = "USD"
    formatter.minimumFractionDigits = 2
    formatter.maximumFractionDigits = 2
    return formatter.string(from: NSNumber(value: amount)) ?? String(format: "$%.2f", amount)
}

private func widgetCreditAmount(_ amount: Double) -> String {
    let absAmount = abs(amount)
    if absAmount >= 1_000 {
        return String(format: "%.1fk", amount / 1_000)
    }
    if absAmount >= 100 || amount.rounded() == amount {
        return "\(Int(amount.rounded()))"
    }
    let formatted = String(format: "%.1f", amount)
    return formatted.hasSuffix(".0") ? String(formatted.dropLast(2)) : formatted
}

private struct WidgetHeaderView: View {
    let title: String
    /// Calendar-month key ("30d") when the ring shows a monthly budget.
    let monthlyLabel: String?

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(widgetAccentColor.opacity(0.18))
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(widgetAccentColor)
                    .frame(width: 5, height: 5)
            }
            Text(title).privacySensitive()
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            if let monthlyLabel {
                ringKey(label: monthlyLabel, opacity: 1.0)
            } else {
                ringKey(label: "5h", opacity: 1.0)
                ringKey(label: "7d", opacity: 0.5)
            }
        }
    }

    private func ringKey(label: String, opacity: Double) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(widgetAccentColor.opacity(opacity))
                .frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(widgetAccentColor.opacity(opacity))
        }
    }
}

private struct WidgetDetailRowView: View {
    let row: WidgetDetailRowData
    let iconSize: CGFloat
    let iconWidth: CGFloat

    var body: some View {
        HStack(alignment: row.usesTwoLineLayout ? .top : .center, spacing: 5) {
            Image(systemName: row.icon)
                .font(.system(size: iconSize))
                .foregroundStyle(row.tint)
                .frame(width: iconWidth)

            if row.usesTwoLineLayout {
                VStack(alignment: .leading, spacing: 1) {
                    label
                    value
                }
            } else {
                label
                value
            }
        }
    }

    private var label: some View {
        Text("\(String(localized: row.label)):")
            .font(.caption2)
            .foregroundStyle(row.labelTint)
    }

    private var value: some View {
        Text(row.value)
            .font(.caption2.monospacedDigit().bold())
            .foregroundStyle(row.valueTint)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

private struct WidgetStatsColumn: View {
    let snapshot: WidgetServiceSnapshot?
    let emptyLabel: String
    let showsFooter: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let snapshot {
                if let alertText = snapshot.alertText {
                    Label(alertText, systemImage: "exclamationmark.octagon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.red)
                        .padding(.bottom, 3)
                }

                ForEach(snapshot.detailRows) { row in
                    WidgetDetailRowView(row: row, iconSize: 9, iconWidth: 13)
                }

                if showsFooter {
                    Text(snapshot.detailFooter)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.top, 4)
                }
                Spacer(minLength: 0)
            } else {
                Text("Sign in to AIQuota")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text("Connect \(emptyLabel) in the menu bar app.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WidgetMediumStatsColumn: View {
    let snapshot: WidgetServiceSnapshot?
    let emptyLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let snapshot {
                if let alertText = snapshot.alertText {
                    Label(alertText, systemImage: "exclamationmark.octagon.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                }

                ForEach(snapshot.detailRows) { row in
                    WidgetDetailRowView(row: row, iconSize: 9, iconWidth: 13)
                }

                Text(snapshot.detailFooter)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.top, 4)

                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                Text("Sign in to AIQuota")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text("Connect \(emptyLabel) in the menu bar app.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct WidgetSingleGaugePanel: View {
    let snapshot: WidgetServiceSnapshot?
    let service: ServiceType
    let emptyLabel: String
    let gaugeSize: CGFloat

    var body: some View {
        Group {
            if let snapshot {
                if let budget = snapshot.monthlyBudget {
                    WidgetBudgetView(budget: budget, size: gaugeSize, label: snapshot.label)
                } else if snapshot.usageUnavailable {
                    WidgetUnavailableView(size: gaugeSize, label: snapshot.label)
                } else {
                    WidgetGaugeView(
                    primaryPercent: snapshot.primaryPercent,
                    primaryLimitReached: snapshot.primaryLimitReached,
                    showsPrimaryMetric: snapshot.showsPrimaryMetric,
                    secondaryPercent: snapshot.secondaryPercent,
                    showsSecondaryMetric: snapshot.showsSecondaryMetric,
                    icon: snapshot.icon,
                    label: snapshot.label,
                    primaryLabel: snapshot.primaryLabel,
                    secondaryLabel: snapshot.secondaryLabel,
                    resetSeconds: snapshot.resetSeconds,
                    weeklyResetSeconds: snapshot.weeklyResetSeconds,
                    secondaryLimitReached: snapshot.secondaryLimitReached,
                    size: gaugeSize,
                    modelSegment: snapshot.modelSegment,
                    modelPercent: snapshot.modelPercent,
                    modelReadoutName: snapshot.modelReadoutName
                    )
                }
            } else {
                WidgetEmptyGaugeView(
                    icon: service == .claude ? ServiceMark.claude : ServiceMark.codex,
                    label: emptyLabel,
                    size: gaugeSize
                )
            }
        }
    }
}

private struct WidgetEmptyGaugeView: View {
    let icon: String
    let label: String
    let size: CGFloat

    var body: some View {
        VStack(spacing: size * 0.04) {
            ZStack {
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(.fill.tertiary, style: StrokeStyle(lineWidth: size * 0.08, lineCap: .butt))
                    .rotationEffect(.degrees(135))
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(.fill.tertiary, style: StrokeStyle(lineWidth: size * 0.08, lineCap: .butt))
                    .rotationEffect(.degrees(135))
                    .padding(size * 0.08)
                VStack(spacing: 4) {
                    Image(icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size * 0.16, height: size * 0.16)
                        .foregroundStyle(widgetAccentColor.opacity(0.35))
                    Text("—")
                        .font(.system(size: size * 0.17, weight: .bold, design: .rounded))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: size, height: size)

            VStack(spacing: 2) {
                Text(label)
                    .font(.system(size: size * 0.125, weight: .bold))
                    .foregroundStyle(.secondary)
                Text("Not connected")
                    .font(.system(size: size * 0.1, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .multilineTextAlignment(.center)
    }
}

private struct WidgetServiceDetailPanel: View {
    let snapshot: WidgetServiceSnapshot
    let gaugeSize: CGFloat
    let detailSpacing: CGFloat

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let budget = snapshot.monthlyBudget {
                    WidgetBudgetView(budget: budget, size: gaugeSize, label: snapshot.label)
                } else if snapshot.usageUnavailable {
                    WidgetUnavailableView(size: gaugeSize, label: snapshot.label)
                } else {
                    WidgetGaugeView(
                primaryPercent: snapshot.primaryPercent,
                primaryLimitReached: snapshot.primaryLimitReached,
                showsPrimaryMetric: snapshot.showsPrimaryMetric,
                secondaryPercent: snapshot.secondaryPercent,
                showsSecondaryMetric: snapshot.showsSecondaryMetric,
                icon: snapshot.icon,
                label: snapshot.label,
                primaryLabel: snapshot.primaryLabel,
                secondaryLabel: snapshot.secondaryLabel,
                resetSeconds: snapshot.resetSeconds,
                weeklyResetSeconds: snapshot.weeklyResetSeconds,
                secondaryLimitReached: snapshot.secondaryLimitReached,
                size: gaugeSize,
                modelSegment: snapshot.modelSegment,
                modelPercent: snapshot.modelPercent,
                modelReadoutName: snapshot.modelReadoutName
                    )
                }
            }
            .frame(width: gaugeSize + 18)

            VStack(alignment: .leading, spacing: detailSpacing) {
                if let alertText = snapshot.alertText {
                    Label(alertText, systemImage: "exclamationmark.octagon.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                }

                ForEach(snapshot.detailRows) { row in
                    WidgetDetailRowView(row: row, iconSize: 10, iconWidth: 14)
                }

                Spacer(minLength: 0)

                Text(snapshot.detailFooter)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct WidgetEmptyDetailPanel: View {
    let icon: String
    let label: String
    let gaugeSize: CGFloat

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 6) {
                Image(icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(widgetAccentColor.opacity(0.3))
                Text("—")
                    .font(.title.bold())
                    .foregroundStyle(.tertiary)
                Text(label)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            .frame(width: gaugeSize + 18)

            VStack(alignment: .leading, spacing: 5) {
                Text("Not connected")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text("Sign in to AIQuota to load this service in the widget.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct WidgetSingleServiceMediumView: View {
    let entry: QuotaEntry

    private var service: ServiceType {
        entry.selectedService
    }

    var body: some View {
        let snapshot = entry.snapshot(for: service)

        Group {
            if entry.selectedAccountUnavailable {
                WidgetMissingSelectionView(label: entry.displayName(for: service))
            } else {
                HStack(spacing: 0) {
                    WidgetSingleGaugePanel(snapshot: snapshot, service: service, emptyLabel: entry.displayName(for: service), gaugeSize: 88)
                        .frame(width: 128)

                    Divider()
                        .padding(.vertical, 22)

                    WidgetMediumStatsColumn(
                        snapshot: snapshot,
                        emptyLabel: entry.displayName(for: service)
                    )
                    .padding(.leading, 18)
                    .padding(.trailing, 18)
                    .padding(.top, 18)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .privacySensitive()
    }
}

struct WidgetMediumView: View {
    let entry: QuotaEntry

    var body: some View {
        Group {
            // Exactly one service enrolled → centered single gauge.
            // Zero (never enrolled / after reset) or two → dual layout.
            if entry.enrolledServices.count == 1 {
                singleLayout
            } else {
                dualLayout
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .privacySensitive()
    }

    private var dualLayout: some View {
        HStack(spacing: 0) {
            gaugeSlot(for: .codex, size: 80).frame(maxWidth: .infinity)
            Divider().padding(.vertical, 12)
            gaugeSlot(for: .claude, size: 80).frame(maxWidth: .infinity)
        }
    }

    private var singleLayout: some View {
        // `enrolledServices.count == 1` is guaranteed at call site
        let service = entry.enrolledServices.first ?? .codex
        return gaugeSlot(for: service, size: 90)
    }

    // MARK: - Gauge slot

    @ViewBuilder
    private func gaugeSlot(for service: ServiceType, size: CGFloat) -> some View {
        switch service {
        case .codex:
            if let u = entry.codexUsage {
                if u.reportedWindowShape == nil, let budget = u.displayableMonthlyBudget {
                    WidgetBudgetView(budget: budget, size: size, label: entry.displayName(for: .codex))
                } else if u.reportedWindowShape != nil {
                let hasHourlyWindow = u.hasHourlyWindow
                let weeklyOnly = u.reportsWeeklyOnlyWindow
                WidgetGaugeView(
                    primaryPercent: weeklyOnly ? u.weeklyUsedPercent : (hasHourlyWindow ? u.hourlyUsedPercent : 0),
                    primaryLimitReached: weeklyOnly ? u.isWeeklyExhausted : (hasHourlyWindow && u.hourlyUsedPercent >= 100),
                    showsPrimaryMetric: weeklyOnly || hasHourlyWindow,
                    secondaryPercent: u.weeklyUsedPercent,
                    showsSecondaryMetric: !weeklyOnly,
                    icon: ServiceMark.codex,
                    label: entry.displayName(for: .codex),
                    primaryLabel: weeklyOnly ? "7d" : "5h",
                    secondaryLabel: "7d",
                    resetSeconds: weeklyOnly ? u.weeklyResetAfterSeconds : u.hourlyResetAfterSeconds,
                    weeklyResetSeconds: u.weeklyResetAfterSeconds,
                    secondaryLimitReached: u.isWeeklyExhausted,
                    size: size
                )
                } else {
                    unavailableSlot(icon: ServiceMark.codex, label: entry.displayName(for: .codex))
                }
            } else {
                emptySlot(icon: ServiceMark.codex, label: entry.displayName(for: .codex))
            }

        case .claude:
            if let u = entry.claudeUsage {
                WidgetGaugeView(
                    primaryPercent: u.usedPercent,
                    primaryLimitReached: u.limitReached,
                    showsPrimaryMetric: true,
                    secondaryPercent: Int(u.sevenDayUtilization?.rounded() ?? 0),
                    showsSecondaryMetric: true,
                    icon: ServiceMark.claude,
                    label: entry.displayName(for: .claude),
                    primaryLabel: u.primaryMetricLabel,
                    secondaryLabel: "7d",
                    resetSeconds: u.resetAfterSeconds ?? 0,
                    weeklyResetSeconds: u.sevenDayResetAfterSeconds ?? 0,
                    secondaryLimitReached: (u.sevenDayUtilization ?? 0) >= 100,
                    size: size,
                    modelSegment: u.modelRingSegment,
                    modelPercent: u.modelLimitPercent,
                    modelReadoutName: u.modelLimitIsClosest ? u.displayedModelLimit?.modelName : nil
                )
            } else {
                emptySlot(icon: ServiceMark.claude, label: entry.displayName(for: .claude))
            }
        }
    }

    private func emptySlot(icon: String, label: String) -> some View {
        VStack(spacing: 6) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                .foregroundStyle(WidgetGaugeView.accent.opacity(0.3))
            Text(label).font(.caption.bold()).foregroundStyle(.secondary)
            Text("Sign in to AIQuota").font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }

    private func unavailableSlot(icon: String, label: String) -> some View {
        VStack(spacing: 6) {
            Image(icon).resizable().scaledToFit().frame(width: 28, height: 28)
            Text(label).font(.caption.bold())
            Text("Usage unavailable").font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }
}

struct WidgetLargeView: View {
    let entry: QuotaEntry

    var body: some View {
        VStack(spacing: 0) {
            WidgetHeaderView(title: "AIQuota", monthlyLabel: entry.codexUsage.flatMap {
                $0.reportedWindowShape == nil && $0.displayableMonthlyBudget != nil
                    ? CalendarMonthLabel.compact(containing: $0.fetchedAt) : nil
            })
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 12)
            Divider()

            GeometryReader { geometry in
                let topHeight = geometry.size.height * 0.64
                let bottomHeight = max(0, geometry.size.height - topHeight - 1)

                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 0) {
                        largeGaugeColumn(for: .codex)
                            .frame(maxWidth: .infinity)
                        Divider()
                        largeGaugeColumn(for: .claude)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(height: topHeight, alignment: .center)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                    Divider()

                    HStack(alignment: .top, spacing: 0) {
                        WidgetStatsColumn(
                            snapshot: entry.snapshot(for: .codex),
                            emptyLabel: entry.displayName(for: .codex),
                            showsFooter: false
                        )
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Divider()

                        WidgetStatsColumn(
                            snapshot: entry.snapshot(for: .claude),
                            emptyLabel: entry.displayName(for: .claude),
                            showsFooter: false
                        )
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: bottomHeight, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .privacySensitive()
    }

    @ViewBuilder
    private func largeGaugeColumn(for service: ServiceType) -> some View {
        WidgetSingleGaugePanel(snapshot: entry.snapshot(for: service), service: service, emptyLabel: entry.displayName(for: service), gaugeSize: 96)
    }
}

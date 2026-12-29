import SwiftUI
import AIQuotaKit
import MobileAccessCore

struct WidgetBudgetView: View {
    let budget: CodexUsage.MonthlyBudget
    let size: CGFloat
    var label: String = "Codex"

    private var used: Double { budget.used ?? 0 }
    private var limit: Double { budget.limit ?? 1 }
    private var fraction: Double { min(1, max(0, used / limit)) }

    var body: some View {
        VStack(spacing: size * 0.04) {
            ZStack {
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(.fill.tertiary, style: StrokeStyle(lineWidth: size * 0.11))
                    .rotationEffect(.degrees(135))
                Circle()
                    .trim(from: 0, to: 0.75 * fraction)
                    .stroke(WidgetGaugeView.accent, style: StrokeStyle(lineWidth: size * 0.11))
                    .rotationEffect(.degrees(135))
                VStack(spacing: 2) {
                    Image(ServiceMark.codex)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size * 0.16, height: size * 0.16)
                    Text(used.formatted(.number.precision(.fractionLength(0...1))))
                        .font(.system(size: size * 0.17, weight: .bold, design: .rounded))
                    Text("of \(limit.formatted(.number.precision(.fractionLength(0))))")
                        .font(.system(size: size * 0.1))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .frame(width: size, height: size)
            Text(label).privacySensitive()
                .font(.system(size: size * 0.125, weight: .bold))
            Text("credits this month")
                .font(.system(size: size * 0.1))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(used) of \(limit) monthly credits used")
    }
}

struct WidgetUnavailableView: View {
    let size: CGFloat
    var label: String = "Codex"

    var body: some View {
        VStack(spacing: 4) {
            Image(ServiceMark.codex)
                .resizable().scaledToFit()
                .frame(width: size * 0.25, height: size * 0.25)
            Text("—").font(.title.bold()).foregroundStyle(.tertiary)
            Text(label).privacySensitive().font(.caption.bold())
            Text("Usage unavailable").font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .frame(width: size + 18, height: size + 18)
    }
}

/// Non-interactive quota gauge for widget use, with an optional secondary ring.
struct WidgetGaugeView: View {

    static let accent = Color(red: 0.62, green: 0.22, blue: 0.93)

    let primaryPercent: Int
    let primaryLimitReached: Bool
    let showsPrimaryMetric: Bool
    let secondaryPercent: Int
    let showsSecondaryMetric: Bool
    let icon: String        // xcassets image name (SVG)
    let label: String
    let primaryLabel: String   // e.g. "5h"
    let secondaryLabel: String // e.g. "7d"
    let resetSeconds: Int
    let weeklyResetSeconds: Int
    let secondaryLimitReached: Bool
    let size: CGFloat
    /// A model-only limit ("Fable") inside the weekly window: a thin track inside
    /// the inner ring, its own percent used, and its name once it is the limit the
    /// account is closest to and takes the second readout line.
    var modelSegment: ClaudeModelLimit.RingSegment? = nil
    var modelPercent: Int = 0
    var modelReadoutName: String? = nil

    private var showsModel: Bool { showsSecondaryMetric && modelSegment != nil }

    private var statusColor: Color {
        if (showsPrimaryMetric && primaryLimitReached) || (showsSecondaryMetric && secondaryLimitReached) { return .red }
        let worst = max(showsPrimaryMetric ? primaryPercent : 0, showsSecondaryMetric ? secondaryPercent : 0,
                        showsModel ? modelPercent : 0)
        if worst >= 95 { return .red }
        if worst >= 85 { return Color(red: 1.0, green: 0.65, blue: 0.0) }
        return Self.accent
    }

    private var primaryFill:   Double { Double(max(0, min(100, primaryPercent)))   / 100.0 }
    private var secondaryFill: Double { Double(max(0, min(100, secondaryPercent))) / 100.0 }
    private var secondaryOpacity: Double {
        return max(showsPrimaryMetric ? primaryPercent : 0, showsSecondaryMetric ? secondaryPercent : 0) >= 85 ? 0.65 : 0.45
    }

    // Scaled dimensions — outer ring wider, inner narrower, 2pt-equivalent gap between them.
    // At size=100: dual outer=9, inner=7, gap=2; single outer=11.
    // Inset half the extra stroke so the outer footprint stays fixed.
    private var outerLW: CGFloat { size * (showsSecondaryMetric ? 0.090 : 0.110) }
    private var primaryInset: CGFloat { showsSecondaryMetric ? 0 : size * 0.010 }
    private var innerLW: CGFloat { size * 0.070 }
    private var innerPad: CGFloat { outerLW / 2 + size * 0.020 + innerLW / 2 }
    private var modelLW: CGFloat { size * 0.020 }
    private var modelPad: CGFloat { innerPad + innerLW / 2 + size * 0.015 + modelLW / 2 }
    private var iconPt:   CGFloat { size * 0.16 }
    private var primPt:   CGFloat { size * 0.175 }
    // A model name is longer than "7d"; a smaller line stays clear of the model track.
    private var secPt:    CGFloat { size * (showsModel && modelReadoutName != nil ? 0.100 : 0.125) }
    private var labelPt:  CGFloat { size * 0.125 }
    private var resetPt:  CGFloat { size * 0.100 }
    private var showsSecondaryResetLine: Bool {
        showsPrimaryMetric && showsSecondaryMetric && (secondaryPercent >= 85 || secondaryLimitReached)
    }

    var body: some View {
        VStack(spacing: size * 0.04) {
            ZStack {
                // ── Outer track ───────────────────────────────────────
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(.fill.tertiary, style: StrokeStyle(lineWidth: outerLW, lineCap: .butt))
                    .rotationEffect(.degrees(135))
                    .padding(primaryInset)

                if showsPrimaryMetric {
                    Circle()
                        .trim(from: 0, to: 0.75 * primaryFill)
                        .stroke(statusColor, style: StrokeStyle(lineWidth: outerLW, lineCap: .butt))
                        .rotationEffect(.degrees(135))
                        .padding(primaryInset)
                }

                if showsSecondaryMetric {
                    // ── Inner track (touching) ────────────────────────────
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(.fill.tertiary, style: StrokeStyle(lineWidth: innerLW, lineCap: .butt))
                        .rotationEffect(.degrees(135))
                        .padding(innerPad)

                    Circle()
                        .trim(from: 0, to: 0.75 * secondaryFill)
                        .stroke(statusColor.opacity(secondaryOpacity), style: StrokeStyle(lineWidth: innerLW, lineCap: .butt))
                        .rotationEffect(.degrees(135))
                        .padding(innerPad)

                    if let modelSegment {
                        // ── Model-only limit: thin track inside the inner ring, tick at its cap.
                        // It takes the inner ring's tone, never the outer ring's. ──
                        Circle()
                            .trim(from: 0, to: 0.75 * modelSegment.share)
                            .stroke(statusColor.opacity(secondaryOpacity), style: StrokeStyle(lineWidth: modelLW, lineCap: .butt))
                            .rotationEffect(.degrees(135))
                            .padding(modelPad)
                        if modelSegment.cap > 0, modelSegment.cap < 1 {
                            Circle()
                                .trim(from: 0.75 * modelSegment.cap - 0.005, to: 0.75 * modelSegment.cap + 0.005)
                                .stroke(statusColor.opacity(secondaryOpacity), style: StrokeStyle(lineWidth: modelLW * 2, lineCap: .butt))
                                .rotationEffect(.degrees(135))
                                .padding(modelPad + modelLW / 2)
                        }
                    }
                }

                // ── Centre ────────────────────────────────────────────
                VStack(spacing: size * 0.04) {
                    Image(icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconPt, height: iconPt)
                        .foregroundStyle(statusColor)

                    VStack(spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(showsPrimaryMetric ? "\(primaryPercent)%" : "N/A")
                                .font(.system(size: primPt, weight: .bold, design: .rounded))
                                .foregroundStyle(showsPrimaryMetric ? AnyShapeStyle(statusColor) : AnyShapeStyle(.secondary))
                            Text(primaryKey)
                                .font(.system(size: primPt * 0.58))
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        if showsSecondaryMetric {
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(showsModel && modelReadoutName != nil ? modelPercent : secondaryPercent)%")
                                    .font(.system(size: secPt, weight: .semibold, design: .rounded))
                                    .foregroundStyle(statusColor)
                                Text(showsModel ? modelReadoutName ?? secondaryKey : secondaryKey)
                                    .font(.system(size: secPt * 0.7))
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        }
                    }
                    // Keep longer keys ("100% 5 Std.") inside the inner ring; they
                    // shrink instead of overlapping it.
                    .frame(maxWidth: size * (showsSecondaryMetric ? 0.64 : 0.74))
                }
            }
            .frame(width: size, height: size)

            ViewThatFits(in: .vertical) {
                footer(showsSecondaryReset: showsSecondaryResetLine)
                footer(showsSecondaryReset: false)
            }
        }
        .multilineTextAlignment(.center)
    }

    private func footer(showsSecondaryReset: Bool) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: labelPt, weight: .bold))
                .foregroundStyle(
                    ((showsPrimaryMetric && primaryLimitReached) || (showsSecondaryMetric && secondaryLimitReached))
                        ? AnyShapeStyle(.red)
                        : AnyShapeStyle(.primary)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(height: labelPt * 1.2, alignment: .top)
            Text(resetText)
                .font(.system(size: resetPt))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(height: resetPt * 1.25, alignment: .top)
            if showsSecondaryReset {
                Text(secondaryLimitReached ? String(localized: "\(secondaryKey) limit reached · \(secondaryLimitCountdownText)") : secondaryCountdownText)
                    .font(.system(size: resetPt))
                    .foregroundStyle(secondaryLimitReached ? AnyShapeStyle(.red.opacity(0.8)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(height: resetPt * 1.25, alignment: .top)
            } else {
                Color.clear
                    .frame(height: resetPt * 1.25)
            }
        }
    }

    /// Window keys ("5h", "7d") in the user's language; the stored labels stay raw.
    private var primaryKey: String { WindowKeyText.display(primaryLabel) }
    private var secondaryKey: String { WindowKeyText.display(secondaryLabel) }

    private var resetText: String {
        if showsPrimaryMetric {
            return String(localized: "\(primaryKey) reset in \(CountdownTextFormatter.duration(resetSeconds, style: .compact))")
        }
        return String(localized: "\(secondaryKey) reset in \(CountdownTextFormatter.duration(weeklyResetSeconds, style: .compact))")
    }

    private var secondaryCountdownText: String {
        String(localized: "\(secondaryKey) reset in \(CountdownTextFormatter.duration(weeklyResetSeconds, style: .compact))")
    }

    private var secondaryLimitCountdownText: String {
        String(localized: "resets in \(CountdownTextFormatter.duration(weeklyResetSeconds, style: .compact))")
    }
}

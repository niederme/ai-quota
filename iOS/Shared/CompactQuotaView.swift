import SwiftUI
import UIKit
import MobileAccessCore

struct ProviderReading: Sendable {
    let service: QuotaService
    let reading: QuotaReading?
    let needsApp: Bool
    var updateFailed = false
}

struct AccountLockView: View {
    let account: WidgetAccountContent
    let date: Date
    var circular = false
    var showAccountNames = false
    var body: some View {
        Group {
            if circular {
                GeometryReader { geometry in
                    let size = min(geometry.size.width, geometry.size.height)
                    AccountWidgetDial(account: account, date: date, size: size, readings: false, vibrant: true, curvedCaption: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 2) {
                    TunedLockScreenDial(account: account, date: date).frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(account.compactName(showAccountNames: showAccountNames))
                            .font(.system(size: 14, weight: .regular)).lineLimit(1)
                        if account.value.needsApp || account.value.reading == nil || account.isSaved(at: date) {
                            Text(account.status(at: date)).font(.system(size: 14, weight: .medium)).lineLimit(2).foregroundStyle(.secondary)
                        } else {
                            let reading = account.value.reading
                            if let budget = reading?.budgetOnly {
                                Text("\(budget.amountText(budget.used)) / \(budget.amountText(budget.limit))")
                                    .font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
                            } else {
                                accessoryMetric(reading?.primaryWindow).foregroundStyle(.primary)
                            }
                            if let limit = reading?.closestModelLimit {
                                // The swap: the closest limit's name replaces the 7d key.
                                HStack(alignment: .firstTextBaseline, spacing: 3) {
                                    Text("\(limit.displayPercent)%").monospacedDigit()
                                    Text(limit.modelName)
                                }.font(.system(size: 14, weight: .medium)).lineLimit(1)
                                    .foregroundStyle(.secondary).offset(y: 1)
                            } else if let secondary = reading?.secondaryWindow {
                                accessoryMetric(secondary).foregroundStyle(.secondary).offset(y: 1)
                            } else {
                                if let reset = LockScreenResetPresentation.make(reading: reading, needsApp: false, at: date) {
                                    Text(reset.text).font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(.secondary).lineLimit(1).offset(y: 1)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(account.accessibility(at: date, showAccountNames: showAccountNames))
        .accessibilityHint("Opens AIQuota")
    }
    // Direct styling baseline: a82fbdb (October 22, 2026), ServiceDetailsView.
    // Preserve its 14pt typography, 60pt dial, 2pt gap and final-row offset.
    private func accessoryMetric(_ window: QuotaWindow?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(window.map { "\($0.displayPercent)%" } ?? "N/A").monospacedDigit()
            Text(window?.compactLabel ?? "")
        }.font(.system(size: 14, weight: .medium)).lineLimit(1)
    }
}

/// The tuned Weather-adjacent rectangular accessory dial. Keep its inset,
/// stroke and logo proportions independent of Home Screen/circular dials.
private struct TunedLockScreenDial: View {
    private final class ResourceAnchor: NSObject {}
    let account: WidgetAccountContent
    let date: Date
    private var reading: QuotaReading? { account.value.reading }
    private var single: Bool { reading?.windows.count == 1 || reading?.budgetOnly != nil }
    private var modelSegment: ClaudeModelLimit.RingSegment? {
        account.value.needsApp ? nil : reading?.modelRingSegment
    }
    /// The logo steps down a little to clear the model track.
    private var logoScale: CGFloat { modelSegment == nil ? 1 : 0.85 }
    private func modelTrack(_ segment: ClaudeModelLimit.RingSegment, width: CGFloat) -> some View {
        let cap = 0.75 * segment.cap
        return ZStack {
            Circle().trim(from: 0, to: 0.75 * segment.share)
                .stroke(.primary.opacity(0.6), style: StrokeStyle(lineWidth: width, lineCap: .butt))
            Circle().trim(from: max(0, cap - 0.006), to: min(0.75, cap + 0.006))
                .stroke(.primary.opacity(0.6), style: StrokeStyle(lineWidth: width * 2, lineCap: .butt))
                .padding(width / 2)
        }.rotationEffect(.degrees(135))
    }
    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                ring(reading?.primaryDisplayWindow, width: size * (single ? 0.13 : 0.12), opacity: 1)
                    .padding(size * (single ? 0.095 : 0.09))
                if let secondary = reading?.secondaryWindow {
                    ring(secondary, width: size * 0.12, opacity: 0.6).padding(size * 0.21 + 1)
                    if let segment = modelSegment {
                        // The model-only limit ("Fable"): a thin track just inside the
                        // 7d ring in that ring's tone, with a tick at the model's cap.
                        modelTrack(segment, width: size * 0.03)
                            .padding(size * (0.21 + 0.06 + 0.018 + 0.015) + 1)
                    }
                }
                if account.value.needsApp {
                    Image(systemName: "exclamationmark").font(.system(size: size * 0.3, weight: .bold))
                } else if reading?.metadata?.plan == "Demo" {
                    Text("Demo").font(.system(size: size * 0.16, weight: .semibold))
                } else {
                    Image(account.value.service.logo, bundle: Bundle(for: ResourceAnchor.self)).renderingMode(.template).resizable().scaledToFit()
                        .frame(width: size * 0.324 * 0.8 * logoScale, height: size * 0.324 * 0.8 * logoScale)
                }
            }
            .frame(width: size, height: size).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(3)
        .opacity(account.isSaved(at: date) ? 0.45 : 1)
        .overlay(alignment: .bottomTrailing) {
            if account.isSaved(at: date) && !account.value.needsApp {
                Image(systemName: "clock.fill").font(.system(size: 11)).accessibilityHidden(true)
            }
        }
    }
    private func ring(_ window: QuotaWindow?, width: CGFloat, opacity: Double) -> some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(.primary.opacity(0.18), style: StrokeStyle(lineWidth: width, dash: window == nil ? [2, 3] : []))
            if let window {
                Circle().trim(from: 0, to: 0.75 * min(1, max(0, window.usedPercent / 100)))
                    .stroke(.primary.opacity(opacity), style: StrokeStyle(lineWidth: width))
            }
        }.rotationEffect(.degrees(135))
    }
}

struct AccountsLockView: View {
    let accounts: [WidgetAccountContent]
    let date: Date
    var showAccountNames = false
    static let labelSize: CGFloat = 11
    private var shown: [WidgetAccountContent] { Array(accounts.prefix(2)) }
    private static func warns(_ account: WidgetAccountContent) -> Bool { (account.worstPercent ?? 0) >= 85 }
    /// "Codex Work" rather than "Work", but only when every label still fits on
    /// one line in its half of the widget; otherwise the names stay as written.
    /// Two different services that would end up with the same label ("Personal"
    /// twice) show their service names instead, so the dials can be told apart.
    /// Real logos already tell the dials apart, so beside them the names stay short.
    static func labels(for accounts: [WidgetAccountContent], showAccountNames: Bool, width: CGFloat,
                       besideLogos: Bool = ServiceMark.showsLogos) -> [String] {
        let plain = accounts.map { $0.lockScreenName(showAccountNames: showAccountNames, besideLogo: besideLogos) }
        guard !besideLogos, showAccountNames, !accounts.isEmpty else { return plain }
        let full = accounts.map { $0.lockScreenName(showAccountNames: true, withService: true, besideLogo: false) }
        let column = width / CGFloat(accounts.count) - 4
        let font = UIFont.systemFont(ofSize: labelSize, weight: .medium)
        let fits = zip(accounts, full).allSatisfy { account, text in
            ceil((text as NSString).size(withAttributes: [.font: font]).width) + (warns(account) ? 11 : 0) <= column
        }
        let chosen = fits ? full : plain
        guard accounts.count == 2, accounts[0].value.service != accounts[1].value.service,
              chosen[0].compare(chosen[1], options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        else { return chosen }
        return accounts.map(\.value.service.name)
    }
    var body: some View {
        GeometryReader { geometry in
            let labels = Self.labels(for: shown, showAccountNames: showAccountNames, width: geometry.size.width)
            HStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, account in
                    Link(destination: account.url) {
                        // The ring is open at the bottom, so stacking the label under the
                        // dial's full square left ~12 pt of air. Lift it so the caps sit
                        // ~5 pt below the ring ends and read as one object with the dial.
                        VStack(spacing: -6.5) {
                            AccountWidgetDial(account: account, date: date, size: 56, readings: false, compact: true, vibrant: true)
                            HStack(spacing: 2) {
                                if Self.warns(account) { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 8)) }
                                Text(verbatim: labels[index]).font(.system(size: Self.labelSize, weight: .medium)).lineLimit(1)
                            }
                        }.frame(maxWidth: .infinity)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(account.accessibility(at: date, showAccountNames: showAccountNames))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }.buttonStyle(.plain)
    }
}

// Compatibility entry points for app previews and existing review fixtures.
struct CodexDial: View {
    let value: ProviderReading
    let date: Date
    var logoScale: CGFloat = 1
    var body: some View { AccountLockView(account: .init(id: value.service.rawValue, value: value), date: date, circular: true) }
}
struct ServiceDetailsView: View {
    let value: ProviderReading
    let date: Date
    var body: some View { AccountLockView(account: .init(id: value.service.rawValue, value: value), date: date) }
}
struct CompactQuotaView: View {
    let service: QuotaService
    let reading: QuotaReading?
    let needsApp: Bool
    let date: Date
    var compact = false
    var updateFailed = false
    var body: some View {
        let account = WidgetAccountContent(id: service.rawValue, value: .init(service: service, reading: reading, needsApp: needsApp, updateFailed: updateFailed))
        if compact { AccountsLockView(accounts: [account], date: date) }
        else { AccountLockView(account: account, date: date) }
    }
}

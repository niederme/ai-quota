import SwiftUI
import WidgetKit
import MobileAccessCore
import CoreText

enum WidgetDestination {
    static let app = URL(string: "aiquota-probe://overview")!
}

/// Stable identity is an account, not a service: several dials may be Codex.
struct WidgetAccountContent: Identifiable, Sendable {
    let id: String
    let value: ProviderReading
    var label: String = ""
    var tokenHistory: CodexTokenHistory?
    var usageHistory: CodexUsageHistory?

    var name: String {
        let service = value.service.name
        if label.hasPrefix(service), label.contains(" · ") { return label }
        return AccountPresentation.resolve(.init(key: id, service: service, label: label,
            plan: value.reading?.metadata?.displayPlan), among: []).title
    }
    func compactName(showAccountNames: Bool) -> String {
        showAccountNames ? name : AccountPresentation.resolve(.init(key: id, service: value.service.name, label: "", plan: value.reading?.metadata?.displayPlan), among: []).notificationTitle
    }
    /// The label under a Lock Screen dial always says which service the dial is.
    /// With no name of its own (or names hidden) that is the service; otherwise
    /// it is the name as the person wrote it. `withService` puts the service in
    /// front of a name that doesn't already mention it ("Codex Work"); callers
    /// ask for that only where it fits on one line.
    ///
    /// Beside a real logo the dial already names the service, so the label is only
    /// the account's own name, then its plan ("Pro", "Max"), then the service.
    func lockScreenName(showAccountNames: Bool, withService: Bool = false,
                        besideLogo: Bool = ServiceMark.showsLogos) -> String {
        let service = value.service.name
        let presentation = AccountPresentation.resolve(.init(key: id, service: service, label: label,
            plan: value.reading?.metadata?.displayPlan), among: [])
        if besideLogo {
            if showAccountNames, var alias = presentation.alias {
                for prefix in ["\(service) · ", "\(service) "] where alias.hasPrefix(prefix) {
                    alias = String(alias.dropFirst(prefix.count))
                    break
                }
                let trimmed = alias.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { return trimmed }
            }
            return presentation.plan ?? service
        }
        guard showAccountNames, let alias = presentation.alias?.trimmingCharacters(in: .whitespaces), !alias.isEmpty else { return service }
        if withService, alias.range(of: service, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
            return "\(service) \(alias)"
        }
        return alias
    }
    var identitySubtitle: String? {
        guard value.reading != nil || !label.isEmpty else { return nil }
        return AccountPresentation.resolve(.init(key: id, service: value.service.name, label: "",
            plan: value.reading?.metadata?.displayPlan), among: []).subtitle(for: .fullIdentity)
    }
    // Every widget opens the overview, regardless of the displayed account.
    var url: URL { WidgetDestination.app }
    var worstPercent: Double? {
        // Includes a model-only limit ("Fable"), so it can raise the status colour.
        value.reading?.statusPercentages.max()
    }
    func isSaved(at date: Date) -> Bool {
        WidgetReadingStatus.isSaved(value.reading, needsApp: value.needsApp, updateFailed: value.updateFailed, at: date)
    }
    func status(at date: Date, compact: Bool = false) -> String {
        if value.needsApp { return String(localized: "Reconnect to update") }
        guard let reading = value.reading else { return String(localized: "Not connected") }
        if reading.metadata?.plan == "Demo" { return String(localized: "Sample usage") }
        if isSaved(at: date) { return WidgetCopy.olderReading(reading, at: date) }
        if (worstPercent ?? 0) >= 95 {
            // Name the limit when only the model-only one is at its end.
            let others = reading.windows.map(\.usedPercent) + (reading.monthlyBudget.map { [$0.usedPercent] } ?? [])
            if let limit = reading.displayedModelLimit, !others.contains(where: { $0 >= 95 }) { return limit.limitReachedText }
            return String(localized: "Limit reached")
        }
        if let budget = reading.budgetOnly {
            let used = WidgetCopy.amount(budget.used, budget: budget)
            let limit = WidgetCopy.amount(budget.limit, budget: budget)
            return compact ? String(localized: "\(used)\nof \(limit)") : budget.usageText
        }
        guard let window = reading.windows.max(by: { $0.usedPercent < $1.usedPercent }) else { return String(localized: "No reading yet") }
        return WidgetCopy.reset(window.resetsAt, at: date, compact: compact)
    }
    func accessibility(at date: Date, showAccountNames: Bool = true) -> String {
        var parts = [compactName(showAccountNames: showAccountNames), value.reading?.accessibilitySummary ?? String(localized: "Allowance unavailable"), status(at: date)]
        if !value.needsApp, !isSaved(at: date) {
            for window in value.reading?.windows ?? [] {
                if let reset = window.resetsAt, reset > date {
                    parts.append(String(localized: "reset.at", defaultValue: "\(window.label) resets \(reset.formatted(date: .complete, time: .shortened))",
                                        comment: "Reset caption at a calendar time. First value is a usage window such as “7d” or “Weekly”, second a date and time, never a duration. Means the window resets at that time."))
                }
            }
            if let reset = value.reading?.budgetOnly?.resetsAt, reset > date {
                parts.append(String(localized: "Monthly resets \(reset.formatted(date: .complete, time: .shortened))"))
            }
        }
        return parts.joined(separator: ". ")
    }
}

enum WidgetAccountOrdering {
    static func closestFirst(_ accounts: [WidgetAccountContent]) -> [WidgetAccountContent] {
        accounts.enumerated().sorted {
            let lhs = $0.element.worstPercent ?? -1, rhs = $1.element.worstPercent ?? -1
            return lhs == rhs ? $0.offset < $1.offset : lhs > rhs
        }.map(\.element)
    }
}

enum WidgetCopy {
    static func amount(_ value: Double, budget: MonthlyBudget) -> String {
        budget.amountText(value)
    }
    static func key(_ window: QuotaWindow?) -> String {
        guard let window else { return "" }
        return window.compactLabel
    }
    static func metric(_ window: QuotaWindow?) -> String {
        guard let window else { return "N/A" }
        return "\(window.displayPercent)% \(key(window))"
    }
    static func reset(_ reset: Date?, at date: Date, compact: Bool = false,
                      calendar: Calendar = .autoupdatingCurrent) -> String {
        guard let reset, reset.timeIntervalSince1970.isFinite,
              reset.timeIntervalSince1970 < 253402300800 else { return String(localized: "Reset unavailable") }
        guard reset > date else { return String(localized: "Awaiting confirmation") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: reset)).day ?? 0
        // English keeps the compact house style ("Wed 3:40P"); other languages use
        // the locale's own weekday, date order and 12/24-hour clock.
        if Locale.autoupdatingCurrent.language.languageCode != .english {
            formatter.locale = .autoupdatingCurrent
            formatter.setLocalizedDateFormatFromTemplate(days >= 7 ? "MMMd" : (days == 0 ? "" : "EEE") + "jmm")
            return formatter.string(from: reset)
        }
        if days >= 7 { formatter.dateFormat = "MMM d" }
        else if compact {
            formatter.dateFormat = (days == 0 ? "" : "EEE ") + (calendar.component(.minute, from: reset) == 0 ? "ha" : "h:mma")
            return formatter.string(from: reset).replacingOccurrences(of: "AM", with: "A").replacingOccurrences(of: "PM", with: "P")
        } else { formatter.dateFormat = (days == 0 ? "" : "EEE ") + "h:mm a" }
        return formatter.string(from: reset)
    }
    static func olderReading(_ reading: QuotaReading, at date: Date) -> String {
        let elapsed = date.timeIntervalSince(reading.fetchedAt)
        guard elapsed.isFinite else { return String(localized: "Older reading") }
        let seconds = max(0, min(315360000, elapsed))
        let age: String
        if seconds < 60 { age = String(localized: "just now", comment: "Age of a usage reading, as in “Updated just now”.") }
        else if seconds < 3600 { age = String(localized: "\(Int(seconds / 60)) minutes ago", comment: "Age of a usage reading, as in “Updated 5 minutes ago”. Needs plural forms.") }
        else if seconds < 86400 { age = String(localized: "\(Int(seconds / 3600)) hours ago", comment: "Age of a usage reading, as in “Updated 2 hours ago”. Needs plural forms.") }
        else { age = String(localized: "\(Int(seconds / 86400)) days ago", comment: "Age of a usage reading, as in “Older reading · 3 days ago”. Needs plural forms.") }
        return String(localized: "Older reading · \(age)")
    }
}

/// Current overview tokens. Home widgets always use the dark plum surface;
/// vibrant/tinted appearances use primary ink and convey warnings with a glyph.
enum WidgetPalette {
    static let accent = Color(red: 191/255, green: 90/255, blue: 242/255)
    static let reset = Color(red: 215/255, green: 126/255, blue: 247/255)
    static let secondary = Color(red: 154/255, green: 152/255, blue: 162/255)
    /// Unused capacity (empty dial track and token-grid days without usage),
    /// matching the iOS app's dark empty colour.
    static let track = Color(red: 0xC8/255, green: 0x6C/255, blue: 0xF5/255).opacity(0.16)
    /// Matches the app's dark token grid: OKLCH-even steps ending on the dial colour.
    static let heat: [Color] = [Color(red: 0x6A/255, green: 0x40/255, blue: 0x80/255), Color(red: 0x89/255, green: 0x4E/255, blue: 0xA6/255), Color(red: 0xA8/255, green: 0x5C/255, blue: 0xCE/255), Color(red: 0xC8/255, green: 0x6C/255, blue: 0xF5/255)]
    static func tint(_ account: WidgetAccountContent, at date: Date) -> Color {
        guard account.value.reading != nil, !account.isSaved(at: date) else { return secondary }
        let worst = account.worstPercent ?? 0
        return worst >= 95 ? Color(red: 1, green: 69/255, blue: 58/255) : worst >= 85 ? Color(red: 1, green: 159/255, blue: 10/255) : accent
    }
}

private final class WidgetResourceAnchor: NSObject {}

struct AccountWidgetDial: View {
    let account: WidgetAccountContent
    let date: Date
    let size: CGFloat
    var readings = true
    var compact = false
    var vibrant = false
    var curvedCaption = false
    private var reading: QuotaReading? { account.value.reading }
    private var two: Bool { reading == nil || reading?.shortTerm != nil || (reading?.windows.count ?? 0) > 1 }
    private var ink: Color { vibrant ? .primary : WidgetPalette.tint(account, at: date) }
    /// The window the curved label describes: the one closest to its limit.
    private var captionWindow: QuotaWindow? {
        reading?.windows.max(by: { $0.usedPercent < $1.usedPercent }) ?? reading?.primaryDisplayWindow
    }
    /// A model-only limit ("Fable") that is nearer its end than every window:
    /// it names the curved label and takes the second readout line.
    private var closestModel: ClaudeModelLimit? {
        guard !account.value.needsApp, let limit = reading?.closestModelLimit,
              limit.utilization > (reading?.shortTerm?.usedPercent ?? 0) || !curvedCaption else { return nil }
        return limit
    }
    /// The thin model track inside the 7d ring, on every two-ring dial.
    private var modelSegment: ClaudeModelLimit.RingSegment? {
        guard two, !account.value.needsApp else { return nil }
        return reading?.modelRingSegment
    }
    /// Small dials (Lock Screen, compact Home tiles) draw the track a little
    /// heavier so it survives at 56pt: about 1.7pt with a 1pt gap.
    private var modelTrackMetrics: (width: CGFloat, gap: CGFloat) {
        readings ? (0.0185, 0.014) : (0.03, 0.018)
    }
    /// Curved Lock Screen label: window key, then its reset ("31D NOV 30",
    /// "5H 3:40P"). No percentage: the ring already shows usage.
    private var caption: (key: String, rest: String) {
        guard !account.value.needsApp else { return ("", String(localized: "Reconnect").localizedUppercase) }
        guard reading != nil else { return ("", String(localized: "Not connected").localizedUppercase) }
        if account.isSaved(at: date) { return ("", String(localized: "Older reading").localizedUppercase) }
        guard let window = captionWindow else { return ("", "N/A") }
        if let closestModel, let weekly = reading?.weekly {
            // The model's limit resets with the week, so the label keeps the week's reset.
            let key = closestModel.modelName.localizedUppercase
            guard let reset = weekly.resetsAt, reset > date else { return (key, "") }
            return (key, WidgetCopy.reset(reset, at: date, compact: true).uppercased())
        }
        let key = WidgetCopy.key(window).uppercased()
        guard let reset = window.resetsAt, reset > date else { return (key, "") }
        return (key, WidgetCopy.reset(reset, at: date, compact: true).uppercased())
    }
    /// The key takes the brightness of the ring it describes.
    private var captionKeyOpacity: Double {
        guard two, let secondary = reading?.secondaryWindow, captionWindow == secondary || closestModel != nil else { return 1 }
        return vibrant ? 0.6 : 0.7
    }
    /// Ring geometry as fractions of the dial size. With the curved label the
    /// rings shrink so the label can run around the outside of them.
    private var rings: (outer: CGFloat, inner: CGFloat, stroke: CGFloat) {
        if curvedCaption {
            let edge = CurvedWidgetText.ringOuterEdge(size: size) / size
            let stroke: CGFloat = two ? 0.062 : 0.088
            return (edge - stroke / 2, edge - stroke * 1.5 - 0.016, stroke)
        }
        return two ? (0.45, 0.37, 0.065) : (compact && size <= 60 ? 0.425 : 0.44, 0.37, 0.097)
    }
    var body: some View {
        ZStack {
            ring(reading?.primaryDisplayWindow, radius: rings.outer, stroke: rings.stroke)
            if two { ring(reading?.secondaryWindow, radius: rings.inner, stroke: rings.stroke).opacity(vibrant ? 0.6 : 0.7) }
            if let modelSegment { modelTrack(modelSegment).opacity(vibrant ? 0.6 : 0.7) }
            if curvedCaption {
                CurvedWidgetText(key: caption.key, keyOpacity: captionKeyOpacity, text: caption.rest, size: size)
                    .foregroundStyle(ink).accessibilityHidden(true)
            }
            VStack(spacing: size * 0.03) {
                glyph
                if readings && !account.value.needsApp {
                    VStack(spacing: 0) {
                        if two {
                            Text(reading?.primaryWindow.map(WidgetCopy.metric) ?? "N/A 5h")
                            // The swap: the closest limit's name replaces the 7d key.
                            Text(closestModel?.readout ?? reading?.secondaryWindow.map(WidgetCopy.metric) ?? "N/A 7d").opacity(0.7)
                        } else {
                            Text(reading?.primaryDisplayWindow.map { "\($0.displayPercent)%" } ?? "N/A")
                            Text(WidgetCopy.key(reading?.primaryDisplayWindow)).opacity(0.7)
                        }
                    }
                    .font(.system(size: size * 0.121, weight: .medium)).monospacedDigit().lineLimit(1)
                    // Beside the model track the lines keep to the chord between its ends.
                    .minimumScaleFactor(modelSegment == nil ? 1 : 0.7)
                    .frame(width: modelSegment == nil ? nil : size * Self.modelReadoutWidth)
                }
            }
            .foregroundStyle(ink)
            .offset(y: readings ? -size * 0.035 : 0)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if account.isSaved(at: date) && !account.value.needsApp {
                Image(systemName: "clock.fill").font(.system(size: max(9, size * 0.10))).foregroundStyle(vibrant ? Color.primary.opacity(0.6) : WidgetPalette.secondary)
            }
        }
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(account.accessibility(at: date))
    }
    @ViewBuilder private var glyph: some View {
        // Inside the shrunken curved-label rings the logo steps down to clear the model track.
        let glyphSize = size * (readings ? 0.145 : curvedCaption ? curvedGlyph * (modelSegment == nil ? 1 : 0.85) : 0.30)
        if account.value.needsApp {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: glyphSize))
        } else if reading?.metadata?.plan == "Demo" {
            Text("Demo").font(.system(size: size * 0.13, weight: .medium))
        } else {
            Image(account.value.service.logo, bundle: Bundle(for: WidgetResourceAnchor.self)).renderingMode(.template).resizable().scaledToFit().frame(width: glyphSize, height: glyphSize)
        }
    }
    /// Logo inside the shrunken ring: a little wider than the innermost ring's
    /// open radius, capped so a single ring doesn't get an oversized logo.
    private var curvedGlyph: CGFloat {
        let openRadius = (two ? rings.inner : rings.outer) - rings.stroke / 2
        return min(0.26, openRadius * 1.15)
    }
    /// Width of the readouts beside the model track, as a fraction of the dial.
    private static let modelReadoutWidth: CGFloat = 0.52
    /// The model-only limit: a thin track just inside the 7d ring, in that ring's
    /// tone, with a tick where the model's cap sits. Mirrors the app's card dial
    /// (2pt track, 1.5pt gap, 4pt tick on a 108pt dial); small dials go heavier.
    private func modelTrack(_ segment: ClaudeModelLimit.RingSegment) -> some View {
        let metrics = modelTrackMetrics
        let width = size * metrics.width
        let radius = rings.inner - rings.stroke / 2 - metrics.gap - metrics.width / 2
        let cap = 0.75 * segment.cap
        // Half the tick's width along the track; wider on small dials.
        let tick = readings ? 0.005 : 0.008
        return ZStack {
            Circle().trim(from: 0, to: 0.75 * segment.share)
                .stroke(ink, style: StrokeStyle(lineWidth: width, lineCap: .butt))
            Circle().trim(from: max(0, cap - tick), to: min(0.75, cap + tick))
                .stroke(ink, style: StrokeStyle(lineWidth: width * 2, lineCap: .butt))
                // Grow inward from the track's outer edge, clear of the 7d ring.
                .padding(width / 2)
        }
        .rotationEffect(.degrees(135))
        .frame(width: size * radius * 2, height: size * radius * 2)
    }
    private func ring(_ window: QuotaWindow?, radius: CGFloat, stroke: CGFloat) -> some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(vibrant ? Color.primary.opacity(0.20) : WidgetPalette.track, style: StrokeStyle(lineWidth: size * stroke, lineCap: .butt, dash: window == nil || account.value.needsApp ? [2, 3] : []))
            if let window, !account.value.needsApp {
                Circle().trim(from: 0, to: 0.75 * min(1, max(0, window.usedPercent / 100)))
                    .stroke(ink, style: StrokeStyle(lineWidth: size * stroke, lineCap: .butt))
            }
        }
        .rotationEffect(.degrees(135))
        .frame(width: size * radius * 2, height: size * radius * 2)
    }
}

/// Watch-complication style curved label: caps in heavy condensed SF, set one
/// glyph at a time around the top of the widget, outside the rings, so letters
/// never collide. The caps' tops sit just inside the widget's round edge and
/// the rings shrink to clear the baseline; the key ("31D") takes its ring's
/// brightness. Long labels scale down to a maximum 170° sweep.
struct CurvedWidgetText: View {
    var key: String = ""
    var keyOpacity: Double = 1
    let text: String
    let size: CGFloat
    static let pointSizeFraction: CGFloat = 0.175
    /// Space between the caps' tops and the widget's round edge.
    private static let edgeMarginFraction: CGFloat = 0.02
    /// Space between the label's baseline and the outer ring's outer edge.
    private static let ringGapFraction: CGFloat = 0.05
    /// Radius of the label's baseline, from the dial centre.
    static func baselineRadius(size: CGFloat) -> CGFloat {
        size * (0.5 - edgeMarginFraction) - CTFontGetCapHeight(font(size * pointSizeFraction))
    }
    /// Where the outer ring's outer edge has to stop to clear the label.
    static func ringOuterEdge(size: CGFloat) -> CGFloat {
        baselineRadius(size: size) - size * ringGapFraction
    }
    private static func font(_ pointSize: CGFloat) -> CTFont {
        if #available(iOS 16.0, *) {
            return UIFont.systemFont(ofSize: pointSize, weight: .heavy, width: .condensed) as CTFont
        }
        return UIFont.systemFont(ofSize: pointSize, weight: .heavy) as CTFont
    }
    var body: some View {
        Canvas { context, bounds in
            let pointSize = size * Self.pointSizeFraction
            let font = Self.font(pointSize)
            let label = key.isEmpty ? text : (text.isEmpty ? key : "\(key) \(text)")
            let attributed = NSAttributedString(string: label, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                .kern: pointSize * 0.05
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            // Watch-style word gaps: widen each space beyond its natural advance.
            let wordGap = pointSize * 0.08
            let spaces = CGFloat(label.filter { $0 == " " }.count)
            let length = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + spaces * wordGap
            guard length > 0 else { return }
            let radius = Self.baselineRadius(size: size)
            guard radius > 0 else { return }
            let scale = min(1, radius * .pi * 170 / 180 / length)
            let ink = Color.primary.resolve(in: context.environment).cgColor
            let keyLength = key.isEmpty ? 0 : (key as NSString).length
            context.withCGContext { cg in
                var gapsBefore: CGFloat = 0
                var lastSpaceIndex = -1
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    let count = CTRunGetGlyphCount(run)
                    var glyphs = [CGGlyph](repeating: 0, count: count)
                    var positions = [CGPoint](repeating: .zero, count: count)
                    var advances = [CGSize](repeating: .zero, count: count)
                    var indices = [CFIndex](repeating: 0, count: count)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                    CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                    CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
                    CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                    let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                    for index in 0..<count {
                        let character = (label as NSString).character(at: indices[index])
                        if character == 0x20 {
                            if indices[index] != lastSpaceIndex { gapsBefore += wordGap }
                            lastSpaceIndex = indices[index]
                            continue
                        }
                        let mid = (positions[index].x + gapsBefore + advances[index].width / 2 - length / 2) * scale
                        let angle = mid / radius
                        cg.saveGState()
                        cg.setFillColor(indices[index] < keyLength ? ink.copy(alpha: ink.alpha * keyOpacity) ?? ink : ink)
                        cg.translateBy(x: bounds.width / 2 + sin(angle) * radius, y: bounds.height / 2 - cos(angle) * radius)
                        cg.rotate(by: angle)
                        cg.scaleBy(x: scale, y: -scale)
                        var glyph = glyphs[index]
                        var origin = CGPoint(x: -advances[index].width / 2, y: 0)
                        CTFontDrawGlyphs(runFont, &glyph, &origin, 1, cg)
                        cg.restoreGState()
                    }
                }
            }
        }.frame(width: size, height: size)
    }
}

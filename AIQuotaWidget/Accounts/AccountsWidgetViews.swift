import SwiftUI
import WidgetKit
import AIQuotaKit
import MobileAccessCore

/// The iOS Home widget tokens, so the Mac Accounts widgets match them.
enum AccountsWidgetPalette {
    static let surface = Color(red: 30 / 255, green: 18 / 255, blue: 35 / 255)
    static let accent = Color(red: 191 / 255, green: 90 / 255, blue: 242 / 255)
    static let reset = Color(red: 215 / 255, green: 126 / 255, blue: 247 / 255)
    static let secondary = Color(red: 154 / 255, green: 152 / 255, blue: 162 / 255)
    static let track = Color(red: 0xC8 / 255, green: 0x6C / 255, blue: 0xF5 / 255).opacity(0.16)
}

struct AccountsWidgetView: View {
    let entry: AccountsEntry
    /// The large "Two rows" widget: two accounts, each with its reset lines.
    let rows: Bool
    @Environment(\.widgetFamily) private var family

    private var large: Bool { family == .systemLarge }
    // Layouts are drawn on the iOS reference canvas and scaled to the Mac's
    // widget size, so both platforms keep the same proportions.
    private var canvas: CGSize { large ? CGSize(width: 338, height: 354) : CGSize(width: 338, height: 158) }

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / canvas.width, geometry.size.height / canvas.height)
            content
                .padding(16)
                .frame(width: canvas.width, height: canvas.height)
                .scaleEffect(scale)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        let items = entry.items
        if items.isEmpty {
            AccountsEmptyView(size: large ? 116 : 100)
        } else if rows {
            VStack(spacing: 12) {
                ForEach(items.prefix(2)) { item in
                    AccountsSummaryRow(item: item, date: entry.date)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else if large {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                ForEach(items.prefix(4)) { item in
                    AccountsTile(item: item, date: entry.date, size: 116, style: .full)
                }
            }
        } else if items.count <= 2 {
            // Two accounts have room for full dials with their numbers inside.
            HStack(alignment: .top, spacing: 14) {
                ForEach(items) { item in
                    AccountsTile(item: item, date: entry.date, size: 100, style: .full).frame(maxWidth: .infinity)
                }
            }
        } else {
            HStack(alignment: .top, spacing: 14) {
                ForEach(items.prefix(4)) { item in
                    AccountsTile(item: item, date: entry.date, size: 60, style: .compact).frame(maxWidth: .infinity)
                }
            }
        }
    }
}

private struct AccountsEmptyView: View {
    let size: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            Circle().trim(from: 0, to: 0.75)
                .stroke(AccountsWidgetPalette.track, style: StrokeStyle(lineWidth: size * 0.097, lineCap: .butt, dash: [2, 3]))
                .rotationEffect(.degrees(135))
                .frame(width: size * 0.88, height: size * 0.88)
                .frame(width: size, height: size)
            Text("Not connected")
                .font(.system(size: 11, weight: .semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AccountsTile: View {
    enum Style { case full, compact }
    let item: AccountsWidgetItem
    let date: Date
    let size: CGFloat
    let style: Style

    var body: some View {
        VStack(spacing: 2) {
            AccountsDial(item: item, size: size, readings: style == .full)
            name.padding(.top, style == .full ? -6 : 2)
            Text(item.status(at: date, compact: style == .compact))
                .font(.system(size: 10)).monospacedDigit()
                .foregroundStyle(AccountsWidgetPalette.reset)
                .lineLimit(2).minimumScaleFactor(0.8)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel(at: date))
    }

    @ViewBuilder private var name: some View {
        if style == .compact {
            // Service over plan: every tile takes the same two lines, and each
            // line truncates on its own instead of pushing into its neighbours.
            VStack(spacing: 0) {
                Text(item.service).lineLimit(1).truncationMode(.tail)
                Text(item.detail.isEmpty ? " " : item.detail).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 11, weight: .semibold))
            .privacySensitive()
        } else {
            Text(item.title).privacySensitive()
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1).truncationMode(.tail)
        }
    }
}

private struct AccountsSummaryRow: View {
    let item: AccountsWidgetItem
    let date: Date

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            AccountsDial(item: item, size: 124, readings: true)
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).privacySensitive()
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(2).minimumScaleFactor(0.8)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(item.detailLines(at: date), id: \.self) { line in
                        Text(line).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(AccountsWidgetPalette.reset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel(at: date))
    }
}

/// The iOS widget dial: a 270° ring per window, flat ends, the service logo and
/// (on larger dials) the readings inside.
private struct AccountsDial: View {
    let item: AccountsWidgetItem
    let size: CGFloat
    let readings: Bool

    private var two: Bool { !item.hasReading || item.rings.count > 1 }
    private var geometry: (outer: CGFloat, inner: CGFloat, stroke: CGFloat) {
        two ? (0.45, 0.37, 0.065) : (size <= 60 ? 0.425 : 0.44, 0.37, 0.097)
    }
    private var ink: Color { item.tint }

    var body: some View {
        ZStack {
            ring(item.rings.first?.percent, radius: geometry.outer)
            if two {
                ring(item.rings.count > 1 ? item.rings[1].percent : nil, radius: geometry.inner).opacity(0.7)
                if readings, let segment = item.modelSegment { modelTrack(segment).opacity(0.7) }
            }
            VStack(spacing: size * 0.03) {
                Image(item.icon).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: size * (readings ? 0.145 : 0.30), height: size * (readings ? 0.145 : 0.30))
                if readings { readout }
            }
            .foregroundStyle(ink)
            .offset(y: readings ? -size * 0.035 : 0)
        }
        .frame(width: size, height: size)
    }

    private var readout: some View {
        VStack(spacing: 0) {
            if item.rings.count > 1 {
                Text(metric(item.rings[0]))
                if let model = item.modelReadout {
                    Text("\(model.percent)% \(model.name)").opacity(0.7)
                } else {
                    Text(metric(item.rings[1])).opacity(0.7)
                }
            } else if let ring = item.rings.first {
                Text("\(ring.percent)%")
                Text(WindowKeyText.display(ring.key)).opacity(0.7)
            } else {
                Text("N/A")
            }
        }
        .font(.system(size: size * 0.121, weight: .medium)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.7)
        // Keep longer keys and model names inside the innermost ring.
        .frame(maxWidth: size * (two ? 0.60 : 0.70))
    }

    private func metric(_ ring: AccountsWidgetItem.Ring) -> String {
        "\(ring.percent)% \(WindowKeyText.display(ring.key))"
    }

    private func ring(_ percent: Int?, radius: CGFloat) -> some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(AccountsWidgetPalette.track,
                        style: StrokeStyle(lineWidth: size * geometry.stroke, lineCap: .butt, dash: percent == nil ? [2, 3] : []))
            if let percent {
                Circle().trim(from: 0, to: 0.75 * min(1, max(0, Double(percent) / 100)))
                    .stroke(ink, style: StrokeStyle(lineWidth: size * geometry.stroke, lineCap: .butt))
            }
        }
        .rotationEffect(.degrees(135))
        .frame(width: size * radius * 2, height: size * radius * 2)
    }

    /// A model-only limit ("Fable") inside the weekly window: a thin track inside
    /// the inner ring with a tick at its cap, as on the Mac card.
    private func modelTrack(_ segment: ClaudeModelLimit.RingSegment) -> some View {
        let width = size * 0.02
        let radius = size * (geometry.inner - geometry.stroke / 2 - 0.015) - width / 2
        return ZStack {
            Circle().trim(from: 0, to: 0.75 * min(1, max(0, segment.share)))
                .stroke(ink, style: StrokeStyle(lineWidth: width, lineCap: .butt))
            if segment.cap > 0, segment.cap < 1 {
                Circle().trim(from: 0.75 * segment.cap - 0.005, to: 0.75 * segment.cap + 0.005)
                    .stroke(ink, style: StrokeStyle(lineWidth: width * 2, lineCap: .butt))
            }
        }
        .rotationEffect(.degrees(135))
        .frame(width: radius * 2, height: radius * 2)
    }
}

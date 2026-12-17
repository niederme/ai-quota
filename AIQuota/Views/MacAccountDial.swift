import SwiftUI
import MobileAccessCore

/// The iOS overview's account dial, sized for a Mac account row.
struct MacAccountDial: View {
    /// The 10pt outer stroke extends beyond the dial's nominal layout frame.
    static let strokeOutset: CGFloat = 5

    let icon: String
    let primaryPercent: Int?
    let primaryLabel: String
    let secondaryPercent: Int?
    let loading: Bool
    let connected: Bool
    let hasIssue: Bool
    var showsSecondaryPlaceholder = true
    /// A model-only limit ("Fable"): a thin track inside the second ring, with a
    /// tick where that model's cap sits. The rings keep their own tones, which
    /// are the key for the 5h and 7d readouts.
    var modelSegment: ClaudeModelLimit.RingSegment? = nil
    /// The model-only reading, 0...100. It can raise the status colour.
    var modelPercent: Int = 0
    /// Set when the model-only limit is the closest one: its name replaces the
    /// 7d key on the second line, which then shows `modelPercent`.
    var modelReadoutName: String? = nil

    private var tint: Color {
        guard connected else { return .overviewTertiary }
        let worst = max(primaryPercent ?? 0, secondaryPercent ?? 0, modelPercent)
        if worst >= 95 { return .overviewCritical }
        if worst >= 85 { return .overviewWarning }
        return .overviewAccent
    }

    private var showsSecondary: Bool { secondaryPercent != nil || (primaryPercent == nil && showsSecondaryPlaceholder) }

    var body: some View {
        ZStack {
            arc(percent: primaryPercent, lineWidth: showsSecondary ? 7 : 10, opacity: 1)
            if showsSecondary {
                arc(percent: secondaryPercent, lineWidth: 7, opacity: 0.7)
                    .padding(9)
                modelArc.padding(Self.modelTrackInset)
            }
            // Two readouts (matches the iOS dial and Figma "Gauge / iPhone /
            // Claude Personal"): logo 3pt above a tight pair of 19pt lines on a
            // 17pt pitch, the block 1.5pt above the ring centre. A single
            // readout keeps the looser Codex stack.
            VStack(spacing: showsSecondary ? Self.dualLogoGap : 5) {
                Image(icon).resizable().scaledToFit().frame(width: 18, height: 18)
                if let primaryPercent {
                    readout(primaryPercent)
                } else {
                    VStack(spacing: showsSecondary ? Self.dualLinePitch - Self.dualLineHeight : 2) {
                        Text("— \(WindowKeyText.display(primaryLabel))")
                            .frame(height: showsSecondary ? Self.dualLineHeight : nil)
                        if showsSecondary {
                            Text("— \(WindowKeyText.days(7))").opacity(0.7)
                                .frame(height: Self.dualLineHeight)
                        }
                    }
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                }
            }
            .frame(width: showsModelArc ? Self.modelReadoutWidth : 80)
            .offset(y: showsSecondary ? Self.dualReadoutOffset : 0)
            .foregroundStyle(tint)
        }
        .frame(width: 108, height: 108)
        // Include the outer stroke at the top, but don't reserve the circle's
        // unused lower quarter below the open arc.
        .padding(.top, Self.strokeOutset)
        .frame(height: 103, alignment: .top)
        .accessibilityHidden(true)
    }

    private static let dualLogoGap: CGFloat = 3
    private static let dualLineHeight: CGFloat = 19
    private static let dualLinePitch: CGFloat = 17
    private static let dualReadoutOffset: CGFloat = -1.5

    @ViewBuilder private func readout(_ primaryPercent: Int) -> some View {
        let first = "\(primaryPercent)% \(WindowKeyText.display(primaryLabel))"
        if let secondaryPercent {
            let second = modelReadoutName.map { "\(modelPercent)% \($0)" }
                ?? "\(secondaryPercent)% \(WindowKeyText.days(7))"
            // Both lines share one size, so a key longer than English
            // ("100% 5 Std.") shrinks both lines together, not only the first.
            ViewThatFits(in: .horizontal) {
                dualReadout(first, second, size: 16)
                dualReadout(first, second, size: 14.4)
                dualReadout(first, second, size: 12.8)
                dualReadout(first, second, size: 11.2)
                dualReadout(first, second, size: 11.2, shrinks: true)
            }
        } else {
            Text(first)
                .font(.system(size: 16, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func dualReadout(_ first: String, _ second: String, size: CGFloat, shrinks: Bool = false) -> some View {
        VStack(spacing: Self.dualLinePitch - Self.dualLineHeight) {
            Text(first)
                .frame(height: Self.dualLineHeight)
            Text(second)
                .foregroundStyle(tint.opacity(0.7))
                .frame(height: Self.dualLineHeight)
        }
        .font(.system(size: size, weight: .semibold).monospacedDigit())
        .lineLimit(1)
        .fixedSize(horizontal: !shrinks, vertical: false)
        .minimumScaleFactor(shrinks ? 0.5 : 1)
    }

    /// The model track rides just inside the second ring: that ring's inner edge
    /// (9 + 3.5) plus a 1.5pt gap and half the track's own 2pt width.
    private static let modelTrackInset: CGFloat = 15
    /// Half the cap tick's width as a fraction of the model track (about 1.25pt).
    private static let capTickHalfWidth = 0.005

    /// The second line sits low, where the track starts, so the readouts keep to
    /// the chord between the track's ends and step down a size instead of crossing it.
    private static let modelReadoutWidth: CGFloat = 58

    private var showsModelArc: Bool { connected && secondaryPercent != nil && modelSegment != nil }

    @ViewBuilder private var modelArc: some View {
        if showsModelArc, let segment = modelSegment {
            let cap = 0.75 * segment.cap
            ZStack {
                // Same tone as the 7d ring it belongs to, never the 5h tone.
                Circle().trim(from: 0, to: 0.75 * segment.share)
                    .stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .butt))
                Circle().trim(from: max(0, cap - Self.capTickHalfWidth), to: min(0.75, cap + Self.capTickHalfWidth))
                    .stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 4, lineCap: .butt))
                    // Grow inward from the track's outer edge, clear of the 7d ring.
                    .padding(1)
            }
            .rotationEffect(.degrees(135))
        }
    }

    private func arc(percent: Int?, lineWidth: CGFloat, opacity: Double) -> some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(Color.overviewEmpty, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt,
                                                           dash: []))
            if connected, let percent {
                Circle().trim(from: 0, to: 0.75 * Double(max(0, min(100, percent))) / 100)
                    .stroke(tint.opacity(opacity), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            }
        }
        .rotationEffect(.degrees(135))
    }
}

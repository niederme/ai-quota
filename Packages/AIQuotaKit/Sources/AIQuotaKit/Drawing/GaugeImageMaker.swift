#if canImport(AppKit)
import AppKit
import CoreGraphics

/// Shared arc-gauge image renderer used by both the main app menu bar icon and the widget.
public enum GaugeImageMaker {

    /// Renders a primary arc and an optional secondary arc into an `NSImage` of the given point size.
    /// - Parameters:
    ///   - primaryPercent: 0–100 consumption of the primary reported allowance.
    ///   - secondaryPercent: 0–100 consumption of the secondary allowance, when shown.
    ///   - limitReached: whether any service has hit its cap.
    ///   - isLoading: retained for API compatibility; callers may use it to
    ///     coordinate external loading affordances while the gauge keeps its
    ///     last-known values.
    ///   - size: point size of the square image (rendered at backing scale).
    ///   - worstPercent: 0–100 status metric chosen by the caller to drive ring colour.
    ///     Defaults to the max of primaryPercent / secondaryPercent when omitted.
    ///   - secondaryStrongFraction: 0–1 of the inner ring drawn at full strength: the
    ///     part of the secondary allowance used by a model that has its own limit.
    ///   - secondaryCapFraction: 0–1 of the inner ring where that model's limit sits,
    ///     marked with a tick.
    public static func image(
        primaryPercent: Int,
        secondaryPercent: Int,
        limitReached: Bool,
        isLoading: Bool,
        size: CGFloat,
        worstPercent: Int? = nil,
        showsSecondaryMetric: Bool = true,
        secondaryStrongFraction: Double? = nil,
        secondaryCapFraction: Double? = nil
    ) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocusFlipped(false)         // y-up, origin bottom-left

        guard let ctx = NSGraphicsContext.current?.cgContext else {
            img.unlockFocus()
            return img
        }

        let s  = size
        let cx = s / 2, cy = s / 2
        let dualLineWidth = s * 0.12
        let lw = s * (showsSecondaryMetric ? 0.12 : 0.13)
        // Thicken inward so the outer edge and 22-point footprint stay fixed.
        let r1 = s * 0.41 - (lw - dualLineWidth) / 2
        let r2 = r1 - lw              // inner ring (secondary), touching

        ctx.setLineWidth(lw)

        // ── Tracks and fills: flat ends so the arc terminations look clean ─
        ctx.setLineCap(.butt)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.2))
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r1,
                   startAngle: deg(225), endAngle: deg(315), clockwise: true)
        ctx.strokePath()

        if showsSecondaryMetric {
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.12))
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r2,
                       startAngle: deg(225), endAngle: deg(315), clockwise: true)
            ctx.strokePath()
        }

        // Fills: hard (butt) ends at both the start and the tip, like the
        // tracks. The menu bar dial stays crisp at 22pt; rounded heads are for
        // the app icon and promo artwork only (John, 2026-11-28).

        // Both rings share the same status colour — driven by whichever metric
        // is worse. Inner ring stays dimmed (45%) when healthy so the outer
        // ring reads as primary; both brighten together when either crosses a
        // threshold, keeping the palette coherent.
        let pct1: Double = Double(primaryPercent) / 100.0
        let pct2: Double = showsSecondaryMetric ? Double(secondaryPercent) / 100.0 : 0
        let worstLimitReached = limitReached || pct2 >= 1.0
        let colorPct: Double = Double(worstPercent ?? max(primaryPercent, showsSecondaryMetric ? secondaryPercent : 0)) / 100.0
        let sharedColor = ringColor(pct: colorPct, limitReached: worstLimitReached)

        // ── Outer fill: primary (5h) ───────────────────────────────────────
        if pct1 > 0 {
            let fillEnd1 = deg(225.0 - pct1 * 270.0)
            ctx.setStrokeColor(sharedColor)
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r1,
                       startAngle: deg(225), endAngle: fillEnd1, clockwise: true)
            ctx.strokePath()
        }

        // ── Inner fill: secondary (7-day) ─────────────────────────────────
        // Always subordinate to the outer ring — same hue, lower opacity.
        // Healthy: 45%. Warning: steps up to 65% to draw attention, but
        // never matches the outer ring so hierarchy stays clear.
        if pct2 > 0 {
            let isWarning = colorPct >= 0.85
            let alpha2: CGFloat = isWarning ? 0.65 : 0.45
            ctx.setStrokeColor(sharedColor.copy(alpha: alpha2) ?? sharedColor)
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r2,
                       startAngle: deg(225), endAngle: deg(225.0 - pct2 * 270.0), clockwise: true)
            ctx.strokePath()
        }

        // ── Model-only limit inside the secondary ring ────────────────────
        // The model's share is the full-strength start of the inner fill; a
        // tick marks where the model's own limit sits on the ring.
        if showsSecondaryMetric, let strong = secondaryStrongFraction {
            let share = min(max(0, strong), 1)
            if share > 0 {
                ctx.setStrokeColor(sharedColor)
                ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r2,
                           startAngle: deg(225), endAngle: deg(225.0 - share * 270.0), clockwise: true)
                ctx.strokePath()
            }
            if let cap = secondaryCapFraction, cap > 0, cap < 1 {
                let mid = 225.0 - cap * 270.0
                ctx.setStrokeColor(sharedColor)
                ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r2,
                           startAngle: deg(mid + 4.5), endAngle: deg(mid - 4.5), clockwise: true)
                ctx.strokePath()
            }
        }

        // ── Sparkle ────────────────────────────────────────────────────────
        let ss = s * 0.14
        let sparkPath = CGMutablePath()
        for i in 0..<4 {
            let oa = CGFloat(i) * (.pi / 2) + (.pi / 2)
            let ia = oa + .pi / 4
            let op = CGPoint(x: cx + ss        * cos(oa), y: cy + ss        * sin(oa))
            let ip = CGPoint(x: cx + ss * 0.22 * cos(ia), y: cy + ss * 0.22 * sin(ia))
            if i == 0 { sparkPath.move(to: op) } else { sparkPath.addLine(to: op) }
            sparkPath.addLine(to: ip)
        }
        sparkPath.closeSubpath()
        ctx.addPath(sparkPath)
        ctx.setFillColor(sharedColor.copy(alpha: 0.9) ?? sharedColor)
        ctx.fillPath()

        img.unlockFocus()
        return img
    }

    /// Color for an arc fill segment based on how much has been consumed.
    private static func ringColor(pct: Double, limitReached: Bool) -> CGColor {
        let remaining = 1.0 - pct
        if limitReached || remaining <= 0.05 {
            return CGColor(red: 1.0, green: 0.25, blue: 0.25, alpha: 1)  // red
        } else if remaining <= 0.15 {
            return CGColor(red: 1.0, green: 0.65, blue: 0.0,  alpha: 1)  // amber
        } else {
            return CGColor(red: 1.0, green: 1.0, blue: 1.0,  alpha: 1)   // white
        }
    }

    private static func deg(_ d: Double) -> CGFloat { CGFloat(d * .pi / 180) }
}
#endif

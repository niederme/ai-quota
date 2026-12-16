import SwiftUI
import AppKit
import AIQuotaKit
import MobileAccessCore

struct MenuBarGaugeInput {
    let usedPercent: Int
    let secondaryPercent: Int
    let limitReached: Bool
    let isLoading: Bool
    let worstPercent: Int
    var showsSecondaryMetric: Bool = true
    /// A model-only limit ("Fable") drawn inside the 7d ring.
    var modelSegment: ClaudeModelLimit.RingSegment? = nil
}

struct MenuBarIconView: View {
    let usedPercent: Int
    let secondaryPercent: Int
    let limitReached: Bool
    let isLoading: Bool
    /// Worst metric for the currently displayed service — drives ring colour.
    let worstPercent: Int
    let showsSecondaryMetric: Bool
    let showsUpdateBadge: Bool
    let modelSegment: ClaudeModelLimit.RingSegment?

    init(
        usedPercent: Int,
        secondaryPercent: Int,
        limitReached: Bool,
        isLoading: Bool,
        worstPercent: Int,
        showsUpdateBadge: Bool = false,
        showsSecondaryMetric: Bool = true,
        modelSegment: ClaudeModelLimit.RingSegment? = nil
    ) {
        self.usedPercent = usedPercent
        self.secondaryPercent = secondaryPercent
        self.limitReached = limitReached
        self.isLoading = isLoading
        self.worstPercent = worstPercent
        self.showsSecondaryMetric = showsSecondaryMetric
        self.showsUpdateBadge = showsUpdateBadge
        self.modelSegment = modelSegment
    }

    init(input: MenuBarGaugeInput, showsUpdateBadge: Bool = false) {
        self.init(
            usedPercent: input.usedPercent,
            secondaryPercent: input.secondaryPercent,
            limitReached: input.limitReached,
            isLoading: input.isLoading,
            worstPercent: input.worstPercent,
            showsUpdateBadge: showsUpdateBadge,
            showsSecondaryMetric: input.showsSecondaryMetric,
            modelSegment: input.modelSegment
        )
    }

    var body: some View {
        Image(nsImage: renderedImage())
        .interpolation(.high)
        .antialiased(true)
        .frame(width: 22, height: 22)
    }

    private func renderedImage() -> NSImage {
        let image = GaugeImageMaker.image(
            primaryPercent: usedPercent,
            secondaryPercent: secondaryPercent,
            limitReached: limitReached,
            isLoading: isLoading,
            size: 22,
            worstPercent: worstPercent,
            showsSecondaryMetric: showsSecondaryMetric,
            secondaryStrongFraction: modelSegment?.share,
            secondaryCapFraction: modelSegment?.cap
        )
        if showsUpdateBadge { MenuBarUpdateBadge.draw(in: image) }
        return image
    }
}

struct DoubleMenuBarIconView: View {
    let left: MenuBarGaugeInput
    let right: MenuBarGaugeInput
    let showsUpdateBadge: Bool

    var body: some View {
        MultiMenuBarIconView(inputs: [left, right], showsUpdateBadge: showsUpdateBadge)
    }
}

/// MenuBarExtra extracts a single image from its label. Compose every selected
/// account into that image instead of supplying an HStack of individual images.
struct MultiMenuBarIconView: View {
    let inputs: [MenuBarGaugeInput]
    let showsUpdateBadge: Bool

    private let gaugeSize: CGFloat = 22
    private let spacing: CGFloat = 5

    private var totalWidth: CGFloat {
        gaugeSize * CGFloat(inputs.count) + spacing * CGFloat(max(0, inputs.count - 1))
    }

    var body: some View {
        Image(nsImage: combinedImage())
            .interpolation(.high)
            .antialiased(true)
            .frame(width: totalWidth, height: gaugeSize)
    }

    private func combinedImage() -> NSImage {
        let image = NSImage(size: NSSize(width: totalWidth, height: gaugeSize))
        image.lockFocusFlipped(false)

        for (index, input) in inputs.enumerated() {
            gaugeImage(for: input).draw(
                in: NSRect(x: CGFloat(index) * (gaugeSize + spacing), y: 0,
                           width: gaugeSize, height: gaugeSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
        }

        image.unlockFocus()
        if showsUpdateBadge { MenuBarUpdateBadge.draw(in: image) }
        return image
    }

    private func gaugeImage(for input: MenuBarGaugeInput) -> NSImage {
        GaugeImageMaker.image(
            primaryPercent: input.usedPercent,
            secondaryPercent: input.secondaryPercent,
            limitReached: input.limitReached,
            isLoading: input.isLoading,
            size: gaugeSize,
            worstPercent: input.worstPercent,
            showsSecondaryMetric: input.showsSecondaryMetric,
            secondaryStrongFraction: input.modelSegment?.share,
            secondaryCapFraction: input.modelSegment?.cap
        )
    }
}

/// Shown when no accounts are chosen for the menu bar. MenuBarExtra pulls the
/// raw image out of its label and ignores SwiftUI sizing (`.resizable()`,
/// `.frame`), so the 128-point asset must be handed over already at menu bar
/// size. Resizing a copy keeps the asset catalog's light and dark variants,
/// which still resolve against the menu bar's appearance at draw time.
struct MenuBarBrandIconView: View {
    static let size: CGFloat = 20

    var body: some View {
        Image(nsImage: Self.image())
            .interpolation(.high)
            .antialiased(true)
            .frame(width: Self.size, height: Self.size)
    }

    static func image() -> NSImage {
        let image = (NSImage(named: "AppBrandIcon")?.copy() as? NSImage) ?? NSImage()
        image.size = NSSize(width: size, height: size)
        image.accessibilityDescription = "AIQuota"
        return image
    }
}

private enum MenuBarUpdateBadge {
    static func draw(in image: NSImage) {
        let diameter: CGFloat = 6
        let inset: CGFloat = 1
        let rect = NSRect(
            x: image.size.width - diameter - inset,
            y: image.size.height - diameter - inset,
            width: diameter,
            height: diameter
        )
        image.lockFocus()
        let dot = NSBezierPath(ovalIn: rect)
        NSColor.systemOrange.setFill()
        dot.fill()
        image.unlockFocus()
    }
}

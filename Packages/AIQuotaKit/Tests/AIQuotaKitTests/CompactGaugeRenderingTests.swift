#if canImport(AppKit)
import AppKit
import Testing
@testable import AIQuotaKit

@Suite("Compact gauge rendering")
struct CompactGaugeRenderingTests {
    @MainActor private func bitmap(secondary: Bool, loading: Bool = false) throws -> NSBitmapImageRep {
        let image = GaugeImageMaker.image(primaryPercent: 56, secondaryPercent: 100,
            limitReached: false, isLoading: loading, size: 100, showsSecondaryMetric: secondary)
        let data = try #require(image.tiffRepresentation)
        return try #require(NSBitmapImageRep(data: data))
    }
    @MainActor private func sample(_ bitmap: NSBitmapImageRep, x: Double, y: Double) throws -> NSColor {
        try #require(bitmap.colorAt(x: Int(Double(bitmap.pixelsWide) * x), y: Int(Double(bitmap.pixelsHigh) * y))?.usingColorSpace(.deviceRGB))
    }
    @Test @MainActor func singleOmitsInnerTrackAndHiddenSecondaryStatus() throws {
        let single = try bitmap(secondary: false)
        let dual = try bitmap(secondary: true)
        #expect(try sample(single, x: 0.5, y: 0.21).alphaComponent < 0.01)
        #expect(try sample(dual, x: 0.5, y: 0.21).alphaComponent > 0.1)
        let outer = try sample(single, x: 0.5, y: 0.09)
        #expect(abs(outer.redComponent - outer.blueComponent) < 0.01)
        #expect(outer.alphaComponent > 0.9)
    }
    @Test @MainActor func singleStrokeThickensInwardWithFixedOuterEdge() throws {
        let single = try bitmap(secondary: false)
        let dual = try bitmap(secondary: true)
        func opaqueTopBand(_ image: NSBitmapImageRep) -> [Int] {
            (0..<(image.pixelsHigh / 3)).filter {
                (image.colorAt(x: image.pixelsWide / 2, y: $0)?.alphaComponent ?? 0) > 0.9
            }
        }
        let singleBand = opaqueTopBand(single)
        let dualBand = opaqueTopBand(dual)
        #expect(single.pixelsWide == dual.pixelsWide)
        #expect(single.pixelsHigh == dual.pixelsHigh)
        #expect(singleBand.first == dualBand.first)
        #expect(singleBand.count > dualBand.count)
        let singleInnerEdge = try #require(singleBand.last)
        let dualInnerEdge = try #require(dualBand.last)
        #expect(singleInnerEdge > dualInnerEdge)
    }

    @Test @MainActor func fillsEndWithHardEdges() throws {
        // 50% on both rings puts each tip straight up (x 0.5): the outer ring
        // at 0.09 from the top, the inner at 0.21. Hard ends stop at the tip,
        // with no needle dot or rounded head reaching past it clockwise.
        let image = GaugeImageMaker.image(primaryPercent: 50, secondaryPercent: 50,
            limitReached: false, isLoading: false, size: 100)
        let data = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(try sample(rep, x: 0.465, y: 0.09).alphaComponent > 0.9)
        #expect(try sample(rep, x: 0.535, y: 0.09).alphaComponent < 0.3)
        #expect(try sample(rep, x: 0.465, y: 0.21).alphaComponent > 0.4)
        #expect(try sample(rep, x: 0.535, y: 0.21).alphaComponent < 0.2)
    }

    @Test @MainActor func refreshingRetainsKnownRingImage() throws {
        let current = try bitmap(secondary: false)
        let loading = try bitmap(secondary: false, loading: true)
        #expect(current.representation(using: .png, properties: [:]) == loading.representation(using: .png, properties: [:]))
    }
}
#endif

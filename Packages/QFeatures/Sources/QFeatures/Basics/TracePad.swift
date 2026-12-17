import SwiftUI
import CoreText
import QDomain
import QDesign

/// The letter's text size and the finger's line width, as shares of the square, as on Android.
private let glyphScale: CGFloat = 0.62
private let strokeScale: CGFloat = 0.07
/// A wide shape (a joined form with its joining strokes) is shrunk to this share of the square.
private let glyphFit: CGFloat = 0.86

/// One stroke's points, as shares of the square's side.
typealias TraceStroke = [CGPoint]

/// `glyph`'s outline in the bundled Persian face, centred in a square of side 1 with y pointing down.
func traceGlyphPath(_ glyph: String) -> CGPath {
    let size: CGFloat = 400
    let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: ScriptFonts.vazirmatnFamily] as CFDictionary)
    let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
    let text = NSAttributedString(string: glyph, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let outline = CGMutablePath()
    for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as? [CTRun] ?? [] {
        // The run's own font: another one where the face is missing and the system filled in.
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let found = attributes[kCTFontAttributeName as String] else { continue }
        let runFont = found as! CTFont
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
        for (glyph, at) in zip(glyphs, positions) {
            guard let shape = CTFontCreatePathForGlyph(runFont, glyph, nil) else { continue }
            outline.addPath(shape, transform: CGAffineTransform(translationX: at.x, y: at.y))
        }
    }
    guard !outline.isEmpty else { return outline }
    let box = outline.boundingBoxOfPath
    let scale = min(glyphScale / size, glyphFit / max(box.width, box.height, 1))
    let centred = CGAffineTransform(translationX: 0.5, y: 0.5)
        .scaledBy(x: scale, y: -scale)
        .translatedBy(x: -box.midX, y: -box.midY)
    let placed = CGMutablePath()
    placed.addPath(outline, transform: centred)
    return placed
}

private func strokePath(_ strokes: [TraceStroke]) -> CGPath {
    let path = CGMutablePath()
    for stroke in strokes {
        guard let first = stroke.first else { continue }
        path.move(to: first)
        stroke.dropFirst().forEach { path.addLine(to: $0) }
        // A tap leaves a dot.
        if stroke.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.0005, y: first.y)) }
    }
    return path
}

/// The letter and the drawing as `traceGrid`×`traceGrid` row-major masks, rasterized the way they are drawn on screen.
func traceMasks(glyph: String, strokes: [TraceStroke]) -> (letter: [Bool], drawing: [Bool]) {
    let letter = rasterized { context in
        context.addPath(traceGlyphPath(glyph))
        context.fillPath(using: .winding)
    }
    let drawing = rasterized { context in
        context.setLineWidth(strokeScale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(strokePath(strokes))
        context.strokePath()
    }
    return (letter, drawing)
}

private func rasterized(_ draw: (CGContext) -> Void) -> [Bool] {
    let side = traceGrid
    var pixels = [UInt8](repeating: 0, count: side * side)
    pixels.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(
            data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        // The bitmap's first row is its top, and the shapes' y points down.
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: CGFloat(side), y: -CGFloat(side))
        context.setFillColor(gray: 1, alpha: 1)
        context.setStrokeColor(gray: 1, alpha: 1)
        draw(context)
    }
    return pixels.map { $0 > 96 }
}

/// A square to trace `glyph` in with a finger, over a faint copy of it.
struct TracePad: View {
    let glyph: String
    let label: String
    let palette: AppPalette
    /// A passed letter stands until the learner goes on.
    let locked: Bool
    @Binding var strokes: [TraceStroke]
    /// Where the stroke being drawn began; a drag that began elsewhere is a new one, even if the last was cut short.
    @State private var began: CGPoint?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radii.standard.lg, style: .continuous)
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            Canvas { context, _ in
                let grow = CGAffineTransform(scaleX: side, y: side)
                context.fill(Path(traceGlyphPath(glyph)).applying(grow), with: .color(Color(argb: palette.border)))
                context.stroke(
                    Path(strokePath(strokes)).applying(grow), with: .color(Color(argb: palette.current)),
                    style: StrokeStyle(lineWidth: side * strokeScale, lineCap: .round, lineJoin: .round))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard !locked, side > 0 else { return }
                    let point = CGPoint(x: drag.location.x / side, y: drag.location.y / side)
                    if began == drag.startLocation, !strokes.isEmpty {
                        strokes[strokes.count - 1].append(point)
                    } else {
                        began = drag.startLocation
                        strokes.append([point])
                    }
                }
                .onEnded { _ in began = nil })
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(argb: palette.border), lineWidth: 2).allowsHitTesting(false))
        .frame(maxWidth: 420)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.allowsDirectInteraction)
    }
}

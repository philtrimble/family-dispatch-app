import SwiftUI

/// Defaults for a gauge tile's config.
///
/// One home each, at file scope so nothing inherits `View`'s main-actor isolation. These
/// are read by the renderer *and* by the config editor's controls, and a literal repeated
/// in both drifts the moment one is tuned — the slider would then show a different value
/// than the board actually renders.
enum HAGaugeDefault {
    static let photoScale: Double = 0.58
    static let minimum: Double = 0
    static let maximum: Double = 10000
}

/// The gauge's vertical layout, as shares of the fitted side.
///
/// Extracted from the view so the one invariant that matters can be tested: the text has
/// to start below the photo's bottom edge. It previously did not — the label sat at a
/// fixed 0.205 while the photo's bottom is `offset + scale / 2`, which is *also* 0.205 at
/// the default size, so the label landed exactly on the photo's edge and slid further
/// under it as the photo was enlarged.
struct HAGaugeMetrics: Equatable {
    /// How far below the arc's center the photo reaches.
    let photoBottom: CGFloat
    /// Where the label/value block starts.
    let textTop: CGFloat
    /// Height of that block.
    let textHeight: CGFloat
    /// Total extent, arc top to last line of text.
    let block: CGFloat

    static let photoOffset: CGFloat = -0.085
    static let labelSize: CGFloat = 0.052
    static let valueSize: CGFloat = 0.125
    static let lineHeight: CGFloat = 1.25
    static let photoGap: CGFloat = 0.035
    static let textGap: CGFloat = 0.015
    static let minPhoto: CGFloat = 0.25
    static let maxPhoto: CGFloat = 0.78

    init(photoScale: Double, fontScale: Double) {
        let clamped = min(max(CGFloat(photoScale), Self.minPhoto), Self.maxPhoto)
        photoBottom = Self.photoOffset + clamped / 2
        textHeight = (Self.labelSize + Self.valueSize)
            * Self.lineHeight
            * CGFloat(fontScale)
            + Self.textGap
        textTop = photoBottom + Self.photoGap
        block = 0.5 + textTop + textHeight
    }
}

/// Half-circle gauge with a circular photo in the middle — the DAKboard "dog activity
/// ring" look, for step counts and anything else with a sensible target.
///
/// Laid out by hand against a `GeometryReader` rather than with stacks: the arc, the photo
/// and the readout all have to share one center point, and the arc's center is the middle
/// of a circle whose bottom half isn't drawn. A `VStack` would center on the *visible*
/// bounds and pull the photo off the arc's axis.
struct HAGaugeView: View {
    /// 0...1, already clamped by the caller.
    let fraction: Double
    let valueText: String
    let unit: String?
    let label: String
    let image: UIImage?
    let tint: Color
    /// Photo diameter as a share of the gauge. Configurable because how much of the arc a
    /// photo should fill is a taste call, not a correct answer.
    let photoScale: Double

    @Environment(\.tileAppearance) private var appearance

    /// How far round the arc a value sits, clamped to 0...1.
    ///
    /// A `nil` value (unavailable, or a non-numeric state like "on") reads as empty rather
    /// than guessing — the value text alongside already explains itself. An inverted or
    /// zero-width range also reads as empty instead of dividing by zero, since nothing
    /// stops a user typing a maximum below the minimum.
    ///
    /// `nonisolated` because it is pure arithmetic — it would otherwise inherit `View`'s
    /// main-actor isolation and be unusable from a synchronous test.
    nonisolated static func fraction(value: Double?, min lower: Double, max upper: Double) -> Double {
        guard let value, upper > lower else { return 0 }
        return Swift.min(Swift.max((value - lower) / (upper - lower), 0), 1)
    }

    /// The arc's stroke, as a share of `side`. Every other proportion lives on
    /// `HAGaugeMetrics`, which is where the layout that needed testing ended up.
    private enum Ratio {
        static let lineWidth: CGFloat = 0.075
    }

    /// Clamped here rather than at the call site so a hand-edited config can't push the
    /// photo out through the arc.
    private var resolvedPhotoScale: CGFloat {
        min(max(CGFloat(photoScale), HAGaugeMetrics.minPhoto), HAGaugeMetrics.maxPhoto)
    }

    private var metrics: HAGaugeMetrics {
        HAGaugeMetrics(photoScale: photoScale, fontScale: appearance.fontScale)
    }

    var body: some View {
        GeometryReader { geo in
            // Fit by whichever axis binds first: full width, or the height the whole
            // block needs.
            let metrics = self.metrics
            let side = min(geo.size.width, geo.size.height / metrics.block)
            let lineWidth = max(6, side * Ratio.lineWidth)
            let centerX = geo.size.width / 2
            let centerY = (geo.size.height - side * metrics.block) / 2 + side / 2
            let arcSide = side - lineWidth
            // Stacked directly beneath the photo, so they can never sit on top of it.
            let textTop = centerY + side * metrics.textTop

            ZStack {
                arc(to: 0.5, arcSide: arcSide, lineWidth: lineWidth)
                    .foregroundStyle(Color.white.opacity(0.12))
                    .position(x: centerX, y: centerY)

                arc(to: 0.5 * fraction, arcSide: arcSide, lineWidth: lineWidth)
                    .foregroundStyle(
                        AngularGradient(
                            colors: [tint.opacity(0.55), tint],
                            center: .center,
                            angle: .degrees(180))
                    )
                    .position(x: centerX, y: centerY)

                photo
                    .frame(width: side * resolvedPhotoScale, height: side * resolvedPhotoScale)
                    .position(x: centerX, y: centerY + side * HAGaugeMetrics.photoOffset)

                VStack(spacing: side * HAGaugeMetrics.textGap) {
                    Text(label.uppercased())
                        .font(.system(size: appearance.scaled(max(8, side * HAGaugeMetrics.labelSize)),
                                      weight: .medium,
                                      design: appearance.fontDesign))
                        .tracking(1.4)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)

                    readout(side: side)
                }
                .frame(width: geo.size.width)
                .position(x: centerX, y: textTop + side * metrics.textHeight / 2)
            }
        }
        .boardTile()
    }

    /// `trim` starts at 3 o'clock and runs clockwise, so a half turn is the *bottom*
    /// half — rotating 180° brings it up top where a gauge belongs.
    private func arc(to end: Double, arcSide: CGFloat, lineWidth: CGFloat) -> some View {
        Circle()
            .trim(from: 0, to: max(0, min(0.5, end)))
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(180))
            .frame(width: arcSide, height: arcSide)
    }

    @ViewBuilder
    private var photo: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.07)
                    .overlay {
                        Image(systemName: "pawprint.fill")
                            .font(appearance.font(22))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .clipShape(Circle())
        .overlay {
            Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
    }

    /// Sized from `side` rather than a fixed point size, so the figure grows with the tile
    /// instead of staying small on a large gauge and overflowing a small one.
    private func readout(side: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(valueText)
                .font(.system(size: appearance.scaled(max(14, side * HAGaugeMetrics.valueSize)),
                              weight: .bold,
                              design: appearance.fontDesign))
                .monospacedDigit()
            if let unit, !unit.isEmpty {
                Text(unit)
                    .font(.system(size: appearance.scaled(max(9, side * HAGaugeMetrics.labelSize)),
                                  weight: .medium,
                                  design: appearance.fontDesign))
                    .foregroundStyle(.secondary)
            }
        }
        .minimumScaleFactor(0.4)
        .lineLimit(1)
    }
}

import SwiftUI

/// A dot-matrix level chart. Each column is a frequency band; height is drawn as
/// a column of dots, and the fractional remainder is rendered by ordered
/// (Bayer) dithering so partial levels appear as sparse dots rather than a
/// half-lit row.
struct DitherChart: View {
    var bands: [Float]
    var rows: Int = 9

    /// 4x4 Bayer matrix, normalised to 0..<1.
    private static let bayer: [[Float]] = [
        [0, 8, 2, 10],
        [12, 4, 14, 6],
        [3, 11, 1, 9],
        [15, 7, 13, 5],
    ].map { $0.map { Float($0) / 16 } }

    var body: some View {
        Canvas(rendersAsynchronously: true) { context, size in
            let columns = max(bands.count, 1)
            let cellWidth = size.width / CGFloat(columns)
            let cellHeight = size.height / CGFloat(rows)
            let dot = min(cellWidth, cellHeight) * 0.62

            for column in 0..<columns {
                let level = CGFloat(max(0, min(1, bands[column])))
                let lit = level * CGFloat(rows)

                for row in 0..<rows {
                    // Row 0 is the bottom of the chart.
                    let fill = min(1, max(0, lit - CGFloat(row)))
                    guard fill > 0 else { continue }

                    let threshold = CGFloat(Self.bayer[row % 4][column % 4])
                    guard fill > threshold else { continue }

                    let x = (CGFloat(column) + 0.5) * cellWidth
                    let y = size.height - (CGFloat(row) + 0.5) * cellHeight
                    let rect = CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot)

                    // Warmer toward the top of the column.
                    let heat = Double(row) / Double(rows - 1)
                    context.fill(
                        Path(ellipseIn: rect),
                        with: .color(Color(hue: 0.58 - 0.58 * heat * 0.55,
                                           saturation: 0.75,
                                           brightness: 1.0)))
                }
            }
        }
        .drawingGroup()
        .animation(.linear(duration: 0.06), value: bands)
    }
}

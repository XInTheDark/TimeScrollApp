import CoreVideo

/// Coarse picture of the screen: mean luma over a fixed grid of cells.
/// Unlike a 64-bit dHash built from 72 single pixels, every pixel contributes to some cell,
/// so typing, new messages and scrolling show up as changed cells.
struct LumaGridSignature: Equatable {
    static let columns = 64
    static let rows = 36
    /// Minimum change in a cell's mean luma (0–255) for the cell to count as changed.
    static let cellDeltaThreshold = 3

    let cells: [UInt8]

    /// Builds a signature from the luma plane of an NV12 buffer; nil for other formats.
    init?(pixelBuffer: CVPixelBuffer) {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        guard width >= Self.columns, height >= Self.rows,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let pixels = base.assumingMemoryBound(to: UInt8.self)

        let columns = Self.columns
        let rows = Self.rows
        // Sample every other pixel in both directions: 4x cheaper, still covers glyph strokes.
        // Precompute the even-pixel span [start, end) of each grid column once so the inner
        // loop does zero integer divisions, zero count updates, and zero array bounds checks.
        let evenWidthLimit = (width + 1) & ~1
        let evenHeightLimit = (height + 1) & ~1
        cells = Array(unsafeUninitializedCapacity: columns * rows) { out, initializedCount in
            withUnsafeTemporaryAllocation(of: Int.self, capacity: columns + 1) { colEdges in
                for col in 0..<columns {
                    let rawStart = (col * width + columns - 1) / columns
                    colEdges[col] = (rawStart + 1) & ~1
                }
                colEdges[columns] = evenWidthLimit

                withUnsafeTemporaryAllocation(of: UInt32.self, capacity: columns) { rowSums in
                    for cellRow in 0..<rows {
                        let rawYStart = (cellRow * height + rows - 1) / rows
                        let yStart = (rawYStart + 1) & ~1
                        let rawYEnd = cellRow + 1 < rows ? ((cellRow + 1) * height + rows - 1) / rows : height
                        let yEnd = min(evenHeightLimit, (rawYEnd + 1) & ~1)
                        let ySamples = max(0, (yEnd - yStart) >> 1)
                        let outBase = cellRow * columns

                        if ySamples == 0 {
                            for col in 0..<columns { out[outBase + col] = 0 }
                            continue
                        }

                        for col in 0..<columns { rowSums[col] = 0 }

                        var y = yStart
                        while y < yEnd {
                            let row = pixels + y * stride
                            for col in 0..<columns {
                                var x = colEdges[col]
                                let xEnd = colEdges[col + 1]
                                var acc: UInt32 = 0
                                while x + 6 < xEnd {
                                    acc &+= UInt32(row[x]) &+ UInt32(row[x &+ 2]) &+ UInt32(row[x &+ 4]) &+ UInt32(row[x &+ 6])
                                    x &+= 8
                                }
                                while x < xEnd {
                                    acc &+= UInt32(row[x])
                                    x &+= 2
                                }
                                rowSums[col] &+= acc
                            }
                            y &+= 2
                        }

                        for col in 0..<columns {
                            let xSamples = (colEdges[col + 1] - colEdges[col]) >> 1
                            let count = UInt32(xSamples * ySamples)
                            out[outBase + col] = count > 0 ? UInt8(rowSums[col] / count) : 0
                        }
                    }
                }
            }
            initializedCount = columns * rows
        }
    }

    /// Number of grid cells whose mean luma moved by at least `cellDeltaThreshold`.
    func changedCells(comparedTo other: LumaGridSignature) -> Int {
        guard cells.count == other.cells.count else { return cells.count }
        var changed = 0
        for index in cells.indices where abs(Int(cells[index]) - Int(other.cells[index])) >= Self.cellDeltaThreshold {
            changed += 1
        }
        return changed
    }

    /// Per cell, row by row: whether its mean luma moved by at least `cellDeltaThreshold`.
    /// Nil when the grids differ in size.
    func changedCellMask(comparedTo other: LumaGridSignature) -> [Bool]? {
        guard cells.count == other.cells.count else { return nil }
        return zip(cells, other.cells).map { abs(Int($0) - Int($1)) >= Self.cellDeltaThreshold }
    }

    /// Maps the 0–16 "Duplicate tolerance" setting to how many changed cells still count as a duplicate.
    /// The default (6) tolerates one cell, which absorbs a blinking text caret.
    static func toleratedChangedCells(forSensitivity sensitivity: Int) -> Int {
        max(0, sensitivity) / 4
    }
}

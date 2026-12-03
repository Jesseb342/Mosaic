import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - 1. Standard 6 Rubik's Cube Colors
enum RubiksColor: Int, CaseIterable {
    case white = 0, green, blue, red, yellow, orange

    var name: String {
        switch self {
        case .white:  return "White"
        case .green:  return "Green"
        case .blue:   return "Blue"
        case .red:    return "Red"
        case .yellow: return "Yellow"
        case .orange: return "Orange"
        }
    }

    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .white:  return (255, 255, 255)
        case .green:  return (0, 155, 72)
        case .blue:   return (0, 70, 173)
        case .red:    return (183, 18, 52)
        case .yellow: return (255, 213, 0)
        case .orange: return (255, 115, 0)
        }
    }

    var uiColor: UIColor {
        let c = rgb
        return UIColor(red: c.r / 255.0, green: c.g / 255.0, blue: c.b / 255.0, alpha: 1.0)
    }
}

enum FitMode: String, CaseIterable, Identifiable {
    case gridImport        = "Grid Import"
    case fitHeightPadWhite = "Fit + Pad"
    case centerCropSquare  = "Center-Crop"
    var id: String { rawValue }
}

// MARK: - Mosaic configuration (cube size, layout, tile size)
struct MosaicConfig: Equatable {
    var cubeSize: Int = 3          // stickers along one edge of a cube (2 = 2x2, 3 = 3x3, ...)
    var cubesWide: Int = 10        // cubes across the whole mosaic
    var cubesTall: Int = 10        // cubes down the whole mosaic
    var tileCubesWide: Int = 5     // cubes across in one exported tile
    var tileCubesTall: Int = 2     // cubes down in one exported tile

    var gridCols: Int { cubeSize * cubesWide }
    var gridRows: Int { cubeSize * cubesTall }
    var totalCubes: Int { cubesWide * cubesTall }

    var tileCols: Int { min(tileCubesWide, cubesWide) * cubeSize }
    var tileRows: Int { min(tileCubesTall, cubesTall) * cubeSize }
    var tileCount: Int {
        let across = (gridCols + tileCols - 1) / tileCols
        let down = (gridRows + tileRows - 1) / tileRows
        return across * down
    }
}

struct TileSpec: Identifiable {
    let id: Int            // 1...N, left to right, top to bottom
    let title: String
    let filename: String
    let rowStart: Int
    let rowCount: Int
    let colStart: Int
    let colCount: Int
}

// MARK: - 2. Image Processing & Grid Rendering Engine
final class MosaicEngine {

    static func classifyRubiksColor(r: Double, g: Double, b: Double) -> RubiksColor {
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let chroma = maxC - minC

        // Bright background or low-chroma light/mid tones -> White
        if lum > 235 && chroma < 24 {
            return .white
        }

        // Red hat, shirt, and red details (must have strong red dominance)
        if r > 140 && (r - max(g, b)) > 55 {
            return .red
        }

        // Blue overalls / blue regions
        if b > 105 && (b - r) > 25 {
            return .blue
        }

        // Green regions / accents
        if g > 110 && (g - r) > 25 && (g - b) > 15 {
            return .green
        }

        // Dark warm tones must be checked BEFORE the dark-outline rule below,
        // otherwise brown boots (lum ~69) get swallowed as "black outline".
        if r >= 90 && r > g && g > b && (r - b) >= 60 {
            let gRatio = g / r
            if gRatio < 0.35 {
                // Very low green: dark red if bright enough, else a black/red blend -> outline
                return r >= 125 ? .red : .blue
            }
            if gRatio <= 0.7 && (b / r) < 0.4 {
                // Brown (boots, shading) -> Orange
                return .orange
            }
        }

        // Dark outlines, eyes, hair, mustache -> Blue
        if lum < 75 {
            return .blue
        }

        // Neutral/low-saturation grey or faint border pixels -> White
        if chroma < 22 {
            return .white
        }

        // Warm peach / tan / brown with real color saturation -> Orange
        if r > g && r > 115 && chroma >= 22 {
            return .orange
        }

        // Yellow highlights
        if r > 170 && g > 150 && b < 110 {
            return .yellow
        }

        var best = RubiksColor.white
        var bestDist = Double.greatestFiniteMagnitude
        for candidate in RubiksColor.allCases {
            let c = candidate.rgb
            let dr = r - c.r
            let dg = g - c.g
            let db = b - c.b
            let dist = dr * dr + dg * dg + db * db
            if dist < bestDist {
                bestDist = dist
                best = candidate
            }
        }
        return best
    }

    /// Finds the tight bounding box of the sprite while skipping outer chart borders/labels
    private static func subjectCropRect(in cgImage: CGImage) -> CGRect {
        let w = cgImage.width
        let h = cgImage.height
        let sampleW = 120
        let sampleH = 120

        var rgba = [UInt8](repeating: 255, count: sampleW * sampleH * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        rgba.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: sampleW,
                    height: sampleH,
                    bitsPerComponent: 8,
                    bytesPerRow: sampleW * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        }

        // Trim outer 12% margin where chart titles, axis numbers, and legends live
        let minSX = sampleW * 12 / 100
        let maxSX = sampleW * 88 / 100
        let minSY = sampleH * 12 / 100
        let maxSY = sampleH * 88 / 100

        // Mark every non-white sample pixel
        var mask = [Bool](repeating: false, count: sampleW * sampleH)
        for y in 0..<sampleH {
            for x in 0..<sampleW {
                let idx = (y * sampleW + x) * 4
                let r = Double(rgba[idx])
                let g = Double(rgba[idx + 1])
                let b = Double(rgba[idx + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                let chroma = max(r, max(g, b)) - min(r, min(g, b))
                mask[y * sampleW + x] = !(lum > 235 && chroma < 24)
            }
        }

        // Only count solid 2x2 blocks of non-white pixels, so 1-px grid lines are ignored
        var rowHits = [Int](repeating: 0, count: sampleH)
        var colHits = [Int](repeating: 0, count: sampleW)

        for y in minSY..<(maxSY - 1) {
            for x in minSX..<(maxSX - 1) {
                let i = y * sampleW + x
                if mask[i] && mask[i + 1] && mask[i + sampleW] && mask[i + sampleW + 1] {
                    rowHits[y] += 1
                    colHits[x] += 1
                }
            }
        }

        let activeRows = (minSY..<maxSY).filter { rowHits[$0] >= 1 }
        let activeCols = (minSX..<maxSX).filter { colHits[$0] >= 1 }

        guard let rFirst = activeRows.first, let rLast = activeRows.last,
              let cFirst = activeCols.first, let cLast = activeCols.last,
              rLast > rFirst, cLast > cFirst else {
            return CGRect(x: 0, y: 0, width: w, height: h)
        }

        // +2 because each hit marks the top-left corner of a 2x2 block
        let rx = CGFloat(cFirst) / CGFloat(sampleW) * CGFloat(w)
        let ry = CGFloat(rFirst) / CGFloat(sampleH) * CGFloat(h)
        let rw = max(1, CGFloat(cLast - cFirst + 2) / CGFloat(sampleW) * CGFloat(w))
        let rh = max(1, CGFloat(rLast - rFirst + 2) / CGFloat(sampleH) * CGFloat(h))
        return CGRect(
            x: rx,
            y: ry,
            width: min(rw, CGFloat(w) - rx),
            height: min(rh, CGFloat(h) - ry)
        )
    }

    // MARK: Direct pattern-grid import (screenshots of pixel-art patterns with grid lines)

    /// Renders the image at its native size into an RGBA byte array (no resampling).
    private static func nativeRGBA(_ cgImage: CGImage) -> [UInt8]? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, w * h <= 16_000_000 else { return nil }

        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        var ok = false
        rgba.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            ok = true
        }
        return ok ? rgba : nil
    }

    /// Finds evenly spaced grid lines in a 0...1 "line-coloured pixel" profile.
    /// Returns line centres (each line is the left/top edge of one cell) and the cell size.
    private static func detectGridLines(_ profile: [Double]) -> (positions: [Double], spacing: Double)? {
        guard let maxV = profile.max(), maxV > 0.3 else { return nil }
        let threshold = 0.6 * maxV

        var centers: [Double] = []
        var group: [Int] = []
        for i in 0..<profile.count where profile[i] >= threshold {
            if let last = group.last, i - last > 2 {
                centers.append(Double(group.reduce(0, +)) / Double(group.count))
                group = []
            }
            group.append(i)
        }
        if !group.isEmpty {
            centers.append(Double(group.reduce(0, +)) / Double(group.count))
        }
        guard centers.count >= 5 else { return nil }

        var gaps: [Double] = []
        for i in 1..<centers.count { gaps.append(centers[i] - centers[i - 1]) }
        let sortedGaps = gaps.sorted()
        let spacing = sortedGaps[sortedGaps.count / 2]
        guard spacing >= 4 else { return nil }

        // Keep the longest run of evenly spaced lines (drops stray header/underline lines)
        var best: [Double] = []
        var current: [Double] = [centers[0]]
        for p in centers.dropFirst() {
            let gap = p - current[current.count - 1]
            if gap >= 0.75 * spacing && gap <= 1.25 * spacing {
                current.append(p)
            } else {
                if current.count > best.count { best = current }
                current = [p]
            }
        }
        if current.count > best.count { best = current }
        guard best.count >= 5 else { return nil }
        return (best, spacing)
    }

    /// Reads every grid cell's colour directly from the full-resolution image.
    /// Returns nil if no grid is found (caller falls back to the resize path).
    private static func readPatternGrid(from cgImage: CGImage) -> [[RubiksColor]]? {
        guard let rgba = nativeRGBA(cgImage) else { return nil }
        let w = cgImage.width
        let h = cgImage.height

        var colCount = [Int](repeating: 0, count: w)
        var rowCount = [Int](repeating: 0, count: h)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let r = Double(rgba[i])
                let g = Double(rgba[i + 1])
                let b = Double(rgba[i + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                let chroma = max(r, max(g, b)) - min(r, min(g, b))
                if chroma < 30 && lum < 215 {
                    colCount[x] += 1
                    rowCount[y] += 1
                }
            }
        }

        let colProfile = colCount.map { Double($0) / Double(h) }
        let rowProfile = rowCount.map { Double($0) / Double(w) }
        guard let cols = detectGridLines(colProfile),
              let rows = detectGridLines(rowProfile) else { return nil }

        // Patterns often have no closing border on the right/bottom, so add one trailing cell.
        // Extra empty cells are harmless: they are cropped away later.
        let xs = cols.positions + [cols.positions[cols.positions.count - 1] + cols.spacing]
        let ys = rows.positions + [rows.positions[rows.positions.count - 1] + rows.spacing]

        var cells: [[RubiksColor]] = []
        for r in 0..<(ys.count - 1) {
            var rowColors: [RubiksColor] = []
            for c in 0..<(xs.count - 1) {
                let x0 = xs[c]
                let x1 = xs[c + 1]
                let y0 = ys[r]
                let y1 = ys[r + 1]

                // Sample only the middle of the cell so grid lines never touch it
                let xa = max(0, Int((x0 + (x1 - x0) * 0.3).rounded(.down)))
                let xb = min(w - 1, Int((x0 + (x1 - x0) * 0.7).rounded(.down)))
                let ya = max(0, Int((y0 + (y1 - y0) * 0.3).rounded(.down)))
                let yb = min(h - 1, Int((y0 + (y1 - y0) * 0.7).rounded(.down)))
                guard xa <= xb, ya <= yb else {
                    rowColors.append(.white)
                    continue
                }

                var rs: [UInt8] = []
                var gs: [UInt8] = []
                var bs: [UInt8] = []
                for y in ya...yb {
                    for x in xa...xb {
                        let i = (y * w + x) * 4
                        rs.append(rgba[i])
                        gs.append(rgba[i + 1])
                        bs.append(rgba[i + 2])
                    }
                }
                rs.sort(); gs.sort(); bs.sort()
                let mid = rs.count / 2
                rowColors.append(
                    classifyRubiksColor(r: Double(rs[mid]), g: Double(gs[mid]), b: Double(bs[mid]))
                )
            }
            cells.append(rowColors)
        }
        return cells
    }

    /// Bounding box (in cells) of everything that is not white.
    private static func spriteBounds(_ cells: [[RubiksColor]]) -> (minR: Int, maxR: Int, minC: Int, maxC: Int)? {
        var minR = Int.max, maxR = -1, minC = Int.max, maxC = -1
        for (r, row) in cells.enumerated() {
            for (c, color) in row.enumerated() where color != .white {
                minR = min(minR, r); maxR = max(maxR, r)
                minC = min(minC, c); maxC = max(maxC, c)
            }
        }
        guard maxR >= minR, maxC >= minC else { return nil }
        return (minR, maxR, minC, maxC)
    }

    /// Crops the sprite to its bounding box, scales it to fit cols x rows (nearest cell), centres it on white.
    private static func fitSpriteGrid(_ cells: [[RubiksColor]], cols: Int, rows: Int) -> [[RubiksColor]] {
        var out = Array(repeating: Array(repeating: RubiksColor.white, count: cols), count: rows)
        guard let b = spriteBounds(cells) else { return out }

        let srcH = b.maxR - b.minR + 1
        let srcW = b.maxC - b.minC + 1
        let scale = min(Double(cols) / Double(srcW), Double(rows) / Double(srcH))
        let tw = max(1, min(cols, Int((Double(srcW) * scale).rounded())))
        let th = max(1, min(rows, Int((Double(srcH) * scale).rounded())))
        let padX = (cols - tw) / 2
        let padY = (rows - th) / 2

        for r in 0..<th {
            for c in 0..<tw {
                let sr = min(srcH - 1, Int((Double(r) + 0.5) * Double(srcH) / Double(th)))
                let sc = min(srcW - 1, Int((Double(c) + 0.5) * Double(srcW) / Double(tw)))
                out[padY + r][padX + c] = cells[b.minR + sr][b.minC + sc]
            }
        }
        return out
    }

    /// Width / height of the subject in the picture. Used to suggest a layout shape.
    static func subjectAspect(of source: UIImage) -> Double {
        let normalized = normalizeOrientation(source)
        guard let cg = normalized.cgImage else { return 1.0 }

        if let cells = readPatternGrid(from: cg), let b = spriteBounds(cells) {
            return Double(b.maxC - b.minC + 1) / Double(b.maxR - b.minR + 1)
        }
        let box = subjectCropRect(in: cg)
        return Double(box.width / max(1, box.height))
    }

    private static func cleanIsolatedSpecks(_ grid: inout [[RubiksColor]], cols: Int, rows: Int) {
        let original = grid
        for r in 0..<rows {
            for c in 0..<cols {
                let current = original[r][c]
                if current == .white { continue }
                var sameNeighbors = 0
                for dr in -1...1 {
                    for dc in -1...1 {
                        if dr == 0 && dc == 0 { continue }
                        let nr = r + dr
                        let nc = c + dc
                        if nr >= 0 && nr < rows && nc >= 0 && nc < cols && original[nr][nc] == current {
                            sameNeighbors += 1
                        }
                    }
                }
                if sameNeighbors == 0 {
                    grid[r][c] = .white
                }
            }
        }
    }

    static func buildGrid(
        from source: UIImage,
        fitMode: FitMode,
        useDithering: Bool,
        cols: Int,
        rows: Int
    ) -> [[RubiksColor]] {
        let blank = Array(repeating: Array(repeating: RubiksColor.white, count: cols), count: rows)
        let normalized = normalizeOrientation(source)
        guard let cgImage = normalized.cgImage else { return blank }

        // Direct import: read each pattern cell from the full-resolution image (no shrinking).
        // If no grid is detected, fall through to the Fit + Pad path below.
        if fitMode == .gridImport, let cells = readPatternGrid(from: cgImage) {
            return fitSpriteGrid(cells, cols: cols, rows: rows)
        }

        let srcW = cgImage.width
        let srcH = cgImage.height

        var rgba = [UInt8](repeating: 255, count: cols * rows * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        rgba.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: cols,
                    height: rows,
                    bitsPerComponent: 8,
                    bytesPerRow: cols * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }

            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: cols, height: rows))
            ctx.interpolationQuality = .none

            switch fitMode {
            case .centerCropSquare:
                // Crop the photo to the grid's own proportions, then fill the whole grid
                let targetAspect = Double(cols) / Double(rows)
                let srcAspect = Double(srcW) / Double(srcH)
                var cw = srcW
                var ch = srcH
                if srcAspect > targetAspect {
                    cw = max(1, Int((Double(srcH) * targetAspect).rounded()))
                } else {
                    ch = max(1, Int((Double(srcW) / targetAspect).rounded()))
                }
                let cropRect = CGRect(
                    x: (srcW - cw) / 2,
                    y: (srcH - ch) / 2,
                    width: cw,
                    height: ch
                )
                if let cropped = cgImage.cropping(to: cropRect) {
                    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cols, height: rows))
                }

            case .fitHeightPadWhite, .gridImport:
                let box = subjectCropRect(in: cgImage)
                let cropped = cgImage.cropping(to: box) ?? cgImage
                let bw = max(1.0, box.width)
                let bh = max(1.0, box.height)

                // Scale to fit inside the grid without distortion (works for wide or tall subjects)
                let scale = min(Double(cols) / Double(bw), Double(rows) / Double(bh))
                let targetW = max(1, min(cols, Int((Double(bw) * scale).rounded())))
                let targetH = max(1, min(rows, Int((Double(bh) * scale).rounded())))
                let padX = (cols - targetW) / 2
                let padY = (rows - targetH) / 2
                ctx.draw(cropped, in: CGRect(x: padX, y: padY, width: targetW, height: targetH))
            }
        }

        var buf = Array(
            repeating: Array(repeating: (r: 255.0, g: 255.0, b: 255.0), count: cols),
            count: rows
        )
        for r in 0..<rows {
            for c in 0..<cols {
                let offset = (r * cols + c) * 4
                buf[r][c] = (
                    r: Double(rgba[offset]),
                    g: Double(rgba[offset + 1]),
                    b: Double(rgba[offset + 2])
                )
            }
        }

        var grid = blank

        for r in 0..<rows {
            for c in 0..<cols {
                let oldR = min(255.0, max(0.0, buf[r][c].r))
                let oldG = min(255.0, max(0.0, buf[r][c].g))
                let oldB = min(255.0, max(0.0, buf[r][c].b))

                let chosen = classifyRubiksColor(r: oldR, g: oldG, b: oldB)
                grid[r][c] = chosen

                if useDithering {
                    let chosenRGB = chosen.rgb
                    let errR = (oldR - chosenRGB.r) * 0.55
                    let errG = (oldG - chosenRGB.g) * 0.55
                    let errB = (oldB - chosenRGB.b) * 0.55

                    func addErr(_ rr: Int, _ cc: Int, _ w: Double) {
                        guard rr >= 0, rr < rows, cc >= 0, cc < cols else { return }
                        buf[rr][cc].r += errR * w
                        buf[rr][cc].g += errG * w
                        buf[rr][cc].b += errB * w
                    }
                    addErr(r, c + 1, 7.0 / 16.0)
                    addErr(r + 1, c - 1, 3.0 / 16.0)
                    addErr(r + 1, c, 5.0 / 16.0)
                    addErr(r + 1, c + 1, 1.0 / 16.0)
                }
            }
        }

        if !useDithering {
            cleanIsolatedSpecks(&grid, cols: cols, rows: rows)
        }

        return grid
    }

    // MARK: Layout suggestions

    /// Suggests cubesWide x cubesTall layouts that fit within `totalCubes`,
    /// favouring shapes close to the picture's aspect ratio and few unused cubes.
    static func suggestLayouts(totalCubes: Int, aspect: Double) -> [(w: Int, h: Int)] {
        guard totalCubes >= 1 else { return [] }
        let target = log(max(0.05, min(20.0, aspect)))

        var scored: [(w: Int, h: Int, score: Double)] = []
        for h in 1...min(totalCubes, 100) {
            let w = min(100, totalCubes / h)
            guard w >= 1 else { continue }
            let used = w * h
            let waste = Double(totalCubes - used) / Double(totalCubes)
            let err = abs(log(Double(w) / Double(h)) - target)
            scored.append((w: w, h: h, score: err + 1.5 * waste))
        }
        scored.sort { $0.score < $1.score }
        return scored.prefix(4).map { (w: $0.w, h: $0.h) }
    }

    // MARK: Rendering

    /// Picks a cell size so the full-grid image never gets enormous.
    static func fullCellSize(cols: Int, rows: Int) -> CGFloat {
        let maxDim: CGFloat = 2400
        let longest = CGFloat(max(cols, rows))
        return min(28, max(4, (maxDim - 68) / longest))
    }

    static func gridTitle(_ config: MosaicConfig) -> String {
        "\(config.gridCols)×\(config.gridRows) Cube Mosaic  (\(config.cubesWide)×\(config.cubesTall) cubes of \(config.cubeSize)×\(config.cubeSize))"
    }

    static func renderGridImage(
        grid: [[RubiksColor]],
        rowStart: Int,
        rowCount: Int,
        colStart: Int,
        colCount: Int,
        title: String,
        cubeSize: Int,
        cellSize: CGFloat = 40
    ) -> UIImage {
        let margin: CGFloat = 34
        let headerH: CGFloat = 48
        let gridW = CGFloat(colCount) * cellSize
        let gridH = CGFloat(rowCount) * cellSize
        let canvasSize = CGSize(width: margin * 2 + gridW, height: headerH + margin + gridH + margin)

        let format = UIGraphicsImageRendererFormat()
        format.scale = max(canvasSize.width, canvasSize.height) > 1200 ? 1 : 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)

        return renderer.image { context in
            let cg = context.cgContext

            UIColor(red: 248/255, green: 249/255, blue: 250/255, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: canvasSize))

            let titleStyle = NSMutableParagraphStyle()
            titleStyle.lineBreakMode = .byTruncatingTail
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 20),
                .foregroundColor: UIColor(white: 0.12, alpha: 1),
                .paragraphStyle: titleStyle
            ]
            (title as NSString).draw(
                in: CGRect(x: margin, y: 12, width: canvasSize.width - margin * 2, height: 28),
                withAttributes: titleAttrs
            )

            // Small cells can't fit a label each, so label only at cube boundaries
            let labelStep = cellSize >= 20 ? 1 : max(1, cubeSize)
            let coordAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: min(12, max(7, cellSize * 0.45))),
                .foregroundColor: UIColor(white: 0.35, alpha: 1)
            ]

            let gridTop = headerH + margin

            for c in 0..<colCount where (colStart + c + 1) % labelStep == 0 {
                let lbl = "\(colStart + c + 1)" as NSString
                let sz = lbl.size(withAttributes: coordAttrs)
                let x = margin + CGFloat(c) * cellSize + (cellSize - sz.width) / 2
                lbl.draw(at: CGPoint(x: x, y: headerH + 10), withAttributes: coordAttrs)
            }

            for r in 0..<rowCount {
                if (rowStart + r + 1) % labelStep == 0 {
                    let lbl = "\(rowStart + r + 1)" as NSString
                    let sz = lbl.size(withAttributes: coordAttrs)
                    let y = gridTop + CGFloat(r) * cellSize + (cellSize - sz.height) / 2
                    lbl.draw(at: CGPoint(x: margin - sz.width - 8, y: y), withAttributes: coordAttrs)
                }

                for c in 0..<colCount {
                    let color = grid[rowStart + r][colStart + c].uiColor
                    let rect = CGRect(
                        x: margin + CGFloat(c) * cellSize,
                        y: gridTop + CGFloat(r) * cellSize,
                        width: cellSize,
                        height: cellSize
                    )
                    color.setFill()
                    cg.fill(rect)

                    UIColor(white: 0.2, alpha: 1).setStroke()
                    cg.setLineWidth(cellSize < 8 ? 0.5 : 1.0)
                    cg.stroke(rect)
                }
            }

            // Thick lines mark the edge of every cube (and the outer border)
            UIColor.black.setStroke()
            cg.setLineWidth(cellSize < 8 ? 1.5 : 3.0)
            for c in 0...colCount where c == 0 || c == colCount || (colStart + c) % cubeSize == 0 {
                let x = margin + CGFloat(c) * cellSize
                cg.move(to: CGPoint(x: x, y: gridTop))
                cg.addLine(to: CGPoint(x: x, y: gridTop + gridH))
                cg.strokePath()
            }
            for r in 0...rowCount where r == 0 || r == rowCount || (rowStart + r) % cubeSize == 0 {
                let y = gridTop + CGFloat(r) * cellSize
                cg.move(to: CGPoint(x: margin, y: y))
                cg.addLine(to: CGPoint(x: margin + gridW, y: y))
                cg.strokePath()
            }
        }
    }

    // MARK: Tiles

    /// Describes every tile (left to right, top to bottom). Edge tiles are smaller when the grid
    /// does not divide evenly, so every cube is still covered.
    static func makeTileSpecs(config: MosaicConfig) -> [TileSpec] {
        let cols = config.gridCols
        let rows = config.gridRows
        let tc = config.tileCols
        let tr = config.tileRows

        var specs: [TileSpec] = []
        var num = 1
        var rStart = 0
        while rStart < rows {
            let rc = min(tr, rows - rStart)
            var cStart = 0
            while cStart < cols {
                let cc = min(tc, cols - cStart)
                let title = String(
                    format: "Tile #%02d  |  Rows %d-%d, Cols %d-%d  (%dx%d)",
                    num, rStart + 1, rStart + rc, cStart + 1, cStart + cc, cc, rc
                )
                let filename = String(
                    format: "tile_%02d_R%d-%d_C%d-%d.png",
                    num, rStart + 1, rStart + rc, cStart + 1, cStart + cc
                )
                specs.append(TileSpec(
                    id: num,
                    title: title,
                    filename: filename,
                    rowStart: rStart,
                    rowCount: rc,
                    colStart: cStart,
                    colCount: cc
                ))
                num += 1
                cStart += cc
            }
            rStart += rc
        }
        return specs
    }

    static func renderTile(grid: [[RubiksColor]], spec: TileSpec, cubeSize: Int) -> UIImage {
        renderGridImage(
            grid: grid,
            rowStart: spec.rowStart,
            rowCount: spec.rowCount,
            colStart: spec.colStart,
            colCount: spec.colCount,
            title: spec.title,
            cubeSize: cubeSize,
            cellSize: 40
        )
    }

    /// Writes the full grid and every tile as PNGs, one at a time so memory stays low.
    static func exportFiles(grid: [[RubiksColor]], config: MosaicConfig, tiles: [TileSpec]) -> [URL] {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("RubiksMosaicExport", isDirectory: true)
        try? fm.removeItem(at: tmp)
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        var urls: [URL] = []
        let cols = config.gridCols
        let rows = config.gridRows

        autoreleasepool {
            let full = renderGridImage(
                grid: grid,
                rowStart: 0,
                rowCount: rows,
                colStart: 0,
                colCount: cols,
                title: gridTitle(config),
                cubeSize: config.cubeSize,
                cellSize: fullCellSize(cols: cols, rows: rows)
            )
            if let data = full.pngData() {
                let u = tmp.appendingPathComponent(String(format: "00_full_%dx%d_grid.png", cols, rows))
                try? data.write(to: u)
                urls.append(u)
            }
        }

        for spec in tiles {
            autoreleasepool {
                let img = renderTile(grid: grid, spec: spec, cubeSize: config.cubeSize)
                if let data = img.pngData() {
                    let u = tmp.appendingPathComponent(spec.filename)
                    try? data.write(to: u)
                    urls.append(u)
                }
            }
        }
        return urls
    }

    private static func normalizeOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        UIGraphicsBeginImageContextWithOptions(image.size, false, image.scale)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        let normalized = UIGraphicsGetImageFromCurrentImageContext() ?? image
        UIGraphicsEndImageContext()
        return normalized
    }
}

// MARK: - 3. SwiftUI User Interface

/// Number field with a numeric keypad and a stepper; clamps to `range`.
struct NumberField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            TextField("", value: $value, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
            Stepper("", value: $value, in: range)
                .labelsHidden()
        }
        .onChange(of: value) { _, newValue in
            let clamped = min(max(newValue, range.lowerBound), range.upperBound)
            if clamped != newValue { value = clamped }
        }
    }
}

/// One tile preview. The image is drawn only when the card scrolls into view.
struct TileCardView: View {
    let tile: TileSpec
    let grid: [[RubiksColor]]
    let cubeSize: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .cornerRadius(8)
                    .shadow(radius: 1)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task {
            image = MosaicEngine.renderTile(grid: grid, spec: tile, cubeSize: cubeSize)
        }
    }
}

struct ContentView: View {
    @State private var selectedItem: PhotosPickerItem?
    @State private var sourceImage: UIImage?
    @State private var fitMode: FitMode = .gridImport
    @State private var useDithering: Bool = false

    @State private var config = MosaicConfig()
    @State private var ownedCubes: Int?
    @State private var subjectAspect: Double = 1.0

    @State private var currentGrid: [[RubiksColor]] = []
    @State private var fullGridImage: UIImage?
    @State private var tiles: [TileSpec] = []
    @State private var gridVersion = 0

    @State private var exportURLs: [URL] = []
    @State private var showShareSheet = false
    @State private var isExporting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    inputCard
                    layoutCard

                    if let fullGridImage {
                        masterGridCard(fullGridImage)
                    }

                    if !tiles.isEmpty {
                        tilesCard
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Cube Mosaic")
            .onChange(of: selectedItem) { _, newItem in
                Task {
                    if let data = try? await newItem?.loadTransferable(type: Data.self),
                       let uiImg = UIImage(data: data) {
                        sourceImage = uiImg
                        subjectAspect = MosaicEngine.subjectAspect(of: uiImg)
                        regenerate()
                    }
                }
            }
            .onChange(of: fitMode) { _, _ in regenerate() }
            .onChange(of: useDithering) { _, _ in regenerate() }
            .onChange(of: config) { _, _ in regenerate() }
            .sheet(isPresented: $showShareSheet) {
                ShareSheet(items: exportURLs)
            }
        }
    }

    // MARK: Cards

    private var inputCard: some View {
        VStack(spacing: 12) {
            PhotosPicker(selection: $selectedItem, matching: .images) {
                Label(sourceImage == nil ? "Select Image" : "Change Image", systemImage: "photo.on.rectangle")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }

            Picker("Sizing Mode", selection: $fitMode) {
                ForEach(FitMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Enable Dithering (Best for Photos)", isOn: $useDithering)
                .font(.subheadline)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var layoutCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cubes & Layout")
                .font(.headline)

            NumberField(title: "Cube size (\(config.cubeSize)×\(config.cubeSize))", value: $config.cubeSize, range: 2...7)
            NumberField(title: "Cubes wide", value: $config.cubesWide, range: 1...100)
            NumberField(title: "Cubes tall", value: $config.cubesTall, range: 1...100)

            Divider()

            HStack {
                Text("Cubes I own")
                    .font(.subheadline)
                Spacer()
                TextField("optional", value: $ownedCubes, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
            }

            if let owned = ownedCubes, owned >= 1 {
                let layouts = MosaicEngine.suggestLayouts(totalCubes: owned, aspect: subjectAspect)
                Text(sourceImage == nil ? "Suggested layouts" : "Suggested layouts for this picture")
                    .font(.caption)
                    .foregroundColor(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(layouts.enumerated()), id: \.offset) { _, layout in
                            Button {
                                config.cubesWide = layout.w
                                config.cubesTall = layout.h
                            } label: {
                                VStack(spacing: 2) {
                                    Text("\(layout.w)×\(layout.h)")
                                        .font(.subheadline.bold())
                                    Text("uses \(layout.w * layout.h)")
                                        .font(.caption2)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }

            Divider()

            Text("Tile size (cubes per exported image)")
                .font(.subheadline)
            NumberField(title: "Tile cubes wide", value: $config.tileCubesWide, range: 1...100)
            NumberField(title: "Tile cubes tall", value: $config.tileCubesTall, range: 1...100)

            Text("\(config.gridCols)×\(config.gridRows) stickers · \(config.totalCubes) cubes · \(config.tileCount) tiles")
                .font(.footnote)
                .foregroundColor(.secondary)

            Button("Reset to 3×3 cubes, 10×10 layout") {
                config = MosaicConfig()
            }
            .font(.footnote)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private func masterGridCard(_ image: UIImage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Full \(config.gridCols)×\(config.gridRows) Master Grid")
                    .font(.headline)
                Spacer()
                Button {
                    exportAll()
                } label: {
                    if isExporting {
                        ProgressView()
                    } else {
                        Label("Export All \(tiles.count) Tiles", systemImage: "square.and.arrow.up")
                            .font(.subheadline.bold())
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExporting)
            }

            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .cornerRadius(8)
                .shadow(radius: 2)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var tilesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(tiles.count) Sub-Images (\(config.tileCols)×\(config.tileRows) each)")
                .font(.headline)

            LazyVStack(spacing: 12) {
                ForEach(tiles) { tile in
                    TileCardView(tile: tile, grid: currentGrid, cubeSize: config.cubeSize)
                }
            }
            .id(gridVersion)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    // MARK: Actions

    private func regenerate() {
        guard let sourceImage else { return }
        let cols = config.gridCols
        let rows = config.gridRows

        let grid = MosaicEngine.buildGrid(
            from: sourceImage,
            fitMode: fitMode,
            useDithering: useDithering,
            cols: cols,
            rows: rows
        )
        currentGrid = grid
        fullGridImage = MosaicEngine.renderGridImage(
            grid: grid,
            rowStart: 0,
            rowCount: rows,
            colStart: 0,
            colCount: cols,
            title: MosaicEngine.gridTitle(config),
            cubeSize: config.cubeSize,
            cellSize: MosaicEngine.fullCellSize(cols: cols, rows: rows)
        )
        tiles = MosaicEngine.makeTileSpecs(config: config)
        gridVersion += 1
    }

    private func exportAll() {
        guard !isExporting, !currentGrid.isEmpty else { return }
        isExporting = true
        let grid = currentGrid
        let cfg = config
        let specs = tiles

        Task {
            let urls = await Task.detached(priority: .userInitiated) {
                MosaicEngine.exportFiles(grid: grid, config: cfg, tiles: specs)
            }.value
            exportURLs = urls
            isExporting = false
            showShareSheet = true
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

@main
struct RubiksMosaicApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

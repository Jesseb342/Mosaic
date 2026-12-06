import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - 1. Cell colors
/// A cell color. Codes 0...5 are the six cube-color slots (white/background, green, blue, red,
/// yellow, orange). Codes 6...261 are the 256-color palette, used only by Closest Match mode.
struct RubiksColor: Equatable {
    let code: Int

    static let white  = RubiksColor(code: 0)   // slot 1 / background
    static let green  = RubiksColor(code: 1)
    static let blue   = RubiksColor(code: 2)
    static let red    = RubiksColor(code: 3)
    static let yellow = RubiksColor(code: 4)
    static let orange = RubiksColor(code: 5)

    static let allCases: [RubiksColor] = [.white, .green, .blue, .red, .yellow, .orange]

    init(code: Int) {
        self.code = code
    }

    init?(rawValue: Int) {
        guard rawValue >= 0 && rawValue <= 5 else { return nil }
        self.code = rawValue
    }

    var rawValue: Int { code }

    var name: String {
        if code >= 6 {
            return PaletteLibrary.xterm256[min(max(code - 6, 0), 255)].name
        }
        switch code {
        case 0:  return "White"
        case 1:  return "Green"
        case 2:  return "Blue"
        case 3:  return "Red"
        case 4:  return "Yellow"
        default: return "Orange"
        }
    }

    /// Name shown in the editor: the palette color's own name when a custom palette is on.
    var displayName: String {
        if code >= 6 { return name }
        if ActivePalette.useCustom {
            return ActivePalette.slots[min(code, ActivePalette.slots.count - 1)].name
        }
        return name
    }

    var rgb: (r: Double, g: Double, b: Double) {
        if code >= 6 {
            return PaletteLibrary.xtermRGB[min(max(code - 6, 0), 255)]
        }
        if ActivePalette.useCustom { return ActivePalette.rgb(for: self) }
        switch code {
        case 1:  return (0, 155, 72)
        case 2:  return (0, 70, 173)
        case 3:  return (183, 18, 52)
        case 4:  return (255, 213, 0)
        case 5:  return (255, 115, 0)
        default: return (255, 255, 255)
        }
    }

    var uiColor: UIColor {
        let c = rgb
        return UIColor(red: c.r / 255.0, green: c.g / 255.0, blue: c.b / 255.0, alpha: 1.0)
    }
}

enum ColorSelectionMode: String, CaseIterable, Identifiable {
    case palette      = "Default"
    case closestMatch = "Closest Match"
    var id: String { rawValue }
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
        if ActivePalette.closestMatch { return ActivePalette.closestOf256(r: r, g: g, b: b) }
        if ActivePalette.useCustom { return ActivePalette.nearest(r: r, g: g, b: b) }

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

                if useDithering && !(ActivePalette.closestMatch && chosen == .white) {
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

        if !useDithering && !ActivePalette.closestMatch {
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

    /// Layout constants shared by rendering and long-press hit-testing.
    static let renderMargin: CGFloat = 34
    static let renderHeaderH: CGFloat = 48
    static let tileCellSize: CGFloat = 40

    /// Maps a touch point on a displayed tile image to a (row, col) in the full grid.
    static func tileCell(at point: CGPoint, viewSize: CGSize, spec: TileSpec) -> (row: Int, col: Int)? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let canvasW = renderMargin * 2 + CGFloat(spec.colCount) * tileCellSize
        let canvasH = renderHeaderH + renderMargin + CGFloat(spec.rowCount) * tileCellSize + renderMargin

        let x = point.x * (canvasW / viewSize.width) - renderMargin
        let y = point.y * (canvasH / viewSize.height) - (renderHeaderH + renderMargin)
        guard x >= 0, y >= 0 else { return nil }

        let c = Int(x / tileCellSize)
        let r = Int(y / tileCellSize)
        guard c < spec.colCount, r < spec.rowCount else { return nil }
        return (spec.rowStart + r, spec.colStart + c)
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
        let margin = renderMargin
        let headerH = renderHeaderH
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
            cellSize: tileCellSize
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

/// Transparent overlay that reports where a long press happened.
struct LongPressLocationView: UIViewRepresentable {
    var onLongPress: (CGPoint, CGSize) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let recognizer = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handle(_:))
        )
        recognizer.minimumPressDuration = 0.45
        recognizer.allowableMovement = 12
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onLongPress = onLongPress
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onLongPress: onLongPress)
    }

    final class Coordinator: NSObject {
        var onLongPress: (CGPoint, CGSize) -> Void

        init(onLongPress: @escaping (CGPoint, CGSize) -> Void) {
            self.onLongPress = onLongPress
        }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let view = recognizer.view else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onLongPress(recognizer.location(in: view), view.bounds.size)
        }
    }
}

/// One tile preview. The image is drawn only when the card scrolls into view,
/// and redrawn whenever `version` changes (new grid or an edit).
struct TileCardView: View {
    let tile: TileSpec
    let grid: [[RubiksColor]]
    let cubeSize: Int
    let version: Int
    let onLongPress: (Int, Int) -> Void
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay(
                        LongPressLocationView { point, size in
                            if let cell = MosaicEngine.tileCell(at: point, viewSize: size, spec: tile) {
                                onLongPress(cell.row, cell.col)
                            }
                        }
                    )
                    .cornerRadius(8)
                    .shadow(radius: 1)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task(id: version) {
            image = MosaicEngine.renderTile(grid: grid, spec: tile, cubeSize: cubeSize)
        }
    }
}

/// The cell the user long-pressed.
struct PixelTarget: Identifiable {
    let id = UUID()
    let row: Int
    let col: Int
    let current: RubiksColor
    let sameColorCount: Int
}

/// Dialog for replacing one pixel, or every pixel of its color, with a palette color.
struct PixelEditSheet: View {
    let target: PixelTarget
    let onApply: (RubiksColor, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var replaceAll = false
    @State private var showAllColors = false

    private func swatch(_ color: RubiksColor) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(uiColor: color.uiColor))
            .frame(width: 32, height: 32)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
            )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        swatch(target.current)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Row \(target.row + 1), Column \(target.col + 1)")
                                .font(.headline)
                            Text("Currently \(target.current.displayName)")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }

                    Picker("Apply to", selection: $replaceAll) {
                        Text("This pixel").tag(false)
                        Text("All \(target.sameColorCount) of this color").tag(true)
                    }
                    .pickerStyle(.segmented)

                    Text("Replace with")
                        .font(.subheadline)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(0..<6, id: \.self) { i in
                            let color = RubiksColor(code: i)
                            Button {
                                onApply(color, replaceAll)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    swatch(color)
                                    Text(i == 0 ? "\(color.displayName) (background)" : color.displayName)
                                        .font(.footnote)
                                        .foregroundColor(.primary)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    if color == target.current {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding(10)
                                .background(Color(.secondarySystemBackground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                            .disabled(color == target.current)
                            .opacity(color == target.current ? 0.5 : 1.0)
                        }
                    }

                    Button {
                        showAllColors = true
                    } label: {
                        Label("Choose from all 256 colors", systemImage: "paintpalette")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
            }
            .navigationTitle("Change Color")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(isPresented: $showAllColors) {
                PaletteColorPicker(slotTitle: "Replace With") { picked in
                    onApply(RubiksColor(code: 6 + max(0, picked.index)), replaceAll)
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 4. App model (shared state + page flow)

enum FlowMode {
    case draw
    case importImage
}

enum Page: Hashable {
    case splash, mode, palette, size, draw, picture, method, fit, tiles, export
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    init(rgb: (r: Double, g: Double, b: Double)) {
        self.init(red: rgb.r / 255.0, green: rgb.g / 255.0, blue: rgb.b / 255.0)
    }
}

extension MosaicEngine {
    /// Zips a folder using the system's file coordinator (no third-party code needed).
    static func makeZip(from folder: URL, name: String) -> URL? {
        var result: URL?
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: folder, options: [.forUploading], error: &coordError) { zipURL in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: zipURL, to: dest)
                result = dest
            } catch {
                result = nil
            }
        }
        return result
    }
}

final class AppModel: ObservableObject {
    @Published var mode: FlowMode?
    @Published var pageIndex = 0

    // Settings chosen along the way
    @Published var config = MosaicConfig()
    @Published var ownedCubes: Int?
    @Published var subjectAspect: Double = 1.0
    @Published var sourceImage: UIImage?
    @Published var fitMode: FitMode = .gridImport
    @Published var useDithering = false
    @Published var colorMode: ColorSelectionMode = .palette
    @Published var useCustomPalette = false
    @Published var slots: [PaletteColor] = PaletteLibrary.standardSix

    // The mosaic itself
    @Published var grid: [[RubiksColor]] = []
    @Published var tiles: [TileSpec] = []
    @Published var gridVersion = 0
    @Published var fullGridImage: UIImage?
    @Published var editUndo: [[[RubiksColor]]] = []
    @Published var drawUndo: [[[RubiksColor]]] = []
    @Published var drawRedo: [[[RubiksColor]]] = []

    var flow: [Page] {
        switch mode {
        case .draw?:
            return [.splash, .mode, .palette, .size, .draw, .tiles, .export]
        case .importImage?:
            return [.splash, .mode, .picture, .size, .palette, .method, .fit, .tiles, .export]
        case nil:
            return [.splash, .mode]
        }
    }

    var page: Page {
        let f = flow
        return f[min(pageIndex, f.count - 1)]
    }

    var isLast: Bool { pageIndex >= flow.count - 1 }

    var stepLabel: String {
        mode == nil ? "Step 1" : "Step \(pageIndex) of \(flow.count - 1)"
    }

    // MARK: Navigation

    func next() {
        let f = flow
        guard pageIndex < f.count - 1 else { return }
        let target = f[pageIndex + 1]
        syncPalette()
        switch target {
        case .draw: ensureDrawGrid()
        case .tiles: buildTiles()
        default: break
        }
        pageIndex += 1
    }

    func back() {
        guard pageIndex > 0 else { return }
        pageIndex -= 1
        syncPalette()
    }

    func goHome() {
        mode = nil
        pageIndex = 0
        config = MosaicConfig()
        ownedCubes = nil
        subjectAspect = 1.0
        sourceImage = nil
        fitMode = .gridImport
        useDithering = false
        colorMode = .palette
        useCustomPalette = false
        slots = PaletteLibrary.standardSix
        grid = []
        tiles = []
        fullGridImage = nil
        editUndo = []
        drawUndo = []
        drawRedo = []
        syncPalette()
    }

    func selectMode(_ newMode: FlowMode) {
        guard mode != newMode else { return }
        mode = newMode
        grid = []
        tiles = []
        fullGridImage = nil
        editUndo = []
        drawUndo = []
        drawRedo = []
        syncPalette()
    }

    /// Pushes the user's palette choices into the engine's global settings.
    func syncPalette() {
        ActivePalette.slots = slots
        ActivePalette.useCustom = (mode == .draw) || useCustomPalette
        ActivePalette.closestMatch = (mode == .importImage) && colorMode == .closestMatch
    }

    // MARK: Building the grid

    func blankGrid(rows: Int, cols: Int) -> [[RubiksColor]] {
        Array(repeating: Array(repeating: RubiksColor.white, count: cols), count: rows)
    }

    /// Makes a blank canvas for the chosen size, keeping any existing drawing that still fits.
    func ensureDrawGrid() {
        let rows = config.gridRows
        let cols = config.gridCols
        if grid.count == rows, grid.first?.count == cols { return }

        var fresh = blankGrid(rows: rows, cols: cols)
        for r in 0..<min(rows, grid.count) {
            for c in 0..<min(cols, grid[r].count) {
                fresh[r][c] = grid[r][c]
            }
        }
        grid = fresh
        drawUndo = []
        drawRedo = []
    }

    func buildTiles() {
        if mode == .importImage, let image = sourceImage {
            grid = MosaicEngine.buildGrid(
                from: image,
                fitMode: fitMode,
                useDithering: useDithering,
                cols: config.gridCols,
                rows: config.gridRows
            )
        } else {
            ensureDrawGrid()
        }
        editUndo = []
        tiles = MosaicEngine.makeTileSpecs(config: config)
        refreshImages()
    }

    func refreshImages() {
        let cols = config.gridCols
        let rows = config.gridRows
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
        gridVersion += 1
    }

    // MARK: Fine-tuning edits (sub-image screen)

    func sameColorCount(of color: RubiksColor) -> Int {
        grid.reduce(0) { total, line in
            total + line.filter { $0 == color }.count
        }
    }

    func applyEdit(target: PixelTarget, newColor: RubiksColor, replaceAll: Bool) {
        guard target.row < grid.count, target.col < grid[target.row].count else { return }
        let old = grid[target.row][target.col]
        guard old != newColor else { return }

        editUndo.append(grid)
        if editUndo.count > 20 { editUndo.removeFirst() }

        var updated = grid
        if replaceAll {
            for r in updated.indices {
                for c in updated[r].indices where updated[r][c] == old {
                    updated[r][c] = newColor
                }
            }
        } else {
            updated[target.row][target.col] = newColor
        }
        grid = updated
        refreshImages()
    }

    func undoEdit() {
        guard let previous = editUndo.popLast() else { return }
        grid = previous
        refreshImages()
    }
}

// MARK: - 5. Shared page pieces

/// App logo drawn in code (black tile with a glossy M made of cube-colored tiles).
struct AppLogoView: View {
    var size: CGFloat = 180

    private static let tiles: [(x: CGFloat, y: CGFloat, hex: UInt32)] = [
        (0, 104, 0xB71234), (0, 78, 0xFF7300), (0, 52, 0xFFD500), (0, 26, 0x009B48), (0, 0, 0x0046AD),
        (26, 26, 0xFFFFFF), (52, 52, 0xB71234), (78, 26, 0xFF7300),
        (104, 0, 0xFFD500), (104, 26, 0x009B48), (104, 52, 0x0046AD), (104, 78, 0xFFFFFF), (104, 104, 0xB71234)
    ]

    var body: some View {
        Canvas { ctx, canvasSize in
            let s = canvasSize.width / 150

            func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: r * s)
            }

            ctx.fill(rr(0, 0, 150, 150, 34), with: .color(.black))

            for t in Self.tiles {
                let white = t.hex == 0xFFFFFF
                let x = 11 + t.x
                let y = 11 + t.y
                ctx.fill(rr(x, y, 24, 24, 3), with: .color(Color(hex: t.hex)))
                ctx.fill(rr(x + 2, y + 16, 20, 6, 2), with: .color(Color.black.opacity(0.16)))
                ctx.fill(rr(x + 2, y + 2, 20, 10, 2),
                         with: .color(white ? Color.black.opacity(0.05) : Color.white.opacity(0.30)))
                ctx.fill(rr(x + 4, y + 4, 7, 2, 1),
                         with: .color(Color.white.opacity(white ? 0.9 : 0.7)))
            }

            ctx.drawLayer { layer in
                layer.clip(to: rr(0, 0, 150, 150, 34))

                var wide = Path()
                wide.move(to: CGPoint(x: 0, y: 0))
                wide.addLine(to: CGPoint(x: 104 * s, y: 0))
                wide.addLine(to: CGPoint(x: 0, y: 104 * s))
                wide.closeSubpath()
                layer.fill(wide, with: .color(Color.white.opacity(0.13)))

                var thin = Path()
                thin.move(to: CGPoint(x: 116 * s, y: 0))
                thin.addLine(to: CGPoint(x: 132 * s, y: 0))
                thin.addLine(to: CGPoint(x: 0, y: 132 * s))
                thin.addLine(to: CGPoint(x: 0, y: 116 * s))
                thin.closeSubpath()
                layer.fill(thin, with: .color(Color.white.opacity(0.08)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Mosaic Maker logo")
    }
}

/// Big tappable choice card used on the mode, method and display-mode pages.
struct OptionCard: View {
    let icon: String
    let title: String
    let text: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title)
                    .frame(width: 44)
                    .foregroundColor(selected ? .accentColor : .primary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(text)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(selected ? .accentColor : .secondary)
            }
            .padding()
            .background(Color(.secondarySystemBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2.5)
            )
            .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }
}

/// Every page sits in this frame: step label + title on top, Back / Home / Next along the bottom.
struct PageScaffold<Content: View>: View {
    @EnvironmentObject var model: AppModel

    let title: String
    let subtitle: String?
    let nextEnabled: Bool
    let nextTitle: String
    let compactHeader: Bool
    let content: Content

    @State private var confirmHome = false

    init(
        title: String,
        subtitle: String? = nil,
        nextEnabled: Bool = true,
        nextTitle: String = "Next",
        compactHeader: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.nextEnabled = nextEnabled
        self.nextTitle = nextTitle
        self.compactHeader = compactHeader
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.stepLabel)
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Text(title)
                    .font(compactHeader ? .headline : .title2.bold())
                if let subtitle, !compactHeader {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 12)
            .padding(.bottom, 8)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            bottomBar
        }
        .background(Color(.systemBackground))
        .alert("Return to home?", isPresented: $confirmHome) {
            Button("Cancel", role: .cancel) {}
            Button("Return Home", role: .destructive) { model.goHome() }
        } message: {
            Text("Anything you haven't exported will be cleared.")
        }
    }

    private var bottomBar: some View {
        HStack {
            Button {
                model.back()
            } label: {
                Label("Back", systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                if model.pageIndex <= 1 {
                    model.goHome()
                } else {
                    confirmHome = true
                }
            } label: {
                Label("Home", systemImage: "house")
            }
            .buttonStyle(.bordered)

            Group {
                if model.isLast {
                    Color.clear.frame(width: 1, height: 1)
                } else {
                    Button {
                        model.next()
                    } label: {
                        HStack(spacing: 4) {
                            Text(nextTitle)
                            Image(systemName: "chevron.right")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!nextEnabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .controlSize(.large)
        .padding(.horizontal)
        .padding(.vertical, 10)
    }
}

// MARK: - 6. Pages

struct RootView: View {
    @StateObject private var model = AppModel()

    var body: some View {
        Group {
            switch model.page {
            case .splash:  SplashPage()
            case .mode:    ModePage()
            case .palette: PalettePage()
            case .size:    SizePage()
            case .draw:    DrawPage()
            case .picture: PicturePage()
            case .method:  MethodPage()
            case .fit:     FitPage()
            case .tiles:   TilesPage()
            case .export:  ExportPage()
            }
        }
        .environmentObject(model)
    }
}

// MARK: Splash

struct SplashPage: View {
    @EnvironmentObject var model: AppModel

    private func feature(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 28)
                .foregroundColor(.accentColor)
            Text(text)
                .font(.subheadline)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 18) {
                    AppLogoView(size: 190)
                        .shadow(color: .black.opacity(0.25), radius: 10, y: 6)
                        .padding(.top, 36)

                    Text("Mosaic Maker")
                        .font(.system(size: 38, weight: .heavy, design: .rounded))

                    Text("Turn pictures and pixel art into Rubik's cube mosaics.")
                        .font(.title3)
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 12) {
                        feature("photo.on.rectangle", "Import a picture, or draw your own design from scratch.")
                        feature("paintpalette", "Pick your cube colors from a full 256-color range.")
                        feature("square.grid.3x3", "Choose the cube size and how many cubes wide and tall.")
                        feature("slider.horizontal.3", "Fine-tune any sticker, then export a tile-by-tile build guide as a ZIP.")
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(14)
                    .padding(.horizontal)
                }
                .padding(.bottom, 16)
            }

            Button {
                model.next()
            } label: {
                Text("Get Started")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding()
        }
        .background(Color(.systemBackground))
    }
}

// MARK: Mode

struct ModePage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PageScaffold(title: "What would you like to do?", nextEnabled: model.mode != nil) {
            VStack(spacing: 16) {
                OptionCard(
                    icon: "photo.on.rectangle",
                    title: "Import a Picture",
                    text: "Convert a photo or pixel-art pattern into a cube mosaic.",
                    selected: model.mode == .importImage
                ) { model.selectMode(.importImage) }

                OptionCard(
                    icon: "pencil.and.outline",
                    title: "Free Draw",
                    text: "Draw your own design on a blank canvas, one sticker at a time.",
                    selected: model.mode == .draw
                ) { model.selectMode(.draw) }

                Spacer()
            }
            .padding()
        }
    }
}

// MARK: Palette

struct PalettePage: View {
    @EnvironmentObject var model: AppModel
    @State private var editingSlot: Int?

    private var isDraw: Bool { model.mode == .draw }
    private var showSlots: Bool { isDraw || model.useCustomPalette }

    var body: some View {
        PageScaffold(
            title: isDraw ? "Choose Your Colors" : "Choose Your Palette",
            subtitle: isDraw
                ? "Pick six colors from the full 256-color range. Color 1 is the background."
                : "Use the standard cube colors, or pick your own six. Color 1 is the background."
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !isDraw {
                        Toggle("Custom palette", isOn: $model.useCustomPalette)
                            .font(.headline)

                        if !model.useCustomPalette {
                            Text("Using the six standard cube colors.")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            HStack(spacing: 10) {
                                ForEach(0..<6, id: \.self) { i in
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(PaletteLibrary.standardSix[i].color)
                                        .frame(height: 44)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
                                        )
                                }
                            }
                        }
                    }

                    if showSlots {
                        ForEach(0..<6, id: \.self) { i in
                            Button {
                                editingSlot = i
                            } label: {
                                HStack(spacing: 12) {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(model.slots[i].color)
                                        .frame(width: 40, height: 40)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
                                        )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Color \(i + 1)\(i == 0 ? " (background)" : "")")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        Text("\(model.slots[i].name)  ·  #\(model.slots[i].hex)")
                                            .foregroundColor(.primary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.up.chevron.down")
                                        .foregroundColor(.secondary)
                                }
                                .padding(10)
                                .background(Color(.secondarySystemBackground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        }

                        Button("Reset to standard cube colors") {
                            model.slots = PaletteLibrary.standardSix
                            model.syncPalette()
                        }
                        .font(.footnote)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
        .onChange(of: model.useCustomPalette) { _, _ in model.syncPalette() }
        .sheet(isPresented: Binding(
            get: { editingSlot != nil },
            set: { if !$0 { editingSlot = nil } }
        )) {
            let i = editingSlot ?? 0
            PaletteColorPicker(slotTitle: "Color \(i + 1)") { picked in
                model.slots[i] = picked
                model.syncPalette()
            }
        }
    }
}

// MARK: Size

struct SizePage: View {
    @EnvironmentObject var model: AppModel

    private var isDraw: Bool { model.mode == .draw }

    var body: some View {
        PageScaffold(
            title: isDraw ? "Canvas Size" : "Grid Size",
            subtitle: "Pick the cube size and how many cubes wide and tall. 3×3 cubes in a 10×10 layout makes a 30×30 grid."
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    NumberField(
                        title: "Cube size (\(model.config.cubeSize)×\(model.config.cubeSize))",
                        value: $model.config.cubeSize,
                        range: 2...7
                    )
                    NumberField(title: "Cubes wide", value: $model.config.cubesWide, range: 1...100)
                    NumberField(title: "Cubes tall", value: $model.config.cubesTall, range: 1...100)

                    if !isDraw {
                        Divider()

                        HStack {
                            Text("Cubes I own")
                                .font(.subheadline)
                            Spacer()
                            TextField("optional", value: $model.ownedCubes, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 110)
                        }

                        if let owned = model.ownedCubes, owned >= 1 {
                            let layouts = MosaicEngine.suggestLayouts(totalCubes: owned, aspect: model.subjectAspect)
                            Text("Suggested layouts for this picture")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(Array(layouts.enumerated()), id: \.offset) { _, layout in
                                        Button {
                                            model.config.cubesWide = layout.w
                                            model.config.cubesTall = layout.h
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
                    }

                    Divider()

                    Text("Tile size (cubes per exported image)")
                        .font(.subheadline)
                    NumberField(title: "Tile cubes wide", value: $model.config.tileCubesWide, range: 1...100)
                    NumberField(title: "Tile cubes tall", value: $model.config.tileCubesTall, range: 1...100)

                    Text("\(model.config.gridCols)×\(model.config.gridRows) stickers · \(model.config.totalCubes) cubes · \(model.config.tileCount) tiles")
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    Button("Reset to 3×3 cubes, 10×10 layout") {
                        model.config = MosaicConfig()
                    }
                    .font(.footnote)
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

// MARK: Picture (import)

struct PicturePage: View {
    @EnvironmentObject var model: AppModel
    @State private var item: PhotosPickerItem?

    var body: some View {
        PageScaffold(
            title: "Select Your Picture",
            subtitle: "Pick a photo or a pixel-art pattern from your library.",
            nextEnabled: model.sourceImage != nil
        ) {
            VStack(spacing: 16) {
                if let image = model.sourceImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .cornerRadius(12)
                        .shadow(radius: 2)
                        .frame(maxHeight: .infinity)
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(.secondarySystemBackground))
                        .overlay(
                            VStack(spacing: 8) {
                                Image(systemName: "photo")
                                    .font(.system(size: 44))
                                Text("No picture selected")
                                    .font(.subheadline)
                            }
                            .foregroundColor(.secondary)
                        )
                        .frame(maxHeight: .infinity)
                }

                PhotosPicker(selection: $item, matching: .images) {
                    Label(model.sourceImage == nil ? "Select Image" : "Change Image", systemImage: "photo.on.rectangle")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .onChange(of: item) { _, newItem in
            Task {
                if let data = try? await newItem?.loadTransferable(type: Data.self),
                   let uiImg = UIImage(data: data) {
                    model.sourceImage = uiImg
                    model.subjectAspect = MosaicEngine.subjectAspect(of: uiImg)
                }
            }
        }
    }
}

// MARK: Color method (import)

struct MethodPage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PageScaffold(
            title: "Color Method",
            subtitle: "How should the picture's colors become cube colors?"
        ) {
            VStack(spacing: 14) {
                OptionCard(
                    icon: "paintpalette",
                    title: "From Palette",
                    text: "Matches every pixel to the closest of your six palette colors. Best when you're building with real cubes.",
                    selected: model.colorMode == .palette
                ) { model.colorMode = .palette }

                OptionCard(
                    icon: "wand.and.stars",
                    title: "Closest Match",
                    text: "Matches pixels against all 256 colors, so the mosaic can use more than six. Only color 1 (the background) from your palette is used.",
                    selected: model.colorMode == .closestMatch
                ) { model.colorMode = .closestMatch }

                Spacer()
            }
            .padding()
        }
        .onChange(of: model.colorMode) { _, _ in model.syncPalette() }
    }
}

// MARK: Display method (import)

struct FitPage: View {
    @EnvironmentObject var model: AppModel

    private func details(_ mode: FitMode) -> (icon: String, text: String) {
        switch mode {
        case .gridImport:
            return ("square.grid.3x3",
                    "Reads each square straight from a screenshot of a pixel-art pattern with grid lines. Falls back to Fit + Pad if no grid is found.")
        case .fitHeightPadWhite:
            return ("arrow.up.left.and.arrow.down.right",
                    "Crops to the subject and scales it to fit the grid, padding the rest with the background color.")
        case .centerCropSquare:
            return ("crop",
                    "Fills the whole grid with the center of the picture. Best for photos.")
        }
    }

    var body: some View {
        PageScaffold(
            title: "Display Method",
            subtitle: "How should the picture be placed on the grid?"
        ) {
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(FitMode.allCases) { mode in
                        let d = details(mode)
                        OptionCard(
                            icon: d.icon,
                            title: mode.rawValue,
                            text: d.text,
                            selected: model.fitMode == mode
                        ) { model.fitMode = mode }
                    }

                    Toggle("Dithering (best for photos)", isOn: $model.useDithering)
                        .font(.subheadline)
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(14)
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
    }
}

// MARK: Draw

enum DrawTool {
    case pen, eraser, select, bucket
}

struct CellRect: Equatable {
    var minR: Int
    var maxR: Int
    var minC: Int
    var maxC: Int
}

struct DrawPage: View {
    @EnvironmentObject var model: AppModel

    @State private var tool: DrawTool = .pen
    @State private var brushSize = 1
    @State private var selection: CellRect?
    @State private var selectedSlot = 1
    @State private var dragging = false
    @State private var lastCell: (Int, Int)?
    @State private var selAnchor: (Int, Int)?
    @State private var showSwap = false

    private var rows: Int { model.grid.count }
    private var cols: Int { model.grid.first?.count ?? 0 }

    var body: some View {
        PageScaffold(title: "Draw Your Mosaic", compactHeader: true) {
            VStack(spacing: 8) {
                canvasArea

                if let s = selection {
                    selectionBar(s)
                }

                actionRow
                toolBar
                hotBar
            }
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
        .onChange(of: tool) { _, newTool in
            if newTool != .select { selection = nil }
        }
        .sheet(isPresented: $showSwap) {
            PaletteColorPicker(slotTitle: "Replace Color \(selectedSlot + 1)") { picked in
                model.slots[selectedSlot] = picked
                model.syncPalette()
            }
        }
    }

    // MARK: Canvas

    private var canvasArea: some View {
        GeometryReader { geo in
            if rows > 0 && cols > 0 {
                let cell = max(1, min(geo.size.width / CGFloat(cols), geo.size.height / CGFloat(rows)))
                let w = cell * CGFloat(cols)
                let h = cell * CGFloat(rows)

                Canvas { ctx, _ in
                    let bg = Color(rgb: RubiksColor.white.rgb)
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .color(bg))

                    let g = model.grid
                    for r in 0..<g.count {
                        let row = g[r]
                        for c in 0..<row.count where row[c].code != 0 {
                            let rect = CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)
                            ctx.fill(Path(rect), with: .color(Color(rgb: row[c].rgb)))
                        }
                    }

                    // Grid lines (every cube edge is heavier so the cube layout is visible)
                    if cell >= 4 {
                        let cube = model.config.cubeSize
                        var thin = Path()
                        var thick = Path()
                        for c in 0...cols {
                            let x = CGFloat(c) * cell
                            if c % cube == 0 {
                                thick.move(to: CGPoint(x: x, y: 0)); thick.addLine(to: CGPoint(x: x, y: h))
                            } else {
                                thin.move(to: CGPoint(x: x, y: 0)); thin.addLine(to: CGPoint(x: x, y: h))
                            }
                        }
                        for r in 0...rows {
                            let y = CGFloat(r) * cell
                            if r % cube == 0 {
                                thick.move(to: CGPoint(x: 0, y: y)); thick.addLine(to: CGPoint(x: w, y: y))
                            } else {
                                thin.move(to: CGPoint(x: 0, y: y)); thin.addLine(to: CGPoint(x: w, y: y))
                            }
                        }
                        ctx.stroke(thin, with: .color(.gray.opacity(0.35)), lineWidth: 0.5)
                        ctx.stroke(thick, with: .color(.gray.opacity(0.85)), lineWidth: 1)
                    }

                    if let s = selection {
                        let rect = CGRect(
                            x: CGFloat(s.minC) * cell,
                            y: CGFloat(s.minR) * cell,
                            width: CGFloat(s.maxC - s.minC + 1) * cell,
                            height: CGFloat(s.maxR - s.minR + 1) * cell
                        )
                        ctx.fill(Path(rect), with: .color(.accentColor.opacity(0.18)))
                        ctx.stroke(
                            Path(rect),
                            with: .color(.accentColor),
                            style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                        )
                    }

                    ctx.stroke(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .color(.black), lineWidth: 1.5)
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleDrag(value.location, cell: cell)
                        }
                        .onEnded { _ in
                            dragging = false
                            lastCell = nil
                            selAnchor = nil
                        }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: Controls

    private var actionRow: some View {
        HStack(spacing: 12) {
            Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(model.drawUndo.isEmpty)
            Button { redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(model.drawRedo.isEmpty)
            Spacer()
            Button(role: .destructive) { clearAll() } label: { Label("Clear", systemImage: "trash") }
        }
        .font(.subheadline)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var toolBar: some View {
        HStack(spacing: 4) {
            sizeButton(1, label: "1×1")
            sizeButton(2, label: "2×2")
            sizeButton(3, label: "3×3")

            toolButton("Erase", selected: tool == .eraser, action: { tool = .eraser }) {
                Image(systemName: "eraser")
            }
            toolButton("Select", selected: tool == .select, action: { tool = .select }) {
                Image(systemName: "rectangle.dashed")
            }
            toolButton("Bucket", selected: tool == .bucket, action: { tool = .bucket }) {
                Image(systemName: "drop.fill")
            }
        }
    }

    private func sizeButton(_ n: Int, label: String) -> some View {
        let active = tool == .pen && brushSize == n
        return toolButton(label, selected: active, action: {
            brushSize = n
            tool = .pen
        }) {
            RoundedRectangle(cornerRadius: 1)
                .frame(width: CGFloat(n) * 6, height: CGFloat(n) * 6)
        }
    }

    private func toolButton<Icon: View>(
        _ title: String,
        selected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                icon()
                    .frame(width: 26, height: 26)
                Text(title)
                    .font(.caption2)
            }
            .foregroundColor(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    private func selectionBar(_ s: CellRect) -> some View {
        HStack(spacing: 8) {
            Text("R\(s.minR + 1)–\(s.maxR + 1) · C\(s.minC + 1)–\(s.maxC + 1)")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Button("Fill") { fillSelection(RubiksColor(code: selectedSlot)) }
                .buttonStyle(.borderedProminent)
            Button("Clear") { fillSelection(RubiksColor.white) }
                .buttonStyle(.bordered)
            Button("Done") { selection = nil }
                .buttonStyle(.bordered)
        }
        .font(.subheadline)
        .controlSize(.small)
    }

    private var hotBar: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { i in
                    Button {
                        selectedSlot = i
                    } label: {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(model.slots[i].color)
                            .frame(height: 40)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.secondary.opacity(0.5), lineWidth: 1)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.accentColor, lineWidth: selectedSlot == i ? 3 : 0)
                                    .padding(-3)
                            )
                            .overlay(alignment: .bottomTrailing) {
                                if i == 0 {
                                    Text("BG")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 3)
                                        .background(Capsule().fill(Color(.systemBackground).opacity(0.85)))
                                        .foregroundColor(.primary)
                                        .padding(2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showSwap = true
                } label: {
                    Image(systemName: "paintpalette")
                        .font(.title3)
                        .frame(width: 40, height: 40)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(8)
                }
            }

            Text("Color \(selectedSlot + 1): \(model.slots[selectedSlot].name) · #\(model.slots[selectedSlot].hex)")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    // MARK: Drawing logic

    private func handleDrag(_ p: CGPoint, cell: CGFloat) {
        var r = Int(floor(p.y / cell))
        var c = Int(floor(p.x / cell))

        if !dragging {
            dragging = true
            beginDrag(r, c)
            return
        }

        switch tool {
        case .pen, .eraser:
            r = min(max(r, -3), rows + 3)
            c = min(max(c, -3), cols + 3)
            if let last = lastCell, last.0 != r || last.1 != c {
                applyStroke(from: last, to: (r, c))
                lastCell = (r, c)
            }
        case .select:
            updateSelection(r, c)
        case .bucket:
            break
        }
    }

    private func beginDrag(_ r: Int, _ c: Int) {
        switch tool {
        case .pen, .eraser:
            pushUndo()
            lastCell = (r, c)
            applyStroke(from: (r, c), to: (r, c))
        case .select:
            selAnchor = (min(max(r, 0), rows - 1), min(max(c, 0), cols - 1))
            updateSelection(r, c)
        case .bucket:
            floodFill(r, c)
        }
    }

    private func updateSelection(_ r: Int, _ c: Int) {
        guard let a = selAnchor else { return }
        let rr = min(max(r, 0), rows - 1)
        let cc = min(max(c, 0), cols - 1)
        selection = CellRect(
            minR: min(a.0, rr), maxR: max(a.0, rr),
            minC: min(a.1, cc), maxC: max(a.1, cc)
        )
    }

    private func applyStroke(from a: (Int, Int), to b: (Int, Int)) {
        let value = tool == .eraser ? RubiksColor.white : RubiksColor(code: selectedSlot)
        let n = brushSize
        let off = (n - 1) / 2
        var copy = model.grid

        for (r, c) in Self.line(from: a, to: b) {
            for dr in 0..<n {
                for dc in 0..<n {
                    let rr = r - off + dr
                    let cc = c - off + dc
                    if rr >= 0 && rr < rows && cc >= 0 && cc < cols {
                        copy[rr][cc] = value
                    }
                }
            }
        }
        model.grid = copy
    }

    private func floodFill(_ r: Int, _ c: Int) {
        guard r >= 0, r < rows, c >= 0, c < cols else { return }
        let target = model.grid[r][c]
        let value = RubiksColor(code: selectedSlot)
        guard target != value else { return }

        pushUndo()
        var copy = model.grid
        var stack = [(r, c)]
        while let (cr, cc) = stack.popLast() {
            guard cr >= 0, cr < rows, cc >= 0, cc < cols else { continue }
            guard copy[cr][cc] == target else { continue }
            copy[cr][cc] = value
            stack.append((cr + 1, cc))
            stack.append((cr - 1, cc))
            stack.append((cr, cc + 1))
            stack.append((cr, cc - 1))
        }
        model.grid = copy
    }

    private func fillSelection(_ value: RubiksColor) {
        guard let s = selection else { return }
        pushUndo()
        var copy = model.grid
        for r in s.minR...s.maxR {
            for c in s.minC...s.maxC {
                copy[r][c] = value
            }
        }
        model.grid = copy
    }

    private static func line(from a: (Int, Int), to b: (Int, Int)) -> [(Int, Int)] {
        var r0 = a.0
        var c0 = a.1
        let r1 = b.0
        let c1 = b.1
        let dr = abs(r1 - r0)
        let dc = abs(c1 - c0)
        let sr = r0 < r1 ? 1 : -1
        let sc = c0 < c1 ? 1 : -1
        var err = dc - dr
        var out: [(Int, Int)] = []

        while true {
            out.append((r0, c0))
            if r0 == r1 && c0 == c1 { break }
            let e2 = 2 * err
            if e2 > -dr {
                err -= dr
                c0 += sc
            }
            if e2 < dc {
                err += dc
                r0 += sr
            }
        }
        return out
    }

    private func pushUndo() {
        model.drawUndo.append(model.grid)
        if model.drawUndo.count > 60 { model.drawUndo.removeFirst() }
        model.drawRedo.removeAll()
    }

    private func undo() {
        guard let prev = model.drawUndo.popLast() else { return }
        model.drawRedo.append(model.grid)
        model.grid = prev
        selection = nil
    }

    private func redo() {
        guard let next = model.drawRedo.popLast() else { return }
        model.drawUndo.append(model.grid)
        model.grid = next
        selection = nil
    }

    private func clearAll() {
        pushUndo()
        model.grid = model.blankGrid(rows: rows, cols: cols)
        selection = nil
    }
}

// MARK: Sub-images with fine-tuning

struct TilesPage: View {
    @EnvironmentObject var model: AppModel
    @State private var editTarget: PixelTarget?

    var body: some View {
        PageScaffold(
            title: "Fine-Tune Your Mosaic",
            subtitle: "Long-press any cell to change its color."
        ) {
            ScrollView {
                VStack(spacing: 16) {
                    if let image = model.fullGridImage {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Full \(model.config.gridCols)×\(model.config.gridRows) Grid")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    model.undoEdit()
                                } label: {
                                    Label("Undo", systemImage: "arrow.uturn.backward")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(model.editUndo.isEmpty)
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

                    if !model.tiles.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("\(model.tiles.count) Sub-Images (\(model.config.tileCols)×\(model.config.tileRows) each)")
                                .font(.headline)

                            LazyVStack(spacing: 12) {
                                ForEach(model.tiles) { tile in
                                    TileCardView(
                                        tile: tile,
                                        grid: model.grid,
                                        cubeSize: model.config.cubeSize,
                                        version: model.gridVersion
                                    ) { row, col in
                                        beginEdit(row: row, col: col)
                                    }
                                }
                            }
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
        .sheet(item: $editTarget) { target in
            PixelEditSheet(target: target) { newColor, replaceAll in
                model.applyEdit(target: target, newColor: newColor, replaceAll: replaceAll)
            }
        }
    }

    private func beginEdit(row: Int, col: Int) {
        guard row < model.grid.count, col < model.grid[row].count else { return }
        let color = model.grid[row][col]
        editTarget = PixelTarget(
            row: row,
            col: col,
            current: color,
            sameColorCount: model.sameColorCount(of: color)
        )
    }
}

// MARK: Export

struct ExportPage: View {
    @EnvironmentObject var model: AppModel
    @State private var isExporting = false
    @State private var zipURL: URL?
    @State private var showShare = false
    @State private var exportFailed = false

    private var colorsUsed: Int {
        Set(model.grid.flatMap { $0.map { $0.code } }).count
    }

    var body: some View {
        PageScaffold(
            title: "Export",
            subtitle: "Save your finished mosaic as a ZIP of images."
        ) {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Summary")
                        .font(.headline)
                    Text("\(model.config.gridCols)×\(model.config.gridRows) stickers")
                    Text("\(model.config.totalCubes) cubes (\(model.config.cubeSize)×\(model.config.cubeSize) each)")
                    Text("\(colorsUsed) colors used")
                    Text("\(model.tiles.count) tile images plus the full grid")
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)

                Button {
                    export()
                } label: {
                    if isExporting {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    } else {
                        Label("Export ZIP", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isExporting)

                Text("The ZIP holds the full grid image and every tile, numbered left to right, top to bottom.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Spacer()
            }
            .padding(.horizontal)
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: zipURL.map { [$0] } ?? [])
        }
        .alert("Export failed", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The ZIP couldn't be created. Please try again.")
        }
    }

    private func export() {
        guard !isExporting, !model.grid.isEmpty else { return }
        isExporting = true
        let grid = model.grid
        let cfg = model.config
        let specs = model.tiles

        Task {
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                let files = MosaicEngine.exportFiles(grid: grid, config: cfg, tiles: specs)
                guard let folder = files.first?.deletingLastPathComponent() else { return nil }
                return MosaicEngine.makeZip(
                    from: folder,
                    name: "MosaicMaker_\(cfg.gridCols)x\(cfg.gridRows).zip"
                )
            }.value

            isExporting = false
            if let url {
                zipURL = url
                showShare = true
            } else {
                exportFailed = true
            }
        }
    }
}

// MARK: - App entry

@main
struct RubiksMosaicApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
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


// MARK: - Palette model

struct PaletteColor: Identifiable, Equatable {
    let index: Int      // xterm-256 index, or -1 for the built-in standard cube colors
    let hex: String     // "RRGGBB", no leading #
    let name: String

    var id: String { "\(index)-\(hex)" }

    var rgb: (r: Double, g: Double, b: Double) {
        let v = UInt32(hex, radix: 16) ?? 0
        return (Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF))
    }

    var color: Color {
        let c = rgb
        return Color(red: c.r / 255.0, green: c.g / 255.0, blue: c.b / 255.0)
    }
}

enum PaletteLibrary {
    /// The six standard cube colors, in the same order as `RubiksColor`
    /// (white, green, blue, red, yellow, orange). Slot 1 is the background color.
    static let standardSix: [PaletteColor] = [
        PaletteColor(index: -1, hex: "FFFFFF", name: "Standard White"),
        PaletteColor(index: -1, hex: "009B48", name: "Standard Green"),
        PaletteColor(index: -1, hex: "0046AD", name: "Standard Blue"),
        PaletteColor(index: -1, hex: "B71234", name: "Standard Red"),
        PaletteColor(index: -1, hex: "FFD500", name: "Standard Yellow"),
        PaletteColor(index: -1, hex: "FF7300", name: "Standard Orange")
    ]

    /// RGB of every xterm color, computed once.
    static let xtermRGB: [(r: Double, g: Double, b: Double)] = PaletteLibrary.xterm256.map { $0.rgb }

    /// Searches by color name, hex code (with or without #), or xterm index.
    static func search(_ text: String) -> [PaletteColor] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return xterm256 }
        let hexQuery = q.hasPrefix("#") ? String(q.dropFirst()) : q
        return xterm256.filter {
            $0.name.lowercased().contains(q)
                || $0.hex.lowercased().contains(hexQuery)
                || String($0.index) == q
        }
    }

    /// The standard 256-color palette. Hex values follow the xterm rules
    /// (16 system colors, a 6x6x6 color cube, then 24 grays); names are listed below.
    static let xterm256: [PaletteColor] = xtermNames.enumerated().map { i, name in
        PaletteColor(index: i, hex: xtermHex(i), name: name)
    }

    private static func xtermHex(_ i: Int) -> String {
        let system = [
            "000000", "800000", "008000", "808000", "000080", "800080", "008080", "C0C0C0",
            "808080", "FF0000", "00FF00", "FFFF00", "0000FF", "FF00FF", "00FFFF", "FFFFFF"
        ]
        if i < 16 { return system[i] }
        if i < 232 {
            let n = i - 16
            let levels = [0, 95, 135, 175, 215, 255]
            return String(format: "%02X%02X%02X", levels[n / 36], levels[(n / 6) % 6], levels[n % 6])
        }
        let g = 8 + 10 * (i - 232)
        return String(format: "%02X%02X%02X", g, g, g)
    }

    private static let xtermNames: [String] = [
        // 0-15: system colors
        "Black 1", "Maroon 1", "Dark Green 1", "Olive 2", "Dark Blue 1", "Dark Magenta 2", "Dark Cyan 1", "Light Gray 6",
        "Gray 6", "Vivid Red 2", "Vivid Green 2", "Vivid Yellow 2", "Vivid Blue 2", "Vivid Magenta 5", "Vivid Cyan 4", "White 1",
        // 16-231: color cube
        "Black 2", "Very Dark Blue", "Dark Blue 2", "Dark Blue 3", "Vivid Blue 1", "Vivid Blue 3",
        "Very Dark Green", "Very Dark Cyan", "Dark Sky Blue 1", "Dark Sky Blue 2", "Vivid Sky Blue 1", "Vivid Blue 4",
        "Dark Green 2", "Dark Teal 1", "Dark Cyan 2", "Dark Cyan 3", "Vivid Sky Blue 2", "Vivid Sky Blue 3",
        "Dark Green 3", "Dark Teal 2", "Dark Teal 3", "Dark Cyan 4", "Vivid Cyan 1", "Vivid Sky Blue 4",
        "Vivid Green 1", "Vivid Green 4", "Vivid Teal 1", "Vivid Teal 2", "Vivid Cyan 2", "Vivid Cyan 3",
        "Vivid Green 3", "Vivid Green 6", "Vivid Teal 3", "Vivid Teal 4", "Vivid Teal 5", "Vivid Cyan 5",
        "Very Dark Maroon", "Very Dark Magenta", "Dark Purple 1", "Dark Indigo", "Vivid Indigo 1", "Vivid Indigo 2",
        "Very Dark Olive", "Gray 2", "Muted Blue 1", "Muted Blue 2", "Blue 1", "Light Blue 1",
        "Dark Lime 1", "Muted Green 1", "Muted Cyan 1", "Muted Sky Blue", "Blue 2", "Light Blue 2",
        "Dark Lime 2", "Muted Green 2", "Muted Teal", "Muted Cyan 2", "Sky Blue", "Light Sky Blue 1",
        "Vivid Green 5", "Green 1", "Green 2", "Teal", "Cyan", "Light Sky Blue 3",
        "Vivid Green 7", "Light Green 1", "Light Green 2", "Light Teal 1", "Light Teal 3", "Light Cyan 2",
        "Maroon 2", "Dark Magenta 1", "Dark Magenta 3", "Dark Purple 2", "Vivid Purple 1", "Vivid Indigo 3",
        "Olive 1", "Muted Red 1", "Muted Magenta 1", "Muted Indigo", "Indigo", "Light Indigo 1",
        "Olive 3", "Muted Yellow 1", "Gray 8", "Muted Blue 3", "Light Blue 3", "Light Blue 4",
        "Dark Lime 3", "Muted Green 3", "Muted Green 4", "Muted Cyan 3", "Light Sky Blue 2", "Light Blue 5",
        "Vivid Lime 1", "Green 3", "Light Green 3", "Light Teal 2", "Light Cyan 1", "Light Sky Blue 4",
        "Vivid Lime 2", "Light Green 4", "Light Green 5", "Light Green 8", "Light Teal 4", "Light Cyan 4",
        "Dark Red", "Dark Rose", "Dark Magenta 4", "Dark Magenta 5", "Vivid Purple 2", "Vivid Purple 3",
        "Brown", "Muted Red 2", "Muted Pink", "Muted Magenta 2", "Purple", "Light Indigo 2",
        "Olive 4", "Muted Orange", "Muted Red 3", "Muted Magenta 3", "Light Indigo 3", "Light Indigo 4",
        "Olive 5", "Muted Yellow 2", "Muted Yellow 3", "Light Gray 3", "Light Blue 6", "Pale Blue 1",
        "Vivid Lime 3", "Lime", "Light Green 6", "Light Green 9", "Light Cyan 3", "Pale Sky Blue",
        "Vivid Lime 4", "Light Green 7", "Light Green 10", "Pale Green 1", "Pale Teal", "Pale Cyan 1",
        "Vivid Red 1", "Vivid Rose 1", "Vivid Rose 2", "Vivid Magenta 1", "Vivid Magenta 2", "Vivid Purple 4",
        "Vivid Orange 1", "Red", "Pink 1", "Pink 2", "Magenta", "Light Purple 1",
        "Vivid Orange 2", "Orange", "Light Red 2", "Light Pink 1", "Light Magenta 1", "Light Purple 2",
        "Vivid Gold 1", "Gold", "Light Orange 2", "Light Red 5", "Light Magenta 3", "Pale Indigo",
        "Vivid Yellow 1", "Yellow", "Light Yellow 1", "Light Yellow 2", "Light Gray 9", "Pale Blue 2",
        "Vivid Lime 5", "Light Lime 1", "Light Lime 2", "Pale Green 2", "Pale Green 3", "Pale Cyan 2",
        "Vivid Red 3", "Vivid Pink 1", "Vivid Pink 2", "Vivid Magenta 3", "Vivid Magenta 4", "Vivid Magenta 6",
        "Vivid Orange 3", "Light Red 1", "Light Red 3", "Light Pink 2", "Light Magenta 2", "Light Magenta 4",
        "Vivid Orange 4", "Light Orange 1", "Light Red 4", "Light Pink 3", "Light Pink 4", "Light Magenta 5",
        "Vivid Gold 2", "Light Orange 3", "Light Orange 4", "Pale Red 1", "Pale Pink", "Pale Magenta 1",
        "Vivid Gold 3", "Light Gold 1", "Light Gold 2", "Pale Orange", "Pale Red 2", "Pale Magenta 2",
        "Vivid Yellow 3", "Light Yellow 3", "Light Yellow 4", "Pale Yellow 1", "Pale Yellow 2", "White 2",
        // 232-255: grays
        "Black 3", "Near Black 1", "Near Black 2", "Near Black 3", "Dark Gray 1", "Dark Gray 2", "Dark Gray 3", "Dark Gray 4",
        "Gray 1", "Gray 3", "Gray 4", "Gray 5", "Gray 7", "Gray 9", "Gray 10", "Light Gray 1",
        "Light Gray 2", "Light Gray 4", "Light Gray 5", "Light Gray 7", "Light Gray 8", "Off White 1", "Off White 2", "Off White 3"
    ]
}

// MARK: - Active palette (read by RubiksColor and the classifier)

enum ActivePalette {
    static var useCustom = false
    static var closestMatch = false

    private static let xtermLabs: [(Double, Double, Double)] =
        PaletteLibrary.xterm256.map { ActivePalette.lab($0.rgb.r, $0.rgb.g, $0.rgb.b) }

    /// Exactly six colors. Index matches `RubiksColor.rawValue`.
    static var slots: [PaletteColor] = PaletteLibrary.standardSix {
        didSet { labs = slots.map { ActivePalette.lab($0.rgb.r, $0.rgb.g, $0.rgb.b) } }
    }

    private static var labs: [(Double, Double, Double)] =
        PaletteLibrary.standardSix.map { ActivePalette.lab($0.rgb.r, $0.rgb.g, $0.rgb.b) }

    static func rgb(for color: RubiksColor) -> (r: Double, g: Double, b: Double) {
        let i = min(max(color.rawValue, 0), slots.count - 1)
        return slots[i].rgb
    }

    /// Nearest of the six chosen colors (perceptual Lab distance).
    /// Near-white source pixels always become the background slot (slot 1).
    static func nearest(r: Double, g: Double, b: Double) -> RubiksColor {
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        let chroma = max(r, max(g, b)) - min(r, min(g, b))
        if lum > 235 && chroma < 24 { return .white }

        let t = ActivePalette.lab(r, g, b)
        var best = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (i, l) in labs.enumerated() {
            let dl = t.0 - l.0
            let da = t.1 - l.1
            let db = t.2 - l.2
            let d = dl * dl + da * da + db * db
            if d < bestDist {
                bestDist = d
                best = i
            }
        }
        return RubiksColor(rawValue: best) ?? .white
    }

    /// Closest of all 256 colors (perceptual Lab distance).
    /// Near-white source pixels still become the background slot (slot 1).
    static func closestOf256(r: Double, g: Double, b: Double) -> RubiksColor {
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        let chroma = max(r, max(g, b)) - min(r, min(g, b))
        if lum > 235 && chroma < 24 { return .white }

        let t = ActivePalette.lab(r, g, b)
        var best = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (i, l) in xtermLabs.enumerated() {
            let dl = t.0 - l.0
            let da = t.1 - l.1
            let db = t.2 - l.2
            let d = dl * dl + da * da + db * db
            if d < bestDist {
                bestDist = d
                best = i
            }
        }
        return RubiksColor(code: 6 + best)
    }

    private static func lab(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        func lin(_ v: Double) -> Double {
            let c = v / 255.0
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func f(_ t: Double) -> Double {
            t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116.0
        }
        let rr = lin(r)
        let gg = lin(g)
        let bb = lin(b)
        let x = (0.4124 * rr + 0.3576 * gg + 0.1805 * bb) / 0.95047
        let y = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb
        let z = (0.0193 * rr + 0.1192 * gg + 0.9505 * bb) / 1.08883
        let fx = f(x)
        let fy = f(y)
        let fz = f(z)
        return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
    }
}

// MARK: - Searchable color picker (all 256 colors)

struct PaletteColorPicker: View {
    let slotTitle: String
    let onSelect: (PaletteColor) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let results = PaletteLibrary.search(query)

        NavigationStack {
            List(results) { c in
                Button {
                    onSelect(c)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(c.color)
                            .frame(width: 34, height: 34)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name)
                                .foregroundColor(.primary)
                            Text("#\(c.hex)  ·  \(c.index)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search name or hex code"
            )
            .overlay {
                if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle(slotTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}


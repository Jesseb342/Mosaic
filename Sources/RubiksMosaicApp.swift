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

struct TileArtifact: Identifiable {
    let id: Int // 1...10
    let title: String
    let filename: String
    let image: UIImage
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

    /// Crops the sprite to its bounding box, scales it to fit 30x30 (nearest cell), centres it on white.
    private static func fitSpriteGrid(_ cells: [[RubiksColor]]) -> [[RubiksColor]] {
        var out = Array(repeating: Array(repeating: RubiksColor.white, count: 30), count: 30)

        var minR = Int.max, maxR = -1, minC = Int.max, maxC = -1
        for (r, row) in cells.enumerated() {
            for (c, color) in row.enumerated() where color != .white {
                minR = min(minR, r); maxR = max(maxR, r)
                minC = min(minC, c); maxC = max(maxC, c)
            }
        }
        guard maxR >= minR, maxC >= minC else { return out }

        let srcH = maxR - minR + 1
        let srcW = maxC - minC + 1
        let scale = min(30.0 / Double(srcW), 30.0 / Double(srcH))
        let tw = max(1, min(30, Int((Double(srcW) * scale).rounded())))
        let th = max(1, min(30, Int((Double(srcH) * scale).rounded())))
        let padX = (30 - tw) / 2
        let padY = (30 - th) / 2

        for r in 0..<th {
            for c in 0..<tw {
                let sr = min(srcH - 1, Int((Double(r) + 0.5) * Double(srcH) / Double(th)))
                let sc = min(srcW - 1, Int((Double(c) + 0.5) * Double(srcW) / Double(tw)))
                out[padY + r][padX + c] = cells[minR + sr][minC + sc]
            }
        }
        return out
    }

    private static func cleanIsolatedSpecks(_ grid: inout [[RubiksColor]]) {
        let original = grid
        for r in 0..<30 {
            for c in 0..<30 {
                let current = original[r][c]
                if current == .white { continue }
                var sameNeighbors = 0
                for dr in -1...1 {
                    for dc in -1...1 {
                        if dr == 0 && dc == 0 { continue }
                        let nr = r + dr
                        let nc = c + dc
                        if nr >= 0 && nr < 30 && nc >= 0 && nc < 30 && original[nr][nc] == current {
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

    static func build30x30Grid(from source: UIImage, fitMode: FitMode, useDithering: Bool) -> [[RubiksColor]] {
        let normalized = normalizeOrientation(source)
        guard let cgImage = normalized.cgImage else {
            return Array(repeating: Array(repeating: .white, count: 30), count: 30)
        }

        // Direct import: read each pattern cell from the full-resolution image (no shrinking).
        // If no grid is detected, fall through to the Fit + Pad path below.
        if fitMode == .gridImport, let cells = readPatternGrid(from: cgImage) {
            return fitSpriteGrid(cells)
        }

        let srcW = cgImage.width
        let srcH = cgImage.height

        var rgba = [UInt8](repeating: 255, count: 30 * 30 * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        rgba.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: 30,
                    height: 30,
                    bitsPerComponent: 8,
                    bytesPerRow: 30 * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }

            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
            ctx.interpolationQuality = .none

            switch fitMode {
            case .centerCropSquare:
                let side = min(srcW, srcH)
                let cropRect = CGRect(
                    x: (srcW - side) / 2,
                    y: (srcH - side) / 2,
                    width: side,
                    height: side
                )
                if let cropped = cgImage.cropping(to: cropRect) {
                    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 30, height: 30))
                }

            case .fitHeightPadWhite, .gridImport:
                let box = subjectCropRect(in: cgImage)
                let cropped = cgImage.cropping(to: box) ?? cgImage
                let bw = max(1.0, box.width)
                let bh = max(1.0, box.height)

                // Scale to fit inside 30x30 without distortion (works for wide or tall subjects)
                let scale = min(30.0 / bw, 30.0 / bh)
                let targetW = max(1, min(30, Int((bw * scale).rounded())))
                let targetH = max(1, min(30, Int((bh * scale).rounded())))
                let padX = (30 - targetW) / 2
                let padY = (30 - targetH) / 2
                ctx.draw(cropped, in: CGRect(x: padX, y: padY, width: targetW, height: targetH))
            }
        }

        var buf = Array(repeating: Array(repeating: (r: 255.0, g: 255.0, b: 255.0), count: 30), count: 30)
        for r in 0..<30 {
            for c in 0..<30 {
                let offset = (r * 30 + c) * 4
                buf[r][c] = (
                    r: Double(rgba[offset]),
                    g: Double(rgba[offset + 1]),
                    b: Double(rgba[offset + 2])
                )
            }
        }

        var grid = Array(repeating: Array(repeating: RubiksColor.white, count: 30), count: 30)

        for r in 0..<30 {
            for c in 0..<30 {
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
                        guard rr >= 0, rr < 30, cc >= 0, cc < 30 else { return }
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
            cleanIsolatedSpecks(&grid)
        }

        return grid
    }

    static func renderGridImage(
        grid: [[RubiksColor]],
        rowStart: Int,
        rowCount: Int,
        colStart: Int,
        colCount: Int,
        title: String,
        cellSize: CGFloat = 40
    ) -> UIImage {
        let margin: CGFloat = 34
        let headerH: CGFloat = 48
        let gridW = CGFloat(colCount) * cellSize
        let gridH = CGFloat(rowCount) * cellSize
        let canvasSize = CGSize(width: margin * 2 + gridW, height: headerH + margin + gridH + margin)

        let renderer = UIGraphicsImageRenderer(size: canvasSize)
        return renderer.image { context in
            let cg = context.cgContext

            UIColor(red: 248/255, green: 249/255, blue: 250/255, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: canvasSize))

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 20),
                .foregroundColor: UIColor(white: 0.12, alpha: 1)
            ]
            (title as NSString).draw(at: CGPoint(x: margin, y: 12), withAttributes: titleAttrs)

            let coordAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 12),
                .foregroundColor: UIColor(white: 0.35, alpha: 1)
            ]

            let gridTop = headerH + margin

            for c in 0..<colCount {
                let lbl = "\(colStart + c + 1)" as NSString
                let sz = lbl.size(withAttributes: coordAttrs)
                let x = margin + CGFloat(c) * cellSize + (cellSize - sz.width) / 2
                lbl.draw(at: CGPoint(x: x, y: headerH + 10), withAttributes: coordAttrs)
            }

            for r in 0..<rowCount {
                let lbl = "\(rowStart + r + 1)" as NSString
                let sz = lbl.size(withAttributes: coordAttrs)
                let y = gridTop + CGFloat(r) * cellSize + (cellSize - sz.height) / 2
                lbl.draw(at: CGPoint(x: margin - sz.width - 8, y: y), withAttributes: coordAttrs)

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
                    cg.setLineWidth(1.0)
                    cg.stroke(rect)
                }
            }

            UIColor.black.setStroke()
            cg.setLineWidth(3.0)
            for c in stride(from: 0, through: colCount, by: 3) {
                let x = margin + CGFloat(c) * cellSize
                cg.move(to: CGPoint(x: x, y: gridTop))
                cg.addLine(to: CGPoint(x: x, y: gridTop + gridH))
                cg.strokePath()
            }
            for r in stride(from: 0, through: rowCount, by: 3) {
                let y = gridTop + CGFloat(r) * cellSize
                cg.move(to: CGPoint(x: margin, y: y))
                cg.addLine(to: CGPoint(x: margin + gridW, y: y))
                cg.strokePath()
            }
        }
    }

    static func generate10Tiles(from grid: [[RubiksColor]]) -> [TileArtifact] {
        var tiles: [TileArtifact] = []
        var num = 1
        for tr in 0..<5 {
            for tc in 0..<2 {
                let rStart = tr * 6
                let cStart = tc * 15
                let title = String(format: "Tile #%02d  |  Rows %d-%d, Cols %d-%d  (15x6)",
                                   num, rStart + 1, rStart + 6, cStart + 1, cStart + 15)
                let filename = String(format: "tile_%02d_R%d-%d_C%d-%d.png",
                                      num, rStart + 1, rStart + 6, cStart + 1, cStart + 15)
                let img = renderGridImage(
                    grid: grid,
                    rowStart: rStart,
                    rowCount: 6,
                    colStart: cStart,
                    colCount: 15,
                    title: title,
                    cellSize: 40
                )
                tiles.append(TileArtifact(id: num, title: title, filename: filename, image: img))
                num += 1
            }
        }
        return tiles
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
struct ContentView: View {
    @State private var selectedItem: PhotosPickerItem?
    @State private var sourceImage: UIImage?
    @State private var fitMode: FitMode = .gridImport
    @State private var useDithering: Bool = false

    @State private var fullGridImage: UIImage?
    @State private var tiles: [TileArtifact] = []
    @State private var exportURLs: [URL] = []
    @State private var showShareSheet = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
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

                    if let fullGridImage {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Full 30×30 Master Grid")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    prepareFilesAndShare()
                                } label: {
                                    Label("Export All 10 Tiles", systemImage: "square.and.arrow.up")
                                        .font(.subheadline.bold())
                                }
                                .buttonStyle(.borderedProminent)
                            }

                            Image(uiImage: fullGridImage)
                                .resizable()
                                .scaledToFit()
                                .cornerRadius(8)
                                .shadow(radius: 2)
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }

                    if !tiles.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("10 Sub-Images (15×6 Each)")
                                .font(.headline)

                            ForEach(tiles) { tile in
                                VStack(alignment: .leading, spacing: 6) {
                                    Image(uiImage: tile.image)
                                        .resizable()
                                        .scaledToFit()
                                        .cornerRadius(8)
                                        .shadow(radius: 1)
                                }
                            }
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }
                }
                .padding()
            }
            .navigationTitle("30×30 Cube Mosaic")
            .onChange(of: selectedItem) { _, newItem in
                Task {
                    if let data = try? await newItem?.loadTransferable(type: Data.self),
                       let uiImg = UIImage(data: data) {
                        sourceImage = uiImg
                        regenerate()
                    }
                }
            }
            .onChange(of: fitMode) { _, _ in regenerate() }
            .onChange(of: useDithering) { _, _ in regenerate() }
            .sheet(isPresented: $showShareSheet) {
                ShareSheet(items: exportURLs)
            }
        }
    }

    private func regenerate() {
        guard let sourceImage else { return }
        let grid = MosaicEngine.build30x30Grid(from: sourceImage, fitMode: fitMode, useDithering: useDithering)
        fullGridImage = MosaicEngine.renderGridImage(
            grid: grid,
            rowStart: 0,
            rowCount: 30,
            colStart: 0,
            colCount: 30,
            title: "Mario Height=30, Padded Width=30 (6 Rubik's Colors)",
            cellSize: 28
        )
        tiles = MosaicEngine.generate10Tiles(from: grid)
    }

    private func prepareFilesAndShare() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("RubiksMosaicExport", isDirectory: true)
        try? FileManager.default.removeItem(at: tmp)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        var urls: [URL] = []
        if let full = fullGridImage, let data = full.pngData() {
            let u = tmp.appendingPathComponent("00_full_30x30_grid.png")
            try? data.write(to: u)
            urls.append(u)
        }
        for tile in tiles {
            if let data = tile.image.pngData() {
                let u = tmp.appendingPathComponent(tile.filename)
                try? data.write(to: u)
                urls.append(u)
            }
        }
        exportURLs = urls
        showShareSheet = true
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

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
    case fitHeightPadWhite = "Fit Height 30 + Pad"
    case centerCropSquare  = "Center-Crop 30x30"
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

        // Pure / near-white background & highlights
        if lum > 240 && abs(r - g) < 16 && abs(g - b) < 16 {
            return .white
        }

        // Red hat, shirt, and red details
        if r > 145 && g < 95 && b < 95 {
            return .red
        }

        // Blue overalls / blue regions
        if b > 105 && r < 90 {
            return .blue
        }

        // Green regions / accents
        if g > r + 25 && g > b + 15 {
            return .green
        }

        // Dark outlines, eyes, hair, mustache -> Blue
        if lum < 75 {
            return .blue
        }

        // Warm peach / tan / brown -> Orange
        if r >= g && r > 120 {
            return .orange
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

    /// Crops outer chart margins/axis labels and finds the tight bounding box of the main subject
    private static func subjectCropRect(in cgImage: CGImage) -> CGRect {
        let w = cgImage.width
        let h = cgImage.height
        let sampleW = 90
        let sampleH = 90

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

        // Ignore outer 10% border where chart headers, footers, or axis numbers sit
        let minSX = sampleW / 10
        let maxSX = sampleW - sampleW / 10
        let minSY = sampleH / 10
        let maxSY = sampleH - sampleH / 10

        var fg = Array(repeating: Array(repeating: false, count: sampleW), count: sampleH)
        for y in minSY..<maxSY {
            for x in minSX..<maxSX {
                let idx = (y * sampleW + x) * 4
                let r = Double(rgba[idx])
                let g = Double(rgba[idx + 1])
                let b = Double(rgba[idx + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                let isWhite = lum > 238 && abs(r - g) < 18 && abs(g - b) < 18
                if !isWhite {
                    fg[y][x] = true
                }
            }
        }

        // Keep only the largest connected foreground component (the sprite)
        var visited = Array(repeating: Array(repeating: false, count: sampleW), count: sampleH)
        var bestComponent: [(Int, Int)] = []
        let dirs = [(1, 0), (-1, 0), (0, 1), (0, -1)]

        for y in minSY..<maxSY {
            for x in minSX..<maxSX {
                if fg[y][x] && !visited[y][x] {
                    var comp: [(Int, Int)] = []
                    var queue: [(Int, Int)] = [(x, y)]
                    visited[y][x] = true
                    var qIdx = 0
                    while qIdx < queue.count {
                        let (cx, cy) = queue[qIdx]
                        qIdx += 1
                        comp.append((cx, cy))
                        for (dx, dy) in dirs {
                            let nx = cx + dx
                            let ny = cy + dy
                            if nx >= minSX && nx < maxSX && ny >= minSY && ny < maxSY &&
                               fg[ny][nx] && !visited[ny][nx] {
                                visited[ny][nx] = true
                                queue.append((nx, ny))
                            }
                        }
                    }
                    if comp.count > bestComponent.count {
                        bestComponent = comp
                    }
                }
            }
        }

        guard !bestComponent.isEmpty else {
            return CGRect(x: 0, y: 0, width: w, height: h)
        }

        let xs = bestComponent.map { $0.0 }
        let ys = bestComponent.map { $0.1 }
        let sx0 = max(0, (xs.min() ?? minSX) - 1)
        let sx1 = min(sampleW, (xs.max() ?? maxSX) + 2)
        let sy0 = max(0, (ys.min() ?? minSY) - 1)
        let sy1 = min(sampleH, (ys.max() ?? maxSY) + 2)

        let rx = CGFloat(sx0) / CGFloat(sampleW) * CGFloat(w)
        let ry = CGFloat(sy0) / CGFloat(sampleH) * CGFloat(h)
        let rw = max(1, CGFloat(sx1 - sx0) / CGFloat(sampleW) * CGFloat(w))
        let rh = max(1, CGFloat(sy1 - sy0) / CGFloat(sampleH) * CGFloat(h))
        return CGRect(x: rx, y: ry, width: rw, height: rh)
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

            case .fitHeightPadWhite:
                let box = subjectCropRect(in: cgImage)
                let cropped = cgImage.cropping(to: box) ?? cgImage
                let bw = max(1.0, box.width)
                let bh = max(1.0, box.height)
                let aspect = bw / bh

                // Scale height to 30 and pad width with white columns
                var targetW = max(1, min(30, Int(round(30.0 * aspect))))
                var targetH = 30
                if targetW > 30 {
                    targetW = 30
                    targetH = max(1, min(30, Int(round(30.0 / aspect))))
                }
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
    @State private var fitMode: FitMode = .fitHeightPadWhite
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

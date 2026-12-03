// ============================================================
// FIX 1 — in subjectCropRect(in:)
// Replace everything from the line
//     // Count colorful/dark sprite pixels per row and column ...
// down to (and including) the line
//     let rh = max(1, CGFloat(rLast - rFirst + 1) / ...
// with the code below.
//
// Why: 1-px grid lines are "non-white", so every grid row/column counted
// as sprite and the crop box grew to the whole chart. Requiring a solid
// 2x2 block of non-white pixels ignores 1-px lines but keeps real shapes.
// ============================================================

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

        // +2 because each hit marks the top-left of a 2x2 block
        let rx = CGFloat(cFirst) / CGFloat(sampleW) * CGFloat(w)
        let ry = CGFloat(rFirst) / CGFloat(sampleH) * CGFloat(h)
        let rw = max(1, CGFloat(cLast - cFirst + 2) / CGFloat(sampleW) * CGFloat(w))
        let rh = max(1, CGFloat(rLast - rFirst + 2) / CGFloat(sampleH) * CGFloat(h))
        return CGRect(x: rx, y: ry, width: min(rw, CGFloat(w) - rx), height: min(rh, CGFloat(h) - ry))


// ============================================================
// FIX 2 — in build30x30Grid, case .fitHeightPadWhite
// Replace the targetW / targetH / padX / padY block with this.
//
// Why: the old `min(30, ...)` ran before the `if targetW > 30` check, so
// the check never fired. Any subject wider than tall was squished to 30x30.
// Scaling by min(30/w, 30/h) fits either orientation without distortion.
// ============================================================

                let scale = min(30.0 / bw, 30.0 / bh)
                let targetW = max(1, min(30, Int((bw * scale).rounded())))
                let targetH = max(1, min(30, Int((bh * scale).rounded())))
                let padX = (30 - targetW) / 2
                let padY = (30 - targetH) / 2
                ctx.draw(cropped, in: CGRect(x: padX, y: padY, width: targetW, height: targetH))


// ============================================================
// FIX 3 — dithering
// For now, leave `useDithering` OFF (default false in ContentView).
//
// Why: error is measured against the palette color, but the color was
// chosen by hand-tuned rules (e.g. black -> blue). That mismatch creates
// huge errors that tint nearby white pixels peach, which the rules then
// call orange, and it snowballs into the orange streaks in your screenshot.
// A proper photo path needs a nearest-color match in Lab space; do that
// after the sprite path matches your reference.
// ============================================================

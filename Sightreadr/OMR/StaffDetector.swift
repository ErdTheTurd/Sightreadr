import Foundation

/// One fitted staff from `find_staves` (lite2.py).
nonisolated struct DetectedStaff: Sendable {
    var slope: Double
    var icpt: Double
    var unit: Double
    var x0: Int
    var x1: Int
}

/// Strip-based staff detection, system grouping, shear crop, and canvas packing — port of `lite2.py`.
nonisolated enum StaffDetector {

    // MARK: - binarize

    /// `binarize(gray, r=15, c=20)` — PIL `BoxBlur(r=15)` is a 31×31 kernel; ink where gray < blur − 20.
    static func binarize(_ gray: GrayImage, radius: Int = 15, contrast: Int = 20) -> [UInt8] {
        // PIL ImageFilter.BoxBlur(radius) averages a (2*radius+1)² window.
        let kernel = 2 * radius + 1
        let blur = gray.boxBlurred(kernelSize: kernel)
        let count = gray.pixels.count
        var ink = [UInt8](repeating: 0, count: count)
        gray.pixels.withUnsafeBufferPointer { gBuf in
            blur.pixels.withUnsafeBufferPointer { bBuf in
                ink.withUnsafeMutableBufferPointer { out in
                    let g = gBuf.baseAddress!
                    let b = bBuf.baseAddress!
                    let o = out.baseAddress!
                    for i in 0..<count {
                        o[i] = (Int(g[i]) < Int(b[i]) - contrast) ? 1 : 0
                    }
                }
            }
        }
        return ink
    }

    // MARK: - deskew

    /// `deskew(gray)` — search −8…8° in 0.25° steps on a ≤800 px long-side copy; rotate the full image.
    static func deskew(_ gray: GrayImage) -> (GrayImage, Double) {
        let longSide = max(gray.width, gray.height)
        let scale = min(1.0, 800.0 / Double(longSide))
        let small: GrayImage
        if scale < 1 {
            let nw = max(1, Int(Double(gray.width) * scale))
            let nh = max(1, Int(Double(gray.height) * scale))
            small = gray.resized(width: nw, height: nh)
        } else {
            small = gray
        }

        var bestAngle = 0.0
        var bestScore = -1.0
        // np.arange(-8, 8.01, 0.25) → −8 … 8 inclusive
        for i in 0...64 {
            let angle = -8.0 + Double(i) * 0.25
            let rotated = small.rotated(degrees: angle)
            let ink = binarize(rotated)
            let score = squaredRowProjection(ink: ink, width: rotated.width, height: rotated.height)
            if score > bestScore {
                bestScore = score
                bestAngle = angle
            }
        }

        let deskewed = gray.rotated(degrees: bestAngle)
        return (deskewed, bestAngle)
    }

    /// `binarize(r).sum(axis=1)` then `(p**2).sum()`.
    private static func squaredRowProjection(ink: [UInt8], width: Int, height: Int) -> Double {
        var score = 0.0
        ink.withUnsafeBufferPointer { buf in
            let p = buf.baseAddress!
            for y in 0..<height {
                var rowSum = 0
                let row = y * width
                for x in 0..<width {
                    rowSum += Int(p[row + x])
                }
                let f = Double(rowSum)
                score += f * f
            }
        }
        return score
    }

    // MARK: - staves_in_strip

    /// `staves_in_strip(ink_strip)` — returns groups of 5 evenly spaced peak means.
    static func stavesInStrip(ink: [UInt8], width: Int, height: Int, x0: Int, stripWidth: Int) -> [[Double]] {
        // row = ink_strip.mean(axis=1)
        var row = [Float](repeating: 0, count: height)
        let x1 = min(width, x0 + stripWidth)
        let cols = max(1, x1 - x0)
        ink.withUnsafeBufferPointer { buf in
            let p = buf.baseAddress!
            row.withUnsafeMutableBufferPointer { rowBuf in
                let r = rowBuf.baseAddress!
                for y in 0..<height {
                    var sum = 0
                    let base = y * width
                    for x in x0..<x1 {
                        sum += Int(p[base + x])
                    }
                    r[y] = Float(sum) / Float(cols)
                }
            }
        }

        var maxRow: Float = 0
        for y in 0..<height {
            if row[y] > maxRow { maxRow = row[y] }
        }
        if maxRow <= 0 { return [] }

        // peaks = local maxima with row[y] >= 0.45
        var peaks: [Int] = []
        for y in 1..<(height - 1) {
            let v = row[y]
            if v >= 0.45 && v >= row[y - 1] && v >= row[y + 1] {
                peaks.append(y)
            }
        }

        // cluster peaks within 2 px
        var lines: [[Int]] = []
        for y in peaks {
            if let last = lines.last, y - last[last.count - 1] <= 2 {
                lines[lines.count - 1].append(y)
            } else {
                lines.append([y])
            }
        }
        let ys: [Double] = lines.map { cluster in
            let s = cluster.reduce(0, +)
            return Double(s) / Double(cluster.count)
        }

        var out: [[Double]] = []
        var i = 0
        while i + 4 < ys.count {
            let g = Array(ys[i..<(i + 5)])
            var diffs = [Double]()
            diffs.reserveCapacity(4)
            for k in 0..<4 {
                diffs.append(g[k + 1] - g[k])
            }
            let dMin = diffs.min() ?? 0
            let dMax = diffs.max() ?? 0
            if dMax < 1.35 * dMin && dMin > 3 {
                out.append(g)
                i += 5
            } else {
                i += 1
            }
        }
        return out
    }

    // MARK: - find_staves

    private struct StripDet {
        var x: Double
        var center: Double
        var top: Double
        var bottom: Double
        var unit: Double
    }

    /// `find_staves(gray, strips=16)` — strip detections, link, least-squares slope, horizontal extent.
    static func findStaves(_ gray: GrayImage, strips: Int = 16) -> (staves: [DetectedStaff], ink: [UInt8]) {
        let h = gray.height
        let w = gray.width
        let ink = binarize(gray)
        let sw = w / strips
        var dets: [StripDet] = []

        for k in 0..<strips {
            let x0 = k * sw
            for g in stavesInStrip(ink: ink, width: w, height: h, x0: x0, stripWidth: sw) {
                var unitSum = 0.0
                for i in 0..<4 { unitSum += g[i + 1] - g[i] }
                let unit = unitSum / 4.0
                dets.append(
                    StripDet(
                        x: Double(x0) + Double(sw) / 2.0,
                        center: g[2],
                        top: g[0],
                        bottom: g[4],
                        unit: unit
                    )
                )
            }
        }

        // cluster detections into staves (centers within 2 units after slope tolerance)
        // for d in sorted(dets, key=lambda d: d['x']):
        let sortedByX = dets.sorted { $0.x < $1.x }
        var chains: [[StripDet]] = []
        for d in sortedByX {
            var bestIdx: Int?
            var bestDist = Double.infinity
            for (si, s) in chains.enumerated() {
                let last = s[s.count - 1]
                if abs(d.center - last.center) < 2.0 * d.unit && d.x > last.x {
                    let dist = abs(d.center - last.center)
                    if dist < bestDist {
                        bestDist = dist
                        bestIdx = si
                    }
                }
            }
            if let bestIdx {
                chains[bestIdx].append(d)
            } else {
                chains.append([d])
            }
        }

        var out: [DetectedStaff] = []
        for s in chains {
            if s.count < 2 { continue }
            let xs = s.map(\.x)
            let cs = s.map(\.center)
            let (slope, icpt) = polyfit1(xs: xs, ys: cs)
            let units = s.map(\.unit).sorted()
            let unit: Double
            if units.count % 2 == 0 {
                unit = (units[units.count / 2 - 1] + units[units.count / 2]) / 2 // np.median
            } else {
                unit = units[units.count / 2]
            }

            // horizontal extent: walk left/right while >=4 of 5 lines have ink within ±2 px,
            // tolerating a gap of 1.5 staff units
            let xsSorted = s.map(\.x).sorted()
            var x0 = Int(xsSorted[0])
            var x1 = Int(xsSorted[xsSorted.count - 1])

            func present(_ x: Int) -> Bool {
                // present(x) in lite2.py
                if x < 0 || x >= w { return false }
                let c = slope * Double(x) + icpt
                var hits = 0
                for k in -2...2 {
                    let y = Int((c + Double(k) * unit).rounded())
                    if y >= 1 && y < h - 2 {
                        // ink[y-2:y+3, x].any()
                        var any = false
                        for dy in -2...2 {
                            if ink[(y + dy) * w + x] != 0 {
                                any = true
                                break
                            }
                        }
                        if any { hits += 1 }
                    }
                }
                return hits >= 4
            }

            var miss = 0
            var x = x0
            while x > 0 {
                x -= 1
                if present(x) {
                    x0 = x
                    miss = 0
                } else {
                    miss += 1
                    if Double(miss) > 1.5 * unit { break }
                }
            }
            miss = 0
            x = x1
            while x < w - 1 {
                x += 1
                if present(x) {
                    x1 = x
                    miss = 0
                } else {
                    miss += 1
                    if Double(miss) > 1.5 * unit { break }
                }
            }
            if Double(x1 - x0) < 8 * unit { continue }
            out.append(DetectedStaff(slope: slope, icpt: icpt, unit: unit, x0: x0, x1: x1))
        }

        // out.sort(key=lambda s: s['icpt'] + s['slope']*(s['x0']+s['x1'])/2)
        out.sort {
            let a = $0.icpt + $0.slope * Double($0.x0 + $0.x1) / 2
            let b = $1.icpt + $1.slope * Double($1.x0 + $1.x1) / 2
            return a < b
        }
        return (out, ink)
    }

    /// Least-squares `np.polyfit(xs, cs, 1)` → (slope, intercept).
    private static func polyfit1(xs: [Double], ys: [Double]) -> (Double, Double) {
        let n = Double(xs.count)
        guard n >= 2 else {
            return (0, ys.first ?? 0)
        }
        var sumX = 0.0, sumY = 0.0, sumXX = 0.0, sumXY = 0.0
        for i in 0..<xs.count {
            sumX += xs[i]
            sumY += ys[i]
            sumXX += xs[i] * xs[i]
            sumXY += xs[i] * ys[i]
        }
        let denom = n * sumXX - sumX * sumX
        if abs(denom) < 1e-12 {
            return (0, sumY / n)
        }
        let slope = (n * sumXY - sumX * sumY) / denom
        let icpt = (sumY - slope * sumX) / n
        return (slope, icpt)
    }

    // MARK: - center_y

    /// `center_y(s, x)`
    static func centerY(_ s: DetectedStaff, x: Double) -> Double {
        s.slope * x + s.icpt
    }

    // MARK: - group_systems

    /// `group_systems(staves, ink)` — pair grand-staff systems when a brace/bar joins them.
    static func groupSystems(staves: [DetectedStaff], ink: [UInt8], width: Int, height: Int) -> [[DetectedStaff]] {
        var systems: [[DetectedStaff]] = []
        var i = 0
        while i < staves.count {
            let s = staves[i]
            if i + 1 < staves.count {
                let t = staves[i + 1]
                let xl = min(s.x0, t.x0)
                let u = s.unit
                var found = false
                // range(max(0, int(xl - 3*u)), int(xl + 2*u))
                let xStart = max(0, Int(Double(xl) - 3 * u))
                let xEnd = Int(Double(xl) + 2 * u)
                if xStart < xEnd {
                    for x in xStart..<xEnd {
                        let y0 = Int(centerY(s, x: Double(x)) + 2 * u)
                        let y1 = Int(centerY(t, x: Double(x)) - 2 * u)
                        if y1 > y0 {
                            // ink[y0:y1, max(0,x-1):x+2].max(axis=1).mean() > 0.9
                            let xL = max(0, x - 1)
                            let xR = min(width, x + 2)
                            if xL < xR {
                                var rowHits = 0.0
                                var rowCount = 0.0
                                ink.withUnsafeBufferPointer { buf in
                                    let p = buf.baseAddress!
                                    for y in y0..<y1 {
                                        if y < 0 || y >= height { continue }
                                        var rowMax: UInt8 = 0
                                        let base = y * width
                                        for xx in xL..<xR {
                                            let v = p[base + xx]
                                            if v > rowMax { rowMax = v }
                                        }
                                        rowHits += Double(rowMax)
                                        rowCount += 1
                                    }
                                }
                                if rowCount > 0, rowHits / rowCount > 0.9 {
                                    found = true
                                    break
                                }
                            }
                        }
                    }
                }
                if found && centerY(t, x: Double(xl)) - centerY(s, x: Double(xl)) < 14 * u {
                    systems.append([s, t])
                    i += 2
                    continue
                }
            }
            systems.append([s])
            i += 1
        }
        return systems
    }

    // MARK: - straighten_crop

    /// `straighten_crop(gray, system, y_above, y_below)` — shear along slope; pad 2u L/R, 4u T/B.
    static func straightenCrop(
        _ gray: GrayImage,
        system: [DetectedStaff],
        yAbove: (Double) -> Double,
        yBelow: (Double) -> Double
    ) -> GrayImage {
        // lite2: u = mean(unit), slope = mean(slope); shear uses each staff's center_y
        let u = system.map(\.unit).reduce(0, +) / Double(system.count)
        let x0 = max(0, Int(Double(system.map(\.x0).min()!) - 2 * u))
        let x1 = min(gray.width, Int(Double(system.map(\.x1).max()!) + 2 * u))
        let topOff = -2 * u - 4 * u
        let botOff = 2 * u + 4 * u
        let first = system[0]
        let last = system[system.count - 1]
        let H = Int(((centerY(last, x: Double(x0)) - centerY(first, x: Double(x0))) + botOff - topOff).rounded())
        let outW = max(1, x1 - x0)
        let outH = max(1, H)
        var out = [UInt8](repeating: 255, count: outW * outH)

        gray.pixels.withUnsafeBufferPointer { srcBuf in
            let src = srcBuf.baseAddress!
            out.withUnsafeMutableBufferPointer { dstBuf in
                let dst = dstBuf.baseAddress!
                for j in 0..<outW {
                    let x = x0 + j
                    let yt = centerY(first, x: Double(x)) + topOff
                    let lo = max(yt, yAbove(Double(x)))
                    let hi = min(yt + Double(H), yBelow(Double(x)))
                    let yStart = Int(ceil(lo))
                    let yEnd = Int(hi) // exclusive like range(ceil(lo), int(hi))
                    let ytRound = Int(yt.rounded())
                    if yStart < yEnd {
                        for y in yStart..<yEnd {
                            if y < 0 || y >= gray.height { continue }
                            let outY = y - ytRound
                            if outY < 0 || outY >= outH { continue }
                            dst[outY * outW + j] = src[y * gray.width + x]
                        }
                    }
                }
            }
        }
        return GrayImage(pixels: out, width: outW, height: outH)
    }

    // MARK: - to_canvas

    /// `to_canvas(crop)` — fit into 256×1280, left-aligned, vertically centred, white pad.
    static func toCanvas(_ crop: GrayImage) -> GrayImage {
        let H = 256
        let W = 1280
        let h = crop.height
        let w = crop.width
        let nw: Int
        let nh: Int
        if Double(h) / Double(w) > Double(H) / Double(W) {
            nw = max(1, Int(Double(w) / Double(h) * Double(H)))
            nh = H
        } else {
            nw = W
            nh = max(1, Int(Double(h) / Double(w) * Double(W)))
        }
        let resized = crop.resized(width: nw, height: nh)
        var canvas = GrayImage(width: W, height: H, fill: 255)
        let yo = (H - nh) / 2
        let copyW = min(nw, W)
        let copyH = min(nh, H - yo)
        resized.pixels.withUnsafeBufferPointer { srcBuf in
            canvas.pixels.withUnsafeMutableBufferPointer { dstBuf in
                let src = srcBuf.baseAddress!
                let dst = dstBuf.baseAddress!
                for row in 0..<copyH {
                    let srcOff = row * nw
                    let dstOff = (yo + row) * W
                    for col in 0..<copyW {
                        dst[dstOff + col] = src[srcOff + col]
                    }
                }
            }
        }
        return canvas
    }
}

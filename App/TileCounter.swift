import AppKit

// Counts the bright-pink maze tiles and colors them by their shortest route to
// light blue (cyan). Swift port of uzone_map.py: same steps, same numbers.

struct RGBImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]  // R, G, B per pixel, rows from the top
}

struct TileCounterError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct TileRow {
    let tile: Int, depth: Int?, category: String, x: Int, y: Int
}

struct TileResult {
    let width: Int, height: Int
    let colored: [UInt8]       // the map with pink tiles recolored (RGB)
    let labels: [Int32]        // tile id per pixel, -1 where not a pink tile
    let rows: [TileRow]
    let summary: [String: Any]
    let corridorWidth: Double  // rounded like in the summary
}

enum TileCounter {
    typealias RGB = (Int, Int, Int)
    static let palette: [RGB] = [(204, 125, 149), (130, 195, 196), (189, 118, 113),
                                 (152, 118, 194), (133, 137, 197), (215, 202, 144)]
    static let bandNames = ["d65", "d70", "d75", "d80", "unreachable"]
    static let bandColors: [String: RGB] = ["d65": (250, 204, 21), "d70": (249, 115, 22),
                                            "d75": (59, 130, 246), "d80": (239, 68, 68),
                                            "unreachable": (115, 115, 115)]
    /// Same limit as Pillow's decompression-bomb check.
    static let maxPixels = 178_956_970

    static func band(_ depth: Int?) -> String {
        guard let depth = depth else { return "unreachable" }
        if depth < 5 { return "d65" }
        if depth < 9 { return "d70" }
        if depth < 13 { return "d75" }
        return "d80"
    }

    /// Python's round(): halves go to the even number.
    static func pyRound(_ value: Double) -> Int { Int(value.rounded(.toNearestOrEven)) }

    // MARK: - Reading the image

    /// The image's own RGB values, without color management (like Pillow's convert("RGB")).
    static func load(_ data: Data) throws -> RGBImage {
        guard let rep = NSBitmapImageRep(data: data) else {
            throw TileCounterError("This file is not an image that can be read.")
        }
        let width = rep.pixelsWide, height = rep.pixelsHigh
        guard width > 0, height > 0 else { throw TileCounterError("The image is empty.") }
        guard width * height <= maxPixels else {
            throw TileCounterError("The image is too large (\(width) × \(height) pixels).")
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        let samples = rep.samplesPerPixel
        if rep.bitsPerSample == 8, !rep.isPlanar, rep.colorSpace.colorSpaceModel == .rgb,
           samples == 3 || samples == 4, rep.bitsPerPixel == samples * 8, let data = rep.bitmapData {
            let alpha = rep.hasAlpha
            let first = alpha && rep.bitmapFormat.contains(.alphaFirst)
            let premultiplied = alpha && !rep.bitmapFormat.contains(.alphaNonpremultiplied)
            let colorOffset = first ? 1 : 0
            let alphaOffset = first ? 0 : 3
            for y in 0..<height {
                let row = data + y * rep.bytesPerRow
                for x in 0..<width {
                    let source = row + x * samples
                    let target = (y * width + x) * 3
                    let a = alpha ? Int(source[alphaOffset]) : 255
                    for c in 0..<3 {
                        var value = Int(source[colorOffset + c])
                        if premultiplied && a > 0 && a < 255 {
                            value = min(255, Int((Double(value) * 255 / Double(a)).rounded()))
                        }
                        pixels[target + c] = UInt8(value)
                    }
                }
            }
            return RGBImage(width: width, height: height, pixels: pixels)
        }
        // Other formats (16-bit, gray, indexed): draw into an 8-bit RGB buffer.
        guard let image = rep.cgImage else { throw TileCounterError("This image format is not supported.") }
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let buffer = context.data else { throw TileCounterError("This image format is not supported.") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = buffer.bindMemory(to: UInt8.self, capacity: width * height * 4)
        for i in 0..<(width * height) {
            pixels[i * 3] = bytes[i * 4]
            pixels[i * 3 + 1] = bytes[i * 4 + 1]
            pixels[i * 3 + 2] = bytes[i * 4 + 2]
        }
        return RGBImage(width: width, height: height, pixels: pixels)
    }

    // MARK: - Colors

    /// walk: all colored corridors (travel). pink / blue: the two tile colors.
    static func masks(_ image: RGBImage, pink: RGB, blue: RGB) -> (walk: [Bool], pink: [Bool], blue: [Bool]) {
        let count = image.width * image.height
        let colors = [pink, blue] + palette[2...]
        var walk = [Bool](repeating: false, count: count)
        var pinkMask = walk, blueMask = walk
        let targetMean = Double(pink.0 + pink.1 + pink.2) / 3
        let t = (Double(pink.0) - targetMean, Double(pink.1) - targetMean, Double(pink.2) - targetMean)
        let targetNorm = t.0 * t.0 + t.1 * t.1 + t.2 * t.2
        image.pixels.withUnsafeBufferPointer { p in
            for i in 0..<count {
                let r = Int(p[i * 3]), g = Int(p[i * 3 + 1]), b = Int(p[i * 3 + 2])
                // Dark scenery and walls are excluded; bright markers on a path remain floor.
                let isWalk = max(r, g, b) > 85 && r + g + b > 270
                walk[i] = isWalk
                guard isWalk else { continue }
                var closest = 0, best = Int.max, d0 = 0, d1 = 0
                for (k, color) in colors.enumerated() {
                    let dr = r - color.0, dg = g - color.1, db = b - color.2
                    let d = dr * dr + dg * dg + db * db
                    if k == 0 { d0 = d }
                    if k == 1 { d1 = d }
                    if d < best { best = d; closest = k }
                }
                if closest == 0 && d0 <= 3600 {
                    // Pink has blue above green; salmon shading can be close in RGB
                    // distance, so compare the chroma direction with the pink color.
                    let mean = Double(r + g + b) / 3
                    let c = (Double(r) - mean, Double(g) - mean, Double(b) - mean)
                    let agreement = c.0 * t.0 + c.1 * t.1 + c.2 * t.2
                    let norms = ((c.0 * c.0 + c.1 * c.1 + c.2 * c.2) * targetNorm).squareRoot()
                    pinkMask[i] = agreement > norms * 0.97
                } else if closest == 1 && d1 <= 3600 {
                    blueMask[i] = true
                }
            }
        }
        return (walk, pinkMask, blueMask)
    }

    /// Pixels close to a corridor color. Player names are bright too, but not these colors.
    static func mapColored(_ image: RGBImage, pink: RGB, blue: RGB) -> [Bool] {
        let colors = [pink, blue] + palette[2...]
        return image.pixels.withUnsafeBufferPointer { p in
            (0..<image.width * image.height).map { i in
                let r = Int(p[i * 3]), g = Int(p[i * 3 + 1]), b = Int(p[i * 3 + 2])
                return colors.contains { color in
                    let dr = r - color.0, dg = g - color.1, db = b - color.2
                    return dr * dr + dg * dg + db * db <= 2025
                }
            }
        }
    }

    /// Discard tiny color-blending artifacts, not whole corridor-sized patches.
    static func removeSpecks(_ mask: [Bool], width: Int, height: Int, minimumArea: Double) -> [Bool] {
        var cleaned = [Bool](repeating: false, count: mask.count)
        var seen = [Bool](repeating: false, count: mask.count)
        var component: [Int] = []
        for start in 0..<mask.count where mask[start] && !seen[start] {
            seen[start] = true
            component.removeAll(keepingCapacity: true)
            component.append(start)
            var head = 0
            while head < component.count {
                let p = component[head]; head += 1
                let x = p % width, y = p / width
                for (nx, ny) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
                where nx >= 0 && nx < width && ny >= 0 && ny < height {
                    let q = ny * width + nx
                    if mask[q] && !seen[q] { seen[q] = true; component.append(q) }
                }
            }
            if Double(component.count) >= minimumArea {
                for p in component { cleaned[p] = true }
            }
        }
        return cleaned
    }

    // MARK: - Grid

    /// Find recurring narrow corridor centers, then fit a regular maze grid.
    /// rows × length cells; cell(r, i) is the walk value at position i of row r.
    static func detectAxis(rows: Int, length: Int, cell: (Int, Int) -> Bool) throws -> ([Int], Double) {
        func forEachRun(_ r: Int, _ body: (Int, Int) -> Void) {
            var start = -1
            for i in 0...length {
                let on = i < length && cell(r, i)
                if on && start < 0 { start = i }
                if !on && start >= 0 { body(start, i); start = -1 }
            }
        }
        var widths: [Int: Int] = [:], firstSeen: [Int] = []
        for r in 0..<rows {
            forEachRun(r) { start, end in
                let w = end - start
                guard w >= 4 else { return }
                if widths[w] == nil { firstSeen.append(w) }
                widths[w, default: 0] += 1
            }
        }
        guard !firstSeen.isEmpty else {
            throw TileCounterError("No corridors found. Use a clear, uncropped colored map.")
        }
        // Most common width; on a tie the one seen first (like Counter.most_common).
        var width = firstSeen[0]
        for w in firstSeen where widths[w]! > widths[width]! { width = w }
        var centers: [Int: Int] = [:]
        let tolerance = max(2, Double(width) * 0.12)
        for r in 0..<rows {
            forEachRun(r) { start, end in
                if Double(abs(end - start - width)) <= tolerance {
                    centers[pyRound(Double(start + end - 1) / 2), default: 0] += 1
                }
            }
        }
        var clusters: [[Int]] = []
        let join = max(2, Double(width) * 0.18)
        for position in centers.keys.sorted() {
            if let last = clusters.last?.last, Double(position - last) <= join {
                clusters[clusters.count - 1].append(position)
            } else {
                clusters.append([position])
            }
        }
        var positions: [Double] = []
        for cluster in clusters {
            let support = cluster.reduce(0) { $0 + centers[$1]! }
            if Double(support) >= max(5, Double(rows) * 0.02) {
                positions.append(Double(cluster.reduce(0) { $0 + $1 * centers[$1]! }) / Double(support))
            }
        }
        guard positions.count >= 3 else {
            throw TileCounterError("Cannot detect the grid. Use a clear, uncropped colored map.")
        }
        let gaps = zip(positions.dropFirst(), positions).map { $0 - $1 }.sorted()
        var pitch = gaps.count % 2 == 1 ? gaps[gaps.count / 2]
            : (gaps[gaps.count / 2 - 1] + gaps[gaps.count / 2]) / 2
        var origin = positions[0]
        for _ in 0..<3 {
            var xs: [Double] = [], ys: [Double] = []
            for p in positions {
                let index = ((p - origin) / pitch).rounded(.toNearestOrEven)
                if abs(p - (origin + index * pitch)) < pitch * 0.18 { xs.append(index); ys.append(p) }
            }
            guard xs.count >= 3 else {
                throw TileCounterError("The map does not appear to have a regular, axis-aligned grid.")
            }
            // Least-squares line: position = origin + index * pitch.
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            var sxy = 0.0, sxx = 0.0
            for (x, y) in zip(xs, ys) { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx) }
            guard sxx > 0, sxy / sxx > 0 else {
                throw TileCounterError("The map does not appear to have a regular, axis-aligned grid.")
            }
            pitch = sxy / sxx
            origin = my - pitch * mx
        }
        let count = pyRound((positions.last! - origin) / pitch) + 1
        return ((0..<max(0, count)).map { pyRound(origin + Double($0) * pitch) }, pitch)
    }

    /// Trace centerlines only along connected, visible, orthogonal corridors.
    /// Points are pixel indices (y * width + x). colored: pixels in a corridor color.
    static func corridorGraph(_ walk: [Bool], colored: [Bool], width imageWidth: Int, height: Int,
                              xs: [Int], ys: [Int], corridor: Double) -> [Int: Set<Int>] {
        let side = Int(corridor * 0.3)
        func openSpot(_ x: Int, _ y: Int) -> Bool {
            guard 1 <= x, x < imageWidth - 1, 1 <= y, y < height - 1 else { return false }
            var on = 0
            for dy in -1...1 { for dx in -1...1 where walk[(y + dy) * imageWidth + x + dx] { on += 1 } }
            return Double(on) / 9 >= 0.6
        }
        // Look around the center too: an icon (like the player dot) can cover it.
        var nodes = Set<Int>()
        for y in ys where 0 <= y && y < height {
            for x in xs where 0 <= x && x < imageWidth {
                let open = (-side...side).contains { dy in
                    (-side...side).contains { dx in openSpot(x + dx, y + dy) }
                }
                if open { nodes.insert(y * imageWidth + x) }
            }
        }
        var graph: [Int: Set<Int>] = [:]
        for p in nodes { graph[p] = [] }
        func join(_ points: [Int]) {
            for (a, b) in zip(points, points.dropFirst()) {
                graph[a, default: []].insert(b)
                graph[b, default: []].insert(a)
            }
        }
        let maxGap = Int(corridor * 0.4)
        func floor(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && x < imageWidth && y >= 0 && y < height && walk[y * imageWidth + x]
        }
        let along = Int(corridor * 0.35), across = Int(corridor * 0.5)
        func showsFloor(_ x: Int, _ y: Int, _ ex: Int, _ ey: Int) -> Bool {
            // A player name can cross the wall between two cells, and its letters look
            // like floor. A real passage also shows some corridor color around them.
            let cx = (x + ex) / 2, cy = (y + ey) / 2
            let rx = y == ey ? along : across, ry = y == ey ? across : along
            var on = 0, size = 0
            for py in max(0, cy - ry)..<min(height, cy + ry + 1) {
                for px in max(0, cx - rx)..<min(imageWidth, cx + rx + 1) {
                    size += 1
                    if colored[py * imageWidth + px] { on += 1 }
                }
            }
            return Double(on) >= Double(size) * 0.08
        }
        for (j, y) in ys.enumerated() {
            for (i, x) in xs.enumerated() where nodes.contains(y * imageWidth + x) {
                var ends: [(Int, Int)] = []
                if i + 1 < xs.count { ends.append((xs[i + 1], y)) }
                if j + 1 < ys.count { ends.append((x, ys[j + 1])) }
                for (ex, ey) in ends where nodes.contains(ey * imageWidth + ex) && showsFloor(x, y, ex, ey) {
                    let dx = ex != x ? 1 : 0, dy = ey != y ? 1 : 0
                    let length = max(ex - x, ey - y)
                    guard length >= 0 else { continue }
                    let points = (0...length).map { (y + $0 * dy) * imageWidth + x + $0 * dx }
                    // A wall (about one corridor width thick) blocks the connection.
                    // Short gaps are player names or icons drawn over the floor.
                    // An icon (like the player dot) can cover the middle of the floor,
                    // so one open line beside the middle is enough. A wall blocks all.
                    let open = (-side...side).contains { offset in
                        var gap = 0, longest = 0
                        for k in 0...length {
                            gap = floor(x + k * dx + offset * dy, y + k * dy + offset * dx) ? 0 : gap + 1
                            longest = max(longest, gap)
                        }
                        return longest <= maxGap
                    }
                    if open { join(points) }
                }
            }
        }
        // Include the half-width of floor beyond a dead-end center.
        let reach = Int((corridor / 2).rounded(.up))
        for p in Array(graph.keys) {
            guard let next = graph[p], next.count == 1, let q = next.first else { continue }
            let px = p % imageWidth, py = p / imageWidth
            let dx = px - q % imageWidth, dy = py - q / imageWidth
            var points = [p]
            if reach >= 1 {
                for k in 1...reach {
                    let x = px + dx * k, y = py + dy * k
                    guard x >= 0, x < imageWidth, y >= 0, y < height, walk[y * imageWidth + x] else { break }
                    points.append(y * imageWidth + x)
                }
            }
            join(points)
        }
        return graph
    }

    struct Tile { let kind: Int; let x: Int; let y: Int; var depth: Int? }

    /// One tile per maze cell: a junction plus half of each passage around it.
    /// Depth is the number of tiles walked from the nearest light-blue tile.
    static func partitionTiles(_ graph: [Int: Set<Int>], pink: [Bool], blue: [Bool], floor: [Bool],
                               width: Int, height: Int, xs: [Int], ys: [Int]) throws -> ([Int32], [Tile]) {
        func lookup(_ centers: [Int], _ size: Int) -> [Int] {
            // For each pixel: how many borders (halfway between centers) lie before it.
            let borders = zip(centers.dropFirst(), centers).map { Double($0 + $1) / 2 }
            return (0..<size).map { v in borders.reduce(0) { $0 + ($1 < Double(v) ? 1 : 0) } }
        }
        let ix = lookup(xs, width), iy = lookup(ys, height)
        let cellCount = xs.count * ys.count
        var pinkCount = [Int](repeating: 0, count: cellCount)
        var blueCount = pinkCount, floorCount = pinkCount
        var cell = [Int](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let c = iy[y] * xs.count + ix[x]
                cell[i] = c
                if pink[i] { pinkCount[c] += 1 }
                if blue[i] { blueCount[c] += 1 }
                if floor[i] { floorCount[c] += 1 }
            }
        }
        var tileOfCell = [Int](repeating: -1, count: cellCount)
        var tiles: [Tile] = []
        for y in ys {
            for x in xs where graph[y * width + x] != nil {
                let c = iy[y] * xs.count + ix[x]
                let other = floorCount[c] - pinkCount[c] - blueCount[c]
                // The cell takes its most common floor color, so a few pink-looking
                // pixels inside a red (salmon) or other corridor do not make a pink tile.
                let kind = pinkCount[c] > max(blueCount[c], other) ? 1 : blueCount[c] > other ? 2 : 0
                tileOfCell[c] = tiles.count
                tiles.append(Tile(kind: kind, x: x, y: y, depth: nil))
            }
        }
        let tileMap = cell.map { Int32(tileOfCell[$0]) }
        var adjacency = [Set<Int>](repeating: [], count: tiles.count)
        for (p, neighbors) in graph {
            let a = Int(tileMap[p])
            for q in neighbors {
                let b = Int(tileMap[q])
                if a >= 0 && b >= 0 && a != b { adjacency[a].insert(b); adjacency[b].insert(a) }
            }
        }
        var queue = tiles.indices.filter { tiles[$0].kind == 2 }
        guard !queue.isEmpty else { throw TileCounterError("No light-blue tiles were detected on the corridor grid.") }
        for i in queue { tiles[i].depth = 0 }
        var head = 0
        while head < queue.count {
            let a = queue[head]; head += 1
            for b in adjacency[a].sorted() where tiles[b].depth == nil {
                tiles[b].depth = tiles[a].depth! + 1
                queue.append(b)
            }
        }
        return (tileMap, tiles)
    }

    // MARK: - Map panel

    /// Box (x0, y0, x1, y1) of the black map panel inside a full game screenshot.
    /// The maze walls, background and colored corridors are one large connected area.
    static func mapRegion(_ image: RGBImage) -> (Int, Int, Int, Int) {
        let fullW = image.width, fullH = image.height
        let step = max(1, min(fullW, fullH) / 200)
        let w = (fullW + step - 1) / step, h = (fullH + step - 1) / step
        var brightness = [Int](repeating: 0, count: w * h)
        var corridor = [Bool](repeating: false, count: w * h)
        var histogram = [Int](repeating: 0, count: 40)
        for y in 0..<h {
            for x in 0..<w {
                let p = ((y * step) * fullW + x * step) * 3
                let r = Int(image.pixels[p]), g = Int(image.pixels[p + 1]), b = Int(image.pixels[p + 2])
                let value = r + g + b
                brightness[y * w + x] = value
                corridor[y * w + x] = max(r, g, b) > 85 && value > 270
                if value < 40 { histogram[value] += 1 }
            }
        }
        // The map's own black is the most common very dark color.
        var black = 0
        if let top = histogram.max(), top > 0 { black = histogram.firstIndex(of: top)! }
        // Corridors count too: a large glow on the map makes the walls under it
        // lighter than black, and the corridors still join those walls to the map.
        let dark = (0..<(w * h)).map { brightness[$0] <= black + 10 || corridor[$0] }
        var seen = [Bool](repeating: false, count: w * h)
        var areas: [(Int, Int, Int, Int, Int)] = []
        var queue: [Int] = []
        for start in 0..<(w * h) where dark[start] && !seen[start] {
            seen[start] = true
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            var head = 0
            var x0 = start % w, y0 = start / w, x1 = x0, y1 = y0
            while head < queue.count {
                let p = queue[head]; head += 1
                let x = p % w, y = p / w
                x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y)
                for (nx, ny) in [(x, y + 1), (x, y - 1), (x + 1, y), (x - 1, y)]
                where nx >= 0 && nx < w && ny >= 0 && ny < h {
                    let q = ny * w + nx
                    if dark[q] && !seen[q] { seen[q] = true; queue.append(q) }
                }
            }
            areas.append((queue.count, x0, y0, x1 + 1, y1 + 1))
        }
        guard !areas.isEmpty else { return (0, 0, fullW, fullH) }
        // Largest first (ties broken like Python's tuple sort).
        areas.sort { a, b in
            if a.0 != b.0 { return a.0 > b.0 }
            if a.1 != b.1 { return a.1 > b.1 }
            if a.2 != b.2 { return a.2 > b.2 }
            if a.3 != b.3 { return a.3 > b.3 }
            return a.4 > b.4
        }
        var (_, x0, y0, x1, y1) = areas[0]
        func linedUp(_ a0: Int, _ a1: Int, _ b0: Int, _ b1: Int) -> Bool {
            Double(min(a1, b1) - max(a0, b0)) >= Double(a1 - a0) * 0.8
        }
        func touching(_ a0: Int, _ a1: Int, _ b0: Int, _ b1: Int) -> Bool { max(a0, b0) - min(a1, b1) <= 2 }
        // A glow can split the map's dark area. Join a large piece only when it
        // touches the map and lines up with it along one side.
        var joined = true
        while joined {
            joined = false
            for (size, ax0, ay0, ax1, ay1) in areas.dropFirst() {
                if Double(size) < Double(areas[0].0) * 0.05 || (ax0 >= x0 && ay0 >= y0 && ax1 <= x1 && ay1 <= y1) {
                    continue
                }
                if (linedUp(ay0, ay1, y0, y1) && touching(ax0, ax1, x0, x1))
                    || (linedUp(ax0, ax1, x0, x1) && touching(ay0, ay1, y0, y1)) {
                    x0 = min(x0, ax0); y0 = min(y0, ay0); x1 = max(x1, ax1); y1 = max(y1, ay1)
                    joined = true
                }
            }
        }
        let box = (x0 * step, y0 * step, min(fullW, x1 * step), min(fullH, y1 * step))
        // A tiny dark area is not the map; keep the whole image then.
        if Double((box.2 - box.0) * (box.3 - box.1)) < Double(fullW * fullH) * 0.1 {
            return (0, 0, fullW, fullH)
        }
        return box
    }

    static func crop(_ image: RGBImage, _ box: (Int, Int, Int, Int)) -> RGBImage {
        let (x0, y0, x1, y1) = box
        if x0 == 0 && y0 == 0 && x1 == image.width && y1 == image.height { return image }
        var pixels: [UInt8] = []
        pixels.reserveCapacity((x1 - x0) * (y1 - y0) * 3)
        for y in y0..<y1 {
            let start = (y * image.width + x0) * 3
            pixels += image.pixels[start..<(start + (x1 - x0) * 3)]
        }
        return RGBImage(width: x1 - x0, height: y1 - y0, pixels: pixels)
    }

    // MARK: - Whole analysis

    static func analyze(_ input: RGBImage, pink: RGB = palette[0], blue: RGB = palette[1]) throws -> TileResult {
        // Full game screenshots: work on the map panel only, not the game UI.
        let image = crop(input, mapRegion(input))
        let width = image.width, height = image.height
        let found = masks(image, pink: pink, blue: blue)
        let walk = found.walk
        var pinkMask = found.pink, blueMask = found.blue
        guard pinkMask.contains(true) else { throw TileCounterError("No bright-pink pixels found. Check the map.") }
        guard blueMask.contains(true) else { throw TileCounterError("No light-blue pixels found. Check the map.") }
        let (xs, pitchX) = try detectAxis(rows: height, length: width) { r, i in walk[r * width + i] }
        let (ys, pitchY) = try detectAxis(rows: width, length: height) { r, i in walk[i * width + r] }
        let corridor = (pitchX + pitchY) / 4
        let rawPink = pinkMask.reduce(0) { $0 + ($1 ? 1 : 0) }
        pinkMask = removeSpecks(pinkMask, width: width, height: height, minimumArea: corridor * corridor * 0.2)
        blueMask = removeSpecks(blueMask, width: width, height: height, minimumArea: corridor * corridor * 0.2)
        let graph = corridorGraph(walk, colored: mapColored(image, pink: pink, blue: blue), width: width, height: height, xs: xs, ys: ys, corridor: corridor)
        guard !graph.isEmpty else { throw TileCounterError("No corridor centerlines found. Check the map.") }
        let (tileMap, tiles) = try partitionTiles(graph, pink: pinkMask, blue: blueMask, floor: walk,
                                                  width: width, height: height, xs: xs, ys: ys)
        var labels = [Int32](repeating: -1, count: width * height)
        for i in 0..<labels.count where pinkMask[i] && tileMap[i] >= 0 && tiles[Int(tileMap[i])].kind == 1 {
            labels[i] = tileMap[i]
        }
        // Pink slivers inside a mostly light-blue cell join the pink tile they touch.
        var queue = labels.indices.filter { labels[$0] >= 0 }
        var head = 0
        while head < queue.count {
            let p = queue[head]; head += 1
            let x = p % width, y = p / width
            for (nx, ny) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
            where nx >= 0 && nx < width && ny >= 0 && ny < height {
                let q = ny * width + nx
                if pinkMask[q] && labels[q] == -1 { labels[q] = labels[p]; queue.append(q) }
            }
        }
        let pinkTiles = tiles.indices.filter { tiles[$0].kind == 1 }
            .sorted { (tiles[$0].y, tiles[$0].x) < (tiles[$1].y, tiles[$1].x) }
        guard !pinkTiles.isEmpty else { throw TileCounterError("Pink corridors did not intersect the detected grid.") }
        var counts: [String: Int] = [:]
        for name in bandNames { counts[name] = 0 }
        var colorOfTile = [RGB?](repeating: nil, count: tiles.count)
        var rows: [TileRow] = []
        for (number, id) in pinkTiles.enumerated() {
            let tile = tiles[id], name = band(tile.depth)
            counts[name]! += 1
            colorOfTile[id] = bandColors[name]!
            rows.append(TileRow(tile: number + 1, depth: tile.depth, category: name, x: tile.x, y: tile.y))
        }
        var colored = image.pixels
        var stray = 0
        for i in 0..<labels.count {
            if labels[i] >= 0, let color = colorOfTile[Int(labels[i])] {
                colored[i * 3] = UInt8(color.0); colored[i * 3 + 1] = UInt8(color.1); colored[i * 3 + 2] = UInt8(color.2)
            } else if pinkMask[i] {
                // Pink-looking pixels in red or other cells that do not touch a pink tile.
                stray += 1
            }
        }
        func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        let keptPink = pinkMask.reduce(0) { $0 + ($1 ? 1 : 0) }
        let summary: [String: Any] = [
            "counts": counts, "total_pink_tiles": pinkTiles.count,
            "grid_pitch_pixels": [round3(pitchX), round3(pitchY)],
            "first_junction_center": [xs.first ?? 0, ys.first ?? 0],
            "corridor_width_pixels": round3(corridor),
            "ignored_pink_speck_pixels": rawPink - keptPink + stray,
            "method": "One tile per maze cell (junction plus half of each passage); multi-source tile-graph BFS.",
            "ranges": ["d65": "1-4", "d70": "5-8", "d75": "9-12", "d80": "13+"],
            "note": "Tile boundaries are estimated from the image.",
        ]
        return TileResult(width: width, height: height, colored: colored, labels: labels, rows: rows,
                          summary: summary, corridorWidth: round3(corridor))
    }

    // MARK: - Pictures

    static func cgImage(_ rgb: [UInt8], width: Int, height: Int) -> CGImage {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = rgb[i * 3]; rgba[i * 4 + 1] = rgb[i * 3 + 1]; rgba[i * 4 + 2] = rgb[i * 3 + 2]
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// The colored map with lines between tiles and each tile's depth on it.
    /// Small maps are drawn at twice their size so the numbers stay readable.
    static func numberedImage(_ result: TileResult) -> NSImage {
        let w = result.width, h = result.height, labels = result.labels
        let scale = max(w, h) <= 1600 ? 2 : 1
        var colored = result.colored
        // A border pixel is where two different pink tiles meet.
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, a = labels[i]
                guard a >= 0 else { continue }
                let left = x > 0 ? labels[i - 1] : -1, up = y > 0 ? labels[i - w] : -1
                if (left >= 0 && left != a) || (up >= 0 && up != a) {
                    colored[i * 3] = 30; colored[i * 3 + 1] = 30; colored[i * 3 + 2] = 30
                }
            }
        }
        let W = w * scale, H = h * scale
        var big = [UInt8](repeating: 0, count: W * H * 3)
        for y in 0..<H {
            for x in 0..<W {
                let s = ((y / scale) * w + x / scale) * 3, t = (y * W + x) * 3
                big[t] = colored[s]; big[t + 1] = colored[s + 1]; big[t + 2] = colored[s + 2]
            }
        }
        let base = cgImage(big, width: W, height: H)
        let rep = NSBitmapImageRep(cgImage: base)
        let corridor = result.corridorWidth * Double(scale)
        let size = Double(Int(min(28, max(11, corridor * 0.55))))
        let stroke = Double(max(1, Int(corridor * 0.06)))
        let font = NSFont.systemFont(ofSize: size, weight: .medium)
        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            // Round corners on the outline, so sharp glyph corners get no spikes.
            context.cgContext.setLineJoin(.round)
            for row in result.rows {
                let text = (row.depth.map(String.init) ?? "?") as NSString
                let outline: [NSAttributedString.Key: Any] = [.font: font, .strokeColor: NSColor.black,
                                                               .strokeWidth: stroke * 2 / size * 100]
                let fill: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
                let box = text.size(withAttributes: fill)
                // Center the text on the tile (the bitmap's y axis points up).
                let point = NSPoint(x: Double(row.x * scale) - box.width / 2,
                                    y: Double(H - row.y * scale) - box.height / 2)
                text.draw(at: point, withAttributes: outline)
                text.draw(at: point, withAttributes: fill)
            }
            context.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: W, height: H))
        image.addRepresentation(rep)
        return image
    }
}

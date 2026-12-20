import AppKit

// Command-line front end for TileCounter.swift, used by the tests.
// Usage: tilecount IMAGE [COLORED.png] [LABELS.bin] [NUMBERED.png]
// Prints the summary and the tile rows as JSON. The optional files are the
// recolored map (no numbers), the tile id of each pixel (int32), and the numbered map.
let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("Usage: tilecount IMAGE [COLORED.png] [LABELS.bin] [NUMBERED.png]\n".data(using: .utf8)!)
    exit(2)
}
func png(_ image: CGImage) -> Data { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])! }
do {
    let input = args[1] == "-" ? FileHandle.standardInput.readDataToEndOfFile()
        : try Data(contentsOf: URL(fileURLWithPath: args[1]))
    let result = try TileCounter.analyze(TileCounter.load(input))
    if args.count > 2 {
        try png(TileCounter.cgImage(result.colored, width: result.width, height: result.height))
            .write(to: URL(fileURLWithPath: args[2]))
    }
    if args.count > 3 {
        try result.labels.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(fileURLWithPath: args[3]))
    }
    if args.count > 4 {
        let image = TileCounter.numberedImage(result)
        let rep = image.representations.first as! NSBitmapImageRep
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[4]))
    }
    let rows = result.rows.map { ["tile": $0.tile, "depth": $0.depth as Any? ?? NSNull(), "category": $0.category,
                                  "x": $0.x, "y": $0.y] as [String: Any] }
    let json = try JSONSerialization.data(withJSONObject: ["summary": result.summary, "rows": rows,
                                                            "size": [result.width, result.height]],
                                          options: [.sortedKeys])
    FileHandle.standardOutput.write(json)
    print()
} catch {
    FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(1)
}

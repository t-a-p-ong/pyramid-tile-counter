import AppKit

// Nothing is saved: the dropped image goes to uzone_map.py on standard input,
// and the colored map and counts come back on standard output as JSON.

final class MapDropView: NSView {
    var onDrop: ((Data, String) -> Void)?
    var onError: ((String) -> Void)?
    var busy = false
    private var importing = false
    private let importQueue = OperationQueue()
    let imageView = NSImageView()
    let prompt = NSTextField(labelWithString: "Drop your map here")
    let hint = NSTextField(labelWithString: "PNG, JPG, WEBP, BMP, or TIFF")
    private var highlighted = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        var acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .png, .tiff,
            NSPasteboard.PasteboardType("NSFilenamesPboardType")]
        acceptedTypes += NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes(acceptedTypes)
        wantsLayer = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.isEditable = false
        imageView.unregisterDraggedTypes()
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentHuggingPriority(.defaultLow, for: .vertical)
        imageView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        prompt.font = .systemFont(ofSize: 25, weight: .medium)
        prompt.alignment = .center
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        for view in [prompt, hint] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            prompt.centerXAnchor.constraint(equalTo: centerXAnchor),
            prompt.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -14),
            hint.centerXAnchor.constraint(equalTo: centerXAnchor),
            hint.topAnchor.constraint(equalTo: prompt.bottomAnchor, constant: 12),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The full-size NSImageView and labels are display-only. Let this view
        // receive native drag events even when the pointer is over those children.
        return super.hitTest(point) == nil ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 2, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 15, yRadius: 15)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        (highlighted ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = highlighted ? 3 : 1.5
        if imageView.image == nil { path.setLineDash([7, 5], count: 2, phase: 0) }
        path.stroke()
    }

    func droppedURL(_ pasteboard: NSPasteboard) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        var urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        if urls.isEmpty,
           let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            urls = paths.map { URL(fileURLWithPath: $0) }
        }
        guard urls.count == 1 else { return nil }
        let allowed = ["png", "jpg", "jpeg", "webp", "bmp", "tif", "tiff"]
        return allowed.contains(urls[0].pathExtension.lowercased()) ? urls[0] : nil
    }

    func canReceive(_ pasteboard: NSPasteboard) -> Bool {
        if droppedURL(pasteboard) != nil { return true }
        if pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) { return true }
        return pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    @discardableResult
    func receive(_ pasteboard: NSPasteboard) -> Bool {
        guard !busy && !importing else { return false }
        do {
            if let url = droppedURL(pasteboard) {
                onDrop?(try Data(contentsOf: url), url.lastPathComponent)
                return true
            }
            if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
               promises.count == 1 {
                // A file promise (Photos, browsers) can only be delivered as a file, so
                // receive it in a private temporary folder, read it, and delete it at once.
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("UzoneDroppedImages", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                importing = true
                promises[0].receivePromisedFiles(atDestination: directory, options: [:], operationQueue: importQueue) { [weak self] url, error in
                    let data = error == nil ? try? Data(contentsOf: url) : nil
                    try? FileManager.default.removeItem(at: directory)
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.importing = false
                        if let data = data { self.onDrop?(data, url.lastPathComponent) }
                        else { self.onError?(error?.localizedDescription ?? "The dropped image could not be read.") }
                    }
                }
                return true
            }
            if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
                onDrop?(data, "Dropped map")
                return true
            }
        } catch { onError?(error.localizedDescription) }
        return false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlighted = !busy && !importing && canReceive(sender.draggingPasteboard)
        return highlighted ? .copy : []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return draggingEntered(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        return !busy && !importing && canReceive(sender.draggingPasteboard)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        return receive(sender.draggingPasteboard)
    }
}

#if UZONE_DROP_TEST
// Native pointer-drag fixture, compiled only into the development test build.
final class DragFixture: NSView, NSDraggingSource {
    let sourceURL: URL
    let rawImage: Bool
    init(frame: NSRect, url: URL, image: Bool) {
        sourceURL = url
        rawImage = image
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        (rawImage ? "DRAG IMAGE" : "DRAG FILE").draw(at: NSPoint(x: 8, y: 10), withAttributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white])
    }
    override func mouseDown(with event: NSEvent) {
        let item: NSDraggingItem
        if rawImage {
            let writer = NSPasteboardItem()
            writer.setData(try! Data(contentsOf: sourceURL), forType: .png)
            item = NSDraggingItem(pasteboardWriter: writer)
        } else { item = NSDraggingItem(pasteboardWriter: sourceURL as NSURL) }
        item.setDraggingFrame(bounds, contents: NSImage(contentsOf: sourceURL))
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
#endif

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    let dropView = MapDropView(frame: .zero)
    let status = NSTextField(labelWithString: "Ready for a map")
    let counts = NSTextField(labelWithString: "d65: 1–4 tiles   •   d70: 5–8   •   d75: 9–12   •   d80: 13+")
    let spinner = NSProgressIndicator()
    var testInput: String?
    var testReport: String?

    func argument(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        testInput = argument("--test-drop")
        testReport = argument("--test-report")
        // Optional development-only smoke configuration; absent from the delivered app.
        if let url = Bundle.main.url(forResource: "DropTest", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] {
            testInput = testInput ?? config["input"]
            testReport = testReport ?? config["report"]
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Pyramid Tile Counter"
        window.minSize = NSSize(width: 680, height: 650)
        window.delegate = self
        window.center()
        let root = NSView()
        window.contentView = root
        let title = NSTextField(labelWithString: "Pyramid Tile Counter")
        title.font = .systemFont(ofSize: 27, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Drag a map into the window. Results are shown here only and are not saved.")
        subtitle.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 13, weight: .medium)
        status.lineBreakMode = .byTruncatingMiddle
        counts.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let statusRow = NSStackView(views: [spinner, status])
        statusRow.spacing = 8
        statusRow.alignment = .centerY
        let note = NSTextField(labelWithString: "Tile boundaries are estimated. Straight tiles use rectangular proportions.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        for view in [title, subtitle, dropView, statusRow, counts, note] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 7),
            dropView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            dropView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            dropView.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 20),
            statusRow.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: dropView.trailingAnchor),
            statusRow.topAnchor.constraint(equalTo: dropView.bottomAnchor, constant: 15),
            statusRow.heightAnchor.constraint(equalToConstant: 20),
            dropView.heightAnchor.constraint(greaterThanOrEqualToConstant: 280),
            counts.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            counts.topAnchor.constraint(equalTo: statusRow.bottomAnchor, constant: 10),
            counts.heightAnchor.constraint(equalToConstant: 20),
            note.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            note.topAnchor.constraint(equalTo: counts.bottomAnchor, constant: 12),
            note.heightAnchor.constraint(equalToConstant: 14),
            note.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])
        dropView.onDrop = { [weak self] data, name in self?.process(data, name: name) }
        dropView.onError = { [weak self] message in self?.fail(message) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
#if UZONE_DROP_TEST
        if let input = testInput {
            for (offset, raw) in [(0, false), (105, true)] {
                let view = DragFixture(frame: NSRect(x: 620 + offset, y: 740, width: 100, height: 35),
                                       url: URL(fileURLWithPath: input), image: raw)
                root.addSubview(view)
            }
        }
#else
        if let input = testInput {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let pasteboard = NSPasteboard(name: .init("UzoneMapSmokeTest.\(UUID().uuidString)"))
                pasteboard.writeObjects([URL(fileURLWithPath: input) as NSURL])
                if !self.dropView.receive(pasteboard) {
                    self.writeTestReport(["ok": false, "error": "Drop was rejected"])
                }
            }
        }
#endif
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, urls.count == 1 else { return }
        let open = {
            do { self.process(try Data(contentsOf: url), name: url.lastPathComponent) }
            catch { self.fail(error.localizedDescription) }
        }
        if window == nil { DispatchQueue.main.async(execute: open) } else { open() }
    }

    func process(_ input: Data, name: String) {
        guard !dropView.busy else { return }
        dropView.busy = true
        spinner.startAnimation(nil)
        status.stringValue = "Processing \(name)…"
        counts.stringValue = "Finding corridors and rectangular tiles…"
        let resources = Bundle.main.resourceURL!
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard let python = self.findPython(resources) else {
                    throw NSError(domain: "Uzone", code: 1, userInfo: [NSLocalizedDescriptionKey:
                        "Python 3 with numpy and Pillow was not found on this Mac.\n\nInstall them in Terminal with:\npython3 -m pip install numpy Pillow"])
                }
                let task = Process()
                task.executableURL = URL(fileURLWithPath: python)
                task.arguments = [resources.appendingPathComponent("uzone_map.py").path, "-"]
                var environment = ProcessInfo.processInfo.environment
                environment["PYTHONDONTWRITEBYTECODE"] = "1"
                task.environment = environment
                let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
                task.standardInput = stdin
                task.standardOutput = stdout
                task.standardError = stderr
                try task.run()
                // Feed the image and drain both outputs at once so no pipe fills up.
                let group = DispatchGroup()
                var log = Data()
                DispatchQueue.global().async(group: group) {
                    // The throwing write returns an error instead of crashing
                    // when Python exits before it has read the whole image.
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                }
                DispatchQueue.global().async(group: group) {
                    log = stderr.fileHandleForReading.readDataToEndOfFile()
                }
                let output = stdout.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                task.waitUntilExit()
                guard task.terminationStatus == 0 else {
                    throw NSError(domain: "Uzone", code: Int(task.terminationStatus),
                                  userInfo: [NSLocalizedDescriptionKey: String(decoding: log, as: UTF8.self)])
                }
                let result = try JSONSerialization.jsonObject(with: output) as? [String: Any] ?? [:]
                guard let summary = result["summary"] as? [String: Any],
                      let encoded = result["image"] as? String,
                      let png = Data(base64Encoded: encoded),
                      let image = NSImage(data: png) else {
                    throw NSError(domain: "Uzone", code: 2, userInfo: [NSLocalizedDescriptionKey:
                        "The map was processed, but the result could not be read."])
                }
                DispatchQueue.main.async { self.finish(name, image: image, summary: summary) }
            } catch {
                DispatchQueue.main.async { self.fail(error.localizedDescription) }
            }
        }
    }

    private var python: String?

    /// The first Python 3 that can import numpy and Pillow: the one in runtime.json
    /// (the Python that built the app), then the usual install places.
    func findPython(_ resources: URL) -> String? {
        if let python = python { return python }
        var candidates: [String] = []
        if let data = try? Data(contentsOf: resources.appendingPathComponent("runtime.json")),
           let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
           let configured = config["python"] {
            candidates.append(configured)
        }
        candidates += ["/opt/homebrew/bin/python3", "/usr/local/bin/python3",
                       "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
                       "/usr/bin/python3"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let check = Process()
            check.executableURL = URL(fileURLWithPath: path)
            check.arguments = ["-c", "import numpy, PIL"]
            check.standardOutput = FileHandle.nullDevice
            check.standardError = FileHandle.nullDevice
            guard (try? check.run()) != nil else { continue }
            check.waitUntilExit()
            if check.terminationStatus == 0 {
                python = path
                return path
            }
        }
        return nil
    }

    func finish(_ name: String, image: NSImage, summary: [String: Any]) {
        dropView.imageView.image = image
        dropView.imageView.unregisterDraggedTypes()
        dropView.prompt.isHidden = true
        dropView.hint.isHidden = true
        dropView.needsDisplay = true
        dropView.busy = false
        spinner.stopAnimation(nil)
        let total = summary["total_pink_tiles"] as? Int ?? 0
        let values = summary["counts"] as? [String: Int] ?? [:]
        status.stringValue = "\(name) — \(total) estimated pink tiles. Drop another map to continue."
        counts.stringValue = ["d65", "d70", "d75", "d80"].map { "\($0): \(values[$0] ?? 0)" }.joined(separator: "     •     ")
        let unreachable = values["unreachable"] ?? 0
        if unreachable > 0 { counts.stringValue += "     •     Unreachable: \(unreachable)" }
        writeTestReport(["ok": true, "summary": summary])
    }

    func fail(_ message: String) {
        dropView.busy = false
        spinner.stopAnimation(nil)
        status.stringValue = "Could not process that image. Drop another map to try again."
        counts.stringValue = "Use a clear map with colored corridors and dark walls."
        writeTestReport(["ok": false, "error": message])
        if testReport == nil {
            let alert = NSAlert()
            alert.messageText = "Could not process this map"
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
        }
    }

    func writeTestReport(_ report: [String: Any]) {
        guard let path = testReport, let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return true }
}

// Writing to a pipe whose reader has exited must not kill the app.
signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
let menu = NSMenu()
let appMenuItem = NSMenuItem()
menu.addItem(appMenuItem)
let appMenu = NSMenu()
appMenu.addItem(withTitle: "Quit Pyramid Tile Counter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appMenuItem.submenu = appMenu
app.mainMenu = menu
app.run()

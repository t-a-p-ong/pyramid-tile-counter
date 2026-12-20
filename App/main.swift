import AppKit

// The app window. The tile counting itself is in TileCounter.swift.
// Nothing is saved: the dropped image is read in memory and the result is only shown.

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
    func receive(_ pasteboard: NSPasteboard, imageName: String = "Dropped map") -> Bool {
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
                onDrop?(data, imageName)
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

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    var window: NSWindow!
    let dropView = MapDropView(frame: .zero)
    let status = NSTextField(labelWithString: "Ready for a map")
    let counts = NSTextField(labelWithString: "d65: 1–4 tiles   •   d70: 5–8   •   d75: 9–12   •   d80: 13+")
    let spinner = NSProgressIndicator()
    let pasteButton = NSButton(title: "Paste Map", target: nil, action: nil)
    let copyButton = NSButton(title: "Copy Result", target: nil, action: nil)
    /// The numbered map on screen, for Copy Result.
    var resultImage: NSImage?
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
        let subtitle = NSTextField(labelWithString: "Drag a map into the window, or paste one with ⌘V. Results are not saved.")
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
        pasteButton.target = self
        pasteButton.action = #selector(pasteMap(_:))
        pasteButton.toolTip = "Paste a map image from the clipboard (⌘V)"
        copyButton.target = self
        copyButton.action = #selector(copyResult(_:))
        copyButton.toolTip = "Copy the colored, numbered map to the clipboard (⌘C)"
        copyButton.isEnabled = false
        let buttons = NSStackView(views: [pasteButton, copyButton])
        buttons.spacing = 8
        let note = NSTextField(labelWithString: "Tile boundaries are estimated. Straight tiles use rectangular proportions.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        for view in [title, subtitle, dropView, statusRow, buttons, counts, note] {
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
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -12),
            buttons.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: dropView.bottomAnchor, constant: 12),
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

    /// Paste a map image (or an image file copied in Finder) from the clipboard.
    @objc func pasteMap(_ sender: Any?) {
        guard !dropView.busy else { return }
        let pasteboard = NSPasteboard.general
        if dropView.receive(pasteboard, imageName: "Pasted map") { return }
        // Other image types (for example JPEG from some apps): let AppKit read them.
        if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation {
            process(tiff, name: "Pasted map")
            return
        }
        status.stringValue = "The clipboard has no image. Copy a map image first, then paste it."
    }

    /// Copy the colored, numbered map as an image, ready to paste into a chat or document.
    @objc func copyResult(_ sender: Any?) {
        guard let image = resultImage, let rep = image.representations.first as? NSBitmapImageRep,
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        if let tiff = image.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
        status.stringValue = "Result copied. Paste it with ⌘V in another app."
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copyResult(_:)) { return resultImage != nil }
        if menuItem.action == #selector(pasteMap(_:)) { return !dropView.busy }
        return true
    }

    func process(_ input: Data, name: String) {
        guard !dropView.busy else { return }
        dropView.busy = true
        pasteButton.isEnabled = false
        spinner.startAnimation(nil)
        status.stringValue = "Processing \(name)…"
        counts.stringValue = "Finding corridors and rectangular tiles…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try autoreleasepool { try TileCounter.analyze(TileCounter.load(input)) }
                let image = TileCounter.numberedImage(result)
                DispatchQueue.main.async { self.finish(name, image: image, summary: result.summary) }
            } catch {
                DispatchQueue.main.async { self.fail(error.localizedDescription) }
            }
        }
    }

    func finish(_ name: String, image: NSImage, summary: [String: Any]) {
        dropView.imageView.image = image
        dropView.imageView.unregisterDraggedTypes()
        dropView.prompt.isHidden = true
        dropView.hint.isHidden = true
        dropView.needsDisplay = true
        dropView.busy = false
        pasteButton.isEnabled = true
        resultImage = image
        copyButton.isEnabled = true
        spinner.stopAnimation(nil)
        let total = summary["total_pink_tiles"] as? Int ?? 0
        let values = summary["counts"] as? [String: Int] ?? [:]
        status.stringValue = "\(name) — \(total) estimated pink tiles. Drop or paste another map to continue."
        counts.stringValue = ["d65", "d70", "d75", "d80"].map { "\($0): \(values[$0] ?? 0)" }.joined(separator: "     •     ")
        let unreachable = values["unreachable"] ?? 0
        if unreachable > 0 { counts.stringValue += "     •     Unreachable: \(unreachable)" }
        writeTestReport(["ok": true, "summary": summary])
    }

    func fail(_ message: String) {
        dropView.busy = false
        pasteButton.isEnabled = true
        spinner.stopAnimation(nil)
        status.stringValue = "Could not process that image. Drop or paste another map to try again."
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
let editMenuItem = NSMenuItem()
menu.addItem(editMenuItem)
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Paste Map", action: #selector(AppDelegate.pasteMap(_:)), keyEquivalent: "v").target = delegate
editMenu.addItem(withTitle: "Copy Result", action: #selector(AppDelegate.copyResult(_:)), keyEquivalent: "c").target = delegate
editMenuItem.submenu = editMenu
app.mainMenu = menu
app.run()

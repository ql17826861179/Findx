import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct ShelfShake {
    private var anchor: CGPoint?
    private var lastStroke: TimeInterval = 0
    private var direction = 0
    private var changes = 0

    mutating func sample(_ point: CGPoint, at time: TimeInterval) -> Bool {
        guard let start = anchor, time - lastStroke <= 0.45, abs(point.y - start.y) < 70 else {
            anchor = point; lastStroke = time; direction = 0; changes = 0
            return false
        }
        let dx = point.x - start.x
        guard abs(dx) >= 42 else { return false }
        let sign = dx > 0 ? 1 : -1
        if direction != 0 && sign != direction { changes += 1 }
        direction = sign; anchor = point; lastStroke = time
        return changes >= 2
    }
}

@MainActor final class FloatingShelf {
    private var panel: NSPanel?
    private var detector: Timer?
    private var shake = ShelfShake()
    private var externalShake = ShelfShake()
    private var externalMonitors: [Any] = []
    private var lastDragChangeCount = NSPasteboard(name: .drag).changeCount
    private var observedDragChange = -1
    var visible: Bool { panel?.isVisible == true }

    func toggle(_ app: AppModel) {
        if visible { panel?.close() } else { show(app) }
    }
    func bind(_ app: AppModel) {
        guard let panel else { return }
        panel.contentView = NSHostingView(rootView: ShelfView(floating: true).environmentObject(app))
    }
    func show(_ app: AppModel, near point: CGPoint? = nil) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x:0,y:0,width:600,height:42),
                                styleMask:[.titled,.closable,.nonactivatingPanel,.resizable],backing:.buffered,defer:false)
            panel.title = "Findx 暂存架"
            panel.isFloatingPanel = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
            panel.contentMinSize = NSSize(width:320,height:42)
            panel.contentMaxSize = NSSize(width:1800,height:42)
            panel.center()
            self.panel = panel
            bind(app)
        }
        guard let panel else { return }
        if let point, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            let area = screen.visibleFrame
            let x = max(area.minX,min(point.x - panel.frame.width/2,area.maxX - panel.frame.width))
            let y = max(area.minY,min(point.y - 21,area.maxY - panel.frame.height))
            panel.setFrameOrigin(NSPoint(x:x,y:y))
        }
        panel.orderFrontRegardless()
    }
    func beginDrag(from app: AppModel) {
        guard !visible, detector == nil else { return }
        shake = ShelfShake()
        let timer = Timer(timeInterval:1/30, repeats:true) { [weak self, weak app] timer in
            MainActor.assumeIsolated {
                guard let self, let app, NSEvent.pressedMouseButtons & 1 != 0, !self.visible else {
                    timer.invalidate(); self?.detector = nil; return
                }
                let point = NSEvent.mouseLocation
                if self.shake.sample(point, at:ProcessInfo.processInfo.systemUptime) {
                    self.show(app,near:point)
                    self.endDrag()
                }
            }
        }
        detector = timer
        RunLoop.main.add(timer, forMode:.common)
    }
    func endDrag() { detector?.invalidate(); detector = nil }

    static func dragPasteboardHasDroppableTypes(_ board: NSPasteboard) -> Bool {
        let accepted: Set<NSPasteboard.PasteboardType> = [
            .fileURL, .URL, .png, .tiff, .string,
            NSPasteboard.PasteboardType("public.url"),
            NSPasteboard.PasteboardType("public.file-url")
        ]
        return !(Set(board.types ?? []).isDisjoint(with: accepted))
    }

    func handleExternalDragSample(point: CGPoint, time: TimeInterval, pasteboardChange: Int, hasDroppableTypes: Bool, app: AppModel) -> Bool {
        guard detector == nil, !visible, app.preferences.externalDragShelf != false else { return false }
        if pasteboardChange != lastDragChangeCount {
            lastDragChangeCount = pasteboardChange
            observedDragChange = hasDroppableTypes ? pasteboardChange : -1
            externalShake = ShelfShake()
        }
        guard observedDragChange == pasteboardChange, hasDroppableTypes else { return false }
        if externalShake.sample(point, at: time) {
            show(app, near: point)
            externalShake = ShelfShake()
            observedDragChange = -1
            return true
        }
        return false
    }

    func updateExternalMonitoring(enabled: Bool, provider: @escaping () -> AppModel?) {
        if !enabled {
            stopExternalMonitoring()
            return
        }
        guard externalMonitors.isEmpty else { return }
        lastDragChangeCount = NSPasteboard(name: .drag).changeCount
        let dragged = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let app = provider() else { return }
                let board = NSPasteboard(name: .drag)
                _ = self.handleExternalDragSample(
                    point: NSEvent.mouseLocation,
                    time: ProcessInfo.processInfo.systemUptime,
                    pasteboardChange: board.changeCount,
                    hasDroppableTypes: Self.dragPasteboardHasDroppableTypes(board),
                    app: app
                )
            }
        }
        let mouseUp = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.externalShake = ShelfShake()
                self?.observedDragChange = -1
            }
        }
        externalMonitors = [dragged, mouseUp].compactMap { $0 }
    }

    func stopExternalMonitoring() {
        for monitor in externalMonitors { NSEvent.removeMonitor(monitor) }
        externalMonitors.removeAll()
        externalShake = ShelfShake()
        observedDragChange = -1
    }

    func close() { endDrag(); stopExternalMonitoring(); panel?.close(); panel?.contentView = nil; panel = nil }
}

enum ShelfStorage {
    static func isRemoteWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    static func extractRemoteLinks(from text: String) -> [URL] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var seen = Set<String>()
        var results: [URL] = []
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let matches = detector.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed))
            for match in matches {
                if let url = match.url, isRemoteWebURL(url), seen.insert(url.absoluteString).inserted {
                    results.append(url)
                }
            }
        }
        if results.isEmpty, let direct = URL(string: trimmed), isRemoteWebURL(direct) {
            results.append(direct)
        }
        return results
    }

    static func suggestedFilename(for url: URL, response: URLResponse?) -> String {
        let candidate = (response?.suggestedFilename ?? url.lastPathComponent)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.isEmpty || candidate == "." || candidate == ".." || candidate == "/" {
            return (url.host ?? "download") + ".html"
        }
        return candidate
    }

    static func downloadLink(_ url: URL, to folder: URL) async throws -> URL {
        guard isRemoteWebURL(url) else { throw FindxError.message("仅支持下载 HTTP / HTTPS 远程链接。") }
        guard folder.isFileURL else { throw FindxError.message("请选择本地目标文件夹。") }
        let (tempURL, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FindxError.message("下载失败，服务器返回状态码 \(http.statusCode)。")
        }
        let name = suggestedFilename(for: url, response: response)
        try FileEngine.validName(name)
        let destination = FileEngine.uniqueURL(folder.appendingPathComponent(name))
        try FileManager.default.moveItem(at: tempURL, to: destination)
        return destination
    }

    static func image(_ image: CGImage, in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else {
            throw FindxError.message("无法创建暂存图片。")
        }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { throw FindxError.message("无法编码暂存图片。") }
        let file = root.appendingPathComponent("图片-" + UUID().uuidString + ".png",isDirectory:false)
        try (data as Data).write(to:file,options:.withoutOverwriting)
        return file
    }

    static func remap(_ paths: [String], pairs: [(URL,URL)]) -> [String] {
        guard !paths.isEmpty, !pairs.isEmpty else { return paths }
        let moves = Dictionary(pairs.map { ($0.0.path, $0.1.path) }, uniquingKeysWith: { _, new in new })
        var seen = Set<String>()
        return paths.compactMap { path in
            var cursor = path
            var next = path
            while !cursor.isEmpty && cursor != "/" {
                if let target = moves[cursor] { next = target + path.dropFirst(cursor.count); break }
                cursor = (cursor as NSString).deletingLastPathComponent
            }
            return seen.insert(next).inserted ? next : nil
        }
    }
}

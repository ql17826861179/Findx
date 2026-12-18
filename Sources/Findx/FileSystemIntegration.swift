import AppKit
import CryptoKit
import Darwin
import Foundation
import ImageIO
import SwiftUI

enum FinderAliasEngine {
    static func create(_ source: URL, in folder: URL) throws -> URL {
        guard source.isFileURL, folder.isFileURL else { throw FindxError.message("替身需要本地文件路径。") }
        guard FileManager.default.fileExists(atPath: source.path) else { throw FindxError.message("原项目不存在。") }
        let bookmark = try source.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        let staged = folder.appendingPathComponent(".findx-alias-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staged) }
        let alias = staged.appendingPathComponent("item.alias")
        try URL.writeBookmarkData(bookmark, to: alias)
        let destination = FileEngine.uniqueURL(folder.appendingPathComponent(source.lastPathComponent + " 替身.alias"))
        try FileManager.default.moveItem(at: alias, to: destination)
        return destination
    }
    // Never mounts an unavailable volume or opens an alias-resolution dialog during browsing.
    static func resolve(_ requested: URL) throws -> URL? {
        guard requested.isFileURL else { return nil }
        var url = requested, seen: Set<String> = []
        for _ in 0..<32 {
            guard seen.insert(url.standardizedFileURL.path).inserted else { throw FindxError.message("替身存在循环引用。") }
            let values = try url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
            guard values.isAliasFile == true, values.isSymbolicLink != true else { return url == requested ? nil : url }
            url = try URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting])
        }
        throw FindxError.message("替身引用层级过深。")
    }
}

struct FileIconRevision: Equatable {
    let inode: UInt64
    let device: UInt64
    let digest: Data
    let custom: Bool
}
struct FileIconSnapshot {
    let url: URL
    let image: Data?
    let finderInfo: Data?
    let resourceFork: Data?
    let folderIcon: FolderIconMetadata?
}
struct FolderIconMetadata { let attributes: [String: Data]; let permissions: Int; let created: Date?; let modified: Date? }
struct FileIconChange {
    let previous: FileIconSnapshot
    let current: FileIconRevision
}
enum FileIconEngine {
    static let maximumResourceBytes = 32 * 1024 * 1024
    static func attribute(_ name: String, of url: URL) throws -> Data? {
        let count = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        if count < 0 { if errno == ENOATTR { return nil }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard count <= maximumResourceBytes else { throw FindxError.message("现有图标资源超过 32 MB，未作修改。") }
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, count, 0, XATTR_NOFOLLOW) }
        guard read >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        data.count = read; return data
    }
    static func allAttributes(of url: URL) throws -> [String: Data] {
        let count = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard count >= 0, count <= maximumResourceBytes else { throw FindxError.message("无法读取图标文件的扩展属性。") }
        var names = [CChar](repeating: 0, count: max(1, count))
        let read = listxattr(url.path, &names, count, XATTR_NOFOLLOW)
        guard read >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let strings = names.prefix(read).split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        var values: [String: Data] = [:]
        var total = 0
        for name in strings {
            let value = try attribute(name, of: url); total += value?.count ?? 0
            guard total <= maximumResourceBytes else { throw FindxError.message("图标扩展属性合计超过 32 MB，未作修改。") }; values[name] = value
        }; return values
    }
    static func revision(_ url: URL) throws -> FileIconRevision {
        var info = stat(); guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let type = info.st_mode & S_IFMT
        guard type == S_IFDIR || type == S_IFREG else { throw FindxError.message("此项目不能设置文件图标。") }
        let finder = try attribute("com.apple.FinderInfo", of: url)
        let custom = finder.map { $0.count >= 10 && $0[8] & 0x04 != 0 } ?? false
        var hash = SHA256()
        func add(_ data: Data?) {
            var size = Int64(data?.count ?? -1).bigEndian
            withUnsafeBytes(of: &size) { hash.update(bufferPointer: $0) }
            if let data { hash.update(data: data) }
        }
        add(finder); add(try attribute("com.apple.ResourceFork", of: url))
        if type == S_IFDIR {
            let child = url.appendingPathComponent("Icon\r")
            var childInfo = stat()
            if lstat(child.path, &childInfo) == 0 {
                guard childInfo.st_mode & S_IFMT == S_IFREG, childInfo.st_size == 0 else { throw FindxError.message("文件夹已有非标准 Icon 文件，未作修改。") }
                let fork = try attribute("com.apple.ResourceFork", of: child), childFinder = try attribute("com.apple.FinderInfo", of: child)
                let invisible = childFinder.map { $0.count >= 10 && $0[8] & 0x40 != 0 } ?? false
                guard fork != nil || invisible else { throw FindxError.message("文件夹的 Icon 文件无法确认为系统图标资源，未作修改。") }
                add(Data()); add(fork); add(childFinder)
                var permissions = UInt16(childInfo.st_mode).bigEndian; withUnsafeBytes(of: &permissions) { hash.update(bufferPointer: $0) }
                for (name, data) in try allAttributes(of: child).sorted(by: { $0.key < $1.key }) { add(Data(name.utf8)); add(data) }
            } else if errno == ENOENT { add(nil) }
            else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return FileIconRevision(inode: UInt64(info.st_ino), device: UInt64(info.st_dev), digest: Data(hash.finalize()), custom: custom)
    }
    static func square(_ image: CGImage) throws -> CGImage {
        let side = 1024, scale = min(Double(side) / Double(image.width), Double(side) / Double(image.height))
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw FindxError.message("无法创建图标画布。") }
        let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        context.interpolationQuality = .high; context.draw(image, in: CGRect(x: (Double(side) - size.width) / 2, y: (Double(side) - size.height) / 2, width: size.width, height: size.height))
        guard let output = context.makeImage() else { throw FindxError.message("无法生成文件图标。") }; return output
    }
    static func imageData(from source: URL) throws -> Data {
        let (_, bytes, _) = try MediaEngine.bytes(source), images = try MediaEngine.imageSource(bytes)
        let index = (0..<CGImageSourceGetCount(images)).max { a, b in
            func area(_ i: Int) -> Int {
                let p = CGImageSourceCopyPropertiesAtIndex(images, i, nil) as? [CFString: Any] ?? [:]
                let width = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0, height = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                return max(0, min(width, 1_000_000)) * max(0, min(height, 1_000_000))
            }; return area(a) < area(b)
        } ?? 0
        return try png(square(MediaEngine.render(MediaEngine.upright(images, index: index).0)))
    }
    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw FindxError.message("无法编码文件图标。") }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw FindxError.message("无法编码文件图标。") }; return data as Data
    }
    static func snapshot(_ url: URL, revision: FileIconRevision) throws -> FileIconSnapshot {
        var image: Data?
        if revision.custom {
            let original = NSWorkspace.shared.icon(forFile: url.path).copy() as! NSImage
            var proposed = CGRect(x: 0, y: 0, width: 1024, height: 1024); original.size = proposed.size
            guard let cg = original.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else { throw FindxError.message("无法保存原有图标，未作修改。") }; image = try png(cg)
        }
        let child = url.appendingPathComponent("Icon\r")
        var info = stat(), folderIcon: FolderIconMetadata?
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, FileManager.default.fileExists(atPath: child.path) {
            let properties = try FileManager.default.attributesOfItem(atPath: child.path)
            folderIcon = try FolderIconMetadata(attributes: allAttributes(of: child), permissions: (properties[.posixPermissions] as? NSNumber)?.intValue ?? 0o644, created: properties[.creationDate] as? Date, modified: properties[.modificationDate] as? Date)
        }
        return try FileIconSnapshot(url: url, image: image, finderInfo: attribute("com.apple.FinderInfo", of: url), resourceFork: attribute("com.apple.ResourceFork", of: url), folderIcon: folderIcon)
    }
    static func set(_ requested: URL, image: Data?, expected: FileIconRevision? = nil) throws -> FileIconChange? {
        guard requested.isFileURL else { throw FindxError.message("文件图标需要本地文件路径。") }
        let url = requested.resolvingSymlinksInPath().standardizedFileURL
        var coordinationError: NSError?, outcome: Result<FileIconChange?, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { coordinated in
            outcome = Result {
                let before = try revision(coordinated)
                if let expected, before != expected { throw FindxError.message("图标在设置后已发生变化，未覆盖。") }
                if image == nil, !before.custom { return nil }
                let previous = try snapshot(coordinated, revision: before)
                let icon: NSImage?
                if let image { guard let decoded = NSImage(data: image), decoded.isValid else { throw FindxError.message("图标图像无效。") }; icon = decoded } else { icon = nil }
                guard try revision(coordinated) == before else { throw FindxError.message("图标已被其他操作修改，未覆盖。") }
                guard NSWorkspace.shared.setIcon(icon, forFile: coordinated.path, options: []) else { throw FindxError.message("系统无法设置此文件图标。") }
                return FileIconChange(previous: previous, current: try revision(coordinated))
            }
        }
        if let coordinationError { throw coordinationError }; guard let outcome else { throw FindxError.message("无法协调图标修改。") }; return try outcome.get()
    }
    static func restore(_ snapshot: FileIconSnapshot, expected: FileIconRevision) throws {
        var coordinationError: NSError?, outcome: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: snapshot.url, options: .forMerging, error: &coordinationError) { url in
            outcome = Result {
                let current = try revision(url); guard current == expected else { throw FindxError.message("图标在设置后已发生变化，未覆盖。") }
                let rollback = try self.snapshot(url, revision: current)
                guard try revision(url) == current else { throw FindxError.message("撤销前图标发生变化，未覆盖。") }
                do { try apply(snapshot) }
                catch { try? apply(rollback); throw error }
            }
        }
        if let coordinationError { throw coordinationError }; guard let outcome else { throw FindxError.message("无法协调图标恢复。") }; try outcome.get()
    }
    private static func writeAttribute(_ name: String, data: Data?, url: URL) throws {
        if let data {
            let result = data.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else if removexattr(url.path, name, XATTR_NOFOLLOW) != 0, errno != ENOATTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private static func apply(_ snapshot: FileIconSnapshot) throws {
        // The supported API invalidates Icon Services; raw resources then restore the exact original bytes.
        guard NSWorkspace.shared.setIcon(snapshot.image.flatMap(NSImage.init(data:)), forFile: snapshot.url.path, options: []) else { throw FindxError.message("系统无法恢复原图标。") }
        var info = stat()
        if lstat(snapshot.url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
            let child = snapshot.url.appendingPathComponent("Icon\r")
            if let original = snapshot.folderIcon {
                if !FileManager.default.fileExists(atPath: child.path) { try Data().write(to: child, options: .withoutOverwriting) }
                let current = try allAttributes(of: child)
                for key in current.keys where original.attributes[key] == nil { try writeAttribute(key, data: nil, url: child) }
                for (key, data) in original.attributes { try writeAttribute(key, data: data, url: child) }
                var properties: [FileAttributeKey: Any] = [.posixPermissions: original.permissions]
                if let date = original.created { properties[.creationDate] = date }; if let date = original.modified { properties[.modificationDate] = date }
                try FileManager.default.setAttributes(properties, ofItemAtPath: child.path)
            } else if FileManager.default.fileExists(atPath: child.path) { try FileManager.default.removeItem(at: child) }
        }
        try writeAttribute("com.apple.ResourceFork", data: snapshot.resourceFork, url: snapshot.url)
        try writeAttribute("com.apple.FinderInfo", data: snapshot.finderInfo, url: snapshot.url)
    }
}

enum FileDropIntent {
    static func operation(modifiers: NSEvent.ModifierFlags, allowed: NSDragOperation) -> NSDragOperation {
        if modifiers.contains(.option) { return allowed.contains(.copy) ? .copy : [] }
        if modifiers.contains(.command) { return allowed.contains(.move) ? .move : [] }
        if allowed.contains(.copy) { return .copy }; return allowed.contains(.move) ? .move : []
    }
    // Resolve directories off the main thread to recognize aliases and mount paths.
    static func plan(_ urls: [URL], destination: URL, modifiers: NSEvent.ModifierFlags) -> (moves: [URL], copies: [URL]) {
        guard destination.isFileURL else { return ([], urls.filter(\.isFileURL)) }
        let target = destination.resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default
        let targetVolume = (try? fm.attributesOfFileSystem(forPath: target)[.systemNumber] as? NSNumber)
        var moves: [URL] = [], copies: [URL] = []
        for url in urls where url.isFileURL {
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            if parent == target { continue }
            let sourceVolume = (try? fm.attributesOfFileSystem(forPath: parent)[.systemNumber] as? NSNumber)
            let move = modifiers.contains(.option) ? false : modifiers.contains(.command) ? true : (sourceVolume != nil && sourceVolume == targetVolume)
            if move { moves.append(url) } else { copies.append(url) }
        }
        return (moves, copies)
    }
    static func urls(_ board: NSPasteboard) -> [URL] {
        let values = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var seen: Set<URL> = []; return values.filter { $0.isFileURL && seen.insert($0).inserted }
    }
}
enum AddressFolderDrop {
    static func resolve(_ urls: [URL]) throws -> URL {
        guard urls.count == 1, let requested = urls.first, requested.isFileURL else { throw FindxError.message("地址栏空白处只接受一个文件夹。") }
        let resolved = try FinderAliasEngine.resolve(requested) ?? requested
        guard FileItem(resolved).isFolder else { throw FindxError.message("请拖入文件夹；拖到目录名称可复制或移动文件。") }; return resolved
    }
}
struct AddressBlankArea: NSViewRepresentable {
    let edit: () -> Void
    let open: ([URL]) -> Void
    func makeNSView(context: Context) -> AddressBlankView { let view = AddressBlankView(); view.registerForDraggedTypes([.fileURL]); view.setAccessibilityElement(true); view.setAccessibilityRole(.button); view.setAccessibilityLabel("编辑地址或拖入文件夹"); return view }
    func updateNSView(_ view: AddressBlankView, context: Context) { view.edit = edit; view.open = open }
}
final class AddressBlankView: NSView {
    var edit: (() -> Void)?
    var open: (([URL]) -> Void)?
    override func mouseDown(with event: NSEvent) { edit?() }
    override func accessibilityPerformPress() -> Bool { guard let edit else { return false }; edit(); return true }
    private func highlight(_ enabled: Bool) { wantsLayer = true; layer?.cornerRadius = 4; layer?.backgroundColor = enabled ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { let valid = FileDropIntent.urls(sender.draggingPasteboard).count == 1; highlight(valid); return valid ? .copy : [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlight(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { FileDropIntent.urls(sender.draggingPasteboard).count == 1 }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { highlight(false); let urls = FileDropIntent.urls(sender.draggingPasteboard); guard urls.count == 1, let open else { return false }; open(urls); return true }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { highlight(false) }
}
final class BreadcrumbDropButton: NSButton {
    var onFiles: (([URL], Bool) -> Void)?
    var onRemoteTicket: ((Data, Bool) -> Void)?
    private func hasRemoteTicket(_ board: NSPasteboard) -> Bool {
        board.data(forType: RemoteDrag.pasteboardType) != nil
    }
    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        let board = info.draggingPasteboard
        let hasFiles = board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        guard hasFiles || hasRemoteTicket(board) else { return [] }
        return FileDropIntent.operation(modifiers: NSEvent.modifierFlags, allowed: info.draggingSourceOperationMask)
    }
    private func setDropHighlight(_ enabled: Bool) { wantsLayer = true; layer?.cornerRadius = 4; layer?.backgroundColor = enabled ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { let value = operation(sender); setDropHighlight(!value.isEmpty); return value }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { setDropHighlight(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !operation(sender).isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDropHighlight(false); let value = operation(sender)
        guard !value.isEmpty else { return false }
        if let ticket = sender.draggingPasteboard.data(forType: RemoteDrag.pasteboardType), let onRemoteTicket {
            onRemoteTicket(ticket, value == .move); return true
        }
        let urls = FileDropIntent.urls(sender.draggingPasteboard)
        guard !urls.isEmpty, let onFiles else { return false }; onFiles(urls, value == .move); return true
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { setDropHighlight(false) }
}

extension AppModel {
    func createAliases() {
        let urls = activePane.selected.map(\.url), folder = activePane.url
        guard !urls.isEmpty else { return }
        enqueue("创建替身", total: urls.count) { [weak self] job in
            var undo: [UndoStep] = []
            do {
                for url in urls {
                    if job.cancelRequested { break }; job.detail = url.lastPathComponent
                    let alias = try await Task.detached { try FinderAliasEngine.create(url, in: folder) }.value
                    undo.append(.trash(alias)); job.completed += 1
                }
            } catch { if !undo.isEmpty { self?.undoRecords.append(UndoRecord(title: "创建替身（部分完成）", steps: undo)) }; throw error }
            return undo
        }
    }
    func chooseFileIcon(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false; panel.allowedContentTypes = [.image]; panel.message = "选择文件图标"
        if panel.runModal() == .OK, let source = panel.url { changeFileIcon(urls, source: source) }
    }
    func changeFileIcon(_ urls: [URL], source: URL?) {
        guard !urls.isEmpty else { return }
        let title = source == nil ? "还原默认图标" : "设置文件图标"
        enqueue(title, total: urls.count) { [weak self] job in
            let data = try await Task.detached { try source.map { try FileIconEngine.imageData(from: $0) } }.value
            var undo: [UndoStep] = []
            do {
                for url in urls {
                    if job.cancelRequested { break }; job.detail = url.lastPathComponent
                    if let change = try await Task.detached(operation: { try FileIconEngine.set(url, image: data) }).value {
                        undo.append(.fileIcon(change.previous, change.current)); IconChanges.shared.invalidate([url, change.previous.url])
                    }
                    job.completed += 1
                }
            } catch { if !undo.isEmpty { self?.undoRecords.append(UndoRecord(title: title + "（部分完成）", steps: undo)) }; throw error }
            return undo
        }
    }
}

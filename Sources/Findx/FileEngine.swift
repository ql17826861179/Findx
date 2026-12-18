import Foundation
import CryptoKit
import CommonCrypto

enum FindxError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let s) = self { return s }; return nil }
}
enum FileEngine {
    static func canonicalURL(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: FileItem(url).isDirectory)
    }
    static func validName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0") else { throw FindxError.message("文件名不能为空，也不能包含 /、: 或空字符。") }
    }
    static func isInside(_ child: URL, _ parent: URL) -> Bool {
        let c = child.resolvingSymlinksInPath().standardizedFileURL.path
        let p = parent.resolvingSymlinksInPath().standardizedFileURL.path
        return c == p || c.hasPrefix(p == "/" ? "/" : p + "/")
    }
    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return url }
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        for i in 2...100000 {
            let name = "\(stem) \(i)" + (ext.isEmpty ? "" : ".\(ext)")
            let candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
    }
    // Copy to a private staging name, then commit via rename. Partial copies never appear as complete files.
    static func transfer(_ source: URL, to folder: URL, move: Bool) throws -> URL {
        guard source.isFileURL, folder.isFileURL else { throw FindxError.message("此操作需要本地文件路径。") }
        let item = FileItem(source)
        guard !item.isDirectory || !isInside(folder, source) else { throw FindxError.message("不能把文件夹复制或移动到它自身或子文件夹。") }
        let destination = uniqueURL(folder.appendingPathComponent(source.lastPathComponent))
        let fm = FileManager.default
        if move {
            guard source.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL else { return source }
            try fm.moveItem(at: source, to: destination)
        } else {
            let staging = folder.appendingPathComponent(".findx-copy-" + UUID().uuidString)
            do { try fm.copyItem(at: source, to: staging); try fm.moveItem(at: staging, to: destination) }
            catch { try? fm.removeItem(at: staging); throw error }
        }
        return destination
    }
    static func create(in folder: URL, name: String, contents: String?, directory: Bool) throws -> URL {
        try validName(name)
        let url = uniqueURL(folder.appendingPathComponent(name))
        if directory { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        else { try Data((contents ?? "").utf8).write(to: url, options: .withoutOverwriting) }
        return url
    }
    static func renamePlan(_ urls: [URL], recipe: RenameRecipe) throws -> [(URL, URL)] {
        let pairs = try urls.enumerated().map { index, url in
            let name = try recipe.name(for: url, index: index)
            try validName(name)
            return (url, url.deletingLastPathComponent().appendingPathComponent(name))
        }
        try validateRename(pairs)
        return pairs
    }
    static func validateRename(_ pairs: [(URL, URL)]) throws {
        let sources = Set(pairs.map { $0.0.standardizedFileURL.path.lowercased() })
        let destinations = pairs.map { $0.1.standardizedFileURL.path.lowercased() }
        guard Set(destinations).count == destinations.count else { throw FindxError.message("多个文件会得到相同的名称，请调整规则。") }
        for (_, destination) in pairs {
            try validName(destination.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) && !sources.contains(destination.standardizedFileURL.path.lowercased()) { throw FindxError.message("名称已存在：\(destination.lastPathComponent)") }
        }
    }
    // Stage all names first so swaps and case-only renames are safe. Roll back the whole batch on error.
    static func rename(_ pairs: [(URL, URL)]) throws {
        try validateRename(pairs)
        let changes = pairs.filter { $0.0.path != $0.1.path }
        var staged: [(original: URL, temporary: URL, final: URL)] = []
        var committed = 0
        do {
            for (old, new) in changes {
                let temp = old.deletingLastPathComponent().appendingPathComponent(".findx-rename-" + UUID().uuidString)
                try FileManager.default.moveItem(at: old, to: temp)
                staged.append((old, temp, new))
            }
            for entry in staged { try FileManager.default.moveItem(at: entry.temporary, to: entry.final); committed += 1 }
        } catch {
            var recoveryErrors: [String] = []
            for entry in staged.prefix(committed).reversed() {
                do { try FileManager.default.moveItem(at: entry.final, to: entry.temporary) } catch { recoveryErrors.append(entry.final.path) }
            }
            for entry in staged.reversed() where FileManager.default.fileExists(atPath: entry.temporary.path) {
                do { try FileManager.default.moveItem(at: entry.temporary, to: entry.original) } catch { recoveryErrors.append(entry.temporary.path) }
            }
            if !recoveryErrors.isEmpty { throw FindxError.message("重命名失败，部分文件需要恢复：\n" + recoveryErrors.joined(separator: "\n")) }
            throw error
        }
    }
    static func list(_ folder: URL, hidden: Bool, recursive: Bool = false, traversePackages: Bool = false, readTags: Bool = false, cancelled: () -> Bool = { false }) throws -> [FileItem] {
        let fm = FileManager.default
        var options: FileManager.DirectoryEnumerationOptions = hidden ? [] : [.skipsHiddenFiles]
        if !traversePackages { options.insert(.skipsPackageDescendants) }
        if !recursive {
            let keys = readTags ? FileItem.keys.union([.tagNamesKey, .labelNumberKey]) : FileItem.keys
            let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: options)
            var result: [FileItem] = []; result.reserveCapacity(urls.count)
            for url in urls { if cancelled() { break }; result.append(FileItem(url, rich: false, readTags: readTags)) }
            return result
        }
        let enumKeys = readTags ? FileItem.keys.union([.tagNamesKey, .labelNumberKey]) : FileItem.keys
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: Array(enumKeys), options: options) else { throw FindxError.message("无法读取文件夹。") }
        var result: [FileItem] = []
        for case let url as URL in e {
            if cancelled() { break }
            result.append(FileItem(url, rich: false, readTags: readTags))
        }
        return result
    }
    static func hashes(_ url: URL) throws -> String { try digest(url).text }
    static func digest(_ url: URL, cancelled: () -> Bool = { false }) throws -> FileDigest {
        guard url.isFileURL else { throw FindxError.message("请选择本地文件。") }
        func stamp(_ fd: Int32? = nil) throws -> stat {
            var value = stat()
            let status = fd.map { fstat($0, &value) } ?? stat(url.path, &value)
            guard status == 0, value.st_mode & S_IFMT == S_IFREG else { throw FindxError.message("无法读取普通文件。") }
            return value
        }
        let original = try stamp()
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var md5 = Insecure.MD5(), sha1 = Insecure.SHA1(), sha256 = SHA256(), sha384 = SHA384(), sha512 = SHA512()
        var sha224 = CC_SHA256_CTX()
        CC_SHA224_Init(&sha224)
        var crc: UInt32 = 0xffffffff
        while true {
            if cancelled() { throw CancellationError() }
            guard let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            md5.update(data: data); sha1.update(data: data); sha256.update(data: data); sha384.update(data: data); sha512.update(data: data)
            data.withUnsafeBytes { buffer in
                _ = CC_SHA224_Update(&sha224, buffer.baseAddress, CC_LONG(buffer.count))
                for byte in buffer { crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xff)] }
            }
        }
        for current in [try stamp(handle.fileDescriptor), try stamp()] {
            guard current.st_dev == original.st_dev, current.st_ino == original.st_ino,
                  current.st_size == original.st_size, current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec else {
                throw FindxError.message("文件在计算期间发生变化，请重新计算。")
            }
        }
        var bytes = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
        CC_SHA224_Final(&bytes, &sha224)
        func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 { bytes.map { String(format: "%02x", $0) }.joined() }
        return FileDigest(url: url, values: [
            .md5: hex(md5.finalize()), .sha1: hex(sha1.finalize()), .sha224: hex(bytes),
            .sha256: hex(sha256.finalize()), .sha384: hex(sha384.finalize()),
            .sha512: hex(sha512.finalize()), .crc32: String(format: "%08x", crc ^ 0xffffffff)
        ])
    }
    static let crcTable: [UInt32] = (0..<256).map { value in
        var c = UInt32(value); for _ in 0..<8 { c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1 }; return c
    }
}
struct RenameRecipe: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = "自定义规则"
    var mediaFields: [RenameField]?
    var mediaReplacesName: Bool?
    var find = ""
    var replace = ""
    var regex = false
    var prefix = ""
    var suffix = ""
    var numbering = false
    var start = 1
    var digits = 3
    var base = ""
    var letterCase = "keep"
    var removeFirst = 0
    var removeLast = 0
    func name(for url: URL, index: Int) throws -> String {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let ext = isDirectory ? "" : url.pathExtension
        var stem = base.isEmpty ? (ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent) : base
        if !find.isEmpty {
            if regex { let r = try NSRegularExpression(pattern: find); stem = r.stringByReplacingMatches(in: stem, range: NSRange(stem.startIndex..., in: stem), withTemplate: replace) }
            else { stem = stem.replacingOccurrences(of: find, with: replace) }
        }
        stem = String(stem.dropFirst(max(0, removeFirst)).dropLast(max(0, removeLast)))
        if letterCase == "lower" { stem = stem.lowercased() }
        if letterCase == "upper" { stem = stem.uppercased() }
        if letterCase == "title" { stem = stem.capitalized }
        let number = numbering ? String(format: "%0*d", min(max(digits, 1), 12), start + index) : ""
        if !(prefix + stem + suffix).contains("$date") { return prefix + stem + number + suffix + (ext.isEmpty ? "" : "." + ext) }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return (prefix + stem + number + suffix).replacingOccurrences(of: "$date", with: f.string(from: Date())) + (ext.isEmpty ? "" : "." + ext)
    }
}
struct SyncEntry: Identifiable {
    let source: URL
    let destination: URL
    let relative: String
    let reason: String
    let sourceStamp: FileStamp?
    let destinationStamp: FileStamp?
    var id: String { source.path + destination.path }
    init(source: URL, destination: URL, relative: String, reason: String) {
        self.source = source; self.destination = destination; self.relative = relative; self.reason = reason
        sourceStamp = FileStamp(source); destinationStamp = FileStamp(destination)
    }
}
struct FileStamp: Equatable {
    var size: Int64
    var modified: Date
    var type: String
    init?(_ url: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let date = attrs[.modificationDate] as? Date else { return nil }
        size = (attrs[.size] as? NSNumber)?.int64Value ?? 0; modified = date; type = (attrs[.type] as? FileAttributeType)?.rawValue ?? ""
    }
}
enum SyncEngine {
    // Updates missing or newer files; never deletes files. Equal timestamps with different sizes are explicit conflicts.
    static func plan(left: URL, right: URL, direction: String, hidden: Bool, exclude: String) throws -> [SyncEntry] {
        let left = FileEngine.canonicalURL(left)
        let right = FileEngine.canonicalURL(right)
        guard !FileEngine.isInside(left, right), !FileEngine.isInside(right, left) else { throw FindxError.message("同步文件夹必须互不包含。") }
        let fm = FileManager.default
        var result: [SyncEntry] = []
        let exclusions = exclude.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func scan(_ source: URL, _ target: URL) throws {
            for item in try FileEngine.list(source, hidden: hidden, recursive: true, traversePackages: true) {
                let relative = String(item.url.path.dropFirst(source.path.count + (source.path == "/" ? 0 : 1)))
                if exclusions.contains(where: { pattern in relative.split(separator: "/").contains { SearchMode.wildcard.matches(String($0), query: pattern) } }) { continue }
                if item.isSymlink { continue }
                let destination = target.appendingPathComponent(relative)
                if !fm.fileExists(atPath: destination.path) {
                    if !item.isDirectory { result.append(SyncEntry(source: item.url, destination: destination, relative: relative, reason: "目标不存在")) }
                    else if (try? fm.contentsOfDirectory(atPath: item.url.path).isEmpty) == true { result.append(SyncEntry(source: item.url, destination: destination, relative: relative, reason: "空文件夹")) }
                } else if !item.isDirectory {
                    let other = FileItem(destination)
                    guard !other.isDirectory else { throw FindxError.message("文件与文件夹冲突：\(relative)") }
                    if item.modified.timeIntervalSince(other.modified) > 1 { result.append(SyncEntry(source: item.url, destination: destination, relative: relative, reason: "源文件较新")) }
                    else if abs(item.modified.timeIntervalSince(other.modified)) <= 1 && item.size != other.size { throw FindxError.message("修改时间相同但大小不同，需手动处理：\(relative)") }
                }
            }
        }
        if direction != "left" { try scan(left, right) }
        if direction != "right" { try scan(right, left) }
        return result
    }
    static func apply(_ entry: SyncEntry) throws -> (created: URL, backup: URL?) {
        let fm = FileManager.default
        guard FileStamp(entry.source) == entry.sourceStamp, FileStamp(entry.destination) == entry.destinationStamp else { throw FindxError.message("文件在预览后发生变化，请重新预览：\(entry.relative)") }
        // Verify again before writing; symlinks in the target path must never redirect a write.
        let parent = entry.destination.deletingLastPathComponent()
        var cursor = parent
        while cursor.path != "/" {
            if (try? cursor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw FindxError.message("同步目标路径含符号链接：\(cursor.path)") }
            cursor.deleteLastPathComponent()
        }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let temporary = parent.appendingPathComponent(".findx-sync-" + UUID().uuidString)
        try fm.copyItem(at: entry.source, to: temporary)
        var backup: URL?
        do {
            guard FileStamp(entry.source) == entry.sourceStamp, FileStamp(entry.destination) == entry.destinationStamp else { throw FindxError.message("文件在同步期间发生变化，请重新预览：\(entry.relative)") }
            if fm.fileExists(atPath: entry.destination.path) {
                let old = parent.appendingPathComponent(".findx-backup-" + UUID().uuidString)
                try fm.moveItem(at: entry.destination, to: old); backup = old
            }
            try fm.moveItem(at: temporary, to: entry.destination)
            return (entry.destination, backup)
        } catch {
            if let backup { try? fm.moveItem(at: backup, to: entry.destination) }
            try? fm.removeItem(at: temporary); throw error
        }
    }
}
enum ProcessRunner {
    struct Result { var output: String; var status: Int32 }
    static func run(_ executable: String, _ arguments: [String], directory: URL? = nil, input: Data? = nil) throws -> Result {
        let p = Process(); p.executableURL = URL(fileURLWithPath: executable); p.arguments = arguments; p.currentDirectoryURL = directory
        // File-backed output avoids deadlocks when a child produces more than a pipe buffer of stderr.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("findx-process-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("output"); FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out); defer { try? handle.close() }
        p.standardOutput = handle; p.standardError = handle
        if let input { let inputURL = root.appendingPathComponent("input"); try input.write(to: inputURL); p.standardInput = try FileHandle(forReadingFrom: inputURL) }
        else { p.standardInput = FileHandle.nullDevice }
        try p.run(); p.waitUntilExit()
        let output = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        return Result(output: output, status: p.terminationStatus)
    }
    static func checked(_ executable: String, _ arguments: [String], directory: URL? = nil) throws -> String {
        let r = try run(executable, arguments, directory: directory)
        guard r.status == 0 else { throw FindxError.message(String(r.output.suffix(5000))) }; return r.output
    }
    static func helper(_ name: String) -> String? {
        let paths = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + name).path, "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name, "/usr/bin/" + name]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

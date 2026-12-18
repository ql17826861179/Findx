import AppKit
import Foundation
import UniformTypeIdentifiers

extension UTType { static let findxRemote = UTType(exportedAs: RemoteDrag.type) }

struct RemoteConnection: Codable, Identifiable {
    var id = UUID()
    var name: String
    var remote: String
    var nativeURL = ""
}

struct RemoteLocation: Equatable, Hashable {
    static let scheme = "findx-remote"
    let remote: String
    let path: String

    init(remote: String, path: String = "") {
        self.remote = remote
        let parts = path.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        self.path = parts.joined(separator: "/")
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = remote
        components.path = "/" + path
        return components.url ?? URL(string: "\(Self.scheme)://\(remote)/")!
    }

    var displayPath: String {
        remote + ":" + (path.isEmpty ? "/" : "/" + path)
    }

    var title: String {
        path.isEmpty ? remote : (path as NSString).lastPathComponent
    }

    var isRoot: Bool { path.isEmpty }

    var parent: RemoteLocation {
        guard !path.isEmpty else { return self }
        var parts = path.split(separator: "/").map(String.init)
        if !parts.isEmpty { parts.removeLast() }
        return RemoteLocation(remote: remote, path: parts.joined(separator: "/"))
    }

    func child(_ name: String) -> RemoteLocation {
        RemoteLocation(remote: remote, path: path.isEmpty ? name : path + "/" + name)
    }

    var breadcrumbs: [RemoteLocation] {
        var result = [RemoteLocation(remote: remote, path: "")]
        var current = ""
        for part in path.split(separator: "/").map(String.init) where !part.isEmpty {
            current = current.isEmpty ? part : current + "/" + part
            result.append(RemoteLocation(remote: remote, path: current))
        }
        return Array(result.suffix(4))
    }

    static func isValidRemoteName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z][A-Za-z0-9_-]{0,40}$"#, options: .regularExpression) != nil
    }

    static func parse(_ url: URL) -> RemoteLocation? {
        guard url.scheme?.lowercased() == scheme, let remote = url.host, isValidRemoteName(remote) else { return nil }
        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rawPath.split(separator: "/").contains("..") else { return nil }
        return RemoteLocation(remote: remote, path: rawPath)
    }

    static func parse(_ string: String) -> RemoteLocation? {
        guard string.hasPrefix(scheme + "://"), let url = URL(string: string) else { return nil }
        return parse(url)
    }

    static func parseAddress(_ input: String, knownRemotes: [String]) -> RemoteLocation? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = parse(trimmed) { return parsed }
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let remote = String(trimmed[..<colon])
        guard knownRemotes.contains(remote) || isValidRemoteName(remote) else { return nil }
        let rest = String(trimmed[trimmed.index(after: colon)...])
        guard !rest.hasPrefix("//"), !rest.split(separator: "/").contains("..") else { return nil }
        return RemoteLocation(remote: remote, path: rest)
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }
}

extension URL {
    var isRemoteFindx: Bool { scheme?.lowercased() == RemoteLocation.scheme }
    var remoteLocation: RemoteLocation? { RemoteLocation.parse(self) }
}

struct RemoteItem: Codable, Identifiable, Hashable {
    var Path: String
    var Name: String
    var Size: Int64
    var IsDir: Bool
    var ModTime: String?
    var id: String { Path }
}
enum RemoteEngine {
    static var config: URL { Persistence.root.appendingPathComponent("rclone.conf") }
    static func prepare() throws {
        if !FileManager.default.fileExists(atPath: config.path) { try Data().write(to: config); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path) }
    }
    static func run(_ args: [String]) throws -> String {
        try prepare()
        guard let helper = ProcessRunner.helper("rclone") else { throw FindxError.message("未找到 rclone 传输引擎，请重新安装完整的 Findx。") }
        return try ProcessRunner.checked(helper, args + ["--config", config.path, "--contimeout", "15s", "--timeout", "2m", "--retries", "1", "--low-level-retries", "1"])
    }
    static func endpoint(_ remote: String, _ path: String) -> String { remote + ":" + path }
    static func list(remote: String, path: String) throws -> [RemoteItem] {
        let data = try run(["lsjson", endpoint(remote, path)])
        return try JSONDecoder().decode([RemoteItem].self, from: Data(data.utf8)).sorted { $0.IsDir != $1.IsDir ? $0.IsDir : $0.Name.localizedStandardCompare($1.Name) == .orderedAscending }
    }
    static func list(location: RemoteLocation) throws -> [FileItem] {
        try list(remote: location.remote, path: location.path).map { FileItem(remote: location, item: $0) }
    }
    static func mkdir(remote: String, path: String, name: String) throws {
        try FileEngine.validName(name)
        _ = try run(["mkdir", endpoint(remote, child(path, name))])
    }
    static func rename(_ item: RemoteItem, remote: String, path: String, to newName: String) throws {
        try FileEngine.validName(newName)
        let existing = Set(try list(remote: remote, path: path).map(\.Name))
        guard !existing.contains(newName) else { throw FindxError.message("远程名称已存在。") }
        _ = try run(["moveto", endpoint(remote, child(path, item.Name)), endpoint(remote, child(path, newName)), "--immutable"])
    }
    static func delete(_ item: RemoteItem, remote: String, path: String) throws {
        try FileEngine.validName(item.Name)
        let command = item.IsDir ? "purge" : "deletefile"
        _ = try run([command, endpoint(remote, child(path, item.Name))])
    }
    static func downloadToTemp(_ item: RemoteItem, remote: String, path: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FindxRemotePreview", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try download(item, remote: remote, path: path, to: root)
    }
    static func remotes() throws -> [String] { try run(["listremotes"]).split(separator: "\n").map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ":\r")) } }
    static func child(_ path: String, _ name: String) -> String { path.isEmpty || path == "/" ? (path == "/" ? "/" : "") + name : path + "/" + name }
    static func uniqueName(_ name: String, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        let u = URL(fileURLWithPath: name), ext = u.pathExtension, stem = u.deletingPathExtension().lastPathComponent
        var i = 2
        while existing.contains(stem + " \(i)" + (ext.isEmpty ? "" : "." + ext)) { i += 1 }
        return stem + " \(i)" + (ext.isEmpty ? "" : "." + ext)
    }
    static func upload(_ url: URL, remote: String, path: String) throws {
        let existing = Set(try list(remote: remote, path: path).map(\.Name))
        let name = uniqueName(url.lastPathComponent, existing: existing)
        let command = FileItem(url).isDirectory ? "copy" : "copyto"
        _ = try run([command, url.path, endpoint(remote, child(path, name)), "--immutable"])
    }
    static func download(_ item: RemoteItem, remote: String, path: String, to folder: URL) throws -> URL {
        try FileEngine.validName(item.Name)
        let final = FileEngine.uniqueURL(folder.appendingPathComponent(item.Name))
        let temporary = folder.appendingPathComponent(".findx-download-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let command = item.IsDir ? "copy" : "copyto"
        _ = try run([command, endpoint(remote, child(path, item.Name)), temporary.path])
        if item.IsDir && !FileManager.default.fileExists(atPath: temporary.path) { try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true) }
        try FileManager.default.moveItem(at: temporary, to: final); return final
    }
    static func configure(name: String, type: String, options: [String: String], password: String) throws {
        guard name.range(of: #"^[A-Za-z][A-Za-z0-9_-]{0,40}$"#, options: .regularExpression) != nil else { throw FindxError.message("连接标识请使用字母开头的英文字母、数字、下划线或短横线。") }
        try prepare()
        guard !(try remotes()).contains(name) else { throw FindxError.message("连接标识已存在。") }
        var values = options.filter { !$0.value.isEmpty }; values["type"] = type
        if !password.isEmpty, let helper = ProcessRunner.helper("rclone") {
            let result = try ProcessRunner.run(helper, ["obscure", "-"], input: Data(password.utf8))
            guard result.status == 0 else { throw FindxError.message("无法保存连接密码。") }
            values[type == "s3" ? "secret_access_key" : "pass"] = type == "s3" ? password : result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if type == "sftp" { values["known_hosts_file"] = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/known_hosts").path }
        guard values.values.allSatisfy({ !$0.contains("\n") && !$0.contains("\r") }) else { throw FindxError.message("连接选项不能包含换行。") }
        let section = "\n[\(name)]\n" + values.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)\n" }.joined()
        var data = try Data(contentsOf: config); data.append(Data(section.utf8)); try data.write(to: config, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    }
    @MainActor static func configurationWizard() throws {
        try prepare()
        guard let helper = ProcessRunner.helper("rclone") else { return }
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = Persistence.root.appendingPathComponent("Configure Cloud.command")
        let body = "#!/bin/zsh\n" + quote(helper) + " config --config " + quote(config.path) + "\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)
    }
}

struct RemoteSelection {
    let remote: String
    let path: String
    let files: [RemoteItem]

    func copyArguments(_ file: RemoteItem, to target: String, folder: String, existing: Set<String>) throws -> [String] {
        try transferArguments(file, to: target, folder: folder, existing: existing, move: false)
    }

    func transferArguments(_ file: RemoteItem, to target: String, folder: String, existing: Set<String>, move: Bool) throws -> [String] {
        try FileEngine.validName(file.Name)
        for name in [remote,target] {
            guard !name.isEmpty, !name.hasPrefix("-"), name.rangeOfCharacter(from: CharacterSet(charactersIn: ":/\\").union(.controlCharacters)) == nil else {
                throw FindxError.message("无效的连接名称。")
            }
        }
        for directory in [path,folder] {
            guard !directory.split(separator:"/").contains(".."), !directory.contains("\\") else {
                throw FindxError.message("请使用不含上级跳转的远程路径。")
            }
        }
        let source = RemoteEngine.child(path,file.Name)
        if file.IsDir && remote.caseInsensitiveCompare(target) == .orderedSame {
            func parts(_ text:String) -> [Substring] { text.lowercased().split(separator:"/").filter { $0 != "." } }
            guard !parts(folder).starts(with:parts(source)) else { throw FindxError.message("不能复制到文件夹自身或其子目录。") }
        }
        let name = RemoteEngine.uniqueName(file.Name,existing:existing)
        let verb = move ? (file.IsDir ? "move" : "moveto") : (file.IsDir ? "copy" : "copyto")
        var args = [verb, RemoteEngine.endpoint(remote,source),
                    RemoteEngine.endpoint(target,RemoteEngine.child(folder,name)), "--immutable"]
        if file.IsDir { args.append("--create-empty-src-dirs") }
        return args
    }
}

// Only a one-use opaque ticket crosses the drag pasteboard.
@MainActor final class RemoteDrag {
    nonisolated static let type = "com.levyqian.Findx.remote-selection"
    nonisolated static let pasteboardType = NSPasteboard.PasteboardType(type)
    private var current: (Data, RemoteSelection)?
    func issueTicket(_ source: RemoteSelection) -> Data {
        let ticket = Data(UUID().uuidString.utf8)
        current = (ticket, source)
        return ticket
    }
    func register(_ source: RemoteSelection, on provider: NSItemProvider) {
        let ticket = issueTicket(source)
        provider.registerDataRepresentation(forTypeIdentifier:Self.type, visibility:.ownProcess) { completion in
            completion(ticket,nil)
            return nil
        }
    }
    func pasteboardItem(_ source: RemoteSelection) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(issueTicket(source), forType: Self.pasteboardType)
        return item
    }
    func canRead(from board: NSPasteboard) -> Bool {
        guard let ticket = board.pasteboardItems?.lazy.compactMap({ $0.data(forType: Self.pasteboardType) }).first,
              let expected = current?.0 else { return false }
        return expected == ticket
    }
    func take(from board: NSPasteboard) -> RemoteSelection? {
        guard let ticket = board.pasteboardItems?.lazy.compactMap({ $0.data(forType: Self.pasteboardType) }).first else { return nil }
        return take(ticket)
    }
    func take(_ ticket: Data) -> RemoteSelection? {
        guard let (expected,source) = current, expected == ticket else { return nil }
        current = nil
        return source
    }
}

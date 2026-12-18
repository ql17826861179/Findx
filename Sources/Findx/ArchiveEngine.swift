import Foundation
import CArchive

struct ArchiveEntry: Identifiable {
    let path: String
    let size: Int64
    let directory: Bool
    var id: String { path }
}
enum ArchiveEngine {
    static let extensions: Set<String> = ["zip", "7z", "rar", "tar", "gz", "bz2", "xz", "lzma", "lz4", "zst", "tgz", "tbz", "txz", "cab", "iso", "cpio", "ar", "war", "jar", "xar", "lzh", "lzip"]
    static func isArchive(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
    static func safePath(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.hasPrefix("\\") && !path.contains("\\") && !path.split(separator: "/").contains("..") && !path.contains("\0") && !(path.count > 1 && path.dropFirst().first == ":")
    }
    private static func reader(_ url: URL, password: String) throws -> OpaquePointer {
        guard let a = archive_read_new() else { throw FindxError.message("归档引擎无法启动。") }
        archive_read_support_filter_all(a); archive_read_support_format_all(a)
        if !password.isEmpty { password.withCString { _ = archive_read_add_passphrase(a, $0) } }
        let r = url.path.withCString { archive_read_open_filename(a, $0, 10240) }
        guard r == ARCHIVE_OK else { let message = archive_error_string(a).map(String.init(cString:)) ?? "无法读取归档"; archive_read_free(a); throw FindxError.message(message) }
        return a
    }
    static func entries(_ url: URL, password: String = "") throws -> [ArchiveEntry] {
        let a = try reader(url, password: password); defer { archive_read_free(a) }
        var result: [ArchiveEntry] = []; var entry: OpaquePointer?
        while true {
            let status = archive_read_next_header(a, &entry)
            if status == ARCHIVE_EOF { break }
            guard status >= ARCHIVE_WARN, let entry, let name = archive_entry_pathname(entry) else { throw FindxError.message(archive_error_string(a).map(String.init(cString:)) ?? "归档索引损坏") }
            let path = String(cString: name)
            guard safePath(path) else { throw FindxError.message("压缩包包含不安全路径：\(path)") }
            result.append(ArchiveEntry(path: path, size: archive_entry_size(entry), directory: archive_entry_filetype(entry) == 0o040000))
            archive_read_data_skip(a)
        }
        return result
    }
    static func extract(_ url: URL, to destination: URL, password: String = "") throws -> URL {
        let a = try reader(url, password: password); defer { archive_read_free(a) }
        let fm = FileManager.default
        let staging = destination.appendingPathComponent(".findx-extract-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        var entry: OpaquePointer?
        var total: Int64 = 0
        let capacity = (try? destination.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? Int64.max
        while true {
            let status = archive_read_next_header(a, &entry)
            if status == ARCHIVE_EOF { break }
            guard status >= ARCHIVE_WARN, let entry, let raw = archive_entry_pathname(entry) else { throw FindxError.message("压缩包损坏或密码错误。") }
            let path = String(cString: raw)
            guard safePath(path) else { throw FindxError.message("拒绝不安全归档路径：\(path)") }
            let type = archive_entry_filetype(entry)
            // Extract only regular files and directories. No symbolic/hard links, devices, or FIFOs.
            guard archive_entry_symlink(entry) == nil, archive_entry_hardlink(entry) == nil, type == 0o040000 || type == 0o100000 else { throw FindxError.message("为保证提取路径安全，此归档中的链接或特殊文件不予提取：\(path)") }
            let output = staging.appendingPathComponent(path)
            guard FileEngine.isInside(output, staging) else { throw FindxError.message("提取路径超出目标文件夹。") }
            if type == 0o040000 { try fm.createDirectory(at: output, withIntermediateDirectories: true); continue }
            try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: output.path) else { throw FindxError.message("归档中存在重复路径：\(path)") }
            fm.createFile(atPath: output.path, contents: nil)
            let handle = try FileHandle(forWritingTo: output)
            do {
                var buffer = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = archive_read_data(a, &buffer, buffer.count)
                    if n == 0 { break }
                    guard n > 0 else { throw FindxError.message(archive_error_string(a).map(String.init(cString:)) ?? "提取失败，请检查密码。") }
                    total += Int64(n)
                    guard total < capacity - 50_000_000 else { throw FindxError.message("可用空间不足，已停止提取。") }
                    try handle.write(contentsOf: Data(buffer.prefix(n)))
                }
                try handle.close()
                let permissions = Int(archive_entry_perm(entry)) & 0o777
                try? fm.setAttributes([.posixPermissions: permissions, .modificationDate: Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(entry)))], ofItemAtPath: output.path)
            } catch { try? handle.close(); throw error }
        }
        let name = url.deletingPathExtension().lastPathComponent
        let final = FileEngine.uniqueURL(destination.appendingPathComponent(name))
        try fm.moveItem(at: staging, to: final)
        return final
    }
    static func create(_ urls: [URL], to destination: URL, format: String) throws -> URL {
        guard !urls.isEmpty else { throw FindxError.message("请先选择文件。") }
        let parent = urls[0].deletingLastPathComponent()
        guard urls.allSatisfy({ $0.deletingLastPathComponent() == parent }) else { throw FindxError.message("压缩时请选择同一文件夹中的项目。") }
        let result = FileEngine.uniqueURL(destination)
        let temp = result.deletingLastPathComponent().appendingPathComponent(".findx-archive-" + UUID().uuidString + "." + format)
        defer { try? FileManager.default.removeItem(at: temp) }
        if format == "7z", let helper = ProcessRunner.helper("7zz") {
            _ = try ProcessRunner.checked(helper, ["a", "-t7z", temp.path, "--"] + urls.map(\.lastPathComponent), directory: parent)
        } else if format == "zip" {
            _ = try ProcessRunner.checked("/usr/bin/zip", ["-q", "-r", temp.path, "--"] + urls.map(\.lastPathComponent), directory: parent)
        } else {
            _ = try ProcessRunner.checked("/usr/bin/tar", ["-czf", temp.path, "--"] + urls.map(\.lastPathComponent), directory: parent)
        }
        try FileManager.default.moveItem(at: temp, to: result)
        return result
    }
    static func createAdvanced(_ urls: [URL], to destination: URL, format: String, password: String, volumeMB: Int, omitJunk: Bool) throws -> [URL] {
        guard !urls.isEmpty else { throw FindxError.message("请先选择文件。") }
        guard format == "zip" || format == "7z" else { return [try create(urls, to: destination, format: format)] }
        guard let helper = ProcessRunner.helper("7zz") else { throw FindxError.message("未找到 7-Zip 引擎。") }
        let parent = urls[0].deletingLastPathComponent()
        guard urls.allSatisfy({ $0.deletingLastPathComponent() == parent }) else { throw FindxError.message("请选择同一文件夹中的项目。") }
        let final = FileEngine.uniqueURL(destination)
        let staging = final.deletingLastPathComponent().appendingPathComponent(".findx-pack-" + UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let output = staging.appendingPathComponent(final.lastPathComponent)
        var args = ["a", "-t" + format, output.path]
        if !password.isEmpty { args += ["-p"]; if format == "7z" { args += ["-mhe=on"] } else { args += ["-mem=AES256"] } }
        if volumeMB > 0 { args += ["-v\(volumeMB)m"] }
        if omitJunk { args += ["-xr!.DS_Store", "-xr!__MACOSX"] }
        args += ["--"] + urls.map(\.lastPathComponent)
        let r = try ProcessRunner.run(helper, args, directory: parent, input: password.isEmpty ? nil : Data((password + "\n" + password + "\n").utf8))
        guard r.status == 0 else { throw FindxError.message("创建归档失败：" + String(r.output.suffix(2000))) }
        let generated = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
        // Never overwrite any existing volume. All output names are preflighted before committing.
        for file in generated { guard !fm.fileExists(atPath: final.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent).path) else { throw FindxError.message("目标分卷已存在，请更换归档名称。") } }
        var committed: [URL] = []
        do { for file in generated { let target = final.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent); try fm.moveItem(at: file, to: target); committed.append(target) } }
        catch { for file in committed { try? fm.moveItem(at: file, to: staging.appendingPathComponent(file.lastPathComponent)) }; throw error }
        return committed
    }
}

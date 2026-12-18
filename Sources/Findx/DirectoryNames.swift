import Foundation
import Darwin

enum DirectoryNames {
    // Folder menus read names and directory flags only. They never resolve aliases or wake cloud providers.
    static func folders(in url: URL, prefix: String = "", cancelled: () -> Bool = { false }) -> [URL] {
        guard let directory = opendir(url.path) else { return [] }; defer { closedir(directory) }
        var result: [URL] = []; let prefix = prefix.lowercased()
        while let entry = readdir(directory) {
            if cancelled() { return [] }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
            guard !name.hasPrefix("."), name.lowercased().hasPrefix(prefix) else { continue }
            let child = url.appendingPathComponent(name, isDirectory: true)
            var isDirectory = entry.pointee.d_type == UInt8(DT_DIR)
            if entry.pointee.d_type == UInt8(DT_UNKNOWN) { var info = stat(); if lstat(child.path, &info) == 0 { isDirectory = info.st_mode & S_IFMT == S_IFDIR } }
            if isDirectory { result.append(child) }
        }
        return result.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

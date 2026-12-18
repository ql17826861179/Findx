import Foundation
import UniformTypeIdentifiers

struct FileKindRule: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var extensions: String
    var suffixes: Set<String> { Set(extensions.lowercased().split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" || $0.isWhitespace }).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }) }
}
struct FileGroup: Equatable, Identifiable {
    var id: String
    var title: String
    var items: [FileItem]
}
enum FileListRow: Equatable {
    case group(id: String, title: String, count: Int)
    case file(FileItem)
    var item: FileItem? { if case .file(let item) = self { return item }; return nil }
}
enum FileGrouping {
    static func sections(_ items: [FileItem], mode: GroupMode, rules: [FileKindRule] = [], now: Date = Date(), calendar: Calendar = .current, descending: Bool = false) -> [FileGroup] {
        guard mode != .none else { return [FileGroup(id: "all", title: "", items: items)] }
        let rules = rules.map { ($0.name.trimmingCharacters(in: .whitespacesAndNewlines), $0.suffixes) }
        var groups: [String: FileGroup] = [:], ranks: [String: Int] = [:], pinned: [String: Int] = [:]
        for item in items {
            let keys: [(String, String, Int, Int)] // (id, title, rank, pin: -1 always top, 0 normal, 1 always bottom)
            switch mode {
            case .none: keys = []
            case .kind:
                let kind = kind(item, rules: rules)
                keys = [("kind:" + kind, kind, 0, item.isFolder ? -1 : 0)]
            case .modified, .created:
                let bucket = dateBucket(mode == .modified ? item.modified : item.created, now: now, calendar: calendar)
                keys = [(mode.rawValue + ":" + String(bucket.0), bucket.1, bucket.0, bucket.0 == 7 ? 1 : 0)]
            case .size:
                let bucket: (Int, String, Int)
                if item.isFolder { bucket = (-1, "文件夹", -1) }
                else if item.size == 0 { bucket = (0, "空文件", 0) }
                else if item.size < 1_000_000 { bucket = (1, "小于 1 MB", 0) }
                else if item.size < 100_000_000 { bucket = (2, "1 MB – 100 MB", 0) }
                else if item.size < 1_000_000_000 { bucket = (3, "100 MB – 1 GB", 0) }
                else { bucket = (4, "1 GB 及以上", 0) }
                keys = [("size:" + String(bucket.0), bucket.1, bucket.0, bucket.2)]
            case .tag:
                let tags = Set(item.tags.filter { !$0.isEmpty })
                if tags.isEmpty {
                    keys = [("tag:none", "无标签", 20, 1)]
                } else {
                    keys = tags.map { ("tag:" + $0, $0, FinderTag.colorRank($0) ?? 10, 0) }
                }
            case .fileExtension:
                if item.isFolder {
                    keys = [("ext:folder", "文件夹", -1, -1)]
                } else {
                    let ext = item.url.pathExtension.lowercased()
                    keys = ext.isEmpty ? [("ext:none", "无扩展名", 1, 1)] : [("ext:" + ext, ext.uppercased(), 0, 0)]
                }
            }
            for (id, title, rank, pin) in keys {
                if groups[id] == nil { groups[id] = FileGroup(id: id, title: title, items: []); ranks[id] = rank; pinned[id] = pin }
                groups[id]!.items.append(item)
            }
        }
        return groups.values.sorted { lhs, rhs in
            let lp = pinned[lhs.id, default: 0], rp = pinned[rhs.id, default: 0]
            if lp != rp { return lp < rp }
            let lr = ranks[lhs.id, default: 0], rr = ranks[rhs.id, default: 0]
            if lr != rr { return descending ? lr > rr : lr < rr }
            let comparison = lhs.title.localizedStandardCompare(rhs.title)
            if comparison == .orderedSame { return descending ? lhs.id > rhs.id : lhs.id < rhs.id }
            return descending ? comparison == .orderedDescending : comparison == .orderedAscending
        }
    }
    static func kind(_ item: FileItem, rules: [(String, Set<String>)]) -> String {
        if item.isFolder { return "文件夹" }
        let suffix = item.url.pathExtension.lowercased()
        if let rule = rules.first(where: { !$0.0.isEmpty && $0.1.contains(suffix) }) { return rule.0 }
        guard let type = UTType(filenameExtension: suffix) else { return item.kind.isEmpty ? "其他" : item.kind }
        if type.conforms(to: .application) { return "应用程序" }
        if type.conforms(to: .image) { return "图像" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "视频" }
        if type.conforms(to: .audio) { return "音频" }
        if type.conforms(to: .archive) { return "归档" }
        if type.conforms(to: .sourceCode) { return "源代码" }
        if type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) { return "文稿" }
        return item.kind.isEmpty ? "其他" : item.kind
    }
    static func dateBucket(_ date: Date, now: Date, calendar: Calendar) -> (Int, String) {
        guard date > .distantPast else { return (7, "日期未知") }
        let today = calendar.startOfDay(for: now), day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if days < 0 { return (0, "将来") }
        if days == 0 { return (1, "今天") }
        if days == 1 { return (2, "昨天") }
        if days < 7 { return (3, "过去 7 天") }
        if days < 30 { return (4, "过去 30 天") }
        if days < 365 { return (5, "过去一年") }
        return (6, "更早")
    }
    static func rows(_ groups: [FileGroup], collapsed: Set<String> = []) -> [FileListRow] {
        groups.flatMap { group in
            (group.id == "all" ? [] : [.group(id: group.id, title: group.title, count: group.items.count)]) + (collapsed.contains(group.id) ? [] : group.items.map(FileListRow.file))
        }
    }
    static func uniqueItems(_ groups: [FileGroup]) -> [FileItem] {
        var seen = Set<URL>(); return groups.flatMap(\.items).filter { seen.insert($0.url).inserted }
    }
}

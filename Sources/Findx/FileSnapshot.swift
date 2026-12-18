import Foundation

// One URL index serves selection, status and lookup without retaining another copy of every item.
struct DirectorySnapshot {
    let files: [FileItem]
    let positions: [URL: Int]

    init(_ files: [FileItem] = []) {
        self.files = files
        var positions = [URL: Int](minimumCapacity: files.count)
        for (offset, file) in files.enumerated() where positions[file.url] == nil {
            positions[file.url] = offset
        }
        self.positions = positions
    }

    func selection(_ urls: Set<URL>) -> [FileItem] {
        if urls.isEmpty { return [] }
        if urls.count > files.count / 4 {
            return files.enumerated().compactMap { index, file in
                urls.contains(file.url) && positions[file.url] == index ? file : nil
            }
        }
        return urls.compactMap { positions[$0] }.sorted().map { files[$0] }
    }
}

// Ungrouped directories use the sorted array directly. Only multi-tag files need multiple row numbers.
struct FileTableSnapshot {
    private let files: [FileItem]
    private let grouped: [FileListRow]
    let firstRow: [URL: Int]
    private let duplicates: [URL: IndexSet]
    let collapsed: Set<String>
    var count: Int { files.isEmpty ? grouped.count : files.count }

    init(_ groups: [FileGroup] = [], collapsed: Set<String> = []) {
        self.collapsed = collapsed
        if groups.count == 1, groups[0].id == "all", !collapsed.contains("all") {
            files = groups[0].items
            grouped = []
        } else {
            files = []
            grouped = FileGrouping.rows(groups, collapsed: collapsed)
        }
        var first = [URL:Int](minimumCapacity: max(files.count, grouped.count))
        var extra: [URL:IndexSet] = [:]
        for i in 0..<max(files.count, grouped.count) {
            guard let item = files.isEmpty ? grouped[i].item : files[i] else { continue }
            if let existing = first[item.url] {
                extra[item.url, default: IndexSet(integer: existing)].insert(i)
            } else { first[item.url] = i }
        }
        firstRow = first
        duplicates = extra
    }
    subscript(index: Int) -> FileListRow {
        files.isEmpty ? grouped[index] : .file(files[index])
    }
    func selectedRows(_ urls: Set<URL>) -> IndexSet {
        var rows = IndexSet()
        for url in urls {
            if let matches = duplicates[url] { rows.formUnion(matches) }
            else if let row = firstRow[url] { rows.insert(row) }
        }
        return rows
    }
    func firstSelectedDuplicate(_ url: URL, in selected: IndexSet) -> Int? {
        duplicates[url]?.intersection(selected).first
    }
}

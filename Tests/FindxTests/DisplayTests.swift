import XCTest
import AppKit
@testable import Findx

final class DisplayTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-display-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func file(_ name: String, size: UInt64 = 1, tags: [String] = []) throws -> FileItem {
        var url = root.appendingPathComponent(name)
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url); try handle.truncate(atOffset: size); try handle.close()
        if !tags.isEmpty { var values = URLResourceValues(); values.tagNames = tags; try url.setResourceValues(values) }
        return FileItem(url, rich: false, readTags: true)
    }
    func testKindRulesNormalizeSuffixesAndRespectPrecedence() throws {
        let invoice = try file("invoice.XLSX"), code = try file("helper.swift"), photo = try file("photo.png")
        let folder = root.appendingPathComponent("folder.xlsx"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let rules = [FileKindRule(name: "财务", extensions: ".XLSX， csv; .pdf"), FileKindRule(name: "报表", extensions: "xlsx")]
        let groups = FileGrouping.sections([invoice, code, photo, FileItem(folder)], mode: .kind, rules: rules)
        XCTAssertEqual(groups.first?.title, "文件夹")
        XCTAssertEqual(groups.first(where: { $0.title == "财务" })?.items.map(\.name), ["invoice.XLSX"])
        XCTAssertFalse(groups.contains { $0.title == "报表" }); XCTAssertTrue(groups.contains { $0.title == "图像" }); XCTAssertTrue(groups.contains { $0.title == "源代码" })
    }
    func testTagGroupsPreserveMembershipAndUniqueFileActions() throws {
        let tagged = try file("report.txt", tags: ["工作", "待办"]), untagged = try file("notes.txt")
        XCTAssertEqual(Set(tagged.tags), ["工作", "待办"])
        let groups = FileGrouping.sections([tagged, untagged], mode: .tag)
        XCTAssertEqual(Set(groups.filter { $0.items.contains(tagged) }.map(\.title)), ["工作", "待办"])
        XCTAssertEqual(groups.last?.title, "无标签")
        XCTAssertEqual(FileGrouping.uniqueItems(groups).count, 2)
        XCTAssertEqual(FileGrouping.rows(groups).compactMap(\.item).filter { $0 == tagged }.count, 2)
    }
    func testDirectoryScanReadsTagsOnlyWhenRequested() throws {
        _ = try file("tagged.txt", tags: ["工作", "待办"])
        let ordinary = try FileEngine.list(root, hidden: false)
        let grouped = try FileEngine.list(root, hidden: false, readTags: true)
        XCTAssertEqual(ordinary.count, 1); XCTAssertTrue(ordinary[0].tags.isEmpty)
        XCTAssertEqual(Set(grouped[0].tags), ["工作", "待办"])
        XCTAssertEqual(Set(FileGrouping.sections(grouped, mode: .tag).map(\.title)), ["工作", "待办"])
    }
    func testSizeBoundariesUseSparseFilesWithoutReadingContents() throws {
        let values: [UInt64] = [0, 999_999, 1_000_000, 100_000_000, 1_000_000_000]
        let items = try values.enumerated().map { try file("size-\($0.offset)", size: $0.element) }
        let groups = FileGrouping.sections(items, mode: .size)
        XCTAssertEqual(groups.map(\.title), ["空文件", "小于 1 MB", "1 MB – 100 MB", "100 MB – 1 GB", "1 GB 及以上"])
        XCTAssertEqual(groups.flatMap(\.items), items)
    }
    func testDateGroupsRespectCalendarDaysAcrossYearBoundary() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 12))!
        let previous = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23))!
        XCTAssertEqual(FileGrouping.dateBucket(previous, now: now, calendar: calendar).1, "昨天")
        XCTAssertEqual(FileGrouping.dateBucket(now.addingTimeInterval(24 * 3600), now: now, calendar: calendar).1, "将来")
        XCTAssertEqual(FileGrouping.dateBucket(.distantPast, now: now, calendar: calendar).1, "日期未知")
        let url = try file("dated.txt").url
        try FileManager.default.setAttributes([.modificationDate: previous], ofItemAtPath: url.path)
        XCTAssertEqual(FileGrouping.sections([FileItem(URL(fileURLWithPath: url.path))], mode: .modified, now: now, calendar: calendar).first?.title, "昨天")
    }
    func testCollapsedGroupsKeepHeadersAndDoNotCreateFileRows() throws {
        let a = try file("a.txt"), b = try file("b.png")
        let groups = FileGrouping.sections([a,b], mode: .kind)
        let collapsed = Set(groups.filter { $0.items.contains(a) }.map(\.id))
        let rows = FileGrouping.rows(groups, collapsed: collapsed)
        XCTAssertEqual(rows.compactMap(\.item), [b])
        XCTAssertEqual(rows.filter { $0.item == nil }.count, 2)
        XCTAssertEqual(FileGrouping.rows(FileGrouping.sections([a,b], mode: .none)), [.file(a), .file(b)])
    }
    func testFolderInheritanceUsesNearestAncestorAndPathBoundaries() {
        var library = NavigationLibrary()
        var parent = DisplayOptions(); parent.view = .icons
        var child = DisplayOptions(); child.view = .columns
        var exact = DisplayOptions(); exact.view = .gallery
        library.folders = ["/project": parent, "/project/client": child, "/project/client/report": exact]
        library.folderSubtrees = ["/project", "/project/client"]
        XCTAssertEqual(library.display(for: "/project/client/report")?.view, .gallery)
        XCTAssertEqual(library.display(for: "/project/client/notes")?.view, .columns)
        XCTAssertEqual(library.display(for: "/project/other")?.view, .icons)
        XCTAssertNil(library.display(for: "/projects/other"))
        XCTAssertEqual(library.display(for: "/project/client/report/child")?.view, .columns)
        library.defaultDisplay = exact
        XCTAssertEqual(library.display(for: "/projects/other")?.view, .gallery)
        XCTAssertEqual(library.display(for: "/project/client/../other")?.view, .icons)
    }
    func testProfileChangesOnlyDisplayAndPreservesNavigationAndIdentity() throws {
        var tab = TabState(path: root.path); tab.title = "项目"; tab.pinned = true; tab.locked = true
        tab.navigation = TabNavigation(current: BrowseState(path: root.path, query: "invoice", selectedPaths: [root.appendingPathComponent("invoice.txt").path]))
        var options = DisplayOptions(); options.view = .icons; options.grouping = .kind; options.textSize = 14; options.iconSize = 100
        let result = options.applying(to: tab)
        XCTAssertEqual(result.id, tab.id); XCTAssertEqual(result.path, tab.path); XCTAssertEqual(result.navigation, tab.navigation)
        XCTAssertEqual(result.title, tab.title); XCTAssertTrue(result.pinned); XCTAssertTrue(result.locked)
        XCTAssertEqual(result.view, .icons); XCTAssertEqual(result.grouping, .kind); XCTAssertEqual(result.textSize, 14); XCTAssertEqual(result.iconSize, 100)
        let decoded = try JSONDecoder().decode(DisplayOptions.self, from: JSONEncoder().encode(options)); XCTAssertEqual(decoded, options)
        options.textSize = .infinity; options.iconSize = -100
        XCTAssertEqual(options.applying(to: tab).textSize, 12); XCTAssertEqual(options.applying(to: tab).iconSize, 40)
    }
    func testLegacyLibraryDecodesAndNewSettingsRoundTrip() throws {
        let old = Data(#"{"groups":[],"profiles":[],"folders":{}}"#.utf8)
        var library = try JSONDecoder().decode(NavigationLibrary.self, from: old)
        XCTAssertNil(library.fileKinds); XCTAssertNil(library.folderSubtrees)
        library.fileKinds = [FileKindRule(name: "财务", extensions: "xlsx,csv")]
        library.profiles = [ViewProfile(name: "明细", options: DisplayOptions())]; library.folders["/tmp"] = DisplayOptions(); library.folderSubtrees = ["/tmp"]
        let decoded = try JSONDecoder().decode(NavigationLibrary.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(decoded.fileKinds, library.fileKinds); XCTAssertEqual(decoded.folderSubtrees, ["/tmp"]); XCTAssertEqual(decoded.profiles.first?.name, "明细")
    }
    @MainActor func testGroupingRefreshesCachedPresentationWithoutLosingSelection() async throws {
        let pane = PaneModel(PaneState(path: root.path)), a = try file("a.txt"), b = try file("b.png")
        pane.items = [a,b]; pane.selection = [a.url]; pane.setGrouping(.kind)
        for _ in 0..<100 where pane.presenting { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(pane.displayedGroups.count, 2); XCTAssertEqual(Set(pane.displayedItems), [a,b]); XCTAssertEqual(pane.selection, [a.url])
        let revision = pane.presentationRevision
        pane.selection = [b.url]; pane.toggleGroup(pane.displayedGroups[0].id)
        XCTAssertEqual(pane.presentationRevision, revision)
        XCTAssertEqual(pane.tab.collapsedGroups?.count, 1)
    }
    @MainActor func testSavedFolderDisplayAppliesOnHistoryNavigation() async throws {
        let child = root.appendingPathComponent("child"); try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let workspace = Workspace(name: "display", paths: [root.path])
        let app = AppModel(state: SessionState(workspaces: [workspace], currentWorkspace: workspace.id), loadDirectories: false, persistSession: false)
        let pane = app.activePane; pane.tab.view = .icons; pane.tab.grouping = .size; app.saveFolderDisplay(pane, includeChildren: true)
        pane.navigate(child); XCTAssertEqual(pane.tab.view, .icons); XCTAssertEqual(pane.tab.grouping, .size)
        pane.tab.view = .gallery; app.saveFolderDisplay(pane)
        pane.goBack(); XCTAssertEqual(pane.tab.view, .icons)
        pane.goForward(); XCTAssertEqual(pane.tab.view, .gallery)
        app.removeFolderDisplay(child.path); pane.goBack(); pane.goForward(); XCTAssertEqual(pane.tab.view, .icons)
    }
}

extension DisplayTests {
    func testFinderTagColorNumbersAndCustomNames() {
        XCTAssertEqual(FinderTag.decode(["合同\n6", "自定义\n4", "另一个\n6", "无色\n0", "Red", "未知\n9"]), [.red, .blue])
        XCTAssertEqual(FinderTag.decode((1...7).map { "a\n\($0)" }), [.gray, .green, .purple, .blue, .yellow, .red, .orange])
    }

    func testFinderTagOnFileAndFolder() async throws {
        let fileURL = try file("document.txt").url
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for url in [fileURL, folder] {
            try FinderTag.set("Red", on: url)
            let red = await FinderTag.read(url)
            XCTAssertEqual(red, [.red])
            try FinderTag.set("Green", on: url)
            let green = await FinderTag.read(url)
            XCTAssertEqual(green, [.green])
            try FinderTag.set(nil, on: url)
            let cleared = await FinderTag.read(url)
            XCTAssertTrue(cleared.isEmpty)
        }
    }
}

extension DisplayTests {
    @MainActor func testFolderIconUsesTagWithoutMutatingOriginal() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                          bytesPerRow: 128, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 0.38, green: 0.76, blue: 0.93, alpha: 1)
        ctx.fill(CGRect(x: 4, y: 4, width: 24, height: 24))
        let original = NSImage(cgImage: try XCTUnwrap(ctx.makeImage()), size: NSSize(width: 16, height: 16))
        let before = original.tiffRepresentation
        for tag in FinderTag.allCases {
            let image = tag.folderIcon(original, size: 16)
            let output = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            ctx.setBlendMode(.copy)
            ctx.draw(output, in: CGRect(x: 0, y: 0, width: 32, height: 32))
            let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            let center = 16 * ctx.bytesPerRow + 16 * 4
            let target = try XCTUnwrap(tag.color.usingColorSpace(.sRGB))
            for (offset, channel) in [target.redComponent, target.greenComponent, target.blueComponent].enumerated() {
                XCTAssertEqual(CGFloat(bytes[center + offset]) / 255, channel, accuracy: 0.01)
            }
            XCTAssertEqual(bytes[3], 0)
        }
        XCTAssertEqual(original.tiffRepresentation, before)
    }

    func testCustomMultiLevelSortRespectsPriorityAndUntaggedLast() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        func timed(_ name: String, size: UInt64, date: Date, tags: [String] = []) throws -> FileItem {
            let item = try file(name, size: size, tags: tags)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item.url.path)
            return FileItem(item.url, rich: false, readTags: true)
        }
        let redOld = try timed("b-red-old.txt", size: 500, date: now.addingTimeInterval(-3600), tags: ["Red"])
        let redNew = try timed("a-red-new.txt", size: 100, date: now, tags: ["Red"])
        let greenBig = try timed("green-big.txt", size: 900, date: now.addingTimeInterval(-100), tags: ["Green"])
        let plainSmall = try timed("plain-small.txt", size: 50, date: now.addingTimeInterval(600))
        let plainBig = try timed("plain-big.txt", size: 2000, date: now.addingTimeInterval(600))

        // Priority: 1. Tag (ascending: Red -> Green -> untagged), 2. Modified (newest first), 3. Size (largest first)
        let rules = [
            SortRule(field: .tag, ascending: true),
            SortRule(field: .modified, ascending: false),
            SortRule(field: .size, ascending: false)
        ]
        let sorted = FileItem.sorted([plainSmall, greenBig, redOld, plainBig, redNew], rules: rules, foldersFirst: false)
        XCTAssertEqual(sorted.map(\.name), ["a-red-new.txt", "b-red-old.txt", "green-big.txt", "plain-big.txt", "plain-small.txt"])

        // Reverse tag order still keeps untagged items at the bottom
        let reverseTagRules = [
            SortRule(field: .tag, ascending: false),
            SortRule(field: .name, ascending: true)
        ]
        let reversed = FileItem.sorted([plainSmall, greenBig, redNew], rules: reverseTagRules, foldersFirst: false)
        XCTAssertEqual(reversed.map(\.name), ["green-big.txt", "a-red-new.txt", "plain-small.txt"])

        // Disabled rules are ignored
        let disabledTag = [
            SortRule(field: .tag, ascending: true, enabled: false),
            SortRule(field: .size, ascending: false, enabled: true)
        ]
        let bySizeOnly = FileItem.sorted([redNew, plainBig, greenBig], rules: disabledTag, foldersFirst: false)
        XCTAssertEqual(bySizeOnly.map(\.name), ["plain-big.txt", "green-big.txt", "a-red-new.txt"])
    }

    func testGroupingByExtensionAndDescendingOrder() throws {
        let a = try file("alpha.pdf", size: 100)
        let b = try file("beta.xlsx", size: 5_000_000)
        let c = try file("readme", size: 0)
        let extGroups = FileGrouping.sections([b, c, a], mode: .fileExtension)
        XCTAssertEqual(extGroups.map(\.title), ["PDF", "XLSX", "无扩展名"])

        let sizeDesc = FileGrouping.sections([a, b, c], mode: .size, descending: true)
        XCTAssertEqual(sizeDesc.map(\.title), ["1 MB – 100 MB", "小于 1 MB", "空文件"])
    }
}

import XCTest
import CoreServices
import Darwin
@testable import Findx

final class SearchTests: XCTestCase {
    func testNativeSpotlightFindsInstalledApplicationWithoutReadingDirectory() async throws {
        guard FileManager.default.fileExists(atPath: "/Applications/Findx.app") else { throw XCTSkip("Requires installed Findx as a known indexed fixture") }
        var specification = SearchSpecification(); specification.name = "Findx.app"; specification.nameMode = .exact; specification.kind = .application
        let result = try await SpotlightEngine.search(expression: specification.expression(syntax: SearchSyntax()), roots: ["/Applications"])
        XCTAssertTrue(result.files.contains { $0.url.path == "/Applications/Findx.app" }); XCTAssertFalse(result.truncated)
        let app = try XCTUnwrap(result.files.first { $0.url.path == "/Applications/Findx.app" }); XCTAssertTrue(app.isDirectory); XCTAssertTrue(app.isPackage); XCTAssertFalse(app.isFolder)
    }
    func testTermsHandleAndOrExclusionQuotesAndEscapes() throws {
        let groups = try SearchTerms.parse("annual \"cash flow\" -draft | final \\-literal",syntax:SearchSyntax())
        XCTAssertEqual(groups,[[SearchTerm(value:"annual",excluded:false),SearchTerm(value:"cash flow",excluded:false),SearchTerm(value:"draft",excluded:true)],[SearchTerm(value:"final",excluded:false),SearchTerm(value:"-literal",excluded:false)]])
        XCTAssertEqual(try SearchTerms.parse("\"-literal\"",syntax:SearchSyntax()).first?.first?.excluded,false)
        for invalid in ["-","\"\"","foo |","| foo","foo || bar","\"open","foo\\"] { XCTAssertThrowsError(try SearchTerms.parse(invalid,syntax:SearchSyntax())) }
    }
    func testCustomUnicodeSeparatorsAndAmbiguousSyntaxRejection() throws {
        var syntax = SearchSyntax(); syntax.or = "或者";syntax.and = "且";syntax.exclude = "非"
        XCTAssertEqual(try SearchTerms.parse("收入且非草稿或者\"非公开\"",syntax:syntax),[[SearchTerm(value:"收入",excluded:false),SearchTerm(value:"草稿",excluded:true)],[SearchTerm(value:"非公开",excluded:false)]])
        syntax.and = "或";XCTAssertThrowsError(try syntax.validate())
        syntax.and = "";XCTAssertThrowsError(try syntax.validate())
    }
    func testSizeBoundariesAreExactAndInvalidRangesRejected() throws {
        XCTAssertEqual(try SearchSpecification.size("1.5",unit:.mb,minimum:true),1_500_000)
        XCTAssertEqual(try SearchSpecification.size("0.1",unit:.bytes,minimum:true),1)
        XCTAssertEqual(try SearchSpecification.size("0.9",unit:.bytes,minimum:false),0)
        XCTAssertEqual(try SearchSpecification.size(String(Int64.max),unit:.bytes,minimum:false),Int64.max)
        for invalid in ["-1","nan","1e9","1 MB","9999999999999999999999999999999999999999999999999999"] { XCTAssertThrowsError(try SearchSpecification.size(invalid,unit:.gb,minimum:true)) }
        var request = SearchSpecification();request.minimumSize = "2";request.maximumSize = "1";XCTAssertThrowsError(try request.expression(syntax:SearchSyntax()))
    }
    func testDateRangesUseInclusiveDaysAndRelativeDatesRecompute() throws {
        var calendar = Calendar(identifier:.gregorian);calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let now = Date(timeIntervalSince1970:1_800_000_000)
        var rule = SearchDateRule();rule.mode = .today
        let bounds = try XCTUnwrap(rule.bounds(now:now,calendar:calendar));XCTAssertEqual(bounds.0,calendar.startOfDay(for:now));XCTAssertEqual(bounds.1.timeIntervalSince(bounds.0),86400)
        rule.mode = .last7
        let first = try XCTUnwrap(rule.bounds(now:now,calendar:calendar)), next = try XCTUnwrap(rule.bounds(now:now.addingTimeInterval(86400),calendar:calendar))
        XCTAssertEqual(next.0.timeIntervalSince(first.0),86400)
        rule.mode = .range;rule.from = now;rule.through = now.addingTimeInterval(-86400);XCTAssertThrowsError(try rule.bounds(now:now,calendar:calendar))
        rule.from = Date(timeIntervalSinceReferenceDate:.infinity);XCTAssertThrowsError(try rule.bounds(now:now,calendar:calendar))
    }
    func testScopeNormalizationDoesNotConfuseSiblingPrefixes() throws {
        var request = SearchSpecification();request.scope = .custom;request.paths = ["/Users/Shared/root","/Users/Shared/root/sub","/Users/Shared/root2","/Users/Shared/root/../root"]
        XCTAssertEqual(Set(try request.roots(folder:"/",workspace:[])),["/Users/Shared/root","/Users/Shared/root2"])
        request.paths = [];XCTAssertThrowsError(try request.roots(folder:"/",workspace:[]))
        request.paths = ["relative"];XCTAssertThrowsError(try request.roots(folder:"/",workspace:[]))
        request.scope = .global;XCTAssertEqual(try request.roots(folder:"/",workspace:[]),[])
        XCTAssertEqual(SpotlightPaths.logical("/System/Volumes/Data/Applications/Findx.app"),"/Applications/Findx.app")
        XCTAssertEqual(SpotlightPaths.logical("/System/Volumes/Data/Applications2/file"),"/System/Volumes/Data/Applications2/file")
    }
    func testSavedSearchFreezesRootsAndSyntaxAndRoundTrips() throws {
        var specification = SearchSpecification();specification.name = "annual | final";specification.scope = .workspace
        let saved = SavedSearch(name:"报表",specification:specification,roots:["/Users/Shared/reports"],syntax:SearchSyntax())
        XCTAssertEqual(saved.specification.scope,.custom);XCTAssertEqual(saved.specification.paths,["/Users/Shared/reports"])
        var library = SearchLibrary();library.saved = [saved];library.syntax.or = ";";try library.validate()
        XCTAssertEqual(try JSONDecoder().decode(SearchLibrary.self,from:JSONEncoder().encode(library)),library)
        library.saved.append(saved);XCTAssertThrowsError(try library.validate())
    }
    func testEmptyAndMalformedConditionsCannotStartAnAccidentalGlobalSearch() throws {
        var request = SearchSpecification();request.scope = .global;XCTAssertThrowsError(try request.expression(syntax:SearchSyntax()))
        request.kind = .custom;XCTAssertThrowsError(try request.expression(syntax:SearchSyntax()))
        request.extensions = "xlsx,csv";let expression = try request.expression(syntax:SearchSyntax());XCTAssertTrue(expression.contains("*.xlsx"));XCTAssertTrue(expression.contains("*.csv"))
        request.types = "public.image\") || true";XCTAssertThrowsError(try request.expression(syntax:SearchSyntax()))
        request.types = "public.image";request.extensions = "bad/*";XCTAssertThrowsError(try request.expression(syntax:SearchSyntax()))
    }
    func testMetadataResultConstructionDoesNotNeedTheTargetToExist() {
        let url = URL(fileURLWithPath:"/no-such-location/.hidden/one\ntwo.txt")
        let file = FileItem(metadata:["kMDItemFSName":"one\ntwo.txt","kMDItemFSSize":NSNumber(value:1500),"kMDItemContentTypeTree":["public.text"],"kMDItemUserTags":["工作\n6"]],url:url)
        XCTAssertEqual(file.name,"one\ntwo.txt");XCTAssertEqual(file.size,1500);XCTAssertEqual(file.tags,["工作"]);XCTAssertTrue(file.isHidden)
    }
    func testNativeQueryTreatsInputAsLiteralAndSupportsWildcardMode() async throws {
        guard FileManager.default.fileExists(atPath:"/Applications/Findx.app") else { throw XCTSkip("Requires installed Findx") }
        var request = SearchSpecification();request.name = "Findx*.app";request.nameMode = .wildcard
        let wildcard = try await SpotlightEngine.search(expression:request.expression(syntax:SearchSyntax()),roots:["/Applications"])
        XCTAssertTrue(wildcard.files.contains {$0.url.path == "/Applications/Findx.app"})
        request.nameMode = .words
        let literal = try await SpotlightEngine.search(expression:request.expression(syntax:SearchSyntax()),roots:["/Applications"]);XCTAssertFalse(literal.files.contains {$0.url.path == "/Applications/Findx.app"})
        request.nameMode = .exact;request.name = "Findx.app\") || kMDItemFSName == \"*"
        let injected = try await SpotlightEngine.search(expression:request.expression(syntax:SearchSyntax()),roots:["/Applications"]);XCTAssertEqual(injected.rawCount,0)
    }
    func testNativeQueryLimitAndCancellation() async throws {
        let capped = try await SpotlightEngine.search(expression:"kMDItemContentTypeTree == \"com.apple.application-bundle\"",roots:["/Applications"],limit:2)
        XCTAssertLessThanOrEqual(capped.files.count,2);XCTAssertLessThanOrEqual(capped.rawCount,3)
        if capped.rawCount == 3 { XCTAssertTrue(capped.truncated) }
        let task = Task { try await SpotlightEngine.search(expression:"kMDItemFSName == \"*\"",roots:[]) };task.cancel()
        do { _ = try await task.value;XCTFail("Cancelled query returned a result") } catch is CancellationError {} catch { XCTFail("Unexpected cancellation error: \(error)") }
    }
    @MainActor func testSearchSelectionAndSortingDoNotChangeWorkspacePaneIdentity() async throws {
        let hub = SessionHub(state:.initial(),persist:false), app = AppModel(loadDirectories:false,hub:hub), search = SpotlightSearchModel(hub:hub)
        let before = hub.state.workspaces[0].activePane
        let file = FileItem(metadata:["kMDItemFSName":"fixture.txt"],url:URL(fileURLWithPath:"/tmp/fixture.txt"))
        search.pane.items = [file];search.pane.selection = [file.url];search.pane.tab.sort = .size
        await Task.yield();XCTAssertEqual(hub.state.workspaces[0].activePane,before);XCTAssertEqual(app.activePane.id,before);try hub.state.validate()
        search.cancel()
    }
    @MainActor func testSavedSearchDeleteCanBeUndoneWithoutChangingOtherRecords() throws {
        let app = AppModel(state:.initial(),loadDirectories:false,persistSession:false), search = SpotlightSearchModel(hub:app.hub)
        var specification = SearchSpecification();specification.name = "report";specification.scope = .global
        let first = SavedSearch(name:"一",specification:specification,roots:[]), second = SavedSearch(name:"二",specification:specification,roots:[])
        var library = SearchLibrary();library.saved = [first,second];app.searchLibrary = library
        search.delete(first.id,app:app);XCTAssertEqual(app.searchLibrary.saved,[second]);search.undoDelete(app);XCTAssertEqual(Set(app.searchLibrary.saved.map(\.id)),[first.id,second.id]);try app.hub.state.validate()
    }
    func testStructuredMetadataSearchAgainstExplicitlyImportedSyntheticFixture() async throws {
        guard let path = ProcessInfo.processInfo.environment["FINDX_SEARCH_INDEX_TEST_ROOT"] else { throw XCTSkip("Set FINDX_SEARCH_INDEX_TEST_ROOT for scoped native indexing verification") }
        let folder = URL(fileURLWithPath:path).appendingPathComponent("Findx-search-index-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false);defer { try? FileManager.default.removeItem(at:folder) }
        var file = folder.appendingPathComponent("Findx invoice alpha.txt")
        let content = "FindxContentNeedle " + String(repeating:"x",count:1480);try Data(content.utf8).write(to:file,options:.withoutOverwriting)
        try Data("draft".utf8).write(to:folder.appendingPathComponent("Findx invoice draft.txt"),options:.withoutOverwriting)
        var tags = URLResourceValues();tags.tagNames = ["工作"];try file.setResourceValues(tags)
        let comment = try PropertyListSerialization.data(fromPropertyList:"FindxCommentNeedle",format:.binary,options:0)
        let status = comment.withUnsafeBytes { setxattr(file.path,"com.apple.metadata:kMDItemFinderComment",$0.baseAddress,comment.count,0,0) };XCTAssertEqual(status,0)
        _ = try ProcessRunner.checked("/usr/bin/mdimport",["-i",folder.path])
        var indexed = false
        for _ in 0..<40 {
            let ready = try await SpotlightEngine.search(expression:"kMDItemTextContent == \"*FindxContentNeedle*\"cd",roots:[folder.path])
            if ready.files.contains(where:{$0.url.lastPathComponent == file.lastPathComponent}) { indexed = true;break };try await Task.sleep(nanoseconds:250_000_000)
        }
        XCTAssertTrue(indexed,"Scoped fixture did not become indexed")
        var request = SearchSpecification();request.name = "Findx invoice -draft";request.content = "FindxContentNeedle";request.comment = "FindxCommentNeedle";request.kind = .document;request.tags = ["工作"];request.minimumSize = "1";request.maximumSize = "2";request.sizeUnit = .kb;request.created.mode = .today;request.modified.mode = .today
        let results = try await SpotlightEngine.search(expression:request.expression(syntax:SearchSyntax()),roots:[folder.path])
        XCTAssertEqual(results.files.map(\.url.lastPathComponent),[file.lastPathComponent])
    }
    func testNativeLiveQueryReceivesNewIndexedMatches() async throws {
        guard let root = ProcessInfo.processInfo.environment["FINDX_SEARCH_INDEX_TEST_ROOT"] else { throw XCTSkip("Set FINDX_SEARCH_INDEX_TEST_ROOT for live indexing verification") }
        let folder = URL(fileURLWithPath:root).appendingPathComponent("Findx-search-live-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false);defer { try? FileManager.default.removeItem(at:folder) }
        let first = folder.appendingPathComponent("Findx-live-first.txt"), second = folder.appendingPathComponent("Findx-live-second.txt")
        try Data("first".utf8).write(to:first,options:.withoutOverwriting)
        _ = try ProcessRunner.checked("/usr/bin/mdimport",["-i",folder.path])
        let found = try await withThrowingTaskGroup(of:Bool.self) { group in
            group.addTask {
                var added = false
                for try await result in SpotlightEngine.updates(expression:"kMDItemFSName == \"Findx-live-*.txt\"cd",roots:[folder.path]) {
                    let names = Set(result.files.map(\.name))
                    if !added,names.contains(first.lastPathComponent) {
                        try Data("second".utf8).write(to:second,options:.withoutOverwriting);added = true
                        _ = try ProcessRunner.checked("/usr/bin/mdimport",["-i",folder.path])
                    } else if added,names.contains(second.lastPathComponent) { return true }
                }
                return false
            }
            group.addTask { try await Task.sleep(nanoseconds:15_000_000_000);throw FindxError.message("Live Spotlight fixture did not update") }
            let value = try await group.next()!;group.cancelAll();return value
        }
        XCTAssertTrue(found)
    }
    @MainActor func testReplacingSearchIgnoresOldResultsAndCancelStopsObservation() async throws {
        let app = AppModel(state:.initial(),loadDirectories:false,persistSession:false), search = SpotlightSearchModel(hub:app.hub)
        search.request.name = "Findx.app";search.request.nameMode = .exact;search.request.scope = .custom;search.request.paths = ["/Applications"]
        search.run(app);search.request.name = "Findx-missing-" + UUID().uuidString;search.run(app)
        for _ in 0..<100 where search.loading { try await Task.sleep(nanoseconds:10_000_000) }
        XCTAssertFalse(search.loading);XCTAssertNil(search.error);XCTAssertTrue(search.pane.items.isEmpty);XCTAssertTrue(search.observing)
        search.cancel();XCTAssertFalse(search.observing);try app.hub.state.validate()
    }
    @MainActor func testSearchRevealUsesCurrentTabNewTabAndNewWindowWithoutInvalidPaneIDs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-search-reveal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false);defer { try? FileManager.default.removeItem(at:folder) }
        let url = folder.appendingPathComponent("file.txt");try Data("fixture".utf8).write(to:url)
        let file = FileItem(url), coordinator = WorkspaceWindows(state:.initial(),persist:false,loadDirectories:false), app = coordinator.activeModel
        var opened: [UUID] = [];coordinator.openWindow = { opened.append($0) }
        let original = app.activePane.tab.id
        coordinator.revealSearchResult(file,destination:.current,from:app)
        XCTAssertEqual(app.activePane.tab.id,original);XCTAssertEqual(app.activePane.url.path,folder.path);XCTAssertEqual(app.activePane.selection,[url])
        coordinator.revealSearchResult(file,destination:.tab,from:app)
        XCTAssertNotEqual(app.activePane.tab.id,original);XCTAssertEqual(app.activePane.state.tabs.count,2)
        let workspaces = coordinator.hub.state.workspaces.count
        coordinator.revealSearchResult(file,destination:.window,from:app)
        XCTAssertEqual(coordinator.hub.state.workspaces.count,workspaces + 1);XCTAssertEqual(coordinator.hub.state.workspaces.last?.panes[0].tabs[0].path,folder.path)
        XCTAssertFalse(opened.isEmpty);try coordinator.hub.state.validate()
    }
}

import CoreServices
import Foundation

struct SearchSyntax: Codable, Equatable {
    var or = "|"
    var and = " "
    var exclude = "-"
    func validate() throws {
        let values = [or,and,exclude]
        guard values.allSatisfy({ !$0.isEmpty && $0.count <= 8 && !$0.contains("\"") && !$0.contains("\\") && !$0.contains("\0") }),
              !or.allSatisfy(\.isWhitespace), !exclude.allSatisfy(\.isWhitespace) else { throw FindxError.message("搜索分隔符无效。") }
        for i in values.indices { for j in values.indices where i != j { guard !values[i].hasPrefix(values[j]) else { throw FindxError.message("搜索分隔符不能重复或互为前缀。") } } }
    }
}
struct SearchTerm: Equatable { var value: String; var excluded: Bool }
enum SearchTerms {
    static func parse(_ text: String, syntax: SearchSyntax) throws -> [[SearchTerm]] {
        try syntax.validate()
        guard text.utf8.count <= 8192, !text.contains("\0") else { throw FindxError.message("搜索文字过长或包含无效字符。") }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let input = Array(text), or = Array(syntax.or), and = Array(syntax.and), exclude = Array(syntax.exclude)
        var groups: [[SearchTerm]] = [[]], token = "", quoted = false, started = false, excluded = false, i = 0
        func matches(_ value: [Character]) -> Bool { i + value.count <= input.count && Array(input[i..<i + value.count]) == value }
        func finish() throws {
            guard started else { return }
            guard !token.isEmpty else { throw FindxError.message("排除前缀或引号后缺少搜索文字。") }
            groups[groups.count - 1].append(SearchTerm(value: token, excluded: excluded)); token = ""; started = false; excluded = false
        }
        while i < input.count {
            let char = input[i]
            if char == "\\" {
                guard i + 1 < input.count else { throw FindxError.message("搜索文字末尾缺少转义字符。") }
                started = true; token.append(input[i + 1]); i += 2; continue
            }
            if char == "\"" { quoted.toggle(); started = true; i += 1; continue }
            if !quoted {
                if matches(or) {
                    try finish(); guard !groups.last!.isEmpty else { throw FindxError.message("或者分隔符两侧需要搜索条件。") }
                    groups.append([]); i += or.count; continue
                }
                let whitespace = syntax.and == " " && char.isWhitespace
                if whitespace || matches(and) { try finish(); i += whitespace ? 1 : and.count; continue }
                if !started, matches(exclude) { started = true; excluded = true; i += exclude.count; continue }
            }
            started = true; token.append(char); i += 1
        }
        guard !quoted else { throw FindxError.message("搜索引号未闭合。") }
        try finish(); guard !groups.last!.isEmpty, groups.flatMap({ $0 }).count <= 128 else { throw FindxError.message("搜索条件为空或过多。") }
        return groups
    }
}
enum SearchScope: String, Codable, CaseIterable, Identifiable {
    case folder, workspace, global, custom
    var id: String { rawValue }
    var title: String { switch self { case .folder: "当前文件夹"; case .workspace: "当前工作区"; case .global: "此 Mac"; case .custom: "指定文件夹" } }
}
enum SearchNameMode: String, Codable, CaseIterable, Identifiable {
    case words, wildcard, exact
    var id: String { rawValue }
    var title: String { switch self { case .words: "关键字"; case .wildcard: "通配符"; case .exact: "完整名称" } }
}
enum SearchKind: String, Codable, CaseIterable, Identifiable {
    case any, folder, application, document, image, audio, video, pdf, archive, source, spreadsheet, presentation, custom
    var id: String { rawValue }
    var title: String { switch self {
    case .any: "任意"; case .folder: "文件夹"; case .application: "应用程序"; case .document: "文稿"; case .image: "图像"; case .audio: "音频"; case .video: "影片"; case .pdf: "PDF"; case .archive: "归档"; case .source: "源代码"; case .spreadsheet: "电子表格"; case .presentation: "演示文稿"; case .custom: "自定义" }
    }
    var types: [String] { switch self {
    case .any,.custom: []; case .folder: ["public.folder"]; case .application: ["com.apple.application-bundle"]
    case .document: ["public.text","com.adobe.pdf","public.composite-content","public.spreadsheet","public.presentation"]
    case .image: ["public.image"]; case .audio: ["public.audio"]; case .video: ["public.movie"]; case .pdf: ["com.adobe.pdf"]; case .archive: ["public.archive"]
    case .source: ["public.source-code"]; case .spreadsheet: ["public.spreadsheet"]; case .presentation: ["public.presentation"] }
    }
}
enum SearchDateMode: String, Codable, CaseIterable, Identifiable {
    case any, today, last7, last30, range
    var id: String { rawValue }
    var title: String { switch self { case .any: "不限"; case .today: "今天"; case .last7: "最近 7 天"; case .last30: "最近 30 天"; case .range: "日期范围" } }
}
struct SearchDateRule: Codable, Equatable {
    var mode: SearchDateMode = .any
    var from = Date()
    var through = Date()
    func bounds(now: Date, calendar: Calendar) throws -> (Date, Date)? {
        if mode == .any { return nil }
        guard now.timeIntervalSinceReferenceDate.isFinite, abs(now.timeIntervalSinceReferenceDate) < 250_000_000_000 else { throw FindxError.message("搜索日期无效。") }
        switch mode {
        case .any: return nil
        case .today: let start = calendar.startOfDay(for: now); guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { throw FindxError.message("日历日期无效。") }; return (start,end)
        case .last7,.last30: guard let start = calendar.date(byAdding: .day, value: mode == .last7 ? -7 : -30, to: now) else { throw FindxError.message("日历日期无效。") }; return (start, now.addingTimeInterval(0.001))
        case .range:
            guard [from,through].allSatisfy({ $0.timeIntervalSinceReferenceDate.isFinite && abs($0.timeIntervalSinceReferenceDate) < 250_000_000_000 }) else { throw FindxError.message("搜索日期无效。") }
            let start = calendar.startOfDay(for: from)
            guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through)) else { throw FindxError.message("日历日期无效。") }
            guard start < end else { throw FindxError.message("日期范围的开始晚于结束。") }; return (start,end)
        }
    }
}
enum SearchSizeUnit: String, Codable, CaseIterable, Identifiable {
    case bytes = "B", kb = "KB", mb = "MB", gb = "GB"
    var id: String { rawValue }
    var factor: Decimal { switch self { case .bytes: 1; case .kb: 1000; case .mb: 1_000_000; case .gb: 1_000_000_000 } }
}
struct SearchSpecification: Codable, Equatable {
    var name = ""
    var content = ""
    var comment = ""
    var nameMode: SearchNameMode = .words
    var scope: SearchScope = .folder
    var paths: [String] = []
    var kind: SearchKind = .any
    var extensions = ""
    var types = ""
    var tags: [String] = []
    var allTags = true
    var minimumSize = ""
    var maximumSize = ""
    var sizeUnit: SearchSizeUnit = .mb
    var created = SearchDateRule()
    var modified = SearchDateRule()
    var showHidden = false
    var hasCondition: Bool { [name,content,comment,minimumSize,maximumSize].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } || kind != .any || !tags.isEmpty || created.mode != .any || modified.mode != .any }
    func roots(folder: String, workspace: [String]) throws -> [String] {
        let roots: [String]
        switch scope { case .global: return []; case .folder: roots = [folder]; case .workspace: roots = workspace; case .custom: roots = paths }
        guard !roots.isEmpty, roots.count <= 64, roots.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else { throw FindxError.message("搜索范围需要有效的本地文件夹。") }
        let sorted = Set(roots.map { URL(fileURLWithPath: $0).standardizedFileURL.path }).sorted { $0.count < $1.count }
        return sorted.reduce(into: []) { result, path in if !result.contains(where: { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }) { result.append(path) } }
    }
    static func size(_ text: String, unit: SearchSizeUnit, minimum: Bool) throws -> Int64? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines); if value.isEmpty { return nil }
        guard value.count < 64, let input = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")), !input.isNaN, input >= 0,
              value.range(of: "^[0-9]+(?:\\.[0-9]+)?$", options: .regularExpression) != nil else { throw FindxError.message("文件大小需要非负数字。") }
        var product = input * unit.factor, rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, minimum ? .up : .down)
        guard !rounded.isNaN, rounded <= Decimal(Int64.max) else { throw FindxError.message("文件大小超过可用范围。") }; return NSDecimalNumber(decimal: rounded).int64Value
    }
    func expression(syntax: SearchSyntax, now: Date = Date(), calendar: Calendar = .current) throws -> String {
        guard hasCondition, paths.count <= 64, tags.count <= 32, tags.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1024 && !$0.contains("\0") }), extensions.utf8.count <= 4096, types.utf8.count <= 4096 else { throw FindxError.message("请填写有效的搜索条件。") }
        try syntax.validate()
        var conditions: [String] = []
        func text(_ value: String, attribute: String, mode: SearchNameMode) throws {
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            guard value.utf8.count <= 8192, !value.contains("\0") else { throw FindxError.message("搜索文字过长或包含无效字符。") }
            if mode != .words { conditions.append("\(attribute) == \(SpotlightExpression.quote(value, wildcards: mode == .wildcard))cd"); return }
            let groups = try SearchTerms.parse(value, syntax: syntax)
            conditions.append("(" + groups.map { group in "(" + group.map { term in "\(attribute) \(term.excluded ? "!=" : "==") \(SpotlightExpression.quote(term.value, contains: true))cd" }.joined(separator: " && ") + ")" }.joined(separator: " || ") + ")")
        }
        try text(name, attribute: "kMDItemFSName", mode: nameMode)
        try text(content, attribute: "kMDItemTextContent", mode: .words)
        try text(comment, attribute: "kMDItemFinderComment", mode: .words)
        var kinds = kind.types.map { "kMDItemContentTypeTree == \(SpotlightExpression.quote($0))" }
        if kind == .custom {
            let extensions = SpotlightExpression.parts(extensions), identifiers = SpotlightExpression.parts(types)
            guard !extensions.isEmpty || !identifiers.isEmpty, extensions.count + identifiers.count <= 64 else { throw FindxError.message("请填写扩展名或统一类型标识符。") }
            for raw in extensions {
                let suffix = raw.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                guard !suffix.isEmpty, !suffix.contains(where: { "/\\\0*?".contains($0) }) else { throw FindxError.message("扩展名无效。") }
                kinds.append("kMDItemFSName == \(SpotlightExpression.quote("*." + suffix, wildcards: true))cd")
            }
            for type in identifiers { guard type.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil else { throw FindxError.message("类型标识符无效。") }; kinds.append("kMDItemContentTypeTree == \(SpotlightExpression.quote(type))") }
        }
        if !kinds.isEmpty { conditions.append("(" + kinds.joined(separator: " || ") + ")") }
        if !tags.isEmpty { conditions.append("(" + Array(Set(tags)).sorted().map { "kMDItemUserTags == \(SpotlightExpression.quote($0))cd" }.joined(separator: allTags ? " && " : " || ") + ")") }
        let minimum = try Self.size(minimumSize, unit: sizeUnit, minimum: true), maximum = try Self.size(maximumSize, unit: sizeUnit, minimum: false)
        if let minimum, let maximum, minimum > maximum { throw FindxError.message("最小大小大于最大大小。") }
        if let minimum { conditions.append("kMDItemFSSize >= \(minimum)") }; if let maximum { conditions.append("kMDItemFSSize <= \(maximum)") }
        for (attribute, rule) in [("kMDItemFSCreationDate",created),("kMDItemFSContentChangeDate",modified)] {
            if let (start,end) = try rule.bounds(now: now, calendar: calendar) {
                guard start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite else { throw FindxError.message("日期无效。") }
                conditions.append("(\(attribute) >= \(String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), start.timeIntervalSinceReferenceDate)) && \(attribute) < \(String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), end.timeIntervalSinceReferenceDate)))")
            }
        }
        return conditions.map { "(" + $0 + ")" }.joined(separator: " && ")
    }
}
enum SpotlightExpression {
    static func parts(_ value: String) -> [String] { value.replacingOccurrences(of: "，", with: ",").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    static func quote(_ input: String, wildcards: Bool = false, contains: Bool = false) -> String {
        var value = ""
        for char in input { if char == "\\" || char == "\"" || !wildcards && (char == "*" || char == "?") { value.append("\\") }; value.append(char) }
        return "\"" + (contains ? "*" : "") + value + (contains ? "*" : "") + "\""
    }
}
enum SpotlightPaths {
    private static let mappings: [(String,String)] = {
        guard let source = try? String(contentsOfFile:"/usr/share/firmlinks",encoding:.utf8) else { return [] }
        return source.split(separator:"\n").compactMap { line -> (String,String)? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[0].hasPrefix("/"), !fields[1].hasPrefix("/") else { return nil }
            return ("/System/Volumes/Data/" + fields[1],String(fields[0]))
        }.sorted { $0.0.count > $1.0.count }
    }()
    static func logical(_ path: String) -> String {
        for (physical, logical) in mappings where path == physical || path.hasPrefix(physical + "/") { return logical + path.dropFirst(physical.count) }
        return path
    }
}
struct SavedSearch: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var specification: SearchSpecification
    var syntax: SearchSyntax?
    init(name: String, specification: SearchSpecification, roots: [String], syntax: SearchSyntax? = nil) {
        self.name = name; self.specification = specification; self.syntax = syntax
        if specification.scope != .global { self.specification.scope = .custom; self.specification.paths = roots }
    }
}
struct SearchLibrary: Codable, Equatable {
    var saved: [SavedSearch] = []
    var recentLocations: [String] = []
    var syntax = SearchSyntax()
    var lastRequest: SearchSpecification?
    var lastSyntax: SearchSyntax?
    func validate() throws {
        try syntax.validate()
        guard saved.count <= 256, Set(saved.map(\.id)).count == saved.count, recentLocations.count <= 30, recentLocations.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else { throw FindxError.message("保存的搜索配置无效。") }
        for search in saved { guard !search.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, search.name.count <= 120 else { throw FindxError.message("保存的搜索名称无效。") }; _ = try search.specification.expression(syntax: search.syntax ?? syntax); if search.specification.scope != .global { _ = try search.specification.roots(folder: "/", workspace: ["/"]) } }
        if let lastRequest { _ = try lastRequest.expression(syntax: lastSyntax ?? syntax) }
    }
}

struct SpotlightSearchResult { var files: [FileItem]; var truncated: Bool; var rawCount: Int }
enum SpotlightEngine {
    static let resultLimit = 5000
    static func search(expression: String, roots: [String], limit: Int = resultLimit, includeHidden: Bool = false) async throws -> SpotlightSearchResult {
        let operation = SpotlightOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { operation.start(expression: expression, roots: roots, limit: limit, includeHidden: includeHidden, continuation: $0) }
        } onCancel: { operation.cancel() }
    }
    static func updates(expression:String,roots:[String],limit:Int = resultLimit,includeHidden:Bool = false) -> AsyncThrowingStream<SpotlightSearchResult,Error> {
        let operation = SpotlightOperation()
        return AsyncThrowingStream(bufferingPolicy:.bufferingNewest(1)) { continuation in
            continuation.onTermination = { _ in operation.cancel() }
            operation.startStream(expression:expression,roots:roots,limit:limit,includeHidden:includeHidden,continuation:continuation)
        }
    }
}
private final class SpotlightOperation: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.levyqian.Findx.spotlight", qos: .userInitiated)
    private var query: MDQuery?
    private var continuation: CheckedContinuation<SpotlightSearchResult, Error>?
    private var stream: AsyncThrowingStream<SpotlightSearchResult,Error>.Continuation?
    private var initialGathered = false
    private var finished = false
    private var cancelled = false
    private var limit = SpotlightEngine.resultLimit
    private var includeHidden = false
    private static let callback: CFNotificationCallback = { _, observer, _, _, _ in
        guard let observer else { return }; Unmanaged<SpotlightOperation>.fromOpaque(observer).takeUnretainedValue().gathered()
    }
    func start(expression: String, roots: [String], limit: Int, includeHidden: Bool, continuation: CheckedContinuation<SpotlightSearchResult, Error>) {
        queue.async { [self] in
            if cancelled { continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            execute(expression:expression,roots:roots,limit:limit,includeHidden:includeHidden,live:false)
        }
    }
    func startStream(expression:String,roots:[String],limit:Int,includeHidden:Bool,continuation:AsyncThrowingStream<SpotlightSearchResult,Error>.Continuation) {
        queue.async { [self] in
            if cancelled { continuation.finish(throwing:CancellationError());return }
            stream = continuation
            execute(expression:expression,roots:roots,limit:limit,includeHidden:includeHidden,live:true)
        }
    }
    private func execute(expression:String,roots:[String],limit:Int,includeHidden:Bool,live:Bool) {
            self.limit = max(1,min(limit,5000)); self.includeHidden = includeHidden
            guard roots.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }), let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, [kMDItemFSName!] as CFArray) else { finish(.failure(FindxError.message("Spotlight 查询条件无效。"))); return }
            self.query = query; MDQuerySetMaxCount(query,self.limit + 1)
            MDQuerySetSearchScope(query, (roots.isEmpty ? [kMDQueryScopeComputerIndexed! as String] : roots) as CFArray, 0)
            MDQuerySetDispatchQueue(query,queue)
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), pointer, Self.callback, kMDQueryDidFinishNotification, Unmanaged.passUnretained(query).toOpaque(), .deliverImmediately)
            if live { CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(),pointer,Self.callback,kMDQueryDidUpdateNotification,Unmanaged.passUnretained(query).toOpaque(),.deliverImmediately) }
            guard MDQueryExecute(query,live ? CFOptionFlags(kMDQueryWantsUpdates.rawValue) : 0) else { finish(.failure(FindxError.message("无法启动 Spotlight 搜索。"))); return }
            queue.asyncAfter(deadline: .now() + 30) { [weak self] in guard let self,!finished,!initialGathered else { return }; finish(.failure(FindxError.message("Spotlight 搜索超时，请缩小范围后重试。"))) }
    }
    func cancel() { queue.async { [self] in cancelled = true; if continuation != nil || stream != nil { finish(.failure(CancellationError())) } } }
    private func gathered() {
        guard !finished, let query else { return }
        let count = MDQueryGetResultCount(query)
        var files: [FileItem] = [], seen: Set<URL> = []
        let keys = [kMDItemPath!,kMDItemFSName!,kMDItemFSSize!,kMDItemContentTypeTree!,kMDItemContentType!,kMDItemFSContentChangeDate!,kMDItemFSCreationDate!,kMDItemKind!,"kMDItemUserTags" as CFString,kMDItemFSInvisible!] as CFArray
        for index in 0..<min(count,limit) {
            guard let raw = MDQueryGetResultAtIndex(query,index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let properties = MDItemCopyAttributes(item,keys) as? [String: Any], let path = properties[kMDItemPath as String] as? String, path.hasPrefix("/") else { continue }
            let url = URL(fileURLWithPath:SpotlightPaths.logical(path))
            guard seen.insert(url).inserted else { continue }
            let file = FileItem(metadata:properties,url:url); if includeHidden || !file.isHidden { files.append(file) }
        }
        initialGathered = true
        let result = SpotlightSearchResult(files:files,truncated:count > limit,rawCount:count)
        if let stream { stream.yield(result) } else { finish(.success(result)) }
    }
    private func finish(_ result: Result<SpotlightSearchResult,Error>) {
        guard !finished else { return }; finished = true
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetLocalCenter(), Unmanaged.passUnretained(self).toOpaque())
        if let query { MDQueryStop(query) }; query = nil
        let continuation = continuation; self.continuation = nil; continuation?.resume(with:result)
        let stream = stream; self.stream = nil
        switch result { case .success:stream?.finish();case .failure(let error):stream?.finish(throwing:error) }
    }
}
extension FileItem {
    init(metadata: [String:Any], url: URL) {
        self.url = url; name = metadata["kMDItemFSName"] as? String ?? url.lastPathComponent
        let types = Set(metadata["kMDItemContentTypeTree"] as? [String] ?? [])
        isDirectory = types.contains("public.directory") || types.contains("public.folder"); isPackage = types.contains("com.apple.package"); isSymlink = types.contains("public.symlink")
        size = (metadata["kMDItemFSSize"] as? NSNumber)?.int64Value ?? 0
        modified = metadata["kMDItemFSContentChangeDate"] as? Date ?? .distantPast; created = metadata["kMDItemFSCreationDate"] as? Date ?? .distantPast
        kind = metadata["kMDItemKind"] as? String ?? url.pathExtension.uppercased()
        tags = (metadata["kMDItemUserTags"] as? [String] ?? []).map { $0.components(separatedBy:"\n").first ?? $0 }
        isHidden = (metadata["kMDItemFSInvisible"] as? NSNumber)?.boolValue == true || url.pathComponents.contains { $0.hasPrefix(".") }; cloudStatus = nil; isRemote = false
    }
}

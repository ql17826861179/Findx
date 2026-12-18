import SwiftUI
import Markdown

struct MarkdownBlock: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case paragraph, heading(Int), code, quote, list, item(String), table, rule, image(String), literal }
    var id: String
    var kind: Kind
    var text = ""
    var children: [MarkdownBlock] = []
    var rows: [[String]] = []
}
enum MarkdownPreviewParser {
    static func parse(_ text: String) -> [MarkdownBlock] {
        let document = Markdown.Document(parsing: text)
        return document.children.enumerated().map { block($0.element, id: String($0.offset), depth: 0) }
    }
    private static func block(_ markup: any Markup, id: String, depth: Int, marker: String? = nil) -> MarkdownBlock {
        guard depth < 64 else { return MarkdownBlock(id: id, kind: .literal, text: "嵌套内容过深，请查看源文本。") }
        func nested() -> [MarkdownBlock] { markup.children.enumerated().map { block($0.element, id: id + ".\($0.offset)", depth: depth + 1) } }
        if let heading = markup as? Heading { return MarkdownBlock(id: id, kind: .heading(heading.level), text: heading.format().trimmingCharacters(in: .newlines)) }
        if let code = markup as? CodeBlock { return MarkdownBlock(id: id, kind: .code, text: code.code) }
        if let table = markup as? Markdown.Table {
            func cell(_ cell: Markdown.Table.Cell) -> String { cell.children.map { $0.format() }.joined() }
            return MarkdownBlock(id: id, kind: .table, rows: [table.head.cells.map(cell)] + table.body.rows.map { $0.cells.map(cell) })
        }
        if markup is ThematicBreak { return MarkdownBlock(id: id, kind: .rule) }
        if markup is BlockQuote { return MarkdownBlock(id: id, kind: .quote, children: nested()) }
        if let list = markup as? OrderedList {
            return MarkdownBlock(id: id, kind: .list, children: list.children.enumerated().map { block($0.element, id: id + ".\($0.offset)", depth: depth + 1, marker: "\(Int(list.startIndex) + $0.offset).") })
        }
        if markup is UnorderedList { return MarkdownBlock(id: id, kind: .list, children: nested()) }
        if let item = markup as? ListItem {
            let symbol = item.checkbox.map { $0 == .checked ? "☑" : "☐" } ?? marker ?? "•"
            return MarkdownBlock(id: id, kind: .item(symbol), children: nested())
        }
        if let paragraph = markup as? Paragraph {
            if paragraph.childCount == 1, let image = paragraph.child(at: 0) as? Markdown.Image { return MarkdownBlock(id: id, kind: .image(image.source ?? ""), text: image.plainText) }
            return MarkdownBlock(id: id, kind: .paragraph, text: paragraph.format().trimmingCharacters(in: .newlines))
        }
        if let html = markup as? HTMLBlock { return MarkdownBlock(id: id, kind: .literal, text: html.rawHTML) }
        return MarkdownBlock(id: id, kind: .paragraph, text: markup.format())
    }
}
struct MarkdownPreview: View {
    var text: String
    var baseURL: URL
    @State private var blocks: [MarkdownBlock] = []
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) { ForEach(blocks) { MarkdownBlockView(block: $0, baseURL: baseURL) } }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.openURL, OpenURLAction { url in ["http","https","mailto","file"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded })
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 160_000_000); guard !Task.isCancelled else { return }
            let snapshot = text
            let parsed = await Task.detached(priority: .userInitiated) { MarkdownPreviewParser.parse(snapshot) }.value
            guard !Task.isCancelled else { return }; blocks = parsed
        }
    }
}
private struct MarkdownBlockView: View {
    var block: MarkdownBlock
    var baseURL: URL
    var body: some View { content.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
    func inline(_ text: String) -> AttributedString { (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text) }
    @ViewBuilder var content: some View {
        switch block.kind {
        case .heading(let level): Text(inline(block.text.replacingOccurrences(of: "^#{1,6}\\s+", with: "", options: .regularExpression))).font(.system(size: [26.0,22,20,17,15,13][min(5,max(0,level-1))], weight: .semibold))
        case .paragraph: Text(inline(block.text)).font(.system(size: 13))
        case .code: ScrollView(.horizontal) { Text(block.text.hasSuffix("\n") ? String(block.text.dropLast()) : block.text).font(.system(size: 12, design: .monospaced)).padding(10) }.background(.quaternary.opacity(0.3))
        case .quote: HStack(alignment: .top, spacing: 9) { Rectangle().fill(.tertiary).frame(width: 3); children }.fixedSize(horizontal: false, vertical: true)
        case .list: children
        case .item(let marker): HStack(alignment: .top, spacing: 7) { Text(marker).font(.system(size: 13)).frame(minWidth: 17, alignment: .trailing); children }
        case .table:
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    ForEach(Array(block.rows.enumerated()), id: \.offset) { index, row in GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, cell in Text(inline(cell)).font(.system(size: 12, weight: index == 0 ? .semibold : .regular)) } } }
                }.padding(8)
            }
        case .rule: Divider()
        case .image(let source): if let url = URL(string: source, relativeTo: baseURL.deletingLastPathComponent())?.absoluteURL { Link(destination: url) { Label(block.text.isEmpty ? "图像" : block.text, systemImage: "photo") } }
        case .literal: Text(block.text).font(.system(size: 12, design: .monospaced))
        }
    }
    var children: some View { VStack(alignment: .leading, spacing: 8) { ForEach(block.children) { child in AnyView(MarkdownBlockView(block: child, baseURL: baseURL)) } } }
}

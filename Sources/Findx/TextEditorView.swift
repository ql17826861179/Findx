import AppKit
import SwiftUI

struct TextEditorPane: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var document: TextEditorDocument
    @ObservedObject var documents: TextDocuments
    var compact = false
    var close: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(document.url.lastPathComponent).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if document.modified { Circle().fill(.orange).frame(width: 6, height: 6).accessibilityLabel("已修改") }
                Spacer(minLength: 0)
                if document.busy { ProgressView().controlSize(.mini) }
                if compact { Button { app.editorDocument = document } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("展开编辑器") }
                Button { TextEditorActions.close(document, then: close) } label: { Image(systemName: "xmark") }.help("关闭编辑器")
            }.padding(.horizontal, 10).frame(height: 35)
            HStack(spacing: 8) {
                Button("保存") { Task { await document.save() } }.disabled(!document.modified || document.busy || document.base == nil)
                Button("保存副本…") { saveCopy() }.disabled(document.busy || document.base == nil)
                if document.isMarkdown { Button(document.preview ? "源文本" : "预览") { document.preview.toggle() } }
                Spacer(minLength: 0)
                Menu {
                    Picker("文件编码", selection: $document.encoding) { ForEach(TextEncoding.allCases) { Text($0.title).tag($0) } }
                    Picker("换行", selection: $document.newline) { ForEach(TextNewline.allCases) { Text($0.title).tag($0) } }
                    Toggle("BOM", isOn: $document.bom).disabled(document.encoding.bom.isEmpty)
                    Divider()
                    Button("按所选编码重新载入") {
                        if !document.modified || app.confirm("重新载入文件？", message: "当前未保存的修改将被丢弃。", action: "重新载入") { Task { await document.load(encoding: document.encoding) } }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }.controlSize(.small).padding(.horizontal, 10).frame(height: 32)
            if document.base == nil {
                Spacer(); if document.busy { ProgressView() } else { Image(systemName: "doc.badge.ellipsis").font(.largeTitle).foregroundStyle(.secondary) }; Spacer()
            } else {
                ZStack {
                    NativeTextEditor(document: document, documents: documents).id(document.id).opacity(document.preview ? 0 : 1).accessibilityHidden(document.preview)
                    if document.preview, document.isMarkdown { MarkdownPreview(text: document.text, baseURL: document.url) }
                }
            }
            if let error = document.error ?? documents.draftError { Text(error).font(.system(size: 11)).foregroundStyle(.red).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(9) }
            HStack { Text(document.encoding.title); Text(document.newline.title); Spacer(); Text("\(document.text.utf8.count) UTF-8 字节") }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 26)
        }
        .background(.background).disabled(documents.lockingForQuit)
        .interactiveDismissDisabled(document.modified || document.busy)
    }
    private func saveCopy() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = document.url.deletingPathExtension().lastPathComponent + " 副本" + (document.url.pathExtension.isEmpty ? "" : "." + document.url.pathExtension)
        panel.directoryURL = document.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { if await document.saveCopy(to: url) != nil { app.hub.refreshWindows?() } }
    }
}
@MainActor enum TextEditorActions {
    static func close(_ document: TextEditorDocument, then action: @escaping () -> Void) {
        guard !document.busy else { return }
        guard document.modified else { action(); return }
        let alert = NSAlert(); alert.messageText = "保存“\(document.url.lastPathComponent)”的修改？"
        alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "不保存")
        switch alert.runModal() {
        case .alertFirstButtonReturn: Task { if await document.save() { action() } }
        case .alertThirdButtonReturn: document.discard(); action()
        default: break
        }
    }
}
struct NativeTextEditor: NSViewRepresentable {
    @ObservedObject var document: TextEditorDocument
    var documents: TextDocuments
    func makeCoordinator() -> Coordinator { Coordinator(document: document, documents: documents) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .noBorder
        let text = SourceTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        text.document = document; text.isRichText = false; text.allowsUndo = false; text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textContainerInset = NSSize(width: 10, height: 10); text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]; text.minSize = .zero; text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true; text.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false; text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false; text.isAutomaticLinkDetectionEnabled = false; text.isAutomaticDataDetectionEnabled = false
        text.usesFindBar = true; text.isIncrementalSearchingEnabled = true
        text.delegate = context.coordinator; text.string = document.text
        context.coordinator.revision = document.contentRevision
        text.setAccessibilityLabel("文本内容")
        text.onFocus = { [weak documents, weak document] in documents?.focused = document?.id }
        scroll.documentView = text; return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        context.coordinator.syncing = true
        if context.coordinator.revision != document.contentRevision { let range = text.selectedRange(); text.string = document.text; text.setSelectedRange(NSRange(location: min(range.location, document.text.utf16.count), length: 0)); context.coordinator.revision = document.contentRevision }
        text.isEditable = !document.busy && !documents.lockingForQuit && !document.preview
        context.coordinator.syncing = false
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let document: TextEditorDocument
        let documents: TextDocuments
        var syncing = false
        var pendingEdit = false
        var revision = -1
        init(document: TextEditorDocument, documents: TextDocuments) { self.document = document; self.documents = documents }
        func textDidChange(_ notification: Notification) {
            guard !syncing, let view = notification.object as? NSTextView else { return }
            guard document.text != view.string else { pendingEdit = false; return }
            if !pendingEdit { document.registerEdit(range: NSRange(location: 0, length: document.text.utf16.count), replacement: view.string) }
            pendingEdit = false
            document.text = view.string
            revision = document.contentRevision
            DispatchQueue.main.async { [weak documents] in documents?.objectWillChange.send() }
        }
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !syncing else { return true }
            guard !document.busy, !documents.lockingForQuit else { return false }
            if let replacementString { document.registerEdit(range: affectedCharRange, replacement: replacementString); pendingEdit = true }
            return true
        }
    }
}
final class SourceTextView: NSTextView {
    weak var document: TextEditorDocument?
    override var undoManager: UndoManager? { nil }
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool { let result = super.becomeFirstResponder(); if result { onFocus?() }; return result }
}

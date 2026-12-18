import AppKit
import SwiftUI

extension AppModel {
    func beginInlineRename() {
        let pane = activePane
        guard !pane.transitioning, pane.selection.count == 1, let item = pane.selected.first else { return }
        pane.renameURL = item.url
    }

    func finishInlineRename(_ item: FileItem, in pane: PaneModel, name: String?) {
        guard pane.renameURL == item.url else { return }
        pane.renameURL = nil
        guard let name, name != item.name else { return }
        do { try FileEngine.validName(name) }
        catch { notice = error.localizedDescription; return }
        let source = item.url
        let location = source.remoteLocation
        let destination = location?.parent.child(name).url
            ?? source.deletingLastPathComponent().appendingPathComponent(name, isDirectory: item.isDirectory)
        let tab = pane.tab.id, path = pane.tab.path
        enqueue("重命名 \(item.name)") { [weak pane] _ in
            try await Task.detached(priority: .userInitiated) {
                if let location {
                    try RemoteEngine.rename(item.remoteItem, remote: location.remote, path: location.parent.path, to: name)
                } else {
                    try FileEngine.rename([(source, destination)])
                }
            }.value
            self.updateShelfPaths([(source, destination)])
            if let pane, pane.tab.id == tab, pane.tab.path == path, pane.selection == [source] {
                if pane.tab.view == .columns && pane.visiblePosition(source) == nil {
                    pane.selectColumnItem(FileItem(destination))
                } else {
                    pane.selection = [destination]
                }
            }
            return location == nil ? [.rename([(destination, source)])] : []
        }
    }
}

// Share AppKit's field editor between table cells and SwiftUI file views.
final class InlineNameField: NSTextField, NSTextFieldDelegate {
    private let item: FileItem
    private var completion: ((String?) -> Void)?
    init(_ item: FileItem, size: CGFloat, completion: @escaping (String?) -> Void) {
        self.item = item
        self.completion = completion
        super.init(frame: .zero)
        stringValue = item.name
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        textColor = .textColor
        font = .systemFont(ofSize: size)
        usesSingleLineMode = true
        cell?.isScrollable = true
        focusRingType = .none
        delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, completion != nil, let window, window.makeFirstResponder(self) else { return }
            let stem = item.isFolder ? item.name : (item.name as NSString).deletingPathExtension
            currentEditor()?.selectedRange = NSRange(location: 0, length: stem.utf16.count)
            needsDisplay = true
            (superview as? NSTableView)?.enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
        }
    }
    weak var coveredLabel: NSTextField?
    func fitLabel(_ label: NSTextField, in table: NSTableView) {
        coveredLabel = label
        label.isHidden = true
        frame = label.convert(label.bounds, to: table)
        resizeToName()
    }
    // Keep the hit area and caret room, but paint only the text run.
    override func draw(_ dirtyRect: NSRect) {
        if let editor = currentEditor() as? NSTextView, let container = editor.textContainer,
           let layout = editor.layoutManager {
            let glyphs = layout.glyphRange(for: container)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += editor.textContainerOrigin.x
            rect.origin.y += editor.textContainerOrigin.y
            NSColor.textBackgroundColor.setFill()
            convert(rect, from: editor).intersection(bounds).fill()
        }
        super.draw(dirtyRect)
    }
    func controlTextDidChange(_ notification: Notification) {
        resizeToName()
        needsDisplay = true
    }
    private func resizeToName() {
        guard let coveredLabel, let font else { return }
        let value = currentEditor()?.string ?? stringValue
        let width = ceil((value as NSString).size(withAttributes: [.font: font]).width) + 9
        frame.size.width = min(coveredLabel.bounds.width, max(28, width))
    }
    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil { coveredLabel?.isHidden = false }
        super.viewWillMove(toSuperview: newSuperview)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) {
            finish(nil)
        } else if command == #selector(NSResponder.insertNewline(_:)) {
            finish(textView.string)
        } else { return false }
        return true
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        finish(stringValue)
    }
    private func finish(_ name: String?) {
        guard let callback = completion else { return }
        completion = nil
        if currentEditor() != nil { abortEditing() }
        callback(name)
    }
}

struct InlineRename: NSViewRepresentable {
    @EnvironmentObject var app: AppModel
    let pane: PaneModel
    let item: FileItem
    let size: CGFloat
    func makeNSView(context: Context) -> InlineNameField {
        let field = InlineNameField(item, size: size) { [weak app, weak pane] name in
            if let pane { app?.finishInlineRename(item, in: pane, name: name) }
        }
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ view: InlineNameField, context: Context) {}
}

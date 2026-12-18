import AppKit
import SwiftUI

struct MediaTool: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var urls: [URL] = []
    @State private var selected: URL?
    @State private var options = MediaOptions()
    @State private var folder = URL(fileURLWithPath: "/tmp")
    @State private var name = "合并.pdf"
    var available: [MediaAction] { MediaAction.allCases.filter { $0.accepts(urls) } }
    var imageOutput: Bool { options.action == .convert || options.action.transformsImage && !options.replaceOriginal || options.action == .exportImages }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolHeader(title: "图像与 PDF")
            if !available.isEmpty { Picker("操作", selection: $options.action) { ForEach(available) { Text($0.title).tag($0) } }.pickerStyle(.menu) }
            if urls.isEmpty { ContentUnavailableView("请先选择图像或 PDF", systemImage: "photo.on.rectangle") }
            else {
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 8) {
                        List(selection: $selected) { ForEach(urls, id: \.self) { url in HStack(spacing: 7) { FileIcon(url: url, size: 20); Text(url.lastPathComponent).lineLimit(1) }.tag(url) } }.listStyle(.bordered)
                        if options.action == .createPDF {
                            HStack { Button { move(-1) } label: { Image(systemName: "arrow.up") }.help("向前移动"); Button { move(1) } label: { Image(systemName: "arrow.down") }.help("向后移动"); Spacer(); Text("\(urls.count) 个文件").foregroundStyle(.secondary) }.controlSize(.small)
                        }
                    }.frame(width: 240)
                    Form {
                        if options.action.transformsImage { Toggle("替换原文件", isOn: $options.replaceOriginal) }
                        if imageOutput {
                            Picker("格式", selection: $options.format) { ForEach(MediaImageFormat.writable) { Text($0.title).tag($0) } }
                            if options.format == .jpeg || options.format == .heic { Slider(value: $options.quality, in: 0.1...1) { Text("质量") }; Text(options.quality, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
                        }
                        if options.action == .convert {
                            Toggle("限制最大边长", isOn: Binding(get: { options.maximumDimension != nil }, set: { options.maximumDimension = $0 ? 2048 : nil }))
                            if options.maximumDimension != nil { TextField("像素", value: Binding(get: { options.maximumDimension ?? 2048 }, set: { options.maximumDimension = $0 }), format: .number) }
                        }
                        if options.action == .convert || options.action.transformsImage { Toggle("保留 EXIF 等元数据", isOn: $options.preserveMetadata) }
                        if options.action == .removeBackground { Toggle("裁切至主体边缘", isOn: $options.cropSubject) }
                        if options.action == .exportImages { Picker("分辨率", selection: $options.dpi) { ForEach([72,144,300,600], id: \.self) { Text("\($0) DPI").tag($0) } } }
                        if urls.contains(where: MediaEngine.isPDF) {
                            TextField("页面", text: $options.pages, prompt: Text("全部，或 1-3, 5"))
                            SecureField("PDF 密码", text: $options.password)
                        }
                        if options.action == .createPDF { TextField("文件名称", text: $name) }
                    }.formStyle(.grouped).frame(maxWidth: .infinity)
                }
            }
            HStack {
                if !(options.action.transformsImage && options.replaceOriginal) {
                    Button("保存到…") { app.chooseFolder { folder = $0 } }
                    Text(folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(folder.path)
                }
                Spacer()
                Button("执行") { app.runMedia(urls, options: options, folder: folder, name: name); dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!options.action.accepts(urls) || options.maximumDimension.map { !(1...32000).contains($0) } == true || options.action == .createPDF && name.isEmpty)
            }
        }.padding(22).frame(width: 700, height: 480)
        .onAppear { urls = app.mediaURLs; options.action = app.mediaAction; folder = app.activePane.url; if options.action == .exportImages { options.format = .jpeg }; if let first = urls.first { name = first.deletingPathExtension().lastPathComponent + ".pdf" } }
        .onChange(of: options.action) { _, action in if action == .exportImages { options.format = .jpeg } }
    }
    private func move(_ offset: Int) {
        guard let selected, let index = urls.firstIndex(of: selected), urls.indices.contains(index + offset) else { return }; urls.swapAt(index, index + offset)
    }
}
struct MediaMenu: View {
    @EnvironmentObject var app: AppModel
    let urls: [URL]
    var body: some View {
        ForEach(MediaAction.allCases.filter { $0.accepts(urls) }) { action in Button(action.title + "…") { app.presentMedia(action, urls: urls) } }
    }
}
extension AppModel {
    func presentMedia(_ action: MediaAction, urls: [URL]? = nil) {
        let inputs = urls ?? activePane.selected.map(\.url)
        guard action.accepts(inputs) else { return }
        mediaURLs = inputs; mediaAction = action; sheet = .media
    }
    func runMedia(_ urls: [URL], options: MediaOptions, folder: URL, name: String) {
        guard options.action.accepts(urls) else { return }
        let backups = hub.mediaUndoRoot
        enqueue(options.action.title, total: options.action == .createPDF ? 1 : urls.count) { [weak self] job in
            var undo: [UndoStep] = []
            let cancellation = ScanCancellation()
            let observation = job.$cancelRequested.sink { if $0 { cancellation.cancel() } }
            defer { observation.cancel() }
            do {
                if options.action == .createPDF {
                    job.detail = name
                    let result = try await Task.detached { try MediaEngine.createPDF(urls, options: options, folder: folder, name: name, cancelled: { cancellation.cancelled }) }.value
                    undo.append(.trash(result.output)); job.completed = 1
                } else {
                    for url in urls {
                        if job.cancelRequested { break }; job.detail = url.lastPathComponent
                        let result = try await Task.detached {
                            if options.action == .exportImages || options.action == .extractPages { return try MediaEngine.exportPDF(url, options: options, folder: folder, cancelled: { cancellation.cancelled }) }
                            if options.action.transformsImage && options.replaceOriginal { try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
                            return try MediaEngine.processImage(url, options: options, folder: folder, backupFolder: backups, cancelled: { cancellation.cancelled })
                        }.value
                        if let backup = result.backup, let revision = result.revision { undo.append(.restoreMedia(result.output, backup, revision)) } else { undo.append(.trash(result.output)) }
                        job.completed += 1
                    }
                }
            } catch is CancellationError { return undo }
            catch { if !undo.isEmpty { self?.undoRecords.append(UndoRecord(title: options.action.title + "（部分完成）", steps: undo)) }; throw error }
            return undo
        }
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum DigestAlgorithm: String, CaseIterable {
    case md5 = "MD5", sha1 = "SHA1", sha224 = "SHA224", sha256 = "SHA256"
    case sha384 = "SHA384", sha512 = "SHA512", crc32 = "CRC32"
}

struct FileDigest {
    let url: URL
    let values: [DigestAlgorithm:String]
    var text: String {
        ([url.lastPathComponent] + DigestAlgorithm.allCases.compactMap { type in
            values[type].map { type.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0) + $0 }
        }).joined(separator: "\n")
    }
    func matches(_ expected: String, using algorithm: DigestAlgorithm) -> Bool {
        guard let value = values[algorithm] else { return false }
        return expected.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() == value
    }
}

@MainActor final class DigestComparison: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published private(set) var results: [URL:FileDigest] = [:]
    @Published private(set) var errors: [URL:String] = [:]
    @Published private(set) var busy = false
    @Published var algorithm = DigestAlgorithm.sha256
    @Published var expected = ""
    private var worker: Task<Void,Never>?

    var comparison: Bool? {
        guard files.count > 1, results.count == files.count, errors.isEmpty else { return nil }
        let values = files.compactMap { results[$0]?.values[algorithm] }
        guard values.count == files.count else { return nil }
        return Set(values).count == 1
    }
    func stop() {
        worker?.cancel()
        worker = nil
        busy = false
    }
    func replace(_ urls: [URL]) {
        stop()
        var seen = Set<URL>()
        files = urls.filter { $0.isFileURL && seen.insert($0).inserted }
        results.removeAll()
        errors.removeAll()
        guard !files.isEmpty else { return }
        busy = true
        worker = Task { [weak self, files] in
            for url in files {
                guard !Task.isCancelled else { return }
                let read = Task.detached(priority: .userInitiated) {
                    Result { try FileEngine.digest(url, cancelled: { Task.isCancelled }) }
                }
                let result = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
                guard !Task.isCancelled, let self else { return }
                switch result {
                case .success(let digest): results[url] = digest
                case .failure(let error): errors[url] = error.localizedDescription
                }
            }
            self?.busy = false
        }
    }
    deinit { worker?.cancel() }
}

struct DigestTool: View {
    let inputs: [URL]
    @StateObject private var model = DigestComparison()
    @State private var targeted = false
    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            ToolHeader(title:"计算与比较哈希值")
            HStack {
                Picker("算法", selection:$model.algorithm) {
                    ForEach(DigestAlgorithm.allCases,id:\.self) { Text($0.rawValue) }
                }.frame(width:160)
                TextField("粘贴校验值", text:$model.expected).textFieldStyle(.roundedBorder)
                Button("添加文件…") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { model.replace(model.files + panel.urls) }
                }
            }
            ScrollView {
                LazyVStack(alignment:.leading, spacing:12) {
                    ForEach(model.files,id:\.self) { url in
                        VStack(alignment:.leading, spacing:8) {
                            HStack {
                                Text(url.path).truncationMode(.middle).lineLimit(1).fontWeight(.medium).help(url.path)
                                Spacer()
                                if let digest = model.results[url], !model.expected.isEmpty {
                                    verdict(digest.matches(model.expected, using:model.algorithm))
                                }
                                Button { model.replace(model.files.filter { $0 != url }) } label: {
                                    Image(systemName:"xmark.circle")
                                }.buttonStyle(.plain).help("移除")
                            }
                            if let error = model.errors[url] { Text(error).foregroundStyle(.red) }
                            else if let value = model.results[url]?.values[model.algorithm] {
                                HStack {
                                    Text(value).font(.system(.body,design:.monospaced)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                                    Spacer()
                                    Button { copy(value) } label: { Image(systemName:"doc.on.doc") }.buttonStyle(.plain).help("复制校验值")
                                }
                            }
                        }.padding(12).background(.quaternary.opacity(0.3),in:RoundedRectangle(cornerRadius:9))
                    }
                }
            }
            .overlay { if model.files.isEmpty { ContentUnavailableView("添加或拖入文件",systemImage:"doc.on.doc") } }
            .overlay { if targeted { RoundedRectangle(cornerRadius:10).stroke(.tint,lineWidth:2) } }
            .onDrop(of:[.fileURL], isTargeted:$targeted) { providers in
                receiveFiles(providers) { urls in if !urls.isEmpty { model.replace(model.files + urls) } }
                return true
            }
            HStack {
                if model.busy {
                    ProgressView().controlSize(.small)
                    Text("\(model.results.count + model.errors.count) / \(model.files.count)")
                    Button("停止") { model.stop() }
                } else {
                    if let equal = model.comparison { verdict(equal) }
                    Button("重新计算") { model.replace(model.files) }.disabled(model.files.isEmpty)
                }
                Spacer()
                Button("复制全部算法结果") { copy(model.files.compactMap { model.results[$0]?.text }.joined(separator:"\n\n")) }
                    .disabled(model.busy || model.results.count != model.files.count || model.files.isEmpty)
            }
        }.padding(22).frame(width:780,height:490)
        .onAppear { model.replace(inputs) }
        .onDisappear { model.stop() }
    }
    private func verdict(_ equal: Bool) -> some View {
        Label(equal ? "校验值一致" : "校验值不同", systemImage:equal ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(equal ? Color.green : Color.orange)
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType:.string)
    }
}

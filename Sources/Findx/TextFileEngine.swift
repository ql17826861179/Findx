import Foundation
import CoreFoundation
import CryptoKit
import UniformTypeIdentifiers
import Darwin

enum TextEncoding: String, Codable, CaseIterable, Identifiable {
    case utf8, utf16LE, utf16BE, utf32LE, utf32BE, gb18030, windows1252
    var id: String { rawValue }
    var title: String { switch self { case .utf8: "UTF-8"; case .utf16LE: "UTF-16 LE"; case .utf16BE: "UTF-16 BE"; case .utf32LE: "UTF-32 LE"; case .utf32BE: "UTF-32 BE"; case .gb18030: "GB 18030"; case .windows1252: "Windows 1252" } }
    var value: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .utf16LE: .utf16LittleEndian
        case .utf16BE: .utf16BigEndian
        case .utf32LE: .utf32LittleEndian
        case .utf32BE: .utf32BigEndian
        case .windows1252: .windowsCP1252
        case .gb18030: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        }
    }
    var bom: [UInt8] {
        switch self { case .utf8: [0xef,0xbb,0xbf]; case .utf16LE: [0xff,0xfe]; case .utf16BE: [0xfe,0xff]; case .utf32LE: [0xff,0xfe,0,0]; case .utf32BE: [0,0,0xfe,0xff]; default: [] }
    }
}
enum TextNewline: String, Codable, CaseIterable, Identifiable {
    case lf, crlf, cr
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var value: String { switch self { case .lf: "\n"; case .crlf: "\r\n"; case .cr: "\r" } }
    static func detect(_ text: String) -> Self {
        if text.contains("\r\n") { return .crlf }; return text.contains("\r") ? .cr : .lf
    }
    static func normalized(_ text: String) -> String { text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
}
struct TextFileRevision: Codable, Equatable {
    var digest: String
    var inode: UInt64
    var device: UInt64
    init(_ data: Data, at url: URL) throws {
        digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        device = (attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0
    }
}
struct TextFileSnapshot: Codable, Equatable {
    var url: URL
    var text: String
    var encoding: TextEncoding
    var bom: Bool
    var newline: TextNewline
    var revision: TextFileRevision
}
enum TextFileEngine {
    static let maximumBytes = 32 * 1024 * 1024
    private static func bytes(at url: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw FindxError.message("只能编辑普通文本文件。") }
        guard ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= maximumBytes else { throw FindxError.message("文本超过 32 MB，请使用外部编辑器打开。") }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(1_048_576, maximumBytes + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk); guard data.count <= maximumBytes else { throw FindxError.message("读取时文本增长至超过 32 MB，已停止。") }
        }
        return data
    }
    static func canEdit(_ url: URL) -> Bool {
        let suffix = url.pathExtension.lowercased()
        if ["md","markdown","txt","csv","tsv","log","json","jsonc","yaml","yml","toml","ini","conf","config","env","gitignore","sh","zsh","bash","fish","swift","py","js","ts","tsx","jsx","css","html","xml","sql","c","h","cpp","hpp","rs","go"].contains(suffix) { return true }
        if url.lastPathComponent.hasPrefix("."), suffix.isEmpty { return true }
        guard let type = UTType(filenameExtension: suffix) else { return false }
        return type.conforms(to: .plainText) || type.conforms(to: .sourceCode) || type == .json || type == .xml
    }
    static func read(_ requested: URL, encoding chosen: TextEncoding? = nil) throws -> TextFileSnapshot {
        guard requested.isFileURL else { throw FindxError.message("文本编辑器只读取本地文件。") }
        let url = requested.resolvingSymlinksInPath().standardizedFileURL
        let data = try bytes(at: url)
        let markers: [TextEncoding] = [.utf32LE,.utf32BE,.utf8,.utf16LE,.utf16BE]
        let marked = markers.first { data.starts(with: $0.bom) }
        let encoding: TextEncoding
        if let chosen { encoding = chosen }
        else if let marked { encoding = marked }
        else if String(data: data, encoding: .utf8) != nil { encoding = .utf8 }
        else { throw FindxError.message("无法按 UTF-8 读取。请选择文件编码后重新载入。") }
        let hasBOM = marked == encoding
        let content = hasBOM ? data.dropFirst(encoding.bom.count) : data[...]
        guard let text = String(data: content, encoding: encoding.value), !text.contains("\0") else { throw FindxError.message("此文件不是可用当前编码读取的纯文本。") }
        return TextFileSnapshot(url: url, text: TextNewline.normalized(text), encoding: encoding, bom: hasBOM, newline: .detect(text), revision: try TextFileRevision(data, at: url))
    }
    static func data(_ text: String, encoding: TextEncoding, bom: Bool, newline: TextNewline) throws -> Data {
        let normalized = TextNewline.normalized(text).replacingOccurrences(of: "\n", with: newline.value)
        guard let body = normalized.data(using: encoding.value, allowLossyConversion: false) else { throw FindxError.message("所选编码无法表示全部字符，请选择 UTF-8。") }
        let data = Data(bom ? encoding.bom : []) + body
        guard data.count <= maximumBytes else { throw FindxError.message("文本超过 32 MB。") }; return data
    }
    static func save(_ snapshot: TextFileSnapshot, text: String, encoding: TextEncoding, bom: Bool, newline: TextNewline) throws -> TextFileSnapshot {
        guard snapshot.url.isFileURL else { throw FindxError.message("保存需要本地文件路径。") }
        let bytes = try data(text, encoding: encoding, bom: bom, newline: newline)
        var coordinationError: NSError?, outcome: Result<TextFileSnapshot, Error>?
        NSFileCoordinator().coordinate(writingItemAt: snapshot.url, options: .forReplacing, error: &coordinationError) { coordinated in
            outcome = Result {
                let current = try Self.bytes(at: coordinated)
                guard try TextFileRevision(current, at: coordinated) == snapshot.revision else { throw FindxError.message("文件已被其他操作修改，未覆盖外部内容。请另存为，或重新载入文件。") }
                let staged = coordinated.deletingLastPathComponent().appendingPathComponent(".findx-text-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: staged) }
                try bytes.write(to: staged, options: .withoutOverwriting)
                guard copyfile(coordinated.path, staged.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw FindxError.message("无法保留原文件元数据，未替换原文件：" + String(cString: strerror(errno))) }
                try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.path)
                guard try TextFileRevision(Self.bytes(at: coordinated), at: coordinated) == snapshot.revision else { throw FindxError.message("保存前文件再次发生变化，未覆盖外部内容。") }
                guard rename(staged.path, coordinated.path) == 0 else { throw FindxError.message("无法提交文本修改：" + String(cString: strerror(errno))) }
                return TextFileSnapshot(url: snapshot.url, text: TextNewline.normalized(text), encoding: encoding, bom: bom && !encoding.bom.isEmpty, newline: newline, revision: try TextFileRevision(bytes, at: coordinated))
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw FindxError.message("无法协调文件保存。") }; return try outcome.get()
    }
    static func saveCopy(_ requested: URL, text: String, encoding: TextEncoding, bom: Bool, newline: TextNewline) throws -> TextFileSnapshot {
        guard requested.isFileURL else { throw FindxError.message("保存需要本地文件路径。") }
        let url = requested.standardizedFileURL
        let bytes = try data(text, encoding: encoding, bom: bom, newline: newline)
        let staged = url.deletingLastPathComponent().appendingPathComponent(".findx-text-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        try bytes.write(to: staged, options: .withoutOverwriting)
        try FileManager.default.moveItem(at: staged, to: url)
        return TextFileSnapshot(url: url, text: TextNewline.normalized(text), encoding: encoding, bom: bom && !encoding.bom.isEmpty, newline: newline, revision: try TextFileRevision(bytes, at: url))
    }
}

import Foundation
import ImageIO
import AVFoundation

enum RenameField: String, CaseIterable, Codable {
    case taken, camera, lens, dimensions, artist, album, title
    var label: String {
        switch self {
        case .taken: "拍摄时间"
        case .camera: "相机型号"
        case .lens: "镜头型号"
        case .dimensions: "像素尺寸"
        case .artist: "艺术家"
        case .album: "专辑"
        case .title: "曲名"
        }
    }
    var placeholder: String { "{\(rawValue)}" }
    var audioKey: AVMetadataKey? {
        switch self {
        case .artist: .commonKeyArtist
        case .album: .commonKeyAlbumName
        case .title: .commonKeyTitle
        default: nil
        }
    }
    static func clean(_ value: String) -> String {
        value.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func placeholders(in texts: [String]) -> [Self] {
        let joined = texts.joined(separator: "\n")
        return allCases.filter { joined.contains($0.placeholder) }
    }

    static func values(for fields: [Self], from url: URL) async throws -> [Self: String] {
        var values = [Self:String]()
        if fields.contains(where: { $0.audioKey == nil }),
           let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any] {
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString:Any]
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString:Any]
            values[.taken] = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
            values[.camera] = tiff?[kCGImagePropertyTIFFModel] as? String
            values[.lens] = exif?[kCGImagePropertyExifLensModel] as? String
            if let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int {
                values[.dimensions] = "\(w)x\(h)"
            }
        }
        if fields.contains(where: { $0.audioKey != nil }) {
            let tags = try await AVURLAsset(url:url).load(.commonMetadata)
            for field in fields {
                guard let key = field.audioKey, let tag = tags.first(where: { $0.commonKey == key }) else { continue }
                values[field] = try await tag.load(.stringValue)
            }
        }
        return values
    }

    static func read(_ fields: [Self], from url: URL) async throws -> String {
        let map = try await values(for: fields, from: url)
        return try fields.map { field in
            let text = clean(map[field] ?? "")
            guard !text.isEmpty else { throw FindxError.message("\(url.lastPathComponent) 缺少“\(field.label)”") }
            return text
        }.joined(separator: " - ")
    }

    static func substitute(_ text: String, from map: [Self: String], file url: URL) throws -> String {
        var result = text
        for field in allCases where result.contains(field.placeholder) {
            let value = clean(map[field] ?? "")
            guard !value.isEmpty else { throw FindxError.message("\(url.lastPathComponent) 缺少“\(field.label)”") }
            result = result.replacingOccurrences(of: field.placeholder, with: value)
        }
        return result
    }
}

extension FileEngine {
    static func mediaRenamePlan(_ urls: [URL], recipe: RenameRecipe) async throws -> [(URL,URL)] {
        let inlineFields = RenameField.placeholders(in: [recipe.base, recipe.prefix, recipe.suffix, recipe.replace])
        let selectedFields = recipe.mediaFields ?? []
        let combinedFields = Array(Set(selectedFields + inlineFields))
        guard !combinedFields.isEmpty else { return try renamePlan(urls, recipe:recipe) }
        var pairs = [(URL,URL)]()
        for (index,url) in urls.enumerated() {
            try Task.checkCancellation()
            let map = try await RenameField.values(for: combinedFields, from: url)
            var resolved = recipe
            resolved.mediaFields = nil
            if !inlineFields.isEmpty {
                resolved.base = try RenameField.substitute(recipe.base, from: map, file: url)
                resolved.prefix = try RenameField.substitute(recipe.prefix, from: map, file: url)
                resolved.suffix = try RenameField.substitute(recipe.suffix, from: map, file: url)
                resolved.replace = try RenameField.substitute(recipe.replace, from: map, file: url)
            }
            if !selectedFields.isEmpty {
                let text = try selectedFields.map { field in
                    let clean = RenameField.clean(map[field] ?? "")
                    guard !clean.isEmpty else { throw FindxError.message("\(url.lastPathComponent) 缺少“\(field.label)”") }
                    return clean
                }.joined(separator: " - ")
                if recipe.mediaReplacesName == true { resolved.base = text }
                else { resolved.prefix += text + " - " }
            }
            let name = try resolved.name(for:url,index:index)
            try validName(name)
            pairs.append((url,url.deletingLastPathComponent().appendingPathComponent(name)))
        }
        try validateRename(pairs)
        return pairs
    }
}

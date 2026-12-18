import SwiftUI
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

struct MediaFacts: Equatable {
    var width = 0
    var height = 0
    var seconds = 0.0
}

actor MediaFactsCache {
    static let shared = MediaFactsCache()
    private var cache: [FileItem:MediaFacts] = [:]

    func facts(_ file: FileItem) async -> MediaFacts {
        if let value = cache[file] { return value }
        guard !Task.isCancelled, !file.isDirectory, !file.isSymlink,
              let type = UTType(filenameExtension:file.url.pathExtension),
              let attrs = try? file.url.resourceValues(forKeys:[.isRegularFileKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey]),
              attrs.isRegularFile == true, attrs.ubiquitousItemDownloadingStatus != .notDownloaded else { return MediaFacts() }
        var value = MediaFacts()
        if type.conforms(to:.image),
           let src = CGImageSourceCreateWithURL(file.url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any] {
            value.width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            value.height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            if (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 { swap(&value.width,&value.height) }
        } else if type.conforms(to:.movie) || type.conforms(to:.audio) {
            let asset = AVURLAsset(url:file.url)
            if let duration = try? await asset.load(.duration), duration.seconds.isFinite { value.seconds = duration.seconds }
            if !Task.isCancelled, type.conforms(to:.movie),
               let track = try? await asset.loadTracks(withMediaType:.video).first,
               let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let frame = CGRect(origin:.zero,size:size).applying(transform)
                value.width = Int(exactly:frame.width.rounded()) ?? 0
                value.height = Int(exactly:frame.height.rounded()) ?? 0
            }
        }
        if !Task.isCancelled {
            if cache.count >= 1024, let first = cache.keys.first { cache.removeValue(forKey:first) }
            cache[file] = value
        }
        return value
    }
}

struct FileColors: Equatable {
    let item: FileItem
    let rules: [ColorRule]
    var needsMedia: Bool {
        for rule in rules where rule.matches(item) { return rule.needsMedia }
        return false
    }
    func name(_ facts: MediaFacts = MediaFacts()) -> String? {
        rules.first { $0.matches(item) && $0.accepts(facts) }?.color
    }
}

extension ColorRule {
    var needsMedia: Bool { (minWidth ?? 0) > 0 || (minHeight ?? 0) > 0 || (minSeconds ?? 0) > 0 }
    func accepts(_ facts: MediaFacts) -> Bool {
        facts.width >= (minWidth ?? 0) && facts.height >= (minHeight ?? 0) && facts.seconds >= Double(minSeconds ?? 0)
    }
}

private struct FileTint: ViewModifier {
    let request: FileColors
    @State private var result: (FileItem,MediaFacts)?
    func body(content: Content) -> some View {
        let facts = result?.0 == request.item ? result?.1 : nil
        content.foregroundStyle(request.name(facts ?? MediaFacts()).map(Palette.color) ?? .primary)
            .task(id:request) {
                guard facts == nil, request.needsMedia else { return }
                let response = await MediaFactsCache.shared.facts(request.item)
                if !Task.isCancelled { result = (request.item,response) }
            }
    }
}

extension View {
    func fileTint(_ request:FileColors) -> some View { modifier(FileTint(request:request)) }
}

import SwiftUI
import AppKit

enum FinderTag: Int, CaseIterable {
    case gray = 1, green, purple, blue, yellow, red, orange

    var displayName: String {
        switch self {
        case .red: "红色"
        case .orange: "橙色"
        case .yellow: "黄色"
        case .green: "绿色"
        case .blue: "蓝色"
        case .purple: "紫色"
        case .gray: "灰色"
        }
    }

    static func colorRank(_ name: String) -> Int? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "red", "红色", "紅色", "红", "紅": 0
        case "orange", "橙色", "橙": 1
        case "yellow", "黄色", "黃色", "黄", "黃": 2
        case "green", "绿色", "綠色", "绿", "綠": 3
        case "blue", "蓝色", "藍色", "蓝", "藍": 4
        case "purple", "紫色", "紫": 5
        case "gray", "grey", "灰色", "灰": 6
        default: nil
        }
    }

    var color: NSColor {
        switch self {
        case .gray: .systemGray
        case .green: NSColor(srgbRed: 0.18, green: 0.76, blue: 0.33, alpha: 1)
        case .purple: .systemPurple
        case .blue: .systemBlue
        case .yellow: .systemYellow
        case .red: NSColor(srgbRed: 0.97, green: 0.22, blue: 0.23, alpha: 1)
        case .orange: .systemOrange
        }
    }

    static func decode(_ values: [String]) -> [FinderTag] {
        var result: [FinderTag] = []
        for value in values {
            guard let newline = value.lastIndex(of: "\n"),
                  let number = Int(value[value.index(after: newline)...]),
                  let tag = FinderTag(rawValue: number), !result.contains(tag) else { continue }
            result.append(tag)
        }
        return result
    }

    static func read(_ url: URL) async -> [FinderTag] {
        guard url.isFileURL, !Task.isCancelled else { return [] }
        if let data = try? FileIconEngine.attribute("com.apple.metadata:_kMDItemUserTags", of: url),
           let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] {
            let tags = decode(values)
            if !tags.isEmpty { return tags }
        }
        // Older Finder labels may have only the FinderInfo color bits.
        if let info = try? FileIconEngine.attribute("com.apple.FinderInfo", of: url),
           info.count >= 10, let tag = FinderTag(rawValue: Int(info[9] & 14) >> 1) { return [tag] }
        return []
    }

    static func set(_ name: String?, on file: URL) throws {
        var url = file, values = URLResourceValues()
        values.tagNames = name.map { [$0] } ?? []
        try url.setResourceValues(values)
        let number = allCases.first { String(describing: $0) == name?.lowercased() }?.rawValue ?? 0
        var label = URLResourceValues()
        label.labelNumber = number
        try url.setResourceValues(label)
    }
}

extension FinderTag {
    // Recolor the blue material only. Leave paper, badges, shadows and alpha intact.
    @MainActor func folderIcon(_ original: NSImage, size: CGFloat) -> NSImage {
        let pixels = max(32, min(512, Int(ceil(size * 2))))
        var rect = NSRect(x: 0, y: 0, width: size, height: size)
        guard let source = original.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: pixels * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let buffer = ctx.data?.assumingMemoryBound(to: UInt8.self),
              let target = color.usingColorSpace(.sRGB) else { return original }
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let rgb = [target.redComponent, target.greenComponent, target.blueComponent]
        for i in stride(from: 0, to: pixels * pixels * 4, by: 4) {
            let alpha = CGFloat(buffer[i+3])
            guard alpha > 0, buffer[i+2] > buffer[i+1], buffer[i+1] > buffer[i] else { continue }
            let red = CGFloat(buffer[i]) / alpha
            let blue = CGFloat(buffer[i+2]) / alpha
            let mix = min(1, (blue - red) / 0.42)
            let shade = (red - 0.38) * 0.65 + (blue - 0.93) * 0.6
            for j in 0..<3 {
                let tinted = min(1, max(0, rgb[j] + shade)) * alpha
                buffer[i+j] = UInt8(clamping: Int((CGFloat(buffer[i+j]) * (1 - mix) + tinted * mix).rounded()))
            }
        }
        guard let output = ctx.makeImage() else { return original }
        return NSImage(cgImage: output, size: rect.size)
    }
}

import AppKit
import CoreImage
import CryptoKit
import Darwin
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

enum MediaAction: String, CaseIterable, Identifiable {
    case rotateLeft, rotateRight, flipHorizontal, flipVertical, convert, removeBackground, createPDF, exportImages, extractPages
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rotateLeft: "向左旋转"; case .rotateRight: "向右旋转"
        case .flipHorizontal: "水平翻转"; case .flipVertical: "垂直翻转"
        case .convert: "转换图像"; case .removeBackground: "移除背景"
        case .createPDF: "创建／合并 PDF"; case .exportImages: "PDF 导出图像"; case .extractPages: "提取 PDF 页面"
        }
    }
    var transformsImage: Bool { [.rotateLeft,.rotateRight,.flipHorizontal,.flipVertical].contains(self) }
    func accepts(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { url in
            switch self {
            case .createPDF: MediaEngine.isImage(url) || MediaEngine.isPDF(url)
            case .exportImages, .extractPages: MediaEngine.isPDF(url)
            default: MediaEngine.isImage(url)
            }
        }
    }
}
enum MediaImageFormat: String, CaseIterable, Identifiable {
    case png, jpeg, heic, tiff
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var suffix: String { self == .jpeg ? "jpg" : rawValue }
    var type: UTType { switch self { case .png: .png; case .jpeg: .jpeg; case .heic: .heic; case .tiff: .tiff } }
    static var writable: [Self] {
        let supported = CGImageDestinationCopyTypeIdentifiers() as! [String]
        return allCases.filter { supported.contains($0.type.identifier) }
    }
}
struct MediaOptions {
    var action: MediaAction = .convert
    var format: MediaImageFormat = .png
    var quality = 0.9
    var maximumDimension: Int? = nil
    var preserveMetadata = true
    var replaceOriginal = true
    var cropSubject = false
    var dpi = 144
    var pages = ""
    var password = ""
}
struct MediaRevision: Equatable {
    let digest: Data
    let inode: UInt64
    let device: UInt64
    static func read(_ url: URL) throws -> Self {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw FindxError.message("需要普通文件。") }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        return Self(digest: Data(hash.finalize()), inode: UInt64(info.st_ino), device: UInt64(info.st_dev))
    }
}
struct MediaResult {
    let output: URL
    var backup: URL?
    var revision: MediaRevision?
}
enum PDFPageSelection {
    static func parse(_ expression: String, count: Int) throws -> [Int] {
        guard count > 0 else { throw FindxError.message("PDF 没有可用页面。") }
        let expression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if expression.isEmpty { return Array(0..<count) }
        var result: [Int] = [], seen: Set<Int> = []
        for token in expression.replacingOccurrences(of: "，", with: ",").split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = token.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(bounds.count), let first = Int(bounds[0]), first > 0, first <= count else { throw FindxError.message("页面范围无效：\(token)") }
            let last: Int
            if bounds.count == 2 { guard let end = Int(bounds[1]), end >= first, end <= count else { throw FindxError.message("页面范围无效：\(token)") }; last = end } else { last = first }
            for page in first...last where seen.insert(page - 1).inserted { result.append(page - 1) }
        }
        return result
    }
}
enum MediaEngine {
    static let maximumPixels = 64_000_000
    static let maximumInputBytes = 512 * 1024 * 1024
    static let context = CIContext(options: [.cacheIntermediates: false])
    static func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }
    static func isImage(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true && !isPDF(url) }
    static func checkCancelled(_ cancelled: () -> Bool) throws { if cancelled() { throw CancellationError() } }
    static func bytes(_ requested: URL) throws -> (URL, Data, MediaRevision) {
        guard requested.isFileURL else { throw FindxError.message("媒体处理需要本地文件。") }
        let url = requested.resolvingSymlinksInPath().standardizedFileURL
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw FindxError.message("需要普通图像或 PDF 文件。") }
        guard info.st_size <= maximumInputBytes else { throw FindxError.message("单个媒体文件超过 512 MB。") }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(1_048_576, maximumInputBytes + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk); guard data.count <= maximumInputBytes else { throw FindxError.message("读取时文件增长至超过 512 MB。") }
        }
        return (url, data, MediaRevision(digest: Data(SHA256.hash(data: data)), inode: UInt64(info.st_ino), device: UInt64(info.st_dev)))
    }
    static func imageSource(_ data: Data) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(source) > 0 else { throw FindxError.message("无法解码图像。") }; return source
    }
    static func upright(_ source: CGImageSource, index: Int) throws -> (CIImage, [CFString: Any]) {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        try checkDimensions(width, height)
        guard let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw FindxError.message("无法解码第 \(index + 1) 帧。") }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        return (CIImage(cgImage: image).oriented(forExifOrientation: orientation), properties)
    }
    static func checkDimensions(_ width: Int, _ height: Int) throws {
        guard width > 0, height > 0, width <= maximumPixels, height <= maximumPixels, width <= maximumPixels / height else { throw FindxError.message("单帧或页面超过 6,400 万像素，或尺寸无效。") }
    }
    static func render(_ image: CIImage, maximumDimension: Int? = nil, opaque: Bool = false) throws -> CGImage {
        var image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if let maximumDimension {
            guard (1...32000).contains(maximumDimension) else { throw FindxError.message("最大边长必须介于 1 与 32000。") }
            let scale = min(1, Double(maximumDimension) / max(image.extent.width, image.extent.height))
            if scale < 1 { image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1]) }
        }
        let bounds = CGRect(x: 0, y: 0, width: max(1, image.extent.width.rounded()), height: max(1, image.extent.height.rounded()))
        try checkDimensions(Int(bounds.width), Int(bounds.height))
        if opaque { image = image.composited(over: CIImage(color: .white).cropped(to: bounds)) }
        guard let output = context.createCGImage(image, from: bounds, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { throw FindxError.message("无法渲染图像。") }; return output
    }
    static func transformed(_ image: CIImage, action: MediaAction) -> CIImage {
        switch action { case .rotateLeft: image.oriented(.left); case .rotateRight: image.oriented(.right); case .flipHorizontal: image.oriented(.upMirrored); case .flipVertical: image.oriented(.downMirrored); default: image }
    }
    static func metadata(_ source: [CFString: Any], image: CGImage, quality: Double, preserve: Bool) -> CFDictionary {
        var properties = preserve ? source : [:]
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImagePropertyPixelWidth] = image.width; properties[kCGImagePropertyPixelHeight] = image.height
        var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension] = image.width; exif[kCGImagePropertyExifPixelYDimension] = image.height
        properties[kCGImagePropertyExifDictionary] = exif
        var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]; tiff[kCGImagePropertyTIFFOrientation] = 1; properties[kCGImagePropertyTIFFDictionary] = tiff
        properties[kCGImageDestinationLossyCompressionQuality] = min(1, max(0, quality))
        return properties as CFDictionary
    }
    static func temp(in folder: URL) -> URL { folder.appendingPathComponent(".findx-media-" + UUID().uuidString) }
    static func publish(_ staged: URL, proposed: URL) throws -> URL {
        let destination = FileEngine.uniqueURL(proposed)
        try FileManager.default.moveItem(at: staged, to: destination); return destination
    }
    static func replace(_ staged: URL, original: URL, expected: MediaRevision, backupFolder: URL) throws -> MediaResult {
        var coordinationError: NSError?, result: Result<MediaResult, Error>?
        NSFileCoordinator().coordinate(writingItemAt: original, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                guard try MediaRevision.read(url) == expected else { throw FindxError.message("原文件已被其他操作修改，未替换。") }
                let backup = backupFolder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.copyItem(at: url, to: backup)
                do {
                    guard copyfile(url.path, staged.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw FindxError.message("无法保留原文件元数据，未替换。") }
                    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.path)
                    guard try MediaRevision.read(url) == expected else { throw FindxError.message("提交前原文件发生变化，未替换。") }
                    let revision = try MediaRevision.read(staged)
                    guard rename(staged.path, url.path) == 0 else { throw FindxError.message("无法提交图像修改：" + String(cString: strerror(errno))) }
                    return MediaResult(output: original, backup: backup, revision: revision)
                } catch { try? FileManager.default.removeItem(at: backup); throw error }
            }
        }
        if let coordinationError { throw coordinationError }; guard let result else { throw FindxError.message("无法协调图像保存。") }; return try result.get()
    }
    static func restore(_ original: URL, backup: URL, expected: MediaRevision) throws {
        var coordinationError: NSError?, result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: original, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                guard try MediaRevision.read(url) == expected else { throw FindxError.message("图像在处理后已发生变化，未覆盖，请从备份恢复：\(backup.path)") }
                let staged = temp(in: url.deletingLastPathComponent()); defer { try? FileManager.default.removeItem(at: staged) }
                try FileManager.default.copyItem(at: backup, to: staged)
                guard try MediaRevision.read(url) == expected else { throw FindxError.message("撤销前图像发生变化，未覆盖。") }
                guard rename(staged.path, url.path) == 0 else { throw FindxError.message("无法恢复原图像。") }
                try? FileManager.default.removeItem(at: backup)
            }
        }
        if let coordinationError { throw coordinationError }; guard let result else { throw FindxError.message("无法协调图像恢复。") }; try result.get()
    }
    static func processImage(_ requested: URL, options: MediaOptions, folder: URL, backupFolder: URL?, cancelled: () -> Bool = { false }) throws -> MediaResult {
        guard folder.isFileURL else { throw FindxError.message("输出位置需要本地文件夹。") }
        let (url, data, revision) = try bytes(requested), source = try imageSource(data)
        let count = CGImageSourceGetCount(source)
        let replacing = options.action.transformsImage && options.replaceOriginal
        let type = replacing ? CGImageSourceGetType(source) : (options.action == .removeBackground ? UTType.png.identifier as CFString : options.format.type.identifier as CFString)
        guard let type, (CGImageDestinationCopyTypeIdentifiers() as! [String]).contains(type as String) else { throw FindxError.message("当前图像格式不能原位写入，请转换格式后保存。") }
        if count > 1, !replacing, options.format != .tiff || options.action == .removeBackground { throw FindxError.message("多帧图像请选择 TIFF，以保留所有帧；移除背景需要单帧图像。") }
        let destinationFolder = replacing ? url.deletingLastPathComponent() : folder
        let staged = temp(in: destinationFolder); defer { try? FileManager.default.removeItem(at: staged) }
        guard let destination = CGImageDestinationCreateWithURL(staged as CFURL, type, count, nil) else { throw FindxError.message("无法创建图像输出。") }
        if options.preserveMetadata, let properties = CGImageSourceCopyProperties(source, nil) { CGImageDestinationSetProperties(destination, properties) }
        for index in 0..<count {
            try checkCancelled(cancelled)
            try autoreleasepool {
                let (decoded, properties) = try upright(source, index: index)
                var image = transformed(decoded, action: options.action)
                if options.action == .removeBackground {
                    let input = try render(image), handler = VNImageRequestHandler(cgImage: input)
                    let request = VNGenerateForegroundInstanceMaskRequest(); try handler.perform([request])
                    guard let observation = request.results?.first, !observation.allInstances.isEmpty else { throw FindxError.message("未识别到可分离的前景主体。") }
                    let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler, croppedToInstancesExtent: options.cropSubject)
                    image = CIImage(cvPixelBuffer: buffer)
                }
                let output = try render(image, maximumDimension: options.maximumDimension, opaque: type as String == UTType.jpeg.identifier)
                CGImageDestinationAddImage(destination, output, metadata(properties, image: output, quality: options.action.transformsImage ? 1 : options.quality, preserve: options.preserveMetadata))
            }
        }
        try checkCancelled(cancelled)
        guard CGImageDestinationFinalize(destination) else { throw FindxError.message("图像编码失败。") }
        if replacing { guard let backupFolder else { throw FindxError.message("缺少原图恢复目录。") }; return try replace(staged, original: url, expected: revision, backupFolder: backupFolder) }
        let suffix = options.action == .removeBackground ? "png" : options.format.suffix
        let label = options.action == .removeBackground ? "-去背景" : options.action.transformsImage ? "-" + options.action.title : ""
        let proposed = folder.appendingPathComponent(requested.deletingPathExtension().lastPathComponent + label + "." + suffix)
        return MediaResult(output: try publish(staged, proposed: proposed))
    }
    static func pdf(_ data: Data, password: String, assembly: Bool) throws -> PDFDocument {
        guard let document = PDFDocument(data: data) else { throw FindxError.message("无法读取 PDF。") }
        if !password.isEmpty { _ = document.unlock(withPassword: password) }
        guard !document.isLocked else { throw FindxError.message("PDF 已加密，请输入正确的密码。") }
        guard assembly ? document.allowsDocumentAssembly : document.allowsCopying else { throw FindxError.message("PDF 权限不允许此操作，请使用所有者密码。") }
        return document
    }
    static func createPDF(_ urls: [URL], options: MediaOptions, folder: URL, name: String, cancelled: () -> Bool = { false }) throws -> MediaResult {
        guard !urls.isEmpty else { throw FindxError.message("请先选择图像或 PDF。") }; try FileEngine.validName(name)
        let result = PDFDocument()
        for url in urls {
            try checkCancelled(cancelled)
            let (_, data, _) = try bytes(url)
            if isPDF(url) {
                let source = try pdf(data, password: options.password, assembly: true)
                for index in try PDFPageSelection.parse(options.pages, count: source.pageCount) {
                    try checkCancelled(cancelled)
                    guard let page = source.page(at: index)?.copy() as? PDFPage else { throw FindxError.message("无法复制 PDF 页面。") }; result.insert(page, at: result.pageCount)
                }
            } else {
                let source = try imageSource(data)
                for index in 0..<CGImageSourceGetCount(source) {
                    try checkCancelled(cancelled)
                    let page: PDFPage = try autoreleasepool {
                        let image = try render(upright(source, index: index).0)
                        guard let page = PDFPage(image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))) else { throw FindxError.message("无法创建图像 PDF 页面。") }; return page
                    }; result.insert(page, at: result.pageCount)
                }
            }
        }
        guard result.pageCount > 0 else { throw FindxError.message("没有可导出的页面。") }
        return try writePDF(result, folder: folder, name: name)
    }
    static func writePDF(_ document: PDFDocument, folder: URL, name: String) throws -> MediaResult {
        guard folder.isFileURL else { throw FindxError.message("输出位置需要本地文件夹。") }
        try FileEngine.validName(name)
        let staged = temp(in: folder); defer { try? FileManager.default.removeItem(at: staged) }
        guard document.write(to: staged) else { throw FindxError.message("无法写入 PDF。") }
        return MediaResult(output: try publish(staged, proposed: folder.appendingPathComponent(name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf")))
    }
    static func exportPDF(_ url: URL, options: MediaOptions, folder: URL, cancelled: () -> Bool = { false }) throws -> MediaResult {
        guard folder.isFileURL else { throw FindxError.message("输出位置需要本地文件夹。") }
        let (_, data, _) = try bytes(url), document = try pdf(data, password: options.password, assembly: options.action == .extractPages)
        let pages = try PDFPageSelection.parse(options.pages, count: document.pageCount)
        if options.action == .extractPages {
            let output = PDFDocument()
            for index in pages { try checkCancelled(cancelled); guard let page = document.page(at: index)?.copy() as? PDFPage else { throw FindxError.message("无法提取 PDF 页面。") }; output.insert(page, at: output.pageCount) }
            return try writePDF(output, folder: folder, name: url.deletingPathExtension().lastPathComponent + "-页面.pdf")
        }
        guard (36...600).contains(options.dpi) else { throw FindxError.message("分辨率必须介于 36 与 600 DPI。") }
        let staged = temp(in: folder); try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staged) }
        for index in pages {
            try checkCancelled(cancelled)
            try autoreleasepool {
                guard let pdfPage = document.page(at: index), let page = pdfPage.pageRef else { throw FindxError.message("无法渲染 PDF 页面。") }
                let bounds = page.getBoxRect(.cropBox), rotated = abs(page.rotationAngle) % 180 == 90
                let scale = Double(options.dpi) / 72
                let widthValue = ceil((rotated ? bounds.height : bounds.width) * scale), heightValue = ceil((rotated ? bounds.width : bounds.height) * scale)
                guard widthValue.isFinite, heightValue.isFinite, widthValue <= Double(maximumPixels), heightValue <= Double(maximumPixels) else { throw FindxError.message("PDF 页面尺寸无效。") }
                let width = Int(widthValue), height = Int(heightValue); try checkDimensions(width, height)
                guard let graphics = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw FindxError.message("无法创建 PDF 页面画布。") }
                graphics.setFillColor(CGColor(gray: 1, alpha: 1)); graphics.fill(CGRect(x: 0, y: 0, width: width, height: height))
                graphics.scaleBy(x: CGFloat(width) / (rotated ? bounds.height : bounds.width), y: CGFloat(height) / (rotated ? bounds.width : bounds.height))
                pdfPage.displaysAnnotations = true; pdfPage.draw(with: .cropBox, to: graphics)
                guard let image = graphics.makeImage() else { throw FindxError.message("PDF 页面渲染失败。") }
                let file = staged.appendingPathComponent(String(format: "page-%04d.%@", index + 1, options.format.suffix))
                guard let destination = CGImageDestinationCreateWithURL(file as CFURL, options.format.type.identifier as CFString, 1, nil) else { throw FindxError.message("无法创建 PDF 页面图像。") }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: options.quality, kCGImagePropertyDPIWidth: options.dpi, kCGImagePropertyDPIHeight: options.dpi] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw FindxError.message("PDF 页面图像编码失败。") }
            }
        }
        try checkCancelled(cancelled)
        return MediaResult(output: try publish(staged, proposed: folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-图像", isDirectory: true)))
    }
}

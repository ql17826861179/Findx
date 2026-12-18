import XCTest
import ImageIO
import PDFKit
import CoreImage
import UniformTypeIdentifiers
@testable import Findx

final class MediaTests: XCTestCase {
    var root: URL!
    let colors: [[UInt8]] = [[255,0,0,255],[0,255,0,255],[0,0,255,255],[255,255,0,255],[255,0,255,255],[0,255,255,255]]
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.appendingPathComponent("Findx-media-test-" + UUID().uuidString); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func image() -> CGImage {
        let data = Data(colors.flatMap { $0 })
        return CGImage(width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 12, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    @discardableResult func fixture(_ name: String = "source.png", orientation: Int = 1, frames: Int = 1) throws -> URL {
        let url = root.appendingPathComponent(name), type = UTType(filenameExtension: url.pathExtension)!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames, nil)!
        for _ in 0..<frames { CGImageDestinationAddImage(destination, image(), [kCGImagePropertyOrientation: orientation, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:13 12:00:00"]] as CFDictionary) }
        XCTAssertTrue(CGImageDestinationFinalize(destination)); return url
    }
    func pixels(_ url: URL, index: Int = 0) throws -> (Int, Int, [[UInt8]]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (image.width, image.height, (0..<image.width * image.height).map { i in Array(UnsafeBufferPointer(start: bytes + i * 4, count: 4)) })
    }
    func options(_ action: MediaAction, format: MediaImageFormat = .png) -> MediaOptions { var options = MediaOptions(); options.action = action; options.format = format; options.replaceOriginal = false; return options }
    func testRotationsAndMirrorsTransformActualPixelPositions() throws {
        let input = try fixture()
        let expected: [(MediaAction,[Int],Int,Int)] = [(.rotateLeft,[2,5,1,4,0,3],2,3),(.rotateRight,[3,0,4,1,5,2],2,3),(.flipHorizontal,[2,1,0,5,4,3],3,2),(.flipVertical,[3,4,5,0,1,2],3,2)]
        for (action, indices, width, height) in expected {
            let result = try MediaEngine.processImage(input, options: options(action), folder: root, backupFolder: nil)
            let output = try pixels(result.output); XCTAssertEqual(output.0, width); XCTAssertEqual(output.1, height); XCTAssertEqual(output.2, indices.map { colors[$0] })
        }
    }
    func testEXIFOrientationIsAppliedOnceAndOutputIsUpright() throws {
        let input = try fixture("oriented.tiff", orientation: 6)
        let result = try MediaEngine.processImage(input, options: options(.convert), folder: root, backupFolder: nil)
        let output = try pixels(result.output); XCTAssertEqual(output.0, 2); XCTAssertEqual(output.1, 3); XCTAssertEqual(output.2, [3,0,4,1,5,2].map { colors[$0] })
        let properties = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(result.output as CFURL, nil)!, 0, nil) as! [CFString: Any]
        XCTAssertEqual((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, 1)
    }
    func testResizeNeverUpscalesAndRespectsMaximumDimension() throws {
        let input = try fixture(); var choice = options(.convert); choice.maximumDimension = 2
        let smaller = try MediaEngine.processImage(input, options: choice, folder: root, backupFolder: nil)
        XCTAssertEqual(try pixels(smaller.output).0, 2)
        choice.maximumDimension = 1000
        let unchanged = try MediaEngine.processImage(input, options: choice, folder: root, backupFolder: nil)
        XCTAssertEqual(try pixels(unchanged.output).0, 3); XCTAssertEqual(try pixels(unchanged.output).1, 2)
    }
    func testJPEGConversionAndEmbeddedMetadataChoice() throws {
        let input = try fixture("dated.tiff")
        for preserve in [true,false] {
            var choice = options(.convert, format: .jpeg); choice.preserveMetadata = preserve
            let result = try MediaEngine.processImage(input, options: choice, folder: root, backupFolder: nil)
            let source = CGImageSourceCreateWithURL(result.output as CFURL, nil)!
            XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal] as? String, preserve ? "2026:12:13 12:00:00" : nil)
        }
    }
    func testMultiFrameTIFFPreservesFramesAndRefusesFlattening() throws {
        let input = try fixture("multipage.tiff", frames: 2)
        XCTAssertThrowsError(try MediaEngine.processImage(input, options: options(.convert), folder: root, backupFolder: nil))
        let result = try MediaEngine.processImage(input, options: options(.rotateLeft, format: .tiff), folder: root, backupFolder: nil)
        XCTAssertEqual(CGImageSourceGetCount(CGImageSourceCreateWithURL(result.output as CFURL, nil)!), 2)
        XCTAssertEqual(try pixels(result.output, index: 1).0, 2)
    }
    func testHEICOutputDecodesAtOriginalDimensions() throws {
        guard MediaImageFormat.writable.contains(.heic) else { throw XCTSkip("HEIC encoder unavailable on this system") }
        let input = try fixture(), result = try MediaEngine.processImage(input, options: options(.convert, format: .heic), folder: root, backupFolder: nil)
        let source = CGImageSourceCreateWithURL(result.output as CFURL, nil)!
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.heic.identifier)
        XCTAssertEqual(try pixels(result.output).0, 3); XCTAssertEqual(try pixels(result.output).1, 2)
    }
    func testInPlaceGIFRotationKeepsAllFramesAndTiming() throws {
        let input = root.appendingPathComponent("animated.gif"), destination = CGImageDestinationCreateWithURL(input as CFURL, UTType.gif.identifier as CFString, 2, nil)!
        let second = CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        second.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); second.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        for index in 0..<2 { CGImageDestinationAddImage(destination, index == 0 ? image() : second.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: Double(index + 1) * 0.2]] as CFDictionary) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertEqual(CGImageSourceGetCount(CGImageSourceCreateWithURL(input as CFURL, nil)!), 2)
        let backups = root.appendingPathComponent("undo"); try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: false)
        var choice = options(.rotateRight); choice.replaceOriginal = true
        let result = try MediaEngine.processImage(input, options: choice, folder: root, backupFolder: backups)
        let source = CGImageSourceCreateWithURL(result.output as CFURL, nil)!
        XCTAssertEqual(CGImageSourceGetCount(source), 2); XCTAssertEqual(try pixels(input, index: 1).0, 2)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 1, nil) as! [CFString: Any], gif = properties[kCGImagePropertyGIFDictionary] as! [CFString: Any]
        XCTAssertEqual((gif[kCGImagePropertyGIFDelayTime] as! NSNumber).doubleValue, 0.4, accuracy: 0.01)
    }
    func testAtomicReplacementPreservesFinderTagsPermissionsSymlinkAndSupportsExactUndo() throws {
        var input = try fixture(); let original = try Data(contentsOf: input)
        var metadata = URLResourceValues(); metadata.tagNames = ["工作"]; try input.setResourceValues(metadata)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: input.path)
        let link = root.appendingPathComponent("alias.png"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: input)
        let backups = root.appendingPathComponent("undo"); try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: false)
        var choice = options(.rotateRight); choice.replaceOriginal = true
        let result = try MediaEngine.processImage(link, options: choice, folder: root, backupFolder: backups)
        XCTAssertEqual(try pixels(input).0, 2); XCTAssertNotNil(result.backup)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), input.path)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: input.path)[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertEqual(try URL(fileURLWithPath: input.path).resourceValues(forKeys: [.tagNamesKey]).tagNames, ["工作"])
        try MediaEngine.restore(result.output, backup: result.backup!, expected: result.revision!)
        XCTAssertEqual(try Data(contentsOf: input), original); XCTAssertFalse(FileManager.default.fileExists(atPath: result.backup!.path))
    }
    func testReplacementAndUndoRejectExternalChanges() throws {
        let input = try fixture(), expected = try MediaRevision.read(input), staged = try fixture("staged.png")
        let backups = root.appendingPathComponent("undo"); try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: false)
        try Data("external".utf8).write(to: input)
        XCTAssertThrowsError(try MediaEngine.replace(staged, original: input, expected: expected, backupFolder: backups))
        XCTAssertEqual(try Data(contentsOf: input), Data("external".utf8)); XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: backups.path).isEmpty)
        let input2 = try fixture("original2.png"); var choice = options(.rotateLeft); choice.replaceOriginal = true
        let result = try MediaEngine.processImage(input2, options: choice, folder: root, backupFolder: backups)
        try Data("later change".utf8).write(to: input2)
        XCTAssertThrowsError(try MediaEngine.restore(input2, backup: result.backup!, expected: result.revision!))
        XCTAssertEqual(try Data(contentsOf: input2), Data("later change".utf8)); XCTAssertTrue(FileManager.default.fileExists(atPath: result.backup!.path))
    }
    func testNewOutputsNeverOverwriteAndCancelledStagesAreRemoved() throws {
        let input = try fixture(), original = try Data(contentsOf: input)
        let result = try MediaEngine.processImage(input, options: options(.convert), folder: root, backupFolder: nil)
        XCTAssertNotEqual(result.output, input); XCTAssertEqual(try Data(contentsOf: input), original)
        XCTAssertThrowsError(try MediaEngine.processImage(input, options: options(.convert), folder: root, backupFolder: nil, cancelled: { true }))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".findx-media-") })
    }
    func testPageRangesPreserveOrderDeduplicateAndRejectInvalidInput() throws {
        XCTAssertEqual(try PDFPageSelection.parse("3, 1-2, 2，5", count: 5), [2,0,1,4]); XCTAssertEqual(try PDFPageSelection.parse("", count: 3), [0,1,2])
        for value in ["0","-1","2-1","1,","x","1-2-3","99"] { XCTAssertThrowsError(try PDFPageSelection.parse(value, count: 5)) }
    }
    func pdfFixture() throws -> URL {
        let document = PDFDocument()
        for index in 0..<2 {
            let page = PDFPage(image: NSImage(cgImage: image(), size: NSSize(width: index == 0 ? 120 : 160, height: index == 0 ? 80 : 90)))!
            if index == 1 { page.rotation = 90 }
            let annotation = PDFAnnotation(bounds: CGRect(x: 5, y: 5, width: 10, height: 10), forType: .text, withProperties: nil); annotation.contents = "page-\(index + 1)"; page.addAnnotation(annotation)
            document.insert(page, at: index)
        }
        let url = root.appendingPathComponent("source.pdf"); XCTAssertTrue(document.write(to: url)); return url
    }
    func testMixedImagesAndPDFMergeKeepsOrderPageRotationAndAnnotations() throws {
        let image = try fixture(), pdf = try pdfFixture(), result = try MediaEngine.createPDF([image,pdf], options: options(.createPDF), folder: root, name: "mixed.pdf")
        let document = PDFDocument(url: result.output)!
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertEqual(document.page(at: 1)?.annotations.first?.contents, "page-1")
        XCTAssertEqual(document.page(at: 2)?.annotations.first?.contents, "page-2"); XCTAssertEqual(document.page(at: 2)?.rotation, 90)
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).width, 3)
    }
    func testPDFSubsetAndRasterizationRespectPageRangeRotationAndResolution() throws {
        let input = try pdfFixture(); var choice = options(.extractPages); choice.pages = "2,1"
        let subset = try MediaEngine.exportPDF(input, options: choice, folder: root)
        let document = PDFDocument(url: subset.output)!
        XCTAssertEqual(document.pageCount, 2); XCTAssertEqual(document.page(at: 0)?.annotations.first?.contents, "page-2")
        choice.action = .exportImages; choice.pages = "2"; choice.dpi = 144
        let result = try MediaEngine.exportPDF(input, options: choice, folder: root)
        let files = try FileManager.default.contentsOfDirectory(at: result.output, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.map(\.lastPathComponent), ["page-0002.png"])
        let raster = try pixels(files[0]); XCTAssertEqual(raster.0, 180); XCTAssertEqual(raster.1, 320)
    }
    func testEncryptedPDFRequiresPasswordAndCancelledExportLeavesNoFolder() throws {
        let input = try pdfFixture(), document = PDFDocument(url: input)!, locked = root.appendingPathComponent("locked.pdf")
        XCTAssertTrue(document.write(to: locked, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "owner"]))
        XCTAssertThrowsError(try MediaEngine.exportPDF(locked, options: options(.exportImages), folder: root))
        var choice = options(.exportImages); choice.password = "secret"
        let output = try MediaEngine.exportPDF(locked, options: choice, folder: root); XCTAssertTrue(FileManager.default.fileExists(atPath: output.output.path))
        XCTAssertThrowsError(try MediaEngine.exportPDF(input, options: options(.exportImages), folder: root, cancelled: { true }))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".findx-media-") })
    }
    func testRestrictedPDFCanBeProcessedWithOwnerPassword() throws {
        let document = PDFDocument(url: try pdfFixture())!, locked = root.appendingPathComponent("restricted.pdf")
        XCTAssertTrue(document.write(to: locked, withOptions: [.ownerPasswordOption: "owner", .userPasswordOption: "", .accessPermissionsOption: NSNumber(value: 0)]))
        XCTAssertThrowsError(try MediaEngine.exportPDF(locked, options: options(.extractPages), folder: root))
        var choice = options(.extractPages); choice.password = "owner"
        let result = try MediaEngine.exportPDF(locked, options: choice, folder: root)
        XCTAssertEqual(PDFDocument(url: result.output)?.pageCount, 2)
    }
    func testPDFRasterIncludesAnnotationsInsideRotatedNonzeroCropBox() throws {
        let graphics = CGContext(data: nil, width: 100, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        graphics.setFillColor(CGColor(gray: 1, alpha: 1)); graphics.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
        let page = PDFPage(image: NSImage(cgImage: graphics.makeImage()!, size: NSSize(width: 100, height: 80)))!
        page.setBounds(CGRect(x: 10, y: 10, width: 60, height: 40), for: .cropBox); page.rotation = 90
        let annotation = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 20, height: 10), forType: .square, withProperties: nil); annotation.color = .blue; annotation.interiorColor = .blue; page.addAnnotation(annotation)
        let document = PDFDocument(); document.insert(page, at: 0); let input = root.appendingPathComponent("annotation.pdf"); XCTAssertTrue(document.write(to: input))
        var choice = options(.exportImages); choice.dpi = 72
        let result = try MediaEngine.exportPDF(input, options: choice, folder: root), output = try pixels(result.output.appendingPathComponent("page-0001.png"))
        XCTAssertEqual(output.0, 40); XCTAssertEqual(output.1, 60)
        XCTAssertGreaterThan(output.2.filter { $0[2] > 200 && $0[0] < 50 && $0[1] < 50 }.count, 100)
    }
    func testForegroundModelProducesTransparentSubjectOnSystemFixture() throws {
        let input = URL(fileURLWithPath: "/System/Library/Desktop Pictures/.thumbnails/Tree Light.heic")
        guard FileManager.default.fileExists(atPath: input.path) else { throw XCTSkip("This optional on-device Vision integration test requires Apple's Tree Light wallpaper thumbnail.") }
        let result = try MediaEngine.processImage(input, options: options(.removeBackground), folder: root, backupFolder: nil)
        let output = try pixels(result.output), alpha = output.2.map { $0[3] }
        XCTAssertTrue(alpha.contains { $0 == 0 }); XCTAssertTrue(alpha.contains { $0 > 200 })
    }
    func testMalformedMediaInvalidDimensionsAndOutputNamesAreRejected() throws {
        let input = root.appendingPathComponent("broken.png"); try Data("not image".utf8).write(to: input)
        XCTAssertThrowsError(try MediaEngine.processImage(input, options: options(.convert), folder: root, backupFolder: nil))
        XCTAssertThrowsError(try MediaEngine.checkDimensions(0, 10)); XCTAssertThrowsError(try MediaEngine.checkDimensions(100000,100000))
        XCTAssertThrowsError(try MediaEngine.createPDF([input], options: options(.createPDF), folder: root, name: "../bad"))
        XCTAssertFalse(MediaAction.convert.accepts([URL(fileURLWithPath: "x.pdf")]))
        XCTAssertTrue(MediaAction.createPDF.accepts([URL(fileURLWithPath: "x.pdf"),URL(fileURLWithPath: "x.png")]))
    }
}

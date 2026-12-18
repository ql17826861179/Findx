import XCTest
import ImageIO
@testable import Findx

extension FileEngineTests {
    func testPhotoNaming() async throws {
        let url = root.appendingPathComponent("test.jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let image = try XCTUnwrap(CGContext(data:nil,width:16,height:12,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        CGImageDestinationAddImage(dest,image,[kCGImagePropertyExifDictionary:[kCGImagePropertyExifDateTimeOriginal:"2025:02:01 12:30:40",kCGImagePropertyExifLensModel:"A/B"],kCGImagePropertyTIFFDictionary:[kCGImagePropertyTIFFModel:"Model"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let facts = await MediaFactsCache.shared.facts(FileItem(url))
        XCTAssertEqual(facts,MediaFacts(width:16,height:12))
        var r = RenameRecipe()
        r.mediaFields = [.taken,.camera,.lens,.dimensions]
        let plan = try await FileEngine.mediaRenamePlan([url],recipe:r)
        XCTAssertEqual(plan.first?.1.lastPathComponent,"2025-02-01 12-30-40 - Model - A-B - 16x12 - test.jpg")
        try FileEngine.rename(plan)
        try FileEngine.rename(plan.map { ($0.1,$0.0) })
        XCTAssertTrue(FileManager.default.fileExists(atPath:url.path))
    }
    func testMusicNaming() async throws {
        let url = root.appendingPathComponent("test.mp3")
        var body = Data()
        for (id,text) in [("TIT2","Song"),("TPE1","Artist"),("TALB","Album")] {
            body.append(contentsOf:id.utf8)
            body.append(contentsOf:[0,0,0,UInt8(text.count+1),0,0,0])
            body.append(contentsOf:text.utf8)
        }
        var data = Data([73,68,51,3,0,0,0,0,0,UInt8(body.count)])
        data.append(body)
        for _ in 0..<40 { data.append(contentsOf:[255,251,144,0]); data.append(Data(count:413)) }
        try data.write(to:url)
        let facts = await MediaFactsCache.shared.facts(FileItem(url))
        XCTAssertGreaterThan(facts.seconds,0)
        var recipe = RenameRecipe()
        recipe.mediaFields = [.artist,.album,.title]
        recipe.mediaReplacesName = true
        let plan = try await FileEngine.mediaRenamePlan([url],recipe:recipe)
        XCTAssertEqual(plan.first?.1.lastPathComponent,"Artist - Album - Song.mp3")
    }
    func testMissingTagStopsPlan() async throws {
        let a = try file("test.txt")
        var r = RenameRecipe()
        r.mediaFields = [.lens]
        do { _ = try await FileEngine.mediaRenamePlan([a],recipe:r); XCTFail() }
        catch { XCTAssertTrue(error.localizedDescription.contains("镜头型号")) }
    }
}

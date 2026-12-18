import XCTest
@testable import Findx

final class DigestTests: XCTestCase {
    func testKnownSHA224AndPastedValues() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        try Data("abc".utf8).write(to:url)
        let result = try FileEngine.digest(url)
        XCTAssertEqual(result.values[.sha224],"23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7")
        XCTAssertTrue(result.matches("  352441C2\n",using:.crc32))
        XCTAssertFalse(result.matches("352441c2",using:.sha256))
        XCTAssertEqual(result.values.count,7)
    }

    func testRejectsChangedInputAndCancelsWithinFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        try Data(repeating:1,count:1_200_000).write(to:url)
        var checks = 0
        XCTAssertThrowsError(try FileEngine.digest(url) {
            checks += 1
            return checks == 2
        }) { XCTAssertTrue($0 is CancellationError) }
        var changed = false
        XCTAssertThrowsError(try FileEngine.digest(url) {
            if !changed {
                changed = true
                try? Data("replacement".utf8).write(to:url,options:.atomic)
            }
            return false
        }) { XCTAssertTrue($0.localizedDescription.contains("变化")) }
    }

    @MainActor func testComparisonTracksReplacementAndRefusesPartialResults() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let a = folder.appendingPathComponent("one"), b = folder.appendingPathComponent("two")
        try Data("same".utf8).write(to:a)
        try Data("same".utf8).write(to:b)
        let model = DigestComparison()
        func wait() async throws {
            for _ in 0..<300 where model.busy { try await Task.sleep(nanoseconds:5_000_000) }
            XCTAssertFalse(model.busy)
        }
        model.replace([a,b,a]); try await wait()
        XCTAssertEqual(model.files.count,2)
        for algorithm in DigestAlgorithm.allCases {
            model.algorithm = algorithm
            XCTAssertEqual(model.comparison,true)
        }
        try Data("different".utf8).write(to:b)
        model.replace([a,folder]); model.replace([a,b]); try await wait()
        XCTAssertEqual(model.comparison,false)
        model.replace([a,b,folder]); try await wait()
        XCTAssertNil(model.comparison)
        XCTAssertEqual(model.errors.count,1)
    }
}

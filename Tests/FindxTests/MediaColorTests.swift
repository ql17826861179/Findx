import XCTest
@testable import Findx

extension FileEngineTests {
    func testMediaRulePriorityAndThresholds() throws {
        let file = FileItem(try self.file("clip.mov"))
        let high = ColorRule(minWidth:1920,minHeight:1080,minSeconds:60,name:"A",extensions:"MOV",color:"red")
        let low = ColorRule(name:"B",extensions:"mov",color:"blue")
        let request = FileColors(item:file,rules:[high,low])
        XCTAssertTrue(request.needsMedia)
        XCTAssertEqual(request.name(),"blue")
        XCTAssertEqual(request.name(MediaFacts(width:1920,height:1080,seconds:60)),"red")
        XCTAssertEqual(request.name(MediaFacts(width:1920,height:1080,seconds:59.99)),"blue")
        XCTAssertEqual(request.name(MediaFacts(width:1900,height:1080,seconds:61)),"blue")
        XCTAssertFalse(FileColors(item:file,rules:[low,high]).needsMedia)
        XCTAssertEqual(try JSONDecoder().decode(ColorRule.self,from:JSONEncoder().encode(high)),high)
        XCTAssertFalse(try JSONDecoder().decode(ColorRule.self,from:JSONEncoder().encode(low)).needsMedia)
    }
}

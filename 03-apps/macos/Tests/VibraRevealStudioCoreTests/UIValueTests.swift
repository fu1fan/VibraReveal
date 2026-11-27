import XCTest
import VibraRevealStudioCore

final class UIValueTests:XCTestCase {
    func testStrictLocalizedNumbersAndIntegerOverflow() throws {
        let english=Locale(identifier:"en_US"),german=Locale(identifier:"de_DE")
        XCTAssertEqual(try NumericEntry.parse("6.25",locale:english),6.25)
        XCTAssertEqual(try NumericEntry.parse("6,25",locale:german),6.25)
        XCTAssertEqual(try NumericEntry.parse("1e2",integer:true,range:4...906,locale:english),100)
        for text in ["1e20","-1e20","9223372036854775808","1.5","nan","inf","12junk","1,000",""] {
            XCTAssertThrowsError(try NumericEntry.parse(text,integer:true,locale:english),text)
        }
        XCTAssertThrowsError(try NumericEntry.parse("907",integer:true,range:4...906,locale:english))
        XCTAssertEqual(NumericEntry.format(0.0049,digits:2,locale:english),"0.0049")
        XCTAssertNotEqual(NumericEntry.format(0.000000001,digits:2,locale:english),"0.00")
        XCTAssertEqual(NumericEntry.format(6.0049,digits:2,locale:english),"6.0049")
        XCTAssertEqual(NumericEntry.format(Double(Float(20.3)),digits:1,locale:english),"20.3")
        XCTAssertEqual(NumericEntry.format(6.25,digits:2,locale:german),"6,25")
        XCTAssertEqual(NumericEntry.format(Double(Float(20.3456)),digits:1,locale:english),"20.3456")
    }
    func testEverySubpixelExtremumSurvivesResizingWithoutChangingSource() {
        var signal=Array(repeating:0.0,count:10007)
        signal[127]=100;signal[129] = -90;signal[5333]=80;signal[9999] = -120
        let original=signal
        for columns in [1,2,13,100,257,800,12000] {
            let indices=PlotEnvelope.indices(values:signal,pixelColumns:columns)
            XCTAssertEqual(indices.first,0);XCTAssertEqual(indices.last,signal.count-1)
            XCTAssertEqual(indices,Array(Set(indices)).sorted())
            XCTAssertTrue(indices.contains(127));XCTAssertTrue(indices.contains(9999))
            XCTAssertLessThanOrEqual(indices.count,min(signal.count,columns*2+2))
            if columns>=100 {XCTAssertTrue(indices.contains(129));XCTAssertTrue(indices.contains(5333))}
        }
        XCTAssertEqual(signal,original)
        XCTAssertEqual(PlotEnvelope.indices(values:[],pixelColumns:1),[])
        XCTAssertEqual(PlotEnvelope.indices(values:[4],pixelColumns:0),[0])
    }
}

import XCTest
@testable import VibraRevealTransport

final class TimingSelectionTests: XCTestCase {
    func testRangeSummariesAcrossBlocksKeepAbsoluteBoundaryAndSequenceGaps() {
        var index = ArchiveTimingIndex(fps:100)
        var time: UInt64 = 0, sequence: UInt64 = 0
        for i in 0..<900 {
            if i > 0 {
                time += i == 259 || i == 800 ? 14_000_000 : 10_000_000
                sequence += i == 520 ? 3 : 1
            }
            index.append(time:time,sequence:sequence)
        }
        let selected = index.quality(in:258...790)
        XCTAssertEqual(selected.firstNominalOutlier,259)
        XCTAssertEqual(selected.nominalOutliers,1)
        XCTAssertEqual(selected.sequenceGaps,2)
        XCTAssertEqual(selected.minimumInterval,0.01,accuracy:1e-12)
        XCTAssertEqual(selected.maximumInterval,0.014,accuracy:1e-12)
        XCTAssertEqual(index.quality(in:259...519).nominalOutliers,0)
        XCTAssertEqual(index.quality(in:520...799).sequenceGaps,0)
        XCTAssertEqual(index.uniformSegment(containing:508),259...519)
        XCTAssertEqual(index.markerColumns(width:90),[25,52,80])
    }
}

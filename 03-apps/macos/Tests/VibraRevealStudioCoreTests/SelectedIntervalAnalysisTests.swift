import Foundation
import XCTest
import VibraRevealBackend
import VibraRevealTransport
import VibraRevealStudioCore

final class SelectedIntervalAnalysisTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        addTeardownBlock { try FileManager.default.removeItem(at:root) }
        return root
    }

    private func archive(at url:URL, intensity:UInt8 = 120) throws -> IndexedArchive {
        var header = Data(repeating:0,count:FrameHeader.size)
        header.replaceSubrange(0..<4,with:Data("VRI1".utf8))
        func put(_ offset:Int,_ value:Int,_ count:Int = 4) {
            for i in 0..<count { header[offset+i] = UInt8(truncatingIfNeeded:value >> (8*i)) }
        }
        put(4,1,2); put(6,1,2); put(16,32); put(20,32); put(24,32)
        put(28,8); put(48,100); put(52,1); put(68,32); put(72,32)
        let writer = try CompressedArchiveWriter(to:url,info:FrameHeader(data:header))
        let bytes = Data(repeating:intensity,count:32*32)
        let origin: UInt64 = 9_007_199_254_740_993
        for index in 0..<36 {
            // A small tolerated offset at 3, and one disqualifying interval at 28.
            let offset:UInt64 = index >= 28 ? 2_000_001 : (index >= 3 ? 1 : 0)
            let time = origin + UInt64(index)*10_000_000 + offset
            try writer.append(InputFrame(data:bytes,width:32,height:32,bytesPerRow:32,format:.gray8,
                                         sequence:UInt64(index),timestamp:Double(time)/1e9,captureTimestampNS:time))
        }
        try writer.finish()
        return try IndexedArchive(url:url)
    }

    func testUniformSelectionSurvivesExternalTimingOutlierAndExportsRecordedNanoseconds() throws {
        let root = try directory(), source = try archive(at:root.appendingPathComponent("clip.vri"))
        XCTAssertEqual(source.timing.discontinuities,[28])
        XCTAssertEqual(source.timing.uniformSegment(containing:27),0...27)
        XCTAssertEqual(source.timing.uniformSegment(containing:28),28...35)
        XCTAssertFalse(source.samplingQuality.supportsLinearResampling)
        XCTAssertTrue(source.timing.quality(in:3...20).supportsLinearResampling)
        var settings = AnalysisSettings()
        settings.startFrame = 3; settings.endFrame = 20
        settings.points = [MeasurementPoint(name:"P1",x:12,y:12)]
        let output = try ResultStore.process(archive:source,settings:settings,parent:root,token:CancellationToken(),progress:{_,_ in})
        XCTAssertEqual(output.result.sourceSHA256,source.sha256)
        let csv = root.appendingPathComponent("exact.csv")
        try output.exportCSV(to:csv)
        let line = try String(contentsOf:csv).split(separator:"\n")[1].split(separator:",",omittingEmptySubsequences:false)
        XCTAssertEqual(line[5],"0.030000001")
        XCTAssertEqual(line[12],"9007199284740994")
        XCTAssertEqual(line[13],"0.03")
        settings.startFrame = 20; settings.endFrame = 32
        XCTAssertThrowsError(try ResultStore.process(archive:source,settings:settings,parent:root,token:CancellationToken(),progress:{_,_ in}))
    }

    func testValidSamePathReplacementCannotProduceAnalysis() throws {
        let root = try directory(), source = try archive(at:root.appendingPathComponent("source.vri"))
        let replacement = try archive(at:root.appendingPathComponent("replacement.vri"),intensity:180)
        try FileManager.default.removeItem(at:source.url)
        try FileManager.default.moveItem(at:replacement.url,to:source.url)
        var settings = AnalysisSettings(); settings.endFrame=20
        XCTAssertThrowsError(try ResultStore.process(archive:source,settings:settings,parent:root,token:CancellationToken(),progress:{_,_ in})) { error in
            XCTAssertTrue(String(describing:error).contains("素材已更改"))
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:root.path).contains { $0.hasPrefix("result-") })
    }

    func testBandPeakAndObservationResolutionAreIndependentOfGlobalPeakAndPadding() throws {
        let count = 100, fps = 100.0
        let samples = (0..<count).map { i in
            let phase = 2 * Double.pi * Double(i) / fps
            return sin(8*phase) + 4*sin(30*phase)
        }
        let spectrum = try SpectrumAnalyzer.analyze(samples:samples,fps:fps)
        XCTAssertEqual(try XCTUnwrap(spectrum.peakFrequency(in:6...10)),8,accuracy:spectrum.binSpacingHz)
        XCTAssertEqual(try XCTUnwrap(spectrum.peakFrequencyHz),30,accuracy:spectrum.binSpacingHz)
        XCTAssertEqual(spectrum.observationResolutionHz,1)
        XCTAssertNil(spectrum.peakFrequency(in:60...70))
    }
}

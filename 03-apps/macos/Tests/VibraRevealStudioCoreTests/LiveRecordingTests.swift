import XCTest
import Foundation
import VibraRevealBackend
import VibraRevealTransport
@testable import VibraRevealStudioCore

final class LiveRecordingTests: XCTestCase {
    private final class Completions: @unchecked Sendable {
        private let lock=NSLock()
        private var values:[(URL,Result<ArchiveStatistics,Error>,Bool)]=[]
        func append(_ url:URL,_ result:Result<ArchiveStatistics,Error>) {
            lock.lock();defer{lock.unlock()};values.append((url,result,Thread.isMainThread))
        }
        var all:[(URL,Result<ArchiveStatistics,Error>,Bool)] {lock.lock();defer{lock.unlock()};return values}
    }
    private func directory() throws -> URL {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        addTeardownBlock {try FileManager.default.removeItem(at:url)}
        return url
    }
    private func info(bits:Int=10) throws -> FrameHeader {
        var header=Data(repeating:0,count:80);header.replaceSubrange(0..<4,with:Data("VRI1".utf8))
        func put(_ offset:Int,_ value:Int,_ length:Int=4){for i in 0..<length {header[offset+i]=UInt8(truncatingIfNeeded:value>>(8*i))}}
        put(4,1,2);put(6,1,2);put(8,5);put(16,63);put(20,8);put(24,136);put(28,bits)
        put(48,120);put(52,1);put(68,63);put(72,8)
        return try FrameHeader(data:header)
    }
    private func frame(_ index:Int,bits:Int=10) -> InputFrame {
        // Include nonzero upper bits and padding; no normalization is permitted.
        let bytes=Data((0..<(136*8)).map {UInt8(truncatingIfNeeded:$0*17+index*13)})
        let time=UInt64(9_007_199_254_740_993)+UInt64(index)*8_333_333
        return InputFrame(data:bytes,width:63,height:8,bytesPerRow:136,
                          format:bits==8 ? .gray8:.gray16LE(validBits:bits),sequence:UInt64(100+index),
                          timestamp:Double(time)/1e9,captureTimestampNS:time)
    }
    private func verify(_ url:URL,indices:Range<Int>,bits:Int=10) throws {
        let reader=try FrameReader(archiveURL:url)
        XCTAssertEqual(reader.info.flags,8);XCTAssertEqual(reader.info.bits,bits)
        for i in indices {
            let actual=try XCTUnwrap(reader.readNext()),expected=frame(i,bits:bits)
            XCTAssertEqual(actual.data,expected.data);XCTAssertEqual(actual.sequence,expected.sequence)
            XCTAssertEqual(actual.captureTimestampNS,expected.captureTimestampNS)
            XCTAssertEqual(actual.bytesPerRow,136)
        }
        XCTAssertNil(try reader.readNext()) // Valid END and exact totals required.
        XCTAssertEqual(reader.statistics.frames,UInt64(indices.count));XCTAssertEqual(reader.statistics.sequenceGaps,0)
        XCTAssertEqual(reader.statistics.payloadBytes,UInt64(indices.count*136*8))
        let index=try IndexedArchive(url:url)
        XCTAssertEqual(index.count,indices.count)
        if let last=indices.last {XCTAssertEqual(try index.frame(at:indices.count-1).data,frame(last,bits:bits).data)}
        XCTAssertFalse(FileManager.default.fileExists(atPath:url.appendingPathExtension("partial").path))
    }
    func testInterruptedAnalysisSuspendsAndExplicitResetRecovers() {
        let lock=NSLock()
        let suspended=expectation(description:"source gap paused analysis")
        var last=LiveAnalysisSnapshot()
        let engine=LiveAnalysis { snapshot in
            lock.lock();defer {lock.unlock()}
            if snapshot.revision>last.revision {last=snapshot}
            if snapshot.suspended {suspended.fulfill()}
        }
        var settings=LiveAnalysisSettings()
        settings.enabled=true
        engine.configure(settings)
        engine.submit(frame(0))
        engine.submit(frame(2))
        wait(for:[suspended],timeout:3)
        XCTAssertTrue(last.suspended)
        XCTAssertFalse(last.ready)
        let revision=last.revision
        engine.configure(settings)
        XCTAssertGreaterThan(last.revision,revision)
        XCTAssertFalse(last.suspended)
        XCTAssertTrue(last.magnified.isEmpty)
        engine.closeAndWait()
    }
    func testQualityWindowsPreserveIntervalsAndStorageEstimateUsesWorstCase() throws {
        var timing=CaptureTiming()
        for i in 0...21 {
            let offset:UInt64=i==11 ? 20_000_000:0
            timing.append(time:UInt64(i)*100_000_000+offset,sequence:UInt64(i),nominalFPS:10)
        }
        let window=try XCTUnwrap(timing.recent)
        XCTAssertEqual(window.minimumInterval,0.08,accuracy:1e-8)
        XCTAssertEqual(window.maximumInterval,0.12,accuracy:1e-8)
        XCTAssertEqual(timing.outlierCount,2)
        let metadata=try info()
        let estimate=CaptureStorageEstimate(info:metadata,measuredFPS:125)
        let frameBytes=UInt64(metadata.stride*metadata.height+80)
        let free=frameBytes*126+80
        XCTAssertEqual(estimate.secondsRemaining(freeBytes:free),1,accuracy:0.00001)
        XCTAssertLessThan(estimate.secondsRemaining(freeBytes:free,queueBytes:1024),1)
    }
    func testFiniteSubscriptionStopsWhileSourceContinuesThenSecondManualRecording() throws {
        let root=try directory(),done=Completions(),recorder=LiveRecording{done.append($0,$1)}
        let first=root.appendingPathComponent("finite.vri"),second=root.appendingPathComponent("manual.vri")
        var delivered=0
        for i in 0..<3 {recorder.append(frame(i));delivered+=1}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:root.path).isEmpty)
        try recorder.start(to:first,info:info(),frames:4)
        XCTAssertTrue(recorder.statistics.2)
        for i in 3..<12 {recorder.append(frame(i));delivered+=1}
        recorder.waitForFinish()
        XCTAssertEqual(delivered,12);XCTAssertFalse(recorder.statistics.2);XCTAssertFalse(recorder.statistics.3)
        XCTAssertEqual(done.all.count,1);XCTAssertEqual(try done.all[0].1.get().frames,4)
        XCTAssertFalse(done.all[0].2) // Completion ran on the asynchronous finalizer.
        try verify(first,indices:3..<7)
        try recorder.start(to:second,info:info(),frames:0)
        for i in 12..<17 {recorder.append(frame(i));delivered+=1}
        recorder.waitForFinish() // Does not implicitly stop an active subscriber.
        XCTAssertTrue(recorder.statistics.2);XCTAssertEqual(done.all.count,1)
        recorder.stop()
        for i in 17..<22 {recorder.append(frame(i));delivered+=1}
        recorder.waitForFinish();recorder.stop();recorder.waitForFinish()
        XCTAssertEqual(delivered,22);XCTAssertEqual(done.all.count,2)
        XCTAssertEqual(done.all.map{$0.0},[first,second]);XCTAssertEqual(try done.all[1].1.get().frames,5)
        try verify(second,indices:12..<17)
    }
    func testAllRawBitDepthsPreserveFullBytesIncludingPadding() throws {
        let root=try directory(),done=Completions(),recorder=LiveRecording{done.append($0,$1)}
        for bits in [8,10,12,16] {
            let url=root.appendingPathComponent("raw\(bits).vri")
            try recorder.start(to:url,info:info(bits:bits),frames:3)
            for i in 30..<35 {recorder.append(frame(i,bits:bits))}
            recorder.waitForFinish()
            XCTAssertEqual(try XCTUnwrap(done.all.last).1.get().frames,3)
            try verify(url,indices:30..<33,bits:bits)
        }
        XCTAssertEqual(done.all.count,4)
    }
    func testZeroFrameStopCompletesOnceWithLegalEmptyEnd() throws {
        let root=try directory(),done=Completions(),recorder=LiveRecording{done.append($0,$1)},url=root.appendingPathComponent("zero.vri")
        try recorder.start(to:url,info:info(),frames:0)
        recorder.stop();recorder.stop();recorder.waitForFinish()
        XCTAssertEqual(done.all.count,1);XCTAssertEqual(try done.all[0].1.get().frames,0)
        XCTAssertEqual(try done.all[0].1.get().fileBytes,160)
        let reader=try FrameReader(archiveURL:url);XCTAssertNil(try reader.readNext())
        XCTAssertThrowsError(try IndexedArchive(url:url)) // Empty is not playable.
        recorder.append(frame(0));recorder.waitForFinish();XCTAssertEqual(done.all.count,1)
    }
    func testExistingTargetsAndInvalidDiskPathRejectWithoutChangingFiles() throws {
        let root=try directory(),done=Completions(),recorder=LiveRecording{done.append($0,$1)}
        let existing=root.appendingPathComponent("existing.vri"),partial=root.appendingPathComponent("partial.vri"),blocker=root.appendingPathComponent("file-not-directory")
        let sentinel=Data("keep original".utf8)
        try sentinel.write(to:existing);try sentinel.write(to:partial.appendingPathExtension("partial"));try sentinel.write(to:blocker)
        for url in [existing,partial,blocker.appendingPathComponent("capture.vri")] {
            XCTAssertThrowsError(try recorder.start(to:url,info:info(),frames:2))
            XCTAssertFalse(recorder.statistics.2);XCTAssertFalse(recorder.statistics.3)
        }
        XCTAssertEqual(try Data(contentsOf:existing),sentinel)
        XCTAssertEqual(try Data(contentsOf:partial.appendingPathExtension("partial")),sentinel)
        XCTAssertEqual(try Data(contentsOf:blocker),sentinel);XCTAssertTrue(done.all.isEmpty)
        let good=root.appendingPathComponent("after-errors.vri")
        try recorder.start(to:good,info:info(),frames:1);recorder.append(frame(40));recorder.waitForFinish()
        try verify(good,indices:40..<41)
    }
    func testSequenceGapAndAbortFailPartialThenAllowNewSubscription() throws {
        let root=try directory(),done=Completions(),recorder=LiveRecording{done.append($0,$1)}
        let gap=root.appendingPathComponent("gap.vri")
        try recorder.start(to:gap,info:info(),frames:0)
        recorder.append(frame(0));recorder.append(frame(2));recorder.stop();recorder.waitForFinish()
        XCTAssertEqual(done.all.count,1);XCTAssertThrowsError(try done.all[0].1.get())
        XCTAssertFalse(FileManager.default.fileExists(atPath:gap.path))
        let partial=gap.appendingPathExtension("partial")
        XCTAssertTrue(FileManager.default.fileExists(atPath:partial.path))
        let reader=try FrameReader(archiveURL:partial)
        XCTAssertThrowsError(try {while try reader.readNext() != nil {}}())
        let aborted=root.appendingPathComponent("aborted.vri")
        try recorder.start(to:aborted,info:info(),frames:0);recorder.append(frame(10))
        recorder.abort(TransportError.io("injected transport failure"));recorder.waitForFinish()
        XCTAssertEqual(done.all.count,2);XCTAssertThrowsError(try done.all[1].1.get())
        XCTAssertFalse(FileManager.default.fileExists(atPath:aborted.path))
        let recovered=root.appendingPathComponent("recovered.vri")
        try recorder.start(to:recovered,info:info(),frames:1);recorder.append(frame(20));recorder.waitForFinish()
        XCTAssertEqual(done.all.count,3);try verify(recovered,indices:20..<21)
    }
}

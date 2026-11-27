import XCTest
import Foundation
import VibraRevealTransport
import VibraRevealBackend
@testable import VibraRevealStudioCore

final class LiveUSBTests:XCTestCase {
    func testPhysicalMonitorExposureIndependentRecordings() throws {
        guard ProcessInfo.processInfo.environment["VR_LIVE_USB_TEST"]=="1" else {throw XCTSkip("Explicit USB hardware ownership required")}
        let directory=URL(fileURLWithPath:ProcessInfo.processInfo.environment["VR_LIVE_USB_OUTPUT"] ?? "/tmp/vr-live-usb-smoke")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let manager=try USBDeviceManager(),initial=try manager.status(),id=UUID()
        XCTAssertEqual(initial.state,"idle")
        _=try manager.arm(captureID:id)
        defer{_=try? manager.stop(captureID:id)}
        let reader=try FrameReader(usbTimeout:15),lock=NSLock()
        var saved:[URL:ArchiveStatistics]=[:],errors:[String]=[],last=LiveAnalysisSnapshot()
        let recorder=LiveRecording{url,result in lock.lock();defer{lock.unlock()};switch result{case .success(let s):saved[url]=s;case .failure(let e):errors.append(String(describing:e))}}
        let engine=LiveAnalysis{value in lock.lock();last=value;lock.unlock()}
        var settings=LiveAnalysisSettings();settings.enabled=true;settings.roi=Region(x:32,y:32,width:128,height:128)
        engine.configure(settings)
        let first=directory.appendingPathComponent("finite.vri"),second=directory.appendingPathComponent("manual.vri")
        var count=0,stopSent=false,exposureReadback=initial.exposure.value
        while let frame=try reader.readNext() {
            count+=1;recorder.append(frame);engine.submit(frame)
            if count==32 {XCTAssertFalse(FileManager.default.fileExists(atPath:first.path));try recorder.start(to:first,info:reader.info,frames:120)}
            if count==300 {
                let value=min(initial.exposure.maximum,max(initial.exposure.minimum,200))
                exposureReadback=try manager.setExposure(value).exposure.value;XCTAssertEqual(exposureReadback,value)
                engine.configure(settings)
            }
            if count==400 {recorder.waitForFinish();try recorder.start(to:second,info:reader.info,frames:0)}
            if count==500 {recorder.stop()}
            if count==1800 {_=try manager.stop(captureID:id);stopSent=true}
        }
        XCTAssertTrue(stopSent);recorder.stop();recorder.waitForFinish();engine.closeAndWait()
        lock.lock();let results=saved,failures=errors,snapshot=last;lock.unlock()
        XCTAssertTrue(failures.isEmpty,"\(failures)");XCTAssertEqual(results[first]?.frames,120);XCTAssertEqual(results[second]?.frames,100)
        XCTAssertEqual(reader.statistics.sequenceGaps,0);XCTAssertEqual(reader.statistics.senderQueueDropped,0)
        XCTAssertTrue(snapshot.ready,snapshot.message);XCTAssertEqual(snapshot.dropped,0,snapshot.message)
        XCTAssertFalse(snapshot.magnified.isEmpty)
        for url in [first,second] {let archive=try IndexedArchive(url:url);XCTAssertEqual(archive.count,Int(results[url]!.frames))}
        let report:[String:Any]=["sourceFrames":reader.statistics.frames,"sequenceGaps":reader.statistics.sequenceGaps,"senderDropped":reader.statistics.senderQueueDropped,"recordings":results.mapValues{$0.frames}.reduce(into:[String:UInt64]()){$0[$1.key.lastPathComponent]=$1.value},"analysisProcessed":snapshot.processed,"analysisDropped":snapshot.dropped,"analysisReady":snapshot.ready,"effectiveFPS":snapshot.fps,"exposureReadback":exposureReadback,"hostLatencyMS":snapshot.latency*1000]
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("report.json"))
    }
}

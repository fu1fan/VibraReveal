import XCTest
import VibraRevealStudioCore
final class CaptureStopTests:XCTestCase {
    func testStopBeforeHandshakeIsDeliveredExactlyOnce() {
        let intent=CaptureStopIntent()
        XCTAssertFalse(intent.request());XCTAssertFalse(intent.request())
        XCTAssertTrue(intent.ready());XCTAssertFalse(intent.ready());XCTAssertFalse(intent.request())
    }
    func testConcurrentStopAndHandshakeHaveOneSender() {
        for _ in 0..<1000 {
            let intent=CaptureStopIntent(),lock=NSLock()
            var sends=0
            DispatchQueue.concurrentPerform(iterations:2) { index in
                let send=index==0 ? intent.request():intent.ready()
                if send {lock.lock();sends+=1;lock.unlock()}
            }
            XCTAssertEqual(sends,1)
        }
    }
}

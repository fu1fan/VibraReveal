import XCTest
import VibraRevealTransport
import VibraRevealStudioCore

final class CameraConnectionStatusTests:XCTestCase {
    func testUnplugOverridesEveryStaleSessionState() {
        for phase in ["disconnected","connecting","starting","monitoring","paused","failed","stopping"] {
            XCTAssertEqual(CameraConnectionStatus.resolve(presence:.absent,phase:phase,recording:true),.absent)
        }
    }
    func testAttachmentDoesNotClaimEstablishedSession() {
        XCTAssertEqual(CameraConnectionStatus.resolve(presence:.present,phase:"disconnected",recording:false),.attached)
        XCTAssertEqual(CameraConnectionStatus.resolve(presence:.present,phase:"paused",recording:false),.paused)
        XCTAssertEqual(CameraConnectionStatus.resolve(presence:.present,phase:"monitoring",recording:false),.monitoring)
        XCTAssertEqual(CameraConnectionStatus.resolve(presence:.present,phase:"monitoring",recording:true),.recording)
        XCTAssertEqual(CameraConnectionStatus.resolve(presence:.present,phase:"failed",recording:false),.interrupted)
    }
    func testDiscoveryFailureNeverReportsConnectedOrAbsent() {
        XCTAssertEqual(CameraConnectionStatus.resolve(presence:.unavailable,phase:"paused",recording:false),.unavailable)
        XCTAssertEqual(CameraConnectionStatus.resolve(presence:.checking,phase:"disconnected",recording:false),.checking)
    }
}

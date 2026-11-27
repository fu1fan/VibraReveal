import XCTest
import Foundation
import zlib
@testable import VibraRevealTransport

final class CaptureRecordingTests:XCTestCase {
    private func header(_ kind:UInt64,frames:UInt64=0,bytes:UInt64=0,payload:Data=Data())->Data {
        var h=Data(repeating:0,count:80);h.replaceSubrange(0..<4,with:Data("VRI1".utf8))
        func put(_ offset:Int,_ value:UInt64,_ count:Int=4){for i in 0..<count {h[offset+i]=UInt8(truncatingIfNeeded:value>>(8*i))}}
        put(4,1,2);put(6,kind,2);put(8,5);put(12,UInt64(payload.count))
        put(16,3);put(20,2);put(24,4);put(28,8);put(32,frames,8);put(40,bytes,8)
        put(48,120);put(52,1);put(68,3);put(72,2)
        put(64,UInt64(payload.withUnsafeBytes{crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt(payload.count))}))
        return h
    }
    private func reader(_ wire:Data,ack:@escaping(Data)throws->Void)throws->FrameReader {
        var offset=0
        return try FrameReader(read:{count in let end=min(wire.count,offset+count);defer{offset=end};return Data(wire[offset..<end])},ack:ack,archive:false,maxFrameBytes:1024)
    }
    func testPublishedRecordingSurvivesEndAcknowledgmentFailure() throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:directory)}
        let url=directory.appendingPathComponent("capture.vri"),payload=Data([1,2,3,99,4,5,6,88])
        let input=try reader(header(1)+header(2,bytes:1,payload:payload)+payload+header(3,frames:1,bytes:8),ack:{_ in throw TransportError.io("injected lost END acknowledgment")})
        var completed:ArchiveStatistics?,finishing=false
        XCTAssertThrowsError(try input.record(to:url,onFinishing:{finishing=true},onComplete:{completed=$0}))
        XCTAssertTrue(finishing);XCTAssertEqual(completed?.frames,1)
        XCTAssertTrue(FileManager.default.fileExists(atPath:url.path));XCTAssertFalse(FileManager.default.fileExists(atPath:url.appendingPathExtension("partial").path))
        XCTAssertEqual(try IndexedArchive(url:url).frame(at:0).data,payload)
    }
    func testZeroFrameStopHasValidEndButIsNotPlayable() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:url)}
        let input=try reader(header(1)+header(3),ack:{XCTAssertEqual($0,Data("VRDONE01".utf8))})
        var completed:ArchiveStatistics?
        try input.record(to:url,onComplete:{completed=$0})
        XCTAssertEqual(completed?.frames,0)
        XCTAssertNil(try FrameReader(archiveURL:url).readNext())
        XCTAssertThrowsError(try IndexedArchive(url:url))
    }
}

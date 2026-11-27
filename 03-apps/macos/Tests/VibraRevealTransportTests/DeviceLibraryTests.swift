import CryptoKit
import Foundation
import XCTest
@testable import VibraRevealTransport

/// A synchronous USB packet peer. Both lanes exercise real VRC1 framing and the
/// downloaded bytes pass through the production digest, archive index and publisher.
private func makeLane(_ respond: @escaping (UInt32,[String:Any]) throws -> Data) -> USBManagementLane {
    var header: Data?, incoming = Data()
    return USBManagementLane(write:{ bytes in
        guard let requestHeader=header else {header=bytes;return}
        header=nil
        let request=try ManagementPacket.decode(header:requestHeader,payload:bytes)
        let json=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        let result=try respond(request.operation,json)
        incoming=try ManagementPacket(operation:request.operation,requestID:request.requestID,response:true,payload:result).encoded()
    },read:{ length in
        XCTAssertGreaterThanOrEqual(incoming.count,length)
        let data=Data(incoming.prefix(length))
        incoming.removeFirst(data.count)
        return data
    })
}

extension ArchiveTests {
    func testControlStillWorksWhenFileInterfaceCannotOpen() throws {
        let hello = Data(#"{"version":1,"session":"camera","maxChunkBytes":4096,"operations":["recordings.list"]}"#.utf8)
        var attempts: [UInt8] = []
        let manager = try USBDeviceManager(clientID: UUID()) { role, _ in
            attempts.append(role)
            if role == 4 { throw TransportError.io("file interface unavailable") }
            return makeLane { op,_ in op == 1 ? hello : Data("ok".utf8) }
        }
        XCTAssertEqual(attempts, [3])
        XCTAssertThrowsError(try manager.recordings())
        XCTAssertEqual(attempts, [3,4])
        XCTAssertEqual(try manager.command(2), Data("ok".utf8))
    }

    func testDeviceLibraryPagesDownloadValidationAndCancellation() throws {
        let dir=try directory()
        let source=dir.appendingPathComponent("source.vri")
        let writer=try CompressedArchiveWriter(to:source,info:info(bits:10))
        try writer.append(frame(0,bits:10))
        try writer.finish()
        let bytes=try Data(contentsOf:source)
        let digest=SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        var expected=digest
        func json(_ object:Any) throws -> Data {try JSONSerialization.data(withJSONObject:object)}
        let hello=try json(["version":1,"session":"unit","operations":["recordings.list","recordings.pages","recordings.digest"],"maxChunkBytes":128] as [String:Any])
        var offsets:[Int]=[]
        let manager=try USBDeviceManager(clientID:UUID()) { role,_ in
            makeLane { op,body in
                if op==1 {return hello}
                XCTAssertEqual(role,4)
                XCTAssertEqual(body["session"] as? String,"unit")
                switch op {
                case 20:
                    let cursor=try XCTUnwrap(body["cursor"] as? Int)
                    let item:[String:Any]=["id":"file\(cursor)","size":bytes.count,"name":"clip\(cursor).vri","sha256":""]
                    var page:[String:Any]=["items":[item]]
                    if cursor==0 {page["nextCursor"]=1}
                    return try json(page)
                case 21:
                    let offset=try XCTUnwrap(body["offset"] as? Int)
                    let length=try XCTUnwrap(body["length"] as? Int)
                    offsets.append(offset)
                    return bytes.subdata(in:offset..<(offset+length))
                case 22:
                    return try json(["sha256":expected])
                default:
                    XCTFail("unexpected operation \(op)")
                    return Data()
                }
            }
        }
        let library=try manager.recordings()
        XCTAssertEqual(library.map(\.id),["file0","file1"])
        let target=dir.appendingPathComponent("received.vri")
        try manager.download(library[0],to:target)
        XCTAssertEqual(offsets,Array(stride(from:0,to:bytes.count,by:128)))
        XCTAssertEqual(try Data(contentsOf:target),bytes)
        XCTAssertThrowsError(try manager.download(library[0],to:target))
        var cancel=false
        let retry=dir.appendingPathComponent("retry.vri")
        XCTAssertThrowsError(try manager.download(library[0],to:retry,cancelled:{cancel},progress:{_ in cancel=true}))
        XCTAssertFalse(FileManager.default.fileExists(atPath:retry.appendingPathExtension("partial").path))
        expected="invalid"
        XCTAssertThrowsError(try manager.download(library[0],to:retry))
        XCTAssertFalse(FileManager.default.fileExists(atPath:retry.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:retry.appendingPathExtension("partial").path))
    }
}

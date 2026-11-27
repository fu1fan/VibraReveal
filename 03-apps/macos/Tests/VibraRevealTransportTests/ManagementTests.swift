import XCTest
import Foundation
@testable import VibraRevealTransport

final class ManagementTests: XCTestCase {
    func testNegotiatedWireRoundTripAndMalformedResponses() throws {
        let body=Data("{\"minimumVersion\":1,\"maximumVersion\":1}".utf8)
        let value=try ManagementPacket(operation:1,requestID:0x0102030405060708,payload:body).encoded()
        XCTAssertEqual(value.prefix(4),Data("VRC1".utf8));XCTAssertEqual(Array(value[16..<24]),[8,7,6,5,4,3,2,1])
        let packet=try ManagementPacket.decode(header:Data(value.prefix(32)),payload:Data(value.dropFirst(32)))
        XCTAssertEqual(packet.operation,1);XCTAssertEqual(packet.requestID,0x0102030405060708);XCTAssertEqual(packet.payload,body)
        for offset in [0,4,6,24,28] {
            var header=Data(value.prefix(32));header[offset] ^= 0xff
            XCTAssertThrowsError(try ManagementPacket.decode(header:header,payload:body))
        }
        XCTAssertThrowsError(try ManagementPacket(operation:1,requestID:0,payload:Data()))
        XCTAssertThrowsError(try ManagementPacket(operation:1,requestID:1,payload:Data(count:262145)))
        XCTAssertThrowsError(try ManagementPacket.decode(header:Data(value.prefix(32)),payload:body+Data([0])))
    }

    func testValidRejectionKeepsLaneAndSeparateBulkTransfers() throws {
        var writes:[Data]=[]
        let rejected=try ManagementPacket(operation:3,requestID:1,response:true,status:1,payload:Data("out of range".utf8)).encoded()
        let accepted=try ManagementPacket(operation:2,requestID:2,response:true,payload:Data("ok".utf8)).encoded()
        var reads=[Data(rejected.prefix(32)),Data(rejected.dropFirst(32)),Data(accepted.prefix(32)),Data(accepted.dropFirst(32))]
        let lane=USBManagementLane(write:{writes.append($0)},read:{count in let value=reads.removeFirst();XCTAssertEqual(value.count,count);return value})
        XCTAssertThrowsError(try lane.request(operation:3,payload:Data("{}".utf8))) { XCTAssertTrue($0 is DeviceRejectedRequest) }
        XCTAssertEqual(try lane.request(operation:2,payload:Data("{}".utf8)),Data("ok".utf8))
        XCTAssertEqual(writes.map(\.count),[32,2,32,2])
    }
    func testMismatchedReplyPoisonsWithoutFurtherWrites() throws {
        let reply=try ManagementPacket(operation:2,requestID:99,response:true,payload:Data()).encoded()
        var writes=0
        let lane=USBManagementLane(write:{_ in writes+=1},read:{_ in reply})
        XCTAssertThrowsError(try lane.request(operation:2,payload:Data()))
        XCTAssertThrowsError(try lane.request(operation:2,payload:Data()))
        XCTAssertEqual(writes,1)
    }
    func testExposureRangeAndStep() throws {
        let exposure=SensorExposure(minimum:4,maximum:910,step:2,defaultValue:800,value:800,unit:"sensorLines")
        try exposure.validate(4);try exposure.validate(910)
        for value in [3,5,911] { XCTAssertThrowsError(try exposure.validate(value)) }
    }
}

import Foundation
import Darwin
import CryptoKit
import zlib
import CVRBulk

/// VRC1 is separate from VRI1. No VRI reserved fields are reused.
public struct ManagementPacket {
    public static let headerSize = 32
    public static let maximumPayload = 256 * 1024
    public let operation: UInt32, status: UInt32
    public let requestID: UInt64
    public let response: Bool
    public let payload: Data
    public init(operation: UInt32, requestID: UInt64, response: Bool = false, status: UInt32 = 0, payload: Data) throws {
        guard requestID > 0, payload.count <= Self.maximumPayload else { throw TransportError.invalid("Invalid VRC1 request ID or payload size") }
        self.operation=operation;self.requestID=requestID;self.response=response;self.status=status;self.payload=payload
    }
    public func encoded() -> Data {
        var header = Data(repeating:0,count:32)
        header.replaceSubrange(0..<4,with:Data("VRC1".utf8))
        func put(_ offset:Int,_ value:UInt64,_ count:Int) { for i in 0..<count { header[offset+i]=UInt8(truncatingIfNeeded:value>>(8*i)) } }
        put(4,1,2);put(6,response ? 2:1,2);put(8,UInt64(operation),4);put(12,UInt64(status),4)
        put(16,requestID,8);put(24,UInt64(payload.count),4)
        let crc = payload.withUnsafeBytes { crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt(payload.count)) }
        put(28,UInt64(crc),4);return header+payload
    }
    public static func decode(header: Data, payload: Data) throws -> ManagementPacket {
        guard header.count == 32, header.prefix(4) == Data("VRC1".utf8) else { throw TransportError.invalid("Invalid VRC1 header") }
        func get(_ offset:Int,_ count:Int)->UInt64 { (0..<count).reduce(0) { $0 | UInt64(header[offset+$1]) << (8*$1) } }
        guard get(4,2)==1,[1,2].contains(get(6,2)),get(24,4)==payload.count else { throw TransportError.invalid("VRC1 version, kind or length mismatch") }
        let crc=payload.withUnsafeBytes { crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt(payload.count)) }
        guard get(28,4)==UInt64(crc) else { throw TransportError.invalid("VRC1 CRC mismatch") }
        return try ManagementPacket(operation:UInt32(get(8,4)),requestID:get(16,8),response:get(6,2)==2,status:UInt32(get(12,4)),payload:payload)
    }
}

public struct DeviceRejectedRequest: Error, CustomStringConvertible {
    public let status: UInt32
    public let description: String
}

/// One serial request lane. Control and files MUST use independent instances/interfaces.
/// Transport/framing failure poisons the lane; valid device rejections remain usable.
public final class USBManagementLane {
    private let handle: OpaquePointer?
    private let writeBytes:(Data)throws->Void
    private let readBytes:(Int)throws->Data
    private var nextID: UInt64 = 1
    private var failed = false
    private let lock = NSLock()
    public let interfaceProtocol: UInt8
    public init(interfaceProtocol: UInt8, timeoutMS: UInt32 = 2000) throws {
        var error=[CChar](repeating:0,count:512)
        guard let handle=vr_management_open(interfaceProtocol,timeoutMS,&error,error.count) else { throw TransportError.io(String(cString:error)) }
        self.handle=handle;self.interfaceProtocol=interfaceProtocol
        writeBytes={ bytes in
            guard bytes.withUnsafeBytes({vr_management_write(handle,$0.baseAddress,bytes.count)})==0 else { throw TransportError.io(String(cString:vr_management_error(handle))) }
        }
        readBytes={ count in
            var bytes=Data(count:count)
            guard bytes.withUnsafeMutableBytes({vr_management_read(handle,$0.baseAddress,count)})==0 else { throw TransportError.io(String(cString:vr_management_error(handle))) }
            return bytes
        }
    }
    // Internal transport seam exercises the same framing/state machine without USB hardware.
    init(write: @escaping (Data)throws->Void, read:@escaping (Int)throws->Data) {
        handle=nil;interfaceProtocol=3;writeBytes=write;readBytes=read
    }
    fileprivate var isUsable: Bool {
        lock.lock(); defer { lock.unlock() }
        return !failed
    }
    deinit { if let handle { vr_management_close(handle) } }
    public func request(operation: UInt32, payload: Data, requestID: UInt64? = nil) throws -> Data {
        lock.lock();defer { lock.unlock() }
        guard !failed else { throw TransportError.io("USB 管理会话已失效，请重连并查询设备状态") }
        let id=requestID ?? nextID
        guard id<UInt64.max else { throw TransportError.invalid("请求序号耗尽，请建立新会话") };nextID=max(nextID,id)+1
        do {
            let packet=try ManagementPacket(operation:operation,requestID:id,payload:payload).encoded()
            // Header and payload are separate Bulk transfers, so a 32-byte header read
            // cannot overflow on a larger USB packet.
            try writeBytes(Data(packet.prefix(32)))
            if packet.count>32 { try writeBytes(Data(packet.dropFirst(32))) }
            let header=try readBytes(32)
            guard header.count==32 else { throw TransportError.invalid("USB reply header truncated") }
            let length=(0..<4).reduce(0) { $0 | Int(header[24+$1]) << (8*$1) }
            guard length <= ManagementPacket.maximumPayload else { throw TransportError.invalid("USB reply exceeds memory budget") }
            let body=length>0 ? try readBytes(length):Data()
            let reply=try ManagementPacket.decode(header:header,payload:body)
            guard reply.response,reply.requestID==id,reply.operation==operation else { throw TransportError.invalid("USB reply request mismatch") }
            guard reply.status==0 else { throw DeviceRejectedRequest(status:reply.status,description:String(data:body,encoding:.utf8) ?? "Device rejected request") }
            return body
        } catch let rejection as DeviceRejectedRequest { throw rejection }
        catch { failed=true;throw error }
    }
    public func json<T: Decodable>(_ operation: UInt32, _ body: [String:Any], as type:T.Type) throws -> T {
        try JSONDecoder().decode(type,from:request(operation:operation,payload:JSONSerialization.data(withJSONObject:body,options:.sortedKeys)))
    }
}

public struct DeviceCapabilities: Codable {
    public let version: Int
    public let session: String
    public let operations: [String]
    public let maxChunkBytes: Int
}
public struct DeviceRecording: Codable, Identifiable {
    public let id: String
    public let name: String
    public let size: UInt64
    public let sha256: String
}

public final class USBDeviceManager {
    public let capabilities: DeviceCapabilities
    private let control: USBManagementLane
    private var files: USBManagementLane?
    private let openLane: (UInt8, UInt32) throws -> USBManagementLane
    private let clientID: String
    private let fileLock = NSLock()

    public convenience init(clientID: UUID = UUID()) throws {
        try self.init(clientID:clientID, openLane:{ try USBManagementLane(interfaceProtocol:$0, timeoutMS:$1) })
    }

    init(clientID: UUID, openLane: @escaping (UInt8,UInt32) throws -> USBManagementLane) throws {
        self.openLane=openLane
        self.clientID=clientID.uuidString
        control=try openLane(3,2000)
        let hello:[String:Any]=["minimumVersion":1,"maximumVersion":1,"clientID":clientID.uuidString]
        capabilities=try control.json(1,hello,as:DeviceCapabilities.self)
        guard capabilities.version==1,capabilities.maxChunkBytes>0,capabilities.maxChunkBytes<=ManagementPacket.maximumPayload else { throw TransportError.invalid("设备协议协商失败") }
    }

    // Opening the file interface is independent of connecting to the camera.
    // Callers serialize file negotiation and transfers with fileLock.
    private func recordingLane() throws -> USBManagementLane {
        guard supportsRecordings else { throw TransportError.invalid("设备未提供录像下载能力") }
        if let files, files.isUsable { return files }
        files = nil
        let lane = try openLane(4,10000)
        let hello: [String:Any] = ["minimumVersion":1,"maximumVersion":1,"clientID":clientID]
        let reply: DeviceCapabilities = try lane.json(1,hello,as:DeviceCapabilities.self)
        guard reply.version == capabilities.version, reply.session == capabilities.session else {
            throw TransportError.invalid("控制与文件通道不属于同一设备会话")
        }
        files = lane
        return lane
    }
    public func command(_ operation: UInt32, parameters: [String:Any] = [:]) throws -> Data {
        var payload=parameters;payload["session"]=capabilities.session
        return try control.request(operation:operation,payload:JSONSerialization.data(withJSONObject:payload,options:.sortedKeys))
    }
    public var supportsRecordings: Bool { capabilities.operations.contains("recordings.list") }

    private struct RecordingsPage: Decodable {
        let items: [DeviceRecording]
        let nextCursor: Int?
    }

    public func recordings(cancelled: () -> Bool = { false }) throws -> [DeviceRecording] {
        fileLock.lock(); defer { fileLock.unlock() }
        let files = try recordingLane()
        guard capabilities.operations.contains("recordings.pages") else {
            return try files.json(20,["session":capabilities.session],as:[DeviceRecording].self)
        }
        var cursor = 0
        var items: [DeviceRecording] = []
        var ids = Set<String>()
        while true {
            if cancelled() { throw CancellationError() }
            let page = try files.json(20, ["session":capabilities.session, "cursor":cursor], as:RecordingsPage.self)
            for item in page.items {
                guard ids.insert(item.id).inserted else { throw TransportError.invalid("设备返回重复的录像标识") }
                items.append(item)
            }
            guard let next = page.nextCursor else { return items }
            guard next > cursor, !page.items.isEmpty else { throw TransportError.invalid("设备录像分页游标无效") }
            cursor = next
        }
    }
    /// Independent file lane leaves control stop/status responsive during downloads.
    /// SHA-256 verifies the unchanged compressed file; IndexedArchive verifies its decoded contents.
    public func download(_ recording: DeviceRecording, to destination: URL,
                         cancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws {
        fileLock.lock(); defer { fileLock.unlock() }
        let files = try recordingLane()
        let partial=destination.appendingPathExtension("partial")
        guard !FileManager.default.fileExists(atPath:destination.path),!FileManager.default.fileExists(atPath:partial.path),
              recording.size>160 else { throw TransportError.io("下载目标已存在或设备文件无效") }
        let fd = Darwin.open(partial.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw TransportError.io("无法创建新的下载临时文件") }
        let output = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? output.close() }
        var removeOnCancel = true
        defer { if removeOnCancel && cancelled() { try? FileManager.default.removeItem(at:partial) } }
        var offset:UInt64=0, hasher=SHA256()
        while offset<recording.size {
            if cancelled() { throw CancellationError() }
            let length=min(UInt64(capabilities.maxChunkBytes),recording.size-offset)
            let json:[String:Any]=["session":capabilities.session,"fileID":recording.id,"offset":offset,"length":length]
            let bytes=try files.request(operation:21,payload:JSONSerialization.data(withJSONObject:json,options:.sortedKeys))
            guard bytes.count==length else { throw TransportError.invalid("USB 文件分块长度不符") }
            let free=(try FileManager.default.attributesOfFileSystem(forPath:destination.deletingLastPathComponent().path)[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
            guard free>length else { throw TransportError.io("下载磁盘空间不足，保留 .partial") }
            try output.write(contentsOf:bytes);hasher.update(data:bytes);offset+=length;progress(0.9*Double(offset)/Double(recording.size))
        }
        try output.synchronize();try output.close()
        let digest=hasher.finalize().map { String(format:"%02x",$0) }.joined()
        var expected = recording.sha256
        if expected.isEmpty && capabilities.operations.contains("recordings.digest") {
            struct DigestReply: Decodable { let sha256: String }
            let reply = try files.json(22, ["session":capabilities.session, "fileID":recording.id], as:DigestReply.self)
            expected = reply.sha256
        }
        guard digest==expected.lowercased() else { throw TransportError.invalid("下载文件 SHA-256 不匹配") }
        let verified = try IndexedArchive(url:partial,cancelled:cancelled,progress:{ progress(0.9 + $0 * 0.1) })
        guard verified.sha256==digest else { throw TransportError.invalid("下载文件写盘后摘要不匹配") }
        if cancelled() { throw CancellationError() }
        guard link(partial.path,destination.path)==0 else { throw TransportError.io("无法发布下载文件") }
        removeOnCancel = false
        try FileManager.default.removeItem(at:partial)
    }
}

public struct SensorExposure: Codable, Equatable {
    public let minimum:Int, maximum:Int, step:Int, defaultValue:Int, value:Int
    public let unit:String
    public func validate(_ requested:Int) throws {
        guard step>0, minimum<=maximum, requested>=minimum, requested<=maximum,
              (requested-minimum)%step==0 else { throw TransportError.invalid("曝光不符合设备范围或步长") }
    }
}
public struct USBDeviceStatus: Codable {
    public let session:String, state:String, captureID:String
    public let width:Int, height:Int, bits:Int
    public let fpsNumerator:UInt64, fpsDenominator:UInt64
    public let frames:UInt64, payloadBytes:UInt64
    public let exposure:SensorExposure
    public var fps:Double { Double(fpsNumerator)/Double(fpsDenominator) }
    public func validated() throws -> Self {
        guard width>0,height>0,[8,10,12,16].contains(bits),fpsDenominator>0,fps.isFinite,fps>0,
              ["idle","armed","capturing","draining"].contains(state) else { throw TransportError.invalid("设备状态无效") }
        try exposure.validate(exposure.value)
        guard exposure.unit=="sensorLines" else { throw TransportError.invalid("未知曝光单位") }
        return self
    }
}
extension USBDeviceManager {
    public func status() throws -> USBDeviceStatus { try JSONDecoder().decode(USBDeviceStatus.self,from:command(2)).validated() }
    public func setExposure(_ value:Int) throws -> USBDeviceStatus {
        let before=try status();try before.exposure.validate(value)
        return try JSONDecoder().decode(USBDeviceStatus.self,from:command(3,parameters:["exposure":value])).validated()
    }
    public func arm(captureID:UUID,frames:Int=0) throws -> USBDeviceStatus {
        guard capabilities.operations.contains("capture.arm"),frames>=0 else { throw TransportError.invalid("设备不支持采集或帧数无效") }
        return try JSONDecoder().decode(USBDeviceStatus.self,from:command(10,parameters:["captureID":captureID.uuidString,"frames":frames])).validated()
    }
    public func stop(captureID:UUID) throws -> USBDeviceStatus {
        try JSONDecoder().decode(USBDeviceStatus.self,from:command(11,parameters:["captureID":captureID.uuidString])).validated()
    }
}

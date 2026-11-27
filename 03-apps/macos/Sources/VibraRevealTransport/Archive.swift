import Foundation
import Darwin
import zlib
import CVRRawCodec
import VibraRevealBackend

extension FrameHeader {
    /// Canonical VRI1 serialization. Archive flags never inherit live transport flags.
    func encoded(kind: UInt64, payloadBytes: Int = 0, codec: UInt64 = 0,
                 sequence: UInt64 = 0, time: UInt64 = 0, checksum: UInt64 = 0) -> Data {
        var data = Data(repeating: 0, count: Self.size)
        data.replaceSubrange(0..<4, with: Data("VRI1".utf8))
        func put(_ offset: Int, _ value: UInt64, _ size: Int = 4) {
            for i in 0..<size { data[offset+i] = UInt8(truncatingIfNeeded: value >> (8*i)) }
        }
        put(4, 1, 2); put(6, kind, 2); put(8, (flags & 2) | 8)
        put(12, UInt64(payloadBytes)); put(16, UInt64(width)); put(20, UInt64(height))
        put(24, UInt64(stride)); put(28, UInt64(bits)); put(32, sequence, 8); put(40, time, 8)
        put(48, fpsNumerator); put(52, fpsDenominator); put(64, checksum)
        put(68, UInt64(sourceWidth)); put(72, UInt64(sourceHeight)); put(76, codec)
        return data
    }
}

public struct ArchiveStatistics: Codable {
    public var frames: UInt64 = 0
    public var rawPayloadBytes: UInt64 = 0
    public var storedPayloadBytes: UInt64 = 0
    public var fileBytes: UInt64 = 80
    public var codec0Frames: UInt64 = 0
    public var codec1Frames: UInt64 = 0
    public var payloadSavings: Double { rawPayloadBytes == 0 ? 0 : 1 - Double(storedPayloadBytes) / Double(rawPayloadBytes) }
}

/// Serial lossless encoder. Call on a dedicated I/O queue, never the main actor.
/// Failed/cancelled recordings keep .partial and can never be published as complete.
public final class CompressedArchiveWriter {
    public let destination: URL
    public let partialURL: URL
    public private(set) var statistics = ArchiveStatistics()
    private(set) var remainingDiskBytes: UInt64?
    private let info: FrameHeader
    private var handle: FileHandle?
    private var previousSequence: UInt64?, previousTime: UInt64?
    private var failed = false
    private let availableBytes: () throws -> UInt64
    public init(to url: URL, info: FrameHeader,
                availableBytes: (() throws -> UInt64)? = nil) throws {
        self.destination = url; partialURL = url.appendingPathExtension("partial"); self.info = info
        self.availableBytes = availableBytes ?? {
            let attrs = try FileManager.default.attributesOfFileSystem(forPath: url.deletingLastPathComponent().path)
            return (attrs[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
        }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw TransportError.io("目标文件已存在") }
        let fd = Darwin.open(partialURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw TransportError.io("无法创建新的 .partial 录像") }
        let opened = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        handle = opened
        do { try opened.write(contentsOf: info.encoded(kind: 1)) }
        catch { try? opened.close(); handle = nil; throw error }
    }
    deinit { try? handle?.close() }

    public func append(_ frame: InputFrame) throws {
        guard !failed, let handle else { throw TransportError.invalid("录像已关闭或失败") }
        do {
            let bits: Int
            switch frame.format { case .gray8: bits = 8; case .gray16LE(let value): bits = value }
            guard frame.width == info.width, frame.height == info.height, frame.bytesPerRow == info.stride,
                  bits == info.bits, frame.data.count == info.stride * info.height,
                  let time = frame.captureTimestampNS else {
                throw TransportError.invalid("无损归档需要固定完整帧及精确纳秒采集时间戳")
            }
            if let sequence = previousSequence, let timestamp = previousTime {
                guard sequence < UInt64.max, frame.sequence == sequence + 1, time > timestamp else {
                    throw TransportError.invalid("录像存在采集序号缺口或非递增时间")
                }
            }
            let freeBytes = try availableBytes()
            guard freeBytes >= UInt64(frame.data.count + 160) else {
                throw TransportError.io("磁盘空间不足：已停止录像，保留 .partial")
            }
            let size = frame.data.count
            var scratch = Data(count: size), encoded = Data(count: size)
            let length = frame.data.withUnsafeBytes { input in
                scratch.withUnsafeMutableBytes { temporary in
                    encoded.withUnsafeMutableBytes { output in
                        vr_raw_encode(input.baseAddress, size, UInt32(bits), temporary.baseAddress, output.baseAddress)
                    }
                }
            }
            guard length >= 0 else { throw TransportError.invalid("Bitshuffle/LZ4 编码失败") }
            let compressed = length > 0
            remainingDiskBytes = freeBytes - UInt64((compressed ? Int(length) : size) + 80)
            if compressed { encoded.count=Int(length) }
            let payload = compressed ? encoded : frame.data
            let checksum = frame.data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(size)) }
            try handle.write(contentsOf: info.encoded(kind: 2, payloadBytes: payload.count, codec: compressed ? 1 : 0,
                                                      sequence: frame.sequence, time: time, checksum: UInt64(checksum)))
            try handle.write(contentsOf: payload)
            statistics.frames += 1; statistics.rawPayloadBytes += UInt64(size)
            statistics.storedPayloadBytes += UInt64(payload.count); statistics.fileBytes += UInt64(80 + payload.count)
            if compressed { statistics.codec1Frames += 1 } else { statistics.codec0Frames += 1 }
            previousSequence = frame.sequence; previousTime = time
        } catch { failed = true; throw error }
    }

    /// END is written only after the source has passed its END/CRC checks.
    /// Re-reads every encoded frame before atomic no-overwrite publication.
    public func finish(cancelled: () -> Bool = { false }) throws {
        guard !failed, let handle else { throw TransportError.invalid("不能发布失败的录像") }
        do {
            guard !cancelled() else { throw CancellationError() }
            try handle.write(contentsOf: info.encoded(kind: 3, sequence: statistics.frames, time: statistics.rawPayloadBytes))
            try handle.synchronize(); try handle.close(); self.handle = nil
            let reader = try FrameReader(archiveURL: partialURL)
            while true {
                guard !cancelled() else { throw CancellationError() }
                if try reader.readNext() == nil { break }
            }
            guard Darwin.link(partialURL.path, destination.path) == 0 else { throw TransportError.io("无法发布录像（目标已存在或文件系统错误）") }
            try FileManager.default.removeItem(at: partialURL)
            statistics.fileBytes += 80
        } catch { failed = true; throw error }
    }
    public func cancel() { failed = true; try? handle?.close(); handle = nil }
}

/// Immutable sparse index constructed by FULL decode/CRC/END verification.
/// Random reads re-check CRC; retain sparse byte offsets and exact per-frame timestamps.
public final class IndexedArchive {
    public let url: URL
    public let info: FrameHeader
    public let count: Int
    public let statistics: ArchiveStatistics
    public let firstTimestampNS: UInt64
    public let lastTimestampNS: UInt64
    public let sha256: String
    public let timing: ArchiveTimingIndex
    public let samplingQuality:SamplingQuality
    private let offsets: [UInt64]
    private let fileSize: UInt64
    private let modified: Date?

    public init(url: URL, cancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws {
        self.url = url
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        fileSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        modified = attributes[.modificationDate] as? Date
        let reader = try FrameReader(archiveURL: url, hashArchive:true)
        info = reader.info
        var timeline = ArchiveTimingIndex(fps: info.fps)
        var positions: [UInt64] = [], stats = ArchiveStatistics(), first: UInt64 = 0, last: UInt64 = 0
        var position = UInt64(FrameHeader.size)
        while true {
            guard !cancelled() else { throw CancellationError() }
            guard let frame = try reader.readNext(), let header = reader.previous else { break }
            guard frame.width==info.width,frame.height==info.height,frame.bytesPerRow==info.stride else {
                throw TransportError.invalid("旧录像包含动态尺寸变化；请按固定尺寸片段拆分后导入")
            }
            if stats.frames % 256 == 0 { positions.append(position) }
            if stats.frames == 0 { first = header.timestampNS }
            timeline.append(time:header.timestampNS,sequence:header.sequence)
            last = header.timestampNS
            stats.frames += 1; stats.rawPayloadBytes += UInt64(frame.data.count)
            stats.storedPayloadBytes += UInt64(header.payloadBytes)
            if header.codec == 1 { stats.codec1Frames += 1 } else { stats.codec0Frames += 1 }
            position += UInt64(FrameHeader.size + header.payloadBytes)
            if stats.frames % 64 == 0 { progress(Double(position) / Double(max(1, fileSize))) }
        }
        guard stats.frames > 0, stats.frames <= UInt64(Int.max) else { throw TransportError.invalid("录像没有可回放帧") }
        stats.fileBytes = fileSize; statistics = stats; count = Int(stats.frames)
        timing = timeline
        samplingQuality = timeline.quality(in:0...(count-1))
        offsets = positions; firstTimestampNS = first; lastTimestampNS = last
        // Source identity binds persisted analysis to bytes, not only path/mtime.
        guard let digest = reader.archiveSHA256 else { throw TransportError.invalid("素材完整性校验未结束") }
        sha256 = digest
        let after=try FileManager.default.attributesOfItem(atPath:url.path)
        guard (after[.size] as? NSNumber)?.uint64Value==fileSize, after[.modificationDate] as? Date==modified else {
            throw TransportError.invalid("素材在校验过程中改变，请重新导入")
        }
        progress(1)
    }
    public func frame(at index: Int) throws -> InputFrame {
        guard index >= 0, index < count else { throw TransportError.invalid("帧索引越界") }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attributes[.size] as? NSNumber)?.uint64Value == fileSize,
              attributes[.modificationDate] as? Date == modified else {
            throw TransportError.invalid("素材已被修改，请重新导入并完整校验")
        }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        try handle.seek(toOffset: offsets[index / 256])
        for _ in (index / 256 * 256)..<index {
            let h = try FrameHeader(data: handle.read(upToCount: 80) ?? Data())
            try handle.seek(toOffset: handle.offset() + UInt64(h.payloadBytes))
        }
        let h = try FrameHeader(data: handle.read(upToCount: 80) ?? Data())
        guard h.kind == 2, let encoded = try handle.read(upToCount: h.payloadBytes), encoded.count == h.payloadBytes else {
            throw TransportError.invalid("回放帧不完整")
        }
        var data = encoded
        if h.codec == 1 {
            data = Data(count: h.stride * h.height)
            var scratch = Data(count: data.count)
            let size = data.count
            let result = encoded.withUnsafeBytes { input in scratch.withUnsafeMutableBytes { tmp in data.withUnsafeMutableBytes { out in
                vr_raw_decode(input.baseAddress, encoded.count, size, UInt32(h.bits), tmp.baseAddress, out.baseAddress)
            } } }
            guard result == 0 else { throw TransportError.invalid("回放帧解压失败") }
        }
        let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)) }
        guard UInt64(crc) == h.checksum else { throw TransportError.invalid("回放帧 CRC 错误") }
        return InputFrame(data: data, width: h.width, height: h.height, bytesPerRow: h.stride,
                          format: h.bits == 8 ? .gray8 : .gray16LE(validBits: h.bits), sequence: h.sequence,
                          timestamp: Double(h.timestampNS)/1e9, captureTimestampNS: h.timestampNS)
    }
}

/// Compression/disk work is isolated from USB reception. Overflow is an explicit
/// recording failure; preview replacement counters never mask a recording gap.
public final class BoundedArchiveRecorder {
    private let condition = NSCondition()
    private let writer: CompressedArchiveWriter
    private let queue = DispatchQueue(label: "VibraReveal.lossless-recording", qos: .userInitiated)
    private var pending: [InputFrame] = []
    private var queuedBytes = 0
    private var writtenBytes: UInt64 = 0
    private var remainingDiskBytes: UInt64?
    public var storageProgress: (fileBytes: UInt64, freeBytes: UInt64?) {
        condition.lock()
        defer { condition.unlock() }
        return (writtenBytes, remainingDiskBytes)
    }
    private var accepting = true, done = false
    private var failure: Error?
    private let memoryBudget: Int
    public init(to url: URL, info: FrameHeader, memoryBudget: Int = 256 * 1024 * 1024) throws {
        guard memoryBudget >= info.stride * info.height * 4 else {
            throw TransportError.invalid("录像内存预算不足（至少需要四个完整帧）")
        }
        self.memoryBudget = memoryBudget - info.stride * info.height * 3
        writer = try CompressedArchiveWriter(to: url, info: info)
        queue.async { [self] in run() }
    }
    public var queueBytes: Int { condition.lock(); defer { condition.unlock() }; return queuedBytes }
    public func append(_ frame: InputFrame) throws {
        condition.lock(); defer { condition.unlock() }
        if let failure { throw failure }
        guard accepting else { throw TransportError.invalid("录像队列已关闭") }
        guard frame.data.count <= memoryBudget - queuedBytes else {
            let error = TransportError.io("压缩写盘队列已满：停止录像，保留 .partial；没有静默丢帧")
            failure = error; accepting = false; condition.broadcast(); throw error
        }
        pending.append(frame); queuedBytes += frame.data.count; condition.signal()
    }
    private func run() {
        while true {
            condition.lock()
            while pending.isEmpty && accepting { condition.wait() }
            if pending.isEmpty {
                done = true; condition.broadcast(); condition.unlock(); return
            }
            let frame = pending.removeFirst(); queuedBytes -= frame.data.count
            condition.unlock()
            do {
                try writer.append(frame)
                condition.lock()
                writtenBytes = writer.statistics.fileBytes
                remainingDiskBytes = writer.remainingDiskBytes
                condition.unlock()
            }
            catch {
                condition.lock(); failure = error; accepting = false; pending.removeAll(); queuedBytes = 0
                done = true; condition.broadcast(); condition.unlock(); writer.cancel(); return
            }
        }
    }
    public func finish(cancelled: () -> Bool = { false }) throws -> ArchiveStatistics {
        condition.lock(); accepting = false; condition.broadcast()
        while !done { condition.wait() }
        let error = failure; condition.unlock()
        if let error { writer.cancel(); throw error }
        try writer.finish(cancelled: cancelled)
        return writer.statistics
    }
    public func cancel() {
        condition.lock(); accepting = false; failure = CancellationError(); pending.removeAll(); queuedBytes = 0
        condition.broadcast(); while !done { condition.wait() }; condition.unlock(); writer.cancel()
    }
}

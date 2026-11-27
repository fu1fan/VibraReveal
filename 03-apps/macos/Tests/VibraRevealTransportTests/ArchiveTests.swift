import XCTest
import Foundation
import VibraRevealBackend
@testable import VibraRevealTransport

final class ArchiveTests: XCTestCase {
    func info(bits: Int, stride: Int = 136) throws -> FrameHeader {
        var data = Data(repeating: 0, count: 80)
        data.replaceSubrange(0..<4, with: Data("VRI1".utf8))
        func put(_ offset: Int, _ value: Int, _ bytes: Int = 4) {
            for i in 0..<bytes { data[offset+i] = UInt8(truncatingIfNeeded: value >> (i*8)) }
        }
        put(4,1,2); put(6,1,2); put(8,5); put(16,63); put(20,64); put(24,stride); put(28,bits)
        put(48,120); put(52,1); put(68,63); put(72,64)
        return try FrameHeader(data: data)
    }
    func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }; return url
    }
    func frame(_ index: Int, bits: Int, stride: Int = 136, noise: Bool = false) -> InputFrame {
        var seed: UInt32 = UInt32(index+1)
        let data = Data((0..<(stride*64)).map { i -> UInt8 in
            if noise { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return UInt8(truncatingIfNeeded: seed) }
            return UInt8((i / 2 + index) % 9 + (i % 2 == 0 ? 0 : 224))
        })
        let ns = UInt64(9_007_199_254_740_993) + UInt64(index) * 8_333_333
        return InputFrame(data: data, width: 63, height: 64, bytesPerRow: stride,
                          format: bits == 8 ? .gray8 : .gray16LE(validBits: bits), sequence: UInt64(71+index),
                          timestamp: Double(ns)/1e9, captureTimestampNS: ns)
    }
    func testMixedCodecsAllBitsExactNanosecondsAndSparseRandomAccess() throws {
        let dir = try directory()
        for bits in [8,10,12,16] {
            let url = dir.appendingPathComponent("raw\(bits).vri")
            let writer = try CompressedArchiveWriter(to: url, info: info(bits: bits))
            for i in 0..<260 { try writer.append(frame(i, bits: bits, noise: i % 3 == 0)) }
            try writer.finish()
            let archive = try IndexedArchive(url: url)
            XCTAssertEqual(archive.count,260); XCTAssertEqual(archive.info.flags,8)
            XCTAssertGreaterThan(archive.statistics.codec0Frames,0); XCTAssertGreaterThan(archive.statistics.codec1Frames,0)
            for i in [259,0,256,128,255,1] {
                let expected = frame(i, bits: bits, noise: i % 3 == 0), actual = try archive.frame(at:i)
                XCTAssertEqual(actual.data,expected.data); XCTAssertEqual(actual.captureTimestampNS,expected.captureTimestampNS)
                XCTAssertEqual(actual.sequence,expected.sequence)
            }
            XCTAssertThrowsError(try archive.frame(at:260))
        }
    }
    func testCancellationDiskFailureGapAndNoOverwriteKeepPartial() throws {
        let dir = try directory(), metadata = try info(bits:10)
        let diskURL = dir.appendingPathComponent("disk.vri")
        let disk = try CompressedArchiveWriter(to:diskURL,info:metadata,availableBytes:{0})
        XCTAssertThrowsError(try disk.append(frame(0,bits:10))); XCTAssertThrowsError(try disk.finish())
        XCTAssertFalse(FileManager.default.fileExists(atPath:diskURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:disk.partialURL.path))
        let gap = try CompressedArchiveWriter(to:dir.appendingPathComponent("gap.vri"),info:metadata)
        try gap.append(frame(0,bits:10)); XCTAssertThrowsError(try gap.append(frame(2,bits:10)))
        XCTAssertThrowsError(try gap.finish())
        let cancelled = try CompressedArchiveWriter(to:dir.appendingPathComponent("cancel.vri"),info:metadata)
        try cancelled.append(frame(0,bits:10)); XCTAssertThrowsError(try cancelled.finish(cancelled:{true}))
        let target = dir.appendingPathComponent("exists.vri")
        try Data([42]).write(to:target)
        XCTAssertThrowsError(try CompressedArchiveWriter(to:target,info:metadata))
        XCTAssertEqual(try Data(contentsOf:target),Data([42]))
    }
    func testIndexRejectsCorruptionOutsideSelectedFrameAndTruncation() throws {
        let dir = try directory(), url = dir.appendingPathComponent("good.vri")
        let writer = try CompressedArchiveWriter(to:url,info:info(bits:8))
        for i in 0..<4 { try writer.append(frame(i,bits:8)) }; try writer.finish()
        let good = try Data(contentsOf:url)
        let index = try IndexedArchive(url:url)
        var corrupt = good; corrupt[160] ^= 0xff
        try corrupt.write(to:url)
        XCTAssertThrowsError(try index.frame(at:3)); XCTAssertThrowsError(try IndexedArchive(url:url))
        for bytes in [Data(good.dropLast(1)),good+Data([0])] {
            try bytes.write(to:url); XCTAssertThrowsError(try IndexedArchive(url:url))
        }
        try good.write(to:url); XCTAssertThrowsError(try IndexedArchive(url:url,cancelled:{true}))
    }
    func testBoundedRecorderRoundTrip() throws {
        let url = try directory().appendingPathComponent("queue.vri")
        let recorder = try BoundedArchiveRecorder(to:url,info:info(bits:12),memoryBudget:1<<20)
        for i in 0..<12 { try recorder.append(frame(i,bits:12)) }
        XCTAssertEqual(try recorder.finish().frames,12)
        XCTAssertEqual(try IndexedArchive(url:url).frame(at:11).data,frame(11,bits:12).data)
    }
    func testReaderRecordRecompressesRawAndPublishesOnlyAfterEnd() throws {
        let root=try directory(),source=root.appendingPathComponent("legacy.vri"),destination=root.appendingPathComponent("compressed.vri")
        let helpers=TransportTests(),pixels=Data([1,2,3,255,4,5,6,254])
        let bytes=helpers.header(kind:1,flags:5)+helpers.header(kind:2,sequence:71,time:123456789,data:pixels,flags:5)+pixels+helpers.header(kind:3,sequence:1,time:8,flags:5)
        try bytes.write(to:source)
        try FrameReader(archiveURL:source).record(to:destination)
        let archive=try IndexedArchive(url:destination)
        XCTAssertEqual(archive.info.flags,8);XCTAssertEqual(try archive.frame(at:0).data,pixels)
        XCTAssertFalse(FileManager.default.fileExists(atPath:destination.appendingPathExtension("partial").path))
        let bad=root.appendingPathComponent("missing-end.vri");try Data(bytes.dropLast(80)).write(to:bad)
        let output=root.appendingPathComponent("must-not-publish.vri")
        XCTAssertThrowsError(try FrameReader(archiveURL:bad).record(to:output))
        XCTAssertFalse(FileManager.default.fileExists(atPath:output.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:output.appendingPathExtension("partial").path))
    }

}

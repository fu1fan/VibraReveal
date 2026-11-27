import Foundation
import CryptoKit
import VibraRevealTransport

/// Stored alongside an archive and copied into its project for portable reports.
public struct AssetProvenance: Codable, Equatable {
    public var kind = "unknown"
    public var timing: String?
    public var source: String?
    public var sourceSHA256: String?
    public var sensorRAW: Bool?
    public var frames: UInt64?
    public var experimentName: String?
    public var conditionNote: String?
    public var exposureLines: Int?
    public var recordRequestedAt: Date?

    public init() {}

    public func formatLabel(bits: Int) -> String {
        switch kind {
        case "derived-video-grayscale8": return "视频派生灰度 \(bits) 位"
        case "usb-sensor-raw": return "USB 传感器 RAW\(bits)"
        default: return "VRI \(bits) 位 · 来源未记录"
        }
    }

    public static func read(from archive: URL) -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: archive.appendingPathExtension("json")),
              let value = try? decoder.decode(Self.self, from: data) else { return Self() }
        return value
    }

    /// Publish a closed metadata file without replacing an unrelated existing sidecar.
    func write(to archive: URL) throws {
        let destination = archive.appendingPathExtension("json")
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID()).json.partial")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: stage, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: stage) }
        try FileManager.default.linkItem(at: stage, to: destination)
    }

    /// Keep the archive and its metadata together if publishing the archive fails.
    public func publishArchive(to archive: URL, finish: () throws -> Void) throws {
        // An unlabelled conversion must not pick up stray metadata at its new path.
        let sidecar = archive.appendingPathExtension("json")
        if kind == "unknown" {
            guard !FileManager.default.fileExists(atPath: sidecar.path) else {
                throw TransportError.io("目标旁边已有同名来源记录，请选择新文件名")
            }
            try finish()
            return
        }
        try write(to: archive)
        do { try finish() }
        catch {
            try? FileManager.default.removeItem(at: sidecar)
            throw error
        }
    }

    public static func writeCapture(to archive: URL, experimentName: String, conditionNote: String,
                                    exposureLines: Int?, recordRequestedAt: Date? = nil) throws {
        var value = Self()
        value.kind = "usb-sensor-raw"
        value.timing = "V4L2 capture timestamps (ns)"
        value.sensorRAW = true
        value.experimentName = experimentName
        value.conditionNote = conditionNote
        value.exposureLines = exposureLines
        value.recordRequestedAt = recordRequestedAt
        try value.write(to: archive)
    }

    static func digest(of source: URL, token: CancellationToken) throws -> String {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try token.check()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

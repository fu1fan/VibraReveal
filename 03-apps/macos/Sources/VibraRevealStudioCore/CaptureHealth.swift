import Foundation
import VibraRevealTransport

/// Windows cover one second of source time. The boundary sample is reused to count
/// every frame interval exactly once across consecutive windows.
public struct CaptureTiming {
    private var window = SamplingQualityAccumulator()
    private var start: UInt64?
    public private(set) var recent: SamplingQuality?
    public private(set) var outlierCount = 0

    public init() {}

    public mutating func append(time: UInt64, sequence: UInt64, nominalFPS: Double) {
        if start == nil { start = time }
        window.append(time: time, sequence: sequence, nominalFPS: nominalFPS)
        guard let first = start, time >= first, time - first >= 1_000_000_000 else { return }
        let result = window.finish(nominalFPS: nominalFPS)
        recent = result
        outlierCount += result.nominalOutliers
        window = SamplingQualityAccumulator()
        window.append(time: time, sequence: sequence, nominalFPS: nominalFPS)
        start = time
    }
}

public struct CaptureStorageEstimate {
    public let rawBytesPerSecond: Double
    public let worstCaseBytesPerFrame: UInt64

    public init(info: FrameHeader, measuredFPS: Double) {
        worstCaseBytesPerFrame = UInt64(info.stride * info.height + FrameHeader.size)
        rawBytesPerSecond = Double(worstCaseBytesPerFrame) * max(info.fps, measuredFPS)
    }

    public func secondsRemaining(freeBytes: UInt64, queueBytes: Int = 0) -> Double {
        // Include container end, one frame being written, and frames waiting to be written.
        let reserved = UInt64(max(0,queueBytes)) + worstCaseBytesPerFrame + UInt64(FrameHeader.size)
        return rawBytesPerSecond > 0 && freeBytes > reserved ? Double(freeBytes - reserved) / rawBytesPerSecond : 0
    }
}

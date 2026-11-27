import Foundation

/// Quality of recorded V4L2 capture timestamps; this does not certify the physical exposure clock.
public struct SamplingQuality: Codable, Equatable {
    public let nominalFPS:Double, effectiveFPS:Double
    public let minimumInterval:Double, maximumInterval:Double, rmsJitter:Double
    public let nominalOutliers:Int, firstNominalOutlier:Int?
    public let sequenceGaps:UInt64
    public var maximumRelativeJitter:Double { guard effectiveFPS>0 else{return 0};return max(abs(minimumInterval*effectiveFPS-1),abs(maximumInterval*effectiveFPS-1)) }
    public var supportsLinearResampling:Bool { effectiveFPS>0 && sequenceGaps==0 && maximumRelativeJitter<=0.05 }
    public var summary:String { String(format:"标称 %.3f / 时间戳 %.3f fps · 间隔 %.3f–%.3f ms · 抖动上界 %.2f%%",nominalFPS,effectiveFPS,minimumInterval*1000,maximumInterval*1000,maximumRelativeJitter*100) }
}
public struct SamplingQualityAccumulator {
    public init() {}
    private var previousTime: UInt64?, previousSequence: UInt64?

    public mutating func append(time: UInt64, sequence: UInt64, nominalFPS: Double) {
        if let previousTime, let previousSequence, time > previousTime, sequence > previousSequence {
            append(interval:Double(time-previousTime)/1e9, gap:sequence-previousSequence-1,
                   endFrame:count+1, nominalFPS:nominalFPS)
        }
        previousTime=time; previousSequence=sequence
    }

    var count = 0, sum = 0.0, sumSquares = 0.0
    var minimum = Double.infinity, maximum = 0.0, outliers = 0, first: Int?, gaps: UInt64 = 0

    mutating func append(interval: Double, gap: UInt64, endFrame: Int, nominalFPS: Double) {
        count += 1; sum += interval; sumSquares += interval * interval
        minimum = min(minimum, interval); maximum = max(maximum, interval); gaps += gap
        if abs(interval * nominalFPS - 1) > 0.01 {
            outliers += 1
            if first == nil { first = endFrame }
        }
    }

    mutating func merge(_ other: Self) {
        count += other.count; sum += other.sum; sumSquares += other.sumSquares
        minimum = min(minimum, other.minimum); maximum = max(maximum, other.maximum)
        outliers += other.outliers; gaps += other.gaps
        if first == nil { first = other.first }
    }

    public func finish(nominalFPS:Double)->SamplingQuality {
        let mean=count>0 ? sum/Double(count):0
        return SamplingQuality(nominalFPS:nominalFPS,effectiveFPS:mean>0 ? 1/mean:0,minimumInterval:count>0 ? minimum:0,maximumInterval:maximum,rmsJitter:count>0 ? sqrt(max(0,sumSquares/Double(count)-mean*mean)):0,nominalOutliers:outliers,firstNominalOutlier:first,sequenceGaps:gaps)
    }
}

/// Keeps the recorded clock at nanosecond precision. Block summaries avoid a
/// per-frame scan each time the operator drags an interval boundary.
public struct ArchiveTimingIndex {
    private static let blockSize = 256
    private let fps: Double
    private var previousSequence: UInt64?
    private var gaps: [Int:UInt64] = [:]
    private var blocks: [SamplingQualityAccumulator] = []
    public private(set) var timestampsNS: [UInt64] = []
    public private(set) var discontinuities: [Int] = []
    init(fps: Double) { self.fps = fps }

    mutating func append(time: UInt64, sequence: UInt64) {
        let index = timestampsNS.count
        if index % Self.blockSize == 0 { blocks.append(SamplingQualityAccumulator()) }
        if let previousTime = timestampsNS.last, let previousSequence {
            let gap = sequence - previousSequence - 1
            let interval = Double(time - previousTime) / 1e9
            if gap > 0 { gaps[index] = gap }
            if gap > 0 || abs(interval * fps - 1) > 0.01 { discontinuities.append(index) }
            blocks[index / Self.blockSize].append(interval:interval,gap:gap,endFrame:index,nominalFPS:fps)
        }
        timestampsNS.append(time)
        previousSequence = sequence
    }

    public func quality(in range: ClosedRange<Int>) -> SamplingQuality {
        var result = SamplingQualityAccumulator()
        guard range.lowerBound >= 0, range.upperBound < timestampsNS.count else { return result.finish(nominalFPS:fps) }
        var index = range.lowerBound + 1
        while index <= range.upperBound {
            if index % Self.blockSize == 0, range.upperBound - index >= Self.blockSize - 1 {
                result.merge(blocks[index / Self.blockSize]); index += Self.blockSize
            } else {
                let interval = Double(timestampsNS[index] - timestampsNS[index-1]) / 1e9
                result.append(interval:interval,gap:gaps[index] ?? 0,endFrame:index,nominalFPS:fps)
                index += 1
            }
        }
        return result.finish(nominalFPS:fps)
    }

    /// At most one indicator per display column, including dense runs of jitter.
    public func markerColumns(width: Int) -> [Int] {
        guard width > 0, timestampsNS.count > 1 else { return [] }
        var columns: [Int] = []
        let last = Double(timestampsNS.count - 1)
        var i = 0
        while i < discontinuities.count {
            let column = Int(Double(discontinuities[i]) * Double(width) / last)
            columns.append(column)
            var lo = i + 1, hi = discontinuities.count
            while lo < hi {
                let mid = lo + (hi-lo)/2
                if Int(Double(discontinuities[mid]) * Double(width) / last) <= column { lo = mid+1 } else { hi = mid }
            }
            i = lo
        }
        return columns
    }

    /// An anomaly at k separates frames k-1 and k. Both frames are still usable.
    public func uniformSegment(containing frame: Int) -> ClosedRange<Int>? {
        guard timestampsNS.indices.contains(frame) else { return nil }
        var low = 0, high = discontinuities.count
        while low < high {
            let mid = low + (high-low)/2
            if discontinuities[mid] <= frame { low = mid+1 } else { high = mid }
        }
        let start = low > 0 ? discontinuities[low-1] : 0
        let end = low < discontinuities.count ? discontinuities[low]-1 : timestampsNS.count-1
        return start...end
    }
}

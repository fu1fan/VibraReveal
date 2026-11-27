import Foundation

/// A named source-pixel location. Values are local pyramid phase in radians,
/// before display amplification, and must never be labelled displacement.
public struct MeasurementPoint: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var x: Int
    public var y: Int
    public var level: Int
    public init(id: UUID = UUID(), name: String, x: Int, y: Int, level: Int = 0) {
        self.id = id; self.name = name; self.x = x; self.y = y; self.level = level
    }
}
public struct PhaseMeasurement: Codable, Identifiable {
    public var id: UUID { point.id }
    public let point: MeasurementPoint
    public let sampleRate: Double
    public let unit: String
    public let input: [Double]
    public let filtered: [Double]
    public let spectrum: SpectrumResult
    public let filteredSpectrum: SpectrumResult
}
public struct RelativePhase: Codable {
    public let frequencyHz: Double
    public let radians: Double
    public let referenceAmplitude: Double
    public let responseAmplitude: Double
}
public enum PhaseComparison {
    /// Finite-clip Hann cross-phase. No coherence or physical displacement claim.
    public static func compare(reference: [Double], response: [Double], fps: Double, frequencyHz: Double) throws -> RelativePhase {
        guard reference.count == response.count, reference.count >= 4, fps.isFinite, frequencyHz.isFinite,
              fps > 0, frequencyHz > 0, frequencyHz < fps / 2,
              reference.allSatisfy(\.isFinite), response.allSatisfy(\.isFinite) else {
            throw BackendError.invalid("相位比较需要同长度、均匀采样的有限信号与有效频率")
        }
        func component(_ signal: [Double]) -> (Double, Double, Double) {
            let mean = signal.reduce(0,+)/Double(signal.count)
            var real = 0.0, imaginary = 0.0, gain = 0.0
            for i in signal.indices {
                let w = 0.5 - 0.5*cos(2 * .pi * Double(i)/Double(signal.count))
                let theta = 2 * .pi * frequencyHz * Double(i) / fps
                real += (signal[i]-mean)*w*cos(theta); imaginary -= (signal[i]-mean)*w*sin(theta); gain += w
            }
            return (real,imaginary,2*hypot(real,imaginary)/gain)
        }
        let a = component(reference), b = component(response)
        guard a.2 > 1e-9, b.2 > 1e-9 else { throw BackendError.invalid("目标频率幅值不足，不能可靠报告相对相位") }
        return RelativePhase(frequencyHz:frequencyHz,radians:atan2(b.1*a.0-b.0*a.1,b.0*a.0+b.1*a.1),
                             referenceAmplitude:a.2,responseAmplitude:b.2)
    }
}

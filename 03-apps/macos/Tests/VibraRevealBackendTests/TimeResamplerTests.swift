import XCTest
import Foundation
@testable import VibraRevealBackend

final class TimeResamplerTests:XCTestCase {
    private let fps=120.62196632734103,frequency=8.0,amplitude=180.0,phase=0.37
    private func source(sequence:UInt64,time:Double,origin:Double)->InputFrame {
        let value=UInt16((512+amplitude*sin(2*Double.pi*frequency*(time-origin)+phase)).rounded()) | 0xA800
        var bytes=Data(repeating:UInt8(truncatingIfNeeded:sequence),count:14)
        for offset in [0,2,4,6] {bytes[offset]=UInt8(truncatingIfNeeded:value);bytes[offset+1]=UInt8(value>>8)}
        return InputFrame(data:bytes,width:4,height:1,bytesPerRow:14,format:.gray16LE(validBits:10),
                          sequence:sequence,timestamp:time,captureTimestampNS:UInt64((time*1e9).rounded()))
    }
    private func intensity(_ frame:InputFrame)->Double {
        Double((UInt16(frame.data[0]) | UInt16(frame.data[1])<<8)&1023)
    }
    /// Fit DC + a sin(wt) + b cos(wt), avoiding finite-window DFT leakage.
    private func fit(_ frames:[InputFrame],origin:Double)->(amplitude:Double,phase:Double) {
        var normal=Array(repeating:Array(repeating:0.0,count:4),count:3)
        for frame in frames {
            let angle=2*Double.pi*frequency*(frame.timestamp-origin),basis=[1.0,sin(angle),cos(angle)],value=intensity(frame)
            for row in 0..<3 {
                for column in 0..<3 {normal[row][column]+=basis[row]*basis[column]}
                normal[row][3]+=basis[row]*value
            }
        }
        for pivot in 0..<3 {
            let scale=normal[pivot][pivot]
            for column in pivot..<4 {normal[pivot][column]/=scale}
            for row in 0..<3 where row != pivot {
                let factor=normal[row][pivot]
                for column in pivot..<4 {normal[row][column]-=factor*normal[pivot][column]}
            }
        }
        return(hypot(normal[1][3],normal[2][3]),atan2(normal[2][3],normal[1][3]))
    }
    func testJitteredRAW10ResamplingPreservesSourceAndKnownSignal() throws {
        let count=600,origin=1234.0,resampler=try UniformTimeResampler(fps:fps)
        let input=(0..<count).map { index in
            let jitter=index==0 || index==count-1 ? 0:0.000060*sin(Double(index)*1.93)
            return source(sequence:UInt64(index+71),time:origin+Double(index)/fps+jitter,origin:origin)
        }
        let bytes=input.map(\.data),timestamps=input.map(\.timestamp),nanoseconds=input.map(\.captureTimestampNS)
        var output:[InputFrame]=[]
        for frame in input {output += try resampler.push(frame)}
        XCTAssertEqual(output.count,count)
        XCTAssertEqual(output.first?.timestamp,origin)
        XCTAssertEqual(try XCTUnwrap(output.last).timestamp,origin+Double(count-1)/fps,accuracy:1e-10)
        for (index,frame) in output.enumerated() {
            XCTAssertEqual(frame.sequence,UInt64(index));XCTAssertNil(frame.captureTimestampNS)
            XCTAssertEqual(frame.timestamp,origin+Double(index)/fps,accuracy:1e-10)
        }
        let fitted=fit(output,origin:origin)
        print(String(format:"RAW10 8Hz resampling: amplitude error %.6f%%, phase error %.8f rad, frames %d",abs(fitted.amplitude-amplitude)/amplitude*100,abs(fitted.phase-phase),output.count))
        XCTAssertLessThan(abs(fitted.amplitude-amplitude)/amplitude,0.007,"Linear interpolation amplitude error exceeds 0.7%")
        XCTAssertLessThan(abs(fitted.phase-phase),0.005,"Linear interpolation phase error exceeds 0.005 rad")
        XCTAssertEqual(input.map(\.data),bytes)
        XCTAssertEqual(input.map(\.timestamp),timestamps)
        XCTAssertEqual(input.map(\.captureTimestampNS),nanoseconds)
        XCTAssertEqual(input[0].data[1]&0xFC,0xA8,"Unused high bits stay in the original RAW")
        XCTAssertEqual(input[0].data.suffix(6),Data(repeating:71,count:6),"Stride padding stays in the original RAW")
    }
    func testDiscontinuitiesRejectAndResetInsteadOfBridgingMissingSamples() throws {
        let origin=100.0
        for (nextSequence,nextTime) in [(UInt64(2),origin+1/fps),(UInt64(1),origin+2/fps),(UInt64(1),origin-1/fps)] {
            let resampler=try UniformTimeResampler(fps:fps)
            _=try resampler.push(source(sequence:0,time:origin,origin:origin))
            XCTAssertThrowsError(try resampler.push(source(sequence:nextSequence,time:nextTime,origin:origin)))
            let restarted=try resampler.push(source(sequence:99,time:origin+10,origin:origin))
            XCTAssertEqual(restarted.count,1);XCTAssertEqual(restarted[0].sequence,0)
            XCTAssertEqual(restarted[0].timestamp,origin+10)
        }
    }
    func testSettlingBoundDependsOnBandAndExceedsPerformanceWarmup() throws {
        let wide=Configuration(fps:120,lowHz:5,highHz:12)
        let narrow=Configuration(fps:120,lowHz:7.9,highHz:8.1)
        try wide.validate();try narrow.validate()
        XCTAssertGreaterThan(wide.settlingFrameCount,4)
        XCTAssertGreaterThan(narrow.settlingFrameCount,wide.settlingFrameCount)
        XCTAssertLessThan(narrow.settlingFrameCount,Int.max)
    }
}

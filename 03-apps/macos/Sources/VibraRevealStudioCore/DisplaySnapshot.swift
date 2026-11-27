import Foundation
import VibraRevealBackend
import VibraRevealTransport

/// One immutable source/result/frame identity, shared by display and PNG export.
public struct DisplaySnapshot {
    public let frameIndex: Int
    public let resultID: UUID?
    public let width: Int, height: Int
    public let original: [Float], amplified: [Float]
    public static func load(archive: IndexedArchive, result: ResultStore?, frameIndex: Int) throws -> DisplaySnapshot {
        let frame = try archive.frame(at: frameIndex)
        var original = [Float](repeating: 0, count: frame.width * frame.height)
        let bytes = [UInt8](frame.data)
        for y in 0..<frame.height { for x in 0..<frame.width {
            switch frame.format {
            case .gray8: original[y*frame.width+x] = Float(bytes[y*frame.bytesPerRow+x])/255
            case .gray16LE(let bits):
                let i = y*frame.bytesPerRow+x*2, mask = UInt16.max >> (16-bits)
                original[y*frame.width+x] = Float((UInt16(bytes[i]) | UInt16(bytes[i+1])<<8) & mask)/Float(mask)
            }
        } }
        var amplified = original
        if let result {
            let (local, overflow) = frameIndex.subtractingReportingOverflow(result.result.settings.startFrame)
            guard !overflow else { throw TransportError.invalid("结果帧区间无效") }
            if local >= 0 && local < result.result.report.frameCount {
                let roi = result.result.report.roi
                guard roi.x >= 0, roi.y >= 0, roi.width > 0, roi.height > 0,
                      roi.x <= frame.width, roi.y <= frame.height,
                      roi.width <= frame.width-roi.x, roi.height <= frame.height-roi.y else {
                    throw TransportError.invalid("结果区域超出源画面，请重新处理")
                }
                let changed = try result.pixels(at: local)
                for y in 0..<roi.height {
                    amplified.replaceSubrange(((roi.y+y)*frame.width+roi.x)..<((roi.y+y)*frame.width+roi.x+roi.width),
                                              with:changed[(y*roi.width)..<((y+1)*roi.width)])
                }
            }
        }
        return DisplaySnapshot(frameIndex:frameIndex,resultID:result?.result.id,width:frame.width,height:frame.height,original:original,amplified:amplified)
    }
}

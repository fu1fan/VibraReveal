import Foundation
import Darwin
import AppKit
import AVFoundation
import CoreVideo
import VibraRevealBackend
import VibraRevealTransport

public enum StudioExporter {
    /// Export is a derived visualization. Original RAW remains a separate archive.
    public static func movie(result: ResultStore, to destination: URL, token: CancellationToken,
                             progress: (Double)->Void = {_ in}, protection: ExportProtection = ExportProtection()) throws {
        try AtomicExport.write(to:destination,protection:protection.adding([result.directory]),cancelled:{token.isCancelled}) { temporary in
            try encodeMovie(result:result,to:temporary,token:token,progress:progress)
        }
    }
    private static func encodeMovie(result: ResultStore, to destination: URL, token: CancellationToken, progress:(Double)->Void) throws {
        let report=result.result.report
        let width=report.roi.width, height=report.roi.height
        guard width%2==0,height%2==0,width>=16,height>=16 else { throw BackendError.invalid("H.264 导出要求 ROI 宽高为至少 16 的偶数；请调整 ROI 或导出 PNG") }
        guard !FileManager.default.fileExists(atPath:destination.path) else { throw TransportError.io("导出目标已存在") }
        let partial=destination.appendingPathExtension("partial")
        guard !FileManager.default.fileExists(atPath:partial.path) else { throw TransportError.io("存在未完成的导出，请选择新文件名") }
        let writer=try AVAssetWriter(outputURL:partial,fileType:.mov)
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[AVVideoExpectedSourceFrameRateKey:report.sampleRate,AVVideoAllowFrameReorderingKey:false]])
        input.expectsMediaDataInRealTime=false
        let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferCGImageCompatibilityKey as String:true,kCVPixelBufferCGBitmapContextCompatibilityKey as String:true])
        guard writer.canAdd(input) else { throw BackendError.unavailable("视频编码器不可用") };writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? BackendError.resource("无法启动视频导出") }
        writer.startSession(atSourceTime:.zero)
        do {
            for index in 0..<report.frameCount {
                try token.check()
                let deadline=ProcessInfo.processInfo.systemUptime+30
                while !input.isReadyForMoreMediaData {
                    try token.check()
                    guard writer.status == .writing,ProcessInfo.processInfo.systemUptime<deadline else { throw writer.error ?? BackendError.resource("视频编码器背压超时") }
                    Thread.sleep(forTimeInterval:0.002)
                }
                guard let pool=adaptor.pixelBufferPool else { throw BackendError.resource("无法分配视频缓冲池") }
                var optional:CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&optional)==kCVReturnSuccess,let buffer=optional else { throw BackendError.resource("视频缓冲内存不足") }
                let pixels=try result.pixels(at:index)
                CVPixelBufferLockBaseAddress(buffer,[])
                let stride=CVPixelBufferGetBytesPerRow(buffer)
                let pointer=CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to:UInt8.self)
                for y in 0..<height { for x in 0..<width {
                    let value=UInt8(max(0,min(255,(pixels[y*width+x]*255).rounded())))
                    let i=y*stride+x*4;pointer[i]=value;pointer[i+1]=value;pointer[i+2]=value;pointer[i+3]=255
                } }
                CVPixelBufferUnlockBaseAddress(buffer,[])
                let time=CMTime(seconds:Double(index)/report.sampleRate,preferredTimescale:1_000_000_000)
                guard adaptor.append(buffer,withPresentationTime:time) else { throw writer.error ?? BackendError.resource("视频帧写入失败") }
                progress(Double(index+1)/Double(report.frameCount))
            }
            writer.endSession(atSourceTime:CMTime(seconds:Double(report.frameCount)/report.sampleRate,preferredTimescale:1_000_000_000))
            input.markAsFinished();let finished=DispatchSemaphore(value:0)
            writer.finishWriting { finished.signal() }
            let finishDeadline=ProcessInfo.processInfo.systemUptime+30
            while finished.wait(timeout:.now()+0.1) == .timedOut {
                try token.check()
                guard ProcessInfo.processInfo.systemUptime<finishDeadline else { throw BackendError.resource("视频收尾超时") }
            }
            guard writer.status == .completed else { throw writer.error ?? BackendError.resource("视频收尾失败") }
            try token.check()
            guard link(partial.path,destination.path)==0 else { throw TransportError.io("无法发布导出视频") }
            try FileManager.default.removeItem(at:partial)
        } catch { writer.cancelWriting();throw error }
    }
    public static func png(pixels: [Float], width:Int, height:Int, to url:URL, protection: ExportProtection = ExportProtection(), cancelled: () -> Bool = { false }) throws {
        try AtomicExport.write(to:url,protection:protection,cancelled:cancelled) { temporary in
            try encodePNG(pixels:pixels,width:width,height:height,to:temporary)
        }
    }
    private static func encodePNG(pixels: [Float], width:Int, height:Int, to url:URL) throws {
        guard pixels.count==width*height,width>0,height>0,pixels.allSatisfy(\.isFinite) else { throw BackendError.invalid("无可导出的图像") }
        guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:1,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceWhite,bytesPerRow:width,bitsPerPixel:8),let bytes=bitmap.bitmapData else { throw BackendError.resource("截图分配失败") }
        for i in pixels.indices { bytes[i]=UInt8(max(0,min(255,(pixels[i]*255).rounded()))) }
        guard let data=bitmap.representation(using:.png,properties:[:]) else { throw BackendError.resource("PNG 编码失败") }
        try data.write(to:url,options:.atomic)
    }
}

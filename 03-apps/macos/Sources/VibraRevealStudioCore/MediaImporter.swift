import Foundation
import AVFoundation
import CoreVideo
import VibraRevealBackend
import VibraRevealTransport

public enum MediaImporter {
    /// Video decoding creates a DERIVED 8-bit grayscale archive, not sensor RAW.
    /// Original video is retained. Presentation timing is retained relative to first PTS.
    public static func video(from source:URL,to destination:URL,token:CancellationToken,
                             progress:(Double)->Void = {_ in}) throws {
        let sidecar = destination.appendingPathExtension("json")
        guard !FileManager.default.fileExists(atPath: sidecar.path) else {
            throw TransportError.io("目标旁边已有同名来源记录，请选择新文件名")
        }
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let asset=AVURLAsset(url:source)
        guard let track=asset.tracks(withMediaType:.video).first else { throw BackendError.invalid("素材没有可解码视频轨道") }
        let rate=Double(track.nominalFrameRate)
        guard rate.isFinite,rate>0,rate<=10000 else { throw BackendError.invalid("视频没有有效采样率") }
        let duration=CMTimeGetSeconds(asset.duration)
        let reader=try AVAssetReader(asset:asset)
        let output=AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData=false
        guard reader.canAdd(output) else { throw BackendError.unavailable("系统无法解码此视频") };reader.add(output)
        guard reader.startReading() else { throw reader.error ?? BackendError.invalid("视频解码启动失败") }
        var writer:CompressedArchiveWriter?, firstTime:CMTime?, index:UInt64=0
        do {
            while let sample=output.copyNextSampleBuffer() {
                try token.check()
                guard let buffer=CMSampleBufferGetImageBuffer(sample) else { throw BackendError.invalid("视频样本没有图像") }
                let width=CVPixelBufferGetWidth(buffer),height=CVPixelBufferGetHeight(buffer)
                let time=CMSampleBufferGetPresentationTimeStamp(sample)
                guard time.isValid,time.isNumeric else { throw BackendError.invalid("视频时间戳无效") }
                if firstTime==nil {
                    firstTime=time
                    var h=Data(repeating:0,count:80);h.replaceSubrange(0..<4,with:Data("VRI1".utf8))
                    func put(_ offset:Int,_ value:Int,_ count:Int=4) { for i in 0..<count { h[offset+i]=UInt8(truncatingIfNeeded:value>>(8*i)) } }
                    put(4,1,2);put(6,1,2);put(8,2);put(16,width);put(20,height);put(24,width);put(28,8)
                    put(48,Int((rate*1000).rounded()));put(52,1000);put(68,width);put(72,height)
                    writer=try CompressedArchiveWriter(to:destination,info:FrameHeader(data:h))
                }
                let relative=CMTimeConvertScale(CMTimeSubtract(time,firstTime!),timescale:1_000_000_000,method:.roundHalfAwayFromZero)
                guard relative.value>=0 else { throw BackendError.invalid("视频显示时间倒退") }
                let timestamp=UInt64(relative.value)
                CVPixelBufferLockBaseAddress(buffer,.readOnly)
                let stride=CVPixelBufferGetBytesPerRow(buffer),base=CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to:UInt8.self)
                var gray=Data(count:width*height)
                for y in 0..<height { for x in 0..<width {
                    let i=y*stride+x*4
                    gray[y*width+x]=UInt8((29*UInt32(base[i])+150*UInt32(base[i+1])+77*UInt32(base[i+2])+128)>>8)
                } }
                CVPixelBufferUnlockBaseAddress(buffer,.readOnly)
                try writer!.append(InputFrame(data:gray,width:width,height:height,bytesPerRow:width,format:.gray8,
                                              sequence:index,timestamp:Double(timestamp)/1e9,captureTimestampNS:timestamp))
                index+=1
                if index%16==0,duration.isFinite,duration>0 { progress(min(1,Double(timestamp)/1e9/duration)) }
            }
            guard reader.status == .completed,index>0,let writer else { throw reader.error ?? BackendError.invalid("视频未完整解码") }
            var metadata = AssetProvenance()
            metadata.kind = "derived-video-grayscale8"
            metadata.sensorRAW = false
            metadata.source = source.path
            metadata.timing = "presentation timestamps relative to first frame"
            metadata.frames = index
            metadata.sourceSHA256 = try AssetProvenance.digest(of: source, token: token)
            let after = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard after.fileSize == attributes.fileSize, after.contentModificationDate == attributes.contentModificationDate else {
                throw TransportError.invalid("视频在导入期间发生变化，请重新选择")
            }
            try token.check()
            try metadata.publishArchive(to: destination) { try writer.finish(cancelled: { token.isCancelled }) }
            progress(1)
        } catch { reader.cancelReading();writer?.cancel();throw error }
    }
}

import Foundation
import VibraRevealBackend

public struct LiveAnalysisSettings:Equatable {
    public var enabled=false,lowHz=6.0,highHz=10.0,gain:Float=20
    public var roi=Region(x:0,y:0,width:128,height:128)
    public init() {}
}
public struct LiveAnalysisSnapshot {
    /// Configuration, overflow, and processing may publish from different threads.
    public fileprivate(set) var revision:UInt64=0
    public var original:[Float]=[],magnified:[Float]=[]
    public var width=0,height=0,processed:UInt64=0,dropped:UInt64=0,resets:UInt64=0
    public var fps=0.0,processingFPS=0.0,latency=0.0,settlingRemaining=0
    public var timestamp=0.0,message="实时放大未启用"
    public var ready=false
    public var suspended=false
    public var appliedSettings=LiveAnalysisSettings()
    public init() {}
}
/// Bounded FIFO, never latest-frame replacement. Overload explicitly suspends analysis;
/// rendering/recording remain independent. Every accepted sample reaches the resampler.
public final class LiveAnalysis {
    private let lock=NSLock(),queue=DispatchQueue(label:"VibraReveal.live-analysis",qos:.userInitiated)
    private var pending:[(InputFrame,Double)]=[],running=false,closed=false
    private var settings=LiveAnalysisSettings(),generation=0,failed=false
    private var snapshot=LiveAnalysisSnapshot()
    private var maxQueued=32,pendingBytes=0
    private let byteBudget=64*1024*1024
    private var activeGeneration = -1,local=LiveAnalysisSettings(),first:InputFrame?,previous:InputFrame?,rateFrames=0
    private var throughputStart=0.0,throughputCount=0
    private var processor:MetalMagnifier?,resampler:UniformTimeResampler?,count=0,settling=0
    private let handler:(LiveAnalysisSnapshot)->Void
    public init(handler:@escaping(LiveAnalysisSnapshot)->Void) {self.handler=handler}
    public func configure(_ value:LiveAnalysisSettings) {
        lock.lock();settings=value;generation+=1;snapshot.dropped+=UInt64(pending.count);pending=[];pendingBytes=0;failed=false
        snapshot.suspended=false;snapshot.original=[];snapshot.magnified=[];snapshot.appliedSettings=value;snapshot.ready=false;snapshot.message=value.enabled ? "估计时间戳采样率…":"实时放大未启用"
        snapshot.revision += 1;let value=snapshot;lock.unlock();handler(value)
    }
    public func submit(_ frame:InputFrame) {
        lock.lock()
        guard !closed,settings.enabled,!failed else {lock.unlock();return}
        guard pending.count<maxQueued,frame.data.count<=byteBudget-pendingBytes else {
            snapshot.dropped+=UInt64(pending.count+1);pending=[];pendingBytes=0;failed=true;snapshot.suspended=true;snapshot.ready=false
            snapshot.message="算法队列超限，实时放大已暂停；请缩小 ROI 后应用。原始监看与录像继续。"
            snapshot.revision += 1;let value=snapshot;lock.unlock();handler(value);return
        }
        pending.append((frame,ProcessInfo.processInfo.systemUptime));pendingBytes+=frame.data.count
        if !running {running=true;queue.async{self.drain()}}
        lock.unlock()
    }
    public func closeAndWait() {lock.lock();closed=true;lock.unlock();queue.sync{}}
    private func drain() {
        while true {
            lock.lock()
            guard !pending.isEmpty else {running=false;lock.unlock();return}
            let entry=pending.removeFirst(),version=generation,current=settings
            let frame=entry.0,receivedAt=entry.1;pendingBytes-=frame.data.count
            lock.unlock()
            if activeGeneration != version {
                activeGeneration=version;local=current;first=nil;previous=nil;rateFrames=0;processor=nil;resampler=nil;count=0;throughputStart=ProcessInfo.processInfo.systemUptime;throughputCount=0
            }
            do {
                if let previous {
                    guard previous.sequence<UInt64.max,frame.sequence==previous.sequence+1,frame.timestamp>previous.timestamp else {throw BackendError.invalid("算法源序列不连续；请重新应用参数以预热")}
                }
                previous=frame
                if first==nil {first=frame}
                if processor==nil {
                    rateFrames+=1
                    guard rateFrames>=32,let first else {continue}
                    let fps=Double(rateFrames-1)/(frame.timestamp-first.timestamp)
                    let config=Configuration(fps:fps,lowHz:local.lowHz,highHz:local.highHz,amplification:local.gain,levels:3,maxWorkingPixels:1_048_576,adaptive:false,mode:.realtime,temporalFilter:.causal)
                    try config.validate();processor=try MetalMagnifier(configuration:config);resampler=try UniformTimeResampler(fps:fps);settling=config.settlingFrameCount
                    lock.lock();if generation==version {snapshot.fps=fps;snapshot.resets+=1};lock.unlock()
                }
                let roi=local.roi
                guard roi.x>=0,roi.y>=0,roi.width>0,roi.height>0,roi.x<=frame.width-roi.width,roi.y<=frame.height-roi.height else {throw BackendError.invalid("实时 ROI 超出画面")}
                let step=frame.format == .gray8 ? 1:2,stride=roi.width*step
                var data=Data(count:stride*roi.height)
                data.withUnsafeMutableBytes { destination in frame.data.withUnsafeBytes { source in
                    for y in 0..<roi.height {destination.baseAddress!.advanced(by:y*stride).copyMemory(from:source.baseAddress!.advanced(by:(roi.y+y)*frame.bytesPerRow+roi.x*step),byteCount:stride)}
                } }
                let crop=InputFrame(data:data,width:roi.width,height:roi.height,bytesPerRow:stride,format:frame.format,sequence:frame.sequence,timestamp:frame.timestamp)
                for input in try resampler!.push(crop) {
                    let output=try processor!.process(input);count+=1
                    var original=[Float](repeating:0,count:roi.width*roi.height)
                    let bits:Int;if case .gray16LE(let n)=input.format {bits=n}else{bits=8}
                    input.data.withUnsafeBytes { bytes in let p=bytes.bindMemory(to:UInt8.self)
                        for i in original.indices {let j=i*step;original[i]=Float((Int(p[j])+(step==2 ? Int(p[j+1])<<8:0))&((1<<bits)-1))/Float((1<<bits)-1)}
                    }
                    lock.lock()
                    guard generation==version,!failed else {lock.unlock();break}
                    snapshot.original=original;snapshot.magnified=output.pixels;snapshot.width=output.width;snapshot.height=output.height
                    snapshot.processed+=1;throughputCount+=1
                    let now=ProcessInfo.processInfo.systemUptime,elapsed=now-throughputStart
                    if elapsed>=1 {snapshot.processingFPS=Double(throughputCount)/elapsed;throughputStart=now;throughputCount=0}
                    snapshot.timestamp=input.timestamp;snapshot.latency=max(0,frame.timestamp-input.timestamp)+ProcessInfo.processInfo.systemUptime-receivedAt
                    snapshot.settlingRemaining=max(0,settling-count);snapshot.ready=count>=settling
                    snapshot.message=snapshot.ready ? "实时因果 · 派生时间网格 · 与离线零相位不同":"因果滤波预热：还需约 \(snapshot.settlingRemaining) 个连续有效样本"
                    snapshot.revision += 1;let value=snapshot;lock.unlock();handler(value)
                }
            } catch {
                lock.lock()
                if generation==version {failed=true;snapshot.suspended=true;snapshot.ready=false;snapshot.dropped+=UInt64(pending.count);pending=[];pendingBytes=0;snapshot.message="实时放大已暂停：\(error)"}
                snapshot.revision += 1;let value=snapshot;lock.unlock();handler(value)
            }
        }
    }
}

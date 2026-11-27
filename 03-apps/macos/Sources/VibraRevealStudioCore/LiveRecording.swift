import Foundation
import VibraRevealBackend
import VibraRevealTransport

/// Recording is a subscriber to the uninterrupted USB stream. Cut points are serialized
/// with append; draining/publishing never holds the receive lock or stops monitoring.
public final class LiveRecording {
    private let lock=NSLock(),finisher=DispatchQueue(label:"VibraReveal.record-finalize",qos:.userInitiated)
    private var writer:BoundedArchiveRecorder?,destination:URL?,count:UInt64=0,limit:UInt64=0,finishing=false
    private var didPublish: ((URL) -> Void)?
    private let completion:(URL,Result<ArchiveStatistics,Error>)->Void
    public init(completion:@escaping(URL,Result<ArchiveStatistics,Error>)->Void){self.completion=completion}
    public func start(to url:URL,info:FrameHeader,frames:Int,didPublish:((URL)->Void)? = nil)throws {
        lock.lock();defer{lock.unlock()}
        guard writer==nil,!finishing,frames>=0 else{throw TransportError.invalid("录像仍在进行或收尾")}
        writer=try BoundedArchiveRecorder(to:url,info:info);destination=url;count=0;limit=UInt64(frames);self.didPublish=didPublish
    }
    public var storageProgress: (fileBytes: UInt64, freeBytes: UInt64?)? {
        lock.lock()
        defer { lock.unlock() }
        return writer?.storageProgress
    }
    public var statistics:(UInt64,Int,Bool,Bool) {lock.lock();defer{lock.unlock()};return(count,writer?.queueBytes ?? 0,writer != nil,finishing)}
    public func append(_ frame:InputFrame) {
        lock.lock();defer{lock.unlock()}
        guard let writer else{return}
        do {try writer.append(frame);count+=1;if limit>0,count>=limit {detach(error:nil)}}
        catch {detach(error:error)}
    }
    public func stop() {lock.lock();detach(error:nil);lock.unlock()}
    public func abort(_ error:Error) {lock.lock();detach(error:error);lock.unlock()}
    public func waitForFinish() {finisher.sync{}}
    private func detach(error:Error?) {
        guard let value=writer,let url=destination else{return}
        let didPublish=self.didPublish
        writer=nil;destination=nil;self.didPublish=nil;finishing=true
        finisher.async {
            let result:Result<ArchiveStatistics,Error>
            if let error {value.cancel();result = .failure(error)}else{result=Result{try value.finish()}}
            if case .success(let stats)=result,stats.frames>0 {didPublish?(url)}
            self.lock.lock();self.finishing=false;self.lock.unlock();self.completion(url,result)
        }
    }
}

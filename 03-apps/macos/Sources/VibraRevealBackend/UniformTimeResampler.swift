import Foundation

/// Explicit derived linear interpolation on a uniform time grid, delayed by <= one source interval.
/// Source bytes/timestamps are never modified or used as the output recording.
public final class UniformTimeResampler {
    public let fps:Double
    private var previous:InputFrame?
    private var origin=0.0,index:UInt64=0
    public init(fps:Double) throws {
        guard fps.isFinite,fps>0,fps<=10000 else {throw BackendError.invalid("派生采样率无效")};self.fps=fps
    }
    public func reset() {previous=nil;index=0}
    public func push(_ frame:InputFrame)throws->[InputFrame] {
        try frame.validate(maxBytes:256*1024*1024)
        guard let before=previous else {previous=frame;origin=frame.timestamp;index=1;return [derived(frame,time:origin,sequence:0)]}
        let delta=frame.timestamp-before.timestamp
        guard before.sequence<UInt64.max,frame.sequence==before.sequence+1,delta>0,abs(delta*fps-1)<=0.05,
              before.width==frame.width,before.height==frame.height,before.bytesPerRow==frame.bytesPerRow,before.format==frame.format else {
            reset();throw BackendError.invalid("时间重采样仅接受连续序号、固定格式及间隔偏差≤5%的片段；请拆分或重新采集")
        }
        var output:[InputFrame]=[]
        while origin+Double(index)/fps <= frame.timestamp+1e-10 {
            let time=origin+Double(index)/fps,fraction=max(0,min(1,(time-before.timestamp)/delta))
            var bytes=before.data
            let step=frame.format.bytesPerPixel,mask=(1<<frame.format.bits)-1
            bytes.withUnsafeMutableBytes { destination in before.data.withUnsafeBytes { a in frame.data.withUnsafeBytes { b in
                let dst=destination.bindMemory(to:UInt8.self),left=a.bindMemory(to:UInt8.self),right=b.bindMemory(to:UInt8.self)
                for y in 0..<frame.height { for x in 0..<frame.width {
                    let p=y*frame.bytesPerRow+x*step
                    let av=(Int(left[p])+(step==2 ? Int(left[p+1])<<8:0))&mask
                    let bv=(Int(right[p])+(step==2 ? Int(right[p+1])<<8:0))&mask
                    let value=Int((Double(av)+(Double(bv-av)*fraction)).rounded())
                    dst[p]=UInt8(truncatingIfNeeded:value);if step==2 {dst[p+1]=UInt8(truncatingIfNeeded:value>>8)}
                } }
            } } }
            output.append(InputFrame(data:bytes,width:frame.width,height:frame.height,bytesPerRow:frame.bytesPerRow,format:frame.format,sequence:index,timestamp:time))
            index+=1
        }
        previous=frame;return output
    }
    private func derived(_ frame:InputFrame,time:Double,sequence:UInt64)->InputFrame {
        InputFrame(data:frame.data,width:frame.width,height:frame.height,bytesPerRow:frame.bytesPerRow,format:frame.format,sequence:sequence,timestamp:time)
    }
}
extension Configuration {
    /// Conservative pole-envelope settling bound, distinct from performance-controller warmup.
    public var settlingFrameCount:Int {
        let c=coefficients(),a=Double(c[3]),b=Double(c[4]),d=a*a-4*b
        let real1=(-a+sqrt(max(0,d)))/2,real2=(-a-sqrt(max(0,d)))/2,imag=sqrt(max(0,-d))/2
        let r=max(hypot(real1,imag),hypot(real2,imag))
        guard r>0,r<1 else{return Int.max}
        let separation=sqrt(abs(d))
        if separation>1e-10 {
            // A^n=(lambda1^n(A-lambda2 I)-lambda2^n(A-lambda1 I))/(lambda1-lambda2).
            // Bound the infinity norm of the homogeneous filter-state transition.
            func norm(_ real:Double)->Double {max(hypot(-a-real,imag)+abs(b),1+hypot(real,imag))}
            let factor=max(1,(norm(real1)+norm(real2))/separation)
            let n=ceil(log(0.001/factor)/log(r))
            return n<Double(Int.max) ? max(1,Int(n)):Int.max
        }
        // Repeated pole: A^n=lambda^n I+n lambda^(n-1)(A-lambda I).
        let norm=max(abs(-a-real1)+abs(b),1+abs(real1))
        for n in 1...1_000_000 {
            if pow(r,Double(n))+Double(n)*pow(r,Double(n-1))*norm<=0.001 {return n}
        }
        return Int.max
    }
}

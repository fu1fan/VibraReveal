import Foundation

/// Atomically hands a stop intent to exactly one sender after image handshake.
public final class CaptureStopIntent: @unchecked Sendable {
    public init() {}
    private let lock=NSLock()
    private var armed=false,requested=false,sent=false
    public func request()->Bool { lock.lock();defer{lock.unlock()};requested=true;return claim() }
    public func ready()->Bool { lock.lock();defer{lock.unlock()};armed=true;return claim() }
    private func claim()->Bool { guard armed,requested,!sent else{return false};sent=true;return true }
}


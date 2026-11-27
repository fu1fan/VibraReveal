import AppKit
import SwiftUI
import VibraRevealBackend
import VibraRevealTransport
import VibraRevealStudioCore

private final class CaptureMailbox:@unchecked Sendable {
    private let lock=NSLock()
    private var latest:InputFrame?,stats=TransportStatistics(),replaced:UInt64=0,analysis=LiveAnalysisSnapshot()
    private var rawVisible = true
    private var timing = CaptureTiming()
    func showRaw(_ visible:Bool) {
        lock.lock()
        defer { lock.unlock() }
        rawVisible=visible
        if !visible {latest=nil}
    }
    func offer(_ frame:InputFrame,_ statistics:TransportStatistics,nominalFPS:Double) {
        lock.lock()
        defer { lock.unlock() }
        if rawVisible {
            if latest != nil { replaced += 1 }
            latest = frame
        }
        stats = statistics
        if let time=frame.captureTimestampNS {
            timing.append(time:time, sequence:frame.sequence, nominalFPS:nominalFPS)
        }
    }
    func offerAnalysis(_ value:LiveAnalysisSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        if value.revision > analysis.revision { analysis=value }
    }
    func take(consume:Bool)->(InputFrame?,TransportStatistics,UInt64,LiveAnalysisSnapshot,CaptureTiming) {lock.lock();defer{lock.unlock()};let frame=consume ? latest:nil;if consume {latest=nil};return(frame,stats,replaced,analysis,timing)}
}

@MainActor final class CaptureDisplayState:ObservableObject {
    @Published var pixels:[Float]=[]
    @Published var identity=UUID()
    @Published var analysis=LiveAnalysisSnapshot()
}
@MainActor final class CaptureModel:ObservableObject {
    @Published private(set) var presence:USBPresence = .checking
    @Published var phase="disconnected" {didSet{onActivityChange?(active)}}
    var onActivityChange:((Bool)->Void)?
    @Published var device:USBDeviceStatus?
    @Published var exposureDraft=0.0
    @Published var configuring=false
    @Published var frameLimit=0
    @Published var message="连接 USB 后即可监看，无需录像"
    @Published var errorText:String?
    @Published var received:UInt64=0
    @Published var recorded:UInt64=0
    @Published var previewSkipped:UInt64=0
    @Published var queueBytes=0
    @Published var measuredFPS=0.0
    @Published var timing = CaptureTiming()
    @Published var freeDiskBytes: UInt64?
    @Published var writeMiBPerSecond: Double?
    @Published var remainingSeconds: Double?
    @Published var experimentName = ""
    @Published var conditionNote = ""
    @Published var library: [DeviceRecording] = []
    @Published var fileBusy = false
    @Published var fileProgress: Double?
    @Published var fileMessage = ""
    @Published var downloadedURL: URL?
    private var fileToken: CancellationToken?
    private var fileWork: Task<Void,Never>?
    private var writeSample: (time: Double, bytes: UInt64)?
    private var appliedLiveSettings: LiveAnalysisSettings?
    var supportsRecordings: Bool { manager?.supportsRecordings == true }

    @Published var recording=false {didSet{onActivityChange?(active)}}
    @Published var finalizing=false {didSet{onActivityChange?(active)}}
    @Published var result:ArchiveStatistics?
    @Published var savedURL:URL?
    let display=CaptureDisplayState()
    var pixels:[Float] {get{display.pixels}set{display.pixels=newValue}}
    var displayID:UUID {get{display.identity}set{display.identity=newValue}}
    @Published var viewMode="原始"
    @Published var liveSettings=LiveAnalysisSettings()
    @Published var analysis=LiveAnalysisSnapshot()
    private var manager:USBDeviceManager?,info:FrameHeader?
    private var captureID:UUID?
    private var currentRecordingURL:URL?
    private var work:Task<Void,Never>?,controlWork:Task<Void,Never>?,previewWork:Task<Void,Never>?
    private var timer:Timer?,previewBusy=false
    private var mailbox=CaptureMailbox(),stopIntent=CaptureStopIntent()
    private var pipeline:LiveAnalysis?,recorder:LiveRecording?
    private var stopping=false,lastTelemetry=0.0
    private var lastDisplayedAnalysis:UInt64=0,analysisDisplaySkipped:UInt64=0
    private var presenceWork:Task<Void,Never>?
    private var connectionAttempt=UUID()
    init() {
        presenceWork=Task { [weak self] in
            while !Task.isCancelled {
                let value=await Task.detached(priority:.utility){USBPresence.detect()}.value
                guard !Task.isCancelled else{return}
                self?.updatePresence(value)
                do{try await Task.sleep(nanoseconds:1_000_000_000)}catch{return}
            }
        }
    }
    deinit {presenceWork?.cancel()}
    var connectionStatus:CameraConnectionStatus { .resolve(presence:presence,phase:phase,recording:recording) }
    private func updatePresence(_ value:USBPresence) {
        guard presence != value else{return}
        presence=value
        guard value == .absent else{return}
        connectionAttempt=UUID()
        clearLibrary()
        pixels=[];display.analysis=LiveAnalysisSnapshot();displayID=UUID()
        message="USB 相机已断开，请接入设备后重新连接"
        // A running reader owns recording drain/abort. Do not discard that task or
        // its capture ID; its completion must still preserve any partial archive.
        if ["paused","failed","disconnected","connecting"].contains(phase) {
            manager=nil;device=nil;captureID=nil;phase="disconnected"
        }
    }
    var monitoring:Bool {phase=="monitoring" && presence != .absent}
    var active:Bool {!["disconnected","paused","failed"].contains(phase) || recording || finalizing}
    var ready:Bool {presence == .present && !configuring && manager != nil && ["monitoring","paused"].contains(phase)}
    var phaseTitle:String {
        if presence == .absent {return "未连接"}
        switch phase {
        case "connecting":return "正在连接"
        case "starting":return "正在启动监看"
        case "monitoring":return recording ? "监看 · 正在录像":finalizing ? "监看 · 录像校验中":"实时监看 · 未录像"
        case "stopping":return "正在停止监看"
        case "paused":return device == nil ? "已连接设备 · 未启动监看":"监看已暂停"
        case "failed":return "连接中断"
        default:return "未连接"
        }
    }
    func connect(monitorAfterConnecting:Bool = true) {
        guard !active else{return}
        clearLibrary()
        let attempt=UUID();connectionAttempt=attempt
        manager=nil;device=nil;pixels=[];errorText=nil;phase="connecting"
        controlWork=Task {
            do {
                let connected=try await Task.detached {try USBDeviceManager()}.value
                guard connectionAttempt==attempt else{return}
                presence = .present;manager=connected
                phase="paused"
                if monitorAfterConnecting {
                    startMonitoring()
                } else if supportsRecordings {
                    message="已连接设备，可下载板端录像"
                    refreshLibrary()
                } else {
                    message="设备已连接，当前固件未提供板端录像下载"
                }
            }catch{guard connectionAttempt==attempt else{return};phase="disconnected";errorText=String(describing:error)}
        }
    }
    func startMonitoring() {
        guard phase=="paused",presence == .present,let manager,!recording,!finalizing else{return}
        if device == nil {
            let attempt=connectionAttempt
            phase="connecting"
            controlWork=Task {
                do {
                    let status=try await Task.detached {try manager.status()}.value
                    guard connectionAttempt==attempt,self.manager === manager else{return}
                    guard status.state=="idle" else{throw TransportError.invalid("设备会话尚未结束，请稍后重试")}
                    device=status;exposureDraft=Double(status.exposure.value)
                    let size=min(128,min(status.width,status.height))
                    liveSettings.roi=Region(x:(status.width-size)/2,y:(status.height-size)/2,width:size,height:size)
                    phase="paused";startMonitoring()
                } catch {
                    guard connectionAttempt==attempt,self.manager === manager else{return}
                    phase="paused";errorText="无法启动相机监看：\(error)"
                }
            }
            return
        }
        let id=UUID();captureID=id;stopIntent=CaptureStopIntent();let intent=stopIntent
        mailbox=CaptureMailbox();mailbox.showRaw(viewMode=="原始");let mailbox=self.mailbox
        let processor=LiveAnalysis{mailbox.offerAnalysis($0)};pipeline=processor
        processor.configure(liveSettings);appliedLiveSettings=liveSettings
        timing=CaptureTiming()
        let record=LiveRecording { [weak self] url,outcome in Task{@MainActor in
            guard let self,self.captureID==id,self.currentRecordingURL==url else{return}
            self.recording=false;self.finalizing=false
            switch outcome {
            case .success(let stats):
                self.result=stats;self.recorded=stats.frames;self.savedURL=stats.frames>0 ? url:nil
                self.message=stats.frames>0 ? "录像已逐帧校验并保存；监看独立继续":"未采集到录像帧；零帧归档已关闭"
            case .failure(let error):self.errorText="录像失败，保留 .partial：\(error)";self.message="录像已停止；监看保持独立"
            }
        } }
        recorder=record;received=0;measuredFPS=0;previewSkipped=0;pixels=[];analysis=LiveAnalysisSnapshot();info=nil;stopping=false;phase="starting"
        lastDisplayedAnalysis=0;analysisDisplaySkipped=0;display.analysis=LiveAnalysisSnapshot()
        timer=Timer(timeInterval:1/30,repeats:true){[weak self] _ in Task{@MainActor in self?.updatePreview()} }
        if let timer{RunLoop.main.add(timer,forMode:.common)}
        work=Task { [self] in
            do {
                let state=try await Task.detached(priority:.userInitiated) { [self] ()->USBDeviceStatus? in
                    do {
                        _=try manager.arm(captureID:id,frames:0)
                        let reader=try FrameReader(usbTimeout:15)
                        if intent.ready(){_=try manager.stop(captureID:id)}
                        await MainActor.run {guard self.captureID==id else{return};self.info=reader.info;if !self.stopping {self.phase="monitoring";self.message="全幅 USB 监看 · 未录制时无录像落盘"}}
                        while let frame=try reader.readNext() {
                            record.append(frame);processor.submit(frame);mailbox.offer(frame,reader.statistics,nominalFPS:reader.info.fps)
                        }
                        record.stop();record.waitForFinish();processor.closeAndWait()
                        var state=try? manager.status()
                        for _ in 0..<60 where state?.state != "idle" {try await Task.sleep(nanoseconds:50_000_000);state=try? manager.status()}
                        return state
                    }catch{
                        _=try? manager.stop(captureID:id);record.abort(error);record.waitForFinish();processor.closeAndWait();throw error
                    }
                }.value
                if presence == .absent {self.manager=nil;device=nil;phase="disconnected"}
                else {updatePreview();device=state ?? device;phase="paused";message="监看已暂停，已录制文件独立保留"}
            }catch {phase="failed";errorText=String(describing:error);self.manager=nil;device=nil}
            timer?.invalidate();timer=nil;recording=false;finalizing=false;pipeline=nil;info=nil;stopping=false
        }
    }
    func pauseMonitoring() {
        guard ["starting","monitoring"].contains(phase),let manager,let id=captureID else{return}
        stopping=true;phase="stopping";recorder?.stop();message="停止源流并排空；录像独立收尾"
        guard stopIntent.request() else{return}
        controlWork=Task {
            do{_=try await Task.detached{try manager.stop(captureID:id)}.value}
            catch{errorText="停止指令失败：\(error)；等待传输超时"}
        }
    }
    func disconnect() {
        connectionAttempt=UUID()
        clearLibrary()
        pauseMonitoring()
        controlWork=Task {await work?.value;captureID=nil;manager=nil;device=nil;pixels=[];phase="disconnected"}
    }
    func applyExposure() {
        guard CommittedNumberField.commitActiveEdits(),ready,!recording,!finalizing,let manager,let device else{return}
        guard exposureDraft.isFinite,exposureDraft>=Double(device.exposure.minimum),exposureDraft<=Double(device.exposure.maximum),let value=Int(exactly:exposureDraft) else {errorText="曝光须为 \(device.exposure.minimum)–\(device.exposure.maximum) 行内的有效整数";return}
        do{try device.exposure.validate(value)}catch{errorText=String(describing:error);return}
        errorText=nil;configuring=true
        controlWork=Task {
            defer {configuring=false}
            do {
                let state=try await Task.detached{try manager.setExposure(value)}.value
                guard self.manager === manager else{return}
                self.device=state;exposureDraft=Double(state.exposure.value);message="曝光已回读：\(state.exposure.value) 行；实时滤波重新预热"
                pipeline?.configure(appliedLiveSettings ?? liveSettings)
            }catch{errorText=String(describing:error)}
        }
    }
    func changeView() {
        let enabled = viewMode != "原始"
        mailbox.showRaw(!enabled)
        if appliedLiveSettings?.enabled == enabled { return }
        if !enabled {
            var previous = appliedLiveSettings ?? liveSettings
            previous.enabled = false
            liveSettings.enabled = false
            appliedLiveSettings = previous
            pipeline?.configure(previous)
        } else {
            applyRealtime()
        }
    }
    func applyRealtime() {
        guard CommittedNumberField.commitActiveEdits() else{return}
        let fps=analysis.fps>0 ? analysis.fps:device?.fps ?? 120
        do{
            try Configuration(fps:fps,lowHz:liveSettings.lowHz,highHz:liveSettings.highHz,amplification:liveSettings.gain,adaptive:false).validate()
            if let d=device {let r=liveSettings.roi;guard r.width>=8,r.height>=8,r.x>=0,r.y>=0,r.x<=d.width-r.width,r.y<=d.height-r.height else {throw TransportError.invalid("实时 ROI 超出画面或小于8像素")}}
            liveSettings.enabled=viewMode != "原始"
            appliedLiveSettings=liveSettings
            pipeline?.configure(liveSettings);errorText=nil
        }catch{errorText=String(describing:error)}
    }
    func chooseRecording() {
        guard monitoring,!configuring,!recording,!finalizing,let info,let recorder else{return}
        let panel=NSSavePanel();panel.nameFieldStringValue="采集-\(Int(Date().timeIntervalSince1970)).vri";panel.title="保存无损 RAW 归档"
        let estimate=CaptureStorageEstimate(info:info,measuredFPS:measuredFPS)
        let capacity = RecordingCapacityPanel(estimate:estimate,frameLimit:frameLimit)
        panel.delegate=capacity
        panel.accessoryView=capacity.label
        capacity.update(panel.directoryURL ?? FileManager.default.homeDirectoryForCurrentUser)
        let choice=withExtendedLifetime(capacity) { panel.runModal() }
        guard choice == .OK,let selected=panel.url,monitoring,!configuring,self.recorder === recorder else{return}
        let url=selected.pathExtension.lowercased()=="vri" ? selected:selected.appendingPathExtension("vri")
        let name = experimentName, note = conditionNote, exposure = device?.exposure.value, requestedAt = Date()
        let disk = try? FileManager.default.attributesOfFileSystem(forPath:url.deletingLastPathComponent().path)
        freeDiskBytes=(disk?[.systemFreeSize] as? NSNumber)?.uint64Value
        remainingSeconds=freeDiskBytes.map { estimate.secondsRemaining(freeBytes:$0) }
        writeMiBPerSecond=nil;writeSample=(ProcessInfo.processInfo.systemUptime,0)
        do{try recorder.start(to:url,info:info,frames:frameLimit) { [weak self] published in
            do {
                try AssetProvenance.writeCapture(to:published,experimentName:name,conditionNote:note,exposureLines:exposure,recordRequestedAt:requestedAt)
            } catch {
                Task { @MainActor in self?.errorText="录像已保存，采集元数据写入失败：\(error)" }
            }
        };currentRecordingURL=url;recording=true;recorded=0;result=nil;savedURL=nil;errorText=nil;message="正在录像；原始全幅数据独立压缩"}catch{errorText=String(describing:error)}
    }
    func stopRecording(){guard recording else{return};recorder?.stop();recording=false;finalizing=true;message="录像已切断输入，正在压缩排空与全片校验；监看继续"}
    private func clearLibrary() {
        fileToken?.cancel()
        fileToken=nil
        fileBusy=false
        fileProgress=nil
        fileMessage=""
        library=[]
        downloadedURL=nil
    }
    func cancelFileOperation() {
        fileToken?.cancel()
        fileMessage="正在取消…"
    }
    func refreshLibrary() {
        guard !fileBusy,let manager,manager.supportsRecordings else{return}
        let token=CancellationToken()
        fileToken=token;fileBusy=true;fileProgress=nil;fileMessage="正在读取设备录像目录…"
        fileWork=Task {
            let outcome=await Task.detached(priority:.utility) {
                Result { try manager.recordings(cancelled:{token.isCancelled}) }
            }.value
            guard fileToken === token else { return }
            fileBusy=false
            if token.isCancelled {fileMessage="已取消刷新";return}
            switch outcome {
            case .success(let items):
                library=items
                fileMessage=items.isEmpty ? "设备上没有已完成的录像":"设备上有 \(items.count) 段录像"
            case .failure(let error):fileMessage="目录读取失败：\(error)"
            }
        }
    }
    func download(_ item:DeviceRecording) {
        guard !fileBusy,let manager,manager.supportsRecordings else{return}
        let panel=NSSavePanel()
        panel.nameFieldStringValue=URL(fileURLWithPath:item.name).lastPathComponent
        panel.title="下载板端原始录像"
        guard panel.runModal() == .OK,let url=panel.url,self.manager === manager else{return}
        let token=CancellationToken()
        fileToken=token;fileBusy=true;fileProgress=0;fileMessage="正在下载 \(item.name)"
        fileWork=Task { [self] in
            let outcome=await Task.detached(priority:.utility) { [self] in
                var lastUpdate=0.0
                return Result {
                    try manager.download(item,to:url,cancelled:{token.isCancelled}) { progress in
                        let now=ProcessInfo.processInfo.systemUptime
                        if now-lastUpdate>0.15 || progress>=1 {
                            lastUpdate=now
                            Task { @MainActor in
                                guard self.fileToken === token,self.fileBusy,!token.isCancelled else{return}
                                self.fileProgress=max(self.fileProgress ?? 0,progress)
                                if progress>=0.9 { self.fileMessage="正在验证文件摘要和录像完整性…" }
                            }
                        }
                    }
                }
            }.value
            guard fileToken === token else{return}
            fileBusy=false;fileProgress=nil
            switch outcome {
            case .success:downloadedURL=url;fileMessage="已下载并校验 \(url.lastPathComponent)"
            case .failure(let error):fileMessage=token.isCancelled ? "下载已取消":"下载失败：\(error)"
            }
        }
    }
    func openDownloaded(_ open:@escaping(URL)->Void) {
        guard let url=downloadedURL,!recording,!finalizing else{return}
        pauseMonitoring();Task{await work?.value;open(url)}
    }
    func openRecording(_ open:@escaping(URL)->Void) {
        guard let url=savedURL,!recording,!finalizing else{return}
        pauseMonitoring();Task{await work?.value;open(url)}
    }
    private func updatePreview() {
        guard presence != .absent else{return}
        let (frame,stats,replaced,live,captureTiming)=mailbox.take(consume:!previewBusy && viewMode=="原始")
        if live.revision != display.analysis.revision {
            if viewMode != "原始",live.processed>lastDisplayedAnalysis {
                analysisDisplaySkipped+=live.processed-lastDisplayedAnalysis-1;lastDisplayedAnalysis=live.processed
            }
            display.analysis=live
            if viewMode != "原始" {displayID=UUID()}
        }
        let now=ProcessInfo.processInfo.systemUptime
        if now-lastTelemetry>=0.1 {
            lastTelemetry=now;received=stats.frames;previewSkipped=viewMode=="原始" ? replaced:analysisDisplaySkipped;analysis=live
            if let a=stats.firstTimestampNS,let b=stats.lastTimestampNS,b>a {measuredFPS=Double(stats.frames-1)*1e9/Double(b-a)}
            timing=captureTiming
            if let progress=recorder?.storageProgress,let info {
                if let previous=writeSample,now-previous.time>=1,progress.fileBytes>=previous.bytes {
                    writeMiBPerSecond=Double(progress.fileBytes-previous.bytes)/(now-previous.time)/1048576
                    writeSample=(now,progress.fileBytes)
                }
                if let free=progress.freeBytes {
                    freeDiskBytes=free
                    remainingSeconds=CaptureStorageEstimate(info:info,measuredFPS:measuredFPS).secondsRemaining(freeBytes:free,queueBytes:queueBytes)
                }
            }
            if let stats=recorder?.statistics {recorded=stats.0;queueBytes=stats.1;recording=stats.2;finalizing=stats.3}
        }
        guard !previewBusy,let frame else{return}
        previewBusy=true;let id=captureID
        previewWork=Task {
            let values=await Task.detached(priority:.utility){StudioModel.normalized(frame)}.value
            if captureID==id,presence != .absent {pixels=values;displayID=UUID()};previewBusy=false
        }
    }
    func shutdown() async {fileToken?.cancel();await fileWork?.value;presenceWork?.cancel();connectionAttempt=UUID();pauseMonitoring();await controlWork?.value;await work?.value;await previewWork?.value;captureID=nil;manager=nil;timer?.invalidate()}
}

@MainActor private final class RecordingCapacityPanel: NSObject, NSOpenSavePanelDelegate {
    let label=NSTextField(wrappingLabelWithString:"")
    let estimate:CaptureStorageEstimate
    let frameLimit:Int
    init(estimate:CaptureStorageEstimate,frameLimit:Int) {
        self.estimate=estimate
        self.frameLimit=frameLimit
        super.init()
        label.frame.size=NSSize(width:400,height:46)
    }
    func panel(_ sender:Any,didChangeToDirectoryURL url:URL?) { if let url {update(url)} }
    func update(_ directory:URL) {
        guard let attrs=try? FileManager.default.attributesOfFileSystem(forPath:directory.path),
              let free=(attrs[.systemFreeSize] as? NSNumber)?.uint64Value else {label.stringValue="目标卷容量未知";return}
        let remaining=estimate.secondsRemaining(freeBytes:free)
        let size=ByteCountFormatter.string(fromByteCount:Int64(clamping:free),countStyle:.file)
        var text="可用 \(size) · 按未压缩数据量估算可录 \(Int(remaining)) 秒"
        if frameLimit>0 {
            let bytes=UInt64(frameLimit)*estimate.worstCaseBytesPerFrame + 160
            text += "\n本次录像最多约 " + ByteCountFormatter.string(fromByteCount:Int64(clamping:bytes),countStyle:.file)
        }
        label.stringValue=text
    }
}

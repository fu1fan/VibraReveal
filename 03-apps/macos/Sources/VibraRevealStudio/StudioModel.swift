import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VibraRevealBackend
import VibraRevealTransport
import VibraRevealStudioCore

// High-frequency preview changes must not invalidate project navigation or forms.
@MainActor final class PreviewState: ObservableObject {
    @Published var original: [Float] = []
    @Published var amplified: [Float] = []
    @Published var displayID = UUID()
    @Published var frameIndex = 0
    @Published var playing = false
}

@MainActor final class StudioModel: ObservableObject {
    let preview = PreviewState()
    let capture = CaptureModel()
    @Published var captureActive=false
    @Published var provenance = AssetProvenance()
    @Published var archive: IndexedArchive?
    @Published var settings = AnalysisSettings() { didSet { invalidateComparison() } }
    @Published var results: [ResultStore] = []
    @Published var selectedResult: UUID? { didSet { invalidateComparison() } }
    @Published var selectedPoint: UUID? { didSet { invalidateComparison() } }
    var original: [Float] { get { preview.original } set { preview.original = newValue } }
    var amplified: [Float] { get { preview.amplified } set { preview.amplified = newValue } }
    var displayID: UUID { get { preview.displayID } set { preview.displayID = newValue } }
    var frameIndex: Int { get { preview.frameIndex } set { preview.frameIndex = newValue } }
    @Published var viewMode = "原始"
    @Published var workspaceMode = "离线"
    @Published var status = "导入压缩 .vri 录像，开始分析"
    @Published var error: String?
    @Published var busy = false
    @Published var progress = 0.0
    var playing: Bool { get { preview.playing } set { preview.playing = newValue } }
    @Published var addingPoint = false
    @Published var speed = 0.25
    @Published var projectURL: URL?
    private(set) var previewSkipped = 0
    @Published var dirty = false
    @Published var relativePhaseText = ""
    @Published var saving = false
    private var operationTask: Task<Void,Never>?
    private var decodeTask: Task<Void,Never>?
    private var comparisonTask: Task<Void,Never>?
    private var comparisonGeneration = 0
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent("VibraRevealStudio-\(UUID().uuidString)")
    private var token: CancellationToken?
    private var shuttingDown=false
    private var sourceRelocated = false
    private var cleanSettings=AnalysisSettings()
    private var cleanResultIDs:[UUID]=[]
    private var decodeGeneration = 0
    private var decoding = false
    private var pendingFrame: Int?
    private var timer: Timer?
    private var playOrigin = 0, playStarted = 0.0
    var currentResult: ResultStore? { results.first { $0.result.id == selectedResult } }
    var currentMeasurement: PhaseMeasurement? {
        currentResult?.result.report.measurements.first { $0.id == selectedPoint } ?? currentResult?.result.report.measurements.first
    }
    var resultIsStale: Bool {
        guard let result = currentResult else { return false }
        return !settings.matchesGeneratedResult(result.result.settings)
    }
    var projectName: String { projectURL?.deletingPathExtension().lastPathComponent ?? "新工程" }
    var saveState: String { saving ? "保存中…" : projectURL == nil ? (dirty ? "尚未保存 · 已修改":"尚未保存") : dirty ? "已修改" : "已保存" }
    var phaseLabel: String { busy ? "处理中" : currentResult == nil ? "就绪" : resultIsStale ? "待重新处理" : "结果可用" }
    var processTitle: String { resultIsStale ? "重新处理" : currentResult == nil ? "处理片段" : "生成新结果" }
    var canCancelOperation: Bool { busy && token != nil }
    var canAnalyze: Bool { workspaceMode == "离线" && archive != nil && !busy && !captureActive }
    func pointColor(_ id: UUID) -> Color {
        var ids:[UUID]=[]
        for point in results.flatMap({$0.result.settings.points})+settings.points where !ids.contains(point.id) { ids.append(point.id) }
        return [Color.cyan,.orange,.pink,.green,.purple,.yellow][(ids.firstIndex(of:id) ?? 0) % 6]
    }
    func setInterval(start: Int? = nil, end: Int? = nil) {
        guard let archive else { return }
        settings.setInterval(frameCount:archive.count,start:start,end:end)
    }
    var size: CGSize { CGSize(width:archive?.info.width ?? 1,height:archive?.info.height ?? 1) }
    init() { try? FileManager.default.createDirectory(at:cache,withIntermediateDirectories:true);capture.onActivityChange={ [weak self] active in if self?.captureActive != active { self?.captureActive=active } } }
    func openPanel() {
        guard !busy,!captureActive,!shuttingDown else{return}
        let panel = NSOpenPanel(); panel.allowedContentTypes = []; panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true; panel.message = "选择 .vri 无损录像或 .vrproject 工程"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ url: URL) {
        guard CommittedNumberField.commitActiveEdits() else { return }
        guard !busy,!captureActive,!shuttingDown else { return }
        if dirty {
            let alert=NSAlert();alert.messageText="保存当前工程更改？";alert.informativeText="打开其他素材或工程前，请保存或明确放弃当前未保存的更改。"
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:"保存…");alert.addButton(withTitle:"不保存并打开")
            let choice=alert.runModal()
            if choice == .alertFirstButtonReturn { return }
            if choice == .alertSecondButtonReturn { saveProject(onSaved:{ [weak self] in self?.beginOpen(url) });return }
        }
        beginOpen(url)
    }
    private func beginOpen(_ url:URL) {
        guard !busy,!captureActive,!shuttingDown else { return }
        if ["mov","mp4","m4v","avi"].contains(url.pathExtension.lowercased()) { importVideo(url); return }
        pause(); token?.cancel(); let cancellation = CancellationToken(); token = cancellation
        busy = true; status = "扫描与完整校验…"; progress = 0
        operationTask = Task {
            do {
                let project = try await Task.detached {
                    try url.pathExtension.lowercased() == "vrproject" ? ProjectDocument.read(from:url) : nil
                }.value
                let loaded = try await loadSource(for:project, opening:url, cancellation:cancellation)
                let stores = project?.results.map { ResultStore(directory:url.appendingPathComponent($0.directoryName),result:$0) } ?? []
                try cancellation.check()
                decodeGeneration += 1;pendingFrame=nil
                archive = loaded; results = stores; selectedResult = results.last?.result.id
                projectURL = project == nil ? nil : url
                provenance = project?.provenance ?? AssetProvenance.read(from: loaded.url)
                sourceRelocated = project.map { URL(fileURLWithPath:$0.sourcePath).standardizedFileURL.path != loaded.url.standardizedFileURL.path } ?? false
                settings = project?.settings ?? AnalysisSettings()
                if project == nil {
                    settings.highHz = min(10,loaded.info.fps*0.4); settings.lowHz = min(6,settings.highHz*0.6)
                    settings.endFrame = loaded.count-1
                }
                selectedPoint = settings.points.first?.id
                cleanSettings=settings;cleanResultIDs=results.map { $0.result.id }
                viewMode = "原始"; workspaceMode = "离线"; busy = false; dirty = sourceRelocated
                status = "完整性已验证 · \(loaded.count) 帧 · \(loaded.info.compressedArchive ? "无损压缩归档" : "旧未压缩归档（可转换）")"
                seek(project?.playhead ?? 0)
            } catch { finishError(error) }
        }
    }
    private func loadSource(for project: ProjectDocument?, opening url: URL, cancellation: CancellationToken) async throws -> IndexedArchive {
        var candidates = project?.sourceCandidates(for: url) ?? [url]
        var reason = "找不到工程引用的源录像。"
        while true {
            for candidate in candidates {
                try cancellation.check()
                guard FileManager.default.fileExists(atPath: candidate.path) || project == nil else { continue }
                do {
                    let archive = try await Task.detached(priority: .userInitiated) {
                        try IndexedArchive(url: candidate, cancelled: { cancellation.isCancelled }, progress: { value in
                            Task { @MainActor in
                                if self.token === cancellation, self.busy { self.progress = value }
                            }
                        })
                    }.value
                    if project?.matches(archive) != false { return archive }
                    reason = "所选文件与工程保存的 SHA-256 不匹配。"
                } catch {
                    if project == nil || cancellation.isCancelled { throw error }
                    reason = String(describing: error)
                }
            }
            try cancellation.check()
            let panel = NSOpenPanel()
            panel.title = "重新定位源录像"
            panel.message = reason + " 请选择原来的 .vri 文件；将校验内容摘要。"
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            guard panel.runModal() == .OK, let selected = panel.url else { throw CancellationError() }
            candidates = [selected]
        }
    }
    func seek(_ requested: Int) {
        guard let archive,!shuttingDown else { return }
        let index = min(archive.count-1,max(0,requested)); frameIndex = index
        if decoding { pendingFrame = index; previewSkipped += 1; return }
        decoding = true; decodeGeneration += 1; let generation = decodeGeneration
        let result = currentResult
        decodeTask = Task {
            do {
                let pixels = try await Task.detached(priority:.userInitiated) {
                    try DisplaySnapshot.load(archive:archive,result:result,frameIndex:index)
                }.value
                if generation == decodeGeneration { original = pixels.original; amplified = pixels.amplified; displayID = UUID() }
            } catch { if generation == decodeGeneration { self.error = String(describing:error); pause() } }
            decoding = false
            if let next = pendingFrame { pendingFrame = nil; seek(next) }
        }
    }
    nonisolated static func normalized(_ frame: InputFrame) -> [Float] {
        var result = [Float](repeating:0,count:frame.width*frame.height)
        let bytes = [UInt8](frame.data)
        for y in 0..<frame.height { for x in 0..<frame.width {
            switch frame.format {
            case .gray8: result[y*frame.width+x] = Float(bytes[y*frame.bytesPerRow+x])/255
            case .gray16LE(let bits):
                let i = y*frame.bytesPerRow+x*2
                result[y*frame.width+x] = Float(UInt16(bytes[i]) | UInt16(bytes[i+1])<<8)/Float((1<<bits)-1)
            }
        } }
        return result
    }
    func togglePlay() {
        if playing { pause(); return }
        guard let archive else { return }
        if frameIndex >= archive.count-1 { seek(0) }
        playing = true; playOrigin = frameIndex; playStarted = ProcessInfo.processInfo.systemUptime
        timer = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let archive = self.archive else { return }
                let index = self.playOrigin+Int((ProcessInfo.processInfo.systemUptime-self.playStarted)*archive.info.fps*self.speed)
                if index != self.frameIndex { self.seek(index) }
                if index >= archive.count-1 { self.pause() }
            }
        }
        if let timer { RunLoop.main.add(timer,forMode:.common) }
    }
    func pause() { timer?.invalidate(); timer = nil; playing = false }
    func cancel() { guard canCancelOperation else{return}; token?.cancel(); status = saving ? "正在取消保存；等待当前文件复制结束…":"正在取消并清理临时缓存…" }
    func process() {
        guard CommittedNumberField.commitActiveEdits() else { return }
        guard let archive, canAnalyze else { return }; pause()
        let snapshot = settings, cancellation = CancellationToken(); token = cancellation
        busy = true; progress = 0; status = "准备完整片段零相位处理…"
        operationTask = Task {
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    try ResultStore.process(archive:archive,settings:snapshot,parent:self.cache,token:cancellation,progress:{ stage,value in
                        Task { @MainActor in if self.token === cancellation,self.busy {self.status = stage; self.progress = min(1,value)} }
                    })
                }.value
                results.append(result); selectedResult = result.result.id; selectedPoint = snapshot.points.first?.id
                busy = false; dirty = true; progress = 1; viewMode = "对比"
                status = "完成 · \(result.result.report.frameCount) 帧 · 零相位 · \(String(format:"%.2f",result.result.report.processingSeconds)) 秒"
                seek(frameIndex)
            } catch { finishError(error) }
        }
    }
    func finishError(_ value: Error) {
        let wasSaving=saving
        busy = false; saving = false; progress = 0
        if value is CancellationError { status = wasSaving ? "保存已取消，原工程未改动":"任务已取消，未发布结果" }
        else {
            let detail=String(describing:value)
            error=detail.hasPrefix("Require 0 < lowHz")
                ? "参数无效：须满足 0 < 频带下限 < 上限 < 采样率 / 2；增益为 0–200，金字塔尺度为 1–8。请修改后重试。"
                : detail
            status = "任务失败 · 可修正后重试"
        }
    }
    func addPoint(x: Int, y: Int) {
        guard settings.points.count < 32 else { return }
        let point = MeasurementPoint(name:"P\(settings.points.count+1)",x:x,y:y)
        settings.points.append(point); selectedPoint = point.id; addingPoint = false; dirty = true
    }
    func setROI(_ region: Region?) { guard settings.roi != region else { return }; settings.roi = region; dirty = true }
    func saveProject(onSaved:@escaping ()->Void = {}) {
        guard CommittedNumberField.commitActiveEdits() else { return }
        guard let archive, !busy, !captureActive else { return }; pause()
        var destination = projectURL
        if destination == nil {
            let panel = NSSavePanel(); panel.nameFieldStringValue = archive.url.deletingPathExtension().lastPathComponent+".vrproject"
            panel.title = "保存分析工程"; panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }; destination = url
        }
        guard let destination else { return }
        do {
            var snapshot = try ProjectDocument(title:destination.deletingPathExtension().lastPathComponent,source:archive,
                settings:settings,results:results.map(\.result),playhead:frameIndex)
            snapshot.provenance = provenance
            let document = snapshot
            let sources = Dictionary(uniqueKeysWithValues:results.map { ($0.result.id,$0.directory) })
            let cancellation=CancellationToken();token=cancellation
            busy = true; saving = true; status = "保存工程与分析结果…"
            operationTask = Task {
                do {
                    try await Task.detached { try document.write(to:destination,resultSources:sources,cancelled:{cancellation.isCancelled}) }.value
                    sourceRelocated = false
                    projectURL = destination;cleanSettings=document.settings;cleanResultIDs=document.results.map(\.id)
                    dirty = settings != cleanSettings || results.map { $0.result.id } != cleanResultIDs
                    busy = false; saving = false; status = dirty ? "工程已保存；还有新的未保存更改":"工程已保存"
                    results = document.results.map { ResultStore(directory:destination.appendingPathComponent($0.directoryName),result:$0) }
                    if !dirty { onSaved() }
                } catch { finishError(error) }
            }
        } catch { finishError(error) }
    }
    private func exportProtection() -> ExportProtection {
        let inputVideo = provenance.source.map { URL(fileURLWithPath: $0) }
        return ExportProtection([archive?.url, archive?.url.appendingPathExtension("json"), inputVideo, projectURL, cache].compactMap{$0} + results.map(\.directory))
    }
    private func exportURL(name:String,type:UTType,accessory:NSView? = nil) -> URL? {
        let panel=NSSavePanel();panel.nameFieldStringValue=name;panel.allowedContentTypes=[type]
        panel.allowsOtherFileTypes=false;panel.canCreateDirectories=true
        panel.accessoryView=accessory
        guard panel.runModal() == .OK,let url=panel.url else{return nil}
        return url
    }
    func exportCSV() {
        guard let result=currentResult,canAnalyze else{return}
        pause()
        guard let url=exportURL(name:"测点相位数据.csv",type:.commaSeparatedText) else{return}
        let origin = provenance, sourceArchive = archive
        let protection=exportProtection(),cancellation=CancellationToken();token=cancellation;busy=true;status="导出测点数据…"
        operationTask=Task {
            do {
                try await Task.detached {try result.exportCSV(to:url,provenance:origin,sourceArchive:sourceArchive,protection:protection,cancelled:{cancellation.isCancelled})}.value
                busy=false;status="已导出测点数据 · rad"
            } catch {finishError(error)}
        }
    }
    func convertArchive() {
        guard let archive, !busy, !captureActive else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = archive.url.deletingPathExtension().lastPathComponent+"-compressed.vri"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let origin = provenance
        let cancellation = CancellationToken(); token = cancellation; busy = true; status = "无损转换并校验…"
        operationTask = Task {
            do {
                try await Task.detached {
                    let reader = try FrameReader(archiveURL:archive.url), writer = try CompressedArchiveWriter(to:url,info:archive.info)
                    do {
                        while let frame = try reader.readNext() { try cancellation.check(); try writer.append(frame) }
                        try origin.publishArchive(to: url) { try writer.finish(cancelled:{cancellation.isCancelled}) }
                    } catch { writer.cancel(); throw error }
                }.value
                busy = false; status = "无损转换已完成并全片校验"
            } catch { finishError(error) }
        }
    }
    func exportMovie() {
        guard let result=currentResult,canAnalyze else{return}
        pause()
        guard let url=exportURL(name:"放大结果.mov",type:.quickTimeMovie) else{return}
        let protection=exportProtection(),cancellation=CancellationToken();token=cancellation;busy=true;status="导出派生视频…";progress=0
        operationTask=Task {
            do {
                try await Task.detached {
                    try StudioExporter.movie(result:result,to:url,token:cancellation,progress:{value in Task{@MainActor in if self.token === cancellation,self.busy {self.progress=value}}},protection:protection)
                }.value
                busy=false;status="视频已导出；原始 RAW 归档独立保留"
            } catch {finishError(error)}
        }
    }
    func exportPNG() {
        guard let archive,canAnalyze else{return}
        pause()
        // Freeze the requested frame/result before presenting a modal save panel.
        // Read this exact frame independently of any pending display decode.
        let index=frameIndex, result=currentResult, draft=settings
        let layouts: [FrameLayout] = result == nil ? [.original] : FrameLayout.allCases
        let picker = NSPopUpButton()
        picker.addItems(withTitles: layouts.map(\.title))
        picker.selectItem(at: layouts.firstIndex(of: FrameLayout(rawValue: viewMode) ?? .original) ?? 0)
        picker.setAccessibilityLabel("PNG 导出画面")
        let annotations = NSButton(checkboxWithTitle: "叠加 ROI 与测点", target: nil, action: nil)
        annotations.state = .on
        let options = NSStackView(views: [picker, annotations])
        options.spacing = 12
        options.frame.size = options.fittingSize
        guard let url=exportURL(name:"画面-\(index).png",type:.png,accessory:options) else{return}
        let layout = layouts[picker.indexOfSelectedItem], annotated = annotations.state == .on
        let protection=exportProtection(),cancellation=CancellationToken();token=cancellation;busy=true;status="导出当前帧…"
        operationTask=Task {
            do {
                try await Task.detached {
                    try cancellation.check()
                    let snapshot=try DisplaySnapshot.load(archive:archive,result:result,frameIndex:index)
                    let frame = FramePresentation(snapshot, layout: layout, originalSettings: draft,
                                                  resultSettings: result?.result.settings ?? draft, annotated: annotated)
                    try StudioExporter.png(frame:frame,to:url,protection:protection,cancelled:{cancellation.isCancelled})
                }.value
                busy=false;status="已导出第 \(index) 帧画面"
            } catch {finishError(error)}
        }
    }
    func exportReport() {
        guard let result=currentResult,let archive,canAnalyze else{return}
        pause()
        let annotations = NSButton(checkboxWithTitle: "在报告画面叠加 ROI 与测点", target: nil, action: nil)
        annotations.state = .on
        annotations.sizeToFit()
        guard let url=exportURL(name:"分析报告.pdf",type:.pdf,accessory:annotations) else{return}
        let annotated = annotations.state == .on
        let origin = provenance, settings = result.result.settings
        let last = min(archive.count - 1, settings.endFrame ?? (settings.startFrame + result.result.report.frameCount - 1))
        let index = max(settings.startFrame, min(frameIndex, last))
        let protection=exportProtection(),cancellation=CancellationToken();token=cancellation;busy=true;status="导出分析报告…"
        operationTask=Task {
            do {
                try await Task.detached {
                    let snapshot = try DisplaySnapshot.load(archive: archive, result: result, frameIndex: index)
                    let frame = FramePresentation(snapshot, layout: .comparison, originalSettings: settings, resultSettings: settings, annotated: annotated)
                    let evidence = ReportEvidence(provenance: origin, sourceSHA256: archive.sha256, bitDepth: archive.info.bits,
                                                  quality: archive.samplingQuality, selectedQuality: archive.timing.quality(in: settings.startFrame...last), frame: frame)
                    try StudioExporter.report(result:result,sourceName:archive.url.lastPathComponent,to:url,evidence:evidence,
                                              protection:protection,cancelled:{cancellation.isCancelled})
                }.value
                busy=false;status="分析报告已导出"
            } catch {finishError(error)}
        }
    }

    func importVideo(_ source:URL) {
        let panel=NSSavePanel();panel.nameFieldStringValue=source.deletingPathExtension().lastPathComponent+"-gray8.vri"
        panel.message="视频将解码为派生 8 位灰度无损归档；原视频独立保留。它不是相机传感器 RAW。"
        guard panel.runModal() == .OK,let destination=panel.url else { return }
        let cancellation=CancellationToken();token=cancellation;busy=true;status="解码视频并无损归档…"
        operationTask = Task {
            do {
                try await Task.detached { try MediaImporter.video(from:source,to:destination,token:cancellation,progress:{ value in Task { @MainActor in if self.token === cancellation,self.busy {self.progress=value} } }) }.value
                busy=false;beginOpen(destination)
            } catch { finishError(error) }
        }
    }

    private func invalidateComparison() {
        comparisonGeneration += 1
        relativePhaseText=""
    }
    func relativePhase() {
        guard canAnalyze,!resultIsStale,let result=currentResult,let response=currentMeasurement,
              let reference=result.result.report.measurements.first(where:{$0.id == settings.referencePoint}) else{return}
        let frequency=(settings.lowHz+settings.highHz)/2,generation=comparisonGeneration
        comparisonTask=Task {
            do {
                let value=try await Task.detached {try PhaseComparison.compare(reference:reference.input,response:response.input,fps:response.sampleRate,frequencyHz:frequency)}.value
                guard generation==comparisonGeneration else{return}
                relativePhaseText=String(format:"%.2f Hz · %@ 相对 %@：%.3f rad（%.1f°）",frequency,response.point.name,reference.point.name,value.radians,value.radians*180/Double.pi)
            } catch {if generation==comparisonGeneration {relativePhaseText=String(describing:error)}}
        }
    }
    func shutdown(completion:@escaping ()->Void) {
        shuttingDown=true;pause();token?.cancel();pendingFrame=nil
        let work=operationTask,decode=decodeTask
        Task {
            await capture.shutdown()
            await work?.value;await decode?.value;await comparisonTask?.value
            try? FileManager.default.removeItem(at:cache)
            completion()
        }
    }

    func settingsChanged() { dirty = sourceRelocated || settings != cleanSettings || results.map { $0.result.id } != cleanResultIDs }

}
